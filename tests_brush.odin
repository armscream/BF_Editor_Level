// Brush topology: turning half-spaces into vertices, edges and faces. These are
// pure geometry so they run without the editor or a GPU.
package BF_Editor_Level

import "core:math"
import "core:sync"
import "core:testing"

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
