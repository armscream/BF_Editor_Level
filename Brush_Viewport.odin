// Geometry viewport authoring: ray picking, direct translation drags and
// grid/vertex snapping for convex brushes. The editor claims viewport presses
// through the extension point's press handler while Geometry mode is active.
package BF_Editor_Level

import "base:runtime"
import "core:math"
import "core:strconv"

import CoreEditor "../../Core/Editor"
import CoreUI "../../Core/UI"
import mth "../../Core/BF_Math"

@(private)
LEVEL_BRUSH_VIEWPORT_DRAG_THRESHOLD :: f32(4)

@(private)
LEVEL_BRUSH_HANDLE_KIND :: enum u8 {
	None,
	Vertex,
	Edge,
}

@(private)
LEVEL_BRUSH_HANDLE_PICK_PIXELS :: f32(10)

@(private)
level_brush_local_to_world :: proc(brush: ^LEVEL_BRUSH, local: [3]f32) -> [3]f32 {
	rotated := brush_quat_rotate(brush.rotation, local)
	return {
		brush.position[0] + rotated[0],
		brush.position[1] + rotated[1],
		brush.position[2] + rotated[2],
	}
}

@(private)
level_brush_handle_release :: proc() {
	LEVEL.brush_handle_pending = false
	LEVEL.brush_handle_dragging = false
	LEVEL.brush_handle_kind = .None
	LEVEL.brush_handle_index = -1
	LEVEL.brush_handle_brush_id = CoreEditor.LEVEL_OBJECT_ID_INVALID
	LEVEL.brush_handle_pane = -1
	LEVEL.brush_handle_rect = {}
	if LEVEL.brush_handle_start_state_valid {
		level_brush_state_free(&LEVEL.brush_handle_start_state, EXT.allocator)
		LEVEL.brush_handle_start_state = {}
		LEVEL.brush_handle_start_state_valid = false
	}
}

@(private)
level_brush_handle_cancel :: proc() {
	restored := false
	if LEVEL.brush_handle_start_state_valid {
		index := level_brush_index_by_id(LEVEL.brush_handle_brush_id)
		if index >= 0 {
			level_brush_state_apply(
				&LEVEL_DOC_VALUE.surface.brushes[index],
				LEVEL.brush_handle_start_state, EXT.allocator,
			)
			restored = true
		}
	}
	level_brush_handle_release()
	if restored do level_touch_authoring()
}

@(private)
level_brush_viewport_project :: proc(
	world: [3]f32,
	rect: [4]f32,
	pane: int,
) -> (x, y: f32, ok: bool) {
	vp, _, vp_ok := level_viewport_view_proj(pane)
	if !vp_ok do return 0, 0, false
	ndc, w := mth.mat4_project_point(vp, world)
	if w <= 1e-6 do return 0, 0, false
	x = rect[0] + (ndc.x * 0.5 + 0.5) * rect[2]
	y = rect[1] + (0.5 - ndc.y * 0.5) * rect[3]
	return x, y, true
}

@(private)
level_brush_viewport_pick_handle :: proc(
	x, y: f32,
	rect: [4]f32,
	pane: int,
) -> (kind: LEVEL_BRUSH_HANDLE_KIND, index: int, world: [3]f32, ok: bool) {
	index = -1
	if len(LEVEL.selected_brush_ids) != 1 do return .None, -1, {}, false
	brush_index := level_brush_index_by_id(LEVEL.selected_brush_ids[0])
	if brush_index < 0 do return .None, -1, {}, false
	brush := &LEVEL_DOC_VALUE.surface.brushes[brush_index]
	topology, topo_error := level_brush_local_topology(brush, context.temp_allocator)
	defer if topo_error == .None do level_brush_topology_free(&topology)
	if topo_error != .None do return .None, -1, {}, false

	best_dist_sq := LEVEL_BRUSH_HANDLE_PICK_PIXELS * LEVEL_BRUSH_HANDLE_PICK_PIXELS
	for vertex, vertex_index in topology.vertices {
		world_vertex := level_brush_local_to_world(brush, vertex)
		sx, sy, projected := level_brush_viewport_project(world_vertex, rect, pane)
		if !projected do continue
		dx := sx - x
		dy := sy - y
		dist_sq := dx * dx + dy * dy
		if dist_sq > best_dist_sq do continue
		best_dist_sq = dist_sq
		kind = .Vertex
		index = vertex_index
		world = world_vertex
		ok = true
	}
	for edge, edge_index in topology.edges {
		if int(edge[0]) >= len(topology.vertices) || int(edge[1]) >= len(topology.vertices) do continue
		mid_local := (topology.vertices[edge[0]] + topology.vertices[edge[1]]) * 0.5
		mid_world := level_brush_local_to_world(brush, mid_local)
		sx, sy, projected := level_brush_viewport_project(mid_world, rect, pane)
		if !projected do continue
		dx := sx - x
		dy := sy - y
		dist_sq := dx * dx + dy * dy
		if dist_sq > best_dist_sq do continue
		best_dist_sq = dist_sq
		kind = .Edge
		index = edge_index
		world = mid_world
		ok = true
	}
	return
}

@(private)
level_brush_viewport_select_handle :: proc(kind: LEVEL_BRUSH_HANDLE_KIND, index: int) {
	if kind == .Vertex {
		LEVEL.brush_edit_fields.vertex_last = i32(index)
		if LEVEL.brush_edit_fields.vertex_combo != 0 {
			level_set_selected(LEVEL.brush_edit_fields.vertex_combo, i32(index))
		}
	} else if kind == .Edge {
		LEVEL.brush_edit_fields.edge_last = i32(index)
		if LEVEL.brush_edit_fields.edge_combo != 0 {
			level_set_selected(LEVEL.brush_edit_fields.edge_combo, i32(index))
		}
	}
}

@(private)
level_brush_handle_arm :: proc(
	kind: LEVEL_BRUSH_HANDLE_KIND,
	index: int,
	x, y: f32,
	origin, direction: [3]f32,
	handle_world: [3]f32,
	pane: int,
	rect: [4]f32,
) -> bool {
	if len(LEVEL.selected_brush_ids) != 1 do return false
	brush_index := level_brush_index_by_id(LEVEL.selected_brush_ids[0])
	if brush_index < 0 do return false
	brush := &LEVEL_DOC_VALUE.surface.brushes[brush_index]
	if brush.kind == .Stairs do return false

	topology, topo_error := level_brush_local_topology(brush, context.temp_allocator)
	defer if topo_error == .None do level_brush_topology_free(&topology)
	if topo_error != .None do return false
	if kind == .Vertex {
		if index < 0 || index >= len(topology.vertices) do return false
		LEVEL.brush_handle_start_local_a = topology.vertices[index]
		LEVEL.brush_handle_start_local_b = LEVEL.brush_handle_start_local_a
	} else if kind == .Edge {
		if index < 0 || index >= len(topology.edges) do return false
		edge := topology.edges[index]
		LEVEL.brush_handle_start_local_a = topology.vertices[edge[0]]
		LEVEL.brush_handle_start_local_b = topology.vertices[edge[1]]
	} else {
		return false
	}

	hit, hit_ok := level_brush_viewport_plane_hit(origin, direction, handle_world, direction)
	if !hit_ok do return false
	level_brush_handle_release()
	LEVEL.brush_handle_kind = kind
	LEVEL.brush_handle_index = index
	LEVEL.brush_handle_brush_id = brush.id
	LEVEL.brush_handle_pane = pane
	LEVEL.brush_handle_rect = rect
	LEVEL.brush_handle_start_pointer = {x, y}
	LEVEL.brush_handle_plane_point = handle_world
	LEVEL.brush_handle_plane_normal = direction
	LEVEL.brush_handle_start_hit = hit
	LEVEL.brush_handle_start_state = level_brush_state_capture(brush, EXT.allocator)
	LEVEL.brush_handle_start_state_valid = true
	LEVEL.brush_handle_pending = true
	LEVEL.brush_handle_dragging = false
	return true
}

@(private)
level_brush_handle_step :: proc() {
	if !LEVEL.brush_handle_pending && !LEVEL.brush_handle_dragging &&
	   !LEVEL.brush_handle_start_state_valid {
		return
	}
	if LEVEL_MODES.active != .Geometry || !level_doc_open() {
		level_brush_handle_cancel()
		return
	}
	ptr := level_pointer()
	if !ptr.known {
		level_brush_handle_cancel()
		return
	}
	if ptr.released || (!ptr.down && !ptr.pressed) {
		level_brush_handle_finish()
		return
	}
	if !LEVEL.brush_handle_dragging {
		dx := ptr.x - LEVEL.brush_handle_start_pointer[0]
		dy := ptr.y - LEVEL.brush_handle_start_pointer[1]
		if dx * dx + dy * dy <
		   LEVEL_BRUSH_VIEWPORT_DRAG_THRESHOLD * LEVEL_BRUSH_VIEWPORT_DRAG_THRESHOLD {
			return
		}
		LEVEL.brush_handle_dragging = true
	}
	origin, direction, ray_ok := level_brush_viewport_ray(
		ptr.x, ptr.y, LEVEL.brush_handle_rect, LEVEL.brush_handle_pane,
	)
	if !ray_ok do return
	hit, hit_ok := level_brush_viewport_plane_hit(
		origin, direction, LEVEL.brush_handle_plane_point, LEVEL.brush_handle_plane_normal,
	)
	if !hit_ok do return
	delta_world := [3]f32 {
		hit[0] - LEVEL.brush_handle_start_hit[0],
		hit[1] - LEVEL.brush_handle_start_hit[1],
		hit[2] - LEVEL.brush_handle_start_hit[2],
	}
	brush_index := level_brush_index_by_id(LEVEL.brush_handle_brush_id)
	if brush_index < 0 do return
	brush := &LEVEL_DOC_VALUE.surface.brushes[brush_index]

	// Reapply from the start snapshot every frame so rejected intermediate
	// positions cannot poison the next frame's solve.
	level_brush_state_apply(brush, LEVEL.brush_handle_start_state, EXT.allocator)
	grid_snap, grid_step, _, _, _, _ := level_brush_viewport_snap_settings()
	local_delta := brush_quat_inverse_rotate(LEVEL.brush_handle_start_state.rotation, delta_world)
	moved := false
	if LEVEL.brush_handle_kind == .Vertex {
		target := LEVEL.brush_handle_start_local_a + local_delta
		if grid_snap && grid_step > 0 {
			for axis in 0 ..< 3 {
				target[axis] = math.round(target[axis] / grid_step) * grid_step
			}
		}
		_, moved = level_brush_vertex_move(
			brush, LEVEL.brush_handle_index, target, EXT.allocator,
		)
	} else if LEVEL.brush_handle_kind == .Edge {
		if grid_snap && grid_step > 0 {
			local_delta = level_brush_grid_snap_delta(local_delta, grid_step)
		}
		_, moved = level_brush_edge_translate(
			brush, LEVEL.brush_handle_index, local_delta, EXT.allocator,
		)
	}
	if moved do level_touch_authoring()
}

@(private)
level_brush_handle_finish :: proc() {
	was_dragging := LEVEL.brush_handle_dragging
	kind := LEVEL.brush_handle_kind
	brush_id := LEVEL.brush_handle_brush_id
	if !was_dragging || !LEVEL.brush_handle_start_state_valid {
		level_brush_handle_release()
		return
	}
	index := level_brush_index_by_id(brush_id)
	if index < 0 {
		level_brush_handle_release()
		return
	}
	brush := &LEVEL_DOC_VALUE.surface.brushes[index]
	after := level_brush_state_capture(brush, EXT.allocator)
	if level_brush_state_equal(LEVEL.brush_handle_start_state, after) {
		level_brush_state_free(&after, EXT.allocator)
		level_brush_handle_release()
		return
	}
	before := make([]LEVEL_BRUSH_STATE, 1, EXT.allocator)
	before[0] = LEVEL.brush_handle_start_state
	LEVEL.brush_handle_start_state = {}
	LEVEL.brush_handle_start_state_valid = false
	after_slice := make([]LEVEL_BRUSH_STATE, 1, EXT.allocator)
	after_slice[0] = after
	label := kind == .Edge ? "Move brush edge" : "Move brush vertex"
	_ = level_undo_push_brush_group(before, after_slice, label)
	level_brush_handle_release()
}

@(private)
level_brush_viewport_release :: proc() {
	LEVEL.brush_viewport_pending = false
	LEVEL.brush_viewport_dragging = false
	LEVEL.brush_viewport_pane = -1
	LEVEL.brush_viewport_rect = {}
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
	socket_snap: bool,
	socket_radius: f32,
) {
	grid_step = 0.25
	vertex_radius = 0.25
	socket_radius = 0.25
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
	if LEVEL.brush_snap_socket_check != 0 {
		socket_snap = level_get_checked(LEVEL.brush_snap_socket_check)
	}
	if LEVEL.brush_snap_socket_radius != 0 {
		buf: [24]u8
		text := level_get_text(LEVEL.brush_snap_socket_radius, buf[:])
		if parsed, ok := strconv.parse_f32(text); ok && parsed > 0 {
			socket_radius = parsed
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
level_brush_viewport_ray :: proc(
	x, y: f32,
	rect: [4]f32,
	pane: int,
) -> (origin, direction: [3]f32, ok: bool) {
	origin, direction, ok = level_viewport_pointer_ray(x, y, rect, pane)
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
	pane: int,
	rect: [4]f32,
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
	LEVEL.brush_viewport_pane = pane
	LEVEL.brush_viewport_rect = rect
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

	rect, pane, has_rect := level_viewport_rect_for_point(x, y)
	if !has_rect do return false
	if x < rect[0] || x > rect[0] + rect[2] || y < rect[1] || y > rect[1] + rect[3] {
		return false
	}
	if level_pointer_over_controls(x, y) do return false
	ptr := level_pointer()
	if !ptr.known do return false

	origin, direction, ray_ok := level_brush_viewport_ray(x, y, rect, pane)
	if !ray_ok do return false

	if handle_kind, handle_index, handle_world, handle_ok :=
	   level_brush_viewport_pick_handle(x, y, rect, pane); handle_ok {
		if ep := EXT.ep; ep != nil && ep.clear_selection != nil {
			ep.clear_selection(ep.instance)
		}
		level_brush_viewport_select_handle(handle_kind, handle_index)
		if level_brush_handle_arm(
			handle_kind, handle_index, x, y, origin, direction, handle_world, pane, rect,
		) {
			return true
		}
	}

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
	_ = level_brush_viewport_arm(x, y, origin, direction, distance, pane, rect)
	return true
}

@(private)
level_geometry_viewport_press_pane :: proc "c" (
	user: rawptr,
	pane: u32,
	x, y: f32,
	mods: u32,
) -> bool {
	_ = pane
	return level_geometry_viewport_press(user, x, y, mods)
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

	origin, direction, ray_ok := level_brush_viewport_ray(
		ptr.x, ptr.y, LEVEL.brush_viewport_rect, LEVEL.brush_viewport_pane,
	)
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
	grid_snap, grid_step, vertex_snap, vertex_radius, socket_snap, socket_radius :=
		level_brush_viewport_snap_settings()
	delta := raw_delta
	if grid_snap do delta = level_brush_grid_snap_delta(delta, grid_step)
	level_brush_viewport_apply_delta(delta)
	snapped := false
	if vertex_snap {
		adjust, vertex_snapped := level_brush_vertex_snap_adjust(
			&LEVEL_DOC_VALUE.surface, LEVEL.selected_brush_ids[:], vertex_radius,
			context.temp_allocator,
		)
		if vertex_snapped {
			for axis in 0 ..< 3 do delta[axis] += adjust[axis]
			level_brush_viewport_apply_delta(delta)
			snapped = true
		}
	}
	if socket_snap && !snapped {
		adjust, _, socket_snapped := level_socket_snap_adjust(
			&LEVEL_DOC_VALUE.surface, LEVEL.selected_brush_ids[:], socket_radius,
			context.temp_allocator,
		)
		if socket_snapped {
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
