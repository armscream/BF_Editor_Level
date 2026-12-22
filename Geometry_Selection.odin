// Sub-element selection for the active brush. Vertex and edge indices address
// the topology of the single selected brush; faces use stable authored face ids.
package BF_Editor_Level

import "core:fmt"

import CoreEditor "../../Core/Editor"

@(private)
level_brush_elements_clear :: proc() {
	clear(&LEVEL.brush_elem_vertices)
	clear(&LEVEL.brush_elem_edges)
	clear(&LEVEL.brush_elem_faces)
	LEVEL.brush_edit_fields.vertex_last = -1
	LEVEL.brush_edit_fields.edge_last = -1
	LEVEL.brush_edit_fields.edge_second_last = -1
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
		LEVEL.brush_edit_fields.vertex_last = len(LEVEL.brush_elem_vertices) > 0 ?
			i32(LEVEL.brush_elem_vertices[len(LEVEL.brush_elem_vertices) - 1]) : -1
		return false
	}
	level_brush_elements_add_vertex(index)
	return true
}

@(private)
level_brush_elements_toggle_edge :: proc(index: int) -> bool {
	if at := level_brush_element_edge_index(index); at >= 0 {
		ordered_remove(&LEVEL.brush_elem_edges, at)
		LEVEL.brush_edit_fields.edge_last = len(LEVEL.brush_elem_edges) > 0 ?
			i32(LEVEL.brush_elem_edges[len(LEVEL.brush_elem_edges) - 1]) : -1
		return false
	}
	level_brush_elements_add_edge(index)
	return true
}

@(private)
level_brush_elements_toggle_face :: proc(id: u32) -> bool {
	if at := level_brush_element_face_index(id); at >= 0 {
		ordered_remove(&LEVEL.brush_elem_faces, at)
		LEVEL.brush_face_fields.face_id = len(LEVEL.brush_elem_faces) > 0 ?
			LEVEL.brush_elem_faces[len(LEVEL.brush_elem_faces) - 1] : 0
		return false
	}
	level_brush_elements_add_face(id)
	return true
}

@(private)
level_brush_elements_select_vertex :: proc(index: int, additive, toggle: bool) -> bool {
	if toggle {
		selected := level_brush_elements_toggle_vertex(index)
		return selected
	}
	if !additive {
		clear(&LEVEL.brush_elem_vertices)
	}
	level_brush_elements_add_vertex(index)
	return true
}

@(private)
level_brush_elements_select_edge :: proc(index: int, additive, toggle: bool) -> bool {
	if toggle {
		selected := level_brush_elements_toggle_edge(index)
		return selected
	}
	if !additive {
		clear(&LEVEL.brush_elem_edges)
	}
	level_brush_elements_add_edge(index)
	return true
}

@(private)
level_brush_elements_select_face :: proc(face_id: u32, additive, toggle: bool) -> bool {
	if toggle {
		selected := level_brush_elements_toggle_face(face_id)
		return selected
	}
	if !additive {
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
// selected brush elements are dissolved into a smaller convex brush; with no
// element selection or in object/pivot mode the whole selected brushes go.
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
	if selected == 0 || (total > 0 && selected >= total) {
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
	level_brush_edit_commit_undo(brush, before, "Delete brush elements")
	level_brush_elements_clear()
	level_log("geometry: deleted selected brush elements\n", true)
	return true
}
