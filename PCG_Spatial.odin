// PCG spatial tiles, node locality declarations and a tile cache used to keep
// preview/runtime point queries local. Tiles are keyed by the same deterministic
// XZ cells as the partitioned bake output so preview, ghost and runtime views
// share one spatial contract.
package BF_Editor_Level

import "core:mem"
import "core:slice"
import mth "../../Core/BF_Math"

LEVEL_PCG_SPATIAL_TILE_SIZE :: f32(16)
LEVEL_PCG_SPATIAL_MAX_REGION_CELLS :: 4096

LEVEL_PCG_NODE_LOCALITY :: enum u8 {
	Global,
	Point_Local,
	Neighborhood_Dependent,
	Stateful,
}

level_pcg_node_locality_name :: proc(locality: LEVEL_PCG_NODE_LOCALITY) -> string {
	switch locality {
	case .Global:                 return "global"
	case .Point_Local:            return "point_local"
	case .Neighborhood_Dependent: return "neighborhood_dependent"
	case .Stateful:               return "stateful"
	}
	return "global"
}

// level_pcg_node_locality_for_type declares how a node type depends on spatial
// neighbourhood or mutable state. Point-local nodes can be evaluated per tile;
// neighborhood nodes need adjacent tiles; global/stateful nodes invalidate the
// whole result when their inputs change.
level_pcg_node_locality_for_type :: proc(type_name: string) -> LEVEL_PCG_NODE_LOCALITY {
	switch type_name {
	case "Terrain Grid", "Spline Points", "Volume Grid", "Level Sockets", "Scatter",
	     "Cluster Scatter", "Surface Sampler", "Mesh to Points", "Splat Layer Route",
	     "To Point Set", "To Object Pipeline", "Splat Mask", "Asset Type",
	     LEVEL_PCG_NAV_MESH_SAMPLER_TYPE, LEVEL_PCG_ENTITY_SPAWNER_TYPE,
	     LEVEL_PCG_SPAWN_ENTITY_TYPE, LEVEL_PCG_STATIC_MESH_SPAWNER_TYPE,
	     LEVEL_PCG_GET_SPLINE_DATA_TYPE, LEVEL_PCG_GET_LANDSCAPE_DATA_TYPE:
		return .Global
	case "Place on Terrain", "Spacing Filter", "Boundary Filter", "Bounds Filter",
	     "Distance Filter", "Merge Points", "Difference", "Intersect", "Splat Filter",
	     LEVEL_PCG_DATA_LAYER_FILTER_TYPE,
	     "Layer Mask", "Texture Mask", "Align to Surface", "Rotate to Normal", "Spline":
		return .Neighborhood_Dependent
	case "For Loop":
		return .Stateful
	case:
		return .Point_Local
	}
}

LEVEL_PCG_SPATIAL_TILE :: struct {
	cell:   LEVEL_PCG_BAKE_PARTITION_CELL,
	bounds: mth.AABB,
	points: [dynamic]int, // indices into the source point slice
}

LEVEL_PCG_SPATIAL_INDEX :: struct {
	cell_size:   f32,
	bounds:      mth.AABB,
	have_bounds: bool,
	point_count: int,
	tiles:       [dynamic]LEVEL_PCG_SPATIAL_TILE,
	lookup:      map[LEVEL_PCG_BAKE_PARTITION_CELL]int,
}

level_pcg_spatial_cell_for_position :: proc(
	position: [3]f32,
	cell_size: f32,
) -> LEVEL_PCG_BAKE_PARTITION_CELL {
	if !(cell_size > 0) do return {}
	return LEVEL_PCG_BAKE_PARTITION_CELL {
		ix = i32(int(floor_f32(position.x / cell_size))),
		iz = i32(int(floor_f32(position.z / cell_size))),
	}
}

level_pcg_spatial_aabb_intersects :: proc(a, b: mth.AABB) -> bool {
	return a.min.x <= b.max.x && a.max.x >= b.min.x &&
	       a.min.y <= b.max.y && a.max.y >= b.min.y &&
	       a.min.z <= b.max.z && a.max.z >= b.min.z
}

@(private)
level_pcg_spatial_sort_cells :: proc(cells: ^[dynamic]LEVEL_PCG_BAKE_PARTITION_CELL) {
	slice.sort_by(cells[:], proc(a, b: LEVEL_PCG_BAKE_PARTITION_CELL) -> bool {
		if a.iz != b.iz do return a.iz < b.iz
		return a.ix < b.ix
	})
}

level_pcg_spatial_index_free :: proc(
	index: ^LEVEL_PCG_SPATIAL_INDEX,
	allocator := context.allocator,
) {
	if index == nil do return
	for &tile in index.tiles {
		if tile.points != nil do delete(tile.points)
	}
	if index.tiles != nil do delete(index.tiles)
	if index.lookup != nil do delete(index.lookup)
	index^ = {}
}

level_pcg_spatial_index_build :: proc(
	points: []LEVEL_PCG_POINT,
	cell_size := LEVEL_PCG_SPATIAL_TILE_SIZE,
	allocator := context.allocator,
) -> (index: LEVEL_PCG_SPATIAL_INDEX) {
	size := cell_size
	if !(size > 0) do size = LEVEL_PCG_SPATIAL_TILE_SIZE
	index.cell_size = size
	index.point_count = len(points)
	if len(points) == 0 do return
	index.tiles = make([dynamic]LEVEL_PCG_SPATIAL_TILE, 0, 8, allocator)
	index.lookup = make(map[LEVEL_PCG_BAKE_PARTITION_CELL]int, 16)

	seen := make(map[LEVEL_PCG_BAKE_PARTITION_CELL]bool, 16)
	defer delete(seen)
	cells := make([dynamic]LEVEL_PCG_BAKE_PARTITION_CELL, 0, 16)
	defer delete(cells)
	for point in points {
		cell := level_pcg_spatial_cell_for_position(point.position, size)
		if !seen[cell] {
			seen[cell] = true
			append(&cells, cell)
		}
	}
	level_pcg_spatial_sort_cells(&cells)
	for cell in cells {
		index.lookup[cell] = len(index.tiles)
		append(&index.tiles, LEVEL_PCG_SPATIAL_TILE {
			cell = cell,
			points = make([dynamic]int, 0, 4, allocator),
		})
	}
	have_bounds := false
	bounds: mth.AABB
	for point, point_index in points {
		cell := level_pcg_spatial_cell_for_position(point.position, size)
		tile_index, found := index.lookup[cell]
		if !found do continue
		tile := &index.tiles[tile_index]
		append(&tile.points, point_index)
		if len(tile.points) == 1 {
			tile.bounds = mth.AABB{min = point.position, max = point.position}
		} else {
			for axis in 0 ..< 3 {
				tile.bounds.min[axis] = min(tile.bounds.min[axis], point.position[axis])
				tile.bounds.max[axis] = max(tile.bounds.max[axis], point.position[axis])
			}
		}
		if !have_bounds {
			bounds = mth.AABB{min = point.position, max = point.position}
			have_bounds = true
		} else {
			for axis in 0 ..< 3 {
				bounds.min[axis] = min(bounds.min[axis], point.position[axis])
				bounds.max[axis] = max(bounds.max[axis], point.position[axis])
			}
		}
	}
	index.bounds = bounds
	index.have_bounds = have_bounds
	return
}

level_pcg_spatial_index_tile :: proc(
	index: ^LEVEL_PCG_SPATIAL_INDEX,
	ix, iz: i32,
) -> (tile: ^LEVEL_PCG_SPATIAL_TILE, tile_index: int) {
	if index == nil do return nil, -1
	found_index, found := index.lookup[LEVEL_PCG_BAKE_PARTITION_CELL{ix, iz}]
	if !found do return nil, -1
	return &index.tiles[found_index], found_index
}

level_pcg_spatial_index_tile_at :: proc(
	index: ^LEVEL_PCG_SPATIAL_INDEX,
	position: [3]f32,
) -> (tile: ^LEVEL_PCG_SPATIAL_TILE, tile_index: int) {
	if index == nil do return nil, -1
	cell := level_pcg_spatial_cell_for_position(position, index.cell_size)
	return level_pcg_spatial_index_tile(index, cell.ix, cell.iz)
}

// level_pcg_spatial_index_query_region collects deterministic point indices for
// every tile intersecting `region` and filters by the exact point positions.
level_pcg_spatial_index_query_region :: proc(
	index: ^LEVEL_PCG_SPATIAL_INDEX,
	points: []LEVEL_PCG_POINT,
	region: mth.AABB,
	out: ^[dynamic]int,
) -> int {
	if index == nil || out == nil || !(index.cell_size > 0) do return 0
	start_len := len(out^)
	start := level_pcg_spatial_cell_for_position(region.min, index.cell_size)
	finish := level_pcg_spatial_cell_for_position(region.max, index.cell_size)
	cell_count := int(finish.ix - start.ix + 1) * int(finish.iz - start.iz + 1)
	if cell_count <= 0 || cell_count > LEVEL_PCG_SPATIAL_MAX_REGION_CELLS {
		for &tile in index.tiles {
			if !level_pcg_spatial_aabb_intersects(tile.bounds, region) do continue
			for point_index in tile.points {
				if point_index < 0 || point_index >= len(points) do continue
				position := points[point_index].position
				if position.x < region.min.x || position.x > region.max.x ||
				   position.y < region.min.y || position.y > region.max.y ||
				   position.z < region.min.z || position.z > region.max.z {
					continue
				}
				append(out, point_index)
			}
		}
	} else {
		for iz := start.iz; iz <= finish.iz; iz += 1 {
			for ix := start.ix; ix <= finish.ix; ix += 1 {
				tile, _ := level_pcg_spatial_index_tile(index, ix, iz)
				if tile == nil || !level_pcg_spatial_aabb_intersects(tile.bounds, region) do continue
				for point_index in tile.points {
					if point_index < 0 || point_index >= len(points) do continue
					position := points[point_index].position
					if position.x < region.min.x || position.x > region.max.x ||
					   position.y < region.min.y || position.y > region.max.y ||
					   position.z < region.min.z || position.z > region.max.z {
						continue
					}
					append(out, point_index)
				}
			}
		}
	}
	slice.sort(out^[start_len:])
	return len(out^)
}

level_pcg_spatial_index_query_radius :: proc(
	index: ^LEVEL_PCG_SPATIAL_INDEX,
	points: []LEVEL_PCG_POINT,
	center: [3]f32,
	radius: f32,
	out: ^[dynamic]int,
) -> int {
	if index == nil || out == nil || !(radius > 0) do return 0
	region := mth.AABB{
		min = {center.x - radius, center.y - radius, center.z - radius},
		max = {center.x + radius, center.y + radius, center.z + radius},
	}
	start_len := len(out^)
	_ = level_pcg_spatial_index_query_region(index, points, region, out)
	limit := radius * radius
	write := start_len
	for read := start_len; read < len(out^); read += 1 {
		point_index := out^[read]
		if point_index < 0 || point_index >= len(points) do continue
		delta := points[point_index].position - center
		if delta.x * delta.x + delta.y * delta.y + delta.z * delta.z <= limit {
			out^[write] = point_index
			write += 1
		}
	}
	resize(out, write)
	return write - start_len
}

@(private)
level_pcg_spatial_index_rebuild_lookup :: proc(index: ^LEVEL_PCG_SPATIAL_INDEX) {
	if index == nil do return
	if index.lookup == nil {
		index.lookup = make(map[LEVEL_PCG_BAKE_PARTITION_CELL]int, max(len(index.tiles), 4))
	} else {
		clear(&index.lookup)
	}
	for &tile, tile_index in index.tiles {
		index.lookup[tile.cell] = tile_index
	}
}

@(private)
level_pcg_spatial_index_remove_cells :: proc(
	index: ^LEVEL_PCG_SPATIAL_INDEX,
	cells: map[LEVEL_PCG_BAKE_PARTITION_CELL]bool,
	allocator: mem.Allocator,
) -> int {
	removed := 0
	for i := len(index.tiles) - 1; i >= 0; i -= 1 {
		if !cells[index.tiles[i].cell] do continue
		if index.tiles[i].points != nil do delete(index.tiles[i].points)
		ordered_remove(&index.tiles, i)
		removed += 1
	}
	if removed > 0 {
		level_pcg_spatial_index_rebuild_lookup(index)
	}
	return removed
}

@(private)
level_pcg_spatial_index_recompute_bounds :: proc(index: ^LEVEL_PCG_SPATIAL_INDEX, points: []LEVEL_PCG_POINT) {
	if index == nil do return
	have_bounds := false
	bounds: mth.AABB
	for &tile in index.tiles {
		for point_index in tile.points {
			if point_index < 0 || point_index >= len(points) do continue
			position := points[point_index].position
			if !have_bounds {
				bounds = mth.AABB{min = position, max = position}
				have_bounds = true
			} else {
				for axis in 0 ..< 3 {
					bounds.min[axis] = min(bounds.min[axis], position[axis])
					bounds.max[axis] = max(bounds.max[axis], position[axis])
				}
			}
		}
	}
	index.bounds = bounds
	index.have_bounds = have_bounds
	index.point_count = len(points)
}

// Tile cache -----------------------------------------------------------------------

LEVEL_PCG_TILE_CACHE :: struct {
	cell_size:   f32,
	source_hash: u64,
	valid:       bool,
	index:       LEVEL_PCG_SPATIAL_INDEX,
}

level_pcg_tile_cache_free :: proc(cache: ^LEVEL_PCG_TILE_CACHE, allocator := context.allocator) {
	if cache == nil do return
	level_pcg_spatial_index_free(&cache.index, allocator)
	cache^ = {}
}

// level_pcg_tile_cache_update rebuilds the cache only when the cell size or
// source hash changed.
level_pcg_tile_cache_update :: proc(
	cache: ^LEVEL_PCG_TILE_CACHE,
	points: []LEVEL_PCG_POINT,
	source_hash: u64,
	cell_size := LEVEL_PCG_SPATIAL_TILE_SIZE,
	allocator := context.allocator,
) -> (rebuilt: bool) {
	if cache == nil do return false
	size := cell_size
	if !(size > 0) do size = LEVEL_PCG_SPATIAL_TILE_SIZE
	if cache.valid && cache.source_hash == source_hash && cache.cell_size == size {
		return false
	}
	level_pcg_spatial_index_free(&cache.index, allocator)
	cache.index = level_pcg_spatial_index_build(points, size, allocator)
	cache.cell_size = size
	cache.source_hash = source_hash
	cache.valid = true
	return true
}

// level_pcg_tile_cache_sync_region rebuilds only the tiles intersecting
// `region` while leaving cached tiles outside the edit untouched.
level_pcg_tile_cache_sync_region :: proc(
	cache: ^LEVEL_PCG_TILE_CACHE,
	points: []LEVEL_PCG_POINT,
	region: mth.AABB,
	source_hash: u64,
	allocator := context.allocator,
) -> (rebuilt_tiles: int) {
	if cache == nil do return 0
	size := cache.cell_size
	if !(size > 0) do size = LEVEL_PCG_SPATIAL_TILE_SIZE
	if !cache.valid || cache.cell_size != size {
		_ = level_pcg_tile_cache_update(cache, points, source_hash, size, allocator)
		return len(cache.index.tiles)
	}
	if cache.index.tiles == nil do cache.index.tiles = make([dynamic]LEVEL_PCG_SPATIAL_TILE, 0, 8, allocator)
	if cache.index.lookup == nil {
		cache.index.lookup = make(map[LEVEL_PCG_BAKE_PARTITION_CELL]int, 16)
	}
	start := level_pcg_spatial_cell_for_position(region.min, size)
	finish := level_pcg_spatial_cell_for_position(region.max, size)
	cell_count := int(finish.ix - start.ix + 1) * int(finish.iz - start.iz + 1)
	if cell_count <= 0 || cell_count > LEVEL_PCG_SPATIAL_MAX_REGION_CELLS {
		_ = level_pcg_tile_cache_update(cache, points, source_hash, size, allocator)
		return len(cache.index.tiles)
	}
	affected := make(map[LEVEL_PCG_BAKE_PARTITION_CELL]bool, cell_count)
	defer delete(affected)
	for iz := start.iz; iz <= finish.iz; iz += 1 {
		for ix := start.ix; ix <= finish.ix; ix += 1 {
			affected[LEVEL_PCG_BAKE_PARTITION_CELL{ix, iz}] = true
		}
	}
	_ = level_pcg_spatial_index_remove_cells(&cache.index, affected, allocator)

	cells := make([dynamic]LEVEL_PCG_BAKE_PARTITION_CELL, 0, cell_count)
	defer delete(cells)
	seen := make(map[LEVEL_PCG_BAKE_PARTITION_CELL]bool, cell_count)
	defer delete(seen)
	for point in points {
		cell := level_pcg_spatial_cell_for_position(point.position, size)
		if !affected[cell] do continue
		if !seen[cell] {
			seen[cell] = true
			append(&cells, cell)
		}
	}
	level_pcg_spatial_sort_cells(&cells)
	new_tiles := make([dynamic]LEVEL_PCG_SPATIAL_TILE, 0, len(cells), allocator)
	defer delete(new_tiles)
	for cell in cells {
		append(&new_tiles, LEVEL_PCG_SPATIAL_TILE {
			cell = cell,
			points = make([dynamic]int, 0, 4, allocator),
		})
	}
	lookup := make(map[LEVEL_PCG_BAKE_PARTITION_CELL]int, len(cells))
	defer delete(lookup)
	for cell, tile_index in cells do lookup[cell] = tile_index
	for point, point_index in points {
		cell := level_pcg_spatial_cell_for_position(point.position, size)
		if !affected[cell] do continue
		tile_index, found := lookup[cell]
		if !found do continue
		tile := &new_tiles[tile_index]
		append(&tile.points, point_index)
		if len(tile.points) == 1 {
			tile.bounds = mth.AABB{min = point.position, max = point.position}
		} else {
			for axis in 0 ..< 3 {
				tile.bounds.min[axis] = min(tile.bounds.min[axis], point.position[axis])
				tile.bounds.max[axis] = max(tile.bounds.max[axis], point.position[axis])
			}
		}
	}
	for &tile in new_tiles {
		cache.index.lookup[tile.cell] = len(cache.index.tiles)
		append(&cache.index.tiles, tile)
	}
	clear(&new_tiles)
	cache.index.cell_size = size
	cache.index.point_count = len(points)
	level_pcg_spatial_index_recompute_bounds(&cache.index, points)
	cache.cell_size = size
	cache.source_hash = source_hash
	cache.valid = true
	return len(cells)
}
