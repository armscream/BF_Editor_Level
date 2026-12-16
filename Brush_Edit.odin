// Convex brush edit operations: face push/pull (extrude/inset), constrained
// vertex moves and edge bevels. Edits keep the plane-set representation and
// reject non-planar, degenerate or topology-changing results.
package BF_Editor_Level

import "core:math"
import "core:mem"
import mth "../../Core/BF_Math"

@(private)
LEVEL_BRUSH_EDIT_ERROR :: enum u8 {
	None,
	Invalid_Brush,
	Unsupported_Kind,
	Invalid_Face,
	Invalid_Vertex,
	Invalid_Edge,
	Non_Planar_Face,
	Degenerate,
	Topology_Changed,
}

@(private)
level_brush_edit_error_text :: proc(error: LEVEL_BRUSH_EDIT_ERROR) -> string {
	switch error {
	case .None:             return "ok"
	case .Invalid_Brush:    return "no valid brush"
	case .Unsupported_Kind: return "Stairs brushes are unsupported"
	case .Invalid_Face:     return "face not found"
	case .Invalid_Vertex:   return "vertex not found"
	case .Invalid_Edge:     return "edge not found"
	case .Non_Planar_Face:  return "edit would make a face non-planar"
	case .Degenerate:       return "edit would make the brush degenerate"
	case .Topology_Changed: return "edit would change the brush topology"
	}
	return "unknown brush edit error"
}

@(private)
level_brush_local_topology :: proc(
	brush: ^LEVEL_BRUSH,
	allocator := context.allocator,
) -> (topology: BRUSH_TOPOLOGY, error: BRUSH_TOPOLOGY_ERROR) {
	if brush == nil do return {}, .Too_Few_Planes
	local, ok := level_brush_local_planes(brush, allocator)
	if !ok {
		if brush.kind == .Stairs do return {}, .Unsupported_Kind
		return {}, .Too_Few_Planes
	}
	defer delete(local, allocator)
	return level_brush_topology_build(local, allocator)
}

@(private)
brush_topology_volume :: proc(topology: ^BRUSH_TOPOLOGY) -> f32 {
	volume := f32(0)
	for face in topology.faces {
		if face.count < 3 do continue
		a := topology.vertices[topology.indices[face.first]]
		for i in 1 ..< int(face.count) - 1 {
			b := topology.vertices[topology.indices[face.first + i]]
			c := topology.vertices[topology.indices[face.first + i + 1]]
			volume += brush_dot3(a, mth.vec3_cross(b, c)) / 6.0
		}
	}
	return abs(volume)
}

// level_brush_convert_to_convex promotes a primitive brush to its explicit
// local plane set so geometric edits can rewrite individual planes.
@(private)
level_brush_convert_to_convex :: proc(
	brush: ^LEVEL_BRUSH,
	allocator := context.allocator,
) -> (error: LEVEL_BRUSH_EDIT_ERROR, ok: bool) {
	if brush == nil do return .Invalid_Brush, false
	if brush.kind == .Stairs do return .Unsupported_Kind, false
	if brush.kind == .Convex && len(brush.planes) >= 4 {
		brush_normalize_planes(brush.planes)
		level_brush_sync_faces(brush, allocator)
		return .None, true
	}
	local, local_ok := level_brush_local_planes(brush, allocator)
	if !local_ok do return .Unsupported_Kind, false
	brush_normalize_planes(local)
	if len(local) < 4 {
		delete(local, allocator)
		return .Degenerate, false
	}
	if brush.planes != nil do delete(brush.planes, allocator)
	brush.planes = local
	brush.kind = .Convex
	level_brush_sync_faces(brush, allocator)
	return .None, true
}

// level_brush_edit_work clones a brush and promotes it to a convex plane set
// for a trial edit. The original brush is only replaced when the edit succeeds.
@(private)
level_brush_edit_work :: proc(
	brush: ^LEVEL_BRUSH,
	allocator: mem.Allocator,
) -> (work: LEVEL_BRUSH, error: LEVEL_BRUSH_EDIT_ERROR, ok: bool) {
	if brush == nil do return {}, .Invalid_Brush, false
	work = level_brush_clone(brush, allocator)
	convert_error, converted := level_brush_convert_to_convex(&work, allocator)
	if !converted {
		level_brush_free(&work, allocator)
		return {}, convert_error, false
	}
	return work, .None, true
}

@(private)
level_brush_edit_commit :: proc(
	brush: ^LEVEL_BRUSH,
	work: ^LEVEL_BRUSH,
	allocator: mem.Allocator,
) {
	level_brush_free(brush, allocator)
	brush^ = work^
	work^ = {}
}

// level_brush_face_push moves one face plane along its outward normal by
// `offset` (positive extrudes, negative insets). The edit is rejected if the
// resulting half-space set is not a valid convex solid.
@(private)
level_brush_face_push :: proc(
	brush: ^LEVEL_BRUSH,
	face_id: u32,
	offset: f32,
	allocator := context.allocator,
) -> (error: LEVEL_BRUSH_EDIT_ERROR, ok: bool) {
	work, work_error, work_ok := level_brush_edit_work(brush, allocator)
	if !work_ok do return work_error, false
	defer level_brush_free(&work, allocator)
	if len(work.faces) == 0 do return .Invalid_Face, false
	face_index := level_brush_face_index_by_id(&work, face_id)
	if face_index < 0 do return .Invalid_Face, false

	face_plane, plane_ok := brush_face_local_plane(&work, work.faces[face_index])
	if !plane_ok do return .Degenerate, false
	plane_index := -1
	for plane, i in work.planes {
		if brush_plane_match(plane, face_plane) {
			plane_index = i
			break
		}
	}
	if plane_index < 0 do return .Degenerate, false

	candidate := make([]LEVEL_PLANE, len(work.planes), allocator)
	defer delete(candidate, allocator)
	copy(candidate, work.planes)
	candidate[plane_index] = {
		normal   = face_plane.normal,
		distance = face_plane.distance + offset,
	}

	topology, topo_error := level_brush_topology_build(candidate, allocator)
	defer level_brush_topology_free(&topology)
	if topo_error != .None do return .Degenerate, false
	if len(topology.faces) != len(candidate) do return .Degenerate, false
	if !(brush_topology_volume(&topology) > 1e-6) do return .Degenerate, false

	replacement := make([]LEVEL_PLANE, len(candidate), allocator)
	copy(replacement, candidate)
	if work.planes != nil do delete(work.planes, allocator)
	work.planes = replacement
	level_brush_sync_faces(&work, allocator)
	level_brush_edit_commit(brush, &work, allocator)
	return .None, true
}

// level_brush_vertex_positions returns the brush's local-space topology
// vertices. The caller owns the slice.
@(private)
level_brush_vertex_positions :: proc(
	brush: ^LEVEL_BRUSH,
	allocator := context.allocator,
) -> (positions: [][3]f32, ok: bool) {
	if brush == nil || brush.kind == .Stairs do return nil, false
	topology, error := level_brush_local_topology(brush, allocator)
	defer level_brush_topology_free(&topology)
	if error != .None do return nil, false
	positions = make([][3]f32, len(topology.vertices), allocator)
	copy(positions, topology.vertices[:])
	return positions, true
}

// level_brush_vertex_move moves one topology vertex to a local-space position.
// Every incident face must stay planar and the convex topology must keep the
// same face/vertex counts.
@(private)
level_brush_vertex_move :: proc(
	brush: ^LEVEL_BRUSH,
	vertex_index: int,
	position: [3]f32,
	allocator := context.allocator,
) -> (error: LEVEL_BRUSH_EDIT_ERROR, ok: bool) {
	work, work_error, work_ok := level_brush_edit_work(brush, allocator)
	if !work_ok do return work_error, false
	defer level_brush_free(&work, allocator)

	topology, topo_error := level_brush_local_topology(&work, allocator)
	defer level_brush_topology_free(&topology)
	if topo_error != .None do return .Degenerate, false
	if vertex_index < 0 || vertex_index >= len(topology.vertices) do return .Invalid_Vertex, false
	if len(topology.faces) != len(work.faces) do return .Degenerate, false

	old_position := topology.vertices[vertex_index]
	eps := BRUSH_TOPOLOGY_EPSILON
	eps2 := eps * eps
	new_vertices := make([][3]f32, len(work.face_vertices), allocator)
	defer delete(new_vertices, allocator)
	copy(new_vertices, work.face_vertices)
	affected := make([]bool, len(work.faces), allocator)
	defer delete(affected)
	moved := 0
	for face, face_index in work.faces {
		first := int(face.first)
		count := int(face.count)
		if first < 0 || count < 3 || first + count > len(new_vertices) {
			return .Degenerate, false
		}
		for k in 0 ..< count {
			vertex := new_vertices[first + k]
			dx := vertex[0] - old_position[0]
			dy := vertex[1] - old_position[1]
			dz := vertex[2] - old_position[2]
			if dx * dx + dy * dy + dz * dz <= eps2 {
				new_vertices[first + k] = position
				affected[face_index] = true
				moved += 1
			}
		}
	}
	if moved == 0 do return .Invalid_Vertex, false

	candidate := make([]LEVEL_PLANE, len(work.planes), allocator)
	defer delete(candidate, allocator)
	copy(candidate, work.planes)

	planarity_eps := f32(1e-4)
	for face, face_index in work.faces {
		if !affected[face_index] do continue
		first := int(face.first)
		count := int(face.count)
		loop := new_vertices[first:first + count]
		plane, plane_ok := brush_plane_from_points(loop)
		if !plane_ok do return .Degenerate, false
		for point in loop {
			if abs(brush_dot3(plane.normal, point) - plane.distance) > planarity_eps {
				return .Non_Planar_Face, false
			}
		}
		// Replace the plane this face came from via topology face order.
		if face_index >= len(topology.faces) do return .Degenerate, false
		plane_index := topology.faces[face_index].plane_index
		if plane_index < 0 || plane_index >= len(candidate) do return .Degenerate, false
		candidate[plane_index] = plane
	}

	new_topology, new_error := level_brush_topology_build(candidate, allocator)
	defer level_brush_topology_free(&new_topology)
	if new_error != .None do return .Degenerate, false
	if len(new_topology.vertices) != len(topology.vertices) ||
	   len(new_topology.faces) != len(topology.faces) {
		return .Topology_Changed, false
	}
	if !(brush_topology_volume(&new_topology) > 1e-6) do return .Degenerate, false
	found := false
	for vertex in new_topology.vertices {
		dx := vertex[0] - position[0]
		dy := vertex[1] - position[1]
		dz := vertex[2] - position[2]
		if dx * dx + dy * dy + dz * dz <= eps2 * 16 {
			found = true
			break
		}
	}
	if !found do return .Topology_Changed, false

	replacement := make([]LEVEL_PLANE, len(candidate), allocator)
	copy(replacement, candidate)
	if work.planes != nil do delete(work.planes, allocator)
	work.planes = replacement
	level_brush_sync_faces(&work, allocator)
	level_brush_edit_commit(brush, &work, allocator)
	return .None, true
}

// level_brush_edge_bevel cuts the edge at `edge_index` with a plane bisecting
// its two adjacent faces. The edge becomes a new convex face.
@(private)
level_brush_edge_bevel :: proc(
	brush: ^LEVEL_BRUSH,
	edge_index: int,
	depth: f32,
	allocator := context.allocator,
) -> (error: LEVEL_BRUSH_EDIT_ERROR, ok: bool) {
	if !(depth > 0) do return .Degenerate, false
	work, work_error, work_ok := level_brush_edit_work(brush, allocator)
	if !work_ok do return work_error, false
	defer level_brush_free(&work, allocator)

	topology, topo_error := level_brush_local_topology(&work, allocator)
	defer level_brush_topology_free(&topology)
	if topo_error != .None do return .Degenerate, false
	if edge_index < 0 || edge_index >= len(topology.edges) do return .Invalid_Edge, false
	edge := topology.edges[edge_index]

	adjacent: [2]int = {-1, -1}
	adjacent_count := 0
	for face in topology.faces {
		has_a := false
		has_b := false
		for k in 0 ..< int(face.count) {
			index := topology.indices[face.first + k]
			if index == edge[0] do has_a = true
			if index == edge[1] do has_b = true
		}
		if !has_a || !has_b do continue
		plane_index := face.plane_index
		if plane_index < 0 || plane_index >= len(work.planes) do return .Degenerate, false
		if adjacent_count >= 2 do return .Degenerate, false
		adjacent[adjacent_count] = plane_index
		adjacent_count += 1
	}
	if adjacent_count != 2 do return .Invalid_Edge, false
	if adjacent[0] == adjacent[1] do return .Invalid_Edge, false

	n1 := work.planes[adjacent[0]].normal
	n2 := work.planes[adjacent[1]].normal
	sum := [3]f32{n1[0] + n2[0], n1[1] + n2[1], n1[2] + n2[2]}
	length := math.sqrt(brush_dot3(sum, sum))
	if length < BRUSH_TOPOLOGY_EPSILON do return .Degenerate, false
	normal := [3]f32{sum[0] / length, sum[1] / length, sum[2] / length}
	edge_point := topology.vertices[edge[0]]
	plane := LEVEL_PLANE {
		normal   = normal,
		distance = brush_dot3(normal, edge_point) - depth,
	}

	candidate := make([]LEVEL_PLANE, len(work.planes) + 1, allocator)
	defer delete(candidate, allocator)
	copy(candidate[:len(work.planes)], work.planes)
	candidate[len(work.planes)] = plane

	new_topology, new_error := level_brush_topology_build(candidate, allocator)
	defer level_brush_topology_free(&new_topology)
	if new_error != .None do return .Degenerate, false
	if len(new_topology.faces) != len(topology.faces) + 1 do return .Topology_Changed, false
	new_volume := brush_topology_volume(&new_topology)
	old_volume := brush_topology_volume(&topology)
	if !(new_volume > 1e-6) || !(new_volume < old_volume) do return .Degenerate, false

	replacement := make([]LEVEL_PLANE, len(candidate), allocator)
	copy(replacement, candidate)
	if work.planes != nil do delete(work.planes, allocator)
	work.planes = replacement
	level_brush_sync_faces(&work, allocator)
	level_brush_edit_commit(brush, &work, allocator)
	return .None, true
}
