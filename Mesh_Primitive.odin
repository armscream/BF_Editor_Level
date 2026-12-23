// Generated mesh primitives: Torus, Arch and Pipe are not convex half-space
// solids, so they build a triangle mesh from the brush's size/param instead of
// feeding the convex brush topology pipeline.
package BF_Editor_Level

import "core:math"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"

@(private)
MESH_PRIMITIVE_EPSILON :: f32(1e-4)

@(private)
LEVEL_MESH_PRIMITIVE :: struct {
	positions:  [dynamic][3]f32,
	normals:    [dynamic][3]f32,
	uvs:        [dynamic][2]f32,
	indices:    [dynamic]u32,
	wire_edges: [dynamic][2]u32,
	bounds_min: [3]f32,
	bounds_max: [3]f32,
	allocator:  mem.Allocator,
}

@(private)
level_brush_kind_is_mesh_primitive :: proc(kind: LEVEL_BRUSH_KIND) -> bool {
	#partial switch kind {
	case .Torus, .Arch, .Pipe, .Rounded_Box, .Custom_Mesh:
		return true
	}
	return false
}

@(private)
mesh_primitive_dot3 :: proc(a, b: [3]f32) -> f32 {
	return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]
}

@(private)
mesh_primitive_cross3 :: proc(a, b: [3]f32) -> [3]f32 {
	return {
		a[1] * b[2] - a[2] * b[1],
		a[2] * b[0] - a[0] * b[2],
		a[0] * b[1] - a[1] * b[0],
	}
}

@(private)
mesh_primitive_normalize :: proc(v: [3]f32) -> [3]f32 {
	length := math.sqrt(mesh_primitive_dot3(v, v))
	if length <= MESH_PRIMITIVE_EPSILON do return {0, 1, 0}
	return {v[0] / length, v[1] / length, v[2] / length}
}

@(private)
mesh_primitive_segments :: proc(param: u32, fallback: int) -> int {
	segments := int(param)
	if segments <= 0 do segments = fallback
	if segments < 4 do segments = 4
	if segments > 48 do segments = 48
	return segments
}

@(private)
level_mesh_primitive_init :: proc(mesh: ^LEVEL_MESH_PRIMITIVE, allocator: mem.Allocator) {
	mesh.allocator = allocator
	mesh.positions = make([dynamic][3]f32, 0, 128, allocator)
	mesh.normals = make([dynamic][3]f32, 0, 128, allocator)
	mesh.uvs = make([dynamic][2]f32, 0, 128, allocator)
	mesh.indices = make([dynamic]u32, 0, 256, allocator)
	mesh.wire_edges = make([dynamic][2]u32, 0, 256, allocator)
	mesh.bounds_min = {1e30, 1e30, 1e30}
	mesh.bounds_max = {-1e30, -1e30, -1e30}
}

@(private)
level_mesh_primitive_free :: proc(mesh: ^LEVEL_MESH_PRIMITIVE) {
	if mesh == nil do return
	delete(mesh.positions)
	delete(mesh.normals)
	delete(mesh.uvs)
	delete(mesh.indices)
	delete(mesh.wire_edges)
	mesh^ = {}
}

@(private)
mesh_primitive_add_vertex :: proc(
	mesh: ^LEVEL_MESH_PRIMITIVE,
	position, normal: [3]f32,
	uv: [2]f32,
) -> u32 {
	index := u32(len(mesh.positions))
	append(&mesh.positions, position)
	append(&mesh.normals, normal)
	append(&mesh.uvs, uv)
	for axis in 0 ..< 3 {
		mesh.bounds_min[axis] = min(mesh.bounds_min[axis], position[axis])
		mesh.bounds_max[axis] = max(mesh.bounds_max[axis], position[axis])
	}
	return index
}

@(private)
mesh_primitive_add_quad :: proc(mesh: ^LEVEL_MESH_PRIMITIVE, a, b, c, d: u32) {
	append(&mesh.indices, a, b, c, a, c, d)
}

// mesh_primitive_fix_winding flips triangles whose geometric normal faces away
// from the generated vertex normals, so every primitive has consistent outward
// faces regardless of ring parameterisation direction.
@(private)
mesh_primitive_fix_winding :: proc(mesh: ^LEVEL_MESH_PRIMITIVE) {
	for i := 0; i + 2 < len(mesh.indices); i += 3 {
		ia := mesh.indices[i]
		ib := mesh.indices[i + 1]
		ic := mesh.indices[i + 2]
		if int(ia) >= len(mesh.positions) || int(ib) >= len(mesh.positions) ||
		   int(ic) >= len(mesh.positions) {
			continue
		}
		a := mesh.positions[ia]
		b := mesh.positions[ib]
		c := mesh.positions[ic]
		ab := [3]f32{b[0] - a[0], b[1] - a[1], b[2] - a[2]}
		ac := [3]f32{c[0] - a[0], c[1] - a[1], c[2] - a[2]}
		geometric := mesh_primitive_cross3(ab, ac)
		na := mesh.normals[ia]
		nb := mesh.normals[ib]
		nc := mesh.normals[ic]
		average := [3]f32{na[0] + nb[0] + nc[0], na[1] + nb[1] + nc[1], na[2] + nb[2] + nc[2]}
		if mesh_primitive_dot3(geometric, average) < 0 {
			mesh.indices[i + 1], mesh.indices[i + 2] = ic, ib
		}
	}
}

@(private)
level_mesh_primitive_build_torus :: proc(
	mesh: ^LEVEL_MESH_PRIMITIVE,
	size: [3]f32,
	param: u32,
) -> bool {
	outer := min(size.x, size.z) * 0.5
	if !(outer > MESH_PRIMITIVE_EPSILON) do return false
	minor := clamp(size.y * 0.5, outer * 0.05, outer * 0.45)
	major := outer - minor
	if !(major > MESH_PRIMITIVE_EPSILON) do return false

	major_segments := mesh_primitive_segments(param, 16)
	minor_segments := max(3, major_segments / 2)
	if minor_segments > 24 do minor_segments = 24
	stride := minor_segments + 1

	for iu in 0 ..= major_segments {
		phi := 2 * math.PI * f32(iu) / f32(major_segments)
		cp := math.cos(phi)
		sp := math.sin(phi)
		for iv in 0 ..= minor_segments {
			theta := 2 * math.PI * f32(iv) / f32(minor_segments)
			ct := math.cos(theta)
			st := math.sin(theta)
			normal := [3]f32{ct * cp, st, ct * sp}
			position := [3]f32{
				major * cp + minor * normal[0],
				minor * normal[1],
				major * sp + minor * normal[2],
			}
			uv := [2]f32{f32(iu) / f32(major_segments), f32(iv) / f32(minor_segments)}
			_ = mesh_primitive_add_vertex(mesh, position, normal, uv)
		}
	}

	for iu in 0 ..< major_segments {
		for iv in 0 ..< minor_segments {
			a := u32(iu * stride + iv)
			b := u32((iu + 1) * stride + iv)
			mesh_primitive_add_quad(mesh, a, b, b + 1, a + 1)
		}
	}
	for iu in 0 ..= major_segments {
		for iv in 0 ..< minor_segments {
			a := u32(iu * stride + iv)
			brush_topology_add_edge(&mesh.wire_edges, a, a + 1)
		}
	}
	for iv in 0 ..= minor_segments {
		for iu in 0 ..< major_segments {
			a := u32(iu * stride + iv)
			b := u32((iu + 1) * stride + iv)
			brush_topology_add_edge(&mesh.wire_edges, a, b)
		}
	}
	mesh_primitive_fix_winding(mesh)
	return len(mesh.indices) > 0
}

@(private)
mesh_primitive_add_cap :: proc(
	mesh: ^LEVEL_MESH_PRIMITIVE,
	first_ring_vertex: u32,
	minor_segments: int,
	center: [3]f32,
	normal: [3]f32,
) {
	center_index := mesh_primitive_add_vertex(mesh, center, normal, {0.5, 0.5})
	ring_start := u32(len(mesh.positions))
	for iv in 0 ..= minor_segments {
		old_index := first_ring_vertex + u32(iv)
		position := mesh.positions[old_index]
		_ = mesh_primitive_add_vertex(mesh, position, normal, {0.5, 0.5})
	}
	for iv in 0 ..< minor_segments {
		append(&mesh.indices, center_index, ring_start + u32(iv), ring_start + u32(iv) + 1)
	}
}

@(private)
level_mesh_primitive_build_arch :: proc(
	mesh: ^LEVEL_MESH_PRIMITIVE,
	size: [3]f32,
	param: u32,
) -> bool {
	if !(size.x > MESH_PRIMITIVE_EPSILON) || !(size.y > MESH_PRIMITIVE_EPSILON) ||
	   !(size.z > MESH_PRIMITIVE_EPSILON) {
		return false
	}
	radius := min(min(size.x, size.y) * 0.25, size.z * 0.5)
	if !(radius > MESH_PRIMITIVE_EPSILON) do return false
	radius = min(radius, min(size.x, size.y) * 0.45)
	radius_x := size.x * 0.5 - radius
	if !(radius_x > MESH_PRIMITIVE_EPSILON) do return false
	center_y := -size.y * 0.5
	radius_y := size.y - radius
	if !(radius_y > MESH_PRIMITIVE_EPSILON) do return false

	major_segments := mesh_primitive_segments(param, 16)
	minor_segments := max(3, major_segments / 2)
	if minor_segments > 24 do minor_segments = 24
	stride := minor_segments + 1
	binormal := [3]f32{0, 0, 1}

	for iu in 0 ..= major_segments {
		t := f32(iu) / f32(major_segments)
		theta := math.PI * t
		st := math.sin(theta)
		ct := math.cos(theta)
		center := [3]f32{radius_x * ct, center_y + radius_y * st, 0}
		tangent := [3]f32{-radius_x * st, radius_y * ct, 0}
		if length := math.sqrt(mesh_primitive_dot3(tangent, tangent)); length > MESH_PRIMITIVE_EPSILON {
			tangent = {tangent[0] / length, tangent[1] / length, tangent[2] / length}
		} else {
			tangent = {0, 1, 0}
		}
		normal_side := mesh_primitive_normalize(mesh_primitive_cross3(binormal, tangent))
		for iv in 0 ..= minor_segments {
			alpha := 2 * math.PI * f32(iv) / f32(minor_segments)
			ca := math.cos(alpha)
			sa := math.sin(alpha)
			normal := [3]f32{
				normal_side[0] * ca + binormal[0] * sa,
				normal_side[1] * ca + binormal[1] * sa,
				normal_side[2] * ca + binormal[2] * sa,
			}
			position := [3]f32{
				center[0] + radius * normal[0],
				center[1] + radius * normal[1],
				center[2] + radius * normal[2],
			}
			uv := [2]f32{t, f32(iv) / f32(minor_segments)}
			_ = mesh_primitive_add_vertex(mesh, position, normal, uv)
		}
	}

	for iu in 0 ..< major_segments {
		for iv in 0 ..< minor_segments {
			a := u32(iu * stride + iv)
			b := u32((iu + 1) * stride + iv)
			mesh_primitive_add_quad(mesh, a, b, b + 1, a + 1)
		}
	}
	for iu in 0 ..= major_segments {
		for iv in 0 ..< minor_segments {
			a := u32(iu * stride + iv)
			brush_topology_add_edge(&mesh.wire_edges, a, a + 1)
		}
	}
	for iv in 0 ..= minor_segments {
		for iu in 0 ..< major_segments {
			a := u32(iu * stride + iv)
			b := u32((iu + 1) * stride + iv)
			brush_topology_add_edge(&mesh.wire_edges, a, b)
		}
	}

	mesh_primitive_add_cap(
		mesh, 0, minor_segments,
		[3]f32{radius_x, center_y, 0}, [3]f32{0, -1, 0},
	)
	end_ring := u32(major_segments * stride)
	mesh_primitive_add_cap(
		mesh, end_ring, minor_segments,
		[3]f32{-radius_x, center_y, 0}, [3]f32{0, -1, 0},
	)
	mesh_primitive_fix_winding(mesh)
	return len(mesh.indices) > 0
}

@(private)
level_mesh_primitive_build_pipe :: proc(
	mesh: ^LEVEL_MESH_PRIMITIVE,
	size: [3]f32,
	param: u32,
) -> bool {
	outer := min(size.x, size.z) * 0.5
	height := size.y
	if !(outer > MESH_PRIMITIVE_EPSILON) || !(height > MESH_PRIMITIVE_EPSILON) do return false
	inner := outer * 0.75
	half_h := height * 0.5
	sides := mesh_primitive_segments(param, 16)

	outer_bottom := make([]u32, sides + 1, mesh.allocator)
	outer_top := make([]u32, sides + 1, mesh.allocator)
	inner_bottom := make([]u32, sides + 1, mesh.allocator)
	inner_top := make([]u32, sides + 1, mesh.allocator)
	top_outer_cap := make([]u32, sides + 1, mesh.allocator)
	top_inner_cap := make([]u32, sides + 1, mesh.allocator)
	bottom_outer_cap := make([]u32, sides + 1, mesh.allocator)
	bottom_inner_cap := make([]u32, sides + 1, mesh.allocator)
	defer {
		delete(outer_bottom, mesh.allocator)
		delete(outer_top, mesh.allocator)
		delete(inner_bottom, mesh.allocator)
		delete(inner_top, mesh.allocator)
		delete(top_outer_cap, mesh.allocator)
		delete(top_inner_cap, mesh.allocator)
		delete(bottom_outer_cap, mesh.allocator)
		delete(bottom_inner_cap, mesh.allocator)
	}

	for i in 0 ..= sides {
		angle := 2 * math.PI * f32(i) / f32(sides)
		c := math.cos(angle)
		s := math.sin(angle)
		v := f32(i) / f32(sides)
		position_bottom := [3]f32{outer * c, -half_h, outer * s}
		position_top := [3]f32{outer * c, half_h, outer * s}
		inner_bottom_position := [3]f32{inner * c, -half_h, inner * s}
		inner_top_position := [3]f32{inner * c, half_h, inner * s}
		outer_normal := [3]f32{c, 0, s}
		inner_normal := [3]f32{-c, 0, -s}

		outer_bottom[i] = mesh_primitive_add_vertex(mesh, position_bottom, outer_normal, {v, 0})
		outer_top[i] = mesh_primitive_add_vertex(mesh, position_top, outer_normal, {v, 1})
		inner_bottom[i] = mesh_primitive_add_vertex(mesh, inner_bottom_position, inner_normal, {v, 0})
		inner_top[i] = mesh_primitive_add_vertex(mesh, inner_top_position, inner_normal, {v, 1})

		uv_outer := [2]f32{0.5 + 0.5 * c, 0.5 + 0.5 * s}
		uv_inner := [2]f32{0.5 + 0.5 * (inner / outer) * c, 0.5 + 0.5 * (inner / outer) * s}
		top_outer_cap[i] = mesh_primitive_add_vertex(mesh, position_top, {0, 1, 0}, uv_outer)
		top_inner_cap[i] = mesh_primitive_add_vertex(mesh, inner_top_position, {0, 1, 0}, uv_inner)
		bottom_outer_cap[i] = mesh_primitive_add_vertex(mesh, position_bottom, {0, -1, 0}, uv_outer)
		bottom_inner_cap[i] = mesh_primitive_add_vertex(
			mesh, inner_bottom_position, {0, -1, 0}, uv_inner,
		)
	}

	for i in 0 ..< sides {
		mesh_primitive_add_quad(
			mesh, outer_bottom[i], outer_top[i], outer_top[i + 1], outer_bottom[i + 1],
		)
		mesh_primitive_add_quad(
			mesh, inner_bottom[i], inner_bottom[i + 1], inner_top[i + 1], inner_top[i],
		)
		mesh_primitive_add_quad(
			mesh, top_outer_cap[i], top_inner_cap[i], top_inner_cap[i + 1], top_outer_cap[i + 1],
		)
		mesh_primitive_add_quad(
			mesh, bottom_outer_cap[i], bottom_outer_cap[i + 1],
			bottom_inner_cap[i + 1], bottom_inner_cap[i],
		)

		brush_topology_add_edge(&mesh.wire_edges, outer_bottom[i], outer_bottom[i + 1])
		brush_topology_add_edge(&mesh.wire_edges, outer_top[i], outer_top[i + 1])
		brush_topology_add_edge(&mesh.wire_edges, inner_bottom[i], inner_bottom[i + 1])
		brush_topology_add_edge(&mesh.wire_edges, inner_top[i], inner_top[i + 1])
		brush_topology_add_edge(&mesh.wire_edges, outer_bottom[i], outer_top[i])
		brush_topology_add_edge(&mesh.wire_edges, inner_bottom[i], inner_top[i])
	}
	mesh_primitive_fix_winding(mesh)
	return len(mesh.indices) > 0
}

@(private)
level_mesh_primitive_build_rounded_box :: proc(
	mesh: ^LEVEL_MESH_PRIMITIVE,
	size: [3]f32,
	param: u32,
) -> bool {
	h := [3]f32{size.x * 0.5, size.y * 0.5, size.z * 0.5}
	if !(h.x > MESH_PRIMITIVE_EPSILON) || !(h.y > MESH_PRIMITIVE_EPSILON) ||
	   !(h.z > MESH_PRIMITIVE_EPSILON) {
		return false
	}
	radius := min(h.x, min(h.y, h.z)) * 0.2
	if !(radius > MESH_PRIMITIVE_EPSILON) do return false
	inner := [3]f32{
		max(h.x - radius, 0),
		max(h.y - radius, 0),
		max(h.z - radius, 0),
	}
	segments := int(param)
	if segments <= 0 do segments = 2
	if segments < 1 do segments = 1
	if segments > 8 do segments = 8
	stride := segments + 1

	faces := [6]struct {
		axis: int,
		sign: f32,
		u:    int,
		v:    int,
	}{
		{0, 1, 2, 1},
		{0, -1, 2, 1},
		{1, 1, 0, 2},
		{1, -1, 0, 2},
		{2, 1, 0, 1},
		{2, -1, 0, 1},
	}

	for face in faces {
		base := u32(len(mesh.positions))
		for iu in 0 ..= segments {
			u := -1 + 2 * f32(iu) / f32(segments)
			for iv in 0 ..= segments {
				v := -1 + 2 * f32(iv) / f32(segments)
				p: [3]f32
				p[face.axis] = face.sign * h[face.axis]
				p[face.u] = u * h[face.u]
				p[face.v] = v * h[face.v]
				q := [3]f32{
					clamp(p[0], -inner[0], inner[0]),
					clamp(p[1], -inner[1], inner[1]),
					clamp(p[2], -inner[2], inner[2]),
				}
				diff := [3]f32{p[0] - q[0], p[1] - q[1], p[2] - q[2]}
				normal: [3]f32
				if mesh_primitive_dot3(diff, diff) <= MESH_PRIMITIVE_EPSILON * MESH_PRIMITIVE_EPSILON {
					normal[face.axis] = face.sign
				} else {
					normal = mesh_primitive_normalize(diff)
				}
				position := [3]f32{
					q[0] + normal[0] * radius,
					q[1] + normal[1] * radius,
					q[2] + normal[2] * radius,
				}
				uv := [2]f32{f32(iu) / f32(segments), f32(iv) / f32(segments)}
				_ = mesh_primitive_add_vertex(mesh, position, normal, uv)
			}
		}
		for iu in 0 ..< segments {
			for iv in 0 ..< segments {
				a := base + u32(iu * stride + iv)
				b := base + u32((iu + 1) * stride + iv)
				mesh_primitive_add_quad(mesh, a, b, b + 1, a + 1)
				brush_topology_add_edge(&mesh.wire_edges, a, b)
				brush_topology_add_edge(&mesh.wire_edges, a, a + 1)
			}
		}
		for iu in 0 ..= segments {
			last := base + u32(iu * stride + segments)
			prev := base + u32(iu * stride + segments - 1)
			brush_topology_add_edge(&mesh.wire_edges, prev, last)
		}
	}
	mesh_primitive_fix_winding(mesh)
	return len(mesh.indices) > 0
}

@(private)
level_custom_mesh_source_resolve :: proc(
	source: string,
	allocator := context.allocator,
) -> (path: string, ok: bool) {
	trimmed := strings.trim_space(source)
	if len(trimmed) == 0 do return "", false
	if filepath.is_abs(trimmed) {
		if !os.exists(trimmed) do return "", false
		owned := strings.clone(trimmed, allocator)
		return owned, true
	}
	if root, root_ok := level_pcg_bake_root(context.temp_allocator); root_ok {
		if joined, err := filepath.join({root, trimmed}, allocator); err == nil {
			if os.exists(joined) do return joined, true
			delete(joined, allocator)
		}
	}
	if root, root_ok := level_project_root(context.temp_allocator); root_ok {
		if joined, err := filepath.join({root, trimmed}, allocator); err == nil {
			if os.exists(joined) do return joined, true
			delete(joined, allocator)
		}
	}
	return "", false
}

@(private)
level_custom_mesh_source_from_path :: proc(
	abs_path: string,
	allocator := context.allocator,
) -> string {
	if len(abs_path) == 0 do return ""
	if ps := EXT.settings; ps != nil && len(ps.asset_root_absolute) > 0 {
		if rel, err := filepath.rel(ps.asset_root_absolute, abs_path, allocator); err == nil {
			inside := len(rel) > 0 && rel != "." && !filepath.is_abs(rel) &&
				!strings.has_prefix(rel, "..")
			if inside do return rel
			delete(rel, allocator)
		}
	}
	owned := strings.clone(abs_path, allocator)
	return owned
}

@(private)
level_mesh_primitive_build_custom :: proc(
	mesh: ^LEVEL_MESH_PRIMITIVE,
	source: string,
	allocator: mem.Allocator,
) -> bool {
	if len(strings.trim_space(source)) == 0 do return false
	resolved, resolved_ok := level_custom_mesh_source_resolve(source, allocator)
	if !resolved_ok do return false
	defer delete(resolved, allocator)

	decode_root := ""
	if !filepath.is_abs(resolved) {
		root, root_ok := level_pcg_bake_root(allocator)
		if !root_ok do return false
		decode_root = root
		defer delete(root, allocator)
	}
	decoded := pcg_bake_decode_source(decode_root, resolved, allocator)
	defer pcg_bake_source_free(&decoded, allocator)
	if !decoded.ok || len(decoded.groups) == 0 do return false

	seen_edges := make(map[u64]bool, 1024, allocator)
	defer delete(seen_edges)
	wire_limit := 16384
	for &group in decoded.groups {
		base := u32(len(mesh.positions))
		for record in group.records {
			_ = mesh_primitive_add_vertex(mesh, record.position, record.normal, record.uv)
		}
		for index in group.indices {
			if index < u32(len(group.records)) do append(&mesh.indices, base + index)
		}
		if len(mesh.wire_edges) < wire_limit {
			for i := 0; i + 2 < len(group.indices); i += 3 {
				tri := [3]u32{
					base + group.indices[i],
					base + group.indices[i + 1],
					base + group.indices[i + 2],
				}
				tri_edges := [3][2]u32{{tri[0], tri[1]}, {tri[1], tri[2]}, {tri[2], tri[0]}}
				for edge in tri_edges {
					lo, hi := edge[0], edge[1]
					if lo > hi do lo, hi = hi, lo
					if lo == hi do continue
					key := (u64(lo) << 32) | u64(hi)
					if key in seen_edges do continue
					seen_edges[key] = true
					append(&mesh.wire_edges, [2]u32{lo, hi})
					if len(mesh.wire_edges) >= wire_limit do break
				}
				if len(mesh.wire_edges) >= wire_limit do break
			}
		}
	}
	return len(mesh.positions) > 0 && len(mesh.indices) >= 3
}

@(private)
level_mesh_primitive_build :: proc(
	brush: ^LEVEL_BRUSH,
	allocator := context.allocator,
) -> (mesh: LEVEL_MESH_PRIMITIVE, ok: bool) {
	if brush == nil || !level_brush_kind_is_mesh_primitive(brush.kind) do return {}, false
	level_mesh_primitive_init(&mesh, allocator)
	generated := false
	switch brush.kind {
	case .Torus:
		generated = level_mesh_primitive_build_torus(&mesh, brush.size, brush.param)
	case .Arch:
		generated = level_mesh_primitive_build_arch(&mesh, brush.size, brush.param)
	case .Pipe:
		generated = level_mesh_primitive_build_pipe(&mesh, brush.size, brush.param)
	case .Rounded_Box:
		generated = level_mesh_primitive_build_rounded_box(&mesh, brush.size, brush.param)
	case .Custom_Mesh:
		generated = level_mesh_primitive_build_custom(&mesh, brush.source, allocator)
	case .Box, .Cylinder, .Stairs, .Convex, .Plane, .Sphere, .Capsule, .Cone, .Wedge, .Quad,
	     .Chamfer_Box, .Half_Cylinder, .Mesh:
	}
	if !generated || len(mesh.positions) == 0 || len(mesh.indices) < 3 {
		level_mesh_primitive_free(&mesh)
		return {}, false
	}
	return mesh, true
}

@(private)
level_brush_mesh_primitive_world_bounds :: proc(
	brush: ^LEVEL_BRUSH,
	allocator := context.allocator,
) -> (lo, hi: [3]f32, ok: bool) {
	mesh, built := level_mesh_primitive_build(brush, allocator)
	if !built {
		level_mesh_primitive_free(&mesh)
		return {}, {}, false
	}
	defer level_mesh_primitive_free(&mesh)
	lo = {1e30, 1e30, 1e30}
	hi = {-1e30, -1e30, -1e30}
	for vertex in mesh.positions {
		world := level_brush_local_to_world(brush, vertex)
		for axis in 0 ..< 3 {
			lo[axis] = min(lo[axis], world[axis])
			hi[axis] = max(hi[axis], world[axis])
		}
	}
	return lo, hi, len(mesh.positions) > 0
}
