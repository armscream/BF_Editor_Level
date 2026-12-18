// The terrain material node graph: the authoring surface of a regular material
// graph with a terrain-specific sink (Terrain Material Output; a regular PBR
// Material Output is registered too). A Texture Sampler samples one texture and
// outputs RGB and A, with UV and Scale as inputs; Split RGBA extracts channels
// from a full RGBA sample. The graph is dataflow, never runs at runtime, and
// saves beside the terrain graph.
// Sampler packing is a graph-level action: `Atlas all samplers` packs every
// texture into one atlas, and `Virtual texture` is graph-wide only while that
// atlas exists; without one each sampler keeps its own switch.
package BF_Editor_Level

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import Core "../../Core"
import CoreEditor "../../Core/Editor"
import CoreUI "../../Core/UI"
import CGUI "../../Modules/BF_UI/facade"
import GUI "../../Modules/BF_UI/CalcUI/src/GUI"
import NG "../../Modules/BF_UI/CalcUI/src/GUI/NodeGraph"
import formats "../../Shared/Asset_Formats"
import shader_graph "../../Shared/Shader_Graph"

LEVEL_MATERIAL_GRAPH_TOOL_KEY :: "level_terrain_material_graph"
LEVEL_DIALOG_MATERIAL_GRAPH :: u64(0x4C45_5645_4C05)
LEVEL_DIALOG_MATERIAL_TEXTURE :: u64(0x4C45_5645_4C06)
LEVEL_DIALOG_MATERIAL_GRAPH_SAVE :: u64(0x4C45_5645_4C10)

LEVEL_MATERIAL_GRAPH_KIND :: "Terrain Material"
LEVEL_MATERIAL_GRAPH_OUTPUT :: "Terrain Material Output"
LEVEL_MATERIAL_PBR_OUTPUT :: "PBR Material Output"
LEVEL_MATERIAL_GRAPH_FILE :: "terrain_material.bgraph"

// The sampler stores the texture in an asset-root-relative source string. The
// node body always shows it, with this placeholder when no texture is bound, so
// double-clicking the sampler (and the row) has something to act on.
LEVEL_MATERIAL_TEXTURE_KEY :: "Texture"
LEVEL_MATERIAL_TEXTURE_NONE :: "(none)"

// POM Depth is the per-material parallax depth in surface units (metres for
// terrain). It is a scalar config because the emitter bakes it into the shader;
// zero falls back to the emitter default.
LEVEL_MATERIAL_POM_DEPTH_KEY :: "POM Depth"
LEVEL_MATERIAL_POM_DEPTH_DEFAULT :: f32(0.04)

// Alpha Cutoff is the opacity-mask discard threshold used when the Opacity Mask
// input is connected.
LEVEL_MATERIAL_ALPHA_CUTOFF_KEY :: "Alpha Cutoff"
LEVEL_MATERIAL_ALPHA_CUTOFF_DEFAULT :: f32(0.5)

// Triplanar is the output-node switch: unconnected Texture Sampler UVs are
// projected along the world axes so cliffs and steep slopes do not stretch.
LEVEL_MATERIAL_TRIPLANAR_KEY :: "Triplanar"

// Graph-level sampler packing: atlas shares one texture across all samplers;
// virtual is graph-wide while an atlas exists, otherwise per-sampler.
LEVEL_MATERIAL_META_ATLAS :: "atlas"
LEVEL_MATERIAL_META_VIRTUAL :: "virtual"

// Texture Variation samples one texture through a repetition-breaking algorithm.
// `Algorithm` selects the IR mode the emitter switches on (0 off, 1 cells,
// 2 stochastic, 3 domain warp); `Grid` selects the square or hex lattice.
LEVEL_MATERIAL_VARIATION_TYPE :: "Texture Variation"
LEVEL_MATERIAL_VARIATION_KEY :: "Algorithm"
LEVEL_MATERIAL_VARIATION_ALGORITHMS := [?]string{"Off", "Bombing", "Stochastic", "Domain Warp"}
LEVEL_MATERIAL_VARIATION_GRID_KEY :: "Grid"
LEVEL_MATERIAL_VARIATION_GRIDS := [?]string{"Square", "Hexagon"}

LEVEL_MATERIAL_FLOAT :: "float"
LEVEL_MATERIAL_VEC2 :: "vec2"
LEVEL_MATERIAL_VEC3 :: "vec3"
LEVEL_MATERIAL_VEC4 :: "vec4"

// Pin colours: vector channels get their own tint so an RGBA wire reads at a
// glance, and the PBR channels keep their conventional material colour.
LEVEL_MATERIAL_CHANNEL_COLOURS := [4]CGUI.Colour{
	{0.90, 0.25, 0.25, 1}, // R
	{0.30, 0.80, 0.30, 1}, // G
	{0.30, 0.50, 0.95, 1}, // B
	{0.60, 0.60, 0.60, 1}, // A (grey)
}
LEVEL_MATERIAL_NORMAL_COLOUR :: CGUI.Colour{0.22, 0.30, 0.62, 1}
LEVEL_MATERIAL_SPECULAR_COLOUR :: CGUI.Colour{0.88, 0.80, 0.20, 1}
LEVEL_MATERIAL_ROUGHNESS_COLOUR :: CGUI.Colour{0.88, 0.88, 0.88, 1}

// LEVEL_MATERIAL_PREVIEW_MAX is the longest side of the decoded node thumbnail.
LEVEL_MATERIAL_PREVIEW_MAX :: 128
LEVEL_MATERIAL_PREVIEW_HEIGHT :: 64

// A texture that is still streaming on Apply is retried automatically rather
// than making the user press Apply again; give up after a few seconds.
LEVEL_MATERIAL_APPLY_RETRY_FRAMES :: 12
LEVEL_MATERIAL_APPLY_RETRY_LIMIT  :: 300

@(private)
LEVEL_MATERIAL_UI :: struct {
	gui:           ^CGUI.GUI,
	panel:         u64,
	graph:         CGUI.Widget_ID,
	inspector:     CGUI.Widget_ID,
	status:        CGUI.Widget_ID,
	atlas_check:   CGUI.Widget_ID,
	virtual_check: CGUI.Widget_ID,
	settings_note: CGUI.Widget_ID,
	atlas_last:    bool,
	virtual_last:  bool,
	built:         bool,
	fitted:        bool,
	path:          string,
	// texture_node is the sampler a pending texture dialog was opened for.
	texture_node:  NG.Graph_Node_ID,
	// previews caches the decoded thumbnail of every sampler source on screen.
	previews:      LEVEL_MATERIAL_PREVIEW_CACHE,
	// apply_pending retries an Apply whose textures were not resident yet.
	apply_pending:      bool,
	apply_retry_frames: int,
	// applied is true while a graph material owns the surface. It keeps the
	// prototype restore in level_sync_terrain_mesh from undoing an apply of a
	// graph that has no saved asset path yet (terrain.material_graph stays empty).
	applied:            bool,
	// restore_version records the document identity the last restore ran for;
	// restore_attempted stops a missing or rejected graph from retrying every
	// frame. Both reset when the active region's binding changes.
	restore_version:   u64,
	restore_attempted: bool,
	// splat_ports_hash tracks the layer count and names the Splat Map node ports
	// were built for, so adding, deleting or renaming a layer refreshes every
	// Splat Map node's output pins.
	splat_ports_hash: u64,
	// create_entity is the terrain entity the create-new dialog was opened for.
	create_entity: u32,
}

@(private)
LEVEL_MATERIAL := LEVEL_MATERIAL_UI{}

// LEVEL_MATERIAL_PREVIEW caches the thumbnail of one sampler source. The
// runtime never hands .btex pixels to the UI, so the texture is decoded here
// and uploaded through the GUI atlas, once per source.
@(private)
LEVEL_MATERIAL_PREVIEW :: struct {
	source:  string,
	texture: GUI.Texture,
}

// LEVEL_MATERIAL_PREVIEW_CACHE keys the thumbnails by source. The capacity is
// the number of distinct textures one graph may show before the oldest slot is
// recycled; a fixed array keeps the cache off the heap.
@(private)
LEVEL_MATERIAL_PREVIEW_CACHE :: struct {
	entries: [16]LEVEL_MATERIAL_PREVIEW,
	count:   int,
}

@(private)
LEVEL_MATERIAL_FILTERS := [?]CoreEditor.File_Dialog_Filter {
	{name = cstring("Terrain material graphs"), pattern = cstring("bgraph")},
	{name = cstring("All files"), pattern = cstring("*")},
}

@(private)
LEVEL_MATERIAL_TEXTURE_FILTERS := [?]CoreEditor.File_Dialog_Filter {
	{name = cstring("Cooked textures"), pattern = cstring("btex")},
	{name = cstring("All files"), pattern = cstring("*")},
}

@(private)
level_material_graph_free :: proc() {
	level_material_preview_free(LEVEL_MATERIAL.gui)
	level_string_own(&LEVEL_MATERIAL.path, "", EXT.allocator)
	LEVEL_MATERIAL = {}
}

@(private)
level_material_graph_set_status :: proc(text: string) {
	if LEVEL_MATERIAL.status.index != 0 {
		level_set_text(level_graph_pack(LEVEL_MATERIAL.status), text)
	}
}

// level_material_graph_build fills the viewport tab the editor created. It runs
// once at activation.
@(private)
level_material_graph_build :: proc "c" (
	user: rawptr,
	panel: u64,
	ui_ctx: rawptr,
	widgets: ^CoreUI.UI_Widget_Service,
) {
	context = runtime.default_context()
	EXT.ui_ctx = ui_ctx
	EXT.widgets = widgets

	level_material_graph_free()
	gui := level_graph_gui()
	if gui == nil {
		level_log("terrain material: the editor UI is unavailable\n", reveal = true)
		return
	}
	LEVEL_MATERIAL.gui = gui
	LEVEL_MATERIAL.panel = panel
	LEVEL_MATERIAL.splat_ports_hash = 0

	root, toolbar := level_graph_make_shell(gui, panel, "level.mat.root", "level.mat.toolbar")
	level_graph_toolbar_button(gui, toolbar, "New", level_material_new_pressed)
	level_graph_toolbar_button(gui, toolbar, "Open...", level_material_open_pressed)
	level_graph_toolbar_button(gui, toolbar, "Save", level_material_save_pressed)
	level_graph_toolbar_button(gui, toolbar, "Apply to Terrain", level_material_apply_pressed)
	LEVEL_MATERIAL.status = level_graph_status_label(
		gui, toolbar, "level.mat.status", "Editor-time material only.", 11,
	)

	settings := CGUI.Make_HBox(gui, root, CGUI.Box_Opts {
		Base_Opts = CGUI.Base_Opts {
			name         = "level.mat.settings",
			size_flags_h = {.Fill},
			size_flags_v = {.Fill},
			min_size     = {0, 20},
			separation   = 12,
		},
	})
	LEVEL_MATERIAL.atlas_check = CGUI.Make_Check_Box(gui, settings, CGUI.Check_Box_Opts {
		Base_Opts = CGUI.Base_Opts{name = "level.mat.atlas", use_theme = true},
		text      = "Atlas all samplers",
		on        = false,
	})
	LEVEL_MATERIAL.virtual_check = CGUI.Make_Check_Box(gui, settings, CGUI.Check_Box_Opts {
		Base_Opts = CGUI.Base_Opts{name = "level.mat.virtual", use_theme = true},
		text      = "Virtual texture",
		on        = false,
	})
	LEVEL_MATERIAL.settings_note = level_graph_status_label(
		gui, settings, "level.mat.settings.note", "", 10,
	)

	LEVEL_MATERIAL.graph, LEVEL_MATERIAL.inspector = level_graph_make_canvas(
		gui, root, "level.mat.area", "level.mat.canvas", "level.mat.inspector", 260,
	)

	level_material_graph_configure(gui)
	level_material_graph_resolve_path()
	level_material_graph_load_saved()
	level_material_graph_load_settings(gui)
	LEVEL_MATERIAL.built = LEVEL_MATERIAL.graph.index != 0
}

@(private)
level_material_node_double_click :: proc(
	g: ^CGUI.GUI,
	graph: CGUI.Widget_ID,
	node: NG.Graph_Node_ID,
) {
	context = runtime.default_context()
	// Double-clicking a sampler picks its texture; every other node keeps the
	// inspector refresh a double click has always done.
	if model := NG.node_graph_model(g, graph); model != nil {
		if sampler := NG.Node_Graph_Node_Of(model, node); sampler != nil &&
		   level_material_node_has_texture(sampler.type_name) {
			LEVEL_MATERIAL.texture_node = node
			level_dialog_request(
				LEVEL_DIALOG_MATERIAL_TEXTURE, LEVEL_MATERIAL_TEXTURE_FILTERS[:],
				level_material_texture_location(), "terrain material texture: ",
			)
			return
		}
	}
	level_graph_double_click(g, LEVEL_MATERIAL.inspector)
}

// level_material_node_has_texture reports whether double-clicking a node should
// open the texture picker.
@(private)
level_material_node_has_texture :: proc(type_name: string) -> bool {
	switch type_name {
	case "Texture Sampler", "Triplanar Texture":
		return true
	}
	return false
}

// level_material_texture_location opens the picker in the live asset root's
// textures directory, the tree the sampler sources resolve against.
@(private)
level_material_texture_location :: proc() -> cstring {
	if ps := EXT.settings; ps != nil && len(ps.asset_root_absolute) > 0 {
		if dir, err := filepath.join({ps.asset_root_absolute, "textures"}, context.temp_allocator);
		   err == nil && os.is_directory(dir) {
			return strings.clone_to_cstring(dir, context.temp_allocator)
		}
		return strings.clone_to_cstring(ps.asset_root_absolute, context.temp_allocator)
	}
	return level_dialog_location("assets")
}

// level_material_texture_source turns the absolute path a dialog returns into
// the asset-root-relative source the renderer's texture lookup expects.
@(private)
level_material_texture_source :: proc(path: string) -> string {
	if ps := EXT.settings; ps != nil && len(ps.asset_root_absolute) > 0 {
		if rel, err := filepath.rel(ps.asset_root_absolute, path, EXT.allocator); err == nil {
			if !strings.has_prefix(rel, "..") do return rel
			delete(rel, EXT.allocator)
		}
	}
	return strings.clone(path, EXT.allocator)
}

@(private)
level_material_texture_dialog :: proc "c" (user: rawptr, path: [^]u8, path_len: u32) {
	context = runtime.default_context()
	if path_len == 0 do return
	gui := LEVEL_MATERIAL.gui
	if gui == nil || LEVEL_MATERIAL.graph.index == 0 do return
	model := NG.node_graph_model(gui, LEVEL_MATERIAL.graph)
	if model == nil do return
	sampler := NG.Node_Graph_Node_Of(model, LEVEL_MATERIAL.texture_node)
	if sampler == nil || !level_material_node_has_texture(sampler.type_name) do return

	source := level_material_texture_source(string(path[:path_len]))
	defer delete(source, EXT.allocator)
	NG.node_graph_set_config_value(
		gui, LEVEL_MATERIAL.graph, sampler.id, LEVEL_MATERIAL_TEXTURE_KEY,
		NG.Graph_Value(source),
	)
	_ = NG.node_graph_inspector_refresh(gui, LEVEL_MATERIAL.inspector)
	level_material_graph_set_status(fmt.tprintf("Texture: %s.", filepath.base(source)))
}

// level_material_texture_absolute resolves a sampler source to the file on
// disk, owning the result with EXT.allocator.
@(private)
level_material_texture_absolute :: proc(source: string) -> string {
	if len(source) == 0 || source == LEVEL_MATERIAL_TEXTURE_NONE {return ""}
	if filepath.is_abs(source) do return strings.clone(source, EXT.allocator)
	if ps := EXT.settings; ps != nil && len(ps.asset_root_absolute) > 0 {
		if joined, err := filepath.join({ps.asset_root_absolute, source}, EXT.allocator);
		   err == nil {
			return joined
		}
	}
	return ""
}

// level_material_preview_drop frees one cache entry and its atlas region.
@(private)
level_material_preview_drop :: proc(g: ^GUI.GUI, entry: ^LEVEL_MATERIAL_PREVIEW) {
	if g != nil && entry.texture.region.id >= 0 do GUI.atlas_free(g.atlas, entry.texture.region)
	entry.texture = {}
	if len(entry.source) > 0 do delete(entry.source, EXT.allocator)
	entry.source = ""
}

// level_material_preview_free drops every cached thumbnail.
@(private)
level_material_preview_free :: proc(g: ^GUI.GUI) {
	cache := &LEVEL_MATERIAL.previews
	for i in 0 ..< cache.count do level_material_preview_drop(g, &cache.entries[i])
	cache.count = 0
}

// level_material_preview_load decodes the source to a small RGBA8 image and
// uploads it into the GUI atlas. A decode failure leaves no texture, which the
// draw treats as an empty plate.
@(private)
level_material_preview_load :: proc(g: ^GUI.GUI, entry: ^LEVEL_MATERIAL_PREVIEW, source: string) {
	abs := level_material_texture_absolute(source)
	if len(abs) == 0 do return
	defer delete(abs, EXT.allocator)

	data, read_err := os.read_entire_file(abs, EXT.allocator)
	if read_err != nil do return
	defer delete(data, EXT.allocator)

	view, parsed := formats.btex_view_parse(data, EXT.allocator)
	if !parsed do return
	defer formats.btex_view_destroy(&view)

	pixels, width, height, decoded := formats.btex_decode_thumbnail(
		&view, LEVEL_MATERIAL_PREVIEW_MAX, EXT.allocator,
	)
	if !decoded do return
	defer delete(pixels, EXT.allocator)

	//* Pinned: a thumbnail outlives many frames, and an unpinned atlas region
	//* may be evicted for other UI art.
	region := GUI.atlas_alloc(g.atlas, width, height, true)
	if region.id < 0 do return
	GUI.atlas_write(g.atlas, region, pixels)
	entry.texture = GUI.Texture{
		region = region,
		size   = {i32(width), i32(height)},
		uv     = region.uv,
	}
}

// level_material_preview_for finds, or decodes and caches, the thumbnail of a
// source.
@(private)
level_material_preview_for :: proc(g: ^GUI.GUI, source: string) -> ^LEVEL_MATERIAL_PREVIEW {
	cache := &LEVEL_MATERIAL.previews
	for i in 0 ..< cache.count {
		if cache.entries[i].source == source do return &cache.entries[i]
	}
	index := cache.count
	if index >= len(cache.entries) {
		//* More textures than slots: recycle the last one.
		index = len(cache.entries) - 1
		level_material_preview_drop(g, &cache.entries[index])
	} else {
		cache.count += 1
	}
	entry := &cache.entries[index]
	entry.source = strings.clone(source, EXT.allocator)
	level_material_preview_load(g, entry, source)
	return entry
}

// level_material_texture_preview draws the sampler's texture in its node body.
@(private)
level_material_texture_preview :: proc(
	g: ^GUI.GUI,
	graph: ^NG.Node_Graph,
	node: ^NG.Graph_Node,
	body: GUI.Rect,
	zoom: f32,
) {
	context = runtime.default_context()
	if g == nil || node == nil {return}
	_ = zoom

	source := ""
	for entry in node.config {
		if entry.key != LEVEL_MATERIAL_TEXTURE_KEY {continue}
		#partial switch value in entry.value {
		case string:
			source = value
		}
	}
	if len(source) == 0 || source == LEVEL_MATERIAL_TEXTURE_NONE {return}
	entry := level_material_preview_for(g, source)

	//* The plate keeps a transparent thumbnail readable against the node.
	GUI.Draw_Solid(g, body, GUI.Colour{0, 0, 0, 0.35})
	texture := entry.texture
	if texture.region.id < 0 {return}
	draw := body
	if texture.size.x > 0 && texture.size.y > 0 {
		aspect := f32(texture.size.x) / f32(texture.size.y)
		if aspect > body.w / body.h {
			draw.h = body.w / aspect
			draw.y = body.y + (body.h - draw.h) * 0.5
		} else {
			draw.w = body.h * aspect
			draw.x = body.x + (body.w - draw.w) * 0.5
		}
	}
	GUI.Draw_Quad(
		g, draw, texture.uv, GUI.Colour{1, 1, 1, 1},
		GUI.atlas_texture_for(texture.region),
	)
}

@(private)
level_material_wire_connect_failed :: proc(
	g: ^CGUI.GUI,
	graph: CGUI.Widget_ID,
	from_node: NG.Graph_Node_ID,
	from_port: NG.Graph_Port_ID,
	to_node: NG.Graph_Node_ID,
	to_port: NG.Graph_Port_ID,
) {
	context = runtime.default_context()
	level_material_graph_set_status("That connection is not allowed.")
}

@(private)
level_material_graph_configure :: proc(gui: ^CGUI.GUI) {
	graph := LEVEL_MATERIAL.graph
	if graph.index == 0 do return
	model := NG.node_graph_model(gui, graph)
	if model == nil do return

	level_material_graph_register_catalog(model)
	level_graph_apply_config(
		gui, graph, LEVEL_MATERIAL_GRAPH_KIND, level_material_type_compatible, false,
		NG.Graph_Callbacks {
			node_double_click   = level_material_node_double_click,
			wire_connect_failed = level_material_wire_connect_failed,
		},
	)
}

@(private)
level_material_splat_layer_count :: proc() -> int {
	// Material layers start at 1; layer 0 is the reserved base (no splat). Keep
	// one pin available before any material layer exists so the node is usable.
	count := int(LEVEL_DOC_VALUE.terrain.splat.layer_count) - 1
	if count < 1 do count = 1
	if count > LEVEL_SPLAT_MAX_LAYERS - 1 do count = LEVEL_SPLAT_MAX_LAYERS - 1
	return count
}

@(private)
level_material_splat_set_ports :: proc(model: ^NG.Node_Graph, node_id: NG.Graph_Node_ID) {
	if model == nil do return
	count := level_material_splat_layer_count()
	labels := level_splat_pin_labels(&LEVEL_DOC_VALUE.terrain.splat, count)
	descs := make([dynamic]NG.Graph_Port_Desc, 0, count, context.temp_allocator)
	for i in 0 ..< count {
		append(&descs, lg_output(labels[i], LEVEL_MATERIAL_FLOAT))
	}
	NG.Graph_Set_Ports(model, node_id, descs[:])
}

@(private)
level_material_splat_ports_hash :: proc() -> u64 {
	splat := &LEVEL_DOC_VALUE.terrain.splat
	count := level_material_splat_layer_count()
	h := u64(1469598103934665603)
	h ~= u64(count)
	h *= 1099511628211
	for i in 0 ..< count {
		entry := &splat.names[i + 1]
		n := min(int(entry.len), LEVEL_SPLAT_NAME_CAP)
		h ~= u64(n)
		h *= 1099511628211
		for k in 0 ..< n {
			h ~= u64(entry.buf[k])
			h *= 1099511628211
		}
	}
	return h
}

@(private)
level_material_splat_configure :: proc(
	g: ^CGUI.GUI,
	graph: CGUI.Widget_ID,
	node: NG.Graph_Node_ID,
) {
	model := NG.node_graph_model(g, graph)
	level_material_splat_set_ports(model, node)
}

@(private)
level_material_splat_sync_ports :: proc(gui: ^CGUI.GUI) {
	if gui == nil || LEVEL_MATERIAL.graph.index == 0 do return
	hash := level_material_splat_ports_hash()
	if hash == LEVEL_MATERIAL.splat_ports_hash do return
	LEVEL_MATERIAL.splat_ports_hash = hash
	model := NG.node_graph_model(gui, LEVEL_MATERIAL.graph)
	if model == nil do return
	for &node in model.nodes {
		if node.alive && node.type_name == "Splat Map" {
			level_material_splat_set_ports(model, node.id)
		}
	}
}

// level_material_graph_register_catalog installs the types and the kind. It is
// GUI-free so the catalog can be asserted in tests.
@(private)
level_material_graph_register_catalog :: proc(model: ^NG.Node_Graph) {
	if model == nil do return

	// Vector pins expose their channels as extra scalar pins, so a wire can take
	// `RGBA.R` without a splitter node.
	NG.Graph_Register_Type_Components(model, LEVEL_MATERIAL_VEC4, LEVEL_MATERIAL_FLOAT, []string{"R", "G", "B", "A"})
	NG.Graph_Register_Type_Components(model, LEVEL_MATERIAL_VEC3, LEVEL_MATERIAL_FLOAT, []string{"X", "Y", "Z"})
	NG.Graph_Register_Type_Components(model, LEVEL_MATERIAL_VEC2, LEVEL_MATERIAL_FLOAT, []string{"X", "Y"})
	NG.Graph_Set_Component_Colours(model, LEVEL_MATERIAL_VEC4, LEVEL_MATERIAL_CHANNEL_COLOURS[:])

	NG.Graph_Register_Type(model, lg_type("Constant", "Input", "A constant scalar",
		nil,
		[]NG.Graph_Port_Desc{lg_output("Value", LEVEL_MATERIAL_FLOAT)},
		[]NG.Graph_Config_Entry{{key = "value", value = NG.Graph_Value(f32(0.5))}},
	))
	NG.Graph_Register_Type(model, lg_type("Colour", "Input", "A constant linear colour",
		nil,
		[]NG.Graph_Port_Desc{lg_output("Colour", LEVEL_MATERIAL_VEC3)},
		[]NG.Graph_Config_Entry{{key = "value", value = NG.Graph_Value(CGUI.RGBA(0.8, 0.8, 0.8, 1))}},
	))
	NG.Graph_Register_Type(model, lg_type("Texture Coordinates", "Input", "The terrain UVs, scaled",
		nil,
		[]NG.Graph_Port_Desc{lg_output("UV", LEVEL_MATERIAL_VEC2)},
		[]NG.Graph_Config_Entry{{key = "uv_scale", value = NG.Graph_Value(f32(1))}},
	))
	NG.Graph_Register_Type(model, lg_type("World Position", "Input", "The sample position in metres",
		nil,
		[]NG.Graph_Port_Desc{lg_output("Position", LEVEL_MATERIAL_VEC3)},
	))
	NG.Graph_Register_Type(model, lg_type("Terrain Height", "Input", "Terrain height at the sample point, in metres",
		nil,
		[]NG.Graph_Port_Desc{lg_output("Height", LEVEL_MATERIAL_FLOAT)},
	))
	NG.Graph_Register_Type(model, lg_type("Terrain Slope", "Input", "Terrain slope at the sample point (0 flat, 1 vertical)",
		nil,
		[]NG.Graph_Port_Desc{lg_output("Slope", LEVEL_MATERIAL_FLOAT)},
	))

	// A sampler samples one texture and outputs RGB plus A; the UV and scale are
	// inputs, so a texture holdout is a constant node, not a sampler.
	sampler := lg_type("Texture Sampler", "Texture", "Samples one texture and outputs RGB and A",
		[]NG.Graph_Port_Desc{
			lg_input("UV", LEVEL_MATERIAL_VEC2, NG.Graph_Value(CGUI.Vec2{})),
			lg_input("Scale", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(1))),
		},
		[]NG.Graph_Port_Desc{
			lg_output("RGB", LEVEL_MATERIAL_VEC3),
			lg_output("A", LEVEL_MATERIAL_FLOAT, LEVEL_MATERIAL_CHANNEL_COLOURS[3]),
		},
		[]NG.Graph_Config_Entry{
			{
				key = LEVEL_MATERIAL_TEXTURE_KEY,
				value = NG.Graph_Value(LEVEL_MATERIAL_TEXTURE_NONE),
				// The path is long and lives in the Inspector; the node body
				// shows the thumbnail instead of a path-wide text row.
				hidden_in_body = true,
			},
			// Atlas is a graph action; only the per-sampler virtual switch lives here.
			{key = "virtual", value = NG.Graph_Value(false)},
		},
	)
	// The sampler body shows its texture: the height reserves the thumbnail and
	// the callback decodes and draws it.
	sampler.preview = level_material_texture_preview
	sampler.preview_size = CGUI.Vec2{LEVEL_MATERIAL_PREVIEW_HEIGHT, LEVEL_MATERIAL_PREVIEW_HEIGHT}
	NG.Graph_Register_Type(model, sampler)
	NG.Graph_Register_Type(model, lg_type("Split RGBA", "Texture", "Extracts the four channels of an RGBA sample",
		[]NG.Graph_Port_Desc{
			lg_input("RGBA", LEVEL_MATERIAL_VEC4, NG.Graph_Value(CGUI.Colour{})),
		},
		[]NG.Graph_Port_Desc{
			lg_output("R", LEVEL_MATERIAL_FLOAT, LEVEL_MATERIAL_CHANNEL_COLOURS[0]),
			lg_output("G", LEVEL_MATERIAL_FLOAT, LEVEL_MATERIAL_CHANNEL_COLOURS[1]),
			lg_output("B", LEVEL_MATERIAL_FLOAT, LEVEL_MATERIAL_CHANNEL_COLOURS[2]),
			lg_output("A", LEVEL_MATERIAL_FLOAT, LEVEL_MATERIAL_CHANNEL_COLOURS[3]),
		},
	))
	// Splat Map samples the terrain footprint by world XZ. It exposes one output
	// pin per material layer; configure rebuilds the pins whenever the layer
	// count or names change, and the lowering resolves each pin back to its
	// layer id.
	splat := lg_type("Splat Map", "Terrain", "World-aligned splat layer masks; one output per layer",
		nil,
		[]NG.Graph_Port_Desc{
			lg_output("Layer 1", LEVEL_MATERIAL_FLOAT),
		},
	)
	splat.configure = level_material_splat_configure
	NG.Graph_Register_Type(model, splat)

	// Height Blend: UE-style layered blend. The weight mixes the mask with the
	// per-layer height difference so a layer can sit proud of the one below it.
	// The Weight output lets the same weight drive roughness/normal blends.
	NG.Graph_Register_Type(model, lg_type("Height Blend", "Math", "Blends A and B by a mask and per-layer height; outputs the weight too",
		[]NG.Graph_Port_Desc{
			lg_input("Colour A", LEVEL_MATERIAL_VEC3, NG.Graph_Value(CGUI.Vec3{})),
			lg_input("Colour B", LEVEL_MATERIAL_VEC3, NG.Graph_Value(CGUI.Vec3{1, 1, 1})),
			lg_input("Mask", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(0.5))),
			lg_input("Height A", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(0))),
			lg_input("Height B", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(0))),
		},
		[]NG.Graph_Port_Desc{
			lg_output("Colour", LEVEL_MATERIAL_VEC3),
			lg_output("Weight", LEVEL_MATERIAL_FLOAT),
		},
		[]NG.Graph_Config_Entry{
			{key = "Contrast", value = NG.Graph_Value(f32(1))},
		},
	))

	// Triplanar Texture: world-aligned projection for cliffs and steep slopes.
	// RGBA for colour/roughness/AO, Normal for a normal map (approximate blend).
	triplanar := lg_type("Triplanar Texture", "Texture", "World-aligned projection for steep surfaces",
		[]NG.Graph_Port_Desc{
			lg_input("World Position", LEVEL_MATERIAL_VEC3, NG.Graph_Value(CGUI.Vec3{})),
			lg_input("Normal", LEVEL_MATERIAL_VEC3, NG.Graph_Value(CGUI.Vec3{0, 1, 0})),
		},
		[]NG.Graph_Port_Desc{
			lg_output("RGBA", LEVEL_MATERIAL_VEC4),
			lg_output("RGB", LEVEL_MATERIAL_VEC3),
			lg_output("A", LEVEL_MATERIAL_FLOAT, LEVEL_MATERIAL_CHANNEL_COLOURS[3]),
			lg_output("Normal", LEVEL_MATERIAL_VEC3, LEVEL_MATERIAL_NORMAL_COLOUR),
		},
		[]NG.Graph_Config_Entry{
			{key = LEVEL_MATERIAL_TEXTURE_KEY, value = NG.Graph_Value(LEVEL_MATERIAL_TEXTURE_NONE), hidden_in_body = true},
			{key = "Scale", value = NG.Graph_Value(f32(1))},
		},
	)
	triplanar.preview = level_material_texture_preview
	triplanar.preview_size = CGUI.Vec2{LEVEL_MATERIAL_PREVIEW_HEIGHT, LEVEL_MATERIAL_PREVIEW_HEIGHT}
	NG.Graph_Register_Type(model, triplanar)

	// Distance Fade: 0 near, 1 far, from the terrain camera distance.
	NG.Graph_Register_Type(model, lg_type("Distance Fade", "Input", "0 near to 1 far by view distance",
		[]NG.Graph_Port_Desc{
			lg_input("Near", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(0))),
			lg_input("Far", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(100))),
		},
		[]NG.Graph_Port_Desc{lg_output("Fade", LEVEL_MATERIAL_FLOAT)},
	))

	// Curvature: screen-space cavity from the world normal. Convex edges are
	// high, flat faces low; One Minus turns it into a crevice mask.
	NG.Graph_Register_Type(model, lg_type("Curvature", "Input", "Screen-space cavity mask derived from the world normal",
		[]NG.Graph_Port_Desc{
			lg_input("Normal", LEVEL_MATERIAL_VEC3, NG.Graph_Value(CGUI.Vec3{0, 1, 0})),
			lg_input("Scale", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(1))),
		},
		[]NG.Graph_Port_Desc{lg_output("Curvature", LEVEL_MATERIAL_FLOAT)},
	))

	// Texture Variation: an inline modifier that re-samples the upstream texture
	// (Texture Sampler -> Texture Variation -> surface). RGBA feeds colour /
	// roughness / AO / POM height; Normal feeds a normal map with each tap's
	// rotation undone so it stays aligned with the varied colour.
	NG.Graph_Register_Type(model, lg_type(
		LEVEL_MATERIAL_VARIATION_TYPE, "Texture",
		"Re-samples the upstream texture with a repetition-breaking algorithm on a square or hex lattice",
		[]NG.Graph_Port_Desc{
			lg_input("Texture", LEVEL_MATERIAL_VEC3, NG.Graph_Value(CGUI.Vec3{})),
			lg_input("UV", LEVEL_MATERIAL_VEC2, NG.Graph_Value(CGUI.Vec2{})),
			lg_input("Scale", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(1))),
		},
		[]NG.Graph_Port_Desc{
			lg_output("RGBA", LEVEL_MATERIAL_VEC4),
			lg_output("RGB", LEVEL_MATERIAL_VEC3),
			lg_output("A", LEVEL_MATERIAL_FLOAT, LEVEL_MATERIAL_CHANNEL_COLOURS[3]),
			lg_output("Normal", LEVEL_MATERIAL_VEC3, LEVEL_MATERIAL_NORMAL_COLOUR),
		},
		[]NG.Graph_Config_Entry{
			{
				key = LEVEL_MATERIAL_VARIATION_KEY,
				value = NG.Graph_Value("Bombing"),
				options = LEVEL_MATERIAL_VARIATION_ALGORITHMS[:],
			},
			{
				key = LEVEL_MATERIAL_VARIATION_GRID_KEY,
				value = NG.Graph_Value("Square"),
				options = LEVEL_MATERIAL_VARIATION_GRIDS[:],
			},
			{key = "Cells", value = NG.Graph_Value(f32(8))},
			{key = "Strength", value = NG.Graph_Value(f32(0.5))},
			{key = "Seed", value = NG.Graph_Value(f32(0))},
		},
	))

	// Noise: fractal value noise in 0..1 for macro variation and masks (the
	// terrain auto-material's large-scale breakup). Wire Texture Coordinates
	// (world XZ on the terrain) into Position.
	NG.Graph_Register_Type(model, lg_type("Noise", "Math", "Fractal value noise for macro variation and masks",
		[]NG.Graph_Port_Desc{
			lg_input("Position", LEVEL_MATERIAL_VEC2, NG.Graph_Value(CGUI.Vec2{})),
		},
		[]NG.Graph_Port_Desc{lg_output("Value", LEVEL_MATERIAL_FLOAT)},
		[]NG.Graph_Config_Entry{
			{key = "frequency", value = NG.Graph_Value(f32(0.05))},
			{key = "octaves", value = NG.Graph_Value(i32(1))},
			{key = "seed", value = NG.Graph_Value(f32(0))},
		},
	))

	NG.Graph_Register_Type(model, lg_type("Add", "Math", "A + B",
		[]NG.Graph_Port_Desc{
			lg_input("A", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(0))),
			lg_input("B", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(0))),
		},
		[]NG.Graph_Port_Desc{lg_output("Result", LEVEL_MATERIAL_FLOAT)},
	))
	NG.Graph_Register_Type(model, lg_type("Multiply", "Math", "A * B",
		[]NG.Graph_Port_Desc{
			lg_input("A", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(1))),
			lg_input("B", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(1))),
		},
		[]NG.Graph_Port_Desc{lg_output("Result", LEVEL_MATERIAL_FLOAT)},
	))
	NG.Graph_Register_Type(model, lg_type("Lerp", "Math", "Blends A and B by T",
		[]NG.Graph_Port_Desc{
			lg_input("A", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(0))),
			lg_input("B", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(1))),
			lg_input("T", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(0.5))),
		},
		[]NG.Graph_Port_Desc{lg_output("Result", LEVEL_MATERIAL_FLOAT)},
	))
	NG.Graph_Register_Type(model, lg_type("Clamp", "Math", "Limits a value to a range",
		[]NG.Graph_Port_Desc{
			lg_input("Value", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(0))),
			lg_input("Min", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(0))),
			lg_input("Max", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(1))),
		},
		[]NG.Graph_Port_Desc{lg_output("Result", LEVEL_MATERIAL_FLOAT)},
	))
	NG.Graph_Register_Type(model, lg_type("One Minus", "Math", "1 - Value",
		[]NG.Graph_Port_Desc{
			lg_input("Value", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(0))),
		},
		[]NG.Graph_Port_Desc{lg_output("Result", LEVEL_MATERIAL_FLOAT)},
	))
	NG.Graph_Register_Type(model, lg_type("Smoothstep", "Math", "Smooth 0..1 ramp between Edge0 and Edge1",
		[]NG.Graph_Port_Desc{
			lg_input("Edge0", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(0))),
			lg_input("Edge1", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(1))),
			lg_input("X", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(0.5))),
		},
		[]NG.Graph_Port_Desc{lg_output("Result", LEVEL_MATERIAL_FLOAT)},
	))
	// Blend is the splat-driven colour blend: A and B mixed by a mask.
	NG.Graph_Register_Type(model, lg_type("Blend", "Math", "Blends colour A and B by the mask T",
		[]NG.Graph_Port_Desc{
			lg_input("A", LEVEL_MATERIAL_VEC3, NG.Graph_Value(CGUI.Vec3{})),
			lg_input("B", LEVEL_MATERIAL_VEC3, NG.Graph_Value(CGUI.Vec3{1, 1, 1})),
			lg_input("T", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(0.5))),
		},
		[]NG.Graph_Port_Desc{lg_output("Colour", LEVEL_MATERIAL_VEC3)},
	))

	// Colour-wise multiply, for tinting a sampled layer by a constant colour.
	NG.Graph_Register_Type(model, lg_type("Multiply Colour", "Math", "Colour A * Colour B",
		[]NG.Graph_Port_Desc{
			lg_input("A", LEVEL_MATERIAL_VEC3, NG.Graph_Value(CGUI.Vec3{1, 1, 1})),
			lg_input("B", LEVEL_MATERIAL_VEC3, NG.Graph_Value(CGUI.Vec3{1, 1, 1})),
		},
		[]NG.Graph_Port_Desc{lg_output("Colour", LEVEL_MATERIAL_VEC3)},
	))

	// Scalar math the landscape masks need beyond Add/Multiply/Clamp: A - B for
	// height differences, Power for contrast, Min/Max for mask combine, Abs for
	// signed distance, Fract for tiling.
	NG.Graph_Register_Type(model, lg_type("Subtract", "Math", "A - B",
		[]NG.Graph_Port_Desc{
			lg_input("A", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(0))),
			lg_input("B", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(0))),
		},
		[]NG.Graph_Port_Desc{lg_output("Result", LEVEL_MATERIAL_FLOAT)},
	))
	NG.Graph_Register_Type(model, lg_type("Divide", "Math", "A / B",
		[]NG.Graph_Port_Desc{
			lg_input("A", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(1))),
			lg_input("B", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(1))),
		},
		[]NG.Graph_Port_Desc{lg_output("Result", LEVEL_MATERIAL_FLOAT)},
	))
	NG.Graph_Register_Type(model, lg_type("Power", "Math", "A raised to B",
		[]NG.Graph_Port_Desc{
			lg_input("A", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(0))),
			lg_input("B", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(1))),
		},
		[]NG.Graph_Port_Desc{lg_output("Result", LEVEL_MATERIAL_FLOAT)},
	))
	NG.Graph_Register_Type(model, lg_type("Min", "Math", "The smaller of A and B",
		[]NG.Graph_Port_Desc{
			lg_input("A", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(0))),
			lg_input("B", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(1))),
		},
		[]NG.Graph_Port_Desc{lg_output("Result", LEVEL_MATERIAL_FLOAT)},
	))
	NG.Graph_Register_Type(model, lg_type("Max", "Math", "The larger of A and B",
		[]NG.Graph_Port_Desc{
			lg_input("A", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(0))),
			lg_input("B", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(1))),
		},
		[]NG.Graph_Port_Desc{lg_output("Result", LEVEL_MATERIAL_FLOAT)},
	))
	NG.Graph_Register_Type(model, lg_type("Abs", "Math", "The absolute value",
		[]NG.Graph_Port_Desc{
			lg_input("Value", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(0))),
		},
		[]NG.Graph_Port_Desc{lg_output("Result", LEVEL_MATERIAL_FLOAT)},
	))
	NG.Graph_Register_Type(model, lg_type("Fract", "Math", "The fractional part",
		[]NG.Graph_Port_Desc{
			lg_input("Value", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(0))),
		},
		[]NG.Graph_Port_Desc{lg_output("Result", LEVEL_MATERIAL_FLOAT)},
	))

	// Normal Map decodes an RGBA normal map (0..1) to a tangent-space normal
	// (rgba*2-1, normalized). The variation node's Normal output already returns
	// this form; this node covers a plain Texture Sampler.
	NG.Graph_Register_Type(model, lg_type("Normal Map", "Texture", "Decodes an RGBA normal map to a tangent-space normal",
		[]NG.Graph_Port_Desc{
			lg_input("RGBA", LEVEL_MATERIAL_VEC4, NG.Graph_Value(CGUI.Colour{})),
		},
		[]NG.Graph_Port_Desc{lg_output("Normal", LEVEL_MATERIAL_VEC3, LEVEL_MATERIAL_NORMAL_COLOUR)},
	))

	// Both sinks take the same PBR channels; the terrain output locks SPOM to
	// POM because a heightfield has no silhouette.
	output_ports := []NG.Graph_Port_Desc{
		lg_input("Base Colour", LEVEL_MATERIAL_VEC3, NG.Graph_Value(CGUI.Vec3{0.8, 0.8, 0.8})),
		lg_input("Metallic", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(0))),
		lg_input("AO", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(1))),
		lg_input("Normal Tangent", LEVEL_MATERIAL_VEC3, NG.Graph_Value(CGUI.Vec3{0, 0, 1}), LEVEL_MATERIAL_NORMAL_COLOUR),
		lg_input("Specular", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(0.5)), LEVEL_MATERIAL_SPECULAR_COLOUR),
		lg_input("Roughness", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(0.8)), LEVEL_MATERIAL_ROUGHNESS_COLOUR),
		lg_input("Anisotropy", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(0))),
		lg_input("POM/SPOM", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(0))),
		lg_input("Emissive Colour", LEVEL_MATERIAL_VEC3, NG.Graph_Value(CGUI.Vec3{})),
		lg_input("Opacity", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(1))),
		lg_input("Opacity Mask", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(1))),
		lg_input("Temperature", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(0.34))),
	}
	NG.Graph_Register_Type(model, lg_type(
		LEVEL_MATERIAL_GRAPH_OUTPUT, "Output", "The terrain material the level uses",
		output_ports,
		nil,
		[]NG.Graph_Config_Entry{
			// false = POM, true = SPOM. Terrain is always POM.
			{key = "spom", value = NG.Graph_Value(false), read_only = true},
			{key = LEVEL_MATERIAL_POM_DEPTH_KEY, value = NG.Graph_Value(LEVEL_MATERIAL_POM_DEPTH_DEFAULT)},
			{key = LEVEL_MATERIAL_TRIPLANAR_KEY, value = NG.Graph_Value(false)},
			{key = LEVEL_MATERIAL_ALPHA_CUTOFF_KEY, value = NG.Graph_Value(LEVEL_MATERIAL_ALPHA_CUTOFF_DEFAULT)},
		},
	))
	NG.Graph_Register_Type(model, lg_type(
		LEVEL_MATERIAL_PBR_OUTPUT, "Output", "A regular PBR material output",
		output_ports,
		nil,
		[]NG.Graph_Config_Entry{
			// false = POM, true = Silhouette POM.
			{key = "spom", value = NG.Graph_Value(false)},
			{key = LEVEL_MATERIAL_POM_DEPTH_KEY, value = NG.Graph_Value(LEVEL_MATERIAL_POM_DEPTH_DEFAULT)},
			{key = LEVEL_MATERIAL_TRIPLANAR_KEY, value = NG.Graph_Value(false)},
			{key = LEVEL_MATERIAL_ALPHA_CUTOFF_KEY, value = NG.Graph_Value(LEVEL_MATERIAL_ALPHA_CUTOFF_DEFAULT)},
		},
	))

	NG.Graph_Register_Kind(model, NG.Graph_Kind_Desc {
		name        = LEVEL_MATERIAL_GRAPH_KIND,
		description = "Terrain material dataflow",
		execution   = false,
	})
}

// level_material_type_compatible keeps the material dataflow untyped except for
// the types it knows; the terrain graph uses the same rule.
@(private)
level_material_type_compatible :: proc(user_data: rawptr, from_type, to_type: string) -> bool {
	return level_graph_type_compatible(user_data, from_type, to_type)
}

@(private)
level_material_graph_resolve_path :: proc() {
	if active := LEVEL_DOC_VALUE.terrain.material_graph; len(active) > 0 {
		level_string_own(&LEVEL_MATERIAL.path, active, EXT.allocator)
		return
	}
	LEVEL_MATERIAL.path = level_graph_asset_path(LEVEL_MATERIAL_GRAPH_FILE)
}

// level_material_graph_populate_default builds the smallest useful material:
// one sampler, its UVs and the output.
@(private)
level_material_template_add :: proc(gui: ^CGUI.GUI, type_name: string, x, y: f32) -> NG.Graph_Node_ID {
	return NG.node_graph_add_typed_node(gui, LEVEL_MATERIAL.graph, type_name, CGUI.Vec2{x, y})
}

@(private)
level_material_template_set :: proc(
	gui: ^CGUI.GUI,
	node: NG.Graph_Node_ID,
	key: string,
	value: NG.Graph_Value,
) {
	model := NG.node_graph_model(gui, LEVEL_MATERIAL.graph)
	if model == nil do return
	NG.Graph_Set_Config_Value(model, node, key, value)
}

// level_material_template_rgb wires a texture node's RGB output into a vec3
// input. Using the explicit RGB pin leaves the vector's channel pins folded.
@(private)
level_material_template_rgb :: proc(
	gui: ^CGUI.GUI,
	from: NG.Graph_Node_ID,
	to: NG.Graph_Node_ID,
	to_name: string,
) {
	level_material_connect(gui, from, "RGB", to, to_name)
}

// level_material_graph_populate_default builds the grass/rock/dirt auto-material:
// each layer is a Texture Sampler -> Texture Variation tinted by a constant colour;
// rock rises on slope, dirt on height, and a low-frequency noise perturbs the rock
// weight for macro variation. Unassigned samplers render as their tint, so the
// graph is useful before any texture is picked.
@(private)
level_material_graph_populate_default :: proc(gui: ^CGUI.GUI) {
	graph := LEVEL_MATERIAL.graph
	if graph.index == 0 do return

	uv := level_material_template_add(gui, "Texture Coordinates", 40, 40)
	level_material_template_set(gui, uv, "uv_scale", NG.Graph_Value(f32(0.1)))
	slope := level_material_template_add(gui, "Terrain Slope", 40, 160)
	height := level_material_template_add(gui, "Terrain Height", 40, 280)
	noise := level_material_template_add(gui, "Noise", 40, 400)
	level_material_template_set(gui, noise, "frequency", NG.Graph_Value(f32(0.6)))
	level_material_template_set(gui, noise, "octaves", NG.Graph_Value(i32(2)))
	level_material_connect(gui, uv, "UV", noise, "Position")

	// One textured, tinted layer: sampler -> variation -> colour multiply.
	grass_sample := level_material_template_add(gui, "Texture Sampler", 240, 40)
	grass_var := level_material_template_add(gui, "Texture Variation", 440, 40)
	grass_col := level_material_template_add(gui, "Colour", 440, 150)
	level_material_template_set(gui, grass_col, "value", NG.Graph_Value(CGUI.RGBA(0.20, 0.32, 0.10, 1)))
	grass_tint := level_material_template_add(gui, "Multiply Colour", 660, 60)

	rock_sample := level_material_template_add(gui, "Texture Sampler", 240, 200)
	rock_var := level_material_template_add(gui, "Texture Variation", 440, 200)
	rock_col := level_material_template_add(gui, "Colour", 440, 310)
	level_material_template_set(gui, rock_col, "value", NG.Graph_Value(CGUI.RGBA(0.30, 0.29, 0.26, 1)))
	rock_tint := level_material_template_add(gui, "Multiply Colour", 660, 220)

	dirt_sample := level_material_template_add(gui, "Texture Sampler", 240, 360)
	dirt_var := level_material_template_add(gui, "Texture Variation", 440, 360)
	dirt_col := level_material_template_add(gui, "Colour", 440, 470)
	level_material_template_set(gui, dirt_col, "value", NG.Graph_Value(CGUI.RGBA(0.30, 0.21, 0.11, 1)))
	dirt_tint := level_material_template_add(gui, "Multiply Colour", 660, 380)

	samples := [3]NG.Graph_Node_ID{grass_sample, rock_sample, dirt_sample}
	vars := [3]NG.Graph_Node_ID{grass_var, rock_var, dirt_var}
	tints := [3]NG.Graph_Node_ID{grass_tint, rock_tint, dirt_tint}
	cols := [3]NG.Graph_Node_ID{grass_col, rock_col, dirt_col}
	for i in 0 ..< 3 {
		level_material_connect(gui, uv, "UV", samples[i], "UV")
		level_material_connect(gui, samples[i], "RGB", vars[i], "Texture")
		level_material_template_rgb(gui, vars[i], tints[i], "A")
		level_material_connect(gui, cols[i], "Colour", tints[i], "B")
	}

	rock_mask := level_material_template_add(gui, "Smoothstep", 240, 520)
	level_material_template_set(gui, rock_mask, "Edge0", NG.Graph_Value(f32(0.35)))
	level_material_template_set(gui, rock_mask, "Edge1", NG.Graph_Value(f32(0.65)))
	level_material_connect(gui, slope, "Slope", rock_mask, "X")

	dirt_mask := level_material_template_add(gui, "Smoothstep", 240, 620)
	level_material_template_set(gui, dirt_mask, "Edge0", NG.Graph_Value(f32(25)))
	level_material_template_set(gui, dirt_mask, "Edge1", NG.Graph_Value(f32(40)))
	level_material_connect(gui, height, "Height", dirt_mask, "X")

	noise_off := level_material_template_add(gui, "Subtract", 240, 720)
	level_material_template_set(gui, noise_off, "B", NG.Graph_Value(f32(0.5)))
	level_material_connect(gui, noise, "Value", noise_off, "A")
	noise_amp := level_material_template_add(gui, "Multiply", 420, 720)
	level_material_template_set(gui, noise_amp, "B", NG.Graph_Value(f32(0.4)))
	level_material_connect(gui, noise_off, "Result", noise_amp, "A")
	rock_weight := level_material_template_add(gui, "Add", 600, 720)
	level_material_connect(gui, rock_mask, "Result", rock_weight, "A")
	level_material_connect(gui, noise_amp, "Result", rock_weight, "B")
	rock_weight_clamped := level_material_template_add(gui, "Clamp", 780, 720)
	level_material_template_set(gui, rock_weight_clamped, "Min", NG.Graph_Value(f32(0)))
	level_material_template_set(gui, rock_weight_clamped, "Max", NG.Graph_Value(f32(1)))
	level_material_connect(gui, rock_weight, "Result", rock_weight_clamped, "Value")

	grass_rock := level_material_template_add(gui, "Blend", 900, 160)
	level_material_connect(gui, grass_tint, "Colour", grass_rock, "A")
	level_material_connect(gui, rock_tint, "Colour", grass_rock, "B")
	level_material_connect(gui, rock_weight_clamped, "Result", grass_rock, "T")

	with_dirt := level_material_template_add(gui, "Blend", 1100, 300)
	level_material_connect(gui, grass_rock, "Colour", with_dirt, "A")
	level_material_connect(gui, dirt_tint, "Colour", with_dirt, "B")
	level_material_connect(gui, dirt_mask, "Result", with_dirt, "T")

	out := level_material_template_add(gui, LEVEL_MATERIAL_GRAPH_OUTPUT, 1300, 300)
	level_material_connect(gui, with_dirt, "Colour", out, "Base Colour")

	LEVEL_MATERIAL.fitted = false
}

@(private)
level_material_connect :: proc(
	gui: ^CGUI.GUI,
	from_node: NG.Graph_Node_ID,
	from_name: string,
	to_node: NG.Graph_Node_ID,
	to_name: string,
) {
	model := NG.node_graph_model(gui, LEVEL_MATERIAL.graph)
	from := level_graph_port_id(model, from_node, from_name, .Output)
	to := level_graph_port_id(model, to_node, to_name, .Input)
	if from.index == 0 || to.index == 0 do return
	_ = NG.node_graph_connect(gui, LEVEL_MATERIAL.graph, from_node, from, to_node, to)
}

@(private)
level_material_graph_load_saved :: proc() {
	gui := LEVEL_MATERIAL.gui
	if level_graph_live_nodes(gui, LEVEL_MATERIAL.graph) == 0 do level_material_graph_populate_default(gui)
	if len(LEVEL_MATERIAL.path) == 0 || !os.exists(LEVEL_MATERIAL.path) do return

	if loaded, _ := level_graph_load_path(gui, LEVEL_MATERIAL.graph, LEVEL_MATERIAL.path); loaded {
		if model := NG.node_graph_model(gui, LEVEL_MATERIAL.graph); model != nil {
			level_material_migrate_config(model)
		}
		level_material_graph_set_status("Loaded the saved material graph.")
	}
}

// level_material_migrate_config adds config entries a newer catalog declared to
// nodes from an older save, so a new switch (POM Depth) appears on an existing
// graph. Ports are left alone: removing a stale port would tear down its wires.
@(private)
level_material_migrate_config :: proc(model: ^NG.Node_Graph) {
	added_port := false
	for &node in model.nodes {
		if !node.alive do continue
		index := NG.Graph_Find_Type(model, node.type_name)
		if index < 0 do continue
		for entry in model.types[index].config {
			if entry.read_only do continue
			if _, has := NG.Graph_Get_Config_Value(model, node.id, entry.key); has do continue
			NG.Graph_Set_Config_Value(model, node.id, entry.key, entry.value)
		}
		if node.type_name != LEVEL_MATERIAL_GRAPH_OUTPUT && node.type_name != LEVEL_MATERIAL_PBR_OUTPUT {
			continue
		}
		if level_graph_port_id(model, node.id, "Temperature", .Input).index != 0 do continue
		NG.Graph_Add_Port(&node, lg_input("Temperature", LEVEL_MATERIAL_FLOAT, NG.Graph_Value(f32(0.34))))
		added_port = true
	}
	if added_port do NG.Graph_Geometry_Invalidate(model)
}

// level_material_meta_bool reads a graph-level flag; metadata travels in the
// .bgraph, so the settings save with the graph.
@(private)
level_material_meta_bool :: proc(gui: ^CGUI.GUI, key: string) -> bool {
	value, ok := NG.node_graph_get_metadata(gui, LEVEL_MATERIAL.graph, key)
	return ok && (value == "1" || value == "true")
}

@(private)
level_material_graph_load_settings :: proc(gui: ^CGUI.GUI) {
	atlas := level_material_meta_bool(gui, LEVEL_MATERIAL_META_ATLAS)
	virtual := level_material_meta_bool(gui, LEVEL_MATERIAL_META_VIRTUAL)
	if LEVEL_MATERIAL.atlas_check.index != 0 do CGUI.check_box_set(gui, LEVEL_MATERIAL.atlas_check, atlas)
	if LEVEL_MATERIAL.virtual_check.index != 0 do CGUI.check_box_set(gui, LEVEL_MATERIAL.virtual_check, virtual)
	LEVEL_MATERIAL.atlas_last = atlas
	LEVEL_MATERIAL.virtual_last = virtual
	level_material_graph_apply_settings(gui, atlas, virtual)
}

// level_material_graph_apply_settings reflects graph-level packing in the UI and
// on every sampler node. While the atlas is on, `virtual` is a graph property,
// so each sampler's switch becomes read-only and mirrors it.
@(private)
level_material_graph_apply_settings :: proc(gui: ^CGUI.GUI, atlas, virtual: bool) {
	if LEVEL_MATERIAL.virtual_check.index != 0 {
		CGUI.Widget_Set_Enabled(gui, LEVEL_MATERIAL.virtual_check, atlas)
	}
	if LEVEL_MATERIAL.settings_note.index != 0 {
		level_set_text(
			level_graph_pack(LEVEL_MATERIAL.settings_note),
			atlas ? "One atlas for all samplers; virtual is graph-wide." :
				"No atlas: each sampler owns its virtual switch.",
		)
	}
	model := NG.node_graph_model(gui, LEVEL_MATERIAL.graph)
	if model == nil do return
	for &node in model.nodes {
		if !node.alive || node.type_name != "Texture Sampler" do continue
		for &entry in node.config {
			if entry.key != "virtual" do continue
			entry.read_only = atlas
			if atlas do entry.value = NG.Graph_Value(virtual)
			break
		}
	}
}

@(private)
level_material_graph_save :: proc() -> bool {
	return level_graph_write(
		LEVEL_MATERIAL.gui, LEVEL_MATERIAL.graph, LEVEL_MATERIAL.path, "material graph",
		level_material_graph_set_status,
	)
}

// level_material_save_dialog_or_new_pressed starts the right-click "Create new"
// flow: pick a save path, build a default material graph there and bind it.
@(private)
level_material_graph_save_dialog :: proc "c" (user: rawptr, path: [^]u8, path_len: u32) {
	context = runtime.default_context()
	_ = user
	if path_len == 0 do return
	abs := string(path[:path_len])
	save_path := abs
	allocated := false
	if !strings.equal_fold(filepath.ext(abs), ".bgraph") {
		save_path = fmt.aprintf("%s.bgraph", abs, allocator = EXT.allocator)
		allocated = true
	}
	defer if allocated do delete(save_path, EXT.allocator)

	if LEVEL_MATERIAL.gui == nil || LEVEL_MATERIAL.graph.index == 0 {
		level_log("terrain material: the material graph panel is unavailable\n", reveal = true)
		return
	}
	header := fmt.tprintf("graph version=1 kind=\"%s\"\n", LEVEL_MATERIAL_GRAPH_KIND)
	if !NG.node_graph_load(LEVEL_MATERIAL.gui, LEVEL_MATERIAL.graph, header) do return
	NG.node_graph_set_kind(LEVEL_MATERIAL.gui, LEVEL_MATERIAL.graph, LEVEL_MATERIAL_GRAPH_KIND)
	level_material_graph_populate_default(LEVEL_MATERIAL.gui)
	level_material_graph_load_settings(LEVEL_MATERIAL.gui)
	LEVEL_MATERIAL.splat_ports_hash = 0
	LEVEL_MATERIAL.fitted = false
	level_string_own(&LEVEL_MATERIAL.path, save_path, EXT.allocator)
	if !level_material_graph_save() {
		level_log(fmt.tprintf("terrain material: could not write %s\n", save_path), reveal = true)
		return
	}
	terrain := level_material_terrain_for_entity(LEVEL_MATERIAL.create_entity)
	if terrain == nil do terrain = &LEVEL_DOC_VALUE.terrain
	level_terrain_set_material_graph(terrain, save_path, EXT.allocator)
	if terrain == &LEVEL_DOC_VALUE.terrain {
		switch level_material_commit_to_terrain() {
		case .Ok:
			LEVEL_MATERIAL.apply_pending = false
		case .Retry:
			LEVEL_MATERIAL.apply_pending = true
			LEVEL_MATERIAL.apply_retry_frames = 0
		case .Failed:
			LEVEL_MATERIAL.apply_pending = false
			level_material_fallback_prototype()
		}
	}
	LEVEL_MATERIAL.create_entity = 0
	LEVEL.terrain_status_key = ~u64(0)
	level_log(fmt.tprintf("terrain material: created %s\n", save_path), reveal = true)
}

@(private)
level_material_terrain_for_entity :: proc(entity: u32) -> ^LEVEL_TERRAIN {
	if entity == 0 do return nil
	if terrain := &LEVEL_DOC_VALUE.terrain;
	   terrain.has_entity && terrain.entity == entity {
		return terrain
	}
	for &terrain in LEVEL_DOC_VALUE.other_terrains {
		if terrain.has_entity && terrain.entity == entity do return &terrain
	}
	return nil
}

// === Terrain material graph extension handlers (Inspector slot) ===

@(private)
level_terrain_graph_is_terrain :: proc "c" (user: rawptr, entity: u32) -> bool {
	context = runtime.default_context()
	_ = user
	return level_material_terrain_for_entity(entity) != nil
}

@(private)
level_terrain_graph_get_path :: proc "c" (
	user: rawptr,
	entity: u32,
	out: [^]u8,
	capacity: u32,
) -> u32 {
	context = runtime.default_context()
	_ = user
	if out == nil || capacity == 0 do return 0
	terrain := level_material_terrain_for_entity(entity)
	if terrain == nil || len(terrain.material_graph) == 0 do return 0
	n := min(len(terrain.material_graph), int(capacity))
	copy(out[:n], terrain.material_graph[:n])
	return u32(n)
}

@(private)
level_terrain_graph_set_path :: proc "c" (
	user: rawptr,
	entity: u32,
	path: [^]u8,
	path_len: u32,
) -> bool {
	context = runtime.default_context()
	_ = user
	terrain := level_material_terrain_for_entity(entity)
	if terrain == nil do return false
	if path_len == 0 || path == nil {
		level_terrain_set_material_graph(terrain, "", EXT.allocator)
		if terrain == &LEVEL_DOC_VALUE.terrain {
			LEVEL_MATERIAL.applied = false
			LEVEL_MATERIAL.restore_attempted = false
			if EXT.renderer != nil && EXT.renderer.terrain_use_prototype != nil {
				EXT.renderer.terrain_use_prototype()
			}
		}
		LEVEL.terrain_status_key = ~u64(0)
		return true
	}
	target := string(path[:path_len])
	if terrain == &LEVEL_DOC_VALUE.terrain {
		if !level_material_bind_graph_path(target) do return false
		LEVEL.terrain_status_key = ~u64(0)
		return true
	}
	if !os.exists(target) {
		level_log(fmt.tprintf("terrain material: %s is missing\n", filepath.base(target)), reveal = true)
		return false
	}
	level_terrain_set_material_graph(terrain, target, EXT.allocator)
	LEVEL.terrain_status_key = ~u64(0)
	level_log(fmt.tprintf("terrain material: bound %s\n", filepath.base(target)), reveal = true)
	return true
}

@(private)
level_terrain_graph_create :: proc "c" (user: rawptr, entity: u32) -> bool {
	context = runtime.default_context()
	_ = user
	terrain := level_material_terrain_for_entity(entity)
	if terrain == nil || terrain.cells == 0 {
		level_log("terrain: generate a terrain before creating a material graph\n", reveal = true)
		return false
	}
	LEVEL_MATERIAL.create_entity = entity
	level_dialog_request(
		LEVEL_DIALOG_MATERIAL_GRAPH_SAVE, LEVEL_MATERIAL_FILTERS[:],
		level_dialog_location("assets/graphs/terrain"), "terrain material: ",
		kind = .Save,
	)
	return true
}

@(private)
level_material_new_pressed :: proc(g: ^CGUI.GUI, id: CGUI.Widget_ID) {
	context = runtime.default_context()
	if LEVEL_MATERIAL.graph.index == 0 do return
	header := fmt.tprintf("graph version=1 kind=\"%s\"\n", LEVEL_MATERIAL_GRAPH_KIND)
	if !NG.node_graph_load(LEVEL_MATERIAL.gui, LEVEL_MATERIAL.graph, header) do return
	NG.node_graph_set_kind(LEVEL_MATERIAL.gui, LEVEL_MATERIAL.graph, LEVEL_MATERIAL_GRAPH_KIND)
	level_material_graph_populate_default(LEVEL_MATERIAL.gui)
	level_material_graph_load_settings(LEVEL_MATERIAL.gui)
	LEVEL_MATERIAL.splat_ports_hash = 0
	level_material_graph_set_status("New terrain material graph.")
}

@(private)
level_material_open_pressed :: proc(g: ^CGUI.GUI, id: CGUI.Widget_ID) {
	context = runtime.default_context()
	level_dialog_request(
		LEVEL_DIALOG_MATERIAL_GRAPH, LEVEL_MATERIAL_FILTERS[:],
		level_dialog_location("assets/graphs/terrain"), "terrain material: ",
	)
}

@(private)
level_material_save_pressed :: proc(g: ^CGUI.GUI, id: CGUI.Widget_ID) {
	context = runtime.default_context()
	if !level_material_graph_save() do return
	level_log("terrain material: graph saved\n")
	// Re-apply automatically when this graph is the terrain's active material.
	if level_material_graph_is_active() {
		_ = level_material_apply_to_terrain()
	}
}

// level_material_same_path compares two asset paths, tolerating separator and
// case differences on Windows.
@(private)
level_material_same_path :: proc(a, b: string) -> bool {
	if len(a) == 0 || len(b) == 0 do return false
	ca, a_err := filepath.clean(a, context.temp_allocator)
	cb, b_err := filepath.clean(b, context.temp_allocator)
	if a_err != nil do ca = a
	if b_err != nil do cb = b
	return strings.equal_fold(ca, cb)
}

@(private)
level_material_graph_is_active :: proc() -> bool {
	return level_material_same_path(LEVEL_MATERIAL.path, LEVEL_DOC_VALUE.terrain.material_graph)
}

// level_material_apply_to_terrain lowers the authored graph to IR, emits a
// terrain surface fragment and hands it to the renderer, which compiles it into
// the Terrain bucket pipeline. A sampler whose texture is still streaming
// returns .Retry so the caller can re-apply once it is resident. Splat maps are
// editor-time placement data, never part of this render path.
@(private)
LEVEL_MATERIAL_APPLY :: enum u8 {
	Ok,
	Retry,
	Failed,
}

@(private)
level_material_apply_to_terrain :: proc(quiet := false) -> LEVEL_MATERIAL_APPLY {
	model := NG.node_graph_model(LEVEL_MATERIAL.gui, LEVEL_MATERIAL.graph)
	if model == nil do return .Failed

	b: shader_graph.Builder
	shader_graph.builder_init(&b)
	defer shader_graph.builder_destroy(&b)

	mat, ok := level_material_graph_to_ir(model, &b)
	if mat == nil || !ok {
		level_material_graph_set_status("Apply: the graph has an unsupported node.")
		level_log("terrain material: apply failed (unsupported node)\n", reveal = true)
		return .Failed
	}
	renderer := EXT.renderer
	if renderer == nil || renderer.set_terrain_shader_source == nil {
		level_material_graph_set_status("Apply: the renderer does not expose generated shaders.")
		return .Failed
	}
	if len(mat.samplers) > 0 && renderer.texture_bindless_index == nil {
		level_material_graph_set_status("Apply: the renderer cannot resolve textures.")
		return .Failed
	}
	// Resolve every texture to its packed bindless index before emitting, so the
	// generated fragment samples the renderer's arrays and the pipeline has a
	// complete descriptor set to bind. A non-resident asset is queued and pinned
	// by the renderer; the caller retries once it streams.
	for &sampler in mat.samplers {
		// The asset DB only accepts paths inside the asset root. Catch an
		// absolute/out-of-tree source here instead of retrying forever.
		if !Core.asset_source_is_safe(sampler.path) {
			level_material_graph_set_status(
				"Apply: a texture is outside the asset root; pick one from the project assets.",
			)
			level_log(
				fmt.tprintf("terrain material: %s is outside the asset root\n", sampler.path),
				reveal = true,
			)
			return .Failed
		}
		index: u32
		if !renderer.texture_bindless_index(raw_data(sampler.path), u32(len(sampler.path)), &index) {
			if !quiet {
				level_material_graph_set_status(
					"Apply: a texture is still loading; it will apply when it streams.",
				)
				level_log("terrain material: waiting for a texture to stream\n", reveal = true)
			}
			return .Retry
		}
		sampler.bindless = index
	}

	// Queue the depth-only sibling first: the surface setter flips the renderer's
	// pending flag after both buffers are up to date, so one apply carries both
	// shaders and the Hi-Z prepass matches the mask.
	depth_source := shader_graph.emit_terrain_depth_fragment(mat, EXT.allocator)
	defer delete(depth_source, EXT.allocator)
	if renderer.set_terrain_depth_shader_source != nil {
		_ = renderer.set_terrain_depth_shader_source(
			raw_data(depth_source), u32(len(depth_source)),
		)
	}

	if renderer.set_terrain_thermal_shader_source != nil {
		thermal_source := shader_graph.emit_terrain_thermal_fragment(mat, EXT.allocator)
		defer delete(thermal_source, EXT.allocator)
		_ = renderer.set_terrain_thermal_shader_source(
			raw_data(thermal_source), u32(len(thermal_source)),
		)
	}

	source := shader_graph.emit_terrain_fragment(mat, EXT.allocator)
	defer delete(source, EXT.allocator)
	if !renderer.set_terrain_shader_source(raw_data(source), u32(len(source))) {
		level_material_graph_set_status("Apply: the generated shader was rejected.")
		return .Failed
	}
	LEVEL_MATERIAL.applied = true
	level_material_graph_set_status("Applied the graph to the terrain surface.")
	level_log("terrain material: applied the graph to the terrain surface\n", reveal = true)
	return .Ok
}

// level_material_commit_to_terrain applies the graph and binds it as the terrain's
// active material asset, so later saves of this graph re-apply automatically.
@(private)
level_material_commit_to_terrain :: proc(quiet := false) -> LEVEL_MATERIAL_APPLY {
	result := level_material_apply_to_terrain(quiet)
	if result == .Ok && len(LEVEL_MATERIAL.path) > 0 {
		level_terrain_set_material_graph(
			&LEVEL_DOC_VALUE.terrain, LEVEL_MATERIAL.path, EXT.allocator,
		)
	}
	return result
}

@(private)
level_material_apply_pressed :: proc(g: ^CGUI.GUI, id: CGUI.Widget_ID) {
	context = runtime.default_context()
	_ = g
	_ = id
	LEVEL_MATERIAL.apply_pending = level_material_commit_to_terrain() == .Retry
	LEVEL_MATERIAL.apply_retry_frames = 0
}

@(private)
level_material_graph_dialog :: proc "c" (user: rawptr, path: [^]u8, path_len: u32) {
	context = runtime.default_context()
	if path_len == 0 do return
	file := string(path[:path_len])
	data, read_err := os.read_entire_file(file, EXT.allocator)
	if read_err != nil {
		level_log(fmt.tprintf("terrain material: could not read %s\n", file), reveal = true)
		return
	}
	defer delete(data, EXT.allocator)
	if !NG.node_graph_load(LEVEL_MATERIAL.gui, LEVEL_MATERIAL.graph, string(data)) {
		level_log(fmt.tprintf("terrain material: %s is not a material graph\n", file), reveal = true)
		return
	}
	level_graph_clear_baked_colours(LEVEL_MATERIAL.gui, LEVEL_MATERIAL.graph)
	if model := NG.node_graph_model(LEVEL_MATERIAL.gui, LEVEL_MATERIAL.graph); model != nil {
		level_material_migrate_config(model)
	}
	level_string_own(&LEVEL_MATERIAL.path, file, EXT.allocator)
	LEVEL_MATERIAL.fitted = false
	LEVEL_MATERIAL.applied = false
	LEVEL_MATERIAL.apply_pending = false
	LEVEL_MATERIAL.restore_attempted = false
	level_terrain_set_material_graph(&LEVEL_DOC_VALUE.terrain, file, EXT.allocator)
	level_material_graph_load_settings(LEVEL_MATERIAL.gui)
	LEVEL_MATERIAL.splat_ports_hash = 0
	level_material_graph_set_status(fmt.tprintf("Loaded %s.", filepath.base(file)))
	level_log(fmt.tprintf("terrain material: loaded %s\n", file), reveal = true)
}

// level_material_graph_step_settings reacts to the graph-level packing switches.
// Atlas is always a graph action; virtual is one only while the atlas exists.
@(private)
level_material_graph_step_settings :: proc(gui: ^CGUI.GUI) {
	if LEVEL_MATERIAL.atlas_check.index == 0 do return
	atlas := CGUI.check_box_is_on(gui, LEVEL_MATERIAL.atlas_check)
	virtual := LEVEL_MATERIAL.virtual_check.index != 0 &&
		CGUI.check_box_is_on(gui, LEVEL_MATERIAL.virtual_check)
	mode_changed := atlas != LEVEL_MATERIAL.atlas_last
	virtual_changed := atlas && virtual != LEVEL_MATERIAL.virtual_last
	if !mode_changed && !virtual_changed do return

	if mode_changed && !atlas {
		// Without an atlas the per-sampler switch owns virtual, so the graph
		// toggle clears and becomes disabled.
		virtual = false
		if LEVEL_MATERIAL.virtual_check.index != 0 {
			CGUI.check_box_set(gui, LEVEL_MATERIAL.virtual_check, false)
		}
	}
	LEVEL_MATERIAL.atlas_last = atlas
	LEVEL_MATERIAL.virtual_last = virtual
	NG.node_graph_set_metadata(
		gui, LEVEL_MATERIAL.graph, LEVEL_MATERIAL_META_ATLAS, atlas ? "1" : "0",
	)
	NG.node_graph_set_metadata(
		gui, LEVEL_MATERIAL.graph, LEVEL_MATERIAL_META_VIRTUAL, virtual ? "1" : "0",
	)
	level_material_graph_apply_settings(gui, atlas, virtual)
	level_material_graph_set_status("Terrain material settings changed.")
}

// level_material_retry_pending re-applies a graph whose textures were still
// streaming on the first attempt, instead of making the user press Apply again.
@(private)
level_material_retry_pending :: proc() {
	if !LEVEL_MATERIAL.apply_pending do return
	if LEVEL_MATERIAL.apply_retry_frames >= LEVEL_MATERIAL_APPLY_RETRY_LIMIT {
		LEVEL_MATERIAL.apply_pending = false
		level_material_graph_set_status(
			"Apply: a texture did not load; check the asset root and the terminal.",
		)
		return
	}
	LEVEL_MATERIAL.apply_retry_frames += 1
	if LEVEL_MATERIAL.apply_retry_frames % LEVEL_MATERIAL_APPLY_RETRY_FRAMES != 0 do return
	switch level_material_commit_to_terrain(true) {
	case .Ok, .Failed:
		LEVEL_MATERIAL.apply_pending = false
	case .Retry:
		// Keep waiting for the texture.
	}
}

@(private)
level_material_graph_step :: proc() {
	if !LEVEL_MATERIAL.built do return
	level_material_restore()
	level_material_retry_pending()
	gui := LEVEL_MATERIAL.gui
	// Keep splat layer pins current even while the graph panel is hidden, so a
	// layer added in the terrain tool is ready the next time the graph opens.
	level_material_splat_sync_ports(gui)
	if !level_graph_panel_step(
		gui, LEVEL_MATERIAL.panel, LEVEL_MATERIAL.inspector, LEVEL_MATERIAL.graph,
		&LEVEL_MATERIAL.fitted,
	) {
		return
	}
	level_material_graph_step_settings(gui)
}

// level_material_restore re-binds the terrain's saved material graph after a
// document load or an active-region swap. The graph asset itself lives in a
// .bgraph file; only its path travels in the .blevel. Loading the file and
// applying it is what makes the surface survive a restart.
@(private)
level_material_restore :: proc() {
	version := level_doc_version()
	doc_changed := LEVEL_MATERIAL.restore_version != version
	if doc_changed {
		LEVEL_MATERIAL.restore_version = version
		LEVEL_MATERIAL.restore_attempted = false
	}

	active := LEVEL_DOC_VALUE.terrain.material_graph
	if len(active) == 0 {
		if LEVEL_MATERIAL.applied do level_material_fallback_prototype()
		return
	}

	same := level_material_same_path(LEVEL_MATERIAL.path, active)
	if !same do LEVEL_MATERIAL.restore_attempted = false
	if !doc_changed && same &&
	   (LEVEL_MATERIAL.applied || LEVEL_MATERIAL.apply_pending || LEVEL_MATERIAL.restore_attempted) {
		return
	}
	LEVEL_MATERIAL.restore_attempted = true

	if !same || !LEVEL_MATERIAL.applied {
		if !os.exists(active) {
			level_log(fmt.tprintf("terrain material: %s is missing\n", active), reveal = true)
			level_material_fallback_prototype()
			return
		}
		if loaded, _ := level_graph_load_path(LEVEL_MATERIAL.gui, LEVEL_MATERIAL.graph, active);
		   loaded {
			if model := NG.node_graph_model(LEVEL_MATERIAL.gui, LEVEL_MATERIAL.graph); model != nil {
				level_material_migrate_config(model)
			}
			level_string_own(&LEVEL_MATERIAL.path, active, EXT.allocator)
			LEVEL_MATERIAL.fitted = false
			LEVEL_MATERIAL.splat_ports_hash = 0
			level_material_graph_load_settings(LEVEL_MATERIAL.gui)
		} else {
			level_log(
				fmt.tprintf("terrain material: could not load %s\n", active), reveal = true,
			)
			level_material_fallback_prototype()
			return
		}
	}

	switch level_material_apply_to_terrain(true) {
	case .Ok:
		LEVEL_MATERIAL.apply_pending = false
	case .Retry:
		LEVEL_MATERIAL.apply_pending = true
		LEVEL_MATERIAL.apply_retry_frames = 0
	case .Failed:
		LEVEL_MATERIAL.apply_pending = false
		level_material_fallback_prototype()
	}
}

// level_material_bind_graph_path loads an existing .bgraph into the material
// graph panel (when built), binds it to the active terrain and applies it. With
// no panel yet, the path is still bound so the restore step compiles it later.
@(private)
level_material_bind_graph_path :: proc(path: string) -> bool {
	terrain := &LEVEL_DOC_VALUE.terrain
	if terrain.cells == 0 {
		level_log("terrain: generate a terrain before binding a material graph\n", reveal = true)
		return false
	}
	if !os.exists(path) {
		level_log(fmt.tprintf("terrain material: %s is missing\n", filepath.base(path)), reveal = true)
		return false
	}
	if LEVEL_MATERIAL.gui != nil && LEVEL_MATERIAL.graph.index != 0 {
		data, read_err := os.read_entire_file(path, EXT.allocator)
		if read_err != nil {
			level_log(fmt.tprintf("terrain material: could not read %s\n", filepath.base(path)), reveal = true)
			return false
		}
		defer delete(data, EXT.allocator)
		if !NG.node_graph_load(LEVEL_MATERIAL.gui, LEVEL_MATERIAL.graph, string(data)) {
			level_log(fmt.tprintf("terrain material: %s is not a material graph\n", filepath.base(path)), reveal = true)
			return false
		}
		level_graph_clear_baked_colours(LEVEL_MATERIAL.gui, LEVEL_MATERIAL.graph)
		if model := NG.node_graph_model(LEVEL_MATERIAL.gui, LEVEL_MATERIAL.graph); model != nil {
			level_material_migrate_config(model)
		}
		level_string_own(&LEVEL_MATERIAL.path, path, EXT.allocator)
		LEVEL_MATERIAL.fitted = false
		LEVEL_MATERIAL.splat_ports_hash = 0
		level_material_graph_load_settings(LEVEL_MATERIAL.gui)
		level_terrain_set_material_graph(terrain, path, EXT.allocator)
		switch level_material_commit_to_terrain() {
		case .Ok:
			LEVEL_MATERIAL.apply_pending = false
		case .Retry:
			LEVEL_MATERIAL.apply_pending = true
			LEVEL_MATERIAL.apply_retry_frames = 0
		case .Failed:
			LEVEL_MATERIAL.apply_pending = false
			level_material_fallback_prototype()
		}
		level_log(fmt.tprintf("terrain material: bound %s\n", filepath.base(path)), reveal = true)
		return true
	}
	level_terrain_set_material_graph(terrain, path, EXT.allocator)
	LEVEL_MATERIAL.restore_attempted = false
	level_log(fmt.tprintf("terrain material: bound %s\n", filepath.base(path)), reveal = true)
	return true
}

@(private)
level_material_fallback_prototype :: proc() {
	LEVEL_MATERIAL.applied = false
	if EXT.renderer != nil && EXT.renderer.terrain_use_prototype != nil {
		EXT.renderer.terrain_use_prototype()
	}
}
