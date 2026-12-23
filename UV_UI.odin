// Inspector UV tab and Trenchbroom-style UV transform actions.
package BF_Editor_Level

import "base:runtime"
import "core:fmt"
import "core:math"

import CoreEditor "../../Core/Editor"
import CoreUI "../../Core/UI"

LEVEL_UV_ACTION :: enum u8 {
	Rotate_Left,
	Rotate_Right,
	Flip_U,
	Flip_V,
	Fit_UV,
}


@(private)
level_uv_action_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = widget
	if !EXT.built do return
	brush, has_brush := level_brush_edit_single_brush()
	if !has_brush {
		level_log("uv: select one primitive first\n", true)
		return
	}
	action := LEVEL_UV_ACTION(uintptr(user))
	ids := make([dynamic]u32, 0, max(1, len(LEVEL.brush_elem_faces)), context.temp_allocator)
	if len(LEVEL.brush_elem_faces) > 0 {
		for id in LEVEL.brush_elem_faces do append(&ids, id)
	} else if LEVEL.brush_face_fields.face_id != 0 {
		append(&ids, LEVEL.brush_face_fields.face_id)
	}
	if len(ids) == 0 {
		level_log("uv: select a face first\n", true)
		return
	}

	level_brush_edit_finish()
	before := level_brush_state_capture(brush, EXT.allocator)
	changed := false
	for id in ids {
		face_index := level_brush_face_index_by_id(brush, id)
		if face_index < 0 do continue
		face := &brush.faces[face_index]
		switch action {
		case .Rotate_Left:
			face.uv_rotation += math.PI * 0.5
			changed = true
		case .Rotate_Right:
			face.uv_rotation -= math.PI * 0.5
			changed = true
		case .Flip_U:
			face.uv_scale[0] = -face.uv_scale[0]
			changed = true
		case .Flip_V:
			face.uv_scale[1] = -face.uv_scale[1]
			changed = true
		case .Fit_UV:
			loop := brush_face_loop(brush, face^)
			if len(loop) < 3 do continue
			c := math.cos(face.uv_rotation)
			s := math.sin(face.uv_rotation)
			min_u := f32(1e30)
			max_u := f32(-1e30)
			min_v := f32(1e30)
			max_v := f32(-1e30)
			for point in loop {
				u := brush_dot3(face.uv_u, point)
				v := brush_dot3(face.uv_v, point)
				ru := u * c - v * s
				rv := u * s + v * c
				min_u = min(min_u, ru)
				max_u = max(max_u, ru)
				min_v = min(min_v, rv)
				max_v = max(max_v, rv)
			}
			span_u := max_u - min_u
			span_v := max_v - min_v
			if !(span_u > 1e-5) || !(span_v > 1e-5) do continue
			face.uv_scale = {1 / span_u, 1 / span_v}
			face.uv_offset = {-min_u / span_u, -min_v / span_v}
			changed = true
		}
	}
	if !changed {
		level_brush_state_free(&before, EXT.allocator)
		return
	}
	label := "Rotate face UV"
	switch action {
	case .Flip_U, .Flip_V: label = "Flip face UV"
	case .Fit_UV: label = "Fit face UV"
	case .Rotate_Left, .Rotate_Right:
	}
	level_brush_edit_commit_undo(brush, before, label)
	level_log(fmt.tprintf("uv: %s on %d face(s)\n", label, len(ids)), true)
}

@(private)
level_select_inspector_tab :: proc(key: string) -> bool {
	ep := EXT.ep
	if ep == nil || ep.api_version < 26 || ep.select_tool_tab == nil do return false
	return ep.select_tool_tab(
		ep.instance, CoreEditor.editor_string("inspector"), CoreEditor.editor_string(key),
	)
}

@(private)
level_select_uv_inspector :: proc() {
	_ = level_select_inspector_tab("level_uv")
}

@(private)
level_select_socket_inspector :: proc() {
	_ = level_select_inspector_tab("level_socket")
}

@(private)
level_build_uv_page :: proc "c" (
	user: rawptr,
	panel: u64,
	ui_ctx: rawptr,
	widgets: ^CoreUI.UI_Widget_Service,
) {
	context = runtime.default_context()
	_ = user
	EXT.ui_ctx = ui_ctx
	EXT.widgets = widgets
	level_shared_init()
	LEVEL.uv_page = panel
	if !level_build_column(
		panel, "level.uv.scroll", 0,
		&LEVEL.uv_scroll, &LEVEL.uv_column, "level.uv.column",
	) {
		return
	}
	level_build_uv_panel(LEVEL.uv_column)
	level_modes_gate()
}
