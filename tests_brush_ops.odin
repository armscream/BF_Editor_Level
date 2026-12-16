// Mirror and array brush operation tests.
package BF_Editor_Level

import "core:strings"
import "core:testing"

import CoreEditor "../../Core/Editor"
import mth "../../Core/BF_Math"

@(private)
brush_ops_test_contains :: proc(points: [][3]f32, target: [3]f32, eps := f32(1e-3)) -> bool {
	for point in points {
		if abs(point[0] - target[0]) <= eps &&
		   abs(point[1] - target[1]) <= eps &&
		   abs(point[2] - target[2]) <= eps {
			return true
		}
	}
	return false
}

@(private)
brush_ops_test_reflect_axis :: proc(p: [3]f32, axis: int, offset: f32) -> [3]f32 {
	out := p
	out[axis] = 2.0 * offset - p[axis]
	return out
}

@(test)
test_brush_mirror_box_matches_reflected_world_topology :: proc(t: ^testing.T) {
	old_id := LEVEL_NEXT_OBJECT_ID
	defer LEVEL_NEXT_OBJECT_ID = old_id

	brush := LEVEL_BRUSH {
		id       = CoreEditor.Level_Object_ID(11),
		kind     = .Box,
		position = {2, 1.5, -0.5},
		rotation = level_brush_quat_normalize(mth.quat_mul(
			quaternion(w = 0.70710678, x = 0, y = 0, z = 0.70710678),
			quaternion(w = 0.92387953, x = 0, y = 0.38268343, z = 0),
		)),
		size     = {1, 2, 3},
	}
	defer level_brush_free(&brush, context.allocator)
	testing.expect(t, level_brush_sync_faces(&brush, context.allocator))

	mirrored, ok := level_brush_mirror_axis(&brush, 0, 1.0, context.allocator)
	testing.expect(t, ok, "mirror succeeds")
	if !ok do return
	defer level_brush_free(&mirrored, context.allocator)
	testing.expect_value(t, mirrored.kind, LEVEL_BRUSH_KIND.Box)
	testing.expect_value(t, mirrored.id, brush.id)
	testing.expect_value(t, mirrored.size, brush.size)
	testing.expect(t, abs(mirrored.position.x - (-0.0)) < 1e-4)
	testing.expect(t, abs(mirrored.position.y - brush.position.y) < 1e-4)
	testing.expect(t, abs(mirrored.position.z - brush.position.z) < 1e-4)

	source_topology, source_error := level_brush_topology(&brush, context.allocator)
	defer level_brush_topology_free(&source_topology)
	mirror_topology, mirror_error := level_brush_topology(&mirrored, context.allocator)
	defer level_brush_topology_free(&mirror_topology)
	testing.expect_value(t, source_error, BRUSH_TOPOLOGY_ERROR.None)
	testing.expect_value(t, mirror_error, BRUSH_TOPOLOGY_ERROR.None)
	testing.expect_value(t, len(mirror_topology.vertices), len(source_topology.vertices))
	for vertex in source_topology.vertices {
		expected := brush_ops_test_reflect_axis(vertex, 0, 1.0)
		testing.expectf(
			t, brush_ops_test_contains(mirror_topology.vertices[:], expected),
			"mirrored vertex %.3f should be at %.3f", vertex, expected,
		)
	}
}

@(test)
test_brush_mirror_preserves_face_material_on_reflected_plane :: proc(t: ^testing.T) {
	old_id := LEVEL_NEXT_OBJECT_ID
	defer LEVEL_NEXT_OBJECT_ID = old_id

	brush := LEVEL_BRUSH {
		id       = CoreEditor.Level_Object_ID(12),
		kind     = .Box,
		position = {0, 0, 0},
		rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
		size     = {2, 2, 2},
	}
	defer level_brush_free(&brush, context.allocator)
	testing.expect(t, level_brush_sync_faces(&brush, context.allocator))
	testing.expect(t, len(brush.faces) > 0)
	brush.faces[0].material = strings.clone("painted", context.allocator)
	source_plane, source_plane_ok := level_brush_face_world_plane(&brush, brush.faces[0])
	testing.expect(t, source_plane_ok)

	mirrored, ok := level_brush_mirror_axis(&brush, 0, 0, context.allocator)
	testing.expect(t, ok, "mirror succeeds")
	if !ok do return
	defer level_brush_free(&mirrored, context.allocator)

	found_material := false
	found_plane := false
	for face in mirrored.faces {
		if face.material != "painted" do continue
		found_material = true
		plane, plane_ok := level_brush_face_world_plane(&mirrored, face)
		if !plane_ok do continue
		if abs(plane.normal.x + source_plane.normal.x) <= 1e-3 &&
		   abs(plane.normal.y - source_plane.normal.y) <= 1e-3 &&
		   abs(plane.normal.z - source_plane.normal.z) <= 1e-3 &&
		   abs(plane.distance - source_plane.distance) <= 1e-3 {
			found_plane = true
		}
	}
	testing.expect(t, found_material, "face material survives mirror")
	testing.expect(t, found_plane, "material lands on the reflected face plane")
}

@(test)
test_brush_array_copy_offsets_along_axis :: proc(t: ^testing.T) {
	brush := LEVEL_BRUSH {
		id       = CoreEditor.Level_Object_ID(13),
		kind     = .Box,
		position = {1, 2, 3},
		rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
		size     = {2, 2, 2},
		texture  = strings.clone("brick", context.allocator),
	}
	defer level_brush_free(&brush, context.allocator)
	testing.expect(t, level_brush_sync_faces(&brush, context.allocator))

	copy, ok := level_brush_array_copy(&brush, 1, 2.5, 3, context.allocator)
	testing.expect(t, ok, "array copy succeeds")
	if !ok do return
	defer level_brush_free(&copy, context.allocator)
	testing.expect_value(t, copy.id, brush.id)
	testing.expect(t, abs(copy.position.x - 1) < 1e-4)
	testing.expect(t, abs(copy.position.y - 9.5) < 1e-4)
	testing.expect(t, abs(copy.position.z - 3) < 1e-4)
	testing.expect_value(t, copy.size, brush.size)
	testing.expect_value(t, copy.texture, "brick")

	invalid, invalid_ok := level_brush_array_copy(&brush, 3, 1, 1, context.allocator)
	testing.expect(t, !invalid_ok, "invalid axis is rejected")
	_ = invalid
	zero_step, zero_ok := level_brush_array_copy(&brush, 0, 1, 0, context.allocator)
	testing.expect(t, !zero_ok, "zero step is rejected")
	_ = zero_step
}
