// Script catalog, kind filtering and round-trip tests. The catalog is GUI-free
// so these run on a stack NodeGraph.
package BF_Editor_Level

import "core:testing"
import NG "../../Modules/BF_UI/CalcUI/src/GUI/NodeGraph"

@(private)
test_script_model :: proc() -> NG.Node_Graph {
	graph: NG.Node_Graph
	NG.Graph_Defaults(&graph)
	level_script_graph_register_catalog(&graph)
	_ = NG.Graph_Set_Kind(&graph, LEVEL_SCRIPT_GRAPH_KIND)
	graph.policy.type_compatible = level_script_type_compatible
	graph.policy.allow_cycles = true
	return graph
}

@(private)
test_script_wire :: proc(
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
test_script_catalog_registers_nodes_and_kind :: proc(t: ^testing.T) {
	graph := test_script_model()
	defer NG.Graph_Free_Storage(&graph)

	kind_index := NG.Graph_Find_Kind(&graph, LEVEL_SCRIPT_GRAPH_KIND)
	testing.expect(t, kind_index >= 0, "the Script kind must be registered")
	if kind_index >= 0 {
		kind := &graph.kinds[kind_index]
		testing.expect(t, kind.execution, "the Script kind is an execution kind")
		testing.expect_value(t, len(kind.allowed_nodes), 78)
	}

	for name in ([]string{
		"On Begin Play", "On Tick", "On Event", "On Interact", "Run Once",
		"Branch", "Sequence", "Do Once", "Gate", "Flip Flop", "Multi Gate",
		"For Loop", "While Loop", "Return",
		"Set Variable", "Get Variable", "Variable Input",
		"String Input", "Boolean Input", "Vector3 Input",
		"Add", "Lerp", "Clamp",
		"And", "Select",
		"Make Vector3", "Cross", "Normalize",
		"Log", "Get Transform", "Set Transform", "Spawn Entity", "Destroy Entity",
		"Set Material Parameter",
	}) {
		testing.expectf(t, NG.Graph_Find_Type(&graph, name) >= 0, "%s must be registered", name)
	}
	testing.expect(t, NG.Graph_Kind_Allows_Type(&graph, "Log"), "Script allows its exec nodes")
	testing.expect(t, NG.Graph_Kind_Allows_Type(&graph, "Branch"), "Script allows its flow nodes")
	testing.expect(t, !NG.Graph_Kind_Allows_Type(&graph, "Noise"), "Script filters other catalogs")
	testing.expect(t, test_script_model_exec_wire(t, &graph), "Script permits exec connections")

	branch := NG.Graph_Add_Typed_Node(&graph, "Branch", {0, 0})
	condition := level_graph_port_id(&graph, branch, "Condition", .Input)
	port := NG.Node_Graph_Port_Of(&graph, branch, condition)
	if port == nil {
		testing.fail_now(t, "Branch has no Condition input")
	}
	testing.expect_value(t, port.port_kind, NG.Graph_Port_Kind.Data)
	testing.expect_value(t, port.type, LEVEL_SCRIPT_TYPE_BOOL)
	true_port := level_graph_port_id(&graph, branch, "True", .Output)
	out := NG.Node_Graph_Port_Of(&graph, branch, true_port)
	if out == nil {
		testing.fail_now(t, "Branch has no True output")
	}
	testing.expect_value(t, out.port_kind, NG.Graph_Port_Kind.Exec)

	sequence := NG.Graph_Find_Type(&graph, "Sequence")
	if sequence >= 0 {
		policy := graph.types[sequence].policy
		testing.expect(t, policy.add_outputs, "Sequence grows its exec outputs")
		testing.expect_value(t, policy.max_outputs, i32(8))
	}
	typed := NG.Graph_Find_Type(&graph, "Set Variable")
	if typed >= 0 {
		found_type := false
		for entry in graph.types[typed].config {
			if entry.key != "type" do continue
			found_type = true
			testing.expect_value(t, len(entry.options), len(LEVEL_SCRIPT_TYPES))
		}
		testing.expect(t, found_type, "Set Variable exposes its type config")
	}
}

@(private)
test_script_model_exec_wire :: proc(t: ^testing.T, graph: ^NG.Node_Graph) -> bool {
	entry := NG.Graph_Add_Typed_Node(graph, "On Begin Play", {0, 0})
	log := NG.Graph_Add_Typed_Node(graph, "Log", {200, 0})
	if entry.index == 0 || log.index == 0 do return false
	return test_script_wire(t, graph, entry, "Exec", log, "Exec").index != 0
}

@(test)
test_script_exec_types_rejected_in_dataflow_kind :: proc(t: ^testing.T) {
	graph := test_script_model()
	defer NG.Graph_Free_Storage(&graph)

	_ = NG.Graph_Register_Kind(&graph, NG.Graph_Kind_Desc {
		name        = "Dataflow",
		description = "Test dataflow kind",
		execution   = false,
	})
	testing.expect(t, NG.Graph_Set_Kind(&graph, "Dataflow"), "select the dataflow kind")
	testing.expect(t, !NG.Graph_Kind_Allows_Type(&graph, "Log"), "dataflow rejects exec types")
	testing.expect(t, !NG.Graph_Kind_Allows_Type(&graph, "On Begin Play"), "dataflow rejects entry nodes")
	testing.expect(t, NG.Graph_Kind_Allows_Type(&graph, "Add"), "dataflow allows pure data nodes")

	exec_node := NG.Graph_Add_Typed_Node(&graph, "Log", {0, 0})
	testing.expect_value(t, exec_node.index, u32(0))
	data_node := NG.Graph_Add_Typed_Node(&graph, "Add", {0, 0})
	testing.expect(t, data_node.index != 0, "pure data node can be created")
}

@(test)
test_script_graph_round_trip_preserves_types_config_wires :: proc(t: ^testing.T) {
	graph := test_script_model()
	defer NG.Graph_Free_Storage(&graph)

	entry := NG.Graph_Add_Typed_Node(&graph, "On Begin Play", {0, 0})
	branch := NG.Graph_Add_Typed_Node(&graph, "Branch", {200, 0})
	log := NG.Graph_Add_Typed_Node(&graph, "Log", {420, 0})
	condition := NG.Graph_Add_Typed_Node(&graph, "Boolean Input", {0, 160})
	set_var := NG.Graph_Add_Typed_Node(&graph, "Set Variable", {420, 160})
	NG.Graph_Set_Config_Value(&graph, condition, "value", NG.Graph_Value(true))
	NG.Graph_Set_Config_Value(&graph, set_var, "name", NG.Graph_Value("counter"))
	NG.Graph_Set_Config_Value(&graph, set_var, "type", NG.Graph_Value(LEVEL_SCRIPT_TYPE_INT))

	testing.expect(t, test_script_wire(t, &graph, entry, "Exec", branch, "Exec").index != 0, "exec wire")
	testing.expect(t, test_script_wire(t, &graph, condition, "Value", branch, "Condition").index != 0, "data wire")
	testing.expect(t, test_script_wire(t, &graph, branch, "True", log, "Exec").index != 0, "branch wire")
	testing.expect(t, test_script_wire(t, &graph, branch, "False", set_var, "Exec").index != 0, "false wire")

	text := NG.Graph_Save(&graph, true)
	defer delete(text)
	loaded := test_script_model()
	defer NG.Graph_Free_Storage(&loaded)
	testing.expect(t, NG.Graph_Load_Into(&loaded, text, true), "the saved text should load")
	testing.expect_value(t, NG.Graph_Kind_Name(&loaded), LEVEL_SCRIPT_GRAPH_KIND)

	live_nodes := 0
	live_wires := 0
	for node in loaded.nodes do if node.alive do live_nodes += 1
	for wire in loaded.wires do if wire.alive {
		live_wires += 1
		from := NG.Node_Graph_Port_Of(&loaded, wire.from_node, wire.from_port)
		to := NG.Node_Graph_Port_Of(&loaded, wire.to_node, wire.to_port)
		testing.expect(t, from != nil && to != nil, "the wire endpoints exist")
		if from != nil && to != nil {
			testing.expect_value(t, from.port_kind, to.port_kind)
			testing.expect_value(t, from.type, to.type)
		}
	}
	testing.expect_value(t, live_nodes, 5)
	testing.expect_value(t, live_wires, 4)

	for &node in loaded.nodes {
		if !node.alive || node.type_name != "Boolean Input" do continue
		value, found := NG.Graph_Get_Config_Value(&loaded, node.id, "value")
		testing.expect(t, found, "Boolean Input keeps its value")
		if found {
			flag, ok := value.(bool)
			testing.expect(t, ok && flag, "Boolean Input value is true")
		}
	}
	for &node in loaded.nodes {
		if !node.alive || node.type_name != "Set Variable" do continue
		name, name_found := NG.Graph_Get_Config_Value(&loaded, node.id, "name")
		type_value, type_found := NG.Graph_Get_Config_Value(&loaded, node.id, "type")
		testing.expect(t, name_found && type_found, "Set Variable keeps its config")
		if name_found {
			text_name, ok := name.(string)
			testing.expect(t, ok && text_name == "counter", "Set Variable keeps its name")
		}
		if type_found {
			text_type, ok := type_value.(string)
			testing.expect(t, ok && text_type == LEVEL_SCRIPT_TYPE_INT, "Set Variable keeps its type")
		}
	}

	extra := NG.Graph_Add_Typed_Node(&loaded, "On Tick", {0, 320})
	testing.expect(t, extra.index != 0, "the catalog survives a load")
}
