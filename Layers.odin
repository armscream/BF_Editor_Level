// Editor-only layers for authoring objects. A layer owns visibility and lock
// flags plus membership by stable object ID; unassigned objects are visible and
// editable. MapDB entities keep their own culling/streaming paths.
package BF_Editor_Level

import "core:fmt"
import "core:strings"
import Core "../../Core"
import CoreEditor "../../Core/Editor"

LEVEL_LAYER_ENTITY :: struct {
	entity_index:    u32,
	name:            string, // owned name snapshot for recycled-index detection
	hidden_by_layer: bool, // transient: this layer hid an otherwise visible entity
}

LEVEL_LAYER :: struct {
	id:            CoreEditor.Level_Object_ID,
	name:          string, // owned
	visible:       bool,
	locked:        bool,
	members:       [dynamic]CoreEditor.Level_Object_ID,
	entity_members: [dynamic]LEVEL_LAYER_ENTITY,
}

@(private)
level_layer_entity_free :: proc(member: ^LEVEL_LAYER_ENTITY, allocator := context.allocator) {
	if member == nil do return
	if len(member.name) > 0 do delete(member.name, allocator)
	member^ = {}
}

@(private)
level_layer_entity_clone :: proc(src: LEVEL_LAYER_ENTITY, allocator := context.allocator) -> LEVEL_LAYER_ENTITY {
	out := src
	out.name = len(src.name) > 0 ? strings.clone(src.name, allocator) : ""
	return out
}

@(private)
level_layer_free :: proc(layer: ^LEVEL_LAYER, allocator := context.allocator) {
	if layer == nil do return
	if len(layer.name) > 0 do delete(layer.name, allocator)
	if layer.members != nil do delete(layer.members)
	if layer.entity_members != nil {
		for &member in layer.entity_members do level_layer_entity_free(&member, allocator)
		delete(layer.entity_members)
	}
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
	if len(src.entity_members) > 0 {
		out.entity_members = make([dynamic]LEVEL_LAYER_ENTITY, 0, len(src.entity_members), allocator)
		for member in src.entity_members do append(&out.entity_members, level_layer_entity_clone(member, allocator))
	}
	return out
}

@(private)
level_layers_clear :: proc(layers: ^[dynamic]LEVEL_LAYER, allocator := context.allocator) {
	if layers == nil do return
	for &layer in layers^ {
		for &member in layer.entity_members do level_layer_entity_restore_hidden(&member)
		level_layer_free(&layer, allocator)
	}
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
	for &member in layers^[index].entity_members do level_layer_entity_restore_hidden(&member)
	level_layer_free(&layers^[index], allocator)
	ordered_remove(layers, index)
	level_layer_selection_clear()
	level_touch_authoring()
	return true
}

@(private)
level_layer_selection_valid :: proc(id: CoreEditor.Level_Object_ID) -> bool {
	return level_layer_index_by_id(&LEVEL_DOC_VALUE.layers, id) >= 0
}

@(private)
level_layer_selection_clear :: proc() {
	CoreEditor.editor_selection_clear_primary(&LEVEL.selected_layer_id)
}

@(private)
level_layer_selection_set :: proc(id: CoreEditor.Level_Object_ID) -> bool {
	return CoreEditor.editor_selection_set_primary(
		&LEVEL.selected_layer_id, id, level_layer_selection_valid,
	)
}

@(private)
level_layer_selection_prune :: proc() {
	CoreEditor.editor_selection_prune_primary(
		&LEVEL.selected_layer_id, level_layer_selection_valid,
	)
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
		for c in transmute([]u8)layer.name do sig = sig * 0x100_0000_01B3 ~ u64(c)
		sig = sig * 0x100_0000_01B3 ~ (layer.visible ? 1 : 0)
		sig = sig * 0x100_0000_01B3 ~ (layer.locked ? 2 : 0)
		sig = sig * 0x100_0000_01B3 ~ u64(len(layer.members))
		for member in layer.members do sig = sig * 0x100_0000_01B3 ~ u64(member)
		sig = sig * 0x100_0000_01B3 ~ u64(len(layer.entity_members))
		for member in layer.entity_members {
			sig = sig * 0x100_0000_01B3 ~ u64(member.entity_index)
			for c in transmute([]u8)member.name do sig = sig * 0x100_0000_01B3 ~ u64(c)
		}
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

// level_layer_entity_of_entity returns the layer index owning `entity_index`, or
// -1 when the entity is unassigned.
@(private)
level_layer_mapdb_has_map :: proc() -> bool {
	svc := EXT.mapdb
	if svc != nil && svc.has_map != nil do return svc.has_map()
	return Core.engine_mapdb_has_map()
}

@(private)
level_layer_mapdb_get_entity :: proc(entity_index: u32, out: ^Core.Map_DB_Entity_Info) -> bool {
	svc := EXT.mapdb
	if svc != nil && svc.get_entity != nil {
		return svc.get_entity(entity_index, out).error == .None
	}
	return Core.engine_mapdb_get_entity(entity_index, out).error == .None
}

@(private)
level_layer_mapdb_set_entity_flags :: proc(
	entity_index: u32,
	flags: Core.Map_DB_Entity_Flags,
) -> bool {
	svc := EXT.mapdb
	if svc != nil && svc.set_entity_flags != nil {
		return svc.set_entity_flags(entity_index, flags).error == .None
	}
	return Core.engine_mapdb_set_entity_flags(entity_index, flags).error == .None
}

@(private)
level_layer_mapdb_revision :: proc() -> u64 {
	svc := EXT.mapdb
	if svc != nil && svc.revision != nil do return svc.revision()
	return Core.engine_mapdb_revision()
}

@(private)
level_layer_entity_of_entity :: proc(entity_index: u32) -> int {
	for &layer, index in LEVEL_DOC_VALUE.layers {
		for member in layer.entity_members {
			if member.entity_index == entity_index do return index
		}
	}
	return -1
}

@(private)
level_layer_entity_member_valid :: proc(member: LEVEL_LAYER_ENTITY) -> bool {
	if !level_layer_mapdb_has_map() do return false
	info: Core.Map_DB_Entity_Info
	if !level_layer_mapdb_get_entity(member.entity_index, &info) do return false
	if len(member.name) == 0 do return true
	return info.name_length == u32(len(member.name)) &&
	       string(info.name[:info.name_length]) == member.name
}

@(private)
level_layer_entity_restore_hidden :: proc(member: ^LEVEL_LAYER_ENTITY) {
	if member == nil || !member.hidden_by_layer do return
	if !level_layer_entity_member_valid(member^) {
		member.hidden_by_layer = false
		return
	}
	info: Core.Map_DB_Entity_Info
	if !level_layer_mapdb_get_entity(member.entity_index, &info) {
		member.hidden_by_layer = false
		return
	}
	if !(.Visible in info.flags) {
		flags := info.flags
		flags += {.Visible}
		_ = level_layer_mapdb_set_entity_flags(member.entity_index, flags)
	}
	member.hidden_by_layer = false
}

@(private)
level_layer_entity_remove :: proc(entity_index: u32) -> bool {
	removed := false
	for &layer in LEVEL_DOC_VALUE.layers {
		for i := len(layer.entity_members) - 1; i >= 0; i -= 1 {
			if layer.entity_members[i].entity_index != entity_index do continue
			level_layer_entity_restore_hidden(&layer.entity_members[i])
			level_layer_entity_free(&layer.entity_members[i], EXT.allocator)
			ordered_remove(&layer.entity_members, i)
			removed = true
		}
	}
	if removed do level_touch_authoring()
	return removed
}

// level_layer_entity_assign moves `entity_index` into the layer at `index` (or
// clears its assignment when index < 0).
@(private)
level_layer_entity_assign :: proc(entity_index: u32, index: int) -> bool {
	if !level_layer_mapdb_has_map() do return false
	info: Core.Map_DB_Entity_Info
	if !level_layer_mapdb_get_entity(entity_index, &info) do return false
	if index >= len(LEVEL_DOC_VALUE.layers) do return false
	removed := level_layer_entity_remove(entity_index)
	if index >= 0 {
		layer := &LEVEL_DOC_VALUE.layers[index]
		if layer.entity_members == nil {
			layer.entity_members = make([dynamic]LEVEL_LAYER_ENTITY, 0, 4, EXT.allocator)
		}
		name := info.name_length > 0 ? strings.clone(string(info.name[:info.name_length]), EXT.allocator) : ""
		append(&layer.entity_members, LEVEL_LAYER_ENTITY {
			entity_index = entity_index,
			name         = name,
		})
		level_touch_authoring()
	}
	return removed || index >= 0
}

@(private)
level_layer_entity_visible :: proc(entity_index: u32) -> bool {
	index := level_layer_entity_of_entity(entity_index)
	if index < 0 do return true
	return LEVEL_DOC_VALUE.layers[index].visible
}

@(private)
level_layer_entity_locked :: proc(entity_index: u32) -> bool {
	index := level_layer_entity_of_entity(entity_index)
	if index < 0 do return false
	return LEVEL_DOC_VALUE.layers[index].locked
}

@(private)
level_layer_entity_selectable :: proc(entity_index: u32) -> bool {
	index := level_layer_entity_of_entity(entity_index)
	if index < 0 do return true
	layer := LEVEL_DOC_VALUE.layers[index]
	return layer.visible && !layer.locked
}

@(private)
level_layer_entity_editable :: proc(entity_index: u32) -> bool {
	return !level_layer_entity_locked(entity_index) && level_layer_entity_visible(entity_index)
}

@(private)
level_layer_entity_has_member :: proc(entity_index: u32) -> bool {
	return level_layer_entity_of_entity(entity_index) >= 0
}

@(private)
LEVEL_LAYER_ENTITY_SYNC_STATE :: struct {
	doc:       u64,
	revision:  u64,
	signature: u64,
	valid:     bool,
}

@(private)
LEVEL_LAYER_ENTITY_SYNC: LEVEL_LAYER_ENTITY_SYNC_STATE

// level_layer_entity_sync_step applies layer visibility to member MapDB entities
// through the entity flags API and restores entities the layer previously hid.
@(private)
level_layer_entity_sync_step :: proc() {
	if !level_doc_open() do return
	doc := level_doc_version()
	revision := level_layer_mapdb_revision()
	signature := level_layer_signature()
	state := &LEVEL_LAYER_ENTITY_SYNC
	if state.valid && state.doc == doc && state.revision == revision && state.signature == signature {
		return
	}
	state.doc = doc
	state.revision = revision
	state.signature = signature
	state.valid = true
	if !level_layer_mapdb_has_map() do return

	for &layer in LEVEL_DOC_VALUE.layers {
		for &member in layer.entity_members {
			if !level_layer_entity_member_valid(member) do continue
			info: Core.Map_DB_Entity_Info
			if !level_layer_mapdb_get_entity(member.entity_index, &info) do continue
			flags := info.flags
			if !layer.visible {
				if .Visible in flags {
					flags -= {.Visible}
					if level_layer_mapdb_set_entity_flags(member.entity_index, flags) {
						member.hidden_by_layer = true
					}
				}
			} else if member.hidden_by_layer {
				if !(.Visible in flags) {
					flags += {.Visible}
					if !level_layer_mapdb_set_entity_flags(member.entity_index, flags) do continue
				}
				member.hidden_by_layer = false
			}
		}
	}
}
