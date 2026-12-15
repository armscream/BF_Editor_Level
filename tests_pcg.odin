// PCG kernel tests: the node graph catalog, deterministic evaluation, spline
// sampling, diagnostics, generator persistence, undo and the synchronous
// evaluation path that also backs the per-generator editor jobs.
package BF_Editor_Level

import "core:math"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:testing"

import Core "../../Core"
import CoreEditor "../../Core/Editor"
import mth "../../Core/BF_Math"
import NG "../../Modules/BF_UI/CalcUI/src/GUI/NodeGraph"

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
		"Random Transform", LEVEL_PCG_OUTPUT_TYPE,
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
