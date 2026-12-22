// Closest-point queries from authoring points to visible brush surfaces. Used by
// spline mesh snapping and socket-aware viewport snapping.
package BF_Editor_Level

import "core:math"

@(private)
snap_dot3 :: proc(a, b: [3]f32) -> f32 {
	return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]
}

@(private)
snap_closest_point_on_triangle :: proc(p, a, b, c: [3]f32) -> [3]f32 {
	ab := [3]f32{b[0] - a[0], b[1] - a[1], b[2] - a[2]}
	ac := [3]f32{c[0] - a[0], c[1] - a[1], c[2] - a[2]}
	ap := [3]f32{p[0] - a[0], p[1] - a[1], p[2] - a[2]}
	d1 := snap_dot3(ab, ap)
	d2 := snap_dot3(ac, ap)
	if d1 <= 0 && d2 <= 0 do return a

	bp := [3]f32{p[0] - b[0], p[1] - b[1], p[2] - b[2]}
	d3 := snap_dot3(ab, bp)
	d4 := snap_dot3(ac, bp)
	if d3 >= 0 && d4 <= d3 do return b

	vc := d1 * d4 - d3 * d2
	if vc <= 0 && d1 >= 0 && d3 <= 0 {
		denom := d1 - d3
		if abs(denom) <= 1e-12 do return a
		v := d1 / denom
		return {a[0] + ab[0] * v, a[1] + ab[1] * v, a[2] + ab[2] * v}
	}

	cp := [3]f32{p[0] - c[0], p[1] - c[1], p[2] - c[2]}
	d5 := snap_dot3(ab, cp)
	d6 := snap_dot3(ac, cp)
	if d6 >= 0 && d5 <= d6 do return c

	vb := d5 * d2 - d1 * d6
	if vb <= 0 && d2 >= 0 && d6 <= 0 {
		denom := d2 - d6
		if abs(denom) <= 1e-12 do return a
		w := d2 / denom
		return {a[0] + ac[0] * w, a[1] + ac[1] * w, a[2] + ac[2] * w}
	}

	va := d3 * d6 - d5 * d4
	if va <= 0 && (d4 - d3) >= 0 && (d5 - d6) >= 0 {
		denom := (d4 - d3) + (d5 - d6)
		if abs(denom) <= 1e-12 do return b
		w := (d4 - d3) / denom
		return {
			b[0] + (c[0] - b[0]) * w,
			b[1] + (c[1] - b[1]) * w,
			b[2] + (c[2] - b[2]) * w,
		}
	}

	denom := va + vb + vc
	if abs(denom) <= 1e-12 do return a
	v := vb / denom
	w := vc / denom
	return {
		a[0] + ab[0] * v + ac[0] * w,
		a[1] + ab[1] * v + ac[1] * w,
		a[2] + ab[2] * v + ac[2] * w,
	}
}

@(private)
snap_dist_sq :: proc(a, b: [3]f32) -> f32 {
	dx := a[0] - b[0]
	dy := a[1] - b[1]
	dz := a[2] - b[2]
	return dx * dx + dy * dy + dz * dz
}

// level_brush_closest_point_on_surface returns the nearest point on one convex
// brush's surface. Stairs decomposes into its step boxes.
@(private)
level_brush_closest_point_on_surface :: proc(
	brush: ^LEVEL_BRUSH,
	point: [3]f32,
	allocator := context.allocator,
) -> (closest: [3]f32, distance: f32, ok: bool) {
	if brush == nil do return {}, 0, false
	if level_brush_kind_is_mesh_primitive(brush.kind) {
		mesh, built := level_mesh_primitive_build(brush, allocator)
		if !built {
			level_mesh_primitive_free(&mesh)
			return {}, 0, false
		}
		defer level_mesh_primitive_free(&mesh)
		relative := [3]f32{
			point[0] - brush.position[0],
			point[1] - brush.position[1],
			point[2] - brush.position[2],
		}
		local_point := brush_quat_inverse_rotate(brush.rotation, relative)
		best_sq := f32(1e30)
		closest_local: [3]f32
		for i := 0; i + 2 < len(mesh.indices); i += 3 {
			ia := mesh.indices[i]
			ib := mesh.indices[i + 1]
			ic := mesh.indices[i + 2]
			if int(ia) >= len(mesh.positions) || int(ib) >= len(mesh.positions) ||
			   int(ic) >= len(mesh.positions) {
				continue
			}
			candidate := snap_closest_point_on_triangle(
				local_point, mesh.positions[ia], mesh.positions[ib], mesh.positions[ic],
			)
			sq := snap_dist_sq(local_point, candidate)
			if sq < best_sq {
				best_sq = sq
				closest_local = candidate
				ok = true
			}
		}
		if !ok do return {}, 0, false
		closest = level_brush_local_to_world(brush, closest_local)
		return closest, math.sqrt(best_sq), true
	}
	if brush.kind == .Stairs {
		boxes := level_brush_stairs_boxes(brush, allocator)
		defer delete(boxes, allocator)
		best_sq := f32(1e30)
		for &box in boxes {
			box_closest, _, box_ok := level_brush_closest_point_on_surface(&box, point, allocator)
			if !box_ok do continue
			sq := snap_dist_sq(point, box_closest)
			if sq < best_sq {
				best_sq = sq
				closest = box_closest
				ok = true
			}
		}
		if !ok do return {}, 0, false
		return closest, math.sqrt(best_sq), true
	}

	topology, topology_error := level_brush_topology(brush, allocator)
	defer level_brush_topology_free(&topology)
	if topology_error != .None || len(topology.vertices) == 0 do return {}, 0, false

	best_sq := f32(1e30)
	for face in topology.faces {
		if face.count < 3 || face.first < 0 ||
		   face.first + face.count > len(topology.indices) {
			continue
		}
		v0_index := int(topology.indices[face.first])
		if v0_index < 0 || v0_index >= len(topology.vertices) do continue
		a := topology.vertices[v0_index]
		for i in 1 ..< face.count - 1 {
			ib := int(topology.indices[face.first + i])
			ic := int(topology.indices[face.first + i + 1])
			if ib < 0 || ib >= len(topology.vertices) ||
			   ic < 0 || ic >= len(topology.vertices) {
				continue
			}
			candidate := snap_closest_point_on_triangle(
				point, a, topology.vertices[ib], topology.vertices[ic],
			)
			sq := snap_dist_sq(point, candidate)
			if sq < best_sq {
				best_sq = sq
				closest = candidate
				ok = true
			}
		}
	}
	if !ok do return {}, 0, false
	return closest, math.sqrt(best_sq), true
}

// level_brush_surface_closest_point finds the nearest point on any visible brush
// within `max_distance` (0 means unbounded).
@(private)
level_brush_surface_closest_point :: proc(
	surface: ^LEVEL_SURFACE,
	point: [3]f32,
	max_distance := f32(0),
	include_hidden := false,
	allocator := context.allocator,
) -> (closest: [3]f32, distance: f32, index: int, ok: bool) {
	if surface == nil do return {}, 0, -1, false
	limit := max_distance > 0 ? max_distance : f32(1e30)
	best_sq := limit * limit
	index = -1
	for &brush, brush_index in surface.brushes {
		if (brush.hidden || !level_layer_object_visible(brush.id)) && !include_hidden {
			continue
		}
		candidate, _, candidate_ok := level_brush_closest_point_on_surface(
			&brush, point, allocator,
		)
		if !candidate_ok do continue
		sq := snap_dist_sq(point, candidate)
		if sq > best_sq do continue
		best_sq = sq
		closest = candidate
		index = brush_index
		ok = true
	}
	if !ok do return {}, 0, -1, false
	return closest, math.sqrt(best_sq), index, true
}

// level_spline_snap_point_to_mesh moves one control point onto the nearest
// visible brush surface within `max_distance`, converting back into spline space.
@(private)
level_spline_snap_point_to_mesh :: proc(
	spline: ^LEVEL_SPLINE,
	point_index: int,
	surface: ^LEVEL_SURFACE,
	max_distance: f32,
	allocator := context.allocator,
) -> bool {
	if spline == nil || point_index < 0 || point_index >= len(spline.points) do return false
	world := level_spline_point_world(spline, spline.points[point_index])
	closest, _, _, ok := level_brush_surface_closest_point(
		surface, world, max_distance, false, allocator,
	)
	if !ok do return false
	local := level_spline_position_to_space(spline, closest)
	if snap_dist_sq(local, spline.points[point_index].position) <= 1e-10 do return false
	spline.points[point_index].position = local
	level_touch_authoring()
	return true
}
