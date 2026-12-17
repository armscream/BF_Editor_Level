// PCG remaining-work tests: density heatmap ghost, socket rules/occupancy,
// stable sampler IDs, override operations/rebasing, foliage variation manifest
// expansion, partitioned bake output and bounds runtime metadata persistence.
package BF_Editor_Level

import "core:fmt"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"

import Core "../../Core"
import CoreEditor "../../Core/Editor"
import mth "../../Core/BF_Math"
import formats "../../Shared/Asset_Formats"
import NG "../../Modules/BF_UI/CalcUI/src/GUI/NodeGraph"

@(test)
test_pcg_density_heatmap_ghost :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_alloc := pcg_ghost_test_setup()
	defer pcg_ghost_test_teardown(old_alloc)

	graph_path := pcg_bounds_test_temp_path(t, "density_heatmap.bgraph")
	defer {
		delete(graph_path, context.allocator)
		_ = os.remove(graph_path)
	}
	testing.expect(t, pcg_bounds_test_write_graph(graph_path, 1), "write density graph")
	index := level_pcg_generator_add_default(&LEVEL_DOC_VALUE.generators, context.allocator)
	testing.expect(t, index >= 0)
	if index < 0 do return
	record := &LEVEL_DOC_VALUE.generators[index]
	id := record.id
	level_pcg_generator_set_graph_source(record, graph_path, context.allocator)
	record.bounds = mth.AABB{min = {0, 0, 0}, max = {4, 4, 4}}
	record.have_bounds = true
	record.preview_flags = {.Bounds, .Spacing, .Applied, .Density}
	testing.expect(t, level_pcg_evaluate_generator(id, false), "evaluate density graph")
	ghost_index := level_pcg_ghost_find(id)
	testing.expect(t, ghost_index >= 0)
	if ghost_index >= 0 {
		ghost := &LEVEL_PCG_STATE_VALUE.ghosts[ghost_index]
		testing.expect(t, ghost.stats.density_cells > 0, "density heatmap has cells")
		testing.expect(t, ghost.stats.density_shown > 0, "density heatmap draws cells")
		testing.expect(t, len(ghost.density_lines) > 0, "density heatmap lines")
		testing.expect(t, strings.contains(level_pcg_ghost_stats_text(&ghost.stats), "density:"))
	}
	record.preview_flags = {.Bounds}
	level_pcg_ghost_rebuild(id)
	if ghost_index := level_pcg_ghost_find(id); ghost_index >= 0 {
		ghost := &LEVEL_PCG_STATE_VALUE.ghosts[ghost_index]
		testing.expect_value(t, len(ghost.density_lines), 0)
		testing.expect_value(t, ghost.stats.density_cells, 0)
	}
}

@(private)
pcg_remaining_test_socket_eval :: proc(
	graph: ^NG.Node_Graph,
	asset_meta: ^LEVEL_PCG_ASSET_META,
	target: LEVEL_PCG_SOCKET_SNAPSHOT,
	generator_id: CoreEditor.Level_Object_ID,
	bounds: mth.AABB,
) -> LEVEL_PCG_EVAL_RESULT {
	assets := make([]LEVEL_PCG_ASSET, 1, context.allocator)
	defer {
		delete(assets[0].source, context.allocator)
		delete(assets, context.allocator)
	}
	assets[0] = LEVEL_PCG_ASSET {
		asset_id = Core.Asset_ID(9),
		source   = strings.clone("models/attach.bmodel", context.allocator),
		weight   = 1,
	}
	metas := make([]LEVEL_PCG_ASSET_META, 1, context.allocator)
	defer delete(metas, context.allocator)
	metas[0] = asset_meta^
	sockets := []LEVEL_PCG_SOCKET_SNAPSHOT{target}
	input := LEVEL_PCG_EVAL_INPUT {
		generator_id = generator_id,
		seed         = 5,
		bounds       = bounds,
		have_bounds  = true,
		assets       = assets,
		asset_metas  = metas,
		sockets      = sockets,
	}
	return level_pcg_evaluate_graph(graph, input, context.allocator)
}

@(test)
test_pcg_socket_rules_and_occupancy :: proc(t: ^testing.T) {
	asset_meta := LEVEL_PCG_ASSET_META{loaded = true}
	asset_meta.sockets = make([dynamic]LEVEL_PCG_ASSET_SOCKET, 0, 1, context.allocator)
	defer level_pcg_asset_meta_free(&asset_meta, context.allocator)
	append(&asset_meta.sockets, LEVEL_PCG_ASSET_SOCKET {
		name     = strings.clone("attach", context.allocator),
		position = {0, 0, 0},
		rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
		scale    = {1, 1, 1},
	})

	target := LEVEL_PCG_SOCKET_SNAPSHOT {
		id              = CoreEditor.Level_Object_ID(701),
		name            = strings.clone("leaf_anchor", context.allocator),
		rotation        = quaternion(w = 1, x = 0, y = 0, z = 0),
		scale           = {1, 1, 1},
		max_connections = 1,
		accept_tags     = strings.clone("attach", context.allocator),
	}
	defer level_pcg_socket_snapshot_free(&target, context.allocator)

	graph := pcg_pipeline_test_graph(
		method = LEVEL_PCG_PLACE_METHOD_GRID,
		anchor_socket = "attach",
	)
	defer NG.Graph_Free_Storage(&graph)
	NG.Graph_Set_Config_Value(
		&graph, level_pcg_test_find_type_node(&graph, LEVEL_PCG_PLACE_NODE),
		"Spacing", NG.Graph_Value(f32(1)),
	)
	generator_id := CoreEditor.Level_Object_ID(702)
	target.id = generator_id
	result := pcg_remaining_test_socket_eval(
		&graph, &asset_meta, target, generator_id, mth.AABB{min = {0, 0, 0}, max = {2, 0, 2}},
	)
	defer level_pcg_eval_result_free(&result, context.allocator)
	testing.expect(t, result.ok, "socket grid evaluates")
	testing.expect_value(t, len(result.points), 1)
	testing.expect(t, len(result.rejected) > 0, "occupancy limit rejects extra placements")
	found_limit := false
	for diag in result.diagnostics {
		if strings.contains(diag.message, "connection limit") do found_limit = true
	}
	testing.expect(t, found_limit, "occupancy rejection is diagnosed")

	// Reject/accept tag rules and orientation limits are checked by the pure helper.
	rejected_target := target
	rejected_target.max_connections = 0
	rejected_target.reject_tags = "attach"
	testing.expect_value(
		t,
		level_pcg_socket_rule_check(&rejected_target, &asset_meta.sockets[0], quaternion(w = 1, x = 0, y = 0, z = 0), 0),
		LEVEL_PCG_SOCKET_RULE_RESULT.Rule_Rejected,
	)
	not_accepted_target := target
	not_accepted_target.max_connections = 0
	not_accepted_target.accept_tags = "other"
	testing.expect_value(
		t,
		level_pcg_socket_rule_check(&not_accepted_target, &asset_meta.sockets[0], quaternion(w = 1, x = 0, y = 0, z = 0), 0),
		LEVEL_PCG_SOCKET_RULE_RESULT.Rule_Not_Accepted,
	)
	scale_target := target
	scale_target.max_connections = 0
	scale_target.scale_max = 0.5
	testing.expect_value(
		t,
		level_pcg_socket_rule_check(&scale_target, &asset_meta.sockets[0], quaternion(w = 1, x = 0, y = 0, z = 0), 0),
		LEVEL_PCG_SOCKET_RULE_RESULT.Scale_Limit,
	)
	angle_target := target
	angle_target.max_connections = 0
	angle_target.angle_limit_deg = 10
	rotated := level_pcg_quat_from_axis_angle({0, 1, 0}, f32(math.PI * 0.5))
	testing.expect_value(
		t,
		level_pcg_socket_rule_check(&angle_target, &asset_meta.sockets[0], rotated, 0),
		LEVEL_PCG_SOCKET_RULE_RESULT.Orientation_Limit,
	)
}

@(test)
test_pcg_stable_ids_and_override_operations :: proc(t: ^testing.T) {
	terrain := pcg_pipeline_test_flat_terrain()
	defer level_pcg_terrain_snapshot_free(&terrain, context.allocator)
	assets := pcg_pipeline_test_assets()
	defer pcg_pipeline_test_assets_free(assets)

	graph := pcg_pipeline_test_graph(method = LEVEL_PCG_PLACE_METHOD_SCATTER, pick_mode = LEVEL_PCG_VARIANT_PICK_ROUND_ROBIN)
	defer NG.Graph_Free_Storage(&graph)
	input := LEVEL_PCG_EVAL_INPUT {
		generator_id = 801,
		seed         = 33,
		bounds       = mth.AABB{min = {0, 0, 0}, max = {8, 0, 8}},
		have_bounds  = true,
		terrain      = &terrain,
		assets       = assets,
	}
	first := level_pcg_evaluate_graph(&graph, input, context.allocator)
	defer level_pcg_eval_result_free(&first, context.allocator)
	testing.expect(t, first.ok)
	testing.expect(t, len(first.samplers) > 0 && first.samplers[0].id_stable, "scatter sampler reports stable IDs")

	place := level_pcg_test_find_type_node(&graph, LEVEL_PCG_PLACE_NODE)
	NG.Graph_Set_Config_Value(&graph, place, "Count", NG.Graph_Value(i32(20)))
	smaller := level_pcg_evaluate_graph(&graph, input, context.allocator)
	defer level_pcg_eval_result_free(&smaller, context.allocator)
	NG.Graph_Set_Config_Value(&graph, place, "Count", NG.Graph_Value(i32(40)))
	second := level_pcg_evaluate_graph(&graph, input, context.allocator)
	defer level_pcg_eval_result_free(&second, context.allocator)
	testing.expect(t, len(smaller.points) > 0)
	testing.expect(t, len(second.points) >= len(smaller.points))
	for point, i in smaller.points {
		first_id := point.id
		matched := false
		for other in second.points {
			if other.id == first_id {
				matched = true
				testing.expect_value(t, other.position, point.position)
				break
			}
		}
		testing.expectf(t, matched, "scatter point %d keeps its ID when count grows", i)
	}

	generator := LEVEL_PCG_GENERATOR {}
	level_pcg_generator_add_asset(&generator, Core.ASSET_INVALID, "models/a.bmodel", 1, context.allocator)
	level_pcg_generator_add_asset(&generator, Core.ASSET_INVALID, "models/b.bmodel", 1, context.allocator)
	defer level_pcg_generator_free(&generator, context.allocator)
	stable_id := CoreEditor.Level_Object_ID(0xABC)
	_ = level_pcg_generator_set_override(
		&generator, stable_id, {1, 2, 3}, quaternion(w = 1, x = 0, y = 0, z = 0), {1, 1, 1}, context.allocator,
	)
	testing.expect(t, level_pcg_override_select(stable_id))
	testing.expect(t, level_pcg_override_translate_selected(&generator, {4, 0, 0}))
	testing.expect(t, level_pcg_override_rotate_selected(
		&generator, level_pcg_quat_from_axis_angle({0, 1, 0}, f32(math.PI * 0.5)),
	))
	testing.expect(t, level_pcg_override_scale_selected(&generator, {2, 2, 2}))
	testing.expect(t, level_pcg_override_replace_selected_variant(&generator, 1, context.allocator))
	override := &generator.overrides[0]
	testing.expect_value(t, override.position, [3]f32{5, 2, 3})
	testing.expect(t, abs(override.scale.x - 2) < 1e-4)
	testing.expect(t, override.has_asset_slot && override.asset_slot == 1)

	old_transform := Core.Map_DB_Transform {
		position = {0, 0, 0},
		rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
		scale    = {1, 1, 1},
	}
	new_transform := Core.Map_DB_Transform {
		position = {10, 1, 0},
		rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
		scale    = {1, 1, 1},
	}
	testing.expect_value(t, level_pcg_bounds_rebase_overrides(&generator, old_transform, new_transform), 1)
	testing.expect(t, abs(override.position.x - 15) < 1e-4, "override rebased with bounds")
	testing.expect(t, abs(override.position.y - 3) < 1e-4)
	testing.expect(t, level_pcg_override_delete_selected(&generator))
	testing.expect_value(t, len(generator.overrides), 0)
}

@(test)
test_pcg_variation_manifest_and_partitioned_bake :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_allocator := EXT.allocator
	EXT.allocator = context.allocator
	LEVEL_DOC_VALUE = {}
	LEVEL_DOC_VALUE.open = true
	LEVEL_NEXT_OBJECT_ID = 0
	LEVEL_AUTHORING_REVISION = 0
	defer {
		level_doc_reset_layers()
		LEVEL_DOC_VALUE = {}
		EXT.allocator = old_allocator
		LEVEL_NEXT_OBJECT_ID = 0
		LEVEL_AUTHORING_REVISION = 0
	}

	set: formats.Foliage_Variant_Set
	set.name = strings.clone("Oak Set", context.allocator)
	set.parameters_hash = 0x1234
	set.version = formats.FOLIAGE_VARIANTS_VERSION
	append(&set.variants, formats.Foliage_Variant {
		id              = 1,
		seed            = 11,
		weight          = 2,
		tags            = strings.clone("summer", context.allocator),
		combined_source = strings.clone("models/oak_a.bmodel", context.allocator),
	})
	append(&set.variants, formats.Foliage_Variant {
		id              = 2,
		seed            = 22,
		weight          = 1,
		tags            = strings.clone("winter", context.allocator),
		trunk_source    = strings.clone("models/oak_trunk.bmodel", context.allocator),
		branch_source   = strings.clone("models/oak_branch.bmodel", context.allocator),
	})
	text := formats.foliage_variants_serialize(&set, context.allocator)
	defer delete(text, context.allocator)
	parsed, parsed_ok := formats.foliage_variants_parse(text, context.allocator)
	testing.expect(t, parsed_ok, "manifest round-trips")
	testing.expect_value(t, len(parsed.variants), 2)
	if len(parsed.variants) == 2 {
		testing.expect_value(t, parsed.variants[0].combined_source, "models/oak_a.bmodel")
		testing.expect_value(t, parsed.variants[1].trunk_source, "models/oak_trunk.bmodel")
	}
	formats.foliage_variants_destroy(&parsed, context.allocator)

	dir, dir_err := os.temp_directory(context.allocator)
	if dir_err != nil do testing.fail_now(t, "no temp directory")
	defer delete(dir, context.allocator)
	manifest_path, join_err := filepath.join(
		{dir, fmt.tprintf("bf_pcg_variants_%v.bvar", time.tick_now())}, context.allocator,
	)
	if join_err != nil do testing.fail_now(t, "could not build manifest path")
	defer {
		_ = os.remove(manifest_path)
		delete(manifest_path, context.allocator)
	}
	testing.expect(t, os.write_entire_file(manifest_path, transmute([]byte)text) == nil)

	index := level_pcg_generator_add_default(&LEVEL_DOC_VALUE.generators, context.allocator)
	testing.expect(t, index >= 0)
	if index < 0 do return
	generator := &LEVEL_DOC_VALUE.generators[index]
	first := level_pcg_generator_add_asset(generator, Core.ASSET_INVALID, manifest_path, 1, context.allocator)
	testing.expect(t, first >= 0, "manifest expands to model assets")
	testing.expect_value(t, len(generator.assets), 3)
	if len(generator.assets) == 3 {
		testing.expect(t, strings.contains(generator.assets[0].tags, "summer"))
		testing.expect(t, abs(generator.assets[0].weight - 2) < 1e-4)
		testing.expect(t, strings.contains(generator.assets[1].tags, "part:trunk"))
		testing.expect(t, strings.contains(generator.assets[2].tags, "part:branch"))
	}
	formats.foliage_variants_destroy(&set, context.allocator)

	// Partitioned bake writes one mesh/model pair per XZ cell plus a manifest.
	files := pcg_bake_test_setup(t)
	defer pcg_bake_test_cleanup(&files)
	if !pcg_bake_test_write_source(t, &files) do return
	points := make([]LEVEL_PCG_POINT, 2, context.allocator)
	defer delete(points, context.allocator)
	points[0] = LEVEL_PCG_POINT {position = {0, 0, 0}, scale = {1, 1, 1}, density = 1}
	points[1] = LEVEL_PCG_POINT {position = {10, 0, 0}, scale = {1, 1, 1}, density = 1}
	assets := [1]LEVEL_PCG_ASSET {{
		source = files.source_model,
		weight = 1,
	}}
	models_dir := pcg_bake_test_join_file(files.root, "models", t)
	defer delete(models_dir, context.allocator)
	meshes_dir := pcg_bake_test_join_file(files.root, "meshes", t)
	defer delete(meshes_dir, context.allocator)
	partitioned := level_pcg_bake_partitioned(
		points, assets[:], files.root, models_dir, meshes_dir, "stream", "Stream",
		f32(5), context.allocator,
	)
	defer level_pcg_bake_partition_result_free(&partitioned, context.allocator)
	testing.expectf(t, partitioned.ok, "partitioned bake: %s", partitioned.message)
	if partitioned.ok {
		testing.expect_value(t, len(partitioned.batches), 2)
		manifest, read_err := os.read_entire_file(partitioned.manifest_path, context.allocator)
		testing.expect(t, read_err == nil)
		if read_err == nil {
			testing.expect(t, strings.contains(string(manifest), "bpcg version=1"))
			testing.expect(t, strings.contains(string(manifest), "batch ix="))
			parsed_manifest, parsed_ok := level_pcg_runtime_manifest_parse(
				string(manifest), context.allocator,
			)
			testing.expect(t, parsed_ok, "runtime manifest parses")
			if parsed_ok {
				defer level_pcg_runtime_manifest_free(&parsed_manifest, context.allocator)
				testing.expect_value(t, parsed_manifest.stem, "stream")
				testing.expect(t, abs(parsed_manifest.cell_size - 5) < 1e-4)
				testing.expect_value(t, len(parsed_manifest.batches), 2)
				if len(parsed_manifest.batches) == 2 {
					testing.expect_value(t, parsed_manifest.batches[0].ix, i32(0))
					testing.expect_value(t, parsed_manifest.batches[1].ix, i32(2))
					testing.expect(t, strings.contains(parsed_manifest.batches[0].model_source, "stream_c0_0.bmodel"))
				}
				batch, batch_index := level_pcg_runtime_manifest_find_batch(&parsed_manifest, 2, 0)
				testing.expect(t, batch != nil && batch_index == 1)
				cell, cell_ok := level_pcg_runtime_manifest_cell_for_position(&parsed_manifest, {10, 0, 0})
				testing.expect(t, cell_ok && cell.ix == 2 && cell.iz == 0)
			}
			delete(manifest, context.allocator)
		}
		loaded_manifest, loaded_ok := level_pcg_runtime_manifest_load(
			partitioned.manifest_path, context.allocator,
		)
		testing.expect(t, loaded_ok, "runtime manifest loads from disk")
		if loaded_ok do level_pcg_runtime_manifest_free(&loaded_manifest, context.allocator)
		for &batch in partitioned.batches {
			_ = os.remove(batch.model_path)
			_ = os.remove(batch.mesh_path)
		}
		_ = os.remove(partitioned.manifest_path)
	}

	// Runtime policy and partition cell size persist in bounds extras.
	generator.runtime_policy = .Bake_For_Runtime
	generator.partition_cell_size = 16
	save_path := pcg_bounds_test_temp_path(t, "runtime_policy.blevel")
	defer {
		delete(save_path, context.allocator)
		_ = os.remove(save_path)
	}
	testing.expect(t, level_file_save(save_path), "save runtime policy")
	level_doc_reset_layers()
	LEVEL_DOC_VALUE.open = true
	testing.expect(t, level_file_load(save_path), "load runtime policy")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.generators), 1)
	if len(LEVEL_DOC_VALUE.generators) == 1 {
		loaded := &LEVEL_DOC_VALUE.generators[0]
		testing.expect_value(t, loaded.runtime_policy, LEVEL_PCG_RUNTIME_POLICY.Bake_For_Runtime)
		testing.expect(t, abs(loaded.partition_cell_size - 16) < 1e-4)
	}
}

@(test)
test_pcg_bounds_shape_handle_adjustments :: proc(t: ^testing.T) {
	record := LEVEL_PCG_GENERATOR {}
	record.shape = .Box
	record.local_bounds = mth.AABB{min = {-1, -1, -1}, max = {1, 1, 1}}
	testing.expect(t, level_pcg_bounds_adjust_shape_handle(&record, 0, 2))
	testing.expect(t, abs(record.local_bounds.max.x - 3) < 1e-4)
	record.shape = .Sphere
	record.shape_params = {2, 0, 0}
	testing.expect(t, level_pcg_bounds_adjust_shape_handle(&record, 0, 1))
	testing.expect(t, abs(record.shape_params[0] - 3) < 1e-4)
	record.shape = .Spline
	record.shape_params = {1, 2, 0}
	testing.expect(t, level_pcg_bounds_adjust_shape_handle(&record, 1, 1))
	testing.expect(t, abs(record.shape_params[1] - 3) < 1e-4)
	record.shape = .Terrain_Region
	record.shape_params = {0, 0, 0}
	testing.expect(t, level_pcg_bounds_adjust_shape_handle(&record, 0, 1.5))
	testing.expect(t, abs(record.shape_params[2] - 1.5) < 1e-4)
	testing.expect(t, strings.contains(level_pcg_bounds_handle_text(&record), "inset 1.50"))
}
