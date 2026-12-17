// Level Tools "Layers" section. Layer selection comes from the Scene Hierarchy
// Layers group or the section combo; visibility and lock apply to authoring
// objects (brushes, splines, generators, prefab instances and sockets).
package BF_Editor_Level

import "base:runtime"
import "core:fmt"
import CoreEditor "../../Core/Editor"
import CoreUI "../../Core/UI"

LEVEL_LAYER_FIELDS :: struct {
	combo_sig:      u64,
	combo_last:     i32,
	last_visible:   bool,
	last_locked:    bool,
	synced_layer:   CoreEditor.Level_Object_ID,
	edit_active:    bool,
	edit_layer_id:  CoreEditor.Level_Object_ID,
	edit_before:    []LEVEL_LAYER,
}

@(private)
level_layers_record_change :: proc(before: []LEVEL_LAYER, label: string) {
	after := level_layers_clone_list(LEVEL_DOC_VALUE.layers[:], EXT.allocator)
	_ = level_undo_push_layers(before, after, label)
}

@(private)
level_layer_edit_begin :: proc(layer: ^LEVEL_LAYER) {
	f := &LEVEL.layer_fields
	if f.edit_active && f.edit_layer_id == layer.id do return
	if f.edit_active do level_layer_edit_finish()
	f.edit_active = true
	f.edit_layer_id = layer.id
	f.edit_before = level_layers_clone_list(LEVEL_DOC_VALUE.layers[:], EXT.allocator)
}

@(private)
level_layer_edit_finish :: proc() {
	f := &LEVEL.layer_fields
	if !f.edit_active do return
	before := f.edit_before
	f.edit_before = nil
	f.edit_active = false
	f.edit_layer_id = CoreEditor.LEVEL_OBJECT_ID_INVALID
	changed := true
	if len(before) == len(LEVEL_DOC_VALUE.layers) {
		changed = false
		for &b, i in before {
			live := &LEVEL_DOC_VALUE.layers[i]
			if b.id != live.id || b.name != live.name || b.visible != live.visible ||
			   b.locked != live.locked || len(b.members) != len(live.members) {
				changed = true
				break
			}
		}
	}
	if !changed {
		level_layers_free_list(before, EXT.allocator)
		return
	}
	after := level_layers_clone_list(LEVEL_DOC_VALUE.layers[:], EXT.allocator)
	_ = level_undo_push_layers(before, after, "Edit layer")
}

@(private)
level_layer_edit_release :: proc() {
	f := &LEVEL.layer_fields
	if f.edit_active {
		level_layers_free_list(f.edit_before, EXT.allocator)
		f.edit_before = nil
		f.edit_active = false
		f.edit_layer_id = CoreEditor.LEVEL_OBJECT_ID_INVALID
	}
}

@(private)
level_layers_build :: proc(parent: u64) {
	body := level_section(parent, .Layers, false)
	LEVEL.layer_status = level_label(
		body, "level.layer.status", "Layers: none", &LEVEL_NOTE_STYLE,
	)
	level_label_tip(
		body, "level.layer.note",
		"Editor-only layers for authoring objects and MapDB entities. Hidden layers skip previews and Scene Hierarchy rows; locked layers reject selection and edits.",
		&LEVEL_NOTE_STYLE,
		"Layer data persists in .blevel. Entity members use the entity flags API for visibility and stay in the map/streamer unchanged otherwise.",
	)
	action_row := level_hbox(body, "level.layer.actions", &LEVEL_ROW_STYLE)
	LEVEL.layer_add = level_button_tip(
		action_row, "level.layer.add", "Add Layer", &LEVEL_BUTTON_STYLE,
		level_layer_add_pressed, nil,
		"Adds a visible, unlocked authoring layer and selects it.",
	)
	LEVEL.layer_remove = level_button_tip(
		action_row, "level.layer.remove", "Delete Layer", &LEVEL_BUTTON_STYLE,
		level_layer_remove_pressed, nil,
		"Deletes the selected layer record. Object memberships are cleared; objects themselves are kept.",
	)
	empty_items := [1]CoreUI.UI_Widget_String{{}}
	LEVEL.layer_combo = level_combo(
		body, "level.layer.combo", &LEVEL_CONTROL_STYLE, empty_items[:], -1,
	)
	level_tip(LEVEL.layer_combo, "Selects the layer edited by this section. The Scene Hierarchy Layers group also selects layers.")
	LEVEL.layer_name_box = level_text_box_tip(
		body, "level.layer.name", "", &LEVEL_FIELD_STYLE, 64,
		"Display name of the selected layer.",
	)
	LEVEL.layer_visible_check = level_check_tip(
		body, "level.layer.visible", "Visible", &LEVEL_CHECK_STYLE, true,
		"Hidden layers skip authoring previews and Scene Hierarchy object rows.",
	)
	LEVEL.layer_locked_check = level_check_tip(
		body, "level.layer.locked", "Locked", &LEVEL_CHECK_STYLE, false,
		"Locked layers reject selection and edits on their member authoring objects.",
	)
	assign_row := level_hbox(body, "level.layer.assign.row", &LEVEL_ROW_STYLE)
	LEVEL.layer_assign = level_button_tip(
		assign_row, "level.layer.assign", "Assign Selected", &LEVEL_BUTTON_STYLE,
		level_layer_assign_pressed, nil,
		"Moves the selected authoring object (or selected MapDB entity) into the selected layer.",
	)
	LEVEL.layer_clear_assign = level_button_tip(
		assign_row, "level.layer.clear_assign", "Clear Assignment", &LEVEL_BUTTON_STYLE,
		level_layer_clear_assign_pressed, nil,
		"Removes the selected authoring object (or selected MapDB entity) from every layer.",
	)
}

@(private)
level_layer_combo_texts :: proc() -> [dynamic]string {
	layers := &LEVEL_DOC_VALUE.layers
	items := make([dynamic]string, 0, len(layers^), context.temp_allocator)
	for &layer in layers^ {
		append(&items, level_layer_label(&layer, context.temp_allocator))
	}
	return items
}

@(private)
level_layer_selected_entity :: proc() -> (u32, bool) {
	ep := EXT.ep
	if ep != nil && ep.selected_entity != nil {
		entity: u32
		if ep.selected_entity(ep.instance, &entity) do return entity, true
	}
	return 0, false
}

@(private)
level_layer_selected_authoring_id :: proc() -> CoreEditor.Level_Object_ID {
	if LEVEL.selected_brush_id != CoreEditor.LEVEL_OBJECT_ID_INVALID {
		return LEVEL.selected_brush_id
	}
	if LEVEL.selected_spline_id != CoreEditor.LEVEL_OBJECT_ID_INVALID {
		return LEVEL.selected_spline_id
	}
	if LEVEL.selected_generator_id != CoreEditor.LEVEL_OBJECT_ID_INVALID {
		return LEVEL.selected_generator_id
	}
	if LEVEL.selected_prefab_id != CoreEditor.LEVEL_OBJECT_ID_INVALID {
		return LEVEL.selected_prefab_id
	}
	if LEVEL.selected_socket_id != CoreEditor.LEVEL_OBJECT_ID_INVALID {
		return LEVEL.selected_socket_id
	}
	return CoreEditor.LEVEL_OBJECT_ID_INVALID
}

@(private)
level_layer_add_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	if !level_doc_open() {
		level_log("layer: open a level first\n", reveal = true)
		return
	}
	before := level_layers_clone_list(LEVEL_DOC_VALUE.layers[:], EXT.allocator)
	name := fmt.tprintf("Layer %d", len(LEVEL_DOC_VALUE.layers) + 1)
	index := level_layer_add_default(name, EXT.allocator)
	if index < 0 {
		level_layers_free_list(before, EXT.allocator)
		return
	}
	_ = level_layer_selection_set(LEVEL_DOC_VALUE.layers[index].id)
	level_layers_record_change(before, "Add layer")
}

@(private)
level_layer_remove_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	level_layer_selection_prune()
	index := level_layer_index_by_id(&LEVEL_DOC_VALUE.layers, LEVEL.selected_layer_id)
	if index < 0 {
		level_log("layer: select a layer first\n", reveal = true)
		return
	}
	level_layer_edit_release()
	before := level_layers_clone_list(LEVEL_DOC_VALUE.layers[:], EXT.allocator)
	if !level_layer_remove_at(index, EXT.allocator) {
		level_layers_free_list(before, EXT.allocator)
		return
	}
	level_layers_record_change(before, "Delete layer")
}

@(private)
level_layer_assign_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	level_layer_selection_prune()
	layer_index := level_layer_index_by_id(&LEVEL_DOC_VALUE.layers, LEVEL.selected_layer_id)
	if layer_index < 0 {
		level_log("layer: select a layer first\n", reveal = true)
		return
	}
	object := level_layer_selected_authoring_id()
	before := level_layers_clone_list(LEVEL_DOC_VALUE.layers[:], EXT.allocator)
	if object != CoreEditor.LEVEL_OBJECT_ID_INVALID {
		if !level_layer_object_editable(object) {
			level_layers_free_list(before, EXT.allocator)
			level_log("layer: the selected object is hidden or locked by its layer\n", reveal = true)
			return
		}
		_ = level_layer_assign_object(object, layer_index)
	} else if entity, ok := level_layer_selected_entity(); ok {
		if !level_layer_entity_editable(entity) {
			level_layers_free_list(before, EXT.allocator)
			level_log("layer: the selected entity is hidden or locked by its layer\n", reveal = true)
			return
		}
		if !level_layer_entity_assign(entity, layer_index) {
			level_layers_free_list(before, EXT.allocator)
			return
		}
	} else {
		level_layers_free_list(before, EXT.allocator)
		level_log("layer: select an authoring object or entity first\n", reveal = true)
		return
	}
	level_layers_record_change(before, "Assign layer")
}

@(private)
level_layer_clear_assign_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	object := level_layer_selected_authoring_id()
	before := level_layers_clone_list(LEVEL_DOC_VALUE.layers[:], EXT.allocator)
	removed := false
	if object != CoreEditor.LEVEL_OBJECT_ID_INVALID {
		removed = level_layer_remove_object(object)
	} else if entity, ok := level_layer_selected_entity(); ok {
		removed = level_layer_entity_remove(entity)
	} else {
		level_layers_free_list(before, EXT.allocator)
		level_log("layer: select an authoring object or entity first\n", reveal = true)
		return
	}
	if !removed {
		level_layers_free_list(before, EXT.allocator)
		return
	}
	level_touch_authoring()
	level_layers_record_change(before, "Clear layer assignment")
}

@(private)
level_sync_layer_fields :: proc() {
	f := &LEVEL.layer_fields
	if LEVEL.layer_combo == 0 do return
	level_layer_selection_prune()
	layers := &LEVEL_DOC_VALUE.layers
	count := len(layers^)

	sig := level_layer_signature()
	selected_index := level_layer_index_by_id(layers, LEVEL.selected_layer_id)
	if sig != f.combo_sig {
		f.combo_sig = sig
		texts := level_layer_combo_texts()
		level_set_combo_items(LEVEL.layer_combo, texts[:])
		level_set_selected(LEVEL.layer_combo, i32(selected_index))
		f.combo_last = i32(selected_index)
	} else {
		combo_selected := level_get_selected(LEVEL.layer_combo)
		if combo_selected != f.combo_last {
			f.combo_last = combo_selected
			if combo_selected >= 0 && int(combo_selected) < count {
				_ = level_layer_selection_set(layers^[int(combo_selected)].id)
				selected_index = int(combo_selected)
			}
		}
		if selected_index != int(combo_selected) {
			f.combo_last = i32(selected_index)
			level_set_selected(LEVEL.layer_combo, i32(selected_index))
		}
	}

	if selected_index < 0 {
		level_layer_edit_finish()
		return
	}
	layer := &layers^[selected_index]
	if f.synced_layer != layer.id {
		f.synced_layer = layer.id
		level_layer_edit_finish()
		level_set_text(LEVEL.layer_name_box, layer.name)
		level_set_checked(LEVEL.layer_visible_check, layer.visible)
		level_set_checked(LEVEL.layer_locked_check, layer.locked)
		f.last_visible = layer.visible
		f.last_locked = layer.locked
	}

	focused := level_focused()
	if f.edit_active && (f.edit_layer_id != layer.id || focused != LEVEL.layer_name_box) {
		level_layer_edit_finish()
		layer = &layers^[selected_index]
	}
	if focused == LEVEL.layer_name_box {
		buf: [128]u8
		text := level_get_text(LEVEL.layer_name_box, buf[:])
		if text != layer.name {
			level_layer_edit_begin(layer)
			layer = &layers^[selected_index]
			level_string_own(&layer.name, text, EXT.allocator)
			level_touch_authoring()
		}
	} else {
		buf: [128]u8
		if level_get_text(LEVEL.layer_name_box, buf[:]) != layer.name {
			level_set_text(LEVEL.layer_name_box, layer.name)
		}
	}

	visible := level_get_checked(LEVEL.layer_visible_check)
	if visible != layer.visible && visible != f.last_visible {
		before := level_layers_clone_list(LEVEL_DOC_VALUE.layers[:], EXT.allocator)
		layers^[selected_index].visible = visible
		level_touch_authoring()
		level_layers_record_change(before, "Toggle layer visibility")
		f.last_visible = visible
	} else if visible != layer.visible && visible == f.last_visible {
		level_set_checked(LEVEL.layer_visible_check, layer.visible)
		f.last_visible = layer.visible
	} else {
		f.last_visible = visible
	}

	locked := level_get_checked(LEVEL.layer_locked_check)
	if locked != layer.locked && locked != f.last_locked {
		before := level_layers_clone_list(LEVEL_DOC_VALUE.layers[:], EXT.allocator)
		layers^[selected_index].locked = locked
		level_touch_authoring()
		level_layers_record_change(before, "Toggle layer lock")
		f.last_locked = locked
		if locked {
			level_brush_selection_prune()
			level_spline_selection_prune()
			level_pcg_selection_prune()
			level_prefab_selection_prune()
			level_socket_selection_prune()
		}
	} else if locked != layer.locked && locked == f.last_locked {
		level_set_checked(LEVEL.layer_locked_check, layer.locked)
		f.last_locked = layer.locked
	} else {
		f.last_locked = locked
	}
}

@(private)
level_layers_sync :: proc() {
	if LEVEL.layer_status == 0 do return
	level_sync_layer_fields()
	level_layer_selection_prune()
	layers := &LEVEL_DOC_VALUE.layers
	selected_index := level_layer_index_by_id(layers, LEVEL.selected_layer_id)
	level_set_enabled(LEVEL.layer_add, level_doc_open())
	level_set_enabled(LEVEL.layer_remove, selected_index >= 0)
	level_set_enabled(LEVEL.layer_assign, selected_index >= 0)
	level_set_enabled(LEVEL.layer_clear_assign, level_doc_open())
	level_set_enabled(LEVEL.layer_name_box, selected_index >= 0)
	level_set_enabled(LEVEL.layer_visible_check, selected_index >= 0)
	level_set_enabled(LEVEL.layer_locked_check, selected_index >= 0)

	if selected_index < 0 {
		count := len(layers^)
		if count == 0 {
			level_set_text(LEVEL.layer_status, "Layers: none")
		} else {
			level_set_text(
				LEVEL.layer_status,
				fmt.tprintf("Layers: %d (select a layer in Scene Hierarchy)", count),
			)
		}
		return
	}
	layer := &layers^[selected_index]
	level_set_text(
		LEVEL.layer_status,
		fmt.tprintf(
			"Layers: %s (%d object(s), %d entity(ies), %s, %s)",
			level_layer_label(layer, context.temp_allocator),
			len(layer.members),
			len(layer.entity_members),
			layer.visible ? "visible" : "hidden",
			layer.locked ? "locked" : "unlocked",
		),
	)
}
