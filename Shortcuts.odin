// Extra level-editor hotkeys (terrain brush size/strength/tool cycling) and the
// Escape cancel handler that rolls back in-progress sculpt/splat strokes and
// authoring-object gizmo drags without recording an undo step.
package BF_Editor_Level

import "base:runtime"

import CoreEditor "../../Core/Editor"

LEVEL_SHORTCUT_ACTION :: enum u8 {
	Brush_Radius_Down,
	Brush_Radius_Up,
	Brush_Strength_Down,
	Brush_Strength_Up,
	Brush_Tool_Next,
	Brush_Tool_Prev,
	Toggle_Grid,
	PCG_Copy_Bounds,
	PCG_Paste_Bounds,
}

@(private)
LEVEL_EXTRA_HOTKEYS := [?]struct {
	key, label, default_spec: string,
	action:                   LEVEL_SHORTCUT_ACTION,
} {
	{
		"level_brush_radius_down", "Level: Terrain brush radius -", "[",
		.Brush_Radius_Down,
	},
	{
		"level_brush_radius_up", "Level: Terrain brush radius +", "]",
		.Brush_Radius_Up,
	},
	{
		"level_brush_strength_down", "Level: Terrain brush strength -", "Shift+[",
		.Brush_Strength_Down,
	},
	{
		"level_brush_strength_up", "Level: Terrain brush strength +", "Shift+]",
		.Brush_Strength_Up,
	},
	{
		"level_brush_tool_next", "Level: Terrain brush next", "B",
		.Brush_Tool_Next,
	},
	{
		"level_brush_tool_prev", "Level: Terrain brush previous", "Shift+B",
		.Brush_Tool_Prev,
	},
	{
		"level_terrain_grid_toggle", "Level: Toggle terrain grid", "`",
		.Toggle_Grid,
	},
	{
		"level_pcg_copy_bounds", "PCG: Copy selected bounds", "Ctrl+Alt+C",
		.PCG_Copy_Bounds,
	},
	{
		"level_pcg_paste_bounds", "PCG: Paste bounds", "Ctrl+Alt+V",
		.PCG_Paste_Bounds,
	},
}

@(private)
level_register_cancel_handler :: proc() {
	ep := EXT.ep
	if ep == nil || ep.api_version < 18 || ep.set_cancel_handler == nil do return
	_ = ep.set_cancel_handler(ep.instance, rawptr(&EXT), level_cancel_action)
}

@(private)
level_clear_cancel_handler :: proc() {
	ep := EXT.ep
	if ep == nil || ep.api_version < 18 || ep.set_cancel_handler == nil do return
	_ = ep.set_cancel_handler(ep.instance, rawptr(&EXT), nil)
}

@(private)
level_register_delete_handler :: proc() {
	ep := EXT.ep
	if ep == nil || ep.api_version < 36 || ep.set_delete_handler == nil do return
	_ = ep.set_delete_handler(ep.instance, rawptr(&EXT), level_delete_handler)
}

@(private)
level_clear_delete_handler :: proc() {
	ep := EXT.ep
	if ep == nil || ep.api_version < 36 || ep.set_delete_handler == nil do return
	_ = ep.set_delete_handler(ep.instance, rawptr(&EXT), nil)
}

// level_delete_handler deletes whichever authoring object the level extension
// has selected. Returning false lets the host delete its MapDB entity selection.
@(private)
level_delete_handler :: proc "c" (user: rawptr) -> bool {
	context = runtime.default_context()
	_ = user
	if !EXT.built do return false

	level_brush_selection_prune()
	if len(LEVEL.selected_brush_ids) > 0 {
		return level_brush_delete_selected_elements()
	}

	if LEVEL.selected_spline_id != CoreEditor.LEVEL_OBJECT_ID_INVALID {
		if level_spline_delete_selected_point() do return true
		if level_spline_delete_selected() do return true
		return false
	}

	if level_pcg_delete_selected_generator() do return true

	level_prefab_selection_prune()
	if LEVEL.selected_prefab_id != CoreEditor.LEVEL_OBJECT_ID_INVALID {
		if level_prefab_instance_delete(LEVEL.selected_prefab_id, nil) do return true
	}

	level_socket_selection_prune()
	if index := level_socket_index_by_id(&LEVEL_DOC_VALUE.sockets, LEVEL.selected_socket_id);
	   index >= 0 {
		socket := level_socket_clone(&LEVEL_DOC_VALUE.sockets[index], EXT.allocator)
		if !level_socket_remove_at(&LEVEL_DOC_VALUE.sockets, index, EXT.allocator) {
			level_socket_free(&socket, EXT.allocator)
			return false
		}
		_ = level_undo_push_socket_remove(index, socket)
		level_socket_selection_clear()
		return true
	}

	level_layer_selection_prune()
	if index := level_layer_index_by_id(&LEVEL_DOC_VALUE.layers, LEVEL.selected_layer_id); index >= 0 {
		level_layer_edit_release()
		before := level_layers_clone_list(LEVEL_DOC_VALUE.layers[:], EXT.allocator)
		if !level_layer_remove_at(index, EXT.allocator) {
			level_layers_free_list(before, EXT.allocator)
			return false
		}
		level_layers_record_change(before, "Delete layer")
		return true
	}

	return false
}

@(private)
level_shortcut_action :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = widget
	if !EXT.built do return
	action := LEVEL_SHORTCUT_ACTION(uintptr(user))
	switch action {
	case .Brush_Radius_Down, .Brush_Radius_Up:
		if LEVEL.sculpt_radius.slider == 0 do return
		old := level_get_slider(LEVEL.sculpt_radius.slider)
		step := max(0.5, old * 0.1)
		delta := action == .Brush_Radius_Up ? step : -step
		level_set_slider(LEVEL.sculpt_radius.slider, clamp(old + delta, 1, 64))
	case .Brush_Strength_Down, .Brush_Strength_Up:
		if LEVEL.sculpt_strength.slider == 0 do return
		old := level_get_slider(LEVEL.sculpt_strength.slider)
		delta := action == .Brush_Strength_Up ? f32(0.05) : f32(-0.05)
		level_set_slider(LEVEL.sculpt_strength.slider, clamp(old + delta, 0.05, 1))
	case .Brush_Tool_Next, .Brush_Tool_Prev:
		index := int(LEVEL.sculpt_tool_active)
		if index < 0 || index >= LEVEL_SCULPT_TOOL_COUNT do index = 0
		step := action == .Brush_Tool_Next ? 1 : LEVEL_SCULPT_TOOL_COUNT - 1
		index = (index + step) % LEVEL_SCULPT_TOOL_COUNT
		LEVEL.sculpt_tool_active = LEVEL_SCULPT_TOOL(index)
	case .Toggle_Grid:
		if LEVEL.terrain_grid == 0 do return
		level_set_checked(LEVEL.terrain_grid, !level_get_checked(LEVEL.terrain_grid))
	case .PCG_Copy_Bounds:
		_ = level_pcg_copy_selected_generators()
	case .PCG_Paste_Bounds:
		_ = level_pcg_paste_clipboard_generators()
	}
}

// level_cancel_action is registered with the editor extension point. Escape
// restores any active terrain/splat stroke snapshot and the pre-drag brush or
// spline state, discarding the captured undo snapshot.
@(private)
level_cancel_action :: proc "c" (user: rawptr) {
	context = runtime.default_context()
	_ = user
	if !EXT.built do return

	if LEVEL.sculpt_undo_before != nil {
		terrain := level_terrain_region_by_id(LEVEL.sculpt_undo_region_id)
		if terrain != nil && terrain.heights != nil &&
		   len(terrain.heights) == len(LEVEL.sculpt_undo_before) {
			copy(terrain.heights, LEVEL.sculpt_undo_before)
			terrain.revision += 1
			level_touch_authoring()
		}
		delete(LEVEL.sculpt_undo_before, EXT.allocator)
		LEVEL.sculpt_undo_before = nil
		LEVEL.sculpt_undo_region_id = 0
		LEVEL.sculpt_stroking = false
		level_log("sculpt: stroke cancelled\n")
	}

	if LEVEL.splat_undo_before != nil {
		terrain := level_terrain_region_by_id(LEVEL.splat_undo_region_id)
		if terrain != nil && terrain.splat.texels != nil &&
		   len(terrain.splat.texels) == len(LEVEL.splat_undo_before) {
			copy(terrain.splat.texels, LEVEL.splat_undo_before)
			terrain.splat.revision += 1
			level_touch_authoring()
		}
		delete(LEVEL.splat_undo_before, EXT.allocator)
		LEVEL.splat_undo_before = nil
		LEVEL.splat_undo_region_id = 0
		LEVEL.splat_stroking = false
		level_log("splat: stroke cancelled\n")
	}

	if LEVEL_DECALS.track_active {
		level_decal_track_cancel()
		level_log("terrain: decal stroke cancelled\n")
	}

	if LEVEL.brush_viewport_dragging || LEVEL.brush_viewport_pending ||
	   len(LEVEL.brush_viewport_start_states) > 0 {
		level_brush_viewport_cancel()
	}

	if LEVEL.brush_handle_dragging || LEVEL.brush_handle_pending ||
	   LEVEL.brush_handle_start_state_valid {
		level_brush_handle_cancel()
	}

	if LEVEL.uv_editor.drag_active || LEVEL.uv_editor.drag_before_valid {
		level_uv_editor_cancel()
	}

	if LEVEL_OPERATOR.active do level_geometry_operator_cancel()

	if LEVEL.brush_gizmo_dragging || len(LEVEL.brush_gizmo_start_states) > 0 {
		restored := false
		for state in LEVEL.brush_gizmo_start_states {
			index := level_brush_index_by_id(state.id)
			if index < 0 do continue
			level_brush_state_apply(&LEVEL_DOC_VALUE.surface.brushes[index], state, EXT.allocator)
			restored = true
		}
		LEVEL.brush_gizmo_dragging = false
		LEVEL.brush_gizmo_elem_active = false
		clear(&LEVEL.brush_gizmo_vertices)
		clear(&LEVEL.brush_gizmo_edges)
		clear(&LEVEL.brush_gizmo_faces)
		clear(&LEVEL.brush_gizmo_face_normals)
		for &state in LEVEL.brush_gizmo_start_states {
			level_brush_state_free(&state, EXT.allocator)
		}
		clear(&LEVEL.brush_gizmo_start_states)
		if restored do level_touch_authoring()
	}

	if LEVEL.spline_gizmo_dragging || LEVEL.spline_gizmo_before_valid {
		if LEVEL.spline_gizmo_before_valid {
			index := level_spline_index_by_id(LEVEL.spline_gizmo_before.id)
			if index >= 0 {
				level_spline_free(&LEVEL_DOC_VALUE.splines[index], EXT.allocator)
				LEVEL_DOC_VALUE.splines[index] = level_spline_clone(
					&LEVEL.spline_gizmo_before, EXT.allocator,
				)
				level_touch_authoring()
			}
			level_spline_free(&LEVEL.spline_gizmo_before, EXT.allocator)
			LEVEL.spline_gizmo_before = {}
			LEVEL.spline_gizmo_before_valid = false
		}
		LEVEL.spline_gizmo_dragging = false
		clear(&LEVEL.spline_gizmo_point_indices)
	}

	if LEVEL.pcg_gizmo_dragging || len(LEVEL.pcg_gizmo_start_generators) > 0 {
		restored := false
		for i in 0 ..< len(LEVEL.pcg_gizmo_start_generators) {
			start := &LEVEL.pcg_gizmo_start_generators[i]
			index := level_pcg_generator_index_by_id(start.id)
			if index < 0 do continue
			level_pcg_generator_free(&LEVEL_DOC_VALUE.generators[index], EXT.allocator)
			LEVEL_DOC_VALUE.generators[index] = level_pcg_generator_clone(start, EXT.allocator)
			restored = true
		}
		LEVEL.pcg_gizmo_dragging = false
		for &start in LEVEL.pcg_gizmo_start_generators {
			level_pcg_generator_free(&start, EXT.allocator)
		}
		clear(&LEVEL.pcg_gizmo_start_generators)
		if restored do level_touch_authoring()
	}

	if LEVEL.hierarchy_drag_pending || LEVEL.hierarchy_dragging {
		level_hierarchy_drag_clear()
	}

	if LEVEL.prefab_gizmo_dragging || LEVEL.prefab_gizmo_before_valid {
		if LEVEL.prefab_gizmo_before_valid {
			before := LEVEL.prefab_gizmo_before
			LEVEL.prefab_gizmo_before = {}
			LEVEL.prefab_gizmo_before_valid = false
			index := level_prefab_instance_index_by_id(before.id)
			if index >= 0 {
				_ = level_prefab_instance_set_transform(
					&LEVEL_DOC_VALUE.prefabs[index], before.transform, nil,
				)
			}
			level_prefab_instance_free(&before, EXT.allocator)
		}
		LEVEL.prefab_gizmo_dragging = false
	}
}
