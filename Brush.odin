// Convex brush geometry kernel: turn a brush into its world-space plane set and
// derive vertices, edges and face polygons. Kept independent of the editor UI so
// the CSG and mesh stages can share it and it can be tested headlessly.
package BF_Editor_Level

import "core:math"
import "core:mem"
import "core:strings"

import CoreEditor "../../Core/Editor"
import mth "../../Core/BF_Math"

// Distances are in world units; EPSILON is the half-space/vertex weld tolerance.
BRUSH_TOPOLOGY_EPSILON :: f32(1e-3)
BRUSH_PLANE_EPSILON :: f32(1e-5)

@(private)
BRUSH_TOPOLOGY_ERROR :: enum u8 {
	None,
	Unsupported_Kind,
	Too_Few_Planes,
	Degenerate_Plane,
	No_Vertices,
	Open_Solid,
}

// BRUSH_FACE indexes a polygon in BRUSH_TOPOLOGY.indices. `plane_index` points at
// the plane whose outward side the polygon lies on.
@(private)
BRUSH_FACE :: struct {
	plane_index: int,
	first:       int,
	count:       int,
}

@(private)
BRUSH_TOPOLOGY :: struct {
	// World-space vertices and per-face polygon indices (faces concatenated).
	vertices:  [dynamic][3]f32,
	indices:   [dynamic]u32,
	faces:     [dynamic]BRUSH_FACE,
	// Unique undirected edges as vertex-index pairs.
	edges:     [dynamic][2]u32,
	allocator: mem.Allocator,
}

@(private)
brush_dot3 :: proc(a, b: [3]f32) -> f32 {
	return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]
}

// brush_quat_rotate rotates `v` by a unit quaternion: v + 2w(qv x v) + 2 qv x (qv x v).
@(private)
brush_quat_rotate :: proc(q: quaternion128, v: [3]f32) -> [3]f32 {
	t := [3]f32 {
		2 * (q.y * v[2] - q.z * v[1]),
		2 * (q.z * v[0] - q.x * v[2]),
		2 * (q.x * v[1] - q.y * v[0]),
	}
	return {
		v[0] + q.w * t[0] + (q.y * t[2] - q.z * t[1]),
		v[1] + q.w * t[1] + (q.z * t[0] - q.x * t[2]),
		v[2] + q.w * t[2] + (q.x * t[1] - q.y * t[0]),
	}
}

@(private)
brush_quat_inverse_rotate :: proc(q: quaternion128, v: [3]f32) -> [3]f32 {
	inverse := quaternion(w = q.w, x = -q.x, y = -q.y, z = -q.z)
	return brush_quat_rotate(inverse, v)
}

// level_brush_convex_planes builds a default convex pyramid primitive around
// the origin: square base at -y, apex at +y. The caller owns the slice.
@(private)
level_brush_convex_planes :: proc(
	size: [3]f32, allocator := context.allocator,
) -> []LEVEL_PLANE {
	hx := max(size.x, 0.01) * 0.5
	hy := max(size.y, 0.01) * 0.5
	hz := max(size.z, 0.01) * 0.5
	planes := make([]LEVEL_PLANE, 5, allocator)
	planes[0] = {normal = {0, -1, 0}, distance = hy}

	x_len := math.sqrt(4 * hy * hy + hx * hx)
	if x_len > BRUSH_PLANE_EPSILON {
		nx := 2 * hy / x_len
		ny := hx / x_len
		d := hx * hy / x_len
		planes[1] = {normal = {nx, ny, 0}, distance = d}
		planes[2] = {normal = {-nx, ny, 0}, distance = d}
	}
	z_len := math.sqrt(4 * hy * hy + hz * hz)
	if z_len > BRUSH_PLANE_EPSILON {
		nz := 2 * hy / z_len
		ny := hz / z_len
		d := hy * hz / z_len
		planes[3] = {normal = {0, ny, nz}, distance = d}
		planes[4] = {normal = {0, ny, -nz}, distance = d}
	}
	return planes
}

// level_brush_primitive_sides reads the side count of a rounded primitive.
// Zero selects the default tessellation; the cap keeps brush topology cheap.
@(private)
level_brush_primitive_sides :: proc(param: u32) -> int {
	sides := int(param)
	if sides < 4 do sides = 8
	if sides > 32 do sides = 32
	return sides
}

// level_brush_local_planes builds the brush's half-spaces in local space. A
// brush's planes are local to `position`/`rotation`, matching the primitives,
// which derive their planes from `size` around the origin.
@(private)
level_brush_local_planes :: proc(
	brush: ^LEVEL_BRUSH,
	allocator := context.allocator,
) -> (planes: []LEVEL_PLANE, ok: bool) {
	switch brush.kind {
	case .Box, .Plane, .Quad:
		hx := brush.size.x * 0.5
		hy := brush.size.y * 0.5
		hz := brush.size.z * 0.5
		if brush.kind == .Plane do hy = max(brush.size.y, 0.01) * 0.5
		if brush.kind == .Quad do hz = max(brush.size.z, 0.01) * 0.5
		if hx <= 0 || hy <= 0 || hz <= 0 do return nil, false
		planes = make([]LEVEL_PLANE, 6, allocator)
		planes[0] = {normal = {1, 0, 0}, distance = hx}
		planes[1] = {normal = {-1, 0, 0}, distance = hx}
		planes[2] = {normal = {0, 1, 0}, distance = hy}
		planes[3] = {normal = {0, -1, 0}, distance = hy}
		planes[4] = {normal = {0, 0, 1}, distance = hz}
		planes[5] = {normal = {0, 0, -1}, distance = hz}
		return planes, true
	case .Cylinder:
		sides := int(brush.param)
		if sides < 3 do sides = 3
		radius := min(brush.size.x, brush.size.z) * 0.5
		half_h := brush.size.y * 0.5
		if radius <= 0 || half_h <= 0 do return nil, false
		// A regular prism whose vertices sit on `radius`; the side planes use the
		// apothem so the hull stays inside the brush's box.
		apothem := radius * math.cos(math.PI / f32(sides))
		planes = make([]LEVEL_PLANE, sides + 2, allocator)
		for i in 0 ..< sides {
			angle := 2 * math.PI * f32(i) / f32(sides)
			planes[i] = {
				normal = {math.cos(angle), 0, math.sin(angle)},
				distance = apothem,
			}
		}
		planes[sides] = {normal = {0, 1, 0}, distance = half_h}
		planes[sides + 1] = {normal = {0, -1, 0}, distance = half_h}
		return planes, true
	case .Sphere:
		sides := level_brush_primitive_sides(brush.param)
		rings := max(2, sides / 2)
		rx := brush.size.x * 0.5
		ry := brush.size.y * 0.5
		rz := brush.size.z * 0.5
		if rx <= 0 || ry <= 0 || rz <= 0 do return nil, false
		planes = make([]LEVEL_PLANE, 2 + (rings - 1) * sides, allocator)
		planes[0] = {normal = {0, 1, 0}, distance = ry}
		planes[1] = {normal = {0, -1, 0}, distance = ry}
		index := 2
		for ring in 1 ..< rings {
			theta := math.PI * f32(ring) / f32(rings)
			sin_theta := math.sin(theta)
			cos_theta := math.cos(theta)
			for side in 0 ..< sides {
				phi := 2 * math.PI * f32(side) / f32(sides)
				n := [3]f32{sin_theta * math.cos(phi), cos_theta, sin_theta * math.sin(phi)}
				distance := math.sqrt(
					rx * rx * n[0] * n[0] + ry * ry * n[1] * n[1] + rz * rz * n[2] * n[2],
				)
				planes[index] = {normal = n, distance = distance}
				index += 1
			}
		}
		return planes, true
	case .Capsule:
		sides := level_brush_primitive_sides(brush.param)
		rings := max(2, sides / 2)
		radius := min(brush.size.x, brush.size.z) * 0.5
		half_h := max(brush.size.y * 0.5 - radius, 0)
		if radius <= 0 do return nil, false
		planes = make([]LEVEL_PLANE, 2 + (rings - 1) * sides, allocator)
		planes[0] = {normal = {0, 1, 0}, distance = radius + half_h}
		planes[1] = {normal = {0, -1, 0}, distance = radius + half_h}
		index := 2
		for ring in 1 ..< rings {
			theta := math.PI * f32(ring) / f32(rings)
			sin_theta := math.sin(theta)
			cos_theta := math.cos(theta)
			for side in 0 ..< sides {
				phi := 2 * math.PI * f32(side) / f32(sides)
				n := [3]f32{sin_theta * math.cos(phi), cos_theta, sin_theta * math.sin(phi)}
				planes[index] = {
					normal = n,
					distance = radius + half_h * abs(n[1]),
				}
				index += 1
			}
		}
		return planes, true
	case .Cone:
		sides := level_brush_primitive_sides(brush.param)
		half_h := brush.size.y * 0.5
		radius := min(brush.size.x, brush.size.z) * 0.5
		if half_h <= 0 || radius <= 0 do return nil, false
		plane_len := 2 * half_h
		length := math.sqrt(plane_len * plane_len + radius * radius)
		planes = make([]LEVEL_PLANE, sides + 1, allocator)
		for side in 0 ..< sides {
			phi := 2 * math.PI * f32(side) / f32(sides)
			planes[side] = {
				normal = {
					plane_len * math.cos(phi) / length,
					radius / length,
					plane_len * math.sin(phi) / length,
				},
				distance = radius * half_h / length,
			}
		}
		planes[sides] = {normal = {0, -1, 0}, distance = half_h}
		return planes, true
	case .Wedge:
		hx := brush.size.x * 0.5
		hy := brush.size.y * 0.5
		hz := brush.size.z * 0.5
		if hx <= 0 || hy <= 0 || hz <= 0 do return nil, false
		slope_len := math.sqrt(hz * hz + hy * hy)
		planes = make([]LEVEL_PLANE, 5, allocator)
		planes[0] = {normal = {1, 0, 0}, distance = hx}
		planes[1] = {normal = {-1, 0, 0}, distance = hx}
		planes[2] = {normal = {0, -1, 0}, distance = hy}
		planes[3] = {normal = {0, 0, -1}, distance = hz}
		planes[4] = {normal = {0, hz / slope_len, hy / slope_len}, distance = 0}
		return planes, true
	case .Chamfer_Box:
		hx := brush.size.x * 0.5
		hy := brush.size.y * 0.5
		hz := brush.size.z * 0.5
		if hx <= 0 || hy <= 0 || hz <= 0 do return nil, false
		chamfer := min(hx, min(hy, hz)) * 0.25
		if !(chamfer > 0) do return nil, false
		sqrt2 := math.sqrt(f32(2))
		sqrt3 := math.sqrt(f32(3))
		planes = make([]LEVEL_PLANE, 26, allocator)
		index := 0
		planes[index] = {normal = {1, 0, 0}, distance = hx}; index += 1
		planes[index] = {normal = {-1, 0, 0}, distance = hx}; index += 1
		planes[index] = {normal = {0, 1, 0}, distance = hy}; index += 1
		planes[index] = {normal = {0, -1, 0}, distance = hy}; index += 1
		planes[index] = {normal = {0, 0, 1}, distance = hz}; index += 1
		planes[index] = {normal = {0, 0, -1}, distance = hz}; index += 1
		edge_cases := [3]struct {
			a, b: int,
			ha, hb: f32,
		}{
			{0, 1, hx, hy},
			{0, 2, hx, hz},
			{1, 2, hy, hz},
		}
		signs := [2]f32{-1, 1}
		for edge in edge_cases {
			distance := (edge.ha + edge.hb - chamfer) / sqrt2
			for sa in signs {
				for sb in signs {
					n: [3]f32
					n[edge.a] = sa / sqrt2
					n[edge.b] = sb / sqrt2
					planes[index] = {normal = n, distance = distance}
					index += 1
				}
			}
		}
		corner_distance := (hx + hy + hz - 2 * chamfer) / sqrt3
		for sx in signs {
			for sy in signs {
				for sz in signs {
					planes[index] = {
						normal = {sx / sqrt3, sy / sqrt3, sz / sqrt3},
						distance = corner_distance,
					}
					index += 1
				}
			}
		}
		return planes, true
	case .Half_Cylinder:
		half_h := brush.size.y * 0.5
		radius := min(brush.size.x, brush.size.z) * 0.5
		if !(half_h > 0) || !(radius > 0) do return nil, false
		sides := int(brush.param)
		if sides < 4 do sides = 16
		if sides > 64 do sides = 64
		half_sides := max(2, sides / 2)
		step := math.PI / f32(half_sides)
		apothem := radius * math.cos(step * 0.5)
		planes = make([]LEVEL_PLANE, half_sides + 3, allocator)
		for i in 0 ..< half_sides {
			angle := (f32(i) + 0.5) * step
			planes[i] = {
				normal = {math.cos(angle), 0, math.sin(angle)},
				distance = apothem,
			}
		}
		planes[half_sides] = {normal = {0, 0, -1}, distance = 0}
		planes[half_sides + 1] = {normal = {0, 1, 0}, distance = half_h}
		planes[half_sides + 2] = {normal = {0, -1, 0}, distance = half_h}
		return planes, true
	case .Convex:
		if len(brush.planes) < 4 do return nil, false
		planes = make([]LEVEL_PLANE, len(brush.planes), allocator)
		copy(planes, brush.planes)
		return planes, true
	case .Stairs, .Torus, .Arch, .Pipe, .Rounded_Box, .Custom_Mesh, .Mesh:
		// Stairs is a composite of boxes; the rest are mesh primitives or explicit meshes.
		return nil, false
	}
	return nil, false
}

@(private)
brush_plane_intersection :: proc(a, b, c: LEVEL_PLANE) -> (point: [3]f32, ok: bool) {
	bc := mth.vec3_cross(b.normal, c.normal)
	det := brush_dot3(a.normal, bc)
	if abs(det) < BRUSH_PLANE_EPSILON do return {}, false
	ca := mth.vec3_cross(c.normal, a.normal)
	ab := mth.vec3_cross(a.normal, b.normal)
	inv := 1.0 / det
	return {
		(bc[0] * a.distance + ca[0] * b.distance + ab[0] * c.distance) * inv,
		(bc[1] * a.distance + ca[1] * b.distance + ab[1] * c.distance) * inv,
		(bc[2] * a.distance + ca[2] * b.distance + ab[2] * c.distance) * inv,
	}, true
}

@(private)
brush_plane_basis :: proc(n: [3]f32) -> (u, v: [3]f32) {
	axis := [3]f32{1, 0, 0}
	if abs(n[0]) > 0.9 do axis = {0, 1, 0}
	u = mth.vec3_norm(mth.vec3_cross(n, axis))
	// u x v == n keeps the sorted polygon winding outward.
	v = mth.vec3_cross(n, u)
	return
}

@(private)
brush_topology_add_edge :: proc(edges: ^[dynamic][2]u32, a, b: u32) {
	if a == b do return
	lo, hi := a, b
	if lo > hi do lo, hi = hi, lo
	for edge in edges^ {
		if edge[0] == lo && edge[1] == hi do return
	}
	append(edges, [2]u32{lo, hi})
}

@(private)
level_brush_topology_free :: proc(topology: ^BRUSH_TOPOLOGY) {
	if topology == nil do return
	allocator := topology.allocator
	if allocator.procedure == nil do allocator = context.allocator
	delete(topology.vertices)
	delete(topology.indices)
	delete(topology.faces)
	delete(topology.edges)
	topology^ = {}
}

// brush_plane_from_points derives the outward plane of a face loop from its
// Newell normal and centroid. The loop is expected to be wound outward.
@(private)
brush_plane_from_points :: proc(points: [][3]f32) -> (plane: LEVEL_PLANE, ok: bool) {
	if len(points) < 3 do return {}, false
	nx, ny, nz := f32(0), f32(0), f32(0)
	centroid: [3]f32
	for i in 0 ..< len(points) {
		a := points[i]
		b := points[(i + 1) % len(points)]
		nx += (a[1] - b[1]) * (a[2] + b[2])
		ny += (a[2] - b[2]) * (a[0] + b[0])
		nz += (a[0] - b[0]) * (a[1] + b[1])
		for axis in 0 ..< 3 do centroid[axis] += a[axis]
	}
	length := math.sqrt(nx * nx + ny * ny + nz * nz)
	if length < BRUSH_PLANE_EPSILON do return {}, false
	inv_len := 1.0 / length
	inv_count := 1.0 / f32(len(points))
	normal := [3]f32{nx * inv_len, ny * inv_len, nz * inv_len}
	centroid = {
		centroid[0] * inv_count,
		centroid[1] * inv_count,
		centroid[2] * inv_count,
	}
	return LEVEL_PLANE{normal = normal, distance = brush_dot3(normal, centroid)}, true
}

@(private)
level_brush_face_index_by_id :: proc(brush: ^LEVEL_BRUSH, face_id: u32) -> int {
	if brush == nil || face_id == 0 do return -1
	for face, index in brush.faces {
		if face.id == face_id do return index
	}
	return -1
}

@(private)
brush_face_loop :: proc(brush: ^LEVEL_BRUSH, face: LEVEL_BRUSH_FACE) -> [][3]f32 {
	if brush == nil do return nil
	first := int(face.first)
	count := int(face.count)
	if first < 0 || count < 3 || first + count > len(brush.face_vertices) do return nil
	return brush.face_vertices[first:first + count]
}

@(private)
brush_face_local_plane :: proc(brush: ^LEVEL_BRUSH, face: LEVEL_BRUSH_FACE) -> (LEVEL_PLANE, bool) {
	return brush_plane_from_points(brush_face_loop(brush, face))
}

@(private)
level_brush_face_world_plane :: proc(
	brush: ^LEVEL_BRUSH, face: LEVEL_BRUSH_FACE,
) -> (LEVEL_PLANE, bool) {
	local, ok := brush_face_local_plane(brush, face)
	if !ok do return {}, false
	normal := brush_quat_rotate(brush.rotation, local.normal)
	return LEVEL_PLANE {
		normal = normal,
		distance = local.distance + brush_dot3(normal, brush.position),
	}, true
}

@(private)
brush_plane_match :: proc(a, b: LEVEL_PLANE) -> bool {
	if brush_dot3(a.normal, b.normal) < 1 - 1e-4 do return false
	return abs(a.distance - b.distance) <= BRUSH_TOPOLOGY_EPSILON
}

// level_brush_sync_faces rebuilds a brush's local-space face loops from its
// plane-derived topology. Stable face IDs, material and UV data are preserved
// by matching the face plane, with a same-index fallback so a primitive resize
// or scale keeps its face records.
@(private)
level_brush_sync_faces :: proc(brush: ^LEVEL_BRUSH, allocator := context.allocator) -> bool {
	if brush == nil do return false
	if brush.kind == .Mesh do return len(brush.faces) > 0
	topology, error := level_brush_topology(brush, allocator)
	defer level_brush_topology_free(&topology)
	if error != .None {
		level_brush_faces_free(brush, allocator)
		return false
	}

	old_faces := brush.faces
	old_vertices := brush.face_vertices
	new_faces := make([dynamic]LEVEL_BRUSH_FACE, 0, len(topology.faces), allocator)
	new_vertices := make([dynamic][3]f32, 0, len(topology.vertices), allocator)
	matched := make([]bool, len(old_faces), allocator)
	defer delete(matched, allocator)

	next_id := u32(1)
	for face in old_faces {
		if face.id >= next_id do next_id = face.id + 1
	}

	for face, face_index in topology.faces {
		first := u32(len(new_vertices))
		for k in 0 ..< face.count {
			index := topology.indices[face.first + k]
			world := topology.vertices[index]
			relative := [3]f32 {
				world[0] - brush.position[0],
				world[1] - brush.position[1],
				world[2] - brush.position[2],
			}
			append(&new_vertices, brush_quat_inverse_rotate(brush.rotation, relative))
		}
		loop := new_vertices[int(first):]
		plane, plane_ok := brush_plane_from_points(loop)

		match := -1
		if plane_ok {
			for old_face, old_index in old_faces {
				if matched[old_index] do continue
				old_plane, old_ok := brush_face_local_plane(brush, old_face)
				if old_ok && brush_plane_match(plane, old_plane) {
					match = old_index
					break
				}
			}
		}
		if match < 0 && face_index < len(old_faces) && !matched[face_index] {
			match = face_index
		}

		out := LEVEL_BRUSH_FACE{first = first, count = u32(face.count)}
		if match >= 0 {
			matched[match] = true
			old := old_faces[match]
			out.id = old.id
			if len(old.material) > 0 do out.material = strings.clone(old.material, allocator)
			out.uv_u = old.uv_u
			out.uv_v = old.uv_v
			out.uv_scale = old.uv_scale
			out.uv_offset = old.uv_offset
			out.uv_rotation = old.uv_rotation
			out.flags = old.flags
		} else {
			out.id = next_id
			next_id += 1
			if plane_ok {
				u, v := brush_plane_basis(plane.normal)
				out.uv_u = u
				out.uv_v = v
			}
			out.uv_scale = {1, 1}
			out.uv_offset = {0, 0}
		}
		append(&new_faces, out)
	}

	for &face in old_faces {
		if len(face.material) > 0 do delete(face.material, allocator)
	}
	if old_faces != nil do delete(old_faces, allocator)
	if old_vertices != nil do delete(old_vertices, allocator)
	brush.faces = make([]LEVEL_BRUSH_FACE, len(new_faces), allocator)
	copy(brush.faces, new_faces[:])
	delete(new_faces)
	brush.face_vertices = make([][3]f32, len(new_vertices), allocator)
	copy(brush.face_vertices, new_vertices[:])
	delete(new_vertices)
	return true
}

// level_brush_inherit_faces copies face IDs, materials and UV data from `src`
// into `dst` faces that lie on the same world plane. Used by clip, subtract and
// CSG so surviving faces keep their authoring metadata.
@(private)
level_brush_inherit_faces :: proc(
	dst, src: ^LEVEL_BRUSH, allocator := context.allocator,
) {
	if dst == nil || src == nil || dst == src do return
	if len(dst.faces) == 0 || len(src.faces) == 0 do return

	matches := make([]int, len(dst.faces), allocator)
	defer delete(matches, allocator)
	for &match in matches do match = -1

	for dst_face, dst_index in dst.faces {
		dst_plane, dst_ok := level_brush_face_world_plane(dst, dst_face)
		if !dst_ok do continue
		for src_face, src_index in src.faces {
			src_plane, src_ok := level_brush_face_world_plane(src, src_face)
			if src_ok && brush_plane_match(dst_plane, src_plane) {
				matches[dst_index] = src_index
				break
			}
		}
	}

	used := make([dynamic]u32, 0, len(dst.faces), allocator)
	defer delete(used)
	next_id := u32(1)
	for face in dst.faces {
		if face.id >= next_id do next_id = face.id + 1
	}
	for face in src.faces {
		if face.id >= next_id do next_id = face.id + 1
	}

	for face, i in dst.faces {
		if matches[i] < 0 do append(&used, face.id)
	}
	for &dst_face, dst_index in dst.faces {
		src_index := matches[dst_index]
		if src_index < 0 do continue
		old := src.faces[src_index]
		candidate := old.id
		conflict := false
		for id in used {
			if id == candidate {
				conflict = true
				break
			}
		}
		if conflict {
			candidate = next_id
			next_id += 1
		}
		append(&used, candidate)
		dst_face.id = candidate
		if len(dst_face.material) > 0 do delete(dst_face.material, allocator)
		dst_face.material = ""
		if len(old.material) > 0 do dst_face.material = strings.clone(old.material, allocator)
		uv_u := brush_quat_inverse_rotate(
			dst.rotation, brush_quat_rotate(src.rotation, old.uv_u),
		)
		uv_v := brush_quat_inverse_rotate(
			dst.rotation, brush_quat_rotate(src.rotation, old.uv_v),
		)
		delta_world := [3]f32{
			dst.position.x - src.position.x,
			dst.position.y - src.position.y,
			dst.position.z - src.position.z,
		}
		delta_local := brush_quat_inverse_rotate(src.rotation, delta_world)
		du := brush_dot3(old.uv_u, delta_local)
		dv := brush_dot3(old.uv_v, delta_local)
		c := math.cos(old.uv_rotation)
		s := math.sin(old.uv_rotation)
		dst_face.uv_u = uv_u
		dst_face.uv_v = uv_v
		dst_face.uv_scale = old.uv_scale
		dst_face.uv_offset = {
			old.uv_offset[0] + (du * c - dv * s) * old.uv_scale[0],
			old.uv_offset[1] + (du * s + dv * c) * old.uv_scale[1],
		}
		dst_face.uv_rotation = old.uv_rotation
		dst_face.flags = old.flags
	}
}

// level_brush_face_reset_uv restores a face's planar UV projection from its
// current local-space plane, discarding custom axes/scale/offset/rotation.
@(private)
level_brush_face_reset_uv :: proc(brush: ^LEVEL_BRUSH, face_index: int) -> bool {
	if brush == nil || face_index < 0 || face_index >= len(brush.faces) do return false
	face := &brush.faces[face_index]
	plane, plane_ok := brush_face_local_plane(brush, face^)
	if !plane_ok do return false
	u, v := brush_plane_basis(plane.normal)
	face.uv_u = u
	face.uv_v = v
	face.uv_scale = {1, 1}
	face.uv_offset = {0, 0}
	face.uv_rotation = 0
	return true
}

// level_brush_face_centroid returns the world-space centroid of a face loop.
@(private)
level_brush_face_centroid :: proc(brush: ^LEVEL_BRUSH, face: LEVEL_BRUSH_FACE) -> (centroid: [3]f32, ok: bool) {
	loop := brush_face_loop(brush, face)
	if len(loop) < 3 do return {}, false
	for point in loop {
		world := level_brush_local_to_world(brush, point)
		for axis in 0 ..< 3 do centroid[axis] += world[axis]
	}
	inv := 1.0 / f32(len(loop))
	for axis in 0 ..< 3 do centroid[axis] *= inv
	return centroid, true
}

@(private)
brush_ray_triangle :: proc(
	origin, direction, a, b, c: [3]f32,
) -> (t: f32, ok: bool) {
	e1 := mth.vec3_sub(b, a)
	e2 := mth.vec3_sub(c, a)
	p := mth.vec3_cross(direction, e2)
	det := brush_dot3(e1, p)
	if abs(det) < 1e-8 do return 0, false
	inv := 1.0 / det
	s := mth.vec3_sub(origin, a)
	u := brush_dot3(s, p) * inv
	if u < -1e-5 || u > 1.0 + 1e-5 do return 0, false
	q := mth.vec3_cross(s, e1)
	v := brush_dot3(direction, q) * inv
	if v < -1e-5 || u + v > 1.0 + 1e-5 do return 0, false
	tt := brush_dot3(e2, q) * inv
	if tt <= 1e-5 do return 0, false
	return tt, true
}

// level_brush_face_raycast finds the nearest face of `brush` under a ray. It
// matches the authored face records (`brush.faces`), so the returned index can
// drive face selection, material edits and face push/pull directly.
@(private)
level_brush_face_raycast :: proc(
	brush: ^LEVEL_BRUSH,
	origin, direction: [3]f32,
) -> (face_index: int, distance: f32, hit: [3]f32, ok: bool) {
	face_index = -1
	if brush == nil || len(brush.faces) == 0 do return -1, 0, {}, false
	dir_len := mth.vec3_len(direction)
	if !(dir_len > 1e-8) do return -1, 0, {}, false
	dir := [3]f32{direction[0] / dir_len, direction[1] / dir_len, direction[2] / dir_len}
	best := f32(1e30)
	for face, fi in brush.faces {
		loop := brush_face_loop(brush, face)
		if len(loop) < 3 do continue
		p0 := level_brush_local_to_world(brush, loop[0])
		for i in 1 ..< len(loop) - 1 {
			p1 := level_brush_local_to_world(brush, loop[i])
			p2 := level_brush_local_to_world(brush, loop[i + 1])
			t, tri_ok := brush_ray_triangle(origin, dir, p0, p1, p2)
			if !tri_ok || t >= best do continue
			best = t
			face_index = fi
			hit = {
				origin[0] + dir[0] * t,
				origin[1] + dir[1] * t,
				origin[2] + dir[2] * t,
			}
			ok = true
		}
	}
	if !ok do return -1, 0, {}, false
	return face_index, best, hit, true
}

// level_brush_face_uv evaluates a face's planar UV for a local-space point.
@(private)
level_brush_face_uv :: proc(face: LEVEL_BRUSH_FACE, point: [3]f32) -> [2]f32 {
	u := brush_dot3(face.uv_u, point)
	v := brush_dot3(face.uv_v, point)
	c := math.cos(face.uv_rotation)
	s := math.sin(face.uv_rotation)
	r_u := u * c - v * s
	r_v := u * s + v * c
	return {
		r_u * face.uv_scale[0] + face.uv_offset[0],
		r_v * face.uv_scale[1] + face.uv_offset[1],
	}
}

// level_brush_topology_build derives the solid from a world-space half-space set:
// every triple of planes yields a candidate vertex, kept only when it lies inside
// all planes. Faces are the vertices on each plane, sorted around the plane
// normal. The result is the intersection of the half-spaces, so it is convex.
@(private)
level_brush_topology_build :: proc(
	planes: []LEVEL_PLANE,
	allocator := context.allocator,
) -> (topology: BRUSH_TOPOLOGY, error: BRUSH_TOPOLOGY_ERROR) {
	if len(planes) < 4 do return {}, .Too_Few_Planes

	topology.allocator = allocator
	normalized := make([]LEVEL_PLANE, len(planes), allocator)
	defer delete(normalized, allocator)
	sources := make([]int, len(planes), allocator)
	defer delete(sources, allocator)
	for plane, i in planes {
		length := math.sqrt(brush_dot3(plane.normal, plane.normal))
		if length < BRUSH_PLANE_EPSILON do return {}, .Degenerate_Plane
		inv := 1.0 / length
		normalized[i] = {
			normal = {plane.normal[0] * inv, plane.normal[1] * inv, plane.normal[2] * inv},
			distance = plane.distance * inv,
		}
	}

	// A split can add a plane coplanar with an existing face. A duplicate
	// half-space would be counted as a second face and corrupt the derived
	// topology, so keep one plane per distinct half-space.
	n := 0
	for i in 0 ..< len(normalized) {
		duplicate := false
		for j in 0 ..< n {
			if abs(normalized[i].normal[0] - normalized[j].normal[0]) <= BRUSH_PLANE_EPSILON &&
			   abs(normalized[i].normal[1] - normalized[j].normal[1]) <= BRUSH_PLANE_EPSILON &&
			   abs(normalized[i].normal[2] - normalized[j].normal[2]) <= BRUSH_PLANE_EPSILON &&
			   abs(normalized[i].distance - normalized[j].distance) <= BRUSH_TOPOLOGY_EPSILON {
				duplicate = true
				break
			}
		}
		if duplicate do continue
		normalized[n] = normalized[i]
		sources[n] = i
		n += 1
	}
	if n < 4 do return {}, .Too_Few_Planes

	topology.vertices = make([dynamic][3]f32, allocator)
	topology.indices = make([dynamic]u32, allocator)
	topology.faces = make([dynamic]BRUSH_FACE, allocator)
	topology.edges = make([dynamic][2]u32, allocator)

	eps2 := BRUSH_TOPOLOGY_EPSILON * BRUSH_TOPOLOGY_EPSILON
	for i in 0 ..< n {
		for j in i + 1 ..< n {
			for k in j + 1 ..< n {
				point, hit := brush_plane_intersection(normalized[i], normalized[j], normalized[k])
				if !hit do continue

				inside := true
				for m in 0 ..< n {
					if brush_dot3(normalized[m].normal, point) >
					   normalized[m].distance + BRUSH_TOPOLOGY_EPSILON {
						inside = false
						break
					}
				}
				if !inside do continue

				duplicate := false
				for vertex in topology.vertices {
					dx := point[0] - vertex[0]
					dy := point[1] - vertex[1]
					dz := point[2] - vertex[2]
					if dx * dx + dy * dy + dz * dz <= eps2 {
						duplicate = true
						break
					}
				}
				if !duplicate do append(&topology.vertices, point)
			}
		}
	}
	if len(topology.vertices) < 4 {
		level_brush_topology_free(&topology)
		return topology, .No_Vertices
	}

	gathered := make([dynamic]u32, 0, 8, allocator)
	defer delete(gathered)

	for plane_index in 0 ..< n {
		plane := normalized[plane_index]
		clear(&gathered)

		centroid: [3]f32
		for vertex, vertex_index in topology.vertices {
			if abs(brush_dot3(plane.normal, vertex) - plane.distance) <= BRUSH_TOPOLOGY_EPSILON {
				append(&gathered, u32(vertex_index))
				centroid[0] += vertex[0]
				centroid[1] += vertex[1]
				centroid[2] += vertex[2]
			}
		}
		if len(gathered) < 3 do continue
		inv := 1.0 / f32(len(gathered))
		centroid = {centroid[0] * inv, centroid[1] * inv, centroid[2] * inv}

		u, v := brush_plane_basis(plane.normal)
		for a in 1 ..< len(gathered) {
			key := gathered[a]
			d := [3]f32 {
				topology.vertices[key][0] - centroid[0],
				topology.vertices[key][1] - centroid[1],
				topology.vertices[key][2] - centroid[2],
			}
			key_angle := math.atan2(brush_dot3(d, v), brush_dot3(d, u))

			b := a - 1
			for b >= 0 {
				other := gathered[b]
				od := [3]f32 {
					topology.vertices[other][0] - centroid[0],
					topology.vertices[other][1] - centroid[1],
					topology.vertices[other][2] - centroid[2],
				}
				if math.atan2(brush_dot3(od, v), brush_dot3(od, u)) <= key_angle do break
				gathered[b + 1] = gathered[b]
				b -= 1
			}
			gathered[b + 1] = key
		}

		first := len(topology.indices)
		for vertex_index in gathered do append(&topology.indices, vertex_index)
		append(&topology.faces, BRUSH_FACE {
			plane_index = sources[plane_index],
			first = first,
			count = len(gathered),
		})
		for a in 0 ..< len(gathered) {
			brush_topology_add_edge(&topology.edges, gathered[a], gathered[(a + 1) % len(gathered)])
		}
	}
	if len(topology.faces) < 4 {
		level_brush_topology_free(&topology)
		return topology, .Open_Solid
	}

	return topology, .None
}

// level_brush_mesh_topology_build derives a topology from an explicit mesh
// brush's authored face loops. Face order matches brush.faces so face indices
// stay interchangeable with authored face records.
@(private)
level_brush_mesh_topology_build :: proc(
	brush: ^LEVEL_BRUSH,
	world: bool,
	allocator := context.allocator,
) -> (topology: BRUSH_TOPOLOGY, error: BRUSH_TOPOLOGY_ERROR) {
	if brush == nil || len(brush.faces) == 0 do return {}, .Too_Few_Planes
	topology.allocator = allocator
	topology.vertices = make([dynamic][3]f32, allocator)
	topology.indices = make([dynamic]u32, allocator)
	topology.faces = make([dynamic]BRUSH_FACE, allocator)
	topology.edges = make([dynamic][2]u32, allocator)
	eps2 := BRUSH_TOPOLOGY_EPSILON * BRUSH_TOPOLOGY_EPSILON

	for face, face_index in brush.faces {
		loop := brush_face_loop(brush, face)
		if len(loop) < 3 {
			level_brush_topology_free(&topology)
			return {}, .Open_Solid
		}
		first := len(topology.indices)
		for local in loop {
			point := local
			if world do point = level_brush_local_to_world(brush, local)
			found := -1
			for vertex, vertex_index in topology.vertices {
				dx := point[0] - vertex[0]
				dy := point[1] - vertex[1]
				dz := point[2] - vertex[2]
				if dx * dx + dy * dy + dz * dz <= eps2 {
					found = vertex_index
					break
				}
			}
			if found < 0 {
				append(&topology.vertices, point)
				found = len(topology.vertices) - 1
			}
			append(&topology.indices, u32(found))
		}
		count := len(loop)
		append(&topology.faces, BRUSH_FACE {
			plane_index = face_index,
			first       = first,
			count       = count,
		})
		for k in 0 ..< count {
			a := topology.indices[first + k]
			b := topology.indices[first + (k + 1) % count]
			brush_topology_add_edge(&topology.edges, a, b)
		}
	}
	if len(topology.faces) == 0 || len(topology.vertices) < 3 {
		level_brush_topology_free(&topology)
		return {}, .No_Vertices
	}
	return topology, .None
}

// level_brush_world_planes returns the brush's outward half-spaces in world
// space. The caller owns the slice.
@(private)
level_brush_world_planes :: proc(
	brush: ^LEVEL_BRUSH,
	allocator := context.allocator,
) -> (planes: []LEVEL_PLANE, ok: bool) {
	local, local_ok := level_brush_local_planes(brush, allocator)
	if !local_ok do return nil, false
	defer delete(local, allocator)

	planes = make([]LEVEL_PLANE, len(local), allocator)
	for plane, i in local {
		normal := brush_quat_rotate(brush.rotation, plane.normal)
		planes[i] = {
			normal = normal,
			distance = plane.distance + brush_dot3(normal, brush.position),
		}
	}
	return planes, true
}

// level_brush_recenter_convex moves a convex brush's local origin to the
// world-space centre of its derived vertices, keeping the solid in place. Clip
// and subtract fragments otherwise sit at the origin with world-space planes,
// which puts the gizmo pivot and numeric position in the wrong place.
@(private)
level_brush_recenter_convex :: proc(
	brush: ^LEVEL_BRUSH, allocator := context.allocator,
) -> bool {
	if brush == nil || brush.kind != .Convex || len(brush.planes) == 0 do return false
	topology, error := level_brush_topology(brush, allocator)
	defer level_brush_topology_free(&topology)
	if error != .None do return false
	lo, hi := [3]f32{1e30, 1e30, 1e30}, [3]f32{-1e30, -1e30, -1e30}
	for vertex in topology.vertices {
		for axis in 0 ..< 3 {
			lo[axis] = min(lo[axis], vertex[axis])
			hi[axis] = max(hi[axis], vertex[axis])
		}
	}
	center := [3]f32{
		(lo[0] + hi[0]) * 0.5,
		(lo[1] + hi[1]) * 0.5,
		(lo[2] + hi[2]) * 0.5,
	}
	delta := [3]f32{
		brush.position[0] - center[0],
		brush.position[1] - center[1],
		brush.position[2] - center[2],
	}
	for &plane in brush.planes {
		normal := brush_quat_rotate(brush.rotation, plane.normal)
		plane.distance += brush_dot3(normal, delta)
	}
	local_shift := brush_quat_inverse_rotate(brush.rotation, delta)
	for &face in brush.faces {
		du := brush_dot3(face.uv_u, local_shift)
		dv := brush_dot3(face.uv_v, local_shift)
		c := math.cos(face.uv_rotation)
		s := math.sin(face.uv_rotation)
		face.uv_offset[0] -= (du * c - dv * s) * face.uv_scale[0]
		face.uv_offset[1] -= (du * s + dv * c) * face.uv_scale[1]
	}
	for &vertex in brush.face_vertices {
		vertex[0] += local_shift[0]
		vertex[1] += local_shift[1]
		vertex[2] += local_shift[2]
	}
	brush.position = center
	return true
}

// level_brush_split_planes splits a convex world-space plane set by a world
// plane. The front slice owns `dot(n, x) >= d`; the back slice owns
// `dot(n, x) <= d`. The caller owns both slices.
@(private)
level_brush_split_planes :: proc(
	planes: []LEVEL_PLANE,
	split: LEVEL_PLANE,
	allocator := context.allocator,
) -> (front, back: []LEVEL_PLANE, ok: bool) {
	length := math.sqrt(brush_dot3(split.normal, split.normal))
	if length < BRUSH_PLANE_EPSILON do return nil, nil, false
	inv := 1.0 / length
	n := [3]f32{split.normal[0] * inv, split.normal[1] * inv, split.normal[2] * inv}
	d := split.distance * inv

	front = make([]LEVEL_PLANE, len(planes) + 1, allocator)
	back = make([]LEVEL_PLANE, len(planes) + 1, allocator)
	copy(front[:len(planes)], planes)
	copy(back[:len(planes)], planes)
	// Front is the outside half-space: -n . x <= -d. Back is n . x <= d.
	front[len(planes)] = {normal = {-n[0], -n[1], -n[2]}, distance = -d}
	back[len(planes)] = {normal = n, distance = d}
	return front, back, true
}

@(private)
brush_planes_have_volume :: proc(planes: []LEVEL_PLANE, allocator := context.allocator) -> bool {
	topology, error := level_brush_topology_build(planes, allocator)
	defer level_brush_topology_free(&topology)
	return error == .None
}

@(private)
level_brush_from_planes :: proc(
	planes: []LEVEL_PLANE,
	texture: string,
	allocator := context.allocator,
) -> LEVEL_BRUSH {
	owned_texture := ""
	if len(texture) > 0 do owned_texture = strings.clone(texture, allocator)
	owned_planes := planes
	if len(owned_planes) > 0 {
		brush_normalize_planes(owned_planes)
		kept := 0
		for i in 0 ..< len(owned_planes) {
			duplicate := false
			for j in 0 ..< kept {
				if abs(owned_planes[i].normal[0] - owned_planes[j].normal[0]) <= BRUSH_PLANE_EPSILON &&
				   abs(owned_planes[i].normal[1] - owned_planes[j].normal[1]) <= BRUSH_PLANE_EPSILON &&
				   abs(owned_planes[i].normal[2] - owned_planes[j].normal[2]) <= BRUSH_PLANE_EPSILON &&
				   abs(owned_planes[i].distance - owned_planes[j].distance) <= BRUSH_TOPOLOGY_EPSILON {
					duplicate = true
					break
				}
			}
			if duplicate do continue
			owned_planes[kept] = owned_planes[i]
			kept += 1
		}
		if kept != len(owned_planes) {
			cleaned := make([]LEVEL_PLANE, kept, allocator)
			copy(cleaned, owned_planes[:kept])
			delete(owned_planes, allocator)
			owned_planes = cleaned
		}
	}
	brush := LEVEL_BRUSH {
		id = level_id_next(),
		kind = .Convex,
		rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
		texture = owned_texture,
		planes = owned_planes,
	}
	level_brush_sync_faces(&brush, allocator)
	return brush
}

// BRUSH_SPLIT is the two convex halves of a clip. A side with no volume is
// flagged invalid and holds no owned data.
@(private)
BRUSH_SPLIT :: struct {
	front:       LEVEL_BRUSH,
	back:        LEVEL_BRUSH,
	front_valid: bool,
	back_valid:  bool,
}

// level_brush_clip splits a brush by a world-space plane. Each returned brush
// owns its planes and must be freed with level_brush_free.
@(private)
level_brush_clip :: proc(
	brush: ^LEVEL_BRUSH,
	plane: LEVEL_PLANE,
	allocator := context.allocator,
) -> (split: BRUSH_SPLIT, ok: bool) {
	if brush == nil do return {}, false
	world, world_ok := level_brush_world_planes(brush, allocator)
	if !world_ok do return {}, false
	defer delete(world, allocator)

	front_planes, back_planes, split_ok := level_brush_split_planes(world, plane, allocator)
	if !split_ok do return {}, false

	split.front_valid = brush_planes_have_volume(front_planes, allocator)
	split.back_valid = brush_planes_have_volume(back_planes, allocator)
	if split.front_valid {
		split.front = level_brush_from_planes(front_planes, brush.texture, allocator)
		level_brush_inherit_faces(&split.front, brush, allocator)
	} else {
		delete(front_planes, allocator)
	}
	if split.back_valid {
		split.back = level_brush_from_planes(back_planes, brush.texture, allocator)
		level_brush_inherit_faces(&split.back, brush, allocator)
	} else {
		delete(back_planes, allocator)
	}
	return split, true
}

// level_brush_subtract returns the convex fragments of `target` outside
// `cutter`. It is the plane-based convex difference used by the CSG stage: each
// cutter plane peels an outside slab from the remaining inside piece. The caller
// owns every fragment and the returned slice.
@(private)
level_brush_subtract :: proc(
	target, cutter: ^LEVEL_BRUSH,
	allocator := context.allocator,
) -> (fragments: []LEVEL_BRUSH, ok: bool) {
	if target == nil || cutter == nil do return nil, false
	target_planes, target_ok := level_brush_world_planes(target, allocator)
	if !target_ok do return nil, false
	cutter_planes, cutter_ok := level_brush_world_planes(cutter, allocator)
	if !cutter_ok {
		delete(target_planes, allocator)
		return nil, false
	}
	defer delete(cutter_planes, allocator)

	remaining := make([dynamic][]LEVEL_PLANE, 0, 8, allocator)
	append(&remaining, target_planes)
	defer {
		for piece in remaining do delete(piece, allocator)
		delete(remaining)
	}

	results := make([dynamic][]LEVEL_PLANE, 0, 8, allocator)
	defer delete(results)

	for plane in cutter_planes {
		next := make([dynamic][]LEVEL_PLANE, 0, len(remaining) + 1, allocator)
		for piece in remaining {
			front, back, split_ok := level_brush_split_planes(piece, plane, allocator)
			delete(piece, allocator)
			if !split_ok do continue
			if brush_planes_have_volume(front, allocator) {
				append(&results, front)
			} else {
				delete(front, allocator)
			}
			if brush_planes_have_volume(back, allocator) {
				append(&next, back)
			} else {
				delete(back, allocator)
			}
		}
		delete(remaining)
		remaining = next
	}

	// Whatever is still in `remaining` is inside the cutter and is discarded by
	// the defer. Convert the outside slabs into brushes (their planes transfer).
	fragments = make([]LEVEL_BRUSH, len(results), allocator)
	for planes, i in results {
		fragments[i] = level_brush_from_planes(planes, target.texture, allocator)
		level_brush_inherit_faces(&fragments[i], target, allocator)
	}
	return fragments, true
}

// level_brush_hollow turns a convex brush into convex wall pieces by subtracting
// an inner solid inset by `thickness` from every face plane. Stairs is unsupported
// because it is a composite of boxes. The caller owns the returned slice.
@(private)
level_brush_hollow :: proc(
	brush: ^LEVEL_BRUSH,
	thickness: f32,
	allocator := context.allocator,
) -> (pieces: []LEVEL_BRUSH, ok: bool) {
	if brush == nil || !(thickness > 0) do return nil, false
	if brush.kind == .Stairs || level_brush_kind_is_mesh_primitive(brush.kind) {
		return nil, false
	}
	outer_planes, outer_ok := level_brush_world_planes(brush, allocator)
	if !outer_ok do return nil, false
	defer delete(outer_planes, allocator)

	inner_planes := make([]LEVEL_PLANE, len(outer_planes), allocator)
	for plane, i in outer_planes {
		length := math.sqrt(brush_dot3(plane.normal, plane.normal))
		if length < BRUSH_PLANE_EPSILON {
			delete(inner_planes, allocator)
			return nil, false
		}
		inv := 1.0 / length
		normal := [3]f32 {
			plane.normal[0] * inv,
			plane.normal[1] * inv,
			plane.normal[2] * inv,
		}
		inner_planes[i] = {normal = normal, distance = plane.distance * inv - thickness}
	}
	if !brush_planes_have_volume(inner_planes, allocator) {
		delete(inner_planes, allocator)
		return nil, false
	}

	inner := level_brush_from_planes(inner_planes, brush.texture, allocator)
	defer level_brush_free(&inner, allocator)
	result, sub_ok := level_brush_subtract(brush, &inner, allocator)
	if !sub_ok do return nil, false
	if len(result) == 0 {
		delete(result, allocator)
		return nil, false
	}
	pieces = result
	for &piece in pieces do _ = level_brush_recenter_convex(&piece, allocator)
	return pieces, true
}

BRUSH_CSG_MAX_PIECES :: 256

@(private)
BRUSH_CSG_DIAGNOSTIC :: enum u8 {
	None,
	Invalid_Input,
	Unsupported_Kind,
	No_Overlap,
	Limit_Exceeded,
}

@(private)
brush_csg_check_input :: proc(brush: ^LEVEL_BRUSH, allocator: mem.Allocator) -> BRUSH_CSG_DIAGNOSTIC {
	if brush == nil do return .Invalid_Input
	topology, error := level_brush_topology(brush, allocator)
	defer level_brush_topology_free(&topology)
	if error == .None do return .None
	if error == .Unsupported_Kind do return .Unsupported_Kind
	return .Invalid_Input
}

@(private)
brush_normalize_planes :: proc(planes: []LEVEL_PLANE) {
	for &plane in planes {
		length := math.sqrt(brush_dot3(plane.normal, plane.normal))
		if length < BRUSH_PLANE_EPSILON do continue
		inv := 1.0 / length
		plane.normal = {plane.normal[0] * inv, plane.normal[1] * inv, plane.normal[2] * inv}
		plane.distance *= inv
	}
}

// level_brush_intersect returns the convex intersection of two convex brushes.
// The result owns its planes and faces; disjoint or touching solids report
// No_Overlap instead of producing an empty brush.
@(private)
level_brush_intersect :: proc(
	a, b: ^LEVEL_BRUSH, allocator := context.allocator,
) -> (result: LEVEL_BRUSH, diagnostic: BRUSH_CSG_DIAGNOSTIC, ok: bool) {
	if a == nil || b == nil do return {}, .Invalid_Input, false
	diagnostic = brush_csg_check_input(a, allocator)
	if diagnostic != .None do return {}, diagnostic, false
	diagnostic = brush_csg_check_input(b, allocator)
	if diagnostic != .None do return {}, diagnostic, false

	a_planes, a_ok := level_brush_world_planes(a, allocator)
	if !a_ok do return {}, .Invalid_Input, false
	defer delete(a_planes, allocator)
	b_planes, b_ok := level_brush_world_planes(b, allocator)
	if !b_ok do return {}, .Invalid_Input, false
	defer delete(b_planes, allocator)

	combined := make([]LEVEL_PLANE, len(a_planes) + len(b_planes), allocator)
	copy(combined[:len(a_planes)], a_planes)
	copy(combined[len(a_planes):], b_planes)
	brush_normalize_planes(combined)

	topology, topo_error := level_brush_topology_build(combined, allocator)
	level_brush_topology_free(&topology)
	if topo_error != .None {
		delete(combined, allocator)
		if topo_error == .No_Vertices || topo_error == .Open_Solid {
			return {}, .No_Overlap, false
		}
		return {}, .Invalid_Input, false
	}

	result = level_brush_from_planes(combined, a.texture, allocator)
	_ = level_brush_recenter_convex(&result, allocator)
	level_brush_inherit_faces(&result, a, allocator)
	level_brush_inherit_faces(&result, b, allocator)
	return result, .None, true
}

// level_brush_union returns a convex decomposition of the union of two convex
// brushes: the first brush plus every fragment of the second that lies outside
// it. The caller owns the returned slice and its brushes.
@(private)
level_brush_union :: proc(
	a, b: ^LEVEL_BRUSH, allocator := context.allocator,
) -> (pieces: []LEVEL_BRUSH, diagnostic: BRUSH_CSG_DIAGNOSTIC, ok: bool) {
	if a == nil || b == nil do return nil, .Invalid_Input, false
	diagnostic = brush_csg_check_input(a, allocator)
	if diagnostic != .None do return nil, diagnostic, false
	diagnostic = brush_csg_check_input(b, allocator)
	if diagnostic != .None do return nil, diagnostic, false

	remainders, subtract_ok := level_brush_subtract(b, a, allocator)
	if !subtract_ok do return nil, .Invalid_Input, false
	if len(remainders) + 1 > BRUSH_CSG_MAX_PIECES {
		for &fragment in remainders do level_brush_free(&fragment, allocator)
		delete(remainders, allocator)
		return nil, .Limit_Exceeded, false
	}

	pieces = make([]LEVEL_BRUSH, len(remainders) + 1, allocator)
	pieces[0] = level_brush_clone(a, allocator)
	pieces[0].id = level_id_next()
	level_brush_sync_faces(&pieces[0], allocator)
	for &fragment, i in remainders {
		level_brush_recenter_convex(&fragment, allocator)
		pieces[i + 1] = fragment
	}
	if remainders != nil do delete(remainders, allocator)
	return pieces, .None, true
}

// level_brush_topology returns the brush's world-space solid. Local planes are
// rotated by `rotation` and offset by `position`, so the derived vertices are
// already in world space.
@(private)
level_brush_topology :: proc(
	brush: ^LEVEL_BRUSH,
	allocator := context.allocator,
) -> (topology: BRUSH_TOPOLOGY, error: BRUSH_TOPOLOGY_ERROR) {
	if brush != nil && brush.kind == .Mesh {
		return level_brush_mesh_topology_build(brush, true, allocator)
	}
	world, ok := level_brush_world_planes(brush, allocator)
	if !ok {
		if brush.kind == .Stairs || level_brush_kind_is_mesh_primitive(brush.kind) {
			return {}, .Unsupported_Kind
		}
		return {}, .Too_Few_Planes
	}
	defer delete(world, allocator)
	return level_brush_topology_build(world, allocator)
}

// brush_ray_planes intersects a ray already in a brush's local space with its
// half-space set. `origin` and `direction` are in local space; the returned
// interval [t0, t1] is the span of the ray inside the convex solid.
@(private)
brush_ray_planes :: proc(
	planes: []LEVEL_PLANE,
	origin, direction: [3]f32,
	limit: f32,
) -> (t0, t1: f32, ok: bool) {
	t0 = 0
	t1 = limit
	for plane in planes {
		denom := brush_dot3(plane.normal, direction)
		num := plane.distance - brush_dot3(plane.normal, origin)
		if abs(denom) <= BRUSH_PLANE_EPSILON {
			if num < -BRUSH_TOPOLOGY_EPSILON do return 0, 0, false
			continue
		}
		t := num / denom
		if denom > 0 {
			if t < t1 do t1 = t
		} else if t > t0 {
			t0 = t
		}
		if t0 > t1 do return 0, 0, false
	}
	return t0, t1, true
}

// level_brush_ray_intersect returns the nearest world-space distance along the
// ray where it enters the brush. `direction` need not be unit length; a zero
// `max_distance` means unbounded. Hidden brushes are the caller's concern.
@(private)
level_brush_ray_intersect :: proc(
	brush: ^LEVEL_BRUSH,
	origin, direction: [3]f32,
	max_distance := f32(0),
	allocator := context.allocator,
) -> (distance: f32, ok: bool) {
	if brush == nil do return 0, false
	dir_len := mth.vec3_len(direction)
	if !(dir_len > 1e-8) do return 0, false
	dir := [3]f32{direction[0] / dir_len, direction[1] / dir_len, direction[2] / dir_len}
	limit := max_distance > 0 ? max_distance : f32(1e30)
	relative := [3]f32{
		origin[0] - brush.position[0],
		origin[1] - brush.position[1],
		origin[2] - brush.position[2],
	}
	local_origin := brush_quat_inverse_rotate(brush.rotation, relative)
	local_dir := brush_quat_inverse_rotate(brush.rotation, dir)

	if brush.kind == .Mesh {
		best := limit
		found := false
		for face in brush.faces {
			loop := brush_face_loop(brush, face)
			if len(loop) < 3 do continue
			for i in 1 ..< len(loop) - 1 {
				t, tri_hit := brush_ray_triangle(
					local_origin, local_dir, loop[0], loop[i], loop[i + 1],
				)
				if !tri_hit || t >= best do continue
				best = t
				found = true
			}
		}
		return best, found
	}

	if level_brush_kind_is_mesh_primitive(brush.kind) {
		mesh, built := level_mesh_primitive_build(brush, allocator)
		if !built {
			level_mesh_primitive_free(&mesh)
			return 0, false
		}
		defer level_mesh_primitive_free(&mesh)
		best := limit
		found := false
		for i := 0; i + 2 < len(mesh.indices); i += 3 {
			ia := mesh.indices[i]
			ib := mesh.indices[i + 1]
			ic := mesh.indices[i + 2]
			if int(ia) >= len(mesh.positions) || int(ib) >= len(mesh.positions) ||
			   int(ic) >= len(mesh.positions) {
				continue
			}
			t, tri_hit := brush_ray_triangle(
				local_origin, local_dir,
				mesh.positions[ia], mesh.positions[ib], mesh.positions[ic],
			)
			if !tri_hit || t >= best do continue
			best = t
			found = true
		}
		return best, found
	}

	if brush.kind == .Stairs {
		boxes := level_brush_stairs_boxes(brush, allocator)
		defer delete(boxes, allocator)
		best := limit
		found := false
		for &box in boxes {
			// Step boxes share the brush rotation, so the already-local ray is
			// valid for each box after converting the box centre to local space.
			world_offset := [3]f32{
				box.position[0] - brush.position[0],
				box.position[1] - brush.position[1],
				box.position[2] - brush.position[2],
			}
			box_center := brush_quat_inverse_rotate(brush.rotation, world_offset)
			t0, _, hit := brush_ray_planes_box(local_origin, local_dir, box_center, box.size * 0.5, best)
			if hit && (!found || t0 < best) {
				best = t0
				found = true
			}
		}
		return best, found
	}

	planes, planes_ok := level_brush_local_planes(brush, allocator)
	if !planes_ok do return 0, false
	defer delete(planes, allocator)
	t0, _, hit := brush_ray_planes(planes, local_origin, local_dir, limit)
	if !hit do return 0, false
	return t0, true
}

// brush_ray_planes_box is the axis-aligned slab test used for stair step boxes.
@(private)
brush_ray_planes_box :: proc(
	origin, direction, center, half: [3]f32,
	limit: f32,
) -> (t0, t1: f32, ok: bool) {
	t0 = 0
	t1 = limit
	for axis in 0 ..< 3 {
		o := origin[axis] - center[axis]
		if abs(direction[axis]) <= BRUSH_PLANE_EPSILON {
			if abs(o) > half[axis] + BRUSH_TOPOLOGY_EPSILON do return 0, 0, false
			continue
		}
		inv := 1.0 / direction[axis]
		a := (-half[axis] - o) * inv
		b := (half[axis] - o) * inv
		if a > b do a, b = b, a
		if a > t0 do t0 = a
		if b < t1 do t1 = b
		if t0 > t1 do return 0, 0, false
	}
	return t0, t1, true
}

// level_brush_surface_raycast picks the nearest visible brush under a ray.
// `max_distance` of 0 is unbounded; hidden brushes are skipped unless
// `include_hidden` is set. Returns the brush index and world distance.
@(private)
level_brush_surface_raycast :: proc(
	surface: ^LEVEL_SURFACE,
	origin, direction: [3]f32,
	max_distance := f32(0),
	include_hidden := false,
	allocator := context.allocator,
) -> (index: int, distance: f32, ok: bool) {
	if surface == nil do return -1, 0, false
	limit := max_distance > 0 ? max_distance : f32(1e30)
	index = -1
	best := limit
	for &brush, i in surface.brushes {
		if (brush.hidden || !level_layer_object_visible(brush.id)) && !include_hidden do continue
		t, hit := level_brush_ray_intersect(&brush, origin, direction, best, allocator)
		if !hit || t > best do continue
		best = t
		index = i
		ok = true
	}
	if !ok do return -1, 0, false
	return index, best, true
}

// level_brush_grid_snap_delta snaps a translation delta to the grid step.
@(private)
level_brush_grid_snap_delta :: proc(delta: [3]f32, step: f32) -> [3]f32 {
	out := delta
	if !(step > 0) do return out
	for axis in 0 ..< 3 do out[axis] = math.round(delta[axis] / step) * step
	return out
}

@(private)
level_brush_id_selected :: proc(ids: []CoreEditor.Level_Object_ID, id: CoreEditor.Level_Object_ID) -> bool {
	for selected in ids {
		if selected == id do return true
	}
	return false
}

// level_brush_vertex_snap_adjust compares the current world vertices of the
// selected brushes against every visible unselected brush and returns the small
// translation that aligns the closest pair within `radius`.
@(private)
level_brush_vertex_snap_adjust :: proc(
	surface: ^LEVEL_SURFACE,
	selected_ids: []CoreEditor.Level_Object_ID,
	radius: f32,
	allocator := context.allocator,
) -> (adjust: [3]f32, ok: bool) {
	if surface == nil || len(selected_ids) == 0 || !(radius > 0) do return {}, false

	moved := make([dynamic][3]f32, 0, 32, allocator)
	targets := make([dynamic][3]f32, 0, 64, allocator)
	defer delete(moved)
	defer delete(targets)

	for &brush in surface.brushes {
		if brush.hidden || !level_layer_object_visible(brush.id) do continue
		topology, topology_error := level_brush_topology(&brush, allocator)
		if topology_error != .None {
			level_brush_topology_free(&topology)
			continue
		}
		if level_brush_id_selected(selected_ids, brush.id) {
			for vertex in topology.vertices do append(&moved, vertex)
		} else {
			for vertex in topology.vertices do append(&targets, vertex)
		}
		level_brush_topology_free(&topology)
	}
	if len(moved) == 0 || len(targets) == 0 do return {}, false

	radius_sq := radius * radius
	best := radius_sq
	for moved_vertex in moved {
		for target in targets {
			dx := target[0] - moved_vertex[0]
			dy := target[1] - moved_vertex[1]
			dz := target[2] - moved_vertex[2]
			dist_sq := dx * dx + dy * dy + dz * dz
			if dist_sq > best do continue
			best = dist_sq
			adjust = {dx, dy, dz}
			ok = true
		}
	}
	return adjust, ok
}
