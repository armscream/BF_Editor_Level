// Engine/src/Extensions/BF_Editor_Level/tests_graph.odin
//
// The terrain graph evaluator is a pure model walk: it needs no GUI and no
// document. These tests build a stack NodeGraph with the real catalog, connect
// nodes, and check sampling, clamping and the acyclic connection policy.
package BF_Editor_Level

import "core:testing"
import NG "../../Modules/BF_UI/CalcUI/src/GUI/NodeGraph"

@(private)
test_graph_model :: proc() -> NG.Node_Graph {
	graph: NG.Node_Graph
	NG.Graph_Defaults(&graph)
	level_graph_register_catalog(&graph)
	_ = NG.Graph_Set_Kind(&graph, LEVEL_GRAPH_KIND)
	graph.policy.allow_cycles = false
	graph.policy.type_compatible = level_graph_type_compatible
	return graph
}

@(private)
test_graph_wire :: proc(
	t: ^testing.T,
	graph: ^NG.Node_Graph,
	from_node: NG.Graph_Node_ID,
	from_name: string,
	to_node: NG.Graph_Node_ID,
	to_name: string,
) -> NG.Graph_Wire_ID {
	from := level_graph_port_id(graph, from_node, from_name, .Output)
	to := level_graph_port_id(graph, to_node, to_name, .Input)
	if from.index == 0 || to.index == 0 {
		testing.fail_now(t, "the node type is missing a port")
	}
	return NG.Graph_Connect(graph, from_node, from, to_node, to, {})
}

@(test)
test_graph_constant_is_deterministic :: proc(t: ^testing.T) {
	graph := test_graph_model()
	defer NG.Graph_Free_Storage(&graph)

	source := NG.Graph_Add_Typed_Node(&graph, "Constant", {0, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_GRAPH_OUTPUT_TYPE, {200, 0})
	NG.Graph_Set_Config_Value(&graph, source, "value", NG.Graph_Value(f32(0.25)))
	testing.expect(t, test_graph_wire(t, &graph, source, "Value", output, "Height").index != 0, "connect")

	a, a_ok := level_graph_sample(&graph, 0, 0, 0, 0)
	b, b_ok := level_graph_sample(&graph, 1, 1, 10, 10)
	testing.expect(t, a_ok && b_ok, "the graph should evaluate")
	testing.expect_value(t, a, f32(0.25))
	testing.expect_value(t, b, f32(0.25))
}

@(test)
test_graph_clamps_out_of_range :: proc(t: ^testing.T) {
	graph := test_graph_model()
	defer NG.Graph_Free_Storage(&graph)

	source := NG.Graph_Add_Typed_Node(&graph, "Constant", {0, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_GRAPH_OUTPUT_TYPE, {200, 0})
	NG.Graph_Set_Config_Value(&graph, source, "value", NG.Graph_Value(f32(5)))
	testing.expect(t, test_graph_wire(t, &graph, source, "Value", output, "Height").index != 0, "connect")

	height, ok := level_graph_sample(&graph, 0, 0, 0, 0)
	testing.expect(t, ok, "the graph should evaluate")
	testing.expect_value(t, height, f32(1))
}

@(test)
test_graph_empty_has_no_output :: proc(t: ^testing.T) {
	graph := test_graph_model()
	defer NG.Graph_Free_Storage(&graph)

	_, ok := level_graph_sample(&graph, 0, 0, 0, 0)
	testing.expect(t, !ok, "a graph without a Terrain Output must not sample")
}

@(test)
test_graph_rejects_cycles :: proc(t: ^testing.T) {
	graph := test_graph_model()
	defer NG.Graph_Free_Storage(&graph)

	a := NG.Graph_Add_Typed_Node(&graph, "Add", {0, 0})
	b := NG.Graph_Add_Typed_Node(&graph, "Add", {200, 0})
	testing.expect(t, test_graph_wire(t, &graph, a, "Result", b, "A").index != 0, "first wire")
	cyclic := test_graph_wire(t, &graph, b, "Result", a, "A")
	testing.expect_value(t, cyclic.index, u32(0))
}

@(test)
test_graph_noise_stays_in_range :: proc(t: ^testing.T) {
	graph := test_graph_model()
	defer NG.Graph_Free_Storage(&graph)

	noise := NG.Graph_Add_Typed_Node(&graph, "Noise", {0, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_GRAPH_OUTPUT_TYPE, {200, 0})
	testing.expect(t, test_graph_wire(t, &graph, noise, "Value", output, "Height").index != 0, "connect")

	for i in 0 ..< 64 {
		x := f32(i) * 0.37
		height, ok := level_graph_sample(&graph, 0, 0, x, x * 0.5)
		testing.expectf(t, ok, "sample %d should evaluate", i)
		testing.expectf(
			t, height >= 0 && height <= 1,
			"sample %d is %f, outside 0..1", i, height,
		)
	}
}

@(test)
test_graph_round_trip :: proc(t: ^testing.T) {
	graph := test_graph_model()
	defer NG.Graph_Free_Storage(&graph)

	source := NG.Graph_Add_Typed_Node(&graph, "Constant", {0, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_GRAPH_OUTPUT_TYPE, {200, 0})
	NG.Graph_Set_Config_Value(&graph, source, "value", NG.Graph_Value(f32(0.4)))
	testing.expect(t, test_graph_wire(t, &graph, source, "Value", output, "Height").index != 0, "connect")

	text := NG.Graph_Save(&graph, true)
	defer delete(text)
	loaded := test_graph_model()
	defer NG.Graph_Free_Storage(&loaded)
	testing.expect(t, NG.Graph_Load_Into(&loaded, text, true), "the saved text should load")

	height, ok := level_graph_sample(&loaded, 0, 0, 0, 0)
	testing.expect(t, ok, "the loaded graph should evaluate")
	testing.expect_value(t, height, f32(0.4))
}

@(test)
test_graph_snapshot_isolated_from_live_model :: proc(t: ^testing.T) {
	graph := test_graph_model()
	defer NG.Graph_Free_Storage(&graph)

	source := NG.Graph_Add_Typed_Node(&graph, "Constant", {0, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_GRAPH_OUTPUT_TYPE, {200, 0})
	NG.Graph_Set_Config_Value(&graph, source, "value", NG.Graph_Value(f32(0.25)))
	testing.expect(t, test_graph_wire(t, &graph, source, "Value", output, "Height").index != 0, "connect")

	snap, ok := level_tiled_graph_snapshot(&graph)
	testing.expect(t, ok && snap != nil, "snapshot")
	if !ok do return
	defer level_tiled_graph_free(snap)

	// Mutating the live model after the snapshot must not affect the build source.
	NG.Graph_Set_Config_Value(&graph, source, "value", NG.Graph_Value(f32(0.75)))

	height, sampled := level_graph_sample(snap, 0, 0, 0, 0)
	testing.expect(t, sampled, "the snapshot should evaluate")
	testing.expect_value(t, height, f32(0.25))
}
