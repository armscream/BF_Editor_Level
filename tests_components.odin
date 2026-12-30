// Engine/src/Extensions/BF_Editor_Level/tests_components.odin
//
// A vector pin splits into scalar channel pins so a wire can take RGBA.R
// directly. These tests cover the materialised pins, their labels and their
// round trip through the graph text format.
package BF_Editor_Level

import "core:fmt"
import "core:strings"
import "core:testing"
import CGUI "../../Modules/BF_UI/facade"
import shader_graph "../../Shared/Shader_Graph"

@(private)
test_component_model :: proc() -> CGUI.Node_Graph {
	model: CGUI.Node_Graph
	CGUI.Graph_Defaults(&model)
	level_material_graph_register_catalog(&model)
	return model
}

@(private)
test_component_port :: proc(model: ^CGUI.Node_Graph, node: CGUI.Graph_Node_ID, name: string) -> ^CGUI.Graph_Port {
	ptr := CGUI.Node_Graph_Node_Of(model, node)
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
test_output_port :: proc(model: ^CGUI.Node_Graph, node: CGUI.Graph_Node_ID, name: string) -> ^CGUI.Graph_Port {
	ptr := CGUI.Node_Graph_Node_Of(model, node)
	if ptr == nil do return nil
	for &port in ptr.ports {
		if port.alive && port.direction == .Output && port.component_of.index == 0 && port.name == name {
			return &port
		}
	}
	return nil
}

// test_pin_value_type maps a catalog pin type string to its IR value type.
@(private)
test_pin_value_type :: proc(type: string) -> (shader_graph.Value_Type, bool) {
	switch type {
	case LEVEL_MATERIAL_FLOAT: return .F32, true
	case LEVEL_MATERIAL_VEC2: return .Vec2, true
	case LEVEL_MATERIAL_VEC3: return .Vec3, true
	case LEVEL_MATERIAL_VEC4: return .Vec4, true
	}
	return .F32, false
}

// test_output_component finds a channel pin of a named vector output.
@(private)
test_output_component :: proc(
	model: ^CGUI.Node_Graph,
	node: CGUI.Graph_Node_ID,
	parent_name, component_name: string,
) -> ^CGUI.Graph_Port {
	parent := test_output_port(model, node, parent_name)
	if parent == nil do return nil
	ptr := CGUI.Node_Graph_Node_Of(model, node)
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

	node := CGUI.Graph_Add_Typed_Node(&model, "Normal Map", {0, 0})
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
		testing.expect_value(t, CGUI.Graph_Port_Label(&model, node, child.id), name)
		// The channel keeps its own wire colour, so an RGBA wire reads apart.
		testing.expect_value(t, child.colour, LEVEL_MATERIAL_CHANNEL_COLOURS[i])
	}
}

@(test)
test_material_pbr_pins_keep_semantic_colours :: proc(t: ^testing.T) {
	model := test_component_model()
	defer level_material_test_clear(&model)

	out := CGUI.Graph_Add_Typed_Node(&model, LEVEL_MATERIAL_PBR_OUTPUT, {0, 0})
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

	node := CGUI.Graph_Add_Typed_Node(&model, "Normal Map", {0, 0})
	group := test_component_port(&model, node, "RGBA")
	testing.expect(t, group != nil, "the normal map takes RGBA")
	if group == nil do return

	text := CGUI.Graph_Save(&model, true)
	defer delete(text)
	loaded := test_component_model()
	defer level_material_test_clear(&loaded)
	testing.expect(t, CGUI.Graph_Load_Into(&loaded, text, true), "the saved text should load")

	ptr := CGUI.Node_Graph_Node_Of(&loaded, node)
	testing.expect(t, ptr != nil, "the node should load")
	if ptr == nil do return

	parent: CGUI.Graph_Port_ID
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

	source := CGUI.Graph_Add_Typed_Node(&model, LEVEL_MATERIAL_VARIATION_TYPE, {0, 0})
	multiply := CGUI.Graph_Add_Typed_Node(&model, "Multiply", {200, 0})
	red := test_component_port(&model, source, "R")
	testing.expect(t, red != nil, "the variation exposes R")
	if red == nil do return
	a := test_component_port(&model, multiply, "A")
	testing.expect(t, a != nil, "Multiply takes A")
	if a == nil do return

	wire := CGUI.Graph_Connect(&model, source, red.id, multiply, a.id, {})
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

	sampler := CGUI.Graph_Add_Typed_Node(&model, "Texture Sampler", {0, 0})
	CGUI.Graph_Set_Config_Value(
		&model, sampler, LEVEL_MATERIAL_TEXTURE_KEY, CGUI.Graph_Value("textures/test.btex"),
	)
	out := CGUI.Graph_Add_Typed_Node(&model, LEVEL_MATERIAL_GRAPH_OUTPUT, {300, 0})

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
		wire := CGUI.Graph_Connect(&model, sampler, src.id, out, dst.id, {})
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

sampler := CGUI.Graph_Add_Typed_Node(&model, "Texture Sampler", {0, 0})
CGUI.Graph_Set_Config_Value(
	&model, sampler, LEVEL_MATERIAL_TEXTURE_KEY, CGUI.Graph_Value("textures/rock.btex"),
)
variation := CGUI.Graph_Add_Typed_Node(&model, LEVEL_MATERIAL_VARIATION_TYPE, {200, 0})
split := CGUI.Graph_Add_Typed_Node(&model, "Split RGBA", {400, 0})
out := CGUI.Graph_Add_Typed_Node(&model, LEVEL_MATERIAL_GRAPH_OUTPUT, {600, 0})

	sampler_rgb := test_output_port(&model, sampler, "RGB")
	variation_texture := test_component_port(&model, variation, "Texture")
	testing.expect(t, sampler_rgb != nil && variation_texture != nil)
	if sampler_rgb == nil || variation_texture == nil do return
	testing.expect_value(t, CGUI.Graph_Connect(&model, sampler, sampler_rgb.id, variation, variation_texture.id, {}).index != 0, true)

	variation_rgba := test_component_port(&model, variation, "RGBA")
	split_rgba := test_component_port(&model, split, "RGBA")
	testing.expect(t, variation_rgba != nil && split_rgba != nil)
	if variation_rgba != nil && split_rgba != nil {
		testing.expect_value(t, CGUI.Graph_Connect(&model, variation, variation_rgba.id, split, split_rgba.id, {}).index != 0, true)
	}
	split_r := test_output_port(&model, split, "R")
	roughness := test_component_port(&model, out, "Roughness")
	testing.expect(t, split_r != nil && roughness != nil)
	if split_r != nil && roughness != nil {
		testing.expect_value(t, CGUI.Graph_Connect(&model, split, split_r.id, out, roughness.id, {}).index != 0, true)
	}
	variation_normal := test_component_port(&model, variation, "Normal")
	normal_tangent := test_component_port(&model, out, "Normal Tangent")
	if variation_normal != nil && normal_tangent != nil {
		CGUI.Graph_Connect(&model, variation, variation_normal.id, out, normal_tangent.id, {})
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

// Texture Variation's Cells/Strength/Seed/Algorithm config must reach the
// generated shader, and a graph material must not draw the prototype grid.
@(test)
test_texture_variation_config_and_no_prototype_grid :: proc(t: ^testing.T) {
	model := test_component_model()
	defer level_material_test_clear(&model)
	model.policy.type_compatible = level_material_type_compatible

	sampler := CGUI.Graph_Add_Typed_Node(&model, "Texture Sampler", {0, 0})
	CGUI.Graph_Set_Config_Value(
		&model, sampler, LEVEL_MATERIAL_TEXTURE_KEY, CGUI.Graph_Value("textures/rock.btex"),
	)
	variation := CGUI.Graph_Add_Typed_Node(&model, LEVEL_MATERIAL_VARIATION_TYPE, {200, 0})
	CGUI.Graph_Set_Config_Value(&model, variation, "Cells", CGUI.Graph_Value(f32(3)))
	CGUI.Graph_Set_Config_Value(&model, variation, "Strength", CGUI.Graph_Value(f32(0.25)))
	CGUI.Graph_Set_Config_Value(&model, variation, "Seed", CGUI.Graph_Value(f32(7)))
	CGUI.Graph_Set_Config_Value(
		&model, variation, LEVEL_MATERIAL_VARIATION_KEY, CGUI.Graph_Value("Stochastic"),
	)
	CGUI.Graph_Set_Config_Value(
		&model, variation, LEVEL_MATERIAL_VARIATION_GRID_KEY, CGUI.Graph_Value("Hexagon"),
	)
	out := CGUI.Graph_Add_Typed_Node(&model, LEVEL_MATERIAL_GRAPH_OUTPUT, {400, 0})

	sampler_rgb := test_output_port(&model, sampler, "RGB")
	variation_texture := test_component_port(&model, variation, "Texture")
	testing.expect(t, sampler_rgb != nil && variation_texture != nil)
	if sampler_rgb == nil || variation_texture == nil do return
	CGUI.Graph_Connect(&model, sampler, sampler_rgb.id, variation, variation_texture.id, {})

	variation_rgb := test_output_port(&model, variation, "RGB")
	base := test_component_port(&model, out, "Base Colour")
	testing.expect(t, variation_rgb != nil && base != nil)
	if variation_rgb == nil || base == nil do return
	CGUI.Graph_Connect(&model, variation, variation_rgb.id, out, base.id, {})

	b: shader_graph.Builder
	shader_graph.builder_init(&b)
	defer shader_graph.builder_destroy(&b)

	mat, ok := level_material_graph_to_ir(&model, &b)
	testing.expect(t, ok, "the variation graph lowers")
	if mat == nil do return
	for &s in mat.samplers do s.bindless = 1

	glsl := shader_graph.emit_terrain_fragment(mat, context.allocator)
	defer delete(glsl, context.allocator)

	// Cells=3, Strength=0.25, Seed=7, Stochastic=2, Hexagon=1.
	testing.expect(
		t, strings.contains(glsl, "3, 0.25, 7, 2, 1)"),
		"the variation config must reach the shader:\n%s", glsl,
	)
	// A graph material owns the surface; the prototype grid must not be drawn.
	testing.expect(
		t, !strings.contains(glsl, "bf_line"),
		"a graph material must not overlay the prototype grid:\n%s", glsl,
	)
}

// A Texture Sampler's Scale input multiplies its UV; it is the knob the editor's
// inline value field writes, so it must reach the lowered expression.
@(test)
test_texture_sampler_scale_reaches_uv :: proc(t: ^testing.T) {
	model := test_component_model()
	defer level_material_test_clear(&model)
	model.policy.type_compatible = level_material_type_compatible

	sampler := CGUI.Graph_Add_Typed_Node(&model, "Texture Sampler", {0, 0})
	CGUI.Graph_Set_Config_Value(
		&model, sampler, LEVEL_MATERIAL_TEXTURE_KEY, CGUI.Graph_Value("textures/rock.btex"),
	)
	scale := test_component_port(&model, sampler, "Scale")
	testing.expect(t, scale != nil, "the sampler exposes a Scale input")
	if scale != nil {scale.default_value = CGUI.Graph_Value(f32(4))}
	out := CGUI.Graph_Add_Typed_Node(&model, LEVEL_MATERIAL_GRAPH_OUTPUT, {300, 0})

	sampler_rgb := test_output_port(&model, sampler, "RGB")
	base := test_component_port(&model, out, "Base Colour")
	testing.expect(t, sampler_rgb != nil && base != nil)
	if sampler_rgb == nil || base == nil do return
	CGUI.Graph_Connect(&model, sampler, sampler_rgb.id, out, base.id, {})

	b: shader_graph.Builder
	shader_graph.builder_init(&b)
	defer shader_graph.builder_destroy(&b)

	mat, ok := level_material_graph_to_ir(&model, &b)
	testing.expect(t, ok, "the graph lowers")
	if mat == nil || mat.surface.base_colour == nil do return

	// base_colour is swizzle(texture_sample); the sample's UV is uv * scale.
	sample := mat.surface.base_colour
	if sample.op == shader_graph.Op.Swizzle && sample.a != nil do sample = sample.a
	testing.expect_value(t, sample.op, shader_graph.Op.Texture_Sample)
	if sample.a == nil do return
	testing.expect_value(t, sample.a.op, shader_graph.Op.Mul)
	testing.expect(t, sample.a.b != nil && sample.a.b.op == shader_graph.Op.F32)
	if sample.a.b != nil do testing.expect_value(t, sample.a.b.f[0], f32(4))
}

// A reroute inserted on a wire must stay transparent: the material still lowers
// to the upstream value instead of falling back to the default.
@(test)
test_reroute_forwards_material_value :: proc(t: ^testing.T) {
	model := test_component_model()
	defer level_material_test_clear(&model)
	model.policy.type_compatible = level_material_type_compatible

	sampler := CGUI.Graph_Add_Typed_Node(&model, "Texture Sampler", {0, 0})
	CGUI.Graph_Set_Config_Value(
		&model, sampler, LEVEL_MATERIAL_TEXTURE_KEY, CGUI.Graph_Value("textures/rock.btex"),
	)
	out := CGUI.Graph_Add_Typed_Node(&model, LEVEL_MATERIAL_GRAPH_OUTPUT, {500, 0})

	sampler_rgb := test_output_port(&model, sampler, "RGB")
	base := test_component_port(&model, out, "Base Colour")
	testing.expect(t, sampler_rgb != nil && base != nil)
	if sampler_rgb == nil || base == nil do return
	wire := CGUI.Graph_Connect(&model, sampler, sampler_rgb.id, out, base.id, {})
	testing.expect(t, wire.index != 0)
	reroute := CGUI.Graph_Insert_Reroute_On_Wire(&model, wire, {250, 0})
	testing.expect(t, reroute.index != 0, "a reroute is inserted")

	b: shader_graph.Builder
	shader_graph.builder_init(&b)
	defer shader_graph.builder_destroy(&b)

	mat, ok := level_material_graph_to_ir(&model, &b)
	testing.expect(t, ok, "the rerouted graph still lowers")
	if mat == nil || mat.surface.base_colour == nil do return

	// The reroute forwards the sampler, so base colour is still a texture.
	sample := mat.surface.base_colour
	if sample.op == shader_graph.Op.Swizzle && sample.a != nil do sample = sample.a
	testing.expect_value(t, sample.op, shader_graph.Op.Texture_Sample)
}

// A Constant wired into Scale must multiply the UV, even with the sampler's UV
// unconnected (which now falls back to the terrain UV instead of zero).
@(test)
test_texture_sampler_scale_wire_reaches_uv :: proc(t: ^testing.T) {
	model := test_component_model()
	defer level_material_test_clear(&model)
	model.policy.type_compatible = level_material_type_compatible

	sampler := CGUI.Graph_Add_Typed_Node(&model, "Texture Sampler", {0, 0})
	CGUI.Graph_Set_Config_Value(
		&model, sampler, LEVEL_MATERIAL_TEXTURE_KEY, CGUI.Graph_Value("textures/rock.btex"),
	)
	constant := CGUI.Graph_Add_Typed_Node(&model, "Constant", {0, 200})
	CGUI.Graph_Set_Config_Value(&model, constant, "value", CGUI.Graph_Value(f32(3)))
	out := CGUI.Graph_Add_Typed_Node(&model, LEVEL_MATERIAL_GRAPH_OUTPUT, {400, 0})

	value := test_output_port(&model, constant, "Value")
	scale := test_component_port(&model, sampler, "Scale")
	testing.expect(t, value != nil && scale != nil)
	if value == nil || scale == nil do return
	CGUI.Graph_Connect(&model, constant, value.id, sampler, scale.id, {})

	sampler_rgb := test_output_port(&model, sampler, "RGB")
	base := test_component_port(&model, out, "Base Colour")
	if sampler_rgb == nil || base == nil do return
	CGUI.Graph_Connect(&model, sampler, sampler_rgb.id, out, base.id, {})

	b: shader_graph.Builder
	shader_graph.builder_init(&b)
	defer shader_graph.builder_destroy(&b)

	mat, ok := level_material_graph_to_ir(&model, &b)
	testing.expect(t, ok)
	if mat == nil || mat.surface.base_colour == nil do return

	sample := mat.surface.base_colour
	if sample.op == shader_graph.Op.Swizzle && sample.a != nil do sample = sample.a
	if sample.a == nil do return
	testing.expect_value(t, sample.a.op, shader_graph.Op.Mul)
	if sample.a.b != nil do testing.expect_value(t, sample.a.b.f[0], f32(3))
}

// A conversion reroute coerces by output type: float -> vec3 splats.
@(test)
test_reroute_conversion_coerces_type :: proc(t: ^testing.T) {
	model := test_component_model()
	defer level_material_test_clear(&model)
	model.policy.type_compatible = level_material_type_compatible

	constant := CGUI.Graph_Add_Typed_Node(&model, "Constant", {0, 0})
	CGUI.Graph_Set_Config_Value(&model, constant, "value", CGUI.Graph_Value(f32(2)))
	reroute := CGUI.Graph_Add_Reroute_Dot(&model, {150, 0})
	testing.expect(t, reroute.index != 0)
	testing.expect(t, CGUI.Graph_Set_Reroute_Conversion(&model, reroute, "float", "vec3"))
	out := CGUI.Graph_Add_Typed_Node(&model, LEVEL_MATERIAL_GRAPH_OUTPUT, {400, 0})

	value := test_output_port(&model, constant, "Value")
	in1 := test_component_port(&model, reroute, "In 1")
	reroute_out := test_output_port(&model, reroute, "Out")
	base := test_component_port(&model, out, "Base Colour")
	testing.expect(t, value != nil && in1 != nil && reroute_out != nil && base != nil)
	if value == nil || in1 == nil || reroute_out == nil || base == nil do return
	CGUI.Graph_Connect(&model, constant, value.id, reroute, in1.id, {})
	CGUI.Graph_Connect(&model, reroute, reroute_out.id, out, base.id, {})

	b: shader_graph.Builder
	shader_graph.builder_init(&b)
	defer shader_graph.builder_destroy(&b)

	mat, ok := level_material_graph_to_ir(&model, &b)
	testing.expect(t, ok)
	if mat == nil || mat.surface.base_colour == nil do return
	testing.expect_value(t, mat.surface.base_colour.op, shader_graph.Op.Compose)
}

// A conversion reroute whose output type has registered components exposes split
// output pins, and the material lowering reads each component.
@(test)
test_reroute_conversion_exposes_split_pins :: proc(t: ^testing.T) {
	model := test_component_model()
	defer level_material_test_clear(&model)
	model.policy.type_compatible = level_material_type_compatible

	colour := CGUI.Graph_Add_Typed_Node(&model, "Colour", {0, 0})
	reroute := CGUI.Graph_Add_Reroute_Dot(&model, {150, 0})
	testing.expect(t, reroute.index != 0)
	testing.expect(t, CGUI.Graph_Set_Reroute_Conversion(&model, reroute, "vec3", "vec2"))
	out := CGUI.Graph_Add_Typed_Node(&model, LEVEL_MATERIAL_GRAPH_OUTPUT, {400, 0})

	x := test_output_component(&model, reroute, "Out", "X")
	y := test_output_component(&model, reroute, "Out", "Y")
	testing.expect(t, x != nil, "the conversion output exposes X")
	testing.expect(t, y != nil, "the conversion output exposes Y")

	colour_out := test_output_port(&model, colour, "Colour")
	in1 := test_component_port(&model, reroute, "In 1")
	rough := test_component_port(&model, out, "Roughness")
	testing.expect(t, colour_out != nil && in1 != nil && rough != nil && x != nil)
	if colour_out == nil || in1 == nil || rough == nil || x == nil do return
	CGUI.Graph_Connect(&model, colour, colour_out.id, reroute, in1.id, {})
	CGUI.Graph_Connect(&model, reroute, x.id, out, rough.id, {})

	b: shader_graph.Builder
	shader_graph.builder_init(&b)
	defer shader_graph.builder_destroy(&b)

	mat, ok := level_material_graph_to_ir(&model, &b)
	testing.expect(t, ok)
	if mat == nil || mat.surface.roughness == nil do return
	// roughness = split(vec3 -> vec2 swizzle, component 0)
	testing.expect_value(t, mat.surface.roughness.op, shader_graph.Op.Split)
}

// Height Blend mixes its mask with the per-layer height difference; the Weight
// output lets the same weight drive roughness/normal blends.
@(test)
test_height_blend_lowering :: proc(t: ^testing.T) {
	model := test_component_model()
	defer level_material_test_clear(&model)
	model.policy.type_compatible = level_material_type_compatible

	hb := CGUI.Graph_Add_Typed_Node(&model, "Height Blend", {0, 0})
	CGUI.Graph_Set_Config_Value(&model, hb, "Contrast", CGUI.Graph_Value(f32(2)))
	out := CGUI.Graph_Add_Typed_Node(&model, LEVEL_MATERIAL_GRAPH_OUTPUT, {300, 0})

	colour := test_output_port(&model, hb, "Colour")
	base := test_component_port(&model, out, "Base Colour")
	testing.expect(t, colour != nil && base != nil)
	if colour != nil && base != nil {
		CGUI.Graph_Connect(&model, hb, colour.id, out, base.id, {})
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

// A Splat Map layer pin lowers to the splat-layer IR op and binds no texture.
@(test)
test_splat_map_layer_lowers_to_splat_layer :: proc(t: ^testing.T) {
	model := test_component_model()
	defer level_material_test_clear(&model)
	model.policy.type_compatible = level_material_type_compatible

	splat := CGUI.Graph_Add_Typed_Node(&model, "Splat Map", {0, 0})
	out := CGUI.Graph_Add_Typed_Node(&model, LEVEL_MATERIAL_GRAPH_OUTPUT, {300, 0})

	layer_pin := test_output_port(&model, splat, "Layer 1")
	roughness := test_component_port(&model, out, "Roughness")
	testing.expect(t, layer_pin != nil && roughness != nil)
	if layer_pin == nil || roughness == nil do return
	CGUI.Graph_Connect(&model, splat, layer_pin.id, out, roughness.id, {})

	b: shader_graph.Builder
	shader_graph.builder_init(&b)
	defer shader_graph.builder_destroy(&b)
	mat, ok := level_material_graph_to_ir(&model, &b)
	testing.expect(t, ok)
	if mat == nil || mat.surface.roughness == nil do return
	testing.expect_value(t, len(mat.samplers), 0)
	testing.expect_value(t, mat.surface.roughness.op, shader_graph.Op.Splat_Layer)
	testing.expect_value(t, mat.surface.roughness.component, u8(1))
}

// Split RGBA must map each channel output to its own component. The RGBA input
// also exposes R/G/B/A component pins, so a regression that resolves by label
// instead of by port id reads the wrong channel.
@(test)
test_split_rgba_channel_mapping :: proc(t: ^testing.T) {
	model := test_component_model()
	defer level_material_test_clear(&model)
	model.policy.type_compatible = level_material_type_compatible

	tri := CGUI.Graph_Add_Typed_Node(&model, "Triplanar Texture", {0, 0})
	CGUI.Graph_Set_Config_Value(
		&model, tri, LEVEL_MATERIAL_TEXTURE_KEY, CGUI.Graph_Value("textures/weights.btex"),
	)
	split := CGUI.Graph_Add_Typed_Node(&model, "Split RGBA", {200, 0})

	rgba := test_output_port(&model, tri, "RGBA")
	split_in := test_component_port(&model, split, "RGBA")
	testing.expect(t, rgba != nil && split_in != nil)
	if rgba == nil || split_in == nil do return
	CGUI.Graph_Connect(&model, tri, rgba.id, split, split_in.id, {})

	b: shader_graph.Builder
	shader_graph.builder_init(&b)
	defer shader_graph.builder_destroy(&b)
	samplers := make([dynamic]shader_graph.Sampler, 0, 4, b.alloc)
	ctx := Level_IR_Ctx {
		b        = &b,
		model    = &model,
		samplers = &samplers,
		memo     = make(map[Level_IR_Key]^shader_graph.Expr, 8, b.alloc),
	}
	for name, want in ([]string{"R", "G", "B", "A"}) {
		port := test_output_port(&model, split, name)
		testing.expectf(t, port != nil, "Split RGBA exposes %s", name)
		if port == nil do continue
		e := level_material_ir_output(&ctx, split, port.id)
		testing.expectf(t, e != nil && e.op == shader_graph.Op.Split, "%s lowers to a channel split", name)
		if e != nil {
			testing.expectf(t, int(e.component) == want, "%s reads channel %d, got %d", name, want, e.component)
		}
	}
}

// Every Texture Variation output must resolve: RGBA/RGB/A from the variation
// sample and Normal from the rotated variation, sharing one texture binding.
@(test)
test_texture_variation_outputs_resolve :: proc(t: ^testing.T) {
	model := test_component_model()
	defer level_material_test_clear(&model)
	model.policy.type_compatible = level_material_type_compatible

	sampler := CGUI.Graph_Add_Typed_Node(&model, "Texture Sampler", {0, 0})
	CGUI.Graph_Set_Config_Value(
		&model, sampler, LEVEL_MATERIAL_TEXTURE_KEY, CGUI.Graph_Value("textures/rock.btex"),
	)
	variation := CGUI.Graph_Add_Typed_Node(&model, LEVEL_MATERIAL_VARIATION_TYPE, {200, 0})
	sampler_rgb := test_output_port(&model, sampler, "RGB")
	variation_texture := test_component_port(&model, variation, "Texture")
	testing.expect(t, sampler_rgb != nil && variation_texture != nil)
	if sampler_rgb == nil || variation_texture == nil do return
	CGUI.Graph_Connect(&model, sampler, sampler_rgb.id, variation, variation_texture.id, {})

	b: shader_graph.Builder
	shader_graph.builder_init(&b)
	defer shader_graph.builder_destroy(&b)
	samplers := make([dynamic]shader_graph.Sampler, 0, 4, b.alloc)
	ctx := Level_IR_Ctx {
		b        = &b,
		model    = &model,
		samplers = &samplers,
		memo     = make(map[Level_IR_Key]^shader_graph.Expr, 8, b.alloc),
	}
	rgba_port := test_output_port(&model, variation, "RGBA")
	rgb_port := test_output_port(&model, variation, "RGB")
	a_port := test_output_port(&model, variation, "A")
	normal_port := test_output_port(&model, variation, "Normal")
	testing.expect(t, rgba_port != nil && rgb_port != nil && a_port != nil && normal_port != nil)
	if rgba_port == nil || rgb_port == nil || a_port == nil || normal_port == nil do return

	rgba := level_material_ir_output(&ctx, variation, rgba_port.id)
	rgb := level_material_ir_output(&ctx, variation, rgb_port.id)
	a := level_material_ir_output(&ctx, variation, a_port.id)
	normal := level_material_ir_output(&ctx, variation, normal_port.id)

	testing.expect(t, rgba != nil && rgba.op == shader_graph.Op.Variation_Sample)
	if rgba != nil {
		testing.expect_value(t, rgba.type, shader_graph.Value_Type.Vec4)
		testing.expect_value(t, rgba.sampler, u16(0))
	}
	testing.expect(t, rgb != nil && rgb.op == shader_graph.Op.Swizzle && rgb.type == shader_graph.Value_Type.Vec3)
	testing.expect(t, a != nil && a.op == shader_graph.Op.Split && a.type == shader_graph.Value_Type.F32)
	testing.expect(t, normal != nil && normal.op == shader_graph.Op.Variation_Normal)
	if normal != nil {
		testing.expect_value(t, normal.type, shader_graph.Value_Type.Vec3)
		testing.expect_value(t, normal.sampler, u16(0))
	}
	// Colour and normal share the one upstream sampler slot.
	testing.expect_value(t, len(samplers), 1)
}

// Terrain Slope is a scalar (0 flat, 1 vertical). The IR used to type the input
// op as Vec3, so wiring it into a float channel produced a type-mismatched tree.
@(test)
test_terrain_slope_lowers_as_scalar :: proc(t: ^testing.T) {
	model := test_component_model()
	defer level_material_test_clear(&model)
	model.policy.type_compatible = level_material_type_compatible

	slope := CGUI.Graph_Add_Typed_Node(&model, "Terrain Slope", {0, 0})
	out := CGUI.Graph_Add_Typed_Node(&model, LEVEL_MATERIAL_GRAPH_OUTPUT, {300, 0})

	slope_out := test_output_port(&model, slope, "Slope")
	roughness := test_component_port(&model, out, "Roughness")
	testing.expect(t, slope_out != nil && roughness != nil)
	if slope_out == nil || roughness == nil do return
	CGUI.Graph_Connect(&model, slope, slope_out.id, out, roughness.id, {})

	b: shader_graph.Builder
	shader_graph.builder_init(&b)
	defer shader_graph.builder_destroy(&b)
	mat, ok := level_material_graph_to_ir(&model, &b)
	testing.expect(t, ok)
	if mat == nil || mat.surface.roughness == nil do return
	testing.expect_value(t, mat.surface.roughness.op, shader_graph.Op.Terrain_Slope)
	testing.expect_value(t, mat.surface.roughness.type, shader_graph.Value_Type.F32)

	glsl := shader_graph.emit_terrain_fragment(mat, context.allocator)
	defer delete(glsl, context.allocator)
	testing.expectf(
		t, strings.contains(glsl, "(1.0 - v_normal.y)"), "slope emits a scalar:\n%s", glsl,
	)
}

// A vector pin folds into one pin by default, unfolds into its channels alone,
// and a channel that carries a wire keeps its group unfolded.
@(test)
test_material_vector_pins_fold_by_default :: proc(t: ^testing.T) {
	model := test_component_model()
	defer level_material_test_clear(&model)

	node := CGUI.Graph_Add_Typed_Node(&model, "Normal Map", {0, 0})
	ptr := CGUI.Node_Graph_Node_Of(&model, node)
	testing.expect(t, ptr != nil, "the normal map node should exist")
	if ptr == nil do return
	group := test_component_port(&model, node, "RGBA")
	red := test_component_port(&model, node, "R")
	testing.expect(t, group != nil && red != nil, "the node splits RGBA")
	if group == nil || red == nil do return

	// Folded: the vector pin shows, its channels do not.
	testing.expect(t, CGUI.Graph_Port_Shown(&model, ptr, group), "a folded vector pin shows")
	testing.expect(t, !CGUI.Graph_Port_Shown(&model, ptr, red), "a folded channel pin hides")

	// Unfolded: the channels show and the vector pin yields.
	testing.expect(t, CGUI.Graph_Set_Components_Expanded(&model, node, group.id, true))
	testing.expect(t, !CGUI.Graph_Port_Shown(&model, ptr, group), "an unfolded vector pin hides")
	testing.expect(t, CGUI.Graph_Port_Shown(&model, ptr, red), "an unfolded channel pin shows")

	// Folding through a channel pin restores the single vector pin.
	testing.expect(t, CGUI.Graph_Toggle_Components_Expanded(&model, node, red.id))
	testing.expect(t, CGUI.Graph_Port_Shown(&model, ptr, group), "folding restores the vector pin")
	testing.expect(t, !CGUI.Graph_Port_Shown(&model, ptr, red), "folding hides the channel")
}

// A texture node's explicit RGB and A outputs lower from the same sample: RGB is
// a vec3, A a float, and neither is the RGBA channel pin.
@(test)
test_texture_sampler_rgb_and_alpha_outputs_lower :: proc(t: ^testing.T) {
	model := test_component_model()
	defer level_material_test_clear(&model)
	model.policy.type_compatible = level_material_type_compatible

	sampler := CGUI.Graph_Add_Typed_Node(&model, "Texture Sampler", {0, 0})
	CGUI.Graph_Set_Config_Value(
		&model, sampler, LEVEL_MATERIAL_TEXTURE_KEY, CGUI.Graph_Value("textures/dirt.btex"),
	)
	out := CGUI.Graph_Add_Typed_Node(&model, LEVEL_MATERIAL_GRAPH_OUTPUT, {300, 0})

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
	testing.expect_value(t, CGUI.Graph_Connect(&model, sampler, rgb.id, out, base.id, {}).index != 0, true)
	testing.expect_value(t, CGUI.Graph_Connect(&model, sampler, alpha.id, out, roughness.id, {}).index != 0, true)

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

	out := CGUI.Graph_Add_Typed_Node(&model, LEVEL_MATERIAL_GRAPH_OUTPUT, {0, 0})
	height := CGUI.Graph_Add_Typed_Node(&model, "Constant", {-200, 0})
	CGUI.Graph_Set_Config_Value(&model, height, "value", CGUI.Graph_Value(f32(0.5)))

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
	CGUI.Graph_Connect(&model, height, from.id, out, pom.id, {})
	CGUI.Graph_Set_Config_Value(
		&model, out, LEVEL_MATERIAL_POM_DEPTH_KEY, CGUI.Graph_Value(f32(0.123)),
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

// A conversion output starts unfolded, so its channels are the pins that show;
// clearing the conversion takes the channels away with it.
@(test)
test_reroute_conversion_split_default_and_clear :: proc(t: ^testing.T) {
	model := test_component_model()
	defer level_material_test_clear(&model)
	model.policy.type_compatible = level_material_type_compatible

	reroute := CGUI.Graph_Add_Reroute_Dot(&model, {150, 0})
	testing.expect(t, reroute.index != 0)
	testing.expect(t, CGUI.Graph_Set_Reroute_Conversion(&model, reroute, "vec3", "vec2"))

	out := test_output_port(&model, reroute, "Out")
	x := test_output_component(&model, reroute, "Out", "X")
	testing.expect(t, out != nil && x != nil)
	if out == nil || x == nil do return
	testing.expect(t, out.components_expanded, "the output starts split")

	node := CGUI.Node_Graph_Node_Of(&model, reroute)
	testing.expect(t, node != nil)
	if node != nil do testing.expect(t, CGUI.Graph_Port_Shown(&model, node, x), "the X channel shows")

	// A wire from a channel survives the clear by moving to the pin that stays.
	out_node := CGUI.Graph_Add_Typed_Node(&model, LEVEL_MATERIAL_GRAPH_OUTPUT, {400, 0})
	rough := test_component_port(&model, out_node, "Roughness")
	testing.expect(t, rough != nil)
	if rough != nil do CGUI.Graph_Connect(&model, reroute, x.id, out_node, rough.id, {})

	testing.expect(t, CGUI.Graph_Clear_Reroute_Conversion(&model, reroute))
	node = CGUI.Node_Graph_Node_Of(&model, reroute)
	testing.expect(t, node != nil)
	if node == nil do return
	testing.expect_value(t, node.kind, CGUI.Graph_Node_Kind.Reroute_Dot)
	for &port in node.ports {
		testing.expect(t, port.component_of.index == 0, "no channel pin outlives the conversion")
	}
	kept := 0
	for wire in model.wires {
		if wire.alive && wire.from_node == reroute && wire.to_node == out_node {kept += 1}
	}
	testing.expect_value(t, kept, 1)
}

// Changing the output type of a conversion rebuilds its channels instead of
// piling new ones beside the old.
@(test)
test_reroute_conversion_rebuilds_channels :: proc(t: ^testing.T) {
	model := test_component_model()
	defer level_material_test_clear(&model)
	model.policy.type_compatible = level_material_type_compatible

	reroute := CGUI.Graph_Add_Reroute_Dot(&model, {150, 0})
	testing.expect(t, reroute.index != 0)
	testing.expect(t, CGUI.Graph_Set_Reroute_Conversion(&model, reroute, "vec3", "vec2"))
	testing.expect(t, test_output_component(&model, reroute, "Out", "Z") == nil)

	testing.expect(t, CGUI.Graph_Set_Reroute_Conversion(&model, reroute, "vec3", "vec3"))
	z := test_output_component(&model, reroute, "Out", "Z")
	testing.expect(t, z != nil, "the third channel arrives")

	out := test_output_port(&model, reroute, "Out")
	node := CGUI.Node_Graph_Node_Of(&model, reroute)
	if out == nil || node == nil do return
	count := 0
	for &port in node.ports {
		if port.alive && port.component_of == out.id {count += 1}
	}
	testing.expect_value(t, count, 3)
}

// The inspector of a reroute offers its types in the node's own Properties
// section, and once the output has channels it offers split and clear there.
@(test)
test_reroute_inspector_offers_conversion :: proc(t: ^testing.T) {
	model := test_component_model()
	defer level_material_test_clear(&model)
	model.policy.type_compatible = level_material_type_compatible

	reroute := CGUI.Graph_Add_Reroute_Dot(&model, {150, 0})
	node := CGUI.Node_Graph_Node_Of(&model, reroute)
	testing.expect(t, node != nil)
	if node == nil do return
	node.selected = true

	has_inputs, has_output, has_split, has_clear := false, false, false, false
	desc := CGUI.Graph_Inspector_Build(&model)
	for tab in desc.tabs {
		for section in tab.sections {
			for field in section.fields {
				#partial switch field.source {
				case CGUI.Graph_Inspector_Source.Reroute_Inputs: has_inputs = true
				case CGUI.Graph_Inspector_Source.Reroute_Output: has_output = true
				case CGUI.Graph_Inspector_Source.Reroute_Split: has_split = true
				case CGUI.Graph_Inspector_Source.Reroute_Clear: has_clear = true
				}
			}
		}
	}
	CGUI.Graph_Inspector_Free(&desc)
	testing.expect(t, has_inputs && has_output, "a dot can be given types")
	testing.expect(t, !has_split && !has_clear, "a dot has nothing to split or clear")

	testing.expect(t, CGUI.Graph_Set_Reroute_Conversion(&model, reroute, "vec3", "vec2"))
	has_split, has_clear = false, false
	desc = CGUI.Graph_Inspector_Build(&model)
	for tab in desc.tabs {
		for section in tab.sections {
			for field in section.fields {
				#partial switch field.source {
				case CGUI.Graph_Inspector_Source.Reroute_Split: has_split = true
				case CGUI.Graph_Inspector_Source.Reroute_Clear: has_clear = true
				}
			}
		}
	}
	CGUI.Graph_Inspector_Free(&desc)
	testing.expect(t, has_split && has_clear, "a conversion can be split or cleared")
}

// The output node's Triplanar switch projects unconnected Texture Samplers along
// the world axes. An explicit UV wire opts that sampler out.
@(test)
test_output_triplanar_toggle_projects_texture_samplers :: proc(t: ^testing.T) {
	model := test_component_model()
	defer level_material_test_clear(&model)
	model.policy.type_compatible = level_material_type_compatible

	sampler := CGUI.Graph_Add_Typed_Node(&model, "Texture Sampler", {0, 0})
	CGUI.Graph_Set_Config_Value(
		&model, sampler, LEVEL_MATERIAL_TEXTURE_KEY, CGUI.Graph_Value("textures/rock.btex"),
	)
	out := CGUI.Graph_Add_Typed_Node(&model, LEVEL_MATERIAL_GRAPH_OUTPUT, {300, 0})
	CGUI.Graph_Set_Config_Value(&model, out, LEVEL_MATERIAL_TRIPLANAR_KEY, CGUI.Graph_Value(true))

	sampler_rgb := test_output_port(&model, sampler, "RGB")
	base := test_component_port(&model, out, "Base Colour")
	testing.expect(t, sampler_rgb != nil && base != nil)
	if sampler_rgb == nil || base == nil do return
	CGUI.Graph_Connect(&model, sampler, sampler_rgb.id, out, base.id, {})

	b: shader_graph.Builder
	shader_graph.builder_init(&b)
	defer shader_graph.builder_destroy(&b)

	mat, ok := level_material_graph_to_ir(&model, &b)
	testing.expect(t, ok, "the triplanar graph lowers")
	if mat == nil do return
	testing.expect(t, .Triplanar in mat.features, "triplanar sets the variant bit")
	if mat.surface.base_colour != nil {
		value := mat.surface.base_colour
		if value.op == .Swizzle && value.a != nil do value = value.a
		testing.expect_value(t, value.op, shader_graph.Op.Triplanar_Sample)
		testing.expect(t, value.c != nil, "the sampler Scale feeds the triplanar scale")
	}

	for &s in mat.samplers do s.bindless = 1
	glsl := shader_graph.emit_terrain_fragment(mat, context.allocator)
	defer delete(glsl, context.allocator)
	testing.expectf(t, strings.contains(glsl, "bf_triplanar("), "triplanar helper call:\n%s", glsl)
}

@(test)
test_output_triplanar_leaves_explicit_uvs_alone :: proc(t: ^testing.T) {
	model := test_component_model()
	defer level_material_test_clear(&model)
	model.policy.type_compatible = level_material_type_compatible

	sampler := CGUI.Graph_Add_Typed_Node(&model, "Texture Sampler", {0, 0})
	CGUI.Graph_Set_Config_Value(
		&model, sampler, LEVEL_MATERIAL_TEXTURE_KEY, CGUI.Graph_Value("textures/rock.btex"),
	)
	uv := CGUI.Graph_Add_Typed_Node(&model, "Texture Coordinates", {0, -120})
	out := CGUI.Graph_Add_Typed_Node(&model, LEVEL_MATERIAL_GRAPH_OUTPUT, {300, 0})
	CGUI.Graph_Set_Config_Value(&model, out, LEVEL_MATERIAL_TRIPLANAR_KEY, CGUI.Graph_Value(true))

	uv_out := test_output_port(&model, uv, "UV")
	sampler_uv := test_component_port(&model, sampler, "UV")
	testing.expect(t, uv_out != nil && sampler_uv != nil)
	if uv_out != nil && sampler_uv != nil {
		CGUI.Graph_Connect(&model, uv, uv_out.id, sampler, sampler_uv.id, {})
	}
	sampler_rgb := test_output_port(&model, sampler, "RGB")
	base := test_component_port(&model, out, "Base Colour")
	testing.expect(t, sampler_rgb != nil && base != nil)
	if sampler_rgb == nil || base == nil do return
	CGUI.Graph_Connect(&model, sampler, sampler_rgb.id, out, base.id, {})

	b: shader_graph.Builder
	shader_graph.builder_init(&b)
	defer shader_graph.builder_destroy(&b)

	mat, ok := level_material_graph_to_ir(&model, &b)
	testing.expect(t, ok, "the explicit-UV graph lowers")
	if mat == nil do return
	testing.expect(t, .Triplanar in mat.features, "the output feature still keys the variant")
	if mat.surface.base_colour != nil {
		value := mat.surface.base_colour
		if value.op == .Swizzle && value.a != nil do value = value.a
		testing.expect_value(t, value.op, shader_graph.Op.Texture_Sample)
	}
}

// test_expr_signature writes a stable fingerprint of an expression tree so two
// lowerings can be compared for structural equality.
@(private)
test_expr_signature :: proc(sig: ^strings.Builder, e: ^shader_graph.Expr) {
	if e == nil {
		strings.write_byte(sig, '_')
		return
	}
	fmt.sbprintf(
		sig, "(%d,%d,%.6g,%.6g,%.6g,%.6g,%d,%d,%s|",
		e.op, e.type, e.f[0], e.f[1], e.f[2], e.f[3], e.component, e.sampler, e.text,
	)
	test_expr_signature(sig, e.a)
	test_expr_signature(sig, e.b)
	test_expr_signature(sig, e.c)
	strings.write_byte(sig, ')')
}

// test_outputs_signature lowers every top-level output of `node` into one
// fingerprint. The caller owns the returned string.
@(private)
test_outputs_signature :: proc(model: ^CGUI.Node_Graph, node: CGUI.Graph_Node_ID) -> string {
	b: shader_graph.Builder
	shader_graph.builder_init(&b)
	defer shader_graph.builder_destroy(&b)

	samplers := make([dynamic]shader_graph.Sampler, 0, 4, b.alloc)
	ctx := Level_IR_Ctx {
		b        = &b,
		model    = model,
		samplers = &samplers,
		memo     = make(map[Level_IR_Key]^shader_graph.Expr, 32, b.alloc),
	}

	sig := strings.builder_make()
	ptr := CGUI.Node_Graph_Node_Of(model, node)
	if ptr != nil {
		for &port in ptr.ports {
			if !port.alive || port.direction != .Output || port.component_of.index != 0 do continue
			test_expr_signature(&sig, level_material_ir_output(&ctx, node, port.id))
			strings.write_byte(&sig, ';')
		}
	}
	// Sampler paths are part of the lowered result too (a Texture Object wired
	// into a sampler changes the bound texture without changing the op tree).
	for s in samplers {
		strings.write_string(&sig, s.path)
		strings.write_byte(&sig, ';')
	}
	return strings.to_string(sig)
}

// test_input_default_type lowers an unconnected input pin and reports its IR
// type, so a default with the wrong width (a vec4 pin lowered as vec3) fails.
@(private)
test_input_default_type :: proc(
	model: ^CGUI.Node_Graph,
	node: CGUI.Graph_Node_ID,
	name: string,
) -> (shader_graph.Value_Type, bool) {
	b: shader_graph.Builder
	shader_graph.builder_init(&b)
	defer shader_graph.builder_destroy(&b)
	samplers := make([dynamic]shader_graph.Sampler, 0, 2, b.alloc)
	ctx := Level_IR_Ctx {
		b        = &b,
		model    = model,
		samplers = &samplers,
		memo     = make(map[Level_IR_Key]^shader_graph.Expr, 4, b.alloc),
	}
	ptr := CGUI.Node_Graph_Node_Of(model, node)
	if ptr == nil do return .F32, false
	e := level_material_ir_input(&ctx, ptr, name)
	if e == nil do return .F32, false
	return e.type, true
}

// test_make_probe adds a source node whose output type matches `type` and whose
// value differs from every catalog default, so a wired input is observable.
@(private)
test_make_probe :: proc(model: ^CGUI.Node_Graph, type: string) -> (CGUI.Graph_Node_ID, CGUI.Graph_Port_ID) {
	switch type {
	case LEVEL_MATERIAL_FLOAT:
		n := CGUI.Graph_Add_Typed_Node(model, "Constant", {0, -160})
		CGUI.Graph_Set_Config_Value(model, n, "value", CGUI.Graph_Value(f32(0.321)))
		if p := test_output_port(model, n, "Value"); p != nil do return n, p.id
	case LEVEL_MATERIAL_VEC2:
		n := CGUI.Graph_Add_Typed_Node(model, "Texture Coordinates", {0, -160})
		CGUI.Graph_Set_Config_Value(model, n, "uv_scale", CGUI.Graph_Value(f32(2)))
		if p := test_output_port(model, n, "UV"); p != nil do return n, p.id
	case LEVEL_MATERIAL_VEC3:
		n := CGUI.Graph_Add_Typed_Node(model, "Colour", {0, -160})
		CGUI.Graph_Set_Config_Value(model, n, "value", CGUI.Graph_Value(CGUI.RGBA(0.13, 0.37, 0.59, 1)))
		if p := test_output_port(model, n, "Colour"); p != nil do return n, p.id
	case LEVEL_MATERIAL_VEC4:
		n := CGUI.Graph_Add_Typed_Node(model, "Triplanar Texture", {0, -160})
		CGUI.Graph_Set_Config_Value(
			model, n, LEVEL_MATERIAL_TEXTURE_KEY, CGUI.Graph_Value("textures/probe_in.btex"),
		)
		if p := test_output_port(model, n, "RGBA"); p != nil do return n, p.id
	case LEVEL_MATERIAL_TEXTURE2D:
		n := CGUI.Graph_Add_Typed_Node(model, "Texture Object", {0, -160})
		CGUI.Graph_Set_Config_Value(
			model, n, LEVEL_MATERIAL_TEXTURE_KEY, CGUI.Graph_Value("textures/probe_in.btex"),
		)
		if p := test_output_port(model, n, "Texture"); p != nil do return n, p.id
	case LEVEL_MATERIAL_MATERIALATTRS:
		n := CGUI.Graph_Add_Typed_Node(model, "Make Material Attributes", {0, -160})
		c := CGUI.Graph_Add_Typed_Node(model, "Constant3Vector", {0, -320})
		CGUI.Graph_Set_Config_Value(model, c, "value", CGUI.Graph_Value(CGUI.RGBA(0.13, 0.37, 0.59, 1)))
		if src := test_output_port(model, c, "RGB"); src != nil {
			if dst := test_component_port(model, n, "Base Colour"); dst != nil {
				CGUI.Graph_Connect(model, c, src.id, n, dst.id, {})
			}
		}
		if p := test_output_port(model, n, "Material Attributes"); p != nil do return n, p.id
	case "":
		// Wildcard float-vector pins accept a scalar probe.
		n := CGUI.Graph_Add_Typed_Node(model, "Constant", {0, -160})
		CGUI.Graph_Set_Config_Value(model, n, "value", CGUI.Graph_Value(f32(0.321)))
		if p := test_output_port(model, n, "Value"); p != nil do return n, p.id
	}
	return CGUI.INVALID_GRAPH_NODE_ID, CGUI.INVALID_GRAPH_PORT_ID
}

// test_material_probe_scaffold sets the config a node needs before its input
// pins are actually read. A sampler needs a texture; Texture Variation needs an
// upstream sampler so its UV and Scale pins are consumed.
@(private)
test_material_probe_scaffold :: proc(model: ^CGUI.Node_Graph, node: CGUI.Graph_Node_ID, type_name: string) {
	switch type_name {
	case "Texture Sampler", "Texture Sample Parameter 2D", "Triplanar Texture":
		CGUI.Graph_Set_Config_Value(
			model, node, LEVEL_MATERIAL_TEXTURE_KEY, CGUI.Graph_Value("textures/probe.btex"),
		)
	case LEVEL_MATERIAL_VARIATION_TYPE:
		sampler := CGUI.Graph_Add_Typed_Node(model, "Texture Sampler", {0, -160})
		CGUI.Graph_Set_Config_Value(
			model, sampler, LEVEL_MATERIAL_TEXTURE_KEY, CGUI.Graph_Value("textures/probe.btex"),
		)
		src := test_output_port(model, sampler, "RGB")
		dst := test_component_port(model, node, "Texture")
		if src != nil && dst != nil {
			CGUI.Graph_Connect(model, sampler, src.id, node, dst.id, {})
		}
	}
}

// test_input_probe_changes_ir rebuilds the graph for one node, lowers it, wires
// a matching-type probe into `pin_name`, and asserts at least one output changes.
// It also checks the unconnected default has the pin's declared width.
@(private)
test_input_probe_changes_ir :: proc(t: ^testing.T, type_name, pin_name, pin_type: string) {
	model := test_component_model()
	defer level_material_test_clear(&model)
	model.policy.type_compatible = level_material_type_compatible

	node := CGUI.Graph_Add_Typed_Node(&model, type_name, {0, 0})
	testing.expectf(t, node.index != 0, "%s node should exist", type_name)
	if node.index == 0 do return
	test_material_probe_scaffold(&model, node, type_name)

	if want, known := test_pin_value_type(pin_type); known {
		if got, ok := test_input_default_type(&model, node, pin_name); ok {
			testing.expectf(
				t, got == want, "%s input %q default is %v, want %v",
				type_name, pin_name, got, want,
			)
		}
	}

	baseline := test_outputs_signature(&model, node)
	defer delete(baseline)

	probe_node, probe_port := test_make_probe(&model, pin_type)
	pin := test_component_port(&model, node, pin_name)
	testing.expectf(t, pin != nil && probe_port.index != 0, "%s input %q has a probe", type_name, pin_name)
	if pin == nil || probe_port.index == 0 do return

	wire := CGUI.Graph_Connect(&model, probe_node, probe_port, node, pin.id, {})
	testing.expectf(
		t, wire.index != 0, "%s input %q accepts a %s probe", type_name, pin_name, pin_type,
	)
	if wire.index == 0 do return

	probe := test_outputs_signature(&model, node)
	defer delete(probe)
	testing.expectf(
		t, baseline != probe, "%s input %q must change the lowered output", type_name, pin_name,
	)
}

// Every data input pin of every catalog node must be consumed by its lowering:
// wiring a value into it has to change the lowered tree.
@(test)
test_material_input_pins_change_ir :: proc(t: ^testing.T) {
	model := test_component_model()
	defer level_material_test_clear(&model)

	checked := 0
	for type in model.types {
		if type.name == LEVEL_MATERIAL_GRAPH_OUTPUT || type.name == LEVEL_MATERIAL_PBR_OUTPUT do continue
		for input in type.inputs {
			// Texture Variation's Texture pin takes a sampler, which the dedicated
			// sampler-through test already covers; probing it with a colour would
			// just exercise the neutral fallback.
			if type.name == LEVEL_MATERIAL_VARIATION_TYPE && input.name == "Texture" do continue
			checked += 1
			test_input_probe_changes_ir(t, type.name, input.name, input.type)
		}
	}
	testing.expectf(t, checked >= 30, "the input probe check should cover every input pin, got %d", checked)
}

// Every registered catalog node must have a lowering case. A missing case sets
// ctx.failed, which the editor reports as an unsupported node.
@(test)
test_material_catalog_every_node_lowers :: proc(t: ^testing.T) {
	model := test_component_model()
	defer level_material_test_clear(&model)
	model.policy.type_compatible = level_material_type_compatible

	b: shader_graph.Builder
	shader_graph.builder_init(&b)
	defer shader_graph.builder_destroy(&b)

	samplers := make([dynamic]shader_graph.Sampler, 0, 4, b.alloc)
	ctx := Level_IR_Ctx {
		b        = &b,
		model    = &model,
		samplers = &samplers,
		memo     = make(map[Level_IR_Key]^shader_graph.Expr, 32, b.alloc),
	}

	// Every alive output pin must lower, including the per-channel component pins
	// a vector output exposes (RGBA.R, RGB.X, ...). A component pin lowers through
	// its parent, so this also exercises the split path. The lowered expression
	// must keep the pin's value type.
	types_checked := 0
	pins_checked := 0
	for type in model.types {
		if type.name == LEVEL_MATERIAL_GRAPH_OUTPUT || type.name == LEVEL_MATERIAL_PBR_OUTPUT do continue
		node := CGUI.Graph_Add_Typed_Node(&model, type.name, {0, 0})
		ptr := CGUI.Node_Graph_Node_Of(&model, node)
		if ptr == nil do continue
		types_checked += 1
		for &port in ptr.ports {
			if !port.alive || port.direction != .Output do continue
			pins_checked += 1
			ctx.failed = false
			e := level_material_ir_output(&ctx, node, port.id)
			testing.expectf(
				t, e != nil && !ctx.failed,
				"%s output %q must lower (failed=%v)", type.name, port.name, ctx.failed,
			)
			if e != nil {
				if want, known := test_pin_value_type(port.type); known {
					testing.expectf(
						t, e.type == want, "%s output %q lowers to %v, want %v",
						type.name, port.name, e.type, want,
					)
				}
			}
		}
	}
	testing.expectf(t, types_checked >= 30, "the catalog check should cover every node type, got %d", types_checked)
	testing.expectf(t, pins_checked > types_checked, "the catalog check should cover component pins too, got %d pins", pins_checked)
}

// Each Splat Map layer pin must sample its own layer from terrain world XZ,
// independent of any material UV scaling.
@(test)
test_splat_map_layers_yield_their_own_mask_at_world_xz :: proc(t: ^testing.T) {
	model := test_component_model()
	defer level_material_test_clear(&model)
	model.policy.type_compatible = level_material_type_compatible

	old_splat := LEVEL_DOC_VALUE.terrain.splat
	defer {
		level_splat_clear(&LEVEL_DOC_VALUE.terrain.splat, context.allocator)
		LEVEL_DOC_VALUE.terrain.splat = old_splat
	}
	LEVEL_DOC_VALUE.terrain.splat = {}
	testing.expect(t, level_splat_reserve(&LEVEL_DOC_VALUE.terrain.splat, 4, 4, context.allocator))
	_, _ = level_splat_add_layer(&LEVEL_DOC_VALUE.terrain.splat)
	_, _ = level_splat_add_layer(&LEVEL_DOC_VALUE.terrain.splat)
	level_splat_set_layer_name(&LEVEL_DOC_VALUE.terrain.splat, 1, "Grass")
	level_splat_set_layer_name(&LEVEL_DOC_VALUE.terrain.splat, 2, "Rock")

	splat := CGUI.Graph_Add_Typed_Node(&model, "Splat Map", {0, 0})
	level_material_splat_set_ports(&model, splat)
	out := CGUI.Graph_Add_Typed_Node(&model, LEVEL_MATERIAL_GRAPH_OUTPUT, {300, 0})

	rock_pin := test_output_port(&model, splat, "Rock")
	roughness := test_component_port(&model, out, "Roughness")
	testing.expect(t, rock_pin != nil && roughness != nil)
	if rock_pin == nil || roughness == nil do return
	CGUI.Graph_Connect(&model, splat, rock_pin.id, out, roughness.id, {})

	b: shader_graph.Builder
	shader_graph.builder_init(&b)
	defer shader_graph.builder_destroy(&b)

	mat, ok := level_material_graph_to_ir(&model, &b)
	testing.expect(t, ok, "the splat graph lowers")
	if mat == nil do return
	value := mat.surface.roughness
	testing.expect(t, value != nil && value.op == shader_graph.Op.Splat_Layer)
	if value == nil || value.op != .Splat_Layer do return
	testing.expect_value(t, value.component, u8(2))
	if value.a != nil {
		testing.expect_value(t, value.a.op, shader_graph.Op.Swizzle)
		testing.expect_value(t, value.a.text, "xz")
		if value.a.a != nil {
			testing.expect_value(t, value.a.a.op, shader_graph.Op.World_Pos)
		}
	}
}

// The Triplanar Texture node's Normal output is world-space; the terrain sink
// must not run it through the tangent TBN.
@(test)
test_triplanar_normal_uses_world_space :: proc(t: ^testing.T) {
	model := test_component_model()
	defer level_material_test_clear(&model)
	model.policy.type_compatible = level_material_type_compatible

	tri := CGUI.Graph_Add_Typed_Node(&model, "Triplanar Texture", {0, 0})
	CGUI.Graph_Set_Config_Value(
		&model, tri, LEVEL_MATERIAL_TEXTURE_KEY, CGUI.Graph_Value("textures/rock.btex"),
	)
	out := CGUI.Graph_Add_Typed_Node(&model, LEVEL_MATERIAL_GRAPH_OUTPUT, {300, 0})

	tri_normal := test_output_port(&model, tri, "Normal")
	normal_in := test_component_port(&model, out, "Normal Tangent")
	testing.expect(t, tri_normal != nil && normal_in != nil)
	if tri_normal == nil || normal_in == nil do return
	CGUI.Graph_Connect(&model, tri, tri_normal.id, out, normal_in.id, {})

	b: shader_graph.Builder
	shader_graph.builder_init(&b)
	defer shader_graph.builder_destroy(&b)

	mat, ok := level_material_graph_to_ir(&model, &b)
	testing.expect(t, ok, "the triplanar normal graph lowers")
	if mat == nil do return
	testing.expect(t, .Normal_World in mat.features, "a triplanar normal sets the world-space bit")

	for &s in mat.samplers do s.bindless = 1
	glsl := shader_graph.emit_terrain_fragment(mat, context.allocator)
	defer delete(glsl, context.allocator)
	testing.expectf(t, strings.contains(glsl, "vec3 bf_N = normalize(bf_nt);"), "world normal path:\n%s", glsl)
	testing.expect(t, !strings.contains(glsl, "bf_T * bf_nt.x"))
}

// Anisotropy must reach the GGX distribution as a real anisotropic term, and
// zero anisotropy must reduce to the isotropic form.
@(test)
test_anisotropy_reaches_the_ggx_term :: proc(t: ^testing.T) {
	model := test_component_model()
	defer level_material_test_clear(&model)
	model.policy.type_compatible = level_material_type_compatible

	one := CGUI.Graph_Add_Typed_Node(&model, "Constant", {0, 0})
	CGUI.Graph_Set_Config_Value(&model, one, "value", CGUI.Graph_Value(f32(1)))
	out := CGUI.Graph_Add_Typed_Node(&model, LEVEL_MATERIAL_GRAPH_OUTPUT, {300, 0})

	value := test_output_port(&model, one, "Value")
	aniso := test_component_port(&model, out, "Anisotropy")
	testing.expect(t, value != nil && aniso != nil)
	if value == nil || aniso == nil do return
	CGUI.Graph_Connect(&model, one, value.id, out, aniso.id, {})

	b: shader_graph.Builder
	shader_graph.builder_init(&b)
	defer shader_graph.builder_destroy(&b)

	mat, ok := level_material_graph_to_ir(&model, &b)
	testing.expect(t, ok, "the anisotropy graph lowers")
	if mat == nil do return

	glsl := shader_graph.emit_terrain_fragment(mat, context.allocator)
	defer delete(glsl, context.allocator)
	testing.expectf(t, strings.contains(glsl, "bf_anisotropy = clamp(1"), "anisotropy value:\n%s", glsl)
	// The shared terrain lighting helper receives the anisotropy term and the
	// tangent frame so the GGX lobe stretches along the authored direction.
	testing.expect(t, strings.contains(glsl, "bf_anisotropy, bf_T, bf_B"))
	testing.expect(t, strings.contains(glsl, "bf_terrain_direct(bf_ctx"))
}

// Opacity Mask must become a real alpha-test discard at the output's cutoff.
@(test)
test_opacity_mask_emits_alpha_discard :: proc(t: ^testing.T) {
	model := test_component_model()
	defer level_material_test_clear(&model)
	model.policy.type_compatible = level_material_type_compatible

	mask := CGUI.Graph_Add_Typed_Node(&model, "Constant", {0, 0})
	CGUI.Graph_Set_Config_Value(&model, mask, "value", CGUI.Graph_Value(f32(0.5)))
	out := CGUI.Graph_Add_Typed_Node(&model, LEVEL_MATERIAL_GRAPH_OUTPUT, {300, 0})
	CGUI.Graph_Set_Config_Value(
		&model, out, LEVEL_MATERIAL_ALPHA_CUTOFF_KEY, CGUI.Graph_Value(f32(0.25)),
	)

	value := test_output_port(&model, mask, "Value")
	mask_in := test_component_port(&model, out, "Opacity Mask")
	testing.expect(t, value != nil && mask_in != nil)
	if value == nil || mask_in == nil do return
	CGUI.Graph_Connect(&model, mask, value.id, out, mask_in.id, {})

	b: shader_graph.Builder
	shader_graph.builder_init(&b)
	defer shader_graph.builder_destroy(&b)

	mat, ok := level_material_graph_to_ir(&model, &b)
	testing.expect(t, ok, "the opacity-mask graph lowers")
	if mat == nil do return
	testing.expect(t, .Alpha_Test in mat.features, "opacity mask sets the alpha-test bit")
	testing.expect_value(t, mat.alpha_cutoff, f32(0.25))

	glsl := shader_graph.emit_terrain_fragment(mat, context.allocator)
	defer delete(glsl, context.allocator)
	testing.expectf(t, strings.contains(glsl, "discard;"), "alpha test discard:\n%s", glsl)
	testing.expect(t, strings.contains(glsl, "0.25"))
}

// The packed-channel helper nodes lower into the shader graph, and Porosity is
// exposed as a material output wired through the surface IR to the fragment.
@(test)
test_packed_channel_nodes_and_porosity_output :: proc(t: ^testing.T) {
	model := test_component_model()
	defer level_material_test_clear(&model)
	model.policy.type_compatible = level_material_type_compatible

	sampler := CGUI.Graph_Add_Typed_Node(&model, "Texture Sampler", {0, 0})
	CGUI.Graph_Set_Config_Value(
		&model, sampler, LEVEL_MATERIAL_TEXTURE_KEY, CGUI.Graph_Value("textures/pack.btex"),
	)
	derive_normal := CGUI.Graph_Add_Typed_Node(&model, "Derive Normal Z", {0, 200})
	split_pack := CGUI.Graph_Add_Typed_Node(&model, "Separate AO & Specular", {0, 400})
	CGUI.Graph_Set_Config_Value(&model, split_pack, "Contrast", CGUI.Graph_Value(f32(2)))
	derive_porosity := CGUI.Graph_Add_Typed_Node(&model, "Derive Porosity", {0, 600})
	out := CGUI.Graph_Add_Typed_Node(&model, LEVEL_MATERIAL_GRAPH_OUTPUT, {400, 0})

	sampler_r := test_output_component(&model, sampler, "RGBA", "R")
	sampler_g := test_output_component(&model, sampler, "RGBA", "G")
	derive_r := test_component_port(&model, derive_normal, "R")
	derive_g := test_component_port(&model, derive_normal, "G")
	derive_out := test_output_port(&model, derive_normal, "Normal")
	normal_in := test_component_port(&model, out, "Normal Tangent")
	testing.expect(
		t,
		sampler_r != nil && sampler_g != nil && derive_r != nil && derive_g != nil &&
		derive_out != nil && normal_in != nil,
		"Derive Normal Z takes R and G and outputs Normal",
	)
	if sampler_r != nil && derive_r != nil {
		CGUI.Graph_Connect(&model, sampler, sampler_r.id, derive_normal, derive_r.id, {})
	}
	if sampler_g != nil && derive_g != nil {
		CGUI.Graph_Connect(&model, sampler, sampler_g.id, derive_normal, derive_g.id, {})
	}
	if derive_out != nil && normal_in != nil {
		CGUI.Graph_Connect(&model, derive_normal, derive_out.id, out, normal_in.id, {})
	}

	pack_value := test_component_port(&model, split_pack, "Value")
	ao_out := test_output_port(&model, split_pack, "AO")
	spec_out := test_output_port(&model, split_pack, "Specular")
	ao_in := test_component_port(&model, out, "AO")
	spec_in := test_component_port(&model, out, "Specular")
	porosity_metallic := test_component_port(&model, derive_porosity, "Metallic")
	porosity_out := test_output_port(&model, derive_porosity, "Porosity")
	porosity_in := test_component_port(&model, out, "Porosity")
	testing.expect(
		t,
		pack_value != nil && ao_out != nil && spec_out != nil && ao_in != nil && spec_in != nil &&
		porosity_metallic != nil && porosity_out != nil && porosity_in != nil,
		"packed split and porosity pins exist",
	)
	if sampler_r != nil && pack_value != nil {
		CGUI.Graph_Connect(&model, sampler, sampler_r.id, split_pack, pack_value.id, {})
	}
	if ao_out != nil && ao_in != nil {
		CGUI.Graph_Connect(&model, split_pack, ao_out.id, out, ao_in.id, {})
	}
	if spec_out != nil && spec_in != nil {
		CGUI.Graph_Connect(&model, split_pack, spec_out.id, out, spec_in.id, {})
	}
	if sampler_g != nil && porosity_metallic != nil {
		CGUI.Graph_Connect(&model, sampler, sampler_g.id, derive_porosity, porosity_metallic.id, {})
	}
	if porosity_out != nil && porosity_in != nil {
		CGUI.Graph_Connect(&model, derive_porosity, porosity_out.id, out, porosity_in.id, {})
	}

	b: shader_graph.Builder
	shader_graph.builder_init(&b)
	defer shader_graph.builder_destroy(&b)
	mat, ok := level_material_graph_to_ir(&model, &b)
	testing.expect(t, ok, "the packed-channel graph lowers")
	if mat == nil do return

	if mat.surface.normal_tangent == nil {
		testing.expect(t, false, "normal tangent lowers from Derive Normal Z")
	} else {
		testing.expect_value(t, mat.surface.normal_tangent.op, shader_graph.Op.Normalize)
	}
	if mat.surface.ao == nil {
		testing.expect(t, false, "AO lowers from Separate AO & Specular")
	} else {
		testing.expect_value(t, mat.surface.ao.op, shader_graph.Op.One_Minus)
	}
	if mat.surface.specular == nil {
		testing.expect(t, false, "Specular lowers from Separate AO & Specular")
	} else {
		testing.expect_value(t, mat.surface.specular.op, shader_graph.Op.Clamp)
	}
	if mat.surface.porosity == nil {
		testing.expect(t, false, "Porosity lowers from Derive Porosity")
	} else {
		testing.expect_value(t, mat.surface.porosity.op, shader_graph.Op.Clamp)
	}

	for &s in mat.samplers do s.bindless = 1
	glsl := shader_graph.emit_terrain_fragment(mat, context.allocator)
	defer delete(glsl, context.allocator)
	testing.expectf(t, strings.contains(glsl, "bf_porosity"), "porosity reaches the fragment:\n%s", glsl)
}
