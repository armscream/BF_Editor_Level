// The Level Tools panel: project HDR source (applied live), the live post chain
// with save/reset against config/project.toml, the chunk configuration with
// read-only inspection, and the terrain, splat, sculpt and brush sections.
package BF_Editor_Level

import "base:runtime"
import "core:fmt"
import "core:image"
import "core:image/png"
import "core:math"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:time"
import Core "../../Core"
import mth "../../Core/BF_Math"
import formats "../../Shared/Asset_Formats"

LEVEL_PAD           :: f32(8)
LEVEL_HEADER        :: Core.UI_WIDGET_HEADER_HEIGHT
LEVEL_CONTENT_MIN_W :: f32(160)
// LEVEL_PANEL_MIN_W is the layout floor the panel declares to the editor: the
// content column plus the pad and scroll bar.
LEVEL_PANEL_MIN_W   :: f32(260)
LEVEL_DIALOG_HDR       :: u64(0x4C45_5645_4C01)
LEVEL_DIALOG_HEIGHTMAP :: u64(0x4C45_5645_4C02)
LEVEL_DIALOG_MATERIAL  :: u64(0x4C45_5645_4C04)

@(private)
LEVEL_SCROLL_STYLE := Core.UI_Widget_Style {
	has_anchors = true,
	anchors     = {0, 0, 1, 1},
	blank       = true,
}

@(private)
LEVEL_COLUMN_STYLE := Core.UI_Widget_Style {
	blank          = true,
	no_margin      = true,
	has_separation = true,
	separation     = 4,
	min_size       = {LEVEL_CONTENT_MIN_W, 0},
}

@(private)
LEVEL_LABEL_STYLE := Core.UI_Widget_Style {
	no_margin    = true,
	min_size     = {0, 13},
	size_flags_h = Core.UI_SIZE_FILL,
	text         = {size = 11, valign = 1, clip = true, overrun = 1},
}

@(private)
LEVEL_NOTE_STYLE := Core.UI_Widget_Style {
	no_margin    = true,
	min_size     = {0, 11},
	size_flags_h = Core.UI_SIZE_FILL,
	text         = {size = 10, valign = 1, clip = true, overrun = 1},
}

// Controls and buttons drop the theme's vertical padding so a row is the text
// height plus one pixel each side, not a full themed button.
@(private)
LEVEL_CONTROL_STYLE := Core.UI_Widget_Style {
	min_size     = {0, 16},
	size_flags_h = Core.UI_SIZE_FILL,
	has_margin   = true,
	margin       = {4, 1, 4, 1},
	text         = {size = 11},
}

@(private)
LEVEL_BUTTON_STYLE := LEVEL_CONTROL_STYLE

@(private)
LEVEL_CHECK_STYLE := Core.UI_Widget_Style {
	min_size     = {0, 16},
	size_flags_h = Core.UI_SIZE_FILL,
	has_margin   = true,
	margin       = {0, 0, 0, 0},
	text         = {size = 11},
}

// A section is a header button plus a body box. Collapsing detaches the body,
// which removes it from the flow and keeps the collapsed subtree out of the
// measure pass. (Hiding alone now also drops it from the flow, but detaching
// saves the measure work for content that cannot be seen.)
@(private)
LEVEL_SECTION_STYLE := Core.UI_Widget_Style {
	blank          = true,
	no_margin      = true,
	has_separation = true,
	separation     = 2,
}

@(private)
LEVEL_BODY_STYLE := Core.UI_Widget_Style {
	blank          = true,
	no_margin      = true,
	has_separation = true,
	separation     = 4,
}

@(private)
LEVEL_SECTION_HEADER_STYLE := Core.UI_Widget_Style {
	min_size     = {0, 12},
	size_flags_h = Core.UI_SIZE_FILL,
	has_margin   = true,
	margin       = {4, 0, 4, 0},
	text         = {size = 10, valign = 1, clip = true, overrun = 1},
}

LEVEL_SECTION :: enum u8 {
	Environment,
	Post,
	Chunks,
	Terrain,
	Splat,
	Sculpting,
	Geometry,
}
LEVEL_SECTION_COUNT :: 7

// LEVEL_HIERARCHY_KIND tags each tree row: MapDB entities, authoring brushes or
// the synthetic group that holds the brushes.
LEVEL_HIERARCHY_KIND :: enum u8 {
	Entity,
	Brush,
	Group,
}

LEVEL_SECTION_STATE :: struct {
	container: u64,
	header:    u64,
	body:      u64,
	open:      bool,
}

// LEVEL_SLIDER pairs a slider with the small label that shows its value.
@(private)
LEVEL_SLIDER :: struct {
	slider:  u64,
	readout: u64,
}

@(private)
LEVEL_UI :: struct {
	scroll: u64,
	column: u64,

	last_content_w: f32,

	sections: [LEVEL_SECTION_COUNT]LEVEL_SECTION_STATE,

	// Tool buttons gated by the mode registry (Modes.odin).
	terrain_shelved: [1]u64,
	terrain_live:    [11]u64,
	sculpt_tools:    [4]u64,
	geometry_tools:  [2]u64,
	geometry_combo:  u64,

	terrain_chunks_box:     u64,
	terrain_size_label:     u64,
	terrain_material_box:   u64,
	terrain_size_text:      [64]u8,
	terrain_size_len:       int,
	terrain_cell_box:       u64,
	terrain_height_box:     u64,
	terrain_curve_combo:    u64,
	terrain_heightmap:      u64,
	terrain_material:       u64,
	terrain_material_clear: u64,
	terrain_method:         u64,
	terrain_method_last:    i32,
	terrain_auto_lod:       u64,
	terrain_lod_box:        u64,
	terrain_method_note:    u64,

	// chunk_wires toggles the chunk grid; the layer preview is always on.
	chunk_wires: u64,

	// Sculpting: the mode-scoped brush controls and the last viewport hit.
	sculpt_tool:        u64,
	sculpt_radius:      LEVEL_SLIDER,
	sculpt_strength:    LEVEL_SLIDER,
	sculpt_falloff:     LEVEL_SLIDER,
	sculpt_status:      u64,
	sculpt_status_text: string,
	sculpt_point:       [3]f32,
	sculpt_hit:         bool,
	sculpt_stroking:    bool,
	sculpt_last_tick:   time.Tick,
	sculpt_undo_before: []f32,

	// Splat painting: the layer selector, brush controls and the last hit.
	splat_layer:        u64,
	splat_radius:       LEVEL_SLIDER,
	splat_strength:     LEVEL_SLIDER,
	splat_falloff:      LEVEL_SLIDER,
	splat_fill:         u64,
	splat_reset:        u64,
	splat_status:       u64,
	splat_status_key:   u64,
	splat_status_layer: i32,
	splat_tools:        [6]u64,
	splat_point:        [3]f32,
	splat_hit:          bool,
	splat_stroking:     bool,
	splat_last_tick:    time.Tick,
	splat_undo_before:  []u8,

	// overlay_active tracks whether the renderer currently holds our preview
	// lines, so clearing them happens once instead of every idle frame.
	overlay_active: bool,

	// Brush wireframe cache: world-space edges derived from each brush's planes.
	// Rebuilt only when the authoring revision changes, not every frame.
	brush_wire_vertices: [dynamic][3]f32,
	brush_wire_edges:    [dynamic][2]u32,
	brush_wire_revision: u64,
	// Solid brush preview published on mesh layer 1.
	brush_mesh_active:   bool,
	brush_mesh_revision: u64,

	// Indexed terrain mega mesh cache: rebuilt when the document identity or
	// the heightfield revision changes. LOD selection is renderer-side.
	mesh_active:   bool,
	mesh_version:  u64,
	mesh_revision: u64,

	// Read-only status lines, refreshed when their signature changes.
	terrain_status:      u64,
	geometry_status:     u64,
	terrain_status_key:  u64,
	geometry_status_key: int,

	// Post chain.
	exposure_combo: u64,
	exposure_ev:    LEVEL_SLIDER,
	tonemap_combo:  u64,
	bloom_check:    u64,
	bloom_strength: LEVEL_SLIDER,
	ao_combo:       u64,
	ao_radius:      LEVEL_SLIDER,
	ao_intensity:   LEVEL_SLIDER,
	ao_power:       LEVEL_SLIDER,
	gtao_slices:    LEVEL_SLIDER,
	gtao_steps:     LEVEL_SLIDER,
	aa_combo:       u64,
	cmaa2_sharpness_check: u64,
	cmaa2_geometry_check:  u64,
	cmaa2_threshold:       LEVEL_SLIDER,
	cmaa2_edge_threshold:  LEVEL_SLIDER,
	specular_check:        u64,
	shadow_quality:        u64,
	shadow_angle:          LEVEL_SLIDER,
	shadow_softness:       LEVEL_SLIDER,
	terrain_quality:       u64,
	terrain_view:          LEVEL_SLIDER,
	terrain_lod0_readout:  u64,
	post_save:      u64,
	post_reset:     u64,
	post_status:    u64,
	// The CMAA2 group. It is hidden (and thus out of the flow) when CMAA2 is
	// not the selected AA mode.
	cmaa2_box:      u64,
	cmaa2_visible:  bool,

	// HDR cubemap source.
	hdr_combo:      u64,
	hdr_box:        u64,
	hdr_browse:     u64,
	hdr_apply:      u64,
	hdr_note:       u64,
	add_light:      u64,
	hdr_combo_last: i32,
	hdr_presets:    [dynamic]string,
	hdr_names:      [dynamic]string,
	hdr_live:       string,

	// Project chunks.
	chunk_box:       u64,
	cell_box:        u64,
	cubic_check:     u64,
	chunk_apply:     u64,
	chunk_cancel:    u64,
	chunk_edge:      u64,
	chunk_warning:   u64,
	chunk_info:      u64,
	chunk_bounds:    u64,
	// chunk_bounds_last tracks the checkbox edge so the box only drives the
	// renderer's debug view when it is toggled, letting the viewport view-mode
	// picker select other views while the box stays checked.
	chunk_bounds_last: bool,
	chunk_info_tick: int,
	// chunk_info_version refreshes the inspection immediately when the document
	// opens, closes or moves, instead of waiting for the poll tick.
	chunk_info_version: u64,

	// The armed chunk change: the edited values are frozen until the user
	// confirms or cancels.
	chunk_pending:      bool,
	chunk_size_pending: u32,
	cell_size_pending:  f32,
	cubic_pending:      bool,

	live_post:    Core.Renderer_Post_Settings,
	project_post: Core.Renderer_Post_Settings,
	post_loaded:  bool,

	// Graphics-quality controls (specular AA + shadow filtering). These live on
	// the top-level GPU runtime settings, not the post chain, so they are
	// applied through the graphics-settings service.
	live_gfx:    Core.Graphics_Settings,
	gfx_loaded:  bool,

	// visible mirrors the panel's layout visibility so the step can idle.
	visible: bool,

	// Scene Hierarchy tab. Names are owned until the next rebuild because the
	// tree borrows item labels.
	hierarchy_page:     u64,
	hierarchy_tabs:     u64,
	hierarchy_tree:     u64,
	hierarchy_add:      u64,
	hierarchy_add_menu:    u64,
	hierarchy_add_entity:  u64,
	hierarchy_add_mesh:    u64,
	hierarchy_context:     u64,
	hierarchy_context_delete:    u64,
	hierarchy_context_duplicate: u64,
	hierarchy_context_entity:    u32,
	hierarchy_names:    [dynamic]string,
	hierarchy_entities: [dynamic]u32,
	hierarchy_kinds:    [dynamic]LEVEL_HIERARCHY_KIND,
	hierarchy_brush_ids: [dynamic]Core.Level_Object_ID,
	hierarchy_revision: u64,
	hierarchy_brush_signature: u64,
	hierarchy_selected: i32,

	// Authoring-object selection (brushes). Independent of the MapDB entity
	// selection, which the editor owns.
	selected_brush_id:   Core.Level_Object_ID,
	brush_detail_status: u64,
	brush_delete:        u64,
}

@(private)
LEVEL := LEVEL_UI{}

@(private)
EXPOSURE_NAMES := [3]string{"Environment", "Manual", "Auto"}
@(private)
TONEMAP_NAMES  := [3]string{"ACES", "Reinhard", "Neutral"}
@(private)
AO_NAMES       := [3]string{"Off", "SSAO", "GTAO"}
@(private)
AA_NAMES       := [7]string{"Off", "FXAA", "MSAA 2x", "MSAA 4x", "SMAA 1x", "SMAA 1x + depth", "CMAA2"}
@(private)
SHADOW_QUALITY_NAMES := [4]string{"Off", "Low (1 tap)", "Medium (4)", "High (9)"}
@(private)
TERRAIN_QUALITY_NAMES := [6]string{
	"Inherit (authored)",
	"Off (hide)",
	"Low",
	"Medium",
	"High",
	"Custom",
}
@(private)
LEVEL_SCULPT_TOOL_NAMES := [LEVEL_SCULPT_TOOL_COUNT]string{"Raise", "Lower", "Smooth", "Flatten"}
@(private)
LEVEL_SPLAT_CHANNEL_NAMES := [LEVEL_SPLAT_CHANNELS]string{"R", "G", "B", "A"}

@(private)
HDR_FILTERS := [?]Core.File_Dialog_Filter {
	{name = cstring("HDR images"), pattern = cstring("hdr;exr")},
	{name = cstring("All files"), pattern = cstring("*")},
}

@(private)
HEIGHTMAP_FILTERS := [?]Core.File_Dialog_Filter {
	{name = cstring("PNG heightmaps"), pattern = cstring("png")},
	{name = cstring("All files"), pattern = cstring("*")},
}

@(private)
MATERIAL_FILTERS := [?]Core.File_Dialog_Filter {
	{name = cstring("Bifrost materials"), pattern = cstring("bmat")},
	{name = cstring("All files"), pattern = cstring("*")},
}

// Chunk fields are project-wide and need a second press before writing: a saved
// map keeps the grid it was baked with, so a new grid needs a rebake and restart.
LEVEL_CHUNK_SIZE_MIN :: 1
LEVEL_CHUNK_SIZE_MAX :: 4096
LEVEL_CELL_SIZE_MIN  :: f32(0.01)
LEVEL_CELL_SIZE_MAX  :: f32(1024)

LEVEL_TERRAIN_CELLS_MIN  :: 2
LEVEL_TERRAIN_CELLS_MAX  :: 1024
// A terrain chunk is one square LOD tile. The authoring size is expressed in
// whole chunks so the extent always aligns with the chunked mesh, and the UI
// shows the equivalent metre span beside it.
LEVEL_TERRAIN_CHUNK_CELLS :: 16
LEVEL_TERRAIN_CHUNKS_MIN  :: 1
LEVEL_TERRAIN_CHUNKS_MAX  :: LEVEL_TERRAIN_CELLS_MAX / LEVEL_TERRAIN_CHUNK_CELLS
LEVEL_TERRAIN_CELL_MIN   :: f32(0.01)
LEVEL_TERRAIN_CELL_MAX   :: f32(1024)
LEVEL_TERRAIN_HEIGHT_MIN :: f32(0.01)
LEVEL_TERRAIN_HEIGHT_MAX :: f32(100000)
LEVEL_TERRAIN_LOD_DEFAULT :: f32(128)
LEVEL_TERRAIN_LOD_MIN :: f32(0)
LEVEL_TERRAIN_LOD_MAX :: f32(100000)

// LEVEL_OVERLAY_CAP is the renderer's debug-line vertex budget, shared by the
// terrain preview, the chunk grid and the brush boxes.
LEVEL_OVERLAY_CAP  :: 16384

// Each grid line is split into at most this many height-sampled segments so a
// large heightfield stays inside the overlay budget.
LEVEL_TERRAIN_GRID_SEGMENTS :: 24
LEVEL_TERRAIN_GRID_LINES_MAX :: 96

// The chunk grid covers the terrain's footprint; with no terrain it spans this
// many chunks either side of the origin.
LEVEL_CHUNK_GRID_SPAN   :: 8
LEVEL_CHUNK_GRID_MAX    :: 256

LEVEL_BRUSH_RING_SEGMENTS :: 32
LEVEL_SCULPT_RAY_MAX      :: f32(4000)

// LEVEL_OVERLAY_VERTS belongs to the single level UiStep system, so it needs no
// lock; the renderer copies it during overlay_lines_set.
@(private)
LEVEL_OVERLAY_VERTS: [LEVEL_OVERLAY_CAP]Core.Overlay_Line_Vertex

// Indexed terrain mega mesh. The renderer uploads the shared vertex/index
// buffers once per revision and draws visible chunks through one indirect call.
LEVEL_TERRAIN_MESH_CAP :: 131072
LEVEL_TERRAIN_INDEX_CAP :: LEVEL_TERRAIN_MESH_CAP * 6
LEVEL_TERRAIN_CHUNK_CAP :: 4096
// 120 segments per axis keeps the baked LODs within the vertex budget.
LEVEL_TERRAIN_MESH_SEGMENTS_MAX :: 120
// Chunked LOD: the heightfield is cut into fixed tiles. Every tile bakes all
// LOD index ranges; the renderer selects one per frame from camera distance,
// so a camera move never rebuilds the CPU mesh. Every LOD keeps the tile border
// at the shared fine step and coarsens only the interior, so neighbouring tiles
// meet exactly without a skirt.
LEVEL_TERRAIN_TILE_CELLS :: 16

@(private)
LEVEL_TERRAIN_MESH_VERTS: [LEVEL_TERRAIN_MESH_CAP]Core.Overlay_Line_Vertex
@(private)
LEVEL_TERRAIN_MESH_INDICES: [LEVEL_TERRAIN_INDEX_CAP]u32
@(private)
LEVEL_TERRAIN_MESH_CHUNKS: [LEVEL_TERRAIN_CHUNK_CAP]Core.Terrain_Mesh_Chunk

// Tile-incremental rebuild cache. Each emitted tile caches a hash of the heights
// it depends on (its own samples plus the one-cell border the normals read) and
// the layout signature of everything that moves its vertices. A sculpt edit
// rebuilds only the tiles whose hash changed; the rest keep their bytes in the
// shared buffers and their page ranges unchanged.
@(private)
LEVEL_TERRAIN_TILE_HASH: [LEVEL_TERRAIN_CHUNK_CAP]u64
@(private)
LEVEL_TERRAIN_BUILD_SIG: u64
@(private)
LEVEL_TERRAIN_BUILD_SIG_VALID: bool

@(private)
level_mesh_hash_mix :: #force_inline proc(h: ^u64, v: u64) {
	h^ ~= v
	h^ *= 1099511628211
}

// level_terrain_params_signature hashes the fields that change vertex positions
// but not the heightfield values themselves (so a grid resize or a move forces a
// full rebuild even if the heights happen to match).
@(private)
level_terrain_params_signature :: proc(terrain: ^LEVEL_TERRAIN) -> u64 {
	h := u64(14695981039346656037)
	level_mesh_hash_mix(&h, u64(terrain.cells))
	level_mesh_hash_mix(&h, u64(transmute(u32)terrain.cell_size))
	level_mesh_hash_mix(&h, u64(transmute(u32)terrain.origin[0]))
	level_mesh_hash_mix(&h, u64(transmute(u32)terrain.origin[1]))
	level_mesh_hash_mix(&h, u64(transmute(u32)terrain.origin[2]))
	return h
}

// level_terrain_tile_hash hashes the heights a tile's vertices and normals read.
// `level_terrain_normal` samples the one-cell neighbourhood, so the range is
// expanded by one sample and clamped to the grid.
@(private)
level_terrain_tile_hash :: proc(terrain: ^LEVEL_TERRAIN, x0, x1, z0, z1: int) -> u64 {
	cells := int(terrain.cells)
	stride := cells + 1
	h := u64(14695981039346656037)
	z_lo := max(z0 - 1, 0)
	z_hi := min(z1 + 1, cells)
	x_lo := max(x0 - 1, 0)
	x_hi := min(x1 + 1, cells)
	for z in z_lo ..= z_hi {
		for x in x_lo ..= x_hi {
			level_mesh_hash_mix(&h, u64(transmute(u32)terrain.heights[z * stride + x]))
		}
	}
	return h
}

// Solid brush preview: mesh layer 1, so the terrain (layer 0) and the brushes
// are published independently and cannot overwrite each other.
LEVEL_BRUSH_MESH_CAP :: 32768
@(private)
LEVEL_BRUSH_MESH_VERTS: [LEVEL_BRUSH_MESH_CAP]Core.Overlay_Line_Vertex
@(private)
LEVEL_BRUSH_MESH_COUNT: int

LEVEL_CHUNK_APPLY_TEXT   :: "Apply..."
LEVEL_CHUNK_CONFIRM_TEXT :: "Confirm apply"

@(private)
level_widgets :: proc() -> ^Core.UI_Widget_Service {
	return EXT.widgets
}

@(private)
level_vbox :: proc(parent: u64, name: string, style: ^Core.UI_Widget_Style) -> u64 {
	w := level_widgets()
	if w == nil || w.make_vbox == nil do return 0
	return w.make_vbox(w.instance, EXT.ui_ctx, parent, raw_data(name), u32(len(name)), style)
}

@(private)
level_scroll :: proc(parent: u64, name: string, offsets: [4]f32, style: ^Core.UI_Widget_Style) -> u64 {
	w := level_widgets()
	if w == nil || w.make_scroll == nil do return 0
	return w.make_scroll(w.instance, EXT.ui_ctx, parent, raw_data(name), u32(len(name)), offsets, style)
}

@(private)
level_panel :: proc(parent: u64, name: string, offsets: [4]f32, style: ^Core.UI_Widget_Style) -> u64 {
	w := level_widgets()
	if w == nil || w.make_panel == nil do return 0
	return w.make_panel(w.instance, EXT.ui_ctx, parent, raw_data(name), u32(len(name)), offsets, style)
}

@(private)
level_tab_container :: proc(parent: u64, name: string, style: ^Core.UI_Widget_Style) -> u64 {
	w := level_widgets()
	if w == nil || w.make_tab_container == nil do return 0
	return w.make_tab_container(w.instance, EXT.ui_ctx, parent, raw_data(name), u32(len(name)), style)
}

@(private)
level_tree :: proc(parent: u64, name: string, offsets: [4]f32, style: ^Core.UI_Widget_Style) -> u64 {
	w := level_widgets()
	if w == nil || w.make_tree == nil do return 0
	return w.make_tree(w.instance, EXT.ui_ctx, parent, raw_data(name), u32(len(name)), offsets, style)
}

@(private)
level_tree_clear :: proc(tree: u64) {
	w := level_widgets()
	if w == nil || w.tree_clear == nil || tree == 0 do return
	w.tree_clear(w.instance, EXT.ui_ctx, tree)
}

@(private)
level_tree_add :: proc(tree: u64, text: string, parent: i32) -> i32 {
	w := level_widgets()
	if w == nil || w.tree_add == nil || tree == 0 do return -1
	return w.tree_add(w.instance, EXT.ui_ctx, tree, raw_data(text), u32(len(text)), parent)
}

@(private)
level_tree_selected :: proc(tree: u64) -> i32 {
	w := level_widgets()
	if w == nil || w.tree_selected == nil || tree == 0 do return -1
	return w.tree_selected(w.instance, EXT.ui_ctx, tree)
}

@(private)
level_tree_set_selected :: proc(tree: u64, index: i32) {
	w := level_widgets()
	if w == nil || w.tree_set_selected == nil || tree == 0 do return
	w.tree_set_selected(w.instance, EXT.ui_ctx, tree, index)
}

@(private)
level_label :: proc(parent: u64, name, text: string, style: ^Core.UI_Widget_Style) -> u64 {
	w := level_widgets()
	if w == nil || w.make_label == nil do return 0
	return w.make_label(
		w.instance, EXT.ui_ctx, parent,
		raw_data(name), u32(len(name)),
		{0, 0, 0, 0}, raw_data(text), u32(len(text)), style,
	)
}

@(private)
level_button :: proc(
	parent: u64, name, text: string,
	style: ^Core.UI_Widget_Style, callback: Core.UI_Widget_Pressed,
	user: rawptr = nil,
) -> u64 {
	w := level_widgets()
	if w == nil || w.make_button == nil do return 0
	return w.make_button(
		w.instance, EXT.ui_ctx, parent,
		raw_data(name), u32(len(name)),
		{0, 0, 0, 0}, raw_data(text), u32(len(text)),
		style, callback, user,
	)
}

@(private)
level_check :: proc(parent: u64, name, text: string, style: ^Core.UI_Widget_Style, on: bool) -> u64 {
	w := level_widgets()
	if w == nil || w.make_check_box == nil do return 0
	return w.make_check_box(
		w.instance, EXT.ui_ctx, parent,
		raw_data(name), u32(len(name)),
		{0, 0, 0, 0}, raw_data(text), u32(len(text)),
		style, on,
	)
}

@(private)
level_text_box :: proc(
	parent: u64, name, text: string,
	style: ^Core.UI_Widget_Style, max_length: i32,
) -> u64 {
	w := level_widgets()
	if w == nil || w.make_text_box == nil do return 0
	return w.make_text_box(
		w.instance, EXT.ui_ctx, parent,
		raw_data(name), u32(len(name)),
		{0, 0, 0, 0}, raw_data(text), u32(len(text)),
		style, max_length,
	)
}

@(private)
level_combo :: proc(
	parent: u64, name: string,
	style: ^Core.UI_Widget_Style,
	items: []Core.UI_Widget_String, selected: i32,
) -> u64 {
	w := level_widgets()
	if w == nil || w.make_combo_box == nil do return 0
	return w.make_combo_box(
		w.instance, EXT.ui_ctx, parent,
		raw_data(name), u32(len(name)),
		{0, 0, 0, 0}, style,
		raw_data(items), u32(len(items)), selected,
	)
}

@(private)
level_slider :: proc(
	parent: u64, name: string,
	style: ^Core.UI_Widget_Style, opts: ^Core.UI_Slider_Opts,
) -> u64 {
	w := level_widgets()
	if w == nil || w.make_slider == nil do return 0
	return w.make_slider(
		w.instance, EXT.ui_ctx, parent,
		raw_data(name), u32(len(name)),
		{0, 0, 0, 0}, style, opts,
	)
}

@(private)
level_get_text :: proc(widget: u64, buf: []u8) -> string {
	w := level_widgets()
	if w == nil || w.get_text == nil || widget == 0 do return ""
	n := w.get_text(w.instance, EXT.ui_ctx, widget, raw_data(buf), u32(len(buf)))
	return string(buf[:n])
}

@(private)
level_set_text :: proc(widget: u64, text: string) {
	w := level_widgets()
	if w == nil || w.set_text == nil || widget == 0 do return
	w.set_text(w.instance, EXT.ui_ctx, widget, raw_data(text), u32(len(text)))
}

@(private)
level_get_selected :: proc(widget: u64) -> i32 {
	w := level_widgets()
	if w == nil || w.get_selected == nil || widget == 0 do return -1
	return w.get_selected(w.instance, EXT.ui_ctx, widget)
}

@(private)
level_set_selected :: proc(widget: u64, index: i32) {
	w := level_widgets()
	if w == nil || w.set_selected == nil || widget == 0 do return
	w.set_selected(w.instance, EXT.ui_ctx, widget, index)
}

@(private)
level_get_slider :: proc(widget: u64) -> f32 {
	w := level_widgets()
	if w == nil || w.get_slider == nil || widget == 0 do return 0
	return w.get_slider(w.instance, EXT.ui_ctx, widget)
}

@(private)
level_set_slider :: proc(widget: u64, value: f32) {
	w := level_widgets()
	if w == nil || w.set_slider == nil || widget == 0 do return
	w.set_slider(w.instance, EXT.ui_ctx, widget, value)
}

@(private)
level_get_checked :: proc(widget: u64) -> bool {
	w := level_widgets()
	if w == nil || w.get_checked == nil || widget == 0 do return false
	return w.get_checked(w.instance, EXT.ui_ctx, widget)
}

@(private)
level_set_checked :: proc(widget: u64, on: bool) {
	w := level_widgets()
	if w == nil || w.set_checked == nil || widget == 0 do return
	w.set_checked(w.instance, EXT.ui_ctx, widget, on)
}

@(private)
level_set_enabled :: proc(widget: u64, enabled: bool) {
	w := level_widgets()
	if w == nil || w.set_enabled == nil || widget == 0 do return
	w.set_enabled(w.instance, EXT.ui_ctx, widget, enabled)
}

@(private)
level_rect :: proc(widget: u64) -> (rect: [4]f32, ok: bool) {
	w := level_widgets()
	if w == nil || w.get_rect == nil || widget == 0 do return {}, false
	ok = w.get_rect(w.instance, EXT.ui_ctx, widget, ([^]f32)(&rect))
	return
}

@(private)
level_set_offsets :: proc(widget: u64, offsets: [4]f32) {
	w := level_widgets()
	if w == nil || w.set_offsets == nil || widget == 0 do return
	w.set_offsets(w.instance, EXT.ui_ctx, widget, offsets)
}

@(private)
level_widget_visible :: proc(widget: u64) -> bool {
	w := level_widgets()
	if w == nil || w.get_visible == nil || widget == 0 do return false
	return w.get_visible(w.instance, EXT.ui_ctx, widget)
}

@(private)
level_tab_active :: proc(container: u64) -> i32 {
	w := level_widgets()
	if w == nil || w.get_tab_active == nil || container == 0 do return -1
	return w.get_tab_active(w.instance, EXT.ui_ctx, container)
}

@(private)
level_set_manual_size :: proc(widget: u64, width, height: f32) {
	w := level_widgets()
	if w == nil || w.set_manual_size == nil || widget == 0 do return
	w.set_manual_size(w.instance, EXT.ui_ctx, widget, width, height)
}

@(private)
level_insert :: proc(parent, child: u64, index: i32) {
	w := level_widgets()
	if w == nil || w.insert == nil || parent == 0 || child == 0 do return
	w.insert(w.instance, EXT.ui_ctx, parent, child, index)
}

@(private)
level_detach :: proc(child: u64) {
	w := level_widgets()
	if w == nil || w.detach == nil || child == 0 do return
	w.detach(w.instance, EXT.ui_ctx, child)
}

// level_set_cmaa2_visible shows or hides the CMAA2 group. CalcUI leaves a
// hidden child out of its parent's layout, so hiding it removes the rows and
// the space they used without a detach.
@(private)
level_set_cmaa2_visible :: proc(visible: bool) {
	if LEVEL.cmaa2_box == 0 do return
	if LEVEL.cmaa2_visible == visible do return
	LEVEL.cmaa2_visible = visible
	level_set_visible(LEVEL.cmaa2_box, visible)
}

@(private)
level_set_visible :: proc(widget: u64, visible: bool) {
	w := level_widgets()
	if w == nil || w.set_visible == nil || widget == 0 do return
	w.set_visible(w.instance, EXT.ui_ctx, widget, visible)
}

@(private)
level_combo_item :: proc(text: string, index: int, items: []Core.UI_Widget_String) {
	items[index] = Core.UI_Widget_String{ptr = raw_data(text), len = u32(len(text))}
}

@(private)
level_combo_items :: proc(names: []string, items: []Core.UI_Widget_String) {
	for name, i in names do level_combo_item(name, i, items)
}

@(private)
level_note :: proc(parent: u64, text: string) {
	level_label(parent, fmt.tprintf("level.note.%s", text), text, &LEVEL_NOTE_STYLE)
}

@(private)
level_section_title :: proc(section: LEVEL_SECTION) -> string {
	switch section {
	case .Environment: return "Environment / HDR"
	case .Post:        return "Post Processing"
	case .Chunks:      return "Project Chunks"
	case .Terrain:     return "Terrain"
	case .Splat:       return "Splat Map"
	case .Sculpting:   return "Sculpting"
	case .Geometry:    return "Geometry"
	}
	return ""
}

@(private)
level_section_label :: proc(section: LEVEL_SECTION, open: bool) -> string {
	prefix := open ? "[-] " : "[+] "
	return fmt.tprintf("%s%s", prefix, level_section_title(section))
}

// level_section creates a collapsible section and returns the box to build its
// content into. A closed section's body is detached immediately.
@(private)
level_section :: proc(parent: u64, section: LEVEL_SECTION, open: bool) -> u64 {
	s := int(section)
	state := &LEVEL.sections[s]
	state.open = open
	state.container = level_vbox(parent, fmt.tprintf("level.section.%d", s), &LEVEL_SECTION_STYLE)
	if state.container == 0 do return parent
	state.header = level_button(
		state.container, fmt.tprintf("level.section.%d.header", s),
		level_section_label(section, open), &LEVEL_SECTION_HEADER_STYLE,
		level_section_pressed, rawptr(uintptr(s)),
	)
	state.body = level_vbox(state.container, fmt.tprintf("level.section.%d.body", s), &LEVEL_BODY_STYLE)
	if state.body == 0 do return parent
	if !open {
		// Visible false releases focus; detach is what removes the height.
		level_set_visible(state.body, false)
		level_detach(state.body)
	}
	return state.body
}

@(private)
level_section_set_open :: proc(section: LEVEL_SECTION, open: bool) {
	s := int(section)
	if s < 0 || s >= LEVEL_SECTION_COUNT do return
	state := &LEVEL.sections[s]
	if state.open == open do return
	state.open = open
	if open {
		level_set_visible(state.body, true)
		level_insert(state.container, state.body, 1)
	} else {
		level_set_visible(state.body, false)
		level_detach(state.body)
	}
	level_set_text(state.header, level_section_label(section, open))
}

@(private)
level_section_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	s := int(uintptr(user))
	if s < 0 || s >= LEVEL_SECTION_COUNT do return
	level_section_set_open(LEVEL_SECTION(s), !LEVEL.sections[s].open)
}

// level_slider_row builds a label, the slider and a value readout as one unit.
@(private)
level_slider_row :: proc(
	parent: u64, key, label_text: string, opts: Core.UI_Slider_Opts,
) -> LEVEL_SLIDER {
	level_label(parent, fmt.tprintf("level.%s.label", key), label_text, &LEVEL_LABEL_STYLE)
	opts_local := opts
	slider := level_slider(parent, fmt.tprintf("level.%s", key), &LEVEL_CONTROL_STYLE, &opts_local)
	readout := level_label(parent, fmt.tprintf("level.%s.value", key), "", &LEVEL_NOTE_STYLE)
	return LEVEL_SLIDER{slider = slider, readout = readout}
}

@(private)
level_slider_readout :: proc(row: LEVEL_SLIDER, format: string) {
	level_set_text(row.readout, fmt.tprintf(format, level_get_slider(row.slider)))
}

@(private)
level_build_panel :: proc "c" (
	user: rawptr,
	panel: u64,
	ui_ctx: rawptr,
	widgets: ^Core.UI_Widget_Service,
) {
	context = runtime.default_context()
	EXT.ui_ctx = ui_ctx
	EXT.widgets = widgets
	EXT.panel = panel
	EXT.built = true
	level_free_presets()
	level_hierarchy_free()
	level_free_brush_wire()
	LEVEL = {}
	LEVEL.hierarchy_revision = ~u64(0)
	LEVEL.brush_wire_revision = ~u64(0)
	LEVEL.hierarchy_selected = -1
	level_discover_hdr_presets()

	// Level Tools and Scene Hierarchy are tabs of one host. The tab container
	// always fills its parent, so a wrapper panel carries the header inset the
	// dock draws at the top of the tool panel.
	host := level_panel(panel, "level.tabhost", {0, LEVEL_HEADER, 0, 0}, &LEVEL_TAB_PAGE_STYLE)
	if host == 0 do return
	tabs := level_tab_container(host, "level.tabs", &LEVEL_TAB_STYLE)
	if tabs == 0 do return
	LEVEL.hierarchy_tabs = tabs

	level_page := level_panel(tabs, "Level", {0, 0, 0, 0}, &LEVEL_TAB_PAGE_STYLE)
	hierarchy_page := level_panel(tabs, "Scene Hierarchy", {0, 0, 0, 0}, &LEVEL_TAB_PAGE_STYLE)
	if level_page == 0 || hierarchy_page == 0 do return
	level_build_hierarchy(hierarchy_page)

	LEVEL.scroll = level_scroll(
		level_page, "level.scroll",
		{LEVEL_PAD, LEVEL_PAD, -LEVEL_PAD, -LEVEL_PAD},
		&LEVEL_SCROLL_STYLE,
	)
	if LEVEL.scroll == 0 do return
	LEVEL.column = level_vbox(LEVEL.scroll, "level.column", &LEVEL_COLUMN_STYLE)
	if LEVEL.column == 0 do return

	level_modes_init()
	level_modes_build(LEVEL.column)
	LEVEL.chunk_wires = level_check(
		LEVEL.column, "level.chunk_wires", "Show chunk grid", &LEVEL_CHECK_STYLE, false,
	)
	level_build_hdr(LEVEL.column)
	level_build_post(LEVEL.column)
	level_build_chunks(LEVEL.column)
	level_build_terrain(LEVEL.column)
	level_build_splat(LEVEL.column)
	level_build_sculpting(LEVEL.column)
	level_build_geometry(LEVEL.column)
	level_modes_gate()
	LEVEL.terrain_status_key = ~u64(0)
	LEVEL.geometry_status_key = -1
	level_sync_layer_status()

	level_load_project_fields()
	level_load_post()
}

// level_add_light_pressed authors a light entity at the selected object (or the
// scene centre) and selects it so the Inspector and gizmo follow immediately.
@(private)
level_add_light_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	if EXT.mapdb == nil || EXT.mapdb.add_entity == nil do return

	position: [3]f32
	have_position := false
	if EXT.ep != nil && EXT.ep.selected_entity != nil {
		selected: u32
		if EXT.ep.selected_entity(EXT.ep.instance, &selected) {
			info: Core.Map_DB_Entity_Info
			if Core.engine_mapdb_get_entity(selected, &info).error == .None {
				position = info.has_world ? info.world_position : info.transform.position
				have_position = true
			}
		}
	}
	if !have_position && EXT.renderer != nil && EXT.renderer.scene_bounds != nil {
		lo, hi: [3]f32
		if EXT.renderer.scene_bounds(&lo, &hi) {
			position = {(lo[0] + hi[0]) * 0.5, (lo[1] + hi[1]) * 0.5, (lo[2] + hi[2]) * 0.5}
			have_position = true
		}
	}
	if !have_position do position = {0, 3, 0}
	position.y += 1.5

	res, index := EXT.mapdb.add_entity(Core.Map_DB_Entity_Desc {
		name          = "Point Light",
		has_transform = true,
		transform     = {
			position = position,
			rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
			scale    = {1, 1, 1},
		},
		has_light = true,
		light = {
			kind      = .Point,
			color     = {1.0, 0.82, 0.62},
			intensity = 360,
			range     = 11,
		},
	})
	if res.error != .None {
		level_log(fmt.tprintf("light: could not add point light: %v\n", res.error), reveal = true)
		return
	}
	if EXT.ep != nil && EXT.ep.select_entity != nil {
		_ = EXT.ep.select_entity(EXT.ep.instance, index)
	}
	level_log(fmt.tprintf("light: added point light #%d\n", index), reveal = true)
}

@(private)
level_build_hdr :: proc(parent: u64) {
	body := level_section(parent, .Environment, false)
	level_label(body, "level.hdr.preset.label", "Cubemap", &LEVEL_LABEL_STYLE)
	if len(LEVEL.hdr_names) > 0 {
		items := make([dynamic]Core.UI_Widget_String, 0, len(LEVEL.hdr_names))
		defer delete(items)
		for name in LEVEL.hdr_names {
			append(&items, Core.UI_Widget_String{ptr = raw_data(name), len = u32(len(name))})
		}
		LEVEL.hdr_combo = level_combo(body, "level.hdr.preset", &LEVEL_CONTROL_STYLE, items[:], -1)
	}
	level_label(body, "level.hdr.source.label", "Source path (empty = auto)", &LEVEL_LABEL_STYLE)
	LEVEL.hdr_box = level_text_box(body, "level.hdr.source", "", &LEVEL_CONTROL_STYLE, 512)
	LEVEL.hdr_browse = level_button(
		body, "level.hdr.browse", "Browse...", &LEVEL_BUTTON_STYLE, level_hdr_browse_pressed,
	)
	LEVEL.hdr_apply = level_button(
		body, "level.hdr.apply", "Apply", &LEVEL_BUTTON_STYLE, level_hdr_apply_pressed,
	)
	LEVEL.hdr_note = level_label(body, "level.hdr.note", "", &LEVEL_NOTE_STYLE)

	level_label(body, "level.lights.label", "Interior lights", &LEVEL_LABEL_STYLE)
	LEVEL.add_light = level_button(
		body, "level.add_light", "Add point light", &LEVEL_BUTTON_STYLE, level_add_light_pressed,
	)
	level_label(
		body, "level.lights.note",
		"Places at the selected object or the scene centre.", &LEVEL_NOTE_STYLE,
	)
}

@(private)
level_build_post :: proc(parent: u64) {
	body := level_section(parent, .Post, false)

	level_label(body, "level.post.exposure.label", "Exposure mode", &LEVEL_LABEL_STYLE)
	items: [3]Core.UI_Widget_String
	level_combo_items(EXPOSURE_NAMES[:], items[:])
	LEVEL.exposure_combo = level_combo(
		body, "level.post.exposure", &LEVEL_CONTROL_STYLE, items[:],
		i32(LEVEL.live_post.exposure_mode),
	)

	LEVEL.exposure_ev = level_slider_row(
		body, "post.exposure_ev", "Exposure EV (Manual)",
		Core.UI_Slider_Opts{min = -8, max = 20, value = LEVEL.live_post.exposure_ev, step = 0.05},
	)

	level_label(body, "level.post.tonemap.label", "Tonemap", &LEVEL_LABEL_STYLE)
	tonemap_items: [3]Core.UI_Widget_String
	level_combo_items(TONEMAP_NAMES[:], tonemap_items[:])
	LEVEL.tonemap_combo = level_combo(
		body, "level.post.tonemap", &LEVEL_CONTROL_STYLE, tonemap_items[:],
		i32(LEVEL.live_post.tonemap),
	)

	LEVEL.bloom_check = level_check(
		body, "level.post.bloom", "Bloom", &LEVEL_CHECK_STYLE, LEVEL.live_post.bloom,
	)
	LEVEL.bloom_strength = level_slider_row(
		body, "post.bloom_strength", "Bloom strength",
		Core.UI_Slider_Opts{min = 0, max = 4, value = LEVEL.live_post.bloom_strength, step = 0.01},
	)

	level_label(body, "level.post.ao.label", "Ambient occlusion", &LEVEL_LABEL_STYLE)
	ao_items: [3]Core.UI_Widget_String
	level_combo_items(AO_NAMES[:], ao_items[:])
	LEVEL.ao_combo = level_combo(
		body, "level.post.ao", &LEVEL_CONTROL_STYLE, ao_items[:],
		i32(LEVEL.live_post.ao_mode),
	)

	LEVEL.ao_radius = level_slider_row(
		body, "post.ao_radius", "AO radius (m)",
		Core.UI_Slider_Opts{min = 0.01, max = 8, value = LEVEL.live_post.ao_radius, step = 0.01},
	)
	LEVEL.ao_intensity = level_slider_row(
		body, "post.ao_intensity", "AO intensity",
		Core.UI_Slider_Opts{min = 0, max = 4, value = LEVEL.live_post.ao_intensity, step = 0.01},
	)
	LEVEL.ao_power = level_slider_row(
		body, "post.ao_power", "AO power",
		Core.UI_Slider_Opts{min = 0.25, max = 4, value = LEVEL.live_post.ao_power, step = 0.01},
	)
	LEVEL.gtao_slices = level_slider_row(
		body, "post.gtao_slices", "GTAO slices",
		Core.UI_Slider_Opts{min = 1, max = 8, value = f32(LEVEL.live_post.gtao_slices), step = 1},
	)
	LEVEL.gtao_steps = level_slider_row(
		body, "post.gtao_steps", "GTAO steps",
		Core.UI_Slider_Opts{min = 1, max = 12, value = f32(LEVEL.live_post.gtao_steps), step = 1},
	)

	level_label(body, "level.post.aa.label", "Anti-aliasing", &LEVEL_LABEL_STYLE)
	aa_items: [7]Core.UI_Widget_String
	level_combo_items(AA_NAMES[:], aa_items[:])
	LEVEL.aa_combo = level_combo(
		body, "level.post.aa", &LEVEL_CONTROL_STYLE, aa_items[:],
		i32(LEVEL.live_post.aa),
	)

	// CMAA2 controls live in their own box so the whole group can be hidden
	// (and leave the layout flow) when another AA mode is selected.
	LEVEL.cmaa2_box = level_vbox(body, "level.post.cmaa2", &LEVEL_BODY_STYLE)
	cmaa2 := LEVEL.cmaa2_box
	if cmaa2 == 0 do cmaa2 = body

	LEVEL.cmaa2_sharpness_check = level_check(
		cmaa2, "level.post.cmaa2.sharpness", "CMAA2 extra sharpness",
		&LEVEL_CHECK_STYLE, LEVEL.live_post.cmaa2_extra_sharpness,
	)
	LEVEL.cmaa2_geometry_check = level_check(
		cmaa2, "level.post.cmaa2.geometry", "CMAA2 depth edges (silhouettes)",
		&LEVEL_CHECK_STYLE, LEVEL.live_post.cmaa2_geometry_edges,
	)
	LEVEL.cmaa2_edge_threshold = level_slider_row(
		cmaa2, "post.cmaa2.edge_threshold", "CMAA2 edge threshold",
		Core.UI_Slider_Opts{
			min = 0.02,
			max = 0.15,
			value = clamp(LEVEL.live_post.cmaa2_edge_threshold, 0.02, 0.15),
			step = 0.001,
		},
	)
	LEVEL.cmaa2_threshold = level_slider_row(
		cmaa2, "post.cmaa2.depth_threshold", "Depth edge threshold",
		Core.UI_Slider_Opts{
			min = 0.002,
			max = 0.2,
			value = clamp(LEVEL.live_post.cmaa2_geometry_threshold, 0.002, 0.2),
			step = 0.001,
		},
	)
	LEVEL.cmaa2_visible = true
	level_set_cmaa2_visible(LEVEL.live_post.aa == .Cmaa2)

	level_label(body, "level.post.specular.label", "Specular", &LEVEL_LABEL_STYLE)
	LEVEL.specular_check = level_check(
		body, "level.post.specular_aa", "Normal-variance specular AA",
		&LEVEL_CHECK_STYLE, LEVEL.live_gfx.specular_antialiasing,
	)

	level_label(body, "level.post.shadow_quality.label", "Shadow quality", &LEVEL_LABEL_STYLE)
	shadow_items: [4]Core.UI_Widget_String
	level_combo_items(SHADOW_QUALITY_NAMES[:], shadow_items[:])
	LEVEL.shadow_quality = level_combo(
		body, "level.post.shadow_quality", &LEVEL_CONTROL_STYLE, shadow_items[:],
		i32(Core.graphics_settings_shadow_quality(&LEVEL.live_gfx)),
	)
	LEVEL.shadow_angle = level_slider_row(
		body, "post.shadow_angle", "Sun angular size (deg)",
		Core.UI_Slider_Opts{min = 0.05, max = 5, value = clamp(LEVEL.live_gfx.shadow_light_angular_deg, 0.05, 5), step = 0.01},
	)
	LEVEL.shadow_softness = level_slider_row(
		body, "post.shadow_softness", "Shadow softness",
		Core.UI_Slider_Opts{min = 0.1, max = 16, value = clamp(LEVEL.live_gfx.shadow_softness, 0.1, 16), step = 0.05},
	)

	level_label(body, "level.post.terrain_quality.label", "Terrain quality", &LEVEL_LABEL_STYLE)
	terrain_items: [6]Core.UI_Widget_String
	level_combo_items(TERRAIN_QUALITY_NAMES[:], terrain_items[:])
	LEVEL.terrain_quality = level_combo(
		body, "level.post.terrain_quality", &LEVEL_CONTROL_STYLE, terrain_items[:],
		i32(Core.graphics_settings_terrain_quality(&LEVEL.live_gfx)),
	)
	LEVEL.terrain_view = level_slider_row(
		body, "post.terrain_view", "Terrain view distance (m)",
		Core.UI_Slider_Opts{min = 0, max = 8192, value = clamp(LEVEL.live_gfx.terrain_view_distance, 0, 8192), step = 16},
	)
	LEVEL.terrain_lod0_readout = level_label(body, "level.post.terrain_lod0", "", &LEVEL_NOTE_STYLE)

	LEVEL.post_save = level_button(
		body, "level.post.save", "Save to project", &LEVEL_BUTTON_STYLE,
		level_post_save_pressed,
	)
	LEVEL.post_reset = level_button(
		body, "level.post.reset", "Reset to project", &LEVEL_BUTTON_STYLE,
		level_post_reset_pressed,
	)
	LEVEL.post_status = level_label(body, "level.post.status", "", &LEVEL_NOTE_STYLE)
	level_note(body, "Environment mode derives exposure from the HDR.")
}

@(private)
level_build_chunks :: proc(parent: u64) {
	body := level_section(parent, .Chunks, false)
	LEVEL.chunk_info = level_label(body, "level.chunk.info", "", &LEVEL_NOTE_STYLE)
	level_label(body, "level.chunk.size.label", "Chunk size (cells)", &LEVEL_LABEL_STYLE)
	LEVEL.chunk_box = level_text_box(body, "level.chunk.size", "", &LEVEL_CONTROL_STYLE, 16)
	level_label(body, "level.chunk.cell.label", "Cell size (metres)", &LEVEL_LABEL_STYLE)
	LEVEL.cell_box = level_text_box(body, "level.chunk.cell", "", &LEVEL_CONTROL_STYLE, 16)
	LEVEL.cubic_check = level_check(
		body, "level.chunk.cubic", "Cubic chunks", &LEVEL_CHECK_STYLE, false,
	)
	LEVEL.chunk_edge = level_label(body, "level.chunk.edge", "", &LEVEL_NOTE_STYLE)
	LEVEL.chunk_warning = level_label(body, "level.chunk.warning", "", &LEVEL_NOTE_STYLE)
	LEVEL.chunk_apply = level_button(
		body, "level.chunk.apply", LEVEL_CHUNK_APPLY_TEXT, &LEVEL_BUTTON_STYLE,
		level_chunks_apply_pressed,
	)
	LEVEL.chunk_cancel = level_button(
		body, "level.chunk.cancel", "Cancel", &LEVEL_BUTTON_STYLE,
		level_chunks_cancel_pressed,
	)
	level_set_enabled(LEVEL.chunk_cancel, false)
	LEVEL.chunk_bounds = level_check(
		body, "level.chunk.bounds", "Show chunk bounds", &LEVEL_CHECK_STYLE, false,
	)
}

@(private)
level_build_terrain :: proc(parent: u64) {
	body := level_section(parent, .Terrain, false)
	LEVEL.terrain_status = level_label(body, "level.terrain.status", "", &LEVEL_NOTE_STYLE)

	nodegraph := level_button(
		body, "level.terrain.nodegraph", "Edit Terrain Graph...",
		&LEVEL_BUTTON_STYLE, level_terrain_nodegraph_pressed,
	)
	material_graph := level_button(
		body, "level.terrain.material_graph", "Edit Terrain Material Graph...",
		&LEVEL_BUTTON_STYLE, level_terrain_material_graph_pressed,
	)

	LEVEL.terrain_material = level_button(
		body, "level.terrain.material", "Edit Terrain Material...",
		&LEVEL_BUTTON_STYLE, level_terrain_material_pressed,
	)
	LEVEL.terrain_material_clear = level_button(
		body, "level.terrain.material.clear", "Use Prototype Material",
		&LEVEL_BUTTON_STYLE, level_terrain_material_clear_pressed,
	)
	// The assigned material-graph asset. Read-only for now; the model field is
	// what a drag-and-drop drop target will write when that lands.
	level_label(body, "level.terrain.material.label", "Material", &LEVEL_LABEL_STYLE)
	LEVEL.terrain_material_box = level_text_box(
		body, "level.terrain.material.asset", "", &LEVEL_CONTROL_STYLE, 64,
	)

	// A method without a builder stays selectable but generation refuses it.
	level_label(body, "level.terrain.method.label", "Mesh method", &LEVEL_LABEL_STYLE)
	method_items: [LEVEL_TERRAIN_METHOD_COUNT]Core.UI_Widget_String
	for i in 0 ..< LEVEL_TERRAIN_METHOD_COUNT {
		level_combo_item(LEVEL_TERRAIN_METHODS[i].label, i, method_items[:])
	}
	LEVEL.terrain_method = level_combo(
		body, "level.terrain.method", &LEVEL_CONTROL_STYLE, method_items[:], 0,
	)
	LEVEL.terrain_method_last = 0
	LEVEL.terrain_method_note = level_label(
		body, "level.terrain.method.note", "", &LEVEL_NOTE_STYLE,
	)
	LEVEL.terrain_auto_lod = level_check(
		body, "level.terrain.auto_lod", "Auto LOD at distance", &LEVEL_CHECK_STYLE, true,
	)
	level_label(body, "level.terrain.lod.label", "LOD distance (m)", &LEVEL_LABEL_STYLE)
	LEVEL.terrain_lod_box = level_text_box(
		body, "level.terrain.lod", "128", &LEVEL_CONTROL_STYLE, 16,
	)

	level_label(body, "level.terrain.chunks.label", "Chunks per side (square)", &LEVEL_LABEL_STYLE)
	LEVEL.terrain_chunks_box = level_text_box(
		body, "level.terrain.chunks", "8", &LEVEL_CONTROL_STYLE, 16,
	)
	LEVEL.terrain_size_label = level_label(
		body, "level.terrain.size", "", &LEVEL_NOTE_STYLE,
	)
	level_label(body, "level.terrain.cell.label", "Cell size (m)", &LEVEL_LABEL_STYLE)
	LEVEL.terrain_cell_box = level_text_box(
		body, "level.terrain.cell", "1.0", &LEVEL_CONTROL_STYLE, 16,
	)
	level_label(body, "level.terrain.height.label", "Height scale (m)", &LEVEL_LABEL_STYLE)
	LEVEL.terrain_height_box = level_text_box(
		body, "level.terrain.height", "16", &LEVEL_CONTROL_STYLE, 16,
	)
	level_label(body, "level.terrain.curve.label", "Heightmap filter", &LEVEL_LABEL_STYLE)
	curve_items: [3]Core.UI_Widget_String
	level_combo_item("Linear", 0, curve_items[:])
	level_combo_item("Smooth", 1, curve_items[:])
	level_combo_item("Cubic (bicubic)", 2, curve_items[:])
	LEVEL.terrain_curve_combo = level_combo(
		body, "level.terrain.curve", &LEVEL_CONTROL_STYLE, curve_items[:], 0,
	)
	LEVEL.terrain_heightmap = level_button(
		body, "level.terrain.heightmap", "Generate from Heightmap...",
		&LEVEL_BUTTON_STYLE, level_heightmap_browse_pressed,
	)
	LEVEL.terrain_shelved[0] = level_button(
		body, "level.terrain.runtime", "Generate at Runtime",
		&LEVEL_BUTTON_STYLE, level_shelved_pressed,
	)
	level_note(body, "Runtime generation is not implemented yet.")

	LEVEL.terrain_live = {
		LEVEL.terrain_chunks_box,
		LEVEL.terrain_cell_box,
		LEVEL.terrain_height_box,
		LEVEL.terrain_curve_combo,
		LEVEL.terrain_heightmap,
		nodegraph,
		material_graph,
		LEVEL.terrain_material,
		LEVEL.terrain_method,
		LEVEL.terrain_auto_lod,
		LEVEL.terrain_lod_box,
	}
	for id in LEVEL.terrain_shelved do level_set_enabled(id, false)
}

@(private)
level_build_splat :: proc(parent: u64) {
	body := level_section(parent, .Splat, false)
	LEVEL.splat_status = level_label(body, "level.splat.status", "", &LEVEL_NOTE_STYLE)
	LEVEL.splat_status_key = ~u64(0)
	LEVEL.splat_status_layer = -2

	level_label(body, "level.splat.layer.label", "Layer", &LEVEL_LABEL_STYLE)
	items: [LEVEL_SPLAT_CHANNELS]Core.UI_Widget_String
	for i in 0 ..< LEVEL_SPLAT_CHANNELS {
		level_combo_item(fmt.tprintf("Layer %d (%s)", i + 1, LEVEL_SPLAT_CHANNEL_NAMES[i]), i, items[:])
	}
	LEVEL.splat_layer = level_combo(
		body, "level.splat.layer", &LEVEL_CONTROL_STYLE, items[:], 0,
	)

	LEVEL.splat_radius = level_slider_row(body, "splat.radius", "Radius (m)", {1, 64, 12, 0.5})
	LEVEL.splat_strength = level_slider_row(body, "splat.strength", "Strength", {0.05, 1, 0.5, 0.05})
	LEVEL.splat_falloff = level_slider_row(body, "splat.falloff", "Falloff", {0, 1, 0.6, 0.05})

	LEVEL.splat_fill = level_button(
		body, "level.splat.fill", "Fill Layer", &LEVEL_BUTTON_STYLE,
		level_splat_fill_pressed,
	)
	LEVEL.splat_reset = level_button(
		body, "level.splat.reset", "Reset to Layer 1", &LEVEL_BUTTON_STYLE,
		level_splat_reset_pressed,
	)

	LEVEL.splat_tools = {
		LEVEL.splat_layer,
		LEVEL.splat_radius.slider,
		LEVEL.splat_strength.slider,
		LEVEL.splat_falloff.slider,
		LEVEL.splat_fill,
		LEVEL.splat_reset,
	}
	level_note(body, "Left-drag over the terrain to paint the active layer.")
}

@(private)
level_build_sculpting :: proc(parent: u64) {
	body := level_section(parent, .Sculpting, false)
	LEVEL.sculpt_status = level_label(body, "level.sculpt.status", "", &LEVEL_NOTE_STYLE)

	level_label(body, "level.sculpt.tool.label", "Brush", &LEVEL_LABEL_STYLE)
	items: [LEVEL_SCULPT_TOOL_COUNT]Core.UI_Widget_String
	level_combo_items(LEVEL_SCULPT_TOOL_NAMES[:], items[:])
	LEVEL.sculpt_tool = level_combo(
		body, "level.sculpt.tool", &LEVEL_CONTROL_STYLE, items[:], 0,
	)

	LEVEL.sculpt_radius = level_slider_row(body, "sculpt.radius", "Radius (m)", {1, 64, 8, 0.5})
	LEVEL.sculpt_strength = level_slider_row(body, "sculpt.strength", "Strength", {0.05, 1, 0.5, 0.05})
	LEVEL.sculpt_falloff = level_slider_row(body, "sculpt.falloff", "Falloff", {0, 1, 0.6, 0.05})

	LEVEL.sculpt_tools = {
		LEVEL.sculpt_tool,
		LEVEL.sculpt_radius.slider,
		LEVEL.sculpt_strength.slider,
		LEVEL.sculpt_falloff.slider,
	}
	level_note(body, "Left-drag over the terrain to sculpt.")
}

@(private)
level_build_geometry :: proc(parent: u64) {
	body := level_section(parent, .Geometry, false)
	LEVEL.geometry_status = level_label(body, "level.geometry.status", "", &LEVEL_NOTE_STYLE)
	level_label(body, "level.geometry.type.label", "Type", &LEVEL_LABEL_STYLE)

	items: [LEVEL_BRUSH_TYPE_COUNT]Core.UI_Widget_String
	for i in 0 ..< LEVEL_BRUSH_TYPE_COUNT {
		level_combo_item(LEVEL_BRUSH_TYPES[i].label, i, items[:])
	}
	LEVEL.geometry_combo = level_combo(
		body, "level.geometry.type", &LEVEL_CONTROL_STYLE, items[:], 0,
	)
	LEVEL.geometry_tools[0] = LEVEL.geometry_combo
	LEVEL.geometry_tools[1] = level_button(
		body, "level.geometry.add", "Add Brush", &LEVEL_BUTTON_STYLE,
		level_geometry_add_pressed,
	)

	// Tool-local details for the brush selected in the Scene Hierarchy tab.
	LEVEL.brush_detail_status = level_label(
		body, "level.brush.details", "", &LEVEL_NOTE_STYLE,
	)
	LEVEL.brush_delete = level_button(
		body, "level.brush.delete", "Delete Brush", &LEVEL_BUTTON_STYLE,
		level_brush_delete_pressed,
	)
	level_set_visible(LEVEL.brush_detail_status, false)
	level_set_visible(LEVEL.brush_delete, false)
}

level_step :: proc(_: rawptr) {
	if !EXT.built do return

	// The document and the viewport preview follow the level even while the
	// panel is toggled off, so they refresh before the visibility gate.
	if level_doc_refresh() do level_modes_gate()
	// Terrain is a MapDB node: create it once a map is open and mirror the
	// node's transform onto the heightfield before anything reads the surface.
	level_terrain_entity_ensure(&LEVEL_DOC_VALUE.terrain)
	level_terrain_entity_sync(&LEVEL_DOC_VALUE.terrain)
	level_hierarchy_step()
	level_modes_step()
	level_graph_step()
	level_material_graph_step()
	level_splat_step()
	level_sculpt_step()
	level_sync_overlay()

	visible := level_visible()
	if visible != LEVEL.visible {
		LEVEL.visible = visible
		// Another surface may have moved the post chain or the project file while
		// this panel was hidden; re-read instead of pushing a stale copy.
		if visible {
			level_load_project_fields()
			level_load_post()
			level_refresh_chunk_info()
		}
	}
	if !visible do return

	if version := level_doc_version(); version != LEVEL.chunk_info_version {
		LEVEL.chunk_info_version = version
		level_refresh_chunk_info()
	}

	level_sync_content_width()
	level_sync_hdr()
	level_sync_post()
	level_sync_gfx()
	level_sync_chunk_bounds()
	level_sync_terrain_size()
	level_sync_terrain_material_box()
	level_sync_layer_status()
	level_sync_brush_details()
	level_sync_sculpt()
	level_sync_splat_status()
	level_sync_terrain_method()
	level_refresh_live_source()

	// The loaded map can change while the panel is open; the root walk is
	// O(entities), so poll it on a tick instead of every frame.
	if LEVEL.chunk_info_tick <= 0 {
		level_refresh_chunk_info()
		LEVEL.chunk_info_tick = 15
	} else {
		LEVEL.chunk_info_tick -= 1
	}
}

@(private)
level_visible :: proc() -> bool {
	w := level_widgets()
	if w == nil || w.get_visible == nil || EXT.panel == 0 do return true
	return w.get_visible(w.instance, EXT.ui_ctx, EXT.panel)
}

// level_sync_content_width pins the content column to the scroll viewport. A
// manual width wins over the column's text-derived minimum so long notes
// ellipsise inside the dock cell.
@(private)
level_sync_content_width :: proc() {
	if rect, ok := level_rect(LEVEL.scroll); ok {
		width := rect[2] - 16
		if width > 40 && abs(width - LEVEL.last_content_w) > 1 {
			level_set_manual_size(LEVEL.column, width, 0)
			LEVEL.last_content_w = width
		}
	}
}

@(private)
level_sync_terrain_method :: proc() {
	if LEVEL.terrain_method == 0 do return
	index := level_get_selected(LEVEL.terrain_method)
	if index == LEVEL.terrain_method_last do return
	LEVEL.terrain_method_last = index
	if index < 0 || int(index) >= LEVEL_TERRAIN_METHOD_COUNT do return
	desc := LEVEL_TERRAIN_METHODS[int(index)]
	text := desc.description
	if !desc.implemented do text = fmt.tprintf("%s Not implemented yet.", desc.description)
	level_set_text(LEVEL.terrain_method_note, text)
}

@(private)
level_sync_layer_status :: proc() {
	if LEVEL.terrain_status != 0 {
		terrain := &LEVEL_DOC_VALUE.terrain
		key := u64(0)
		if terrain.cells > 0 {
			key = u64(terrain.cells) << 32 | u64(transmute(u32)terrain.cell_size)
			if len(terrain.material) > 0 {
				// Mix the path into the key so a new material refreshes the line.
				for c in terrain.material {
					key = (key ~ u64(c)) * 0x100_0000_01B3
				}
			}
		}
		if key != LEVEL.terrain_status_key {
			LEVEL.terrain_status_key = key
			// The prototype is the resting state, so the button stays enabled.
			level_set_enabled(LEVEL.terrain_material_clear, true)
			text := "Terrain: none"
			if terrain.cells > 0 {
				material := "prototype"
				if len(terrain.material) > 0 {
					material = filepath.base(terrain.material)
				}
				name := filepath.base(terrain.source)
				if len(terrain.source) > 0 {
					text = fmt.tprintf(
						"Terrain: %d x %d, %.2f m cells, %.0f m tall (%s, %s)",
						terrain.cells, terrain.cells, terrain.cell_size,
						terrain.height_scale, name, material,
					)
				} else {
					text = fmt.tprintf(
						"Terrain: %d x %d, %.2f m cells, %.0f m tall (%s)",
						terrain.cells, terrain.cells, terrain.cell_size,
						terrain.height_scale, material,
					)
				}
			}
			level_set_text(LEVEL.terrain_status, text)
		}
	}

	if LEVEL.geometry_status != 0 {
		count := len(LEVEL_DOC_VALUE.surface.brushes)
		if count != LEVEL.geometry_status_key {
			LEVEL.geometry_status_key = count
			text := "Brushes: none"
			if count > 0 do text = fmt.tprintf("Brushes: %d", count)
			level_set_text(LEVEL.geometry_status, text)
		}
	}
}

// level_sync_brush_details mirrors the hull selected in the Scene Hierarchy tab
// into the Level Tools panel. A missing brush (deleted or undone) hides the
// details and forgets the id.
@(private)
level_sync_brush_details :: proc() {
	if LEVEL.brush_detail_status == 0 do return
	index := level_brush_index_by_id(LEVEL.selected_brush_id)
	has := index >= 0
	level_set_visible(LEVEL.brush_detail_status, has)
	if LEVEL.brush_delete != 0 do level_set_visible(LEVEL.brush_delete, has)
	if !has {
		LEVEL.selected_brush_id = Core.LEVEL_OBJECT_ID_INVALID
		return
	}
	brush := &LEVEL_DOC_VALUE.surface.brushes[index]
	level_set_text(
		LEVEL.brush_detail_status,
		fmt.tprintf(
			"Brush #%v: %s at (%.2f, %.2f, %.2f)",
			u64(brush.id), level_brush_kind_name(brush.kind),
			brush.position.x, brush.position.y, brush.position.z,
		),
	)
}

@(private)
level_brush_delete_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	index := level_brush_index_by_id(LEVEL.selected_brush_id)
	if index < 0 do return
	_ = level_undo_push_brush_remove(index)
	_ = level_brush_remove(&LEVEL_DOC_VALUE.surface, index, EXT.allocator)
	LEVEL.selected_brush_id = Core.LEVEL_OBJECT_ID_INVALID
	LEVEL.hierarchy_selected = -1
	level_tree_set_selected(LEVEL.hierarchy_tree, -1)
	LEVEL.geometry_status_key = -1
	level_log(
		fmt.tprintf(
			"geometry: deleted brush (%d brushes)\n",
			len(LEVEL_DOC_VALUE.surface.brushes),
		),
		true,
	)
}

// level_viewport_shown reports whether the Viewport tab is the active tab of
// the viewport cell. A graph editor covering the cell must suppress the world
// overlays, or its panels let the wireframes and terrain show through.
@(private)
level_viewport_shown :: proc() -> bool {
	ep := EXT.ep
	if ep == nil || ep.viewport_active == nil do return true
	return ep.viewport_active(ep.instance)
}

// level_apply_scene_clip tells the renderer which sub-rect of the window may
// receive world-space overlays, so they cannot bleed over the docked panels.
@(private)
level_apply_scene_clip :: proc(renderer: ^Core.Renderer_Service_ABI) {
	if renderer.set_scene_clip == nil do return
	ptr := level_pointer()
	rect, ok := level_viewport_rect()
	if !ok || ptr.width <= 1 || ptr.height <= 1 {
		renderer.set_scene_clip({0, 0, 1, 1})
		return
	}
	renderer.set_scene_clip({
		rect[0] / ptr.width,
		rect[1] / ptr.height,
		rect[2] / ptr.width,
		rect[3] / ptr.height,
	})
}

@(private)
level_clear_overlay_lines :: proc(renderer: ^Core.Renderer_Service_ABI) {
	if LEVEL.overlay_active && renderer.overlay_lines_clear != nil {
		renderer.overlay_lines_clear()
		LEVEL.overlay_active = false
	}
}

@(private)
level_clear_overlays :: proc(renderer: ^Core.Renderer_Service_ABI) {
	level_clear_overlay_lines(renderer)
	if LEVEL.mesh_active && renderer.terrain_mesh_clear != nil {
		renderer.terrain_mesh_clear()
		LEVEL.mesh_active = false
	}
	if LEVEL.brush_mesh_active && renderer.overlay_layer_mesh_clear != nil {
		renderer.overlay_layer_mesh_clear(1)
		LEVEL.brush_mesh_active = false
	}
}

@(private)
level_free_brush_wire :: proc() {
	delete(LEVEL.brush_wire_vertices)
	delete(LEVEL.brush_wire_edges)
	LEVEL.brush_wire_vertices = nil
	LEVEL.brush_wire_edges = nil
	LEVEL.brush_wire_revision = ~u64(0)
	LEVEL_BRUSH_MESH_COUNT = 0
	LEVEL.brush_mesh_active = false
	LEVEL.brush_mesh_revision = ~u64(0)
}

// level_rebuild_brush_wire caches each brush's world-space edges. Deriving
// topology is too costly to repeat every frame, so it reruns only when the
// authoring revision changes.
@(private)
level_rebuild_brush_wire :: proc() {
	if LEVEL.brush_wire_vertices == nil {
		LEVEL.brush_wire_vertices = make([dynamic][3]f32, 0, 256, EXT.allocator)
		LEVEL.brush_wire_edges = make([dynamic][2]u32, 0, 256, EXT.allocator)
	}
	clear(&LEVEL.brush_wire_vertices)
	clear(&LEVEL.brush_wire_edges)

	LEVEL_BRUSH_MESH_COUNT = 0
	brush_color := [4]f32{0.85, 0.58, 0.22, 1.0}
	for &brush in LEVEL_DOC_VALUE.surface.brushes {
		topology, error := level_brush_topology(&brush, EXT.allocator)
		if error != .None {
			level_brush_topology_free(&topology)
			continue
		}
		base := u32(len(LEVEL.brush_wire_vertices))
		for vertex in topology.vertices do append(&LEVEL.brush_wire_vertices, vertex)
		for edge in topology.edges {
			append(&LEVEL.brush_wire_edges, [2]u32{base + edge[0], base + edge[1]})
		}
		// Fan-triangulate each face for the solid preview.
		for face in topology.faces {
			if face.count < 3 || face.first < 0 do continue
			if int(face.first) + face.count > len(topology.indices) do continue
			first := topology.indices[face.first]
			for k in 1 ..< face.count - 1 {
				if LEVEL_BRUSH_MESH_COUNT + 3 > LEVEL_BRUSH_MESH_CAP do break
				for index in ([3]u32{first, topology.indices[face.first + k], topology.indices[face.first + k + 1]}) {
					p := topology.vertices[index]
					LEVEL_BRUSH_MESH_VERTS[LEVEL_BRUSH_MESH_COUNT] = {
						position = {p[0], p[1], p[2]},
						color    = brush_color,
					}
					LEVEL_BRUSH_MESH_COUNT += 1
				}
			}
		}
		level_brush_topology_free(&topology)
	}
	LEVEL.brush_wire_revision = LEVEL_AUTHORING_REVISION
}

// level_sync_overlay pushes world-space debug lines into the renderer's overlay.
// The overlay is rebuilt only while a pass is on and cleared once when everything
// is off or the layers go away.
@(private)
level_sync_overlay :: proc() {
	renderer := EXT.renderer
	if renderer == nil do return

	if !level_viewport_shown() {
		level_clear_overlays(renderer)
		return
	}
	level_apply_scene_clip(renderer)

	debug_view: Core.Debug_View = .Off
	if renderer.get_debug_view != nil do debug_view = renderer.get_debug_view()

	show_chunks := LEVEL.chunk_wires == 0 || level_get_checked(LEVEL.chunk_wires)

	terrain := &LEVEL_DOC_VALUE.terrain
	surface := &LEVEL_DOC_VALUE.surface
	has_terrain := terrain.cells > 0 && terrain.heights != nil
	has_brushes := len(surface.brushes) > 0
	// The brush wireframe and sculpt/paint rings are always part of the layer
	// preview; the terrain grid is a debug wireframe and only joins in the
	// renderer's Wireframe view.
	layer_pass := has_terrain || has_brushes || LEVEL.sculpt_hit

	// The solid terrain surface stays visible whenever terrain exists, whatever
	// the debug line overlays are doing.
	level_sync_terrain_mesh(renderer, has_terrain)
	level_sync_brush_mesh(renderer, has_brushes)

	if !show_chunks && !layer_pass {
		level_clear_overlay_lines(renderer)
		return
	}
	if renderer.overlay_lines_set == nil do return

	count := 0
	brush_color := [4]f32{1.8, 1.0, 0.35, 1.0}

	if show_chunks do level_overlay_chunk_grid(&count, terrain, has_terrain)

	// In the Wireframe view the runtime terrain wireframe already draws the
	// mesh's actual (frustum + Hi-Z culled) chunk set. Only fall back to the
	// editor's full-footprint grid when the runtime mesh is not the one drawing
	// the heightfield, or the grid would paint over occlusion-culled chunks and
	// hide the cull shape the view is meant to show.
	if layer_pass && has_terrain && debug_view == .Wireframe && !LEVEL.mesh_active {
		level_overlay_terrain_grid(&count, terrain)
	}

	if layer_pass && has_brushes {
		if LEVEL.brush_wire_revision != LEVEL_AUTHORING_REVISION do level_rebuild_brush_wire()
		for edge in LEVEL.brush_wire_edges {
			level_overlay_line(
				&count,
				LEVEL.brush_wire_vertices[edge[0]],
				LEVEL.brush_wire_vertices[edge[1]],
				brush_color,
			)
		}
	}

	if layer_pass && LEVEL.sculpt_hit && LEVEL_MODES.active == .Sculpt {
		level_overlay_brush_ring(&count, terrain)
	}

	if layer_pass && LEVEL.splat_hit && LEVEL_MODES.active == .Splat {
		radius := level_get_slider(LEVEL.splat_radius.slider)
		level_overlay_brush_ring_at(
			&count, terrain, LEVEL.splat_point, radius, {0.4, 1.6, 2.2, 1.0},
		)
	}

	if count == 0 {
		if LEVEL.overlay_active && renderer.overlay_lines_clear != nil {
			renderer.overlay_lines_clear()
			LEVEL.overlay_active = false
		}
		return
	}
	renderer.overlay_lines_set(&LEVEL_OVERLAY_VERTS[0], u32(count))
	LEVEL.overlay_active = true
}

// level_sync_terrain_mesh rebuilds the indexed mega mesh only when the document
// or the terrain revision changed. Per-frame LOD selection lives in the
// renderer, so moving the camera no longer rebuilds anything.
@(private)
level_sync_terrain_mesh :: proc(renderer: ^Core.Renderer_Service_ABI, wanted: bool) {
	if !wanted {
		if LEVEL.mesh_active && renderer.terrain_mesh_clear != nil {
			renderer.terrain_mesh_clear()
			LEVEL.mesh_active = false
		}
		return
	}
	terrain := &LEVEL_DOC_VALUE.terrain

	if LEVEL.mesh_active &&
	   LEVEL.mesh_version == LEVEL_DOC_VALUE.version &&
	   LEVEL.mesh_revision == terrain.revision {
		return
	}
	if renderer.terrain_mesh_set == nil do return

	// Feed the dedicated terrain surface pipeline the authored material: the
	// base colour and the prototype world-aligned grid. This is the same value
	// set a future graph-compiled material would replace.
	if renderer.set_terrain_material != nil {
		base := terrain.base_color
		if base[3] <= 0 do base = LEVEL_TERRAIN_PROTOTYPE_BASE
		renderer.set_terrain_material(
			{base[0], base[1], base[2]}, LEVEL_TERRAIN_PROTOTYPE_GRID_M, 0.35,
		)
	}
	// No graph is bound, so the surface must use the prototype shader even if a
	// graph material was applied earlier in the session. An unsaved graph has no
	// asset path, so it leaves material_graph empty: keep the generated surface
	// while the editor still owns an applied material.
	if len(terrain.material_graph) == 0 && !LEVEL_MATERIAL.applied &&
	   renderer.terrain_use_prototype != nil {
		renderer.terrain_use_prototype()
	}

	vcount, icount, ccount := level_build_terrain_mesh(terrain)
	if ccount == 0 || icount == 0 {
		if LEVEL.mesh_active && renderer.terrain_mesh_clear != nil {
			renderer.terrain_mesh_clear()
			LEVEL.mesh_active = false
		}
		return
	}
	desc := Core.Terrain_Mesh_Desc {
		vertices     = &LEVEL_TERRAIN_MESH_VERTS[0],
		vertex_count = u32(vcount),
		indices      = &LEVEL_TERRAIN_MESH_INDICES[0],
		index_count  = u32(icount),
		chunks       = &LEVEL_TERRAIN_MESH_CHUNKS[0],
		chunk_count  = u32(ccount),
		origin       = terrain.origin,
		chunk_edge   = f32(LEVEL_TERRAIN_TILE_CELLS) * terrain.cell_size,
		lod_distance = terrain.lod_distance,
		auto_lod     = terrain.auto_lod,
	}
	if !renderer.terrain_mesh_set(&desc) {
		if LEVEL.mesh_active && renderer.terrain_mesh_clear != nil {
			renderer.terrain_mesh_clear()
			LEVEL.mesh_active = false
		}
		return
	}
	LEVEL.mesh_version = LEVEL_DOC_VALUE.version
	LEVEL.mesh_revision = terrain.revision
	LEVEL.mesh_active = true
}

// level_sync_brush_mesh publishes the solid brush preview on mesh layer 1. The
// triangles are rebuilt with the wireframe cache, so a no-op frame only checks
// the cached revision.
@(private)
level_sync_brush_mesh :: proc(renderer: ^Core.Renderer_Service_ABI, wanted: bool) {
	if !wanted || LEVEL_BRUSH_MESH_COUNT < 3 {
		if LEVEL.brush_mesh_active && renderer.overlay_layer_mesh_clear != nil {
			renderer.overlay_layer_mesh_clear(1)
			LEVEL.brush_mesh_active = false
		}
		return
	}
	if renderer.overlay_layer_mesh_set == nil do return
	if LEVEL.brush_mesh_active && LEVEL.brush_mesh_revision == LEVEL.brush_wire_revision do return
	renderer.overlay_layer_mesh_set(1, &LEVEL_BRUSH_MESH_VERTS[0], u32(LEVEL_BRUSH_MESH_COUNT))
	LEVEL.brush_mesh_revision = LEVEL.brush_wire_revision
	LEVEL.brush_mesh_active = true
}

// level_terrain_normal returns the world-space normal of a heightfield corner.
// The surface pipeline lights from it and the material IR's Normal / Terrain
// Slope inputs read it, so the mesh carries no separate normal attribute.
@(private)
level_terrain_normal :: proc(terrain: ^LEVEL_TERRAIN, i, j: int) -> [3]f32 {
	cells := int(terrain.cells)
	stride := cells + 1
	xm := max(i - 1, 0)
	xp := min(i + 1, cells)
	zm := max(j - 1, 0)
	zp := min(j + 1, cells)

	hl := terrain.heights[j * stride + xm]
	hr := terrain.heights[j * stride + xp]
	hd := terrain.heights[zm * stride + i]
	hu := terrain.heights[zp * stride + i]
	dx := f32(xp - xm) * terrain.cell_size
	dz := f32(zp - zm) * terrain.cell_size

	n: [3]f32 = {0, 1, 0}
	if dx > 1e-6 do n.x = (hl - hr) / dx
	if dz > 1e-6 do n.z = (hd - hu) / dz
	l := math.sqrt(n.x * n.x + n.y * n.y + n.z * n.z)
	if l > 1e-6 {
		n.x /= l
		n.y /= l
		n.z /= l
	}

	return n
}

@(private)
LEVEL_Terrain_Mesh_Build :: struct {
	vertex_count: int,
	index_count:  int,
	chunk_count:  int,
}

@(private)
level_terrain_mesh_push_vertex :: proc(build: ^LEVEL_Terrain_Mesh_Build, p: [3]f32, n: [3]f32) -> (index: u32, ok: bool) {
	if build.vertex_count >= LEVEL_TERRAIN_MESH_CAP do return 0, false
	LEVEL_TERRAIN_MESH_VERTS[build.vertex_count] = Core.Overlay_Line_Vertex {
		position = p,
		color    = {n.x, n.y, n.z, 1},
	}
	index = u32(build.vertex_count)
	build.vertex_count += 1
	return index, true
}

@(private)
level_terrain_mesh_push_tri :: proc(build: ^LEVEL_Terrain_Mesh_Build, a, b, c: u32) -> bool {
	if build.index_count + 3 > LEVEL_TERRAIN_INDEX_CAP do return false
	LEVEL_TERRAIN_MESH_INDICES[build.index_count + 0] = a
	LEVEL_TERRAIN_MESH_INDICES[build.index_count + 1] = b
	LEVEL_TERRAIN_MESH_INDICES[build.index_count + 2] = c
	build.index_count += 3
	return true
}

// level_terrain_mesh_estimate returns an upper bound on the vertex/index cost of
// one tile LOD. `fine` is the shared border step; a coarse LOD keeps its whole
// perimeter at `fine` so adjacent tiles meet without a skirt.
@(private)
level_terrain_mesh_estimate :: proc(x0, x1, z0, z1, step, fine: int) -> (verts, indices: int) {
	nx := max(x1 - x0, 1)
	nz := max(z1 - z0, 1)
	f := max(1, min(fine, nx, nz))
	c := max(min(step, min(nx, nz)), f)
	if c <= f {
		seg_x := max(1, (nx + c - 1) / c)
		seg_z := max(1, (nz + c - 1) / c)
		return (seg_x + 1) * (seg_z + 1), seg_x * seg_z * 6
	}
	ex := max(nx / f, 1)
	ez := max(nz / f, 1)
	ring := 2 * ex + 2 * ez
	sx := max(1, (nx + c - 1) / c)
	sz := max(1, (nz + c - 1) / c)
	if sx <= 1 || sz <= 1 {
		return ring + 1, ring * 3
	}
	verts = ring + (sx - 1) * (sz - 1)
	kmax := (c + f - 1) / f
	tris := 0
	if sx >= 2 && sz >= 2 {
		tris += 2 * (sx - 2) * (sz - 2)
	}
	// The bottom and top bands span the full width; the left and right bands
	// cover the middle rows only, so the four corner blocks are covered once.
	tris += 2 * sx * (kmax + 1)
	if sz > 2 {
		tris += 2 * (sz - 2) * (kmax + 1)
	}
	indices = tris * 3
	return
}

@(private)
level_terrain_mesh_push_grid_vertex :: proc(
	build: ^LEVEL_Terrain_Mesh_Build,
	terrain: ^LEVEL_TERRAIN,
	gi, gj: int,
) -> (u32, bool) {
	stride := int(terrain.cells) + 1
	h := terrain.heights[gj * stride + gi]
	p := [3]f32{
		terrain.origin.x + f32(gi) * terrain.cell_size,
		h,
		terrain.origin.z + f32(gj) * terrain.cell_size,
	}
	n := level_terrain_normal(terrain, gi, gj)
	return level_terrain_mesh_push_vertex(build, p, n)
}

// level_terrain_tile_coarse_index maps a coarse-grid corner to its vertex. The
// tile border is the fine ring, so corners on the border read the ring and the
// strictly interior corners read the coarse grid.
@(private)
level_terrain_tile_coarse_index :: proc(
	i, j, sx, sz: int,
	xf, zf: ^[LEVEL_TERRAIN_TILE_CELLS + 2]int,
	ring: ^[LEVEL_TERRAIN_TILE_CELLS + 2][LEVEL_TERRAIN_TILE_CELLS + 2]i32,
	coarse: ^[LEVEL_TERRAIN_TILE_CELLS + 2][LEVEL_TERRAIN_TILE_CELLS + 2]i32,
) -> u32 {
	if i == 0 || i == sx || j == 0 || j == sz {
		return u32(ring[xf[i]][zf[j]])
	}
	return u32(coarse[i][j])
}

// level_terrain_mesh_build_grid emits a regular indexed grid at `step`.
@(private)
level_terrain_mesh_build_grid :: proc(
	build: ^LEVEL_Terrain_Mesh_Build,
	terrain: ^LEVEL_TERRAIN,
	x0, x1, z0, z1, step: int,
) -> bool {
	seg_x := max(1, (x1 - x0 + step - 1) / step)
	seg_z := max(1, (z1 - z0 + step - 1) / step)
	xb: [LEVEL_TERRAIN_TILE_CELLS + 2]int
	zb: [LEVEL_TERRAIN_TILE_CELLS + 2]int
	for k in 0 ..= seg_x do xb[k] = x0 + min(k * step, x1 - x0)
	for k in 0 ..= seg_z do zb[k] = z0 + min(k * step, z1 - z0)

	base := build.vertex_count
	for j in 0 ..= seg_z {
		gj := zb[j]
		for i in 0 ..= seg_x {
			gi := xb[i]
			if _, ok := level_terrain_mesh_push_grid_vertex(build, terrain, gi, gj); !ok do return false
		}
	}
	cols := seg_x + 1
	for j in 0 ..< seg_z {
		for i in 0 ..< seg_x {
			v00 := u32(base + j * cols + i)
			v10 := v00 + 1
			v01 := v00 + u32(cols)
			v11 := v01 + 1
			if !level_terrain_mesh_push_tri(build, v00, v10, v11) do return false
			if !level_terrain_mesh_push_tri(build, v00, v11, v01) do return false
		}
	}
	return true
}

// level_terrain_mesh_build_stitched emits a coarse LOD whose perimeter is the
// shared fine ring. The coarse interior is joined to the ring by flat transition
// bands, so the tile meets every neighbour exactly without a skirt.
@(private)
level_terrain_mesh_build_stitched :: proc(
	build: ^LEVEL_Terrain_Mesh_Build,
	terrain: ^LEVEL_TERRAIN,
	x0, x1, z0, z1, fine, coarse: int,
) -> bool {
	nx := max(x1 - x0, 1)
	nz := max(z1 - z0, 1)
	f := max(1, min(fine, nx, nz))
	c := max(min(coarse, min(nx, nz)), f)
	ex := max(nx / f, 1)
	ez := max(nz / f, 1)
	sx := max(1, (nx + c - 1) / c)
	sz := max(1, (nz + c - 1) / c)

	// The border is the fine ring: positions at `f` cells, heights from the
	// heightfield, so both sides of a shared edge build the same vertices.
	ring_idx: [LEVEL_TERRAIN_TILE_CELLS + 2][LEVEL_TERRAIN_TILE_CELLS + 2]i32
	coarse_idx: [LEVEL_TERRAIN_TILE_CELLS + 2][LEVEL_TERRAIN_TILE_CELLS + 2]i32
	for i in 0 ..< LEVEL_TERRAIN_TILE_CELLS + 2 {
		for j in 0 ..< LEVEL_TERRAIN_TILE_CELLS + 2 {
			ring_idx[i][j] = -1
			coarse_idx[i][j] = -1
		}
	}

	loop: [4 * (LEVEL_TERRAIN_TILE_CELLS + 1)]u32
	loop_count := 0

	// Bottom edge, then right, top and left; corners are emitted once.
	for fx in 0 ..= ex {
		gi := x0 + min(fx * f, nx)
		idx, ok := level_terrain_mesh_push_grid_vertex(build, terrain, gi, z0)
		if !ok do return false
		ring_idx[fx][0] = i32(idx)
		loop[loop_count] = idx
		loop_count += 1
	}
	for fz in 1 ..= ez {
		gj := z0 + min(fz * f, nz)
		idx, ok := level_terrain_mesh_push_grid_vertex(build, terrain, x1, gj)
		if !ok do return false
		ring_idx[ex][fz] = i32(idx)
		loop[loop_count] = idx
		loop_count += 1
	}
	for fx := ex - 1; fx >= 0; fx -= 1 {
		gi := x0 + min(fx * f, nx)
		idx, ok := level_terrain_mesh_push_grid_vertex(build, terrain, gi, z1)
		if !ok do return false
		ring_idx[fx][ez] = i32(idx)
		loop[loop_count] = idx
		loop_count += 1
	}
	for fz := ez - 1; fz >= 1; fz -= 1 {
		gj := z0 + min(fz * f, nz)
		idx, ok := level_terrain_mesh_push_grid_vertex(build, terrain, x0, gj)
		if !ok do return false
		ring_idx[0][fz] = i32(idx)
		loop[loop_count] = idx
		loop_count += 1
	}

	// A tile with no interior coarse vertex (coarse >= tile size) is a single
	// fan from the centre to the fine ring.
	if sx <= 1 || sz <= 1 {
		center, ok := level_terrain_mesh_push_grid_vertex(build, terrain, x0 + nx / 2, z0 + nz / 2)
		if !ok do return false
		for i in 0 ..< loop_count {
			a := loop[i]
			b := loop[(i + 1) % loop_count]
			if !level_terrain_mesh_push_tri(build, center, a, b) do return false
		}
		return true
	}

	xf: [LEVEL_TERRAIN_TILE_CELLS + 2]int
	zf: [LEVEL_TERRAIN_TILE_CELLS + 2]int
	for i in 0 ..= sx do xf[i] = min(i * c, nx) / f
	for j in 0 ..= sz do zf[j] = min(j * c, nz) / f

	for i in 1 ..< sx {
		for j in 1 ..< sz {
			gi := x0 + min(i * c, nx)
			gj := z0 + min(j * c, nz)
			idx, ok := level_terrain_mesh_push_grid_vertex(build, terrain, gi, gj)
			if !ok do return false
			coarse_idx[i][j] = i32(idx)
		}
	}

	// Strictly interior coarse cells.
	interior_x := sx - 1
	interior_z := sz - 1
	for i in 1 ..< interior_x {
		for j in 1 ..< interior_z {
			v00 := level_terrain_tile_coarse_index(i, j, sx, sz, &xf, &zf, &ring_idx, &coarse_idx)
			v10 := level_terrain_tile_coarse_index(i + 1, j, sx, sz, &xf, &zf, &ring_idx, &coarse_idx)
			v11 := level_terrain_tile_coarse_index(i + 1, j + 1, sx, sz, &xf, &zf, &ring_idx, &coarse_idx)
			v01 := level_terrain_tile_coarse_index(i, j + 1, sx, sz, &xf, &zf, &ring_idx, &coarse_idx)
			if !level_terrain_mesh_push_tri(build, v00, v10, v11) do return false
			if !level_terrain_mesh_push_tri(build, v00, v11, v01) do return false
		}
	}

	// Bottom band: full width, from the fine border to the first coarse row.
	for i in 0 ..< sx {
		a := level_terrain_tile_coarse_index(i, 1, sx, sz, &xf, &zf, &ring_idx, &coarse_idx)
		b := level_terrain_tile_coarse_index(i + 1, 1, sx, sz, &xf, &zf, &ring_idx, &coarse_idx)
		for t in 0 ..< xf[i + 1] - xf[i] {
			p0 := u32(ring_idx[xf[i] + t][0])
			p1 := u32(ring_idx[xf[i] + t + 1][0])
			if !level_terrain_mesh_push_tri(build, a, p0, p1) do return false
		}
		pk := u32(ring_idx[xf[i + 1]][0])
		if !level_terrain_mesh_push_tri(build, a, pk, b) do return false
	}

	// Top band, mirroring the bottom one.
	for i in 0 ..< sx {
		a := level_terrain_tile_coarse_index(i, sz - 1, sx, sz, &xf, &zf, &ring_idx, &coarse_idx)
		b := level_terrain_tile_coarse_index(i + 1, sz - 1, sx, sz, &xf, &zf, &ring_idx, &coarse_idx)
		for t in 0 ..< xf[i + 1] - xf[i] {
			p0 := u32(ring_idx[xf[i] + t][ez])
			p1 := u32(ring_idx[xf[i] + t + 1][ez])
			if !level_terrain_mesh_push_tri(build, a, p0, p1) do return false
		}
		pk := u32(ring_idx[xf[i + 1]][ez])
		if !level_terrain_mesh_push_tri(build, a, pk, b) do return false
	}

	// Left and right bands cover the middle rows only; the corner blocks are
	// already part of the bottom and top bands.
	for j in 1 ..< interior_z {
		a := level_terrain_tile_coarse_index(1, j, sx, sz, &xf, &zf, &ring_idx, &coarse_idx)
		b := level_terrain_tile_coarse_index(1, j + 1, sx, sz, &xf, &zf, &ring_idx, &coarse_idx)
		for t in 0 ..< zf[j + 1] - zf[j] {
			p0 := u32(ring_idx[0][zf[j] + t])
			p1 := u32(ring_idx[0][zf[j] + t + 1])
			if !level_terrain_mesh_push_tri(build, a, p0, p1) do return false
		}
		pk := u32(ring_idx[0][zf[j + 1]])
		if !level_terrain_mesh_push_tri(build, a, pk, b) do return false
	}
	for j in 1 ..< interior_z {
		a := level_terrain_tile_coarse_index(sx - 1, j, sx, sz, &xf, &zf, &ring_idx, &coarse_idx)
		b := level_terrain_tile_coarse_index(sx - 1, j + 1, sx, sz, &xf, &zf, &ring_idx, &coarse_idx)
		for t in 0 ..< zf[j + 1] - zf[j] {
			p0 := u32(ring_idx[ex][zf[j] + t])
			p1 := u32(ring_idx[ex][zf[j] + t + 1])
			if !level_terrain_mesh_push_tri(build, a, p0, p1) do return false
		}
		pk := u32(ring_idx[ex][zf[j + 1]])
		if !level_terrain_mesh_push_tri(build, a, pk, b) do return false
	}
	return true
}

// level_terrain_mesh_build_tile emits one chunk at one LOD. The border is always
// the shared fine ring; only the interior coarsens, so neighbouring tiles meet
// exactly and no skirt is needed.
@(private)
level_terrain_mesh_build_tile :: proc(
	build: ^LEVEL_Terrain_Mesh_Build,
	terrain: ^LEVEL_TERRAIN,
	chunk: ^Core.Terrain_Mesh_Chunk,
	lod: int,
	x0, x1, z0, z1, step, fine: int,
) -> bool {
	first_index := build.index_count
	base_vertex := build.vertex_count
	f := max(1, min(fine, max(x1 - x0, 1), max(z1 - z0, 1)))
	ok := false
	if step <= f {
		ok = level_terrain_mesh_build_grid(build, terrain, x0, x1, z0, z1, step)
	} else {
		ok = level_terrain_mesh_build_stitched(build, terrain, x0, x1, z0, z1, f, step)
	}
	if !ok do return false

	min_y := f32(1e30)
	max_y := f32(-1e30)
	for i in base_vertex ..< build.vertex_count {
		y := LEVEL_TERRAIN_MESH_VERTS[i].position[1]
		min_y = min(min_y, y)
		max_y = max(max_y, y)
	}

	chunk.first_index[lod] = u32(first_index)
	chunk.index_count[lod] = u32(build.index_count - first_index)
	chunk.min_y = min(chunk.min_y, min_y)
	chunk.max_y = max(chunk.max_y, max_y)
	return true
}

// level_build_terrain_mesh turns the heightfield into one indexed mega mesh
// partitioned into fixed tiles. Every tile bakes all LOD ranges; the renderer
// picks one per frame from camera distance, so no camera move rebuilds this.
@(private)
level_build_terrain_mesh :: proc(terrain: ^LEVEL_TERRAIN) -> (vertex_count, index_count, chunk_count: int) {
	if terrain.cells == 0 || terrain.heights == nil do return 0, 0, 0
	cells := int(terrain.cells)

	base_step := 1
	if cells > LEVEL_TERRAIN_MESH_SEGMENTS_MAX {
		needed := (cells + LEVEL_TERRAIN_MESH_SEGMENTS_MAX - 1) / LEVEL_TERRAIN_MESH_SEGMENTS_MAX
		for base_step < needed do base_step *= 2
		if base_step > LEVEL_TERRAIN_TILE_CELLS do base_step = LEVEL_TERRAIN_TILE_CELLS
	}
	// The shared border is sampled at `base_step`, so every LOD of every tile
	// builds the same edge. An irregular last tile falls back to a per-cell
	// border so its shared edge still matches the full tiles.
	fine := base_step
	if cells % LEVEL_TERRAIN_TILE_CELLS != 0 do fine = 1

	tiles := (cells + LEVEL_TERRAIN_TILE_CELLS - 1) / LEVEL_TERRAIN_TILE_CELLS
	params_sig := level_terrain_params_signature(terrain)
	full := !LEVEL_TERRAIN_BUILD_SIG_VALID || LEVEL_TERRAIN_BUILD_SIG != params_sig
	build: LEVEL_Terrain_Mesh_Build
	for tz in 0 ..< tiles {
		z0 := tz * LEVEL_TERRAIN_TILE_CELLS
		z1 := min(z0 + LEVEL_TERRAIN_TILE_CELLS, cells)
		if z1 <= z0 do continue
		for tx in 0 ..< tiles {
			x0 := tx * LEVEL_TERRAIN_TILE_CELLS
			x1 := min(x0 + LEVEL_TERRAIN_TILE_CELLS, cells)
			if x1 <= x0 do continue
			if build.chunk_count >= LEVEL_TERRAIN_CHUNK_CAP do break

			tile_hash := level_terrain_tile_hash(terrain, x0, x1, z0, z1)
			out := build.chunk_count

			// Reuse an unchanged tile when its cached page still lines up with the
			// running cursors. If the layout drifted, stop trusting the cache and
			// rebuild the remaining tiles.
			if !full {
				prev := &LEVEL_TERRAIN_MESH_CHUNKS[out]
				aligned := prev.coord == [2]i32{i32(tx), i32(tz)} &&
					prev.index_count[0] > 0 &&
					int(prev.vertex_base) == build.vertex_count &&
					int(prev.index_base) == build.index_count
				if aligned {
					if LEVEL_TERRAIN_TILE_HASH[out] == tile_hash {
						build.vertex_count += int(prev.vertex_count)
						build.index_count += int(prev.index_span)
						build.chunk_count += 1
						continue
					}
					// Same layout, changed heights: rebuild just this tile below.
				} else {
					full = true
				}
			}

			max_dim := max(x1 - x0, z1 - z0)
			chunk := Core.Terrain_Mesh_Chunk {
				coord = {i32(tx), i32(tz)},
				min_y = 1e30,
				max_y = -1e30,
			}

			// LOD 0 has to fit; coarsen this tile until it does.
			step := clamp(base_step, 1, max_dim)
			for {
				verts, indices := level_terrain_mesh_estimate(x0, x1, z0, z1, step, fine)
				if build.vertex_count + verts <= LEVEL_TERRAIN_MESH_CAP &&
				   build.index_count + indices <= LEVEL_TERRAIN_INDEX_CAP {
					break
				}
				if step >= max_dim {
					LEVEL_TERRAIN_BUILD_SIG_VALID = false
					return build.vertex_count, build.index_count, build.chunk_count
				}
				step *= 2
			}

			chunk.vertex_base = u32(build.vertex_count)
			chunk.index_base = u32(build.index_count)
			built_any := false
			for lod in 0 ..< Core.TERRAIN_MESH_LOD_COUNT {
				lod_step := clamp(step << u32(lod), 1, max_dim)
				verts, indices := level_terrain_mesh_estimate(x0, x1, z0, z1, lod_step, fine)
				if build.vertex_count + verts > LEVEL_TERRAIN_MESH_CAP ||
				   build.index_count + indices > LEVEL_TERRAIN_INDEX_CAP {
					continue
				}
				if level_terrain_mesh_build_tile(
					&build, terrain, &chunk, lod, x0, x1, z0, z1, lod_step, fine,
				) {
					built_any = true
				}
			}
			chunk.vertex_count = u32(build.vertex_count) - chunk.vertex_base
			chunk.index_span = u32(build.index_count) - chunk.index_base
			if built_any && chunk.index_count[0] > 0 {
				LEVEL_TERRAIN_MESH_CHUNKS[build.chunk_count] = chunk
				LEVEL_TERRAIN_TILE_HASH[build.chunk_count] = tile_hash
				build.chunk_count += 1
			}
		}
	}
	LEVEL_TERRAIN_BUILD_SIG = params_sig
	LEVEL_TERRAIN_BUILD_SIG_VALID = true
	return build.vertex_count, build.index_count, build.chunk_count
}

// level_overlay_chunk_grid draws the MapDB project chunk boundaries on the ground
// plane, covering the terrain's footprint or a fixed window around the origin.
@(private)
level_overlay_chunk_grid :: proc(count: ^int, terrain: ^LEVEL_TERRAIN, has_terrain: bool) {
	svc := EXT.mapdb
	if svc == nil || svc.project_chunk_size == nil do return
	edge := svc.project_chunk_size()
	if !(edge > 0) do return

	min_x := -edge * LEVEL_CHUNK_GRID_SPAN
	min_z := min_x
	max_x := edge * LEVEL_CHUNK_GRID_SPAN
	max_z := max_x
	if has_terrain {
		span := f32(terrain.cells) * terrain.cell_size
		min_x = math.floor(terrain.origin.x / edge) * edge
		min_z = math.floor(terrain.origin.z / edge) * edge
		max_x = math.ceil((terrain.origin.x + span) / edge) * edge
		max_z = math.ceil((terrain.origin.z + span) / edge) * edge
	}

	k0 := int(math.floor(min_x / edge))
	k1 := int(math.ceil(max_x / edge))
	l0 := int(math.floor(min_z / edge))
	l1 := int(math.ceil(max_z / edge))
	if k1 - k0 > LEVEL_CHUNK_GRID_MAX || l1 - l0 > LEVEL_CHUNK_GRID_MAX do return

	color := [4]f32{0.35, 0.8, 1.9, 1.0}
	y := has_terrain ? terrain.origin.y : f32(0)
	z_a := f32(l0) * edge
	z_b := f32(l1) * edge
	for k in k0 ..= k1 {
		x := f32(k) * edge
		level_overlay_line(count, {x, y, z_a}, {x, y, z_b}, color)
	}
	x_a := f32(k0) * edge
	x_b := f32(k1) * edge
	for l in l0 ..= l1 {
		z := f32(l) * edge
		level_overlay_line(count, {x_a, y, z}, {x_b, y, z}, color)
	}
}

// level_overlay_terrain_grid draws the prototype's world-aligned grid in the
// surface colour, doubling the spacing when the footprint would exceed the line
// budget and splitting each line into bounded height-sampled segments.
@(private)
level_overlay_terrain_grid :: proc(count: ^int, terrain: ^LEVEL_TERRAIN) {
	span := f32(terrain.cells) * terrain.cell_size
	if !(span > 0) do return

	spacing := LEVEL_TERRAIN_PROTOTYPE_GRID_M
	lines := int(math.floor(span / spacing)) + 1
	for lines > LEVEL_TERRAIN_GRID_LINES_MAX {
		spacing *= 2
		lines = int(math.floor(span / spacing)) + 1
	}
	if lines < 2 do return

	base := terrain.base_color
	if base[3] <= 0 do base = LEVEL_TERRAIN_PROTOTYPE_BASE
	color := [4]f32{base[0] * 0.8, base[1] * 0.8, base[2] * 0.8, 1}

	segments := min(lines - 1, LEVEL_TERRAIN_GRID_SEGMENTS)
	if segments < 1 do segments = 1
	step := span / f32(segments)

	for i in 0 ..< lines {
		offset := f32(i) * spacing

		// Line parallel to X at z = origin.z + offset.
		z := terrain.origin.z + offset
		prev: [3]f32
		for s in 0 ..= segments {
			x := terrain.origin.x + f32(s) * step
			h, _ := level_terrain_height_at(terrain, x, z)
			point := [3]f32{x, h, z}
			if s > 0 do level_overlay_line(count, prev, point, color)
			prev = point
		}

		// Line parallel to Z at x = origin.x + offset.
		x := terrain.origin.x + offset
		for s in 0 ..= segments {
			zz := terrain.origin.z + f32(s) * step
			h, _ := level_terrain_height_at(terrain, x, zz)
			point := [3]f32{x, h, zz}
			if s > 0 do level_overlay_line(count, prev, point, color)
			prev = point
		}
	}
}

@(private)
level_overlay_brush_ring :: proc(count: ^int, terrain: ^LEVEL_TERRAIN) {
	radius := level_get_slider(LEVEL.sculpt_radius.slider)
	if !(radius > 0) do return
	level_overlay_brush_ring_at(count, terrain, LEVEL.sculpt_point, radius, {2.4, 1.4, 0.35, 1.0})
}

@(private)
level_overlay_brush_ring_at :: proc(
	count: ^int,
	terrain: ^LEVEL_TERRAIN,
	point: [3]f32,
	radius: f32,
	color: [4]f32,
) {
	if !(radius > 0) do return
	prev: [3]f32
	for i in 0 ..= LEVEL_BRUSH_RING_SEGMENTS {
		a := f32(i) / f32(LEVEL_BRUSH_RING_SEGMENTS) * 2 * math.PI
		x := point.x + math.cos(a) * radius
		z := point.z + math.sin(a) * radius
		y := point.y
		if h, ok := level_terrain_height_at(terrain, x, z); ok do y = h
		p := [3]f32{x, y + 0.05, z}
		if i > 0 do level_overlay_line(count, prev, p, color)
		prev = p
	}
}

// level_pick_terrain turns the pointer into a terrain hit through the active
// camera. `ok` is false when the pointer is unknown, outside the viewport, or
// misses the heightfield.
@(private)
level_pick_terrain :: proc(
	terrain: ^LEVEL_TERRAIN,
) -> (hit: [3]f32, ptr: Core.UI_Pointer_State, ok: bool) {
	ptr = level_pointer()
	if !ptr.known || ptr.width <= 1 || ptr.height <= 1 do return
	rect, has_rect := level_viewport_rect()
	if !has_rect do return
	if ptr.x < rect[0] || ptr.x > rect[0] + rect[2] ||
	   ptr.y < rect[1] || ptr.y > rect[1] + rect[3] {
		return
	}
	origin, direction, ray_ok := level_pointer_ray(ptr)
	if !ray_ok do return
	ok = level_terrain_raycast(terrain, origin, direction, LEVEL_SCULPT_RAY_MAX, &hit)
	return
}

// level_stroke_dt advances a stroke clock: 1/60 s on the first frame, the clamped
// frame delta afterwards.
@(private)
level_stroke_dt :: proc(stroking: ^bool, last_tick: ^time.Tick) -> f32 {
	now := time.tick_now()
	dt: f32 = 1.0 / 60.0
	if stroking^ {
		dt = f32(time.duration_seconds(time.tick_diff(last_tick^, now)))
		dt = clamp(dt, 0, 0.1)
	} else {
		stroking^ = true
	}
	last_tick^ = now
	return dt
}

// level_sculpt_step turns the viewport pointer into a terrain hit and applies the
// brush while the left button is held. The hit is reused by the overlay.
@(private)
level_sculpt_step :: proc() {
	LEVEL.sculpt_hit = false
	if LEVEL_MODES.active != .Sculpt {
		if LEVEL.sculpt_stroking || LEVEL.sculpt_undo_before != nil do level_undo_end_terrain_stroke()
		LEVEL.sculpt_stroking = false
		return
	}
	terrain := &LEVEL_DOC_VALUE.terrain
	if terrain.cells == 0 || terrain.heights == nil {
		if LEVEL.sculpt_stroking || LEVEL.sculpt_undo_before != nil do level_undo_end_terrain_stroke()
		LEVEL.sculpt_stroking = false
		return
	}

	hit, ptr, picked := level_pick_terrain(terrain)
	if !picked {
		if LEVEL.sculpt_stroking || LEVEL.sculpt_undo_before != nil do level_undo_end_terrain_stroke()
		LEVEL.sculpt_stroking = false
		return
	}
	LEVEL.sculpt_point = hit
	LEVEL.sculpt_hit = true

	if !ptr.down {
		if LEVEL.sculpt_stroking || LEVEL.sculpt_undo_before != nil do level_undo_end_terrain_stroke()
		LEVEL.sculpt_stroking = false
		return
	}

	if !LEVEL.sculpt_stroking do level_undo_begin_terrain_stroke()
	dt := level_stroke_dt(&LEVEL.sculpt_stroking, &LEVEL.sculpt_last_tick)

	tool_index := int(level_get_selected(LEVEL.sculpt_tool))
	if tool_index < 0 || tool_index >= LEVEL_SCULPT_TOOL_COUNT do return
	tool := LEVEL_SCULPT_TOOL(tool_index)
	radius := level_get_slider(LEVEL.sculpt_radius.slider)
	strength := level_get_slider(LEVEL.sculpt_strength.slider)
	falloff := level_get_slider(LEVEL.sculpt_falloff.slider)
	if !(radius > 0) do return

	amount := strength
	switch tool {
	case .Raise, .Lower:
		// Metres per second scaled by the brush size, so a wider brush moves more.
		amount = strength * radius * dt * 1.5
	case .Smooth, .Flatten:
		amount = clamp(strength * dt * 6, 0, 1)
	}

	level_terrain_sculpt(terrain, hit, radius, amount, falloff, tool)
}

// level_splat_step paints the active layer while the left button is held in the
// Splat mode; a finished stroke writes the sidecar beside the terrain source.
@(private)
level_splat_step :: proc() {
	LEVEL.splat_hit = false
	if LEVEL_MODES.active != .Splat {
		if LEVEL.splat_stroking || LEVEL.splat_undo_before != nil do level_undo_end_splat_stroke()
		LEVEL.splat_stroking = false
		return
	}
	terrain := &LEVEL_DOC_VALUE.terrain
	if terrain.cells == 0 || terrain.heights == nil || terrain.splat.texels == nil {
		if LEVEL.splat_stroking || LEVEL.splat_undo_before != nil do level_undo_end_splat_stroke()
		LEVEL.splat_stroking = false
		return
	}

	hit, ptr, picked := level_pick_terrain(terrain)
	if !picked {
		if LEVEL.splat_stroking || LEVEL.splat_undo_before != nil do level_undo_end_splat_stroke()
		LEVEL.splat_stroking = false
		return
	}
	LEVEL.splat_point = hit
	LEVEL.splat_hit = true

	if !ptr.down {
		if LEVEL.splat_stroking || LEVEL.splat_undo_before != nil {
			level_undo_end_splat_stroke()
			LEVEL.splat_stroking = false
			if level_splat_save_sidecar(terrain, EXT.allocator) {
				level_log("terrain: splat saved beside the terrain\n")
			}
		}
		return
	}

	if !LEVEL.splat_stroking do level_undo_begin_splat_stroke()
	span := f32(terrain.cells) * terrain.cell_size
	if !(span > 0) do return
	u := (hit.x - terrain.origin.x) / span
	v := (hit.z - terrain.origin.z) / span

	dt := level_stroke_dt(&LEVEL.splat_stroking, &LEVEL.splat_last_tick)

	layer := level_get_selected(LEVEL.splat_layer)
	if layer < 0 || int(layer) >= LEVEL_SPLAT_CHANNELS do return
	radius := level_get_slider(LEVEL.splat_radius.slider)
	strength := level_get_slider(LEVEL.splat_strength.slider)
	falloff := level_get_slider(LEVEL.splat_falloff.slider)
	if !(radius > 0) do return

	amount := clamp(strength * dt * 4, 0, 1)
	_ = level_splat_paint(&terrain.splat, u, v, radius / span, amount, falloff, u8(layer))
}

@(private)
level_sync_splat_status :: proc() {
	if LEVEL.splat_status == 0 do return
	terrain := &LEVEL_DOC_VALUE.terrain
	key := u64(terrain.splat.width) << 32 | u64(terrain.splat.height)
	layer := level_get_selected(LEVEL.splat_layer)
	if key == LEVEL.splat_status_key && layer == LEVEL.splat_status_layer do return
	LEVEL.splat_status_key = key
	LEVEL.splat_status_layer = layer
	text := "Splat: none"
	if terrain.splat.texels != nil {
		text = fmt.tprintf(
			"Splat: %d x %d, painting layer %d (%s)",
			terrain.splat.width, terrain.splat.height, layer + 1,
			LEVEL_SPLAT_CHANNEL_NAMES[clamp(layer, 0, LEVEL_SPLAT_CHANNELS - 1)],
		)
	}
	level_set_text(LEVEL.splat_status, text)
}

@(private)
level_splat_fill_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	terrain := &LEVEL_DOC_VALUE.terrain
	if terrain.splat.texels == nil do return
	layer := level_get_selected(LEVEL.splat_layer)
	if layer < 0 || int(layer) >= LEVEL_SPLAT_CHANNELS do return
	if !level_splat_fill(&terrain.splat, u8(layer)) do return
	_ = level_splat_save_sidecar(terrain, EXT.allocator)
	level_log(fmt.tprintf("splat: layer %d filled\n", layer + 1))
}

@(private)
level_splat_reset_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	terrain := &LEVEL_DOC_VALUE.terrain
	if terrain.splat.texels == nil do return
	if level_splat_fill(&terrain.splat, 0) {
		_ = level_splat_save_sidecar(terrain, EXT.allocator)
		level_log("splat: reset to layer 1\n")
	}
}

// level_terrain_center is the world-space pivot the shared gizmo manipulates.
@(private)
level_terrain_center :: proc(terrain: ^LEVEL_TERRAIN) -> [3]f32 {
	span := f32(terrain.cells) * terrain.cell_size
	center := [3]f32 {
		terrain.origin.x + span * 0.5,
		terrain.origin.y,
		terrain.origin.z + span * 0.5,
	}
	if h, ok := level_terrain_height_at(terrain, center.x, center.z); ok do center.y = h
	return center
}

// level_terrain_pick_entity is the editor's viewport pick provider: the terrain
// has no render mesh, so the editor asks this after its own mesh pick misses.
// A hit selects the backing MapDB node, which makes the Inspector, undo and the
// shared gizmo behave exactly as they do for any other object.
@(private)
level_terrain_pick_entity :: proc "c" (
	user: rawptr,
	origin: [3]f32,
	direction: [3]f32,
	max_distance: f32,
	out_entity_index: ^u32,
) -> bool {
	context = runtime.default_context()
	_ = user
	if out_entity_index == nil do return false
	terrain := &LEVEL_DOC_VALUE.terrain
	if !terrain.has_entity || terrain.cells == 0 || terrain.heights == nil do return false
	hit: [3]f32
	limit := max_distance > 0 ? max_distance : LEVEL_SCULPT_RAY_MAX
	if !level_terrain_raycast(terrain, origin, direction, limit, &hit) do return false
	out_entity_index^ = terrain.entity
	return true
}

@(private)
level_pointer :: proc() -> Core.UI_Pointer_State {
	w := EXT.widgets
	if w == nil || w.pointer_state == nil do return {}
	return w.pointer_state(w.instance, EXT.ui_ctx)
}

@(private)
level_viewport_rect :: proc() -> ([4]f32, bool) {
	ep := EXT.ep
	if ep == nil || ep.viewport_rect == nil do return {}, false
	rect: [4]f32
	if !ep.viewport_rect(ep.instance, &rect) do return {}, false
	if rect[2] <= 1 || rect[3] <= 1 do return {}, false
	return rect, true
}

// level_pointer_ray unprojects the pointer through the active camera. The scene
// fills the window, so NDC uses the window size, not the viewport cell.
@(private)
level_pointer_ray :: proc(
	ptr: Core.UI_Pointer_State,
) -> (origin, direction: [3]f32, ok: bool) {
	renderer := EXT.renderer
	if renderer == nil || renderer.active_camera_view_proj == nil do return {}, {}, false
	vp: [16]f32
	if !renderer.active_camera_view_proj(&vp, nil) do return {}, {}, false
	inverse, invertible := mth.mat4_inverse(vp)
	if !invertible do return {}, {}, false

	ndc_x := ptr.x / ptr.width * 2 - 1
	ndc_y := 1 - ptr.y / ptr.height * 2
	near := mth.mat4_unproject_point(inverse, {ndc_x, ndc_y, 0, 1})
	far := mth.mat4_unproject_point(inverse, {ndc_x, ndc_y, 1, 1})
	origin = near
	direction = {far.x - near.x, far.y - near.y, far.z - near.z}
	return origin, direction, true
}


// level_sync_sculpt mirrors the slider values into their readouts and the brush's
// world position into the status line.
@(private)
level_sync_sculpt :: proc() {
	if LEVEL.sculpt_status != 0 {
		text := "Brush: move over the terrain"
		if LEVEL.sculpt_hit {
			text = fmt.tprintf(
				"Brush: %.1f, %.1f  |  height %.2f m",
				LEVEL.sculpt_point.x, LEVEL.sculpt_point.z, LEVEL.sculpt_point.y,
			)
		}
		if text != LEVEL.sculpt_status_text {
			level_string_own(&LEVEL.sculpt_status_text, text, EXT.allocator)
			level_set_text(LEVEL.sculpt_status, text)
		}
	}
	level_slider_readout(LEVEL.sculpt_radius, "%.1f m")
	level_slider_readout(LEVEL.sculpt_strength, "%.2f")
	level_slider_readout(LEVEL.sculpt_falloff, "%.2f")
}

@(private)
level_overlay_line :: proc(
	count: ^int,
	a, b: [3]f32,
	color: [4]f32,
) {
	if count^ + 2 > LEVEL_OVERLAY_CAP do return
	LEVEL_OVERLAY_VERTS[count^] = Core.Overlay_Line_Vertex{position = a, color = color}
	count^ += 1
	LEVEL_OVERLAY_VERTS[count^] = Core.Overlay_Line_Vertex{position = b, color = color}
	count^ += 1
}

@(private)
level_load_post :: proc() {
	renderer := EXT.renderer
	if renderer == nil || renderer.post_settings == nil do return
	renderer.post_settings(&LEVEL.live_post)
	LEVEL.post_loaded = true
	level_push_post(&LEVEL.live_post)
}

@(private)
level_push_post :: proc(post: ^Core.Renderer_Post_Settings) {
	level_set_selected(LEVEL.exposure_combo, i32(post.exposure_mode))
	level_set_slider(LEVEL.exposure_ev.slider, post.exposure_ev)
	level_set_selected(LEVEL.tonemap_combo, i32(post.tonemap))
	level_set_checked(LEVEL.bloom_check, post.bloom)
	level_set_slider(LEVEL.bloom_strength.slider, post.bloom_strength)
	level_set_selected(LEVEL.ao_combo, i32(post.ao_mode))
	level_set_slider(LEVEL.ao_radius.slider, post.ao_radius)
	level_set_slider(LEVEL.ao_intensity.slider, post.ao_intensity)
	level_set_slider(LEVEL.ao_power.slider, post.ao_power)
	level_set_slider(LEVEL.gtao_slices.slider, f32(post.gtao_slices))
	level_set_slider(LEVEL.gtao_steps.slider, f32(post.gtao_steps))
	level_set_selected(LEVEL.aa_combo, i32(post.aa))
	level_set_cmaa2_visible(post.aa == .Cmaa2)
	level_set_checked(LEVEL.cmaa2_sharpness_check, post.cmaa2_extra_sharpness)
	level_set_checked(LEVEL.cmaa2_geometry_check, post.cmaa2_geometry_edges)
	level_set_slider(LEVEL.cmaa2_edge_threshold.slider, post.cmaa2_edge_threshold)
	level_set_slider(LEVEL.cmaa2_threshold.slider, post.cmaa2_geometry_threshold)
	level_write_post_readouts(post)
	level_sync_post_status(post)
}

@(private)
level_write_post_readouts :: proc(post: ^Core.Renderer_Post_Settings) {
	level_set_text(LEVEL.exposure_ev.readout, fmt.tprintf("%.2f EV", post.exposure_ev))
	level_set_text(LEVEL.bloom_strength.readout, fmt.tprintf("%.2f", post.bloom_strength))
	level_set_text(LEVEL.ao_radius.readout, fmt.tprintf("%.2f m", post.ao_radius))
	level_set_text(LEVEL.ao_intensity.readout, fmt.tprintf("%.2f", post.ao_intensity))
	level_set_text(LEVEL.ao_power.readout, fmt.tprintf("%.2f", post.ao_power))
	level_set_text(LEVEL.gtao_slices.readout, fmt.tprintf("%d", post.gtao_slices))
	level_set_text(LEVEL.gtao_steps.readout, fmt.tprintf("%d", post.gtao_steps))
	level_set_text(LEVEL.cmaa2_threshold.readout, fmt.tprintf("%.3f", post.cmaa2_geometry_threshold))
	level_set_text(LEVEL.cmaa2_edge_threshold.readout, fmt.tprintf("%.3f", post.cmaa2_edge_threshold))
}

@(private)
level_sync_post_status :: proc(post: ^Core.Renderer_Post_Settings) {
	level_set_text(
		LEVEL.post_status,
		post^ == LEVEL.project_post ? "Matches config/project.toml" : "Unsaved changes",
	)
}

@(private)
level_sync_post :: proc() {
	renderer := EXT.renderer
	if renderer == nil || renderer.set_post_settings == nil do return
	if !LEVEL.post_loaded {
		level_load_post()
		return
	}

	next := LEVEL.live_post
	if idx := level_get_selected(LEVEL.exposure_combo); idx >= 0 && idx < 3 {
		next.exposure_mode = Core.Exposure_Mode(idx)
	}
	next.exposure_ev = level_get_slider(LEVEL.exposure_ev.slider)
	if idx := level_get_selected(LEVEL.tonemap_combo); idx >= 0 && idx < 3 {
		next.tonemap = Core.Tonemap_Mode(idx)
	}
	next.bloom = level_get_checked(LEVEL.bloom_check)
	next.bloom_strength = level_get_slider(LEVEL.bloom_strength.slider)
	if idx := level_get_selected(LEVEL.ao_combo); idx >= 0 && idx < 3 {
		next.ao_mode = Core.Ambient_Occlusion_Mode(idx)
	}
	next.ao_radius = level_get_slider(LEVEL.ao_radius.slider)
	next.ao_intensity = level_get_slider(LEVEL.ao_intensity.slider)
	next.ao_power = level_get_slider(LEVEL.ao_power.slider)
	next.gtao_slices = level_round_u32(level_get_slider(LEVEL.gtao_slices.slider))
	next.gtao_steps = level_round_u32(level_get_slider(LEVEL.gtao_steps.slider))
	if idx := level_get_selected(LEVEL.aa_combo); idx >= 0 && idx < len(AA_NAMES) {
		next.aa = Core.Anti_Aliasing_Mode(idx)
	}
	level_set_cmaa2_visible(next.aa == .Cmaa2)
	next.cmaa2_extra_sharpness = level_get_checked(LEVEL.cmaa2_sharpness_check)
	next.cmaa2_geometry_edges = level_get_checked(LEVEL.cmaa2_geometry_check)
	next.cmaa2_geometry_threshold = level_get_slider(LEVEL.cmaa2_threshold.slider)
	next.cmaa2_edge_threshold = level_get_slider(LEVEL.cmaa2_edge_threshold.slider)

	if next == LEVEL.live_post do return
	renderer.set_post_settings(&next)
	LEVEL.live_post = next
	level_write_post_readouts(&next)
	level_sync_post_status(&next)
}

@(private)
level_push_gfx :: proc(g: ^Core.Graphics_Settings) {
	level_set_checked(LEVEL.specular_check, g.specular_antialiasing)
	level_set_selected(LEVEL.shadow_quality, i32(Core.graphics_settings_shadow_quality(g)))
	level_set_slider(LEVEL.shadow_angle.slider, g.shadow_light_angular_deg)
	level_set_slider(LEVEL.shadow_softness.slider, g.shadow_softness)
	level_set_selected(LEVEL.terrain_quality, i32(Core.graphics_settings_terrain_quality(g)))
	level_set_slider(LEVEL.terrain_view.slider, g.terrain_view_distance)
	level_write_gfx_readouts(g)
}

@(private)
level_write_gfx_readouts :: proc(g: ^Core.Graphics_Settings) {
	level_set_text(LEVEL.shadow_angle.readout, fmt.tprintf("%.2f deg", g.shadow_light_angular_deg))
	level_set_text(LEVEL.shadow_softness.readout, fmt.tprintf("%.2f", g.shadow_softness))
	level_set_text(LEVEL.terrain_view.readout, fmt.tprintf("%.0f m", g.terrain_view_distance))
	level_set_text(LEVEL.terrain_lod0_readout, fmt.tprintf("LOD0 band: %.0f chunks", g.terrain_lod0_chunks))
}

// level_sync_gfx mirrors the specular/shadow controls to the live graphics
// settings. It starts from the current runtime snapshot so it only ever changes
// the fields this panel owns, never the rest of the graphics configuration.
@(private)
level_sync_gfx :: proc() {
	renderer := EXT.renderer
	if renderer == nil || renderer.graphics_settings == nil || renderer.set_graphics_settings == nil {
		return
	}
	cur: Core.Graphics_Settings
	renderer.graphics_settings(&cur)
	if !LEVEL.gfx_loaded {
		LEVEL.gfx_loaded = true
		LEVEL.live_gfx = cur
		level_push_gfx(&cur)
		return
	}

	next := cur
	next.specular_antialiasing = level_get_checked(LEVEL.specular_check)
	if idx := level_get_selected(LEVEL.shadow_quality); idx >= 0 && int(idx) < len(SHADOW_QUALITY_NAMES) {
		Core.graphics_settings_set_shadow_quality(&next, Core.Shadow_Quality(idx))
	}
	next.shadow_light_angular_deg = level_get_slider(LEVEL.shadow_angle.slider)
	next.shadow_softness = level_get_slider(LEVEL.shadow_softness.slider)

	// Terrain quality: presets derive the chunk-unit view distance from the
	// authored chunk edge. Editing the slider directly switches to .Custom.
	chunk_edge := f32(LEVEL_TERRAIN_TILE_CELLS) * LEVEL_DOC_VALUE.terrain.cell_size
	if idx := level_get_selected(LEVEL.terrain_quality); idx >= 0 && int(idx) < len(TERRAIN_QUALITY_NAMES) {
		quality := Core.Terrain_Quality(idx)
		if quality != .Custom {
			Core.graphics_settings_set_terrain_quality(&next, quality, chunk_edge)
		} else {
			next.terrain_quality = .Custom
		}
	}
	slider_view := level_get_slider(LEVEL.terrain_view.slider)
	if next.terrain_quality != .Custom && next.terrain_quality != .Inherit &&
	   abs(slider_view - next.terrain_view_distance) > 0.5 {
		next.terrain_quality = .Custom
	}
	if next.terrain_quality == .Custom {
		next.terrain_view_distance = slider_view
	}

	if next == LEVEL.live_gfx do return
	renderer.set_graphics_settings(&next)
	LEVEL.live_gfx = next
	level_write_gfx_readouts(&next)
}

@(private)
level_round_u32 :: proc(value: f32) -> u32 {
	return u32(max(value, 0) + 0.5)
}

// level_sync_hdr turns a preset pick into the source-path field. The user still
// presses Apply, so choosing a cubemap is not a live rebake on its own.
@(private)
level_sync_hdr :: proc() {
	idx := level_get_selected(LEVEL.hdr_combo)
	if idx == LEVEL.hdr_combo_last do return
	LEVEL.hdr_combo_last = idx
	if idx >= 0 && int(idx) < len(LEVEL.hdr_presets) {
		level_set_text(LEVEL.hdr_box, LEVEL.hdr_presets[idx])
	}
}

// level_sync_chunk_bounds mirrors the checkbox to the renderer's debug view on
// a checkbox edge, so it does not fight the viewport's view-mode picker.
@(private)
level_sync_chunk_bounds :: proc() {
	renderer := EXT.renderer
	if renderer == nil || renderer.get_debug_view == nil || renderer.set_debug_view == nil {
		return
	}
	on := level_get_checked(LEVEL.chunk_bounds)
	if on == LEVEL.chunk_bounds_last do return
	LEVEL.chunk_bounds_last = on
	if on {
		renderer.set_debug_view(.ChunkBounds)
	} else if renderer.get_debug_view() == .ChunkBounds {
		renderer.set_debug_view(.Off)
	}
}

// level_refresh_live_source shows the source the renderer is actually using; the
// note only updates when the text changes.
@(private)
level_refresh_live_source :: proc() {
	renderer := EXT.renderer
	if renderer == nil || renderer.environment_source == nil do return
	buf: [512]u8
	n := renderer.environment_source(raw_data(buf[:]), u32(len(buf)))
	text := n > 0 ? fmt.tprintf("Active: %s", filepath.base(string(buf[:n]))) : "Active: automatic / procedural sky"
	if text == LEVEL.hdr_live do return
	level_string_own(&LEVEL.hdr_live, text, EXT.allocator)
	level_set_text(LEVEL.hdr_note, text)
}

@(private)
level_apply_project_values :: proc(hdr: string, chunk_size: u32, cell_size: f32, cubic: bool) {
	level_set_text(LEVEL.hdr_box, hdr)
	level_sync_hdr_selection(hdr)
	level_set_text(LEVEL.chunk_box, fmt.tprintf("%d", chunk_size))
	level_set_text(LEVEL.cell_box, fmt.tprintf("%v", cell_size))
	level_set_checked(LEVEL.cubic_check, cubic)
	level_chunk_summary(chunk_size, cell_size, false)
}

// level_load_project_fields fills the HDR and chunk fields from
// config/project.toml, so the panel shows what is on disk rather than the
// settings the editor booted with.
@(private)
level_load_project_fields :: proc() {
	ps: Core.Project_Settings
	if level_project_read(&ps) {
		level_apply_project_fields(&ps)
		return
	}

	// The file is unreadable; fall back to the boot snapshot.
	settings := EXT.settings
	if settings == nil do return
	level_apply_project_values(
		settings.renderer_settings.environment_hdr,
		settings.spatial_settings.chunk_size,
		settings.spatial_settings.cell_size,
		settings.spatial_settings.cubic,
	)
	LEVEL.project_post = level_post_from_settings(settings.renderer_settings)
}

@(private)
level_apply_project_fields :: proc(ps: ^Core.Project_Settings) {
	level_apply_project_values(
		ps.renderer_settings.environment_hdr,
		ps.spatial_settings.chunk_size,
		ps.spatial_settings.cell_size,
		ps.spatial_settings.cubic,
	)
	LEVEL.project_post = level_post_from_settings(ps.renderer_settings)
	level_sync_post_status(&LEVEL.live_post)
}

@(private)
level_sync_hdr_selection :: proc(path: string) {
	idx: i32 = -1
	for preset, i in LEVEL.hdr_presets {
		if preset == path {
			idx = i32(i)
			break
		}
	}
	level_set_selected(LEVEL.hdr_combo, idx)
	LEVEL.hdr_combo_last = idx
}

@(private)
level_post_from_settings :: proc(r: Core.Renderer_Settings) -> Core.Renderer_Post_Settings {
	return Core.Renderer_Post_Settings {
		exposure_mode  = r.exposure_mode,
		exposure_ev    = r.exposure_ev,
		tonemap        = r.tonemap,
		bloom          = r.bloom,
		bloom_strength = r.bloom_strength,
		ao_mode        = r.ao_mode,
		ao_radius      = r.ao_radius,
		ao_intensity   = r.ao_intensity,
		ao_power       = r.ao_power,
		gtao_slices    = r.gtao_slices,
		gtao_steps     = r.gtao_steps,
		aa             = r.aa,
		cmaa2_extra_sharpness = r.cmaa2_extra_sharpness,
		cmaa2_geometry_edges = r.cmaa2_geometry_edges,
		cmaa2_geometry_threshold = r.cmaa2_geometry_threshold,
		cmaa2_edge_threshold = r.cmaa2_edge_threshold,
	}
}

@(private)
level_post_into_settings :: proc(r: ^Core.Renderer_Settings, post: Core.Renderer_Post_Settings) {
	r.exposure_mode  = post.exposure_mode
	r.exposure_ev    = post.exposure_ev
	r.tonemap        = post.tonemap
	r.bloom          = post.bloom
	r.bloom_strength = post.bloom_strength
	r.ao_mode        = post.ao_mode
	r.ao_radius      = post.ao_radius
	r.ao_intensity   = post.ao_intensity
	r.ao_power       = post.ao_power
	r.gtao_slices    = post.gtao_slices
	r.gtao_steps     = post.gtao_steps
	r.aa             = post.aa
	r.cmaa2_extra_sharpness = post.cmaa2_extra_sharpness
	r.cmaa2_geometry_edges = post.cmaa2_geometry_edges
	r.cmaa2_geometry_threshold = post.cmaa2_geometry_threshold
	r.cmaa2_edge_threshold = post.cmaa2_edge_threshold
}

// level_chunk_summary keeps the two fixed-height lines under the chunk fields
// stable: the derived chunk edge and either the project-wide or rebake warning.
@(private)
level_chunk_summary :: proc(chunk_size: u32, cell_size: f32, armed: bool) {
	level_set_text(
		LEVEL.chunk_edge,
		fmt.tprintf("1 chunk = %v m", level_chunk_edge(chunk_size, cell_size)),
	)
	level_set_text(
		LEVEL.chunk_warning,
		armed ? "Saved maps need a rebake." : "Project-wide; rebake + restart.",
	)
}

@(private)
level_chunk_edge :: proc(chunk_size: u32, cell_size: f32) -> f32 {
	return Core.spatial_chunk_edge(chunk_size, cell_size)
}

@(private)
level_refresh_chunk_info :: proc() {
	svc := EXT.mapdb
	if svc == nil || svc.has_map == nil {
		level_set_text(LEVEL.chunk_info, "Map service unavailable")
		return
	}
	if !svc.has_map() {
		level_set_text(LEVEL.chunk_info, "No map loaded")
		return
	}
	path := svc.current_bmap_path != nil ? svc.current_bmap_path() : ""
	name := len(path) > 0 ? filepath.base(path) : "(untitled)"
	roots := 0
	if svc.roots != nil {
		roots = int(svc.roots(nil, 0))
	}
	level_set_text(LEVEL.chunk_info, fmt.tprintf("Map: %s  |  roots: %d", name, roots))
}

@(private)
level_shelved_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	level_log("level: this tool is shelved for now\n")
}

// level_geometry_add places the brush type at `type_index` next to the existing
// brushes. Returns false for a bad index.
@(private)
level_geometry_add :: proc(type_index: int) -> bool {
	if type_index < 0 || type_index >= LEVEL_BRUSH_TYPE_COUNT do return false
	t := LEVEL_BRUSH_TYPES[type_index]
	index := len(LEVEL_DOC_VALUE.surface.brushes)
	position := [3]f32{f32(index) * (t.size.x + 1), 0, 0}
	added := level_brush_add_primitive(
		&LEVEL_DOC_VALUE.surface, t.kind, position,
		quaternion(w = 1, x = 0, y = 0, z = 0), t.size, t.param, EXT.allocator,
	)
	if added >= 0 do _ = level_undo_push_brush_add(added)
	LEVEL.geometry_status_key = -1
	return true
}

@(private)
level_geometry_add_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	index := int(level_get_selected(LEVEL.geometry_combo))
	if !level_geometry_add(index) {
		level_log("geometry: pick a brush type\n", true)
		return
	}
	level_log(
		fmt.tprintf(
			"geometry: added %s (%d brushes)\n",
			LEVEL_BRUSH_TYPES[index].label,
			len(LEVEL_DOC_VALUE.surface.brushes),
		),
		true,
	)
}

// level_dialog_location resolves a project-relative default folder, falling back
// to the project root, on the frame's temp arena.
@(private)
level_dialog_location :: proc(subdir: string) -> cstring {
	root, ok := level_project_root(context.temp_allocator)
	if !ok do return nil
	if len(subdir) > 0 {
		if dir, join_err := filepath.join({root, subdir}, context.temp_allocator);
		   join_err == nil && os.is_directory(dir) {
			return strings.clone_to_cstring(dir, context.temp_allocator)
		}
	}
	return strings.clone_to_cstring(root, context.temp_allocator)
}

@(private)
level_dialog_request :: proc(
	completion: u64,
	filters: []Core.File_Dialog_Filter,
	location: cstring,
	prefix: string = "level: ",
) {
	svc := EXT.dialogs
	if svc == nil {
		level_log(fmt.tprintf("%sthe file dialog service is unavailable\n", prefix), reveal = true)
		return
	}
	req := Core.File_Dialog_Request {
		kind             = .Open,
		completion       = completion,
		filters          = &filters[0],
		filter_count     = u32(len(filters)),
		default_location = location,
	}
	if !svc.request(svc.instance, &req) {
		level_log(fmt.tprintf("%sthe file dialog is busy; try again\n", prefix), reveal = true)
	}
}

@(private)
level_hdr_browse_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	location: cstring
	if dir := level_env_dir(context.temp_allocator); len(dir) > 0 {
		location = strings.clone_to_cstring(dir, context.temp_allocator)
	} else {
		location = level_dialog_location("")
	}
	level_dialog_request(LEVEL_DIALOG_HDR, HDR_FILTERS[:], location)
}

@(private)
level_dialog_result :: proc "c" (user: rawptr, path: [^]u8, path_len: u32) {
	context = runtime.default_context()
	if path_len == 0 do return
	level_set_text(LEVEL.hdr_box, string(path[:path_len]))
}

@(private)
level_heightmap_browse_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	level_dialog_request(
		LEVEL_DIALOG_HEIGHTMAP, HEIGHTMAP_FILTERS[:], level_dialog_location("assets/heightmaps"),
	)
}

@(private)
level_heightmap_dialog :: proc "c" (user: rawptr, path: [^]u8, path_len: u32) {
	context = runtime.default_context()
	if path_len == 0 do return
	_ = level_terrain_generate(string(path[:path_len]))
}

@(private)
level_terrain_material_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	if EXT.dialogs == nil {
		level_log("level: the file dialog service is unavailable\n", reveal = true)
		return
	}
	if LEVEL_DOC_VALUE.terrain.cells == 0 {
		level_log("terrain: generate a terrain before setting its material\n", reveal = true)
		return
	}
	level_dialog_request(
		LEVEL_DIALOG_MATERIAL, MATERIAL_FILTERS[:], level_dialog_location("assets/materials"),
	)
}

@(private)
level_terrain_material_clear_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	terrain := &LEVEL_DOC_VALUE.terrain
	if terrain.cells == 0 do return
	level_terrain_set_material(terrain, "", {}, EXT.allocator)
	// Drop the assigned graph too, so the surface really returns to the
	// prototype material rather than a generated shader from an earlier apply.
	level_terrain_set_material_graph(terrain, "", EXT.allocator)
	LEVEL_MATERIAL.applied = false
	// The material switch is independent of the mesh rebuild (which only runs when
	// the heightfield or camera moves), so restore the prototype immediately.
	if EXT.renderer != nil && EXT.renderer.terrain_use_prototype != nil {
		EXT.renderer.terrain_use_prototype()
	}
	LEVEL.terrain_status_key = ~u64(0)
	level_log("terrain: prototype material restored\n", reveal = true)
}

@(private)
level_material_dialog :: proc "c" (user: rawptr, path: [^]u8, path_len: u32) {
	context = runtime.default_context()
	if path_len == 0 do return
	_ = level_terrain_material_apply(string(path[:path_len]))
}

// level_material_base_color parses a cooked .bmat and returns its first material's
// base colour. The GUI-free half of the override path, so it is testable.
@(private)
level_material_base_color :: proc(data: []u8, allocator: mem.Allocator) -> (color: [4]f32, ok: bool) {
	view, parsed := formats.bmat_view_parse(data, allocator)
	if !parsed || len(view.materials) == 0 {
		formats.bmat_view_destroy(&view)
		return {}, false
	}
	color = view.materials[0].base_color_factor
	formats.bmat_view_destroy(&view)
	return color, true
}

// level_terrain_material_apply reads a cooked .bmat and takes its first material's
// base colour as the terrain surface colour. A bad file leaves the look alone.
@(private)
level_terrain_material_apply :: proc(path: string) -> bool {
	terrain := &LEVEL_DOC_VALUE.terrain
	if terrain.cells == 0 {
		level_log("terrain: generate a terrain before setting its material\n", reveal = true)
		return false
	}

	data, read_err := os.read_entire_file(path, EXT.allocator)
	if read_err != nil {
		level_log(fmt.tprintf("terrain: could not read %s\n", filepath.base(path)), reveal = true)
		return false
	}
	defer delete(data, EXT.allocator)

	factor, ok := level_material_base_color(data, EXT.allocator)
	if !ok {
		level_log(
			fmt.tprintf("terrain: %s is not a cooked .bmat\n", filepath.base(path)),
			reveal = true,
		)
		return false
	}

	level_terrain_set_material(terrain, path, factor, EXT.allocator)
	LEVEL.terrain_status_key = ~u64(0)
	level_log(
		fmt.tprintf(
			"terrain: material %s (%.2f %.2f %.2f)\n",
			filepath.base(path), factor[0], factor[1], factor[2],
		),
		reveal = true,
	)
	return true
}

// level_terrain_read_fields parses and validates the resolution, cell size and
// height scale fields, logging the accepted ranges on failure.
@(private)
level_terrain_read_fields :: proc() -> (
	cells: u32,
	cell_size, height_scale: f32,
	curve: LEVEL_TERRAIN_HEIGHT_CURVE,
	ok: bool,
) {
	chunks_buf: [32]u8
	cell_buf: [32]u8
	height_buf: [32]u8
	chunks, chunks_ok := level_parse_int_range(
		level_get_text(LEVEL.terrain_chunks_box, chunks_buf[:]),
		LEVEL_TERRAIN_CHUNKS_MIN, LEVEL_TERRAIN_CHUNKS_MAX,
	)
	cell_ok, height_ok: bool
	cell_size, cell_ok = level_terrain_cell_from_text(
		level_get_text(LEVEL.terrain_cell_box, cell_buf[:]),
	)
	height_scale, height_ok = level_terrain_height_from_text(
		level_get_text(LEVEL.terrain_height_box, height_buf[:]),
	)
	curve_index := level_get_selected(LEVEL.terrain_curve_combo)
	curve = .Linear
	if curve_index == 1 do curve = .Smooth
	if curve_index == 2 do curve = .Cubic
	cells = u32(chunks * LEVEL_TERRAIN_CHUNK_CELLS)
	if !(chunks_ok && cell_ok && height_ok) {
		level_log(
			fmt.tprintf(
				"terrain: %d..%d chunks per side (square), cell %.2f..%.0f m, height %.2f..%.0f m\n",
				LEVEL_TERRAIN_CHUNKS_MIN, LEVEL_TERRAIN_CHUNKS_MAX,
				LEVEL_TERRAIN_CELL_MIN, LEVEL_TERRAIN_CELL_MAX,
				LEVEL_TERRAIN_HEIGHT_MIN, LEVEL_TERRAIN_HEIGHT_MAX,
			),
			reveal = true,
		)
		return 0, 0, 0, .Linear, false
	}
	return cells, cell_size, height_scale, curve, true
}

// level_sync_terrain_material_box shows the material-graph asset bound to the
// terrain. Saving that graph re-applies it automatically.
@(private)
level_sync_terrain_material_box :: proc() {
	if LEVEL.terrain_material_box == 0 do return
	path := LEVEL_DOC_VALUE.terrain.material_graph
	text := len(path) > 0 ? path : "prototype (no material graph)"
	buf: [256]u8
	if level_get_text(LEVEL.terrain_material_box, buf[:]) != text {
		level_set_text(LEVEL.terrain_material_box, text)
	}
}

// level_sync_terrain_size shows the chunk selection beside its metre span, so
// the square extent is legible without computing it by hand.
@(private)
level_sync_terrain_size :: proc() {
	if LEVEL.terrain_chunks_box == 0 || LEVEL.terrain_size_label == 0 do return
	chunks_buf: [32]u8
	cell_buf: [32]u8
	chunks, chunks_ok := level_parse_int_range(
		level_get_text(LEVEL.terrain_chunks_box, chunks_buf[:]),
		LEVEL_TERRAIN_CHUNKS_MIN, LEVEL_TERRAIN_CHUNKS_MAX,
	)
	cell, cell_ok := level_terrain_cell_from_text(
		level_get_text(LEVEL.terrain_cell_box, cell_buf[:]),
	)
	text: string
	if chunks_ok && cell_ok {
		cells := chunks * LEVEL_TERRAIN_CHUNK_CELLS
		text = fmt.tprintf(
			"%d chunks = %d cells = %.1f m per side", chunks, cells, f32(cells) * cell,
		)
	} else {
		text = fmt.tprintf(
			"square: %d..%d chunks", LEVEL_TERRAIN_CHUNKS_MIN, LEVEL_TERRAIN_CHUNKS_MAX,
		)
	}
	// Only rewrite the label when the text changes (an idle panel allocates
	// nothing); the fixed buffer avoids owning the temp string.
	n := min(len(text), len(LEVEL.terrain_size_text))
	if n == LEVEL.terrain_size_len && string(LEVEL.terrain_size_text[:n]) == text do return
	for i in 0 ..< n do LEVEL.terrain_size_text[i] = text[i]
	LEVEL.terrain_size_len = n
	level_set_text(LEVEL.terrain_size_label, text)
}

// level_terrain_start reserves a terrain centred on the world origin, so the grid
// spans [-span/2, +span/2] on X and Z.
@(private)
level_terrain_start :: proc(
	cells: u32,
	cell_size, height_scale: f32,
) -> (terrain: ^LEVEL_TERRAIN, ok: bool) {
	terrain = &LEVEL_DOC_VALUE.terrain
	span := f32(cells) * cell_size
	origin := [3]f32{-span * 0.5, 0, -span * 0.5}
	if !level_terrain_reserve(terrain, cells, cell_size, height_scale, origin, EXT.allocator) {
		level_log("terrain: could not allocate the heightfield\n", reveal = true)
		return terrain, false
	}
	return terrain, true
}

// level_terrain_finish records the source and selects the fresh terrain, so its
// gizmo appears at once.
@(private)
level_terrain_finish :: proc(terrain: ^LEVEL_TERRAIN, source: string) {
	level_terrain_set_source(terrain, source, EXT.allocator)
	LEVEL.terrain_status_key = ~u64(0)
	LEVEL.splat_status_key = ~u64(0)
}

// level_terrain_read_build reads the Mesh method and LOD controls. A method
// without a builder is refused with a message naming it.
@(private)
level_terrain_read_build :: proc() -> (
	method: LEVEL_TERRAIN_METHOD,
	auto_lod: bool,
	lod_distance: f32,
	ok: bool,
) {
	index := level_get_selected(LEVEL.terrain_method)
	if index < 0 || int(index) >= LEVEL_TERRAIN_METHOD_COUNT {
		level_log("terrain: pick a mesh method\n", reveal = true)
		return {}, false, 0, false
	}
	desc := LEVEL_TERRAIN_METHODS[int(index)]
	if !desc.implemented {
		level_log(
			fmt.tprintf("terrain: the %s mesh builder is not implemented yet\n", desc.label),
			reveal = true,
		)
		return {}, false, 0, false
	}
	buf: [32]u8
	lod, lod_ok := level_terrain_lod_from_text(level_get_text(LEVEL.terrain_lod_box, buf[:]))
	if !lod_ok {
		level_log(
			fmt.tprintf(
				"terrain: LOD distance must be %v..%v m\n",
				LEVEL_TERRAIN_LOD_MIN, LEVEL_TERRAIN_LOD_MAX,
			),
			reveal = true,
		)
		return {}, false, 0, false
	}
	return desc.method, level_get_checked(LEVEL.terrain_auto_lod), lod, true
}

// level_terrain_generate resamples an 8- or 16-bit PNG heightmap into the document
// heightfield. The image is decoded first so a bad file never clears a terrain.
@(private)
level_terrain_generate :: proc(path: string) -> bool {
	cells, cell_size, height_scale, curve, fields_ok := level_terrain_read_fields()
	if !fields_ok do return false
	method, auto_lod, lod_distance, build_ok := level_terrain_read_build()
	if !build_ok do return false

	saved := context.allocator
	img, err := png.load_from_file(path, {}, EXT.allocator)
	context.allocator = saved
	if err != nil {
		level_log(fmt.tprintf("terrain: could not load %s\n", filepath.base(path)), reveal = true)
		return false
	}
	defer image.destroy(img, EXT.allocator)

	if img.width <= 0 || img.height <= 0 || img.channels < 1 {
		level_log("terrain: the heightmap has no pixels\n", reveal = true)
		return false
	}
	if img.depth != 8 && img.depth != 16 {
		level_log("terrain: heightmap must be an 8- or 16-bit PNG\n", reveal = true)
		return false
	}

	terrain, started := level_terrain_start(cells, cell_size, height_scale)
	if !started do return false
	level_terrain_set_method(terrain, method, auto_lod, lod_distance)
	level_terrain_set_height_curve(terrain, curve)

	if !level_terrain_fill(
		terrain, img.pixels[:], img.width, img.height, img.channels, img.depth, curve,
	) {
		level_log("terrain: could not resample the heightmap\n", reveal = true)
		return false
	}

	level_terrain_finish(terrain, path)
	if level_splat_load_sidecar(terrain, EXT.allocator) {
		level_log(fmt.tprintf("terrain: loaded splat beside %s\n", filepath.base(path)))
	}
	level_log(
		fmt.tprintf("terrain: generated %d x %d cells from %s\n", cells, cells, path),
		reveal = true,
	)
	return true
}

// level_hdr_apply_pressed persists the source and queues a live rebake, which the
// renderer consumes on its submit worker.
@(private)
level_hdr_apply_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()

	buf: [512]u8
	path := level_get_text(LEVEL.hdr_box, buf[:])
	if len(path) > 0 && !filepath.is_abs(path) {
		if root, ok := level_project_root(context.temp_allocator); ok {
			if joined, join_err := filepath.join({root, path}, context.temp_allocator);
			   join_err == nil {
				path = joined
			}
		}
	}
	if len(path) > 0 && !os.exists(path) {
		level_log(fmt.tprintf("level: %s does not exist\n", path), reveal = true)
		return
	}

	if !level_project_write({set_hdr = true, environment_hdr = path}) do return
	// Show what was actually written: the file holds the absolute path.
	level_set_text(LEVEL.hdr_box, path)
	level_sync_hdr_selection(path)

	applied := false
	if renderer := EXT.renderer; renderer != nil && renderer.environment_set_source != nil {
		applied = renderer.environment_set_source(raw_data(path), u32(len(path)))
	}
	source := len(path) > 0 ? path : "the automatic source"
	if applied {
		level_log(fmt.tprintf("level: rebaking environment from %s\n", source), reveal = true)
	} else {
		level_log(
			fmt.tprintf("level: saved %s; the renderer could not queue a rebake\n", source),
			reveal = true,
		)
	}
	level_refresh_live_source()
}

@(private)
level_post_save_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	gfx := LEVEL.live_gfx
	if renderer := EXT.renderer; renderer != nil && renderer.graphics_settings != nil {
		renderer.graphics_settings(&gfx)
	}
	wrote := level_project_write({
		set_post = true,
		post = LEVEL.live_post,
		set_gfx = true,
		specular_antialiasing = gfx.specular_antialiasing,
		shadow_pcf_taps = gfx.shadow_pcf_taps,
		shadow_light_angular_deg = gfx.shadow_light_angular_deg,
		shadow_softness = gfx.shadow_softness,
	})
	if !wrote do return
	LEVEL.project_post = LEVEL.live_post
	level_sync_post_status(&LEVEL.live_post)
	level_log("level: post settings saved to config/project.toml\n", reveal = true)
}

@(private)
level_post_reset_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()

	ps: Core.Project_Settings
	if !level_project_read(&ps) do return
	post := level_post_from_settings(ps.renderer_settings)
	LEVEL.project_post = post
	LEVEL.live_post = post
	if renderer := EXT.renderer; renderer != nil && renderer.set_post_settings != nil {
		renderer.set_post_settings(&post)
	}
	level_push_post(&post)

	// Graphics-quality fields live on the same renderer_settings block.
	gfx: Core.Graphics_Settings
	if renderer := EXT.renderer; renderer != nil && renderer.graphics_settings != nil {
		renderer.graphics_settings(&gfx)
	}
	gfx.specular_antialiasing    = ps.renderer_settings.specular_antialiasing
	gfx.shadow_pcf_taps          = ps.renderer_settings.shadow_pcf_taps
	gfx.shadow_light_angular_deg = ps.renderer_settings.shadow_light_angular_deg
	gfx.shadow_softness          = ps.renderer_settings.shadow_softness
	LEVEL.live_gfx = gfx
	if renderer := EXT.renderer; renderer != nil && renderer.set_graphics_settings != nil {
		renderer.set_graphics_settings(&gfx)
	}
	level_push_gfx(&gfx)
	level_log("level: post settings reset to config/project.toml\n", reveal = true)
}

// level_chunks_apply_pressed validates the fields and arms a confirmation; the
// second press writes. An invalid field never arms and never touches the file.
@(private)
level_chunks_apply_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()

	if LEVEL.chunk_pending {
		level_chunks_commit()
		return
	}

	chunk_buf: [32]u8
	cell_buf: [32]u8
	chunk_text := level_get_text(LEVEL.chunk_box, chunk_buf[:])
	cell_text := level_get_text(LEVEL.cell_box, cell_buf[:])

	chunk_size, chunk_ok := level_chunk_size_from_text(chunk_text)
	if !chunk_ok {
		level_log(
			fmt.tprintf(
				"level: chunk size must be a whole number of cells, %d to %d\n",
				LEVEL_CHUNK_SIZE_MIN, LEVEL_CHUNK_SIZE_MAX,
			),
			reveal = true,
		)
		return
	}
	cell_size, cell_ok := level_cell_size_from_text(cell_text)
	if !cell_ok {
		level_log(
			fmt.tprintf("level: cell size must be metres, %v to %v\n", LEVEL_CELL_SIZE_MIN, LEVEL_CELL_SIZE_MAX),
			reveal = true,
		)
		return
	}

	cubic := level_get_checked(LEVEL.cubic_check)
	if level_chunks_match_project(chunk_size, cell_size, cubic) {
		level_chunk_summary(chunk_size, cell_size, false)
		level_log("level: chunk settings are unchanged\n", reveal = true)
		return
	}

	level_chunk_arm(chunk_size, cell_size, cubic)
}

@(private)
level_chunks_commit :: proc() {
	patch := Level_Project_Patch {
		set_chunks = true,
		chunk_size = LEVEL.chunk_size_pending,
		cell_size  = LEVEL.cell_size_pending,
		cubic      = LEVEL.cubic_pending,
	}
	if !level_project_write(patch) do return

	level_log(
		fmt.tprintf(
			"level: chunk settings saved (1 chunk = %v m); rebake maps and restart to apply\n",
			level_chunk_edge(LEVEL.chunk_size_pending, LEVEL.cell_size_pending),
		),
		reveal = true,
	)
	level_chunk_disarm()
	level_load_project_fields()
	level_refresh_chunk_info()
}

@(private)
level_chunks_cancel_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	if !LEVEL.chunk_pending do return

	level_chunk_disarm()
	level_load_project_fields()
	level_log("level: chunk change cancelled\n")
}

// level_chunk_arm freezes the edited values and turns the apply button into the
// confirmation, so the fields on screen are exactly what a confirm writes.
@(private)
level_chunk_arm :: proc(chunk_size: u32, cell_size: f32, cubic: bool) {
	LEVEL.chunk_pending = true
	LEVEL.chunk_size_pending = chunk_size
	LEVEL.cell_size_pending = cell_size
	LEVEL.cubic_pending = cubic

	level_set_enabled(LEVEL.chunk_box, false)
	level_set_enabled(LEVEL.cell_box, false)
	level_set_enabled(LEVEL.cubic_check, false)
	level_set_enabled(LEVEL.chunk_cancel, true)
	level_set_text(LEVEL.chunk_apply, LEVEL_CHUNK_CONFIRM_TEXT)
	level_chunk_summary(chunk_size, cell_size, true)

	level_log(
		fmt.tprintf(
			"level: chunk settings are project-wide (%d cells x %v m = %v m per chunk); " +
			"saved maps keep their grid until rebaked. Press %s to write, or Cancel.\n",
			chunk_size, cell_size, level_chunk_edge(chunk_size, cell_size),
			LEVEL_CHUNK_CONFIRM_TEXT,
		),
		reveal = true,
	)
}

@(private)
level_chunk_disarm :: proc() {
	LEVEL.chunk_pending = false
	level_set_enabled(LEVEL.chunk_box, true)
	level_set_enabled(LEVEL.cell_box, true)
	level_set_enabled(LEVEL.cubic_check, true)
	level_set_enabled(LEVEL.chunk_cancel, false)
	level_set_text(LEVEL.chunk_apply, LEVEL_CHUNK_APPLY_TEXT)
}

@(private)
level_parse_int_range :: proc(text: string, lo, hi: int) -> (int, bool) {
	value, ok := strconv.parse_int(text)
	if !ok || value < lo || value > hi do return 0, false
	return value, true
}

@(private)
level_parse_f32_range :: proc(text: string, lo, hi: f32) -> (f32, bool) {
	value, ok := strconv.parse_f32(text)
	if !ok || !(value >= lo && value <= hi) do return 0, false
	return value, true
}

@(private)
level_chunk_size_from_text :: proc(text: string) -> (u32, bool) {
	value, ok := level_parse_int_range(text, LEVEL_CHUNK_SIZE_MIN, LEVEL_CHUNK_SIZE_MAX)
	return u32(value), ok
}

@(private)
level_cell_size_from_text :: proc(text: string) -> (f32, bool) {
	return level_parse_f32_range(text, LEVEL_CELL_SIZE_MIN, LEVEL_CELL_SIZE_MAX)
}

@(private)
level_terrain_cells_from_text :: proc(text: string) -> (u32, bool) {
	value, ok := level_parse_int_range(text, LEVEL_TERRAIN_CELLS_MIN, LEVEL_TERRAIN_CELLS_MAX)
	return u32(value), ok
}

@(private)
level_terrain_cell_from_text :: proc(text: string) -> (f32, bool) {
	return level_parse_f32_range(text, LEVEL_TERRAIN_CELL_MIN, LEVEL_TERRAIN_CELL_MAX)
}

@(private)
level_terrain_height_from_text :: proc(text: string) -> (f32, bool) {
	return level_parse_f32_range(text, LEVEL_TERRAIN_HEIGHT_MIN, LEVEL_TERRAIN_HEIGHT_MAX)
}

@(private)
level_terrain_lod_from_text :: proc(text: string) -> (f32, bool) {
	return level_parse_f32_range(text, LEVEL_TERRAIN_LOD_MIN, LEVEL_TERRAIN_LOD_MAX)
}

@(private)
level_chunks_match_project :: proc(chunk_size: u32, cell_size: f32, cubic: bool) -> bool {
	ps: Core.Project_Settings
	if !level_project_read(&ps) do return false
	return ps.spatial_settings.chunk_size == chunk_size &&
	       abs(ps.spatial_settings.cell_size - cell_size) < 0.0001 &&
	       ps.spatial_settings.cubic == cubic
}

@(private)
level_free_presets :: proc() {
	for path in LEVEL.hdr_presets do delete(path, EXT.allocator)
	delete(LEVEL.hdr_presets)
	for name in LEVEL.hdr_names do delete(name, EXT.allocator)
	delete(LEVEL.hdr_names)
	LEVEL.hdr_presets = nil
	LEVEL.hdr_names = nil
	level_string_own(&LEVEL.hdr_live, "", EXT.allocator)
	level_string_own(&LEVEL.sculpt_status_text, "", EXT.allocator)
}

// level_discover_hdr_presets lists the project's assets/env images for the
// cubemap combo. The list is built once per panel build.
@(private)
level_discover_hdr_presets :: proc() {
	dir := level_env_dir(EXT.allocator)
	if len(dir) == 0 do return

	entries, read_err := os.read_all_directory_by_path(dir, EXT.allocator)
	if read_err != nil do return
	defer {
		for e in entries do os.file_info_delete(e, EXT.allocator)
		delete(entries, EXT.allocator)
	}

	LEVEL.hdr_presets = make([dynamic]string, 0, 8, EXT.allocator)
	LEVEL.hdr_names = make([dynamic]string, 0, 8, EXT.allocator)
	for e in entries {
		if e.type != .Regular do continue
		if !level_is_hdr_file(e.name) do continue
		full, join_err := filepath.join({dir, e.name}, EXT.allocator)
		if join_err != nil do continue
		append(&LEVEL.hdr_presets, full)
		append(&LEVEL.hdr_names, strings.clone(e.name, EXT.allocator))
	}
}

@(private)
level_is_hdr_file :: proc(name: string) -> bool {
	return strings.has_suffix(name, ".hdr") || strings.has_suffix(name, ".exr") ||
	       strings.has_suffix(name, ".HDR") || strings.has_suffix(name, ".EXR")
}

@(private)
level_env_dir :: proc(allocator: mem.Allocator) -> string {
	root, ok := level_project_root(allocator)
	if !ok do return ""
	joined, join_err := filepath.join({root, "assets", "env"}, allocator)
	if join_err != nil do return ""
	return joined
}

// Level_Project_Patch selects the project.toml fields a write replaces; every
// other field keeps the value the file already holds.
@(private)
Level_Project_Patch :: struct {
	set_hdr:         bool,
	environment_hdr: string,

	set_chunks: bool,
	chunk_size: u32,
	cell_size:  f32,
	cubic:      bool,

	set_post: bool,
	post:     Core.Renderer_Post_Settings,

	// Graphics-quality fields (top-level renderer settings, not the post chain).
	set_gfx:                  bool,
	specular_antialiasing:    bool,
	shadow_pcf_taps:          u32,
	shadow_light_angular_deg: f32,
	shadow_softness:          f32,
}

@(private)
level_project_root :: proc(allocator: mem.Allocator) -> (string, bool) {
	exe_dir, dir_err := os.get_executable_directory(allocator)
	if dir_err != nil do return "", false
	root, root_err := filepath.join({exe_dir, "..", ".."}, allocator)
	if root_err != nil do return "", false
	cleaned, clean_err := filepath.clean(root, allocator)
	if clean_err != nil do return root, true
	return cleaned, true
}

@(private)
level_project_config_path :: proc(allocator: mem.Allocator) -> (string, bool) {
	root, ok := level_project_root(allocator)
	if !ok do return "", false
	path, join_err := filepath.join({root, "config", "project.toml"}, allocator)
	if join_err != nil do return "", false
	return path, true
}

// level_project_read loads config/project.toml into `out` on the frame's temp
// arena, so `out` is valid only until the frame ends.
@(private)
level_project_read :: proc(out: ^Core.Project_Settings) -> bool {
	path, ok := level_project_config_path(context.temp_allocator)
	if !ok do return false
	return level_project_read_file(path, out)
}

@(private)
level_project_write :: proc(patch: Level_Project_Patch) -> bool {
	path, ok := level_project_config_path(context.temp_allocator)
	if !ok {
		level_log("level: could not resolve config/project.toml\n", reveal = true)
		return false
	}
	return level_project_write_file(path, patch)
}

// level_project_read_file and level_project_write_file own the file-level
// contract; everything they allocate comes from the frame's temp arena.
@(private)
level_project_read_file :: proc(path: string, out: ^Core.Project_Settings) -> bool {
	old := context.allocator
	context.allocator = context.temp_allocator
	defer context.allocator = old
	return Core.load_project_settings_into(out, path)
}

// level_project_write_file loads the file first: writing a whole-file snapshot
// from the boot settings would revert a field another surface changed.
@(private)
level_project_write_file :: proc(path: string, patch: Level_Project_Patch) -> bool {
	old := context.allocator
	context.allocator = context.temp_allocator
	defer context.allocator = old

	next: Core.Project_Settings
	if !Core.load_project_settings_into(&next, path) {
		level_log("level: could not read config/project.toml\n", reveal = true)
		return false
	}

	if patch.set_hdr do next.renderer_settings.environment_hdr = patch.environment_hdr
	if patch.set_chunks {
		next.spatial_settings.chunk_size = patch.chunk_size
		next.spatial_settings.cell_size  = patch.cell_size
		next.spatial_settings.cubic      = patch.cubic
	}
	if patch.set_post do level_post_into_settings(&next.renderer_settings, patch.post)
	if patch.set_gfx {
		next.renderer_settings.specular_antialiasing    = patch.specular_antialiasing
		next.renderer_settings.shadow_pcf_taps          = patch.shadow_pcf_taps
		next.renderer_settings.shadow_light_angular_deg = patch.shadow_light_angular_deg
		next.renderer_settings.shadow_softness          = patch.shadow_softness
	}

	if !Core.save_project_settings_into(&next, path) {
		level_log(fmt.tprintf("level: could not write %s\n", path), reveal = true)
		return false
	}
	return true
}

// level_log appends one line to the editor terminal. `reveal` shows the panel
// first, so an action result is never written to a hidden console.
@(private)
level_log :: proc(text: string, reveal := false) {
	ep := EXT.ep
	if ep == nil do return
	if reveal && ep.reveal_terminal != nil do ep.reveal_terminal(ep.instance)
	if ep.log == nil do return
	ep.log(ep.instance, Core.Editor_String{data = raw_data(text), len = u32(len(text))})
}
