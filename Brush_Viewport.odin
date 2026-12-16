// Geometry viewport authoring: ray picking, direct translation drags and
// grid/vertex snapping for convex brushes. The editor claims viewport presses
// through the extension point's press handler while Geometry mode is active.
package BF_Editor_Level

import "base:runtime"
import "core:strconv"

import CoreEditor "../../Core/Editor"
import CoreUI "../../Core/UI"
import mth "../../Core/BF_Math"

@(private)
LEVEL_BRUSH_VIEWPORT_DRAG_THRESHOLD :: f32(4)

@(private)
level_brush_viewport_release :: proc() {
	LEVEL.brush_viewport_pending = false
	LEVEL.brush_viewport_dragging = false
	for &state in LEVEL.brush_viewport_start_states {
		level_brush_state_free(&state, EXT.allocator)
	}
	clear(&LEVEL.brush_viewport_start_states)
}

// level_brush_viewport_cancel restores the pre-drag brush positions and drops
// the captured states without recording undo. Escape and mode/document changes
// use this path.
@(private)
level_brush_viewport_cancel :: proc() {
	restored := false
	for state in LEVEL.brush_viewport_start_states {
		index := level_brush_index_by_id(state.id)
		if index < 0 do continue
		brush := &LEVEL_DOC_VALUE.surface.brushes[index]
		if brush.position == state.position do continue
		level_brush_state_translate(brush, state, {})
		restored = true
	}
	if restored do level_touch_authoring()
	level_brush_viewport_release()
}

@(private)
level_brush_viewport_snap_settings :: proc() -> (
	grid_snap: bool,
	grid_step: f32,
	vertex_snap: bool,
	vertex_radius: f32,
) {
	grid_step = 0.25
	vertex_radius = 0.25
	if LEVEL.brush_snap_grid_check != 0 {
		grid_snap = level_get_checked(LEVEL.brush_snap_grid_check)
	}
	if LEVEL.brush_snap_grid_step != 0 {
		buf: [24]u8
		text := level_get_text(LEVEL.brush_snap_grid_step, buf[:])
		if parsed, ok := strconv.parse_f32(text); ok && parsed > 0 {
			grid_step = parsed
		}
	}
	if LEVEL.brush_snap_vertex_check != 0 {
		vertex_snap = level_get_checked(LEVEL.brush_snap_vertex_check)
	}
	if LEVEL.brush_snap_vertex_radius != 0 {
		buf: [24]u8
		text := level_get_text(LEVEL.brush_snap_vertex_radius, buf[:])
		if parsed, ok := strconv.parse_f32(text); ok && parsed > 0 {
			vertex_radius = parsed
		}
	}
	return
}

@(private)
level_brush_viewport_apply_delta :: proc(delta: [3]f32) {
	for state in LEVEL.brush_viewport_start_states {
		index := level_brush_index_by_id(state.id)
		if index < 0 do continue
		level_brush_state_translate(&LEVEL_DOC_VALUE.surface.brushes[index], state, delta)
	}
}

@(private)
level_brush_viewport_ray :: proc(x, y: f32) -> (origin, direction: [3]f32, ok: bool) {
	rect, has_rect := level_viewport_rect()
	if !has_rect do return {}, {}, false
	ptr := level_pointer()
	if !ptr.known do return {}, {}, false
	ptr.x = x
	ptr.y = y
	origin, direction, ok = level_pointer_ray(ptr, rect)
	if !ok do return {}, {}, false
	length := mth.vec3_len(direction)
	if !(length > 1e-8) do return {}, {}, false
	direction = {direction[0] / length, direction[1] / length, direction[2] / length}
	return origin, direction, true
}

@(private)
level_brush_viewport_plane_hit :: proc(
	origin, direction, plane_point, plane_normal: [3]f32,
) -> ([3]f32, bool) {
	denom := brush_dot3(direction, plane_normal)
	if abs(denom) <= 1e-6 do return {}, false
	offset := [3]f32 {
		plane_point[0] - origin[0],
		plane_point[1] - origin[1],
		plane_point[2] - origin[2],
	}
	t := brush_dot3(offset, plane_normal) / denom
	if t <= 0 do return {}, false
	return {
		origin[0] + direction[0] * t,
		origin[1] + direction[1] * t,
		origin[2] + direction[2] * t,
	}, true
}

@(private)
level_brush_viewport_arm :: proc(
	x, y: f32,
	origin, direction: [3]f32,
	hit_distance: f32,
) -> bool {
	level_brush_viewport_release()
	if LEVEL.brush_viewport_start_states == nil {
		LEVEL.brush_viewport_start_states = make(
			[dynamic]LEVEL_BRUSH_STATE, 0, 8, EXT.allocator,
		)
	}
	for id in LEVEL.selected_brush_ids {
		index := level_brush_index_by_id(id)
		if index < 0 do continue
		append(
			&LEVEL.brush_viewport_start_states,
			level_brush_state_capture(&LEVEL_DOC_VALUE.surface.brushes[index], EXT.allocator),
		)
	}
	if len(LEVEL.brush_viewport_start_states) == 0 do return false

	hit := [3]f32 {
		origin[0] + direction[0] * hit_distance,
		origin[1] + direction[1] * hit_distance,
		origin[2] + direction[2] * hit_distance,
	}
	LEVEL.brush_viewport_pending = true
	LEVEL.brush_viewport_dragging = false
	LEVEL.brush_viewport_start_pointer = {x, y}
	LEVEL.brush_viewport_plane_point = hit
	LEVEL.brush_viewport_plane_normal = direction
	LEVEL.brush_viewport_start_hit = hit
	return true
}

// level_geometry_viewport_press is registered through extension point v20. In
// Geometry mode it owns the unblocked viewport press: a brush hit selects it
// (Shift add, Ctrl toggle) and arms a direct drag; a miss clears the brush
// selection so terrain picking does not steal the click.
@(private)
level_geometry_viewport_press :: proc "c" (
	user: rawptr,
	x, y: f32,
	mods: u32,
) -> bool {
	context = runtime.default_context()
	_ = user
	if !EXT.built do return false
	if LEVEL_MODES.active != .Geometry || !level_doc_open() do return false

	rect, has_rect := level_viewport_rect()
	if !has_rect do return false
	if x < rect[0] || x > rect[0] + rect[2] || y < rect[1] || y > rect[1] + rect[3] {
		return false
	}
	ptr := level_pointer()
	if !ptr.known do return false

	origin, direction, ray_ok := level_brush_viewport_ray(x, y)
	if !ray_ok do return false

	index, distance, hit := level_brush_surface_raycast(
		&LEVEL_DOC_VALUE.surface, origin, direction, 0,
	)
	if !hit {
		level_brush_selection_clear()
		LEVEL.selected_brush_id = CoreEditor.LEVEL_OBJECT_ID_INVALID
		level_brush_viewport_release()
		if ep := EXT.ep; ep != nil && ep.clear_selection != nil {
			ep.clear_selection(ep.instance)
		}
		return true
	}

	if ep := EXT.ep; ep != nil && ep.clear_selection != nil {
		ep.clear_selection(ep.instance)
	}
	id := LEVEL_DOC_VALUE.surface.brushes[index].id
	if (mods & CoreUI.UI_MOD_CTRL) != 0 {
		_ = level_brush_selection_toggle(id)
	} else if (mods & CoreUI.UI_MOD_SHIFT) != 0 {
		_ = level_brush_selection_add(id)
	} else if !level_brush_selection_has(id) {
		level_brush_selection_set(id)
	} else {
		LEVEL.selected_brush_id = id
	}
	if len(LEVEL.selected_brush_ids) == 0 {
		level_brush_viewport_release()
		return true
	}
	_ = level_brush_viewport_arm(x, y, origin, direction, distance)
	return true
}

// level_brush_viewport_step advances an armed viewport drag and commits one
// grouped undo command on release.
@(private)
level_brush_viewport_step :: proc() {
	if !LEVEL.brush_viewport_pending && !LEVEL.brush_viewport_dragging &&
	   len(LEVEL.brush_viewport_start_states) == 0 {
		return
	}
	if LEVEL_MODES.active != .Geometry || !level_doc_open() {
		level_brush_viewport_cancel()
		return
	}

	ptr := level_pointer()
	if !ptr.known {
		level_brush_viewport_cancel()
		return
	}
	if ptr.released || (!ptr.down && !ptr.pressed) {
		level_brush_viewport_finish()
		return
	}

	if !LEVEL.brush_viewport_dragging {
		dx := ptr.x - LEVEL.brush_viewport_start_pointer[0]
		dy := ptr.y - LEVEL.brush_viewport_start_pointer[1]
		if dx * dx + dy * dy <
		   LEVEL_BRUSH_VIEWPORT_DRAG_THRESHOLD * LEVEL_BRUSH_VIEWPORT_DRAG_THRESHOLD {
			return
		}
		LEVEL.brush_viewport_dragging = true
	}

	origin, direction, ray_ok := level_brush_viewport_ray(ptr.x, ptr.y)
	if !ray_ok do return
	hit, hit_ok := level_brush_viewport_plane_hit(
		origin, direction, LEVEL.brush_viewport_plane_point, LEVEL.brush_viewport_plane_normal,
	)
	if !hit_ok do return

	raw_delta := [3]f32 {
		hit[0] - LEVEL.brush_viewport_start_hit[0],
		hit[1] - LEVEL.brush_viewport_start_hit[1],
		hit[2] - LEVEL.brush_viewport_start_hit[2],
	}
	grid_snap, grid_step, vertex_snap, vertex_radius := level_brush_viewport_snap_settings()
	delta := raw_delta
	if grid_snap do delta = level_brush_grid_snap_delta(delta, grid_step)
	level_brush_viewport_apply_delta(delta)
	if vertex_snap {
		adjust, snapped := level_brush_vertex_snap_adjust(
			&LEVEL_DOC_VALUE.surface, LEVEL.selected_brush_ids[:], vertex_radius,
			context.temp_allocator,
		)
		if snapped {
			for axis in 0 ..< 3 do delta[axis] += adjust[axis]
			level_brush_viewport_apply_delta(delta)
		}
	}
	level_touch_authoring()
}

@(private)
level_brush_viewport_finish :: proc() {
	was_dragging := LEVEL.brush_viewport_dragging
	LEVEL.brush_viewport_pending = false
	LEVEL.brush_viewport_dragging = false
	if !was_dragging || len(LEVEL.brush_viewport_start_states) == 0 {
		level_brush_viewport_release()
		return
	}

	existing := 0
	for state in LEVEL.brush_viewport_start_states {
		if level_brush_index_by_id(state.id) >= 0 do existing += 1
	}
	if existing == 0 {
		level_brush_viewport_release()
		return
	}

	before := make([]LEVEL_BRUSH_STATE, existing, EXT.allocator)
	after := make([]LEVEL_BRUSH_STATE, existing, EXT.allocator)
	changed := false
	filled := 0
	for &state in LEVEL.brush_viewport_start_states {
		index := level_brush_index_by_id(state.id)
		if index < 0 {
			level_brush_state_free(&state, EXT.allocator)
			continue
		}
		before[filled] = state
		state.planes = nil
		state.texture = ""
		state.faces = nil
		state.face_vertices = nil
		after[filled] = level_brush_state_capture(
			&LEVEL_DOC_VALUE.surface.brushes[index], EXT.allocator,
		)
		if !level_brush_state_equal(before[filled], after[filled]) do changed = true
		filled += 1
	}
	clear(&LEVEL.brush_viewport_start_states)

	if !changed {
		for i in 0 ..< filled {
			level_brush_state_free(&before[i], EXT.allocator)
			level_brush_state_free(&after[i], EXT.allocator)
		}
		delete(before, EXT.allocator)
		delete(after, EXT.allocator)
		return
	}
	_ = level_undo_push_brush_group(before, after, "Move brushes")
}
