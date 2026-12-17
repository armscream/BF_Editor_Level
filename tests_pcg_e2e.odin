// PCG end-to-end workflow and benchmark tests: `.bgraph` asset -> bounds ->
// terrain/splat snapshot -> asset pipeline variation -> preview/ghost ->
// commit/bake, plus evaluator and ghost rebuild timing checks.
package BF_Editor_Level

import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"

import Core "../../Core"
import CoreEditor "../../Core/Editor"
import mth "../../Core/BF_Math"
import NG "../../Modules/BF_UI/CalcUI/src/GUI/NodeGraph"

@(private)
pcg_e2e_write_graph :: proc(
	t: ^testing.T,
	path: string,
	max_entities: i32,
) -> bool {
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	asset_type := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_ASSET_TYPE_NODE, {0, 0})
	place := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_PLACE_NODE, {220, 0})
	splat := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_SPLAT_FILTER_TYPE, {440, 0})
	set_attr := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_SET_ATTRIBUTE_TYPE, {660, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_COMMIT_OUTPUT_TYPE, {880, 0})
	NG.Graph_Set_Config_Value(
		&graph, asset_type, "Pick Mode", NG.Graph_Value(LEVEL_PCG_VARIANT_PICK_ROUND_ROBIN),
	)
	NG.Graph_Set_Config_Value(&graph, asset_type, "Yaw Range", NG.Graph_Value(f32(30)))
	NG.Graph_Set_Config_Value(&graph, place, "Method", NG.Graph_Value(LEVEL_PCG_PLACE_METHOD_GRID))
	NG.Graph_Set_Config_Value(&graph, place, "Spacing", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, place, "Min Spacing", NG.Graph_Value(f32(0)))
	NG.Graph_Set_Config_Value(
		&graph, splat, LEVEL_PCG_SPLAT_MODE_KEY, NG.Graph_Value(LEVEL_PCG_SPLAT_MODE_SELECTED),
	)
	NG.Graph_Set_Config_Value(&graph, splat, LEVEL_PCG_SPLAT_LAYERS_KEY, NG.Graph_Value("Grass"))
	NG.Graph_Set_Config_Value(&graph, set_attr, "Name", NG.Graph_Value("Biome"))
	NG.Graph_Set_Config_Value(&graph, set_attr, "Type", NG.Graph_Value(LEVEL_PCG_ATTRIBUTE_TYPE_INT))
	NG.Graph_Set_Config_Value(&graph, set_attr, "Int Value", NG.Graph_Value(i32(2)))
	NG.Graph_Set_Config_Value(&graph, output, "Name Prefix", NG.Graph_Value("Forest"))
	NG.Graph_Set_Config_Value(&graph, output, "Max Entities", NG.Graph_Value(max_entities))
	if !testing.expect(t, pcg_pipeline_test_wire(&graph, asset_type, "Asset Type", place, "Asset Type")) do return false
	if !testing.expect(t, pcg_pipeline_test_wire(&graph, place, "Placements", splat, "Points")) do return false
	if !testing.expect(t, pcg_pipeline_test_wire(&graph, splat, "Points", set_attr, "Points")) do return false
	if !testing.expect(t, pcg_pipeline_test_wire(&graph, set_attr, "Points", output, "Points")) do return false
	text := NG.Graph_Save(&graph, true)
	defer delete(text)
	return os.write_entire_file(path, transmute([]byte)text) == nil
}

@(test)
test_pcg_e2e_graph_asset_bounds_ghost_splat_variation_commit_bake :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)
	defer level_pcg_state_free_all()

	terrain := &LEVEL_DOC_VALUE.terrain
	testing.expect(t, level_terrain_reserve(terrain, 4, 1, 8, {0, 0, 0}, context.allocator))
	testing.expect(t, level_splat_reserve(&terrain.splat, 4, 4, context.allocator))
	testing.expect(t, level_splat_fill(&terrain.splat, 2))
	for z in 0 ..< 4 {
		for x in 0 ..< 4 {
			terrain.splat.texels[z * 4 + x] = x < 2 ? u8(1) : u8(2)
		}
	}
	testing.expect(t, level_splat_set_layer_name(&terrain.splat, 1, "Grass"))
	testing.expect(t, level_splat_set_layer_name(&terrain.splat, 2, "Rock"))

	graph_path := pcg_bounds_test_temp_path(t, "e2e.bgraph")
	defer {
		delete(graph_path, context.allocator)
		_ = os.remove(graph_path)
	}
	testing.expect(t, pcg_e2e_write_graph(t, graph_path, 8), "write end-to-end graph")

	index := level_pcg_generator_add_default(&LEVEL_DOC_VALUE.generators, context.allocator)
	testing.expect(t, index >= 0)
	if index < 0 do return
	record := &LEVEL_DOC_VALUE.generators[index]
	id := record.id
	level_pcg_bounds_apply_default_box(record, {})
	record.shape = .Box
	record.local_bounds = mth.AABB{min = {0, 0, 0}, max = {2, 4, 2}}
	record.transform = Core.Map_DB_Transform {
		rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
		scale    = {1, 1, 1},
	}
	level_pcg_generator_sync_bounds(record)
	record.output_policy = .Commit_Entities
	record.preview_flags = {.Bounds, .Spacing, .Applied, .Excluded, .Splat_Mask}
	level_pcg_generator_set_graph_source(record, graph_path, context.allocator)
	testing.expect(t, level_pcg_generator_add_asset(record, Core.ASSET_INVALID, "models/pine.bmodel", 1, context.allocator) == 0)
	testing.expect(t, level_pcg_generator_add_asset(record, Core.ASSET_INVALID, "models/oak.bmodel", 1, context.allocator) == 1)

	testing.expect(t, level_pcg_evaluate_generator(id, false), "evaluate bounds graph")
	testing.expect_value(t, record.last_status, LEVEL_PCG_STATUS.Ok)
	preview_index := level_pcg_preview_find(id)
	if !testing.expect(t, preview_index >= 0, "preview installed") do return
	preview := &LEVEL_PCG_STATE_VALUE.previews[preview_index]
	testing.expect_value(t, len(preview.points), 6)
	testing.expect_value(t, len(preview.rejected), 3)
	for rejected in preview.rejected do testing.expect_value(t, rejected.reason, LEVEL_PCG_REJECT_KIND.Splat)
	testing.expect_value(t, preview.output_type, LEVEL_PCG_COMMIT_OUTPUT_TYPE)
	testing.expect_value(t, preview.output_label, "Forest")
	testing.expect_value(t, preview.output_cap, 8)
	testing.expect_value(t, len(preview.attribute_store.defs), 1)
	if len(preview.attribute_store.defs) == 1 {
		testing.expect_value(t, preview.attribute_store.defs[0].name, "Biome")
		testing.expect_value(t, preview.attribute_store.defs[0].type, LEVEL_PCG_ATTRIBUTE_TYPE.Int)
	}
	first_slots := make([]u32, len(preview.points), context.temp_allocator)
	for point, i in preview.points {
		first_slots[i] = point.asset_slot
		testing.expect(t, point.layer == 1, "splat filter keeps Grass placements")
		testing.expect(t, point.pipeline != 0)
		testing.expect(t, strings.contains(preview.attribute_text, "Biome:Int"))
	}
	seen_slots: [2]bool
	for slot in first_slots do seen_slots[slot % 2] = true
	testing.expect(t, seen_slots[0] && seen_slots[1], "round-robin variation uses both assets")

	ghost_index := level_pcg_ghost_find(id)
	if !testing.expect(t, ghost_index >= 0, "ghost assembled") do return
	ghost := &LEVEL_PCG_STATE_VALUE.ghosts[ghost_index]
	testing.expect_value(t, ghost.stats.points_total, 6)
	testing.expect_value(t, ghost.stats.points_shown, 6)
	testing.expect(t, len(ghost.bounds_lines) > 0)
	testing.expect(t, len(ghost.spacing_lines) > 0)
	testing.expect(t, len(ghost.applied_lines) > 0)
	counted := 0
	for entry in ghost.stats.counts do counted += entry.count
	testing.expect_value(t, counted, 6)

	bench_start := time.tick_now()
	for _ in 0 ..< 5 do level_pcg_ghost_rebuild(id)
	ghost_ms := time.duration_milliseconds(time.tick_diff(bench_start, time.tick_now()))
	testing.expectf(t, ghost_ms < 5000, "ghost rebuilds stay bounded (%.1f ms)", ghost_ms)

	// Re-evaluation is deterministic and keeps the same stable IDs and picks.
	testing.expect(t, level_pcg_evaluate_generator(id, false), "re-evaluate bounds graph")
	preview = &LEVEL_PCG_STATE_VALUE.previews[level_pcg_preview_find(id)]
	testing.expect_value(t, len(preview.points), 6)
	for point, i in preview.points {
		testing.expect_value(t, point.asset_slot, first_slots[i])
	}

	state: PCG_TEST_COMMIT
	defer pcg_test_commit_free(&state)
	hooks := LEVEL_PCG_COMMIT_HOOKS {
		user         = rawptr(&state),
		spawn        = pcg_test_commit_spawn,
		get          = pcg_test_commit_get,
		remove       = pcg_test_commit_remove,
		spawn_at     = pcg_test_commit_spawn_at,
		set_transform = pcg_test_commit_set_transform,
	}
	testing.expect(t, level_pcg_commit_generator(id, &hooks), "commit graph output")
	testing.expect_value(t, len(record.committed), 6)
	testing.expect_value(t, len(state.entities), 6)
	for entity in state.entities {
		testing.expect(t, strings.has_prefix(entity.name, "Forest #"))
		testing.expect(t, strings.has_prefix(entity.asset_source, "models/"))
		testing.expect(t, strings.has_prefix(entity.source, "models/"))
	}

	// The graph's output node cap bounds commit before touching entities.
	testing.expect(t, pcg_e2e_write_graph(t, graph_path, 4), "rewrite graph with lower cap")
	testing.expect(t, !level_pcg_commit_generator(id, &hooks), "commit enforces the output cap")
	testing.expect(t, strings.contains(record.status_message, "entity budget"))
	testing.expect_value(t, len(state.entities), 6)

	// Bake the evaluated preview points through the public cook path.
	files := pcg_bake_test_setup(t)
	defer pcg_bake_test_cleanup(&files)
	if !pcg_bake_test_write_source(t, &files) do return
	bake_assets := make([]LEVEL_PCG_ASSET, 2, context.allocator)
	defer {
		for &asset in bake_assets {
			if len(asset.source) > 0 do delete(asset.source, context.allocator)
		}
		delete(bake_assets, context.allocator)
	}
	for i in 0 ..< len(bake_assets) {
		bake_assets[i] = LEVEL_PCG_ASSET {
			asset_id = Core.ASSET_INVALID,
			source   = strings.clone("source.bmodel", context.allocator),
			weight   = 1,
		}
	}
	preview = &LEVEL_PCG_STATE_VALUE.previews[level_pcg_preview_find(id)]
	baked := level_pcg_bake_to_paths(
		preview.points, bake_assets, files.root, files.model, files.mesh,
		"source.bmesh", "E2E Baked", context.allocator,
	)
	defer level_pcg_bake_result_free(&baked, context.allocator)
	testing.expectf(t, baked.ok, "bake preview points: %s", baked.message)
	if baked.ok {
		testing.expect_value(t, baked.point_count, 6)
		testing.expect_value(t, baked.instance_count, 6)
		testing.expect_value(t, baked.vertex_count, 18)
		testing.expect_value(t, baked.triangle_count, 6)
	}
}

@(test)
test_pcg_e2e_benchmark_evaluation :: proc(t: ^testing.T) {
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	height := NG.Graph_Add_Typed_Node(&graph, "Height Filter", {200, 0})
	transform := NG.Graph_Add_Typed_Node(&graph, "Random Transform", {400, 0})
	set_attr := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_SET_ATTRIBUTE_TYPE, {600, 0})
	attr_filter := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_ATTRIBUTE_FILTER_TYPE, {800, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {1000, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, transform, "Jitter X", NG.Graph_Value(f32(0.1)))
	NG.Graph_Set_Config_Value(&graph, set_attr, "Name", NG.Graph_Value("Score"))
	NG.Graph_Set_Config_Value(&graph, set_attr, "Type", NG.Graph_Value(LEVEL_PCG_ATTRIBUTE_TYPE_FLOAT))
	NG.Graph_Set_Config_Value(&graph, set_attr, "Randomize", NG.Graph_Value(true))
	NG.Graph_Set_Config_Value(&graph, set_attr, "Min", NG.Graph_Value(f32(0)))
	NG.Graph_Set_Config_Value(&graph, set_attr, "Max", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, attr_filter, "Name", NG.Graph_Value("Score"))
	NG.Graph_Set_Config_Value(&graph, attr_filter, "Type", NG.Graph_Value(LEVEL_PCG_ATTRIBUTE_TYPE_FLOAT))
	NG.Graph_Set_Config_Value(&graph, attr_filter, "Comparison", NG.Graph_Value(LEVEL_PCG_ATTRIBUTE_COMPARE_GREATER_EQUAL))
	NG.Graph_Set_Config_Value(&graph, attr_filter, "Value", NG.Graph_Value(f32(0)))
	if !testing.expect(t, pcg_pipeline_test_wire(&graph, grid, "Points", height, "Points")) do return
	if !testing.expect(t, pcg_pipeline_test_wire(&graph, height, "Points", transform, "Points")) do return
	if !testing.expect(t, pcg_pipeline_test_wire(&graph, transform, "Points", set_attr, "Points")) do return
	if !testing.expect(t, pcg_pipeline_test_wire(&graph, set_attr, "Points", attr_filter, "Points")) do return
	if !testing.expect(t, pcg_pipeline_test_wire(&graph, attr_filter, "Points", output, "Points")) do return

	input := LEVEL_PCG_EVAL_INPUT {
		generator_id = CoreEditor.Level_Object_ID(9001),
		seed         = 777,
		bounds       = mth.AABB{min = {0, 0, 0}, max = {15, 4, 15}},
		have_bounds  = true,
	}
	warm := level_pcg_evaluate_graph(&graph, input, context.allocator)
	testing.expect(t, warm.ok, "benchmark graph evaluates")
	expected_points := len(warm.points)
	testing.expect(t, expected_points > 0)
	level_pcg_eval_result_free(&warm, context.allocator)

	iterations := 8
	start := time.tick_now()
	for _ in 0 ..< iterations {
		result := level_pcg_evaluate_graph(&graph, input, context.allocator)
		testing.expect(t, result.ok)
		testing.expect_value(t, len(result.points), expected_points)
		level_pcg_eval_result_free(&result, context.allocator)
	}
	elapsed_ms := time.duration_milliseconds(time.tick_diff(start, time.tick_now()))
	testing.expectf(
		t, elapsed_ms < 15000,
		"evaluation benchmark stayed within budget (%d x %d pts in %.1f ms)",
		iterations, expected_points, elapsed_ms,
	)
}
