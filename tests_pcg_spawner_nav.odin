// Entity/static-mesh spawner, nav-mesh sampler, Blueprint and Data Layer
// alias tests: catalog pins, deterministic evaluation, validation, commit
// archetype application and undo/redo restoration.
package BF_Editor_Level

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:testing"

import Core "../../Core"
import CoreEditor "../../Core/Editor"
import mth "../../Core/BF_Math"
import NG "../../Modules/BF_UI/facade"

@(private)
pcg_spawner_test_write_entity_graph :: proc(
	t: ^testing.T,
	suffix: string,
	spacing: f32,
	archetype: string,
) -> string {
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	spawner := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_ENTITY_SPAWNER_TYPE, {200, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {420, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(spacing))
	NG.Graph_Set_Config_Value(&graph, spawner, "Archetype", NG.Graph_Value(archetype))
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", spawner, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, spawner, "Out", output, "Points").index != 0)
	text := NG.Graph_Save(&graph, true)
	defer delete(text)
	dir, dir_err := os.temp_directory(context.allocator)
	if dir_err != nil do testing.fail_now(t, "no temp directory")
	defer delete(dir, context.allocator)
	joined, join_err := filepath.join(
		{dir, fmt.tprintf("bf_editor_level_pcg_spawner_%s.bgraph", suffix)}, context.allocator,
	)
	if join_err != nil do testing.fail_now(t, "could not build a temp path")
	testing.expect(t, os.write_entire_file(joined, transmute([]byte)text) == nil, "write graph")
	return joined
}

@(test)
test_pcg_spawner_nav_catalog_and_pins :: proc(t: ^testing.T) {
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	for name in ([]string{
		LEVEL_PCG_ENTITY_SPAWNER_TYPE,
		LEVEL_PCG_SPAWN_ENTITY_TYPE,
		LEVEL_PCG_STATIC_MESH_SPAWNER_TYPE,
		LEVEL_PCG_NAV_MESH_SAMPLER_TYPE,
		LEVEL_PCG_DATA_LAYER_FILTER_TYPE,
		LEVEL_PCG_BLUEPRINT_TYPE,
		LEVEL_PCG_BLUEPRINT_ALIAS_TYPE,
	}) {
		testing.expectf(t, NG.Graph_Find_Type(&graph, name) >= 0, "%s must be registered", name)
	}
	spawner_index := NG.Graph_Find_Type(&graph, LEVEL_PCG_ENTITY_SPAWNER_TYPE)
	if spawner_index >= 0 {
		node_type := &graph.types[spawner_index]
		testing.expect_value(t, len(node_type.inputs), 1)
		testing.expect_value(t, node_type.inputs[0].name, "Points")
		testing.expect_value(t, node_type.inputs[0].type, LEVEL_PCG_PIN_TYPE_POINT)
		testing.expect_value(t, node_type.outputs[0].type, LEVEL_PCG_PIN_TYPE_POINT)
	}
	nav_index := NG.Graph_Find_Type(&graph, LEVEL_PCG_NAV_MESH_SAMPLER_TYPE)
	if nav_index >= 0 {
		node_type := &graph.types[nav_index]
		testing.expect_value(t, len(node_type.inputs), 0)
		testing.expect_value(t, node_type.outputs[0].type, LEVEL_PCG_PIN_TYPE_POINT)
	}
	testing.expect_value(
		t,
		level_pcg_pin_usage_for(LEVEL_PCG_ENTITY_SPAWNER_TYPE, "Points", .Input),
		LEVEL_PCG_PIN_USAGE.Required,
	)
	testing.expect_value(
		t,
		level_pcg_pin_usage_for(LEVEL_PCG_STATIC_MESH_SPAWNER_TYPE, "Points", .Input),
		LEVEL_PCG_PIN_USAGE.Required,
	)
	testing.expect_value(
		t,
		level_pcg_pin_usage_for(LEVEL_PCG_DATA_LAYER_FILTER_TYPE, "Points", .Input),
		LEVEL_PCG_PIN_USAGE.Required,
	)
}

@(test)
test_pcg_entity_spawner_tags_points_and_validates :: proc(t: ^testing.T) {
	bounds := mth.AABB{min = {0, 0, 0}, max = {2, 0, 2}}
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	spawner := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_ENTITY_SPAWNER_TYPE, {200, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {420, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(2)))
	NG.Graph_Set_Config_Value(&graph, spawner, "Archetype", NG.Graph_Value("human-character"))
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", spawner, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, spawner, "Out", output, "Points").index != 0)
	result := pcg_lib_test_eval(&graph, bounds)
	defer level_pcg_eval_result_free(&result, context.allocator)
	testing.expect(t, result.ok, "Entity Spawner evaluates")
	testing.expect_value(t, len(result.points), 4)
	for &point in result.points {
		testing.expect_value(t, level_pcg_point_archetype(&point), "human-character")
	}
	NG.Graph_Free_Storage(&graph)

	// Empty and over-cap archetypes fail validation.
	graph = pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	empty := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_ENTITY_SPAWNER_TYPE, {0, 0})
	_ = NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {220, 0})
	report := level_pcg_graph_validate(&graph, context.allocator)
	testing.expect(t, pcg_lib_test_report_has(&report, "Entity Spawner needs an Archetype", .Error))
	level_pcg_graph_validation_free(&report, context.allocator)
	long_buf: [LEVEL_PCG_POINT_ARCHETYPE_CAP + 1]u8
	for i in 0 ..< len(long_buf) do long_buf[i] = 'a'
	NG.Graph_Set_Config_Value(&graph, empty, "Archetype", NG.Graph_Value(string(long_buf[:])))
	report = level_pcg_graph_validate(&graph, context.allocator)
	testing.expect(t, pcg_lib_test_report_has(&report, "Archetype exceeds", .Error))
	level_pcg_graph_validation_free(&report, context.allocator)
}

@(test)
test_pcg_static_mesh_spawner_assigns_asset_slot :: proc(t: ^testing.T) {
	bounds := mth.AABB{min = {0, 0, 0}, max = {2, 0, 2}}
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	spawner := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_STATIC_MESH_SPAWNER_TYPE, {200, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {420, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(2)))
	NG.Graph_Set_Config_Value(&graph, spawner, "Asset", NG.Graph_Value("models/rock.bmodel"))
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", spawner, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, spawner, "Out", output, "Points").index != 0)
	assets := []LEVEL_PCG_ASSET {
		{source = "models/tree.bmodel"},
		{source = "models/rock.bmodel"},
	}
	input := LEVEL_PCG_EVAL_INPUT {
		generator_id = CoreEditor.Level_Object_ID(505),
		seed         = 77,
		bounds       = bounds,
		have_bounds  = true,
		assets       = assets,
	}
	result := level_pcg_evaluate_graph(&graph, input, context.allocator)
	defer level_pcg_eval_result_free(&result, context.allocator)
	testing.expect(t, result.ok, "Static Mesh Spawner evaluates")
	testing.expect_value(t, len(result.points), 4)
	for point in result.points do testing.expect_value(t, point.asset_slot, u32(1))

	NG.Graph_Set_Config_Value(&graph, spawner, "Asset", NG.Graph_Value("models/missing.bmodel"))
	missing := level_pcg_evaluate_graph(&graph, input, context.allocator)
	defer level_pcg_eval_result_free(&missing, context.allocator)
	testing.expect(t, !missing.ok, "missing Static Mesh Spawner asset fails")
	testing.expect(t, len(missing.diagnostics) > 0)
}

@(test)
test_pcg_nav_mesh_sampler_samples_walkable_cells :: proc(t: ^testing.T) {
	walkable := [?]u8 {0, 0, 0, 0, 1, 0, 0, 0, 1}
	heights := [?]f32 {2, 2, 2, 2, 2, 2, 2, 2, 2}
	snapshot := LEVEL_PCG_NAV_SNAPSHOT {
		valid     = true,
		origin    = {0, 0, 0},
		cell_size = 1,
		width     = 3,
		height    = 3,
		walkable  = walkable[:],
		heights   = heights[:],
	}
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	sampler := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_NAV_MESH_SAMPLER_TYPE, {0, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {220, 0})
	testing.expect(t, pcg_test_wire(t, &graph, sampler, "Out", output, "Points").index != 0)
	input := LEVEL_PCG_EVAL_INPUT {
		generator_id = CoreEditor.Level_Object_ID(505),
		seed         = 77,
		bounds       = mth.AABB{min = {0, 0, 9}, max = {2, 0, 11}},
		have_bounds  = true,
		nav          = &snapshot,
	}
	first := level_pcg_evaluate_graph(&graph, input, context.allocator)
	defer level_pcg_eval_result_free(&first, context.allocator)
	testing.expect(t, first.ok, "Nav Mesh Sampler evaluates")
	testing.expect_value(t, len(first.points), 2)
	if len(first.points) == 2 {
		testing.expect_value(t, first.points[0].position, [3]f32{1, 2, 1})
		testing.expect_value(t, first.points[1].position, [3]f32{2, 2, 2})
	}
	second := level_pcg_evaluate_graph(&graph, input, context.allocator)
	defer level_pcg_eval_result_free(&second, context.allocator)
	testing.expect(t, second.ok)
	testing.expect_value(t, len(second.points), len(first.points))
	for point, i in first.points {
		testing.expect_value(t, point.id, second.points[i].id)
		testing.expect_value(t, point.position, second.points[i].position)
	}

	// Spacing keeps only deterministic accepted cells.
	NG.Graph_Set_Config_Value(&graph, sampler, "Spacing", NG.Graph_Value(f32(4)))
	spaced := level_pcg_evaluate_graph(&graph, input, context.allocator)
	defer level_pcg_eval_result_free(&spaced, context.allocator)
	testing.expect(t, spaced.ok)
	testing.expect_value(t, len(spaced.points), 1)

	// A missing snapshot reports a clear diagnostic.
	no_nav_input := input
	no_nav_input.nav = nil
	failed := level_pcg_evaluate_graph(&graph, no_nav_input, context.allocator)
	defer level_pcg_eval_result_free(&failed, context.allocator)
	testing.expect(t, !failed.ok)
	testing.expect(t, len(failed.diagnostics) > 0)
}

@(test)
test_pcg_blueprint_node_alias_evaluates_subgraph :: proc(t: ^testing.T) {
	child_text := pcg_sub_test_child_text(t)
	defer delete(child_text, context.allocator)
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {-120, 0})
	blueprint := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_BLUEPRINT_TYPE, {140, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {380, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, blueprint, LEVEL_PCG_SUBGRAPH_KEY, NG.Graph_Value("sub.bgraph"))
	NG.Graph_Set_Ports(&graph, blueprint, []NG.Graph_Port_Desc{
		level_pcg_subgraph_port_desc("Points", LEVEL_PCG_TYPE_POINTS, .Input),
		level_pcg_subgraph_port_desc("Points", LEVEL_PCG_TYPE_POINTS, .Output),
	})
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", blueprint, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, blueprint, "Points", output, "Points").index != 0)
	terrain := pcg_test_terrain_snapshot(true)
	defer level_pcg_terrain_snapshot_free(&terrain, context.allocator)
	entries := []LEVEL_PCG_SUBGRAPH_TEXT {
		pcg_sub_test_entry(
			"C:/proj/assets/graphs/pcg/sub.bgraph",
			"assets/graphs/pcg/sub.bgraph",
			"sub.bgraph",
			child_text,
		),
	}
	input := LEVEL_PCG_EVAL_INPUT {
		generator_id = CoreEditor.Level_Object_ID(31),
		seed         = 77,
		bounds       = mth.AABB{min = {0, 0, 0}, max = {2, 0, 2}},
		have_bounds  = true,
		terrain      = &terrain,
		graph_path   = "C:/proj/assets/graphs/pcg/main.bgraph",
		graph_source = "assets/graphs/pcg/main.bgraph",
		subgraphs    = entries,
	}
	result := level_pcg_evaluate_graph(&graph, input, context.allocator)
	defer level_pcg_eval_result_free(&result, context.allocator)
	testing.expect(t, result.ok, "Blueprint node evaluates its referenced graph")
	testing.expect_value(t, len(result.points), 6)
	for point in result.points do testing.expect(t, point.position.y >= 1 - 1e-4)
}

@(test)
test_pcg_data_layer_filter_aliases_splat_layers :: proc(t: ^testing.T) {
	snapshot := pcg_splat_test_snapshot()
	defer level_pcg_terrain_snapshot_free(&snapshot, context.allocator)
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	filter := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_DATA_LAYER_FILTER_TYPE, {200, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {420, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, filter, LEVEL_PCG_SPLAT_MODE_KEY, NG.Graph_Value(LEVEL_PCG_SPLAT_MODE_SELECTED))
	NG.Graph_Set_Config_Value(&graph, filter, LEVEL_PCG_SPLAT_LAYERS_KEY, NG.Graph_Value("Grass"))
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", filter, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, filter, "Out", output, "Points").index != 0)
	result := pcg_lib_test_eval(&graph, mth.AABB{min = {0, 0, 0}, max = {2, 0, 2}}, &snapshot)
	defer level_pcg_eval_result_free(&result, context.allocator)
	testing.expect(t, result.ok, "Data Layer Filter evaluates through the splat mask")
	testing.expect_value(t, len(result.points), 6)
	for point in result.points do testing.expect(t, point.position.x < 2)
}

@(test)
test_pcg_entity_spawner_commit_and_undo_archetype :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)
	defer level_pcg_state_free_all()

	path := pcg_spawner_test_write_entity_graph(t, "commit_undo", 2, "human-character")
	defer {
		delete(path, context.allocator)
		_ = os.remove(path)
	}

	index := level_pcg_generator_add_default(&LEVEL_DOC_VALUE.generators, context.allocator)
	testing.expect(t, index >= 0)
	if index < 0 do return
	generator := &LEVEL_DOC_VALUE.generators[index]
	generator_id := generator.id
	level_string_own(&generator.graph_path, path, context.allocator)
	generator.bounds = mth.AABB{min = {0, 0, 0}, max = {4, 0, 4}}
	generator.have_bounds = true
	generator.output_policy = .Commit_Entities
	testing.expect(t, level_pcg_generator_add_asset(generator, 7, "models/tree.bmodel", 1, context.allocator) == 0)

	state: PCG_TEST_COMMIT
	defer pcg_test_commit_free(&state)
	hooks := LEVEL_PCG_COMMIT_HOOKS {
		user          = rawptr(&state),
		spawn         = pcg_test_commit_spawn,
		spawn_at      = pcg_test_commit_spawn_at,
		get           = pcg_test_commit_get,
		remove        = pcg_test_commit_remove,
		set_transform = pcg_test_commit_set_transform,
		set_archetype = pcg_test_commit_set_archetype,
	}
	missing_hook := hooks
	missing_hook.set_archetype = nil
	testing.expect(
		t,
		!level_pcg_commit_generator(generator_id, &missing_hook),
		"commit requires a set_archetype hook for archetype points",
	)
	testing.expect(
		t,
		strings.contains(generator.status_message, "Entity Spawner archetypes"),
		"missing archetype hook is reported",
	)

	testing.expect(t, level_pcg_commit_generator(generator_id, &hooks), "first commit")
	testing.expect_value(t, len(generator.committed), 9)
	for entity in state.entities {
		testing.expect_value(t, entity.archetype, "human-character")
	}
	testing.expect_value(t, len(TEST_UNDO_STACK), 1)
	if len(TEST_UNDO_STACK) < 1 do return
	first := TEST_UNDO_STACK[0]
	testing.expect(t, first.revert(first.user), "revert commit removes entities")
	testing.expect_value(t, len(generator.committed), 0)
	for entity in state.entities do testing.expect(t, !entity.alive, "created entity removed on undo")
	testing.expect(t, first.apply(first.user), "redo commit respawns entities")
	testing.expect_value(t, len(generator.committed), 9)
	alive := 0
	for entity in state.entities {
		if !entity.alive do continue
		alive += 1
		testing.expect_value(t, entity.archetype, "human-character")
	}
	testing.expect_value(t, alive, 9)
}
