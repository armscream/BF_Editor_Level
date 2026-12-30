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
import Optics "../../Shared/Optics_ABI"
import CGUI "../../Modules/BF_UI/facade"
import formats "../../Shared/Asset_Formats"
import shader_graph "../../Shared/Shader_Graph"

LEVEL_MATERIAL_GRAPH_TOOL_KEY :: "level_terrain_material_graph"
LEVEL_DIALOG_MATERIAL_GRAPH :: "level/material_graph"
LEVEL_DIALOG_MATERIAL_TEXTURE :: "level/material_texture"
LEVEL_DIALOG_MATERIAL_GRAPH_SAVE :: "level/material_graph_save"

LEVEL_MATERIAL_GRAPH_KIND :: formats.TERRAIN_MATERIAL_GRAPH_KIND
LEVEL_MATERIAL_PBR_KIND :: formats.MATERIAL_GRAPH_KIND
LEVEL_MATERIAL_GRAPH_OUTPUT :: formats.TERRAIN_MATERIAL_GRAPH_OUTPUT_TYPE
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

// PBR output switches for imported mesh materials. They select the geometry
// bucket's cull/blend state when the graph is lowered.
LEVEL_MATERIAL_DOUBLE_SIDED_KEY :: "Double Sided"
LEVEL_MATERIAL_TRANSPARENT_KEY :: "Transparent"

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
LEVEL_MATERIAL_TEXTURE2D :: "texture2d"
LEVEL_MATERIAL_MATERIALATTRS :: "materialattrs"

// Unlit is a compile-time output option: the surface colour becomes Emissive.
LEVEL_MATERIAL_SHADING_MODEL_KEY :: "Shading Model"
LEVEL_MATERIAL_SHADING_MODELS := [?]string{"Default Lit", "Unlit"}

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
LEVEL_MATERIAL_PREVIEW_WIDTH :: 180
LEVEL_MATERIAL_PREVIEW_HEIGHT :: 64

// A texture that is still streaming on Apply is retried automatically rather
// than making the user press Apply again; give up after a few seconds.
LEVEL_MATERIAL_APPLY_RETRY_FRAMES :: 12
LEVEL_MATERIAL_APPLY_RETRY_LIMIT  :: 300

// LEVEL_MATERIAL_PREVIEW caches the thumbnail of one sampler source. The
// runtime never hands .btex pixels to the UI, so the texture is decoded here
// and uploaded through the GUI atlas, once per source.
@(private)
LEVEL_MATERIAL_PREVIEW :: struct {
	source:  string,
	texture: CGUI.Texture,
}

// LEVEL_MATERIAL_PREVIEW_CACHE keys the thumbnails by source. The capacity is
// the number of distinct textures one graph may show before the oldest slot is
// recycled; a fixed array keeps the cache off the heap.
@(private)
LEVEL_MATERIAL_PREVIEW_CACHE :: struct {
	entries: [16]LEVEL_MATERIAL_PREVIEW,
	count:   int,
}

// LEVEL_MATERIAL_COMMON is the state every material graph panel shares: the
// canvas and inspector widgets, the owned graph file path, the sampler waiting
// on a texture dialog and the per-panel thumbnail cache. Terrain-specific and
// imported-material panels embed it with `using`.
@(private)
LEVEL_MATERIAL_COMMON :: struct {
	gui:          ^CGUI.GUI,
	panel:        u64,
	graph:        CGUI.Widget_ID,
	inspector:    CGUI.Widget_ID,
	status:       CGUI.Widget_ID,
	built:        bool,
	fitted:       bool,
	path:         string,
	model:        ^CGUI.Node_Graph,
	texture_node: CGUI.Graph_Node_ID,
	previews:     LEVEL_MATERIAL_PREVIEW_CACHE,
}

@(private)
LEVEL_MATERIAL_DROP :: struct {
	active: bool,
	common: ^LEVEL_MATERIAL_COMMON,
	node:   CGUI.Graph_Node_ID,
}

@(private)
LEVEL_MATERIAL_DROP_STATE := LEVEL_MATERIAL_DROP{}

@(private)
LEVEL_MATERIAL_UI :: struct {
	using common: LEVEL_MATERIAL_COMMON,
	atlas_check:   CGUI.Widget_ID,
	virtual_check: CGUI.Widget_ID,
	settings_note: CGUI.Widget_ID,
	atlas_last:    bool,
	virtual_last:  bool,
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

// LEVEL_MATERIAL_TEXTURE_TARGET records which panel opened the shared texture
// picker dialog so its completion writes back to that panel's graph.
@(private)
LEVEL_MATERIAL_TEXTURE_TARGET: ^LEVEL_MATERIAL_COMMON = nil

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
	level_material_preview_free(LEVEL_MATERIAL.gui, &LEVEL_MATERIAL.previews)
	if LEVEL_MATERIAL_DROP_STATE.common == &LEVEL_MATERIAL.common {
		LEVEL_MATERIAL_DROP_STATE = {}
	}
	level_string_own(&LEVEL_MATERIAL.path, "", EXT.allocator)
	if LEVEL_MATERIAL_TEXTURE_TARGET == &LEVEL_MATERIAL.common do LEVEL_MATERIAL_TEXTURE_TARGET = nil
	LEVEL_MATERIAL = {}
}

@(private)
level_material_common_set_status :: proc(common: ^LEVEL_MATERIAL_COMMON, text: string) {
	if common != nil && common.status.index != 0 {
		level_set_text(level_graph_pack(common.status), text)
	}
}

@(private)
level_material_graph_set_status :: proc(text: string) {
	level_material_common_set_status(&LEVEL_MATERIAL.common, text)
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
	LEVEL_MATERIAL_TEXTURE_TARGET = nil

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

	LEVEL_MATERIAL.graph = level_graph_make_canvas(
		gui, root, "level.mat.area", "level.mat.canvas",
	)
	LEVEL_MATERIAL.model = CGUI.node_graph_model(gui, LEVEL_MATERIAL.graph)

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
	node: CGUI.Graph_Node_ID,
) {
	context = runtime.default_context()
	// Double-clicking a sampler picks its texture; every other node keeps the
	// inspector refresh a double click has always done.
	if model := CGUI.node_graph_model(g, graph); model != nil {
		if sampler := CGUI.Node_Graph_Node_Of(model, node); sampler != nil &&
		   level_material_node_has_texture(sampler.type_name) {
			LEVEL_MATERIAL.texture_node = node
			LEVEL_MATERIAL_TEXTURE_TARGET = &LEVEL_MATERIAL.common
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
	case "Texture Sampler", "Texture Sample Parameter 2D", "Triplanar Texture",
	     "Texture Object", "Texture Object Parameter":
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
level_material_texture_asset_source :: proc(asset_source: string) -> string {
	if filepath.is_abs(asset_source) do return level_material_texture_source(asset_source)
	return strings.clone(asset_source, EXT.allocator)
}

@(private)
level_material_texture_assign :: proc(
	common: ^LEVEL_MATERIAL_COMMON,
	node_id: CGUI.Graph_Node_ID,
	source: string,
) -> bool {
	if common == nil || common.gui == nil || common.graph.index == 0 do return false
	model := common.model
	if model == nil do return false
	sampler := CGUI.Node_Graph_Node_Of(model, node_id)
	if sampler == nil || !level_material_node_has_texture(sampler.type_name) do return false
	CGUI.node_graph_set_config_value(
		common.gui, common.graph, sampler.id, LEVEL_MATERIAL_TEXTURE_KEY,
		CGUI.Graph_Value(source),
	)
	_ = CGUI.node_graph_inspector_refresh(common.gui, common.inspector)
	level_material_common_set_status(common, fmt.tprintf("Texture: %s.", filepath.base(source)))
	return true
}

@(private)
level_material_texture_dialog :: proc "c" (user: rawptr, path: [^]u8, path_len: u32) {
	context = runtime.default_context()
	if path_len == 0 do return
	common := LEVEL_MATERIAL_TEXTURE_TARGET
	if common == nil || common.gui == nil || common.graph.index == 0 do return
	model := CGUI.node_graph_model(common.gui, common.graph)
	if model == nil do return
	sampler := CGUI.Node_Graph_Node_Of(model, common.texture_node)
	if sampler == nil || !level_material_node_has_texture(sampler.type_name) do return

	source := level_material_texture_source(string(path[:path_len]))
	defer delete(source, EXT.allocator)
	_ = level_material_texture_assign(common, sampler.id, source)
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
level_material_preview_drop :: proc(g: ^CGUI.GUI, entry: ^LEVEL_MATERIAL_PREVIEW) {
	if g != nil && entry.texture.region.id >= 0 do CGUI.atlas_free(g.atlas, entry.texture.region)
	entry.texture = {}
	if len(entry.source) > 0 do delete(entry.source, EXT.allocator)
	entry.source = ""
}

// level_material_preview_free drops every cached thumbnail.
@(private)
level_material_preview_free :: proc(g: ^CGUI.GUI, cache: ^LEVEL_MATERIAL_PREVIEW_CACHE) {
	if cache == nil do return
	for i in 0 ..< cache.count do level_material_preview_drop(g, &cache.entries[i])
	cache.count = 0
}

// level_material_preview_load decodes the source to a small RGBA8 image and
// uploads it into the GUI atlas. A decode failure leaves no texture, which the
// draw treats as an empty plate.
@(private)
level_material_preview_load :: proc(g: ^CGUI.GUI, entry: ^LEVEL_MATERIAL_PREVIEW, source: string) {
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
	region := CGUI.atlas_alloc(g.atlas, width, height, true)
	if region.id < 0 do return
	CGUI.atlas_write(g.atlas, region, pixels)
	entry.texture = CGUI.Texture{
		region = region,
		size   = {i32(width), i32(height)},
		uv     = region.uv,
	}
}

// level_material_common_for_graph routes the shared node preview callback to
// the panel that owns `graph`.
@(private)
level_material_common_for_graph :: proc(graph: ^CGUI.Node_Graph) -> ^LEVEL_MATERIAL_COMMON {
	if graph == nil do return nil
	if LEVEL_MATERIAL.model == graph && LEVEL_MATERIAL.gui != nil do return &LEVEL_MATERIAL.common
	if LEVEL_MATERIAL_FILE.model == graph && LEVEL_MATERIAL_FILE.gui != nil {
		return &LEVEL_MATERIAL_FILE.common
	}
	return nil
}

@(private)
level_material_preview_cache_for :: proc(graph: ^CGUI.Node_Graph) -> ^LEVEL_MATERIAL_PREVIEW_CACHE {
	common := level_material_common_for_graph(graph)
	if common == nil do return nil
	if common == &LEVEL_MATERIAL.common do return &LEVEL_MATERIAL.previews
	if common == &LEVEL_MATERIAL_FILE.common do return &LEVEL_MATERIAL_FILE.previews
	return nil
}

// level_material_preview_for finds, or decodes and caches, the thumbnail of a
// source.
@(private)
level_material_preview_for :: proc(
	g: ^CGUI.GUI,
	cache: ^LEVEL_MATERIAL_PREVIEW_CACHE,
	source: string,
) -> ^LEVEL_MATERIAL_PREVIEW {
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

@(private)
level_material_texture_display_name :: proc(source: string) -> string {
	base := filepath.base(source)
	stem := filepath.stem(base)
	if len(stem) > 0 do return stem
	return base
}

// level_material_texture_preview draws a sampler's texture as a drop slot with
// its thumbnail and name in the node body.
@(private)
level_material_texture_preview :: proc(
	g: ^CGUI.GUI,
	graph: ^CGUI.Node_Graph,
	node: ^CGUI.Graph_Node,
	body: CGUI.Rect,
	zoom: f32,
) {
	context = runtime.default_context()
	if g == nil || node == nil {return}

	source := ""
	for entry in node.config {
		if entry.key != LEVEL_MATERIAL_TEXTURE_KEY {continue}
		#partial switch value in entry.value {
		case string:
			source = value
		}
	}
	has_texture := len(source) > 0 && source != LEVEL_MATERIAL_TEXTURE_NONE

	hovered := false
	if LEVEL_MATERIAL_DROP_STATE.active && LEVEL_MATERIAL_DROP_STATE.node == node.id {
		hovered = LEVEL_MATERIAL_DROP_STATE.common == level_material_common_for_graph(graph)
	}

	border := max(1, zoom)
	radius := 3 * zoom
	outer := body
	border_colour := CGUI.RGBA(0.34, 0.38, 0.46, 1)
	fill_colour := CGUI.RGBA(0.07, 0.08, 0.11, 0.92)
	if hovered {
		border_colour = CGUI.RGBA(0.45, 0.72, 1.0, 1)
		fill_colour = CGUI.RGBA(0.13, 0.19, 0.27, 0.96)
	}
	CGUI.Draw_Rect(g, outer, border_colour, radius)
	inner := CGUI.Rect{
		x = outer.x + border,
		y = outer.y + border,
		w = max(outer.w - border * 2, 1),
		h = max(outer.h - border * 2, 1),
	}
	CGUI.Draw_Rect(g, inner, fill_colour, max(radius - border, 0))

	pad := 4 * zoom
	thumb_size := max(inner.h - pad * 2, 1)
	thumb_size = min(thumb_size, max(inner.w - pad * 2, 1))
	thumb := CGUI.Rect{
		x = inner.x + pad,
		y = inner.y + (inner.h - thumb_size) * 0.5,
		w = thumb_size,
		h = thumb_size,
	}
	CGUI.Draw_Solid(g, thumb, CGUI.Colour{0, 0, 0, 0.45})

	if has_texture {
		if cache := level_material_preview_cache_for(graph); cache != nil {
			entry := level_material_preview_for(g, cache, source)
			texture := entry.texture
			if texture.region.id >= 0 {
				draw := thumb
				if texture.size.x > 0 && texture.size.y > 0 {
					aspect := f32(texture.size.x) / f32(texture.size.y)
					if aspect > thumb.w / thumb.h {
						draw.h = thumb.w / aspect
						draw.y = thumb.y + (thumb.h - draw.h) * 0.5
					} else {
						draw.w = thumb.h * aspect
						draw.x = thumb.x + (thumb.w - draw.w) * 0.5
					}
				}
				CGUI.Draw_Quad(
					g, draw, texture.uv, CGUI.Colour{1, 1, 1, 1},
					CGUI.atlas_texture_for(texture.region),
				)
			}
		}
	}

	text_x := thumb.x + thumb.w + pad * 1.5
	text_w := max(inner.x + inner.w - pad - text_x, 1)
	name := "Drop texture"
	text_colour := CGUI.RGBA(0.55, 0.60, 0.68, 1)
	if has_texture {
		name = level_material_texture_display_name(source)
		text_colour = CGUI.RGBA(0.88, 0.91, 0.96, 1)
	}
	style := CGUI.Text_Style{
		size    = clamp(11 * zoom, 8, 22),
		align   = .Left,
		valign  = .Center,
		overrun = .Ellipsis,
		clip    = true,
	}
	CGUI.Draw_Text(g, style, name, CGUI.Rect{
		x = text_x,
		y = inner.y,
		w = text_w,
		h = inner.h,
	}, text_colour)
}

// === Texture drop target ===

@(private)
level_material_texture_drop_target :: proc(
	x, y: f32,
) -> (common: ^LEVEL_MATERIAL_COMMON, node_id: CGUI.Graph_Node_ID, ok: bool) {
	w := EXT.widgets
	if w == nil || EXT.ui_ctx == nil || w.get_rect == nil do return
	candidates := [2]^LEVEL_MATERIAL_COMMON{
		LEVEL_MATERIAL.built ? &LEVEL_MATERIAL.common : nil,
		LEVEL_MATERIAL_FILE.built ? &LEVEL_MATERIAL_FILE.common : nil,
	}
	for candidate in candidates {
		if candidate == nil || candidate.gui == nil || candidate.model == nil ||
		   candidate.graph.index == 0 {
			continue
		}
		if candidate.panel != 0 && w.get_shown != nil &&
		   !w.get_shown(w.instance, EXT.ui_ctx, candidate.panel) {
			continue
		}
		rect: [4]f32
		if !w.get_rect(w.instance, EXT.ui_ctx, level_graph_pack(candidate.graph), raw_data(&rect)) {
			continue
		}
		if x < rect[0] || y < rect[1] || x > rect[0] + rect[2] || y > rect[1] + rect[3] {
			continue
		}
		node_id = CGUI.node_graph_node_at(candidate.gui, candidate.graph, CGUI.Vec2{x, y})
		node := CGUI.Node_Graph_Node_Of(candidate.model, node_id)
		if node == nil || node.collapsed do continue
		if !level_material_node_has_texture(node.type_name) do continue
		return candidate, node.id, true
	}
	return
}

@(private)
level_material_texture_drop_set :: proc(
	active: bool,
	common: ^LEVEL_MATERIAL_COMMON,
	node: CGUI.Graph_Node_ID,
) {
	next: LEVEL_MATERIAL_DROP
	if active {
		next = LEVEL_MATERIAL_DROP{active = true, common = common, node = node}
	}
	previous := LEVEL_MATERIAL_DROP_STATE
	if previous == next do return
	LEVEL_MATERIAL_DROP_STATE = next
	if previous.common != nil && previous.common.gui != nil &&
	   previous.common.graph.index != 0 {
		CGUI.Widget_Invalidate(previous.common.gui, previous.common.graph, CGUI.Dirty_Flags{.Visual})
	}
	if next.common != nil && next.common.gui != nil && next.common.graph.index != 0 {
		CGUI.Widget_Invalidate(next.common.gui, next.common.graph, CGUI.Dirty_Flags{.Visual})
	}
}

@(private)
level_material_texture_drop_clear :: proc() {
	level_material_texture_drop_set(false, nil, CGUI.INVALID_GRAPH_NODE_ID)
}

@(private)
level_material_texture_drop_hover :: proc(asset_source: string) {
	if !strings.equal_fold(filepath.ext(asset_source), ".btex") {
		level_material_texture_drop_clear()
		return
	}
	ptr := level_pointer()
	if !ptr.known {
		level_material_texture_drop_clear()
		return
	}
	common, node_id, ok := level_material_texture_drop_target(ptr.x, ptr.y)
	if !ok {
		level_material_texture_drop_clear()
		return
	}
	level_material_texture_drop_set(true, common, node_id)
}

@(private)
level_material_texture_drop_apply :: proc(asset_source: string) -> bool {
	if !strings.equal_fold(filepath.ext(asset_source), ".btex") do return false
	ptr := level_pointer()
	if !ptr.known do return false
	common, node_id, ok := level_material_texture_drop_target(ptr.x, ptr.y)
	if !ok do return false
	source := level_material_texture_asset_source(asset_source)
	defer delete(source, EXT.allocator)
	if !level_material_texture_assign(common, node_id, source) do return false
	level_material_texture_drop_clear()
	return true
}

@(private)
level_material_wire_connect_failed :: proc(
	g: ^CGUI.GUI,
	graph: CGUI.Widget_ID,
	from_node: CGUI.Graph_Node_ID,
	from_port: CGUI.Graph_Port_ID,
	to_node: CGUI.Graph_Node_ID,
	to_port: CGUI.Graph_Port_ID,
) {
	context = runtime.default_context()
	level_material_graph_set_status("That connection is not allowed.")
}

@(private)
level_material_graph_configure :: proc(gui: ^CGUI.GUI) {
	graph := LEVEL_MATERIAL.graph
	if graph.index == 0 do return
	model := CGUI.node_graph_model(gui, graph)
	if model == nil do return

	level_material_graph_register_catalog(model)
	level_graph_apply_config(
		gui, graph, LEVEL_MATERIAL_GRAPH_KIND, level_material_type_compatible, false,
		CGUI.Graph_Callbacks {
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
level_material_splat_set_ports :: proc(model: ^CGUI.Node_Graph, node_id: CGUI.Graph_Node_ID) {
	if model == nil do return
	count := level_material_splat_layer_count()
	labels := level_splat_pin_labels(&LEVEL_DOC_VALUE.terrain.splat, count)
	descs := make([dynamic]CGUI.Graph_Port_Desc, 0, count, context.temp_allocator)
	for i in 0 ..< count {
		append(&descs, lg_output(labels[i], LEVEL_MATERIAL_FLOAT))
	}
	CGUI.Graph_Set_Ports(model, node_id, descs[:])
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
	node: CGUI.Graph_Node_ID,
) {
	model := CGUI.node_graph_model(g, graph)
	level_material_splat_set_ports(model, node)
}

@(private)
level_material_splat_sync_ports :: proc(gui: ^CGUI.GUI) {
	if gui == nil || LEVEL_MATERIAL.graph.index == 0 do return
	hash := level_material_splat_ports_hash()
	if hash == LEVEL_MATERIAL.splat_ports_hash do return
	LEVEL_MATERIAL.splat_ports_hash = hash
	model := CGUI.node_graph_model(gui, LEVEL_MATERIAL.graph)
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
level_material_graph_register_catalog :: proc(model: ^CGUI.Node_Graph) {
	if model == nil do return

	// Vector pins expose their channels as extra scalar pins, so a wire can take
	// `RGBA.R` without a splitter node.
	CGUI.Graph_Register_Type_Components(model, LEVEL_MATERIAL_VEC4, LEVEL_MATERIAL_FLOAT, []string{"R", "G", "B", "A"})
	CGUI.Graph_Register_Type_Components(model, LEVEL_MATERIAL_VEC3, LEVEL_MATERIAL_FLOAT, []string{"X", "Y", "Z"})
	CGUI.Graph_Register_Type_Components(model, LEVEL_MATERIAL_VEC2, LEVEL_MATERIAL_FLOAT, []string{"X", "Y"})
	CGUI.Graph_Set_Component_Colours(model, LEVEL_MATERIAL_VEC4, LEVEL_MATERIAL_CHANNEL_COLOURS[:])

	CGUI.Graph_Register_Type(model, lg_type("Constant", "Input", "A constant scalar",
		nil,
		[]CGUI.Graph_Port_Desc{lg_output("Value", LEVEL_MATERIAL_FLOAT)},
		[]CGUI.Graph_Config_Entry{{key = "value", value = CGUI.Graph_Value(f32(0.5))}},
	))
	CGUI.Graph_Register_Type(model, lg_type("Colour", "Input", "A constant linear colour",
		nil,
		[]CGUI.Graph_Port_Desc{lg_output("Colour", LEVEL_MATERIAL_VEC3)},
		[]CGUI.Graph_Config_Entry{{key = "value", value = CGUI.Graph_Value(CGUI.RGBA(0.8, 0.8, 0.8, 1))}},
	))
	CGUI.Graph_Register_Type(model, lg_type("Texture Coordinates", "Input", "The terrain UVs, scaled",
		nil,
		[]CGUI.Graph_Port_Desc{lg_output("UV", LEVEL_MATERIAL_VEC2)},
		[]CGUI.Graph_Config_Entry{{key = "uv_scale", value = CGUI.Graph_Value(f32(1))}},
	))
	CGUI.Graph_Register_Type(model, lg_type("World Position", "Input", "The sample position in metres",
		nil,
		[]CGUI.Graph_Port_Desc{lg_output("Position", LEVEL_MATERIAL_VEC3)},
	))
	CGUI.Graph_Register_Type(model, lg_type("Terrain Height", "Input", "Terrain height at the sample point, in metres",
		nil,
		[]CGUI.Graph_Port_Desc{lg_output("Height", LEVEL_MATERIAL_FLOAT)},
	))
	CGUI.Graph_Register_Type(model, lg_type("Terrain Slope", "Input", "Terrain slope at the sample point (0 flat, 1 vertical)",
		nil,
		[]CGUI.Graph_Port_Desc{lg_output("Slope", LEVEL_MATERIAL_FLOAT)},
	))

	// A sampler samples one texture and outputs RGB plus A; the UV and scale are
	// inputs, so a texture holdout is a constant node, not a sampler.
	sampler := lg_type("Texture Sampler", "Texture", "Samples one texture and outputs RGBA, RGB and A",
		[]CGUI.Graph_Port_Desc{
			lg_input("Tex", LEVEL_MATERIAL_TEXTURE2D, CGUI.Graph_Value("")),
			lg_input("UV", LEVEL_MATERIAL_VEC2, CGUI.Graph_Value(CGUI.Vec2{})),
			lg_input("Scale", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(1))),
		},
		[]CGUI.Graph_Port_Desc{
			// RGBA feeds Split RGBA and Normal Map directly; RGB/A stay for
			// colour-only and scalar-channel nodes.
			lg_output("RGBA", LEVEL_MATERIAL_VEC4),
			lg_output("RGB", LEVEL_MATERIAL_VEC3),
			lg_output("A", LEVEL_MATERIAL_FLOAT, LEVEL_MATERIAL_CHANNEL_COLOURS[3]),
		},
		[]CGUI.Graph_Config_Entry{
			{
				key = LEVEL_MATERIAL_TEXTURE_KEY,
				value = CGUI.Graph_Value(LEVEL_MATERIAL_TEXTURE_NONE),
				// The path is long and lives in the Inspector; the node body
				// shows the thumbnail instead of a path-wide text row.
				hidden_in_body = true,
			},
			// Atlas is a graph action; only the per-sampler virtual switch lives here.
			{key = "virtual", value = CGUI.Graph_Value(false)},
		},
	)
	// The sampler body shows its texture: the height reserves the thumbnail and
	// the callback decodes and draws it.
	sampler.preview = level_material_texture_preview
	sampler.preview_size = CGUI.Vec2{LEVEL_MATERIAL_PREVIEW_WIDTH, LEVEL_MATERIAL_PREVIEW_HEIGHT}
	CGUI.Graph_Register_Type(model, sampler)
	CGUI.Graph_Register_Type(model, lg_type("Split RGBA", "Texture", "Extracts the four channels of an RGBA sample",
		[]CGUI.Graph_Port_Desc{
			lg_input("RGBA", LEVEL_MATERIAL_VEC4, CGUI.Graph_Value(CGUI.Colour{})),
		},
		[]CGUI.Graph_Port_Desc{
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
		[]CGUI.Graph_Port_Desc{
			lg_output("Layer 1", LEVEL_MATERIAL_FLOAT),
		},
	)
	splat.configure = level_material_splat_configure
	CGUI.Graph_Register_Type(model, splat)

	// Height Blend: UE-style layered blend. The weight mixes the mask with the
	// per-layer height difference so a layer can sit proud of the one below it.
	// The Weight output lets the same weight drive roughness/normal blends.
	CGUI.Graph_Register_Type(model, lg_type("Height Blend", "Math", "Blends A and B by a mask and per-layer height; outputs the weight too",
		[]CGUI.Graph_Port_Desc{
			lg_input("Colour A", LEVEL_MATERIAL_VEC3, CGUI.Graph_Value(CGUI.Vec3{})),
			lg_input("Colour B", LEVEL_MATERIAL_VEC3, CGUI.Graph_Value(CGUI.Vec3{1, 1, 1})),
			lg_input("Mask", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(0.5))),
			lg_input("Height A", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(0))),
			lg_input("Height B", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(0))),
		},
		[]CGUI.Graph_Port_Desc{
			lg_output("Colour", LEVEL_MATERIAL_VEC3),
			lg_output("Weight", LEVEL_MATERIAL_FLOAT),
		},
		[]CGUI.Graph_Config_Entry{
			{key = "Contrast", value = CGUI.Graph_Value(f32(1))},
		},
	))

	// Triplanar Texture: world-aligned projection for cliffs and steep slopes.
	// RGBA for colour/roughness/AO, Normal for a normal map (approximate blend).
	triplanar := lg_type("Triplanar Texture", "Texture", "World-aligned projection for steep surfaces",
		[]CGUI.Graph_Port_Desc{
			lg_input("World Position", LEVEL_MATERIAL_VEC3, CGUI.Graph_Value(CGUI.Vec3{})),
			lg_input("Normal", LEVEL_MATERIAL_VEC3, CGUI.Graph_Value(CGUI.Vec3{0, 1, 0})),
		},
		[]CGUI.Graph_Port_Desc{
			lg_output("RGBA", LEVEL_MATERIAL_VEC4),
			lg_output("RGB", LEVEL_MATERIAL_VEC3),
			lg_output("A", LEVEL_MATERIAL_FLOAT, LEVEL_MATERIAL_CHANNEL_COLOURS[3]),
			lg_output("Normal", LEVEL_MATERIAL_VEC3, LEVEL_MATERIAL_NORMAL_COLOUR),
		},
		[]CGUI.Graph_Config_Entry{
			{key = LEVEL_MATERIAL_TEXTURE_KEY, value = CGUI.Graph_Value(LEVEL_MATERIAL_TEXTURE_NONE), hidden_in_body = true},
			{key = "Scale", value = CGUI.Graph_Value(f32(1))},
		},
	)
	triplanar.preview = level_material_texture_preview
	triplanar.preview_size = CGUI.Vec2{LEVEL_MATERIAL_PREVIEW_WIDTH, LEVEL_MATERIAL_PREVIEW_HEIGHT}
	CGUI.Graph_Register_Type(model, triplanar)

	// Distance Fade: 0 near, 1 far, from the terrain camera distance.
	CGUI.Graph_Register_Type(model, lg_type("Distance Fade", "Input", "0 near to 1 far by view distance",
		[]CGUI.Graph_Port_Desc{
			lg_input("Near", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(0))),
			lg_input("Far", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(100))),
		},
		[]CGUI.Graph_Port_Desc{lg_output("Fade", LEVEL_MATERIAL_FLOAT)},
	))

	// Curvature: screen-space cavity from the world normal. Convex edges are
	// high, flat faces low; One Minus turns it into a crevice mask.
	CGUI.Graph_Register_Type(model, lg_type("Curvature", "Input", "Screen-space cavity mask derived from the world normal",
		[]CGUI.Graph_Port_Desc{
			lg_input("Normal", LEVEL_MATERIAL_VEC3, CGUI.Graph_Value(CGUI.Vec3{0, 1, 0})),
			lg_input("Scale", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(1))),
		},
		[]CGUI.Graph_Port_Desc{lg_output("Curvature", LEVEL_MATERIAL_FLOAT)},
	))

	// Texture Variation: an inline modifier that re-samples the upstream texture
	// (Texture Sampler -> Texture Variation -> surface). RGBA feeds colour /
	// roughness / AO / POM height; Normal feeds a normal map with each tap's
	// rotation undone so it stays aligned with the varied colour.
	CGUI.Graph_Register_Type(model, lg_type(
		LEVEL_MATERIAL_VARIATION_TYPE, "Texture",
		"Re-samples the upstream texture with a repetition-breaking algorithm on a square or hex lattice",
		[]CGUI.Graph_Port_Desc{
			lg_input("Texture", LEVEL_MATERIAL_VEC3, CGUI.Graph_Value(CGUI.Vec3{})),
			lg_input("UV", LEVEL_MATERIAL_VEC2, CGUI.Graph_Value(CGUI.Vec2{})),
			lg_input("Scale", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(1))),
		},
		[]CGUI.Graph_Port_Desc{
			lg_output("RGBA", LEVEL_MATERIAL_VEC4),
			lg_output("RGB", LEVEL_MATERIAL_VEC3),
			lg_output("A", LEVEL_MATERIAL_FLOAT, LEVEL_MATERIAL_CHANNEL_COLOURS[3]),
			lg_output("Normal", LEVEL_MATERIAL_VEC3, LEVEL_MATERIAL_NORMAL_COLOUR),
		},
		[]CGUI.Graph_Config_Entry{
			{
				key = LEVEL_MATERIAL_VARIATION_KEY,
				value = CGUI.Graph_Value("Bombing"),
				options = LEVEL_MATERIAL_VARIATION_ALGORITHMS[:],
			},
			{
				key = LEVEL_MATERIAL_VARIATION_GRID_KEY,
				value = CGUI.Graph_Value("Square"),
				options = LEVEL_MATERIAL_VARIATION_GRIDS[:],
			},
			{key = "Cells", value = CGUI.Graph_Value(f32(8))},
			{key = "Strength", value = CGUI.Graph_Value(f32(0.5))},
			{key = "Seed", value = CGUI.Graph_Value(f32(0))},
		},
	))

	// Noise: fractal value noise in 0..1 for macro variation and masks (the
	// terrain auto-material's large-scale breakup). Wire Texture Coordinates
	// (world XZ on the terrain) into Position.
	CGUI.Graph_Register_Type(model, lg_type("Noise", "Math", "Fractal value noise for macro variation and masks",
		[]CGUI.Graph_Port_Desc{
			lg_input("Position", LEVEL_MATERIAL_VEC2, CGUI.Graph_Value(CGUI.Vec2{})),
		},
		[]CGUI.Graph_Port_Desc{lg_output("Value", LEVEL_MATERIAL_FLOAT)},
		[]CGUI.Graph_Config_Entry{
			{key = "frequency", value = CGUI.Graph_Value(f32(0.05))},
			{key = "octaves", value = CGUI.Graph_Value(i32(1))},
			{key = "seed", value = CGUI.Graph_Value(f32(0))},
		},
	))

	// Math nodes use wildcard pins so they accept any float vector width;
	// lowering infers the result type from the connected expressions.
	CGUI.Graph_Register_Type(model, lg_type("Add", "Math", "A + B",
		[]CGUI.Graph_Port_Desc{
			lg_input("A", "", CGUI.Graph_Value(f32(0))),
			lg_input("B", "", CGUI.Graph_Value(f32(0))),
		},
		[]CGUI.Graph_Port_Desc{lg_output("Result", "")},
	))
	CGUI.Graph_Register_Type(model, lg_type("Multiply", "Math", "A * B",
		[]CGUI.Graph_Port_Desc{
			lg_input("A", "", CGUI.Graph_Value(f32(1))),
			lg_input("B", "", CGUI.Graph_Value(f32(1))),
		},
		[]CGUI.Graph_Port_Desc{lg_output("Result", "")},
	))
	CGUI.Graph_Register_Type(model, lg_type("Lerp", "Math", "Blends A and B by T",
		[]CGUI.Graph_Port_Desc{
			lg_input("A", "", CGUI.Graph_Value(f32(0))),
			lg_input("B", "", CGUI.Graph_Value(f32(1))),
			lg_input("T", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(0.5))),
		},
		[]CGUI.Graph_Port_Desc{lg_output("Result", "")},
	))
	CGUI.Graph_Register_Type(model, lg_type("Clamp", "Math", "Limits a value to a range",
		[]CGUI.Graph_Port_Desc{
			lg_input("Value", "", CGUI.Graph_Value(f32(0))),
			lg_input("Min", "", CGUI.Graph_Value(f32(0))),
			lg_input("Max", "", CGUI.Graph_Value(f32(1))),
		},
		[]CGUI.Graph_Port_Desc{lg_output("Result", "")},
	))
	CGUI.Graph_Register_Type(model, lg_type("One Minus", "Math", "1 - Value",
		[]CGUI.Graph_Port_Desc{
			lg_input("Value", "", CGUI.Graph_Value(f32(0))),
		},
		[]CGUI.Graph_Port_Desc{lg_output("Result", "")},
	))
	CGUI.Graph_Register_Type(model, lg_type("Smoothstep", "Math", "Smooth 0..1 ramp between Edge0 and Edge1",
		[]CGUI.Graph_Port_Desc{
			lg_input("Edge0", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(0))),
			lg_input("Edge1", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(1))),
			lg_input("X", "", CGUI.Graph_Value(f32(0.5))),
		},
		[]CGUI.Graph_Port_Desc{lg_output("Result", "")},
	))
	// Blend is the splat-driven colour blend: A and B mixed by a mask.
	CGUI.Graph_Register_Type(model, lg_type("Blend", "Math", "Blends colour A and B by the mask T",
		[]CGUI.Graph_Port_Desc{
			lg_input("A", LEVEL_MATERIAL_VEC3, CGUI.Graph_Value(CGUI.Vec3{})),
			lg_input("B", LEVEL_MATERIAL_VEC3, CGUI.Graph_Value(CGUI.Vec3{1, 1, 1})),
			lg_input("T", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(0.5))),
		},
		[]CGUI.Graph_Port_Desc{lg_output("Colour", LEVEL_MATERIAL_VEC3)},
	))

	// Colour-wise multiply, for tinting a sampled layer by a constant colour.
	CGUI.Graph_Register_Type(model, lg_type("Multiply Colour", "Math", "Colour A * Colour B",
		[]CGUI.Graph_Port_Desc{
			lg_input("A", LEVEL_MATERIAL_VEC3, CGUI.Graph_Value(CGUI.Vec3{1, 1, 1})),
			lg_input("B", LEVEL_MATERIAL_VEC3, CGUI.Graph_Value(CGUI.Vec3{1, 1, 1})),
		},
		[]CGUI.Graph_Port_Desc{lg_output("Colour", LEVEL_MATERIAL_VEC3)},
	))

	// Scalar math the landscape masks need beyond Add/Multiply/Clamp: A - B for
	// height differences, Power for contrast, Min/Max for mask combine, Abs for
	// signed distance, Fract for tiling.
	CGUI.Graph_Register_Type(model, lg_type("Subtract", "Math", "A - B",
		[]CGUI.Graph_Port_Desc{
			lg_input("A", "", CGUI.Graph_Value(f32(0))),
			lg_input("B", "", CGUI.Graph_Value(f32(0))),
		},
		[]CGUI.Graph_Port_Desc{lg_output("Result", "")},
	))
	CGUI.Graph_Register_Type(model, lg_type("Divide", "Math", "A / B",
		[]CGUI.Graph_Port_Desc{
			lg_input("A", "", CGUI.Graph_Value(f32(1))),
			lg_input("B", "", CGUI.Graph_Value(f32(1))),
		},
		[]CGUI.Graph_Port_Desc{lg_output("Result", "")},
	))
	CGUI.Graph_Register_Type(model, lg_type("Power", "Math", "A raised to B",
		[]CGUI.Graph_Port_Desc{
			lg_input("A", "", CGUI.Graph_Value(f32(0))),
			lg_input("B", "", CGUI.Graph_Value(f32(1))),
		},
		[]CGUI.Graph_Port_Desc{lg_output("Result", "")},
	))
	CGUI.Graph_Register_Type(model, lg_type("Min", "Math", "The smaller of A and B",
		[]CGUI.Graph_Port_Desc{
			lg_input("A", "", CGUI.Graph_Value(f32(0))),
			lg_input("B", "", CGUI.Graph_Value(f32(1))),
		},
		[]CGUI.Graph_Port_Desc{lg_output("Result", "")},
	))
	CGUI.Graph_Register_Type(model, lg_type("Max", "Math", "The larger of A and B",
		[]CGUI.Graph_Port_Desc{
			lg_input("A", "", CGUI.Graph_Value(f32(0))),
			lg_input("B", "", CGUI.Graph_Value(f32(1))),
		},
		[]CGUI.Graph_Port_Desc{lg_output("Result", "")},
	))
	CGUI.Graph_Register_Type(model, lg_type("Abs", "Math", "The absolute value",
		[]CGUI.Graph_Port_Desc{
			lg_input("Value", "", CGUI.Graph_Value(f32(0))),
		},
		[]CGUI.Graph_Port_Desc{lg_output("Result", "")},
	))
	CGUI.Graph_Register_Type(model, lg_type("Fract", "Math", "The fractional part",
		[]CGUI.Graph_Port_Desc{
			lg_input("Value", "", CGUI.Graph_Value(f32(0))),
		},
		[]CGUI.Graph_Port_Desc{lg_output("Result", "")},
	))

	// Normal Map decodes an RGBA normal map (0..1) to a tangent-space normal
	// (rgba*2-1, normalized). The variation node's Normal output already returns
	// this form; this node covers a plain Texture Sampler.
	CGUI.Graph_Register_Type(model, lg_type("Normal Map", "Texture", "Decodes an RGBA normal map to a tangent-space normal",
		[]CGUI.Graph_Port_Desc{
			lg_input("RGBA", LEVEL_MATERIAL_VEC4, CGUI.Graph_Value(CGUI.Colour{})),
		},
		[]CGUI.Graph_Port_Desc{lg_output("Normal", LEVEL_MATERIAL_VEC3, LEVEL_MATERIAL_NORMAL_COLOUR)},
	))

	// Both sinks take the same PBR channels; the terrain output locks SPOM to
	// POM because a heightfield has no silhouette.
	output_ports := []CGUI.Graph_Port_Desc{
		lg_input("Base Colour", LEVEL_MATERIAL_VEC3, CGUI.Graph_Value(CGUI.Vec3{0.8, 0.8, 0.8})),
		lg_input("Metallic", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(0))),
		lg_input("AO", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(1))),
		lg_input("Normal Tangent", LEVEL_MATERIAL_VEC3, CGUI.Graph_Value(CGUI.Vec3{0, 0, 1}), LEVEL_MATERIAL_NORMAL_COLOUR),
		lg_input("Specular", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(0.5)), LEVEL_MATERIAL_SPECULAR_COLOUR),
		lg_input("Roughness", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(0.8)), LEVEL_MATERIAL_ROUGHNESS_COLOUR),
		lg_input("Porosity", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(0))),
		lg_input("Anisotropy", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(0))),
		lg_input("POM/SPOM", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(0))),
		lg_input("Emissive Colour", LEVEL_MATERIAL_VEC3, CGUI.Graph_Value(CGUI.Vec3{})),
		lg_input("Opacity", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(1))),
		lg_input("Opacity Mask", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(1))),
		lg_input("Temperature", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(0.34))),
		lg_input("Material Attributes", LEVEL_MATERIAL_MATERIALATTRS, CGUI.Graph_Value("")),
	}
	// PBR materials add a thin-surface subsurface tint; a terrain heightfield has
	// no thin surface, so only the PBR sink exposes it.
	pbr_output_ports := []CGUI.Graph_Port_Desc{
		lg_input("Base Colour", LEVEL_MATERIAL_VEC3, CGUI.Graph_Value(CGUI.Vec3{0.8, 0.8, 0.8})),
		lg_input("Metallic", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(0))),
		lg_input("AO", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(1))),
		lg_input("Normal Tangent", LEVEL_MATERIAL_VEC3, CGUI.Graph_Value(CGUI.Vec3{0, 0, 1}), LEVEL_MATERIAL_NORMAL_COLOUR),
		lg_input("Specular", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(0.5)), LEVEL_MATERIAL_SPECULAR_COLOUR),
		lg_input("Roughness", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(0.8)), LEVEL_MATERIAL_ROUGHNESS_COLOUR),
		lg_input("Porosity", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(0))),
		lg_input("Anisotropy", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(0))),
		lg_input("POM/SPOM", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(0))),
		lg_input("Emissive Colour", LEVEL_MATERIAL_VEC3, CGUI.Graph_Value(CGUI.Vec3{})),
		lg_input("Opacity", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(1))),
		lg_input("Opacity Mask", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(1))),
		lg_input("Temperature", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(0.34))),
		lg_input("Subsurface Colour", LEVEL_MATERIAL_VEC3, CGUI.Graph_Value(CGUI.Vec3{})),
		lg_input("Material Attributes", LEVEL_MATERIAL_MATERIALATTRS, CGUI.Graph_Value("")),
	}
	shading_model := CGUI.Graph_Config_Entry{
		key = LEVEL_MATERIAL_SHADING_MODEL_KEY,
		value = CGUI.Graph_Value("Default Lit"),
		options = LEVEL_MATERIAL_SHADING_MODELS[:],
	}
	CGUI.Graph_Register_Type(model, lg_type(
		LEVEL_MATERIAL_GRAPH_OUTPUT, "Output", "The terrain material the level uses",
		output_ports,
		nil,
		[]CGUI.Graph_Config_Entry{
			// false = POM, true = SPOM. Terrain is always POM.
			{key = "spom", value = CGUI.Graph_Value(false), read_only = true},
			{key = LEVEL_MATERIAL_POM_DEPTH_KEY, value = CGUI.Graph_Value(LEVEL_MATERIAL_POM_DEPTH_DEFAULT)},
			{key = LEVEL_MATERIAL_TRIPLANAR_KEY, value = CGUI.Graph_Value(false)},
			{key = LEVEL_MATERIAL_ALPHA_CUTOFF_KEY, value = CGUI.Graph_Value(LEVEL_MATERIAL_ALPHA_CUTOFF_DEFAULT)},
			shading_model,
		},
	))
	CGUI.Graph_Register_Type(model, lg_type(
		LEVEL_MATERIAL_PBR_OUTPUT, "Output", "A regular PBR material output",
		pbr_output_ports,
		nil,
		[]CGUI.Graph_Config_Entry{
			// false = POM, true = Silhouette POM.
			{key = "spom", value = CGUI.Graph_Value(false)},
			{key = LEVEL_MATERIAL_POM_DEPTH_KEY, value = CGUI.Graph_Value(LEVEL_MATERIAL_POM_DEPTH_DEFAULT)},
			{key = LEVEL_MATERIAL_TRIPLANAR_KEY, value = CGUI.Graph_Value(false)},
			{key = LEVEL_MATERIAL_ALPHA_CUTOFF_KEY, value = CGUI.Graph_Value(LEVEL_MATERIAL_ALPHA_CUTOFF_DEFAULT)},
			{key = LEVEL_MATERIAL_DOUBLE_SIDED_KEY, value = CGUI.Graph_Value(false)},
			{key = LEVEL_MATERIAL_TRANSPARENT_KEY, value = CGUI.Graph_Value(false)},
			shading_model,
		},
	))

	level_material_register_extended_catalog(model)

	CGUI.Graph_Register_Kind(model, CGUI.Graph_Kind_Desc {
		name        = LEVEL_MATERIAL_GRAPH_KIND,
		description = "Terrain material dataflow",
		execution   = false,
	})
	CGUI.Graph_Register_Kind(model, CGUI.Graph_Kind_Desc {
		name        = LEVEL_MATERIAL_PBR_KIND,
		description = "PBR material dataflow",
		execution   = false,
	})
}

// level_material_type_compatible follows the UE material pin rules: a scalar
// replicates to any vector width, a wider vector truncates to a narrower one,
// and every other mismatch is rejected. Texture and MaterialAttributes pins only
// connect to their own type (or a wildcard port).
@(private)
level_material_type_compatible :: proc(user_data: rawptr, from_type, to_type: string) -> bool {
	if from_type == to_type do return true
	// A wildcard pin is a dynamic float vector (any width), never a texture or
	// material-attribute bundle.
	if from_type == "" || to_type == "" {
		other := from_type == "" ? to_type : from_type
		return other == LEVEL_MATERIAL_FLOAT || other == LEVEL_MATERIAL_VEC2 ||
			other == LEVEL_MATERIAL_VEC3 || other == LEVEL_MATERIAL_VEC4
	}
	switch from_type {
	case LEVEL_MATERIAL_FLOAT:
		return to_type == LEVEL_MATERIAL_VEC2 || to_type == LEVEL_MATERIAL_VEC3 || to_type == LEVEL_MATERIAL_VEC4
	case LEVEL_MATERIAL_VEC2:
		return to_type == LEVEL_MATERIAL_FLOAT
	case LEVEL_MATERIAL_VEC3:
		return to_type == LEVEL_MATERIAL_VEC2 || to_type == LEVEL_MATERIAL_FLOAT
	case LEVEL_MATERIAL_VEC4:
		return to_type == LEVEL_MATERIAL_VEC3 || to_type == LEVEL_MATERIAL_VEC2 || to_type == LEVEL_MATERIAL_FLOAT
	}
	return false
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
level_material_template_add :: proc(gui: ^CGUI.GUI, type_name: string, x, y: f32) -> CGUI.Graph_Node_ID {
	return CGUI.node_graph_add_typed_node(gui, LEVEL_MATERIAL.graph, type_name, CGUI.Vec2{x, y})
}

@(private)
level_material_template_set :: proc(
	gui: ^CGUI.GUI,
	node: CGUI.Graph_Node_ID,
	key: string,
	value: CGUI.Graph_Value,
) {
	model := CGUI.node_graph_model(gui, LEVEL_MATERIAL.graph)
	if model == nil do return
	CGUI.Graph_Set_Config_Value(model, node, key, value)
}

// level_material_template_rgb wires a texture node's RGB output into a vec3
// input. Using the explicit RGB pin leaves the vector's channel pins folded.
@(private)
level_material_template_rgb :: proc(
	gui: ^CGUI.GUI,
	from: CGUI.Graph_Node_ID,
	to: CGUI.Graph_Node_ID,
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
	level_material_template_set(gui, uv, "uv_scale", CGUI.Graph_Value(f32(0.1)))
	slope := level_material_template_add(gui, "Terrain Slope", 40, 160)
	height := level_material_template_add(gui, "Terrain Height", 40, 280)
	noise := level_material_template_add(gui, "Noise", 40, 400)
	level_material_template_set(gui, noise, "frequency", CGUI.Graph_Value(f32(0.6)))
	level_material_template_set(gui, noise, "octaves", CGUI.Graph_Value(i32(2)))
	level_material_connect(gui, uv, "UV", noise, "Position")

	// One textured, tinted layer: sampler -> variation -> colour multiply.
	grass_sample := level_material_template_add(gui, "Texture Sampler", 240, 40)
	grass_var := level_material_template_add(gui, "Texture Variation", 440, 40)
	grass_col := level_material_template_add(gui, "Colour", 440, 150)
	level_material_template_set(gui, grass_col, "value", CGUI.Graph_Value(CGUI.RGBA(0.20, 0.32, 0.10, 1)))
	grass_tint := level_material_template_add(gui, "Multiply Colour", 660, 60)

	rock_sample := level_material_template_add(gui, "Texture Sampler", 240, 200)
	rock_var := level_material_template_add(gui, "Texture Variation", 440, 200)
	rock_col := level_material_template_add(gui, "Colour", 440, 310)
	level_material_template_set(gui, rock_col, "value", CGUI.Graph_Value(CGUI.RGBA(0.30, 0.29, 0.26, 1)))
	rock_tint := level_material_template_add(gui, "Multiply Colour", 660, 220)

	dirt_sample := level_material_template_add(gui, "Texture Sampler", 240, 360)
	dirt_var := level_material_template_add(gui, "Texture Variation", 440, 360)
	dirt_col := level_material_template_add(gui, "Colour", 440, 470)
	level_material_template_set(gui, dirt_col, "value", CGUI.Graph_Value(CGUI.RGBA(0.30, 0.21, 0.11, 1)))
	dirt_tint := level_material_template_add(gui, "Multiply Colour", 660, 380)

	samples := [3]CGUI.Graph_Node_ID{grass_sample, rock_sample, dirt_sample}
	vars := [3]CGUI.Graph_Node_ID{grass_var, rock_var, dirt_var}
	tints := [3]CGUI.Graph_Node_ID{grass_tint, rock_tint, dirt_tint}
	cols := [3]CGUI.Graph_Node_ID{grass_col, rock_col, dirt_col}
	for i in 0 ..< 3 {
		level_material_connect(gui, uv, "UV", samples[i], "UV")
		level_material_connect(gui, samples[i], "RGB", vars[i], "Texture")
		level_material_template_rgb(gui, vars[i], tints[i], "A")
		level_material_connect(gui, cols[i], "Colour", tints[i], "B")
	}

	rock_mask := level_material_template_add(gui, "Smoothstep", 240, 520)
	level_material_template_set(gui, rock_mask, "Edge0", CGUI.Graph_Value(f32(0.35)))
	level_material_template_set(gui, rock_mask, "Edge1", CGUI.Graph_Value(f32(0.65)))
	level_material_connect(gui, slope, "Slope", rock_mask, "X")

	dirt_mask := level_material_template_add(gui, "Smoothstep", 240, 620)
	level_material_template_set(gui, dirt_mask, "Edge0", CGUI.Graph_Value(f32(25)))
	level_material_template_set(gui, dirt_mask, "Edge1", CGUI.Graph_Value(f32(40)))
	level_material_connect(gui, height, "Height", dirt_mask, "X")

	noise_off := level_material_template_add(gui, "Subtract", 240, 720)
	level_material_template_set(gui, noise_off, "B", CGUI.Graph_Value(f32(0.5)))
	level_material_connect(gui, noise, "Value", noise_off, "A")
	noise_amp := level_material_template_add(gui, "Multiply", 420, 720)
	level_material_template_set(gui, noise_amp, "B", CGUI.Graph_Value(f32(0.4)))
	level_material_connect(gui, noise_off, "Result", noise_amp, "A")
	rock_weight := level_material_template_add(gui, "Add", 600, 720)
	level_material_connect(gui, rock_mask, "Result", rock_weight, "A")
	level_material_connect(gui, noise_amp, "Result", rock_weight, "B")
	rock_weight_clamped := level_material_template_add(gui, "Clamp", 780, 720)
	level_material_template_set(gui, rock_weight_clamped, "Min", CGUI.Graph_Value(f32(0)))
	level_material_template_set(gui, rock_weight_clamped, "Max", CGUI.Graph_Value(f32(1)))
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
	from_node: CGUI.Graph_Node_ID,
	from_name: string,
	to_node: CGUI.Graph_Node_ID,
	to_name: string,
) {
	model := CGUI.node_graph_model(gui, LEVEL_MATERIAL.graph)
	from := level_graph_port_id(model, from_node, from_name, .Output)
	to := level_graph_port_id(model, to_node, to_name, .Input)
	if from.index == 0 || to.index == 0 do return
	_ = CGUI.node_graph_connect(gui, LEVEL_MATERIAL.graph, from_node, from, to_node, to)
}

@(private)
level_material_graph_load_saved :: proc() {
	gui := LEVEL_MATERIAL.gui
	if level_graph_live_nodes(gui, LEVEL_MATERIAL.graph) == 0 do level_material_graph_populate_default(gui)
	if len(LEVEL_MATERIAL.path) == 0 || !os.exists(LEVEL_MATERIAL.path) do return

	if loaded, _ := level_graph_load_path(gui, LEVEL_MATERIAL.graph, LEVEL_MATERIAL.path); loaded {
		if model := CGUI.node_graph_model(gui, LEVEL_MATERIAL.graph); model != nil {
			level_material_migrate_config(model)
		}
		level_material_graph_set_status("Loaded the saved material graph.")
	}
}

// level_material_migrate_config adds config entries a newer catalog declared to
// nodes from an older save, so a new switch (POM Depth) appears on an existing
// graph. Ports are left alone: removing a stale port would tear down its wires.
@(private)
level_material_migrate_config :: proc(model: ^CGUI.Node_Graph) {
	added_port := false
	for &node in model.nodes {
		if !node.alive do continue
		index := CGUI.Graph_Find_Type(model, node.type_name)
		if index < 0 do continue
		for entry in model.types[index].config {
			if entry.read_only do continue
			if _, has := CGUI.Graph_Get_Config_Value(model, node.id, entry.key); has do continue
			CGUI.Graph_Set_Config_Value(model, node.id, entry.key, entry.value)
		}
		if node.type_name == "Make Material Attributes" || node.type_name == "Break Material Attributes" {
			direction := node.type_name == "Make Material Attributes" ? CGUI.Graph_Port_Direction.Input : CGUI.Graph_Port_Direction.Output
			if level_graph_port_id(model, node.id, "Porosity", direction).index == 0 {
				CGUI.Graph_Add_Port(&node, level_material_attribute_port(
					direction, "Porosity", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(0)),
				))
				added_port = true
			}
			continue
		}
		if node.type_name != LEVEL_MATERIAL_GRAPH_OUTPUT && node.type_name != LEVEL_MATERIAL_PBR_OUTPUT {
			continue
		}
		if level_graph_port_id(model, node.id, "Temperature", .Input).index == 0 {
			CGUI.Graph_Add_Port(&node, lg_input("Temperature", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(0.34))))
			added_port = true
		}
		if level_graph_port_id(model, node.id, "Porosity", .Input).index == 0 {
			CGUI.Graph_Add_Port(&node, lg_input("Porosity", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(0))))
			added_port = true
		}
	}
	if added_port do CGUI.Graph_Geometry_Invalidate(model)
}

// level_material_meta_bool reads a graph-level flag; metadata travels in the
// .bgraph, so the settings save with the graph.
@(private)
level_material_meta_bool :: proc(gui: ^CGUI.GUI, key: string) -> bool {
	value, ok := CGUI.node_graph_get_metadata(gui, LEVEL_MATERIAL.graph, key)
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
	model := CGUI.node_graph_model(gui, LEVEL_MATERIAL.graph)
	if model == nil do return
	for &node in model.nodes {
		if !node.alive do continue
		if node.type_name != "Texture Sampler" && node.type_name != "Texture Sample Parameter 2D" do continue
		for &entry in node.config {
			if entry.key != "virtual" do continue
			entry.read_only = atlas
			if atlas do entry.value = CGUI.Graph_Value(virtual)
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
	if !CGUI.node_graph_load(LEVEL_MATERIAL.gui, LEVEL_MATERIAL.graph, header) do return
	CGUI.node_graph_set_kind(LEVEL_MATERIAL.gui, LEVEL_MATERIAL.graph, LEVEL_MATERIAL_GRAPH_KIND)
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
			level_material_clear_applied_packet()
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
	if !CGUI.node_graph_load(LEVEL_MATERIAL.gui, LEVEL_MATERIAL.graph, header) do return
	CGUI.node_graph_set_kind(LEVEL_MATERIAL.gui, LEVEL_MATERIAL.graph, LEVEL_MATERIAL_GRAPH_KIND)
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

@(private)
level_material_has_saved_applied :: proc() -> bool {
	mat: Core.Map_DB_Terrain_Material
	return Core.engine_mapdb_terrain_material(&mat) && mat.present && mat.applied
}

// level_material_sync_from_mapdb_on_load adopts the material saved in the .bmap
// when no sidecar supplied it, and marks an applied saved shader as live so the
// renderer's surface is not reset to the prototype.
@(private)
level_material_sync_from_mapdb_on_load :: proc() {
	mat: Core.Map_DB_Terrain_Material
	if !Core.engine_mapdb_terrain_material(&mat) || !mat.present do return
	terrain := &LEVEL_DOC_VALUE.terrain
	if len(terrain.material) == 0 && len(mat.asset) > 0 {
		level_string_own(&terrain.material, mat.asset, EXT.allocator)
	}
	if mat.base_color[3] > 0 do terrain.base_color = mat.base_color
	if mat.applied && len(terrain.material_graph) == 0 do LEVEL_MATERIAL.applied = true
}

@(private)
level_material_sync_base_to_mapdb :: proc() {
	packet: Core.Map_DB_Terrain_Material
	ok := Core.engine_mapdb_terrain_material(&packet)
	if !ok do packet = {}
	terrain := &LEVEL_DOC_VALUE.terrain
	base := terrain.base_color
	if base[3] <= 0 do base = LEVEL_TERRAIN_PROTOTYPE_BASE
	packet.present = true
	packet.base_color = base
	packet.grid_spacing = LEVEL_TERRAIN_PROTOTYPE_GRID_M
	packet.grid_strength = 0.35
	packet.asset = terrain.material
	if !ok {
		packet.applied = false
		packet.samplers = nil
		packet.surface_source = ""
		packet.depth_source = ""
		packet.thermal_source = ""
	}
	_ = Core.engine_mapdb_set_terrain_material(&packet)
}

@(private)
level_material_sync_applied_to_mapdb :: proc(
	surface, depth, thermal: string,
	samplers: []shader_graph.Sampler,
) {
	terrain := &LEVEL_DOC_VALUE.terrain
	base := terrain.base_color
	if base[3] <= 0 do base = LEVEL_TERRAIN_PROTOTYPE_BASE
	paths := make([]string, len(samplers), EXT.allocator)
	defer delete(paths, EXT.allocator)
	for sampler, i in samplers do paths[i] = sampler.path
	packet := Core.Map_DB_Terrain_Material {
		present        = true,
		applied        = true,
		base_color     = base,
		grid_spacing   = LEVEL_TERRAIN_PROTOTYPE_GRID_M,
		grid_strength  = 0.35,
		asset          = terrain.material,
		samplers       = paths,
		surface_source = surface,
		depth_source   = depth,
		thermal_source = thermal,
	}
	_ = Core.engine_mapdb_set_terrain_material(&packet)
}

@(private)
level_material_clear_applied_packet :: proc() {
	packet: Core.Map_DB_Terrain_Material
	if !Core.engine_mapdb_terrain_material(&packet) || !packet.present do return
	packet.applied = false
	packet.samplers = nil
	packet.surface_source = ""
	packet.depth_source = ""
	packet.thermal_source = ""
	_ = Core.engine_mapdb_set_terrain_material(&packet)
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
	model := CGUI.node_graph_model(LEVEL_MATERIAL.gui, LEVEL_MATERIAL.graph)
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
	resolved_indices := make([]u32, len(mat.samplers), EXT.allocator)
	defer delete(resolved_indices, EXT.allocator)
	for &sampler, i in mat.samplers {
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
		resolved_indices[i] = index
		// Emit with portable tokens; the runtime resolves the process-local
		// bindless indices from the saved sampler paths.
		sampler.bindless = shader_graph.bindless_placeholder(i)
	}

	depth_placeholder := shader_graph.emit_terrain_depth_fragment(mat, EXT.allocator)
	defer delete(depth_placeholder, EXT.allocator)
	thermal_placeholder := shader_graph.emit_terrain_thermal_fragment(mat, EXT.allocator)
	defer delete(thermal_placeholder, EXT.allocator)
	surface_placeholder := shader_graph.emit_terrain_fragment(mat, EXT.allocator)
	defer delete(surface_placeholder, EXT.allocator)

	depth_source, depth_ok := shader_graph.resolve_bindless_placeholders(
		depth_placeholder, resolved_indices, EXT.allocator,
	)
	if depth_ok do defer delete(depth_source, EXT.allocator)
	surface_source, surface_ok := shader_graph.resolve_bindless_placeholders(
		surface_placeholder, resolved_indices, EXT.allocator,
	)
	if surface_ok do defer delete(surface_source, EXT.allocator)
	thermal_source, thermal_ok := shader_graph.resolve_bindless_placeholders(
		thermal_placeholder, resolved_indices, EXT.allocator,
	)
	if thermal_ok do defer delete(thermal_source, EXT.allocator)
	if !depth_ok || !surface_ok || !thermal_ok {
		level_material_graph_set_status("Apply: could not resolve the material textures.")
		return .Failed
	}

	// Queue the depth-only sibling first: the surface setter flips the renderer's
	// pending flag after both buffers are up to date, so one apply carries both
	// shaders and the Hi-Z prepass matches the mask.
	if renderer.set_terrain_depth_shader_source != nil {
		_ = renderer.set_terrain_depth_shader_source(
			raw_data(depth_source), u32(len(depth_source)),
		)
	}

	if optics := level_optics_service(); optics != nil && optics.set_terrain_shader_source != nil {
		_ = optics.set_terrain_shader_source(
			raw_data(thermal_source), u32(len(thermal_source)),
		)
	}

	if !renderer.set_terrain_shader_source(raw_data(surface_source), u32(len(surface_source))) {
		level_material_graph_set_status("Apply: the generated shader was rejected.")
		return .Failed
	}
	LEVEL_MATERIAL.applied = true
	level_material_sync_applied_to_mapdb(
		surface_placeholder, depth_placeholder, thermal_placeholder, mat.samplers,
	)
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
	if !CGUI.node_graph_load(LEVEL_MATERIAL.gui, LEVEL_MATERIAL.graph, string(data)) {
		level_log(fmt.tprintf("terrain material: %s is not a material graph\n", file), reveal = true)
		return
	}
	level_graph_clear_baked_colours(LEVEL_MATERIAL.gui, LEVEL_MATERIAL.graph)
	if model := CGUI.node_graph_model(LEVEL_MATERIAL.gui, LEVEL_MATERIAL.graph); model != nil {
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
	CGUI.node_graph_set_metadata(
		gui, LEVEL_MATERIAL.graph, LEVEL_MATERIAL_META_ATLAS, atlas ? "1" : "0",
	)
	CGUI.node_graph_set_metadata(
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
		if level_material_has_saved_applied() {
			LEVEL_MATERIAL.applied = true
			return
		}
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
			if level_material_has_saved_applied() {
				LEVEL_MATERIAL.applied = true
				level_log(
					fmt.tprintf("terrain material: %s is missing; using the material saved in the map\n", active),
					reveal = true,
				)
				return
			}
			level_log(fmt.tprintf("terrain material: %s is missing\n", active), reveal = true)
			level_material_fallback_prototype()
			return
		}
		if loaded, _ := level_graph_load_path(LEVEL_MATERIAL.gui, LEVEL_MATERIAL.graph, active);
		   loaded {
			if model := CGUI.node_graph_model(LEVEL_MATERIAL.gui, LEVEL_MATERIAL.graph); model != nil {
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
		if !CGUI.node_graph_load(LEVEL_MATERIAL.gui, LEVEL_MATERIAL.graph, string(data)) {
			level_log(fmt.tprintf("terrain material: %s is not a material graph\n", filepath.base(path)), reveal = true)
			return false
		}
		level_graph_clear_baked_colours(LEVEL_MATERIAL.gui, LEVEL_MATERIAL.graph)
		if model := CGUI.node_graph_model(LEVEL_MATERIAL.gui, LEVEL_MATERIAL.graph); model != nil {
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
	level_material_clear_applied_packet()
}
