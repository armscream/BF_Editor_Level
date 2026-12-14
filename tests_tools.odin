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
}

@(test)
test_material_catalog_registers_variation_and_noise :: proc(t: ^testing.T) {
	model: NG.Node_Graph
	level_material_graph_register_catalog(&model)
	defer level_material_test_clear(&model)

	variation := NG.Graph_Find_Type(&model, LEVEL_MATERIAL_VARIATION_TYPE)
	testing.expect(t, variation >= 0, "Texture Variation must be registered")
	if variation >= 0 {
		algorithm_index := level_material_config_index(
			model.types[variation].config[:], LEVEL_MATERIAL_VARIATION_KEY,
		)
		testing.expect(t, algorithm_index >= 0, "the variation has an algorithm config")
		if algorithm_index >= 0 {
			entry := model.types[variation].config[algorithm_index]
			// The drop-down options come from the registered type.
			testing.expect_value(t, len(entry.options), len(LEVEL_MATERIAL_VARIATION_ALGORITHMS))
			if v, ok := entry.value.(string); ok {
				found := false
				for option in entry.options do if option == v do found = true
				testing.expect(t, found, "the default algorithm is one of the options")
			}
		}
	}

	testing.expect(t, NG.Graph_Find_Type(&model, "Noise") >= 0, "Noise must be registered")
	testing.expect(t, NG.Graph_Find_Type(&model, "Normal Map") >= 0, "Normal Map must be registered")
	for name in ([]string{"Subtract", "Divide", "Power", "Min", "Max", "Abs", "Fract"}) {
		testing.expectf(t, NG.Graph_Find_Type(&model, name) >= 0, "%s must be registered", name)
	}
	for name in ([]string{"Height Blend", "Triplanar Texture", "Distance Fade", "Curvature", "Multiply Colour", "Splat Map"}) {
		testing.expectf(t, NG.Graph_Find_Type(&model, name) >= 0, "%s must be registered", name)
	}
}

@(test)
test_material_catalog_registers_variation_grid :: proc(t: ^testing.T) {
	model: NG.Node_Graph
	level_material_graph_register_catalog(&model)
	defer level_material_test_clear(&model)

	variation := NG.Graph_Find_Type(&model, LEVEL_MATERIAL_VARIATION_TYPE)
	testing.expect(t, variation >= 0, "Texture Variation must be registered")
	if variation >= 0 {
		index := level_material_config_index(
			model.types[variation].config[:], LEVEL_MATERIAL_VARIATION_GRID_KEY,
		)
		testing.expect(t, index >= 0, "the variation exposes a grid mode")
		if index >= 0 {
			entry := model.types[variation].config[index]
			testing.expect_value(t, len(entry.options), len(LEVEL_MATERIAL_VARIATION_GRIDS))
			if v, ok := entry.value.(string); ok {
				found := false
				for option in entry.options do if option == v do found = true
				testing.expect(t, found, "the default grid is one of the options")
			}
		}
	}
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
		testing.expect(t, outputs["RGB"], "the sampler outputs RGB")
		testing.expect(t, outputs["A"], "the sampler outputs A")
		testing.expect(t, !outputs["RGBA"], "the sampler has no RGBA pin")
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
		testing.expect(
			t, level_material_config_index(model.types[terrain].config[:], LEVEL_MATERIAL_POM_DEPTH_KEY) >= 0,
			"the terrain output can set the POM depth",
		)
		testing.expect(
			t, level_material_config_index(model.types[terrain].config[:], LEVEL_MATERIAL_TRIPLANAR_KEY) >= 0,
			"the terrain output can switch triplanar projection",
		)
		testing.expect(
			t, level_material_config_index(model.types[terrain].config[:], LEVEL_MATERIAL_ALPHA_CUTOFF_KEY) >= 0,
			"the terrain output can set the alpha cutoff",
		)
	}
	if pbr >= 0 {
		testing.expect(
			t, level_material_config_index(model.types[pbr].config[:], LEVEL_MATERIAL_TRIPLANAR_KEY) >= 0,
			"the PBR output can switch triplanar projection",
		)
		testing.expect(
			t, level_material_config_index(model.types[pbr].config[:], LEVEL_MATERIAL_ALPHA_CUTOFF_KEY) >= 0,
			"the PBR output can set the alpha cutoff",
		)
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
		testing.expect(t, outputs["Layer 1"], "the splat sampler exposes a material layer pin")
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

@(test)
test_material_features_follow_connected_topology :: proc(t: ^testing.T) {
	model: NG.Node_Graph
	level_material_graph_register_catalog(&model)
	defer level_material_test_clear(&model)

	out := NG.Graph_Add_Typed_Node(&model, LEVEL_MATERIAL_GRAPH_OUTPUT, {0, 0})

	b: shader_graph.Builder
	shader_graph.builder_init(&b)
	defer shader_graph.builder_destroy(&b)

	plain, plain_ok := level_material_graph_to_ir(&model, &b)
	if !plain_ok || plain == nil {
		testing.fail_now(t, "the bare output should lower")
	}
	testing.expect_value(t, card(plain.features), 0)

	// A connected normal input is a topology bit; an unconnected emissive pin is
	// not, even though it lowers through its pin default.
	world := NG.Graph_Add_Typed_Node(&model, "World Position", {0, 200})
	value := level_graph_port_id(&model, world, "Position", .Output)
	normal := level_graph_port_id(&model, out, "Normal Tangent", .Input)
	_ = NG.Graph_Connect(&model, world, value, out, normal, {})

	b2: shader_graph.Builder
	shader_graph.builder_init(&b2)
	defer shader_graph.builder_destroy(&b2)
	normal_mat, normal_ok := level_material_graph_to_ir(&model, &b2)
	if !normal_ok || normal_mat == nil {
		testing.fail_now(t, "the normal-mapped graph should lower")
	}
	testing.expect(t, .Normal_Map in normal_mat.features, "a wired normal input is keyed")
	testing.expect(t, .Emissive not_in normal_mat.features, "an unwired pin is not keyed")

	// A splat node keys the variant even before it contributes a value.
	_ = NG.Graph_Add_Typed_Node(&model, "Splat Map", {0, 400})
	b3: shader_graph.Builder
	shader_graph.builder_init(&b3)
	defer shader_graph.builder_destroy(&b3)
	splat_mat, splat_ok := level_material_graph_to_ir(&model, &b3)
	if !splat_ok || splat_mat == nil {
		testing.fail_now(t, "the splat graph should lower")
	}
	testing.expect(t, .Splat in splat_mat.features, "a splat node is keyed")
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

// Regression: the sculpt ray must unproject relative to the 3D viewport cell. Using
// the whole window silently offsets the brush whenever docked panels shrink or move
// the cell. The cell centre is NDC (0,0); the corners are +/-1.
@(test)
test_viewport_ndc_uses_viewport_cell :: proc(t: ^testing.T) {
	cell := [4]f32{100, 50, 400, 200}

	center := level_viewport_ndc(cell[0] + cell[2] * 0.5, cell[1] + cell[3] * 0.5, cell)
	testing.expect(t, abs(center.x) < 1e-6 && abs(center.y) < 1e-6, "cell centre is NDC origin")

	top_left := level_viewport_ndc(cell[0], cell[1], cell)
	testing.expect(t, abs(top_left.x + 1) < 1e-6 && abs(top_left.y - 1) < 1e-6, "top-left is (-1, 1)")

	bottom_right := level_viewport_ndc(cell[0] + cell[2], cell[1] + cell[3], cell)
	testing.expect(t, abs(bottom_right.x - 1) < 1e-6 && abs(bottom_right.y + 1) < 1e-6, "bottom-right is (1, -1)")
}
