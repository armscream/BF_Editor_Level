// PCG control flow tests: Branch/Switch lazy routing and determinism, bounded
// For Loop iteration seeds and implicit parameters, budget/diagnostics and
// validation errors.
package BF_Editor_Level

import "core:testing"

import CoreEditor "../../Core/Editor"
import mth "../../Core/BF_Math"
import NG "../../Modules/BF_UI/CalcUI/src/GUI/NodeGraph"

@(private)
pcg_cf_test_bounds :: proc() -> mth.AABB {
	return mth.AABB{min = {0, 0, 0}, max = {2, 0, 2}}
}

@(private)
pcg_cf_test_eval :: proc(
	graph: ^NG.Node_Graph,
	terrain: ^LEVEL_PCG_TERRAIN_SNAPSHOT = nil,
	subgraphs: []LEVEL_PCG_SUBGRAPH_TEXT = nil,
	seed: u64 = 909,
) -> LEVEL_PCG_EVAL_RESULT {
	return level_pcg_evaluate_graph(graph, LEVEL_PCG_EVAL_INPUT {
		generator_id = CoreEditor.Level_Object_ID(808),
		seed         = seed,
		bounds       = pcg_cf_test_bounds(),
		have_bounds  = true,
		terrain      = terrain,
		subgraphs    = subgraphs,
		graph_path   = "C:/proj/assets/graphs/pcg/main.bgraph",
		graph_source = "assets/graphs/pcg/main.bgraph",
	}, context.allocator)
}

@(private)
pcg_cf_test_has_stat :: proc(result: ^LEVEL_PCG_EVAL_RESULT, node_id: NG.Graph_Node_ID) -> bool {
	_, found := level_pcg_preview_node_stat_find(result.node_stats[:], node_id.index)
	return found
}

@(private)
pcg_cf_test_node_of_type :: proc(
	graph: ^NG.Node_Graph,
	type_name: string,
	skip := 0,
) -> NG.Graph_Node_ID {
	count := 0
	for &node in graph.nodes {
		if !node.alive || node.type_name != type_name do continue
		if count == skip do return node.id
		count += 1
	}
	return NG.INVALID_GRAPH_NODE_ID
}

@(private)
pcg_cf_test_branch_graph :: proc(condition: bool, output_port: string) -> NG.Node_Graph {
	graph := pcg_test_model()
	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {-120, 0})
	scatter := NG.Graph_Add_Typed_Node(&graph, "Scatter", {-120, 120})
	branch := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_BRANCH_TYPE, {80, 40})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {280, 40})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, scatter, "Count", NG.Graph_Value(i32(3)))
	NG.Graph_Set_Config_Value(&graph, scatter, "Min Spacing", NG.Graph_Value(f32(0)))
	NG.Graph_Set_Config_Value(&graph, branch, "Condition", NG.Graph_Value(condition))
	_ = pcg_pipeline_test_wire(&graph, grid, "Points", branch, LEVEL_PCG_BRANCH_TRUE_PORT)
	_ = pcg_pipeline_test_wire(&graph, scatter, "Points", branch, LEVEL_PCG_BRANCH_FALSE_PORT)
	_ = pcg_pipeline_test_wire(&graph, branch, output_port, output, "Points")
	return graph
}

@(private)
pcg_cf_test_switch_graph :: proc(index: i32, output_port: string) -> NG.Node_Graph {
	graph := pcg_test_model()
	case0 := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {-160, 0})
	case1 := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {-160, 120})
	fallback := NG.Graph_Add_Typed_Node(&graph, "Scatter", {-160, 240})
	selector := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_SWITCH_TYPE, {60, 80})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {280, 80})
	NG.Graph_Set_Config_Value(&graph, case0, "Spacing", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, case1, "Spacing", NG.Graph_Value(f32(2)))
	NG.Graph_Set_Config_Value(&graph, fallback, "Count", NG.Graph_Value(i32(3)))
	NG.Graph_Set_Config_Value(&graph, fallback, "Min Spacing", NG.Graph_Value(f32(0)))
	NG.Graph_Set_Config_Value(&graph, selector, "Index", NG.Graph_Value(index))
	_ = pcg_pipeline_test_wire(&graph, case0, "Points", selector, "Case 0")
	_ = pcg_pipeline_test_wire(&graph, case1, "Points", selector, "Case 1")
	_ = pcg_pipeline_test_wire(&graph, fallback, "Points", selector, LEVEL_PCG_SWITCH_DEFAULT_PORT)
	_ = pcg_pipeline_test_wire(&graph, selector, output_port, output, "Points")
	return graph
}

@(private)
pcg_cf_test_loop_body_text :: proc(t: ^testing.T) -> string {
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_SUBGRAPH_OUTPUT_TYPE, {220, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, grid, "Jitter", NG.Graph_Value(f32(0.4)))
	NG.Graph_Set_Config_Value(&graph, output, LEVEL_PCG_SUBGRAPH_NAME_KEY, NG.Graph_Value("Points"))
	testing.expect(t, pcg_pipeline_test_wire(&graph, grid, "Points", output, LEVEL_PCG_SUBGRAPH_VALUE_PORT))
	NG.Graph_Metadata_Set(&graph, "interface:output:Points", "point_set")
	return NG.Graph_Save(&graph, false)
}

@(private)
pcg_cf_test_loop_iteration_text :: proc(t: ^testing.T) -> string {
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	filter := NG.Graph_Add_Typed_Node(&graph, "Height Filter", {180, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_SUBGRAPH_OUTPUT_TYPE, {360, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, filter, "Min", NG.Graph_Value("$Iteration"))
	NG.Graph_Set_Config_Value(&graph, output, LEVEL_PCG_SUBGRAPH_NAME_KEY, NG.Graph_Value("Points"))
	testing.expect(t, pcg_pipeline_test_wire(&graph, grid, "Points", filter, "Points"))
	testing.expect(t, pcg_pipeline_test_wire(&graph, filter, "Points", output, LEVEL_PCG_SUBGRAPH_VALUE_PORT))
	NG.Graph_Metadata_Set(&graph, "interface:output:Points", "point_set")
	return NG.Graph_Save(&graph, false)
}

@(private)
pcg_cf_test_loop_subgraph_text :: proc(t: ^testing.T, inner_ref: string, iterations: i32) -> string {
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	loop := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_FOR_LOOP_TYPE, {0, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_SUBGRAPH_OUTPUT_TYPE, {240, 0})
	NG.Graph_Set_Config_Value(&graph, loop, LEVEL_PCG_SUBGRAPH_KEY, NG.Graph_Value(inner_ref))
	NG.Graph_Set_Config_Value(&graph, loop, LEVEL_PCG_LOOP_ITERATIONS_KEY, NG.Graph_Value(iterations))
	NG.Graph_Set_Ports(&graph, loop, []NG.Graph_Port_Desc{
		level_pcg_subgraph_port_desc("Points", LEVEL_PCG_TYPE_POINTS, .Output),
	})
	NG.Graph_Set_Config_Value(&graph, output, LEVEL_PCG_SUBGRAPH_NAME_KEY, NG.Graph_Value("Points"))
	testing.expect(t, pcg_pipeline_test_wire(&graph, loop, "Points", output, LEVEL_PCG_SUBGRAPH_VALUE_PORT))
	NG.Graph_Metadata_Set(&graph, "interface:output:Points", "point_set")
	return NG.Graph_Save(&graph, false)
}

@(private)
pcg_cf_test_loop_graph :: proc(ref: string, iterations: i32) -> NG.Node_Graph {
	graph := pcg_test_model()
	loop := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_FOR_LOOP_TYPE, {0, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {240, 0})
	NG.Graph_Set_Config_Value(&graph, loop, LEVEL_PCG_SUBGRAPH_KEY, NG.Graph_Value(ref))
	NG.Graph_Set_Config_Value(&graph, loop, LEVEL_PCG_LOOP_ITERATIONS_KEY, NG.Graph_Value(iterations))
	NG.Graph_Set_Ports(&graph, loop, []NG.Graph_Port_Desc{
		level_pcg_subgraph_port_desc("Points", LEVEL_PCG_TYPE_POINTS, .Output),
	})
	_ = pcg_pipeline_test_wire(&graph, loop, "Points", output, "Points")
	return graph
}

@(test)
test_pcg_control_flow_catalog_and_validation :: proc(t: ^testing.T) {
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	for name in ([]string{LEVEL_PCG_BRANCH_TYPE, LEVEL_PCG_SWITCH_TYPE, LEVEL_PCG_FOR_LOOP_TYPE}) {
		testing.expectf(t, NG.Graph_Find_Type(&graph, name) >= 0, "%s must be registered", name)
	}
	branch_index := NG.Graph_Find_Type(&graph, LEVEL_PCG_BRANCH_TYPE)
	if branch_index >= 0 {
		node_type := &graph.types[branch_index]
		testing.expect_value(t, len(node_type.inputs), 2)
		testing.expect_value(t, len(node_type.outputs), 2)
		testing.expect(t, len(node_type.config) == 1 && node_type.config[0].key == "Condition")
	}
	switch_index := NG.Graph_Find_Type(&graph, LEVEL_PCG_SWITCH_TYPE)
	if switch_index >= 0 {
		node_type := &graph.types[switch_index]
		testing.expect_value(t, len(node_type.inputs), LEVEL_PCG_SWITCH_CASE_COUNT + 1)
		testing.expect_value(t, len(node_type.outputs), LEVEL_PCG_SWITCH_CASE_COUNT + 1)
		testing.expect(t, len(node_type.config) == 1 && node_type.config[0].key == "Index")
	}
	loop_index := NG.Graph_Find_Type(&graph, LEVEL_PCG_FOR_LOOP_TYPE)
	if loop_index >= 0 {
		node_type := &graph.types[loop_index]
		testing.expect(t, node_type.configure != nil, "loop node syncs pins from its subgraph")
		testing.expect_value(t, len(node_type.config), 2)
	}

	branch_graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&branch_graph)
	branch := NG.Graph_Add_Typed_Node(&branch_graph, LEVEL_PCG_BRANCH_TYPE, {0, 0})
	output := NG.Graph_Add_Typed_Node(&branch_graph, LEVEL_PCG_OUTPUT_TYPE, {220, 0})
	_ = pcg_pipeline_test_wire(&branch_graph, branch, LEVEL_PCG_BRANCH_TRUE_PORT, output, "Points")
	empty_report := level_pcg_graph_validate(&branch_graph, context.allocator)
	defer level_pcg_graph_validation_free(&empty_report, context.allocator)
	testing.expect(t, pcg_lib_test_report_has(&empty_report, "no connected inputs", .Error))

	grid := NG.Graph_Add_Typed_Node(&branch_graph, "Terrain Grid", {-160, 0})
	_ = pcg_pipeline_test_wire(&branch_graph, grid, "Points", branch, LEVEL_PCG_BRANCH_TRUE_PORT)
	filled_report := level_pcg_graph_validate(&branch_graph, context.allocator)
	defer level_pcg_graph_validation_free(&filled_report, context.allocator)
	testing.expect(t, !pcg_lib_test_report_has(&filled_report, "no connected inputs", .Error))

	switch_graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&switch_graph)
	selector := NG.Graph_Add_Typed_Node(&switch_graph, LEVEL_PCG_SWITCH_TYPE, {0, 0})
	switch_out := NG.Graph_Add_Typed_Node(&switch_graph, LEVEL_PCG_OUTPUT_TYPE, {220, 0})
	_ = pcg_pipeline_test_wire(&switch_graph, selector, "Case 0", switch_out, "Points")
	switch_report := level_pcg_graph_validate(&switch_graph, context.allocator)
	defer level_pcg_graph_validation_free(&switch_report, context.allocator)
	testing.expect(t, pcg_lib_test_report_has(&switch_report, "Switch has no connected inputs", .Error))

	loop_graph := pcg_cf_test_loop_graph("", 99)
	defer NG.Graph_Free_Storage(&loop_graph)
	loop_report := level_pcg_graph_validate(&loop_graph, context.allocator)
	defer level_pcg_graph_validation_free(&loop_report, context.allocator)
	testing.expect(t, pcg_lib_test_report_has(&loop_report, "needs a Graph asset reference", .Error))
	testing.expect(t, pcg_lib_test_report_has(&loop_report, "clamp to", .Warning))

	hash_graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&hash_graph)
	hash_loop := NG.Graph_Add_Typed_Node(&hash_graph, LEVEL_PCG_FOR_LOOP_TYPE, {0, 0})
	before := level_pcg_subgraph_node_refs_hash(&hash_graph)
	NG.Graph_Set_Config_Value(&hash_graph, hash_loop, LEVEL_PCG_SUBGRAPH_KEY, NG.Graph_Value("sub.bgraph"))
	after := level_pcg_subgraph_node_refs_hash(&hash_graph)
	testing.expect(t, before != after, "loop graph refs participate in pin sync hashing")
}

@(test)
test_pcg_control_flow_branch_and_switch :: proc(t: ^testing.T) {
	graph := pcg_cf_test_branch_graph(true, LEVEL_PCG_BRANCH_TRUE_PORT)
	defer NG.Graph_Free_Storage(&graph)
	grid := pcg_cf_test_node_of_type(&graph, "Terrain Grid")
	scatter := pcg_cf_test_node_of_type(&graph, "Scatter")
	first := pcg_cf_test_eval(&graph)
	defer level_pcg_eval_result_free(&first, context.allocator)
	testing.expect(t, first.ok)
	testing.expect_value(t, len(first.points), 9)
	testing.expect(t, len(first.diagnostics) == 0, "untaken branch must not emit diagnostics")
	testing.expect(t, pcg_cf_test_has_stat(&first, grid))
	testing.expect(t, !pcg_cf_test_has_stat(&first, scatter), "untaken branch input is not evaluated")
	again := pcg_cf_test_eval(&graph)
	defer level_pcg_eval_result_free(&again, context.allocator)
	testing.expect_value(t, len(again.points), 9)
	for point, i in first.points {
		testing.expect_value(t, point.id, again.points[i].id)
		testing.expect_value(t, point.position, again.points[i].position)
	}

	empty := pcg_cf_test_branch_graph(false, LEVEL_PCG_BRANCH_TRUE_PORT)
	defer NG.Graph_Free_Storage(&empty)
	empty_grid := pcg_cf_test_node_of_type(&empty, "Terrain Grid")
	empty_scatter := pcg_cf_test_node_of_type(&empty, "Scatter")
	unselected := pcg_cf_test_eval(&empty)
	defer level_pcg_eval_result_free(&unselected, context.allocator)
	testing.expect(t, unselected.ok)
	testing.expect_value(t, len(unselected.points), 0)
	testing.expect_value(t, len(unselected.diagnostics), 0)
	testing.expect(t, !pcg_cf_test_has_stat(&unselected, empty_grid))
	testing.expect(t, !pcg_cf_test_has_stat(&unselected, empty_scatter))

	false_branch := pcg_cf_test_branch_graph(false, LEVEL_PCG_BRANCH_FALSE_PORT)
	defer NG.Graph_Free_Storage(&false_branch)
	false_grid := pcg_cf_test_node_of_type(&false_branch, "Terrain Grid")
	false_scatter := pcg_cf_test_node_of_type(&false_branch, "Scatter")
	false_result := pcg_cf_test_eval(&false_branch)
	defer level_pcg_eval_result_free(&false_result, context.allocator)
	testing.expect(t, false_result.ok)
	testing.expect_value(t, len(false_result.points), 3)
	testing.expect(t, pcg_cf_test_has_stat(&false_result, false_scatter))
	testing.expect(t, !pcg_cf_test_has_stat(&false_result, false_grid))

	switch_graph := pcg_cf_test_switch_graph(1, "Case 1")
	defer NG.Graph_Free_Storage(&switch_graph)
	case0 := pcg_cf_test_node_of_type(&switch_graph, "Terrain Grid", 0)
	case1 := pcg_cf_test_node_of_type(&switch_graph, "Terrain Grid", 1)
	fallback := pcg_cf_test_node_of_type(&switch_graph, "Scatter")
	selected := pcg_cf_test_eval(&switch_graph)
	defer level_pcg_eval_result_free(&selected, context.allocator)
	testing.expect(t, selected.ok)
	testing.expect_value(t, len(selected.points), 4)
	testing.expect_value(t, len(selected.diagnostics), 0)
	testing.expect(t, pcg_cf_test_has_stat(&selected, case1))
	testing.expect(t, !pcg_cf_test_has_stat(&selected, case0), "non-selected case is not evaluated")
	testing.expect(t, !pcg_cf_test_has_stat(&selected, fallback))

	unselected_switch := pcg_cf_test_switch_graph(1, "Default")
	defer NG.Graph_Free_Storage(&unselected_switch)
	unselected_default := pcg_cf_test_eval(&unselected_switch)
	defer level_pcg_eval_result_free(&unselected_default, context.allocator)
	testing.expect(t, unselected_default.ok)
	testing.expect_value(t, len(unselected_default.points), 0)
	testing.expect_value(t, len(unselected_default.diagnostics), 0)

	default_switch := pcg_cf_test_switch_graph(7, LEVEL_PCG_SWITCH_DEFAULT_PORT)
	defer NG.Graph_Free_Storage(&default_switch)
	fallback_result := pcg_cf_test_eval(&default_switch)
	defer level_pcg_eval_result_free(&fallback_result, context.allocator)
	testing.expect(t, fallback_result.ok)
	testing.expect_value(t, len(fallback_result.points), 3)
	testing.expect(t, pcg_sub_test_has_diag(&fallback_result, "outside 0..3"))
}

@(test)
test_pcg_control_flow_bounded_loop :: proc(t: ^testing.T) {
	body := pcg_cf_test_loop_body_text(t)
	defer delete(body, context.allocator)
	entries := []LEVEL_PCG_SUBGRAPH_TEXT{
		{
			path   = "C:/proj/assets/graphs/pcg/loop_body.bgraph",
			source = "assets/graphs/pcg/loop_body.bgraph",
			ref    = "loop_body.bgraph",
			text   = body,
		},
	}
	graph := pcg_cf_test_loop_graph("loop_body.bgraph", 3)
	defer NG.Graph_Free_Storage(&graph)
	first := pcg_cf_test_eval(&graph, nil, entries)
	defer level_pcg_eval_result_free(&first, context.allocator)
	testing.expect(t, first.ok)
	testing.expect_value(t, len(first.points), 27)
	testing.expect(t, !pcg_sub_test_has_diag(&first, "Subgraph"))
	again := pcg_cf_test_eval(&graph, nil, entries)
	defer level_pcg_eval_result_free(&again, context.allocator)
	testing.expect_value(t, len(again.points), 27)
	seen := make(map[CoreEditor.Level_Object_ID]bool)
	defer delete(seen)
	for point, i in first.points {
		testing.expect_value(t, point.id, again.points[i].id)
		testing.expect_value(t, point.position, again.points[i].position)
		testing.expect_value(t, point.seed, again.points[i].seed)
		testing.expect(t, !seen[point.id], "looped point ids stay unique")
		seen[point.id] = true
	}
	testing.expect(t, first.points[0].seed != first.points[9].seed, "iteration seeds differ")
	testing.expect(t, first.points[9].seed != first.points[18].seed, "iteration seeds differ")
	testing.expect(t, first.points[0].position != first.points[9].position, "iteration jitter differs")

	iteration_body := pcg_cf_test_loop_iteration_text(t)
	defer delete(iteration_body, context.allocator)
	iteration_entries := []LEVEL_PCG_SUBGRAPH_TEXT{
		{
			path   = "C:/proj/assets/graphs/pcg/iteration_body.bgraph",
			source = "assets/graphs/pcg/iteration_body.bgraph",
			ref    = "iteration_body.bgraph",
			text   = iteration_body,
		},
	}
	iteration_graph := pcg_cf_test_loop_graph("iteration_body.bgraph", 3)
	defer NG.Graph_Free_Storage(&iteration_graph)
	terrain := pcg_test_terrain_snapshot(true)
	defer level_pcg_terrain_snapshot_free(&terrain, context.allocator)
	iteration_result := pcg_cf_test_eval(&iteration_graph, &terrain, iteration_entries)
	defer level_pcg_eval_result_free(&iteration_result, context.allocator)
	testing.expect(t, iteration_result.ok, "implicit Iteration parameter binds")
	testing.expect_value(t, len(iteration_result.points), 18)
	for point in iteration_result.points {
		testing.expect(t, point.position.y >= -1e-4 && point.position.y <= 2 + 1e-4)
	}
}

@(test)
test_pcg_control_flow_loop_diagnostics :: proc(t: ^testing.T) {
	body := pcg_cf_test_loop_body_text(t)
	defer delete(body, context.allocator)
	entries := []LEVEL_PCG_SUBGRAPH_TEXT{
		{
			path   = "C:/proj/assets/graphs/pcg/loop_body.bgraph",
			source = "assets/graphs/pcg/loop_body.bgraph",
			ref    = "loop_body.bgraph",
			text   = body,
		},
	}

	missing_graph := pcg_cf_test_loop_graph("", 2)
	defer NG.Graph_Free_Storage(&missing_graph)
	missing := pcg_cf_test_eval(&missing_graph)
	defer level_pcg_eval_result_free(&missing, context.allocator)
	testing.expect(t, !missing.ok)
	testing.expect(t, pcg_sub_test_has_diag(&missing, "Graph asset reference"))

	missing_ref := pcg_cf_test_loop_graph("missing.bgraph", 2)
	defer NG.Graph_Free_Storage(&missing_ref)
	absent := pcg_cf_test_eval(&missing_ref, nil, entries)
	defer level_pcg_eval_result_free(&absent, context.allocator)
	testing.expect(t, !absent.ok)
	testing.expect(t, pcg_sub_test_has_diag(&absent, "missing"))

	clamped_graph := pcg_cf_test_loop_graph("loop_body.bgraph", 100)
	defer NG.Graph_Free_Storage(&clamped_graph)
	clamped := pcg_cf_test_eval(&clamped_graph, nil, entries)
	defer level_pcg_eval_result_free(&clamped, context.allocator)
	testing.expect(t, clamped.ok)
	testing.expect_value(t, len(clamped.points), 9 * LEVEL_PCG_LOOP_MAX_ITERATIONS)
	testing.expect(t, pcg_sub_test_has_diag(&clamped, "clamped to"))

	zero_graph := pcg_cf_test_loop_graph("loop_body.bgraph", 0)
	defer NG.Graph_Free_Storage(&zero_graph)
	zero := pcg_cf_test_eval(&zero_graph, nil, entries)
	defer level_pcg_eval_result_free(&zero, context.allocator)
	testing.expect(t, zero.ok)
	testing.expect_value(t, len(zero.points), 0)

	// Nested loops exhaust the shared iteration budget and fail with a diagnostic.
	outer_text := pcg_cf_test_loop_subgraph_text(t, "loop_body.bgraph", 10)
	defer delete(outer_text, context.allocator)
	budget_entries := []LEVEL_PCG_SUBGRAPH_TEXT{
		{
			path   = "C:/proj/assets/graphs/pcg/inner.bgraph",
			source = "assets/graphs/pcg/inner.bgraph",
			ref    = "inner.bgraph",
			text   = outer_text,
		},
		entries[0],
	}
	budget_graph := pcg_cf_test_loop_graph("inner.bgraph", 30)
	defer NG.Graph_Free_Storage(&budget_graph)
	budget := pcg_cf_test_eval(&budget_graph, nil, budget_entries)
	defer level_pcg_eval_result_free(&budget, context.allocator)
	testing.expect(t, !budget.ok, "nested loops exceed the shared iteration budget")
	testing.expect(t, pcg_sub_test_has_diag(&budget, "iteration budget"))
}
