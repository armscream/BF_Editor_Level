// Engine/src/Extensions/BF_Editor_Level/tests_components.odin
//
// A vector pin splits into scalar channel pins so a wire can take RGBA.R
// directly. These tests cover the materialised pins, their labels and their
// round trip through the graph text format.
package BF_Editor_Level

import "core:testing"
import NG "../../Modules/BF_UI/CalcUI/src/GUI/NodeGraph"

@(private)
test_component_model :: proc() -> NG.Node_Graph {
	model: NG.Node_Graph
	NG.Graph_Defaults(&model)
	level_material_graph_register_catalog(&model)
	return model
}

@(private)
test_component_port :: proc(model: ^NG.Node_Graph, node: NG.Graph_Node_ID, name: string) -> ^NG.Graph_Port {
	ptr := NG.Node_Graph_Node_Of(model, node)
	if ptr == nil do return nil
	for &port in ptr.ports {
		if port.alive && port.name == name do return &port
	}
	return nil
}

@(test)
test_material_pins_split_into_components :: proc(t: ^testing.T) {
	model := test_component_model()
	defer level_material_test_clear(&model)

	node := NG.Graph_Add_Typed_Node(&model, "Texture Sampler", {0, 0})
	testing.expect(t, node.index != 0, "the sampler node should exist")

	group := test_component_port(&model, node, "RGBA")
	testing.expect(t, group != nil, "the sampler outputs RGBA")
	if group == nil do return
	testing.expect_value(t, group.type, LEVEL_MATERIAL_VEC4)
	testing.expect_value(t, group.component_of.index, u32(0))

	for name, i in ([]string{"R", "G", "B", "A"}) {
		child := test_component_port(&model, node, name)
		testing.expectf(t, child != nil, "the sampler exposes %s", name)
		if child == nil do continue
		testing.expect_value(t, child.type, LEVEL_MATERIAL_FLOAT)
		testing.expect(t, child.component_of == group.id, "the channel belongs to RGBA")
		testing.expect_value(t, child.component, i32(i))
		testing.expect_value(t, NG.Graph_Port_Label(&model, node, child.id), name)
		// The channel keeps its own wire colour, so an RGBA wire reads apart.
		testing.expect_value(t, child.colour, LEVEL_MATERIAL_CHANNEL_COLOURS[i])
	}
}

@(test)
test_material_pbr_pins_keep_semantic_colours :: proc(t: ^testing.T) {
	model := test_component_model()
	defer level_material_test_clear(&model)

	out := NG.Graph_Add_Typed_Node(&model, LEVEL_MATERIAL_PBR_OUTPUT, {0, 0})
	normal := test_component_port(&model, out, "Normal Tangent")
	testing.expect(t, normal != nil, "the output takes Normal Tangent")
	if normal != nil do testing.expect_value(t, normal.colour, LEVEL_MATERIAL_NORMAL_COLOUR)
	specular := test_component_port(&model, out, "Specular")
	testing.expect(t, specular != nil, "the output takes Specular")
	if specular != nil do testing.expect_value(t, specular.colour, LEVEL_MATERIAL_SPECULAR_COLOUR)
	roughness := test_component_port(&model, out, "Roughness")
	testing.expect(t, roughness != nil, "the output takes Roughness")
	if roughness != nil do testing.expect_value(t, roughness.colour, LEVEL_MATERIAL_ROUGHNESS_COLOUR)
}

@(test)
test_material_components_round_trip :: proc(t: ^testing.T) {
	model := test_component_model()
	defer level_material_test_clear(&model)

	node := NG.Graph_Add_Typed_Node(&model, "Texture Sampler", {0, 0})
	group := test_component_port(&model, node, "RGBA")
	testing.expect(t, group != nil, "the sampler outputs RGBA")
	if group == nil do return

	text := NG.Graph_Save(&model, true)
	defer delete(text)
	loaded := test_component_model()
	defer level_material_test_clear(&loaded)
	testing.expect(t, NG.Graph_Load_Into(&loaded, text, true), "the saved text should load")

	ptr := NG.Node_Graph_Node_Of(&loaded, node)
	testing.expect(t, ptr != nil, "the sampler node should load")
	if ptr == nil do return

	parent: NG.Graph_Port_ID
	for &port in ptr.ports {
		if port.alive && port.name == "RGBA" do parent = port.id
	}
	testing.expect(t, parent.index != 0, "the vector pin should load")
	child := test_component_port(&loaded, node, "A")
	testing.expect(t, child != nil, "the A channel should load")
	if child == nil do return
	testing.expect(t, child.component_of == parent, "the loaded channel keeps its parent")
	testing.expect_value(t, child.component, i32(3))
}

@(test)
test_material_component_wires_to_scalar_input :: proc(t: ^testing.T) {
	model := test_component_model()
	defer level_material_test_clear(&model)
	model.policy.type_compatible = level_material_type_compatible

	sampler := NG.Graph_Add_Typed_Node(&model, "Texture Sampler", {0, 0})
	multiply := NG.Graph_Add_Typed_Node(&model, "Multiply", {200, 0})
	red := test_component_port(&model, sampler, "R")
	testing.expect(t, red != nil, "the sampler exposes R")
	if red == nil do return
	a := test_component_port(&model, multiply, "A")
	testing.expect(t, a != nil, "Multiply takes A")
	if a == nil do return

	wire := NG.Graph_Connect(&model, sampler, red.id, multiply, a.id, {})
	testing.expect(t, wire.index != 0, "R connects to a scalar input")
}
