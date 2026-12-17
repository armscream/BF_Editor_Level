// PCG subgraph tests: interface metadata, nested evaluation, parameter binding,
// missing/error diagnostics, runtime cycle rejection and disk pin sync/collect.
package BF_Editor_Level

import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"

import CoreEditor "../../Core/Editor"
import formats "../../Shared/Asset_Formats"
import NG "../../Modules/BF_UI/CalcUI/src/GUI/NodeGraph"

@(private)
pcg_sub_test_child_text :: proc(t: ^testing.T) -> string {
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	input := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_SUBGRAPH_INPUT_TYPE, {-180, 0})
	filter := NG.Graph_Add_Typed_Node(&graph, "Height Filter", {0, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_SUBGRAPH_OUTPUT_TYPE, {200, 0})
	NG.Graph_Set_Config_Value(&graph, input, LEVEL_PCG_SUBGRAPH_NAME_KEY, NG.Graph_Value("Points"))
	NG.Graph_Set_Config_Value(&graph, filter, "Min", NG.Graph_Value("$Min"))
	NG.Graph_Set_Config_Value(&graph, filter, "Max", NG.Graph_Value(f32(10)))
	NG.Graph_Set_Config_Value(&graph, output, LEVEL_PCG_SUBGRAPH_NAME_KEY, NG.Graph_Value("Points"))
	testing.expect(t, pcg_pipeline_test_wire(&graph, input, LEVEL_PCG_SUBGRAPH_VALUE_PORT, filter, "Points"))
	testing.expect(t, pcg_pipeline_test_wire(&graph, filter, "Points", output, LEVEL_PCG_SUBGRAPH_VALUE_PORT))
	NG.Graph_Metadata_Set(&graph, "display_name", "Child Filter")
	NG.Graph_Metadata_Set(&graph, "interface:input:Points", "point_set")
	NG.Graph_Metadata_Set(&graph, "interface:output:Points", "point_set")
	NG.Graph_Metadata_Set(&graph, "parameter:Min", "1")
	return NG.Graph_Save(&graph, false)
}

@(private)
pcg_sub_test_nested_text :: proc(t: ^testing.T, other_ref: string) -> string {
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	input := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_SUBGRAPH_INPUT_TYPE, {-200, 0})
	sub := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_SUBGRAPH_TYPE, {0, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_SUBGRAPH_OUTPUT_TYPE, {220, 0})
	NG.Graph_Set_Config_Value(&graph, input, LEVEL_PCG_SUBGRAPH_NAME_KEY, NG.Graph_Value("Points"))
	NG.Graph_Set_Config_Value(&graph, sub, LEVEL_PCG_SUBGRAPH_KEY, NG.Graph_Value(other_ref))
	NG.Graph_Set_Ports(&graph, sub, []NG.Graph_Port_Desc{
		level_pcg_subgraph_port_desc("Points", LEVEL_PCG_TYPE_POINTS, .Input),
		level_pcg_subgraph_port_desc("Points", LEVEL_PCG_TYPE_POINTS, .Output),
	})
	NG.Graph_Set_Config_Value(&graph, output, LEVEL_PCG_SUBGRAPH_NAME_KEY, NG.Graph_Value("Points"))
	testing.expect(t, pcg_pipeline_test_wire(&graph, input, LEVEL_PCG_SUBGRAPH_VALUE_PORT, sub, "Points"))
	testing.expect(t, pcg_pipeline_test_wire(&graph, sub, "Points", output, LEVEL_PCG_SUBGRAPH_VALUE_PORT))
	NG.Graph_Metadata_Set(&graph, "interface:input:Points", "point_set")
	NG.Graph_Metadata_Set(&graph, "interface:output:Points", "point_set")
	return NG.Graph_Save(&graph, false)
}

@(private)
pcg_sub_test_main_graph :: proc(ref: string, with_input: bool) -> NG.Node_Graph {
	graph := pcg_test_model()
	sub := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_SUBGRAPH_TYPE, {160, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {380, 0})
	NG.Graph_Set_Config_Value(&graph, sub, LEVEL_PCG_SUBGRAPH_KEY, NG.Graph_Value(ref))
	NG.Graph_Set_Ports(&graph, sub, []NG.Graph_Port_Desc{
		level_pcg_subgraph_port_desc("Points", LEVEL_PCG_TYPE_POINTS, .Input),
		level_pcg_subgraph_port_desc("Points", LEVEL_PCG_TYPE_POINTS, .Output),
	})
	if with_input {
		grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {-80, 0})
		NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(1)))
		_ = pcg_pipeline_test_wire(&graph, grid, "Points", sub, "Points")
	}
	_ = pcg_pipeline_test_wire(&graph, sub, "Points", output, "Points")
	return graph
}

@(private)
pcg_sub_test_entry :: proc(path, source, ref, text: string) -> LEVEL_PCG_SUBGRAPH_TEXT {
	return LEVEL_PCG_SUBGRAPH_TEXT{path = path, source = source, ref = ref, text = text}
}

@(private)
pcg_sub_test_has_diag :: proc(result: ^LEVEL_PCG_EVAL_RESULT, needle: string) -> bool {
	for diag in result.diagnostics {
		if strings.contains(diag.message, needle) do return true
	}
	return false
}

@(test)
test_pcg_subgraph_metadata_and_catalog :: proc(t: ^testing.T) {
	text := strings.concatenate([]string{
		"graph version=1 kind=\"PCG\"\n",
		"meta key=\"interface:input:Points\" value=\"point_set\"\n",
		"meta key=\"interface:input:Asset\" value=\"asset_type\"\n",
		"meta key=\"interface:output:Points\" value=\"object_pipeline\"\n",
	}, context.temp_allocator)
	meta := formats.pcg_graph_metadata_parse(text, context.allocator)
	defer formats.pcg_graph_metadata_destroy(&meta, context.allocator)
	testing.expect_value(t, len(meta.inputs), 2)
	testing.expect_value(t, len(meta.outputs), 1)
	if len(meta.inputs) == 2 {
		testing.expect_value(t, meta.inputs[0].name, "Points")
		testing.expect_value(t, meta.inputs[0].type, "point_set")
		testing.expect_value(t, meta.inputs[1].name, "Asset")
		testing.expect_value(t, meta.inputs[1].type, "asset_type")
	}
	if len(meta.outputs) == 1 {
		testing.expect_value(t, meta.outputs[0].name, "Points")
		testing.expect_value(t, meta.outputs[0].type, "object_pipeline")
	}

	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	testing.expect(t, NG.Graph_Find_Type(&graph, LEVEL_PCG_SUBGRAPH_TYPE) >= 0, "subgraph node registered")
	testing.expect(t, NG.Graph_Find_Type(&graph, LEVEL_PCG_SUBGRAPH_INPUT_TYPE) >= 0, "input node registered")
	testing.expect(t, NG.Graph_Find_Type(&graph, LEVEL_PCG_SUBGRAPH_OUTPUT_TYPE) >= 0, "output node registered")
}

@(test)
test_pcg_subgraph_evaluates_nested_graph_and_parameters :: proc(t: ^testing.T) {
	child_text := pcg_sub_test_child_text(t)
	defer delete(child_text, context.allocator)
	graph := pcg_sub_test_main_graph("sub.bgraph", true)
	defer NG.Graph_Free_Storage(&graph)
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
		bounds       = {min = {0, 0, 0}, max = {2, 0, 2}},
		have_bounds  = true,
		terrain      = &terrain,
		graph_path   = "C:/proj/assets/graphs/pcg/main.bgraph",
		graph_source = "assets/graphs/pcg/main.bgraph",
		subgraphs    = entries,
	}
	first := level_pcg_evaluate_graph(&graph, input, context.allocator)
	defer level_pcg_eval_result_free(&first, context.allocator)
	second := level_pcg_evaluate_graph(&graph, input, context.allocator)
	defer level_pcg_eval_result_free(&second, context.allocator)
	testing.expect(t, first.ok, "nested subgraph evaluates")
	testing.expect(t, !pcg_sub_test_has_diag(&first, "Subgraph"), "no subgraph diagnostics")
	testing.expect_value(t, len(first.points), 6)
	testing.expect_value(t, len(second.points), len(first.points))
	for point, i in first.points {
		testing.expect_value(t, point.id, second.points[i].id)
		testing.expect_value(t, point.position, second.points[i].position)
		testing.expect(t, point.position.y >= 1 - 1e-4, "child height filter applied with parameter default")
	}

	input.parameters = []LEVEL_PCG_PARAMETER_VALUE{{name = "Min", value = 2}}
	overridden := level_pcg_evaluate_graph(&graph, input, context.allocator)
	defer level_pcg_eval_result_free(&overridden, context.allocator)
	testing.expect(t, overridden.ok, "parameterized subgraph evaluates")
	testing.expect_value(t, len(overridden.points), 3)
}

@(test)
test_pcg_subgraph_missing_and_unconnected_diagnostics :: proc(t: ^testing.T) {
	child_text := pcg_sub_test_child_text(t)
	defer delete(child_text, context.allocator)
	terrain := pcg_test_terrain_snapshot(true)
	defer level_pcg_terrain_snapshot_free(&terrain, context.allocator)

	missing_graph := pcg_sub_test_main_graph("missing.bgraph", true)
	defer NG.Graph_Free_Storage(&missing_graph)
	missing := level_pcg_evaluate_graph(&missing_graph, LEVEL_PCG_EVAL_INPUT {
		generator_id = 41,
		seed         = 5,
		bounds       = {min = {0, 0, 0}, max = {2, 0, 2}},
		have_bounds  = true,
		terrain      = &terrain,
	}, context.allocator)
	defer level_pcg_eval_result_free(&missing, context.allocator)
	testing.expect(t, !missing.ok, "missing subgraph fails")
	testing.expect(t, pcg_sub_test_has_diag(&missing, "missing"), "missing subgraph diagnostic")

	entries := []LEVEL_PCG_SUBGRAPH_TEXT {
		pcg_sub_test_entry(
			"C:/proj/assets/graphs/pcg/sub.bgraph",
			"assets/graphs/pcg/sub.bgraph",
			"sub.bgraph",
			child_text,
		),
	}
	unwired_graph := pcg_sub_test_main_graph("sub.bgraph", false)
	defer NG.Graph_Free_Storage(&unwired_graph)
	unwired := level_pcg_evaluate_graph(&unwired_graph, LEVEL_PCG_EVAL_INPUT {
		generator_id = 42,
		seed         = 5,
		bounds       = {min = {0, 0, 0}, max = {2, 0, 2}},
		have_bounds  = true,
		terrain      = &terrain,
		graph_path   = "C:/proj/assets/graphs/pcg/main.bgraph",
		graph_source = "assets/graphs/pcg/main.bgraph",
		subgraphs    = entries,
	}, context.allocator)
	defer level_pcg_eval_result_free(&unwired, context.allocator)
	testing.expect(t, !unwired.ok, "unconnected subgraph input fails")
	testing.expect(t, pcg_sub_test_has_diag(&unwired, "not connected"), "unconnected input diagnostic")
}

@(test)
test_pcg_subgraph_cycle_is_rejected_at_evaluation :: proc(t: ^testing.T) {
	a_text := pcg_sub_test_nested_text(t, "b.bgraph")
	defer delete(a_text, context.allocator)
	b_text := pcg_sub_test_nested_text(t, "a.bgraph")
	defer delete(b_text, context.allocator)
	graph := pcg_sub_test_main_graph("a.bgraph", true)
	defer NG.Graph_Free_Storage(&graph)
	terrain := pcg_test_terrain_snapshot(true)
	defer level_pcg_terrain_snapshot_free(&terrain, context.allocator)
	entries := []LEVEL_PCG_SUBGRAPH_TEXT {
		pcg_sub_test_entry(
			"C:/proj/assets/graphs/pcg/a.bgraph",
			"assets/graphs/pcg/a.bgraph",
			"a.bgraph",
			a_text,
		),
		pcg_sub_test_entry(
			"C:/proj/assets/graphs/pcg/b.bgraph",
			"assets/graphs/pcg/b.bgraph",
			"b.bgraph",
			b_text,
		),
	}
	result := level_pcg_evaluate_graph(&graph, LEVEL_PCG_EVAL_INPUT {
		generator_id = 51,
		seed         = 9,
		bounds       = {min = {0, 0, 0}, max = {2, 0, 2}},
		have_bounds  = true,
		terrain      = &terrain,
		graph_path   = "C:/proj/assets/graphs/pcg/main.bgraph",
		graph_source = "assets/graphs/pcg/main.bgraph",
		subgraphs    = entries,
	}, context.allocator)
	defer level_pcg_eval_result_free(&result, context.allocator)
	testing.expect(t, !result.ok, "cyclic subgraph fails")
	testing.expect(t, pcg_sub_test_has_diag(&result, "cycle"), "cycle diagnostic")
}

@(test)
test_pcg_subgraph_pin_sync_and_collect :: proc(t: ^testing.T) {
	child_text := pcg_sub_test_child_text(t)
	defer delete(child_text, context.allocator)
	child_path := pcg_bounds_test_temp_path(t, "sub_child.bgraph")
	main_path := pcg_bounds_test_temp_path(t, "sub_main.bgraph")
	defer {
		delete(child_path, context.allocator)
		delete(main_path, context.allocator)
		_ = os.remove(child_path)
		_ = os.remove(main_path)
	}
	testing.expect(t, os.write_entire_file(child_path, transmute([]byte)child_text) == nil)

	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	sub := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_SUBGRAPH_TYPE, {0, 0})
	NG.Graph_Set_Config_Value(&graph, sub, LEVEL_PCG_SUBGRAPH_KEY, NG.Graph_Value(child_path))
	testing.expect(t, level_pcg_subgraph_sync_node_ports(&graph, sub, ""), "subgraph pins resolve")
	node := NG.Node_Graph_Node_Of(&graph, sub)
	testing.expect(t, node != nil)
	if node != nil {
		testing.expect(t, level_pcg_subgraph_port_of(node, .Input, "Points") != nil)
		testing.expect(t, level_pcg_subgraph_port_of(node, .Output, "Points") != nil)
		pin := level_pcg_subgraph_port_of(node, .Input, "Points")
		if pin != nil do testing.expect_value(t, pin.type, "point_set")
	}

	main_graph := pcg_sub_test_main_graph(filepath.base(child_path), true)
	defer NG.Graph_Free_Storage(&main_graph)
	main_text := NG.Graph_Save(&main_graph, false)
	defer delete(main_text, context.allocator)
	testing.expect(t, os.write_entire_file(main_path, transmute([]byte)main_text) == nil)

	collected := level_pcg_subgraphs_collect(main_path, context.allocator)
	defer level_pcg_subgraph_texts_free(collected, context.allocator)
	testing.expect_value(t, len(collected), 1)
	if len(collected) == 1 {
		testing.expect_value(t, collected[0].text, child_text)

	}
}
