// Tool_Api.odin
//
// Headless authoring surface for offline map tools (Engine/src/Tools/
// stress_map_gen). The tool builds `.bgraph` assets, the level document
// (terrain/splat/generators) and the sidecar while driving the same PCG
// catalog, parameter binding, evaluation and commit code as the editor. Only
// thin wrappers live here; nothing in this file changes editor behaviour.
package BF_Editor_Level

import "core:os"
import "core:strings"

import Core "../../Core"
import mth "../../Core/BF_Math"
import NG "../../Modules/BF_UI/facade"

// level_tool_begin prepares an empty level document bound to `map_path` (the
// .bmap the tool writes as well) with `settings` as the project configuration
// used for asset-root and graph-path resolution.
level_tool_begin :: proc(map_path: string, settings: ^Core.Project_Settings, allocator := context.allocator) -> bool {
	if len(map_path) == 0 do return false
	EXT.allocator = allocator
	EXT.settings = settings
	level_pcg_state_free_all()
	LEVEL_DOC_VALUE = {}
	LEVEL_NEXT_OBJECT_ID = 0
	LEVEL_AUTHORING_REVISION = 0
	LEVEL_DOC_VALUE.open = true
	if len(map_path) > 0 do LEVEL_DOC_VALUE.path = strings.clone(map_path, allocator)
	return true
}

// level_tool_generators exposes the live generator records for bulk setup.
level_tool_generators :: proc() -> ^[dynamic]LEVEL_PCG_GENERATOR {
	return &LEVEL_DOC_VALUE.generators
}

// level_tool_terrain_copy_heights fills the reserved terrain field with the
// authored surface (heights = base, zero deformation).
level_tool_terrain_copy_heights :: proc(heights: []f32) -> bool {
	terrain := &LEVEL_DOC_VALUE.terrain
	if len(heights) == 0 || len(terrain.heights) != len(heights) || len(terrain.base) != len(heights) {
		return false
	}
	copy(terrain.heights, heights)
	copy(terrain.base, heights)
	for &delta in terrain.deltas do delta = 0
	terrain.revision += 1
	return true
}

// level_tool_terrain_set_entity records the MapDB node index that carries the
// terrain transform so reloading the sidecar binds the existing node.
level_tool_terrain_set_entity :: proc(entity_index: u32) {
	LEVEL_DOC_VALUE.terrain.entity = entity_index
	LEVEL_DOC_VALUE.terrain.has_entity = true
}

// level_tool_splat_texels exposes the reserved splat map for painting.
level_tool_splat_texels :: proc() -> (texels: []u8, width, height: u32) {
	splat := &LEVEL_DOC_VALUE.terrain.splat
	return splat.texels, splat.width, splat.height
}

// level_tool_terrain_reserve allocates the authored terrain field and its
// target-resolution splat map.
level_tool_terrain_reserve :: proc(
	cells: u32,
	cell_size, height_scale: f32,
	origin: [3]f32,
) -> bool {
	return level_terrain_reserve(
		&LEVEL_DOC_VALUE.terrain, cells, cell_size, height_scale, origin, EXT.allocator,
	)
}

// level_tool_splat_set_layers names the material layers after the reserved
// base. Layer names index the splat filter (`Layers` config) and the `.slayer`
// asset written on save.
level_tool_splat_set_layers :: proc(names: []string) -> bool {
	splat := &LEVEL_DOC_VALUE.terrain.splat
	if splat.texels == nil do return false
	_ = level_splat_set_layer_name(splat, 0, "Base")
	count := 1
	for name, i in names {
		layer := u32(i + 1)
		if layer >= LEVEL_SPLAT_MAX_LAYERS do break
		_ = level_splat_set_layer_name(splat, layer, name)
		count += 1
	}
	splat.layer_count = u32(count)
	return true
}

// level_tool_generator_add appends a generator record with a box bounds,
// identity transform and Commit Entities output policy. The caller sets the
// record's assets/parameters afterwards through the returned slice.
level_tool_generator_add :: proc(
	name, graph_source: string,
	bounds: mth.AABB,
	seed: u64,
) -> int {
	index := level_pcg_generator_add_default(&LEVEL_DOC_VALUE.generators, EXT.allocator)
	if index < 0 do return -1
	record := &LEVEL_DOC_VALUE.generators[index]
	level_string_own(&record.name, name, EXT.allocator)
	level_pcg_bounds_apply_default_box(record, {})
	record.shape = .Box
	record.local_bounds = bounds
	record.transform = level_pcg_bounds_identity_transform()
	record.preview_flags = {.Bounds, .Spacing, .Applied, .Excluded}
	record.seed = seed
	record.output_policy = .Commit_Entities
	level_pcg_generator_sync_bounds(record)
	level_pcg_generator_set_graph_source(record, graph_source, EXT.allocator)
	level_touch_authoring()
	return index
}

// level_tool_generator_add_asset adds a generator model source, expanding a
// `.bvar` manifest into its tagged model assets exactly like the editor.
level_tool_generator_add_asset :: proc(
	index: int,
	source: string,
	weight := f32(1),
) -> int {
	if index < 0 || index >= len(LEVEL_DOC_VALUE.generators) do return -1
	return level_pcg_generator_add_asset(
		&LEVEL_DOC_VALUE.generators[index], Core.ASSET_INVALID, source, weight, EXT.allocator,
	)
}

// level_tool_generator_set_parameter sets (or replaces) a per-generator graph
// parameter override.
level_tool_generator_set_parameter :: proc(index: int, name: string, value: f32) -> bool {
	if index < 0 || index >= len(LEVEL_DOC_VALUE.generators) || len(name) == 0 do return false
	record := &LEVEL_DOC_VALUE.generators[index]
	if record.parameters == nil {
		record.parameters = make([dynamic]LEVEL_PCG_PARAMETER_VALUE, 0, 4, EXT.allocator)
	}
	for &parameter in record.parameters {
		if strings.equal_fold(parameter.name, name) {
			parameter.value = value
			return true
		}
	}
	append(&record.parameters, LEVEL_PCG_PARAMETER_VALUE {
		name  = strings.clone(name, EXT.allocator),
		value = value,
	})
	level_touch_authoring()
	return true
}

// level_tool_commit_generator evaluates the generator synchronously and
// commits its point set through `hooks` (the same reconcile path the editor
// commit button uses).
level_tool_commit_generator :: proc(index: int, hooks: ^LEVEL_PCG_COMMIT_HOOKS) -> bool {
	if index < 0 || index >= len(LEVEL_DOC_VALUE.generators) do return false
	return level_pcg_commit_generator(LEVEL_DOC_VALUE.generators[index].id, hooks)
}

// level_tool_generator_point_count returns the evaluated point count of the
// last preview for the generator (-1 when it has no preview).
level_tool_generator_point_count :: proc(index: int) -> int {
	if index < 0 || index >= len(LEVEL_DOC_VALUE.generators) do return -1
	preview_index := level_pcg_preview_find(LEVEL_DOC_VALUE.generators[index].id)
	if preview_index < 0 do return -1
	return len(LEVEL_PCG_STATE_VALUE.previews[preview_index].points)
}

// level_tool_set_environment stores the map-side atmosphere/climate/fog
// overrides on the level document so the `.blevel` sidecar mirrors the `.bmap`.
level_tool_set_atmosphere :: proc(settings: Core.Atmosphere_Settings) {
	LEVEL_DOC_VALUE.atmosphere = settings
	LEVEL_DOC_VALUE.has_atmosphere = true
}

level_tool_set_climate :: proc(settings: Core.Climate_Settings) {
	LEVEL_DOC_VALUE.climate = settings
	LEVEL_DOC_VALUE.has_climate = true
}

level_tool_set_volumetric_fog :: proc(settings: Core.Volumetric_Fog_Settings) {
	LEVEL_DOC_VALUE.volumetric_fog = settings
	LEVEL_DOC_VALUE.has_volumetric_fog = true
}

// level_tool_pcg_graph_new initialises an empty graph with the PCG node
// catalog registered, ready for Graph_Add_Typed_Node / Graph_Save.
level_tool_pcg_graph_new :: proc(graph: ^NG.Node_Graph) -> bool {
	if graph == nil do return false
	NG.Graph_Defaults(graph)
	level_pcg_register_catalog(graph)
	if !NG.Graph_Set_Kind(graph, LEVEL_PCG_GRAPH_KIND) do return false
	graph.policy.allow_cycles = false
	graph.policy.type_compatible = level_pcg_type_compatible
	return true
}

// level_tool_pcg_graph_connect wires two named ports using the PCG catalog's
// port resolution.
level_tool_pcg_graph_connect :: proc(
	graph: ^NG.Node_Graph,
	from: NG.Graph_Node_ID,
	from_port: string,
	to: NG.Graph_Node_ID,
	to_port: string,
) -> bool {
	if graph == nil do return false
	out_port := level_graph_port_id(graph, from, from_port, .Output)
	in_port := level_graph_port_id(graph, to, to_port, .Input)
	if out_port.index == 0 || in_port.index == 0 do return false
	return NG.Graph_Connect(graph, from, out_port, to, in_port, {}).index != 0
}

// level_tool_pcg_graph_save writes the graph text to `path`.
level_tool_pcg_graph_save :: proc(graph: ^NG.Node_Graph, path: string) -> bool {
	if graph == nil || len(path) == 0 do return false
	text := NG.Graph_Save(graph, true)
	defer delete(text)
	if len(text) == 0 do return false
	if err := os.write_entire_file(path, transmute([]byte)text); err != nil do return false
	return true
}

// level_tool_save_sidecar writes the `.blevel` sidecar (and its `.slayer`)
// for the current document at `path`.
level_tool_save_sidecar :: proc(path: string) -> bool {
	if !level_doc_open() do return false
	return level_file_save(path)
}

// level_tool_end releases the document and transient PCG state.
level_tool_end :: proc() {
	level_doc_reset_layers()
	level_pcg_state_free_all()
	LEVEL_DOC_VALUE = {}
	LEVEL_NEXT_OBJECT_ID = 0
	LEVEL_AUTHORING_REVISION = 0
}
