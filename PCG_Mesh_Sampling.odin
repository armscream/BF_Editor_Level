// PCG mesh sampling: deterministic area-weighted sampling over cooked model or
// mesh surfaces and conversion of cooked mesh vertices into point sets. Both
// nodes resolve their asset source against the job's captured asset root and
// share the bake decoder for geometry extraction.
package BF_Editor_Level

import "core:math"
import "core:mem"
import "core:strings"
import CoreEditor "../../Core/Editor"
import mth "../../Core/BF_Math"
import NG "../../Modules/BF_UI/CalcUI/src/GUI/NodeGraph"

LEVEL_PCG_SURFACE_SAMPLER_TYPE :: "Surface Sampler"
LEVEL_PCG_MESH_TO_POINTS_TYPE :: "Mesh to Points"
LEVEL_PCG_SURFACE_MODE_COUNT :: "Count"
LEVEL_PCG_SURFACE_MODE_SPACING :: "Spacing"
LEVEL_PCG_SURFACE_MODES := [2]string {
	LEVEL_PCG_SURFACE_MODE_COUNT,
	LEVEL_PCG_SURFACE_MODE_SPACING,
}

@(private)
LEVEL_PCG_MESH_VERTEX :: struct {
	position: [3]f32,
	normal:   [3]f32,
}

@(private)
LEVEL_PCG_MESH_TRIANGLE :: struct {
	positions:   [3][3]f32,
	normals:     [3][3]f32,
	face_normal: [3]f32,
	area:        f32,
}

@(private)
LEVEL_PCG_MESH_GEOMETRY :: struct {
	vertices:   [dynamic]LEVEL_PCG_MESH_VERTEX,
	triangles:  [dynamic]LEVEL_PCG_MESH_TRIANGLE,
	total_area: f32,
}

@(private)
level_pcg_mesh_geometry_destroy :: proc(
	geometry: ^LEVEL_PCG_MESH_GEOMETRY,
	allocator := context.allocator,
) {
	if geometry == nil do return
	if geometry.vertices != nil do delete(geometry.vertices)
	if geometry.triangles != nil do delete(geometry.triangles)
	geometry^ = {}
}

@(private)
level_pcg_mesh_normalize :: proc(value: [3]f32, fallback: [3]f32) -> [3]f32 {
	length := mth.vec3_len(value)
	if length <= 1e-6 do return fallback
	return {value[0] / length, value[1] / length, value[2] / length}
}

@(private)
level_pcg_mesh_geometry_load :: proc(
	asset_root, source_path: string,
	allocator: mem.Allocator,
) -> (geometry: LEVEL_PCG_MESH_GEOMETRY, error: string) {
	source_name := strings.trim_space(source_path)
	if len(source_name) == 0 {
		return geometry, strings.clone("missing asset source", allocator)
	}
	source := pcg_bake_decode_source(asset_root, source_name, allocator)
	defer {
		if len(error) == 0 && len(source.error) > 0 {
			error = strings.clone(source.error, allocator)
		}
		pcg_bake_source_free(&source, allocator)
	}
	if !source.ok || len(source.groups) == 0 {
		if len(error) == 0 do error = strings.clone("could not load mesh asset", allocator)
		return geometry, error
	}
	geometry.vertices = make([dynamic]LEVEL_PCG_MESH_VERTEX, 0, 64, allocator)
	geometry.triangles = make([dynamic]LEVEL_PCG_MESH_TRIANGLE, 0, 64, allocator)
	for &group in source.groups {
		records := group.records
		if len(records) == 0 do continue
		for record in records {
			append(&geometry.vertices, LEVEL_PCG_MESH_VERTEX {
				position = record.position,
				normal   = level_pcg_mesh_normalize(record.normal, {0, 1, 0}),
			})
		}
		indices := group.indices
		for i := 0; i + 2 < len(indices); i += 3 {
			ia := int(indices[i])
			ib := int(indices[i + 1])
			ic := int(indices[i + 2])
			if ia >= len(records) || ib >= len(records) || ic >= len(records) do continue
			p0 := records[ia].position
			p1 := records[ib].position
			p2 := records[ic].position
			cross := mth.vec3_cross(p1 - p0, p2 - p0)
			length := mth.vec3_len(cross)
			area := length * 0.5
			if area <= 1e-10 do continue
			face_normal := [3]f32{cross[0] / length, cross[1] / length, cross[2] / length}
			triangle := LEVEL_PCG_MESH_TRIANGLE {
				positions = {p0, p1, p2},
				normals = {
					level_pcg_mesh_normalize(records[ia].normal, face_normal),
					level_pcg_mesh_normalize(records[ib].normal, face_normal),
					level_pcg_mesh_normalize(records[ic].normal, face_normal),
				},
				face_normal = face_normal,
				area        = area,
			}
			append(&geometry.triangles, triangle)
			geometry.total_area += area
		}
	}
	if len(geometry.triangles) == 0 {
		level_pcg_mesh_geometry_destroy(&geometry, allocator)
		return geometry, strings.clone("mesh asset has no surface triangles", allocator)
	}
	return geometry, ""
}

@(private)
level_pcg_mesh_sample_triangle :: proc(cumulative: []f32, u: f32) -> int {
	if len(cumulative) == 0 do return 0
	lo := 0
	hi := len(cumulative) - 1
	for lo < hi {
		mid := (lo + hi) / 2
		if cumulative[mid] < u {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo
}

@(private)
level_pcg_mesh_config_asset :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
) -> (string, bool) {
	if text, found := level_pcg_config_text(env.graph, node, "Asset"); found {
		trimmed := strings.trim_space(text)
		if len(trimmed) > 0 do return trimmed, true
	}
	level_pcg_eval_diag(env, node, "%s needs an Asset source", node.type_name)
	return "", false
}

@(private)
level_pcg_eval_surface_sampler :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> int {
	_ = depth
	asset_source, has_asset := level_pcg_mesh_config_asset(env, node)
	if !has_asset do return -1
	mode := LEVEL_PCG_SURFACE_MODE_COUNT
	if text, found := level_pcg_config_text(env.graph, node, "Mode"); found {
		trimmed := strings.trim_space(text)
		switch {
		case len(trimmed) == 0, strings.equal_fold(trimmed, LEVEL_PCG_SURFACE_MODE_COUNT):
			mode = LEVEL_PCG_SURFACE_MODE_COUNT
		case strings.equal_fold(trimmed, LEVEL_PCG_SURFACE_MODE_SPACING):
			mode = LEVEL_PCG_SURFACE_MODE_SPACING
		case:
			level_pcg_eval_diag(env, node, "%s has unknown mode '%s'", node.type_name, trimmed)
			return -1
		}
	}
	geometry, load_error := level_pcg_mesh_geometry_load(
		env.input.asset_root, asset_source, env.allocator,
	)
	if len(load_error) > 0 {
		level_pcg_eval_diag(
			env, node, "%s could not load '%s': %s", node.type_name, asset_source, load_error,
		)
		delete(load_error, env.allocator)
		return -1
	}
	defer level_pcg_mesh_geometry_destroy(&geometry, env.allocator)

	count := clamp(level_pcg_config_int(env.graph, node, "Count", 64), 1, LEVEL_PCG_MAX_POINTS)
	spacing := max(level_pcg_config_f32(env.graph, node, "Spacing", 1), 0.01)
	if mode == LEVEL_PCG_SURFACE_MODE_SPACING {
		desired := int(math.ceil(f64(geometry.total_area / (spacing * spacing))))
		if desired < 1 do desired = 1
		if desired > LEVEL_PCG_MAX_POINTS {
			level_pcg_eval_diag(
				env, node, "%s exceeds the %d point budget; truncated",
				node.type_name, LEVEL_PCG_MAX_POINTS,
			)
			desired = LEVEL_PCG_MAX_POINTS
		}
		count = desired
	} else if level_pcg_config_int(env.graph, node, "Count", 64) > LEVEL_PCG_MAX_POINTS {
		level_pcg_eval_diag(
			env, node, "%s exceeds the %d point budget; truncated",
			node.type_name, LEVEL_PCG_MAX_POINTS,
		)
	}

	offset := level_pcg_config_f32(env.graph, node, "Offset", 0)
	align := level_pcg_config_bool(env.graph, node, "Align to Normal", false)
	config_seed := u64(u32(level_pcg_config_int(env.graph, node, "Seed", 0)))
	base_seed := env.input.seed ~ config_seed

	cumulative := make([]f32, len(geometry.triangles), env.allocator)
	defer delete(cumulative)
	running := f32(0)
	for triangle, i in geometry.triangles {
		running += triangle.area
		cumulative[i] = running
	}
	total_area := max(running, 1e-6)

	out := level_pcg_env_new_set(env)
	if out < 0 do return -1
	average_spacing := spacing
	if mode == LEVEL_PCG_SURFACE_MODE_COUNT {
		average_spacing = f32(math.sqrt(f64(max(geometry.total_area, 1e-6) / f32(count))))
	}
	level_pcg_eval_add_sampler(env, node, LEVEL_PCG_SAMPLER_HINT {
		kind      = .Discs,
		spacing   = max(average_spacing, 0.01),
		count     = count,
		id_stable = true,
	})

	points := &env.sets[out].points
	for i in 0 ..< count {
		sample_index := u64(i)
		point_seed := level_pcg_hash_combine(
			base_seed,
			level_pcg_hash_combine(u64(node.id.index), sample_index),
		)
		rng := point_seed
		u := level_pcg_rng_unit(&rng) * total_area
		tri_index := level_pcg_mesh_sample_triangle(cumulative, u)
		triangle := geometry.triangles[tri_index]
		r1 := f32(math.sqrt(f64(level_pcg_rng_unit(&rng))))
		r2 := level_pcg_rng_unit(&rng)
		w0 := 1 - r1
		w1 := r1 * (1 - r2)
		w2 := r1 * r2
		position := [3]f32{
			w0 * triangle.positions[0][0] + w1 * triangle.positions[1][0] + w2 * triangle.positions[2][0],
			w0 * triangle.positions[0][1] + w1 * triangle.positions[1][1] + w2 * triangle.positions[2][1],
			w0 * triangle.positions[0][2] + w1 * triangle.positions[1][2] + w2 * triangle.positions[2][2],
		}
		blended := [3]f32{
			w0 * triangle.normals[0][0] + w1 * triangle.normals[1][0] + w2 * triangle.normals[2][0],
			w0 * triangle.normals[0][1] + w1 * triangle.normals[1][1] + w2 * triangle.normals[2][1],
			w0 * triangle.normals[0][2] + w1 * triangle.normals[1][2] + w2 * triangle.normals[2][2],
		}
		normal := level_pcg_mesh_normalize(blended, triangle.face_normal)
		position += normal * offset
		rotation: quaternion128 = quaternion(w = 1, x = 0, y = 0, z = 0)
		if align do rotation = level_pcg_variation_align_quat(normal, 180)
		append(points, LEVEL_PCG_POINT {
			id       = level_pcg_make_point_id(
				env.input.generator_id, node.id.index, env.input.generator_id, sample_index,
			),
			position = position,
			rotation = rotation,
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
level_pcg_eval_mesh_to_points :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> int {
	_ = depth
	asset_source, has_asset := level_pcg_mesh_config_asset(env, node)
	if !has_asset do return -1
	geometry, load_error := level_pcg_mesh_geometry_load(
		env.input.asset_root, asset_source, env.allocator,
	)
	if len(load_error) > 0 {
		level_pcg_eval_diag(
			env, node, "%s could not load '%s': %s", node.type_name, asset_source, load_error,
		)
		delete(load_error, env.allocator)
		return -1
	}
	defer level_pcg_mesh_geometry_destroy(&geometry, env.allocator)
	if len(geometry.vertices) == 0 {
		level_pcg_eval_diag(env, node, "%s found no vertices in '%s'", node.type_name, asset_source)
		return -1
	}

	merge := level_pcg_config_bool(env.graph, node, "Merge Vertices", false)
	offset := level_pcg_config_f32(env.graph, node, "Offset", 0)
	align := level_pcg_config_bool(env.graph, node, "Align to Normal", false)
	seen: map[[3]u32]bool
	if merge do seen = make(map[[3]u32]bool, len(geometry.vertices))
	defer if seen != nil do delete(seen)

	out := level_pcg_env_new_set(env)
	if out < 0 do return -1
	points := &env.sets[out].points
	truncated := false
	for vertex in geometry.vertices {
		if len(points) >= LEVEL_PCG_MAX_POINTS {
			truncated = true
			break
		}
		position := vertex.position
		if merge {
			key := [3]u32{
				transmute(u32)position[0],
				transmute(u32)position[1],
				transmute(u32)position[2],
			}
			if seen[key] do continue
			seen[key] = true
		}
		sample_index := u64(len(points))
		point_seed := level_pcg_hash_combine(
			env.input.seed,
			level_pcg_hash_combine(u64(node.id.index), sample_index),
		)
		normal := vertex.normal
		position += normal * offset
		rotation: quaternion128 = quaternion(w = 1, x = 0, y = 0, z = 0)
		if align do rotation = level_pcg_variation_align_quat(normal, 180)
		append(points, LEVEL_PCG_POINT {
			id       = level_pcg_make_point_id(
				env.input.generator_id, node.id.index, env.input.generator_id, sample_index,
			),
			position = position,
			rotation = rotation,
			scale    = {1, 1, 1},
			normal   = normal,
			density  = 1,
			seed     = point_seed,
			source   = env.input.generator_id,
		})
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
level_pcg_register_mesh_sampling_nodes :: proc(model: ^NG.Node_Graph) {
	if model == nil do return
	point_out := level_pcg_library_output("Points", LEVEL_PCG_TYPE_POINTS)
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_SURFACE_SAMPLER_TYPE, "Sampling",
		"Deterministically samples points over a cooked model or mesh surface",
		nil,
		[]NG.Graph_Port_Desc{point_out},
		[]NG.Graph_Config_Entry{
			{key = "Asset", value = NG.Graph_Value("")},
			{
				key = "Mode", value = NG.Graph_Value(LEVEL_PCG_SURFACE_MODE_COUNT),
				options = LEVEL_PCG_SURFACE_MODES[:],
			},
			{key = "Count", value = NG.Graph_Value(i32(64))},
			{key = "Spacing", value = NG.Graph_Value(f32(1))},
			{key = "Seed", value = NG.Graph_Value(i32(0))},
			{key = "Offset", value = NG.Graph_Value(f32(0))},
			{key = "Align to Normal", value = NG.Graph_Value(false)},
		},
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_MESH_TO_POINTS_TYPE, "Sampling",
		"Converts the vertices of a cooked model or mesh asset into points",
		nil,
		[]NG.Graph_Port_Desc{point_out},
		[]NG.Graph_Config_Entry{
			{key = "Asset", value = NG.Graph_Value("")},
			{key = "Merge Vertices", value = NG.Graph_Value(false)},
			{key = "Offset", value = NG.Graph_Value(f32(0))},
			{key = "Align to Normal", value = NG.Graph_Value(false)},
		},
	))
}
