// Material graph preview provider for the shared Preview panel. The active
// material graph's baked PBR material is cached by graph revision and handed to
// the Preview panel, which renders it on the selected preview primitive.
package BF_Editor_Level

import "base:runtime"

import CoreEditor "../../Core/Editor"
import CGUI "../../Modules/BF_UI/facade"
import formats "../../Shared/Asset_Formats"

@(private)
LEVEL_PREVIEW_MATERIAL_CACHE :: struct {
	initialized:        bool,
	graph:              CGUI.Widget_ID,
	revision:           u64,
	generation:         u64,
	valid:              bool,
	name:               string,
	texture_sources:    [formats.BMAT_SLOT_COUNT]string,
	base_color_factor:  [4]f32,
	emissive_factor:    [3]f32,
	emissive_strength:  f32,
	metallic_factor:    f32,
	roughness_factor:   f32,
	occlusion_strength: f32,
	transparent:        bool,
}

@(private)
LEVEL_PREVIEW_MATERIAL := LEVEL_PREVIEW_MATERIAL_CACHE{}
@(private)
LEVEL_PREVIEW_GENERATION: u64

@(private)
level_preview_material_cache_free :: proc() {
	cache := &LEVEL_PREVIEW_MATERIAL
	level_string_own(&cache.name, "", EXT.allocator)
	for &source in cache.texture_sources {
		level_string_own(&source, "", EXT.allocator)
	}
	cache^ = {}
}

@(private)
level_preview_fill_material :: proc(
	cache: ^LEVEL_PREVIEW_MATERIAL_CACHE,
	out: ^CoreEditor.Editor_Preview_Material,
) {
	out^ = {}
	out.revision = cache.generation
	out.base_color_factor = cache.base_color_factor
	out.emissive_factor = cache.emissive_factor
	out.emissive_strength = cache.emissive_strength
	out.metallic_factor = cache.metallic_factor
	out.roughness_factor = cache.roughness_factor
	out.occlusion_strength = cache.occlusion_strength
	out.transparent = cache.transparent
	for slot in 0 ..< formats.BMAT_SLOT_COUNT {
		source := cache.texture_sources[slot]
		if len(source) == 0 do continue
		out.texture_sources[slot] = CoreEditor.Editor_String {
			data = raw_data(source),
			len  = u32(len(source)),
		}
	}
}

@(private)
level_preview_material_provider :: proc "c" (
	user: rawptr,
	out: ^CoreEditor.Editor_Preview_Material,
) -> bool {
	context = runtime.default_context()
	_ = user
	if out == nil do return false

	common: ^LEVEL_MATERIAL_COMMON = nil
	if LEVEL_MATERIAL_FILE.built && level_widget_shown(LEVEL_MATERIAL_FILE.panel) {
		common = &LEVEL_MATERIAL_FILE.common
	} else if LEVEL_MATERIAL.built && level_widget_shown(LEVEL_MATERIAL.panel) {
		common = &LEVEL_MATERIAL.common
	}
	if common == nil || common.gui == nil || common.graph.index == 0 do return false

	revision := CGUI.node_graph_revision(common.gui, common.graph)
	cache := &LEVEL_PREVIEW_MATERIAL
	if cache.initialized && cache.graph == common.graph && cache.revision == revision {
		if !cache.valid do return false
		level_preview_fill_material(cache, out)
		return true
	}

	cache.initialized = true
	cache.graph = common.graph
	cache.revision = revision
	cache.valid = false

	text := CGUI.node_graph_save(common.gui, common.graph)
	if len(text) == 0 do return false
	defer delete(text)

	bake := formats.material_graph_bake_text(text, "preview", EXT.allocator, preview = true)
	defer formats.material_graph_bake_destroy(&bake, EXT.allocator)
	if !bake.ok do return false

	input := formats.bmat_material_input_from_graph_source(&bake.source)
	level_string_own(&cache.name, input.name, EXT.allocator)
	for slot in 0 ..< formats.BMAT_SLOT_COUNT {
		level_string_own(&cache.texture_sources[slot], input.texture_sources[slot], EXT.allocator)
	}
	cache.base_color_factor = input.base_color_factor
	cache.emissive_factor = input.emissive_factor
	cache.emissive_strength = input.emissive_strength
	cache.metallic_factor = input.metallic_factor
	cache.roughness_factor = input.roughness_factor
	cache.occlusion_strength = input.occlusion_strength
	cache.transparent = input.transparent
	LEVEL_PREVIEW_GENERATION += 1
	cache.generation = LEVEL_PREVIEW_GENERATION
	cache.valid = true

	level_preview_fill_material(cache, out)
	return true
}
