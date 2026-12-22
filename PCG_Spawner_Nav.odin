// Entity spawner, static mesh spawner and nav-mesh sampler nodes. Entity
// spawner nodes tag points with an ECS archetype that commit applies to the
// spawned MapDB entity; the nav snapshot is captured on the main thread and
// sampled deterministically by evaluation workers.
package BF_Editor_Level

import "core:math"
import "core:strings"
import Core "../../Core"
import CoreEditor "../../Core/Editor"
import mth "../../Core/BF_Math"
import NG "../../Modules/BF_UI/facade"

LEVEL_PCG_ENTITY_SPAWNER_TYPE :: "Entity Spawner"
LEVEL_PCG_SPAWN_ENTITY_TYPE :: "Spawn Entity"
LEVEL_PCG_STATIC_MESH_SPAWNER_TYPE :: "Static Mesh Spawner"
LEVEL_PCG_NAV_MESH_SAMPLER_TYPE :: "Nav Mesh Sampler"

level_pcg_point_set_archetype :: proc(point: ^LEVEL_PCG_POINT, archetype: string) {
	if point == nil do return
	n := min(len(archetype), len(point.spawn_archetype))
	for i in 0 ..< n do point.spawn_archetype[i] = archetype[i]
	point.spawn_archetype_len = u8(n)
}

level_pcg_point_archetype :: proc(point: ^LEVEL_PCG_POINT) -> string {
	if point == nil do return ""
	n := int(point.spawn_archetype_len)
	if n > len(point.spawn_archetype) do n = len(point.spawn_archetype)
	if n <= 0 do return ""
	return string(point.spawn_archetype[:n])
}

@(private)
level_pcg_eval_entity_spawner :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> int {
	source := level_pcg_ue5_points_input(env, node, "Points", depth)
	if source < 0 do return -1
	text, found := level_pcg_config_text(env.graph, node, "Archetype")
	if !found do text, found = level_pcg_config_text(env.graph, node, "Entity Archetype")
	archetype := strings.trim_space(text)
	if !found || len(archetype) == 0 {
		level_pcg_eval_diag(env, node, "%s needs an Archetype", node.type_name)
		return -1
	}
	if len(archetype) > LEVEL_PCG_POINT_ARCHETYPE_CAP {
		level_pcg_eval_diag(
			env, node, "%s Archetype exceeds %d characters", node.type_name, LEVEL_PCG_POINT_ARCHETYPE_CAP,
		)
		return -1
	}
	out := level_pcg_env_new_set(env)
	if out < 0 do return -1
	points := &env.sets[out].points
	for point in env.sets[source].points {
		tagged := point
		level_pcg_point_set_archetype(&tagged, archetype)
		append(points, tagged)
	}
	return out
}

@(private)
level_pcg_eval_static_mesh_spawner :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> int {
	source := level_pcg_ue5_points_input(env, node, "Points", depth)
	if source < 0 do return -1
	asset_text, found := level_pcg_config_text(env.graph, node, "Asset")
	selector := found ? strings.trim_space(asset_text) : ""
	chosen := -1
	if len(selector) > 0 {
		for asset, index in env.input.assets {
			if strings.equal_fold(asset.source, selector) ||
			   level_pcg_contains_fold(asset.source, selector, env.allocator) {
				chosen = index
				break
			}
		}
		if chosen < 0 {
			level_pcg_eval_diag(
				env, node, "%s asset '%s' is not in the generator assets", node.type_name, selector,
			)
			return -1
		}
	}
	out := level_pcg_env_new_set(env)
	if out < 0 do return -1
	points := &env.sets[out].points
	for point in env.sets[source].points {
		assigned := point
		if chosen >= 0 do assigned.asset_slot = u32(chosen)
		append(points, assigned)
	}
	return out
}

level_pcg_nav_snapshot_free :: proc(
	snapshot: ^LEVEL_PCG_NAV_SNAPSHOT,
	allocator := context.allocator,
) {
	if snapshot == nil do return
	if snapshot.walkable != nil do delete(snapshot.walkable, allocator)
	if snapshot.heights != nil do delete(snapshot.heights, allocator)
	snapshot^ = {}
}

// level_pcg_nav_snapshot_build clips the active nav grid to the generator bounds
// and samples walkable cell centres. It must run on the main thread before a
// worker job starts because BF_Agent's nav scratch storage is not thread-safe.
@(private)
level_pcg_nav_snapshot_build :: proc(
	bounds: mth.AABB,
	terrain: ^LEVEL_PCG_TERRAIN_SNAPSHOT,
	allocator := context.allocator,
) -> LEVEL_PCG_NAV_SNAPSHOT {
	snapshot: LEVEL_PCG_NAV_SNAPSHOT
	query_bounds := bounds
	if !(query_bounds.max.x > query_bounds.min.x) || !(query_bounds.max.z > query_bounds.min.z) {
		if terrain != nil && terrain.valid {
			if terrain_bounds, ok := level_pcg_snapshot_terrain_bounds(terrain); ok {
				query_bounds = terrain_bounds
			}
		}
		if !(query_bounds.max.x > query_bounds.min.x) ||
		   !(query_bounds.max.z > query_bounds.min.z) {
			return snapshot
		}
	}
	nav := Core.engine_nav_default_world()
	if nav == Core.NAV_WORLD_HANDLE_INVALID do return snapshot
	info, info_ok := Core.engine_nav_world_status(nav)
	if !info_ok || info.status != .Ready || info.grid_width == 0 ||
	   info.grid_height == 0 || !(info.cell_size > 0) {
		return snapshot
	}
	grid_cell := info.cell_size
	grid_origin := info.origin
	grid_w := int(info.grid_width)
	grid_h := int(info.grid_height)
	ix0 := clamp(int(math.ceil(f64((query_bounds.min.x - grid_origin.x) / grid_cell - 0.5))), 0, grid_w - 1)
	ix1 := clamp(int(math.floor(f64((query_bounds.max.x - grid_origin.x) / grid_cell - 0.5))), 0, grid_w - 1)
	iz0 := clamp(int(math.ceil(f64((query_bounds.min.z - grid_origin.z) / grid_cell - 0.5))), 0, grid_h - 1)
	iz1 := clamp(int(math.floor(f64((query_bounds.max.z - grid_origin.z) / grid_cell - 0.5))), 0, grid_h - 1)
	if ix1 < ix0 || iz1 < iz0 do return snapshot
	raw_w := ix1 - ix0 + 1
	raw_h := iz1 - iz0 + 1
	step := 1
	for {
		w := (raw_w + step - 1) / step
		h := (raw_h + step - 1) / step
		if i64(w) * i64(h) <= i64(LEVEL_PCG_MAX_POINTS) do break
		step += 1
	}
	width := (raw_w + step - 1) / step
	height := (raw_h + step - 1) / step
	if width <= 0 || height <= 0 do return snapshot
	count := width * height
	snapshot = LEVEL_PCG_NAV_SNAPSHOT {
		valid     = true,
		origin    = {
			grid_origin.x + (f32(ix0) + 0.5) * grid_cell,
			query_bounds.min.y,
			grid_origin.z + (f32(iz0) + 0.5) * grid_cell,
		},
		cell_size = grid_cell * f32(step),
		width     = width,
		height    = height,
		walkable  = make([]u8, count, allocator),
		heights   = make([]f32, count, allocator),
	}
	filter: Core.Nav_Query_Filter
	for iz in 0 ..< height {
		for ix in 0 ..< width {
			gx := ix0 + ix * step
			gz := iz0 + iz * step
			wx := grid_origin.x + (f32(gx) + 0.5) * grid_cell
			wz := grid_origin.z + (f32(gz) + 0.5) * grid_cell
			y := query_bounds.min.y
			if terrain != nil && terrain.valid && terrain.has_heights {
				if height_value, ok := level_pcg_snapshot_height_at(terrain, wx, wz); ok {
					y = height_value
				}
			} else if height_value, ok := Core.engine_runtime_terrain_height_at(wx, wz); ok {
				y = height_value
			}
			index := iz * width + ix
			snapshot.heights[index] = y
			if Core.engine_nav_is_walkable(nav, {wx, y, wz}, filter) {
				snapshot.walkable[index] = 1
			}
		}
	}
	return snapshot
}

@(private)
level_pcg_eval_nav_mesh_sampler :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> int {
	_ = depth
	snapshot := env.input.nav
	if snapshot == nil || !snapshot.valid || snapshot.walkable == nil ||
	   snapshot.width <= 0 || snapshot.height <= 0 || !(snapshot.cell_size > 0) {
		level_pcg_eval_diag(env, node, "%s needs a ready nav mesh snapshot", node.type_name)
		return -1
	}
	spacing := max(level_pcg_config_f32(env.graph, node, "Spacing", 0), 0)
	jitter := max(level_pcg_config_f32(env.graph, node, "Jitter", 0), 0)
	config_seed := u64(u32(level_pcg_config_int(env.graph, node, "Seed", 0)))
	out := level_pcg_env_new_set(env)
	if out < 0 do return -1
	snap_min_x := snapshot.origin.x
	snap_max_x := snapshot.origin.x + f32(snapshot.width - 1) * snapshot.cell_size
	snap_min_z := snapshot.origin.z
	snap_max_z := snapshot.origin.z + f32(snapshot.height - 1) * snapshot.cell_size
	min_y := snapshot.heights[0]
	max_y := snapshot.heights[0]
	for height_value in snapshot.heights {
		min_y = min(min_y, height_value)
		max_y = max(max_y, height_value)
	}
	snap_bounds := mth.AABB {
		min = {snap_min_x, min_y, snap_min_z},
		max = {snap_max_x, max_y, snap_max_z},
	}
	level_pcg_eval_add_sampler(env, node, LEVEL_PCG_SAMPLER_HINT {
		kind        = .Grid,
		spacing     = spacing > 0 ? spacing : snapshot.cell_size,
		jitter      = jitter,
		count       = snapshot.width * snapshot.height,
		have_bounds = true,
		bounds      = snap_bounds,
		id_stable   = true,
	})
	points := &env.sets[out].points
	positions := make([dynamic][3]f32, 0, snapshot.width * snapshot.height, env.allocator)
	defer delete(positions)
	head: map[LEVEL_PCG_CELL]int
	next := make([dynamic]int, 0, snapshot.width * snapshot.height, env.allocator)
	defer {
		delete(next)
		if head != nil do delete(head)
	}
	base_seed := env.input.seed ~ config_seed
	jitter_limit := min(jitter, snapshot.cell_size * 0.45)
	for iz in 0 ..< snapshot.height {
		for ix in 0 ..< snapshot.width {
			sample_index := u64(iz * snapshot.width + ix)
			index := iz * snapshot.width + ix
			if snapshot.walkable[index] == 0 do continue
			position := [3]f32 {
				snapshot.origin.x + f32(ix) * snapshot.cell_size,
				snapshot.heights[index],
				snapshot.origin.z + f32(iz) * snapshot.cell_size,
			}
			normal := [3]f32{0, 1, 0}
			if jitter_limit > 0 {
				rng := level_pcg_hash_combine(
					base_seed, level_pcg_hash_combine(u64(node.id.index), sample_index),
				)
				position.x += (level_pcg_rng_unit(&rng) * 2 - 1) * jitter_limit
				position.z += (level_pcg_rng_unit(&rng) * 2 - 1) * jitter_limit
				if env.input.terrain != nil && env.input.terrain.valid && env.input.terrain.has_heights {
					if height_value, ok := level_pcg_snapshot_height_at(
						env.input.terrain, position.x, position.z,
					); ok {
						position.y = height_value
					}
				}
			}
			if env.input.terrain != nil && env.input.terrain.valid && env.input.terrain.has_heights {
				normal = level_pcg_snapshot_normal_at(env.input.terrain, position.x, position.z)
			}
			if spacing > 0 && !level_pcg_spacing_accepts(positions[:], head, next[:], position, spacing) {
				level_pcg_eval_record_rejected(env, LEVEL_PCG_POINT {
					id       = CoreEditor.LEVEL_OBJECT_ID_INVALID,
					position = position,
					normal   = normal,
					density  = 1,
					source   = env.input.generator_id,
				}, .Spacing)
				continue
			}
			point_seed := level_pcg_hash_combine(
				base_seed, level_pcg_hash_combine(u64(node.id.index), sample_index),
			)
			append(&positions, position)
			if spacing > 0 {
				level_pcg_spacing_insert(&head, &next, position, spacing, len(positions) - 1)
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
			if len(points) >= LEVEL_PCG_MAX_POINTS {
				level_pcg_eval_diag(
					env, node, "%s exceeds the %d point budget; truncated",
					node.type_name, LEVEL_PCG_MAX_POINTS,
				)
				return out
			}
		}
	}
	return out
}

@(private)
level_pcg_register_spawner_nav_nodes :: proc(model: ^NG.Node_Graph) {
	if model == nil do return
	spawner_config := []NG.Graph_Config_Entry{
		{key = "Archetype", value = NG.Graph_Value("")},
	}
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_ENTITY_SPAWNER_TYPE, "Spawner",
		"Tags points so commit spawns an entity of the configured ECS archetype at each point",
		[]NG.Graph_Port_Desc{
			level_pcg_pin_desc("Points", LEVEL_PCG_PIN_TYPE_POINT, .Input, .Required),
		},
		[]NG.Graph_Port_Desc{level_pcg_pin_desc("Out", LEVEL_PCG_PIN_TYPE_POINT, .Output)},
		spawner_config,
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_SPAWN_ENTITY_TYPE, "Spawner",
		"Tags points with an ECS entity archetype for commit (Spawn Entity alias of Entity Spawner)",
		[]NG.Graph_Port_Desc{
			level_pcg_pin_desc("Points", LEVEL_PCG_PIN_TYPE_POINT, .Input, .Required),
		},
		[]NG.Graph_Port_Desc{level_pcg_pin_desc("Out", LEVEL_PCG_PIN_TYPE_POINT, .Output)},
		spawner_config,
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_STATIC_MESH_SPAWNER_TYPE, "Spawner",
		"Assigns the generator asset matching Asset to each point; empty Asset keeps per-point Asset Selection",
		[]NG.Graph_Port_Desc{
			level_pcg_pin_desc("Points", LEVEL_PCG_PIN_TYPE_POINT, .Input, .Required),
		},
		[]NG.Graph_Port_Desc{level_pcg_pin_desc("Out", LEVEL_PCG_PIN_TYPE_POINT, .Output)},
		[]NG.Graph_Config_Entry{
			{key = "Asset", value = NG.Graph_Value("")},
		},
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_NAV_MESH_SAMPLER_TYPE, "Sampling",
		"Samples deterministic points from the main-thread nav mesh snapshot inside the generator bounds",
		nil,
		[]NG.Graph_Port_Desc{level_pcg_pin_desc("Out", LEVEL_PCG_PIN_TYPE_POINT, .Output)},
		[]NG.Graph_Config_Entry{
			{key = "Spacing", value = NG.Graph_Value(f32(0))},
			{key = "Jitter", value = NG.Graph_Value(f32(0))},
			{key = "Seed", value = NG.Graph_Value(i32(0))},
		},
	))
}
