// Engine/src/Extensions/BF_Editor_Level/tests_tools.odin
//
// The tool descriptors that the panel and the graphs expose: which terrain mesh
// methods can build, and what the terrain material catalog registers. These are
// GUI-free so they need no editor UI.
package BF_Editor_Level

import "core:testing"
import NG "../../Modules/BF_UI/CalcUI/src/GUI/NodeGraph"
import shader_graph "../../Shared/Shader_Graph"

@(test)
test_terrain_methods_have_one_implemented :: proc(t: ^testing.T) {
	implemented := 0
	for desc in LEVEL_TERRAIN_METHODS {
		if desc.implemented do implemented += 1
	}
	testing.expect_value(t, implemented, 1)
	testing.expect(t, LEVEL_TERRAIN_METHODS[0].implemented, "the default method builds")
	testing.expect_value(t, LEVEL_TERRAIN_METHODS[0].method, LEVEL_TERRAIN_METHOD.Default)
}

@(test)
test_terrain_method_implemented_helper :: proc(t: ^testing.T) {
	testing.expect(t, level_terrain_method_implemented(.Default))
	testing.expect(t, !level_terrain_method_implemented(.RTIN))
	testing.expect(t, !level_terrain_method_implemented(.Voxel))
}

@(test)
test_material_catalog_has_terrain_sinks_and_switches :: proc(t: ^testing.T) {
	model: NG.Node_Graph
	level_material_graph_register_catalog(&model)
	defer level_material_test_clear(&model)

	sampler := NG.Graph_Find_Type(&model, "Texture Sampler")
	testing.expect(t, sampler >= 0, "Texture Sampler must be registered")
	if sampler >= 0 {
		keys := make(map[string]bool)
		defer delete(keys)
		for entry in model.types[sampler].config {
			keys[entry.key] = true
		}
		testing.expect(
			t, !keys["atlas"],
			"atlas is a graph-level action, not a per-sampler switch",
		)
		testing.expect(t, !keys["uv_scale"], "UV scale is an input, not a config")
		testing.expect(t, keys["virtual"], "the sampler exposes the virtual switch")
		testing.expect(t, keys[LEVEL_MATERIAL_TEXTURE_KEY], "the sampler exposes its texture")
		testing.expect(t, !keys["path"], "the texture keeps the display key, not the old path")

		inputs := level_material_port_names(model.types[sampler].inputs[:])
		defer delete(inputs)
		outputs := level_material_port_names(model.types[sampler].outputs[:])
		defer delete(outputs)
		for want in ([]string{"UV", "Scale"}) {
			testing.expectf(t, inputs[want], "sampler input %s", want)
		}
		testing.expect(t, outputs["RGBA"], "the sampler outputs RGBA")
	}

	terrain := NG.Graph_Find_Type(&model, LEVEL_MATERIAL_GRAPH_OUTPUT)
	pbr := NG.Graph_Find_Type(&model, LEVEL_MATERIAL_PBR_OUTPUT)
	testing.expect(t, terrain >= 0, "the terrain material output must be registered")
	testing.expect(t, pbr >= 0, "a regular PBR output must be registered")
	if terrain >= 0 {
		inputs := level_material_port_names(model.types[terrain].inputs[:])
		defer delete(inputs)
		for want in ([]string{
			"Base Colour", "Metallic", "AO", "Normal Tangent", "Specular",
			"Roughness", "Anisotropy", "POM/SPOM", "Emissive Colour",
			"Opacity", "Opacity Mask",
		}) {
			testing.expectf(t, inputs[want], "output input %s", want)
		}
		testing.expect_value(t, len(model.types[terrain].outputs), 0)

		spom_index := level_material_config_index(model.types[terrain].config[:], "spom")
		testing.expect(t, spom_index >= 0, "the terrain output has the POM/SPOM switch")
		if spom_index >= 0 {
			entry := model.types[terrain].config[spom_index]
			testing.expect(t, entry.read_only, "terrain SPOM is read-only")
			if v, ok := entry.value.(bool); ok {
				testing.expect(t, !v, "the terrain output is locked to POM")
			}
		}
	}
}

@(private)
level_material_test_clear :: proc(model: ^NG.Node_Graph) {
	NG.Graph_Free_Storage(model)
}

@(test)
test_material_catalog_has_splat_and_terrain_inputs :: proc(t: ^testing.T) {
	model: NG.Node_Graph
	level_material_graph_register_catalog(&model)
	defer level_material_test_clear(&model)

	splat := NG.Graph_Find_Type(&model, "Splat Map")
	testing.expect(t, splat >= 0, "the editor-only splat sampler must be registered")
	if splat >= 0 {
		inputs := level_material_port_names(model.types[splat].inputs[:])
		defer delete(inputs)
		outputs := level_material_port_names(model.types[splat].outputs[:])
		defer delete(outputs)
		for want in ([]string{"UV", "Scale"}) {
			testing.expectf(t, inputs[want], "splat input %s", want)
		}
		testing.expect(t, outputs["RGBA"], "the splat sampler outputs four masks")
	}

	height := NG.Graph_Find_Type(&model, "Terrain Height")
	slope := NG.Graph_Find_Type(&model, "Terrain Slope")
	blend := NG.Graph_Find_Type(&model, "Blend")
	testing.expect(t, height >= 0, "the graph exposes terrain height")
	testing.expect(t, slope >= 0, "the graph exposes terrain slope")
	testing.expect(t, blend >= 0, "a mask blend exists")
}

@(test)
test_material_unconnected_output_uses_pin_default :: proc(t: ^testing.T) {
	model: NG.Node_Graph
	level_material_graph_register_catalog(&model)
	defer level_material_test_clear(&model)

	out := NG.Graph_Add_Typed_Node(&model, LEVEL_MATERIAL_GRAPH_OUTPUT, {0, 0})
	rough := level_graph_port_id(&model, out, "Roughness", .Input)
	port := NG.Node_Graph_Port_Of(&model, out, rough)
	if port == nil {
		testing.fail_now(t, "the output must have a Roughness input")
	}
	// A pin with no wire is the whole-material constant the node shows.
	port.default_value = NG.Graph_Value(f32(0.5))

	b: shader_graph.Builder
	shader_graph.builder_init(&b)
	defer shader_graph.builder_destroy(&b)
	mat, ok := level_material_graph_to_ir(&model, &b)
	if !ok || mat == nil || mat.surface.roughness == nil {
		testing.fail_now(t, "the graph should lower to a material")
	}
	testing.expect_value(t, mat.surface.roughness.op, shader_graph.Op.F32)
	testing.expect_value(t, mat.surface.roughness.f[0], f32(0.5))
}

@(private)
level_material_port_names :: proc(ports: []NG.Graph_Port_Desc) -> map[string]bool {
	names := make(map[string]bool)
	for port in ports do names[port.name] = true
	return names
}

@(private)
level_material_config_index :: proc(entries: []NG.Graph_Config_Entry, key: string) -> int {
	for entry, index in entries {
		if entry.key == key do return index
	}
	return -1
}
