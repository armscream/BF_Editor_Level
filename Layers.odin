// Editor-only layers for authoring objects. A layer owns visibility and lock
// flags plus membership by stable object ID; unassigned objects are visible and
// editable. MapDB entities keep their own culling/streaming paths.
package BF_Editor_Level

import "core:fmt"
import "core:strings"
import CoreEditor "../../Core/Editor"

LEVEL_LAYER :: struct {
	id:      CoreEditor.Level_Object_ID,
	name:    string, // owned
	visible: bool,
	locked:  bool,
	members: [dynamic]CoreEditor.Level_Object_ID,
}

@(private)
level_layer_free :: proc(layer: ^LEVEL_LAYER, allocator := context.allocator) {
	if layer == nil do return
	if len(layer.name) > 0 do delete(layer.name, allocator)
	if layer.members != nil do delete(layer.members)
	layer^ = {}
}

@(private)
level_layer_clone :: proc(src: ^LEVEL_LAYER, allocator := context.allocator) -> LEVEL_LAYER {
	out := src^
	out.name = ""
	out.members = nil
	if len(src.name) > 0 do out.name = strings.clone(src.name, allocator)
	if len(src.members) > 0 {
		out.members = make([dynamic]CoreEditor.Level_Object_ID, 0, len(src.members), allocator)
		for member in src.members do append(&out.members, member)
	}
	return out
}

@(private)
level_layers_clear :: proc(layers: ^[dynamic]LEVEL_LAYER, allocator := context.allocator) {
	if layers == nil do return
	for &layer in layers^ do level_layer_free(&layer, allocator)
	if layers^ != nil do delete(layers^)
	layers^ = nil
}

@(private)
level_layers_clone_list :: proc(src: []LEVEL_LAYER, allocator := context.allocator) -> []LEVEL_LAYER {
	if len(src) == 0 do return nil
	out := make([]LEVEL_LAYER, len(src), allocator)
	for &layer, index in src do out[index] = level_layer_clone(&layer, allocator)
	return out
}

@(private)
level_layers_free_list :: proc(list: []LEVEL_LAYER, allocator := context.allocator) {
	if list == nil do return
	for &layer in list do level_layer_free(&layer, allocator)
	delete(list, allocator)
}

@(private)
level_layers_replace_all :: proc(source: []LEVEL_LAYER) -> bool {
	next := make([dynamic]LEVEL_LAYER, 0, len(source), EXT.allocator)
	for &layer in source do append(&next, level_layer_clone(&layer, EXT.allocator))
	level_layers_clear(&LEVEL_DOC_VALUE.layers, EXT.allocator)
	LEVEL_DOC_VALUE.layers = next
	level_touch_authoring()
	return true
}

@(private)
level_layer_index_by_id :: proc(
	layers: ^[dynamic]LEVEL_LAYER,
	id: CoreEditor.Level_Object_ID,
) -> int {
	if layers == nil || id == CoreEditor.LEVEL_OBJECT_ID_INVALID do return -1
	for &layer, index in layers^ {
		if layer.id == id do return index
	}
	return -1
}

@(private)
level_layer_add_default :: proc(
	name: string,
	allocator := EXT.allocator,
) -> int {
	layers := &LEVEL_DOC_VALUE.layers
	if layers^ == nil do layers^ = make([dynamic]LEVEL_LAYER, 0, 4, allocator)
	append(layers, LEVEL_LAYER {
		id = level_id_next(),
		name = len(name) > 0 ? strings.clone(name, allocator) : "",
		visible = true,
	})
	level_touch_authoring()
	return len(layers^) - 1
}

@(private)
level_layer_remove_at :: proc(index: int, allocator := EXT.allocator) -> bool {
	layers := &LEVEL_DOC_VALUE.layers
	if layers == nil || index < 0 || index >= len(layers^) do return false
	level_layer_free(&layers^[index], allocator)
	ordered_remove(layers, index)
	level_layer_selection_clear()
	level_touch_authoring()
	return true
}

@(private)
level_layer_selection_clear :: proc() {
	LEVEL.selected_layer_id = CoreEditor.LEVEL_OBJECT_ID_INVALID
}

@(private)
level_layer_selection_set :: proc(id: CoreEditor.Level_Object_ID) -> bool {
	if level_layer_index_by_id(&LEVEL_DOC_VALUE.layers, id) < 0 {
		level_layer_selection_clear()
		return false
	}
	LEVEL.selected_layer_id = id
	return true
}

@(private)
level_layer_selection_prune :: proc() {
	if LEVEL.selected_layer_id == CoreEditor.LEVEL_OBJECT_ID_INVALID do return
	if level_layer_index_by_id(&LEVEL_DOC_VALUE.layers, LEVEL.selected_layer_id) < 0 {
		level_layer_selection_clear()
	}
}

@(private)
level_layer_object_exists :: proc(id: CoreEditor.Level_Object_ID) -> bool {
	if level_brush_index_by_id(id) >= 0 do return true
	if level_spline_index_by_id(id) >= 0 do return true
	if level_pcg_generator_index_by_id(id) >= 0 do return true
	if level_prefab_instance_index_by_id(id) >= 0 do return true
	if level_socket_index_by_id(&LEVEL_DOC_VALUE.sockets, id) >= 0 do return true
	return false
}

// level_layer_of_object returns the layer index owning `id`, or -1 when the
// object is unassigned.
@(private)
level_layer_of_object :: proc(id: CoreEditor.Level_Object_ID) -> int {
	if id == CoreEditor.LEVEL_OBJECT_ID_INVALID do return -1
	for &layer, index in LEVEL_DOC_VALUE.layers {
		for member in layer.members {
			if member == id do return index
		}
	}
	return -1
}

@(private)
level_layer_remove_object :: proc(id: CoreEditor.Level_Object_ID) -> bool {
	removed := false
	for &layer in LEVEL_DOC_VALUE.layers {
		for i := len(layer.members) - 1; i >= 0; i -= 1 {
			if layer.members[i] == id {
				ordered_remove(&layer.members, i)
				removed = true
			}
		}
	}
	return removed
}

// level_layer_assign_object moves `id` into the layer at `index` (or clears its
// assignment when index < 0).
@(private)
level_layer_assign_object :: proc(id: CoreEditor.Level_Object_ID, index: int) -> bool {
	if id == CoreEditor.LEVEL_OBJECT_ID_INVALID do return false
	layers := &LEVEL_DOC_VALUE.layers
	if index >= len(layers^) do return false
	removed := level_layer_remove_object(id)
	if index >= 0 {
		layer := &layers^[index]
		append(&layer.members, id)
	}
	if removed || index >= 0 do level_touch_authoring()
	return true
}

@(private)
level_layer_object_visible :: proc(id: CoreEditor.Level_Object_ID) -> bool {
	index := level_layer_of_object(id)
	if index < 0 do return true
	return LEVEL_DOC_VALUE.layers[index].visible
}

@(private)
level_layer_object_locked :: proc(id: CoreEditor.Level_Object_ID) -> bool {
	index := level_layer_of_object(id)
	if index < 0 do return false
	return LEVEL_DOC_VALUE.layers[index].locked
}

@(private)
level_layer_object_selectable :: proc(id: CoreEditor.Level_Object_ID) -> bool {
	index := level_layer_of_object(id)
	if index < 0 do return true
	layer := LEVEL_DOC_VALUE.layers[index]
	return layer.visible && !layer.locked
}

@(private)
level_layer_object_editable :: proc(id: CoreEditor.Level_Object_ID) -> bool {
	return !level_layer_object_locked(id) && level_layer_object_visible(id)
}

@(private)
level_layer_signature :: proc() -> u64 {
	layers := &LEVEL_DOC_VALUE.layers
	sig := u64(len(layers^))
	for &layer in layers^ {
		sig = sig * 0x100_0000_01B3 ~ u64(layer.id)
		sig = sig * 0x100_0000_01B3 ~ u64(len(layer.name))
		sig = sig * 0x100_0000_01B3 ~ (layer.visible ? 1 : 0)
		sig = sig * 0x100_0000_01B3 ~ (layer.locked ? 2 : 0)
		sig = sig * 0x100_0000_01B3 ~ u64(len(layer.members))
		for member in layer.members do sig = sig * 0x100_0000_01B3 ~ u64(member)
	}
	return sig
}

@(private)
level_layer_label :: proc(layer: ^LEVEL_LAYER, allocator := context.temp_allocator) -> string {
	if layer == nil do return ""
	name := len(layer.name) > 0 ? layer.name : fmt.tprintf("Layer #%v", u64(layer.id))
	suffix := ""
	if !layer.visible do suffix = fmt.tprintf("%s [hidden]", suffix)
	if layer.locked do suffix = fmt.tprintf("%s [locked]", suffix)
	return strings.clone(fmt.tprintf("%s%s", name, suffix), allocator)
}

@(private)
level_layer_clear_assignments_for_object :: proc(id: CoreEditor.Level_Object_ID) {
	if level_layer_remove_object(id) do level_touch_authoring()
}
