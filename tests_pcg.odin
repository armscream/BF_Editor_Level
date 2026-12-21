// PCG kernel tests: the node graph catalog, deterministic evaluation, spline
// sampling, diagnostics, generator persistence, undo and the synchronous
// evaluation path that also backs the per-generator editor jobs.
package BF_Editor_Level

import "core:math"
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
pcg_test_model :: proc() -> NG.Node_Graph {
	graph: NG.Node_Graph
	NG.Graph_Defaults(&graph)
	level_pcg_register_catalog(&graph)
	_ = NG.Graph_Set_Kind(&graph, LEVEL_PCG_GRAPH_KIND)
	graph.policy.allow_cycles = false
	graph.policy.type_compatible = level_pcg_type_compatible
	return graph
}

@(private)
pcg_test_wire :: proc(
	t: ^testing.T,
	graph: ^NG.Node_Graph,
	from: NG.Graph_Node_ID,
	from_name: string,
	to: NG.Graph_Node_ID,
	to_name: string,
) -> NG.Graph_Wire_ID {
	from_port := level_graph_port_id(graph, from, from_name, .Output)
	to_port := level_graph_port_id(graph, to, to_name, .Input)
	if from_port.index == 0 || to_port.index == 0 {
		testing.fail_now(t, "the node type is missing a port")
	}
	return NG.Graph_Connect(graph, from, from_port, to, to_port, {})
}

@(private)
pcg_test_terrain_snapshot :: proc(ramp: bool) -> LEVEL_PCG_TERRAIN_SNAPSHOT {
	snapshot := LEVEL_PCG_TERRAIN_SNAPSHOT {
		valid       = true,
		has_heights = true,
		cells       = 4,
		cell_size   = 1,
		origin      = {0, 0, 0},
	}
	snapshot.heights = make([]f32, 25, context.allocator)
	for z in 0 ..= 4 {
		for x in 0 ..= 4 {
			snapshot.heights[z * 5 + x] = ramp ? f32(x) : f32(3)
		}
	}
	return snapshot
}

@(test)
test_pcg_catalog_registers_nodes_and_types :: proc(t: ^testing.T) {
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)

	for name in ([]string{
		"Terrain Grid", "Spline Points", "Height Filter", "Slope Filter", "Splat Filter",
		"Random Transform", "Scatter", "Spacing Filter", "Probability Filter",
		"Asset Selection", LEVEL_PCG_OUTPUT_TYPE,
	}) {
		testing.expectf(t, NG.Graph_Find_Type(&graph, name) >= 0, "%s must be registered", name)
	}
	grid_index := NG.Graph_Find_Type(&graph, "Terrain Grid")
	if grid_index >= 0 {
		has_spacing := false
		for entry in graph.types[grid_index].config {
			if entry.key == "Spacing" && entry.value != nil {
				if value, ok := entry.value.(f32); ok && value > 0 do has_spacing = true
			}
		}
		testing.expect(t, has_spacing, "Terrain Grid exposes editable constants")
	}
	testing.expect(t, level_pcg_type_compatible(nil, LEVEL_PCG_TYPE_POINTS, LEVEL_PCG_TYPE_POINTS))
	testing.expect(t, !level_pcg_type_compatible(nil, LEVEL_PCG_TYPE_POINTS, "float"))

	NG.Graph_Register_Type(&graph, NG.Graph_Node_Type_Desc {
		name = "Test Float", category = "Test", description = "float source",
		outputs = []NG.Graph_Port_Desc{{
			name = "Value", direction = .Output, port_kind = .Data, type = "float",
			capacity = -1, visible = true,
		}},
	})
	source := NG.Graph_Add_Typed_Node(&graph, "Test Float", {0, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {200, 0})
	from_port := level_graph_port_id(&graph, source, "Value", .Output)
	to_port := level_graph_port_id(&graph, output, "Points", .Input)
	wire := NG.Graph_Connect(&graph, source, from_port, output, to_port, {})
	testing.expect_value(t, wire.index, u32(0))
}

@(test)
test_pcg_terrain_grid_is_deterministic :: proc(t: ^testing.T) {
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	snapshot := pcg_test_terrain_snapshot(false)
	defer level_pcg_terrain_snapshot_free(&snapshot, context.allocator)

	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {220, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(1)))
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", output, "Points").index != 0)

	input := LEVEL_PCG_EVAL_INPUT {
		generator_id = CoreEditor.Level_Object_ID(77),
		seed         = 1234,
		bounds       = mth.AABB{min = {0, 0, 0}, max = {2, 0, 2}},
		have_bounds  = true,
		terrain      = &snapshot,
	}
	first := level_pcg_evaluate_graph(&graph, input, context.allocator)
	defer level_pcg_eval_result_free(&first, context.allocator)
	second := level_pcg_evaluate_graph(&graph, input, context.allocator)
	defer level_pcg_eval_result_free(&second, context.allocator)

	testing.expect(t, first.ok, "grid evaluates")
	testing.expect_value(t, len(first.points), 9)
	testing.expect_value(t, len(second.points), len(first.points))
	for point, i in first.points {
		testing.expect_value(t, point.id, second.points[i].id)
		testing.expect_value(t, point.position, second.points[i].position)
		testing.expect_value(t, point.seed, second.points[i].seed)
		testing.expect(t, abs(point.position.y - 3) < 1e-4, "terrain height sampled")
		testing.expect(t, abs(point.normal.y - 1) < 1e-3, "flat terrain normal is up")
		testing.expect(t, point.id != CoreEditor.LEVEL_OBJECT_ID_INVALID)
		testing.expect(t, point.source == input.generator_id)
	}
	testing.expect(t, first.have_bounds)
	testing.expect(t, abs(first.bounds.min.x) < 1e-4 && abs(first.bounds.max.x - 2) < 1e-4)
}

@(test)
test_pcg_filter_and_random_transform_are_deterministic :: proc(t: ^testing.T) {
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	snapshot := pcg_test_terrain_snapshot(true)
	defer level_pcg_terrain_snapshot_free(&snapshot, context.allocator)

	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	filter := NG.Graph_Add_Typed_Node(&graph, "Height Filter", {200, 0})
	transform := NG.Graph_Add_Typed_Node(&graph, "Random Transform", {400, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {620, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, filter, "Min", NG.Graph_Value(f32(2)))
	NG.Graph_Set_Config_Value(&graph, filter, "Max", NG.Graph_Value(f32(10)))
	NG.Graph_Set_Config_Value(&graph, transform, "Jitter X", NG.Graph_Value(f32(0.25)))
	NG.Graph_Set_Config_Value(&graph, transform, "Yaw Range", NG.Graph_Value(f32(90)))
	NG.Graph_Set_Config_Value(&graph, transform, "Scale Min", NG.Graph_Value(f32(0.5)))
	NG.Graph_Set_Config_Value(&graph, transform, "Scale Max", NG.Graph_Value(f32(1.5)))
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", filter, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, filter, "Points", transform, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, transform, "Points", output, "Points").index != 0)

	input := LEVEL_PCG_EVAL_INPUT {
		generator_id = CoreEditor.Level_Object_ID(5),
		seed         = 99,
		bounds       = mth.AABB{min = {0, 0, 0}, max = {4, 0, 1}},
		have_bounds  = true,
		terrain      = &snapshot,
	}
	first := level_pcg_evaluate_graph(&graph, input, context.allocator)
	defer level_pcg_eval_result_free(&first, context.allocator)
	second := level_pcg_evaluate_graph(&graph, input, context.allocator)
	defer level_pcg_eval_result_free(&second, context.allocator)

	testing.expect(t, first.ok, "filtered graph evaluates")
	// 5 x 2 grid, height filter drops x=0 and x=1 rows/columns -> 3 x 2 points.
	testing.expect_value(t, len(first.points), 6)
	testing.expect_value(t, len(second.points), 6)
	for point, i in first.points {
		testing.expect(t, point.position.y >= 2 && point.position.y <= 4, "height filter applied")
		testing.expect_value(t, point.id, second.points[i].id)
		testing.expect_value(t, point.position, second.points[i].position)
		testing.expect_value(t, point.rotation, second.points[i].rotation)
		testing.expect_value(t, point.scale, second.points[i].scale)
		testing.expect(t, point.scale.x >= 0.5 - 1e-3 && point.scale.x <= 1.5 + 1e-3)
	}
}

@(test)
test_pcg_splat_filter_uses_snapshot_layers :: proc(t: ^testing.T) {
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	snapshot := pcg_test_terrain_snapshot(false)
	snapshot.splat_width = 1
	snapshot.splat_height = 1
	snapshot.splat_texels = make([]u8, 1, context.allocator)
	snapshot.splat_texels[0] = 2
	defer level_pcg_terrain_snapshot_free(&snapshot, context.allocator)

	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	filter := NG.Graph_Add_Typed_Node(&graph, "Splat Filter", {200, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {400, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(2)))
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", filter, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, filter, "Points", output, "Points").index != 0)
	input := LEVEL_PCG_EVAL_INPUT {
		generator_id = 9,
		bounds = mth.AABB{min = {0, 0, 0}, max = {2, 0, 2}},
		have_bounds = true,
		terrain = &snapshot,
	}
	NG.Graph_Set_Config_Value(&graph, filter, "Layer", NG.Graph_Value(i32(2)))
	matched := level_pcg_evaluate_graph(&graph, input, context.allocator)
	defer level_pcg_eval_result_free(&matched, context.allocator)
	testing.expect(t, matched.ok && len(matched.points) > 0, "layer 2 keeps points")

	NG.Graph_Set_Config_Value(&graph, filter, "Layer", NG.Graph_Value(i32(1)))
	missed := level_pcg_evaluate_graph(&graph, input, context.allocator)
	defer level_pcg_eval_result_free(&missed, context.allocator)
	testing.expect(t, missed.ok && len(missed.points) == 0, "layer 1 drops points")
}

@(test)
test_pcg_splat_filter_uses_slayer_layer_name :: proc(t: ^testing.T) {
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	snapshot := pcg_test_terrain_snapshot(false)
	snapshot.splat_width = 1
	snapshot.splat_height = 1
	snapshot.splat_texels = make([]u8, 1, context.allocator)
	snapshot.splat_texels[0] = 2
	defer level_pcg_terrain_snapshot_free(&snapshot, context.allocator)

	splat: LEVEL_SPLAT
	defer level_splat_clear(&splat, context.allocator)
	testing.expect(t, level_splat_reserve(&splat, 4, 4, context.allocator))
	testing.expect(t, level_splat_fill(&splat, 2))
	testing.expect(t, level_splat_set_layer_name(&splat, 1, "Grass"))
	testing.expect(t, level_splat_set_layer_name(&splat, 2, "Rock"))
	dir, dir_err := os.temp_directory(context.allocator)
	if dir_err != nil do testing.fail_now(t, "no temp directory")
	defer delete(dir, context.allocator)
	path, join_err := filepath.join(
		{dir, "bf_editor_level_filter.slayer"}, context.allocator,
	)
	if join_err != nil do testing.fail_now(t, "could not build a temp path")
	defer {
		_ = os.remove(path)
		delete(path, context.allocator)
	}
	testing.expect(t, level_slayer_save(path, &splat, context.allocator), "slayer saves")

	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	filter := NG.Graph_Add_Typed_Node(&graph, "Splat Filter", {200, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {400, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(2)))
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", filter, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, filter, "Points", output, "Points").index != 0)
	NG.Graph_Set_Config_Value(
		&graph, filter, LEVEL_PCG_SPLAT_LAYER_KEY, NG.Graph_Value(path),
	)
	NG.Graph_Set_Config_Value(&graph, filter, "Layer", NG.Graph_Value("Rock"))
	input := LEVEL_PCG_EVAL_INPUT {
		generator_id = 9,
		bounds = mth.AABB{min = {0, 0, 0}, max = {2, 0, 2}},
		have_bounds = true,
		terrain = &snapshot,
	}
	matched := level_pcg_evaluate_graph(&graph, input, context.allocator)
	defer level_pcg_eval_result_free(&matched, context.allocator)
	testing.expect(t, matched.ok && len(matched.points) > 0, "named layer keeps points")

	NG.Graph_Set_Config_Value(&graph, filter, "Layer", NG.Graph_Value("Grass"))
	missed := level_pcg_evaluate_graph(&graph, input, context.allocator)
	defer level_pcg_eval_result_free(&missed, context.allocator)
	testing.expect(t, missed.ok && len(missed.points) == 0, "other named layer drops points")
}

@(test)
test_pcg_spline_points_call_spline_sampling :: proc(t: ^testing.T) {
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	spline := LEVEL_SPLINE {
		id = 12,
		space = .World,
		rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
		points = make([dynamic]LEVEL_SPLINE_POINT, 0, 2, context.allocator),
	}
	defer level_spline_free(&spline, context.allocator)
	first := spline_test_point({0, 0, 0}, {}, {})
	second := spline_test_point({0, 0, 4}, {}, {})
	first.width = 1.5
	second.width = 1.5
	append(&spline.points, first, second)

	node := NG.Graph_Add_Typed_Node(&graph, "Spline Points", {0, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {220, 0})
	NG.Graph_Set_Config_Value(&graph, node, "Spacing", NG.Graph_Value(f32(2)))
	testing.expect(t, pcg_test_wire(t, &graph, node, "Points", output, "Points").index != 0)
	input := LEVEL_PCG_EVAL_INPUT {
		generator_id = 3,
		seed = 7,
		spline = &spline,
	}
	first_result := level_pcg_evaluate_graph(&graph, input, context.allocator)
	defer level_pcg_eval_result_free(&first_result, context.allocator)
	second_result := level_pcg_evaluate_graph(&graph, input, context.allocator)
	defer level_pcg_eval_result_free(&second_result, context.allocator)
	testing.expect(t, first_result.ok, "spline graph evaluates")
	testing.expect_value(t, len(first_result.points), 3)
	for point, i in first_result.points {
		testing.expect(t, abs(point.position.z - f32(i) * 2) < 1e-3, "point follows the curve")
		testing.expect(t, abs(point.scale.x - 1.5) < 1e-3, "spline width carried to scale")
		testing.expect_value(t, point.source, spline.id)
		testing.expect_value(t, point.id, second_result.points[i].id)
		testing.expect(t, point.id != CoreEditor.LEVEL_OBJECT_ID_INVALID)
	}
	_ = math.PI
}

@(test)
test_pcg_diagnostics_report_missing_inputs :: proc(t: ^testing.T) {
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	filter := NG.Graph_Add_Typed_Node(&graph, "Height Filter", {0, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {220, 0})
	testing.expect(t, pcg_test_wire(t, &graph, filter, "Points", output, "Points").index != 0)
	result := level_pcg_evaluate_graph(&graph, LEVEL_PCG_EVAL_INPUT{}, context.allocator)
	defer level_pcg_eval_result_free(&result, context.allocator)
	testing.expect(t, !result.ok, "an unconnected filter fails")
	testing.expect(t, len(result.diagnostics) > 0, "the failure is explained")
	if len(result.diagnostics) > 0 {
		testing.expect(t, len(result.diagnostics[0].message) > 0)
	}

	empty := pcg_test_model()
	defer NG.Graph_Free_Storage(&empty)
	no_output := level_pcg_evaluate_graph(&empty, LEVEL_PCG_EVAL_INPUT{}, context.allocator)
	defer level_pcg_eval_result_free(&no_output, context.allocator)
	testing.expect(t, !no_output.ok, "a graph without an output fails")
	testing.expect(t, len(no_output.diagnostics) > 0)
}

@(test)
test_pcg_generator_records_round_trip :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_allocator := EXT.allocator
	EXT.allocator = context.allocator
	LEVEL_DOC_VALUE = {}
	LEVEL_DOC_VALUE.open = true
	defer {
		level_doc_reset_layers()
		LEVEL_DOC_VALUE = {}
		EXT.allocator = old_allocator
		LEVEL_AUTHORING_REVISION = 0
		LEVEL_NEXT_OBJECT_ID = 0
	}

	index := level_pcg_generator_add_default(&LEVEL_DOC_VALUE.generators, context.allocator)
	testing.expect(t, index >= 0)
	if index < 0 do return
	generator := &LEVEL_DOC_VALUE.generators[index]
	generator_id := generator.id
	level_string_own(&generator.name, "Forest Floor", context.allocator)
	level_string_own(&generator.graph_path, "assets/graphs/pcg/forest.bgraph", context.allocator)
	generator.graph_version = 3
	generator.seed = 424242
	generator.bounds = mth.AABB{min = {-10, -2, -20}, max = {10, 4, 20}}
	generator.have_bounds = true
	generator.output_policy = .Commit_Entities
	generator.last_source_hash = 0x1234_5678
	generator.last_status = .Error
	level_string_own(&generator.status_message, "missing input", context.allocator)
	level_pcg_generator_set_spline_input(generator, CoreEditor.Level_Object_ID(99), context.allocator)
	_ = level_pcg_generator_set_override(
		generator, CoreEditor.Level_Object_ID(0xABCD), {1, 2, 3},
		quaternion(w = 1, x = 0, y = 0, z = 0), {2, 2, 2}, context.allocator,
	)

	dir, dir_err := os.temp_directory(context.allocator)
	if dir_err != nil do testing.fail_now(t, "no temp directory")
	defer delete(dir, context.allocator)
	path, join_err := filepath.join({dir, "bf_editor_level_pcg_test.blevel"}, context.allocator)
	if join_err != nil do testing.fail_now(t, "could not build a temp path")
	defer {
		delete(path, context.allocator)
		_ = os.remove(path)
	}

	testing.expect(t, level_file_save(path), "save PCG record")
	level_doc_reset_layers()
	LEVEL_DOC_VALUE.open = true
	testing.expect(t, level_file_load(path), "load PCG record")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.generators), 1)
	if len(LEVEL_DOC_VALUE.generators) == 1 {
		loaded := &LEVEL_DOC_VALUE.generators[0]
		testing.expect_value(t, loaded.id, generator_id)
		testing.expect_value(t, loaded.name, "Forest Floor")
		testing.expect_value(t, loaded.graph_path, "assets/graphs/pcg/forest.bgraph")
		testing.expect_value(t, loaded.graph_version, u32(3))
		testing.expect_value(t, loaded.seed, u64(424242))
		testing.expect_value(t, loaded.have_bounds, true)
		testing.expect(t, abs(loaded.bounds.min.x + 10) < 1e-4 && abs(loaded.bounds.max.z - 20) < 1e-4)
		testing.expect_value(t, loaded.output_policy, LEVEL_PCG_OUTPUT_POLICY.Commit_Entities)
		testing.expect_value(t, loaded.last_source_hash, u64(0x1234_5678))
		testing.expect_value(t, loaded.last_status, LEVEL_PCG_STATUS.Error)
		testing.expect_value(t, loaded.status_message, "missing input")
		testing.expect_value(t, len(loaded.input_refs), 1)
		if len(loaded.input_refs) == 1 {
			testing.expect_value(t, loaded.input_refs[0].kind, LEVEL_PCG_INPUT_KIND.Spline)
			testing.expect_value(t, loaded.input_refs[0].object_id, CoreEditor.Level_Object_ID(99))
		}
		testing.expect_value(t, len(loaded.overrides), 1)
		if len(loaded.overrides) == 1 {
			testing.expect_value(t, loaded.overrides[0].stable_id, CoreEditor.Level_Object_ID(0xABCD))
			testing.expect_value(t, loaded.overrides[0].position, [3]f32{1, 2, 3})
			testing.expect_value(t, loaded.overrides[0].scale, [3]f32{2, 2, 2})
		}
	}
}

@(test)
test_pcg_generator_undo_add_delete :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)

	testing.expect(t, level_pcg_add_default_generator_entry() >= 0, "add generator")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.generators), 1)
	testing.expect_value(t, len(TEST_UNDO_STACK), 1)
	generator_id := LEVEL_DOC_VALUE.generators[0].id
	add := TEST_UNDO_STACK[0]
	testing.expect(t, add.revert(add.user), "revert add")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.generators), 0)
	testing.expect(t, add.apply(add.user), "redo add")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.generators), 1)
	if len(LEVEL_DOC_VALUE.generators) == 1 {
		testing.expect_value(t, LEVEL_DOC_VALUE.generators[0].id, generator_id)
	}

	testing.expect(t, level_pcg_selection_set(generator_id))
	testing.expect(t, level_pcg_delete_selected_generator(), "delete generator")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.generators), 0)
	testing.expect_value(t, len(TEST_UNDO_STACK), 2)
	removed := TEST_UNDO_STACK[1]
	testing.expect(t, removed.revert(removed.user), "revert delete")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.generators), 1)
	if len(LEVEL_DOC_VALUE.generators) == 1 {
		testing.expect_value(t, LEVEL_DOC_VALUE.generators[0].id, generator_id)
	}
	testing.expect(t, removed.apply(removed.user), "redo delete")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.generators), 0)
}

@(test)
test_pcg_generator_evaluate_sync_installs_preview :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)
	defer level_pcg_state_free_all()

	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {220, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(1)))
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", output, "Points").index != 0)
	text := NG.Graph_Save(&graph, true)
	defer delete(text)

	dir, dir_err := os.temp_directory(context.allocator)
	if dir_err != nil do testing.fail_now(t, "no temp directory")
	defer delete(dir, context.allocator)
	path, join_err := filepath.join({dir, "bf_editor_level_pcg_eval.bgraph"}, context.allocator)
	if join_err != nil do testing.fail_now(t, "could not build a temp path")
	defer {
		delete(path, context.allocator)
		_ = os.remove(path)
	}
	testing.expect(t, os.write_entire_file(path, transmute([]byte)text) == nil, "write graph")

	index := level_pcg_generator_add_default(&LEVEL_DOC_VALUE.generators, context.allocator)
	testing.expect(t, index >= 0)
	if index < 0 do return
	generator := &LEVEL_DOC_VALUE.generators[index]
	generator_id := generator.id
	level_string_own(&generator.graph_path, path, context.allocator)
	generator.bounds = mth.AABB{min = {0, 0, 0}, max = {2, 0, 2}}
	generator.have_bounds = true

	testing.expect(t, level_pcg_evaluate_generator(generator_id, false), "evaluate generator")
	testing.expect_value(t, LEVEL_DOC_VALUE.generators[0].last_status, LEVEL_PCG_STATUS.Ok)
	preview_index := level_pcg_preview_find(generator_id)
	testing.expect(t, preview_index >= 0, "preview state installed")
	if preview_index >= 0 {
		preview := &LEVEL_PCG_STATE_VALUE.previews[preview_index]
		testing.expect_value(t, len(preview.points), 9)
		testing.expect_value(t, preview.status, LEVEL_PCG_STATUS.Ok)
		testing.expect(t, preview.source_hash != 0, "source hash recorded")
	}
	level_pcg_clear_overlay(nil)
}

@(test)
test_pcg_scatter_and_spacing_are_deterministic :: proc(t: ^testing.T) {
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	snapshot := pcg_test_terrain_snapshot(false)
	defer level_pcg_terrain_snapshot_free(&snapshot, context.allocator)

	scatter := NG.Graph_Add_Typed_Node(&graph, "Scatter", {0, 0})
	spacing := NG.Graph_Add_Typed_Node(&graph, "Spacing Filter", {220, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {440, 0})
	NG.Graph_Set_Config_Value(&graph, scatter, "Count", NG.Graph_Value(i32(16)))
	NG.Graph_Set_Config_Value(&graph, scatter, "Min Spacing", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, spacing, "Min Distance", NG.Graph_Value(f32(1)))
	testing.expect(t, pcg_test_wire(t, &graph, scatter, "Points", spacing, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, spacing, "Points", output, "Points").index != 0)
	input := LEVEL_PCG_EVAL_INPUT {
		generator_id = 31,
		seed         = 7,
		bounds       = mth.AABB{min = {0, 0, 0}, max = {4, 0, 4}},
		have_bounds  = true,
		terrain      = &snapshot,
	}
	first := level_pcg_evaluate_graph(&graph, input, context.allocator)
	defer level_pcg_eval_result_free(&first, context.allocator)
	second := level_pcg_evaluate_graph(&graph, input, context.allocator)
	defer level_pcg_eval_result_free(&second, context.allocator)
	testing.expect(t, first.ok, "scatter graph evaluates")
	testing.expect(t, len(first.points) > 0 && len(first.points) <= 16)
	testing.expect_value(t, len(first.points), len(second.points))
	for point, i in first.points {
		testing.expect(t, abs(point.position.y - 3) < 1e-3, "scatter samples terrain height")
		testing.expect_value(t, point.id, second.points[i].id)
		testing.expect_value(t, point.position, second.points[i].position)
	}
	for i in 0 ..< len(first.points) {
		for j in i + 1 ..< len(first.points) {
			delta := first.points[i].position - first.points[j].position
			testing.expect(t, delta.x * delta.x + delta.y * delta.y + delta.z * delta.z >= 1 - 1e-4)
		}
	}
}

@(test)
test_pcg_probability_filter_is_deterministic :: proc(t: ^testing.T) {
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	filter := NG.Graph_Add_Typed_Node(&graph, "Probability Filter", {220, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {440, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, filter, "Keep Probability", NG.Graph_Value(f32(0.5)))
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", filter, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, filter, "Points", output, "Points").index != 0)
	input := LEVEL_PCG_EVAL_INPUT {
		generator_id = 11,
		seed = 5,
		bounds = mth.AABB{min = {0, 0, 0}, max = {3, 0, 3}},
		have_bounds = true,
	}
	first := level_pcg_evaluate_graph(&graph, input, context.allocator)
	defer level_pcg_eval_result_free(&first, context.allocator)
	second := level_pcg_evaluate_graph(&graph, input, context.allocator)
	defer level_pcg_eval_result_free(&second, context.allocator)
	testing.expect(t, first.ok)
	testing.expect(t, len(first.points) > 0 && len(first.points) < 16)
	testing.expect_value(t, len(first.points), len(second.points))
	for point, i in first.points do testing.expect_value(t, point.id, second.points[i].id)

	NG.Graph_Set_Config_Value(&graph, filter, "Keep Probability", NG.Graph_Value(f32(0)))
	none := level_pcg_evaluate_graph(&graph, input, context.allocator)
	defer level_pcg_eval_result_free(&none, context.allocator)
	testing.expect(t, none.ok && len(none.points) == 0, "zero probability drops every point")
}

@(test)
test_pcg_asset_selection_uses_generator_assets :: proc(t: ^testing.T) {
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	chooser := NG.Graph_Add_Typed_Node(&graph, "Asset Selection", {220, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {440, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(1)))
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", chooser, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, chooser, "Points", output, "Points").index != 0)
	assets := [?]LEVEL_PCG_ASSET {
		{asset_id = Core.Asset_ID(1), source = "models/a.bmodel", weight = 1},
		{asset_id = Core.Asset_ID(2), source = "models/b.bmodel", weight = 1},
	}
	input := LEVEL_PCG_EVAL_INPUT {
		generator_id = 21,
		seed = 3,
		bounds = mth.AABB{min = {0, 0, 0}, max = {3, 0, 3}},
		have_bounds = true,
		assets = assets[:],
	}
	first := level_pcg_evaluate_graph(&graph, input, context.allocator)
	defer level_pcg_eval_result_free(&first, context.allocator)
	second := level_pcg_evaluate_graph(&graph, input, context.allocator)
	defer level_pcg_eval_result_free(&second, context.allocator)
	testing.expect(t, first.ok, "asset selection evaluates")
	seen_zero := false
	seen_one := false
	for point, i in first.points {
		testing.expect(t, point.asset_slot < 2)
		if point.asset_slot == 0 do seen_zero = true
		if point.asset_slot == 1 do seen_one = true
		testing.expect_value(t, point.asset_slot, second.points[i].asset_slot)
		testing.expect_value(t, point.id, second.points[i].id)
	}
	testing.expect(t, seen_zero && seen_one, "weighted selection uses both assets")
	no_assets := input
	no_assets.assets = nil
	missing := level_pcg_evaluate_graph(&graph, no_assets, context.allocator)
	defer level_pcg_eval_result_free(&missing, context.allocator)
	testing.expect(t, !missing.ok && len(missing.diagnostics) > 0)
}

@(test)
test_pcg_generator_assets_and_committed_round_trip :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_allocator := EXT.allocator
	EXT.allocator = context.allocator
	LEVEL_DOC_VALUE = {}
	LEVEL_DOC_VALUE.open = true
	defer {
		level_doc_reset_layers()
		LEVEL_DOC_VALUE = {}
		EXT.allocator = old_allocator
		LEVEL_AUTHORING_REVISION = 0
		LEVEL_NEXT_OBJECT_ID = 0
	}

	index := level_pcg_generator_add_default(&LEVEL_DOC_VALUE.generators, context.allocator)
	testing.expect(t, index >= 0)
	if index < 0 do return
	generator := &LEVEL_DOC_VALUE.generators[index]
	testing.expect(t, level_pcg_generator_add_asset(generator, 7, "models/tree.bmodel", 2, context.allocator) == 0)
	testing.expect(t, level_pcg_generator_add_asset(generator, 9, "models/rock.bmodel", 1, context.allocator) == 1)
	append(&generator.committed, LEVEL_PCG_COMMITTED_ENTITY{
		stable_id = CoreEditor.Level_Object_ID(0x1234_5678_9ABC_DEF0),
		entity_index = 42,
	})
	generator_id := generator.id

	dir, dir_err := os.temp_directory(context.allocator)
	if dir_err != nil do testing.fail_now(t, "no temp directory")
	defer delete(dir, context.allocator)
	path, join_err := filepath.join({dir, "bf_editor_level_pcg_extras.blevel"}, context.allocator)
	if join_err != nil do testing.fail_now(t, "could not build a temp path")
	defer {
		delete(path, context.allocator)
		_ = os.remove(path)
	}
	testing.expect(t, level_file_save(path), "save generator extras")
	level_doc_reset_layers()
	LEVEL_DOC_VALUE.open = true
	testing.expect(t, level_file_load(path), "load generator extras")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.generators), 1)
	if len(LEVEL_DOC_VALUE.generators) == 1 {
		loaded := &LEVEL_DOC_VALUE.generators[0]
		testing.expect_value(t, loaded.id, generator_id)
		testing.expect_value(t, len(loaded.assets), 2)
		if len(loaded.assets) == 2 {
			testing.expect_value(t, loaded.assets[0].asset_id, Core.Asset_ID(7))
			testing.expect_value(t, loaded.assets[0].source, "models/tree.bmodel")
			testing.expect_value(t, loaded.assets[0].weight, f32(2))
			testing.expect_value(t, loaded.assets[1].source, "models/rock.bmodel")
		}
		testing.expect_value(t, len(loaded.committed), 1)
		if len(loaded.committed) == 1 {
			testing.expect_value(t, loaded.committed[0].stable_id, CoreEditor.Level_Object_ID(0x1234_5678_9ABC_DEF0))
			testing.expect_value(t, loaded.committed[0].entity_index, u32(42))
		}
	}
}

PCG_TEST_ENTITY :: struct {
	name:         string,
	source:       string,
	asset_source: string,
	archetype:    string,
	transform:    Core.Map_DB_Transform,
	alive:        bool,
}

PCG_TEST_COMMIT :: struct {
	entities: [dynamic]PCG_TEST_ENTITY,
}

@(private)
pcg_test_commit_fill :: proc(entity: ^PCG_TEST_ENTITY, desc: Core.Map_DB_Entity_Desc) {
	if len(entity.name) > 0 do delete(entity.name, EXT.allocator)
	if len(entity.source) > 0 do delete(entity.source, EXT.allocator)
	if len(entity.asset_source) > 0 do delete(entity.asset_source, EXT.allocator)
	if len(entity.archetype) > 0 do delete(entity.archetype, EXT.allocator)
	entity^ = PCG_TEST_ENTITY {
		name         = strings.clone(desc.name, EXT.allocator),
		source       = strings.clone(desc.render_model.source, EXT.allocator),
		asset_source = strings.clone(desc.asset_source, EXT.allocator),
		transform    = desc.transform,
		alive        = true,
	}
}

@(private)
pcg_test_commit_spawn :: proc(
	user: rawptr,
	desc: Core.Map_DB_Entity_Desc,
) -> (Core.Map_DB_Service_Result, u32) {
	state := cast(^PCG_TEST_COMMIT)user
	index := len(state.entities)
	append(&state.entities, PCG_TEST_ENTITY{})
	pcg_test_commit_fill(&state.entities[index], desc)
	return {}, u32(index)
}

@(private)
pcg_test_commit_spawn_at :: proc(
	user: rawptr,
	entity_index: u32,
	desc: Core.Map_DB_Entity_Desc,
) -> Core.Map_DB_Service_Result {
	state := cast(^PCG_TEST_COMMIT)user
	if int(entity_index) >= len(state.entities) || state.entities[entity_index].alive {
		return Core.Map_DB_Service_Result{error = .Invalid_Argument}
	}
	pcg_test_commit_fill(&state.entities[entity_index], desc)
	return {}
}

@(private)
pcg_test_commit_set_transform :: proc(
	user: rawptr,
	entity_index: u32,
	transform: Core.Map_DB_Transform,
) -> Core.Map_DB_Service_Result {
	state := cast(^PCG_TEST_COMMIT)user
	if int(entity_index) >= len(state.entities) || !state.entities[entity_index].alive {
		return Core.Map_DB_Service_Result{error = .Not_Found}
	}
	state.entities[entity_index].transform = transform
	return {}
}

@(private)
pcg_test_commit_set_archetype :: proc(
	user: rawptr,
	entity_index: u32,
	archetype: string,
) -> Core.Map_DB_Service_Result {
	state := cast(^PCG_TEST_COMMIT)user
	if int(entity_index) >= len(state.entities) || !state.entities[entity_index].alive {
		return Core.Map_DB_Service_Result{error = .Not_Found}
	}
	entity := &state.entities[entity_index]
	if len(entity.archetype) > 0 do delete(entity.archetype, EXT.allocator)
	entity.archetype = len(archetype) > 0 ? strings.clone(archetype, EXT.allocator) : ""
	return {}
}

@(private)
pcg_test_commit_get :: proc(
	user: rawptr,
	entity_index: u32,
	out: ^Core.Map_DB_Entity_Info,
) -> Core.Map_DB_Service_Result {
	state := cast(^PCG_TEST_COMMIT)user
	if int(entity_index) >= len(state.entities) || !state.entities[entity_index].alive {
		return Core.Map_DB_Service_Result{error = .Not_Found}
	}
	entity := &state.entities[entity_index]
	out^ = Core.Map_DB_Entity_Info {
		entity_index        = entity_index,
		name                = raw_data(entity.name),
		name_length         = u32(len(entity.name)),
		asset_source        = raw_data(entity.asset_source),
		asset_source_length = u32(len(entity.asset_source)),
		archetype           = raw_data(entity.archetype),
		archetype_length    = u32(len(entity.archetype)),
		has_render_model    = true,
		has_transform       = true,
		transform           = entity.transform,
	}
	return {}
}

@(private)
pcg_test_commit_remove :: proc(
	user: rawptr,
	entity_index: u32,
) -> Core.Map_DB_Service_Result {
	state := cast(^PCG_TEST_COMMIT)user
	if int(entity_index) >= len(state.entities) || !state.entities[entity_index].alive {
		return Core.Map_DB_Service_Result{error = .Not_Found}
	}
	state.entities[entity_index].alive = false
	return {}
}

@(private)
pcg_test_commit_free :: proc(state: ^PCG_TEST_COMMIT) {
	for &entity in state.entities {
		if len(entity.name) > 0 do delete(entity.name, EXT.allocator)
		if len(entity.source) > 0 do delete(entity.source, EXT.allocator)
		if len(entity.asset_source) > 0 do delete(entity.asset_source, EXT.allocator)
		if len(entity.archetype) > 0 do delete(entity.archetype, EXT.allocator)
	}
	delete(state.entities)
	state.entities = nil
}

@(private)
pcg_test_write_graph :: proc(t: ^testing.T, suffix: string, spacing: f32) -> string {
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {220, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(spacing))
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", output, "Points").index != 0)
	text := NG.Graph_Save(&graph, true)
	defer delete(text)
	dir, dir_err := os.temp_directory(context.allocator)
	if dir_err != nil do testing.fail_now(t, "no temp directory")
	defer delete(dir, context.allocator)
	joined, join_err := filepath.join({dir, fmt.tprintf("bf_editor_level_pcg_commit_%s.bgraph", suffix)}, context.allocator)
	if join_err != nil do testing.fail_now(t, "could not build a temp path")
	testing.expect(t, os.write_entire_file(joined, transmute([]byte)text) == nil, "write graph")
	return joined
}

@(test)
test_pcg_commit_reconciles_entities_by_stable_id :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)
	defer level_pcg_state_free_all()

	path := pcg_test_write_graph(t, "reconcile", 2)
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
		user   = rawptr(&state),
		spawn  = pcg_test_commit_spawn,
		get    = pcg_test_commit_get,
		remove = pcg_test_commit_remove,
		spawn_at = pcg_test_commit_spawn_at,
		set_transform = pcg_test_commit_set_transform,
	}
	testing.expect(t, level_pcg_commit_generator(generator_id, &hooks), "first commit succeeds")
	testing.expect_value(t, len(generator.committed), 9)
	testing.expect_value(t, len(state.entities), 9)
	if len(state.entities) > 0 {
		testing.expect_value(t, state.entities[0].asset_source, "models/tree.bmodel")
		testing.expect_value(t, state.entities[0].source, "models/tree.bmodel")
		testing.expect(t, strings.has_prefix(state.entities[0].name, "PCG #"))
	}

	// A manual transform edit on an existing committed entity survives regeneration.
	if len(generator.committed) > 0 && len(state.entities) > 0 {
		kept_index := generator.committed[0].entity_index
		state.entities[kept_index].transform.position = {123, 45, 67}
		testing.expect(t, level_pcg_commit_generator(generator_id, &hooks), "second commit succeeds")
		testing.expect_value(t, len(generator.committed), 9)
		testing.expect_value(t, len(state.entities), 9)
		testing.expect_value(t, state.entities[kept_index].transform.position, [3]f32{123, 45, 67})
		testing.expect_value(t, generator.committed[0].entity_index, kept_index)
	}

	// Shrinking the bounds removes stale entities while keeping the shared point mapping.
	generator.bounds = mth.AABB{min = {0, 0, 0}, max = {1, 0, 1}}
	testing.expect(t, level_pcg_commit_generator(generator_id, &hooks), "reconcile commit succeeds")
	testing.expect_value(t, len(generator.committed), 1)
	testing.expect_value(t, len(state.entities), 9)
	alive := 0
	for entity in state.entities do if entity.alive do alive += 1
	testing.expect_value(t, alive, 1)

	// A recycled entity index belonging to a foreign entity is dropped without removal.
	generator.bounds = mth.AABB{min = {0, 0, 0}, max = {4, 0, 4}}
	testing.expect(t, level_pcg_commit_generator(generator_id, &hooks), "refill commit succeeds")
	foreign_index := 0
	delete(state.entities[foreign_index].name, context.allocator)
	state.entities[foreign_index].name = strings.clone("Someone Else", context.allocator)
	testing.expect(t, level_pcg_commit_generator(generator_id, &hooks), "recycled mapping commit succeeds")
	testing.expect(t, state.entities[foreign_index].alive, "foreign entity is not removed")
	testing.expect(t, len(generator.committed) == 9, "the point still maps to a fresh entity")
}

@(test)
test_pcg_commit_respects_policy_assets_and_budget :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)
	defer level_pcg_state_free_all()

	path := pcg_test_write_graph(t, "budget", 1)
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
	generator.bounds = mth.AABB{min = {0, 0, 0}, max = {40, 0, 40}}
	generator.have_bounds = true

	state: PCG_TEST_COMMIT
	defer pcg_test_commit_free(&state)
	hooks := LEVEL_PCG_COMMIT_HOOKS {
		user   = rawptr(&state),
		spawn  = pcg_test_commit_spawn,
		get    = pcg_test_commit_get,
		remove = pcg_test_commit_remove,
		spawn_at = pcg_test_commit_spawn_at,
		set_transform = pcg_test_commit_set_transform,
	}
	testing.expect(t, !level_pcg_commit_generator(generator_id, &hooks), "preview-only policy refuses commit")
	testing.expect_value(t, len(state.entities), 0)

	generator.output_policy = .Commit_Entities
	testing.expect(t, !level_pcg_commit_generator(generator_id, &hooks), "missing asset refuses commit")
	testing.expect_value(t, len(state.entities), 0)

	testing.expect(t, level_pcg_generator_add_asset(generator, 1, "models/tree.bmodel", 1, context.allocator) == 0)
	testing.expect(t, !level_pcg_commit_generator(generator_id, &hooks), "over-budget commit is refused")
	testing.expect_value(t, len(state.entities), 0)
	testing.expect_value(t, generator.last_status, LEVEL_PCG_STATUS.Error)
}

@(test)
test_pcg_generator_bounds_transform_and_selection :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)

	first := level_pcg_generator_add_default(&LEVEL_DOC_VALUE.generators, context.allocator)
	second := level_pcg_generator_add_default(&LEVEL_DOC_VALUE.generators, context.allocator)
	testing.expect(t, first >= 0 && second >= 0)
	if first < 0 || second < 0 do return
	first_id := LEVEL_DOC_VALUE.generators[0].id
	second_id := LEVEL_DOC_VALUE.generators[1].id
	testing.expect(t, level_pcg_selection_set(first_id))
	testing.expect(t, level_pcg_selection_add(second_id))
	testing.expect_value(t, len(LEVEL.selected_generator_ids), 2)
	testing.expect_value(t, LEVEL.selected_generator_id, second_id)
	testing.expect(t, level_pcg_selection_has(first_id))
	testing.expect(t, !level_pcg_selection_toggle(second_id))
	testing.expect_value(t, len(LEVEL.selected_generator_ids), 1)
	testing.expect_value(t, LEVEL.selected_generator_id, first_id)

	start := mth.AABB{min = {0, 0, 0}, max = {2, 2, 2}}
	moved := level_pcg_generator_bounds_transform(
		start, {1, 1, 1}, {1, 0, 0},
		quaternion(w = 1, x = 0, y = 0, z = 0), {2, 2, 2},
	)
	testing.expect(t, abs(moved.min.x - 0) < 1e-4 && abs(moved.max.x - 4) < 1e-4)
	testing.expect(t, abs(moved.min.y + 1) < 1e-4 && abs(moved.max.y - 3) < 1e-4)
	testing.expect(t, abs(moved.min.z + 1) < 1e-4 && abs(moved.max.z - 3) < 1e-4)
}

@(test)
test_pcg_manual_overrides_apply_and_capture :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)
	defer level_pcg_state_free_all()

	path := pcg_test_write_graph(t, "overrides", 2)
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
	}
	testing.expect(t, level_pcg_commit_generator(generator_id, &hooks), "first commit")
	testing.expect_value(t, len(generator.committed), 9)

	kept_index := generator.committed[0].entity_index
	overridden_id := generator.committed[0].stable_id
	state.entities[kept_index].transform.position = {123, 45, 67}
	testing.expect(t, level_pcg_commit_generator(generator_id, &hooks), "second commit captures manual transform")
	testing.expect_value(t, len(generator.overrides), 1)
	testing.expect_value(t, generator.overrides[0].stable_id, overridden_id)
	testing.expect_value(t, generator.overrides[0].position, [3]f32{123, 45, 67})
	testing.expect_value(t, state.entities[kept_index].transform.position, [3]f32{123, 45, 67})

	// Evaluation applies the override record to the preview point and flags it.
	testing.expect(t, level_pcg_evaluate_generator(generator_id, false), "evaluate with override")
	preview_index := level_pcg_preview_find(generator_id)
	testing.expect(t, preview_index >= 0)
	if preview_index >= 0 {
		found := false
		for point in LEVEL_PCG_STATE_VALUE.previews[preview_index].points {
			if point.id != overridden_id do continue
			found = true
			testing.expect_value(t, point.position, [3]f32{123, 45, 67})
			testing.expect(t, .Overridden in point.flags)
		}
		testing.expect(t, found, "override matched a generated point")
	}

	// Clearing the committed mapping respawns entities with the override applied.
	delete(generator.committed)
	generator.committed = nil
	testing.expect(t, level_pcg_commit_generator(generator_id, &hooks), "respawn commit")
	respawed_index := u32(0)
	found_mapping := false
	for entry in generator.committed {
		if entry.stable_id == overridden_id {
			respawed_index = entry.entity_index
			found_mapping = true
			break
		}
	}
	testing.expect(t, found_mapping, "override point is committed")
	if found_mapping {
		testing.expect_value(t, state.entities[respawed_index].transform.position, [3]f32{123, 45, 67})
	}

	// An override record with no matching point reports a conflict.
	_ = level_pcg_generator_set_override(
		generator, CoreEditor.Level_Object_ID(0xBEEF), {0, 0, 0},
		quaternion(w = 1, x = 0, y = 0, z = 0), {1, 1, 1}, context.allocator,
	)
	testing.expect(t, level_pcg_commit_generator(generator_id, &hooks), "commit with conflict still succeeds")
	testing.expect(t, strings.contains(generator.status_message, "override conflict"), "conflict reported in status")
}

@(test)
test_pcg_commit_undo_restores_entities :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)
	defer level_pcg_state_free_all()

	path := pcg_test_write_graph(t, "commit_undo", 2)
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
	}
	testing.expect(t, level_pcg_commit_generator(generator_id, &hooks), "first commit")
	testing.expect_value(t, len(TEST_UNDO_STACK), 1)
	if len(TEST_UNDO_STACK) < 1 do return
	first := TEST_UNDO_STACK[0]
	testing.expect(t, first.revert(first.user), "revert commit")
	testing.expect_value(t, len(generator.committed), 0)
	for entity in state.entities do testing.expect(t, !entity.alive, "created entity removed on undo")
	testing.expect(t, first.apply(first.user), "redo commit")
	testing.expect_value(t, len(generator.committed), 9)
	alive := 0
	for entity in state.entities do if entity.alive do alive += 1
	testing.expect_value(t, alive, 9)

	generator.bounds = mth.AABB{min = {0, 0, 0}, max = {1, 0, 1}}
	testing.expect(t, level_pcg_commit_generator(generator_id, &hooks), "shrink commit")
	testing.expect_value(t, len(generator.committed), 1)
	alive = 0
	for entity in state.entities do if entity.alive do alive += 1
	testing.expect_value(t, alive, 1)
	testing.expect_value(t, len(TEST_UNDO_STACK), 2)
	if len(TEST_UNDO_STACK) >= 2 {
		shrink := TEST_UNDO_STACK[1]
		testing.expect(t, shrink.revert(shrink.user), "revert shrink commit restores stale entities")
		testing.expect_value(t, len(generator.committed), 9)
		alive = 0
		for entity in state.entities do if entity.alive do alive += 1
		testing.expect_value(t, alive, 9)
		testing.expect(t, shrink.apply(shrink.user), "redo shrink commit")
		testing.expect_value(t, len(generator.committed), 1)
		alive = 0
		for entity in state.entities do if entity.alive do alive += 1
		testing.expect_value(t, alive, 1)
	}
}

@(test)
test_pcg_generator_asset_edit_undo :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)

	testing.expect(t, level_pcg_add_default_generator_entry() >= 0)
	generator_id := LEVEL_DOC_VALUE.generators[0].id
	generator := &LEVEL_DOC_VALUE.generators[0]
	before := level_pcg_generator_clone(generator, EXT.allocator)
	generator.output_policy = .Commit_Entities
	testing.expect(t, level_pcg_generator_add_asset(generator, 5, "models/tree.bmodel", 2, EXT.allocator) == 0)
	level_pcg_push_edit(before, generator, "Edit PCG generator")
	testing.expect_value(t, len(TEST_UNDO_STACK), 2)
	edit := TEST_UNDO_STACK[1]
	testing.expect(t, edit.revert(edit.user), "revert asset edit")
	index := level_pcg_generator_index_by_id(generator_id)
	testing.expect(t, index >= 0)
	if index >= 0 {
		testing.expect_value(t, LEVEL_DOC_VALUE.generators[index].output_policy, LEVEL_PCG_OUTPUT_POLICY.Preview_Only)
		testing.expect_value(t, len(LEVEL_DOC_VALUE.generators[index].assets), 0)
	}
	testing.expect(t, edit.apply(edit.user), "redo asset edit")
	index = level_pcg_generator_index_by_id(generator_id)
	if index >= 0 {
		testing.expect_value(t, LEVEL_DOC_VALUE.generators[index].output_policy, LEVEL_PCG_OUTPUT_POLICY.Commit_Entities)
		testing.expect_value(t, len(LEVEL_DOC_VALUE.generators[index].assets), 1)
		testing.expect_value(t, LEVEL_DOC_VALUE.generators[index].assets[0].source, "models/tree.bmodel")
	}
}
