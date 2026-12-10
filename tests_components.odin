// Engine/src/Extensions/BF_Editor_Level/tests_components.odin
//
// A vector pin splits into scalar channel pins so a wire can take RGBA.R
// directly. These tests cover the materialised pins, their labels and their
// round trip through the graph text format.
package BF_Editor_Level

import "core:strings"
import "core:testing"
import NG "../../Modules/BF_UI/CalcUI/src/GUI/NodeGraph"
import shader_graph "../../Shared/Shader_Graph"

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

// test_output_port disambiguates a named output from a component pin that
// happens to share its label (Split RGBA exposes R as an output, and its RGBA
// input also gets an R component pin; a texture node exposes a real A too).
@(private)
test_output_port :: proc(model: ^NG.Node_Graph, node: NG.Graph_Node_ID, name: string) -> ^NG.Graph_Port {
	ptr := NG.Node_Graph_Node_Of(model, node)
	if ptr == nil do return nil
	for &port in ptr.ports {
		if port.alive && port.direction == .Output && port.component_of.index == 0 && port.name == name {
			return &port
		}
	}
	return nil
}

// test_output_component finds a channel pin of a named vector output.
@(private)
test_output_component :: proc(
	model: ^NG.Node_Graph,
	node: NG.Graph_Node_ID,
	parent_name, component_name: string,
) -> ^NG.Graph_Port {
	parent := test_output_port(model, node, parent_name)
	if parent == nil do return nil
	ptr := NG.Node_Graph_Node_Of(model, node)
	if ptr == nil do return nil
	for &port in ptr.ports {
		if port.alive && port.component_of == parent.id && port.name == component_name {return &port}
	}
	return nil
}

@(test)
test_material_pins_split_into_components :: proc(t: ^testing.T) {
	model := test_component_model()
	defer level_material_test_clear(&model)

	node := NG.Graph_Add_Typed_Node(&model, "Normal Map", {0, 0})
	testing.expect(t, node.index != 0, "the normal map node should exist")

	group := test_component_port(&model, node, "RGBA")
	testing.expect(t, group != nil, "the normal map takes RGBA")
	if group == nil do return
	testing.expect_value(t, group.type, LEVEL_MATERIAL_VEC4)
	testing.expect_value(t, group.component_of.index, u32(0))

	for name, i in ([]string{"R", "G", "B", "A"}) {
		child := test_component_port(&model, node, name)
		testing.expectf(t, child != nil, "the node exposes %s", name)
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

	node := NG.Graph_Add_Typed_Node(&model, "Normal Map", {0, 0})
	group := test_component_port(&model, node, "RGBA")
	testing.expect(t, group != nil, "the normal map takes RGBA")
	if group == nil do return

	text := NG.Graph_Save(&model, true)
	defer delete(text)
	loaded := test_component_model()
	defer level_material_test_clear(&loaded)
	testing.expect(t, NG.Graph_Load_Into(&loaded, text, true), "the saved text should load")

	ptr := NG.Node_Graph_Node_Of(&loaded, node)
	testing.expect(t, ptr != nil, "the node should load")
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

	source := NG.Graph_Add_Typed_Node(&model, LEVEL_MATERIAL_VARIATION_TYPE, {0, 0})
	multiply := NG.Graph_Add_Typed_Node(&model, "Multiply", {200, 0})
	red := test_component_port(&model, source, "R")
	testing.expect(t, red != nil, "the variation exposes R")
	if red == nil do return
	a := test_component_port(&model, multiply, "A")
	testing.expect(t, a != nil, "Multiply takes A")
	if a == nil do return

	wire := NG.Graph_Connect(&model, source, red.id, multiply, a.id, {})
	testing.expect(t, wire.index != 0, "R connects to a scalar input")
}

// A texture wired into the output's Base Colour X/Y/Z sub-ports (the graph
// editor's split-channel idiom) must reach the lowered base colour instead of
// falling back to the default grey. Regression for the terrain material that
// logged "applied" but kept the prototype look.
@(test)
test_terrain_graph_component_wired_texture_reaches_base_colour :: proc(t: ^testing.T) {
	model := test_component_model()
	defer level_material_test_clear(&model)
	model.policy.type_compatible = level_material_type_compatible

	sampler := NG.Graph_Add_Typed_Node(&model, "Texture Sampler", {0, 0})
	NG.Graph_Set_Config_Value(
		&model, sampler, LEVEL_MATERIAL_TEXTURE_KEY, NG.Graph_Value("textures/test.btex"),
	)
	out := NG.Graph_Add_Typed_Node(&model, LEVEL_MATERIAL_GRAPH_OUTPUT, {300, 0})

	base := test_component_port(&model, out, "Base Colour")
	testing.expect(t, base != nil, "the output has Base Colour")
	if base == nil do return
	dst_names := [3]string{"X", "Y", "Z"}
	src_names := [3]string{"X", "Y", "Z"}
	for dst_name, ch in dst_names {
		dst := test_component_port(&model, out, dst_name)
		testing.expectf(t, dst != nil, "Base Colour exposes %s", dst_name)
		if dst == nil do continue
		src_name := src_names[ch]
		src := test_output_component(&model, sampler, "RGB", src_name)
		testing.expectf(t, src != nil, "the sampler RGB exposes %s", src_name)
		if src == nil do continue
		wire := NG.Graph_Connect(&model, sampler, src.id, out, dst.id, {})
		testing.expectf(t, wire.index != 0, "wire %s -> %s", src_name, dst_name)
	}

	b: shader_graph.Builder
	shader_graph.builder_init(&b)
	defer shader_graph.builder_destroy(&b)

	mat, ok := level_material_graph_to_ir(&model, &b)
	testing.expect(t, ok, "the component-wired graph lowers")
	testing.expect(t, mat != nil, "the graph lowers to a material")
	if mat == nil do return
	testing.expect(t, mat.surface.base_colour != nil, "base colour lowered from the texture")
	// POM is not wired, so the lowering must not emit the height march.
	testing.expect(t, mat.surface.pom == nil, "an unconnected POM must stay off")

	// Echo the real apply path: resolve every sampler so the emitter uses the
	// renderer's bindless arrays.
	for &s in mat.samplers do s.bindless = 1
	glsl := shader_graph.emit_terrain_fragment(mat, context.allocator)
	defer delete(glsl, context.allocator)

	testing.expect(
		t, strings.contains(glsl, "bf_base = vec3("),
		"base colour should be composed from the texture:\n%s", glsl,
	)
	testing.expect(
		t, strings.contains(glsl, "bf_texture("),
		"the texture should sample through the bindless array:\n%s", glsl,
	)
}

// Texture Variation is an inline modifier: it takes the upstream sampler's RGBA
// and re-samples that same texture with the algorithm. Both outputs must reuse
// the upstream sampler slot, and normals take the rotation-corrected variant.
@(test)
test_texture_variation_plumbs_the_sampler_through :: proc(t: ^testing.T) {
model := test_component_model()
defer level_material_test_clear(&model)
model.policy.type_compatible = level_material_type_compatible

sampler := NG.Graph_Add_Typed_Node(&model, "Texture Sampler", {0, 0})
NG.Graph_Set_Config_Value(
	&model, sampler, LEVEL_MATERIAL_TEXTURE_KEY, NG.Graph_Value("textures/rock.btex"),
)
variation := NG.Graph_Add_Typed_Node(&model, LEVEL_MATERIAL_VARIATION_TYPE, {200, 0})
split := NG.Graph_Add_Typed_Node(&model, "Split RGBA", {400, 0})
out := NG.Graph_Add_Typed_Node(&model, LEVEL_MATERIAL_GRAPH_OUTPUT, {600, 0})

	sampler_rgb := test_output_port(&model, sampler, "RGB")
	variation_texture := test_component_port(&model, variation, "Texture")
	testing.expect(t, sampler_rgb != nil && variation_texture != nil)
	if sampler_rgb == nil || variation_texture == nil do return
	testing.expect_value(t, NG.Graph_Connect(&model, sampler, sampler_rgb.id, variation, variation_texture.id, {}).index != 0, true)

	variation_rgba := test_component_port(&model, variation, "RGBA")
	split_rgba := test_component_port(&model, split, "RGBA")
	testing.expect(t, variation_rgba != nil && split_rgba != nil)
	if variation_rgba != nil && split_rgba != nil {
		testing.expect_value(t, NG.Graph_Connect(&model, variation, variation_rgba.id, split, split_rgba.id, {}).index != 0, true)
	}
	split_r := test_output_port(&model, split, "R")
	roughness := test_component_port(&model, out, "Roughness")
	testing.expect(t, split_r != nil && roughness != nil)
	if split_r != nil && roughness != nil {
		testing.expect_value(t, NG.Graph_Connect(&model, split, split_r.id, out, roughness.id, {}).index != 0, true)
	}
	variation_normal := test_component_port(&model, variation, "Normal")
	normal_tangent := test_component_port(&model, out, "Normal Tangent")
	if variation_normal != nil && normal_tangent != nil {
		NG.Graph_Connect(&model, variation, variation_normal.id, out, normal_tangent.id, {})
	}

b: shader_graph.Builder
shader_graph.builder_init(&b)
defer shader_graph.builder_destroy(&b)

mat, ok := level_material_graph_to_ir(&model, &b)
testing.expect(t, ok, "the variation graph lowers")
if mat == nil do return
// Both outputs re-sample the upstream sampler: one bindless slot.
testing.expect_value(t, len(mat.samplers), 1)

testing.expect(t, mat.surface.roughness != nil)
if mat.surface.roughness != nil {
	testing.expect_value(t, mat.surface.roughness.op, shader_graph.Op.Split)
	if mat.surface.roughness.a != nil {
		testing.expect_value(t, mat.surface.roughness.a.op, shader_graph.Op.Variation_Sample)
		testing.expect_value(t, mat.surface.roughness.a.sampler, u16(0))
	}
}
testing.expect(t, mat.surface.normal_tangent != nil)
if mat.surface.normal_tangent != nil {
	testing.expect_value(t, mat.surface.normal_tangent.op, shader_graph.Op.Variation_Normal)
	testing.expect_value(t, mat.surface.normal_tangent.sampler, u16(0))
}

	for &s in mat.samplers do s.bindless = 1
	glsl := shader_graph.emit_terrain_fragment(mat, context.allocator)
	defer delete(glsl, context.allocator)
	testing.expect(t, strings.contains(glsl, "bf_var_sample("), "colour uses the variation sample:\n%s", glsl)
	testing.expect(t, strings.contains(glsl, "bf_var_normal("), "normal uses the rotated variation:\n%s", glsl)
}

// Height Blend mixes its mask with the per-layer height difference; the Weight
// output lets the same weight drive roughness/normal blends.
@(test)
test_height_blend_lowering :: proc(t: ^testing.T) {
	model := test_component_model()
	defer level_material_test_clear(&model)
	model.policy.type_compatible = level_material_type_compatible

	hb := NG.Graph_Add_Typed_Node(&model, "Height Blend", {0, 0})
	NG.Graph_Set_Config_Value(&model, hb, "Contrast", NG.Graph_Value(f32(2)))
	out := NG.Graph_Add_Typed_Node(&model, LEVEL_MATERIAL_GRAPH_OUTPUT, {300, 0})

	colour := test_output_port(&model, hb, "Colour")
	base := test_component_port(&model, out, "Base Colour")
	testing.expect(t, colour != nil && base != nil)
	if colour != nil && base != nil {
		NG.Graph_Connect(&model, hb, colour.id, out, base.id, {})
	}

	b: shader_graph.Builder
	shader_graph.builder_init(&b)
	defer shader_graph.builder_destroy(&b)
	mat, ok := level_material_graph_to_ir(&model, &b)
	testing.expect(t, ok)
	if mat == nil || mat.surface.base_colour == nil do return
	// Colour = lerp(A, B, clamp(mask + (heightA-heightB)*contrast, 0, 1)).
	testing.expect_value(t, mat.surface.base_colour.op, shader_graph.Op.Lerp)
	testing.expect(t, mat.surface.base_colour.c != nil)
	if mat.surface.base_colour.c != nil {
		testing.expect_value(t, mat.surface.base_colour.c.op, shader_graph.Op.Clamp)
	}
}

// A Splat Map with a texture assigned is a real weight-map sample, not neutral.
@(test)
test_splat_map_samples_assigned_texture :: proc(t: ^testing.T) {
	model := test_component_model()
	defer level_material_test_clear(&model)
	model.policy.type_compatible = level_material_type_compatible

	splat := NG.Graph_Add_Typed_Node(&model, "Splat Map", {0, 0})
	NG.Graph_Set_Config_Value(
		&model, splat, LEVEL_MATERIAL_TEXTURE_KEY, NG.Graph_Value("textures/weights.btex"),
	)
	split := NG.Graph_Add_Typed_Node(&model, "Split RGBA", {200, 0})
	out := NG.Graph_Add_Typed_Node(&model, LEVEL_MATERIAL_GRAPH_OUTPUT, {400, 0})

	rgba := test_output_port(&model, splat, "RGBA")
	split_in := test_component_port(&model, split, "RGBA")
	testing.expect(t, rgba != nil && split_in != nil)
	if rgba != nil && split_in != nil {
		NG.Graph_Connect(&model, splat, rgba.id, split, split_in.id, {})
	}
	red := test_output_port(&model, split, "R")
	roughness := test_component_port(&model, out, "Roughness")
	if red != nil && roughness != nil {
		NG.Graph_Connect(&model, split, red.id, out, roughness.id, {})
	}

	b: shader_graph.Builder
	shader_graph.builder_init(&b)
	defer shader_graph.builder_destroy(&b)
	mat, ok := level_material_graph_to_ir(&model, &b)
	testing.expect(t, ok)
	if mat == nil do return
	testing.expect_value(t, len(mat.samplers), 1)
	if len(mat.samplers) == 1 {
		testing.expect_value(t, mat.samplers[0].path, "textures/weights.btex")
	}
	if mat.surface.roughness != nil && mat.surface.roughness.a != nil {
		testing.expect_value(t, mat.surface.roughness.a.op, shader_graph.Op.Texture_Sample)
	}
}

// A vector pin folds into one pin by default, unfolds into its channels alone,
// and a channel that carries a wire keeps its group unfolded.
@(test)
test_material_vector_pins_fold_by_default :: proc(t: ^testing.T) {
	model := test_component_model()
	defer level_material_test_clear(&model)

	node := NG.Graph_Add_Typed_Node(&model, "Normal Map", {0, 0})
	ptr := NG.Node_Graph_Node_Of(&model, node)
	testing.expect(t, ptr != nil, "the normal map node should exist")
	if ptr == nil do return
	group := test_component_port(&model, node, "RGBA")
	red := test_component_port(&model, node, "R")
	testing.expect(t, group != nil && red != nil, "the node splits RGBA")
	if group == nil || red == nil do return

	// Folded: the vector pin shows, its channels do not.
	testing.expect(t, NG.Graph_Port_Shown(&model, ptr, group), "a folded vector pin shows")
	testing.expect(t, !NG.Graph_Port_Shown(&model, ptr, red), "a folded channel pin hides")

	// Unfolded: the channels show and the vector pin yields.
	testing.expect(t, NG.Graph_Set_Components_Expanded(&model, node, group.id, true))
	testing.expect(t, !NG.Graph_Port_Shown(&model, ptr, group), "an unfolded vector pin hides")
	testing.expect(t, NG.Graph_Port_Shown(&model, ptr, red), "an unfolded channel pin shows")

	// Folding through a channel pin restores the single vector pin.
	testing.expect(t, NG.Graph_Toggle_Components_Expanded(&model, node, red.id))
	testing.expect(t, NG.Graph_Port_Shown(&model, ptr, group), "folding restores the vector pin")
	testing.expect(t, !NG.Graph_Port_Shown(&model, ptr, red), "folding hides the channel")
}

// A texture node's explicit RGB and A outputs lower from the same sample: RGB is
// a vec3, A a float, and neither is the RGBA channel pin.
@(test)
test_texture_sampler_rgb_and_alpha_outputs_lower :: proc(t: ^testing.T) {
	model := test_component_model()
	defer level_material_test_clear(&model)
	model.policy.type_compatible = level_material_type_compatible

	sampler := NG.Graph_Add_Typed_Node(&model, "Texture Sampler", {0, 0})
	NG.Graph_Set_Config_Value(
		&model, sampler, LEVEL_MATERIAL_TEXTURE_KEY, NG.Graph_Value("textures/dirt.btex"),
	)
	out := NG.Graph_Add_Typed_Node(&model, LEVEL_MATERIAL_GRAPH_OUTPUT, {300, 0})

	rgb := test_output_port(&model, sampler, "RGB")
	alpha := test_output_port(&model, sampler, "A")
	testing.expect(t, rgb != nil, "the sampler exposes RGB")
	testing.expect(t, alpha != nil, "the sampler exposes A")
	if rgb == nil || alpha == nil do return
	testing.expect_value(t, rgb.type, LEVEL_MATERIAL_VEC3)
	testing.expect_value(t, alpha.type, LEVEL_MATERIAL_FLOAT)
	testing.expect_value(t, rgb.component_of.index, u32(0))
	testing.expect_value(t, alpha.component_of.index, u32(0))

	base := test_component_port(&model, out, "Base Colour")
	roughness := test_component_port(&model, out, "Roughness")
	testing.expect(t, base != nil && roughness != nil)
	if base == nil || roughness == nil do return
	testing.expect_value(t, NG.Graph_Connect(&model, sampler, rgb.id, out, base.id, {}).index != 0, true)
	testing.expect_value(t, NG.Graph_Connect(&model, sampler, alpha.id, out, roughness.id, {}).index != 0, true)

	b: shader_graph.Builder
	shader_graph.builder_init(&b)
	defer shader_graph.builder_destroy(&b)
	mat, ok := level_material_graph_to_ir(&model, &b)
	testing.expect(t, ok, "the RGB/A graph lowers")
	if mat == nil do return
	testing.expect(t, mat.surface.base_colour != nil, "base colour lowered from RGB")
	testing.expect(t, mat.surface.roughness != nil, "roughness lowered from A")
	if mat.surface.base_colour != nil {
		testing.expect_value(t, mat.surface.base_colour.op, shader_graph.Op.Swizzle)
	}
	if mat.surface.roughness != nil {
		testing.expect_value(t, mat.surface.roughness.op, shader_graph.Op.Split)
	}
}

// POM Depth is a per-material scalar on the output node; lowering hands it to
// Material.pom_depth, which the emitter bakes into the parallax march.
@(test)
test_pom_depth_config_reaches_material :: proc(t: ^testing.T) {
	model := test_component_model()
	defer level_material_test_clear(&model)
	model.policy.type_compatible = level_material_type_compatible

	out := NG.Graph_Add_Typed_Node(&model, LEVEL_MATERIAL_GRAPH_OUTPUT, {0, 0})
	height := NG.Graph_Add_Typed_Node(&model, "Constant", {-200, 0})
	NG.Graph_Set_Config_Value(&model, height, "value", NG.Graph_Value(f32(0.5)))

	// An unwired output uses the emitter default.
	b: shader_graph.Builder
	shader_graph.builder_init(&b)
	defer shader_graph.builder_destroy(&b)
	plain, plain_ok := level_material_graph_to_ir(&model, &b)
	testing.expect(t, plain_ok && plain != nil, "the bare output lowers")
	if plain != nil {
		testing.expect_value(t, plain.pom_depth, LEVEL_MATERIAL_POM_DEPTH_DEFAULT)
	}

	from := test_output_port(&model, height, "Value")
	pom := test_component_port(&model, out, "POM/SPOM")
	testing.expect(t, from != nil && pom != nil)
	if from == nil || pom == nil do return
	NG.Graph_Connect(&model, height, from.id, out, pom.id, {})
	NG.Graph_Set_Config_Value(
		&model, out, LEVEL_MATERIAL_POM_DEPTH_KEY, NG.Graph_Value(f32(0.123)),
	)

	b2: shader_graph.Builder
	shader_graph.builder_init(&b2)
	defer shader_graph.builder_destroy(&b2)
	mat, ok := level_material_graph_to_ir(&model, &b2)
	testing.expect(t, ok && mat != nil, "the POM graph lowers")
	if mat == nil do return
	testing.expect(t, mat.surface.pom != nil, "the height field lowered")
	testing.expect_value(t, mat.pom_depth, f32(0.123))
	testing.expect(t, .POM in mat.features, "a wired POM input is keyed")
}
