// Engine/src/Extensions/BF_Editor_Level/tests_document.odin
//
// The authoring layers are document-owned storage: a terrain heightfield and a
// brush set. These tests drive the storage directly with the test allocator, so
// they are independent of the shared document and run in parallel.
package BF_Editor_Level

import "core:testing"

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

// Every chunk bakes all LOD index ranges; the renderer selects one per frame
// from camera distance, so the CPU mesh does not depend on the camera.
@(test)
test_terrain_mesh_bakes_all_lods :: proc(t: ^testing.T) {
	terrain: LEVEL_TERRAIN
	defer level_terrain_clear(&terrain, context.allocator)
	testing.expect(t, level_terrain_reserve(&terrain, 32, 1.0, 8.0, {0, 0, 0}), "reserve")

	_, index_count, chunk_count := level_build_terrain_mesh(&terrain)
	testing.expect(t, index_count > 0, "the indexed mesh builds")
	testing.expect(t, chunk_count > 0, "the mesh is partitioned into chunks")

	chunk := &LEVEL_TERRAIN_MESH_CHUNKS[0]
	testing.expect(t, chunk.index_count[0] > 0, "LOD 0 is baked")
	testing.expect(t, chunk.index_count[3] > 0, "LOD 3 is baked")
	testing.expect(
		t, chunk.index_count[0] > chunk.index_count[3],
		"a coarser LOD has fewer indices",
	)
}

// Chunk pages must tile the shared mega buffers exactly: contiguous, disjoint
// vertex and index ranges that cover the whole mesh. This is what lets an edit
// re-upload only the changed tiles.
@(test)
test_terrain_mesh_pages_partition :: proc(t: ^testing.T) {
	terrain: LEVEL_TERRAIN
	defer level_terrain_clear(&terrain, context.allocator)
	testing.expect(t, level_terrain_reserve(&terrain, 48, 1.0, 8.0, {0, 0, 0}), "reserve")

	vertex_count, index_count, chunk_count := level_build_terrain_mesh(&terrain)
	testing.expect(t, chunk_count > 1, "more than one page")

	vertex_cursor := u32(0)
	index_cursor := u32(0)
	for ci in 0 ..< chunk_count {
		chunk := &LEVEL_TERRAIN_MESH_CHUNKS[ci]
		testing.expect(t, chunk.vertex_count > 0, "the page has vertices")
		testing.expect(t, chunk.index_span > 0, "the page has indices")
		testing.expect(t, chunk.vertex_base == vertex_cursor, "vertex pages are contiguous")
		testing.expect(t, chunk.index_base == index_cursor, "index pages are contiguous")

		span_sum := u32(0)
		for lod in 0 ..< len(chunk.index_count) do span_sum += chunk.index_count[lod]
		testing.expect(t, chunk.index_span == span_sum, "index_span covers every LOD")
		testing.expect(t, chunk.first_index[0] == chunk.index_base, "LOD 0 starts the page")

		vertex_cursor += chunk.vertex_count
		index_cursor += chunk.index_span
	}
	testing.expect(t, vertex_cursor == u32(vertex_count), "pages cover every vertex")
	testing.expect(t, index_cursor == u32(index_count), "pages cover every index")
}

// Editing a height rebuilds only the tiles whose sampled heights changed. Tiles
// far from the edit keep their cached bytes and page ranges, so the per-page
// upload sees no change for them.
@(test)
test_terrain_mesh_incremental_rebuild :: proc(t: ^testing.T) {
	terrain: LEVEL_TERRAIN
	defer level_terrain_clear(&terrain, context.allocator)
	testing.expect(t, level_terrain_reserve(&terrain, 48, 1.0, 8.0, {0, 0, 0}), "reserve")

	v0, i0, c0 := level_build_terrain_mesh(&terrain)
	testing.expect(t, c0 > 4, "several tiles")

	last := &LEVEL_TERRAIN_MESH_CHUNKS[c0 - 1]
	base := int(last.vertex_base)
	n := int(last.vertex_count)
	saved := make([][3]f32, n, context.allocator)
	defer delete(saved)
	for k in 0 ..< n do saved[k] = LEVEL_TERRAIN_MESH_VERTS[base + k].position

	// Change a height that moves the first tile's first vertex.
	testing.expect(t, level_terrain_set(&terrain, 0, 0, 7), "edit height")
	v1, i1, c1 := level_build_terrain_mesh(&terrain)

	testing.expect(t, v1 == v0 && i1 == i0 && c1 == c0, "the layout is unchanged")
	first := &LEVEL_TERRAIN_MESH_CHUNKS[0]
	testing.expect(t, abs(LEVEL_TERRAIN_MESH_VERTS[int(first.vertex_base)].position[1] - 7) < 1e-4,
		"the edited tile was rebuilt")

	same := true
	for k in 0 ..< n {
		if LEVEL_TERRAIN_MESH_VERTS[base + k].position != saved[k] {
			same = false
			break
		}
	}
	testing.expect(t, same, "the far tile was reused byte-for-byte")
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

// test_terrain_edge_samples gathers the unique (y, z) positions of the vertices
// an LOD references on the plane x = edge_x. Two tiles sharing a border must
// produce the same set from both sides for the LODs to be watertight.
@(private)
test_terrain_edge_samples :: proc(
	chunk_index, lod: int,
	edge_x: f32,
	out: ^[64][2]f32,
) -> int {
	chunk := &LEVEL_TERRAIN_MESH_CHUNKS[chunk_index]
	first := int(chunk.first_index[lod])
	count := int(chunk.index_count[lod])
	n := 0
	for k in 0 ..< count {
		vi := LEVEL_TERRAIN_MESH_INDICES[first + k]
		p := LEVEL_TERRAIN_MESH_VERTS[vi].position
		if abs(p.x - edge_x) > 1e-4 do continue
		dup := false
		for m in 0 ..< n {
			if abs(out[m][0] - p.y) < 1e-4 && abs(out[m][1] - p.z) < 1e-4 {
				dup = true
				break
			}
		}
		if dup do continue
		if n < len(out) {
			out[n] = {p.y, p.z}
			n += 1
		}
	}
	return n
}

// The LOD mesh is watertight: every LOD keeps its perimeter at the shared fine
// border, so adjacent tiles build identical edge vertices and no skirt geometry
// is needed.
@(test)
test_terrain_mesh_is_watertight :: proc(t: ^testing.T) {
	terrain: LEVEL_TERRAIN
	defer level_terrain_clear(&terrain, context.allocator)
	testing.expect(t, level_terrain_reserve(&terrain, 32, 1.0, 8.0, {0, 0, 0}), "reserve")

	vertices, indices, chunk_count := level_build_terrain_mesh(&terrain)
	testing.expect(t, vertices > 0, "the indexed mesh builds")
	testing.expect(t, indices > 0, "the index buffer is filled")

	// The heightfield is flat at y = 0, so any lower vertex would be a skirt.
	for i in 0 ..< vertices {
		testing.expect(t, LEVEL_TERRAIN_MESH_VERTS[i].position.y > -0.5,
			"no skirt geometry below the surface")
	}

	// 32 cells at 16 cells per tile is a 2x2 grid.
	testing.expect_value(t, chunk_count, 4)

	left, right := -1, -1
	for ci in 0 ..< chunk_count {
		if LEVEL_TERRAIN_MESH_CHUNKS[ci].coord == ([2]i32{0, 0}) do left = ci
		if LEVEL_TERRAIN_MESH_CHUNKS[ci].coord == ([2]i32{1, 0}) do right = ci
	}
	if left < 0 || right < 0 {
		testing.fail_now(t, "tile row (0..1, 0) is missing")
	}

	// LOD 0 keeps full detail across the whole tile: a 16x16 quad grid.
	testing.expect_value(t, LEVEL_TERRAIN_MESH_CHUNKS[left].index_count[0], u32(16 * 16 * 6))

	boundary_x := terrain.origin.x + f32(LEVEL_TERRAIN_TILE_CELLS) * terrain.cell_size
	left_edge: [64][2]f32
	right_edge: [64][2]f32
	for lod in 0 ..< len(LEVEL_TERRAIN_MESH_CHUNKS[left].first_index) {
		if LEVEL_TERRAIN_MESH_CHUNKS[left].index_count[lod] == 0 do continue
		n0 := test_terrain_edge_samples(left, lod, boundary_x, &left_edge)
		n1 := test_terrain_edge_samples(right, lod, boundary_x, &right_edge)
		testing.expect(t, n0 > 0, "tile (0,0) has a shared boundary edge")
		testing.expect_value(t, n1, n0)

		matched := true
		for a in 0 ..< n0 {
			found := false
			for b in 0 ..< n1 {
				if abs(left_edge[a][0] - right_edge[b][0]) < 1e-4 &&
				   abs(left_edge[a][1] - right_edge[b][1]) < 1e-4 {
					found = true
					break
				}
			}
			if !found do matched = false
		}
		testing.expect(t, matched, "adjacent tiles share identical edge vertices")
	}
}
