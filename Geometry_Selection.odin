// Sub-element selection for the active brush. Vertex and edge indices address
// the topology of the single selected brush; faces use stable authored face ids.
package BF_Editor_Level

import "core:fmt"
import "core:math"

import CoreEditor "../../Core/Editor"

@(private)
level_brush_elements_clear :: proc() {
	clear(&LEVEL.brush_elem_vertices)
	clear(&LEVEL.brush_elem_edges)
	clear(&LEVEL.brush_elem_faces)
	LEVEL.brush_edit_fields.vertex_last = -1
	LEVEL.brush_edit_fields.edge_last = -1
	LEVEL.brush_edit_fields.edge_second_last = -1
	LEVEL.brush_face_fields.face_id = 0
}

@(private)
level_brush_elements_clear_active :: proc() {
	switch LEVEL.brush_select_mode {
	case .Vertex:
		clear(&LEVEL.brush_elem_vertices)
		LEVEL.brush_edit_fields.vertex_last = -1
	case .Edge:
		clear(&LEVEL.brush_elem_edges)
		LEVEL.brush_edit_fields.edge_last = -1
	case .Face:
		clear(&LEVEL.brush_elem_faces)
		LEVEL.brush_face_fields.face_id = 0
	case .Object, .Pivot:
	}
}

@(private)
level_brush_elements_free :: proc() {
	delete(LEVEL.brush_elem_vertices)
	LEVEL.brush_elem_vertices = nil
	delete(LEVEL.brush_elem_edges)
	LEVEL.brush_elem_edges = nil
	delete(LEVEL.brush_elem_faces)
	LEVEL.brush_elem_faces = nil
	delete(LEVEL.brush_gizmo_vertices)
	LEVEL.brush_gizmo_vertices = nil
	delete(LEVEL.brush_gizmo_edges)
	LEVEL.brush_gizmo_edges = nil
	delete(LEVEL.brush_gizmo_faces)
	LEVEL.brush_gizmo_faces = nil
	delete(LEVEL.brush_gizmo_face_normals)
	LEVEL.brush_gizmo_face_normals = nil
	LEVEL.brush_marquee_pending = false
	LEVEL.brush_marquee_active = false
	LEVEL.brush_marquee_widget = 0
	LEVEL.brush_handle_local_delta = {}
	LEVEL.brush_gizmo_local_delta = {}
	LEVEL.brush_gizmo_elem_active = false
	LEVEL.brush_gizmo_brush_id = CoreEditor.LEVEL_OBJECT_ID_INVALID
}

@(private)
level_brush_element_vertex_index :: proc(index: int) -> int {
	for value, i in LEVEL.brush_elem_vertices {
		if value == index do return i
	}
	return -1
}

@(private)
level_brush_element_edge_index :: proc(index: int) -> int {
	for value, i in LEVEL.brush_elem_edges {
		if value == index do return i
	}
	return -1
}

@(private)
level_brush_element_face_index :: proc(id: u32) -> int {
	for value, i in LEVEL.brush_elem_faces {
		if value == id do return i
	}
	return -1
}

@(private)
level_brush_elements_has_vertex :: proc(index: int) -> bool {
	return level_brush_element_vertex_index(index) >= 0
}

@(private)
level_brush_elements_has_edge :: proc(index: int) -> bool {
	return level_brush_element_edge_index(index) >= 0
}

@(private)
level_brush_elements_has_face :: proc(id: u32) -> bool {
	return level_brush_element_face_index(id) >= 0
}

@(private)
level_brush_elements_add_vertex :: proc(index: int) {
	if level_brush_element_vertex_index(index) < 0 do append(&LEVEL.brush_elem_vertices, index)
	LEVEL.brush_edit_fields.vertex_last = i32(index)
}

@(private)
level_brush_elements_add_edge :: proc(index: int) {
	if level_brush_element_edge_index(index) < 0 do append(&LEVEL.brush_elem_edges, index)
	LEVEL.brush_edit_fields.edge_last = i32(index)
}

@(private)
level_brush_elements_add_face :: proc(id: u32) {
	if level_brush_element_face_index(id) < 0 do append(&LEVEL.brush_elem_faces, id)
	LEVEL.brush_face_fields.face_id = id
}

@(private)
level_brush_elements_toggle_vertex :: proc(index: int) -> bool {
	if at := level_brush_element_vertex_index(index); at >= 0 {
		ordered_remove(&LEVEL.brush_elem_vertices, at)
		if len(LEVEL.brush_elem_vertices) > 0 {
			LEVEL.brush_edit_fields.vertex_last =
				i32(LEVEL.brush_elem_vertices[len(LEVEL.brush_elem_vertices) - 1])
		} else {
			LEVEL.brush_edit_fields.vertex_last = -1
		}
		return false
	}
	level_brush_elements_add_vertex(index)
	return true
}

@(private)
level_brush_elements_toggle_edge :: proc(index: int) -> bool {
	if at := level_brush_element_edge_index(index); at >= 0 {
		ordered_remove(&LEVEL.brush_elem_edges, at)
		if len(LEVEL.brush_elem_edges) > 0 {
			LEVEL.brush_edit_fields.edge_last =
				i32(LEVEL.brush_elem_edges[len(LEVEL.brush_elem_edges) - 1])
		} else {
			LEVEL.brush_edit_fields.edge_last = -1
		}
		return false
	}
	level_brush_elements_add_edge(index)
	return true
}

@(private)
level_brush_elements_toggle_face :: proc(id: u32) -> bool {
	if at := level_brush_element_face_index(id); at >= 0 {
		ordered_remove(&LEVEL.brush_elem_faces, at)
		if len(LEVEL.brush_elem_faces) > 0 {
			LEVEL.brush_face_fields.face_id =
				LEVEL.brush_elem_faces[len(LEVEL.brush_elem_faces) - 1]
		} else {
			LEVEL.brush_face_fields.face_id = 0
		}
		return false
	}
	level_brush_elements_add_face(id)
	return true
}

@(private)
level_brush_elements_select_vertex :: proc(index: int, additive, toggle: bool) -> bool {
	if toggle do return level_brush_elements_toggle_vertex(index)
	if !additive {
		if level_brush_elements_has_vertex(index) && len(LEVEL.brush_elem_vertices) > 1 {
			return true
		}
		clear(&LEVEL.brush_elem_vertices)
	}
	level_brush_elements_add_vertex(index)
	return true
}

// level_brush_elements_select_loop_edges selects every edge parallel to
// `index`; on convex primitives this is the ring of edges running around the
// brush along the clicked edge direction.
@(private)
level_brush_elements_select_edge_loop :: proc(index: int, additive, toggle: bool) -> bool {
	brush, has_brush := level_brush_edit_single_brush()
	if !has_brush do return false
	topology, topo_error := level_brush_local_topology(brush, context.temp_allocator)
	defer if topo_error == .None do level_brush_topology_free(&topology)
	if topo_error != .None do return false
	if index < 0 || index >= len(topology.edges) do return false
	edge := topology.edges[index]
	if int(edge[0]) >= len(topology.vertices) || int(edge[1]) >= len(topology.vertices) {
		return false
	}
	a := topology.vertices[edge[0]]
	b := topology.vertices[edge[1]]
	direction := [3]f32{b[0] - a[0], b[1] - a[1], b[2] - a[2]}
	length := math.sqrt(brush_dot3(direction, direction))
	if length <= 1e-8 do return false
	direction = {direction[0] / length, direction[1] / length, direction[2] / length}

	loop := make([dynamic]int, 0, 8, context.temp_allocator)
	for candidate, i in topology.edges {
		if int(candidate[0]) >= len(topology.vertices) ||
		   int(candidate[1]) >= len(topology.vertices) {
			continue
		}
		ca := topology.vertices[candidate[0]]
		cb := topology.vertices[candidate[1]]
		cdir := [3]f32{cb[0] - ca[0], cb[1] - ca[1], cb[2] - ca[2]}
		clen := math.sqrt(brush_dot3(cdir, cdir))
		if clen <= 1e-8 do continue
		cdir = {cdir[0] / clen, cdir[1] / clen, cdir[2] / clen}
		if abs(brush_dot3(direction, cdir)) >= 0.999 do append(&loop, i)
	}
	if len(loop) == 0 do return false
	if toggle {
		was_selected := level_brush_elements_has_edge(index)
		for i in loop do _ = level_brush_elements_toggle_edge(i)
		return !was_selected
	}
	if !additive do clear(&LEVEL.brush_elem_edges)
	for i in loop do level_brush_elements_add_edge(i)
	return true
}

@(private)
level_brush_elements_select_edge :: proc(index: int, additive, toggle: bool) -> bool {
	if toggle do return level_brush_elements_toggle_edge(index)
	if !additive {
		if level_brush_elements_has_edge(index) && len(LEVEL.brush_elem_edges) > 1 {
			return true
		}
		clear(&LEVEL.brush_elem_edges)
	}
	level_brush_elements_add_edge(index)
	return true
}

@(private)
level_brush_elements_select_face :: proc(face_id: u32, additive, toggle: bool) -> bool {
	if toggle do return level_brush_elements_toggle_face(face_id)
	if !additive {
		if level_brush_elements_has_face(face_id) && len(LEVEL.brush_elem_faces) > 1 {
			return true
		}
		clear(&LEVEL.brush_elem_faces)
	}
	level_brush_elements_add_face(face_id)
	return true
}

// level_brush_elements_sync prunes sub-element selection against the active
// single brush and mirrors the primary entries into the legacy fields.
@(private)
level_brush_elements_sync :: proc() {
	level_brush_selection_prune()
	brush: ^LEVEL_BRUSH
	if len(LEVEL.selected_brush_ids) == 1 {
		index := level_brush_index_by_id(LEVEL.selected_brush_ids[0])
		if index >= 0 do brush = &LEVEL_DOC_VALUE.surface.brushes[index]
	}
	if brush == nil {
		if LEVEL.brush_elem_brush_id != CoreEditor.LEVEL_OBJECT_ID_INVALID {
			LEVEL.brush_elem_brush_id = CoreEditor.LEVEL_OBJECT_ID_INVALID
			level_brush_elements_clear()
		}
		LEVEL.brush_edit_fields.brush_id = CoreEditor.LEVEL_OBJECT_ID_INVALID
		LEVEL.brush_edit_fields.vertex_last = -1
		LEVEL.brush_edit_fields.edge_last = -1
		LEVEL.brush_edit_fields.edge_second_last = -1
		return
	}
	if LEVEL.brush_elem_brush_id != brush.id {
		LEVEL.brush_elem_brush_id = brush.id
		level_brush_elements_clear()
	}
	LEVEL.brush_edit_fields.brush_id = brush.id
	if !level_brush_kind_is_editable(brush.kind) {
		level_brush_elements_clear()
		return
	}
	topology, topo_error := level_brush_local_topology(brush, context.temp_allocator)
	defer if topo_error == .None do level_brush_topology_free(&topology)
	if topo_error != .None {
		level_brush_elements_clear()
		return
	}
	for i := len(LEVEL.brush_elem_vertices) - 1; i >= 0; i -= 1 {
		index := LEVEL.brush_elem_vertices[i]
		if index < 0 || index >= len(topology.vertices) do ordered_remove(&LEVEL.brush_elem_vertices, i)
	}
	for i := len(LEVEL.brush_elem_edges) - 1; i >= 0; i -= 1 {
		index := LEVEL.brush_elem_edges[i]
		if index < 0 || index >= len(topology.edges) do ordered_remove(&LEVEL.brush_elem_edges, i)
	}
	for i := len(LEVEL.brush_elem_faces) - 1; i >= 0; i -= 1 {
		id := LEVEL.brush_elem_faces[i]
		if level_brush_face_index_by_id(brush, id) < 0 do ordered_remove(&LEVEL.brush_elem_faces, i)
	}
	if len(LEVEL.brush_elem_vertices) > 0 {
		LEVEL.brush_edit_fields.vertex_last =
			i32(LEVEL.brush_elem_vertices[len(LEVEL.brush_elem_vertices) - 1])
	} else {
		LEVEL.brush_edit_fields.vertex_last = -1
	}
	if len(LEVEL.brush_elem_edges) > 0 {
		LEVEL.brush_edit_fields.edge_last =
			i32(LEVEL.brush_elem_edges[len(LEVEL.brush_elem_edges) - 1])
	} else {
		LEVEL.brush_edit_fields.edge_last = -1
	}
	if len(LEVEL.brush_elem_faces) > 0 {
		LEVEL.brush_face_fields.face_id = LEVEL.brush_elem_faces[len(LEVEL.brush_elem_faces) - 1]
	}
}

// level_brush_elements_remap carries selected vertex and edge indices across an
// edit that rebuilt the hull, matching them to the nearest new topology.
@(private)
level_brush_elements_remap :: proc(
	brush: ^LEVEL_BRUSH,
	before: ^LEVEL_BRUSH_STATE,
	delta: [3]f32,
) {
	if brush == nil || before == nil do return
	if len(LEVEL.brush_elem_vertices) == 0 && len(LEVEL.brush_elem_edges) == 0 do return
	old_brush := LEVEL_BRUSH {
		kind          = before.kind,
		position      = before.position,
		rotation      = before.rotation,
		size          = before.size,
		param         = before.param,
		planes        = before.planes,
		faces         = before.faces,
		face_vertices = before.face_vertices,
	}
	old_topology, old_error := level_brush_local_topology(&old_brush, context.temp_allocator)
	defer if old_error == .None do level_brush_topology_free(&old_topology)
	new_topology, new_error := level_brush_local_topology(brush, context.temp_allocator)
	defer if new_error == .None do level_brush_topology_free(&new_topology)
	if old_error != .None || new_error != .None do return

	eps := f32(1e-3)
	eps2 := eps * eps
	nearest_vertex :: proc(topology: ^BRUSH_TOPOLOGY, target: [3]f32, max_sq: f32) -> int {
		best := -1
		best_sq := max_sq
		for vertex, i in topology.vertices {
			dx := vertex[0] - target[0]
			dy := vertex[1] - target[1]
			dz := vertex[2] - target[2]
			dist_sq := dx * dx + dy * dy + dz * dz
			if dist_sq > best_sq do continue
			best_sq = dist_sq
			best = i
		}
		return best
	}

	if len(LEVEL.brush_elem_vertices) > 0 {
		mapped := make([dynamic]int, 0, len(LEVEL.brush_elem_vertices), context.temp_allocator)
		for index in LEVEL.brush_elem_vertices {
			if index < 0 || index >= len(old_topology.vertices) do continue
			target := old_topology.vertices[index]
			for axis in 0 ..< 3 do target[axis] += delta[axis]
			new_index := nearest_vertex(&new_topology, target, eps2)
			if new_index < 0 do continue
			seen := false
			for existing in mapped do if existing == new_index do seen = true
			if !seen do append(&mapped, new_index)
		}
		clear(&LEVEL.brush_elem_vertices)
		for index in mapped do append(&LEVEL.brush_elem_vertices, index)
	}
	if len(LEVEL.brush_elem_edges) > 0 {
		mapped := make([dynamic]int, 0, len(LEVEL.brush_elem_edges), context.temp_allocator)
		for edge_index in LEVEL.brush_elem_edges {
			if edge_index < 0 || edge_index >= len(old_topology.edges) do continue
			old_edge := old_topology.edges[edge_index]
			if int(old_edge[0]) >= len(old_topology.vertices) ||
			   int(old_edge[1]) >= len(old_topology.vertices) {
				continue
			}
			a := old_topology.vertices[old_edge[0]]
			b := old_topology.vertices[old_edge[1]]
			for axis in 0 ..< 3 {
				a[axis] += delta[axis]
				b[axis] += delta[axis]
			}
			a_index := nearest_vertex(&new_topology, a, eps2)
			b_index := nearest_vertex(&new_topology, b, eps2)
			if a_index < 0 || b_index < 0 || a_index == b_index do continue
			for new_edge, i in new_topology.edges {
				ea := int(new_edge[0])
				eb := int(new_edge[1])
				if !((ea == a_index && eb == b_index) || (ea == b_index && eb == a_index)) {
					continue
				}
				seen := false
				for existing in mapped do if existing == i do seen = true
				if !seen do append(&mapped, i)
				break
			}
		}
		clear(&LEVEL.brush_elem_edges)
		for index in mapped do append(&LEVEL.brush_elem_edges, index)
	}
	if len(LEVEL.brush_elem_vertices) > 0 {
		LEVEL.brush_edit_fields.vertex_last =
			i32(LEVEL.brush_elem_vertices[len(LEVEL.brush_elem_vertices) - 1])
	} else {
		LEVEL.brush_edit_fields.vertex_last = -1
	}
	if len(LEVEL.brush_elem_edges) > 0 {
		LEVEL.brush_edit_fields.edge_last =
			i32(LEVEL.brush_elem_edges[len(LEVEL.brush_elem_edges) - 1])
	} else {
		LEVEL.brush_edit_fields.edge_last = -1
	}
}

// level_brush_elements_centroid_world returns the median world position of the
// active mode's selected vertices, edge midpoints or face centroids.
@(private)
level_brush_elements_centroid_world :: proc(brush: ^LEVEL_BRUSH) -> (center: [3]f32, ok: bool) {
	if brush == nil do return {}, false
	switch LEVEL.brush_select_mode {
	case .Vertex:
		if len(LEVEL.brush_elem_vertices) == 0 do return {}, false
		topology, topo_error := level_brush_local_topology(brush, context.temp_allocator)
		defer if topo_error == .None do level_brush_topology_free(&topology)
		if topo_error != .None do return {}, false
		count := 0
		for index in LEVEL.brush_elem_vertices {
			if index < 0 || index >= len(topology.vertices) do continue
			world := level_brush_local_to_world(brush, topology.vertices[index])
			for axis in 0 ..< 3 do center[axis] += world[axis]
			count += 1
		}
		if count == 0 do return {}, false
		for axis in 0 ..< 3 do center[axis] /= f32(count)
		return center, true
	case .Edge:
		if len(LEVEL.brush_elem_edges) == 0 do return {}, false
		topology, topo_error := level_brush_local_topology(brush, context.temp_allocator)
		defer if topo_error == .None do level_brush_topology_free(&topology)
		if topo_error != .None do return {}, false
		count := 0
		for index in LEVEL.brush_elem_edges {
			if index < 0 || index >= len(topology.edges) do continue
			edge := topology.edges[index]
			if int(edge[0]) >= len(topology.vertices) ||
			   int(edge[1]) >= len(topology.vertices) {
				continue
			}
			a := level_brush_local_to_world(brush, topology.vertices[edge[0]])
			b := level_brush_local_to_world(brush, topology.vertices[edge[1]])
			for axis in 0 ..< 3 do center[axis] += (a[axis] + b[axis]) * 0.5
			count += 1
		}
		if count == 0 do return {}, false
		for axis in 0 ..< 3 do center[axis] /= f32(count)
		return center, true
	case .Face:
		if len(LEVEL.brush_elem_faces) == 0 do return {}, false
		count := 0
		for id in LEVEL.brush_elem_faces {
			index := level_brush_face_index_by_id(brush, id)
			if index < 0 do continue
			centroid, centroid_ok := level_brush_face_centroid(brush, brush.faces[index])
			if !centroid_ok do continue
			for axis in 0 ..< 3 do center[axis] += centroid[axis]
			count += 1
		}
		if count == 0 do return {}, false
		for axis in 0 ..< 3 do center[axis] /= f32(count)
		return center, true
	case .Object, .Pivot:
	}
	return {}, false
}

// level_brush_delete_selected_elements applies Delete to the active mode:
// selected brush elements are dissolved into a smaller convex brush; in
// object/pivot mode, or when every element is selected, the whole brush goes.
@(private)
level_brush_delete_selected_elements :: proc() -> bool {
	level_brush_selection_prune()
	if len(LEVEL.selected_brush_ids) == 0 do return false
	level_brush_elements_sync()
	mode := LEVEL.brush_select_mode
	if mode == .Object || mode == .Pivot do return level_brush_delete_selected() > 0
	if len(LEVEL.selected_brush_ids) != 1 do return level_brush_delete_selected() > 0
	brush, has_brush := level_brush_edit_single_brush()
	if !has_brush || !level_brush_kind_is_editable(brush.kind) {
		return level_brush_delete_selected() > 0
	}

	selected := 0
	total := 0
	switch mode {
	case .Vertex:
		selected = len(LEVEL.brush_elem_vertices)
		topology, err := level_brush_local_topology(brush, context.temp_allocator)
		defer if err == .None do level_brush_topology_free(&topology)
		if err == .None do total = len(topology.vertices)
	case .Edge:
		selected = len(LEVEL.brush_elem_edges)
		topology, err := level_brush_local_topology(brush, context.temp_allocator)
		defer if err == .None do level_brush_topology_free(&topology)
		if err == .None do total = len(topology.edges)
	case .Face:
		selected = len(LEVEL.brush_elem_faces)
		total = len(brush.faces)
	case .Object, .Pivot:
	}
	if selected == 0 {
		level_log("geometry: select vertices, edges or faces to delete\n", true)
		return true
	}
	if total > 0 && selected >= total {
		return level_brush_delete_selected() > 0
	}

	before := level_brush_state_capture(brush, EXT.allocator)
	error, deleted := level_brush_delete_elements(
		brush, LEVEL.brush_elem_vertices[:], LEVEL.brush_elem_edges[:],
		LEVEL.brush_elem_faces[:], EXT.allocator,
	)
	if !deleted {
		level_brush_state_free(&before, EXT.allocator)
		level_log(
			fmt.tprintf(
				"geometry: delete elements failed: %s\n", level_brush_edit_error_text(error),
			),
			true,
		)
		return true
	}
	level_brush_edit_commit_undo(brush, before, "Delete primitive elements")
	level_brush_elements_clear()
	level_log("geometry: deleted selected primitive elements\n", true)
	return true
}
