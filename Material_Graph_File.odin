// Engine/src/Extensions/BF_Editor_Level/Material_Graph_File.odin
//
// The generic material graph panel: opens and edits `.bgraph` files authored
// from imported PBR materials. It shares the material node catalog and sampler
// preview/texture-picker helpers with the terrain material graph; its output
// sink is `PBR Material Output`, imported material graphs live under
// `<asset root>/graphs/materials/`, and Save/Apply rebake the graph back into
// `materials/materials.bmat` for the runtime geometry materials.
package BF_Editor_Level

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import CoreEditor "../../Core/Editor"
import CoreUI "../../Core/UI"
import CGUI "../../Modules/BF_UI/facade"
import formats "../../Shared/Asset_Formats"

LEVEL_MATERIAL_FILE_TOOL_KEY :: "level_material_graph"
LEVEL_DIALOG_MATERIAL_FILE_GRAPH :: "level/material_file_graph"
LEVEL_DIALOG_MATERIAL_FILE_GRAPH_SAVE :: "level/material_file_graph_save"

@(private)
LEVEL_MATERIAL_FILE_UI :: struct {
	using common: LEVEL_MATERIAL_COMMON,
}

@(private)
LEVEL_MATERIAL_FILE := LEVEL_MATERIAL_FILE_UI{}

@(private)
LEVEL_MATERIAL_FILE_FILTERS := [?]CoreEditor.File_Dialog_Filter {
	{name = cstring("Material graphs"), pattern = cstring("bgraph")},
	{name = cstring("All files"), pattern = cstring("*")},
}

@(private)
level_material_file_free :: proc() {
	level_material_preview_free(LEVEL_MATERIAL_FILE.gui, &LEVEL_MATERIAL_FILE.previews)
	if LEVEL_MATERIAL_DROP_STATE.common == &LEVEL_MATERIAL_FILE.common {
		LEVEL_MATERIAL_DROP_STATE = {}
	}
	level_string_own(&LEVEL_MATERIAL_FILE.path, "", EXT.allocator)
	if LEVEL_MATERIAL_TEXTURE_TARGET == &LEVEL_MATERIAL_FILE.common do LEVEL_MATERIAL_TEXTURE_TARGET = nil
	LEVEL_MATERIAL_FILE = {}
}

@(private)
level_material_file_set_status :: proc(text: string) {
	level_material_common_set_status(&LEVEL_MATERIAL_FILE.common, text)
}

// level_material_file_location opens pickers where imported material graphs
// live: the live asset root's graphs/materials/ directory when present.
@(private)
level_material_file_location :: proc() -> cstring {
	if ps := EXT.settings; ps != nil && len(ps.asset_root_absolute) > 0 {
		if dir, err := filepath.join(
			{ps.asset_root_absolute, "graphs", "materials"}, context.temp_allocator,
		); err == nil && os.is_directory(dir) {
			return strings.clone_to_cstring(dir, context.temp_allocator)
		}
		return strings.clone_to_cstring(ps.asset_root_absolute, context.temp_allocator)
	}
	return level_dialog_location("assets/graphs/materials")
}

@(private)
level_material_file_populate_default :: proc(gui: ^CGUI.GUI) {
	if LEVEL_MATERIAL_FILE.graph.index == 0 do return
	_ = CGUI.node_graph_add_typed_node(
		gui, LEVEL_MATERIAL_FILE.graph, LEVEL_MATERIAL_PBR_OUTPUT, CGUI.Vec2{320, 160},
	)
	LEVEL_MATERIAL_FILE.fitted = false
}

@(private)
level_material_file_node_double_click :: proc(
	g: ^CGUI.GUI,
	graph: CGUI.Widget_ID,
	node: CGUI.Graph_Node_ID,
) {
	context = runtime.default_context()
	if model := CGUI.node_graph_model(g, graph); model != nil {
		if sampler := CGUI.Node_Graph_Node_Of(model, node); sampler != nil &&
		   level_material_node_has_texture(sampler.type_name) {
			LEVEL_MATERIAL_FILE.texture_node = node
			LEVEL_MATERIAL_TEXTURE_TARGET = &LEVEL_MATERIAL_FILE.common
			level_dialog_request(
				LEVEL_DIALOG_MATERIAL_TEXTURE, LEVEL_MATERIAL_TEXTURE_FILTERS[:],
				level_material_texture_location(), "material texture: ",
			)
			return
		}
	}
	level_graph_double_click(g, LEVEL_MATERIAL_FILE.inspector)
}

@(private)
level_material_file_wire_connect_failed :: proc(
	g: ^CGUI.GUI,
	graph: CGUI.Widget_ID,
	from_node: CGUI.Graph_Node_ID,
	from_port: CGUI.Graph_Port_ID,
	to_node: CGUI.Graph_Node_ID,
	to_port: CGUI.Graph_Port_ID,
) {
	context = runtime.default_context()
	_ = g
	_ = graph
	_ = from_node
	_ = from_port
	_ = to_node
	_ = to_port
	level_material_file_set_status("That connection is not allowed.")
}

@(private)
level_material_file_configure :: proc(gui: ^CGUI.GUI) {
	graph := LEVEL_MATERIAL_FILE.graph
	if graph.index == 0 do return
	model := CGUI.node_graph_model(gui, graph)
	if model == nil do return
	LEVEL_MATERIAL_FILE.model = model

	level_material_graph_register_catalog(model)
	level_graph_apply_config(
		gui, graph, LEVEL_MATERIAL_PBR_KIND, level_material_type_compatible, false,
		CGUI.Graph_Callbacks {
			node_double_click   = level_material_file_node_double_click,
			wire_connect_failed = level_material_file_wire_connect_failed,
		},
	)
}

@(private)
level_material_file_build :: proc "c" (
	user: rawptr,
	panel: u64,
	ui_ctx: rawptr,
	widgets: ^CoreUI.UI_Widget_Service,
) {
	context = runtime.default_context()
	EXT.ui_ctx = ui_ctx
	EXT.widgets = widgets

	level_material_file_free()
	gui := level_graph_gui()
	if gui == nil {
		level_log("material graph: the editor UI is unavailable\n", reveal = true)
		return
	}
	LEVEL_MATERIAL_FILE.gui = gui
	LEVEL_MATERIAL_FILE.panel = panel
	LEVEL_MATERIAL_TEXTURE_TARGET = nil

	root, toolbar := level_graph_make_shell(
		gui, panel, "level.matfile.root", "level.matfile.toolbar",
	)
	new_button := level_graph_toolbar_button(gui, toolbar, "New", level_material_file_new_pressed)
	level_graph_tooltip(new_button, "Start a new PBR material graph.")
	open_button := level_graph_toolbar_button(gui, toolbar, "Open...", level_material_file_open_pressed)
	level_graph_tooltip(open_button, "Open a .bgraph from graphs/materials/.")
	save_button := level_graph_toolbar_button(gui, toolbar, "Save", level_material_file_save_pressed)
	level_graph_tooltip(save_button, "Save the graph and rebake its material into materials.bmat.")
	apply_button := level_graph_toolbar_button(gui, toolbar, "Apply", level_material_file_apply_pressed)
	level_graph_tooltip(apply_button, "Save the graph and apply its material to the viewport.")
	save_as_button := level_graph_toolbar_button(
		gui, toolbar, "Save As...", level_material_file_save_as_pressed,
	)
	level_graph_tooltip(save_as_button, "Save the graph under a new .bgraph file and rebake its material.")
	LEVEL_MATERIAL_FILE.status = level_graph_status_label(
		gui, toolbar, "level.matfile.status", "Imported PBR material graph.", 11,
	)

	LEVEL_MATERIAL_FILE.graph = level_graph_make_canvas(
		gui, root, "level.matfile.area", "level.matfile.canvas",
	)
	LEVEL_MATERIAL_FILE.model = CGUI.node_graph_model(gui, LEVEL_MATERIAL_FILE.graph)

	level_material_file_configure(gui)
	level_material_file_new_graph()
	LEVEL_MATERIAL_FILE.built = LEVEL_MATERIAL_FILE.graph.index != 0
}

// level_material_file_new_graph clears the canvas to a single PBR output sink.
@(private)
level_material_file_new_graph :: proc() {
	gui := LEVEL_MATERIAL_FILE.gui
	if gui == nil || LEVEL_MATERIAL_FILE.graph.index == 0 do return
	header := fmt.tprintf("graph version=1 kind=\"%s\"\n", LEVEL_MATERIAL_PBR_KIND)
	if !CGUI.node_graph_load(gui, LEVEL_MATERIAL_FILE.graph, header) do return
	CGUI.node_graph_set_kind(gui, LEVEL_MATERIAL_FILE.graph, LEVEL_MATERIAL_PBR_KIND)
	level_material_file_populate_default(gui)
	level_string_own(&LEVEL_MATERIAL_FILE.path, "", EXT.allocator)
	LEVEL_MATERIAL_FILE.model = CGUI.node_graph_model(gui, LEVEL_MATERIAL_FILE.graph)
}

@(private)
level_material_file_new_pressed :: proc(g: ^CGUI.GUI, id: CGUI.Widget_ID) {
	context = runtime.default_context()
	_ = g
	_ = id
	if LEVEL_MATERIAL_FILE.graph.index == 0 do return
	level_material_file_new_graph()
	level_material_file_set_status("New material graph. Use Save As to keep it.")
}

@(private)
level_material_file_open_pressed :: proc(g: ^CGUI.GUI, id: CGUI.Widget_ID) {
	context = runtime.default_context()
	_ = g
	_ = id
	level_dialog_request(
		LEVEL_DIALOG_MATERIAL_FILE_GRAPH, LEVEL_MATERIAL_FILE_FILTERS[:],
		level_material_file_location(), "material graph: ",
	)
}

@(private)
level_material_file_save_as_pressed :: proc(g: ^CGUI.GUI, id: CGUI.Widget_ID) {
	context = runtime.default_context()
	_ = g
	_ = id
	level_dialog_request(
		LEVEL_DIALOG_MATERIAL_FILE_GRAPH_SAVE, LEVEL_MATERIAL_FILE_FILTERS[:],
		level_material_file_location(), "material graph: ", kind = .Save,
	)
}

@(private)
level_material_file_ensure_material_metadata :: proc(path: string) {
	gui := LEVEL_MATERIAL_FILE.gui
	if gui == nil || LEVEL_MATERIAL_FILE.graph.index == 0 do return
	if meta, has := CGUI.node_graph_get_metadata(gui, LEVEL_MATERIAL_FILE.graph, "material");
	   has && len(strings.trim_space(meta)) > 0 {
		return
	}
	stem := strings.trim_space(filepath.stem(filepath.base(path)))
	if len(stem) == 0 do return
	CGUI.node_graph_set_metadata(gui, LEVEL_MATERIAL_FILE.graph, "material", stem)
}

@(private)
level_material_file_save_pressed :: proc(g: ^CGUI.GUI, id: CGUI.Widget_ID) {
	context = runtime.default_context()
	_ = g
	_ = id
	if len(LEVEL_MATERIAL_FILE.path) == 0 {
		level_material_file_save_as_pressed(g, id)
		return
	}
	if level_material_file_save_to(LEVEL_MATERIAL_FILE.path) {
		level_log(fmt.tprintf("material graph: saved %s\n", LEVEL_MATERIAL_FILE.path))
	}
}

@(private)
level_material_file_apply_pressed :: proc(g: ^CGUI.GUI, id: CGUI.Widget_ID) {
	context = runtime.default_context()
	if len(LEVEL_MATERIAL_FILE.path) == 0 {
		level_material_file_save_as_pressed(g, id)
		return
	}
	level_material_file_save_pressed(g, id)
}

@(private)
level_material_file_save_to :: proc(path: string) -> bool {
	if LEVEL_MATERIAL_FILE.gui == nil || LEVEL_MATERIAL_FILE.graph.index == 0 do return false
	if len(path) == 0 do return false
	level_material_file_ensure_material_metadata(path)
	if !level_graph_write(
		LEVEL_MATERIAL_FILE.gui, LEVEL_MATERIAL_FILE.graph, path, "material graph",
		level_material_file_set_status,
	) {
		return false
	}
	level_string_own(&LEVEL_MATERIAL_FILE.path, path, EXT.allocator)
	_ = level_material_file_bake_request(LEVEL_MATERIAL_FILE.path)
	return true
}

@(private)
level_material_file_open_path :: proc(file: string) -> bool {
	if len(file) == 0 do return false
	gui := LEVEL_MATERIAL_FILE.gui
	if gui == nil || LEVEL_MATERIAL_FILE.graph.index == 0 {
		level_log("material graph: the material graph panel is unavailable\n", reveal = true)
		return false
	}
	if !os.exists(file) {
		level_log(fmt.tprintf("material graph: %s is missing\n", filepath.base(file)), reveal = true)
		return false
	}
	data, read_err := os.read_entire_file(file, EXT.allocator)
	if read_err != nil {
		level_log(fmt.tprintf("material graph: could not read %s\n", filepath.base(file)), reveal = true)
		return false
	}
	defer delete(data, EXT.allocator)
	if !formats.material_graph_text_is_material(string(data)) {
		level_log(fmt.tprintf("material graph: %s is not a Material graph\n", filepath.base(file)), reveal = true)
		return false
	}
	if !CGUI.node_graph_load(gui, LEVEL_MATERIAL_FILE.graph, string(data)) {
		level_log(fmt.tprintf("material graph: %s could not be loaded\n", filepath.base(file)), reveal = true)
		return false
	}
	level_graph_clear_baked_colours(gui, LEVEL_MATERIAL_FILE.graph)
	if model := CGUI.node_graph_model(gui, LEVEL_MATERIAL_FILE.graph); model != nil {
		LEVEL_MATERIAL_FILE.model = model
		level_material_migrate_config(model)
	}
	level_string_own(&LEVEL_MATERIAL_FILE.path, file, EXT.allocator)
	LEVEL_MATERIAL_FILE.fitted = false
	level_material_file_set_status(fmt.tprintf("Loaded %s.", filepath.base(file)))
	level_log(fmt.tprintf("material graph: loaded %s\n", file), reveal = true)
	return true
}

// level_material_file_resolve_source maps an asset-root-relative source (as the
// Asset Browser reports) to an existing file on disk. The result is owned by
// `allocator`; an empty result means the source does not resolve.
@(private)
level_material_file_resolve_source :: proc(
	source: string,
	allocator := context.allocator,
) -> string {
	if len(source) == 0 do return ""
	if filepath.is_abs(source) {
		if os.exists(source) do return strings.clone(source, allocator)
		return ""
	}
	if ps := EXT.settings; ps != nil && len(ps.asset_root_absolute) > 0 {
		if joined, err := filepath.join({ps.asset_root_absolute, source}, allocator); err == nil {
			if os.exists(joined) do return joined
			delete(joined, allocator)
		}
	}
	if root, ok := level_project_root(allocator); ok {
		joined, join_err := filepath.join({root, source}, allocator)
		delete(root, allocator)
		if join_err == nil {
			if os.exists(joined) do return joined
			delete(joined, allocator)
		}
	}
	return ""
}

// level_material_file_open_source resolves an asset-root-relative source from
// the Asset Browser and opens it in the material graph panel.
level_material_file_open_source :: proc(source: string) -> bool {
	resolved := level_material_file_resolve_source(source, EXT.allocator)
	if len(resolved) == 0 do return false
	defer delete(resolved, EXT.allocator)
	return level_material_file_open_path(resolved)
}

@(private)
level_material_file_absolute_source :: proc(
	source: string,
	allocator := context.allocator,
) -> string {
	if len(source) == 0 do return ""
	if filepath.is_abs(source) do return strings.clone(source, allocator)
	if ps := EXT.settings; ps != nil && len(ps.asset_root_absolute) > 0 {
		if joined, err := filepath.join({ps.asset_root_absolute, source}, allocator); err == nil {
			return joined
		}
	}
	if root, ok := level_project_root(allocator); ok {
		defer delete(root, allocator)
		if joined, err := filepath.join({root, source}, allocator); err == nil {
			return joined
		}
	}
	return ""
}

// level_material_file_slot_graph_source maps a material slot's (.bmat container,
// material entry) pair to the `.bgraph` that owns that entry. The container stem
// keeps slots in different bmat files from sharing a graph.
@(private)
level_material_file_slot_graph_source :: proc(
	material_source, material_name: string,
	allocator := context.allocator,
) -> string {
	if strings.equal_fold(filepath.ext(material_source), ".bgraph") {
		return strings.clone(material_source, allocator)
	}
	stem := strings.trim_space(filepath.stem(filepath.base(material_source)))
	name := strings.trim_space(material_name)
	key: string
	switch {
	case len(stem) > 0 && len(name) > 0:
		key = fmt.aprintf("%s_%s", stem, name, allocator = allocator)
	case len(stem) > 0:
		key = strings.clone(stem, allocator)
	case len(name) > 0:
		key = strings.clone(name, allocator)
	case:
		key = strings.clone("material", allocator)
	}
	defer delete(key, allocator)
	return formats.material_graph_relative_path(key, allocator)
}

@(private)
level_material_file_create_slot_graph :: proc(
	abs_graph, material_name, container_source: string,
) -> bool {
	if !LEVEL_MATERIAL_FILE.built || LEVEL_MATERIAL_FILE.gui == nil ||
	   LEVEL_MATERIAL_FILE.graph.index == 0 {
		return false
	}
	if dir := filepath.dir(abs_graph); len(dir) > 0 {
		_ = os.make_directory_all(dir)
	}
	level_material_file_new_graph()
	if len(material_name) > 0 {
		CGUI.node_graph_set_metadata(
			LEVEL_MATERIAL_FILE.gui, LEVEL_MATERIAL_FILE.graph, "material", material_name,
		)
	}
	if len(container_source) > 0 {
		CGUI.node_graph_set_metadata(
			LEVEL_MATERIAL_FILE.gui, LEVEL_MATERIAL_FILE.graph, "container", container_source,
		)
	}
	if !level_graph_write(
		LEVEL_MATERIAL_FILE.gui, LEVEL_MATERIAL_FILE.graph, abs_graph, "material graph",
		level_material_file_set_status,
	) {
		return false
	}
	return level_material_file_open_path(abs_graph)
}

// level_material_file_open_for_material is the extension bridge a material slot
// uses to open the graph bound to its (.bmat container, material entry) pair.
// With `create`, a missing graph is generated and saved for the slot first.
level_material_file_open_for_material :: proc "c" (
	user: rawptr,
	material_source: CoreEditor.Editor_String,
	material_name: CoreEditor.Editor_String,
	create: bool,
) -> bool {
	context = runtime.default_context()
	_ = user
	src := ""
	if material_source.data != nil && material_source.len > 0 {
		src = string(material_source.data[:material_source.len])
	}
	name := ""
	if material_name.data != nil && material_name.len > 0 {
		name = string(material_name.data[:material_name.len])
	}
	if len(src) == 0 && len(name) == 0 do return false

	graph_rel := level_material_file_slot_graph_source(src, name, EXT.allocator)
	defer delete(graph_rel, EXT.allocator)
	abs := level_material_file_absolute_source(graph_rel, EXT.allocator)
	if len(abs) == 0 do return false
	defer delete(abs, EXT.allocator)

	ok := false
	if os.exists(abs) {
		ok = level_material_file_open_path(abs)
	} else if create {
		ok = level_material_file_create_slot_graph(abs, name, src)
	} else {
		slot_label := len(src) > 0 ? filepath.base(src) : name
		level_log(
			fmt.tprintf(
				"material graph: no graph for %s; right-click the slot to create one\n",
				slot_label,
			),
			reveal = true,
		)
		return false
	}
	if !ok do return false
	if EXT.ep != nil && EXT.ep.set_tool_visible != nil {
		_ = EXT.ep.set_tool_visible(
			EXT.ep.instance, CoreEditor.editor_string(LEVEL_MATERIAL_FILE_TOOL_KEY), true,
		)
	}
	return true
}

// === Asset Browser open handler ===

// level_material_file_asset_open opens a double-clicked `.bgraph` when it
// declares the generic Material kind. PCG, terrain and other graph kinds are
// left to their own editors (or ignored).
@(private)
level_material_file_asset_open :: proc "c" (
	user: rawptr,
	source: CoreEditor.Editor_String,
) -> bool {
	context = runtime.default_context()
	_ = user
	if source.len == 0 || source.data == nil do return false
	src := string(source.data[:source.len])
	if !strings.equal_fold(filepath.ext(src), ".bgraph") do return false

	resolved := level_material_file_resolve_source(src, EXT.allocator)
	if len(resolved) == 0 do return false
	defer delete(resolved, EXT.allocator)

	data, read_err := os.read_entire_file(resolved, context.temp_allocator)
	if read_err != nil do return false
	is_material := formats.material_graph_text_is_material(string(data))
	delete(data, context.temp_allocator)
	if !is_material do return false

	if EXT.ep != nil && EXT.ep.set_tool_visible != nil {
		_ = EXT.ep.set_tool_visible(
			EXT.ep.instance, CoreEditor.editor_string(LEVEL_MATERIAL_FILE_TOOL_KEY), true,
		)
	}
	return level_material_file_open_path(resolved)
}

@(private)
level_material_file_graph_dialog :: proc "c" (user: rawptr, path: [^]u8, path_len: u32) {
	context = runtime.default_context()
	_ = user
	if path_len == 0 do return
	_ = level_material_file_open_path(string(path[:path_len]))
}

@(private)
level_material_file_graph_save_dialog :: proc "c" (user: rawptr, path: [^]u8, path_len: u32) {
	context = runtime.default_context()
	_ = user
	if path_len == 0 do return
	file := string(path[:path_len])
	save_path := file
	allocated := false
	if !strings.equal_fold(filepath.ext(file), ".bgraph") {
		save_path = fmt.aprintf("%s.bgraph", file, allocator = EXT.allocator)
		allocated = true
	}
	defer if allocated do delete(save_path, EXT.allocator)
	if level_material_file_save_to(save_path) {
		level_log(fmt.tprintf("material graph: saved %s\n", save_path))
	}
}

@(private)
level_material_file_step :: proc() {
	level_material_bake_apply_ready()
	if !LEVEL_MATERIAL_FILE.built do return
	_ = level_graph_panel_step(
		LEVEL_MATERIAL_FILE.gui, LEVEL_MATERIAL_FILE.panel, LEVEL_MATERIAL_FILE.inspector,
		LEVEL_MATERIAL_FILE.graph, &LEVEL_MATERIAL_FILE.fitted,
	)
}
