// Expanded PCG node catalog: volume/socket samplers, point set operations,
// density filtering, fixed transforms, terrain projection, explicit type
// conversion and debug tagging. Evaluation stays deterministic and derives all
// random decisions from the generator, node and sample identity.
package BF_Editor_Level

import "core:math"
import "core:mem"
import "core:strings"
import CoreEditor "../../Core/Editor"
import mth "../../Core/BF_Math"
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
	}
	return false, -1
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
}
