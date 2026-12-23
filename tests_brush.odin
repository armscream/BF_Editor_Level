// Brush topology: turning half-spaces into vertices, edges and faces. These are
// pure geometry so they run without the editor or a GPU.
package BF_Editor_Level

import "core:math"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:testing"

import CoreEditor "../../Core/Editor"
import mth "../../Core/BF_Math"
import formats "../../Shared/Asset_Formats"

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

@(private)
brush_test_temp_path :: proc(t: ^testing.T, name: string) -> string {
	dir, dir_err := os.temp_directory(context.allocator)
	if dir_err != nil do testing.fail_now(t, "no temp directory")
	path, join_err := filepath.join({dir, name}, context.allocator)
	if join_err != nil do testing.fail_now(t, "could not build temp path")
	delete(dir, context.allocator)
	_ = os.remove(path)
	return path
}

@(test)
test_brush_face_extrude_inset :: proc(t: ^testing.T) {
	old_id := LEVEL_NEXT_OBJECT_ID
	defer LEVEL_NEXT_OBJECT_ID = old_id

	brush := brush_test_make(.Box, {0, 0, 0}, {2, 2, 2}, 0)
	defer level_brush_free(&brush, context.allocator)
	testing.expect(t, level_brush_sync_faces(&brush, context.allocator))
	face_index := brush_test_find_world_face(&brush, {1, 0, 0}, 1)
	testing.expect(t, face_index >= 0, "+X face exists")
	if face_index < 0 do return
	face_id := brush.faces[face_index].id
	brush.faces[face_index].material = strings.clone("brick", context.allocator)

	err, ok := level_brush_face_push(&brush, face_id, 1, context.allocator)
	testing.expect(t, ok, "extrude succeeds")
	testing.expect_value(t, err, LEVEL_BRUSH_EDIT_ERROR.None)
	testing.expect_value(t, brush.kind, LEVEL_BRUSH_KIND.Convex)
	brush_test_check_solid(t, &brush, {-1, -1, -1}, {2, 1, 1}, 12, "extruded")
	face_index = brush_test_find_world_face(&brush, {1, 0, 0}, 2)
	testing.expect(t, face_index >= 0, "moved +X face exists")
	if face_index >= 0 {
		testing.expect_value(t, brush.faces[face_index].id, face_id)
		testing.expect_value(t, brush.faces[face_index].material, "brick")
	}

	err, ok = level_brush_face_push(&brush, face_id, -2, context.allocator)
	testing.expect(t, ok, "inset succeeds")
	testing.expect_value(t, err, LEVEL_BRUSH_EDIT_ERROR.None)
	brush_test_check_solid(t, &brush, {-1, -1, -1}, {0, 1, 1}, 4, "inset")

	_, rejected := level_brush_face_push(&brush, face_id, -5, context.allocator)
	testing.expect(t, !rejected, "inset past the opposite face is rejected")
	brush_test_check_solid(t, &brush, {-1, -1, -1}, {0, 1, 1}, 4, "unchanged after reject")
}

@(test)
test_brush_vertex_move_and_planarity_guard :: proc(t: ^testing.T) {
	old_id := LEVEL_NEXT_OBJECT_ID
	defer LEVEL_NEXT_OBJECT_ID = old_id

	planes := level_brush_convex_planes({2, 2, 2}, context.allocator)
	pyramid := LEVEL_BRUSH {
		kind = .Convex,
		rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
		planes = planes,
	}
	defer level_brush_free(&pyramid, context.allocator)
	positions, positions_ok := level_brush_vertex_positions(&pyramid, context.allocator)
	testing.expect(t, positions_ok, "pyramid local vertices exist")
	defer delete(positions, context.allocator)
	apex := -1
	for position, i in positions {
		if apex < 0 || position.y > positions[apex].y do apex = i
	}
	testing.expect(t, apex >= 0)
	topology, topo_error := level_brush_topology(&pyramid, context.allocator)
	testing.expect_value(t, topo_error, BRUSH_TOPOLOGY_ERROR.None)
	old_volume := brush_test_volume(&topology)
	level_brush_topology_free(&topology)

	err, ok := level_brush_vertex_move(&pyramid, apex, {0, 1.5, 0}, context.allocator)
	testing.expect(t, ok, "apex move keeps triangular faces planar")
	testing.expect_value(t, err, LEVEL_BRUSH_EDIT_ERROR.None)
	topology, topo_error = level_brush_topology(&pyramid, context.allocator)
	testing.expect_value(t, topo_error, BRUSH_TOPOLOGY_ERROR.None)
	new_volume := brush_test_volume(&topology)
	level_brush_topology_free(&topology)
	testing.expect(t, new_volume > old_volume, "moved apex changes volume")

	box := brush_test_make(.Box, {0, 0, 0}, {2, 2, 2}, 0)
	defer level_brush_free(&box, context.allocator)
	box_topology, box_topo_error := level_brush_topology(&box, context.allocator)
	testing.expect_value(t, box_topo_error, BRUSH_TOPOLOGY_ERROR.None)
	box_old_volume := brush_test_volume(&box_topology)
	level_brush_topology_free(&box_topology)
	err, ok = level_brush_vertex_move(&box, 0, {0.5, 0.5, -0.5}, context.allocator)
	testing.expect(t, ok, "moving a box corner inward deforms the mesh")
	testing.expect_value(t, err, LEVEL_BRUSH_EDIT_ERROR.None)
	testing.expect_value(t, box.kind, LEVEL_BRUSH_KIND.Mesh)
	testing.expect_value(t, len(box.faces), 6)
	box_topology, box_topo_error = level_brush_local_topology(&box, context.allocator)
	testing.expect_value(t, box_topo_error, BRUSH_TOPOLOGY_ERROR.None)
	box_inward_found := false
	for vertex in box_topology.vertices {
		if mth.vec3_len(vertex - {0.5, 0.5, -0.5}) < 1e-3 do box_inward_found = true
	}
	box_volume := brush_test_volume(&box_topology)
	level_brush_topology_free(&box_topology)
	testing.expect(t, box_inward_found, "moved corner sits at the requested position")
	testing.expect(t, box_volume < box_old_volume, "inward corner move shrinks the mesh")

	outward := brush_test_make(.Box, {0, 0, 0}, {2, 2, 2}, 0)
	defer level_brush_free(&outward, context.allocator)
	out_topology, out_topo_error := level_brush_topology(&outward, context.allocator)
	testing.expect_value(t, out_topo_error, BRUSH_TOPOLOGY_ERROR.None)
	out_old_volume := brush_test_volume(&out_topology)
	level_brush_topology_free(&out_topology)
	out_positions, out_positions_ok := level_brush_vertex_positions(&outward, context.allocator)
	testing.expect(t, out_positions_ok, "box vertices exist")
	defer delete(out_positions, context.allocator)
	target := out_positions[0] * 1.5
	err, ok = level_brush_vertex_move(&outward, 0, target, context.allocator)
	testing.expect(t, ok, "outward corner move deforms the mesh")
	testing.expect_value(t, err, LEVEL_BRUSH_EDIT_ERROR.None)
	testing.expect_value(t, outward.kind, LEVEL_BRUSH_KIND.Mesh)
	testing.expect_value(t, len(outward.faces), 6)
	out_topology, out_topo_error = level_brush_local_topology(&outward, context.allocator)
	testing.expect_value(t, out_topo_error, BRUSH_TOPOLOGY_ERROR.None)
	out_new_volume := brush_test_volume(&out_topology)
	moved_found := false
	for vertex in out_topology.vertices {
		if mth.vec3_len(vertex - target) < 1e-3 do moved_found = true
	}
	level_brush_topology_free(&out_topology)
	testing.expect(t, out_new_volume > out_old_volume, "outward corner move grows volume")
	testing.expect(t, moved_found, "moved corner sits at the requested position")
}

@(test)
test_brush_edge_translate_and_hull_fallback :: proc(t: ^testing.T) {
	old_id := LEVEL_NEXT_OBJECT_ID
	defer LEVEL_NEXT_OBJECT_ID = old_id

	brush := brush_test_make(.Box, {0, 0, 0}, {2, 2, 2}, 0)
	defer level_brush_free(&brush, context.allocator)
	before_topology, before_error := level_brush_local_topology(&brush, context.allocator)
	testing.expect_value(t, before_error, BRUSH_TOPOLOGY_ERROR.None)
	old_volume := brush_test_volume(&before_topology)
	testing.expect(t, len(before_topology.edges) > 0)
	edge := before_topology.edges[0]
	old_a := before_topology.vertices[edge[0]]
	old_b := before_topology.vertices[edge[1]]
	level_brush_topology_free(&before_topology)

	delta := [3]f32{0.3, 0.3, 0.3}
	err, ok := level_brush_edge_translate(&brush, 0, delta, context.allocator)
	testing.expect(t, ok, "edge translate deforms the mesh")
	testing.expect_value(t, err, LEVEL_BRUSH_EDIT_ERROR.None)
	testing.expect_value(t, brush.kind, LEVEL_BRUSH_KIND.Mesh)
	testing.expect_value(t, len(brush.faces), 6)
	topology, topo_error := level_brush_local_topology(&brush, context.allocator)
	testing.expect_value(t, topo_error, BRUSH_TOPOLOGY_ERROR.None)
	new_volume := brush_test_volume(&topology)
	a_found := false
	b_found := false
	for vertex in topology.vertices {
		if mth.vec3_len(vertex - (old_a + delta)) < 1e-3 do a_found = true
		if mth.vec3_len(vertex - (old_b + delta)) < 1e-3 do b_found = true
	}
	level_brush_topology_free(&topology)
	testing.expect(t, abs(new_volume - old_volume) > 1e-4, "edge translate changes volume")
	testing.expect(t, a_found && b_found, "both edge endpoints moved by the delta")

	_, invalid := level_brush_edge_translate(&brush, 99, delta, context.allocator)
	testing.expect(t, !invalid, "invalid edge index is rejected")
}

@(test)
test_brush_edge_bevel_adds_face :: proc(t: ^testing.T) {
	old_id := LEVEL_NEXT_OBJECT_ID
	defer LEVEL_NEXT_OBJECT_ID = old_id

	brush := brush_test_make(.Box, {0, 0, 0}, {2, 2, 2}, 0)
	defer level_brush_free(&brush, context.allocator)
	testing.expect(t, level_brush_sync_faces(&brush, context.allocator))
	face_index := brush_test_find_world_face(&brush, {1, 0, 0}, 1)
	testing.expect(t, face_index >= 0)
	if face_index >= 0 do brush.faces[face_index].material = strings.clone("brick", context.allocator)
	old_face_ids := make([]u32, len(brush.faces), context.allocator)
	defer delete(old_face_ids, context.allocator)
	for face, i in brush.faces do old_face_ids[i] = face.id

	err, ok := level_brush_edge_bevel(&brush, 0, 0.25, context.allocator)
	testing.expect(t, ok, "edge bevel succeeds")
	testing.expect_value(t, err, LEVEL_BRUSH_EDIT_ERROR.None)
	testing.expect_value(t, brush.kind, LEVEL_BRUSH_KIND.Convex)
	testing.expect_value(t, len(brush.faces), 7)
	topology, topo_error := level_brush_topology(&brush, context.allocator)
	testing.expect_value(t, topo_error, BRUSH_TOPOLOGY_ERROR.None)
	volume := brush_test_volume(&topology)
	level_brush_topology_free(&topology)
	testing.expectf(t, abs(volume - (8 - 0.25 * 0.25 * 2)) < 1e-2, "bevel volume %v", volume)
	preserved := 0
	for face in brush.faces {
		for old_id in old_face_ids {
			if face.id == old_id do preserved += 1
		}
	}
	testing.expect(t, preserved >= 4, "original face IDs survive bevel")

	_, unsupported := level_brush_edge_bevel(&brush, 0, 0, context.allocator)
	testing.expect(t, !unsupported, "zero depth is rejected")
}

@(private)
brush_test_find_vertical_edge :: proc(topology: ^BRUSH_TOPOLOGY, x, z: f32) -> int {
	for edge, i in topology.edges {
		a := topology.vertices[edge[0]]
		b := topology.vertices[edge[1]]
		if abs(abs(b.y - a.y) - 2) > 1e-3 do continue
		if abs(a.x - x) > 1e-3 || abs(b.x - x) > 1e-3 do continue
		if abs(a.z - z) > 1e-3 || abs(b.z - z) > 1e-3 do continue
		return i
	}
	return -1
}

@(test)
test_brush_edge_split_halves_volume_and_keeps_faces :: proc(t: ^testing.T) {
	old_id := LEVEL_NEXT_OBJECT_ID
	defer LEVEL_NEXT_OBJECT_ID = old_id

	brush := brush_test_make(.Box, {0, 0, 0}, {2, 2, 2}, 0)
	defer level_brush_free(&brush, context.allocator)
	testing.expect(t, level_brush_sync_faces(&brush, context.allocator))
	face_index := brush_test_find_world_face(&brush, {1, 0, 0}, 1)
	if face_index >= 0 do brush.faces[face_index].material = strings.clone("brick", context.allocator)
	old_face_ids := make([]u32, len(brush.faces), context.allocator)
	defer delete(old_face_ids, context.allocator)
	for face, i in brush.faces do old_face_ids[i] = face.id

	local, local_error := level_brush_local_topology(&brush, context.allocator)
	defer level_brush_topology_free(&local)
	testing.expect_value(t, local_error, BRUSH_TOPOLOGY_ERROR.None)
	split_edge := -1
	for edge, i in local.edges {
		a := local.vertices[edge[0]]
		b := local.vertices[edge[1]]
		if abs(b.y - a.y) > 1e-3 && abs(a.x + 1) < 1e-3 && abs(b.x + 1) < 1e-3 {
			// Prefer an edge away from the marked +X face.
			if abs(a.z + 1) < 1e-3 && abs(b.z + 1) < 1e-3 {
				split_edge = i
				break
			}
		}
	}
	testing.expect(t, split_edge >= 0)

	split, err, ok := level_brush_edge_split(&brush, split_edge, context.allocator)
	testing.expect(t, ok, "edge split produces two convex halves")
	testing.expect_value(t, err, LEVEL_BRUSH_EDIT_ERROR.None)
	if !ok do return
	defer {
		if split.front_valid do level_brush_free(&split.front, context.allocator)
		if split.back_valid do level_brush_free(&split.back, context.allocator)
	}
	testing.expect(t, split.front_valid && split.back_valid)
	front_topology, front_error := level_brush_topology(&split.front, context.allocator)
	defer level_brush_topology_free(&front_topology)
	back_topology, back_error := level_brush_topology(&split.back, context.allocator)
	defer level_brush_topology_free(&back_topology)
	testing.expect_value(t, front_error, BRUSH_TOPOLOGY_ERROR.None)
	testing.expect_value(t, back_error, BRUSH_TOPOLOGY_ERROR.None)
	front_volume := brush_test_volume(&front_topology)
	back_volume := brush_test_volume(&back_topology)
	testing.expectf(t, abs(front_volume - 4) < 1e-2, "front volume %v", front_volume)
	testing.expectf(t, abs(back_volume - 4) < 1e-2, "back volume %v", back_volume)

	preserved := 0
	for brush_part in ([2]^LEVEL_BRUSH{&split.front, &split.back}) {
		for face in brush_part.faces {
			for old_id in old_face_ids {
				if face.id == old_id do preserved += 1
			}
		}
	}
	testing.expect(t, preserved >= 5, "surviving outer faces keep stable IDs")

	_, invalid_err, invalid_ok := level_brush_edge_split(&brush, 99, context.allocator)
	testing.expect(t, !invalid_ok)
	testing.expect_value(t, invalid_err, LEVEL_BRUSH_EDIT_ERROR.Invalid_Edge)
	_, stairs_err, stairs_ok := level_brush_edge_split(&LEVEL_BRUSH{kind = .Stairs}, 0, context.allocator)
	testing.expect(t, !stairs_ok)
	testing.expect_value(t, stairs_err, LEVEL_BRUSH_EDIT_ERROR.Unsupported_Kind)
}

@(test)
test_brush_edge_bridge_cuts_diagonal_face :: proc(t: ^testing.T) {
	old_id := LEVEL_NEXT_OBJECT_ID
	defer LEVEL_NEXT_OBJECT_ID = old_id

	brush := brush_test_make(.Box, {0, 0, 0}, {2, 2, 2}, 0)
	defer level_brush_free(&brush, context.allocator)
	testing.expect(t, level_brush_sync_faces(&brush, context.allocator))
	face_index := brush_test_find_world_face(&brush, {1, 0, 0}, 1)
	if face_index >= 0 do brush.faces[face_index].material = strings.clone("brick", context.allocator)

	local, local_error := level_brush_local_topology(&brush, context.allocator)
	defer level_brush_topology_free(&local)
	testing.expect_value(t, local_error, BRUSH_TOPOLOGY_ERROR.None)
	edge_a := brush_test_find_vertical_edge(&local, 1, 1)
	edge_b := brush_test_find_vertical_edge(&local, -1, -1)
	testing.expect(t, edge_a >= 0 && edge_b >= 0 && edge_a != edge_b)

	split, err, ok := level_brush_edge_bridge(&brush, edge_a, edge_b, context.allocator)
	testing.expect(t, ok, "opposite vertical edges form a diagonal bridge cut")
	testing.expect_value(t, err, LEVEL_BRUSH_EDIT_ERROR.None)
	if !ok do return
	defer {
		if split.front_valid do level_brush_free(&split.front, context.allocator)
		if split.back_valid do level_brush_free(&split.back, context.allocator)
	}
	testing.expect(t, split.front_valid && split.back_valid)
	front_topology, front_error := level_brush_topology(&split.front, context.allocator)
	defer level_brush_topology_free(&front_topology)
	back_topology, back_error := level_brush_topology(&split.back, context.allocator)
	defer level_brush_topology_free(&back_topology)
	testing.expect_value(t, front_error, BRUSH_TOPOLOGY_ERROR.None)
	testing.expect_value(t, back_error, BRUSH_TOPOLOGY_ERROR.None)
	front_volume := brush_test_volume(&front_topology)
	back_volume := brush_test_volume(&back_topology)
	testing.expectf(t, abs(front_volume - 4) < 1e-2, "front volume %v", front_volume)
	testing.expectf(t, abs(back_volume - 4) < 1e-2, "back volume %v", back_volume)

	material_kept := false
	for brush_part in ([2]^LEVEL_BRUSH{&split.front, &split.back}) {
		for face in brush_part.faces {
			if face.material == "brick" do material_kept = true
		}
	}
	testing.expect(t, material_kept, "face material survives a bridge cut")

	// Adjacent edges share a vertex and cannot define a bridge into the solid.
	adjacent := -1
	ea := local.edges[edge_a]
	for edge, i in local.edges {
		if i == edge_a do continue
		if edge[0] == ea[0] || edge[0] == ea[1] || edge[1] == ea[0] || edge[1] == ea[1] {
			adjacent = i
			break
		}
	}
	testing.expect(t, adjacent >= 0)
	_, adjacent_err, adjacent_ok := level_brush_edge_bridge(&brush, edge_a, adjacent, context.allocator)
	testing.expect(t, !adjacent_ok)
	testing.expect_value(t, adjacent_err, LEVEL_BRUSH_EDIT_ERROR.Invalid_Edge)
	_, same_err, same_ok := level_brush_edge_bridge(&brush, edge_a, edge_a, context.allocator)
	testing.expect(t, !same_ok)
	testing.expect_value(t, same_err, LEVEL_BRUSH_EDIT_ERROR.Invalid_Edge)
	_, invalid_err, invalid_ok := level_brush_edge_bridge(&brush, edge_a, 99, context.allocator)
	testing.expect(t, !invalid_ok)
	testing.expect_value(t, invalid_err, LEVEL_BRUSH_EDIT_ERROR.Invalid_Edge)
}

@(test)
test_brush_mesh_groups_materials_and_uvs :: proc(t: ^testing.T) {
	brush := brush_test_make(.Box, {0, 0, 0}, {2, 2, 2}, 0)
	brush.texture = strings.clone("stone", context.allocator)
	defer level_brush_free(&brush, context.allocator)
	testing.expect(t, level_brush_sync_faces(&brush, context.allocator))
	face_index := brush_test_find_world_face(&brush, {1, 0, 0}, 1)
	testing.expect(t, face_index >= 0)
	if face_index < 0 do return
	brush.faces[face_index].material = strings.clone("brick", context.allocator)
	brush.faces[face_index].uv_scale = {2, 3}

	brushes := [1]LEVEL_BRUSH{brush}
	mesh, ok := level_brush_mesh_build(brushes[:], context.allocator)
	testing.expect(t, ok, "box tessellates")
	defer level_brush_mesh_free(&mesh, context.allocator)
	testing.expect_value(t, mesh.vertex_count, 24)
	testing.expect_value(t, mesh.triangle_count, 12)
	testing.expect_value(t, len(mesh.groups), 2)
	found_brick := false
	for &group in mesh.groups {
		if group.material == "brick" {
			found_brick = true
			testing.expect_value(t, len(group.records), 4)
			testing.expect_value(t, len(group.indices), 6)
			testing.expect(t, abs(group.records[0].uv[0]) > 0.1 || abs(group.records[0].uv[1]) > 0.1)
		}
	}
	testing.expect(t, found_brick, "per-face material group exists")
}

@(test)
test_brush_bake_mesh_model_and_colliders :: proc(t: ^testing.T) {
	box := brush_test_make(.Box, {0, 0, 0}, {2, 2, 2}, 0)
	box.texture = strings.clone("stone", context.allocator)
	defer level_brush_free(&box, context.allocator)
	stairs := brush_test_make(.Stairs, {4, 0, 0}, {2, 2, 2}, 2)
	stairs.texture = strings.clone("wood", context.allocator)
	defer level_brush_free(&stairs, context.allocator)
	brushes := [2]LEVEL_BRUSH{box, stairs}

	mesh_path := brush_test_temp_path(t, "bf_brush_bake.bmesh")
	model_path := brush_test_temp_path(t, "bf_brush_bake.bmodel")
	collider_path := brush_test_temp_path(t, "bf_brush_bake.bcol")
	defer {
		_ = os.remove(mesh_path)
		_ = os.remove(model_path)
		_ = os.remove(collider_path)
		delete(mesh_path, context.allocator)
		delete(model_path, context.allocator)
		delete(collider_path, context.allocator)
	}
	result := level_brush_bake(
		brushes[:], mesh_path, model_path, collider_path,
		"bf_brush_bake", "brushes/meshes/bf_brush_bake.bmesh", context.allocator,
	)
	defer level_brush_bake_result_free(&result, context.allocator)
	testing.expect(t, result.ok, "brush bake succeeds")
	if !result.ok do return
	testing.expect(t, result.vertex_count > 0)
	testing.expect(t, result.triangle_count > 0)
	testing.expect_value(t, result.hull_count, 3)

	mesh_data, mesh_err := os.read_entire_file(mesh_path, context.allocator)
	testing.expect(t, mesh_err == nil, "bmesh file exists")
	if mesh_err == nil {
		defer delete(mesh_data, context.allocator)
		view, parsed := formats.bmesh_view_parse(mesh_data, context.allocator)
		testing.expect(t, parsed, "bmesh parses")
		if parsed {
			defer formats.bmesh_view_destroy(&view)
			testing.expect_value(t, len(view.submeshes), 2)
			testing.expect_value(t, view.info.vertex_count, u32(result.vertex_count))
			testing.expect_value(t, view.info.triangle_count, u32(result.triangle_count))
		}
	}

	model_data, model_err := os.read_entire_file(model_path, context.allocator)
	testing.expect(t, model_err == nil, "bmodel file exists")
	if model_err == nil {
		defer delete(model_data, context.allocator)
		view, parsed := formats.bmodel_view_parse(model_data, context.allocator)
		testing.expect(t, parsed, "bmodel parses")
		if parsed {
			defer formats.bmodel_view_destroy(&view)
			testing.expect_value(t, len(view.models), 1)
			testing.expect_value(t, len(view.meshes), 2)
			testing.expect_value(t, formats.bmodel_name(&view, view.models[0]), "bf_brush_bake")
		}
	}

	collider_data, collider_err := os.read_entire_file(collider_path, context.allocator)
	testing.expect(t, collider_err == nil, "bcol file exists")
	if collider_err == nil {
		defer delete(collider_data, context.allocator)
		file, parsed := formats.bcol_parse(collider_data, context.allocator)
		testing.expect(t, parsed, "bcol parses")
		if parsed {
			defer formats.bcol_destroy(&file)
			testing.expect_value(t, len(file.hulls), 3)
			vertices := formats.bcol_hull_vertices(&file, file.hulls[0])
			planes := formats.bcol_hull_planes(&file, file.hulls[0])
			testing.expect_value(t, len(vertices), 8)
			testing.expect_value(t, len(planes), 6)
		}
	}
}

@(test)
test_brush_ray_intersects_primitives_and_stairs :: proc(t: ^testing.T) {
	box := brush_test_make(.Box, {0, 0, 0}, {2, 2, 2}, 0)
	defer level_brush_free(&box, context.allocator)
	distance, hit := level_brush_ray_intersect(&box, {0, 0, 5}, {0, 0, -1}, 0, context.allocator)
	testing.expect(t, hit, "ray hits the box")
	testing.expectf(t, abs(distance - 4) < 1e-3, "box hit distance %v", distance)

	_, miss := level_brush_ray_intersect(&box, {0, 5, 5}, {0, 0, -1}, 0, context.allocator)
	testing.expect(t, !miss, "ray above the box misses")
	_, limited := level_brush_ray_intersect(&box, {0, 0, 5}, {0, 0, -1}, 2, context.allocator)
	testing.expect(t, !limited, "max distance rejects the hit")

	cylinder := brush_test_make(.Cylinder, {0, 0, 0}, {2, 2, 2}, 8)
	defer level_brush_free(&cylinder, context.allocator)
	cyl_distance, cyl_hit := level_brush_ray_intersect(
		&cylinder, {5, 0, 0}, {-1, 0, 0}, 0, context.allocator,
	)
	testing.expect(t, cyl_hit, "ray hits the cylinder")
	testing.expectf(t, cyl_distance > 3 && cyl_distance < 5, "cylinder hit distance %v", cyl_distance)

	stairs := brush_test_make(.Stairs, {0, 0, 0}, {2, 2, 2}, 4)
	defer level_brush_free(&stairs, context.allocator)
	stair_distance, stair_hit := level_brush_ray_intersect(
		&stairs, {0, 0, 5}, {0, 0, -1}, 0, context.allocator,
	)
	testing.expect(t, stair_hit, "ray hits the stair boxes")
	testing.expectf(t, abs(stair_distance - 4) < 1e-3, "stairs hit distance %v", stair_distance)
}

@(test)
test_brush_surface_raycast_skips_hidden :: proc(t: ^testing.T) {
	surface: LEVEL_SURFACE
	surface.brushes = make([dynamic]LEVEL_BRUSH, 0, 2, context.allocator)
	defer level_surface_clear(&surface, context.allocator)

	near := brush_test_make(.Box, {0, 0, 2}, {2, 2, 2}, 0)
	near.id = CoreEditor.Level_Object_ID(1)
	near.hidden = true
	far := brush_test_make(.Box, {0, 0, -2}, {2, 2, 2}, 0)
	far.id = CoreEditor.Level_Object_ID(2)
	append(&surface.brushes, near, far)

	index, distance, hit := level_brush_surface_raycast(
		&surface, {0, 0, 10}, {0, 0, -1}, 0, false, context.allocator,
	)
	testing.expect(t, hit, "visible brush is picked")
	testing.expect_value(t, index, 1)
	testing.expectf(t, abs(distance - 11) < 1e-3, "hidden near brush was skipped: %v", distance)

	near.hidden = false
	surface.brushes[0] = near
	index, distance, hit = level_brush_surface_raycast(
		&surface, {0, 0, 10}, {0, 0, -1}, 0, false, context.allocator,
	)
	testing.expect(t, hit, "near brush is picked again")
	testing.expect_value(t, index, 0)
	testing.expectf(t, abs(distance - 7) < 1e-3, "nearer box distance %v", distance)
}

@(test)
test_brush_translation_snaps_to_grid_and_vertices :: proc(t: ^testing.T) {
	snapped := level_brush_grid_snap_delta({0.62, -0.38, 1.13}, 0.25)
	testing.expectf(t, abs(snapped[0] - 0.5) < 1e-5, "grid x %v", snapped[0])
	testing.expectf(t, abs(snapped[1] + 0.5) < 1e-5, "grid y %v", snapped[1])
	testing.expectf(t, abs(snapped[2] - 1.25) < 1e-5, "grid z %v", snapped[2])
	unchanged := level_brush_grid_snap_delta({0.62, -0.38, 1.13}, 0)
	testing.expect_value(t, unchanged, [3]f32{0.62, -0.38, 1.13})

	surface: LEVEL_SURFACE
	surface.brushes = make([dynamic]LEVEL_BRUSH, 0, 2, context.allocator)
	defer level_surface_clear(&surface, context.allocator)

	moved := brush_test_make(.Box, {0, 0, 0}, {2, 2, 2}, 0)
	moved.id = CoreEditor.Level_Object_ID(1)
	target := brush_test_make(.Box, {2.1, 0, 0}, {2, 2, 2}, 0)
	target.id = CoreEditor.Level_Object_ID(2)
	append(&surface.brushes, moved, target)
	ids := [1]CoreEditor.Level_Object_ID{CoreEditor.Level_Object_ID(1)}

	adjust, ok := level_brush_vertex_snap_adjust(&surface, ids[:], 0.25, context.allocator)
	testing.expect(t, ok, "nearest vertex pair is within radius")
	testing.expectf(t, abs(adjust[0] - 0.1) < 1e-4, "vertex snap x %v", adjust[0])
	testing.expectf(t, abs(adjust[1]) < 1e-4 && abs(adjust[2]) < 1e-4, "vertex snap is axial")

	_, too_far := level_brush_vertex_snap_adjust(&surface, ids[:], 0.05, context.allocator)
	testing.expect(t, !too_far, "radius rejects the snap")

	surface.brushes[1].hidden = true
	_, hidden := level_brush_vertex_snap_adjust(&surface, ids[:], 0.25, context.allocator)
	testing.expect(t, !hidden, "hidden brushes are not snap targets")
}

@(test)
test_brush_plane_topology_clamps_thickness :: proc(t: ^testing.T) {
	brush := brush_test_make(.Plane, {0, 0, 0}, {4, 0, 4}, 0)
	topology, err := level_brush_topology(&brush, context.allocator)
	defer level_brush_topology_free(&topology)

	testing.expect_value(t, err, BRUSH_TOPOLOGY_ERROR.None)
	testing.expect_value(t, len(topology.vertices), 8)
	testing.expect_value(t, len(topology.faces), 6)
	lo, hi := brush_test_bounds(topology.vertices[:])
	testing.expect(t, abs(lo.x + 2) < 1e-3 && abs(hi.x - 2) < 1e-3)
	testing.expect(t, abs(lo.y + 0.005) < 1e-3 && abs(hi.y - 0.005) < 1e-3)
	testing.expect(t, abs(lo.z + 2) < 1e-3 && abs(hi.z - 2) < 1e-3)
}

@(test)
test_brush_mesh_primitives :: proc(t: ^testing.T) {
	cases := [?]struct {
		kind: LEVEL_BRUSH_KIND,
		size: [3]f32,
		param: u32,
		ray_origin: [3]f32,
		ray_direction: [3]f32,
	}{
		{.Torus, {2, 0.5, 2}, 16, {5, 0, 0}, {-1, 0, 0}},
		{.Arch, {2, 2, 0.5}, 16, {0, 5, 0}, {0, -1, 0}},
		{.Pipe, {1, 2, 1}, 16, {5, 0, 0}, {-1, 0, 0}},
		{.Rounded_Box, {2, 2, 2}, 3, {5, 0, 0}, {-1, 0, 0}},
	}
	for c in cases {
		brush := brush_test_make(c.kind, {0, 0, 0}, c.size, c.param)
		defer level_brush_free(&brush, context.allocator)

		_, topo_error := level_brush_topology(&brush, context.allocator)
		testing.expectf(
			t, topo_error == BRUSH_TOPOLOGY_ERROR.Unsupported_Kind,
			"%v should not claim convex topology: %v", c.kind, topo_error,
		)

		mesh, built := level_mesh_primitive_build(&brush, context.allocator)
		defer level_mesh_primitive_free(&mesh)
		testing.expectf(t, built, "%v mesh builds", c.kind)
		if !built do continue
		testing.expectf(t, len(mesh.positions) > 0, "%v needs vertices", c.kind)
		testing.expectf(t, len(mesh.normals) == len(mesh.positions), "%v normals", c.kind)
		testing.expectf(t, len(mesh.uvs) == len(mesh.positions), "%v uvs", c.kind)
		testing.expectf(t, len(mesh.indices) >= 3 && len(mesh.indices) % 3 == 0, "%v triangles", c.kind)
		testing.expectf(t, len(mesh.wire_edges) > 0, "%v wire edges", c.kind)
		lo, hi := brush_test_bounds(mesh.positions[:])
		for axis in 0 ..< 3 {
			limit := c.size[axis] * 0.5 + 0.02
			testing.expectf(
				t, abs(lo[axis]) <= limit && abs(hi[axis]) <= limit,
				"%v axis %d bounds %v..%v", c.kind, axis, lo[axis], hi[axis],
			)
		}

		distance, hit := level_brush_ray_intersect(
			&brush, c.ray_origin, c.ray_direction, 0, context.allocator,
		)
		testing.expectf(t, hit, "%v ray intersects", c.kind)
		testing.expectf(t, distance > 0 && distance < 10, "%v hit distance %v", c.kind, distance)

		closest, closest_distance, closest_ok := level_brush_closest_point_on_surface(
			&brush, c.ray_origin, context.allocator,
		)
		testing.expectf(t, closest_ok, "%v closest point", c.kind)
		testing.expectf(t, closest_distance > 0, "%v closest distance %v", c.kind, closest_distance)
		_ = closest

		brush_list := [1]LEVEL_BRUSH{brush}
		cooked, mesh_ok := level_brush_mesh_build(brush_list[:], context.allocator)
		defer level_brush_mesh_free(&cooked, context.allocator)
		testing.expectf(t, mesh_ok, "%v mesh build", c.kind)
		if mesh_ok {
			testing.expectf(t, cooked.vertex_count > 0, "%v cooked vertices", c.kind)
			testing.expectf(t, cooked.triangle_count > 0, "%v cooked triangles", c.kind)
		}

		colliders, colliders_ok := level_brush_colliders_build(brush_list[:], context.allocator)
		defer level_brush_colliders_free(&colliders, context.allocator)
		testing.expectf(t, colliders_ok, "%v collider build", c.kind)
		testing.expectf(t, len(colliders) == 1, "%v collider count %d", c.kind, len(colliders))
	}
}

@(test)
test_portal_cull_entry_parse :: proc(t: ^testing.T) {
	index, ok := level_portal_cull_entry_parse(" 12 ")
	testing.expect(t, ok)
	testing.expect_value(t, index, u32(12))

	_, bad := level_portal_cull_entry_parse("not-an-index")
	testing.expect(t, !bad)
	_, empty := level_portal_cull_entry_parse("  ")
	testing.expect(t, !empty)
	_, negative := level_portal_cull_entry_parse("-1")
	testing.expect(t, !negative)
	_, overflow := level_portal_cull_entry_parse("4294967296")
	testing.expect(t, !overflow)
}

@(test)
test_brush_primitive_topologies :: proc(t: ^testing.T) {
	cases := [?]struct {
		kind:  LEVEL_BRUSH_KIND,
		size:  [3]f32,
		param: u32,
	}{
		{.Sphere, {2, 2, 2}, 8},
		{.Capsule, {1.2, 2.8, 1.2}, 8},
		{.Cone, {2, 2, 2}, 8},
		{.Wedge, {2, 2, 2}, 0},
		{.Quad, {4, 4, 0.05}, 0},
		{.Chamfer_Box, {2, 2, 2}, 0},
		{.Half_Cylinder, {2, 2, 2}, 16},
	}
	for c in cases {
		brush := brush_test_make(c.kind, {0, 0, 0}, c.size, c.param)
		topology, err := level_brush_topology(&brush, context.allocator)
		defer level_brush_topology_free(&topology)

		testing.expectf(t, err == BRUSH_TOPOLOGY_ERROR.None, "%v topology: %v", c.kind, err)
		if err != BRUSH_TOPOLOGY_ERROR.None do continue
		testing.expectf(t, len(topology.vertices) >= 4, "%v needs vertices", c.kind)
		testing.expectf(t, len(topology.faces) >= 4, "%v needs faces", c.kind)
		lo, hi := brush_test_bounds(topology.vertices[:])
		for axis in 0 ..< 3 {
			limit := c.size[axis] * 0.5 + 0.02
			testing.expectf(
				t, abs(lo[axis]) <= limit && abs(hi[axis]) <= limit,
				"%v axis %d bounds %v..%v", c.kind, axis, lo[axis], hi[axis],
			)
		}
	}
}
