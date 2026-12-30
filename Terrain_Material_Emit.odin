// Engine/src/Extensions/BF_Editor_Level/Terrain_Material_Emit.odin
//
// Headless emit of a terrain material .bgraph. The editor lowers the graph while
// it has a GUI; offline tools (stress_map_gen) need the same current shader
// sources without opening the editor, so a saved .bmap can never carry a stale
// generated surface into a newer engine build.

package BF_Editor_Level

import "core:os"
import "core:strings"
import CGUI "../../Modules/BF_UI/facade"
import shader_graph "../../Shared/Shader_Graph"

// Terrain_Material_Emit owns the emitted placeholder GLSL sources and the
// sampler paths the runtime resolves at map load.
Terrain_Material_Emit :: struct {
	surface:  string,
	depth:    string,
	thermal:  string,
	samplers: []string,
	ok:       bool,
}

terrain_material_emit_destroy :: proc(result: ^Terrain_Material_Emit, allocator := context.allocator) {
	if result == nil do return
	if len(result.surface) > 0 do delete(result.surface, allocator)
	if len(result.depth) > 0 do delete(result.depth, allocator)
	if len(result.thermal) > 0 do delete(result.thermal, allocator)
	if result.samplers != nil {
		for path in result.samplers do delete(path, allocator)
		delete(result.samplers, allocator)
	}
	result^ = {}
}

// terrain_material_emit_from_graph_file lowers a terrain material graph file to
// IR and emits the bindless-placeholder surface/depth/thermal sources plus the
// sampler paths, matching the editor's Apply output.
terrain_material_emit_from_graph_file :: proc(
	graph_path: string,
	allocator := context.allocator,
) -> Terrain_Material_Emit {
	result: Terrain_Material_Emit
	if len(graph_path) == 0 do return result
	data, read_err := os.read_entire_file(graph_path, context.temp_allocator)
	if read_err != nil do return result

	model: CGUI.Node_Graph
	CGUI.Graph_Defaults(&model)
	defer CGUI.Graph_Free_Storage(&model)
	level_material_graph_register_catalog(&model)
	model.policy.type_compatible = level_material_type_compatible
	if !CGUI.Graph_Load_Into(&model, string(data), true) do return result
	level_material_migrate_config(&model)

	b: shader_graph.Builder
	shader_graph.builder_init(&b)
	defer shader_graph.builder_destroy(&b)

	mat, lowered := level_material_graph_to_ir(&model, &b)
	if mat == nil || !lowered do return result
	for &sampler, i in mat.samplers do sampler.bindless = shader_graph.bindless_placeholder(i)

	surface := shader_graph.emit_terrain_fragment(mat, context.temp_allocator)
	depth := shader_graph.emit_terrain_depth_fragment(mat, context.temp_allocator)
	thermal := shader_graph.emit_terrain_thermal_fragment(mat, context.temp_allocator)
	if len(surface) == 0 || len(depth) == 0 || len(thermal) == 0 do return result

	result.surface = strings.clone(surface, allocator)
	result.depth = strings.clone(depth, allocator)
	result.thermal = strings.clone(thermal, allocator)
	if len(mat.samplers) > 0 {
		result.samplers = make([]string, len(mat.samplers), allocator)
		for sampler, i in mat.samplers do result.samplers[i] = strings.clone(sampler.path, allocator)
	}
	result.ok = true
	return result
}
