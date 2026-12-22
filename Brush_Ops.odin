// Brush authoring operations that produce transformed copies: mirror across a
// world axis plane and linear array along a world axis. The kernel preserves
// primitive parameters and convex face metadata; callers assign fresh brush IDs
// and commit the copies through one grouped add undo command.
package BF_Editor_Level

import mth "../../Core/BF_Math"

// LEVEL_BRUSH_ARRAY_MAX_COPIES bounds one Array operation per selected brush.
LEVEL_BRUSH_ARRAY_MAX_COPIES :: 32

// level_brush_reflect_vector reflects `v` across the plane through the origin
// with unit normal `n`.
@(private)
level_brush_reflect_vector :: proc(n, v: [3]f32) -> [3]f32 {
	d := brush_dot3(n, v) * 2.0
	return {v[0] - n[0] * d, v[1] - n[1] * d, v[2] - n[2] * d}
}

// level_brush_mirror_axis returns a mirrored copy of `brush` across the world
// plane `axis = offset`. The copy keeps the source ID; callers assign a fresh
// stable ID before inserting it. The caller owns the returned brush.
@(private)
level_brush_mirror_axis :: proc(
	brush: ^LEVEL_BRUSH,
	axis: int,
	offset: f32,
	allocator := context.allocator,
) -> (out: LEVEL_BRUSH, ok: bool) {
	if brush == nil || axis < 0 || axis > 2 do return {}, false
	out = level_brush_clone(brush, allocator)

	n := [3]f32{}
	n[axis] = 1
	// Reflect the local origin across the plane n . p = offset.
	out.position[axis] = 2.0 * offset - brush.position[axis]

	// Reflection has determinant -1. Compose it with a local reflection across
	// z, which leaves Box/Cylinder/Stairs local shapes unchanged and is matched
	// by mirroring Convex plane sets below, so the result stays a proper
	// rotation.
	q := level_brush_quat_normalize(brush.rotation)
	ex := level_brush_reflect_vector(n, brush_quat_rotate(q, {1, 0, 0}))
	ey := level_brush_reflect_vector(n, brush_quat_rotate(q, {0, 1, 0}))
	ez := level_brush_reflect_vector(n, brush_quat_rotate(q, {0, 0, 1}))
	ez = {-ez[0], -ez[1], -ez[2]}
	out.rotation = level_brush_quat_normalize(mth.quat_from_basis(
		ex[0], ey[0], ez[0],
		ex[1], ey[1], ez[1],
		ex[2], ey[2], ez[2],
	))

	if brush.kind == .Convex {
		for &plane in out.planes {
			plane.normal[2] = -plane.normal[2]
		}
	}
	// Mirror the authored face records through the same local z reflection and
	// reverse each loop winding so the Newell normal follows the plane. For
	// primitives the analytic local solid is symmetric across z, so resyncing
	// reassigns metadata to the reflected world face; Stairs has no face records.
	for &vertex in out.face_vertices {
		vertex[2] = -vertex[2]
	}
	for &face in out.faces {
		first := int(face.first)
		count := int(face.count)
		if first >= 0 && count >= 2 && first + count <= len(out.face_vertices) {
			for i in 0 ..< count / 2 {
				a := first + i
				b := first + count - 1 - i
				out.face_vertices[a], out.face_vertices[b] =
					out.face_vertices[b], out.face_vertices[a]
			}
		}
		face.uv_u[2] = -face.uv_u[2]
		face.uv_v[2] = -face.uv_v[2]
	}
	if brush.kind != .Stairs && !level_brush_kind_is_mesh_primitive(brush.kind) {
		if !level_brush_sync_faces(&out, allocator) {
			level_brush_free(&out, allocator)
			return {}, false
		}
	}
	return out, true
}

// level_brush_array_copy returns a copy of `brush` offset along `axis` by
// `spacing * step`. The copy keeps the source ID; callers assign a fresh stable
// ID before inserting it. The caller owns the returned brush.
@(private)
level_brush_array_copy :: proc(
	brush: ^LEVEL_BRUSH,
	axis: int,
	spacing: f32,
	step: int,
	allocator := context.allocator,
) -> (out: LEVEL_BRUSH, ok: bool) {
	if brush == nil || axis < 0 || axis > 2 || step < 1 do return {}, false
	out = level_brush_clone(brush, allocator)
	out.position[axis] += spacing * f32(step)
	return out, true
}
