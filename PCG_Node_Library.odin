// Expanded PCG node catalog: volume/socket samplers, point set operations,
// density filtering, fixed transforms, terrain projection, explicit type
// conversion and debug tagging. Evaluation stays deterministic and derives all
// random decisions from the generator, node and sample identity.
package BF_Editor_Level

import "core:math"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"
import CoreEditor "../../Core/Editor"
import mth "../../Core/BF_Math"
import formats "../../Shared/Asset_Formats"
import NG "../../Modules/BF_UI/CalcUI/src/GUI/NodeGraph"

LEVEL_PCG_VOLUME_GRID_TYPE :: "Volume Grid"
LEVEL_PCG_LEVEL_SOCKETS_TYPE :: "Level Sockets"
LEVEL_PCG_MERGE_POINTS_TYPE :: "Merge Points"
LEVEL_PCG_DIFFERENCE_TYPE :: "Difference"
LEVEL_PCG_INTERSECT_TYPE :: "Intersect"
LEVEL_PCG_DENSITY_FILTER_TYPE :: "Density Filter"
LEVEL_PCG_TRANSFORM_POINTS_TYPE :: "Transform Points"
LEVEL_PCG_PROJECT_TERRAIN_TYPE :: "Project to Terrain"
LEVEL_PCG_TO_POINT_SET_TYPE :: "To Point Set"
LEVEL_PCG_TO_OBJECT_PIPELINE_TYPE :: "To Object Pipeline"
LEVEL_PCG_DEBUG_TAG_TYPE :: "Debug Tag"
LEVEL_PCG_CLUSTER_SCATTER_TYPE :: "Cluster Scatter"
LEVEL_PCG_BOUNDS_FILTER_TYPE :: "Bounds Filter"
LEVEL_PCG_DISTANCE_FILTER_TYPE :: "Distance Filter"
LEVEL_PCG_TAG_FILTER_TYPE :: "Tag Filter"
LEVEL_PCG_ALIGN_SURFACE_TYPE :: "Align to Surface"
LEVEL_PCG_ROTATE_NORMAL_TYPE :: "Rotate to Normal"
LEVEL_PCG_SCALE_DENSITY_TYPE :: "Scale by Density"
LEVEL_PCG_COPY_TRANSFORM_TYPE :: "Copy Transform"
LEVEL_PCG_SPACING_GUIDE_TYPE :: "Spacing Guide"
LEVEL_PCG_LAYER_MASK_TYPE :: "Layer Mask"
LEVEL_PCG_TEXTURE_MASK_TYPE :: "Texture Mask"
LEVEL_PCG_TEXTURE_CHANNEL_LUMINANCE :: "Luminance"
LEVEL_PCG_TEXTURE_CHANNEL_RED :: "R"
LEVEL_PCG_TEXTURE_CHANNEL_GREEN :: "G"
LEVEL_PCG_TEXTURE_CHANNEL_BLUE :: "B"
LEVEL_PCG_TEXTURE_CHANNEL_ALPHA :: "A"
LEVEL_PCG_TEXTURE_CHANNELS := [5]string {
	LEVEL_PCG_TEXTURE_CHANNEL_LUMINANCE,
	LEVEL_PCG_TEXTURE_CHANNEL_RED,
	LEVEL_PCG_TEXTURE_CHANNEL_GREEN,
	LEVEL_PCG_TEXTURE_CHANNEL_BLUE,
	LEVEL_PCG_TEXTURE_CHANNEL_ALPHA,
}

@(private)
level_pcg_library_input :: proc(name, type_name: string) -> NG.Graph_Port_Desc {
	return NG.Graph_Port_Desc {
		name          = name,
		direction     = .Input,
		port_kind     = .Data,
		type          = type_name,
		colour        = LEVEL_PCG_COLOUR_POINTS,
		capacity      = 1,
		default_value = NG.Graph_Value(f32(0)),
		visible       = true,
	}
}

@(private)
level_pcg_library_output :: proc(name, type_name: string) -> NG.Graph_Port_Desc {
	return NG.Graph_Port_Desc {
		name      = name,
		direction = .Output,
		port_kind = .Data,
		type      = type_name,
		colour    = LEVEL_PCG_COLOUR_POINTS,
		capacity  = -1,
		visible   = true,
	}
}

@(private)
level_pcg_volume_grid_counts :: proc(
	bounds: mth.AABB,
	spacing_xz, spacing_y: f32,
) -> (nx, ny, nz: int) {
	extent_x := bounds.max.x - bounds.min.x
	extent_z := bounds.max.z - bounds.min.z
	extent_y := max(bounds.max.y - bounds.min.y, 0)
	nx = max(int(math.floor(extent_x / spacing_xz)) + 1, 1)
	ny = max(int(math.floor(extent_y / spacing_y)) + 1, 1)
	nz = max(int(math.floor(extent_z / spacing_xz)) + 1, 1)
	return
}

@(private)
level_pcg_eval_volume_grid :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> int {
	_ = depth
	bounds := env.input.bounds
	have_bounds := env.input.have_bounds && level_pcg_bounds_valid(bounds)
	if !have_bounds && env.input.terrain != nil {
		bounds, have_bounds = level_pcg_snapshot_terrain_bounds(env.input.terrain)
	}
	if !have_bounds {
		level_pcg_eval_diag(env, node, "%s needs bounds or a terrain region", node.type_name)
		return -1
	}
	spacing_xz := max(level_pcg_config_f32(env.graph, node, "Spacing", 4), 0.01)
	spacing_y := max(level_pcg_config_f32(env.graph, node, "Height Spacing", spacing_xz), 0.01)
	jitter := max(level_pcg_config_f32(env.graph, node, "Jitter", 0), 0)
	config_seed := u64(u32(level_pcg_config_int(env.graph, node, "Seed", 0)))
	project := level_pcg_config_bool(env.graph, node, "Project To Terrain", false)
	if project && (env.input.terrain == nil || !env.input.terrain.valid || !env.input.terrain.has_heights) {
		level_pcg_eval_diag(env, node, "%s Project To Terrain needs terrain heights", node.type_name)
		return -1
	}
	nx, ny, nz := level_pcg_volume_grid_counts(bounds, spacing_xz, spacing_y)
	// Thicken the lattice until the 3D sample count fits the point budget.
	for attempt in 0 ..< 64 {
		if i64(nx) * i64(ny) * i64(nz) <= LEVEL_PCG_MAX_POINTS do break
		spacing_xz *= 1.5
		spacing_y *= 1.5
		nx, ny, nz = level_pcg_volume_grid_counts(bounds, spacing_xz, spacing_y)
		if attempt == 63 {
			level_pcg_eval_diag(env, node, "%s exceeds the %d point preview budget", node.type_name, LEVEL_PCG_MAX_POINTS)
			return -1
		}
	}
	count := nx * ny * nz
	out := level_pcg_env_new_set(env)
	if out < 0 do return -1
	level_pcg_eval_add_sampler(env, node, LEVEL_PCG_SAMPLER_HINT {
		kind        = .Grid,
		spacing     = spacing_xz,
		jitter      = jitter,
		count       = count,
		have_bounds = true,
		bounds      = bounds,
		id_stable   = true,
	})
	points := &env.sets[out].points
	jitter_xz := min(jitter, spacing_xz * 0.49)
	jitter_y := min(jitter, spacing_y * 0.49)
	base_seed := env.input.seed ~ config_seed
	for iy in 0 ..< ny {
		for iz in 0 ..< nz {
			for ix in 0 ..< nx {
				sample_index := u64((iy * nz + iz) * nx + ix)
				x := bounds.min.x + f32(ix) * spacing_xz
				z := bounds.min.z + f32(iz) * spacing_xz
				y := bounds.min.y + f32(iy) * spacing_y
				normal := [3]f32{0, 1, 0}
				if project {
					height, ok := level_pcg_snapshot_height_at(env.input.terrain, x, z)
					if !ok do continue
					y = height + f32(iy) * spacing_y
					normal = level_pcg_snapshot_normal_at(env.input.terrain, x, z)
				}
				point_seed := level_pcg_hash_combine(
					base_seed,
					level_pcg_hash_combine(u64(node.id.index), sample_index),
				)
				if jitter > 0 {
					rng := point_seed
					x += (level_pcg_rng_unit(&rng) * 2 - 1) * jitter_xz
					z += (level_pcg_rng_unit(&rng) * 2 - 1) * jitter_xz
					y += (level_pcg_rng_unit(&rng) * 2 - 1) * jitter_y
				}
				append(points, LEVEL_PCG_POINT {
					id       = level_pcg_make_point_id(
						env.input.generator_id, node.id.index, env.input.generator_id, sample_index,
					),
					position = {x, y, z},
					rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
					scale    = {1, 1, 1},
					normal   = normal,
					density  = 1,
					seed     = point_seed,
					source   = env.input.generator_id,
				})
			}
		}
	}
	return out
}

@(private)
level_pcg_filter_matches :: proc(filter, value: string, allocator: mem.Allocator) -> bool {
	if len(filter) == 0 do return true
	return level_pcg_contains_fold(value, filter, allocator)
}

@(private)
level_pcg_eval_level_sockets :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> int {
	_ = depth
	if len(env.input.sockets) == 0 {
		level_pcg_eval_diag(env, node, "%s found no level sockets", node.type_name)
		return -1
	}
	name_filter := ""
	if text, found := level_pcg_config_text(env.graph, node, "Name Filter"); found {
		name_filter = strings.trim_space(text)
	}
	category_filter := ""
	if text, found := level_pcg_config_text(env.graph, node, "Category Filter"); found {
		category_filter = strings.trim_space(text)
	}
	out := level_pcg_env_new_set(env)
	if out < 0 do return -1
	points := &env.sets[out].points
	for &socket in env.input.sockets {
		if len(points) >= LEVEL_PCG_MAX_POINTS {
			level_pcg_eval_diag(env, node, "%s exceeds the %d point budget", node.type_name, LEVEL_PCG_MAX_POINTS)
			break
		}
		if !level_pcg_filter_matches(name_filter, socket.name, env.allocator) do continue
		if !level_pcg_filter_matches(category_filter, socket.category, env.allocator) do continue
		sample_index := u64(len(points))
		rotation := level_pcg_brush_quat_normalize(socket.rotation)
		normal := brush_quat_rotate(rotation, {0, 1, 0})
		point_seed := level_pcg_hash_combine(
			env.input.seed,
			level_pcg_hash_combine(u64(node.id.index), sample_index),
		)
		append(points, LEVEL_PCG_POINT {
			id       = level_pcg_make_point_id(
				env.input.generator_id, node.id.index, socket.id, sample_index,
			),
			position = socket.position,
			rotation = rotation,
			scale    = socket.scale,
			normal   = normal,
			density  = 1,
			seed     = point_seed,
			source   = socket.id,
		})
	}
	if len(points) == 0 {
		if len(name_filter) > 0 || len(category_filter) > 0 {
			level_pcg_eval_diag(env, node, "%s matched no level sockets", node.type_name)
		} else {
			level_pcg_eval_diag(env, node, "%s found no usable level sockets", node.type_name)
		}
		return -1
	}
	env.stat_counts[node.id] = len(points)
	return out
}

@(private)
level_pcg_eval_merge_points :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> int {
	a := level_pcg_eval_input_set(env, node, "A", depth)
	if a < 0 do return -1
	b := level_pcg_eval_input_set(env, node, "B", depth)
	if b < 0 do return -1
	dedup := level_pcg_config_bool(env.graph, node, "Deduplicate", false)
	out := level_pcg_env_new_set(env)
	if out < 0 do return -1
	points := &env.sets[out].points
	truncated := false
	seen: map[CoreEditor.Level_Object_ID]bool
	if dedup do seen = make(map[CoreEditor.Level_Object_ID]bool)
	defer if seen != nil do delete(seen)
	for source in ([2]int{a, b}) {
		for point in env.sets[source].points {
			if len(points) >= LEVEL_PCG_MAX_POINTS {
				truncated = true
				break
			}
			if dedup && point.id != CoreEditor.LEVEL_OBJECT_ID_INVALID {
				if seen[point.id] do continue
				seen[point.id] = true
			}
			append(points, point)
		}
		if truncated do break
	}
	if truncated {
		level_pcg_eval_diag(env, node, "%s exceeds the %d point budget; truncated", node.type_name, LEVEL_PCG_MAX_POINTS)
	}
	return out
}

@(private)
level_pcg_library_any_within :: proc(
	positions: [][3]f32,
	head: map[LEVEL_PCG_CELL]int,
	next: []int,
	position: [3]f32,
	radius: f32,
) -> bool {
	cell := level_pcg_cell_of(position, radius)
	limit := radius * radius
	for dz in i32(-1) ..= i32(1) {
		for dy in i32(-1) ..= i32(1) {
			for dx in i32(-1) ..= i32(1) {
				probe := LEVEL_PCG_CELL{cell.x + dx, cell.y + dy, cell.z + dz}
				node, found := head[probe]
				if !found do continue
				for node > 0 {
					index := node - 1
					if index >= 0 && index < len(positions) {
						delta := positions[index] - position
						if delta.x * delta.x + delta.y * delta.y + delta.z * delta.z <= limit {
							return true
						}
					}
					node = next[index]
				}
			}
		}
	}
	return false
}

@(private)
level_pcg_eval_difference :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> int {
	a := level_pcg_eval_input_set(env, node, "A", depth)
	if a < 0 do return -1
	b := level_pcg_eval_input_set(env, node, "B", depth)
	if b < 0 do return -1
	radius := max(level_pcg_config_f32(env.graph, node, "Distance", 1), 0.0001)
	out := level_pcg_env_new_set(env)
	if out < 0 do return -1
	positions := make([dynamic][3]f32, 0, len(env.sets[b].points), env.allocator)
	defer delete(positions)
	head: map[LEVEL_PCG_CELL]int
	next := make([dynamic]int, 0, len(env.sets[b].points), env.allocator)
	defer {
		delete(next)
		if head != nil do delete(head)
	}
	for point in env.sets[b].points {
		append(&positions, point.position)
		level_pcg_spacing_insert(&head, &next, point.position, radius, len(positions) - 1)
	}
	points := &env.sets[out].points
	for point in env.sets[a].points {
		if level_pcg_library_any_within(positions[:], head, next[:], point.position, radius) {
			level_pcg_eval_record_rejected(env, point, .Overlap)
			continue
		}
		append(points, point)
	}
	return out
}

@(private)
level_pcg_eval_intersect :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> int {
	a := level_pcg_eval_input_set(env, node, "A", depth)
	if a < 0 do return -1
	b := level_pcg_eval_input_set(env, node, "B", depth)
	if b < 0 do return -1
	radius := max(level_pcg_config_f32(env.graph, node, "Distance", 1), 0.0001)
	out := level_pcg_env_new_set(env)
	if out < 0 do return -1
	positions := make([dynamic][3]f32, 0, len(env.sets[b].points), env.allocator)
	defer delete(positions)
	head: map[LEVEL_PCG_CELL]int
	next := make([dynamic]int, 0, len(env.sets[b].points), env.allocator)
	defer {
		delete(next)
		if head != nil do delete(head)
	}
	for point in env.sets[b].points {
		append(&positions, point.position)
		level_pcg_spacing_insert(&head, &next, point.position, radius, len(positions) - 1)
	}
	points := &env.sets[out].points
	for point in env.sets[a].points {
		if !level_pcg_library_any_within(positions[:], head, next[:], point.position, radius) {
			level_pcg_eval_record_rejected(env, point, .Overlap)
			continue
		}
		append(points, point)
	}
	return out
}

@(private)
level_pcg_eval_density_filter :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> int {
	source := level_pcg_eval_input_set(env, node, "Points", depth)
	if source < 0 do return -1
	lo := level_pcg_config_f32(env.graph, node, "Min", 0)
	hi := level_pcg_config_f32(env.graph, node, "Max", 1e30)
	if hi < lo do lo, hi = hi, lo
	Filter :: struct { lo, hi: f32 }
	filter := Filter{lo, hi}
	keep :: proc(point: ^LEVEL_PCG_POINT, user: rawptr) -> bool {
		f := cast(^Filter)user
		return point.density >= f.lo && point.density <= f.hi
	}
	return level_pcg_eval_copy_filtered(env, source, keep, &filter, .Density)
}

@(private)
level_pcg_eval_transform_points :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> int {
	source := level_pcg_eval_input_set(env, node, "Points", depth)
	if source < 0 do return -1
	out := level_pcg_env_new_set(env)
	if out < 0 do return -1
	offset := [3]f32{
		level_pcg_config_f32(env.graph, node, "Offset X", 0),
		level_pcg_config_f32(env.graph, node, "Offset Y", 0),
		level_pcg_config_f32(env.graph, node, "Offset Z", 0),
	}
	scale := [3]f32{
		max(level_pcg_config_f32(env.graph, node, "Scale X", 1), 0.001),
		max(level_pcg_config_f32(env.graph, node, "Scale Y", 1), 0.001),
		max(level_pcg_config_f32(env.graph, node, "Scale Z", 1), 0.001),
	}
	density_scale := max(level_pcg_config_f32(env.graph, node, "Density Scale", 1), 0)
	yaw := clamp(level_pcg_config_f32(env.graph, node, "Yaw", 0), -360, 360) * f32(math.PI) / 180
	pitch := clamp(level_pcg_config_f32(env.graph, node, "Pitch", 0), -360, 360) * f32(math.PI) / 180
	roll := clamp(level_pcg_config_f32(env.graph, node, "Roll", 0), -360, 360) * f32(math.PI) / 180
	local_rotation := mth.quat_mul(
		mth.quat_mul(
			level_pcg_quat_from_axis_angle({0, 1, 0}, yaw),
			level_pcg_quat_from_axis_angle({1, 0, 0}, pitch),
		),
		level_pcg_quat_from_axis_angle({0, 0, 1}, roll),
	)
	points := &env.sets[out].points
	for point in env.sets[source].points {
		transformed := point
		transformed.position += offset
		transformed.rotation = level_pcg_brush_quat_normalize(
			mth.quat_mul(point.rotation, local_rotation),
		)
		normal := brush_quat_rotate(local_rotation, point.normal)
		if mth.vec3_len(normal) <= 1e-5 do normal = {0, 1, 0}
		transformed.normal = mth.vec3_norm(normal)
		transformed.scale *= scale
		transformed.density *= density_scale
		append(points, transformed)
	}
	return out
}

@(private)
level_pcg_eval_project_terrain :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> int {
	source := level_pcg_eval_input_set(env, node, "Points", depth)
	if source < 0 do return -1
	if env.input.terrain == nil || !env.input.terrain.valid || !env.input.terrain.has_heights {
		level_pcg_eval_diag(env, node, "%s needs terrain heights", node.type_name)
		return -1
	}
	out := level_pcg_env_new_set(env)
	if out < 0 do return -1
	offset := level_pcg_config_f32(env.graph, node, "Offset", 0)
	align := level_pcg_config_bool(env.graph, node, "Align to Surface", false)
	max_tilt := clamp(level_pcg_config_f32(env.graph, node, "Max Tilt Degrees", 45), 0, 180)
	points := &env.sets[out].points
	for point in env.sets[source].points {
		height, ok := level_pcg_snapshot_height_at(env.input.terrain, point.position.x, point.position.z)
		if !ok {
			level_pcg_eval_record_rejected(env, point, .Bounds)
			continue
		}
		projected := point
		projected.position.y = height + offset
		projected.normal = level_pcg_snapshot_normal_at(env.input.terrain, point.position.x, point.position.z)
		if align {
			align_rotation := level_pcg_variation_align_quat(projected.normal, max_tilt)
			projected.rotation = level_pcg_brush_quat_normalize(
				mth.quat_mul(align_rotation, point.rotation),
			)
		}
		append(points, projected)
	}
	return out
}

@(private)
level_pcg_eval_library_conversion :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> int {
	port_name := node.type_name == LEVEL_PCG_TO_OBJECT_PIPELINE_TYPE ? "Points" : "Object Pipeline"
	return level_pcg_eval_input_set(env, node, port_name, depth)
}

@(private)
level_pcg_eval_debug_tag :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> int {
	source := level_pcg_eval_input_set(env, node, "Points", depth)
	if source < 0 do return -1
	out := level_pcg_env_new_set(env)
	if out < 0 do return -1
	pipeline := clamp(level_pcg_config_int(env.graph, node, "Pipeline", 1), 0, 65535)
	layer := clamp(level_pcg_config_int(env.graph, node, "Layer", 0), 0, 255)
	points := &env.sets[out].points
	for point in env.sets[source].points {
		tagged := point
		tagged.pipeline = u16(pipeline)
		tagged.layer = u8(layer)
		append(points, tagged)
	}
	return out
}

@(private)
level_pcg_library_bounds :: proc(env: ^LEVEL_PCG_EVAL_ENV) -> (bounds: mth.AABB, ok: bool) {
	bounds = env.input.bounds
	ok = env.input.have_bounds && level_pcg_bounds_valid(bounds)
	if !ok && env.input.terrain != nil {
		bounds, ok = level_pcg_snapshot_terrain_bounds(env.input.terrain)
	}
	return
}

@(private)
level_pcg_eval_cluster_scatter :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> int {
	_ = depth
	bounds, have_bounds := level_pcg_library_bounds(env)
	if !have_bounds {
		level_pcg_eval_diag(env, node, "%s needs generator bounds or a terrain region", node.type_name)
		return -1
	}
	extent_x := bounds.max.x - bounds.min.x
	extent_z := bounds.max.z - bounds.min.z
	if !(extent_x > 0) || !(extent_z > 0) {
		level_pcg_eval_diag(env, node, "%s bounds have no area", node.type_name)
		return -1
	}
	clusters := clamp(level_pcg_config_int(env.graph, node, "Clusters", 8), 1, 4096)
	per_cluster := clamp(level_pcg_config_int(env.graph, node, "Points Per Cluster", 6), 1, LEVEL_PCG_MAX_POINTS)
	radius := max(level_pcg_config_f32(env.graph, node, "Cluster Radius", 4), 0.01)
	min_spacing := max(level_pcg_config_f32(env.graph, node, "Min Spacing", 0), 0)
	config_seed := u64(u32(level_pcg_config_int(env.graph, node, "Seed", 0)))
	base_seed := env.input.seed ~ config_seed
	requested := i64(clusters) * i64(per_cluster)
	if requested > i64(LEVEL_PCG_MAX_POINTS) {
		level_pcg_eval_diag(
			env, node, "%s exceeds the %d point budget; truncated", node.type_name, LEVEL_PCG_MAX_POINTS,
		)
	}
	out := level_pcg_env_new_set(env)
	if out < 0 do return -1
	level_pcg_eval_add_sampler(env, node, LEVEL_PCG_SAMPLER_HINT {
		kind        = .Scatter,
		spacing     = min_spacing,
		count       = int(min(requested, i64(LEVEL_PCG_MAX_POINTS))),
		have_bounds = true,
		bounds      = bounds,
		id_stable   = true,
	})
	points := &env.sets[out].points
	positions := make([dynamic][3]f32, 0, min(int(requested), LEVEL_PCG_MAX_POINTS), env.allocator)
	defer delete(positions)
	head: map[LEVEL_PCG_CELL]int
	next := make([dynamic]int, 0, min(int(requested), LEVEL_PCG_MAX_POINTS), env.allocator)
	defer {
		delete(next)
		if head != nil do delete(head)
	}
	truncated := false
	for cluster in 0 ..< clusters {
		if len(points) >= LEVEL_PCG_MAX_POINTS {
			truncated = true
			break
		}
		cluster_rng := level_pcg_hash_combine(
			base_seed,
			level_pcg_hash_combine(u64(node.id.index), u64(cluster) + 1),
		)
		center_x := bounds.min.x + level_pcg_rng_unit(&cluster_rng) * extent_x
		center_z := bounds.min.z + level_pcg_rng_unit(&cluster_rng) * extent_z
		for point_in_cluster in 0 ..< per_cluster {
			if len(points) >= LEVEL_PCG_MAX_POINTS {
				truncated = true
				break
			}
			for _ in 0 ..< 16 {
				angle := level_pcg_rng_unit(&cluster_rng) * 2 * f32(math.PI)
				r := radius * f32(math.sqrt(f64(level_pcg_rng_unit(&cluster_rng))))
				x := center_x + f32(math.cos(f64(angle))) * r
				z := center_z + f32(math.sin(f64(angle))) * r
				if x < bounds.min.x || x > bounds.max.x || z < bounds.min.z || z > bounds.max.z {
					continue
				}
				height := bounds.min.y
				normal := [3]f32{0, 1, 0}
				if env.input.terrain != nil && env.input.terrain.valid && env.input.terrain.has_heights {
					h, ok := level_pcg_snapshot_height_at(env.input.terrain, x, z)
					if !ok do continue
					height = h
					normal = level_pcg_snapshot_normal_at(env.input.terrain, x, z)
				}
				position := [3]f32{x, height, z}
				if min_spacing > 0 && !level_pcg_spacing_accepts(positions[:], head, next[:], position, min_spacing) {
					continue
				}
				sample_index := u64(cluster * per_cluster + point_in_cluster)
				point_seed := level_pcg_hash_combine(
					base_seed,
					level_pcg_hash_combine(u64(node.id.index), sample_index),
				)
				append(&positions, position)
				if min_spacing > 0 {
					level_pcg_spacing_insert(&head, &next, position, min_spacing, len(positions) - 1)
				}
				append(points, LEVEL_PCG_POINT {
					id       = level_pcg_make_point_id(
						env.input.generator_id, node.id.index, env.input.generator_id, sample_index,
					),
					position = position,
					rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
					scale    = {1, 1, 1},
					normal   = normal,
					density  = 1,
					seed     = point_seed,
					source   = env.input.generator_id,
				})
				break
			}
		}
	}
	_ = truncated
	return out
}

@(private)
level_pcg_eval_bounds_filter :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> int {
	source := level_pcg_eval_input_set(env, node, "Points", depth)
	if source < 0 do return -1
	bounds, have_bounds := level_pcg_library_bounds(env)
	if !have_bounds {
		level_pcg_eval_diag(env, node, "%s needs generator bounds or a terrain region", node.type_name)
		return -1
	}
	padding := level_pcg_config_f32(env.graph, node, "Padding", 0)
	invert := level_pcg_config_bool(env.graph, node, "Invert", false)
	Filter :: struct {
		bounds: mth.AABB,
		invert: bool,
	}
	filter := Filter {
		bounds = mth.AABB {
			min = {bounds.min.x - padding, bounds.min.y - padding, bounds.min.z - padding},
			max = {bounds.max.x + padding, bounds.max.y + padding, bounds.max.z + padding},
		},
		invert = invert,
	}
	keep :: proc(point: ^LEVEL_PCG_POINT, user: rawptr) -> bool {
		f := cast(^Filter)user
		inside := level_pcg_point_in_aabb(point.position, f.bounds)
		return f.invert ? !inside : inside
	}
	return level_pcg_eval_copy_filtered(env, source, keep, &filter, .Bounds)
}

@(private)
level_pcg_library_nearest_within :: proc(
	positions: [][3]f32,
	head: map[LEVEL_PCG_CELL]int,
	next: []int,
	position: [3]f32,
	cell_size: f32,
	radius: f32,
) -> (distance: f32, found: bool) {
	cell := level_pcg_cell_of(position, cell_size)
	best := radius * radius
	for dz in i32(-1) ..= i32(1) {
		for dy in i32(-1) ..= i32(1) {
			for dx in i32(-1) ..= i32(1) {
				probe := LEVEL_PCG_CELL{cell.x + dx, cell.y + dy, cell.z + dz}
				node, exists := head[probe]
				if !exists do continue
				for node > 0 {
					index := node - 1
					if index >= 0 && index < len(positions) {
						delta := positions[index] - position
						d2 := delta.x * delta.x + delta.y * delta.y + delta.z * delta.z
						if d2 <= best {
							best = d2
							found = true
						}
					}
					node = next[index]
				}
			}
		}
	}
	if found do distance = f32(math.sqrt(f64(best)))
	return
}

@(private)
level_pcg_eval_distance_filter :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> int {
	source := level_pcg_eval_input_set(env, node, "Points", depth)
	if source < 0 do return -1
	reference := level_pcg_eval_input_set(env, node, "Reference", depth)
	if reference < 0 do return -1
	min_dist := max(level_pcg_config_f32(env.graph, node, "Min Distance", 0), 0)
	max_dist := max(level_pcg_config_f32(env.graph, node, "Max Distance", 1e30), 0)
	if max_dist < min_dist do min_dist, max_dist = max_dist, min_dist
	invert := level_pcg_config_bool(env.graph, node, "Invert", false)
	unbounded := max_dist >= 1e6
	cell_size := unbounded ? max(min_dist, 0.0001) : max(max_dist, 0.0001)
	out := level_pcg_env_new_set(env)
	if out < 0 do return -1
	positions := make([dynamic][3]f32, 0, len(env.sets[reference].points), env.allocator)
	defer delete(positions)
	head: map[LEVEL_PCG_CELL]int
	next := make([dynamic]int, 0, len(env.sets[reference].points), env.allocator)
	defer {
		delete(next)
		if head != nil do delete(head)
	}
	for point in env.sets[reference].points {
		append(&positions, point.position)
		level_pcg_spacing_insert(&head, &next, point.position, cell_size, len(positions) - 1)
	}
	points := &env.sets[out].points
	for point in env.sets[source].points {
		inside := false
		if unbounded {
			if min_dist <= 0 {
				inside = true
			} else {
				_, near := level_pcg_library_nearest_within(
					positions[:], head, next[:], point.position, cell_size, min_dist,
				)
				inside = !near
			}
		} else {
			dist, found := level_pcg_library_nearest_within(
				positions[:], head, next[:], point.position, cell_size, max_dist,
			)
			inside = found && dist >= min_dist
		}
		if invert do inside = !inside
		if !inside {
			level_pcg_eval_record_rejected(env, point, .Distance)
			continue
		}
		append(points, point)
	}
	return out
}

@(private)
level_pcg_eval_tag_filter :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> int {
	source := level_pcg_eval_input_set(env, node, "Points", depth)
	if source < 0 do return -1
	pipeline := level_pcg_config_int(env.graph, node, "Pipeline", -1)
	layer := level_pcg_config_int(env.graph, node, "Layer", -1)
	Filter :: struct {
		pipeline: int,
		layer:    int,
	}
	filter := Filter{pipeline, layer}
	keep :: proc(point: ^LEVEL_PCG_POINT, user: rawptr) -> bool {
		f := cast(^Filter)user
		if f.pipeline >= 0 && int(point.pipeline) != f.pipeline do return false
		if f.layer >= 0 && int(point.layer) != f.layer do return false
		return true
	}
	return level_pcg_eval_copy_filtered(env, source, keep, &filter, .Tag)
}

@(private)
level_pcg_eval_align_surface :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> int {
	source := level_pcg_eval_input_set(env, node, "Points", depth)
	if source < 0 do return -1
	if env.input.terrain == nil || !env.input.terrain.valid || !env.input.terrain.has_heights {
		level_pcg_eval_diag(env, node, "%s needs terrain heights", node.type_name)
		return -1
	}
	out := level_pcg_env_new_set(env)
	if out < 0 do return -1
	offset := level_pcg_config_f32(env.graph, node, "Offset", 0)
	max_tilt := clamp(level_pcg_config_f32(env.graph, node, "Max Tilt Degrees", 45), 0, 180)
	project := level_pcg_config_bool(env.graph, node, "Project to Terrain", true)
	keep_yaw := level_pcg_config_bool(env.graph, node, "Keep Yaw", true)
	points := &env.sets[out].points
	for point in env.sets[source].points {
		height, ok := level_pcg_snapshot_height_at(env.input.terrain, point.position.x, point.position.z)
		if !ok {
			level_pcg_eval_record_rejected(env, point, .Bounds)
			continue
		}
		normal := level_pcg_snapshot_normal_at(env.input.terrain, point.position.x, point.position.z)
		aligned := point
		if project do aligned.position.y = height + offset
		align := level_pcg_variation_align_quat(normal, max_tilt)
		if keep_yaw {
			aligned.rotation = level_pcg_brush_quat_normalize(mth.quat_mul(align, point.rotation))
		} else {
			aligned.rotation = level_pcg_brush_quat_normalize(align)
		}
		aligned.normal = normal
		append(points, aligned)
	}
	return out
}

@(private)
level_pcg_eval_rotate_normal :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> int {
	source := level_pcg_eval_input_set(env, node, "Points", depth)
	if source < 0 do return -1
	out := level_pcg_env_new_set(env)
	if out < 0 do return -1
	max_tilt := clamp(level_pcg_config_f32(env.graph, node, "Max Tilt Degrees", 45), 0, 180)
	keep_yaw := level_pcg_config_bool(env.graph, node, "Keep Yaw", true)
	points := &env.sets[out].points
	for point in env.sets[source].points {
		normal := point.normal
		if mth.vec3_len(normal) <= 1e-5 do normal = {0, 1, 0}
		normal = mth.vec3_norm(normal)
		align := level_pcg_variation_align_quat(normal, max_tilt)
		rotated := point
		if keep_yaw {
			rotated.rotation = level_pcg_brush_quat_normalize(mth.quat_mul(align, point.rotation))
		} else {
			rotated.rotation = level_pcg_brush_quat_normalize(align)
		}
		append(points, rotated)
	}
	return out
}

@(private)
level_pcg_eval_scale_density :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> int {
	source := level_pcg_eval_input_set(env, node, "Points", depth)
	if source < 0 do return -1
	out := level_pcg_env_new_set(env)
	if out < 0 do return -1
	min_scale := max(level_pcg_config_f32(env.graph, node, "Min Scale", 0.5), 0)
	max_scale := max(level_pcg_config_f32(env.graph, node, "Max Scale", 1.5), 0)
	if max_scale < min_scale do min_scale, max_scale = max_scale, min_scale
	density_min := level_pcg_config_f32(env.graph, node, "Density Min", 0)
	density_max := level_pcg_config_f32(env.graph, node, "Density Max", 1)
	if density_max < density_min do density_min, density_max = density_max, density_min
	points := &env.sets[out].points
	for point in env.sets[source].points {
		t := f32(1)
		if density_max > density_min {
			t = clamp((point.density - density_min) / (density_max - density_min), 0, 1)
		}
		multiplier := min_scale + (max_scale - min_scale) * t
		scaled := point
		scaled.scale *= multiplier
		append(points, scaled)
	}
	return out
}

@(private)
level_pcg_eval_copy_transform :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> int {
	source := level_pcg_eval_input_set(env, node, "Points", depth)
	if source < 0 do return -1
	reference := level_pcg_eval_input_set(env, node, "Reference", depth)
	if reference < 0 do return -1
	drop_unmatched := level_pcg_config_bool(env.graph, node, "Drop Unmatched", false)
	copy_normal := level_pcg_config_bool(env.graph, node, "Copy Normal", true)
	out := level_pcg_env_new_set(env)
	if out < 0 do return -1
	by_id := make(map[CoreEditor.Level_Object_ID]int, len(env.sets[reference].points))
	defer delete(by_id)
	for ref, i in env.sets[reference].points {
		if ref.id != CoreEditor.LEVEL_OBJECT_ID_INVALID do by_id[ref.id] = i
	}
	points := &env.sets[out].points
	for point in env.sets[source].points {
		index, found := by_id[point.id]
		if !found || point.id == CoreEditor.LEVEL_OBJECT_ID_INVALID {
			if drop_unmatched {
				level_pcg_eval_record_rejected(env, point, .Transform)
				continue
			}
			append(points, point)
			continue
		}
		ref := env.sets[reference].points[index]
		copied := point
		copied.position = ref.position
		copied.rotation = ref.rotation
		copied.scale = ref.scale
		if copy_normal do copied.normal = ref.normal
		append(points, copied)
	}
	return out
}

@(private)
level_pcg_eval_spacing_guide :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> int {
	source := level_pcg_eval_input_set(env, node, "Points", depth)
	if source < 0 do return -1
	spacing := max(level_pcg_config_f32(env.graph, node, "Spacing", 1), 0.01)
	level_pcg_eval_add_sampler(env, node, LEVEL_PCG_SAMPLER_HINT {
		kind      = .Discs,
		spacing   = spacing,
		id_stable = true,
	})
	out := level_pcg_env_new_set(env)
	if out < 0 do return -1
	points := &env.sets[out].points
	for point in env.sets[source].points do append(points, point)
	return out
}

@(private)
level_pcg_eval_library_node :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> (handled: bool, out: int) {
	if node == nil do return false, -1
	switch node.type_name {
	case LEVEL_PCG_VOLUME_GRID_TYPE:
		return true, level_pcg_eval_volume_grid(env, node, depth)
	case LEVEL_PCG_LEVEL_SOCKETS_TYPE:
		return true, level_pcg_eval_level_sockets(env, node, depth)
	case LEVEL_PCG_MERGE_POINTS_TYPE:
		return true, level_pcg_eval_merge_points(env, node, depth)
	case LEVEL_PCG_DIFFERENCE_TYPE:
		return true, level_pcg_eval_difference(env, node, depth)
	case LEVEL_PCG_INTERSECT_TYPE:
		return true, level_pcg_eval_intersect(env, node, depth)
	case LEVEL_PCG_DENSITY_FILTER_TYPE:
		return true, level_pcg_eval_density_filter(env, node, depth)
	case LEVEL_PCG_TRANSFORM_POINTS_TYPE:
		return true, level_pcg_eval_transform_points(env, node, depth)
	case LEVEL_PCG_PROJECT_TERRAIN_TYPE:
		return true, level_pcg_eval_project_terrain(env, node, depth)
	case LEVEL_PCG_TO_POINT_SET_TYPE, LEVEL_PCG_TO_OBJECT_PIPELINE_TYPE:
		return true, level_pcg_eval_library_conversion(env, node, depth)
	case LEVEL_PCG_DEBUG_TAG_TYPE:
		return true, level_pcg_eval_debug_tag(env, node, depth)
	case LEVEL_PCG_CLUSTER_SCATTER_TYPE:
		return true, level_pcg_eval_cluster_scatter(env, node, depth)
	case LEVEL_PCG_BOUNDS_FILTER_TYPE:
		return true, level_pcg_eval_bounds_filter(env, node, depth)
	case LEVEL_PCG_DISTANCE_FILTER_TYPE:
		return true, level_pcg_eval_distance_filter(env, node, depth)
	case LEVEL_PCG_TAG_FILTER_TYPE:
		return true, level_pcg_eval_tag_filter(env, node, depth)
	case LEVEL_PCG_ALIGN_SURFACE_TYPE:
		return true, level_pcg_eval_align_surface(env, node, depth)
	case LEVEL_PCG_ROTATE_NORMAL_TYPE:
		return true, level_pcg_eval_rotate_normal(env, node, depth)
	case LEVEL_PCG_SCALE_DENSITY_TYPE:
		return true, level_pcg_eval_scale_density(env, node, depth)
	case LEVEL_PCG_COPY_TRANSFORM_TYPE:
		return true, level_pcg_eval_copy_transform(env, node, depth)
	case LEVEL_PCG_SPACING_GUIDE_TYPE:
		return true, level_pcg_eval_spacing_guide(env, node, depth)
	case LEVEL_PCG_SURFACE_SAMPLER_TYPE:
		return true, level_pcg_eval_surface_sampler(env, node, depth)
	case LEVEL_PCG_MESH_TO_POINTS_TYPE:
		return true, level_pcg_eval_mesh_to_points(env, node, depth)
	case LEVEL_PCG_LAYER_MASK_TYPE:
		return true, level_pcg_eval_layer_mask(env, node, depth)
	case LEVEL_PCG_TEXTURE_MASK_TYPE:
		return true, level_pcg_eval_texture_mask(env, node, depth)
	}
	return false, -1
}

level_pcg_texture_channel_valid :: proc(text: string) -> bool {
	clean := strings.trim_space(text)
	for channel in LEVEL_PCG_TEXTURE_CHANNELS {
		if strings.equal_fold(clean, channel) do return true
	}
	return false
}

@(private)
level_pcg_texture_channel_value :: proc(channel: string, r, g, b, a: u8) -> f32 {
	clean := strings.trim_space(channel)
	switch {
	case strings.equal_fold(clean, LEVEL_PCG_TEXTURE_CHANNEL_RED):   return f32(r) / 255
	case strings.equal_fold(clean, LEVEL_PCG_TEXTURE_CHANNEL_GREEN): return f32(g) / 255
	case strings.equal_fold(clean, LEVEL_PCG_TEXTURE_CHANNEL_BLUE):  return f32(b) / 255
	case strings.equal_fold(clean, LEVEL_PCG_TEXTURE_CHANNEL_ALPHA): return f32(a) / 255
	}
	return (0.299 * f32(r) + 0.587 * f32(g) + 0.114 * f32(b)) / 255
}

@(private)
level_pcg_eval_layer_mask :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> int {
	source := level_pcg_eval_input_set(env, node, "Points", depth)
	if source < 0 do return -1
	mask: LEVEL_PCG_SPLAT_LAYER_MASK
	if !level_pcg_splat_mask_from_node(env, node, &mask) do return -1
	snapshot := env.input.terrain
	if !level_pcg_splat_snapshot_has_texels(snapshot) {
		level_pcg_eval_diag(
			env, node, "%s needs terrain splat data; non-terrain samples only match a base/any mask",
			node.type_name,
		)
	}
	inside := max(level_pcg_config_f32(env.graph, node, "Inside Density", 1), 0)
	outside := max(level_pcg_config_f32(env.graph, node, "Outside Density", 1), 0)
	drop_outside := level_pcg_config_bool(env.graph, node, "Drop Outside", false)
	out := level_pcg_env_new_set(env)
	if out < 0 do return -1
	points := &env.sets[out].points
	for point in env.sets[source].points {
		layer, has_terrain := level_pcg_snapshot_splat_layer(
			snapshot, point.position.x, point.position.z,
		)
		matched := level_pcg_splat_mask_matches(mask, layer, has_terrain)
		if !matched && drop_outside {
			level_pcg_eval_record_rejected(env, point, .Splat)
			continue
		}
		masked := point
		masked.density *= matched ? inside : outside
		append(points, masked)
	}
	return out
}

@(private)
level_pcg_eval_texture_mask :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> int {
	source := level_pcg_eval_input_set(env, node, "Points", depth)
	if source < 0 do return -1
	texture_text, has_texture := level_pcg_config_text(env.graph, node, "Texture")
	texture_source := has_texture ? strings.trim_space(texture_text) : ""
	if len(texture_source) == 0 {
		level_pcg_eval_diag(env, node, "%s needs a Texture source", node.type_name)
		return -1
	}
	channel := LEVEL_PCG_TEXTURE_CHANNEL_LUMINANCE
	if text, has_channel := level_pcg_config_text(env.graph, node, "Channel"); has_channel {
		trimmed := strings.trim_space(text)
		if len(trimmed) > 0 do channel = trimmed
	}
	if !level_pcg_texture_channel_valid(channel) {
		level_pcg_eval_diag(env, node, "%s has unknown channel '%s'", node.type_name, channel)
		return -1
	}
	texture_path: string
	if filepath.is_abs(texture_source) {
		texture_path = strings.clone(texture_source, env.allocator)
	} else if len(env.input.asset_root) > 0 {
		joined, join_err := filepath.join({env.input.asset_root, texture_source}, env.allocator)
		if join_err != nil {
			level_pcg_eval_diag(env, node, "%s could not resolve texture '%s'", node.type_name, texture_source)
			return -1
		}
		texture_path = joined
	} else {
		level_pcg_eval_diag(env, node, "%s has no asset root to resolve texture '%s'", node.type_name, texture_source)
		return -1
	}
	defer delete(texture_path, env.allocator)
	data, read_err := os.read_entire_file(texture_path, env.allocator)
	if read_err != nil || len(data) == 0 {
		if data != nil do delete(data, env.allocator)
		level_pcg_eval_diag(env, node, "%s could not read texture '%s'", node.type_name, texture_source)
		return -1
	}
	defer delete(data, env.allocator)
	view, parsed := formats.btex_view_parse(data, env.allocator)
	if !parsed {
		level_pcg_eval_diag(env, node, "%s could not parse texture '%s'", node.type_name, texture_source)
		return -1
	}
	defer formats.btex_view_destroy(&view)
	pixels, decoded := formats.btex_decode_mip_rgba8(&view, 0, env.allocator)
	if !decoded || len(view.mips) == 0 {
		if pixels != nil do delete(pixels, env.allocator)
		level_pcg_eval_diag(env, node, "%s could not decode texture '%s'", node.type_name, texture_source)
		return -1
	}
	defer delete(pixels, env.allocator)
	width := int(view.mips[0].width)
	height := int(view.mips[0].height)
	if width <= 0 || height <= 0 || len(pixels) < width * height * 4 {
		level_pcg_eval_diag(env, node, "%s texture '%s' has no usable pixels", node.type_name, texture_source)
		return -1
	}
	bounds, have_bounds := level_pcg_library_bounds(env)
	if !have_bounds {
		level_pcg_eval_diag(env, node, "%s needs generator bounds or a terrain region", node.type_name)
		return -1
	}
	threshold := level_pcg_config_f32(env.graph, node, "Threshold", 0.5)
	invert := level_pcg_config_bool(env.graph, node, "Invert", false)
	density_scale := max(level_pcg_config_f32(env.graph, node, "Density Scale", 1), 0)
	drop_below := level_pcg_config_bool(env.graph, node, "Drop Below", false)
	extent_x := max(bounds.max.x - bounds.min.x, 1e-5)
	extent_z := max(bounds.max.z - bounds.min.z, 1e-5)
	out := level_pcg_env_new_set(env)
	if out < 0 do return -1
	points := &env.sets[out].points
	for point in env.sets[source].points {
		u := clamp((point.position.x - bounds.min.x) / extent_x, 0, 1)
		v := clamp((point.position.z - bounds.min.z) / extent_z, 0, 1)
		tx := clamp(int(math.floor(f64(u) * f64(width))), 0, width - 1)
		tz := clamp(int(math.floor(f64(v) * f64(height))), 0, height - 1)
		pixel := (tz * width + tx) * 4
		value := level_pcg_texture_channel_value(
			channel, pixels[pixel], pixels[pixel + 1], pixels[pixel + 2], pixels[pixel + 3],
		)
		pass := value >= threshold
		if invert do pass = !pass
		if !pass && drop_below {
			level_pcg_eval_record_rejected(env, point, .Texture)
			continue
		}
		masked := point
		if pass do masked.density *= density_scale
		append(points, masked)
	}
	return out
}

// level_pcg_register_library_nodes installs the expanded catalog on the model.
@(private)
level_pcg_register_library_nodes :: proc(model: ^NG.Node_Graph) {
	if model == nil do return
	point_in := level_pcg_library_input("Points", LEVEL_PCG_TYPE_POINTS)
	point_out := level_pcg_library_output("Points", LEVEL_PCG_TYPE_POINTS)
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_VOLUME_GRID_TYPE, "Sampling",
		"Deterministic 3D grid over the bounds with optional terrain projection",
		nil,
		[]NG.Graph_Port_Desc{point_out},
		[]NG.Graph_Config_Entry{
			{key = "Spacing", value = NG.Graph_Value(f32(4))},
			{key = "Height Spacing", value = NG.Graph_Value(f32(4))},
			{key = "Jitter", value = NG.Graph_Value(f32(0))},
			{key = "Seed", value = NG.Graph_Value(i32(0))},
			{key = "Project To Terrain", value = NG.Graph_Value(false)},
		},
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_LEVEL_SOCKETS_TYPE, "Sampling",
		"Emits points from the level's named sockets with optional name/category filters",
		nil,
		[]NG.Graph_Port_Desc{point_out},
		[]NG.Graph_Config_Entry{
			{key = "Name Filter", value = NG.Graph_Value("")},
			{key = "Category Filter", value = NG.Graph_Value("")},
		},
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_MERGE_POINTS_TYPE, "Set Operation",
		"Concatenates two point sets with optional stable-identity deduplication",
		[]NG.Graph_Port_Desc{
			level_pcg_library_input("A", LEVEL_PCG_TYPE_POINTS),
			level_pcg_library_input("B", LEVEL_PCG_TYPE_POINTS),
		},
		[]NG.Graph_Port_Desc{point_out},
		[]NG.Graph_Config_Entry{
			{key = "Deduplicate", value = NG.Graph_Value(false)},
		},
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_DIFFERENCE_TYPE, "Set Operation",
		"Keeps points of A that have no point of B within Distance",
		[]NG.Graph_Port_Desc{
			level_pcg_library_input("A", LEVEL_PCG_TYPE_POINTS),
			level_pcg_library_input("B", LEVEL_PCG_TYPE_POINTS),
		},
		[]NG.Graph_Port_Desc{point_out},
		[]NG.Graph_Config_Entry{
			{key = "Distance", value = NG.Graph_Value(f32(1))},
		},
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_INTERSECT_TYPE, "Set Operation",
		"Keeps points of A that have a point of B within Distance",
		[]NG.Graph_Port_Desc{
			level_pcg_library_input("A", LEVEL_PCG_TYPE_POINTS),
			level_pcg_library_input("B", LEVEL_PCG_TYPE_POINTS),
		},
		[]NG.Graph_Port_Desc{point_out},
		[]NG.Graph_Config_Entry{
			{key = "Distance", value = NG.Graph_Value(f32(1))},
		},
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_DENSITY_FILTER_TYPE, "Filter",
		"Keeps points whose density is inside a range",
		[]NG.Graph_Port_Desc{point_in},
		[]NG.Graph_Port_Desc{point_out},
		[]NG.Graph_Config_Entry{
			{key = "Min", value = NG.Graph_Value(f32(0))},
			{key = "Max", value = NG.Graph_Value(f32(1e30))},
		},
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_TRANSFORM_POINTS_TYPE, "Transform",
		"Applies a fixed offset, rotation, scale and density scale to every point",
		[]NG.Graph_Port_Desc{point_in},
		[]NG.Graph_Port_Desc{point_out},
		[]NG.Graph_Config_Entry{
			{key = "Offset X", value = NG.Graph_Value(f32(0))},
			{key = "Offset Y", value = NG.Graph_Value(f32(0))},
			{key = "Offset Z", value = NG.Graph_Value(f32(0))},
			{key = "Yaw", value = NG.Graph_Value(f32(0))},
			{key = "Pitch", value = NG.Graph_Value(f32(0))},
			{key = "Roll", value = NG.Graph_Value(f32(0))},
			{key = "Scale X", value = NG.Graph_Value(f32(1))},
			{key = "Scale Y", value = NG.Graph_Value(f32(1))},
			{key = "Scale Z", value = NG.Graph_Value(f32(1))},
			{key = "Density Scale", value = NG.Graph_Value(f32(1))},
		},
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_PROJECT_TERRAIN_TYPE, "Transform",
		"Projects points onto the terrain height and optionally aligns them to the surface normal",
		[]NG.Graph_Port_Desc{point_in},
		[]NG.Graph_Port_Desc{point_out},
		[]NG.Graph_Config_Entry{
			{key = "Offset", value = NG.Graph_Value(f32(0))},
			{key = "Align to Surface", value = NG.Graph_Value(false)},
			{key = "Max Tilt Degrees", value = NG.Graph_Value(f32(45))},
		},
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_TO_POINT_SET_TYPE, "Conversion",
		"Explicit object-pipeline to point-set conversion",
		[]NG.Graph_Port_Desc{level_pcg_library_input("Object Pipeline", LEVEL_PCG_TYPE_OBJECT_PIPELINE)},
		[]NG.Graph_Port_Desc{level_pcg_library_output("Points", LEVEL_PCG_TYPE_POINTS)},
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_TO_OBJECT_PIPELINE_TYPE, "Conversion",
		"Explicit point-set to object-pipeline conversion",
		[]NG.Graph_Port_Desc{level_pcg_library_input("Points", LEVEL_PCG_TYPE_POINTS)},
		[]NG.Graph_Port_Desc{level_pcg_library_output("Object Pipeline", LEVEL_PCG_TYPE_OBJECT_PIPELINE)},
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_DEBUG_TAG_TYPE, "Debug",
		"Tags points with a pipeline/layer id so ghost debug colours show the branch",
		[]NG.Graph_Port_Desc{point_in},
		[]NG.Graph_Port_Desc{point_out},
		[]NG.Graph_Config_Entry{
			{key = "Pipeline", value = NG.Graph_Value(i32(1))},
			{key = "Layer", value = NG.Graph_Value(i32(0))},
		},
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_CLUSTER_SCATTER_TYPE, "Sampling",
		"Deterministic cluster scatter over bounds or terrain with a cluster radius",
		nil,
		[]NG.Graph_Port_Desc{point_out},
		[]NG.Graph_Config_Entry{
			{key = "Clusters", value = NG.Graph_Value(i32(8))},
			{key = "Points Per Cluster", value = NG.Graph_Value(i32(6))},
			{key = "Cluster Radius", value = NG.Graph_Value(f32(4))},
			{key = "Min Spacing", value = NG.Graph_Value(f32(0))},
			{key = "Seed", value = NG.Graph_Value(i32(0))},
		},
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_BOUNDS_FILTER_TYPE, "Filter",
		"Keeps points inside the bounds (or outside when Invert is set) with padding",
		[]NG.Graph_Port_Desc{point_in},
		[]NG.Graph_Port_Desc{point_out},
		[]NG.Graph_Config_Entry{
			{key = "Padding", value = NG.Graph_Value(f32(0))},
			{key = "Invert", value = NG.Graph_Value(false)},
		},
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_DISTANCE_FILTER_TYPE, "Filter",
		"Keeps points whose nearest Reference point distance is inside a range",
		[]NG.Graph_Port_Desc{
			level_pcg_library_input("Points", LEVEL_PCG_TYPE_POINTS),
			level_pcg_library_input("Reference", LEVEL_PCG_TYPE_POINTS),
		},
		[]NG.Graph_Port_Desc{point_out},
		[]NG.Graph_Config_Entry{
			{key = "Min Distance", value = NG.Graph_Value(f32(0))},
			{key = "Max Distance", value = NG.Graph_Value(f32(1e30))},
			{key = "Invert", value = NG.Graph_Value(false)},
		},
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_TAG_FILTER_TYPE, "Filter",
		"Keeps points matching a pipeline and/or layer tag (-1 matches any)",
		[]NG.Graph_Port_Desc{point_in},
		[]NG.Graph_Port_Desc{point_out},
		[]NG.Graph_Config_Entry{
			{key = "Pipeline", value = NG.Graph_Value(i32(-1))},
			{key = "Layer", value = NG.Graph_Value(i32(-1))},
		},
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_ALIGN_SURFACE_TYPE, "Transform",
		"Samples the terrain surface normal and aligns point rotation to it",
		[]NG.Graph_Port_Desc{point_in},
		[]NG.Graph_Port_Desc{point_out},
		[]NG.Graph_Config_Entry{
			{key = "Offset", value = NG.Graph_Value(f32(0))},
			{key = "Project to Terrain", value = NG.Graph_Value(true)},
			{key = "Keep Yaw", value = NG.Graph_Value(true)},
			{key = "Max Tilt Degrees", value = NG.Graph_Value(f32(45))},
		},
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_ROTATE_NORMAL_TYPE, "Transform",
		"Aligns point rotation to each point's stored surface normal",
		[]NG.Graph_Port_Desc{point_in},
		[]NG.Graph_Port_Desc{point_out},
		[]NG.Graph_Config_Entry{
			{key = "Keep Yaw", value = NG.Graph_Value(true)},
			{key = "Max Tilt Degrees", value = NG.Graph_Value(f32(45))},
		},
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_SCALE_DENSITY_TYPE, "Transform",
		"Multiplies point scale by a range mapped from point density",
		[]NG.Graph_Port_Desc{point_in},
		[]NG.Graph_Port_Desc{point_out},
		[]NG.Graph_Config_Entry{
			{key = "Min Scale", value = NG.Graph_Value(f32(0.5))},
			{key = "Max Scale", value = NG.Graph_Value(f32(1.5))},
			{key = "Density Min", value = NG.Graph_Value(f32(0))},
			{key = "Density Max", value = NG.Graph_Value(f32(1))},
		},
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_COPY_TRANSFORM_TYPE, "Transform",
		"Copies transform from Reference points with matching stable point IDs",
		[]NG.Graph_Port_Desc{
			level_pcg_library_input("Points", LEVEL_PCG_TYPE_POINTS),
			level_pcg_library_input("Reference", LEVEL_PCG_TYPE_POINTS),
		},
		[]NG.Graph_Port_Desc{point_out},
		[]NG.Graph_Config_Entry{
			{key = "Drop Unmatched", value = NG.Graph_Value(false)},
			{key = "Copy Normal", value = NG.Graph_Value(true)},
		},
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_SPACING_GUIDE_TYPE, "Debug",
		"Passes points through and contributes a spacing-guide hint for ghosts",
		[]NG.Graph_Port_Desc{point_in},
		[]NG.Graph_Port_Desc{point_out},
		[]NG.Graph_Config_Entry{
			{key = "Spacing", value = NG.Graph_Value(f32(1))},
		},
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_LAYER_MASK_TYPE, "Filter",
		"Scales point density by a multi-layer terrain splat mask and optionally drops non-matching points",
		[]NG.Graph_Port_Desc{point_in},
		[]NG.Graph_Port_Desc{point_out},
		[]NG.Graph_Config_Entry{
			{
				key = LEVEL_PCG_SPLAT_MODE_KEY,
				value = NG.Graph_Value(LEVEL_PCG_SPLAT_MODE_SELECTED),
				options = LEVEL_PCG_SPLAT_MODE_OPTIONS[:],
			},
			{key = LEVEL_PCG_SPLAT_LAYERS_KEY, value = NG.Graph_Value("Layer 1")},
			{key = "Inside Density", value = NG.Graph_Value(f32(1))},
			{key = "Outside Density", value = NG.Graph_Value(f32(1))},
			{key = "Drop Outside", value = NG.Graph_Value(false)},
		},
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_TEXTURE_MASK_TYPE, "Filter",
		"Samples a cooked texture channel over the bounds and scales density or drops points below the threshold",
		[]NG.Graph_Port_Desc{point_in},
		[]NG.Graph_Port_Desc{point_out},
		[]NG.Graph_Config_Entry{
			{key = "Texture", value = NG.Graph_Value("")},
			{
				key = "Channel",
				value = NG.Graph_Value(LEVEL_PCG_TEXTURE_CHANNEL_LUMINANCE),
				options = LEVEL_PCG_TEXTURE_CHANNELS[:],
			},
			{key = "Threshold", value = NG.Graph_Value(f32(0.5))},
			{key = "Invert", value = NG.Graph_Value(false)},
			{key = "Density Scale", value = NG.Graph_Value(f32(1))},
			{key = "Drop Below", value = NG.Graph_Value(false)},
		},
	))
}
