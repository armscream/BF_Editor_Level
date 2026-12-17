// Brush surface snapping, socket snapping, spline terrain flattening and
// hierarchy filtering tests.
package BF_Editor_Level

import "core:sync"
import "core:testing"
import CoreEditor "../../Core/Editor"

@(test)
test_placement_snap_helpers_match_surface_and_socket :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_allocator := EXT.allocator
	EXT.allocator = context.allocator
	LEVEL_DOC_VALUE = {}
	LEVEL_DOC_VALUE.open = true
	defer {
		level_surface_clear(&LEVEL_DOC_VALUE.surface, context.allocator)
		level_socket_clear(&LEVEL_DOC_VALUE.sockets, EXT.allocator)
		level_doc_reset_layers()
		LEVEL_DOC_VALUE = {}
		EXT.allocator = old_allocator
		LEVEL_AUTHORING_REVISION = 0
		LEVEL_NEXT_OBJECT_ID = 0
	}

	surface := &LEVEL_DOC_VALUE.surface
	index := level_brush_add_primitive(
		surface, .Box, {0, 0, 0}, quaternion(w = 1, x = 0, y = 0, z = 0), {2, 2, 2}, 0,
		context.allocator,
	)
	testing.expect(t, index >= 0)
	closest, distance, hit_index, hit := level_brush_surface_closest_point(
		surface, {0.5, 4, 0.25}, 0, false, context.allocator,
	)
	testing.expect(t, hit)
	testing.expect_value(t, hit_index, 0)
	testing.expectf(t, abs(closest[1] - 1) < 1e-3, "top face y %v", closest[1])
	testing.expectf(t, abs(distance - 3) < 1e-3, "distance %v", distance)

	spline := LEVEL_SPLINE {
		id = level_id_next(),
		space = .World,
		rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
		points = make([dynamic]LEVEL_SPLINE_POINT, 0, 2, context.allocator),
	}
	defer level_spline_free(&spline, context.allocator)
	append(&spline.points, LEVEL_SPLINE_POINT{position = {0.5, 4, 0.25}, width = 1})
	append(&spline.points, LEVEL_SPLINE_POINT{position = {0.5, 4, 4}, width = 1})
	testing.expect(t, level_spline_snap_point_to_mesh(
		&spline, 0, surface, 10, context.allocator,
	))
	testing.expectf(t, abs(spline.points[0].position[1] - 1) < 1e-3, "snapped y %v", spline.points[0].position[1])
	testing.expectf(t, abs(spline.points[0].position[0] - 0.5) < 1e-3, "snapped x %v", spline.points[0].position[0])

	brush_id := surface.brushes[0].id
	socket_out := level_socket_add_default(
		CoreEditor.LEVEL_OBJECT_ID_INVALID, "Snap", {1.0, 1.3, 1.0}, EXT.allocator,
	)
	testing.expect(t, socket_out >= 0)
	socket_id := LEVEL_DOC_VALUE.sockets[socket_out].id
	ids := [1]CoreEditor.Level_Object_ID{brush_id}
	adjust, snapped_socket, snapped := level_socket_snap_adjust(
		surface, ids[:], 0.5, context.allocator,
	)
	testing.expect(t, snapped)
	testing.expect_value(t, snapped_socket, socket_id)
	testing.expectf(t, abs(adjust[0] - 0.0) < 1e-3, "socket snap x %v", adjust[0])
	testing.expectf(t, abs(adjust[1] - 0.3) < 1e-3, "socket snap y %v", adjust[1])
	testing.expectf(t, abs(adjust[2] - 0.0) < 1e-3, "socket snap z %v", adjust[2])

	_, _, too_far := level_socket_snap_adjust(surface, ids[:], 0.1, context.allocator)
	testing.expect(t, !too_far)
}

@(test)
test_socket_snap_point_adjust_aligns_non_brush_objects :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_allocator := EXT.allocator
	EXT.allocator = context.allocator
	LEVEL_DOC_VALUE = {}
	LEVEL_DOC_VALUE.open = true
	defer {
		level_surface_clear(&LEVEL_DOC_VALUE.surface, context.allocator)
		level_socket_clear(&LEVEL_DOC_VALUE.sockets, EXT.allocator)
		level_doc_reset_layers()
		LEVEL_DOC_VALUE = {}
		EXT.allocator = old_allocator
		LEVEL_AUTHORING_REVISION = 0
		LEVEL_NEXT_OBJECT_ID = 0
	}

	brush_index := level_brush_add_primitive(
		&LEVEL_DOC_VALUE.surface, .Box, {0, 0, 0},
		quaternion(w = 1, x = 0, y = 0, z = 0), {2, 2, 2}, 0, context.allocator,
	)
	testing.expect(t, brush_index >= 0)
	owner := LEVEL_DOC_VALUE.surface.brushes[brush_index].id
	socket_index := level_socket_add_default(owner, "Snap", {1, 1.3, 1}, EXT.allocator)
	testing.expect(t, socket_index >= 0)
	socket_id := LEVEL_DOC_VALUE.sockets[socket_index].id

	adjust, snapped_id, snapped := level_socket_snap_point_adjust({1, 1, 1}, nil, 0.5)
	testing.expect(t, snapped)
	testing.expect_value(t, snapped_id, socket_id)
	testing.expectf(t, abs(adjust[0]) < 1e-4, "snap x %v", adjust[0])
	testing.expectf(t, abs(adjust[1] - 0.3) < 1e-4, "snap y %v", adjust[1])
	testing.expectf(t, abs(adjust[2]) < 1e-4, "snap z %v", adjust[2])

	_, _, too_far := level_socket_snap_point_adjust({1, 1, 1}, nil, 0.1)
	testing.expect(t, !too_far)

	exclude := [1]CoreEditor.Level_Object_ID{owner}
	_, _, excluded := level_socket_snap_point_adjust({1, 1, 1}, exclude[:], 0.5)
	testing.expect(t, !excluded)
}

@(test)
test_spline_flatten_terrain_blends_corridor_without_touching_outside :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_allocator := EXT.allocator
	EXT.allocator = context.allocator
	LEVEL_DOC_VALUE = {}
	LEVEL_DOC_VALUE.open = true
	defer {
		level_terrain_free(&LEVEL_DOC_VALUE.terrain, context.allocator)
		level_doc_reset_layers()
		LEVEL_DOC_VALUE = {}
		EXT.allocator = old_allocator
		LEVEL_AUTHORING_REVISION = 0
		LEVEL_NEXT_OBJECT_ID = 0
	}

	terrain := &LEVEL_DOC_VALUE.terrain
	testing.expect(t, level_terrain_reserve(terrain, 8, 1.0, 1.0, {0, 0, 0}, context.allocator))
	terrain.surface_rules = LEVEL_TERRAIN_SURFACE_RULES_DEFAULT

	spline := LEVEL_SPLINE {
		id = level_id_next(),
		space = .World,
		rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
		points = make([dynamic]LEVEL_SPLINE_POINT, 0, 2, context.allocator),
	}
	append(&spline.points, LEVEL_SPLINE_POINT{position = {2, 3, 4}, width = 4})
	append(&spline.points, LEVEL_SPLINE_POINT{position = {6, 3, 4}, width = 4})

	changed, ok := level_spline_flatten_terrain(
		terrain, &spline, 1, 1, 0, context.allocator,
	)
	testing.expect(t, ok)
	testing.expect(t, changed > 0)

	stride := int(terrain.cells + 1)
	center_index := 4 * stride + 4
	testing.expectf(t, abs(terrain.heights[center_index] - 3) < 1e-3, "corridor centre %v", terrain.heights[center_index])
	outside_index := 0
	testing.expectf(t, abs(terrain.heights[outside_index]) < 1e-5, "outside unchanged %v", terrain.heights[outside_index])
	for i in 0 ..< len(terrain.heights) {
		testing.expect(t, abs(terrain.heights[i] - (terrain.base[i] + terrain.deltas[i])) < 1e-4)
	}
	level_spline_free(&spline, context.allocator)
}

@(test)
test_spline_terrain_modes_raise_carve_and_splat_paint :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_allocator := EXT.allocator
	EXT.allocator = context.allocator
	LEVEL_DOC_VALUE = {}
	LEVEL_DOC_VALUE.open = true
	defer {
		level_terrain_free(&LEVEL_DOC_VALUE.terrain, context.allocator)
		level_doc_reset_layers()
		LEVEL_DOC_VALUE = {}
		EXT.allocator = old_allocator
		LEVEL_AUTHORING_REVISION = 0
		LEVEL_NEXT_OBJECT_ID = 0
	}

	terrain := &LEVEL_DOC_VALUE.terrain
	testing.expect(t, level_terrain_reserve(terrain, 8, 1.0, 1.0, {0, 0, 0}, context.allocator))
	terrain.surface_rules = LEVEL_TERRAIN_SURFACE_RULES_DEFAULT

	spline := LEVEL_SPLINE {
		id = level_id_next(),
		space = .World,
		rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
		points = make([dynamic]LEVEL_SPLINE_POINT, 0, 2, context.allocator),
	}
	defer {
		level_spline_free(&spline, context.allocator)
	}
	append(&spline.points, LEVEL_SPLINE_POINT{position = {2, 3, 4}, width = 4})
	append(&spline.points, LEVEL_SPLINE_POINT{position = {6, 3, 4}, width = 4})

	stride := int(terrain.cells + 1)
	center_index := 4 * stride + 4
	outside_index := 0
	changed, ok := level_spline_apply_terrain(
		terrain, &spline, .Raise, 1, 1, 0, context.allocator,
	)
	testing.expect(t, ok)
	testing.expect(t, changed > 0)
	testing.expectf(t, abs(terrain.heights[center_index] - 3) < 1e-3, "raised centre %v", terrain.heights[center_index])
	testing.expectf(t, abs(terrain.heights[outside_index]) < 1e-5, "outside unchanged")

	// Raise is one-way: a lower spline target does not lower the corridor.
	for &point in spline.points do point.position.y = -1
	changed, ok = level_spline_apply_terrain(
		terrain, &spline, .Raise, 1, 1, 0, context.allocator,
	)
	testing.expect(t, ok)
	testing.expect_value(t, changed, 0)
	testing.expectf(t, abs(terrain.heights[center_index] - 3) < 1e-3, "raise did not lower centre %v", terrain.heights[center_index])

	// Carve lowers toward a lower spline target and is also one-way.
	for &point in spline.points do point.position.y = 1
	changed, ok = level_spline_apply_terrain(
		terrain, &spline, .Carve, 1, 1, 0, context.allocator,
	)
	testing.expect(t, ok)
	testing.expect(t, changed > 0)
	testing.expectf(t, abs(terrain.heights[center_index] - 1) < 1e-3, "carved centre %v", terrain.heights[center_index])
	testing.expectf(t, abs(terrain.heights[outside_index]) < 1e-5, "outside unchanged after carve")

	for &point in spline.points do point.position.y = 3
	changed, ok = level_spline_apply_terrain(
		terrain, &spline, .Carve, 1, 1, 0, context.allocator,
	)
	testing.expect(t, ok)
	testing.expect_value(t, changed, 0)

	// Splat painting writes the corridor layer and leaves the outside on base.
	painted, paint_ok := level_spline_paint_splat(
		terrain, &spline, 3, 1, 1, context.allocator,
	)
	testing.expect(t, paint_ok)
	testing.expect(t, painted > 0)
	testing.expect_value(t, level_splat_layer_at(&terrain.splat, 0.5, 0.5), u8(3))
	testing.expect_value(t, level_splat_layer_at(&terrain.splat, 0.05, 0.05), LEVEL_SPLAT_BASE_LAYER)
	testing.expect(t, terrain.splat.layer_count >= 4)
	_, base_ok := level_spline_paint_splat(terrain, &spline, LEVEL_SPLAT_BASE_LAYER, 1, 1, context.allocator)
	testing.expect(t, !base_ok, "base layer is not a valid spline paint target")
}

@(test)
test_spline_terrain_smooth_restore_and_clear_splat :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_allocator := EXT.allocator
	EXT.allocator = context.allocator
	LEVEL_DOC_VALUE = {}
	LEVEL_DOC_VALUE.open = true
	defer {
		level_terrain_free(&LEVEL_DOC_VALUE.terrain, context.allocator)
		level_doc_reset_layers()
		LEVEL_DOC_VALUE = {}
		EXT.allocator = old_allocator
		LEVEL_AUTHORING_REVISION = 0
		LEVEL_NEXT_OBJECT_ID = 0
	}

	terrain := &LEVEL_DOC_VALUE.terrain
	testing.expect(t, level_terrain_reserve(terrain, 8, 1.0, 1.0, {0, 0, 0}, context.allocator))
	terrain.surface_rules = LEVEL_TERRAIN_SURFACE_RULES_DEFAULT

	spline := LEVEL_SPLINE {
		id = level_id_next(),
		space = .World,
		rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
		points = make([dynamic]LEVEL_SPLINE_POINT, 0, 2, context.allocator),
	}
	defer level_spline_free(&spline, context.allocator)
	append(&spline.points, LEVEL_SPLINE_POINT{position = {2, 0, 4}, width = 4})
	append(&spline.points, LEVEL_SPLINE_POINT{position = {6, 0, 4}, width = 4})

	stride := int(terrain.cells + 1)
	center_index := 4 * stride + 4
	outside_index := 0
	testing.expect(t, level_terrain_set(terrain, 4, 4, 4), "set corridor spike")
	changed, ok := level_spline_apply_terrain(
		terrain, &spline, .Smooth, 1, 1, 0, context.allocator,
	)
	testing.expect(t, ok)
	testing.expect(t, changed > 0)
	testing.expectf(
		t, terrain.heights[center_index] > 0 && terrain.heights[center_index] < 4,
		"smooth lowers spike toward neighbours: %v", terrain.heights[center_index],
	)
	testing.expectf(t, abs(terrain.heights[outside_index]) < 1e-5, "outside unchanged after smooth")

	// Restore clears deformation back to the base height along the corridor.
	terrain.base[center_index] = 0
	terrain.deltas[center_index] = 5
	terrain.heights[center_index] = 5
	changed, ok = level_spline_apply_terrain(
		terrain, &spline, .Restore, 1, 1, 0, context.allocator,
	)
	testing.expect(t, ok)
	testing.expect(t, changed > 0)
	testing.expectf(t, abs(terrain.heights[center_index]) < 1e-3, "restored centre %v", terrain.heights[center_index])
	testing.expectf(t, abs(terrain.deltas[center_index]) < 1e-3, "restored delta %v", terrain.deltas[center_index])
	testing.expectf(t, abs(terrain.heights[outside_index]) < 1e-5, "outside unchanged after restore")

	// Clearing a splat layer along the corridor returns its texels to the base.
	painted, paint_ok := level_spline_paint_splat(terrain, &spline, 3, 1, 1, context.allocator)
	testing.expect(t, paint_ok)
	testing.expect(t, painted > 0)
	testing.expect_value(t, level_splat_layer_at(&terrain.splat, 0.5, 0.5), u8(3))
	cleared, clear_ok := level_spline_clear_splat(terrain, &spline, 3, 1, 1, context.allocator)
	testing.expect(t, clear_ok)
	testing.expect(t, cleared > 0)
	testing.expect_value(t, level_splat_layer_at(&terrain.splat, 0.5, 0.5), LEVEL_SPLAT_BASE_LAYER)
	testing.expect_value(t, level_splat_layer_at(&terrain.splat, 0.05, 0.05), LEVEL_SPLAT_BASE_LAYER)
	cleared, clear_ok = level_spline_clear_splat(terrain, &spline, 3, 1, 1, context.allocator)
	testing.expect(t, clear_ok)
	testing.expect_value(t, cleared, 0)
}

@(test)
test_hierarchy_filter_matches_case_insensitive_substrings :: proc(t: ^testing.T) {
	testing.expect(t, level_hierarchy_filter_matches("Orange Lantern", ""))
	testing.expect(t, level_hierarchy_filter_matches("Orange Lantern", "lantern"))
	testing.expect(t, level_hierarchy_filter_matches("Orange Lantern", "ORANGE"))
	testing.expect(t, !level_hierarchy_filter_matches("Orange Lantern", "violet"))
	testing.expect(t, !level_hierarchy_filter_matches("Box", "Boxes"))
}
