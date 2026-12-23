// Interactive 2D UV editor and material drop targeting for the UV inspector tab.
// The canvas shows the selected face's texture tiled in UV space with its UV
// polygon and TrenchBroom-style origin/axis/rotation handles.
package BF_Editor_Level

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:strings"

import CoreEditor "../../Core/Editor"
import CoreUI "../../Core/UI"
import mth "../../Core/BF_Math"
import formats "../../Shared/Asset_Formats"

@(private)
LEVEL_UV_VIEW_MIN :: f32(-1)

@(private)
LEVEL_UV_VIEW_SPAN :: f32(3)

@(private)
LEVEL_UV_SNAP_STEP :: f32(1.0 / 16.0)

@(private)
LEVEL_UV_PREVIEW_MAX :: 256

@(private)
LEVEL_UV_DRAG_MODE :: enum u8 {
	None,
	Translate,
	Scale_U,
	Scale_V,
	Rotate,
}

@(private)
LEVEL_UV_FACE_ORIG :: struct {
	index:       int,
	uv_scale:    [2]f32,
	uv_offset:   [2]f32,
	uv_rotation: f32,
}

@(private)
LEVEL_UV_EDITOR :: struct {
	canvas: u64,
	snap:   u64,

	texture:          u32,
	texture_source:   string, // owned; currently loaded texture source
	texture_material: string, // owned; material the texture was resolved for

	drag_active:       bool,
	drag_mode:         LEVEL_UV_DRAG_MODE,
	drag_start_uv:     [2]f32,
	drag_axis:         [2]f32,
	drag_active_index: int,
	drag_before:       LEVEL_BRUSH_STATE,
	drag_before_valid: bool,
	drag_changed:      bool,
	drag_faces:        [dynamic]int,
	drag_orig:         [dynamic]LEVEL_UV_FACE_ORIG,

	drop_valid:    bool,
	drop_brush_id: CoreEditor.Level_Object_ID,
	drop_face_id:  u32,
}

@(private)
level_uv_canvas_square :: proc(rect: [4]f32) -> (x0, y0, side: f32) {
	pad := f32(6)
	side = min(rect[2], rect[3]) - pad * 2
	if side < 16 do side = 16
	x0 = rect[0] + (rect[2] - side) * 0.5
	y0 = rect[1] + (rect[3] - side) * 0.5
	return
}

@(private)
level_uv_to_screen :: proc(square: [4]f32, uv: [2]f32) -> [2]f32 {
	u := (uv[0] - LEVEL_UV_VIEW_MIN) / LEVEL_UV_VIEW_SPAN
	v := (uv[1] - LEVEL_UV_VIEW_MIN) / LEVEL_UV_VIEW_SPAN
	return {square[0] + u * square[2], square[1] + (1 - v) * square[3]}
}

@(private)
level_uv_from_screen :: proc(square: [4]f32, px: [2]f32) -> [2]f32 {
	u := (px[0] - square[0]) / square[2] * LEVEL_UV_VIEW_SPAN + LEVEL_UV_VIEW_MIN
	v := (1 - (px[1] - square[1]) / square[3]) * LEVEL_UV_VIEW_SPAN + LEVEL_UV_VIEW_MIN
	return {u, v}
}

@(private)
level_uv_dist_sq :: proc(a, b: [2]f32) -> f32 {
	dx := a[0] - b[0]
	dy := a[1] - b[1]
	return dx * dx + dy * dy
}

@(private)
level_uv_axes_dir :: proc(scale: [2]f32, rotation: f32) -> (u_dir, v_dir: [2]f32) {
	c := math.cos(rotation)
	s := math.sin(rotation)
	u_dir = {c * scale[0], s * scale[1]}
	v_dir = {-s * scale[0], c * scale[1]}
	return
}

@(private)
level_uv_dir_to_screen :: proc(square: [4]f32, dir_uv, fallback: [2]f32) -> [2]f32 {
	dx := dir_uv[0] / LEVEL_UV_VIEW_SPAN * square[2]
	dy := -dir_uv[1] / LEVEL_UV_VIEW_SPAN * square[3]
	length := math.sqrt(dx * dx + dy * dy)
	if length <= 1e-6 do return fallback
	return {dx / length, dy / length}
}

@(private)
level_uv_snap_enabled :: proc() -> bool {
	e := &LEVEL.uv_editor
	return e.snap != 0 && level_get_checked(e.snap)
}

@(private)
level_uv_single_brush :: proc() -> (brush: ^LEVEL_BRUSH, ok: bool) {
	if len(LEVEL.selected_brush_ids) != 1 do return nil, false
	index := level_brush_index_by_id(LEVEL.selected_brush_ids[0])
	if index < 0 do return nil, false
	return &LEVEL_DOC_VALUE.surface.brushes[index], true
}

@(private)
level_uv_active_face_index :: proc(brush: ^LEVEL_BRUSH) -> int {
	if brush == nil || len(brush.faces) == 0 do return -1
	if id := LEVEL.brush_face_fields.face_id; id != 0 {
		if index := level_brush_face_index_by_id(brush, id); index >= 0 do return index
	}
	if len(LEVEL.brush_elem_faces) > 0 {
		id := LEVEL.brush_elem_faces[len(LEVEL.brush_elem_faces) - 1]
		if index := level_brush_face_index_by_id(brush, id); index >= 0 do return index
	}
	return 0
}

@(private)
level_uv_selected_face_indices :: proc(
	brush: ^LEVEL_BRUSH,
	allocator := context.temp_allocator,
) -> [dynamic]int {
	out := make([dynamic]int, 0, max(1, len(LEVEL.brush_elem_faces)), allocator)
	if brush == nil || len(brush.faces) == 0 do return out
	if len(LEVEL.brush_elem_faces) > 0 {
		for id in LEVEL.brush_elem_faces {
			index := level_brush_face_index_by_id(brush, id)
			if index < 0 do continue
			seen := false
			for existing in out do if existing == index do seen = true
			if !seen do append(&out, index)
		}
	} else if id := LEVEL.brush_face_fields.face_id; id != 0 {
		if index := level_brush_face_index_by_id(brush, id); index >= 0 do append(&out, index)
	}
	if len(out) == 0 {
		index := level_uv_active_face_index(brush)
		if index >= 0 do append(&out, index)
	}
	return out
}

// level_uv_face_rotated_bounds returns the face bounds before scale and offset,
// in the face's rotated UV axes. Fit and justify use these so a face with a
// non-zero rotation still fills the 0..1 square.
@(private)
level_uv_face_rotated_bounds :: proc(
	face: LEVEL_BRUSH_FACE,
	loop: [][3]f32,
) -> (min_u, max_u, min_v, max_v: f32) {
	min_u = 1e30
	max_u = -1e30
	min_v = 1e30
	max_v = -1e30
	c := math.cos(face.uv_rotation)
	s := math.sin(face.uv_rotation)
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
	return
}

@(private)
level_brush_face_uv_fit :: proc(
	face: ^LEVEL_BRUSH_FACE,
	loop: [][3]f32,
	keep_aspect: bool,
) -> bool {
	if face == nil || len(loop) < 3 do return false
	min_u, max_u, min_v, max_v := level_uv_face_rotated_bounds(face^, loop)
	span_u := max_u - min_u
	span_v := max_v - min_v
	if !(span_u > 1e-5) || !(span_v > 1e-5) do return false
	if keep_aspect {
		scale := min(1.0 / span_u, 1.0 / span_v)
		face.uv_scale = {scale, scale}
		face.uv_offset = {-min_u * scale, -min_v * scale}
		return true
	}
	sx := 1.0 / span_u
	sy := 1.0 / span_v
	face.uv_scale = {sx, sy}
	face.uv_offset = {-min_u * sx, -min_v * sy}
	return true
}

@(private)
level_brush_face_uv_justify :: proc(
	face: ^LEVEL_BRUSH_FACE,
	loop: [][3]f32,
	axis: int,
) -> bool {
	if face == nil || len(loop) < 3 || axis < 0 || axis > 1 do return false
	min_u, _, min_v, _ := level_uv_face_rotated_bounds(face^, loop)
	if axis == 0 {
		face.uv_offset[0] = -min_u * face.uv_scale[0]
	} else {
		face.uv_offset[1] = -min_v * face.uv_scale[1]
	}
	return true
}

// level_brush_face_uv_align rotates the face's planar UV axes so U follows the
// face's longest edge, keeping the texture centred on the face.
@(private)
level_brush_face_uv_align :: proc(
	brush: ^LEVEL_BRUSH,
	face: ^LEVEL_BRUSH_FACE,
	loop: [][3]f32,
) -> bool {
	if brush == nil || face == nil || len(loop) < 3 do return false
	plane, plane_ok := brush_face_local_plane(brush, face^)
	if !plane_ok do return false
	normal := mth.vec3_norm(plane.normal)

	best_len := f32(0)
	best_dir := [3]f32{}
	for i in 0 ..< len(loop) {
		a := loop[i]
		b := loop[(i + 1) % len(loop)]
		edge := [3]f32{b[0] - a[0], b[1] - a[1], b[2] - a[2]}
		length := math.sqrt(brush_dot3(edge, edge))
		if length > best_len {
			best_len = length
			best_dir = edge
		}
	}
	if !(best_len > 1e-5) do return false
	u := [3]f32{best_dir[0] / best_len, best_dir[1] / best_len, best_dir[2] / best_len}
	v := mth.vec3_norm(mth.vec3_cross(normal, u))

	centroid := [3]f32{}
	for point in loop {
		centroid[0] += point[0]
		centroid[1] += point[1]
		centroid[2] += point[2]
	}
	inv := 1.0 / f32(len(loop))
	centroid[0] *= inv
	centroid[1] *= inv
	centroid[2] *= inv
	old_uv := level_brush_face_uv(face^, centroid)

	face.uv_u = u
	face.uv_v = v
	face.uv_rotation = 0
	face.uv_offset = {
		old_uv[0] - brush_dot3(u, centroid) * face.uv_scale[0],
		old_uv[1] - brush_dot3(v, centroid) * face.uv_scale[1],
	}
	return true
}

@(private)
level_uv_drag_apply :: proc(
	face: ^LEVEL_BRUSH_FACE,
	orig: LEVEL_UV_FACE_ORIG,
	mode: LEVEL_UV_DRAG_MODE,
	start_uv, cur_uv: [2]f32,
	axis: [2]f32,
	snap: bool,
) -> bool {
	if face == nil do return false
	face.uv_scale = orig.uv_scale
	face.uv_offset = orig.uv_offset
	face.uv_rotation = orig.uv_rotation
	switch mode {
	case .None:
		return false
	case .Translate:
		delta := [2]f32{cur_uv[0] - start_uv[0], cur_uv[1] - start_uv[1]}
		if snap {
			delta = {
				math.round(delta[0] / LEVEL_UV_SNAP_STEP) * LEVEL_UV_SNAP_STEP,
				math.round(delta[1] / LEVEL_UV_SNAP_STEP) * LEVEL_UV_SNAP_STEP,
			}
		}
		face.uv_offset = {orig.uv_offset[0] + delta[0], orig.uv_offset[1] + delta[1]}
	case .Scale_U, .Scale_V:
		axis_index := mode == .Scale_U ? 0 : 1
		start_proj := start_uv[0] * axis[0] + start_uv[1] * axis[1]
		cur_proj := cur_uv[0] * axis[0] + cur_uv[1] * axis[1]
		factor := f32(1)
		if abs(start_proj) > 1e-4 {
			factor = cur_proj / start_proj
		} else {
			start_len := math.sqrt(start_uv[0] * start_uv[0] + start_uv[1] * start_uv[1])
			cur_len := math.sqrt(cur_uv[0] * cur_uv[0] + cur_uv[1] * cur_uv[1])
			if start_len > 1e-4 do factor = cur_len / start_len
		}
		if factor == 0 do return false
		if abs(factor) < 0.01 do factor = factor < 0 ? -0.01 : 0.01
		if snap {
			target := orig.uv_scale[axis_index] * factor
			target = math.round(target / LEVEL_UV_SNAP_STEP) * LEVEL_UV_SNAP_STEP
			if abs(target) < LEVEL_UV_SNAP_STEP {
				target = target < 0 ? -LEVEL_UV_SNAP_STEP : LEVEL_UV_SNAP_STEP
			}
			if abs(orig.uv_scale[axis_index]) > 1e-6 {
				factor = target / orig.uv_scale[axis_index]
			}
		}
		face.uv_scale[axis_index] = orig.uv_scale[axis_index] * factor
		face.uv_offset[axis_index] = orig.uv_offset[axis_index] * factor
	case .Rotate:
		start_angle := math.atan2(start_uv[1], start_uv[0])
		cur_angle := math.atan2(cur_uv[1], cur_uv[0])
		delta := cur_angle - start_angle
		for delta > math.PI do delta -= 2 * math.PI
		for delta < -math.PI do delta += 2 * math.PI
		if snap {
			step := f32(math.PI / 12)
			delta = math.round_f32(delta / step) * step
		}
		face.uv_rotation = orig.uv_rotation + delta
	}
	return face.uv_scale != orig.uv_scale ||
		face.uv_offset != orig.uv_offset ||
		face.uv_rotation != orig.uv_rotation
}

@(private)
level_uv_drag_begin :: proc(
	square: [4]f32,
	pointer, ptr_uv: [2]f32,
	mods: u32,
) {
	e := &LEVEL.uv_editor
	brush, has_brush := level_uv_single_brush()
	if !has_brush || len(brush.faces) == 0 do return
	active_index := level_uv_active_face_index(brush)
	if active_index < 0 do return

	face := brush.faces[active_index]
	origin_screen := level_uv_to_screen(square, {0, 0})
	origin_dist := math.sqrt(level_uv_dist_sq(pointer, origin_screen))
	mode: LEVEL_UV_DRAG_MODE = .Translate
	ctrl := (mods & CoreUI.UI_MOD_CTRL) != 0
	if ctrl {
		if origin_dist > 1e-4 do mode = .Rotate
	} else if origin_dist >= 16 && origin_dist <= 28 {
		mode = .Rotate
	} else {
		u_dir, v_dir := level_uv_axes_dir(face.uv_scale, face.uv_rotation)
		u_screen := level_uv_dir_to_screen(square, u_dir, {1, 0})
		v_screen := level_uv_dir_to_screen(square, v_dir, {0, -1})
		u_handle := [2]f32{origin_screen[0] + u_screen[0] * 60, origin_screen[1] + u_screen[1] * 60}
		v_handle := [2]f32{origin_screen[0] + v_screen[0] * 60, origin_screen[1] + v_screen[1] * 60}
		if level_uv_dist_sq(pointer, u_handle) <= 100 {
			mode = .Scale_U
		} else if level_uv_dist_sq(pointer, v_handle) <= 100 {
			mode = .Scale_V
		}
	}

	level_brush_edit_finish()
	brush, has_brush = level_uv_single_brush()
	if !has_brush || len(brush.faces) == 0 do return
	active_index = level_uv_active_face_index(brush)
	if active_index < 0 do return

	if e.drag_faces == nil do e.drag_faces = make([dynamic]int, 0, 4, EXT.allocator)
	if e.drag_orig == nil do e.drag_orig = make([dynamic]LEVEL_UV_FACE_ORIG, 0, 4, EXT.allocator)
	clear(&e.drag_faces)
	clear(&e.drag_orig)

	indices := level_uv_selected_face_indices(brush, context.temp_allocator)
	for index in indices {
		if index < 0 || index >= len(brush.faces) do continue
		append(&e.drag_faces, index)
		f := brush.faces[index]
		append(&e.drag_orig, LEVEL_UV_FACE_ORIG {
			index       = index,
			uv_scale    = f.uv_scale,
			uv_offset   = f.uv_offset,
			uv_rotation = f.uv_rotation,
		})
	}
	if len(e.drag_orig) == 0 {
		f := brush.faces[active_index]
		append(&e.drag_faces, active_index)
		append(&e.drag_orig, LEVEL_UV_FACE_ORIG {
			index       = active_index,
			uv_scale    = f.uv_scale,
			uv_offset   = f.uv_offset,
			uv_rotation = f.uv_rotation,
		})
	}

	e.drag_before = level_brush_state_capture(brush, EXT.allocator)
	e.drag_before_valid = true
	e.drag_active = true
	e.drag_mode = mode
	e.drag_start_uv = ptr_uv
	e.drag_active_index = active_index
	e.drag_axis = {1, 0}
	e.drag_changed = false
	for orig in e.drag_orig {
		if orig.index != active_index do continue
		u_dir, v_dir := level_uv_axes_dir(orig.uv_scale, orig.uv_rotation)
		dir := mode == .Scale_V ? v_dir : u_dir
		length := math.sqrt(dir[0] * dir[0] + dir[1] * dir[1])
		if length > 1e-6 {
			e.drag_axis = {dir[0] / length, dir[1] / length}
		} else {
			e.drag_axis = mode == .Scale_V ? {0, 1} : {1, 0}
		}
		break
	}
	level_uv_drop_hover_clear()
}

@(private)
level_uv_drag_finish :: proc() {
	e := &LEVEL.uv_editor
	label := "Edit face UV"
	switch e.drag_mode {
	case .Translate: label = "Move face UV"
	case .Scale_U, .Scale_V: label = "Scale face UV"
	case .Rotate: label = "Rotate face UV"
	case .None:
	}
	if e.drag_before_valid {
		index := level_brush_index_by_id(e.drag_before.id)
		if index >= 0 {
			brush := &LEVEL_DOC_VALUE.surface.brushes[index]
			after := level_brush_state_capture(brush, EXT.allocator)
			changed := !level_brush_state_equal(e.drag_before, after)
			level_brush_state_free(&after, EXT.allocator)
			if changed {
				level_brush_edit_commit_undo(brush, e.drag_before, label)
			} else {
				level_brush_state_free(&e.drag_before, EXT.allocator)
			}
		} else {
			level_brush_state_free(&e.drag_before, EXT.allocator)
		}
		e.drag_before = {}
		e.drag_before_valid = false
	}
	e.drag_active = false
	e.drag_mode = .None
	e.drag_active_index = -1
	e.drag_changed = false
	clear(&e.drag_faces)
	clear(&e.drag_orig)
}

@(private)
level_uv_editor_cancel :: proc() {
	e := &LEVEL.uv_editor
	if !e.drag_active && !e.drag_before_valid do return
	if e.drag_before_valid {
		index := level_brush_index_by_id(e.drag_before.id)
		if index >= 0 {
			level_brush_state_apply(
				&LEVEL_DOC_VALUE.surface.brushes[index], e.drag_before, EXT.allocator,
			)
			level_touch_authoring()
		}
		level_brush_state_free(&e.drag_before, EXT.allocator)
		e.drag_before = {}
		e.drag_before_valid = false
	}
	e.drag_active = false
	e.drag_mode = .None
	e.drag_active_index = -1
	e.drag_changed = false
	clear(&e.drag_faces)
	clear(&e.drag_orig)
}

@(private)
level_uv_editor_step :: proc() {
	e := &LEVEL.uv_editor
	if e.canvas == 0 do return
	w := EXT.widgets
	if w == nil || EXT.ui_ctx == nil || w.pointer_state == nil || w.get_rect == nil do return
	ptr := w.pointer_state(w.instance, EXT.ui_ctx)
	if !ptr.known {
		if e.drag_active do level_uv_editor_cancel()
		return
	}
	if e.drag_active {
		if ptr.released || (!ptr.down && !ptr.pressed) {
			level_uv_drag_finish()
			return
		}
		rect: [4]f32
		if !w.get_rect(w.instance, EXT.ui_ctx, e.canvas, &rect[0]) {
			level_uv_editor_cancel()
			return
		}
		x0, y0, side := level_uv_canvas_square(rect)
		square := [4]f32{x0, y0, side, side}
		cur_uv := level_uv_from_screen(square, {ptr.x, ptr.y})
		index := level_brush_index_by_id(e.drag_before.id)
		if index < 0 {
			level_uv_editor_cancel()
			return
		}
		brush := &LEVEL_DOC_VALUE.surface.brushes[index]
		snap := level_uv_snap_enabled()
		changed := false
		for orig in e.drag_orig {
			if orig.index < 0 || orig.index >= len(brush.faces) do continue
			face := &brush.faces[orig.index]
			if level_uv_drag_apply(
				face, orig, e.drag_mode, e.drag_start_uv, cur_uv, e.drag_axis, snap,
			) {
				changed = true
			}
		}
		if changed {
			e.drag_changed = true
			level_touch_authoring()
		}
		return
	}
	if !ptr.pressed || ptr.right_pressed do return
	rect: [4]f32
	if !w.get_rect(w.instance, EXT.ui_ctx, e.canvas, &rect[0]) do return
	if ptr.x < rect[0] || ptr.x > rect[0] + rect[2] ||
	   ptr.y < rect[1] || ptr.y > rect[1] + rect[3] {
		return
	}
	x0, y0, side := level_uv_canvas_square(rect)
	square := [4]f32{x0, y0, side, side}
	ptr_uv := level_uv_from_screen(square, {ptr.x, ptr.y})
	level_uv_drag_begin(square, {ptr.x, ptr.y}, ptr_uv, ptr.mods)
}

@(private)
level_uv_editor_pointer_in_canvas :: proc(x, y: f32) -> bool {
	e := &LEVEL.uv_editor
	if e.canvas == 0 do return false
	rect, ok := level_rect(e.canvas)
	if !ok || rect[2] <= 0 || rect[3] <= 0 do return false
	return x >= rect[0] && x <= rect[0] + rect[2] && y >= rect[1] && y <= rect[1] + rect[3]
}

// level_uv_texture_source_for_material resolves a face material to the base
// colour texture shown behind the UV grid. A direct .btex material is used as
// is so standalone textures also preview.
@(private)
level_uv_texture_source_for_material :: proc(material: string) -> (source: string, ok: bool) {
	if len(material) == 0 do return "", false
	ext := strings.to_lower(filepath.ext(material), context.temp_allocator)
	if ext == ".btex" do return material, true

	root, root_ok := level_asset_output_root(context.temp_allocator)
	if !root_ok do return "", false
	path, join_err := filepath.join({root, "materials", "materials.bmat"}, context.temp_allocator)
	if join_err != nil do return "", false
	data, read_err := os.read_entire_file(path, context.temp_allocator)
	if read_err != nil do return "", false
	view, parsed := formats.bmat_view_parse(data, context.temp_allocator)
	if !parsed do return "", false
	defer formats.bmat_view_destroy(&view)
	for &mat in view.materials {
		if formats.bmat_material_name(&view, &mat) != material do continue
		for slot in 0 ..< formats.BMAT_SLOT_COUNT {
			src := formats.bmat_texture_source(&view, &mat, slot)
			if len(src) > 0 do return strings.clone(src, context.temp_allocator), true
		}
	}
	return "", false
}

@(private)
level_uv_load_texture :: proc(source: string) -> u32 {
	abs := level_material_texture_absolute(source)
	if len(abs) == 0 do return CoreUI.UI_ICON_NONE
	defer delete(abs, EXT.allocator)
	data, read_err := os.read_entire_file(abs, EXT.allocator)
	if read_err != nil do return CoreUI.UI_ICON_NONE
	defer delete(data, EXT.allocator)
	view, parsed := formats.btex_view_parse(data, EXT.allocator)
	if !parsed do return CoreUI.UI_ICON_NONE
	defer formats.btex_view_destroy(&view)
	pixels, width, height, decoded := formats.btex_decode_thumbnail(
		&view, LEVEL_UV_PREVIEW_MAX, EXT.allocator,
	)
	if !decoded do return CoreUI.UI_ICON_NONE
	defer delete(pixels, EXT.allocator)
	return level_create_texture(pixels, i32(width), i32(height))
}

@(private)
level_uv_editor_sync :: proc() {
	e := &LEVEL.uv_editor
	if e.canvas == 0 do return
	material := ""
	if brush, ok := level_uv_single_brush(); ok {
		index := level_uv_active_face_index(brush)
		if index >= 0 {
			face := brush.faces[index]
			material = len(face.material) > 0 ? face.material : brush.texture
		} else {
			material = brush.texture
		}
	}
	if e.texture_material == material do return
	level_string_own(&e.texture_material, material, EXT.allocator)
	source, source_ok := level_uv_texture_source_for_material(material)
	if !source_ok do source = ""
	if e.texture_source == source do return
	if e.texture != CoreUI.UI_ICON_NONE {
		level_destroy_texture(e.texture)
		e.texture = CoreUI.UI_ICON_NONE
	}
	level_string_own(&e.texture_source, source, EXT.allocator)
	if len(source) > 0 do e.texture = level_uv_load_texture(source)
}

@(private)
level_uv_editor_free :: proc() {
	e := &LEVEL.uv_editor
	level_uv_editor_cancel()
	if e.texture != CoreUI.UI_ICON_NONE {
		level_destroy_texture(e.texture)
		e.texture = CoreUI.UI_ICON_NONE
	}
	level_string_own(&e.texture_source, "", EXT.allocator)
	level_string_own(&e.texture_material, "", EXT.allocator)
	delete(e.drag_faces)
	delete(e.drag_orig)
	e.drag_faces = nil
	e.drag_orig = nil
	e.canvas = 0
	e.snap = 0
}

@(private)
level_uv_canvas_paint :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	w := EXT.widgets
	if w == nil || EXT.ui_ctx == nil || widget == 0 do return
	if w.get_rect == nil || w.canvas_add_rect == nil || w.canvas_add_line == nil ||
	   w.canvas_add_circle == nil || w.canvas_add_text == nil || w.canvas_add_texture == nil {
		return
	}
	rect: [4]f32
	if !w.get_rect(w.instance, EXT.ui_ctx, widget, &rect[0]) do return
	if rect[2] <= 32 || rect[3] <= 32 do return

	x0, y0, side := level_uv_canvas_square(rect)
	square := [4]f32{x0, y0, side, side}
	e := &LEVEL.uv_editor

	// Background plate and checker when no texture is available.
	w.canvas_add_rect(
		w.instance, EXT.ui_ctx, widget, {square[0], square[1]}, {square[2], square[3]},
		{0.05, 0.06, 0.08, 1},
	)
	if e.texture != CoreUI.UI_ICON_NONE {
		for ty in -1 ..< 2 {
			for tx in -1 ..< 2 {
				top_left := level_uv_to_screen(square, {f32(tx), f32(ty + 1)})
				bottom_right := level_uv_to_screen(square, {f32(tx + 1), f32(ty)})
				w.canvas_add_texture(
					w.instance, EXT.ui_ctx, widget,
					top_left, {bottom_right[0] - top_left[0], bottom_right[1] - top_left[1]},
					e.texture, {1, 1, 1, 1},
				)
			}
		}
	} else {
		checker := 8
		cell := square[2] / f32(checker)
		for cy in 0 ..< checker {
			for cx in 0 ..< checker {
				if ((cx + cy) & 1) == 0 do continue
				w.canvas_add_rect(
					w.instance, EXT.ui_ctx, widget,
					{square[0] + f32(cx) * cell, square[1] + f32(cy) * cell},
					{cell, cell}, {0.09, 0.10, 0.12, 1},
				)
			}
		}
	}

	// UV grid: integer tile edges with the 0..1 tile highlighted.
	for k in -1 ..= 2 {
		colour := (k == 0 || k == 1) ? [4]f32{0.45, 0.50, 0.58, 1} : [4]f32{0.22, 0.25, 0.30, 1}
		a := level_uv_to_screen(square, {f32(k), LEVEL_UV_VIEW_MIN})
		b := level_uv_to_screen(square, {f32(k), LEVEL_UV_VIEW_MIN + LEVEL_UV_VIEW_SPAN})
		w.canvas_add_line(w.instance, EXT.ui_ctx, widget, a, b, colour)
		a = level_uv_to_screen(square, {LEVEL_UV_VIEW_MIN, f32(k)})
		b = level_uv_to_screen(square, {LEVEL_UV_VIEW_MIN + LEVEL_UV_VIEW_SPAN, f32(k)})
		w.canvas_add_line(w.instance, EXT.ui_ctx, widget, a, b, colour)
	}

	brush, has_brush := level_uv_single_brush()
	if !has_brush || len(brush.faces) == 0 {
		label := "Select a brush face"
		w.canvas_add_text(
			w.instance, EXT.ui_ctx, widget,
			{square[0] + square[2] * 0.5 - 58, square[1] + square[3] * 0.5 - 6},
			raw_data(label), u32(len(label)), {0.62, 0.68, 0.78, 1},
		)
		return
	}

	active_index := level_uv_active_face_index(brush)
	indices := level_uv_selected_face_indices(brush, context.temp_allocator)
	for index in indices {
		if index < 0 || index >= len(brush.faces) do continue
		face := brush.faces[index]
		loop := brush_face_loop(brush, face)
		if len(loop) < 3 do continue
		active := index == active_index
		colour := active ? [4]f32{1.0, 0.72, 0.25, 1} : [4]f32{0.35, 0.85, 1.0, 1}
		previous := level_brush_face_uv(face, loop[len(loop) - 1])
		for point in loop {
			current := level_brush_face_uv(face, point)
			a := level_uv_to_screen(square, previous)
			b := level_uv_to_screen(square, current)
			w.canvas_add_line(w.instance, EXT.ui_ctx, widget, a, b, colour)
			w.canvas_add_circle(
				w.instance, EXT.ui_ctx, widget, {b[0] - 2.5, b[1] - 2.5}, {5, 5}, colour,
			)
			previous = current
		}
	}

	if active_index < 0 || active_index >= len(brush.faces) do return
	active_face := brush.faces[active_index]
	u_dir, v_dir := level_uv_axes_dir(active_face.uv_scale, active_face.uv_rotation)
	u_screen := level_uv_dir_to_screen(square, u_dir, {1, 0})
	v_screen := level_uv_dir_to_screen(square, v_dir, {0, -1})
	origin := level_uv_to_screen(square, {0, 0})
	u_handle := [2]f32{origin[0] + u_screen[0] * 60, origin[1] + u_screen[1] * 60}
	v_handle := [2]f32{origin[0] + v_screen[0] * 60, origin[1] + v_screen[1] * 60}

	// Rotation ring around the material origin.
	ring_radius := f32(22)
	ring_colour := [4]f32{0.90, 0.74, 0.22, 1}
	segments := 24
	previous_ring := [2]f32{}
	for i in 0 ..< segments {
		angle := 2 * math.PI * f32(i) / f32(segments)
		point := [2]f32 {
			origin[0] + math.cos(angle) * ring_radius,
			origin[1] + math.sin(angle) * ring_radius,
		}
		if i > 0 {
			w.canvas_add_line(w.instance, EXT.ui_ctx, widget, previous_ring, point, ring_colour)
		}
		previous_ring = point
	}
	w.canvas_add_line(w.instance, EXT.ui_ctx, widget, previous_ring, {
		origin[0] + ring_radius, origin[1],
	}, ring_colour)

	w.canvas_add_line(w.instance, EXT.ui_ctx, widget, origin, u_handle, {1.0, 0.30, 0.30, 1})
	w.canvas_add_line(w.instance, EXT.ui_ctx, widget, origin, v_handle, {0.30, 1.0, 0.40, 1})
	w.canvas_add_circle(
		w.instance, EXT.ui_ctx, widget, {origin[0] - 4, origin[1] - 4}, {8, 8},
		{1.0, 0.85, 0.25, 1},
	)
	w.canvas_add_circle(
		w.instance, EXT.ui_ctx, widget, {u_handle[0] - 5, u_handle[1] - 5}, {10, 10},
		{1.0, 0.30, 0.30, 1},
	)
	w.canvas_add_circle(
		w.instance, EXT.ui_ctx, widget, {v_handle[0] - 5, v_handle[1] - 5}, {10, 10},
		{0.30, 1.0, 0.40, 1},
	)

	// UV axes at the face centroid show the orientation of the mapping.
	loop := brush_face_loop(brush, active_face)
	if len(loop) >= 3 {
		centroid_uv := [2]f32{}
		for point in loop {
			uv := level_brush_face_uv(active_face, point)
			centroid_uv[0] += uv[0]
			centroid_uv[1] += uv[1]
		}
		centroid_uv[0] /= f32(len(loop))
		centroid_uv[1] /= f32(len(loop))
		center := level_uv_to_screen(square, centroid_uv)
		w.canvas_add_line(
			w.instance, EXT.ui_ctx, widget, center,
			{center[0] + u_screen[0] * 24, center[1] + u_screen[1] * 24},
			{1.0, 0.30, 0.30, 1},
		)
		w.canvas_add_line(
			w.instance, EXT.ui_ctx, widget, center,
			{center[0] + v_screen[0] * 24, center[1] + v_screen[1] * 24},
			{0.30, 1.0, 0.40, 1},
		)
	}
}

// === Material drag and drop ===

@(private)
LEVEL_UV_DROP_TARGET :: struct {
	brush_id:    CoreEditor.Level_Object_ID,
	face_id:     u32,
	whole_brush: bool,
	ok:          bool,
}

@(private)
level_uv_asset_is_material_or_texture :: proc(source: string) -> bool {
	ext := strings.to_lower(filepath.ext(source), context.temp_allocator)
	return ext == ".btex" || ext == ".bmat"
}

@(private)
level_uv_drop_hover_clear :: proc() {
	e := &LEVEL.uv_editor
	e.drop_valid = false
	e.drop_brush_id = CoreEditor.LEVEL_OBJECT_ID_INVALID
	e.drop_face_id = 0
}

@(private)
level_uv_drop_target_at_pointer :: proc() -> LEVEL_UV_DROP_TARGET {
	ptr := level_pointer()
	if !ptr.known do return {}
	if level_uv_editor_pointer_in_canvas(ptr.x, ptr.y) {
		brush, has_brush := level_uv_single_brush()
		if !has_brush do return {}
		if (ptr.mods & CoreUI.UI_MOD_CTRL) != 0 {
			return LEVEL_UV_DROP_TARGET{brush_id = brush.id, whole_brush = true, ok = true}
		}
		index := level_uv_active_face_index(brush)
		if index < 0 {
			return LEVEL_UV_DROP_TARGET{brush_id = brush.id, whole_brush = true, ok = true}
		}
		return LEVEL_UV_DROP_TARGET{brush_id = brush.id, face_id = brush.faces[index].id, ok = true}
	}
	rect, pane, has_rect := level_viewport_rect_for_point(ptr.x, ptr.y)
	if !has_rect do return {}
	if ptr.x < rect[0] || ptr.x > rect[0] + rect[2] ||
	   ptr.y < rect[1] || ptr.y > rect[1] + rect[3] {
		return {}
	}
	if level_pointer_over_controls(ptr.x, ptr.y) do return {}
	origin, direction, ray_ok := level_brush_viewport_ray(ptr.x, ptr.y, rect, pane)
	if !ray_ok do return {}
	index, _, hit := level_brush_surface_raycast(&LEVEL_DOC_VALUE.surface, origin, direction, 0)
	if !hit do return {}
	brush := &LEVEL_DOC_VALUE.surface.brushes[index]
	if (ptr.mods & CoreUI.UI_MOD_CTRL) == 0 {
		if face_index, _, _, face_ok := level_brush_face_raycast(brush, origin, direction);
		   face_ok && face_index >= 0 && face_index < len(brush.faces) {
			return LEVEL_UV_DROP_TARGET {
				brush_id = brush.id,
				face_id  = brush.faces[face_index].id,
				ok       = true,
			}
		}
	}
	return LEVEL_UV_DROP_TARGET{brush_id = brush.id, whole_brush = true, ok = true}
}

@(private)
level_uv_drop_hover_update :: proc(source: string, active: bool) {
	if !active || !level_uv_asset_is_material_or_texture(source) {
		level_uv_drop_hover_clear()
		return
	}
	target := level_uv_drop_target_at_pointer()
	if !target.ok {
		level_uv_drop_hover_clear()
		return
	}
	e := &LEVEL.uv_editor
	e.drop_valid = true
	e.drop_brush_id = target.brush_id
	e.drop_face_id = target.face_id
}

@(private)
level_uv_drop_overlay :: proc(count: ^int) {
	e := &LEVEL.uv_editor
	if !e.drop_valid do return
	index := level_brush_index_by_id(e.drop_brush_id)
	if index < 0 do return
	brush := &LEVEL_DOC_VALUE.surface.brushes[index]
	colour := [4]f32{0.35, 1.8, 0.9, 1}
	if e.drop_face_id != 0 {
		face_index := level_brush_face_index_by_id(brush, e.drop_face_id)
		if face_index >= 0 {
			loop := brush_face_loop(brush, brush.faces[face_index])
			for i in 0 ..< len(loop) {
				a := level_brush_local_to_world(brush, loop[i])
				b := level_brush_local_to_world(brush, loop[(i + 1) % len(loop)])
				level_overlay_line(count, a, b, colour)
			}
			return
		}
	}
	for face in brush.faces {
		loop := brush_face_loop(brush, face)
		for i in 0 ..< len(loop) {
			a := level_brush_local_to_world(brush, loop[i])
			b := level_brush_local_to_world(brush, loop[(i + 1) % len(loop)])
			level_overlay_line(count, a, b, colour)
		}
	}
}

// level_uv_material_name_for_asset maps a dropped .btex or .bmat to a material
// name the renderer can resolve. A standalone texture gets a new materials.bmat
// entry named after the texture stem so it renders immediately.
@(private)
level_uv_material_name_for_asset :: proc(source: string) -> (name: string, ok: bool) {
	if len(source) == 0 do return "", false
	ext := strings.to_lower(filepath.ext(source), context.temp_allocator)
	if ext != ".btex" && ext != ".bmat" do return "", false
	root, root_ok := level_asset_output_root(context.temp_allocator)
	if !root_ok do return "", false
	bmat_path, join_err := filepath.join({root, "materials", "materials.bmat"}, context.temp_allocator)
	if join_err != nil do return "", false

	if ext == ".bmat" {
		abs := source
		if !filepath.is_abs(abs) {
			joined, abs_err := filepath.join({root, source}, context.temp_allocator)
			if abs_err != nil do return "", false
			abs = joined
		}
		data, read_err := os.read_entire_file(abs, context.temp_allocator)
		if read_err != nil do return "", false
		view, parsed := formats.bmat_view_parse(data, context.temp_allocator)
		if !parsed do return "", false
		defer formats.bmat_view_destroy(&view)
		if len(view.materials) == 1 {
			found := formats.bmat_material_name(&view, &view.materials[0])
			if len(found) > 0 do return strings.clone(found, context.temp_allocator), true
			return "", false
		}
		stem := filepath.stem(source)
		for &mat in view.materials {
			found := formats.bmat_material_name(&view, &mat)
			if found == stem do return strings.clone(found, context.temp_allocator), true
		}
		return "", false
	}

	existing := make([dynamic]string, 0, 16, context.temp_allocator)
	bmat_data: []u8
	bmat_view: formats.Bmat_View
	bmat_parsed := false
	if data, read_err := os.read_entire_file(bmat_path, context.temp_allocator); read_err == nil {
		bmat_data = data
		if view, parsed := formats.bmat_view_parse(data, context.temp_allocator); parsed {
			bmat_view = view
			bmat_parsed = true
		}
	}
	if bmat_parsed {
		for &mat in bmat_view.materials {
			found := formats.bmat_material_name(&bmat_view, &mat)
			append(&existing, found)
			for slot in 0 ..< formats.BMAT_SLOT_COUNT {
				tex := formats.bmat_texture_source(&bmat_view, &mat, slot)
				if len(tex) > 0 && strings.equal_fold(tex, source) {
					matched := strings.clone(found, context.temp_allocator)
					formats.bmat_view_destroy(&bmat_view)
					if bmat_data != nil do delete(bmat_data, context.temp_allocator)
					return matched, true
				}
			}
		}
	}

	stem := filepath.stem(source)
	if len(stem) == 0 do stem = "texture"
	unique := stem
	for attempt in 1 ..= 64 {
		taken := false
		for found in existing do if found == unique do taken = true
		if !taken do break
		unique = fmt.tprintf("%s_%d", stem, attempt + 1)
	}
	result := strings.clone(unique, context.temp_allocator)
	if bmat_parsed do formats.bmat_view_destroy(&bmat_view)
	if bmat_data != nil do delete(bmat_data, context.temp_allocator)

	input := formats.BMAT_MATERIAL_INPUT_DEFAULT
	input.name = result
	input.texture_sources[formats.BMAT_SLOT_BASE_COLOR] = source
	input.metallic_factor = 0
	input.roughness_factor = 0.8
	input.double_sided = true
	if !formats.bmat_file_upsert_material(bmat_path, input, EXT.allocator) {
		return "", false
	}
	if EXT.renderer != nil && EXT.renderer.reload_material != nil {
		reload_src := "materials/materials.bmat"
		_ = EXT.renderer.reload_material(raw_data(reload_src), u32(len(reload_src)))
	}
	level_material_palette_refresh()
	return result, true
}

@(private)
level_uv_assign_material :: proc(
	brush: ^LEVEL_BRUSH,
	face_indices: []int,
	material: string,
	whole_brush: bool,
	label: string,
) -> bool {
	if brush == nil || len(material) == 0 do return false
	level_brush_edit_finish()
	before := level_brush_state_capture(brush, EXT.allocator)
	changed := false
	if whole_brush || len(brush.faces) == 0 {
		if brush.texture != material {
			level_string_own(&brush.texture, material, EXT.allocator)
			changed = true
		}
		for &face in brush.faces {
			if face.material != material {
				level_string_own(&face.material, material, EXT.allocator)
				changed = true
			}
		}
	} else {
		for index in face_indices {
			if index < 0 || index >= len(brush.faces) do continue
			face := &brush.faces[index]
			if face.material != material {
				level_string_own(&face.material, material, EXT.allocator)
				changed = true
			}
		}
	}
	if !changed {
		level_brush_state_free(&before, EXT.allocator)
		return false
	}
	level_brush_edit_commit_undo(brush, before, label)
	return true
}

@(private)
level_uv_asset_drop_material :: proc(asset_source: string) -> bool {
	defer level_uv_drop_hover_clear()
	ptr := level_pointer()
	if !ptr.known do return false
	material, material_ok := level_uv_material_name_for_asset(asset_source)
	if !material_ok || len(material) == 0 {
		level_log(fmt.tprintf("uv: could not resolve a material from %s\n", asset_source), true)
		return false
	}
	if level_uv_editor_pointer_in_canvas(ptr.x, ptr.y) {
		brush, has_brush := level_uv_single_brush()
		if !has_brush {
			level_log("uv: select one primitive first\n", true)
			return false
		}
		whole := (ptr.mods & CoreUI.UI_MOD_CTRL) != 0
		indices := level_uv_selected_face_indices(brush, EXT.allocator)
		defer delete(indices)
		if whole || len(indices) == 0 {
			if level_uv_assign_material(
				brush, nil, material, true, "Assign material to primitive",
			) {
				level_log(fmt.tprintf("uv: assigned %s to primitive\n", material), true)
				level_uv_drop_hover_clear()
				return true
			}
			return false
		}
		if level_uv_assign_material(brush, indices[:], material, false, "Assign material to faces") {
			level_log(fmt.tprintf("uv: assigned %s to %d face(s)\n", material, len(indices)), true)
			level_uv_drop_hover_clear()
			return true
		}
		return false
	}

	target := level_uv_drop_target_at_pointer()
	if !target.ok {
		level_log("uv: drop a material onto a brush face or the UV editor\n", true)
		return false
	}
	index := level_brush_index_by_id(target.brush_id)
	if index < 0 do return false
	brush := &LEVEL_DOC_VALUE.surface.brushes[index]
	indices := make([dynamic]int, 0, 1, EXT.allocator)
	defer delete(indices)
	if !target.whole_brush && target.face_id != 0 {
		face_index := level_brush_face_index_by_id(brush, target.face_id)
		if face_index >= 0 do append(&indices, face_index)
	}
	whole := target.whole_brush || len(indices) == 0
	label := whole ? "Assign material to primitive" : "Assign material to face"
	if !level_uv_assign_material(brush, indices[:], material, whole, label) {
		level_uv_drop_hover_clear()
		return false
	}
	if whole {
		level_log(fmt.tprintf("uv: assigned %s to primitive\n", material), true)
	} else {
		level_log(fmt.tprintf("uv: assigned %s to face %d\n", material, indices[0] + 1), true)
	}
	level_uv_drop_hover_clear()
	return true
}
