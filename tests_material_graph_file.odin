// Engine/src/Extensions/BF_Editor_Level/tests_material_graph_file.odin
//
// Imported material graphs: the shared text writer emits a CalcUI-loadable
// `.bgraph` with a PBR sink, the catalog exposes the pins the writer uses, and
// lowering carries the glTF factors/flags into the material IR.
package BF_Editor_Level

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import Core "../../Core"
import CGUI "../../Modules/BF_UI/facade"
import formats "../../Shared/Asset_Formats"
import shader_graph "../../Shared/Shader_Graph"

@(private)
test_import_material_source :: proc() -> formats.Material_Graph_Source {
	src := formats.Material_Graph_Source {
		name               = "Brick Wall.001",
		base_color_factor  = {0.8, 0.7, 0.6, 1},
		emissive_factor    = {0.2, 0.1, 0.05},
		emissive_strength  = 2,
		metallic_factor    = 0.5,
		roughness_factor   = 0.75,
		occlusion_strength = 0.8,
		double_sided       = true,
		transparent        = true,
	}
	src.texture_sources[formats.BMAT_SLOT_BASE_COLOR] = "textures/brick_base.btex"
	src.texture_sources[formats.BMAT_SLOT_NORMAL] = "textures/brick_normal.btex"
	src.texture_sources[formats.BMAT_SLOT_METALLIC_ROUGHNESS] = "textures/brick_mr.btex"
	src.texture_sources[formats.BMAT_SLOT_EMISSIVE] = "textures/brick_emissive.btex"
	src.texture_sources[formats.BMAT_SLOT_OCCLUSION] = "textures/brick_occ.btex"
	return src
}

@(test)
test_imported_material_graph_round_trip_and_lowers :: proc(t: ^testing.T) {
	src := test_import_material_source()
	text := formats.material_graph_build_text(src, context.allocator)
	defer delete(text, context.allocator)

	meta := formats.material_graph_metadata_parse(text, context.allocator)
	defer formats.material_graph_metadata_destroy(&meta, context.allocator)
	testing.expect(t, meta.is_material, "generated graph declares the Material kind")
	testing.expect_value(t, meta.material_name, src.name)

	model: CGUI.Node_Graph
	CGUI.Graph_Defaults(&model)
	level_material_graph_register_catalog(&model)
	defer level_material_test_clear(&model)
	model.policy.type_compatible = level_material_type_compatible

	testing.expect(t, CGUI.Graph_Load_Into(&model, text, true), "generated graph text loads")
	testing.expect_value(t, CGUI.Graph_Kind_Name(&model), LEVEL_MATERIAL_PBR_KIND)

	samplers := 0
	has_normal := false
	has_output := false
	for &node in model.nodes {
		if !node.alive do continue
		switch node.type_name {
		case "Texture Sampler": samplers += 1
		case "Normal Map":     has_normal = true
		case LEVEL_MATERIAL_PBR_OUTPUT: has_output = true
		}
	}
	testing.expect_value(t, samplers, 5)
	testing.expect(t, has_normal, "the normal texture is wired through Normal Map")
	testing.expect(t, has_output, "the graph has a PBR Material Output")

	out_node: ^CGUI.Graph_Node
	for &node in model.nodes {
		if node.alive && node.type_name == LEVEL_MATERIAL_PBR_OUTPUT {
			out_node = &node
			break
		}
	}
	if out_node != nil {
		if value, has := CGUI.Graph_Get_Config_Value(&model, out_node.id, LEVEL_MATERIAL_TRANSPARENT_KEY); has {
			transparent, ok := value.(bool)
			testing.expect(t, ok && transparent, "Transparent output config survives the round trip")
		} else {
			testing.expect(t, false, "the PBR output carries Transparent")
		}
		if value, has := CGUI.Graph_Get_Config_Value(&model, out_node.id, LEVEL_MATERIAL_DOUBLE_SIDED_KEY); has {
			double_sided, ok := value.(bool)
			testing.expect(t, ok && double_sided, "Double Sided output config survives the round trip")
		} else {
			testing.expect(t, false, "the PBR output carries Double Sided")
		}
	}

	b: shader_graph.Builder
	shader_graph.builder_init(&b)
	defer shader_graph.builder_destroy(&b)
	mat, ok := level_material_graph_to_ir(&model, &b)
	testing.expect(t, ok && mat != nil, "the imported material graph lowers")
	if mat == nil do return

	testing.expect_value(t, mat.bucket.domain, shader_graph.Domain.Geometry)
	testing.expect_value(t, mat.bucket.material_class, shader_graph.Material_Class.Transparent)
	testing.expect_value(t, mat.bucket.cull, shader_graph.Cull.None)
	testing.expect(t, .Normal_Map in mat.features, "normal topology is keyed")
	testing.expect(t, .Emissive in mat.features, "emissive topology is keyed")
	testing.expect(t, .Alpha_Blend in mat.features, "transparent topology is keyed")
	testing.expect(t, .Alpha_Test not_in mat.features, "BLEND is not alpha tested")
	testing.expect_value(t, len(mat.samplers), 5)

	testing.expect(t, mat.surface.base_colour != nil, "base colour lowers")
	if mat.surface.base_colour != nil {
		testing.expect_value(t, mat.surface.base_colour.op, shader_graph.Op.Mul)
	}
	testing.expect(t, mat.surface.normal_tangent != nil, "normal tangent lowers")
	if mat.surface.normal_tangent != nil {
		testing.expect_value(t, mat.surface.normal_tangent.op, shader_graph.Op.Normalize)
	}
	testing.expect(t, mat.surface.roughness != nil, "roughness lowers")
	if mat.surface.roughness != nil {
		testing.expect_value(t, mat.surface.roughness.op, shader_graph.Op.Mul)
	}
	testing.expect(t, mat.surface.metallic != nil, "metallic lowers")
	if mat.surface.metallic != nil {
		testing.expect_value(t, mat.surface.metallic.op, shader_graph.Op.Mul)
	}
	testing.expect(t, mat.surface.ao != nil, "occlusion lowers")
	if mat.surface.ao != nil {
		testing.expect_value(t, mat.surface.ao.op, shader_graph.Op.Mul)
	}
	testing.expect(t, mat.surface.opacity != nil, "opacity lowers")
	if mat.surface.opacity != nil {
		testing.expect_value(t, mat.surface.opacity.op, shader_graph.Op.Split)
	}
}

@(test)
test_imported_material_graph_untextured_preserves_factors_and_mask :: proc(t: ^testing.T) {
	src := formats.Material_Graph_Source {
		name              = "Cutout Plastic",
		base_color_factor = {0.2, 0.4, 0.6, 0.3},
		emissive_factor   = {0, 0, 0},
		emissive_strength = 1,
		metallic_factor   = 0,
		roughness_factor  = 0.4,
		alpha_tested      = true,
	}
	text := formats.material_graph_build_text(src, context.allocator)
	defer delete(text, context.allocator)

	model: CGUI.Node_Graph
	CGUI.Graph_Defaults(&model)
	level_material_graph_register_catalog(&model)
	defer level_material_test_clear(&model)
	model.policy.type_compatible = level_material_type_compatible
	testing.expect(t, CGUI.Graph_Load_Into(&model, text, true), "untextured graph loads")

	b: shader_graph.Builder
	shader_graph.builder_init(&b)
	defer shader_graph.builder_destroy(&b)
	mat, ok := level_material_graph_to_ir(&model, &b)
	testing.expect(t, ok && mat != nil, "untextured graph lowers")
	if mat == nil do return

	testing.expect_value(t, len(mat.samplers), 0)
	testing.expect_value(t, mat.bucket.domain, shader_graph.Domain.Geometry)
	testing.expect_value(t, mat.bucket.material_class, shader_graph.Material_Class.Opaque)
	testing.expect_value(t, mat.bucket.cull, shader_graph.Cull.Back)
	testing.expect(t, .Alpha_Test in mat.features, "MASK keys the alpha-test topology")
	testing.expect(t, .Alpha_Blend not_in mat.features, "MASK is not a blend")
	testing.expect(t, mat.surface.opacity_mask != nil, "the mask factor lowers to Opacity Mask")
	if mat.surface.opacity_mask != nil {
		testing.expect_value(t, mat.surface.opacity_mask.op, shader_graph.Op.F32)
		testing.expect_value(t, mat.surface.opacity_mask.f[0], f32(0.3))
	}
}

@(test)
test_material_graph_file_name_is_stable_and_safe :: proc(t: ^testing.T) {
	a := formats.material_graph_file_name("Brick Wall/01", context.allocator)
	defer delete(a, context.allocator)
	b := formats.material_graph_file_name("Brick Wall/01", context.allocator)
	defer delete(b, context.allocator)
	testing.expect_value(t, a, b)
	testing.expect_value(t, a, "Brick_Wall_01.bgraph")
	testing.expect(t, strings.has_suffix(a, formats.MATERIAL_GRAPH_EXTENSION))
	testing.expect(t, !strings.contains_rune(a, '/') && !strings.contains_rune(a, '\\'), "the file name is not a path")

	c := formats.material_graph_hashed_file_name("Brick Wall/01", context.allocator)
	defer delete(c, context.allocator)
	d := formats.material_graph_hashed_file_name("Brick_Wall_01", context.allocator)
	defer delete(d, context.allocator)
	testing.expect(t, c != d, "names that sanitize alike get distinct fallback files")

	rel := formats.material_graph_relative_path("Brick Wall/01", context.allocator)
	defer delete(rel, context.allocator)
	testing.expect(t, strings.has_prefix(rel, "graphs/materials/"))
	testing.expect(t, strings.has_suffix(rel, a))
}

@(test)
test_material_graph_metadata_rejects_other_graph_kinds :: proc(t: ^testing.T) {
	pcg := "graph version=1 kind=\"PCG\"\n"
	testing.expect(t, !formats.material_graph_text_is_material(pcg))
	terrain := "graph version=1 kind=\"Terrain\"\n"
	testing.expect(t, !formats.material_graph_text_is_material(terrain))
}

@(test)
test_material_pin_auto_conversion_rules :: proc(t: ^testing.T) {
	model := test_component_model()
	defer level_material_test_clear(&model)
	model.policy.type_compatible = level_material_type_compatible

	scalar := CGUI.Graph_Add_Typed_Node(&model, "Constant", {0, 0})
	vec2 := CGUI.Graph_Add_Typed_Node(&model, "Constant2Vector", {0, 100})
	vec3 := CGUI.Graph_Add_Typed_Node(&model, "Constant3Vector", {0, 200})
	sampler := CGUI.Graph_Add_Typed_Node(&model, "Texture Sampler", {0, 300})
	make := CGUI.Graph_Add_Typed_Node(&model, "Make Material Attributes", {0, 400})
	out := CGUI.Graph_Add_Typed_Node(&model, LEVEL_MATERIAL_PBR_OUTPUT, {400, 0})

	scalar_out := test_output_port(&model, scalar, "Value")
	vec2_out := test_output_port(&model, vec2, "RG")
	vec3_out := test_output_port(&model, vec3, "RGB")
	sampler_out := test_output_port(&model, sampler, "RGBA")
	attrs_out := test_output_port(&model, make, "Material Attributes")
	base := test_component_port(&model, out, "Base Colour")
	rough := test_component_port(&model, out, "Roughness")
	if scalar_out == nil || vec2_out == nil || vec3_out == nil ||
	   sampler_out == nil || attrs_out == nil || base == nil || rough == nil {
		testing.fail_now(t, "the conversion test pins should exist")
	}

	// Scalar replicates to a vector input.
	testing.expect(t, CGUI.Graph_Connect(&model, scalar, scalar_out.id, out, base.id, {}).index != 0,
		"a scalar replicating into Base Colour should connect")
	// A wider vector truncates to a narrower one.
	testing.expect(t, CGUI.Graph_Connect(&model, sampler, sampler_out.id, out, base.id, {}).index != 0,
		"RGBA truncating into Base Colour should connect")
	testing.expect(t, CGUI.Graph_Connect(&model, vec3, vec3_out.id, out, rough.id, {}).index != 0,
		"RGB truncating into a scalar should connect")
	// Widths that are not auto-convertible are rejected.
	testing.expect_value(t,
		CGUI.Graph_Connect(&model, vec2, vec2_out.id, out, base.id, {}).index, u32(0))
	testing.expect_value(t,
		CGUI.Graph_Connect(&model, make, attrs_out.id, out, base.id, {}).index, u32(0))
}

@(test)
test_extended_nodes_lower_and_emit :: proc(t: ^testing.T) {
	model := test_component_model()
	defer level_material_test_clear(&model)
	model.policy.type_compatible = level_material_type_compatible

	colour := CGUI.Graph_Add_Typed_Node(&model, "Constant3Vector", {0, 0})
	CGUI.Graph_Set_Config_Value(&model, colour, "value", CGUI.Graph_Value(CGUI.RGBA(0.2, 0.4, 0.6, 1)))
	panner := CGUI.Graph_Add_Typed_Node(&model, "Panner", {0, 150})
	sampler := CGUI.Graph_Add_Typed_Node(&model, "Texture Sampler", {200, 150})
	CGUI.Graph_Set_Config_Value(&model, sampler, LEVEL_MATERIAL_TEXTURE_KEY, CGUI.Graph_Value("textures/rock.btex"))
	fresnel := CGUI.Graph_Add_Typed_Node(&model, "Fresnel", {400, 0})
	out := CGUI.Graph_Add_Typed_Node(&model, LEVEL_MATERIAL_GRAPH_OUTPUT, {600, 0})
	CGUI.Graph_Set_Config_Value(&model, out, LEVEL_MATERIAL_SHADING_MODEL_KEY, CGUI.Graph_Value("Unlit"))

	colour_rgb := test_output_port(&model, colour, "RGB")
	panner_out := test_output_port(&model, panner, "Out")
	sampler_uv := test_component_port(&model, sampler, "UV")
	sampler_a := test_output_port(&model, sampler, "A")
	fresnel_out := test_output_port(&model, fresnel, "Out")
	base := test_component_port(&model, out, "Base Colour")
	rough := test_component_port(&model, out, "Roughness")
	metallic := test_component_port(&model, out, "Metallic")
	if colour_rgb == nil || panner_out == nil || sampler_uv == nil || sampler_a == nil ||
	   fresnel_out == nil || base == nil || rough == nil || metallic == nil {
		testing.fail_now(t, "the extended node pins should exist")
	}

	testing.expect(t, CGUI.Graph_Connect(&model, colour, colour_rgb.id, out, base.id, {}).index != 0)
	testing.expect(t, CGUI.Graph_Connect(&model, panner, panner_out.id, sampler, sampler_uv.id, {}).index != 0)
	testing.expect(t, CGUI.Graph_Connect(&model, sampler, sampler_a.id, out, metallic.id, {}).index != 0)
	testing.expect(t, CGUI.Graph_Connect(&model, fresnel, fresnel_out.id, out, rough.id, {}).index != 0)

	b: shader_graph.Builder
	shader_graph.builder_init(&b)
	defer shader_graph.builder_destroy(&b)
	mat, ok := level_material_graph_to_ir(&model, &b)
	testing.expect(t, ok && mat != nil, "the extended graph lowers")
	if mat == nil do return

	testing.expect(t, .Unlit in mat.features, "the Unlit shading model keys the feature")
	testing.expect(t, mat.surface.base_colour != nil && mat.surface.base_colour.op == shader_graph.Op.Vec3)
	testing.expect(t, mat.surface.roughness != nil && mat.surface.roughness.op == shader_graph.Op.Fresnel)
	if mat.surface.metallic != nil && mat.surface.metallic.op == shader_graph.Op.Split &&
	   mat.surface.metallic.a != nil && mat.surface.metallic.a.op == shader_graph.Op.Texture_Sample {
		sample := mat.surface.metallic.a
		if sample.a != nil && sample.a.op == shader_graph.Op.Mul && sample.a.a != nil {
			testing.expect_value(t, sample.a.a.op, shader_graph.Op.Add)
		}
	} else {
		testing.expect(t, false, "the sampler channel should lower through the panner UV")
	}

	for &s in mat.samplers do s.bindless = 1
	glsl := shader_graph.emit_terrain_fragment(mat, context.allocator)
	defer delete(glsl, context.allocator)
	testing.expectf(t, strings.contains(glsl, "bf_fresnel(v_normal,"), "glsl:\n%s", glsl)
	testing.expect(t, strings.contains(glsl, "bf_colour = bf_emissive"))
}

@(test)
test_texture_object_feeds_sampler_path :: proc(t: ^testing.T) {
	model := test_component_model()
	defer level_material_test_clear(&model)
	model.policy.type_compatible = level_material_type_compatible

	tex := CGUI.Graph_Add_Typed_Node(&model, "Texture Object", {0, 0})
	CGUI.Graph_Set_Config_Value(&model, tex, LEVEL_MATERIAL_TEXTURE_KEY, CGUI.Graph_Value("textures/obj.btex"))
	sampler := CGUI.Graph_Add_Typed_Node(&model, "Texture Sampler", {200, 0})
	out := CGUI.Graph_Add_Typed_Node(&model, LEVEL_MATERIAL_GRAPH_OUTPUT, {400, 0})

	tex_out := test_output_port(&model, tex, "Texture")
	sampler_tex := test_component_port(&model, sampler, "Tex")
	sampler_rgb := test_output_port(&model, sampler, "RGB")
	base := test_component_port(&model, out, "Base Colour")
	if tex_out == nil || sampler_tex == nil || sampler_rgb == nil || base == nil {
		testing.fail_now(t, "the texture object pins should exist")
	}
	testing.expect(t, CGUI.Graph_Connect(&model, tex, tex_out.id, sampler, sampler_tex.id, {}).index != 0)
	testing.expect(t, CGUI.Graph_Connect(&model, sampler, sampler_rgb.id, out, base.id, {}).index != 0)

	b: shader_graph.Builder
	shader_graph.builder_init(&b)
	defer shader_graph.builder_destroy(&b)
	mat, ok := level_material_graph_to_ir(&model, &b)
	testing.expect(t, ok && mat != nil, "the texture object graph lowers")
	if mat == nil do return
	testing.expect_value(t, len(mat.samplers), 1)
	if len(mat.samplers) == 1 {
		testing.expect_value(t, mat.samplers[0].path, "textures/obj.btex")
	}
}

@(test)
test_material_attributes_make_break_lower :: proc(t: ^testing.T) {
	model := test_component_model()
	defer level_material_test_clear(&model)
	model.policy.type_compatible = level_material_type_compatible

	colour := CGUI.Graph_Add_Typed_Node(&model, "Constant3Vector", {0, 0})
	CGUI.Graph_Set_Config_Value(&model, colour, "value", CGUI.Graph_Value(CGUI.RGBA(0.2, 0.4, 0.6, 1)))
	rough_const := CGUI.Graph_Add_Typed_Node(&model, "Constant", {0, 120})
	CGUI.Graph_Set_Config_Value(&model, rough_const, "value", CGUI.Graph_Value(f32(0.25)))
	make := CGUI.Graph_Add_Typed_Node(&model, "Make Material Attributes", {200, 0})
	brk := CGUI.Graph_Add_Typed_Node(&model, "Break Material Attributes", {400, 0})
	out := CGUI.Graph_Add_Typed_Node(&model, LEVEL_MATERIAL_GRAPH_OUTPUT, {600, 0})

	colour_rgb := test_output_port(&model, colour, "RGB")
	rough_out := test_output_port(&model, rough_const, "Value")
	make_base := test_component_port(&model, make, "Base Colour")
	make_rough := test_component_port(&model, make, "Roughness")
	make_attrs := test_output_port(&model, make, "Material Attributes")
	brk_attrs := test_component_port(&model, brk, "Material Attributes")
	brk_rough := test_output_port(&model, brk, "Roughness")
	out_attrs := test_component_port(&model, out, "Material Attributes")
	out_rough := test_component_port(&model, out, "Roughness")
	if colour_rgb == nil || rough_out == nil || make_base == nil || make_rough == nil ||
	   make_attrs == nil || brk_attrs == nil || brk_rough == nil || out_attrs == nil || out_rough == nil {
		testing.fail_now(t, "the material attribute pins should exist")
	}

	testing.expect(t, CGUI.Graph_Connect(&model, colour, colour_rgb.id, make, make_base.id, {}).index != 0)
	testing.expect(t, CGUI.Graph_Connect(&model, rough_const, rough_out.id, make, make_rough.id, {}).index != 0)
	testing.expect(t, CGUI.Graph_Connect(&model, make, make_attrs.id, out, out_attrs.id, {}).index != 0)
	testing.expect(t, CGUI.Graph_Connect(&model, make, make_attrs.id, brk, brk_attrs.id, {}).index != 0)
	testing.expect(t, CGUI.Graph_Connect(&model, brk, brk_rough.id, out, out_rough.id, {}).index != 0)

	b: shader_graph.Builder
	shader_graph.builder_init(&b)
	defer shader_graph.builder_destroy(&b)
	mat, ok := level_material_graph_to_ir(&model, &b)
	testing.expect(t, ok && mat != nil, "the material attributes graph lowers")
	if mat == nil do return
	testing.expect(t, mat.surface.base_colour != nil && mat.surface.base_colour.op == shader_graph.Op.Vec3,
		"Base Colour comes through the Make Material Attributes pin")
	testing.expect(t, mat.surface.roughness != nil && mat.surface.roughness.op == shader_graph.Op.F32,
		"Roughness comes through the Break Material Attributes pin")
	if mat.surface.roughness != nil {
		testing.expect_value(t, mat.surface.roughness.f[0], f32(0.25))
	}
}

@(test)
test_material_file_bake_apply_writes_materials_bmat :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_allocator := EXT.allocator
	old_settings := EXT.settings
	old_renderer := EXT.renderer
	old_ep := EXT.ep
	defer {
		EXT.allocator = old_allocator
		EXT.settings = old_settings
		EXT.renderer = old_renderer
		EXT.ep = old_ep
	}
	EXT.allocator = context.allocator
	EXT.renderer = nil
	EXT.ep = nil

	temp, temp_err := os.temp_directory(context.allocator)
	if temp_err != nil do return
	defer delete(temp, context.allocator)
	root, root_err := filepath.join({temp, "bf_material_file_bake"}, context.allocator)
	if root_err != nil do return
	defer {
		_ = os.remove_all(root)
		delete(root, context.allocator)
	}
	_ = os.remove_all(root)
	if os.make_directory_all(root) != nil do return

	bmat_path, bmat_err := filepath.join({root, "materials", "materials.bmat"}, context.allocator)
	if bmat_err != nil do return
	defer delete(bmat_path, context.allocator)
	other := formats.BMAT_MATERIAL_INPUT_DEFAULT
	other.name = "Other"
	other.base_color_factor = {0.1, 0.2, 0.3, 1}
	testing.expect(
		t, formats.bmat_file_upsert_material(bmat_path, other, context.allocator),
		"the seed material writes",
	)

	settings: Core.Project_Settings
	settings.asset_root = root
	settings.asset_root_absolute = root
	EXT.settings = &settings

	src := formats.Material_Graph_Source {
		name               = "Brick",
		base_color_factor  = {0.8, 0.7, 0.6, 1},
		emissive_factor    = {0, 0, 0},
		emissive_strength  = 1,
		metallic_factor    = 0.25,
		roughness_factor   = 0.5,
		occlusion_strength = 1,
	}
	src.texture_sources[formats.BMAT_SLOT_BASE_COLOR] = "textures/brick.btex"
	text := formats.material_graph_build_text(src, context.allocator)
	defer delete(text, context.allocator)
	graph_path, graph_err := filepath.join({root, "Brick.bgraph"}, context.allocator)
	if graph_err != nil do return
	defer delete(graph_path, context.allocator)
	if os.write_entire_file(graph_path, transmute([]byte)text) != nil do return

	testing.expect(
		t, level_material_file_bake_apply(graph_path),
		"the saved graph bakes into materials.bmat",
	)
	data, read_err := os.read_entire_file(bmat_path, context.allocator)
	if read_err != nil {
		testing.expect(t, false, "the baked container should be readable")
		return
	}
	defer delete(data, context.allocator)
	view, parsed := formats.bmat_view_parse(data, context.allocator)
	if !parsed {
		testing.expect(t, false, "the baked container should parse")
		return
	}
	defer formats.bmat_view_destroy(&view)
	testing.expect_value(t, len(view.materials), 2)
	if len(view.materials) != 2 do return
	found_other := false
	found_brick := false
	for &material in view.materials {
		name := formats.bmat_material_name(&view, &material)
		if name == "Other" {
			found_other = true
			testing.expect_value(t, formats.bmat_texture_source(&view, &material, formats.BMAT_SLOT_BASE_COLOR), "")
		} else if name == "Brick" {
			found_brick = true
			testing.expect_value(t, formats.bmat_texture_source(&view, &material, formats.BMAT_SLOT_BASE_COLOR), "textures/brick.btex")
			if abs(material.metallic_factor - 0.25) > 1e-4 || abs(material.roughness_factor - 0.5) > 1e-4 {
				testing.expect(t, false, "the baked material should carry the graph's factors")
			}
		}
	}
	testing.expect(t, found_other, "unrelated material entry is preserved")
	testing.expect(t, found_brick, "the baked material is present")
}

@(test)
test_material_slot_graph_source_and_container_bake :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_allocator := EXT.allocator
	old_settings := EXT.settings
	old_renderer := EXT.renderer
	old_ep := EXT.ep
	defer {
		EXT.allocator = old_allocator
		EXT.settings = old_settings
		EXT.renderer = old_renderer
		EXT.ep = old_ep
	}
	EXT.allocator = context.allocator
	EXT.renderer = nil
	EXT.ep = nil

	rel := level_material_file_slot_graph_source(
		"foliage/materials/birch.bmat", "bark", context.allocator,
	)
	defer delete(rel, context.allocator)
	testing.expect_value(t, rel, "graphs/materials/birch_bark.bgraph")

	temp, temp_err := os.temp_directory(context.allocator)
	if temp_err != nil do return
	defer delete(temp, context.allocator)
	root, root_err := filepath.join({temp, "bf_material_slot_bake"}, context.allocator)
	if root_err != nil do return
	defer {
		_ = os.remove_all(root)
		delete(root, context.allocator)
	}
	_ = os.remove_all(root)
	if os.make_directory_all(root) != nil do return

	container_path, container_err := filepath.join(
		{root, "foliage", "materials", "birch.bmat"}, context.allocator,
	)
	if container_err != nil do return
	defer delete(container_path, context.allocator)
	roots := formats.BMAT_MATERIAL_INPUT_DEFAULT
	roots.name = "roots"
	roots.base_color_factor = {0.1, 0.2, 0.3, 1}
	testing.expect(t, formats.bmat_file_upsert_material(container_path, roots, context.allocator))

	settings: Core.Project_Settings
	settings.asset_root = root
	settings.asset_root_absolute = root
	EXT.settings = &settings

	src := formats.Material_Graph_Source {
		name               = "bark",
		base_color_factor  = {0.7, 0.5, 0.3, 1},
		emissive_factor    = {0, 0, 0},
		emissive_strength  = 1,
		metallic_factor    = 0.1,
		roughness_factor   = 0.8,
		occlusion_strength = 1,
	}
	base_text := formats.material_graph_build_text(src, context.allocator)
	defer delete(base_text, context.allocator)
	nl := -1
	for i in 0 ..< len(base_text) {
		if base_text[i] == '\n' {
			nl = i
			break
		}
	}
	if nl < 0 do return
	text := fmt.aprintf(
		"%s\nmeta key=\"container\" value=\"foliage/materials/birch.bmat\"\n%s",
		base_text[:nl], base_text[nl + 1:], allocator = context.allocator,
	)
	defer delete(text, context.allocator)

	meta := formats.material_graph_metadata_parse(text, context.allocator)
	defer formats.material_graph_metadata_destroy(&meta, context.allocator)
	testing.expect_value(t, meta.container, "foliage/materials/birch.bmat")

	graph_path, graph_err := filepath.join(
		{root, "graphs", "materials", "birch_bark.bgraph"}, context.allocator,
	)
	if graph_err != nil do return
	defer delete(graph_path, context.allocator)
	if os.write_entire_file(graph_path, transmute([]byte)text) != nil do return

	testing.expect(t, level_material_file_bake_apply(graph_path))
	data, read_err := os.read_entire_file(container_path, context.allocator)
	if read_err != nil {
		testing.expect(t, false, "the slot container should be readable")
		return
	}
	defer delete(data, context.allocator)
	view, parsed := formats.bmat_view_parse(data, context.allocator)
	if !parsed {
		testing.expect(t, false, "the slot container should parse")
		return
	}
	defer formats.bmat_view_destroy(&view)
	testing.expect_value(t, len(view.materials), 2)
	if len(view.materials) != 2 do return
	found_roots := false
	found_bark := false
	for &material in view.materials {
		name := formats.bmat_material_name(&view, &material)
		if name == "roots" {
			found_roots = true
		} else if name == "bark" {
			found_bark = true
			if abs(material.base_color_factor[0] - 0.7) > 1e-4 {
				testing.expect(t, false, "the baked slot material carries the graph's colour")
			}
		}
	}
	testing.expect(t, found_roots, "unrelated material in the slot container is preserved")
	testing.expect(t, found_bark, "the slot material is baked into its own container")
}

@(test)
test_material_file_async_bake_request_applies_bmat :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_allocator := EXT.allocator
	old_settings := EXT.settings
	old_renderer := EXT.renderer
	old_ep := EXT.ep
	defer {
		level_material_bake_cancel_work()
		EXT.allocator = old_allocator
		EXT.settings = old_settings
		EXT.renderer = old_renderer
		EXT.ep = old_ep
	}
	level_material_bake_cancel_work()
	EXT.allocator = context.allocator
	EXT.renderer = nil
	EXT.ep = nil

	temp, temp_err := os.temp_directory(context.allocator)
	if temp_err != nil do return
	defer delete(temp, context.allocator)
	root, root_err := filepath.join({temp, "bf_material_file_async_bake"}, context.allocator)
	if root_err != nil do return
	defer {
		_ = os.remove_all(root)
		delete(root, context.allocator)
	}
	_ = os.remove_all(root)
	if os.make_directory_all(root) != nil do return

	settings: Core.Project_Settings
	settings.asset_root = root
	settings.asset_root_absolute = root
	EXT.settings = &settings

	src := formats.Material_Graph_Source {
		name               = "Brick",
		base_color_factor  = {0.8, 0.7, 0.6, 1},
		emissive_factor    = {0, 0, 0},
		emissive_strength  = 1,
		metallic_factor    = 0.25,
		roughness_factor   = 0.5,
		occlusion_strength = 1,
	}
	text := formats.material_graph_build_text(src, context.allocator)
	defer delete(text, context.allocator)
	graph_path, graph_err := filepath.join({root, "Brick.bgraph"}, context.allocator)
	if graph_err != nil do return
	defer delete(graph_path, context.allocator)
	if os.write_entire_file(graph_path, transmute([]byte)text) != nil do return

	testing.expect(t, level_material_file_bake_request(graph_path))
	for _ in 0 ..< 2000 {
		level_material_bake_consume(&LEVEL_MATERIAL_BAKE)
		level_material_bake_apply_ready()
		if !LEVEL_MATERIAL_BAKE.active && !LEVEL_MATERIAL_BAKE.pending &&
		   !LEVEL_MATERIAL_BAKE.ready {
			break
		}
		time.sleep(time.Millisecond)
	}

	bmat_path, bmat_err := filepath.join({root, "materials", "materials.bmat"}, context.allocator)
	if bmat_err != nil do return
	defer delete(bmat_path, context.allocator)
	data, read_err := os.read_entire_file(bmat_path, context.allocator)
	if read_err != nil {
		testing.expect(t, false, "the async bake should write materials.bmat")
		return
	}
	defer delete(data, context.allocator)
	view, parsed := formats.bmat_view_parse(data, context.allocator)
	if !parsed {
		testing.expect(t, false, "the async bake container should parse")
		return
	}
	defer formats.bmat_view_destroy(&view)
	found_brick := false
	for &material in view.materials {
		if formats.bmat_material_name(&view, &material) == "Brick" {
			found_brick = true
			break
		}
	}
	testing.expect(t, found_brick, "the async request bakes the material into materials.bmat")
}
