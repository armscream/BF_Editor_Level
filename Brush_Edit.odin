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
	Non_Coplanar_Edges,
	Invalid_Bridge,
	Degenerate,
	Topology_Changed,
}

@(private)
level_brush_edit_error_text :: proc(error: LEVEL_BRUSH_EDIT_ERROR) -> string {
	switch error {
	case .None:             return "ok"
	case .Invalid_Brush:    return "no valid primitive"
	case .Unsupported_Kind: return "This primitive kind has no convex topology"
	case .Invalid_Face:     return "face not found"
	case .Invalid_Vertex:   return "vertex not found"
	case .Invalid_Edge:        return "edge not found"
	case .Non_Planar_Face:     return "edit would make a face non-planar"
	case .Non_Coplanar_Edges:  return "selected edges are not coplanar"
	case .Invalid_Bridge:      return "selected edges do not define a cutting plane"
	case .Degenerate:          return "edit would make the primitive degenerate"
	case .Topology_Changed: return "edit would change the primitive topology"
	}
	return "unknown primitive edit error"
}

@(private)
level_brush_kind_is_editable :: proc(kind: LEVEL_BRUSH_KIND) -> bool {
	return kind != .Stairs && !level_brush_kind_is_mesh_primitive(kind)
}

@(private)
level_brush_local_topology :: proc(
	brush: ^LEVEL_BRUSH,
	allocator := context.allocator,
) -> (topology: BRUSH_TOPOLOGY, error: BRUSH_TOPOLOGY_ERROR) {
	if brush == nil do return {}, .Too_Few_Planes
	if brush.kind == .Mesh {
		return level_brush_mesh_topology_build(brush, false, allocator)
	}
	local, ok := level_brush_local_planes(brush, allocator)
	if !ok {
		if brush.kind == .Stairs || level_brush_kind_is_mesh_primitive(brush.kind) {
			return {}, .Unsupported_Kind
		}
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
	if brush.kind == .Stairs || level_brush_kind_is_mesh_primitive(brush.kind) {
		return .Unsupported_Kind, false
	}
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

// level_brush_ensure_mesh converts a convex-capable brush to its explicit
// editable mesh form, preserving ids, materials, UVs and face records. A mesh
// brush keeps the same object id so edits never split one object into several.
@(private)
level_brush_ensure_mesh :: proc(
	brush: ^LEVEL_BRUSH,
	allocator := context.allocator,
) -> bool {
	if brush == nil do return false
	if brush.kind == .Mesh do return len(brush.faces) > 0
	if !level_brush_kind_is_editable(brush.kind) do return false
	// Face loops are derived from the primitive's topology; refresh them before
	// detaching planes so mesh edits operate on the current surface.
	if !level_brush_sync_faces(brush, allocator) do return false
	if len(brush.faces) == 0 do return false
	if brush.planes != nil do delete(brush.planes, allocator)
	brush.planes = nil
	brush.kind = .Mesh
	return true
}

// level_brush_prepare_mesh converts a primitive to mesh form for sub-element
// editing. Convex-capable primitives are accepted; composite and mesh-primitive
// kinds are rejected.
@(private)
level_brush_prepare_mesh :: proc(
	brush: ^LEVEL_BRUSH,
	allocator := context.allocator,
) -> (error: LEVEL_BRUSH_EDIT_ERROR, ok: bool) {
	if brush == nil do return .Invalid_Brush, false
	if brush.kind == .Mesh {
		if len(brush.faces) == 0 do return .Invalid_Brush, false
		return .None, true
	}
	if !level_brush_kind_is_editable(brush.kind) do return .Unsupported_Kind, false
	if !level_brush_ensure_mesh(brush, allocator) do return .Unsupported_Kind, false
	return .None, true
}

// level_brush_mesh_points_move moves every mesh loop vertex matching an entry
// in old_points to the matching new_points position. The edit is atomic.
@(private)
level_brush_mesh_points_move :: proc(
	brush: ^LEVEL_BRUSH,
	old_points, new_points: [][3]f32,
	allocator := context.allocator,
) -> (error: LEVEL_BRUSH_EDIT_ERROR, ok: bool) {
	if brush == nil || brush.kind != .Mesh do return .Invalid_Brush, false
	if len(old_points) == 0 || len(old_points) != len(new_points) {
		return .Invalid_Vertex, false
	}
	next := make([][3]f32, len(brush.face_vertices), allocator)
	copy(next, brush.face_vertices)
	eps2 := BRUSH_TOPOLOGY_EPSILON * BRUSH_TOPOLOGY_EPSILON
	moved := 0
	for &point in next {
		for old, i in old_points {
			dx := point[0] - old[0]
			dy := point[1] - old[1]
			dz := point[2] - old[2]
			if dx * dx + dy * dy + dz * dz > eps2 do continue
			point = new_points[i]
			moved += 1
			break
		}
	}
	if moved == 0 {
		delete(next, allocator)
		return .Invalid_Vertex, false
	}
	if brush.face_vertices != nil do delete(brush.face_vertices, allocator)
	brush.face_vertices = next
	return .None, true
}

// level_brush_mesh_faces_push_offsets moves every selected face's loop
// vertices along that face's normal. Shared vertices accumulate their offsets.
@(private)
level_brush_mesh_faces_push_offsets :: proc(
	brush: ^LEVEL_BRUSH,
	face_ids: []u32,
	offsets: []f32,
	allocator := context.allocator,
) -> (error: LEVEL_BRUSH_EDIT_ERROR, ok: bool) {
	if brush == nil || brush.kind != .Mesh do return .Invalid_Brush, false
	if len(face_ids) == 0 || len(face_ids) != len(offsets) do return .Invalid_Face, false
	old_points := make([dynamic][3]f32, 0, len(face_ids) * 4, allocator)
	defer delete(old_points)
	new_points := make([dynamic][3]f32, 0, len(face_ids) * 4, allocator)
	defer delete(new_points)
	eps2 := BRUSH_TOPOLOGY_EPSILON * BRUSH_TOPOLOGY_EPSILON
	matched := false
	for face_id, i in face_ids {
		face_index := level_brush_face_index_by_id(brush, face_id)
		if face_index < 0 do continue
		loop := brush_face_loop(brush, brush.faces[face_index])
		if len(loop) < 3 do continue
		plane, plane_ok := brush_plane_from_points(loop)
		if !plane_ok do return .Degenerate, false
		delta := [3]f32 {
			plane.normal[0] * offsets[i],
			plane.normal[1] * offsets[i],
			plane.normal[2] * offsets[i],
		}
		matched = true
		for point in loop {
			found := -1
			for old, oi in old_points {
				dx := point[0] - old[0]
				dy := point[1] - old[1]
				dz := point[2] - old[2]
				if dx * dx + dy * dy + dz * dz <= eps2 {
					found = oi
					break
				}
			}
			if found < 0 {
				append(&old_points, point)
				append(&new_points, [3]f32{point[0] + delta[0], point[1] + delta[1], point[2] + delta[2]})
			} else {
				new_points[found] = {
					new_points[found][0] + delta[0],
					new_points[found][1] + delta[1],
					new_points[found][2] + delta[2],
				}
			}
		}
	}
	if !matched do return .Invalid_Face, false
	return level_brush_mesh_points_move(brush, old_points[:], new_points[:], allocator)
}

// level_brush_mesh_delete_elements removes faces touched by selected mesh
// vertices, edges or faces. Remaining faces keep their authored records.
@(private)
level_brush_mesh_delete_elements :: proc(
	brush: ^LEVEL_BRUSH,
	vertices, edges: []int,
	faces: []u32,
	allocator := context.allocator,
) -> (error: LEVEL_BRUSH_EDIT_ERROR, ok: bool) {
	if brush == nil || brush.kind != .Mesh do return .Invalid_Brush, false
	if len(vertices) == 0 && len(edges) == 0 && len(faces) == 0 {
		return .Invalid_Vertex, false
	}
	topology, topo_error := level_brush_local_topology(brush, allocator)
	defer level_brush_topology_free(&topology)
	if topo_error != .None do return .Degenerate, false

	remove := make([]bool, len(brush.faces), allocator)
	defer delete(remove, allocator)
	for face_id in faces {
		index := level_brush_face_index_by_id(brush, face_id)
		if index >= 0 do remove[index] = true
	}
	selected_vertices := make([dynamic][3]f32, 0, len(vertices), allocator)
	defer delete(selected_vertices)
	for vertex_index in vertices {
		if vertex_index >= 0 && vertex_index < len(topology.vertices) {
			append(&selected_vertices, topology.vertices[vertex_index])
		}
	}
	selected_edges := make([dynamic][2][3]f32, 0, len(edges), allocator)
	defer delete(selected_edges)
	for edge_index in edges {
		if edge_index < 0 || edge_index >= len(topology.edges) do continue
		edge := topology.edges[edge_index]
		if int(edge[0]) >= len(topology.vertices) || int(edge[1]) >= len(topology.vertices) {
			continue
		}
		append(&selected_edges, [2][3]f32{topology.vertices[edge[0]], topology.vertices[edge[1]]})
	}
	eps2 := BRUSH_TOPOLOGY_EPSILON * BRUSH_TOPOLOGY_EPSILON
	same_point :: proc(a, b: [3]f32, eps2: f32) -> bool {
		dx := a[0] - b[0]
		dy := a[1] - b[1]
		dz := a[2] - b[2]
		return dx * dx + dy * dy + dz * dz <= eps2
	}
	for face, face_index in brush.faces {
		if remove[face_index] do continue
		loop := brush_face_loop(brush, face)
		if len(loop) < 3 do continue
		matched := false
		for point in loop {
			for selected in selected_vertices {
				if same_point(point, selected, eps2) {
					matched = true
					break
				}
			}
			if matched do break
		}
		if !matched {
			for k in 0 ..< len(loop) {
				a := loop[k]
				b := loop[(k + 1) % len(loop)]
				for edge in selected_edges {
					if (same_point(a, edge[0], eps2) && same_point(b, edge[1], eps2)) ||
					   (same_point(a, edge[1], eps2) && same_point(b, edge[0], eps2)) {
						matched = true
						break
					}
				}
				if matched do break
			}
		}
		if matched do remove[face_index] = true
	}
	remaining := 0
	for value in remove do if !value do remaining += 1
	if remaining == len(brush.faces) do return .Invalid_Face, false
	if remaining == 0 do return .Degenerate, false

	new_faces := make([dynamic]LEVEL_BRUSH_FACE, 0, remaining, allocator)
	new_vertices := make([dynamic][3]f32, 0, len(brush.face_vertices), allocator)
	defer delete(new_faces)
	defer delete(new_vertices)
	for face, face_index in brush.faces {
		if remove[face_index] do continue
		out := level_brush_face_clone(face, allocator)
		loop := brush_face_loop(brush, face)
		out.first = u32(len(new_vertices))
		out.count = u32(len(loop))
		append(&new_vertices, ..loop)
		append(&new_faces, out)
	}
	level_brush_faces_free(brush, allocator)
	brush.faces = make([]LEVEL_BRUSH_FACE, len(new_faces), allocator)
	copy(brush.faces, new_faces[:])
	brush.face_vertices = make([][3]f32, len(new_vertices), allocator)
	copy(brush.face_vertices, new_vertices[:])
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
	if brush == nil || brush.kind == .Stairs || level_brush_kind_is_mesh_primitive(brush.kind) {
		return nil, false
	}
	topology, error := level_brush_local_topology(brush, allocator)
	defer level_brush_topology_free(&topology)
	if error != .None do return nil, false
	positions = make([][3]f32, len(topology.vertices), allocator)
	copy(positions, topology.vertices[:])
	return positions, true
}

// level_brush_hull_planes_from_vertices derives the supporting planes of a
// convex point set. Used as the fallback when moving one vertex makes adjacent
// polygons non-planar, which the plane-only solve cannot represent.
@(private)
level_brush_hull_planes_from_vertices :: proc(
	points: [][3]f32,
	allocator := context.allocator,
) -> (planes: []LEVEL_PLANE, ok: bool) {
	if len(points) < 4 do return nil, false
	unique := make([dynamic][3]f32, 0, len(points), allocator)
	defer delete(unique)
	weld_eps := f32(1e-4)
	weld_eps2 := weld_eps * weld_eps
	for point in points {
		duplicate := false
		for existing in unique {
			dx := point[0] - existing[0]
			dy := point[1] - existing[1]
			dz := point[2] - existing[2]
			if dx * dx + dy * dy + dz * dz <= weld_eps2 {
				duplicate = true
				break
			}
		}
		if !duplicate do append(&unique, point)
	}
	if len(unique) < 4 do return nil, false

	centroid: [3]f32
	for point in unique {
		for axis in 0 ..< 3 do centroid[axis] += point[axis]
	}
	for axis in 0 ..< 3 do centroid[axis] /= f32(len(unique))

	candidates := make([dynamic]LEVEL_PLANE, 0, 16, allocator)
	defer delete(candidates)
	support_eps := f32(1e-3)
	for i in 0 ..< len(unique) {
		for j in i + 1 ..< len(unique) {
			for k in j + 1 ..< len(unique) {
				a := unique[i]
				b := unique[j]
				c := unique[k]
				ab := [3]f32{b[0] - a[0], b[1] - a[1], b[2] - a[2]}
				ac := [3]f32{c[0] - a[0], c[1] - a[1], c[2] - a[2]}
				normal := mth.vec3_cross(ab, ac)
				length := math.sqrt(brush_dot3(normal, normal))
				if length < 1e-5 do continue
				inv := 1.0 / length
				normal = {normal[0] * inv, normal[1] * inv, normal[2] * inv}
				distance := brush_dot3(normal, a)
				if brush_dot3(normal, centroid) > distance {
					normal = {-normal[0], -normal[1], -normal[2]}
					distance = -distance
				}
				supporting := true
				for point in unique {
					if brush_dot3(normal, point) > distance + support_eps {
						supporting = false
						break
					}
				}
				if !supporting do continue
				duplicate := false
				for existing in candidates {
					if brush_dot3(normal, existing.normal) > 1 - 1e-4 &&
					   abs(distance - existing.distance) <= support_eps {
						duplicate = true
						break
					}
				}
				if !duplicate {
					append(&candidates, LEVEL_PLANE{normal = normal, distance = distance})
				}
			}
		}
	}
	if len(candidates) < 4 do return nil, false
	planes = make([]LEVEL_PLANE, len(candidates), allocator)
	copy(planes, candidates[:])
	return planes, true
}

// level_brush_points_move_work moves one or more local-space brush vertices to
// new local positions on a promoted work brush. The plane-only solve runs first;
// if an affected face would become non-planar, a convex hull of the moved face
// loops replaces the plane set. Every moved vertex must remain part of the solid.
@(private)
level_brush_points_move_work :: proc(
	work: ^LEVEL_BRUSH,
	topology: ^BRUSH_TOPOLOGY,
	old_points, new_points: [][3]f32,
	allocator: mem.Allocator,
) -> (error: LEVEL_BRUSH_EDIT_ERROR, ok: bool) {
	if work == nil || topology == nil || len(old_points) == 0 ||
	   len(old_points) != len(new_points) {
		return .Degenerate, false
	}
	if len(topology.faces) != len(work.faces) do return .Degenerate, false

	eps := BRUSH_TOPOLOGY_EPSILON
	eps2 := eps * eps
	new_vertices := make([][3]f32, len(work.face_vertices), allocator)
	defer delete(new_vertices, allocator)
	copy(new_vertices, work.face_vertices)
	affected := make([]bool, len(work.faces), allocator)
	defer delete(affected, allocator)
	moved := 0
	for face, face_index in work.faces {
		first := int(face.first)
		count := int(face.count)
		if first < 0 || count < 3 || first + count > len(new_vertices) {
			return .Degenerate, false
		}
		for k in 0 ..< count {
			vertex := new_vertices[first + k]
			for old, old_index in old_points {
				dx := vertex[0] - old[0]
				dy := vertex[1] - old[1]
				dz := vertex[2] - old[2]
				if dx * dx + dy * dy + dz * dz <= eps2 {
					new_vertices[first + k] = new_points[old_index]
					affected[face_index] = true
					moved += 1
					break
				}
			}
		}
	}
	if moved == 0 do return .Invalid_Vertex, false

	candidate := make([]LEVEL_PLANE, len(work.planes), allocator)
	defer delete(candidate, allocator)
	copy(candidate, work.planes)

	planarity_eps := f32(1e-4)
	non_planar := false
	for face, face_index in work.faces {
		if !affected[face_index] do continue
		first := int(face.first)
		count := int(face.count)
		loop := new_vertices[first:first + count]
		plane, plane_ok := brush_plane_from_points(loop)
		if !plane_ok do return .Degenerate, false
		for point in loop {
			if abs(brush_dot3(plane.normal, point) - plane.distance) > planarity_eps {
				non_planar = true
				break
			}
		}
		if non_planar do break
		if face_index >= len(topology.faces) do return .Degenerate, false
		plane_index := topology.faces[face_index].plane_index
		if plane_index < 0 || plane_index >= len(candidate) do return .Degenerate, false
		candidate[plane_index] = plane
	}

	if non_planar {
		hull_planes, hull_ok := level_brush_hull_planes_from_vertices(new_vertices, allocator)
		defer if hull_planes != nil do delete(hull_planes, allocator)
		if !hull_ok do return .Degenerate, false
		hull_topology, hull_error := level_brush_topology_build(hull_planes, allocator)
		defer level_brush_topology_free(&hull_topology)
		if hull_error != .None do return .Degenerate, false
		if !(brush_topology_volume(&hull_topology) > 1e-6) do return .Degenerate, false
		for target in new_points {
			found := false
			for vertex in hull_topology.vertices {
				dx := vertex[0] - target[0]
				dy := vertex[1] - target[1]
				dz := vertex[2] - target[2]
				if dx * dx + dy * dy + dz * dz <= eps2 * 16 {
					found = true
					break
				}
			}
			if !found do return .Topology_Changed, false
		}
		if work.planes != nil do delete(work.planes, allocator)
		work.planes = hull_planes
		hull_planes = nil
		level_brush_sync_faces(work, allocator)
		return .None, true
	}

	new_topology, new_error := level_brush_topology_build(candidate, allocator)
	defer level_brush_topology_free(&new_topology)
	if new_error != .None do return .Degenerate, false
	if len(new_topology.vertices) != len(topology.vertices) ||
	   len(new_topology.faces) != len(topology.faces) {
		return .Topology_Changed, false
	}
	if !(brush_topology_volume(&new_topology) > 1e-6) do return .Degenerate, false
	for target in new_points {
		found := false
		for vertex in new_topology.vertices {
			dx := vertex[0] - target[0]
			dy := vertex[1] - target[1]
			dz := vertex[2] - target[2]
			if dx * dx + dy * dy + dz * dz <= eps2 * 16 {
				found = true
				break
			}
		}
		if !found do return .Topology_Changed, false
	}

	replacement := make([]LEVEL_PLANE, len(candidate), allocator)
	copy(replacement, candidate)
	if work.planes != nil do delete(work.planes, allocator)
	work.planes = replacement
	level_brush_sync_faces(work, allocator)
	return .None, true
}

// level_brush_vertex_move moves one topology vertex to a local-space position.
// Editing a convex-capable primitive promotes it to an explicit mesh first so
// the move deforms the polygon loops instead of being rejected by a half-space
// solve.
@(private)
level_brush_vertex_move :: proc(
	brush: ^LEVEL_BRUSH,
	vertex_index: int,
	position: [3]f32,
	allocator := context.allocator,
) -> (error: LEVEL_BRUSH_EDIT_ERROR, ok: bool) {
	if brush == nil do return .Invalid_Brush, false
	if !level_brush_kind_is_editable(brush.kind) do return .Unsupported_Kind, false
	topology, topo_error := level_brush_local_topology(brush, allocator)
	defer level_brush_topology_free(&topology)
	if topo_error != .None do return .Degenerate, false
	if vertex_index < 0 || vertex_index >= len(topology.vertices) do return .Invalid_Vertex, false

	old_points := [1][3]f32{topology.vertices[vertex_index]}
	new_points := [1][3]f32{position}
	prepare_error, prepared := level_brush_prepare_mesh(brush, allocator)
	if !prepared do return prepare_error, false
	return level_brush_mesh_points_move(brush, old_points[:], new_points[:], allocator)
}

// level_brush_edge_translate moves both endpoints of one topology edge by the
// same local-space delta.
@(private)
level_brush_edge_translate :: proc(
	brush: ^LEVEL_BRUSH,
	edge_index: int,
	delta: [3]f32,
	allocator := context.allocator,
) -> (error: LEVEL_BRUSH_EDIT_ERROR, ok: bool) {
	if brush == nil do return .Invalid_Brush, false
	if !level_brush_kind_is_editable(brush.kind) do return .Unsupported_Kind, false
	topology, topo_error := level_brush_local_topology(brush, allocator)
	defer level_brush_topology_free(&topology)
	if topo_error != .None do return .Degenerate, false
	if edge_index < 0 || edge_index >= len(topology.edges) do return .Invalid_Edge, false
	edge := topology.edges[edge_index]
	if int(edge[0]) >= len(topology.vertices) || int(edge[1]) >= len(topology.vertices) {
		return .Invalid_Edge, false
	}
	old_points := [2][3]f32{topology.vertices[edge[0]], topology.vertices[edge[1]]}
	new_points := [2][3]f32{old_points[0] + delta, old_points[1] + delta}
	prepare_error, prepared := level_brush_prepare_mesh(brush, allocator)
	if !prepared do return prepare_error, false
	return level_brush_mesh_points_move(brush, old_points[:], new_points[:], allocator)
}

// level_brush_edge_plane validates that two local-space edges are distinct,
// non-adjacent and coplanar, and returns the world-space plane through them.
@(private)
level_brush_edge_bridge_plane :: proc(
	brush: ^LEVEL_BRUSH,
	topology: ^BRUSH_TOPOLOGY,
	edge_a, edge_b: int,
) -> (plane: LEVEL_PLANE, error: LEVEL_BRUSH_EDIT_ERROR, ok: bool) {
	if edge_a < 0 || edge_a >= len(topology.edges) ||
	   edge_b < 0 || edge_b >= len(topology.edges) {
		return {}, .Invalid_Edge, false
	}
	if edge_a == edge_b do return {}, .Invalid_Edge, false
	ea := topology.edges[edge_a]
	eb := topology.edges[edge_b]
	for a in ea {
		for b in eb {
			if a == b do return {}, .Invalid_Edge, false
		}
	}
	a0 := level_brush_local_to_world(brush, topology.vertices[ea[0]])
	a1 := level_brush_local_to_world(brush, topology.vertices[ea[1]])
	b0 := level_brush_local_to_world(brush, topology.vertices[eb[0]])
	b1 := level_brush_local_to_world(brush, topology.vertices[eb[1]])
	da := [3]f32{a1[0] - a0[0], a1[1] - a0[1], a1[2] - a0[2]}
	db := [3]f32{b0[0] - a0[0], b0[1] - a0[1], b0[2] - a0[2]}
	normal := mth.vec3_cross(da, db)
	length := math.sqrt(brush_dot3(normal, normal))
	if length < BRUSH_TOPOLOGY_EPSILON do return {}, .Invalid_Edge, false
	inv := 1.0 / length
	normal = {normal[0] * inv, normal[1] * inv, normal[2] * inv}
	breadth := [3]f32{b1[0] - a0[0], b1[1] - a0[1], b1[2] - a0[2]}
	if abs(brush_dot3(normal, breadth)) > BRUSH_TOPOLOGY_EPSILON {
		return {}, .Non_Coplanar_Edges, false
	}
	return LEVEL_PLANE{normal = normal, distance = brush_dot3(normal, a0)}, .None, true
}

// level_brush_edge_split cuts the brush with the plane through the midpoint of
// the selected edge perpendicular to that edge. Both halves are convex and the
// caller owns the split's two brushes.
@(private)
level_brush_edge_split :: proc(
	brush: ^LEVEL_BRUSH,
	edge_index: int,
	allocator := context.allocator,
) -> (split: BRUSH_SPLIT, error: LEVEL_BRUSH_EDIT_ERROR, ok: bool) {
	if brush == nil do return {}, .Invalid_Brush, false
	if brush.kind == .Stairs || level_brush_kind_is_mesh_primitive(brush.kind) {
		return {}, .Unsupported_Kind, false
	}
	topology, topo_error := level_brush_local_topology(brush, allocator)
	defer level_brush_topology_free(&topology)
	if topo_error != .None do return {}, .Degenerate, false
	if edge_index < 0 || edge_index >= len(topology.edges) do return {}, .Invalid_Edge, false
	edge := topology.edges[edge_index]
	a := level_brush_local_to_world(brush, topology.vertices[edge[0]])
	b := level_brush_local_to_world(brush, topology.vertices[edge[1]])
	dir := [3]f32{b[0] - a[0], b[1] - a[1], b[2] - a[2]}
	length := math.sqrt(brush_dot3(dir, dir))
	if length < BRUSH_TOPOLOGY_EPSILON do return {}, .Degenerate, false
	inv := 1.0 / length
	dir = {dir[0] * inv, dir[1] * inv, dir[2] * inv}
	mid := [3]f32{(a[0] + b[0]) * 0.5, (a[1] + b[1]) * 0.5, (a[2] + b[2]) * 0.5}
	plane := LEVEL_PLANE{normal = dir, distance = brush_dot3(dir, mid)}
	split, ok = level_brush_clip(brush, plane, allocator)
	if !ok do return {}, .Degenerate, false
	if !split.front_valid || !split.back_valid {
		if split.front_valid do level_brush_free(&split.front, allocator)
		if split.back_valid do level_brush_free(&split.back, allocator)
		return {}, .Degenerate, false
	}
	return split, .None, true
}

// level_brush_edge_bridge cuts the brush with the plane containing two selected
// edges, creating a shared bridge face between them. The caller owns the
// split's two brushes.
@(private)
level_brush_edge_bridge :: proc(
	brush: ^LEVEL_BRUSH,
	edge_a, edge_b: int,
	allocator := context.allocator,
) -> (split: BRUSH_SPLIT, error: LEVEL_BRUSH_EDIT_ERROR, ok: bool) {
	if brush == nil do return {}, .Invalid_Brush, false
	if brush.kind == .Stairs || level_brush_kind_is_mesh_primitive(brush.kind) {
		return {}, .Unsupported_Kind, false
	}
	topology, topo_error := level_brush_local_topology(brush, allocator)
	defer level_brush_topology_free(&topology)
	if topo_error != .None do return {}, .Degenerate, false
	if edge_a < 0 || edge_a >= len(topology.edges) {
		return {}, .Invalid_Edge, false
	}
	plane, plane_error, plane_ok := level_brush_edge_bridge_plane(brush, &topology, edge_a, edge_b)
	if !plane_ok do return {}, plane_error, false
	split, ok = level_brush_clip(brush, plane, allocator)
	if !ok do return {}, .Degenerate, false
	if !split.front_valid || !split.back_valid {
		if split.front_valid do level_brush_free(&split.front, allocator)
		if split.back_valid do level_brush_free(&split.back, allocator)
		return {}, .Invalid_Bridge, false
	}
	return split, .None, true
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

// level_brush_vertices_translate moves several topology vertices by the same
// local-space delta. Editable primitives are promoted to mesh form first.
@(private)
level_brush_vertices_translate :: proc(
	brush: ^LEVEL_BRUSH,
	indices: []int,
	delta: [3]f32,
	allocator := context.allocator,
) -> (error: LEVEL_BRUSH_EDIT_ERROR, ok: bool) {
	if brush == nil || len(indices) == 0 do return .Invalid_Vertex, false
	if !level_brush_kind_is_editable(brush.kind) do return .Unsupported_Kind, false
	topology, topo_error := level_brush_local_topology(brush, allocator)
	defer level_brush_topology_free(&topology)
	if topo_error != .None do return .Degenerate, false

	old_points := make([dynamic][3]f32, 0, len(indices), allocator)
	defer delete(old_points)
	new_points := make([dynamic][3]f32, 0, len(indices), allocator)
	defer delete(new_points)
	for index in indices {
		if index < 0 || index >= len(topology.vertices) do continue
		old := topology.vertices[index]
		duplicate := false
		for existing in old_points {
			dx := old[0] - existing[0]
			dy := old[1] - existing[1]
			dz := old[2] - existing[2]
			if dx * dx + dy * dy + dz * dz <= BRUSH_TOPOLOGY_EPSILON * BRUSH_TOPOLOGY_EPSILON {
				duplicate = true
				break
			}
		}
		if duplicate do continue
		append(&old_points, old)
		append(&new_points, [3]f32{old[0] + delta[0], old[1] + delta[1], old[2] + delta[2]})
	}
	if len(old_points) == 0 do return .Invalid_Vertex, false
	prepare_error, prepared := level_brush_prepare_mesh(brush, allocator)
	if !prepared do return prepare_error, false
	return level_brush_mesh_points_move(brush, old_points[:], new_points[:], allocator)
}

// level_brush_edges_translate moves every endpoint of the selected topology
// edges by the same local-space delta.
@(private)
level_brush_edges_translate :: proc(
	brush: ^LEVEL_BRUSH,
	edge_indices: []int,
	delta: [3]f32,
	allocator := context.allocator,
) -> (error: LEVEL_BRUSH_EDIT_ERROR, ok: bool) {
	if brush == nil || len(edge_indices) == 0 do return .Invalid_Edge, false
	topology, topo_error := level_brush_local_topology(brush, context.temp_allocator)
	defer if topo_error == .None do level_brush_topology_free(&topology)
	if topo_error != .None do return .Degenerate, false
	vertices := make([dynamic]int, 0, len(edge_indices) * 2, allocator)
	defer delete(vertices)
	for index in edge_indices {
		if index < 0 || index >= len(topology.edges) do continue
		edge := topology.edges[index]
		append(&vertices, int(edge[0]))
		append(&vertices, int(edge[1]))
	}
	if len(vertices) == 0 do return .Invalid_Edge, false
	return level_brush_vertices_translate(brush, vertices[:], delta, allocator)
}

// level_brush_faces_push_offsets pushes several faces along their own outward
// normals in one edit. Editable primitives are promoted to mesh form so the
// move never degrades into a rejecting half-space solve.
@(private)
level_brush_faces_push_offsets :: proc(
	brush: ^LEVEL_BRUSH,
	face_ids: []u32,
	offsets: []f32,
	allocator := context.allocator,
) -> (error: LEVEL_BRUSH_EDIT_ERROR, ok: bool) {
	if brush == nil || len(face_ids) == 0 || len(face_ids) != len(offsets) {
		return .Invalid_Face, false
	}
	prepare_error, prepared := level_brush_prepare_mesh(brush, allocator)
	if !prepared do return prepare_error, false
	return level_brush_mesh_faces_push_offsets(brush, face_ids, offsets, allocator)
}

// level_brush_delete_elements dissolves selected geometry by collapsing
// selected faces to their centroid, selected edges to their midpoint and
// removing selected vertices, then rebuilding the convex hull of the result.
@(private)
level_brush_delete_elements :: proc(
	brush: ^LEVEL_BRUSH,
	vertices: []int,
	edges: []int,
	faces: []u32,
	allocator := context.allocator,
) -> (error: LEVEL_BRUSH_EDIT_ERROR, ok: bool) {
	if brush == nil || (len(vertices) == 0 && len(edges) == 0 && len(faces) == 0) {
		return .Invalid_Vertex, false
	}
	if brush.kind == .Mesh {
		return level_brush_mesh_delete_elements(brush, vertices, edges, faces, allocator)
	}
	work, work_error, work_ok := level_brush_edit_work(brush, allocator)
	if !work_ok do return work_error, false
	defer level_brush_free(&work, allocator)
	topology, topo_error := level_brush_local_topology(&work, allocator)
	defer level_brush_topology_free(&topology)
	if topo_error != .None || len(topology.vertices) < 4 do return .Degenerate, false

	count := len(topology.vertices)
	kept := make([]bool, count, allocator)
	defer delete(kept, allocator)
	target := make([][3]f32, count, allocator)
	defer delete(target, allocator)
	for i in 0 ..< count {
		kept[i] = true
		target[i] = topology.vertices[i]
	}
	for index in vertices {
		if index >= 0 && index < count do kept[index] = false
	}
	for edge_index in edges {
		if edge_index < 0 || edge_index >= len(topology.edges) do continue
		edge := topology.edges[edge_index]
		a, b := int(edge[0]), int(edge[1])
		if a < 0 || b < 0 || a >= count || b >= count do continue
		if !kept[a] || !kept[b] do continue
		mid := [3]f32{
			(topology.vertices[a][0] + topology.vertices[b][0]) * 0.5,
			(topology.vertices[a][1] + topology.vertices[b][1]) * 0.5,
			(topology.vertices[a][2] + topology.vertices[b][2]) * 0.5,
		}
		target[a] = mid
		target[b] = mid
	}
	for face_id in faces {
		face_index := level_brush_face_index_by_id(&work, face_id)
		if face_index < 0 || face_index >= len(work.faces) do continue
		face := work.faces[face_index]
		first := int(face.first)
		loop_count := int(face.count)
		if first < 0 || loop_count < 3 || first + loop_count > len(work.face_vertices) do continue
		valid := true
		centroid: [3]f32
		for k in 0 ..< loop_count {
			point := work.face_vertices[first + k]
			for axis in 0 ..< 3 do centroid[axis] += point[axis]
		}
		for axis in 0 ..< 3 do centroid[axis] /= f32(loop_count)
		for k in 0 ..< loop_count {
			point := work.face_vertices[first + k]
			matched := -1
			for vertex, vi in topology.vertices {
				dx := point[0] - vertex[0]
				dy := point[1] - vertex[1]
				dz := point[2] - vertex[2]
				if dx * dx + dy * dy + dz * dz <= BRUSH_TOPOLOGY_EPSILON * BRUSH_TOPOLOGY_EPSILON {
					matched = vi
					break
				}
			}
			if matched < 0 || !kept[matched] {
				valid = false
				break
			}
			target[matched] = centroid
		}
		if !valid do continue
	}

	unique := make([dynamic][3]f32, 0, count, allocator)
	defer delete(unique)
	weld_eps := BRUSH_TOPOLOGY_EPSILON * 1.5
	weld_eps2 := weld_eps * weld_eps
	for i in 0 ..< count {
		if !kept[i] do continue
		point := target[i]
		duplicate := false
		for existing in unique {
			dx := point[0] - existing[0]
			dy := point[1] - existing[1]
			dz := point[2] - existing[2]
			if dx * dx + dy * dy + dz * dz <= weld_eps2 {
				duplicate = true
				break
			}
		}
		if !duplicate do append(&unique, point)
	}
	if len(unique) < 4 do return .Invalid_Vertex, false

	old_volume := brush_topology_volume(&topology)
	hull_planes, hull_ok := level_brush_hull_planes_from_vertices(unique[:], allocator)
	if !hull_ok do return .Degenerate, false
	defer if hull_planes != nil do delete(hull_planes, allocator)
	hull_topology, hull_error := level_brush_topology_build(hull_planes, allocator)
	defer level_brush_topology_free(&hull_topology)
	if hull_error != .None do return .Degenerate, false
	new_volume := brush_topology_volume(&hull_topology)
	if !(new_volume > 1e-6) || !(new_volume < old_volume - 1e-6) {
		return .Degenerate, false
	}
	if work.planes != nil do delete(work.planes, allocator)
	work.planes = hull_planes
	hull_planes = nil
	level_brush_sync_faces(&work, allocator)
	level_brush_edit_commit(brush, &work, allocator)
	return .None, true
}

@(private)
level_brush_volume :: proc(
	brush: ^LEVEL_BRUSH,
	allocator := context.allocator,
) -> f32 {
	topology, topo_error := level_brush_local_topology(brush, allocator)
	defer if topo_error == .None do level_brush_topology_free(&topology)
	if topo_error != .None do return 0
	return brush_topology_volume(&topology)
}


