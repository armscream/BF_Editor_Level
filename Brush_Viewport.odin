// Geometry viewport authoring: ray picking, direct translation drags and
// grid/vertex snapping for convex brushes. The editor claims viewport presses
// through the extension point's press handler while Geometry/UV mode is active.
package BF_Editor_Level

import "base:runtime"
import "core:math"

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
	Face,
}

// LEVEL_BRUSH_SELECT_MODE chooses what a Geometry-mode viewport press edits.
// Object selects and drags whole brushes; Vertex, Edge and Face select and drag
// sub-elements of the single selected brush.
LEVEL_BRUSH_SELECT_MODE :: enum u8 {
	Object,
	Pivot,
	Vertex,
	Edge,
	Face,
}

@(private)
LEVEL_BRUSH_SELECT_MODE_COUNT :: 5

@(private)
LEVEL_BRUSH_SELECT_MODE_LABELS := [LEVEL_BRUSH_SELECT_MODE_COUNT]string{
	"Object", "Pivot", "Vertex", "Edge", "Face",
}

// LEVEL_BRUSH_SELECT_METHOD chooses the viewport selection tool: Single
// picks one element, Box requires the whole shape inside the drag rectangle,
// Marquee selects anything the rectangle touches, and Loop is a freehand
// lasso drag.
LEVEL_BRUSH_SELECT_METHOD :: enum u8 {
	Single,
	Box,
	Marquee,
	Loop,
}

@(private)
LEVEL_BRUSH_SELECT_METHOD_COUNT :: 4

@(private)
LEVEL_BRUSH_SELECT_METHOD_LABELS := [LEVEL_BRUSH_SELECT_METHOD_COUNT]string{
	"Single", "Box", "Marquee", "Loop",
}

@(private)
level_brush_select_method_drags :: proc() -> bool {
	switch LEVEL.select_method {
	case .Single: return false
	case .Box, .Marquee, .Loop: return true
	}
	return false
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
	LEVEL.brush_handle_face_id = 0
	LEVEL.brush_handle_face_normal = {}
	LEVEL.brush_handle_face_screen = {}
	LEVEL.brush_handle_face_fallback = 0
	LEVEL.brush_handle_local_delta = {}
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

// level_brush_point_segment_dist_sq returns the squared distance from a point
// to a 2D segment and the segment parameter of the closest point.
@(private)
level_brush_point_segment_dist_sq :: proc(
	px, py, ax, ay, bx, by: f32,
) -> (t: f32, dist_sq: f32) {
	dx := bx - ax
	dy := by - ay
	len_sq := dx * dx + dy * dy
	t = 0
	if len_sq > 1e-8 do t = clamp(((px - ax) * dx + (py - ay) * dy) / len_sq, 0, 1)
	cx := ax + dx * t
	cy := ay + dy * t
	ddx := px - cx
	ddy := py - cy
	return t, ddx * ddx + ddy * ddy
}

@(private)
level_brush_viewport_pick_handle :: proc(
	x, y: f32,
	rect: [4]f32,
	pane: int,
	mode: LEVEL_BRUSH_SELECT_MODE,
) -> (kind: LEVEL_BRUSH_HANDLE_KIND, index: int, world: [3]f32, ok: bool) {
	index = -1
	if mode == .Object || mode == .Face do return .None, -1, {}, false
	if len(LEVEL.selected_brush_ids) != 1 do return .None, -1, {}, false
	brush_index := level_brush_index_by_id(LEVEL.selected_brush_ids[0])
	if brush_index < 0 do return .None, -1, {}, false
	brush := &LEVEL_DOC_VALUE.surface.brushes[brush_index]
	topology, topo_error := level_brush_local_topology(brush, context.temp_allocator)
	defer if topo_error == .None do level_brush_topology_free(&topology)
	if topo_error != .None do return .None, -1, {}, false

	best_dist_sq := LEVEL_BRUSH_HANDLE_PICK_PIXELS * LEVEL_BRUSH_HANDLE_PICK_PIXELS
	if mode == .Vertex {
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
		return
	}

	// Edge mode: compare against the whole projected segment so any point along
	// the edge can be grabbed, not just its midpoint.
	for edge, edge_index in topology.edges {
		if int(edge[0]) >= len(topology.vertices) || int(edge[1]) >= len(topology.vertices) do continue
		a_world := level_brush_local_to_world(brush, topology.vertices[edge[0]])
		b_world := level_brush_local_to_world(brush, topology.vertices[edge[1]])
		ax, ay, a_ok := level_brush_viewport_project(a_world, rect, pane)
		bx, by, b_ok := level_brush_viewport_project(b_world, rect, pane)
		if !a_ok || !b_ok do continue
		t, dist_sq := level_brush_point_segment_dist_sq(x, y, ax, ay, bx, by)
		if dist_sq > best_dist_sq do continue
		best_dist_sq = dist_sq
		kind = .Edge
		index = edge_index
		world = {
			a_world[0] + (b_world[0] - a_world[0]) * t,
			a_world[1] + (b_world[1] - a_world[1]) * t,
			a_world[2] + (b_world[2] - a_world[2]) * t,
		}
		ok = true
	}
	return
}

// level_brush_viewport_select_handle updates the active mode's element
// selection. Returns false when a toggle removed the clicked element.
@(private)
level_brush_viewport_select_handle :: proc(
	kind: LEVEL_BRUSH_HANDLE_KIND,
	index: int,
	additive, toggle: bool,
) -> bool {
	level_brush_elements_sync()
	brush, has_brush := level_brush_edit_single_brush()
	if !has_brush do return false
	if kind == .Vertex {
		return level_brush_elements_select_vertex(index, additive, toggle)
	}
	if kind == .Edge {
		if LEVEL.select_method == .Loop {
			return level_brush_elements_select_edge_loop(index, additive, toggle)
		}
		return level_brush_elements_select_edge(index, additive, toggle)
	}
	if kind == .Face {
		if index < 0 || index >= len(brush.faces) do return false
		face := brush.faces[index]
		LEVEL.brush_face_fields.face_brush_id = brush.id
		LEVEL.brush_face_fields.face_last = i32(index)
		if LEVEL.brush_face_fields.face_combo != 0 {
			level_set_selected(LEVEL.brush_face_fields.face_combo, i32(index))
		}
		return level_brush_elements_select_face(face.id, additive, toggle)
	}
	return false
}

@(private)
level_brush_viewport_pick_pivot :: proc(
	x, y: f32,
	rect: [4]f32,
	pane: int,
) -> (index: int, world: [3]f32, ok: bool) {
	index = -1
	best_sq := LEVEL_BRUSH_HANDLE_PICK_PIXELS * LEVEL_BRUSH_HANDLE_PICK_PIXELS
	for &brush, i in LEVEL_DOC_VALUE.surface.brushes {
		if brush.hidden || !level_layer_object_visible(brush.id) do continue
		pivot := brush.position
		sx, sy, projected := level_brush_viewport_project(pivot, rect, pane)
		if !projected do continue
		dx := sx - x
		dy := sy - y
		dist_sq := dx * dx + dy * dy
		if dist_sq > best_sq do continue
		best_sq = dist_sq
		index = i
		world = pivot
		ok = true
	}
	return
}

@(private)
level_brush_viewport_pick_face_handle :: proc(
	x, y: f32,
	rect: [4]f32,
	pane: int,
) -> (face_index: int, world: [3]f32, ok: bool) {
	face_index = -1
	brush, has_brush := level_brush_edit_single_brush()
	if !has_brush do return
	best_sq := LEVEL_BRUSH_HANDLE_PICK_PIXELS * LEVEL_BRUSH_HANDLE_PICK_PIXELS
	for face, i in brush.faces {
		centroid, centroid_ok := level_brush_face_centroid(brush, face)
		if !centroid_ok do continue
		sx, sy, projected := level_brush_viewport_project(centroid, rect, pane)
		if !projected do continue
		dx := sx - x
		dy := sy - y
		dist_sq := dx * dx + dy * dy
		if dist_sq > best_sq do continue
		best_sq = dist_sq
		face_index = i
		world = centroid
		ok = true
	}
	return
}

@(private)
level_brush_viewport_select_brush :: proc(id: CoreEditor.Level_Object_ID, additive, toggle: bool) {
	if ep := EXT.ep; ep != nil && ep.clear_selection != nil {
		ep.clear_selection(ep.instance)
	}
	level_socket_selection_clear()
	if toggle {
		_ = level_brush_selection_toggle(id)
		return
	}
	if additive {
		_ = level_brush_selection_add(id)
		return
	}
	if level_brush_selection_has(id) {
		LEVEL.selected_brush_id = id
		return
	}
	level_brush_selection_set(id)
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
	if brush.kind == .Stairs || level_brush_kind_is_mesh_primitive(brush.kind) do return false

	face_normal: [3]f32
	if kind == .Face {
		if index < 0 || index >= len(brush.faces) do return false
		face_plane, plane_ok := level_brush_face_world_plane(brush, brush.faces[index])
		if !plane_ok do return false
		face_normal = face_plane.normal
	} else {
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
	}

	// Vertex and edge drags intersect the camera-facing plane through the
	// handle. Face drags track the pointer along the projected face normal in
	// screen space: a plane containing both the normal and the view ray is always
	// parallel to the ray and cannot be intersected.
	plane_normal := direction
	hit: [3]f32
	if kind != .Face {
		plane_hit, hit_ok := level_brush_viewport_plane_hit(
			origin, direction, handle_world, plane_normal,
		)
		if !hit_ok do return false
		hit = plane_hit
	}

	face_screen: [2]f32
	face_fallback := f32(0)
	if kind == .Face {
		hx, hy, handle_ok := level_brush_viewport_project(handle_world, rect, pane)
		if handle_ok {
			probe := [3]f32 {
				handle_world[0] + face_normal[0] * 0.25,
				handle_world[1] + face_normal[1] * 0.25,
				handle_world[2] + face_normal[2] * 0.25,
			}
			px, py, probe_ok := level_brush_viewport_project(probe, rect, pane)
			if probe_ok {
				face_screen = {(px - hx) / 0.25, (py - hy) / 0.25}
			}
			// Local pixels-per-metre for a vector perpendicular to the view ray.
			// It gives the vertical drag scale when the face points at the
			// camera and its normal has almost no projected direction.
			up := [3]f32{0, 1, 0}
			if abs(direction[1]) > 0.9 do up = {0, 0, 1}
			along := brush_dot3(up, direction)
			perp := [3]f32 {
				up[0] - direction[0] * along,
				up[1] - direction[1] * along,
				up[2] - direction[2] * along,
			}
			perp_len := mth.vec3_len(perp)
			if perp_len > 1e-4 {
				qx, qy, q_ok := level_brush_viewport_project(
					{
						handle_world[0] + perp[0] / perp_len * 0.25,
						handle_world[1] + perp[1] / perp_len * 0.25,
						handle_world[2] + perp[2] / perp_len * 0.25,
					},
					rect, pane,
				)
				if q_ok {
					qdx := qx - hx
					qdy := qy - hy
					pixel_per_metre := math.sqrt(qdx * qdx + qdy * qdy) / 0.25
					if pixel_per_metre > 1e-4 do face_fallback = 1.0 / pixel_per_metre
				}
			}
		}
		screen_len := math.sqrt(
			face_screen[0] * face_screen[0] + face_screen[1] * face_screen[1],
		)
		if screen_len <= 1e-6 && face_fallback <= 0 do face_fallback = 0.005
		// Under ~14 degrees from face-on the projected normal is too short to
		// track reliably; drag vertically against the local screen scale instead.
		if face_fallback > 0 && screen_len < 0.25 / face_fallback do face_screen = {}
	}
	level_brush_handle_release()
	LEVEL.brush_handle_kind = kind
	LEVEL.brush_handle_index = index
	LEVEL.brush_handle_brush_id = brush.id
	if kind == .Face {
		LEVEL.brush_handle_face_id = brush.faces[index].id
		LEVEL.brush_handle_face_normal = face_normal
		LEVEL.brush_handle_face_screen = face_screen
		LEVEL.brush_handle_face_fallback = face_fallback
	}
	LEVEL.brush_handle_pane = pane
	LEVEL.brush_handle_rect = rect
	LEVEL.brush_handle_start_pointer = {x, y}
	LEVEL.brush_handle_plane_point = handle_world
	LEVEL.brush_handle_plane_normal = plane_normal
	LEVEL.brush_handle_start_hit = hit
	LEVEL.brush_handle_start_state = level_brush_state_capture(brush, EXT.allocator)
	LEVEL.brush_handle_start_state_valid = true
	LEVEL.brush_handle_pending = true
	LEVEL.brush_handle_dragging = false
	LEVEL.brush_handle_local_delta = {}
	return true
}

@(private)
level_brush_handle_step :: proc() {
	if !LEVEL.brush_handle_pending && !LEVEL.brush_handle_dragging &&
	   !LEVEL.brush_handle_start_state_valid {
		return
	}
	if !level_brush_selection_available() {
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
	brush_index := level_brush_index_by_id(LEVEL.brush_handle_brush_id)
	if brush_index < 0 do return
	brush := &LEVEL_DOC_VALUE.surface.brushes[brush_index]
	// Reapply from the start snapshot every frame so rejected intermediate
	// positions cannot poison the next frame's solve.
	level_brush_state_apply(brush, LEVEL.brush_handle_start_state, EXT.allocator)
	grid_snap, grid_step, _, _, _, _ := level_brush_viewport_snap_settings()

	if LEVEL.brush_handle_kind == .Face {
		dx := ptr.x - LEVEL.brush_handle_start_pointer[0]
		dy := ptr.y - LEVEL.brush_handle_start_pointer[1]
		offset := f32(0)
		g := LEVEL.brush_handle_face_screen
		g2 := g[0] * g[0] + g[1] * g[1]
		if g2 > 1e-8 {
			offset = (dx * g[0] + dy * g[1]) / g2
		} else {
			// Face seen nearly head-on: drag vertically against local scale.
			offset = -dy * LEVEL.brush_handle_face_fallback
		}
		if grid_snap && grid_step > 0 {
			offset = math.round(offset / grid_step) * grid_step
		}
		ids := make([dynamic]u32, 0, len(LEVEL.brush_elem_faces) + 1, EXT.allocator)
		defer delete(ids)
		for id in LEVEL.brush_elem_faces {
			if level_brush_face_index_by_id(brush, id) >= 0 {
				append(&ids, id)
			}
		}
		if len(ids) == 0 do append(&ids, LEVEL.brush_handle_face_id)
		offsets := make([dynamic]f32, 0, len(ids), EXT.allocator)
		defer delete(offsets)
		for _ in ids do append(&offsets, offset)
		_, moved := level_brush_faces_push_offsets(brush, ids[:], offsets[:], EXT.allocator)
		if moved do level_touch_authoring()
		return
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
	local_delta := brush_quat_inverse_rotate(LEVEL.brush_handle_start_state.rotation, delta_world)
	moved := false
	if grid_snap && grid_step > 0 && len(LEVEL.brush_elem_vertices) != 1 {
		for axis in 0 ..< 3 {
			local_delta[axis] = math.round(local_delta[axis] / grid_step) * grid_step
		}
	}
	LEVEL.brush_handle_local_delta = local_delta
	if LEVEL.brush_handle_kind == .Vertex {
		if len(LEVEL.brush_elem_vertices) > 0 {
			if grid_snap && grid_step > 0 && len(LEVEL.brush_elem_vertices) == 1 {
				target := LEVEL.brush_handle_start_local_a + local_delta
				for axis in 0 ..< 3 {
					target[axis] = math.round(target[axis] / grid_step) * grid_step
				}
				local_delta = target - LEVEL.brush_handle_start_local_a
				LEVEL.brush_handle_local_delta = local_delta
				indices := [1]int{int(LEVEL.brush_elem_vertices[0])}
				_, moved = level_brush_vertex_move(
					brush, indices[0], target, EXT.allocator,
				)
			} else {
				_, moved = level_brush_vertices_translate(
					brush, LEVEL.brush_elem_vertices[:], local_delta, EXT.allocator,
				)
			}
		} else {
			target := LEVEL.brush_handle_start_local_a + local_delta
			if grid_snap && grid_step > 0 {
				for axis in 0 ..< 3 {
					target[axis] = math.round(target[axis] / grid_step) * grid_step
				}
			}
			LEVEL.brush_handle_local_delta = target - LEVEL.brush_handle_start_local_a
			_, moved = level_brush_vertex_move(
				brush, LEVEL.brush_handle_index, target, EXT.allocator,
			)
		}
	} else if LEVEL.brush_handle_kind == .Edge {
		if grid_snap && grid_step > 0 {
			local_delta = level_brush_grid_snap_delta(local_delta, grid_step)
			LEVEL.brush_handle_local_delta = local_delta
		}
		if len(LEVEL.brush_elem_edges) > 0 {
			_, moved = level_brush_edges_translate(
				brush, LEVEL.brush_elem_edges[:], local_delta, EXT.allocator,
			)
		} else {
			_, moved = level_brush_edge_translate(
				brush, LEVEL.brush_handle_index, local_delta, EXT.allocator,
			)
		}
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
	if kind == .Vertex || kind == .Edge {
		level_brush_elements_remap(
			brush, &LEVEL.brush_handle_start_state, LEVEL.brush_handle_local_delta,
		)
	}
	before := make([]LEVEL_BRUSH_STATE, 1, EXT.allocator)
	before[0] = LEVEL.brush_handle_start_state
	LEVEL.brush_handle_start_state = {}
	LEVEL.brush_handle_start_state_valid = false
	after_slice := make([]LEVEL_BRUSH_STATE, 1, EXT.allocator)
	after_slice[0] = after
	label := "Move primitive vertex"
	#partial switch kind {
	case .Edge: label = "Move primitive edge"
	case .Face: label = "Move primitive face"
	}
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
// Geometry/UV mode it owns the unblocked viewport press: a brush hit selects it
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
	if !level_brush_selection_available() do return false

	rect, pane, has_rect := level_viewport_rect_for_point(x, y)
	if !has_rect do return false
	if x < rect[0] || x > rect[0] + rect[2] || y < rect[1] || y > rect[1] + rect[3] {
		return false
	}
	if level_pointer_over_controls(x, y) do return false
	ptr := level_pointer()
	if !ptr.known do return false

	if LEVEL_MODES.active == .Socket {
		if socket_id, socket_ok := level_socket_viewport_pick(x, y, rect, pane); socket_ok {
			level_brush_viewport_release()
			level_brush_handle_release()
			level_geometry_marquee_cancel()
			_ = level_socket_viewport_select(socket_id)
			return true
		}
	}

	origin, direction, ray_ok := level_brush_viewport_ray(x, y, rect, pane)
	if !ray_ok do return false

	mode := LEVEL.brush_select_mode
	additive := (mods & (CoreUI.UI_MOD_SHIFT | CoreUI.UI_MOD_CTRL)) != 0
	toggle := (mods & CoreUI.UI_MOD_CTRL) != 0

	// Pivot mode picks visible brush origins before surfaces.
	if mode == .Pivot {
		if pivot_index, pivot_world, pivot_ok := level_brush_viewport_pick_pivot(x, y, rect, pane);
		   pivot_ok {
			brush_index := pivot_index
			if brush_index >= 0 && brush_index < len(LEVEL_DOC_VALUE.surface.brushes) {
				level_brush_viewport_select_brush(
					LEVEL_DOC_VALUE.surface.brushes[brush_index].id, additive, toggle,
				)
				if len(LEVEL.selected_brush_ids) > 0 {
					t := brush_dot3(
						[3]f32 {
							pivot_world[0] - origin[0],
							pivot_world[1] - origin[1],
							pivot_world[2] - origin[2],
						},
						direction,
					)
					if t < 0 do t = 1
					_ = level_brush_viewport_arm(x, y, origin, direction, t, pane, rect)
				}
				level_geometry_marquee_cancel()
				return true
			}
		}
	}

	// Sub-element handles take priority on the single selected brush so a vertex,
	// edge or face can be grabbed even when its projected position is just off
	// the silhouette.
	if mode == .Face {
		if face_index, face_world, face_ok := level_brush_viewport_pick_face_handle(x, y, rect, pane);
		   face_ok {
			brush, has_brush := level_brush_edit_single_brush()
			if has_brush && face_index >= 0 && face_index < len(brush.faces) {
				if ep := EXT.ep; ep != nil && ep.clear_selection != nil {
					ep.clear_selection(ep.instance)
				}
				selected := level_brush_viewport_select_handle(.Face, face_index, additive, toggle)
				if selected {
					_ = level_brush_handle_arm(
						.Face, face_index, x, y, origin, direction, face_world, pane, rect,
					)
				}
				level_geometry_marquee_cancel()
				return true
			}
		}
	} else if mode == .Vertex || mode == .Edge {
		if handle_kind, handle_index, handle_world, handle_ok :=
		   level_brush_viewport_pick_handle(x, y, rect, pane, mode); handle_ok {
			if ep := EXT.ep; ep != nil && ep.clear_selection != nil {
				ep.clear_selection(ep.instance)
			}
			selected := level_brush_viewport_select_handle(handle_kind, handle_index, additive, toggle)
			if selected {
				_ = level_brush_handle_arm(
					handle_kind, handle_index, x, y, origin, direction, handle_world, pane, rect,
				)
			}
			level_geometry_marquee_cancel()
			return true
		}
	}

	index, distance, hit := level_brush_surface_raycast(
		&LEVEL_DOC_VALUE.surface, origin, direction, 0,
	)
	if !hit {
		level_brush_viewport_release()
		level_brush_handle_release()
		return level_geometry_press_miss(rect, pane, x, y, mods)
	}

	sub_element := mode == .Vertex || mode == .Edge || mode == .Face
	id := LEVEL_DOC_VALUE.surface.brushes[index].id
	if sub_element {
		if len(LEVEL.selected_brush_ids) == 1 && LEVEL.selected_brush_ids[0] == id {
			// Keep the active brush; modifiers belong to element selection.
		} else if level_brush_selection_has(id) && len(LEVEL.selected_brush_ids) > 1 {
			// Collapse a leftover multi-selection so element editing targets the
			// clicked mesh instead of rejecting the press.
			level_brush_selection_set(id)
		} else {
			level_brush_viewport_select_brush(id, false, false)
		}
	} else {
		level_brush_viewport_select_brush(id, additive, toggle)
	}
	if len(LEVEL.selected_brush_ids) == 0 {
		level_brush_viewport_release()
		return level_geometry_press_miss(rect, pane, x, y, mods)
	}

	if sub_element {
		if len(LEVEL.selected_brush_ids) != 1 {
			level_brush_viewport_release()
			return true
		}
		brush_index := level_brush_index_by_id(LEVEL.selected_brush_ids[0])
		if brush_index < 0 {
			level_brush_viewport_release()
			return true
		}
		brush := &LEVEL_DOC_VALUE.surface.brushes[brush_index]
		level_brush_elements_sync()
		if mode == .Face {
			face_index, _, face_hit, face_ok := level_brush_face_raycast(brush, origin, direction)
			if face_ok {
				selected := level_brush_viewport_select_handle(.Face, face_index, additive, toggle)
				if selected {
					_ = level_brush_handle_arm(
						.Face, face_index, x, y, origin, direction, face_hit, pane, rect,
					)
				}
				level_geometry_marquee_cancel()
				return true
			}
		} else if handle_kind, handle_index, handle_world, handle_ok :=
		   level_brush_viewport_pick_handle(x, y, rect, pane, mode); handle_ok {
			selected := level_brush_viewport_select_handle(
				handle_kind, handle_index, additive, toggle,
			)
			if selected {
				_ = level_brush_handle_arm(
					handle_kind, handle_index, x, y, origin, direction, handle_world, pane, rect,
				)
			}
			level_geometry_marquee_cancel()
			return true
		}
		// A sub-element mode does not start a whole-brush drag; allow a box
		// selection over the rest of the surface instead.
		level_brush_viewport_release()
		return level_geometry_press_miss(rect, pane, x, y, mods)
	}

	if ep := EXT.ep; ep != nil && ep.clear_selection != nil {
		ep.clear_selection(ep.instance)
	}
	_ = level_brush_viewport_arm(x, y, origin, direction, distance, pane, rect)
	level_geometry_marquee_cancel()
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
	if !level_brush_selection_available() {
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
	_ = level_undo_push_brush_group(before, after, "Move primitives")
}
