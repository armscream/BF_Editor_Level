// Engine/src/Extensions/BF_Editor_Level/tests_document.odin
//
// The authoring layers are document-owned storage: a terrain heightfield and a
// brush set. These tests drive the storage directly with the test allocator, so
// they are independent of the shared document and run in parallel.
package BF_Editor_Level

import "core:testing"
import Core "../../Core"

@(test)
test_terrain_heightfield_storage :: proc(t: ^testing.T) {
	terrain: LEVEL_TERRAIN
	defer level_terrain_clear(&terrain, context.allocator)

	testing.expect(t, level_terrain_reserve(&terrain, 4, 2.0, 8.0, {10, 3, 20}), "reserve")
	testing.expect_value(t, terrain.cells, u32(4))
	testing.expect_value(t, terrain.height_scale, f32(8))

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

// Every chunk publishes one uniform power-of-two LOD index grid; the renderer
// selects one per frame and the vertex shader generates positions from heights.
@(test)
test_terrain_mesh_builds_uniform_lods :: proc(t: ^testing.T) {
	terrain: LEVEL_TERRAIN
	defer level_terrain_clear(&terrain, context.allocator)
	testing.expect(t, level_terrain_reserve(&terrain, 128, 1.0, 8.0, {0, 0, 0}), "reserve")

	indices: [dynamic]u32
	defer delete(indices)
	chunks: [dynamic]Core.Terrain_Mesh_Chunk
	defer delete(chunks)
	index_count, chunk_count := level_build_terrain_mesh(&terrain, &indices, &chunks)
	testing.expect(t, index_count > 0, "the index buffer builds")
	testing.expect_value(t, chunk_count, 4) // 128 cells / 64 per tile = 2x2

	chunk := &chunks[0]
	testing.expect_value(t, chunk.size, ([2]u32{64, 64}))
	prev := u32(0)
	for lod in 0 ..< Core.TERRAIN_MESH_LOD_COUNT {
		seg := LEVEL_TERRAIN_TILE_CELLS >> uint(lod)
		if seg < 1 do seg = 1
		testing.expect_value(t, chunk.index_count[lod], u32(seg * seg * 6))
		testing.expect_value(t, chunk.first_index[lod], prev)
		prev += chunk.index_count[lod]
	}
	testing.expect(
		t, chunk.index_count[0] > chunk.index_count[Core.TERRAIN_MESH_LOD_COUNT - 1],
		"a coarser LOD has fewer indices",
	)
	// Every tile shares the same templates; topology is tile-independent.
	for ci in 1 ..< chunk_count {
		testing.expect_value(t, chunks[ci].first_index[0], chunk.first_index[0])
		testing.expect_value(t, chunks[ci].index_count[0], chunk.index_count[0])
	}
}

// Every tile in the height grid is published once, with its own cell extent.
@(test)
test_terrain_mesh_tiles_cover_grid :: proc(t: ^testing.T) {
	terrain: LEVEL_TERRAIN
	defer level_terrain_clear(&terrain, context.allocator)
	testing.expect(t, level_terrain_reserve(&terrain, 192, 1.0, 8.0, {0, 0, 0}), "reserve")

	indices: [dynamic]u32
	defer delete(indices)
	chunks: [dynamic]Core.Terrain_Mesh_Chunk
	defer delete(chunks)
	_, chunk_count := level_build_terrain_mesh(&terrain, &indices, &chunks)
	testing.expect_value(t, chunk_count, 9) // 192 cells / 64 per tile = 3x3

	seen: [9]bool
	for ci in 0 ..< chunk_count {
		c := chunks[ci].coord
		testing.expect(t, c[0] >= 0 && c[0] < 3 && c[1] >= 0 && c[1] < 3, "in-range coord")
		idx := int(c[1]) * 3 + int(c[0])
		// The renderer maps a resident tile to its chunk by dense row-major index.
		testing.expect_value(t, ci, idx)
		testing.expect(t, !seen[idx], "each tile appears once")
		seen[idx] = true
	}
}

// Editing a height must not change topology counts: positions are generated from
// the height field, so only the height upload changes.
@(test)
test_terrain_mesh_topology_independent_of_heights :: proc(t: ^testing.T) {
	terrain: LEVEL_TERRAIN
	defer level_terrain_clear(&terrain, context.allocator)
	testing.expect(t, level_terrain_reserve(&terrain, 192, 1.0, 8.0, {0, 0, 0}), "reserve")

	indices: [dynamic]u32
	defer delete(indices)
	chunks: [dynamic]Core.Terrain_Mesh_Chunk
	defer delete(chunks)
	i0, c0 := level_build_terrain_mesh(&terrain, &indices, &chunks)
	testing.expect(t, i0 > 0 && c0 > 4, "several tiles")

	before := make([]Core.Terrain_Mesh_Chunk, c0)
	defer delete(before)
	for ci in 0 ..< c0 do before[ci] = chunks[ci]

	testing.expect(t, level_terrain_set(&terrain, 0, 0, 7), "edit height")
	i1, c1 := level_build_terrain_mesh(&terrain, &indices, &chunks)
	testing.expect(t, i1 == i0 && c1 == c0, "topology is unchanged")
	for ci in 0 ..< c1 {
		a := before[ci]
		b := chunks[ci]
		testing.expect_value(t, b.coord, a.coord)
		testing.expect_value(t, b.size, a.size)
		testing.expect_value(t, b.first_index, a.first_index)
		testing.expect_value(t, b.index_count, a.index_count)
	}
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

// test_terrain_grid_coord mirrors the vertex shader: one index-buffer entry maps
// to a global cell (gx,gz) = tile origin + clamped grid offset.
@(private)
test_terrain_grid_coord :: proc(chunks: []Core.Terrain_Mesh_Chunk, ci, lod: int, vid: u32) -> (gx, gz: int) {
	chunk := &chunks[ci]
	seg := LEVEL_TERRAIN_TILE_CELLS >> uint(lod)
	if seg < 1 do seg = 1
	step := 1 << uint(lod)
	cols := seg + 1
	i := int(vid) % cols
	j := int(vid) / cols
	gx0 := int(chunk.coord[0]) * LEVEL_TERRAIN_TILE_CELLS
	gz0 := int(chunk.coord[1]) * LEVEL_TERRAIN_TILE_CELLS
	gx = gx0 + min(i * step, int(chunk.size[0]))
	gz = gz0 + min(j * step, int(chunk.size[1]))
	return
}

// test_terrain_edge_rows returns the unique gz values of an LOD's vertices on the
// plane gx == edge_gx.
@(private)
test_terrain_edge_rows :: proc(
	chunks: []Core.Terrain_Mesh_Chunk,
	indices: []u32,
	ci, lod, edge_gx: int,
	out: ^[LEVEL_TERRAIN_TILE_CELLS + 1]int,
) -> int {
	chunk := &chunks[ci]
	first := int(chunk.first_index[lod])
	count := int(chunk.index_count[lod])
	n := 0
	for k in 0 ..< count {
		vid := indices[first + k]
		gx, gz := test_terrain_grid_coord(chunks, ci, lod, vid)
		if gx != edge_gx do continue
		dup := false
		for m in 0 ..< n {
			if out[m] == gz {
				dup = true
				break
			}
		}
		if dup do continue
		if n < len(out) {
			out[n] = gz
			n += 1
		}
	}
	return n
}

// Adjacent tiles at the same LOD build identical shared-edge grid coordinates, so
// the GPU-generated surface meets without a crack along the shared edge.
@(test)
test_terrain_mesh_shared_edge_is_watertight :: proc(t: ^testing.T) {
	terrain: LEVEL_TERRAIN
	defer level_terrain_clear(&terrain, context.allocator)
	testing.expect(t, level_terrain_reserve(&terrain, 128, 1.0, 8.0, {0, 0, 0}), "reserve")

	indices: [dynamic]u32
	defer delete(indices)
	chunks: [dynamic]Core.Terrain_Mesh_Chunk
	defer delete(chunks)
	index_count, chunk_count := level_build_terrain_mesh(&terrain, &indices, &chunks)
	testing.expect_value(t, chunk_count, 4)
	testing.expect(t, index_count > 0, "the index buffer is filled")

	left, right := -1, -1
	for ci in 0 ..< chunk_count {
		if chunks[ci].coord == ([2]i32{0, 0}) do left = ci
		if chunks[ci].coord == ([2]i32{1, 0}) do right = ci
	}
	if left < 0 || right < 0 {
		testing.fail_now(t, "tile row (0..1, 0) is missing")
	}

	edge_gx := LEVEL_TERRAIN_TILE_CELLS
	for lod in 0 ..< Core.TERRAIN_MESH_LOD_COUNT {
		if chunks[left].index_count[lod] == 0 do continue
		left_rows: [LEVEL_TERRAIN_TILE_CELLS + 1]int
		right_rows: [LEVEL_TERRAIN_TILE_CELLS + 1]int
		n0 := test_terrain_edge_rows(chunks[:], indices[:], left, lod, edge_gx, &left_rows)
		n1 := test_terrain_edge_rows(chunks[:], indices[:], right, lod, edge_gx, &right_rows)
		testing.expect(t, n0 > 0, "tile (0,0) has a shared boundary edge")
		testing.expect_value(t, n1, n0)

		matched := true
		for a in 0 ..< n0 {
			found := false
			for b in 0 ..< n1 {
				if left_rows[a] == right_rows[b] {
					found = true
					break
				}
			}
			if !found do matched = false
		}
		testing.expect(t, matched, "adjacent tiles share identical edge grid coordinates")
	}
}

// A sculpt stroke can push the ground outside a tile's previous vertical bounds.
// The chunk AABBs must be rebuilt so the GPU cull's frustum/distance test sees
// the new extent instead of a stale, too-small box.
@(test)
test_terrain_chunk_bounds_follow_height_edits :: proc(t: ^testing.T) {
	terrain: LEVEL_TERRAIN
	defer level_terrain_clear(&terrain, context.allocator)
	testing.expect(t, level_terrain_reserve(&terrain, 128, 1.0, 8.0, {0, 0, 0}), "reserve")

	indices: [dynamic]u32
	defer delete(indices)
	chunks: [dynamic]Core.Terrain_Mesh_Chunk
	defer delete(chunks)
	_, chunk_count := level_build_terrain_mesh(&terrain, &indices, &chunks)
	testing.expect_value(t, chunk_count, 4)

	edited, far := -1, -1
	for ci in 0 ..< chunk_count {
		if chunks[ci].coord == ([2]i32{0, 0}) do edited = ci
		if chunks[ci].coord == ([2]i32{1, 1}) do far = ci
	}
	if edited < 0 || far < 0 {
		testing.fail_now(t, "expected 2x2 tiles")
	}
	far_max := chunks[far].max_y

	// Raise one interior sample by 100 m, well above the flat AABB.
	testing.expect(t, level_terrain_set(&terrain, 10, 10, 100), "raise")
	_, _ = level_build_terrain_mesh(&terrain, &indices, &chunks)

	testing.expect(t, chunks[edited].max_y >= 100, "edited tile AABB grows to the new peak")
	testing.expect_value(t, chunks[far].max_y, far_max)
	testing.expect_value(t, chunks[far].min_y, f32(0))
}
