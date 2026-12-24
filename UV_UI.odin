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
	Fit_Aspect,
	Align,
	Justify_U,
	Justify_V,
	Snap_To_Face,
	Unwrap,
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
	indices := level_uv_selected_face_indices(brush, context.temp_allocator)
	if len(indices) == 0 {
		level_log("uv: select a face first\n", true)
		return
	}

	level_brush_edit_finish()
	before := level_brush_state_capture(brush, EXT.allocator)
	if action == .Unwrap {
		changed, charts := level_uv_partuv_unwrap(brush, indices[:], EXT.allocator)
		if !changed {
			level_brush_state_free(&before, EXT.allocator)
			level_log("uv: unwrap failed\n", true)
			return
		}
		level_brush_edit_commit_undo(brush, before, "Unwrap UVs")
		level_log(
			fmt.tprintf("uv: unwrapped %d face(s) into %d chart(s)\n", len(indices), charts), true,
		)
		return
	}
	changed := false
	for face_index in indices {
		if face_index < 0 || face_index >= len(brush.faces) do continue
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
		case .Fit_UV, .Fit_Aspect:
			loop := brush_face_loop(brush, face^)
			if len(loop) < 3 do continue
			if level_brush_face_uv_fit(face, loop, action == .Fit_Aspect) do changed = true
		case .Align:
			loop := brush_face_loop(brush, face^)
			if level_brush_face_uv_align(brush, face, loop) do changed = true
		case .Justify_U:
			loop := brush_face_loop(brush, face^)
			if level_brush_face_uv_justify(face, loop, 0) do changed = true
		case .Justify_V:
			loop := brush_face_loop(brush, face^)
			if level_brush_face_uv_justify(face, loop, 1) do changed = true
		case .Snap_To_Face:
			loop := brush_face_loop(brush, face^)
			if len(loop) < 3 do continue
			aligned := level_brush_face_uv_align(brush, face, loop)
			fitted := level_brush_face_uv_fit(face, loop, true)
			if aligned || fitted do changed = true
		case .Unwrap:
		}
	}
	if !changed {
		level_brush_state_free(&before, EXT.allocator)
		return
	}
	label := "Edit face UV"
	switch action {
	case .Rotate_Left, .Rotate_Right: label = "Rotate face UV"
	case .Flip_U, .Flip_V: label = "Flip face UV"
	case .Fit_UV: label = "Fit face UV"
	case .Fit_Aspect: label = "Fit face UV (aspect)"
	case .Align: label = "Align face UV"
	case .Justify_U, .Justify_V: label = "Justify face UV"
	case .Snap_To_Face: label = "Snap face UV to face"
	case .Unwrap: label = "Unwrap UVs"
	}
	level_brush_edit_commit_undo(brush, before, label)
	level_log(fmt.tprintf("uv: %s on %d face(s)\n", label, len(indices)), true)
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
