// Build-time navigation grid bake: samples the active terrain heightfield on a
// fixed nav grid, marks cells walkable by slope limit and blocks cells covered
// by visible brush obstacles. The runtime nav module builds its own grid; this
// bake is the deterministic shipped artifact.
package BF_Editor_Level

import "core:math"
import "core:mem"

import Core "../../Core"
import formats "../../Shared/Asset_Formats"

@(private)
LEVEL_BUILD_NAV_MAX_CELLS :: 4_000_000

@(private)
LEVEL_NAV_OBSTACLE :: struct {
	min: [3]f32,
	max: [3]f32,
}

@(private)
level_nav_obstacle_from_brush :: proc(
	brush: ^LEVEL_BRUSH,
	out: ^[dynamic]LEVEL_NAV_OBSTACLE,
	allocator: mem.Allocator,
) -> bool {
	topology, topo_error := level_brush_topology(brush, allocator)
	if topo_error != .None do return false
	defer level_brush_topology_free(&topology)
	if len(topology.vertices) == 0 do return false

	min_v := topology.vertices[0]
	max_v := topology.vertices[0]
	for vertex in topology.vertices {
		for axis in 0 ..< 3 {
			min_v[axis] = min(min_v[axis], vertex[axis])
			max_v[axis] = max(max_v[axis], vertex[axis])
		}
	}
	append(out, LEVEL_NAV_OBSTACLE{min = min_v, max = max_v})
	return true
}

@(private)
level_nav_collect_obstacle :: proc(
	brush: ^LEVEL_BRUSH,
	out: ^[dynamic]LEVEL_NAV_OBSTACLE,
	allocator: mem.Allocator,
) -> bool {
	if level_brush_kind_is_mesh_primitive(brush.kind) {
		lo, hi, ok := level_brush_mesh_primitive_world_bounds(brush, allocator)
		if !ok do return false
		append(out, LEVEL_NAV_OBSTACLE{min = lo, max = hi})
		return true
	}
	if brush.kind == .Stairs {
		boxes := level_brush_stairs_boxes(brush, allocator)
		defer delete(boxes, allocator)
		for &box in boxes {
			if !level_nav_obstacle_from_brush(&box, out, allocator) do return false
		}
		return true
	}
	return level_nav_obstacle_from_brush(brush, out, allocator)
}

@(private)
level_nav_cell_blocked :: proc(
	obstacles: []LEVEL_NAV_OBSTACLE,
	center_x, center_z, height: f32,
	half: f32,
	filter: Core.Nav_Query_Filter,
) -> bool {
	pad := filter.agent_radius
	for obstacle in obstacles {
		if center_x + half < obstacle.min[0] - pad || center_x - half > obstacle.max[0] + pad {
			continue
		}
		if center_z + half < obstacle.min[2] - pad || center_z - half > obstacle.max[2] + pad {
			continue
		}
		if obstacle.max[1] > height + filter.step_height &&
		   obstacle.min[1] < height + filter.agent_height {
			return true
		}
	}
	return false
}

// level_nav_bake builds the deterministic grid for `terrain`. A missing or
// tiled terrain returns nil cells and no error so the build can skip the nav
// artifact. `brushes` must already be filtered to authored-visible brushes.
level_nav_bake :: proc(
	terrain: ^LEVEL_TERRAIN,
	brushes: []LEVEL_BRUSH,
	allocator := context.allocator,
) -> (header: formats.BNAV_Header, cells: []formats.BNAV_Cell, error_message: string) {
	if terrain == nil || terrain.cells == 0 || terrain.heights == nil || terrain.source_tiled {
		return {}, nil, ""
	}
	if !(terrain.cell_size > 0) {
		return {}, nil, "nav bake: terrain cell size is invalid"
	}
	extent := f32(terrain.cells) * terrain.cell_size
	if !(extent > 0) {
		return {}, nil, "nav bake: terrain extent is invalid"
	}

	filter := Core.nav_query_filter_normalized({})
	nav_cell := Core.NAV_DEFAULT_CELL_SIZE
	dim := int(math.ceil(f64(extent / nav_cell)))
	if dim < 1 do dim = 1
	if u64(dim) * u64(dim) > u64(LEVEL_BUILD_NAV_MAX_CELLS) {
		return {}, nil, "nav bake: grid exceeds the cell budget"
	}

	obstacles := make([dynamic]LEVEL_NAV_OBSTACLE, 0, len(brushes), allocator)
	defer delete(obstacles)
	for &brush in brushes {
		if brush.hidden do continue
		if !level_layer_object_visible(brush.id) do continue
		if !level_nav_collect_obstacle(&brush, &obstacles, allocator) {
			return {}, nil, "nav bake: primitive obstacle geometry is invalid"
		}
	}

	cell_count := dim * dim
	cells = make([]formats.BNAV_Cell, cell_count, allocator)
	max_slope := f32(math.tan(f64(filter.walkable_slope)))
	half := nav_cell * 0.5
	walkable_count := u32(0)
	for gz in 0 ..< dim {
		for gx in 0 ..< dim {
			index := gz * dim + gx
			center_x := terrain.origin[0] + (f32(gx) + 0.5) * nav_cell
			center_z := terrain.origin[2] + (f32(gz) + 0.5) * nav_cell
			height, ok := level_terrain_height_at(terrain, center_x, center_z)
			if !ok || height != height {
				cells[index] = formats.BNAV_Cell{height = terrain.origin[1]}
				continue
			}

			height_x, ok_x := level_terrain_height_at(terrain, center_x + half, center_z)
			if !ok_x do height_x = height
			height_z, ok_z := level_terrain_height_at(terrain, center_x, center_z + half)
			if !ok_z do height_z = height
			slope_x := (height_x - height) / half
			slope_z := (height_z - height) / half
			slope := f32(math.sqrt(f64(slope_x * slope_x + slope_z * slope_z)))

			walkable := slope <= max_slope
			if walkable && level_nav_cell_blocked(
				obstacles[:], center_x, center_z, height, half, filter,
			) {
				walkable = false
			}
			flags := walkable ? formats.BNAV_CELL_FLAG_WALKABLE : u32(0)
			if walkable do walkable_count += 1
			cells[index] = formats.BNAV_Cell{height = height, flags = flags}
		}
	}
	if len(cells) == 0 {
		delete(cells, allocator)
		return {}, nil, "nav bake: grid is empty"
	}

	header = formats.BNAV_Header {
		origin = terrain.origin,
		terrain_cells = terrain.cells,
		terrain_cell_size = terrain.cell_size,
		cell_size = nav_cell,
		grid_width = u32(dim),
		grid_height = u32(dim),
		agent_radius = filter.agent_radius,
		agent_height = filter.agent_height,
		walkable_slope = filter.walkable_slope,
		step_height = filter.step_height,
		walkable_count = walkable_count,
		cell_count = u32(len(cells)),
	}
	return header, cells, ""
}
