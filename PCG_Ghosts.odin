// PCG preview ghosts: bounds envelopes, sampler spacing guides and the applied
// output ghost (with splat/pipeline tints, clipping and rejected marks). Ghost
// buffers are transient runtime state assembled from the last preview and are
// never written into committed entities or the level document.
package BF_Editor_Level

import "core:fmt"
import "core:math"
import "core:strings"
import "core:time"
import Core "../../Core"
import CoreEditor "../../Core/Editor"
import EditorJob "../../Core/Editor_Job"

LEVEL_PCG_GHOST_DEBOUNCE_MS :: 120
LEVEL_PCG_GHOST_LINE_CAP :: 8192
LEVEL_PCG_GHOST_MESH_CAP :: 12288
LEVEL_PCG_GHOST_APPLIED_POINT_BUDGET :: 512
LEVEL_PCG_GHOST_EXCLUDED_POINT_BUDGET :: 192
LEVEL_PCG_GHOST_SPACING_ITEM_BUDGET :: 256
LEVEL_PCG_GHOST_GRID_AXIS_LIMIT :: 64
LEVEL_PCG_GHOST_DENSITY_AXIS :: 8
LEVEL_PCG_GHOST_DENSITY_CELL_BUDGET :: 256

LEVEL_PCG_GHOST_COUNT :: struct {
	pipeline: u16,
	layer:    u8,
	count:    int,
}

LEVEL_PCG_GHOST_VARIANT :: struct {
	slot:  u32,
	count: int,
}

LEVEL_PCG_GHOST_STATS :: struct {
	points_total:     int,
	points_shown:     int,
	points_clipped:   int,
	points_excluded:  int,
	rejected_total:   int,
	rejected_shown:   int,
	spacing_total:    int,
	spacing_shown:    int,
	sampler_hints:    int,
	density_cells:    int,
	density_shown:    int,
	density_max:      f32,
	variation_varied: int,
	variation_verified: int,
	variation_unverified: int,
	spatial_tiles:    int,
	budget_truncated: bool,
	counts:           [dynamic]LEVEL_PCG_GHOST_COUNT,   // owned
	variants:         [dynamic]LEVEL_PCG_GHOST_VARIANT, // owned
}

LEVEL_PCG_GHOST :: struct {
	bounds_id:     CoreEditor.Level_Object_ID,
	bounds_lines:  [dynamic]Core.Overlay_Line_Vertex,
	spacing_lines: [dynamic]Core.Overlay_Line_Vertex,
	density_lines: [dynamic]Core.Overlay_Line_Vertex,
	applied_lines: [dynamic]Core.Overlay_Line_Vertex,
	applied_mesh:  [dynamic]Core.Overlay_Line_Vertex,
	stats:         LEVEL_PCG_GHOST_STATS,
	source_hash:   u64,
	stale:         bool,
	dragging:      bool,
	have_preview:  bool,
}

LEVEL_PCG_GHOST_DIRTY :: struct {
	id: CoreEditor.Level_Object_ID,
	at: time.Tick,
}

@(private)
LEVEL_PCG_GHOST_PALETTE := [?][4]f32{
	{0.35, 0.85, 0.45, 1},
	{0.95, 0.65, 0.25, 1},
	{0.35, 0.65, 0.95, 1},
	{0.85, 0.35, 0.85, 1},
	{0.95, 0.90, 0.35, 1},
	{0.35, 0.90, 0.85, 1},
	{0.95, 0.45, 0.45, 1},
	{0.65, 0.80, 0.35, 1},
	{0.65, 0.45, 0.95, 1},
	{0.90, 0.55, 0.75, 1},
	{0.45, 0.55, 0.35, 1},
	{0.55, 0.75, 0.55, 1},
}

// level_pcg_ghost_colour maps a pipeline/layer pair to a deterministic bright
// overlay tint so ghosts of different pipelines or splat layers stay distinct.
level_pcg_ghost_colour :: proc(pipeline: u16, layer: u8) -> [4]f32 {
	index := (int(pipeline) * 5 + int(layer)) % len(LEVEL_PCG_GHOST_PALETTE)
	if index < 0 do index += len(LEVEL_PCG_GHOST_PALETTE)
	return LEVEL_PCG_GHOST_PALETTE[index]
}

@(private)
level_pcg_ghost_line :: proc(
	lines: ^[dynamic]Core.Overlay_Line_Vertex,
	a, b: [3]f32,
	color: [4]f32,
	cap: int,
) -> bool {
	if len(lines) + 2 > cap do return false
	append(lines, Core.Overlay_Line_Vertex{position = a, color = color})
	append(lines, Core.Overlay_Line_Vertex{position = b, color = color})
	return true
}

@(private)
level_pcg_ghost_triangle :: proc(
	mesh: ^[dynamic]Core.Overlay_Line_Vertex,
	a, b, c: [3]f32,
	color: [4]f32,
	cap: int,
) -> bool {
	if len(mesh) + 3 > cap do return false
	append(mesh, Core.Overlay_Line_Vertex{position = a, color = color})
	append(mesh, Core.Overlay_Line_Vertex{position = b, color = color})
	append(mesh, Core.Overlay_Line_Vertex{position = c, color = color})
	return true
}

@(private)
level_pcg_ghost_rotate :: proc(q: quaternion128, v: [3]f32) -> [3]f32 {
	norm := abs(q.w) + abs(q.x) + abs(q.y) + abs(q.z)
	if norm <= 1e-5 do return v
	return brush_quat_rotate(level_brush_quat_normalize(q), v)
}

@(private)
level_pcg_ghost_transform_local :: proc(
	transform: Core.Map_DB_Transform,
	local: [3]f32,
) -> [3]f32 {
	scale := transform.scale
	if !level_pcg_bounds_scale_valid(scale) do scale = {1, 1, 1}
	scaled := [3]f32{local.x * scale.x, local.y * scale.y, local.z * scale.z}
	return transform.position + level_pcg_ghost_rotate(transform.rotation, scaled)
}

@(private)
level_pcg_ghost_box_lines :: proc(
	lines: ^[dynamic]Core.Overlay_Line_Vertex,
	lo, hi: [3]f32,
	color: [4]f32,
	cap: int,
) -> int {
	corners := [8][3]f32{
		{lo.x, lo.y, lo.z}, {hi.x, lo.y, lo.z}, {lo.x, lo.y, hi.z}, {hi.x, lo.y, hi.z},
		{lo.x, hi.y, lo.z}, {hi.x, hi.y, lo.z}, {lo.x, hi.y, hi.z}, {hi.x, hi.y, hi.z},
	}
	edges := [12][2]int{
		{0, 1}, {0, 2}, {1, 3}, {2, 3},
		{4, 5}, {4, 6}, {5, 7}, {6, 7},
		{0, 4}, {1, 5}, {2, 6}, {3, 7},
	}
	drawn := 0
	for edge in edges {
		if level_pcg_ghost_line(lines, corners[edge[0]], corners[edge[1]], color, cap) {
			drawn += 1
		}
	}
	return drawn
}


@(private)
level_pcg_ghost_circle_lines :: proc(
	lines: ^[dynamic]Core.Overlay_Line_Vertex,
	center, axis_a, axis_b: [3]f32,
	radius: f32,
	segments: int,
	color: [4]f32,
	cap: int,
) -> bool {
	if len(lines) + segments * 2 > cap do return false
	previous: [3]f32
	first: [3]f32
	for i in 0 ..< segments {
		angle := f32(f64(i) / f64(segments) * 2 * math.PI)
		offset := axis_a * (f32(math.cos(f64(angle))) * radius) +
			axis_b * (f32(math.sin(f64(angle))) * radius)
		point := center + offset
		if i == 0 {
			first = point
		} else {
			append(lines, Core.Overlay_Line_Vertex{position = previous, color = color})
			append(lines, Core.Overlay_Line_Vertex{position = point, color = color})
		}
		previous = point
	}
	append(lines, Core.Overlay_Line_Vertex{position = previous, color = color})
	append(lines, Core.Overlay_Line_Vertex{position = first, color = color})
	return true
}

@(private)
level_pcg_ghost_build_bounds :: proc(
	ghost: ^LEVEL_PCG_GHOST,
	record: ^LEVEL_PCG_GENERATOR,
	color: [4]f32,
) {
	lines := &ghost.bounds_lines
	cap := LEVEL_PCG_GHOST_LINE_CAP
	switch record.shape {
	case .Box:
		if level_pcg_bounds_uses_transform(record) {
			local := level_pcg_bounds_shape_local_aabb(record)
			corners := [8][3]f32{
				{local.min.x, local.min.y, local.min.z}, {local.max.x, local.min.y, local.min.z},
				{local.min.x, local.min.y, local.max.z}, {local.max.x, local.min.y, local.max.z},
				{local.min.x, local.max.y, local.min.z}, {local.max.x, local.max.y, local.min.z},
				{local.min.x, local.max.y, local.max.z}, {local.max.x, local.max.y, local.max.z},
			}
			world: [8][3]f32
			for corner, i in corners {
				world[i] = level_pcg_ghost_transform_local(record.transform, corner)
			}
			edges := [12][2]int{
				{0, 1}, {0, 2}, {1, 3}, {2, 3},
				{4, 5}, {4, 6}, {5, 7}, {6, 7},
				{0, 4}, {1, 5}, {2, 6}, {3, 7},
			}
			for edge in edges do level_pcg_ghost_line(lines, world[edge[0]], world[edge[1]], color, cap)
		} else {
			level_pcg_ghost_box_lines(lines, record.bounds.min, record.bounds.max, color, cap)
		}
	case .Sphere:
		local := level_pcg_bounds_shape_local_aabb(record)
		center := [3]f32{
			(local.min.x + local.max.x) * 0.5,
			(local.min.y + local.max.y) * 0.5,
			(local.min.z + local.max.z) * 0.5,
		}
		radius := record.shape_params[0]
		if !(radius > 0) {
			radius = max(max(local.max.x - local.min.x, local.max.y - local.min.y), local.max.z - local.min.z) * 0.5
		}
		if radius > 0 {
			segments := 20
			axes := [3][2][3]f32{
				{{1, 0, 0}, {0, 1, 0}},
				{{1, 0, 0}, {0, 0, 1}},
				{{0, 0, 1}, {0, 1, 0}},
			}
			for axis in axes {
				previous: [3]f32
				first: [3]f32
				for i in 0 ..< segments {
					angle := f32(f64(i) / f64(segments) * 2 * math.PI)
					offset := axis[0] * (f32(math.cos(f64(angle))) * radius) +
						axis[1] * (f32(math.sin(f64(angle))) * radius)
					point := level_pcg_ghost_transform_local(record.transform, center + offset)
					if i == 0 {
						first = point
					} else {
						level_pcg_ghost_line(lines, previous, point, color, cap)
					}
					previous = point
				}
				level_pcg_ghost_line(lines, previous, first, color, cap)
			}
		}
	case .Capsule:
		local := level_pcg_bounds_shape_local_aabb(record)
		center := [3]f32{
			(local.min.x + local.max.x) * 0.5,
			(local.min.y + local.max.y) * 0.5,
			(local.min.z + local.max.z) * 0.5,
		}
		radius := record.shape_params[0]
		if !(radius > 0) do radius = max(local.max.x - local.min.x, local.max.z - local.min.z) * 0.5
		half_height := record.shape_params[1]
		if !(half_height > 0) do half_height = (local.max.y - local.min.y) * 0.5
		if radius > 0 && half_height > 0 {
			segments := 16
			for sign in ([2]f32{-1, 1}) {
				center_y := center.y + sign * half_height
				previous: [3]f32
				first: [3]f32
				for i in 0 ..< segments {
					angle := f32(f64(i) / f64(segments) * 2 * math.PI)
					local_point := [3]f32{
						center.x + f32(math.cos(f64(angle))) * radius,
						center_y,
						center.z + f32(math.sin(f64(angle))) * radius,
					}
					point := level_pcg_ghost_transform_local(record.transform, local_point)
					if i == 0 {
						first = point
					} else {
						level_pcg_ghost_line(lines, previous, point, color, cap)
					}
					previous = point
				}
				level_pcg_ghost_line(lines, previous, first, color, cap)
			}
			for side in ([4][2]f32{{-1, -1}, {1, -1}, {-1, 1}, {1, 1}}) {
				top := level_pcg_ghost_transform_local(record.transform, {
					center.x + side[0] * radius,
					center.y + half_height,
					center.z + side[1] * radius,
				})
				bottom := level_pcg_ghost_transform_local(record.transform, {
					center.x + side[0] * radius,
					center.y - half_height,
					center.z + side[1] * radius,
				})
				level_pcg_ghost_line(lines, top, bottom, color, cap)
			}
		}
	case .Spline:
		if spline_id := level_pcg_generator_input_spline_id(record);
		   spline_id != CoreEditor.LEVEL_OBJECT_ID_INVALID {
			if spline_index := level_spline_index_by_id(spline_id); spline_index >= 0 {
				spline := &LEVEL_DOC_VALUE.splines[spline_index]
				if len(spline.points) >= 2 {
					segments := 24
					previous: [3]f32
					for i in 0 ..< segments {
						t := f32(i) / f32(segments - 1)
						if spline.closed && i == segments - 1 do t = 0
						sample := level_spline_sample_at(spline, t)
						if i > 0 {
							level_pcg_ghost_line(lines, previous, sample.position, color, cap)
						}
						previous = sample.position
					}
				}
			}
		}
		if bounds, ok := level_pcg_bounds_spline_aabb(record); ok {
			level_pcg_ghost_box_lines(lines, bounds.min, bounds.max, color, cap)
		}
	case .Terrain_Region:
		if bounds, ok := level_pcg_bounds_terrain_aabb(record); ok {
			level_pcg_ghost_box_lines(lines, bounds.min, bounds.max, color, cap)
		}
	}
}

@(private)
level_pcg_ghost_build_spacing :: proc(
	ghost: ^LEVEL_PCG_GHOST,
	record: ^LEVEL_PCG_GENERATOR,
	preview: ^LEVEL_PCG_PREVIEW,
) {
	if preview == nil do return
	lines := &ghost.spacing_lines
	line_cap := LEVEL_PCG_GHOST_LINE_CAP
	items := 0
	item_budget := LEVEL_PCG_GHOST_SPACING_ITEM_BUDGET
	ghost.stats.sampler_hints = len(preview.samplers)
	for hint in preview.samplers {
		if items >= item_budget {
			ghost.stats.budget_truncated = true
			break
		}
		color := level_pcg_ghost_colour(u16(hint.node_index & 0x7FFF), 0x80)
		switch hint.kind {
		case .Grid:
			bounds := hint.bounds
			if record.have_bounds && level_pcg_bounds_local_valid(record.bounds) {
				bounds = record.bounds
			}
			if !level_pcg_bounds_local_valid(bounds) do continue
			spacing := max(hint.spacing, 0.01)
			extent_x := bounds.max.x - bounds.min.x
			extent_z := bounds.max.z - bounds.min.z
			nx := min(int(math.floor(extent_x / spacing)) + 1, LEVEL_PCG_GHOST_GRID_AXIS_LIMIT)
			nz := min(int(math.floor(extent_z / spacing)) + 1, LEVEL_PCG_GHOST_GRID_AXIS_LIMIT)
			if nx < 1 do nx = 1
			if nz < 1 do nz = 1
			ghost.stats.spacing_total += nx + nz
			y := bounds.min.y
			for ix in 0 ..< nx {
				if items >= item_budget do break
				x := bounds.min.x + f32(ix) * spacing
				if x > bounds.max.x + 1e-4 do break
				if !level_pcg_ghost_line(lines, {x, y, bounds.min.z}, {x, y, bounds.max.z}, color, line_cap) {
					ghost.stats.budget_truncated = true
					return
				}
				items += 1
				ghost.stats.spacing_shown += 1
			}
			for iz in 0 ..< nz {
				if items >= item_budget do break
				z := bounds.min.z + f32(iz) * spacing
				if z > bounds.max.z + 1e-4 do break
				if !level_pcg_ghost_line(lines, {bounds.min.x, y, z}, {bounds.max.x, y, z}, color, line_cap) {
					ghost.stats.budget_truncated = true
					return
				}
				items += 1
				ghost.stats.spacing_shown += 1
			}
		case .Scatter, .Discs:
			if !(hint.spacing > 0) || len(preview.points) == 0 do continue
			radius := hint.spacing * 0.5
			ghost.stats.spacing_total += len(preview.points)
			for point in preview.points {
				if items >= item_budget {
					ghost.stats.budget_truncated = true
					break
				}
				if len(lines) + 24 > line_cap {
					ghost.stats.budget_truncated = true
					return
				}
				if !level_pcg_ghost_circle_lines(
					lines, point.position, {1, 0, 0}, {0, 0, 1}, radius, 12, color, line_cap,
				) {
					ghost.stats.budget_truncated = true
					return
				}
				items += 1
				ghost.stats.spacing_shown += 1
			}
		case .Spline:
			spline_id := level_pcg_generator_input_spline_id(record)
			if spline_id == CoreEditor.LEVEL_OBJECT_ID_INVALID do continue
			spline_index := level_spline_index_by_id(spline_id)
			if spline_index < 0 do continue
			spline := &LEVEL_DOC_VALUE.splines[spline_index]
			if len(spline.points) < 2 do continue
			spacing := max(hint.spacing, 0.01)
			length := level_spline_length(spline)
			count := min(int(math.floor(length / spacing)) + 1, LEVEL_PCG_GHOST_GRID_AXIS_LIMIT)
			if spline.closed && count > 1 do count -= 1
			if count < 1 do count = 1
			ghost.stats.spacing_total += count
			for i in 0 ..< count {
				if items >= item_budget {
					ghost.stats.budget_truncated = true
					break
				}
				t := f32(0)
				if count > 1 {
					t = spline.closed ? f32(i) / f32(count) : f32(i) / f32(count - 1)
				}
				sample := level_spline_sample_at(spline, t)
				size := f32(0.4)
				ok := level_pcg_ghost_line(
					lines, sample.position - sample.normal * size,
					sample.position + sample.normal * size, color, line_cap,
				)
				if ok {
					ok = level_pcg_ghost_line(
						lines, sample.position - sample.binormal * size,
						sample.position + sample.binormal * size, color, line_cap,
					)
				}
				if ok {
					ok = level_pcg_ghost_line(
						lines, sample.position - sample.tangent * size,
						sample.position + sample.tangent * size, color, line_cap,
					)
				}
				if !ok {
					ghost.stats.budget_truncated = true
					return
				}
				items += 1
				ghost.stats.spacing_shown += 1
			}
		}
	}
}

@(private)
level_pcg_ghost_point_in_bounds :: proc(
	record: ^LEVEL_PCG_GENERATOR,
	position: [3]f32,
) -> bool {
	if record == nil do return true
	bounds := record.bounds
	if level_pcg_bounds_uses_transform(record) do bounds = level_pcg_bounds_world_aabb(record)
	if !level_pcg_bounds_local_valid(bounds) do return true
	return position.x >= bounds.min.x && position.x <= bounds.max.x &&
	       position.y >= bounds.min.y && position.y <= bounds.max.y &&
	       position.z >= bounds.min.z && position.z <= bounds.max.z
}

@(private)
level_pcg_ghost_stats_count :: proc(
	stats: ^LEVEL_PCG_GHOST_STATS,
	pipeline: u16,
	layer: u8,
) {
	if stats.counts == nil {
		stats.counts = make([dynamic]LEVEL_PCG_GHOST_COUNT, 0, 4, EXT.allocator)
	}
	for &entry in stats.counts {
		if entry.pipeline == pipeline && entry.layer == layer {
			entry.count += 1
			return
		}
	}
	append(&stats.counts, LEVEL_PCG_GHOST_COUNT{pipeline = pipeline, layer = layer, count = 1})
}

@(private)
level_pcg_ghost_stats_variant :: proc(stats: ^LEVEL_PCG_GHOST_STATS, slot: u32) {
	if stats.variants == nil {
		stats.variants = make([dynamic]LEVEL_PCG_GHOST_VARIANT, 0, 4, EXT.allocator)
	}
	for &entry in stats.variants {
		if entry.slot == slot {
			entry.count += 1
			return
		}
	}
	append(&stats.variants, LEVEL_PCG_GHOST_VARIANT{slot = slot, count = 1})
}

@(private)
level_pcg_ghost_variant_colour :: proc(slot: u32, base: [4]f32) -> [4]f32 {
	if slot == 0 do return base
	alt := LEVEL_PCG_GHOST_PALETTE[int(slot * 3 + 1) % len(LEVEL_PCG_GHOST_PALETTE)]
	return {
		base.r * 0.55 + alt.r * 0.45,
		base.g * 0.55 + alt.g * 0.45,
		base.b * 0.55 + alt.b * 0.45,
		base.a,
	}
}

@(private)
level_pcg_ghost_draw_marker :: proc(
	lines: ^[dynamic]Core.Overlay_Line_Vertex,
	mesh: ^[dynamic]Core.Overlay_Line_Vertex,
	point: LEVEL_PCG_POINT,
	color: [4]f32,
) -> bool {
	if len(lines) + 6 > LEVEL_PCG_GHOST_LINE_CAP do return false
	if len(mesh) + 24 > LEVEL_PCG_GHOST_MESH_CAP do return false
	scale := max(max(point.scale.x, point.scale.y), point.scale.z)
	if !(scale > 0) do scale = 1
	size := clamp(scale, 0.25, 4) * 0.35
	position := point.position
	ax := level_pcg_ghost_rotate(point.rotation, {1, 0, 0}) * size
	ay := level_pcg_ghost_rotate(point.rotation, {0, 1, 0}) * size
	az := level_pcg_ghost_rotate(point.rotation, {0, 0, 1}) * size
	append(lines, Core.Overlay_Line_Vertex{position = position - ax, color = color})
	append(lines, Core.Overlay_Line_Vertex{position = position + ax, color = color})
	append(lines, Core.Overlay_Line_Vertex{position = position - ay, color = color})
	append(lines, Core.Overlay_Line_Vertex{position = position + ay * 1.5, color = color})
	append(lines, Core.Overlay_Line_Vertex{position = position - az, color = color})
	append(lines, Core.Overlay_Line_Vertex{position = position + az, color = color})
	top := position + ay * 1.5
	bottom := position - ay * 0.5
	equator := [4][3]f32{
		position + ax,
		position + az,
		position - ax,
		position - az,
	}
	for i in 0 ..< 4 {
		a := equator[i]
		b := equator[(i + 1) % 4]
		level_pcg_ghost_triangle(mesh, top, a, b, color, LEVEL_PCG_GHOST_MESH_CAP)
		level_pcg_ghost_triangle(mesh, bottom, b, a, color, LEVEL_PCG_GHOST_MESH_CAP)
	}
	return true
}

@(private)
level_pcg_ghost_draw_cross :: proc(
	lines: ^[dynamic]Core.Overlay_Line_Vertex,
	position: [3]f32,
	size: f32,
	color: [4]f32,
) -> bool {
	if len(lines) + 6 > LEVEL_PCG_GHOST_LINE_CAP do return false
	append(lines, Core.Overlay_Line_Vertex{position = position - {size, 0, 0}, color = color})
	append(lines, Core.Overlay_Line_Vertex{position = position + {size, 0, 0}, color = color})
	append(lines, Core.Overlay_Line_Vertex{position = position - {0, size, 0}, color = color})
	append(lines, Core.Overlay_Line_Vertex{position = position + {0, size, 0}, color = color})
	append(lines, Core.Overlay_Line_Vertex{position = position - {0, 0, size}, color = color})
	append(lines, Core.Overlay_Line_Vertex{position = position + {0, 0, size}, color = color})
	return true
}

// level_pcg_ghost_density_colour maps normalized density 0..1 from cool blue
// through green to hot red for the debug density heatmap.
@(private)
level_pcg_ghost_density_colour :: proc(t: f32) -> [4]f32 {
	v := clamp(t, 0, 1)
	if v < 0.5 {
		u := v * 2
		return {0.15 + 0.25 * u, 0.30 + 0.55 * u, 0.85 - 0.20 * u, 1}
	}
	u := (v - 0.5) * 2
	return {0.40 + 0.55 * u, 0.85 - 0.65 * u, 0.65 - 0.50 * u, 1}
}

// level_pcg_ghost_build_density builds a bounded XZ heatmap of average point
// density inside the bounds. It is a debug view separate from applied markers.
@(private)
level_pcg_ghost_build_density :: proc(
	ghost: ^LEVEL_PCG_GHOST,
	record: ^LEVEL_PCG_GENERATOR,
	preview: ^LEVEL_PCG_PREVIEW,
	flags: bit_set[LEVEL_PCG_PREVIEW_FLAG; u8],
) {
	if !(.Density in flags) || preview == nil || len(preview.points) == 0 do return
	bounds := level_pcg_bounds_world_aabb(record)
	if !level_pcg_bounds_local_valid(bounds) {
		if !preview.have_bounds do return
		bounds = preview.bounds
	}
	extent_x := bounds.max.x - bounds.min.x
	extent_z := bounds.max.z - bounds.min.z
	if !(extent_x > 0) || !(extent_z > 0) do return
	axis := LEVEL_PCG_GHOST_DENSITY_AXIS
	cell_x := extent_x / f32(axis)
	cell_z := extent_z / f32(axis)
	sums := make([]f32, axis * axis, context.temp_allocator)
	counts := make([]int, axis * axis, context.temp_allocator)
	max_avg := f32(0)
	for point in preview.points {
		if !level_pcg_ghost_point_in_bounds(record, point.position) do continue
		ix := int((point.position.x - bounds.min.x) / cell_x)
		iz := int((point.position.z - bounds.min.z) / cell_z)
		ix = clamp(ix, 0, axis - 1)
		iz = clamp(iz, 0, axis - 1)
		index := iz * axis + ix
		sums[index] += max(point.density, 0)
		counts[index] += 1
	}
	for index in 0 ..< len(sums) {
		if counts[index] <= 0 do continue
		avg := sums[index] / f32(counts[index])
		max_avg = max(max_avg, avg)
		ghost.stats.density_cells += 1
	}
	ghost.stats.density_max = max_avg
	if max_avg <= 0 do return
	y := bounds.min.y + 0.05
	shown := 0
	for iz in 0 ..< axis {
		for ix in 0 ..< axis {
			index := iz * axis + ix
			if counts[index] <= 0 do continue
			if shown >= LEVEL_PCG_GHOST_DENSITY_CELL_BUDGET ||
			   len(ghost.density_lines) + 8 > LEVEL_PCG_GHOST_LINE_CAP {
				ghost.stats.budget_truncated = true
				break
			}
			avg := sums[index] / f32(counts[index])
			color := level_pcg_ghost_density_colour(avg / max_avg)
			x0 := bounds.min.x + f32(ix) * cell_x
			x1 := x0 + cell_x
			z0 := bounds.min.z + f32(iz) * cell_z
			z1 := z0 + cell_z
			if !level_pcg_ghost_line(&ghost.density_lines, {x0, y, z0}, {x1, y, z0}, color, LEVEL_PCG_GHOST_LINE_CAP) do break
			if !level_pcg_ghost_line(&ghost.density_lines, {x1, y, z0}, {x1, y, z1}, color, LEVEL_PCG_GHOST_LINE_CAP) do break
			if !level_pcg_ghost_line(&ghost.density_lines, {x1, y, z1}, {x0, y, z1}, color, LEVEL_PCG_GHOST_LINE_CAP) do break
			if !level_pcg_ghost_line(&ghost.density_lines, {x0, y, z1}, {x0, y, z0}, color, LEVEL_PCG_GHOST_LINE_CAP) do break
			shown += 1
		}
	}
	ghost.stats.density_shown = shown
	if shown < ghost.stats.density_cells do ghost.stats.budget_truncated = true
}

@(private)
level_pcg_ghost_build_applied :: proc(
	ghost: ^LEVEL_PCG_GHOST,
	record: ^LEVEL_PCG_GENERATOR,
	preview: ^LEVEL_PCG_PREVIEW,
	flags: bit_set[LEVEL_PCG_PREVIEW_FLAG; u8],
) {
	points := preview != nil ? preview.points : nil
	ghost.stats.points_total = len(points)
	if preview != nil do ghost.stats.spatial_tiles = len(preview.spatial.tiles)
	in_bounds_count := 0
	for point in points {
		if !level_pcg_ghost_point_in_bounds(record, point.position) {
			ghost.stats.points_clipped += 1
			continue
		}
		in_bounds_count += 1
		level_pcg_ghost_stats_count(&ghost.stats, point.pipeline, point.layer)
		level_pcg_ghost_stats_variant(&ghost.stats, point.asset_slot)
		variation_metadata := .Verified in point.variation_flags ||
			point.variation_hash != 0 || point.variant_id != 0
		if variation_metadata {
			ghost.stats.variation_varied += 1
			metadata_ok := .Verified in point.variation_flags &&
				.Deterministic in point.variation_flags &&
				point.variation_hash != 0 && point.variant_id == point.asset_slot
			if metadata_ok {
				ghost.stats.variation_verified += 1
			} else {
				ghost.stats.variation_unverified += 1
			}
		}
	}
	if .Applied in flags && in_bounds_count > 0 {
		budget := LEVEL_PCG_GHOST_APPLIED_POINT_BUDGET
		stride := max(1, (in_bounds_count + budget - 1) / budget)
		shown := 0
		seen := 0
		for point in points {
			if !level_pcg_ghost_point_in_bounds(record, point.position) do continue
			if shown >= budget || len(ghost.applied_lines) + 6 > LEVEL_PCG_GHOST_LINE_CAP ||
			   len(ghost.applied_mesh) + 24 > LEVEL_PCG_GHOST_MESH_CAP {
				ghost.stats.budget_truncated = true
				break
			}
			if seen % stride != 0 {
				seen += 1
				continue
			}
			seen += 1
			layer_key := .Splat_Mask in flags ? point.layer : u8(0)
			color := level_pcg_ghost_variant_colour(
				point.asset_slot, level_pcg_ghost_colour(point.pipeline, layer_key),
			)
			if .Density in flags {
				brightness := clamp(point.density, 0.25, 2)
				color = [4]f32{color.r * brightness, color.g * brightness, color.b * brightness, color.a}
			}
			if !level_pcg_ghost_draw_marker(&ghost.applied_lines, &ghost.applied_mesh, point, color) {
				ghost.stats.budget_truncated = true
				break
			}
			shown += 1
		}
		ghost.stats.points_shown = shown
		if shown < in_bounds_count do ghost.stats.budget_truncated = true
	}
	ghost.stats.rejected_total = preview != nil ? len(preview.rejected) : 0
	if .Excluded in flags {
		clipped := ghost.stats.points_clipped
		if clipped > 0 {
			budget := LEVEL_PCG_GHOST_EXCLUDED_POINT_BUDGET
			stride := max(1, (clipped + budget - 1) / budget)
			shown := 0
			seen := 0
			for point in points {
				if level_pcg_ghost_point_in_bounds(record, point.position) do continue
				if shown >= budget {
					ghost.stats.budget_truncated = true
					break
				}
				if seen % stride != 0 {
					seen += 1
					continue
				}
				seen += 1
				if !level_pcg_ghost_draw_cross(
					&ghost.applied_lines, point.position, 0.2, {0.65, 0.22, 0.22, 1},
				) {
					ghost.stats.budget_truncated = true
					break
				}
				shown += 1
			}
			ghost.stats.points_excluded = shown
			if shown < clipped do ghost.stats.budget_truncated = true
		}
		rejected := preview != nil ? preview.rejected : nil
		if len(rejected) > 0 {
			budget := LEVEL_PCG_GHOST_EXCLUDED_POINT_BUDGET
			stride := max(1, (len(rejected) + budget - 1) / budget)
			shown := 0
			seen := 0
			for rejected_point in rejected {
				if shown >= budget {
					ghost.stats.budget_truncated = true
					break
				}
				if seen % stride != 0 {
					seen += 1
					continue
				}
				seen += 1
				if !level_pcg_ghost_draw_cross(
					&ghost.applied_lines, rejected_point.point.position, 0.18, {0.5, 0.32, 0.32, 1},
				) {
					ghost.stats.budget_truncated = true
					break
				}
				shown += 1
			}
			ghost.stats.rejected_shown = shown
			if shown < len(rejected) do ghost.stats.budget_truncated = true
		}
	}
}

@(private)
level_pcg_ghost_find :: proc(id: CoreEditor.Level_Object_ID) -> int {
	for ghost, i in LEVEL_PCG_STATE_VALUE.ghosts {
		if ghost.bounds_id == id do return i
	}
	return -1
}

@(private)
level_pcg_ghost_reset :: proc(ghost: ^LEVEL_PCG_GHOST) {
	if ghost == nil do return
	clear(&ghost.bounds_lines)
	clear(&ghost.spacing_lines)
	clear(&ghost.density_lines)
	clear(&ghost.applied_lines)
	clear(&ghost.applied_mesh)
	if ghost.stats.counts != nil do delete(ghost.stats.counts)
	if ghost.stats.variants != nil do delete(ghost.stats.variants)
	ghost.stats = {}
	ghost.source_hash = 0
	ghost.stale = false
	ghost.dragging = false
	ghost.have_preview = false
}

@(private)
level_pcg_ghost_free :: proc(ghost: ^LEVEL_PCG_GHOST) {
	if ghost == nil do return
	if ghost.bounds_lines != nil do delete(ghost.bounds_lines)
	if ghost.spacing_lines != nil do delete(ghost.spacing_lines)
	if ghost.density_lines != nil do delete(ghost.density_lines)
	if ghost.applied_lines != nil do delete(ghost.applied_lines)
	if ghost.applied_mesh != nil do delete(ghost.applied_mesh)
	if ghost.stats.counts != nil do delete(ghost.stats.counts)
	if ghost.stats.variants != nil do delete(ghost.stats.variants)
	ghost^ = {}
}

@(private)
level_pcg_ghosts_clear :: proc() {
	if !LEVEL_PCG_STATE_VALUE.initialized do return
	for &ghost in LEVEL_PCG_STATE_VALUE.ghosts {
		level_pcg_ghost_free(&ghost)
	}
	if LEVEL_PCG_STATE_VALUE.ghosts != nil do clear(&LEVEL_PCG_STATE_VALUE.ghosts)
	if LEVEL_PCG_STATE_VALUE.ghost_dirty != nil do clear(&LEVEL_PCG_STATE_VALUE.ghost_dirty)
}

@(private)
level_pcg_ghost_remove :: proc(id: CoreEditor.Level_Object_ID) {
	if !LEVEL_PCG_STATE_VALUE.initialized do return
	if index := level_pcg_ghost_find(id); index >= 0 {
		level_pcg_ghost_free(&LEVEL_PCG_STATE_VALUE.ghosts[index])
		ordered_remove(&LEVEL_PCG_STATE_VALUE.ghosts, index)
	}
	level_pcg_ghost_clear_dirty(id)
}

@(private)
level_pcg_ghost_clear_dirty :: proc(id: CoreEditor.Level_Object_ID) {
	if !LEVEL_PCG_STATE_VALUE.initialized || LEVEL_PCG_STATE_VALUE.ghost_dirty == nil do return
	for i := len(LEVEL_PCG_STATE_VALUE.ghost_dirty) - 1; i >= 0; i -= 1 {
		if LEVEL_PCG_STATE_VALUE.ghost_dirty[i].id == id {
			ordered_remove(&LEVEL_PCG_STATE_VALUE.ghost_dirty, i)
		}
	}
}

@(private)
level_pcg_ghost_rebuild :: proc(id: CoreEditor.Level_Object_ID) {
	if !LEVEL_PCG_STATE_VALUE.initialized do return
	generator_index := level_pcg_generator_index_by_id(id)
	if generator_index < 0 {
		level_pcg_ghost_remove(id)
		return
	}
	record := &LEVEL_DOC_VALUE.generators[generator_index]
	if level_pcg_bounds_uses_transform(record) do level_pcg_generator_sync_bounds(record)
	preview_index := level_pcg_preview_find(id)
	preview := preview_index >= 0 ? &LEVEL_PCG_STATE_VALUE.previews[preview_index] : nil

	index := level_pcg_ghost_find(id)
	if index < 0 {
		append(&LEVEL_PCG_STATE_VALUE.ghosts, LEVEL_PCG_GHOST{bounds_id = id})
		index = len(LEVEL_PCG_STATE_VALUE.ghosts) - 1
	}
	ghost := &LEVEL_PCG_STATE_VALUE.ghosts[index]
	level_pcg_ghost_reset(ghost)
	ghost.bounds_id = id
	ghost.have_preview = preview != nil
	if preview != nil {
		ghost.source_hash = preview.source_hash
		ghost.stale = preview.status == .Pending
	} else {
		ghost.stale = record.last_status == .Pending
	}
	flags := record.preview_flags
	selected := id == LEVEL.selected_generator_id || level_pcg_selection_has(id)
	bounds_color := selected ? [4]f32{0.95, 0.62, 0.22, 1} : [4]f32{0.28, 0.48, 0.38, 1}
	if .Bounds in flags {
		level_pcg_ghost_build_bounds(ghost, record, bounds_color)
	}
	if .Spacing in flags {
		level_pcg_ghost_build_spacing(ghost, record, preview)
	}
	level_pcg_ghost_build_density(ghost, record, preview, flags)
	level_pcg_ghost_build_applied(ghost, record, preview, flags)
}

level_pcg_ghost_rebuild_all :: proc() {
	if !LEVEL_PCG_STATE_VALUE.initialized do return
	for &preview in LEVEL_PCG_STATE_VALUE.previews {
		level_pcg_ghost_rebuild(preview.id)
	}
}

@(private)
level_pcg_ghost_mark_stale :: proc(id: CoreEditor.Level_Object_ID) {
	if !LEVEL_PCG_STATE_VALUE.initialized do return
	if index := level_pcg_ghost_find(id); index >= 0 {
		LEVEL_PCG_STATE_VALUE.ghosts[index].stale = true
	}
}

@(private)
level_pcg_ghost_set_dragging :: proc(id: CoreEditor.Level_Object_ID, dragging: bool) {
	if !LEVEL_PCG_STATE_VALUE.initialized do return
	if index := level_pcg_ghost_find(id); index >= 0 {
		LEVEL_PCG_STATE_VALUE.ghosts[index].dragging = dragging
		if dragging do LEVEL_PCG_STATE_VALUE.ghosts[index].stale = true
	}
}

// level_pcg_ghost_mark_dirty updates the bounds/spacing ghost immediately from
// the live record and schedules a debounced re-evaluation of the graph.
@(private)
level_pcg_ghost_mark_dirty :: proc(id: CoreEditor.Level_Object_ID) {
	if !LEVEL_PCG_STATE_VALUE.initialized do return
	if level_pcg_generator_index_by_id(id) < 0 do return
	level_pcg_ghost_rebuild(id)
	if index := level_pcg_ghost_find(id); index >= 0 {
		LEVEL_PCG_STATE_VALUE.ghosts[index].stale = true
		LEVEL_PCG_STATE_VALUE.ghosts[index].dragging = true
	}
	if LEVEL_PCG_STATE_VALUE.ghost_dirty == nil {
		LEVEL_PCG_STATE_VALUE.ghost_dirty = make(
			[dynamic]LEVEL_PCG_GHOST_DIRTY, 0, 4, EXT.allocator,
		)
	}
	now := time.tick_now()
	for &entry in LEVEL_PCG_STATE_VALUE.ghost_dirty {
		if entry.id == id {
			entry.at = now
			return
		}
	}
	append(&LEVEL_PCG_STATE_VALUE.ghost_dirty, LEVEL_PCG_GHOST_DIRTY{id = id, at = now})
}

@(private)
level_pcg_ghost_debounce_step :: proc() {
	if !LEVEL_PCG_STATE_VALUE.initialized || LEVEL_PCG_STATE_VALUE.ghost_dirty == nil do return
	if len(LEVEL_PCG_STATE_VALUE.ghost_dirty) == 0 do return
	now := time.tick_now()
	for i := len(LEVEL_PCG_STATE_VALUE.ghost_dirty) - 1; i >= 0; i -= 1 {
		entry := LEVEL_PCG_STATE_VALUE.ghost_dirty[i]
		if level_pcg_generator_index_by_id(entry.id) < 0 {
			ordered_remove(&LEVEL_PCG_STATE_VALUE.ghost_dirty, i)
			continue
		}
		if job := level_pcg_job_find(entry.id); job != nil &&
		   EditorJob.editor_job_running(&job.job) {
			continue
		}
		if time.duration_milliseconds(time.tick_diff(entry.at, now)) < f64(LEVEL_PCG_GHOST_DEBOUNCE_MS) {
			continue
		}
		ordered_remove(&LEVEL_PCG_STATE_VALUE.ghost_dirty, i)
		_ = level_pcg_evaluate_generator(entry.id, true)
	}
}

@(private)
level_pcg_ghosts_prune :: proc() {
	if !LEVEL_PCG_STATE_VALUE.initialized do return
	for i := len(LEVEL_PCG_STATE_VALUE.ghosts) - 1; i >= 0; i -= 1 {
		if level_pcg_generator_index_by_id(LEVEL_PCG_STATE_VALUE.ghosts[i].bounds_id) < 0 {
			level_pcg_ghost_free(&LEVEL_PCG_STATE_VALUE.ghosts[i])
			ordered_remove(&LEVEL_PCG_STATE_VALUE.ghosts, i)
		}
	}
	if LEVEL_PCG_STATE_VALUE.ghost_dirty != nil {
		for i := len(LEVEL_PCG_STATE_VALUE.ghost_dirty) - 1; i >= 0; i -= 1 {
			if level_pcg_generator_index_by_id(LEVEL_PCG_STATE_VALUE.ghost_dirty[i].id) < 0 {
				ordered_remove(&LEVEL_PCG_STATE_VALUE.ghost_dirty, i)
			}
		}
	}
}


@(private)
level_pcg_ghost_stats_text :: proc(stats: ^LEVEL_PCG_GHOST_STATS) -> string {
	if stats == nil do return "Ghost: none"
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(
		&b, "Ghost: %d/%d shown, %d clipped, %d rejected, %d spacing%s",
		stats.points_shown, stats.points_total, stats.points_clipped,
		stats.rejected_total, stats.spacing_shown,
		stats.budget_truncated ? " (budget)" : "",
	)
	if stats.density_cells > 0 {
		fmt.sbprintf(&b, " density:%d/%d cells max %.2f", stats.density_shown, stats.density_cells, stats.density_max)
	}
	if stats.variation_varied > 0 {
		fmt.sbprintf(
			&b, " variations:%d verified, %d unverified",
			stats.variation_verified, stats.variation_unverified,
		)
	}
	if stats.spatial_tiles > 0 {
		fmt.sbprintf(&b, " tiles:%d", stats.spatial_tiles)
	}
	if len(stats.counts) > 0 {
		strings.write_string(&b, " [")
		limit := min(len(stats.counts), 8)
		for entry, i in stats.counts {
			if i >= limit do break
			if i > 0 do strings.write_string(&b, ", ")
			fmt.sbprintf(&b, "p%d/l%d:%d", int(entry.pipeline), int(entry.layer), entry.count)
		}
		if len(stats.counts) > limit do fmt.sbprintf(&b, ", +%d", len(stats.counts) - limit)
		strings.write_string(&b, "]")
	}
	if len(stats.variants) > 0 {
		strings.write_string(&b, " [")
		limit := min(len(stats.variants), 8)
		for entry, i in stats.variants {
			if i >= limit do break
			if i > 0 do strings.write_string(&b, ", ")
			fmt.sbprintf(&b, "v%v:%d", u64(entry.slot), entry.count)
		}
		if len(stats.variants) > limit do fmt.sbprintf(&b, ", +%d", len(stats.variants) - limit)
		strings.write_string(&b, "]")
	}
	return strings.to_string(b)
}
