// Brush topology: turning half-spaces into vertices, edges and faces. These are
// pure geometry so they run without the editor or a GPU.
package BF_Editor_Level

import "core:math"
import "core:strings"
import "core:sync"
import "core:testing"

import mth "../../Core/BF_Math"

@(private)
brush_test_make :: proc(
	kind: LEVEL_BRUSH_KIND,
	position: [3]f32,
	size: [3]f32,
	param: u32,
) -> LEVEL_BRUSH {
	return LEVEL_BRUSH {
		kind = kind,
		position = position,
		rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
		size = size,
		param = param,
	}
}

@(private)
brush_test_bounds :: proc(vertices: [][3]f32) -> (lo, hi: [3]f32) {
	lo = {1e30, 1e30, 1e30}
	hi = {-1e30, -1e30, -1e30}
	for v in vertices {
		for axis in 0 ..< 3 {
			lo[axis] = min(lo[axis], v[axis])
			hi[axis] = max(hi[axis], v[axis])
		}
	}
	return
}

@(test)
test_brush_box_topology :: proc(t: ^testing.T) {
	brush := brush_test_make(.Box, {0, 0, 0}, {2, 4, 6}, 0)
	topology, err := level_brush_topology(&brush, context.allocator)
	defer level_brush_topology_free(&topology)

	testing.expect_value(t, err, BRUSH_TOPOLOGY_ERROR.None)
	testing.expect_value(t, len(topology.vertices), 8)
	testing.expect_value(t, len(topology.edges), 12)
	testing.expect_value(t, len(topology.faces), 6)
	for face in topology.faces do testing.expect_value(t, face.count, 4)

	lo, hi := brush_test_bounds(topology.vertices[:])
	testing.expect(t, abs(lo.x + 1) < 1e-3 && abs(lo.y + 2) < 1e-3 && abs(lo.z + 3) < 1e-3)
	testing.expect(t, abs(hi.x - 1) < 1e-3 && abs(hi.y - 2) < 1e-3 && abs(hi.z - 3) < 1e-3)
}

@(test)
test_brush_box_topology_rotated :: proc(t: ^testing.T) {
	half := f32(math.PI * 0.25)
	brush := LEVEL_BRUSH {
		kind = .Box,
		position = {10, 0, 0},
		// 90 degrees about Y.
		rotation = quaternion(w = math.cos(half), x = 0, y = math.sin(half), z = 0),
		size = {2, 4, 6},
	}
	topology, err := level_brush_topology(&brush, context.allocator)
	defer level_brush_topology_free(&topology)

	testing.expect_value(t, err, BRUSH_TOPOLOGY_ERROR.None)
	testing.expect_value(t, len(topology.vertices), 8)

	// A 2x4x6 box turned 90 degrees about Y swaps its X and Z extents.
	lo, hi := brush_test_bounds(topology.vertices[:])
	testing.expect(t, abs(lo.x - 7) < 1e-3 && abs(hi.x - 13) < 1e-3)
	testing.expect(t, abs(lo.y + 2) < 1e-3 && abs(hi.y - 2) < 1e-3)
	testing.expect(t, abs(lo.z + 1) < 1e-3 && abs(hi.z - 1) < 1e-3)
}

@(test)
test_brush_convex_topology :: proc(t: ^testing.T) {
	planes := [6]LEVEL_PLANE {
		{normal = {1, 0, 0}, distance = 1},
		{normal = {-1, 0, 0}, distance = 1},
		{normal = {0, 1, 0}, distance = 1},
		{normal = {0, -1, 0}, distance = 1},
		{normal = {0, 0, 1}, distance = 1},
		{normal = {0, 0, -1}, distance = 1},
	}
	brush := LEVEL_BRUSH {
		kind = .Convex,
		position = {1, 0, 0},
		rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
		planes = planes[:],
	}
	topology, err := level_brush_topology(&brush, context.allocator)
	defer level_brush_topology_free(&topology)

	testing.expect_value(t, err, BRUSH_TOPOLOGY_ERROR.None)
	testing.expect_value(t, len(topology.vertices), 8)
	testing.expect_value(t, len(topology.edges), 12)
	testing.expect_value(t, len(topology.faces), 6)

	lo, hi := brush_test_bounds(topology.vertices[:])
	testing.expect(t, abs(lo.x - 0) < 1e-3 && abs(hi.x - 2) < 1e-3)
	testing.expect(t, abs(lo.y + 1) < 1e-3 && abs(hi.y - 1) < 1e-3)
	testing.expect(t, abs(lo.z + 1) < 1e-3 && abs(hi.z - 1) < 1e-3)
}

@(test)
test_brush_cylinder_topology :: proc(t: ^testing.T) {
	// Four sides is a square prism rotated 45 degrees: 8 corners, 6 faces.
	brush := brush_test_make(.Cylinder, {0, 0, 0}, {2, 2, 2}, 4)
	topology, err := level_brush_topology(&brush, context.allocator)
	defer level_brush_topology_free(&topology)

	testing.expect_value(t, err, BRUSH_TOPOLOGY_ERROR.None)
	testing.expect_value(t, len(topology.vertices), 8)
	testing.expect_value(t, len(topology.edges), 12)
	testing.expect_value(t, len(topology.faces), 6)
}

@(test)
test_brush_topology_rejects_invalid :: proc(t: ^testing.T) {
	short := [3]LEVEL_PLANE {
		{normal = {1, 0, 0}, distance = 1},
		{normal = {0, 1, 0}, distance = 1},
		{normal = {0, 0, 1}, distance = 1},
	}
	_, too_few := level_brush_topology_build(short[:], context.allocator)
	testing.expect_value(t, too_few, BRUSH_TOPOLOGY_ERROR.Too_Few_Planes)

	degenerate := [4]LEVEL_PLANE {
		{normal = {1, 0, 0}, distance = 1},
		{normal = {0, 1, 0}, distance = 1},
		{normal = {0, 0, 1}, distance = 1},
		{normal = {0, 0, 0}, distance = 1},
	}
	_, degenerate_error := level_brush_topology_build(degenerate[:], context.allocator)
	testing.expect_value(t, degenerate_error, BRUSH_TOPOLOGY_ERROR.Degenerate_Plane)

	parallel := [4]LEVEL_PLANE {
		{normal = {0, 1, 0}, distance = 1},
		{normal = {0, 1, 0}, distance = 2},
		{normal = {0, 1, 0}, distance = 3},
		{normal = {0, 1, 0}, distance = 4},
	}
	_, no_vertices := level_brush_topology_build(parallel[:], context.allocator)
	testing.expect_value(t, no_vertices, BRUSH_TOPOLOGY_ERROR.No_Vertices)

	stairs := brush_test_make(.Stairs, {0, 0, 0}, {2, 2, 2}, 3)
	_, unsupported := level_brush_topology(&stairs, context.allocator)
	testing.expect_value(t, unsupported, BRUSH_TOPOLOGY_ERROR.Unsupported_Kind)
}

// brush_test_volume sums the signed tetrahedra of the outward-wound face
// triangles, which is the volume of a closed convex solid.
@(private)
brush_test_volume :: proc(topology: ^BRUSH_TOPOLOGY) -> f32 {
	volume := f32(0)
	for face in topology.faces {
		a := topology.vertices[topology.indices[face.first]]
		for i in 1 ..< face.count - 1 {
			b := topology.vertices[topology.indices[face.first + i]]
			c := topology.vertices[topology.indices[face.first + i + 1]]
			volume += brush_dot3(a, mth.vec3_cross(b, c)) / 6.0
		}
	}
	return abs(volume)
}

@(private)
brush_test_check_solid :: proc(
	t: ^testing.T,
	brush: ^LEVEL_BRUSH,
	lo_want, hi_want: [3]f32,
	volume_want: f32,
	label: string,
) {
	topology, err := level_brush_topology(brush, context.allocator)
	defer level_brush_topology_free(&topology)
	testing.expectf(t, err == .None, "%s: topology error %v", label, err)
	lo, hi := brush_test_bounds(topology.vertices[:])
	for axis in 0 ..< 3 {
		testing.expectf(
			t, abs(lo[axis] - lo_want[axis]) < 1e-3,
			"%s: lo[%d] %v != %v", label, axis, lo[axis], lo_want[axis],
		)
		testing.expectf(
			t, abs(hi[axis] - hi_want[axis]) < 1e-3,
			"%s: hi[%d] %v != %v", label, axis, hi[axis], hi_want[axis],
		)
	}
	volume := brush_test_volume(&topology)
	testing.expectf(t, abs(volume - volume_want) < 1e-2, "%s: volume %v != %v", label, volume, volume_want)
}

@(test)
test_brush_clip_splits_box :: proc(t: ^testing.T) {
	old_id := LEVEL_NEXT_OBJECT_ID
	defer LEVEL_NEXT_OBJECT_ID = old_id

	brush := brush_test_make(.Box, {0, 0, 0}, {2, 2, 2}, 0)
	split, ok := level_brush_clip(&brush, {normal = {1, 0, 0}, distance = 0}, context.allocator)
	testing.expect(t, ok, "clip succeeds")
	testing.expect(t, split.front_valid, "front half has volume")
	testing.expect(t, split.back_valid, "back half has volume")

	if split.front_valid {
		defer level_brush_free(&split.front, context.allocator)
		brush_test_check_solid(t, &split.front, {0, -1, -1}, {1, 1, 1}, 4, "front")
	}
	if split.back_valid {
		defer level_brush_free(&split.back, context.allocator)
		brush_test_check_solid(t, &split.back, {-1, -1, -1}, {0, 1, 1}, 4, "back")
	}
}

@(test)
test_brush_clip_tangent_keeps_one_side :: proc(t: ^testing.T) {
	old_id := LEVEL_NEXT_OBJECT_ID
	defer LEVEL_NEXT_OBJECT_ID = old_id

	brush := brush_test_make(.Box, {0, 0, 0}, {2, 2, 2}, 0)
	split, ok := level_brush_clip(&brush, {normal = {1, 0, 0}, distance = 1}, context.allocator)
	testing.expect(t, ok, "clip succeeds")
	testing.expect(t, !split.front_valid, "the touching front side is empty")
	testing.expect(t, split.back_valid, "the back side keeps the box")
	if split.back_valid {
		defer level_brush_free(&split.back, context.allocator)
		brush_test_check_solid(t, &split.back, {-1, -1, -1}, {1, 1, 1}, 8, "back")
	}
}

@(test)
test_brush_clip_rejects_degenerate_plane :: proc(t: ^testing.T) {
	brush := brush_test_make(.Box, {0, 0, 0}, {2, 2, 2}, 0)
	_, ok := level_brush_clip(&brush, {normal = {0, 0, 0}, distance = 1}, context.allocator)
	testing.expect(t, !ok, "a zero-normal split is rejected")
}

@(test)
test_brush_subtract_produces_six_slabs :: proc(t: ^testing.T) {
	old_id := LEVEL_NEXT_OBJECT_ID
	defer LEVEL_NEXT_OBJECT_ID = old_id

	target := brush_test_make(.Box, {0, 0, 0}, {4, 4, 4}, 0)
	cutter := brush_test_make(.Box, {0, 0, 0}, {2, 2, 2}, 0)
	fragments, ok := level_brush_subtract(&target, &cutter, context.allocator)
	testing.expect(t, ok, "subtract succeeds")
	defer {
		for &fragment in fragments do level_brush_free(&fragment, context.allocator)
		delete(fragments, context.allocator)
	}

	testing.expect_value(t, len(fragments), 6)
	total := f32(0)
	for &fragment in fragments {
		topology, err := level_brush_topology(&fragment, context.allocator)
		testing.expect_value(t, err, BRUSH_TOPOLOGY_ERROR.None)
		total += brush_test_volume(&topology)
		level_brush_topology_free(&topology)
	}
	testing.expectf(t, abs(total - 56) < 1e-2, "remaining volume %v != 56", total)
}

@(test)
test_brush_subtract_far_cutter_keeps_target :: proc(t: ^testing.T) {
	old_id := LEVEL_NEXT_OBJECT_ID
	defer LEVEL_NEXT_OBJECT_ID = old_id

	target := brush_test_make(.Box, {0, 0, 0}, {4, 4, 4}, 0)
	cutter := brush_test_make(.Box, {10, 0, 0}, {2, 2, 2}, 0)
	fragments, ok := level_brush_subtract(&target, &cutter, context.allocator)
	testing.expect(t, ok, "subtract succeeds")
	defer {
		for &fragment in fragments do level_brush_free(&fragment, context.allocator)
		delete(fragments, context.allocator)
	}

	testing.expect_value(t, len(fragments), 1)
	brush_test_check_solid(t, &fragments[0], {-2, -2, -2}, {2, 2, 2}, 64, "target")
}

@(test)
test_brush_subtract_engulfing_cutter_removes_target :: proc(t: ^testing.T) {
	old_id := LEVEL_NEXT_OBJECT_ID
	defer LEVEL_NEXT_OBJECT_ID = old_id

	target := brush_test_make(.Box, {0, 0, 0}, {4, 4, 4}, 0)
	cutter := brush_test_make(.Box, {0, 0, 0}, {8, 8, 8}, 0)
	fragments, ok := level_brush_subtract(&target, &cutter, context.allocator)
	testing.expect(t, ok, "subtract succeeds")
	defer {
		for &fragment in fragments do level_brush_free(&fragment, context.allocator)
		delete(fragments, context.allocator)
	}

	testing.expect_value(t, len(fragments), 0)
}

@(private)
brush_test_find_world_face :: proc(brush: ^LEVEL_BRUSH, normal: [3]f32, distance: f32) -> int {
	for face, index in brush.faces {
		plane, ok := level_brush_face_world_plane(brush, face)
		if !ok do continue
		if brush_dot3(plane.normal, normal) > 0.99 && abs(plane.distance - distance) < 1e-2 {
			return index
		}
	}
	return -1
}

@(test)
test_brush_face_records_sync_stable_metadata :: proc(t: ^testing.T) {
	old_id := LEVEL_NEXT_OBJECT_ID
	defer LEVEL_NEXT_OBJECT_ID = old_id

	brush := brush_test_make(.Box, {0, 0, 0}, {2, 4, 6}, 0)
	defer level_brush_free(&brush, context.allocator)
	testing.expect(t, level_brush_sync_faces(&brush, context.allocator))
	testing.expect_value(t, len(brush.faces), 6)
	testing.expect_value(t, len(brush.face_vertices), 24)

	face_index := brush_test_find_world_face(&brush, {1, 0, 0}, 1)
	testing.expect(t, face_index >= 0, "+X face exists")
	if face_index < 0 do return
	face_id := brush.faces[face_index].id
	brush.faces[face_index].material = strings.clone("brick", context.allocator)
	brush.faces[face_index].uv_scale = {2, 3}
	brush.faces[face_index].uv_offset = {0.5, 0.25}
	brush.faces[face_index].uv_rotation = 0.5
	brush.faces[face_index].flags = 4

	brush.position = {4, 0, 0}
	testing.expect(t, level_brush_sync_faces(&brush, context.allocator))
	face_index = brush_test_find_world_face(&brush, {1, 0, 0}, 5)
	testing.expect(t, face_index >= 0, "moved +X face still exists")
	if face_index >= 0 {
		face := brush.faces[face_index]
		testing.expect_value(t, face.id, face_id)
		testing.expect_value(t, face.material, "brick")
		testing.expect_value(t, face.uv_scale, [2]f32{2, 3})
		testing.expect_value(t, face.uv_offset, [2]f32{0.5, 0.25})
		testing.expect(t, abs(face.uv_rotation - 0.5) < 1e-5)
		testing.expect_value(t, face.flags, u32(4))
	}

	brush.size = {4, 4, 6}
	testing.expect(t, level_brush_sync_faces(&brush, context.allocator))
	face_index = brush_test_find_world_face(&brush, {1, 0, 0}, 6)
	testing.expect(t, face_index >= 0, "resized +X face still exists")
	if face_index >= 0 {
		testing.expect_value(t, brush.faces[face_index].id, face_id)
		testing.expect_value(t, brush.faces[face_index].material, "brick")
	}
}

@(test)
test_brush_clip_preserves_face_metadata :: proc(t: ^testing.T) {
	old_id := LEVEL_NEXT_OBJECT_ID
	defer LEVEL_NEXT_OBJECT_ID = old_id

	brush := brush_test_make(.Box, {0, 0, 0}, {2, 2, 2}, 0)
	defer level_brush_free(&brush, context.allocator)
	testing.expect(t, level_brush_sync_faces(&brush, context.allocator))
	face_index := brush_test_find_world_face(&brush, {1, 0, 0}, 1)
	testing.expect(t, face_index >= 0)
	if face_index < 0 do return
	brush.faces[face_index].material = strings.clone("brick", context.allocator)
	brush.faces[face_index].uv_scale = {4, 5}

	split, ok := level_brush_clip(&brush, {normal = {1, 0, 0}, distance = 0}, context.allocator)
	testing.expect(t, ok, "clip succeeds")
	defer {
		if split.front_valid do level_brush_free(&split.front, context.allocator)
		if split.back_valid do level_brush_free(&split.back, context.allocator)
	}
	testing.expect(t, split.front_valid)
	if !split.front_valid do return
	face_index = brush_test_find_world_face(&split.front, {1, 0, 0}, 1)
	testing.expect(t, face_index >= 0, "source +X face survives in the front half")
	if face_index >= 0 {
		testing.expect_value(t, split.front.faces[face_index].material, "brick")
		testing.expect_value(t, split.front.faces[face_index].uv_scale, [2]f32{4, 5})
	}
}

@(test)
test_brush_intersect_boxes :: proc(t: ^testing.T) {
	old_id := LEVEL_NEXT_OBJECT_ID
	defer LEVEL_NEXT_OBJECT_ID = old_id

	a := brush_test_make(.Box, {0, 0, 0}, {4, 4, 4}, 0)
	b := brush_test_make(.Box, {2, 0, 0}, {4, 4, 4}, 0)
	result, diagnostic, ok := level_brush_intersect(&a, &b, context.allocator)
	testing.expect(t, ok, "overlapping boxes intersect")
	testing.expect_value(t, diagnostic, BRUSH_CSG_DIAGNOSTIC.None)
	if ok {
		defer level_brush_free(&result, context.allocator)
		brush_test_check_solid(t, &result, {0, -2, -2}, {2, 2, 2}, 32, "intersection")
	}

	far := brush_test_make(.Box, {10, 0, 0}, {4, 4, 4}, 0)
	_, disjoint, disjoint_ok := level_brush_intersect(&a, &far, context.allocator)
	testing.expect(t, !disjoint_ok, "disjoint boxes have no intersection")
	testing.expect_value(t, disjoint, BRUSH_CSG_DIAGNOSTIC.No_Overlap)

	stairs := brush_test_make(.Stairs, {0, 0, 0}, {2, 2, 2}, 3)
	_, unsupported, unsupported_ok := level_brush_intersect(&a, &stairs, context.allocator)
	testing.expect(t, !unsupported_ok, "stairs are unsupported")
	testing.expect_value(t, unsupported, BRUSH_CSG_DIAGNOSTIC.Unsupported_Kind)
}

@(test)
test_brush_union_boxes :: proc(t: ^testing.T) {
	old_id := LEVEL_NEXT_OBJECT_ID
	defer LEVEL_NEXT_OBJECT_ID = old_id

	a := brush_test_make(.Box, {0, 0, 0}, {4, 4, 4}, 0)
	b := brush_test_make(.Box, {2, 0, 0}, {4, 4, 4}, 0)
	pieces, diagnostic, ok := level_brush_union(&a, &b, context.allocator)
	testing.expect(t, ok, "overlapping boxes union")
	testing.expect_value(t, diagnostic, BRUSH_CSG_DIAGNOSTIC.None)
	defer {
		for &piece in pieces do level_brush_free(&piece, context.allocator)
		if pieces != nil do delete(pieces, context.allocator)
	}
	testing.expect(t, len(pieces) >= 1)
	total := f32(0)
	for &piece in pieces {
		topology, err := level_brush_topology(&piece, context.allocator)
		testing.expect_value(t, err, BRUSH_TOPOLOGY_ERROR.None)
		total += brush_test_volume(&topology)
		level_brush_topology_free(&topology)
	}
	testing.expectf(t, abs(total - 96) < 1e-2, "union volume %v != 96", total)

	far := brush_test_make(.Box, {10, 0, 0}, {4, 4, 4}, 0)
	disjoint, disjoint_diag, disjoint_ok := level_brush_union(&a, &far, context.allocator)
	testing.expect(t, disjoint_ok, "disjoint boxes union")
	testing.expect_value(t, disjoint_diag, BRUSH_CSG_DIAGNOSTIC.None)
	defer {
		for &piece in disjoint do level_brush_free(&piece, context.allocator)
		if disjoint != nil do delete(disjoint, context.allocator)
	}
	testing.expect_value(t, len(disjoint), 2)
	total = 0
	for &piece in disjoint {
		topology, err := level_brush_topology(&piece, context.allocator)
		testing.expect_value(t, err, BRUSH_TOPOLOGY_ERROR.None)
		total += brush_test_volume(&topology)
		level_brush_topology_free(&topology)
	}
	testing.expectf(t, abs(total - 128) < 1e-2, "disjoint union volume %v != 128", total)

	stairs := brush_test_make(.Stairs, {0, 0, 0}, {2, 2, 2}, 3)
	_, unsupported, unsupported_ok := level_brush_union(&a, &stairs, context.allocator)
	testing.expect(t, !unsupported_ok, "stairs are unsupported")
	testing.expect_value(t, unsupported, BRUSH_CSG_DIAGNOSTIC.Unsupported_Kind)
}

@(test)
test_brush_hollow_box_shell_and_metadata :: proc(t: ^testing.T) {
	old_id := LEVEL_NEXT_OBJECT_ID
	defer LEVEL_NEXT_OBJECT_ID = old_id

	brush := brush_test_make(.Box, {0, 0, 0}, {4, 4, 4}, 0)
	defer level_brush_free(&brush, context.allocator)
	testing.expect(t, level_brush_sync_faces(&brush, context.allocator))
	face_index := brush_test_find_world_face(&brush, {1, 0, 0}, 2)
	testing.expect(t, face_index >= 0, "outer +X face exists")
	if face_index >= 0 {
		brush.faces[face_index].material = strings.clone("brick", context.allocator)
		brush.faces[face_index].uv_scale = {3, 4}
	}

	pieces, ok := level_brush_hollow(&brush, 0.5, context.allocator)
	testing.expect(t, ok, "box hollows into walls")
	defer {
		for &piece in pieces do level_brush_free(&piece, context.allocator)
		if pieces != nil do delete(pieces, context.allocator)
	}
	testing.expect_value(t, len(pieces), 6)
	total := f32(0)
	found_outer := false
	for &piece in pieces {
		testing.expect_value(t, piece.kind, LEVEL_BRUSH_KIND.Convex)
		topology, err := level_brush_topology(&piece, context.allocator)
		testing.expect_value(t, err, BRUSH_TOPOLOGY_ERROR.None)
		total += brush_test_volume(&topology)
		level_brush_topology_free(&topology)
		outer := brush_test_find_world_face(&piece, {1, 0, 0}, 2)
		if outer >= 0 && piece.faces[outer].material == "brick" {
			found_outer = true
			testing.expect_value(t, piece.faces[outer].uv_scale, [2]f32{3, 4})
		}
	}
	testing.expectf(t, abs(total - 37) < 1e-2, "shell volume %v != 37", total)
	testing.expect(t, found_outer, "outer face metadata survives hollow")
}

@(test)
test_brush_hollow_rejects_invalid_input :: proc(t: ^testing.T) {
	old_id := LEVEL_NEXT_OBJECT_ID
	defer LEVEL_NEXT_OBJECT_ID = old_id

	box := brush_test_make(.Box, {0, 0, 0}, {2, 2, 2}, 0)
	defer level_brush_free(&box, context.allocator)
	_, too_thick := level_brush_hollow(&box, 1.5, context.allocator)
	testing.expect(t, !too_thick, "thickness that removes the core is rejected")
	_, zero := level_brush_hollow(&box, 0, context.allocator)
	testing.expect(t, !zero, "zero thickness is rejected")

	stairs := brush_test_make(.Stairs, {0, 0, 0}, {2, 2, 2}, 3)
	defer level_brush_free(&stairs, context.allocator)
	_, unsupported := level_brush_hollow(&stairs, 0.2, context.allocator)
	testing.expect(t, !unsupported, "stairs are unsupported")
}

@(test)
test_brush_wire_cache_builds_edges :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_alloc := EXT.allocator
	EXT.allocator = context.allocator
	LEVEL_DOC_VALUE = {}
	LEVEL_DOC_VALUE.open = true
	defer {
		level_free_brush_wire()
		level_doc_reset_layers()
		LEVEL_DOC_VALUE = {}
		LEVEL_AUTHORING_REVISION = 0
		LEVEL_NEXT_OBJECT_ID = 0
		EXT.allocator = old_alloc
	}

	_ = level_brush_add_primitive(
		&LEVEL_DOC_VALUE.surface, .Box, {0, 0, 0},
		quaternion(w = 1, x = 0, y = 0, z = 0), {2, 2, 2}, 0, context.allocator,
	)
	level_rebuild_brush_wire()

	testing.expect_value(t, len(LEVEL.brush_wire_vertices), 8)
	testing.expect_value(t, len(LEVEL.brush_wire_edges), 12)
	testing.expect_value(t, LEVEL.brush_wire_revision, LEVEL_AUTHORING_REVISION)
}
