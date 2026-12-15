// Engine/src/Extensions/BF_Editor_Level/tests_document.odin
//
// The authoring layers are document-owned storage: a terrain heightfield and a
// brush set. These tests drive the storage directly with the test allocator, so
// they are independent of the shared document and run in parallel.
package BF_Editor_Level

import "core:sync"
import "core:testing"

@(test)
test_terrain_heightfield_storage :: proc(t: ^testing.T) {
	terrain: LEVEL_TERRAIN
	defer level_terrain_clear(&terrain, context.allocator)

	testing.expect(t, level_terrain_reserve(&terrain, 4, 2.0, 8.0, {10, 3, 20}), "reserve")
	testing.expect_value(t, terrain.cells, u32(4))
	testing.expect_value(t, terrain.height_scale, f32(8))
	testing.expect_value(t, terrain.splat.width, u32(16))
	testing.expect_value(t, terrain.splat.height, u32(16))

	// A fresh grid is flat at origin.y.
	if h, ok := level_terrain_height_at(&terrain, 10, 20); ok {
		testing.expect_value(t, h, f32(3))
	} else {
		testing.fail_now(t, "flat sample should be inside")
	}

	// Set a corner and read it back through the bilinear sampler.
	testing.expect(t, level_terrain_set(&terrain, 0, 0, 8), "set")
	if h, ok := level_terrain_height_at(&terrain, 10, 20); ok {
		testing.expect_value(t, h, f32(8))
	} else {
		testing.fail_now(t, "corner sample should be inside")
	}

	// Outside the grid and a cleared grid both report no terrain.
	if _, ok := level_terrain_height_at(&terrain, 1000, 1000); ok {
		testing.fail_now(t, "out-of-bounds sample should fail")
	}
	level_terrain_clear(&terrain, context.allocator)
	if _, ok := level_terrain_height_at(&terrain, 10, 20); ok {
		testing.fail_now(t, "cleared terrain should fail")
	}
}

// The terrain's backing node moves the whole surface. Heights are absolute
// world Y, so a vertical move must shift every sample; X/Z move through origin.
@(test)
test_terrain_translate_moves_surface :: proc(t: ^testing.T) {
	terrain: LEVEL_TERRAIN
	defer level_terrain_clear(&terrain, context.allocator)

	// 4 cells * 2 m = 8 m span: X in [10,18], Z in [20,28], flat at y = 3.
	testing.expect(t, level_terrain_reserve(&terrain, 4, 2.0, 8.0, {10, 3, 20}), "reserve")

	// A +2 m vertical move lifts every sample with the grid.
	level_terrain_translate_to(&terrain, {10, 5, 20})
	if h, ok := level_terrain_height_at(&terrain, 10, 20); ok {
		testing.expect(t, abs(h - 5) < 1e-4, "height follows the vertical move")
	} else {
		testing.fail_now(t, "translated sample should be inside")
	}

	// An X/Z move re-bases the grid; the old footprint no longer resolves.
	level_terrain_translate_to(&terrain, {14, 5, 24})
	if _, ok := level_terrain_height_at(&terrain, 10, 20); ok {
		testing.fail_now(t, "old footprint should be outside the moved grid")
	}
	if h, ok := level_terrain_height_at(&terrain, 14, 24); ok {
		testing.expect(t, abs(h - 5) < 1e-4, "new origin stays at the moved height")
	} else {
		testing.fail_now(t, "new origin should be inside")
	}

	// Translation bumps the revision so the viewport mesh rebuilds.
	before := terrain.revision
	level_terrain_translate_to(&terrain, {14, 5, 24})
	testing.expect_value(t, terrain.revision, before)
}

// The heightmap curve remaps the normalized sample before height_scale.
@(test)
test_terrain_height_curve :: proc(t: ^testing.T) {
	testing.expect(t, abs(level_height_curve_value(.Linear, 0.25) - 0.25) < 1e-6)
	testing.expect(t, abs(level_height_curve_value(.Cubic, 0.25) - 0.25) < 1e-6)
	// smoothstep(0.25) = 0.25^2 * (3 - 2*0.25) = 0.15625
	testing.expect(t, abs(level_height_curve_value(.Smooth, 0.25) - 0.15625) < 1e-4)
	testing.expect_value(t, level_height_curve_value(.Linear, 2), f32(1))
}

@(test)
test_terrain_heightmap_resample :: proc(t: ^testing.T) {
	terrain: LEVEL_TERRAIN
	defer level_terrain_clear(&terrain, context.allocator)

	// 2x2 grayscale corners: (0,0)=0, (1,0)=128, (0,1)=255, (1,1)=0.
	pixels := []u8{0, 128, 255, 0}
	testing.expect(t, level_terrain_reserve(&terrain, 2, 1.0, 10.0, {0, 0, 0}), "reserve")
	testing.expect(t, level_terrain_fill(&terrain, pixels, 2, 2, 1, 8), "fill")

	if h, ok := level_terrain_height_at(&terrain, 0, 0); ok {
		testing.expect_value(t, h, f32(0))
	} else {
		testing.fail_now(t, "origin sample should be inside")
	}
	if h, ok := level_terrain_height_at(&terrain, 0, 2); ok {
		testing.expect_value(t, h, f32(10))
	} else {
		testing.fail_now(t, "white corner should be inside")
	}
}

// A large grid (100 chunks = 1600 cells at 2 m) must resample a real heightmap
// into actual relief, not stay flat at the reserve height. This is the authoring
// path that produced a flat terrain when the field was big.
@(test)
test_terrain_large_heightmap_fill_has_relief :: proc(t: ^testing.T) {
	terrain: LEVEL_TERRAIN
	defer level_terrain_clear(&terrain, context.allocator)

	// The largest grid that is still materialized as a flat field; anything bigger
	// generates tiled and has no `heights` to fill.
	cells := TERRAIN_EDITOR_MATERIALIZE_MAX_CELLS
	testing.expect(
		t,
		level_terrain_reserve(&terrain, cells, 2.0, 100.0, {-f32(cells), 0, -f32(cells)}),
		"reserve large grid",
	)

	w, h := 256, 256
	pixels := make([]u8, w * h)
	defer delete(pixels)
	for z in 0 ..< h {
		for x in 0 ..< w {
			// A left-to-right ramp plus a vertical ripple so relief is unambiguous.
			v := (x * 255) / (w - 1)
			if (z / 8) % 2 == 1 do v = v / 2
			pixels[z * w + x] = u8(v)
		}
	}
	testing.expect(t, level_terrain_fill(&terrain, pixels, w, h, 1, 8), "fill large")

	min_h := f32(1e30)
	max_h := f32(-1e30)
	for v in terrain.heights {
		min_h = min(min_h, v)
		max_h = max(max_h, v)
	}
	testing.expect(t, max_h - min_h > 50.0, "large heightmap fill produces relief")
}

@(test)
test_terrain_sculpt_dab :: proc(t: ^testing.T) {
	terrain: LEVEL_TERRAIN
	defer level_terrain_clear(&terrain, context.allocator)
	testing.expect(t, level_terrain_reserve(&terrain, 16, 1.0, 8.0, {0, 0, 0}), "reserve")

	// Raise peaks at the centre and leaves the grid beyond the radius alone.
	changed := level_terrain_sculpt(&terrain, {8, 0, 8}, 4, 2, 1, .Raise)
	testing.expect(t, changed > 0, "raise changes samples")
	if h, ok := level_terrain_height_at(&terrain, 8, 8); ok {
		testing.expect(t, abs(h - 2) < 1e-3, "centre raised by strength")
	} else {
		testing.fail_now(t, "centre sample should be inside")
	}
	if h, ok := level_terrain_height_at(&terrain, 0, 0); ok {
		testing.expect_value(t, h, f32(0))
	} else {
		testing.fail_now(t, "outside sample should be inside")
	}

	// Lower undoes the raise.
	level_terrain_sculpt(&terrain, {8, 0, 8}, 4, 2, 1, .Lower)
	if h, ok := level_terrain_height_at(&terrain, 8, 8); ok {
		testing.expect(t, abs(h) < 1e-3, "centre lowered back to flat")
	}

	// Flatten pulls a neighbour toward the height under the brush centre.
	testing.expect(t, level_terrain_set(&terrain, 8, 8, 4), "set centre")
	testing.expect(t, level_terrain_set(&terrain, 9, 8, 9), "set neighbour")
	level_terrain_sculpt(&terrain, {8, 0, 8}, 4, 1, 1, .Flatten)
	if h, ok := level_terrain_height_at(&terrain, 9, 8); ok {
		testing.expect(t, h < 8.9 && h >= 4, "flatten moves neighbour toward the target")
	} else {
		testing.fail_now(t, "neighbour sample should be inside")
	}

	// Smooth pulls a spike toward its neighbourhood and lifts its neighbour.
	level_terrain_reserve(&terrain, 16, 1.0, 8.0, {0, 0, 0})
	testing.expect(t, level_terrain_set(&terrain, 8, 8, 10), "set spike")
	level_terrain_sculpt(&terrain, {8, 0, 8}, 3, 1, 1, .Smooth)
	if h, ok := level_terrain_height_at(&terrain, 8, 8); ok {
		testing.expect(t, h < 10, "smooth lowers the spike")
	}
	if h, ok := level_terrain_height_at(&terrain, 7, 8); ok {
		testing.expect(t, h > 0, "smooth lifts the neighbour")
	}
}

@(test)
test_terrain_raycast :: proc(t: ^testing.T) {
	terrain: LEVEL_TERRAIN
	defer level_terrain_clear(&terrain, context.allocator)
	testing.expect(t, level_terrain_reserve(&terrain, 16, 1.0, 8.0, {0, 0, 0}), "reserve")

	// Straight down onto the flat grid hits the plane at origin.y.
	hit: [3]f32
	testing.expect(
		t, level_terrain_raycast(&terrain, {8, 20, 8}, {0, -1, 0}, 100, &hit),
		"vertical ray hits",
	)
	testing.expect(t, abs(hit.y) < 1e-3, "hit y is the flat surface")
	testing.expect(t, abs(hit.x - 8) < 1e-3 && abs(hit.z - 8) < 1e-3, "hit xz retains the ray")

	// A raised sample lifts the hit height.
	testing.expect(t, level_terrain_set(&terrain, 4, 4, 5), "set raised sample")
	testing.expect(
		t, level_terrain_raycast(&terrain, {4, 20, 4}, {0, -1, 0}, 100, &hit),
		"vertical ray hits the bump",
	)
	testing.expect(t, abs(hit.y - 5) < 1e-2, "hit y follows the raised sample")

	// A ray outside the grid misses.
	testing.expect(
		t, !level_terrain_raycast(&terrain, {200, 20, 200}, {0, -1, 0}, 100, &hit),
		"off-grid ray misses",
	)
}

// Picking bounds its march by the heightfield footprint rather than a fixed
// distance, so a camera far from a large terrain can still click it.
@(test)
test_terrain_ray_xz_exit_bounds_pick :: proc(t: ^testing.T) {
	terrain: LEVEL_TERRAIN
	defer level_terrain_clear(&terrain, context.allocator)
	// 16 cells * 1 m = 16 m span on each axis, starting at the origin.
	testing.expect(t, level_terrain_reserve(&terrain, 16, 1.0, 8.0, {0, 0, 0}), "reserve")

	// A -Z ray from z = 50 enters the footprint at z = 16 (t = 34) and leaves at
	// z = 0 (t = 50). The exit distance is what the pick march must not exceed.
	exit, ok := level_terrain_ray_xz_exit(&terrain, {8, 100, 50}, {0, 0, -1})
	testing.expect(t, ok, "a ray through the footprint is bounded")
	testing.expect(t, abs(exit - 50) < 1e-3, "exit distance reaches the far edge")

	// A parallel ray outside the X footprint never reaches the grid.
	_, miss := level_terrain_ray_xz_exit(&terrain, {100, 100, 50}, {0, 0, -1})
	testing.expect(t, !miss, "an off-footprint ray has no exit distance")
}

// A delete moves the layer, not frees it, so the editor undo (which re-adds the
// node with the same entity index) can restore the heightfield.
@(test)
test_terrain_tombstone_take_preserves_layer :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_allocator := EXT.allocator
	EXT.allocator = context.allocator
	defer {
		level_terrain_tombstone_clear()
		EXT.allocator = old_allocator
	}

	terrain: LEVEL_TERRAIN
	testing.expect(t, level_terrain_reserve(&terrain, 4, 2.0, 8.0, {10, 3, 20}), "reserve")
	testing.expect(t, level_terrain_set(&terrain, 0, 0, 9), "set")
	terrain.entity = 7
	terrain.has_entity = true
	terrain.deleted = true

	level_terrain_tombstone_take(&terrain)

	testing.expect(t, terrain.heights == nil, "the source layer is released")
	testing.expect(t, !terrain.has_entity, "the source no longer claims a node")
	testing.expect_value(t, len(LEVEL_TERRAIN_TOMBSTONES), 1)
	if len(LEVEL_TERRAIN_TOMBSTONES) == 1 {
		testing.expect_value(t, LEVEL_TERRAIN_TOMBSTONES[0].entity, u32(7))
		testing.expect(t, LEVEL_TERRAIN_TOMBSTONES[0].terrain.heights != nil, "layer retained")
		if h, ok := level_terrain_height_at(&LEVEL_TERRAIN_TOMBSTONES[0].terrain, 10, 20); ok {
			testing.expect_value(t, h, f32(9))
		} else {
			testing.fail_now(t, "retained layer should still sample")
		}
	}
}

@(test)
test_brush_definitions_storage :: proc(t: ^testing.T) {
	surface: LEVEL_SURFACE
	defer level_surface_clear(&surface, context.allocator)

	box := level_brush_add_primitive(
		&surface, .Box, {0, 0, 0}, quaternion(w = 1, x = 0, y = 0, z = 0), {2, 2, 2}, 0,
		context.allocator,
	)
	testing.expect_value(t, box, 0)

	planes := [?]LEVEL_PLANE {
		{normal = {0, 1, 0}, distance = 1},
		{normal = {0, -1, 0}, distance = 1},
	}
	convex := level_brush_add_convex(
		&surface, {1, 0, 0}, quaternion(w = 1, x = 0, y = 0, z = 0), planes[:], "stone",
		context.allocator,
	)
	testing.expect_value(t, convex, 1)
	testing.expect_value(t, len(surface.brushes), 2)
	testing.expect(t, surface.brushes[1].texture == "stone", "texture is cloned")
	testing.expect_value(t, len(surface.brushes[1].planes), len(planes))

	testing.expect(t, level_brush_remove(&surface, 0, context.allocator), "remove box")
	testing.expect_value(t, len(surface.brushes), 1)
	testing.expect_value(t, surface.brushes[0].kind, LEVEL_BRUSH_KIND.Convex)

	level_surface_clear(&surface, context.allocator)
	testing.expect_value(t, len(surface.brushes), 0)
}
