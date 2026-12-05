// Engine/src/Extensions/BF_Editor_Level/tests_tools.odin
//
// The tool descriptors that the panel and the graphs expose: which terrain mesh
// methods can build, and what the terrain material catalog registers. These are
// GUI-free so they need no editor UI.
package BF_Editor_Level

import "core:testing"
import NG "../../Modules/BF_UI/CalcUI/src/GUI/NodeGraph"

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
