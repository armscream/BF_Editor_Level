// UE5-style PCG node expansion: random point generation, multi-input spatial
// merge/union/intersection, point-copy/pruning/bounds modifications, point
// filtering by reference or index range, normal-derived density, Param outputs
// (Get Point Count / Get Graph Parameter), Select and Debug pass-through
// nodes, plus UE5-named aliases for existing samplers and outputs.
package BF_Editor_Level

import "core:math"
import "core:strings"
import CoreEditor "../../Core/Editor"
import mth "../../Core/BF_Math"
import NG "../../Modules/BF_UI/facade"

LEVEL_PCG_GENERATE_POINTS_TYPE :: "Generate Points"
LEVEL_PCG_CREATE_POINTS_TYPE :: "Create Points"
LEVEL_PCG_VOLUME_SAMPLER_TYPE :: "Volume Sampler"
LEVEL_PCG_SPLINE_SAMPLER_TYPE :: "Spline Sampler"
LEVEL_PCG_GET_LANDSCAPE_DATA_TYPE :: "Get Landscape Data"
LEVEL_PCG_GET_SPLINE_DATA_TYPE :: "Get Spline Data"
LEVEL_PCG_MERGE_TYPE :: "Merge"
LEVEL_PCG_UNION_TYPE :: "Union"
LEVEL_PCG_INTERSECTION_TYPE :: "Intersection"
LEVEL_PCG_COPY_POINTS_TYPE :: "Copy Points"
LEVEL_PCG_SELF_PRUNING_TYPE :: "Self Pruning"
LEVEL_PCG_BOUNDS_MODIFIER_TYPE :: "Bounds Modifier"
LEVEL_PCG_DISTRIBUTE_POINTS_TYPE :: "Distribute Points"
LEVEL_PCG_PROJECT_POINTS_TYPE :: "Project Points"
LEVEL_PCG_POINT_FILTER_TYPE :: "Point Filter"
LEVEL_PCG_POINT_FILTER_RANGE_TYPE :: "Point Filter Range"
LEVEL_PCG_SELECT_TYPE :: "Select"
LEVEL_PCG_NORMAL_TO_DENSITY_TYPE :: "Normal To Density"
LEVEL_PCG_GET_POINT_COUNT_TYPE :: "Get Point Count"
LEVEL_PCG_GET_GRAPH_PARAMETER_TYPE :: "Get Graph Parameter"
LEVEL_PCG_DEBUG_DRAW_TYPE :: "Debug Draw"
LEVEL_PCG_LOG_TYPE :: "Log"
LEVEL_PCG_IF_TYPE :: "If"

@(private)
level_pcg_ue5_input_all_sets :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	name: string,
	depth: int,
) -> (handles: [dynamic]int, ok: bool) {
	handles = make([dynamic]int, 0, 2, env.allocator)
	port := level_pcg_input_port(node, name)
	if port == nil {
		level_pcg_eval_diag(env, node, "%s is missing the '%s' input", node.type_name, name)
		return handles, false
	}
	for &wire in env.graph.wires {
		if !wire.alive || wire.to_node != node.id || wire.to_port != port.id do continue
		source := NG.Node_Graph_Node_Of(env.graph, wire.from_node)
		if source == nil {
			level_pcg_eval_diag(env, node, "'%s' is wired from a missing node", name)
			return handles, false
		}
		handle := level_pcg_eval_node_output(env, source, wire.from_port, depth + 1)
		if handle < 0 do return handles, false
		append(&handles, handle)
	}
	return handles, true
}

@(private)
level_pcg_ue5_optional_input_set :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	name: string,
	depth: int,
) -> (handle: int, connected: bool, ok: bool) {
	port := level_pcg_input_port(node, name)
	if port == nil do return -1, false, true
	for &wire in env.graph.wires {
		if !wire.alive || wire.to_node != node.id || wire.to_port != port.id do continue
		source := NG.Node_Graph_Node_Of(env.graph, wire.from_node)
		if source == nil {
			level_pcg_eval_diag(env, node, "'%s' is wired from a missing node", name)
			return -1, true, false
		}
		result := level_pcg_eval_node_output(env, source, wire.from_port, depth + 1)
		if result < 0 do return -1, true, false
		return result, true, true
	}
	return -1, false, true
}

@(private)
level_pcg_ue5_points_input :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	name: string,
	depth: int,
) -> int {
	handle := level_pcg_eval_input_set(env, node, name, depth)
	if handle < 0 do return -1
	if handle >= len(env.sets) || env.sets[handle].kind != .Points {
		level_pcg_eval_diag(env, node, "%s input '%s' expects Point data", node.type_name, name)
		return -1
	}
	return handle
}

@(private)
level_pcg_ue5_param_input :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	name: string,
	depth: int,
) -> (value: LEVEL_PCG_PARAM_VALUE, ok: bool) {
	handle := level_pcg_eval_input_set(env, node, name, depth)
	if handle < 0 do return {}, false
	if handle >= len(env.sets) || env.sets[handle].kind != .Param {
		level_pcg_eval_diag(env, node, "%s input '%s' expects Param data", node.type_name, name)
		return {}, false
	}
	return env.sets[handle].param, true
}

@(private)
level_pcg_env_new_param :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	value: LEVEL_PCG_PARAM_VALUE,
) -> int {
	stored := value
	if len(value.string_value) > 0 do stored.string_value = strings.clone(value.string_value, env.allocator)
	append(&env.sets, LEVEL_PCG_POINT_SET {
		kind  = .Param,
		param = stored,
	})
	return len(env.sets) - 1
}

@(private)
level_pcg_eval_generate_points :: proc(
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
	extent_y := bounds.max.y - bounds.min.y
	extent_z := bounds.max.z - bounds.min.z
	if !(extent_x > 0) || !(extent_z > 0) {
		level_pcg_eval_diag(env, node, "%s bounds have no area", node.type_name)
		return -1
	}
	count := clamp(level_pcg_config_int(env.graph, node, "Count", 32), 1, LEVEL_PCG_MAX_POINTS)
	config_seed := u64(u32(level_pcg_config_int(env.graph, node, "Seed", 0)))
	project := level_pcg_config_bool(env.graph, node, "Project To Terrain", true)
	offset := level_pcg_config_f32(env.graph, node, "Offset", 0)
	out := level_pcg_env_new_set(env)
	if out < 0 do return -1
	level_pcg_eval_add_sampler(env, node, LEVEL_PCG_SAMPLER_HINT {
		kind        = .Scatter,
		count       = count,
		have_bounds = true,
		bounds      = bounds,
		id_stable   = true,
	})
	points := &env.sets[out].points
	base_seed := env.input.seed ~ config_seed
	use_terrain := project && env.input.terrain != nil &&
		env.input.terrain.valid && env.input.terrain.has_heights
	for i in 0 ..< count {
		sample_index := u64(i)
		rng := level_pcg_hash_combine(
			base_seed, level_pcg_hash_combine(u64(node.id.index), sample_index),
		)
		x := bounds.min.x + level_pcg_rng_unit(&rng) * extent_x
		z := bounds.min.z + level_pcg_rng_unit(&rng) * extent_z
		y := bounds.min.y
		normal := [3]f32{0, 1, 0}
		if use_terrain {
			height, ok := level_pcg_snapshot_height_at(env.input.terrain, x, z)
			if !ok do continue
			y = height + offset
			normal = level_pcg_snapshot_normal_at(env.input.terrain, x, z)
		} else {
			y = bounds.min.y + level_pcg_rng_unit(&rng) * extent_y
		}
		point_seed := level_pcg_hash_combine(
			base_seed, level_pcg_hash_combine(u64(node.id.index), sample_index),
		)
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
	return out
}

@(private)
level_pcg_eval_merge :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> int {
	handles, ok := level_pcg_ue5_input_all_sets(env, node, "In", depth)
	defer delete(handles)
	if !ok do return -1
	if len(handles) == 0 {
		level_pcg_eval_diag(env, node, "Merge input 'In' is not connected")
		return -1
	}
	out := level_pcg_env_new_set(env)
	if out < 0 do return -1
	points := &env.sets[out].points
	truncated := false
	for handle in handles {
		if handle < 0 || handle >= len(env.sets) || env.sets[handle].kind != .Points {
			level_pcg_eval_diag(env, node, "Merge input 'In' expects Point data")
			return -1
		}
		for point in env.sets[handle].points {
			if len(points) >= LEVEL_PCG_MAX_POINTS {
				truncated = true
				break
			}
			append(points, point)
		}
		if truncated do break
	}
	if truncated {
		level_pcg_eval_diag(
			env, node, "%s exceeds the %d point budget; truncated",
			node.type_name, LEVEL_PCG_MAX_POINTS,
		)
	}
	return out
}

@(private)
level_pcg_eval_union :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> int {
	source := level_pcg_ue5_points_input(env, node, "Source", depth)
	if source < 0 do return -1
	other := level_pcg_ue5_points_input(env, node, "Union", depth)
	if other < 0 do return -1
	out := level_pcg_env_new_set(env)
	if out < 0 do return -1
	points := &env.sets[out].points
	seen := make(map[CoreEditor.Level_Object_ID]bool)
	defer delete(seen)
	truncated := false
	for handle in ([2]int{source, other}) {
		for point in env.sets[handle].points {
			if len(points) >= LEVEL_PCG_MAX_POINTS {
				truncated = true
				break
			}
			if point.id != CoreEditor.LEVEL_OBJECT_ID_INVALID {
				if seen[point.id] do continue
				seen[point.id] = true
			}
			append(points, point)
		}
		if truncated do break
	}
	if truncated {
		level_pcg_eval_diag(
			env, node, "%s exceeds the %d point budget; truncated",
			node.type_name, LEVEL_PCG_MAX_POINTS,
		)
	}
	return out
}

@(private)
level_pcg_eval_intersection_alias :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> int {
	source := level_pcg_ue5_points_input(env, node, "Source", depth)
	if source < 0 do return -1
	intersection := level_pcg_ue5_points_input(env, node, "Intersection", depth)
	if intersection < 0 do return -1
	radius := max(level_pcg_config_f32(env.graph, node, "Distance", 1), 0.0001)
	out := level_pcg_env_new_set(env)
	if out < 0 do return -1
	positions := make([dynamic][3]f32, 0, len(env.sets[intersection].points), env.allocator)
	defer delete(positions)
	head: map[LEVEL_PCG_CELL]int
	next := make([dynamic]int, 0, len(env.sets[intersection].points), env.allocator)
	defer {
		delete(next)
		if head != nil do delete(head)
	}
	for point in env.sets[intersection].points {
		append(&positions, point.position)
		level_pcg_spacing_insert(&head, &next, point.position, radius, len(positions) - 1)
	}
	points := &env.sets[out].points
	for point in env.sets[source].points {
		if !level_pcg_library_any_within(positions[:], head, next[:], point.position, radius) {
			level_pcg_eval_record_rejected(env, point, .Overlap)
			continue
		}
		append(points, point)
	}
	return out
}

@(private)
level_pcg_eval_copy_points :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> int {
	source := level_pcg_ue5_points_input(env, node, "Points", depth)
	if source < 0 do return -1
	copies := clamp(level_pcg_config_int(env.graph, node, "Copies", 2), 1, 64)
	radius := max(level_pcg_config_f32(env.graph, node, "Radius", 0), 0)
	offset := level_pcg_config_f32(env.graph, node, "Offset", 0)
	config_seed := u64(u32(level_pcg_config_int(env.graph, node, "Seed", 0)))
	project := level_pcg_config_bool(env.graph, node, "Project To Terrain", false)
	out := level_pcg_env_new_set(env)
	if out < 0 do return -1
	points := &env.sets[out].points
	base_seed := env.input.seed ~ config_seed
	sample_counter := u64(0)
	truncated := false
	for point in env.sets[source].points {
		for copy_index in 0 ..< copies {
			if len(points) >= LEVEL_PCG_MAX_POINTS {
				truncated = true
				break
			}
			copied := point
			if copy_index > 0 {
				rng := level_pcg_hash_combine(
					point.seed ~ base_seed,
					level_pcg_hash_combine(u64(node.id.index), u64(copy_index)),
				)
				copied.position += {
					(level_pcg_rng_unit(&rng) * 2 - 1) * radius,
					(level_pcg_rng_unit(&rng) * 2 - 1) * radius,
					(level_pcg_rng_unit(&rng) * 2 - 1) * radius,
				}
				copied.seed = level_pcg_hash_combine(
					point.seed,
					level_pcg_hash_combine(u64(node.id.index), u64(copy_index) + 1),
				)
				copied.id = level_pcg_make_point_id(
					env.input.generator_id, node.id.index, point.source, sample_counter,
				)
			}
			if project && env.input.terrain != nil &&
			   env.input.terrain.valid && env.input.terrain.has_heights {
				if height, ok := level_pcg_snapshot_height_at(
					env.input.terrain, copied.position.x, copied.position.z,
				); ok {
					copied.position.y = height + offset
					copied.normal = level_pcg_snapshot_normal_at(
						env.input.terrain, copied.position.x, copied.position.z,
					)
				}
			}
			append(points, copied)
			sample_counter += 1
		}
		if truncated do break
	}
	if truncated {
		level_pcg_eval_diag(
			env, node, "%s exceeds the %d point budget; truncated",
			node.type_name, LEVEL_PCG_MAX_POINTS,
		)
	}
	return out
}

@(private)
level_pcg_eval_self_pruning :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> int {
	source := level_pcg_ue5_points_input(env, node, "Points", depth)
	if source < 0 do return -1
	min_distance := max(level_pcg_config_f32(env.graph, node, "Distance", 0.5), 0)
	out := level_pcg_env_new_set(env)
	if out < 0 do return -1
	points := &env.sets[out].points
	positions := make([dynamic][3]f32, 0, len(env.sets[source].points), env.allocator)
	defer delete(positions)
	head: map[LEVEL_PCG_CELL]int
	next := make([dynamic]int, 0, len(env.sets[source].points), env.allocator)
	defer {
		delete(next)
		if head != nil do delete(head)
	}
	for point in env.sets[source].points {
		if min_distance > 0 &&
		   !level_pcg_spacing_accepts(positions[:], head, next[:], point.position, min_distance) {
			level_pcg_eval_record_rejected(env, point, .Overlap)
			continue
		}
		append(&positions, point.position)
		if min_distance > 0 {
			level_pcg_spacing_insert(
				&head, &next, point.position, min_distance, len(positions) - 1,
			)
		}
		append(points, point)
	}
	return out
}

@(private)
level_pcg_eval_bounds_modifier :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> int {
	source := level_pcg_ue5_points_input(env, node, "Points", depth)
	if source < 0 do return -1
	bounds, have_bounds := level_pcg_library_bounds(env)
	if !have_bounds {
		level_pcg_eval_diag(env, node, "%s needs generator bounds or a terrain region", node.type_name)
		return -1
	}
	padding := level_pcg_config_f32(env.graph, node, "Padding", 0)
	clamp_points := level_pcg_config_bool(env.graph, node, "Clamp", true)
	expanded := mth.AABB {
		min = bounds.min - {padding, padding, padding},
		max = bounds.max + {padding, padding, padding},
	}
	lo := [3]f32{
		min(expanded.min.x, expanded.max.x),
		min(expanded.min.y, expanded.max.y),
		min(expanded.min.z, expanded.max.z),
	}
	hi := [3]f32{
		max(expanded.min.x, expanded.max.x),
		max(expanded.min.y, expanded.max.y),
		max(expanded.min.z, expanded.max.z),
	}
	out := level_pcg_env_new_set(env)
	if out < 0 do return -1
	points := &env.sets[out].points
	for point in env.sets[source].points {
		inside := point.position.x >= lo.x && point.position.x <= hi.x &&
			point.position.y >= lo.y && point.position.y <= hi.y &&
			point.position.z >= lo.z && point.position.z <= hi.z
		if inside {
			append(points, point)
			continue
		}
		if !clamp_points {
			level_pcg_eval_record_rejected(env, point, .Bounds)
			continue
		}
		clamped := point
		clamped.position.x = clamp(clamped.position.x, lo.x, hi.x)
		clamped.position.y = clamp(clamped.position.y, lo.y, hi.y)
		clamped.position.z = clamp(clamped.position.z, lo.z, hi.z)
		append(points, clamped)
	}
	return out
}

@(private)
level_pcg_eval_distribute_points :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> int {
	source := level_pcg_ue5_points_input(env, node, "Points", depth)
	if source < 0 do return -1
	target, target_connected, target_ok := level_pcg_ue5_optional_input_set(
		env, node, "Target", depth,
	)
	if !target_ok do return -1
	anchors := source
	if target_connected {
		if target < 0 || target >= len(env.sets) || env.sets[target].kind != .Points {
			level_pcg_eval_diag(env, node, "Distribute Points input 'Target' expects Point data")
			return -1
		}
		anchors = target
	}
	bounds, have_bounds := level_pcg_library_bounds(env)
	count := clamp(level_pcg_config_int(env.graph, node, "Count", 4), 1, 1024)
	radius := max(level_pcg_config_f32(env.graph, node, "Radius", 2), 0)
	offset := level_pcg_config_f32(env.graph, node, "Offset", 0)
	config_seed := u64(u32(level_pcg_config_int(env.graph, node, "Seed", 0)))
	project := level_pcg_config_bool(env.graph, node, "Project To Terrain", true)
	out := level_pcg_env_new_set(env)
	if out < 0 do return -1
	points := &env.sets[out].points
	base_seed := env.input.seed ~ config_seed
	sample_index := u64(0)
	truncated := false
	for anchor in env.sets[anchors].points {
		for i in 0 ..< count {
			if len(points) >= LEVEL_PCG_MAX_POINTS {
				truncated = true
				break
			}
			rng := level_pcg_hash_combine(
				anchor.seed ~ base_seed,
				level_pcg_hash_combine(u64(node.id.index), sample_index),
			)
			angle := level_pcg_rng_unit(&rng) * 2 * f32(math.PI)
			r := radius * f32(math.sqrt(f64(level_pcg_rng_unit(&rng))))
			position := anchor.position
			position.x += f32(math.cos(f64(angle))) * r
			position.z += f32(math.sin(f64(angle))) * r
			if have_bounds && !level_pcg_point_in_aabb(position, bounds) {
				sample_index += 1
				continue
			}
			normal := anchor.normal
			if project && env.input.terrain != nil &&
			   env.input.terrain.valid && env.input.terrain.has_heights {
				height, ok := level_pcg_snapshot_height_at(env.input.terrain, position.x, position.z)
				if !ok {
					sample_index += 1
					continue
				}
				position.y = height + offset
				normal = level_pcg_snapshot_normal_at(env.input.terrain, position.x, position.z)
			}
			point_seed := level_pcg_hash_combine(
				base_seed, level_pcg_hash_combine(u64(node.id.index), sample_index),
			)
			append(points, LEVEL_PCG_POINT {
				id       = level_pcg_make_point_id(
					env.input.generator_id, node.id.index, anchor.source, sample_index,
				),
				position = position,
				rotation = anchor.rotation,
				scale    = anchor.scale,
				normal   = normal,
				density  = anchor.density,
				seed     = point_seed,
				source   = anchor.source,
			})
			sample_index += 1
		}
		if truncated do break
	}
	if truncated {
		level_pcg_eval_diag(
			env, node, "%s exceeds the %d point budget; truncated",
			node.type_name, LEVEL_PCG_MAX_POINTS,
		)
	}
	return out
}

@(private)
level_pcg_eval_point_filter :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> int {
	source := level_pcg_ue5_points_input(env, node, "Points", depth)
	if source < 0 do return -1
	filter_handles, filter_ok := level_pcg_ue5_input_all_sets(env, node, "Filter", depth)
	defer delete(filter_handles)
	if !filter_ok do return -1
	if len(filter_handles) == 0 {
		level_pcg_eval_diag(env, node, "Point Filter input 'Filter' is not connected")
		return -1
	}
	min_distance := max(level_pcg_config_f32(env.graph, node, "Min Distance", 0), 0)
	max_distance := max(level_pcg_config_f32(env.graph, node, "Max Distance", 1e30), 0)
	if max_distance < min_distance do min_distance, max_distance = max_distance, min_distance
	invert := level_pcg_config_bool(env.graph, node, "Invert", false)
	positions := make([dynamic][3]f32, 0, 8, env.allocator)
	defer delete(positions)
	for handle in filter_handles {
		if handle < 0 || handle >= len(env.sets) || env.sets[handle].kind != .Points {
			level_pcg_eval_diag(env, node, "Point Filter input 'Filter' expects Point data")
			return -1
		}
		for point in env.sets[handle].points do append(&positions, point.position)
	}
	head: map[LEVEL_PCG_CELL]int
	next := make([dynamic]int, 0, len(positions), env.allocator)
	defer {
		delete(next)
		if head != nil do delete(head)
	}
	unbounded := max_distance >= 1e6
	cell_size := unbounded ? max(min_distance, 0.0001) : max(max_distance, 0.0001)
	for position, index in positions {
		level_pcg_spacing_insert(&head, &next, position, cell_size, index)
	}
	out := level_pcg_env_new_set(env)
	if out < 0 do return -1
	points := &env.sets[out].points
	for point in env.sets[source].points {
		inside := false
		if unbounded {
			if min_distance <= 0 {
				inside = true
			} else {
				_, near := level_pcg_library_nearest_within(
					positions[:], head, next[:], point.position, cell_size, min_distance,
				)
				inside = !near
			}
		} else {
			distance, found := level_pcg_library_nearest_within(
				positions[:], head, next[:], point.position, cell_size, max_distance,
			)
			inside = found && distance >= min_distance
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
level_pcg_eval_point_filter_range :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> int {
	source := level_pcg_ue5_points_input(env, node, "Points", depth)
	if source < 0 do return -1
	start := max(level_pcg_config_int(env.graph, node, "Start", 0), 0)
	finish := level_pcg_config_int(env.graph, node, "End", -1)
	step := max(level_pcg_config_int(env.graph, node, "Step", 1), 1)
	out := level_pcg_env_new_set(env)
	if out < 0 do return -1
	points := &env.sets[out].points
	for point, index in env.sets[source].points {
		keep := index >= start && (finish < 0 || index <= finish) && ((index - start) % step == 0)
		if keep {
			append(points, point)
		} else {
			level_pcg_eval_record_rejected(env, point, .Range)
		}
	}
	return out
}

@(private)
level_pcg_eval_normal_to_density :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> int {
	source := level_pcg_ue5_points_input(env, node, "Points", depth)
	if source < 0 do return -1
	invert := level_pcg_config_bool(env.graph, node, "Invert", false)
	min_multiplier := max(level_pcg_config_f32(env.graph, node, "Min Multiplier", 0), 0)
	max_multiplier := max(level_pcg_config_f32(env.graph, node, "Max Multiplier", 1), 0)
	if max_multiplier < min_multiplier {
		min_multiplier, max_multiplier = max_multiplier, min_multiplier
	}
	out := level_pcg_env_new_set(env)
	if out < 0 do return -1
	points := &env.sets[out].points
	for point in env.sets[source].points {
		normal := point.normal
		if mth.vec3_len(normal) <= 1e-5 do normal = {0, 1, 0}
		alignment := clamp(mth.vec3_norm(normal).y, 0, 1)
		if invert do alignment = 1 - alignment
		converted := point
		converted.density *= min_multiplier + (max_multiplier - min_multiplier) * alignment
		append(points, converted)
	}
	return out
}

@(private)
level_pcg_eval_get_point_count :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> int {
	source := level_pcg_ue5_points_input(env, node, "Points", depth)
	if source < 0 do return -1
	out := level_pcg_env_new_param(env, LEVEL_PCG_PARAM_VALUE {
		kind      = .Int,
		int_value = i64(len(env.sets[source].points)),
	})
	if out < 0 do return -1
	env.stat_counts[node.id] = 1
	return out
}

@(private)
level_pcg_eval_get_graph_parameter :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> int {
	_ = depth
	name_text, has_name := level_pcg_config_text(env.graph, node, "Name")
	name := strings.trim_space(name_text)
	if !has_name || len(name) == 0 {
		level_pcg_eval_diag(env, node, "%s needs a parameter Name", node.type_name)
		return -1
	}
	value := f32(0)
	found := false
	for parameter in env.input.parameters {
		if !strings.equal_fold(parameter.name, name) do continue
		if level_pcg_parameter_finite(parameter.value) {
			value = parameter.value
			found = true
		}
		break
	}
	if !found {
		defs := level_pcg_graph_parameters_read(env.graph, env.allocator)
		effective := level_pcg_parameter_defs_effective(defs[:], env.allocator)
		level_pcg_parameter_defs_free(&defs, env.allocator)
		defer level_pcg_parameter_defs_free(&effective, env.allocator)
		for def in effective {
			if strings.equal_fold(def.name, name) {
				value = def.default_value
				found = true
				break
			}
		}
	}
	if !found {
		level_pcg_eval_diag(env, node, "%s parameter '%s' is not declared", node.type_name, name)
		return -1
	}
	out := level_pcg_env_new_param(env, LEVEL_PCG_PARAM_VALUE {
		kind        = .Float,
		float_value = value,
	})
	if out < 0 do return -1
	env.stat_counts[node.id] = 1
	return out
}

@(private)
level_pcg_eval_select :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> int {
	source := level_pcg_ue5_points_input(env, node, "Points", depth)
	if source < 0 do return -1
	_, connected, ok := level_pcg_ue5_optional_input_set(env, node, "Selection", depth)
	if !ok do return -1
	selected := level_pcg_config_bool(env.graph, node, "Selection", true)
	if connected {
		param, param_ok := level_pcg_ue5_param_input(env, node, "Selection", depth)
		if !param_ok do return -1
		switch param.kind {
		case .Bool:   selected = param.bool_value
		case .Int:    selected = param.int_value != 0
		case .Float:  selected = param.float_value != 0
		case .Vec3:   selected = mth.vec3_len(param.vec3_value) > 1e-5
		case .String: selected = len(param.string_value) > 0
		}
	}
	out := level_pcg_env_new_set(env)
	if out < 0 do return -1
	points := &env.sets[out].points
	if selected {
		for point in env.sets[source].points do append(points, point)
	} else {
		for point in env.sets[source].points {
			level_pcg_eval_record_rejected(env, point, .Selection)
		}
	}
	return out
}

@(private)
level_pcg_eval_passthrough :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> int {
	source := level_pcg_ue5_points_input(env, node, "In", depth)
	if source < 0 do return -1
	return source
}

@(private)
level_pcg_eval_ue5_node :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> (handled: bool, out: int) {
	if node == nil do return false, -1
	switch node.type_name {
	case LEVEL_PCG_GENERATE_POINTS_TYPE, LEVEL_PCG_CREATE_POINTS_TYPE:
		return true, level_pcg_eval_generate_points(env, node, depth)
	case LEVEL_PCG_VOLUME_SAMPLER_TYPE:
		return true, level_pcg_eval_volume_grid(env, node, depth)
	case LEVEL_PCG_SPLINE_SAMPLER_TYPE, LEVEL_PCG_GET_SPLINE_DATA_TYPE:
		return true, level_pcg_eval_spline_points(env, node, depth)
	case LEVEL_PCG_GET_LANDSCAPE_DATA_TYPE:
		return true, level_pcg_eval_terrain_grid(env, node, depth)
	case LEVEL_PCG_MERGE_TYPE:
		return true, level_pcg_eval_merge(env, node, depth)
	case LEVEL_PCG_UNION_TYPE:
		return true, level_pcg_eval_union(env, node, depth)
	case LEVEL_PCG_INTERSECTION_TYPE:
		return true, level_pcg_eval_intersection_alias(env, node, depth)
	case LEVEL_PCG_COPY_POINTS_TYPE:
		return true, level_pcg_eval_copy_points(env, node, depth)
	case LEVEL_PCG_SELF_PRUNING_TYPE:
		return true, level_pcg_eval_self_pruning(env, node, depth)
	case LEVEL_PCG_BOUNDS_MODIFIER_TYPE:
		return true, level_pcg_eval_bounds_modifier(env, node, depth)
	case LEVEL_PCG_DISTRIBUTE_POINTS_TYPE:
		return true, level_pcg_eval_distribute_points(env, node, depth)
	case LEVEL_PCG_PROJECT_POINTS_TYPE:
		return true, level_pcg_eval_project_terrain(env, node, depth)
	case LEVEL_PCG_POINT_FILTER_TYPE:
		return true, level_pcg_eval_point_filter(env, node, depth)
	case LEVEL_PCG_POINT_FILTER_RANGE_TYPE:
		return true, level_pcg_eval_point_filter_range(env, node, depth)
	case LEVEL_PCG_NORMAL_TO_DENSITY_TYPE:
		return true, level_pcg_eval_normal_to_density(env, node, depth)
	case LEVEL_PCG_GET_POINT_COUNT_TYPE:
		return true, level_pcg_eval_get_point_count(env, node, depth)
	case LEVEL_PCG_GET_GRAPH_PARAMETER_TYPE:
		return true, level_pcg_eval_get_graph_parameter(env, node, depth)
	case LEVEL_PCG_SELECT_TYPE:
		return true, level_pcg_eval_select(env, node, depth)
	case LEVEL_PCG_DEBUG_DRAW_TYPE, LEVEL_PCG_LOG_TYPE:
		return true, level_pcg_eval_passthrough(env, node, depth)
	case LEVEL_PCG_ENTITY_SPAWNER_TYPE, LEVEL_PCG_SPAWN_ENTITY_TYPE:
		return true, level_pcg_eval_entity_spawner(env, node, depth)
	case LEVEL_PCG_STATIC_MESH_SPAWNER_TYPE:
		return true, level_pcg_eval_static_mesh_spawner(env, node, depth)
	case LEVEL_PCG_NAV_MESH_SAMPLER_TYPE:
		return true, level_pcg_eval_nav_mesh_sampler(env, node, depth)
	}
	return false, -1
}

@(private)
level_pcg_register_ue5_nodes :: proc(model: ^NG.Node_Graph) {
	if model == nil do return
	pin_in :: proc(
		name, type_label: string,
		usage := LEVEL_PCG_PIN_USAGE.Required,
		allow_multiple := false,
	) -> NG.Graph_Port_Desc {
		return level_pcg_pin_desc(name, type_label, .Input, usage, allow_multiple)
	}
	pin_out :: proc(name, type_label: string) -> NG.Graph_Port_Desc {
		return level_pcg_pin_desc(name, type_label, .Output)
	}
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_GENERATE_POINTS_TYPE, "Sampling",
		"Generates deterministic random points inside the generator bounds, optionally projected onto terrain",
		nil,
		[]NG.Graph_Port_Desc{pin_out("Out", LEVEL_PCG_PIN_TYPE_POINT)},
		[]NG.Graph_Config_Entry{
			{key = "Count", value = NG.Graph_Value(i32(32))},
			{key = "Seed", value = NG.Graph_Value(i32(0))},
			{key = "Project To Terrain", value = NG.Graph_Value(true)},
			{key = "Offset", value = NG.Graph_Value(f32(0))},
		},
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_CREATE_POINTS_TYPE, "Sampling",
		"Creates deterministic points inside the generator bounds with a count, seed and optional terrain projection",
		nil,
		[]NG.Graph_Port_Desc{pin_out("Out", LEVEL_PCG_PIN_TYPE_POINT)},
		[]NG.Graph_Config_Entry{
			{key = "Count", value = NG.Graph_Value(i32(32))},
			{key = "Seed", value = NG.Graph_Value(i32(0))},
			{key = "Project To Terrain", value = NG.Graph_Value(true)},
			{key = "Offset", value = NG.Graph_Value(f32(0))},
		},
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_VOLUME_SAMPLER_TYPE, "Sampling",
		"Deterministic 3D volume grid over the generator bounds with optional terrain projection",
		nil,
		[]NG.Graph_Port_Desc{pin_out("Out", LEVEL_PCG_PIN_TYPE_POINT)},
		[]NG.Graph_Config_Entry{
			{key = "Spacing", value = NG.Graph_Value(f32(4))},
			{key = "Height Spacing", value = NG.Graph_Value(f32(4))},
			{key = "Jitter", value = NG.Graph_Value(f32(0))},
			{key = "Seed", value = NG.Graph_Value(i32(0))},
			{key = "Project To Terrain", value = NG.Graph_Value(false)},
		},
	))
	spline_configs := []NG.Graph_Config_Entry{
		{
			key     = "Mode",
			value   = NG.Graph_Value(LEVEL_PCG_SPLINE_MODE_DISTANCE),
			options = LEVEL_PCG_SPLINE_MODES[:],
		},
		{key = "Spacing", value = NG.Graph_Value(f32(2))},
		{key = "Count", value = NG.Graph_Value(i32(16))},
		{key = "Seed", value = NG.Graph_Value(i32(0))},
	}
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_SPLINE_SAMPLER_TYPE, "Sampling",
		"Samples evenly spaced points along the generator spline input by distance or count",
		nil,
		[]NG.Graph_Port_Desc{pin_out("Out", LEVEL_PCG_PIN_TYPE_POINT)},
		spline_configs,
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_GET_SPLINE_DATA_TYPE, "Spatial",
		"Reads the generator spline input and samples points along it",
		nil,
		[]NG.Graph_Port_Desc{pin_out("Out", LEVEL_PCG_PIN_TYPE_POINT)},
		spline_configs,
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_GET_LANDSCAPE_DATA_TYPE, "Spatial",
		"Samples the generator terrain region into a deterministic point grid",
		nil,
		[]NG.Graph_Port_Desc{pin_out("Out", LEVEL_PCG_PIN_TYPE_POINT)},
		[]NG.Graph_Config_Entry{
			{key = "Spacing", value = NG.Graph_Value(f32(4))},
			{key = "Jitter", value = NG.Graph_Value(f32(0))},
			{key = "Seed", value = NG.Graph_Value(i32(0))},
		},
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_MERGE_TYPE, "Spatial",
		"Concatenates every connected spatial input pin into a single output",
		[]NG.Graph_Port_Desc{
			pin_in("In", LEVEL_PCG_PIN_TYPE_SPATIAL, .Required, true),
		},
		[]NG.Graph_Port_Desc{pin_out("Out", LEVEL_PCG_PIN_TYPE_SPATIAL)},
		nil,
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_UNION_TYPE, "Spatial",
		"Combines two spatial inputs, keeping each stable point ID once",
		[]NG.Graph_Port_Desc{
			pin_in("Source", LEVEL_PCG_PIN_TYPE_SPATIAL),
			pin_in("Union", LEVEL_PCG_PIN_TYPE_SPATIAL),
		},
		[]NG.Graph_Port_Desc{pin_out("Out", LEVEL_PCG_PIN_TYPE_SPATIAL)},
		nil,
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_INTERSECTION_TYPE, "Spatial",
		"Keeps source points that have an Intersection point within Distance",
		[]NG.Graph_Port_Desc{
			pin_in("Source", LEVEL_PCG_PIN_TYPE_SPATIAL),
			pin_in("Intersection", LEVEL_PCG_PIN_TYPE_SPATIAL),
		},
		[]NG.Graph_Port_Desc{pin_out("Out", LEVEL_PCG_PIN_TYPE_SPATIAL)},
		[]NG.Graph_Config_Entry{
			{key = "Distance", value = NG.Graph_Value(f32(1))},
		},
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_COPY_POINTS_TYPE, "Point Ops",
		"Duplicates each input point with deterministic offsets, optional terrain projection and distinct copies",
		[]NG.Graph_Port_Desc{pin_in("Points", LEVEL_PCG_PIN_TYPE_POINT)},
		[]NG.Graph_Port_Desc{pin_out("Out", LEVEL_PCG_PIN_TYPE_POINT)},
		[]NG.Graph_Config_Entry{
			{key = "Copies", value = NG.Graph_Value(i32(2))},
			{key = "Radius", value = NG.Graph_Value(f32(0))},
			{key = "Seed", value = NG.Graph_Value(i32(0))},
			{key = "Project To Terrain", value = NG.Graph_Value(false)},
			{key = "Offset", value = NG.Graph_Value(f32(0))},
		},
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_SELF_PRUNING_TYPE, "Point Ops",
		"Removes points closer than Distance to an earlier kept point in deterministic input order",
		[]NG.Graph_Port_Desc{pin_in("Points", LEVEL_PCG_PIN_TYPE_POINT)},
		[]NG.Graph_Port_Desc{pin_out("Out", LEVEL_PCG_PIN_TYPE_POINT)},
		[]NG.Graph_Config_Entry{
			{key = "Distance", value = NG.Graph_Value(f32(0.5))},
		},
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_BOUNDS_MODIFIER_TYPE, "Point Ops",
		"Clamps or rejects points against the generator bounds expanded by Padding",
		[]NG.Graph_Port_Desc{pin_in("Points", LEVEL_PCG_PIN_TYPE_POINT)},
		[]NG.Graph_Port_Desc{pin_out("Out", LEVEL_PCG_PIN_TYPE_POINT)},
		[]NG.Graph_Config_Entry{
			{key = "Padding", value = NG.Graph_Value(f32(0))},
			{key = "Clamp", value = NG.Graph_Value(true)},
		},
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_DISTRIBUTE_POINTS_TYPE, "Point Ops",
		"Distributes points around anchor (or Target) points within a radius, optionally projected to terrain",
		[]NG.Graph_Port_Desc{
			pin_in("Points", LEVEL_PCG_PIN_TYPE_POINT),
			pin_in("Target", LEVEL_PCG_PIN_TYPE_SPATIAL, .Optional),
		},
		[]NG.Graph_Port_Desc{pin_out("Out", LEVEL_PCG_PIN_TYPE_POINT)},
		[]NG.Graph_Config_Entry{
			{key = "Count", value = NG.Graph_Value(i32(4))},
			{key = "Radius", value = NG.Graph_Value(f32(2))},
			{key = "Seed", value = NG.Graph_Value(i32(0))},
			{key = "Project To Terrain", value = NG.Graph_Value(true)},
			{key = "Offset", value = NG.Graph_Value(f32(0))},
		},
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_PROJECT_POINTS_TYPE, "Point Ops",
		"Projects points onto the terrain height and optionally aligns them to the surface normal",
		[]NG.Graph_Port_Desc{pin_in("Points", LEVEL_PCG_PIN_TYPE_POINT)},
		[]NG.Graph_Port_Desc{pin_out("Out", LEVEL_PCG_PIN_TYPE_POINT)},
		[]NG.Graph_Config_Entry{
			{key = "Offset", value = NG.Graph_Value(f32(0))},
			{key = "Align to Surface", value = NG.Graph_Value(false)},
			{key = "Max Tilt Degrees", value = NG.Graph_Value(f32(45))},
		},
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_POINT_FILTER_TYPE, "Filter",
		"Keeps points inside a distance range of any Filter spatial point",
		[]NG.Graph_Port_Desc{
			pin_in("Points", LEVEL_PCG_PIN_TYPE_POINT),
			pin_in("Filter", LEVEL_PCG_PIN_TYPE_SPATIAL, .Required, true),
		},
		[]NG.Graph_Port_Desc{pin_out("Out", LEVEL_PCG_PIN_TYPE_POINT)},
		[]NG.Graph_Config_Entry{
			{key = "Min Distance", value = NG.Graph_Value(f32(0))},
			{key = "Max Distance", value = NG.Graph_Value(f32(1e30))},
			{key = "Invert", value = NG.Graph_Value(false)},
		},
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_POINT_FILTER_RANGE_TYPE, "Filter",
		"Keeps input points whose deterministic index is inside Start..End stepping by Step",
		[]NG.Graph_Port_Desc{pin_in("Points", LEVEL_PCG_PIN_TYPE_POINT)},
		[]NG.Graph_Port_Desc{pin_out("Out", LEVEL_PCG_PIN_TYPE_POINT)},
		[]NG.Graph_Config_Entry{
			{key = "Start", value = NG.Graph_Value(i32(0))},
			{key = "End", value = NG.Graph_Value(i32(-1))},
			{key = "Step", value = NG.Graph_Value(i32(1))},
		},
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_SELECT_TYPE, "Filter",
		"Keeps or rejects all input points from a Selection Param (or the Selection config when unconnected)",
		[]NG.Graph_Port_Desc{
			pin_in("Points", LEVEL_PCG_PIN_TYPE_POINT),
			pin_in("Selection", LEVEL_PCG_PIN_TYPE_PARAM, .Optional),
		},
		[]NG.Graph_Port_Desc{pin_out("Out", LEVEL_PCG_PIN_TYPE_POINT)},
		[]NG.Graph_Config_Entry{
			{key = "Selection", value = NG.Graph_Value(true)},
		},
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_NORMAL_TO_DENSITY_TYPE, "Metadata",
		"Scales point density by the surface normal's up alignment (or its inverse when Invert is set)",
		[]NG.Graph_Port_Desc{pin_in("Points", LEVEL_PCG_PIN_TYPE_POINT)},
		[]NG.Graph_Port_Desc{pin_out("Out", LEVEL_PCG_PIN_TYPE_POINT)},
		[]NG.Graph_Config_Entry{
			{key = "Invert", value = NG.Graph_Value(false)},
			{key = "Min Multiplier", value = NG.Graph_Value(f32(0))},
			{key = "Max Multiplier", value = NG.Graph_Value(f32(1))},
		},
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_GET_POINT_COUNT_TYPE, "Metadata",
		"Counts input points and outputs an integer Param value",
		[]NG.Graph_Port_Desc{pin_in("Points", LEVEL_PCG_PIN_TYPE_POINT)},
		[]NG.Graph_Port_Desc{pin_out("Count", LEVEL_PCG_PIN_TYPE_PARAM)},
		nil,
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_GET_GRAPH_PARAMETER_TYPE, "Graph Parameters",
		"Reads a declared graph parameter override or default as a float Param",
		nil,
		[]NG.Graph_Port_Desc{pin_out("Value", LEVEL_PCG_PIN_TYPE_PARAM)},
		[]NG.Graph_Config_Entry{
			{key = "Name", value = NG.Graph_Value("")},
		},
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_DEBUG_DRAW_TYPE, "Debug",
		"Passes spatial data through unchanged for debug visualization",
		[]NG.Graph_Port_Desc{pin_in("In", LEVEL_PCG_PIN_TYPE_SPATIAL)},
		[]NG.Graph_Port_Desc{pin_out("Out", LEVEL_PCG_PIN_TYPE_SPATIAL)},
		[]NG.Graph_Config_Entry{
			{key = "Size", value = NG.Graph_Value(f32(1))},
		},
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_LOG_TYPE, "Debug",
		"Passes spatial data through unchanged and marks the node for logging",
		[]NG.Graph_Port_Desc{pin_in("In", LEVEL_PCG_PIN_TYPE_SPATIAL)},
		[]NG.Graph_Port_Desc{pin_out("Out", LEVEL_PCG_PIN_TYPE_SPATIAL)},
		[]NG.Graph_Config_Entry{
			{key = "Message", value = NG.Graph_Value("")},
		},
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_IF_TYPE, "Control Flow",
		"Passes True or False input points through the matching output based on Condition",
		[]NG.Graph_Port_Desc{
			pin_in(LEVEL_PCG_BRANCH_TRUE_PORT, LEVEL_PCG_TYPE_POINTS, .Optional),
			pin_in(LEVEL_PCG_BRANCH_FALSE_PORT, LEVEL_PCG_TYPE_POINTS, .Optional),
		},
		[]NG.Graph_Port_Desc{
			pin_out(LEVEL_PCG_BRANCH_TRUE_PORT, LEVEL_PCG_TYPE_POINTS),
			pin_out(LEVEL_PCG_BRANCH_FALSE_PORT, LEVEL_PCG_TYPE_POINTS),
		},
		[]NG.Graph_Config_Entry{
			{key = "Condition", value = NG.Graph_Value(true)},
		},
	))
	level_pcg_register_spawner_nav_nodes(model)
}
