// The Level Tools panel: per-level HDR source (applied live), the live post
// chain with save/reset against config/project.toml, the chunk configuration
// with read-only inspection, and the terrain, splat, sculpt and brush sections.
package BF_Editor_Level

import "base:runtime"
import "core:fmt"
import "core:image"
import "core:image/png"
import "core:log"
import "core:math"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:time"
import Core "../../Core"
import CoreEditor "../../Core/Editor"
import CoreUI "../../Core/UI"
import CGUI "../../Modules/BF_UI/facade"
import Optics "../../Shared/Optics_ABI"
import ProjectIO "../../Core/Project_IO"
import mth "../../Core/BF_Math"
import formats "../../Shared/Asset_Formats"

LEVEL_PAD           :: f32(6)
LEVEL_HEADER        :: CoreUI.UI_WIDGET_HEADER_HEIGHT
LEVEL_CONTENT_MIN_W :: f32(160)
// LEVEL_PANEL_MIN_W is the layout floor the panel declares to the editor: the
// content column plus the pad and scroll bar.
LEVEL_PANEL_MIN_W   :: f32(240)
LEVEL_DIALOG_HDR       :: "level/hdr"
LEVEL_DIALOG_HEIGHTMAP :: "level/heightmap"
LEVEL_DIALOG_MATERIAL  :: "level/material"
LEVEL_DIALOG_PREFAB    :: "level/prefab"
LEVEL_DIALOG_TERRAIN_GRAPH :: "level/terrain_graph"
LEVEL_DIALOG_PREFAB_LOAD   :: "level/prefab_load"
LEVEL_DIALOG_PREFAB_SAVE   :: "level/prefab_save"
LEVEL_DIALOG_PREFAB_SOURCE :: "level/prefab_source"
LEVEL_DIALOG_SLAYER        :: "level/slayer"
LEVEL_DIALOG_BRUSH_SOURCE  :: "level/brush_source"
LEVEL_DIALOG_SOCKET_PREVIEW :: "level/socket_preview"

@(private)
LEVEL_SCROLL_STYLE := CoreUI.UI_Widget_Style {
	has_anchors = true,
	anchors     = {0, 0, 1, 1},
	blank       = true,
}

@(private)
LEVEL_COLUMN_STYLE := CoreUI.UI_Widget_Style {
	blank          = true,
	no_margin      = true,
	has_separation = true,
	separation     = 3,
	min_size       = {LEVEL_CONTENT_MIN_W, 0},
	shrink_weight  = 1,
}

@(private)
LEVEL_LABEL_STYLE := CoreUI.UI_Widget_Style {
	no_margin     = true,
	min_size      = {0, 15},
	size_flags_h  = CoreUI.UI_SIZE_FILL,
	shrink_weight = 1,
	text          = {size = 11, valign = 1, clip = true, overrun = 1},
}

@(private)
LEVEL_NOTE_STYLE := CoreUI.UI_Widget_Style {
	no_margin     = true,
	min_size      = {0, 13},
	size_flags_h  = CoreUI.UI_SIZE_FILL,
	shrink_weight = 1,
	text          = {size = 10, valign = 1, clip = true, overrun = 1},
}

// Controls and buttons drop the theme's vertical padding so a row is the text
// height plus one pixel each side, not a full themed button.
@(private)
LEVEL_CONTROL_STYLE := CoreUI.UI_Widget_Style {
	min_size      = {0, 18},
	size_flags_h  = CoreUI.UI_SIZE_FILL,
	shrink_weight = 1,
	has_margin    = true,
	margin        = {3, 0, 3, 0},
	text          = {size = 11, clip = true, overrun = 1},
}

@(private)
LEVEL_BUTTON_STYLE := LEVEL_CONTROL_STYLE

@(private)
LEVEL_ROW_STYLE := CoreUI.UI_Widget_Style {
	blank          = true,
	no_margin      = true,
	has_separation = true,
	separation     = 3,
	min_size       = {0, 18},
	size_flags_h   = CoreUI.UI_SIZE_FILL,
	shrink_weight  = 1,
}

@(private)
LEVEL_ROW_BUTTON_STYLE := CoreUI.UI_Widget_Style {
	min_size      = {0, 18},
	size_flags_h  = CoreUI.UI_SIZE_FILL | CoreUI.UI_SIZE_EXPAND,
	shrink_weight = 1,
	has_margin    = true,
	margin        = {3, 0, 3, 0},
	text          = {size = 11, align = 1, clip = true, overrun = 1},
}

@(private)
LEVEL_FIELD_STYLE := CoreUI.UI_Widget_Style {
	min_size      = {0, 18},
	size_flags_h  = CoreUI.UI_SIZE_FILL | CoreUI.UI_SIZE_EXPAND,
	shrink_weight = 1,
	has_margin    = true,
	margin        = {3, 0, 3, 0},
	text          = {size = 11},
}

@(private)
LEVEL_ROW_LABEL_STYLE := CoreUI.UI_Widget_Style {
	no_margin     = true,
	min_size      = {56, 18},
	shrink_weight = 1,
	text          = {size = 11, valign = 1, clip = true, overrun = 1},
}

@(private)
LEVEL_PORTAL_ROW_LABEL_STYLE := CoreUI.UI_Widget_Style {
	no_margin     = true,
	min_size      = {56, 18},
	size_flags_h  = CoreUI.UI_SIZE_FILL | CoreUI.UI_SIZE_EXPAND,
	shrink_weight = 1,
	text          = {size = 11, valign = 1, clip = true, overrun = 1},
}

@(private)
LEVEL_PORTAL_REMOVE_STYLE := CoreUI.UI_Widget_Style {
	min_size      = {56, 18},
	shrink_weight = 1,
	has_margin    = true,
	margin        = {3, 0, 3, 0},
	text          = {size = 11, align = 1, clip = true, overrun = 1},
}

@(private)
LEVEL_CHECK_STYLE := CoreUI.UI_Widget_Style {
	min_size      = {0, 18},
	size_flags_h  = CoreUI.UI_SIZE_FILL,
	shrink_weight = 1,
	has_margin    = true,
	margin        = {0, 0, 0, 0},
	text          = {size = 11, clip = true, overrun = 1},
}

// A section is a header button plus a body box. Collapsing detaches the body,
// which removes it from the flow and keeps the collapsed subtree out of the
// measure pass. (Hiding alone now also drops it from the flow, but detaching
// saves the measure work for content that cannot be seen.)
@(private)
LEVEL_SECTION_STYLE := CoreUI.UI_Widget_Style {
	blank          = true,
	no_margin      = true,
	has_separation = true,
	separation     = 3,
	size_flags_h   = CoreUI.UI_SIZE_FILL,
	shrink_weight  = 1,
}

@(private)
LEVEL_BODY_STYLE := CoreUI.UI_Widget_Style {
	blank          = true,
	no_margin      = true,
	has_separation = true,
	separation     = 3,
	size_flags_h   = CoreUI.UI_SIZE_FILL,
	shrink_weight  = 1,
}

@(private)
LEVEL_SECTION_HEADER_STYLE := CoreUI.UI_Widget_Style {
	min_size      = {0, 14},
	size_flags_h  = CoreUI.UI_SIZE_FILL,
	shrink_weight = 1,
	has_margin    = true,
	margin        = {3, 0, 3, 0},
	text          = {size = 10, valign = 1, clip = true, overrun = 1},
}

// Compact horizontal rows used by the Inspector sculpt page: label, control,
// readout share one line and shrink down to their floors instead of spilling.
@(private)
LEVEL_TIGHT_ROW_STYLE := CoreUI.UI_Widget_Style {
	blank          = true,
	no_margin      = true,
	has_separation = true,
	separation     = 3,
	min_size       = {0, 18},
	size_flags_h   = CoreUI.UI_SIZE_FILL,
	shrink_weight  = 1,
}

@(private)
LEVEL_TIGHT_LABEL_STYLE := CoreUI.UI_Widget_Style {
	no_margin     = true,
	min_size      = {56, 16},
	shrink_weight = 1,
	text          = {size = 10, valign = 1, clip = true, overrun = 1},
}

@(private)
LEVEL_TIGHT_CONTROL_STYLE := CoreUI.UI_Widget_Style {
	min_size      = {48, 16},
	size_flags_h  = CoreUI.UI_SIZE_FILL | CoreUI.UI_SIZE_EXPAND,
	shrink_weight = 1,
	no_margin     = true,
}

@(private)
LEVEL_TIGHT_READOUT_STYLE := CoreUI.UI_Widget_Style {
	no_margin = true,
	min_size  = {34, 16},
	text      = {size = 10, valign = 1, align = 2, clip = true, overrun = 1},
}

@(private)
LEVEL_TIGHT_FIELD_STYLE := CoreUI.UI_Widget_Style {
	min_size      = {48, 16},
	size_flags_h  = CoreUI.UI_SIZE_FILL | CoreUI.UI_SIZE_EXPAND,
	shrink_weight = 1,
	has_margin    = true,
	margin        = {2, 0, 2, 0},
	text          = {size = 10},
}

LEVEL_SECTION :: enum u8 {
	Environment,
	Atmosphere,
	Climate_Weather,
	Post,
	Volumetric_Fog,
	Chunks,
	Terrain,
	Splat,
	Sculpting,
	Splines,
	PCG,
	Prefabs,
	Layers,
	Validation,
	Optics,
}
LEVEL_SECTION_COUNT :: 15

// LEVEL_HIERARCHY_KIND tags each tree row: MapDB entities, authoring brushes or
// the synthetic group that holds the brushes.
LEVEL_HIERARCHY_KIND :: enum u8 {
	Entity,
	Brush,
	Group,
	Component,
	System,
	Spline,
	SplinePoint,
	Generator,
	PrefabInstance,
	Socket,
	Layer,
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

// LEVEL_BRUSH_FIELDS edits the single selected brush's default material key.
// The widgets stay hidden for zero or multiple selection.
@(private)
LEVEL_BRUSH_FIELDS :: struct {
	visible:       bool,
	texture_label: u64,
	texture_box:   u64,
	source_label:   u64,
	source_box:     u64,
	source_browse:  u64,
	source_visible: bool,
	edit_active:   bool,
	edit_id:       CoreEditor.Level_Object_ID,
	edit_before:   LEVEL_BRUSH_STATE,
}

// LEVEL_BRUSH_FACE_FIELDS edits one face of the single selected brush. The
// widgets stay hidden for zero or multiple selection or a brush with no faces.
@(private)
LEVEL_BRUSH_FACE_FIELDS :: struct {
	visible:         bool,
	combo_label:     u64,
	face_combo:      u64,
	face_last:       i32,
	face_brush_id:   CoreEditor.Level_Object_ID,
	face_id:         u32,
	face_sig:        u64,
	material_label:  u64,
	material_box:    u64,
	material_combo_label: u64,
	material_combo:       u64,
	material_last:        i32,
	material_sig:         u64,
	uv_u_label:      u64,
	uv_u_row:        u64,
	uv_u:            [3]u64,
	uv_u_axis:       [3]u64,
	uv_v_label:      u64,
	uv_v_row:        u64,
	uv_v:            [3]u64,
	uv_v_axis:       [3]u64,
	uv_scale_label:  u64,
	uv_scale_row:    u64,
	uv_scale:        [2]u64,
	uv_scale_axis:   [2]u64,
	uv_offset_label: u64,
	uv_offset_row:   u64,
	uv_offset:       [2]u64,
	uv_offset_axis:  [2]u64,
	uv_rot_label:    u64,
	uv_rot_box:      u64,
	apply_all:       u64,
	reset_uv:        u64,
	rotate_left:     u64,
	rotate_right:    u64,
	flip_u:          u64,
	flip_v:          u64,
	fit_uv:          u64,
	fit_aspect:      u64,
	align_uv:        u64,
	snap_face:       u64,
	justify_u:       u64,
	justify_v:       u64,
	unwrap_uv:       u64,
}

// LEVEL_BRUSH_EDIT_FIELDS holds the selected sub-element indices of the single
// selected brush, shared by the viewport handles and the context menu.
@(private)
LEVEL_BRUSH_EDIT_FIELDS :: struct {
	brush_id:         CoreEditor.Level_Object_ID,
	vertex_last:      i32,
	edge_last:        i32,
	edge_second_last: i32,
}

// LEVEL_SPLINE_FIELDS edits the selected spline's transform/label/tags and the
// selected control point's numeric fields.
@(private)
LEVEL_SPLINE_FIELDS :: struct {
	transform_visible: bool,
	space_label:       u64,
	space_combo:       u64,
	space_last:        i32,
	origin_label:      u64,
	origin_row:        u64,
	origin:            [3]u64,
	origin_axis:       [3]u64,
	rot_label:         u64,
	rot_row:           u64,
	rot:               [4]u64,
	rot_axis:          [4]u64,
	parent_label:      u64,
	parent_box:        u64,
	label_label:       u64,
	label_box:         u64,
	tags_label:        u64,
	tags_box:          u64,
	visible:           bool,
	pos_label:         u64,
	pos_row:          u64,
	pos:              [3]u64,
	pos_axis:         [3]u64,
	in_label:         u64,
	in_row:           u64,
	in_tangent:       [3]u64,
	in_axis:          [3]u64,
	out_label:        u64,
	out_row:          u64,
	out_tangent:      [3]u64,
	out_axis:         [3]u64,
	width_label:      u64,
	width_box:        u64,
	roll_label:       u64,
	roll_box:         u64,
	mode_label:       u64,
	mode_combo:       u64,
	mode_last:        i32,
	sync_spline_id:   CoreEditor.Level_Object_ID,
	sync_point_index: int,
	edit_active:      bool,
	edit_spline_id:   CoreEditor.Level_Object_ID,
	edit_point_index: int,
	edit_before:      LEVEL_SPLINE,
	edit_network:     bool,
	edit_before_all:  []LEVEL_SPLINE,
	edit_before_branches: []LEVEL_SPLINE_BRANCH,
}

@(private)
LEVEL_PREFAB_FIELDS :: struct {
	visible:     bool,
	pos_label:   u64,
	pos_row:     u64,
	pos:         [3]u64,
	pos_axis:    [3]u64,
	rot_label:   u64,
	rot_row:     u64,
	rot:         [4]u64,
	rot_axis:    [4]u64,
	scale_label: u64,
	scale_row:   u64,
	scale:       [3]u64,
	scale_axis:  [3]u64,
	edit_active: bool,
	edit_id:     CoreEditor.Level_Object_ID,
	edit_before: LEVEL_PREFAB_INSTANCE,
}

@(private)
LEVEL_PREFAB_OVERRIDE_FIELDS :: struct {
	status:       u64,
	node_label:   u64,
	node_combo:   u64,
	node_last:    i32,
	name_label:   u64,
	name_box:     u64,
	set_name:     u64,
	asset_label:  u64,
	asset_box:    u64,
	set_asset:    u64,
	pos_label:    u64,
	pos_row:      u64,
	pos:          [3]u64,
	pos_axis:     [3]u64,
	rot_label:    u64,
	rot_row:      u64,
	rot:          [4]u64,
	rot_axis:     [4]u64,
	scale_label:  u64,
	scale_row:    u64,
	scale:        [3]u64,
	scale_axis:   [3]u64,
	set_transform: u64,
	bounds_label: u64,
	bounds_row:   u64,
	bounds:       [6]u64,
	bounds_axis:  [6]u64,
	set_bounds:   u64,
	light_label:  u64,
	light_kind_label: u64,
	light_kind:   u64,
	light_color_label: u64,
	light_color_row: u64,
	light_color:  [3]u64,
	light_intensity_label: u64,
	light_intensity: u64,
	light_range_label: u64,
	light_range:  u64,
	light_cone_label: u64,
	light_cone_row: u64,
	light_inner:  u64,
	light_outer:  u64,
	light_shadow: u64,
	set_light:    u64,
	clear:        u64,
	prefab:       PREFAB,
	prefab_valid: bool,
	prefab_key:   u64,
}

@(private)
LEVEL_UI :: struct {
	scroll: u64,
	column: u64,

	last_content_w: f32,

	// Standalone PCG panel.
	pcg_scroll:             u64,
	pcg_column:             u64,
	pcg_last_content_w:     f32,

	// Inspector tab with compact sculpt controls.
	sculpt_page:         u64,
	sculpt_scroll:       u64,
	sculpt_column:       u64,
	sculpt_last_content_w: f32,

	// Inspector tab for brush material and planar UV editing.
	uv_page:           u64,
	uv_scroll:         u64,
	uv_column:         u64,
	uv_last_content_w: f32,
	uv_editor:         LEVEL_UV_EDITOR,

	// Inspector tab for level socket authoring.
	socket_page:           u64,
	socket_scroll:         u64,
	socket_column:         u64,
	socket_last_content_w: f32,

	// Inspector tab for Culling Portal cull lists.
	portal_page:           u64,
	portal_scroll:         u64,
	portal_column:         u64,
	portal_last_content_w: f32,
	portal_status:         u64,
	portal_note:           u64,
	portal_add:            u64,
	portal_add_row:        u64,
	portal_add_box:        u64,
	portal_add_text:       u64,
	portal_list:           u64,
	portal_selected_entity: u32,
	portal_list_signature:  u64,
	portal_auto_entity:     u32,
	portal_auto_valid:      bool,
	portal_object_entity:    u32,
	portal_object_signature: u64,
	portal_object_mode:      bool,

	sections: [LEVEL_SECTION_COUNT]LEVEL_SECTION_STATE,
	section_scroll_pending: bool,
	section_scroll_target:  LEVEL_SECTION,
	section_scroll_wait:    int,

	// Tool buttons gated by the mode registry (Modes.odin).
	terrain_shelved: [1]u64,
	terrain_live:    [14]u64,
	sculpt_tools:    [23]u64,
	decal_stamp:     u64,
	decal_clear:     u64,
	geometry_context: u64,
	geometry_context_pointer:     [2]f32,
	geometry_context_has_pointer: bool,
	brush_select_mode: LEVEL_BRUSH_SELECT_MODE,
	select_method: LEVEL_BRUSH_SELECT_METHOD,
	select_method_button:       u64,
	select_method_context:      u64,
	select_method_button_last:  i32,
	select_method_rect:         [4]f32,
	brush_mode_buttons:         [LEVEL_BRUSH_SELECT_MODE_COUNT]u64,
	brush_mode_icon_textures:   [LEVEL_BRUSH_SELECT_MODE_COUNT]u32,
	brush_mode_button_last:     i32,
	brush_bar_rect:             [4]f32,
	// Brush material picker source: names parsed from the project's materials.bmat.
	material_palette:        [dynamic]string,
	material_palette_loaded: bool,
	brush_fields:      LEVEL_BRUSH_FIELDS,
	brush_face_fields: LEVEL_BRUSH_FACE_FIELDS,
	brush_edit_fields: LEVEL_BRUSH_EDIT_FIELDS,
	socket_fields: LEVEL_SOCKET_FIELDS,
	brush_elem_brush_id: CoreEditor.Level_Object_ID,
	brush_elem_vertices: [dynamic]int,
	brush_elem_edges:    [dynamic]int,
	brush_elem_faces:    [dynamic]u32,
	brush_viewport_pending:      bool,
	brush_viewport_dragging:     bool,
	brush_viewport_pane:         int,
	brush_viewport_rect:         [4]f32,
	brush_viewport_start_pointer: [2]f32,
	brush_viewport_plane_point:  [3]f32,
	brush_viewport_plane_normal: [3]f32,
	brush_viewport_start_hit:    [3]f32,
	brush_viewport_start_states: [dynamic]LEVEL_BRUSH_STATE,

	brush_handle_pending:           bool,
	brush_handle_dragging:          bool,
	brush_handle_kind:              LEVEL_BRUSH_HANDLE_KIND,
	brush_handle_index:             int,
	brush_handle_brush_id:          CoreEditor.Level_Object_ID,
	brush_handle_pane:              int,
	brush_handle_rect:              [4]f32,
	brush_handle_start_pointer:     [2]f32,
	brush_handle_plane_point:       [3]f32,
	brush_handle_plane_normal:      [3]f32,
	brush_handle_start_hit:         [3]f32,
	brush_handle_start_local_a:     [3]f32,
	brush_handle_start_local_b:     [3]f32,
	brush_handle_face_id:           u32,
	brush_handle_face_normal:       [3]f32,
	brush_handle_face_screen:       [2]f32,
	brush_handle_face_fallback:     f32,
	brush_handle_start_state:       LEVEL_BRUSH_STATE,
	brush_handle_start_state_valid: bool,
	brush_handle_local_delta:       [3]f32,
	brush_marquee_pending:          bool,
	brush_marquee_active:           bool,
	brush_marquee_widget:           u64,
	brush_marquee_start:            [2]f32,
	brush_marquee_current:          [2]f32,
	brush_marquee_pane:             int,
	brush_marquee_rect:             [4]f32,
	brush_marquee_additive:         bool,
	brush_marquee_toggle:           bool,
	brush_marquee_subtract:         bool,
	brush_lasso_points:             [LEVEL_BRUSH_LASSO_MAX_POINTS][2]f32,
	brush_lasso_count:              int,

	// PCG authoring section.
	hierarchy_generator_signature: u64,
	selected_generator_id:  CoreEditor.Level_Object_ID,
	selected_generator_ids: [dynamic]CoreEditor.Level_Object_ID,

	// Prefab instance authoring section.
	hierarchy_prefab_signature: u64,
	hierarchy_socket_signature: u64,
	hierarchy_layer_signature:  u64,
	selected_socket_id:         CoreEditor.Level_Object_ID,
	selected_layer_id:          CoreEditor.Level_Object_ID,
	layer_status:               u64,
	layer_add:                  u64,
	layer_remove:               u64,
	layer_combo:                u64,
	layer_name_box:             u64,
	layer_visible_check:        u64,
	layer_locked_check:         u64,
	layer_assign:               u64,
	layer_clear_assign:         u64,
	layer_fields:               LEVEL_LAYER_FIELDS,
	selected_prefab_id:         CoreEditor.Level_Object_ID,
	prefab_status:              u64,
	prefab_place:               u64,
	prefab_delete:              u64,
	prefab_fields:              LEVEL_PREFAB_FIELDS,
	prefab_override_fields:     LEVEL_PREFAB_OVERRIDE_FIELDS,
	prefab_place_point:         [3]f32,
	prefab_place_have:          bool,
	prefab_author:              PREFAB,
	prefab_author_active:       bool,
	prefab_author_path:         string,
	prefab_author_status:       u64,
	prefab_author_name_box:     u64,
	prefab_author_node_kind:    u64,
	prefab_author_node_name:    u64,
	prefab_author_node_parent:  u64,
	prefab_author_node_source:  u64,
	prefab_author_pick_source:  u64,
	prefab_author_add_node:     u64,
	prefab_author_new:          u64,
	prefab_author_load:         u64,
	prefab_author_save:         u64,
	prefab_author_unpack:       u64,
	validation_status:          u64,
	validation_run:             u64,
	validation_build_status:    u64,
	validation_build:           u64,
	last_spline_id:        CoreEditor.Level_Object_ID,
	pcg_status:            u64,
	pcg_add:               u64,
	pcg_delete:            u64,
	pcg_duplicate:         u64,
	pcg_evaluate:          u64,
	pcg_shape:             u64,
	pcg_shape_last:        i32,
	pcg_shape_generator:   CoreEditor.Level_Object_ID,
	pcg_name_box:          u64,
	pcg_seed_box:          u64,
	pcg_fields_generator:  CoreEditor.Level_Object_ID,
	pcg_open_graph:        u64,
	pcg_preview_check:     u64,
	pcg_preview_bounds:    u64,
	pcg_preview_spacing:   u64,
	pcg_preview_applied:   u64,
	pcg_preview_excluded:  u64,
	pcg_preview_density:   u64,
	pcg_preview_splat:     u64,
	pcg_preview_generator: CoreEditor.Level_Object_ID,
	pcg_preview_flags_last: bit_set[LEVEL_PCG_PREVIEW_FLAG; u8],
	pcg_ghost_all:         u64,
	pcg_ghost_status:      u64,
	pcg_spline_status:     u64,
	pcg_bind_spline:       u64,
	pcg_clear_spline:      u64,
	pcg_graph_status:      u64,
	pcg_node_debug:        u64,
	pcg_attribute_picker:  u64,
	pcg_attribute_status:  u64,
	pcg_attribute_generator: CoreEditor.Level_Object_ID,
	pcg_attribute_last:    i32,
	pcg_attribute_key:     u64,
	pcg_pick_graph:        u64,
	pcg_param_status:      u64,
	pcg_param_name_box:    u64,
	pcg_param_value_box:   u64,
	pcg_param_set:         u64,
	pcg_param_reset:       u64,
	pcg_asset_status:      u64,
	pcg_add_asset:         u64,
	pcg_reimport_assets:   u64,
	pcg_clear_assets:      u64,
	pcg_policy:            u64,
	pcg_policy_last:       i32,
	pcg_policy_generator:  CoreEditor.Level_Object_ID,
	pcg_commit:            u64,
	pcg_clear_overrides:   u64,
	pcg_committed_status:  u64,
	pcg_handle_status:     u64,
	pcg_handle_axis:       u64,
	pcg_handle_delta:      u64,
	pcg_handle_apply:      u64,
	pcg_runtime_policy:    u64,
	pcg_runtime_policy_last: i32,
	pcg_runtime_policy_generator: CoreEditor.Level_Object_ID,
	pcg_partition_cell:    u64,
	pcg_partition_generator: CoreEditor.Level_Object_ID,
	pcg_override_status:   u64,
	pcg_override_picker:   u64,
	pcg_override_picker_last: i32,
	pcg_override_generator: CoreEditor.Level_Object_ID,
	pcg_override_key:      u64,
	pcg_override_move_box: u64,
	pcg_override_move:     u64,
	pcg_override_rotate_box: u64,
	pcg_override_rotate:   u64,
	pcg_override_scale_box: u64,
	pcg_override_scale:    u64,
	pcg_override_variant_box: u64,
	pcg_override_variant:  u64,
	pcg_override_delete:   u64,

	// Spline authoring section.
	spline_status:         u64,
	spline_branch_status:  u64,
	spline_add:            u64,
	spline_delete:         u64,
	spline_duplicate:      u64,
	spline_add_point:      u64,
	spline_delete_point:   u64,
	spline_close:          u64,
	spline_reverse:        u64,
	spline_split:          u64,
	spline_join:           u64,
	spline_branch_add:     u64,
	spline_branch_connect: u64,
	spline_branch_disconnect: u64,
	spline_branch_sync:    u64,
	spline_branch_radius:  u64,
	spline_snap:           u64,
	spline_snap_mesh:      u64,
	spline_mesh_radius:    u64,
	spline_terrain_mode:   u64,
	spline_apply_terrain:  u64,
	spline_terrain_width:  u64,
	spline_terrain_strength: u64,
	spline_terrain_offset: u64,
	spline_paint_splat:    u64,
	spline_clear_splat:    u64,
	spline_splat_layer:    u64,
	spline_offset_label:   u64,
	spline_offset_row:     u64,
	spline_offset:         [3]u64,
	spline_offset_axis:    [3]u64,
	spline_offset_apply:   u64,
	spline_fields:         LEVEL_SPLINE_FIELDS,
	spline_overlay_active: bool,

	terrain_chunks_box:     u64,
	terrain_size_label:     u64,
	// Terrain sculpted/surface state.
	terrain_size_text:      [64]u8,
	terrain_size_len:       int,
	terrain_pages_label:    u64,
	terrain_pages_text:     [160]u8,
	terrain_pages_len:      int,
	terrain_cell_box:       u64,
	terrain_height_box:     u64,
	terrain_curve_combo:    u64,
	terrain_heightmap:      u64,
	terrain_fields_key:     u64,
	terrain_auto_lod:       u64,
	terrain_lod_box:        u64,
	terrain_detail:         LEVEL_SLIDER,
	terrain_regenerate:     u64,
	terrain_region_label:   u64,
	terrain_region_add:     u64,
	terrain_region_remove:  u64,
	terrain_region_next:    u64,
	terrain_new:            u64,
	terrain_clear_deform:   u64,
	terrain_delete:         u64,
	terrain_grid:           u64,
	terrain_collider_check: u64,
	terrain_collider_status: u64,
	terrain_collider_enabled: bool,
	terrain_region_combo:   u64,
	terrain_region_last:    i32,
	terrain_region_sig:     u64,
	terrain_region_name_box: u64,
	terrain_region_name_id: u64,
	terrain_region_duplicate: u64,
	terrain_region_resize:  u64,


	// Sculpting: the mode-scoped brush controls and the last viewport hit.
	sculpt_tool_active: LEVEL_SCULPT_TOOL,
	sculpt_tool_buttons: [LEVEL_SCULPT_TOOL_COUNT]u64,
	sculpt_tool_button_last: LEVEL_SCULPT_TOOL,
	sculpt_radius:      LEVEL_SLIDER,
	sculpt_strength:    LEVEL_SLIDER,
	sculpt_falloff:     LEVEL_SLIDER,
	sculpt_noise_amp:   LEVEL_SLIDER,
	sculpt_noise_freq:  LEVEL_SLIDER,
	sculpt_noise_octaves: u64,
	sculpt_seed:        u64,
	sculpt_rim_offset:  LEVEL_SLIDER,
	sculpt_rim_width:   LEVEL_SLIDER,
	sculpt_rim_gain:    LEVEL_SLIDER,
	sculpt_max_depth:   LEVEL_SLIDER,
	sculpt_rule_layer:  u64,
	sculpt_rule_layer_last: i32,
	sculpt_rule_softness: LEVEL_SLIDER,
	sculpt_rule_depth:  LEVEL_SLIDER,
	sculpt_rule_key:    u64,
	sculpt_rule_syncing: bool,
	sculpt_status:      u64,
	sculpt_status_text: string,
	sculpt_point:       [3]f32,
	sculpt_hit:         bool,
	sculpt_stroking:    bool,
	sculpt_last_tick:   time.Tick,
	sculpt_undo_before:    []f32,
	sculpt_undo_region_id: u64,
	decal_radius:       LEVEL_SLIDER,
	decal_depth:        LEVEL_SLIDER,
	decal_strength:     LEVEL_SLIDER,
	decal_shoulder:     LEVEL_SLIDER,
	decal_rotation:     LEVEL_SLIDER,
	decal_texture_box:  u64,
	decal_track:        u64,
	decal_track_mode:   bool,

	// Splat painting: the layer selector, brush controls and the last hit.
	splat_layer:        u64,
	splat_layer_asset_box: u64,
	splat_layer_pick:   u64,
	splat_add_layer:    u64,
	splat_delete:       u64,
	splat_reset_layer:  u64,
	splat_erase:        u64,
	splat_name_box:     u64,
	splat_name_layer:   i32,
	splat_name_doc:     u64,
	splat_name_layers:  u32,
	splat_radius:       LEVEL_SLIDER,
	splat_strength:     LEVEL_SLIDER,
	splat_falloff:      LEVEL_SLIDER,
	splat_fill:         u64,
	splat_reset:        u64,
	splat_invert:       u64,
	splat_res_box:      u64,
	splat_res_apply:    u64,
	splat_res_last:     u32,
	splat_status:       u64,
	splat_status_key:   u64,
	splat_status_layer: i32,
	splat_layers_last:  i32,
	splat_sent_revision: u64,
	splat_sent_doc:      u64,
	splat_sent_layer:    i32,
	splat_sent_layers:   u32,
	splat_sent_width:    u32,
	splat_sent_height:   u32,
	splat_sent_origin:   [2]f32,
	splat_sent_span:     f32,
	splat_sent_valid:    bool,
	splat_tools:        [16]u64,
	splat_point:        [3]f32,
	splat_hit:          bool,
	splat_stroking:     bool,
	splat_last_tick:    time.Tick,
	splat_undo_before:  []u8,
	splat_undo_region_id: u64,

	// overlay_active tracks whether the renderer currently holds our preview
	// lines, so clearing them happens once instead of every idle frame.
	overlay_active: bool,

	// Brush wireframe cache: world-space edges derived from each brush's planes.
	// Rebuilt only when the authoring revision changes, not every frame.
	brush_wire_vertices: [dynamic][3]f32,
	brush_wire_edges:    [dynamic][2]u32,
	brush_wire_colors:   [dynamic][4]f32,
	brush_wire_revision: u64,
	brush_wire_selection_sig: u64,
	brush_wire_build: u64,
	// Solid brush preview published on mesh layer 1.
	brush_mesh_active:   bool,
	brush_mesh_revision: u64,

	// Indexed terrain mega mesh cache: rebuilt when the document identity or
	// the heightfield revision changes. LOD selection is renderer-side.
	mesh_active:   bool,
	mesh_hidden:   bool,
	mesh_version:  u64,
	mesh_signature: u64,

	// Read-only status lines, refreshed when their signature changes.
	terrain_status:      u64,
	geometry_status:     u64,
	terrain_status_key:  u64,
	geometry_status_key: int,

	// Atmosphere / sky art direction (per-map).
	atmo_combo:                 u64,
	atmo_rayleigh:              LEVEL_SLIDER,
	atmo_mie:                   LEVEL_SLIDER,
	atmo_ozone:                 LEVEL_SLIDER,
	atmo_haze:                  LEVEL_SLIDER,
	atmo_sun_intensity:         LEVEL_SLIDER,
	atmo_time_of_day:           LEVEL_SLIDER,
	atmo_sun_azimuth:           LEVEL_SLIDER,
	atmo_ground_albedo:         LEVEL_SLIDER,
	atmo_cloud_time_offset:     LEVEL_SLIDER,
	atmo_wind_direction:        LEVEL_SLIDER,
	atmo_wind_speed:            LEVEL_SLIDER,
	atmo_layer_coverage:        [3]LEVEL_SLIDER,
	atmo_layer_density:         [3]LEVEL_SLIDER,
	atmo_layer_altitude:        [3]LEVEL_SLIDER,
	atmo_layer_speed:           [3]LEVEL_SLIDER,
	atmo_layer_scale:           [3]LEVEL_SLIDER,
	atmo_layer_kind:            [3]u64,
	atmo_day_seed:              u64,
	atmo_seed_status:           u64,
	atmo_reset:                 u64,
	atmo_status:                u64,
	live_atmosphere:            Core.Atmosphere_Settings,
	atmo_loaded:                bool,
	atmo_doc_version:           u64,

	// Volumetric fog (per-map).
	vfog_check:                 u64,
	vfog_density_scale:         LEVEL_SLIDER,
	vfog_sun_scatter_scale:     LEVEL_SLIDER,
	vfog_filter_strength:       LEVEL_SLIDER,
	vfog_height_fog_blend:      LEVEL_SLIDER,
	vfog_reset:                 u64,
	vfog_status:                u64,
	live_vfog:                  Core.Volumetric_Fog_Settings,
	vfog_loaded:                bool,
	vfog_doc_version:           u64,

	// Climate & weather conditioning (per-map).
	clim_enabled:               u64,
	clim_biome:                 u64,
	clim_season:                u64,
	clim_season_phase:          LEVEL_SLIDER,
	clim_latitude:              LEVEL_SLIDER,
	clim_elevation:             LEVEL_SLIDER,
	clim_temp_offset:           LEVEL_SLIDER,
	clim_precip_bias:           LEVEL_SLIDER,
	clim_humidity_bias:         LEVEL_SLIDER,
	clim_wind_bias:             LEVEL_SLIDER,
	clim_dust_bias:             LEVEL_SLIDER,
	clim_snow_line:             LEVEL_SLIDER,
	clim_world_seed:            u64,
	clim_reset:                 u64,
	clim_status:                u64,
	clim_readout:               u64,
	clim_sample:                u64,
	clim_next_day:              u64,
	// Transient weather preview (not serialized): forced day drivers, surface
	// cover and a sub-day clock scrub pushed to the live renderer.
	clim_preview_day:           u64,
	clim_preview_precip_type:   u64,
	clim_preview_precip:        LEVEL_SLIDER,
	clim_preview_overcast:      LEVEL_SLIDER,
	clim_preview_storm:         LEVEL_SLIDER,
	clim_preview_wind:          LEVEL_SLIDER,
	clim_preview_wind_dir:      LEVEL_SLIDER,
	clim_preview_humidity:      LEVEL_SLIDER,
	clim_preview_dust:          LEVEL_SLIDER,
	clim_preview_lightning:     LEVEL_SLIDER,
	clim_preview_cover:         u64,
	clim_preview_wetness:       LEVEL_SLIDER,
	clim_preview_snow:          LEVEL_SLIDER,
	clim_preview_dust_cover:    LEVEL_SLIDER,
	clim_preview_puddles:       LEVEL_SLIDER,
	clim_preview_time:          u64,
	clim_preview_time_s:        LEVEL_SLIDER,
	clim_preview_reset:         u64,
	clim_preview_readout:       u64,
	live_climate:               Core.Climate_Settings,
	live_preview:               Core.Weather_Preview_Settings,
	clim_loaded:                bool,
	clim_doc_version:           u64,
	clim_readout_atmo:          Core.Atmosphere_Settings,
	clim_readout_climate:       Core.Climate_Settings,
	clim_readout_preview:       Core.Weather_Preview_Settings,
	clim_readout_valid:         bool,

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
	// Fog.
	fog_density:      LEVEL_SLIDER,
	fog_falloff:      LEVEL_SLIDER,
	fog_base_height:  LEVEL_SLIDER,
	fog_start:        LEVEL_SLIDER,
	fog_max_distance: LEVEL_SLIDER,
	fog_color_r:      LEVEL_SLIDER,
	fog_color_g:      LEVEL_SLIDER,
	fog_color_b:      LEVEL_SLIDER,
	fog_sun_scatter:  LEVEL_SLIDER,
	fog_anisotropy:   LEVEL_SLIDER,
	// Colour grading / camera look.
	color_saturation:  LEVEL_SLIDER,
	color_contrast:    LEVEL_SLIDER,
	color_brightness:  LEVEL_SLIDER,
	color_gamma:       LEVEL_SLIDER,
	color_tint_r:      LEVEL_SLIDER,
	color_tint_g:      LEVEL_SLIDER,
	color_tint_b:      LEVEL_SLIDER,
	vignette_intensity: LEVEL_SLIDER,
	vignette_radius:    LEVEL_SLIDER,
	specular_check:        u64,
	sun_contact_check:     u64,
	shadow_quality:        u64,
	shadow_angle:          LEVEL_SLIDER,
	shadow_softness:       LEVEL_SLIDER,
	terrain_quality:       u64,
	terrain_view:          LEVEL_SLIDER,
	terrain_lod_bias_label: u64,
	quality_preset_combo:   u64,
	quality_preset_label:   u64,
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
	hdr_combo_last: i32,
	hdr_presets:    [dynamic]string,
	hdr_names:      [dynamic]string,
	hdr_live:       string,
	hdr_doc_version: u64,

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

	live_post:    Core.Level_Post_Settings,
	project_post: Core.Level_Post_Settings,
	post_loaded:  bool,
	post_doc_version: u64,

	// Live scope optics (renderer runtime, not persisted per level yet).
	scope_mode:            u64,
	scope_magnification:   LEVEL_SLIDER,
	scope_nvg_check:       u64,
	scope_resolution:      LEVEL_SLIDER,
	scope_lens_radius:     LEVEL_SLIDER,
	scope_lens_softness:   LEVEL_SLIDER,
	scope_near_plane:      LEVEL_SLIDER,
	scope_lens_distortion:      LEVEL_SLIDER,
	scope_chromatic_aberration: LEVEL_SLIDER,
	scope_edge_blur:            LEVEL_SLIDER,
	scope_focus:                LEVEL_SLIDER,
	scope_vignette:             LEVEL_SLIDER,
	scope_eye_relief:           LEVEL_SLIDER,
	scope_parallax:             LEVEL_SLIDER,
	scope_reticle_brightness:   LEVEL_SLIDER,
	nvg_preset_combo:    u64,
	nvg_gain:            LEVEL_SLIDER,
	thermal_mode_combo:  u64,
	thermal_polarity_combo: u64,
	thermal_sensor_combo: u64,
	thermal_gain:        LEVEL_SLIDER,
	thermal_fov_scale:   LEVEL_SLIDER,
	thermal_misalignment: LEVEL_SLIDER,
	thermal_integration: LEVEL_SLIDER,
	thermal_hysteresis:  LEVEL_SLIDER,
	optics_mask_attach:  u64,
	optics_mask_clear:   u64,
	optics_mask_status:  u64,
	optics_mask_status_count: int,
	optics_mask_brush_ids: [Optics.OPTICS_MAX_PLANES]CoreEditor.Level_Object_ID,
	optics_mask_count:   int,
	scope_settings:        Optics.Renderer_Scope_Settings,
	scope_loaded:          bool,
	optics_post:           Optics.Optics_Post_Settings,
	optics_post_loaded:    bool,

	// Graphics-quality controls (specular AA + shadow filtering). These live on
	// the top-level GPU runtime settings, not the post chain, so they are
	// applied through the graphics-settings service.
	live_gfx:    Core.Graphics_Settings,
	gfx_loaded:  bool,

	// Blender-style viewport controls (Modes.odin / Viewport_UI.odin).
	mode_buttons:        [LEVEL_MODE_COUNT]u64,
	mode_icon_textures:  [LEVEL_MODE_COUNT]u32,
	sculpt_icon_textures: [LEVEL_SCULPT_TOOL_COUNT]u32,
	viewport_overlay:       u64,
	viewport_overlay_ready: bool,
	viewport_overlay_shown: bool,
	mode_bar_rect:       [4]f32,
	sculpt_bar_rect:     [4]f32,
	mode_button_last:    LEVEL_MODE,
	sculpt_button_last:  LEVEL_SCULPT_TOOL,

	// visible mirrors the panel's layout visibility so the step can idle.
	visible: bool,

	// Scene Hierarchy tab. Names are owned until the next rebuild because the
	// tree borrows item labels.
	hierarchy_page:     u64,
	hierarchy_tabs:     u64,
	hierarchy_tree:     u64,
	hierarchy_add:      u64,
	hierarchy_add_popup:   u64,
	hierarchy_add_tree:    u64,
	hierarchy_add_entries: [dynamic]LEVEL_HIER_ADD_ENTRY,
	hierarchy_add_open:    bool,
	hierarchy_add_rows:    int,
	hierarchy_add_layout:  [4]f32,
	hierarchy_add_layout_valid: bool,
	hierarchy_context:     u64,
	hierarchy_context_delete:    u64,
	hierarchy_context_duplicate: u64,
	hierarchy_context_entity:    u32,
	hierarchy_names:    [dynamic]string,
	hierarchy_entities: [dynamic]u32,
	hierarchy_kinds:    [dynamic]LEVEL_HIERARCHY_KIND,
	hierarchy_object_ids: [dynamic]CoreEditor.Level_Object_ID,
	hierarchy_point_indices: [dynamic]int,
	hierarchy_keys:    [dynamic]string,
	hierarchy_instances: [dynamic]string,
	hierarchy_has_children: [dynamic]bool,
	hierarchy_collapsed: map[u32]bool,
	hierarchy_search: u64,
	hierarchy_filter_buf: [96]u8,
	hierarchy_filter_len: int,
	hierarchy_revision: u64,
	socket_icon_texture: u32,
	hierarchy_brush_signature: u64,
	hierarchy_spline_signature: u64,
	hierarchy_portal_signature: u64,
	hierarchy_portal_colors: map[u32][4]f32,
	hierarchy_selected: i32,
	// Current host entity selection mirrored for multi-row marking and the
	// signature that rebuilds the tree when the extent changes.
	hierarchy_selected_entities: [dynamic]u32,
	hierarchy_selection_signature: u64,
	hierarchy_drag_pending: bool,
	hierarchy_dragging: bool,
	hierarchy_drag_entity: u32,
	hierarchy_drag_start: [2]f32,
	hierarchy_drag_target: u32,
	hierarchy_drag_has_target: bool,

	// Authoring-object selection (brushes). Independent of the MapDB entity
	// selection, which the editor owns.
	selected_brush_id:          CoreEditor.Level_Object_ID,
	selected_brush_ids:         [dynamic]CoreEditor.Level_Object_ID,

	// Authoring-object selection for splines: the spline, its primary point
	// index (-1 selects the whole spline) and any additional selected points.
	selected_spline_id:    CoreEditor.Level_Object_ID,
	selected_spline_point: int,
	selected_spline_points: [dynamic]int,

	// True while another tool owns the map-free viewport preview. A rising
	// edge clears the level selection so it cannot linger behind that preview.
	preview_mode_seen:          bool,

	// Shared group gizmo published for the selected brushes.
	brush_gizmo_published:      bool,
	brush_gizmo_dragging:       bool,
	brush_gizmo_pivot:          [3]f32,
	brush_gizmo_rotation:       quaternion128,
	brush_gizmo_scale:          [3]f32,
	brush_gizmo_start_pivot:    [3]f32,
	brush_gizmo_start_rotation: quaternion128,
	brush_gizmo_start_scale:    [3]f32,
	brush_gizmo_start_states:   [dynamic]LEVEL_BRUSH_STATE,
	brush_gizmo_elem_active:    bool,
	brush_gizmo_elem_mode:      LEVEL_BRUSH_SELECT_MODE,
	brush_gizmo_brush_id:       CoreEditor.Level_Object_ID,
	brush_gizmo_local_delta:    [3]f32,
	brush_gizmo_vertices:       [dynamic]int,
	brush_gizmo_edges:          [dynamic]int,
	brush_gizmo_faces:          [dynamic]u32,
	brush_gizmo_face_normals:   [dynamic][3]f32,

	// Shared group gizmo published for the selected spline (point or whole).
	spline_gizmo_published:      bool,
	spline_gizmo_dragging:       bool,
	spline_gizmo_pivot:          [3]f32,
	spline_gizmo_rotation:       quaternion128,
	spline_gizmo_scale:          [3]f32,
	spline_gizmo_start_pivot:    [3]f32,
	spline_gizmo_start_rotation: quaternion128,
	spline_gizmo_start_scale:    [3]f32,
	spline_gizmo_before:         LEVEL_SPLINE,
	spline_gizmo_before_valid:   bool,
	spline_gizmo_network:        bool,
	spline_gizmo_before_all:     []LEVEL_SPLINE,
	spline_gizmo_before_branches: []LEVEL_SPLINE_BRANCH,
	spline_gizmo_point_index:    int,
	spline_gizmo_point_indices:  [dynamic]int,

	// Shared gizmo published for the selected prefab instance placement.
	prefab_gizmo_published:      bool,
	prefab_gizmo_dragging:       bool,
	prefab_gizmo_pivot:          [3]f32,
	prefab_gizmo_rotation:       quaternion128,
	prefab_gizmo_scale:          [3]f32,
	prefab_gizmo_start_pivot:    [3]f32,
	prefab_gizmo_start_rotation: quaternion128,
	prefab_gizmo_start_scale:    [3]f32,
	prefab_gizmo_start_transform: Core.Map_DB_Transform,
	prefab_gizmo_before:         LEVEL_PREFAB_INSTANCE,
	prefab_gizmo_before_valid:   bool,

	// Shared group gizmo published for the selected PCG generator bounds.
	pcg_gizmo_published:       bool,
	pcg_gizmo_dragging:        bool,
	pcg_gizmo_pivot:           [3]f32,
	pcg_gizmo_rotation:        quaternion128,
	pcg_gizmo_scale:           [3]f32,
	pcg_gizmo_start_pivot:     [3]f32,
	pcg_gizmo_start_rotation:  quaternion128,
	pcg_gizmo_start_scale:     [3]f32,
	pcg_gizmo_start_generators: [dynamic]LEVEL_PCG_GENERATOR,
}

@(private)
LEVEL := LEVEL_UI{}

@(private)
EXPOSURE_NAMES := [3]string{"Environment", "Manual", "Auto"}
@(private)
TONEMAP_NAMES  := [3]string{"ACES", "Reinhard", "Neutral"}
@(private)
AO_NAMES       := [5]string{"Off", "SSAO", "GTAO", "CORTAO", "RTAO"}
@(private)
ATMOSPHERE_MODE_NAMES := [3]string{"HDRI", "Hybrid", "Procedural"}
@(private)
CLOUD_TYPE_NAMES := [4]string{"Cumulus", "Stratus", "Cirrus", "Altocumulus"}
@(private)
CLOUD_LAYER_NAMES := [3]string{"Low", "Medium", "High"}
@(private)
QUALITY_PRESET_NAMES := [6]string{"Auto", "Low", "Medium", "High", "Epic", "Custom"}
@(private)
SCOPE_MODE_NAMES := [4]string{"Off", "Screen-space", "Auxiliary", "Hybrid"}
@(private)
NVG_PRESET_NAMES := [8]string{
	"Gen 2+ (P43)",
	"Gen 3 filmed",
	"Gen 3 filmless",
	"Gen 3 white",
	"PVS-504 Gen 2 P20",
	"Gen 3 white (blue)",
	"PVS-504 Gen 3 upgrade",
	"Custom",
}
@(private)
THERMAL_MODE_NAMES := [4]string{"Off", "Full thermal", "Patrol", "Outline"}
@(private)
THERMAL_POLARITY_NAMES := [2]string{"White hot", "Black hot"}
@(private)
THERMAL_SENSOR_NAMES := [4]string{"COTI 320x240", "ECOTI 640x480", "ENVG-B 640x480", "PSQ-42 640x512"}
@(private)
AA_NAMES       := [9]string{"Off", "FXAA", "MSAA 2x", "MSAA 4x", "SMAA 1x", "SMAA 1x + depth", "CMAA2", "MSAA 2x + SMAA", "MSAA 4x + SMAA"}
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
LEVEL_SCULPT_TOOL_NAMES := [LEVEL_SCULPT_TOOL_COUNT]string{
	"Raise", "Lower", "Draw Sharp", "Clay", "Clay Strips", "Layer",
	"Inflate", "Crease", "Smooth", "Flatten", "Scrape", "Fill", "Pinch",
	"Stamp", "Squash",
}


@(private)
HDR_FILTERS := [?]CoreEditor.File_Dialog_Filter {
	{name = cstring("HDR images"), pattern = cstring("hdr;exr")},
	{name = cstring("All files"), pattern = cstring("*")},
}

@(private)
LEVEL_MESH_SOURCE_FILTERS := [?]CoreEditor.File_Dialog_Filter {
	{name = cstring("Cooked mesh/model"), pattern = cstring("bmodel;bmesh")},
	{name = cstring("All files"), pattern = cstring("*")},
}

@(private)
HEIGHTMAP_FILTERS := [?]CoreEditor.File_Dialog_Filter {
	{name = cstring("PNG heightmaps"), pattern = cstring("png")},
	{name = cstring("All files"), pattern = cstring("*")},
}

@(private)
MATERIAL_FILTERS := [?]CoreEditor.File_Dialog_Filter {
	{name = cstring("Bifrost materials"), pattern = cstring("bmat")},
	{name = cstring("All files"), pattern = cstring("*")},
}

@(private)
MATERIAL_GRAPH_FILTERS := [?]CoreEditor.File_Dialog_Filter {
	{name = cstring("Bifrost material graphs"), pattern = cstring("bgraph")},
	{name = cstring("All files"), pattern = cstring("*")},
}

// Chunk fields are project-wide and need a second press before writing: a saved
// map keeps the grid it was baked with, so a new grid needs a rebake and restart.
LEVEL_CHUNK_SIZE_MIN :: 1
LEVEL_CHUNK_SIZE_MAX :: 4096
LEVEL_CELL_SIZE_MIN  :: f32(0.01)
LEVEL_CELL_SIZE_MAX  :: f32(1024)

LEVEL_TERRAIN_CELLS_MIN  :: 2
// The authoring cap is now the tiled .bmap limit, not the materialize cap:
// worlds up to 65536 cells (4096 chunks) generate straight into the paged
// TERRAIN_TILES section. Up to TERRAIN_EDITOR_MATERIALIZE_MAX_CELLS (4096 cells
// = 256 chunks) the field stays materialized so sculpt/raycast/collider work; a
// larger grid is generated tiled and paged from disk, like a huge map loaded
// from a .bmap, with the full-field tools disabled.
LEVEL_TERRAIN_CELLS_MAX  :: 65536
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

// LEVEL_TERRAIN_PRESET_CHUNK_CELLS is the fallback cell span used to convert the
// terrain quality presets' chunk-unit view distances to metres when the project
// Spatial_Settings chunk edge is unavailable.
LEVEL_TERRAIN_PRESET_CHUNK_CELLS :: 64

// Solid brush preview: mesh layer 1, so the terrain (layer 0) and the brushes
// are published independently and cannot overwrite each other.
LEVEL_BRUSH_MESH_CAP :: 32768
@(private)
LEVEL_BRUSH_MESH_VERTS: [LEVEL_BRUSH_MESH_CAP]Core.Overlay_Line_Vertex
@(private)
LEVEL_BRUSH_MESH_COUNT: int

// Spline previews use overlay line layer 1, independent of the level's layer 0.
LEVEL_SPLINE_OVERLAY_CAP :: 16384
LEVEL_SPLINE_OVERLAY_SEGMENTS :: 16
@(private)
LEVEL_SPLINE_OVERLAY_VERTS: [LEVEL_SPLINE_OVERLAY_CAP]Core.Overlay_Line_Vertex

LEVEL_CHUNK_APPLY_TEXT   :: "Apply..."
LEVEL_CHUNK_CONFIRM_TEXT :: "Confirm apply"

@(private)
level_widgets :: proc() -> ^CoreUI.UI_Widget_Service {
	return EXT.widgets
}

@(private)
level_vbox :: proc(parent: u64, name: string, style: ^CoreUI.UI_Widget_Style) -> u64 {
	return CoreUI.ui_editor_make_vbox(level_widgets(), EXT.ui_ctx, parent, name, style)
}

@(private)
level_hbox :: proc(parent: u64, name: string, style: ^CoreUI.UI_Widget_Style) -> u64 {
	return CoreUI.ui_editor_make_hbox(level_widgets(), EXT.ui_ctx, parent, name, style)
}

@(private)
level_scroll :: proc(parent: u64, name: string, offsets: [4]f32, style: ^CoreUI.UI_Widget_Style) -> u64 {
	return CoreUI.ui_editor_make_scroll(level_widgets(), EXT.ui_ctx, parent, name, offsets, style)
}

@(private)
level_scroll_offset :: proc(scroll: u64) -> f32 {
	w := level_widgets()
	if w == nil || w.scroll_offset == nil || scroll == 0 do return 0
	return w.scroll_offset(w.instance, EXT.ui_ctx, scroll)
}

@(private)
level_scroll_set_offset :: proc(scroll: u64, y: f32) {
	w := level_widgets()
	if w == nil || w.scroll_set_offset == nil || scroll == 0 do return
	w.scroll_set_offset(w.instance, EXT.ui_ctx, scroll, y)
}

@(private)
level_scroll_max :: proc(scroll: u64) -> f32 {
	w := level_widgets()
	if w == nil || w.scroll_max == nil || scroll == 0 do return 0
	return w.scroll_max(w.instance, EXT.ui_ctx, scroll)
}

@(private)
level_panel :: proc(parent: u64, name: string, offsets: [4]f32, style: ^CoreUI.UI_Widget_Style) -> u64 {
	return CoreUI.ui_editor_make_panel(level_widgets(), EXT.ui_ctx, parent, name, offsets, style)
}

@(private)
level_color_rect :: proc(
	parent: u64, name: string, offsets: [4]f32,
	style: ^CoreUI.UI_Widget_Style, colour: [4]f32,
) -> u64 {
	w := level_widgets()
	if w == nil || w.make_color_rect == nil || parent == 0 do return 0
	return w.make_color_rect(
		w.instance, EXT.ui_ctx, parent,
		raw_data(name), u32(len(name)), offsets, style, colour,
	)
}

@(private)
level_popup_panel :: proc(parent: u64, name: string, offsets: [4]f32, style: ^CoreUI.UI_Widget_Style) -> u64 {
	w := level_widgets()
	if w == nil || w.make_popup_panel == nil do return 0
	return w.make_popup_panel(
		w.instance, EXT.ui_ctx, parent, raw_data(name), u32(len(name)), offsets, style,
	)
}

@(private)
level_popup_panel_open :: proc(panel: u64) {
	w := level_widgets()
	if w == nil || w.popup_panel_open == nil || panel == 0 do return
	w.popup_panel_open(w.instance, EXT.ui_ctx, panel)
}

@(private)
level_popup_panel_close :: proc(panel: u64) {
	w := level_widgets()
	if w == nil || w.popup_panel_close == nil || panel == 0 do return
	w.popup_panel_close(w.instance, EXT.ui_ctx, panel)
}

@(private)
level_popup_panel_is_open :: proc(panel: u64) -> bool {
	w := level_widgets()
	if w == nil || w.popup_panel_is_open == nil || panel == 0 do return false
	return w.popup_panel_is_open(w.instance, EXT.ui_ctx, panel)
}

@(private)
level_context_menu :: proc(
	parent: u64, name: string, style: ^CoreUI.UI_Widget_Style,
	on_selected: CoreUI.UI_Widget_Selected, user: rawptr = nil,
) -> u64 {
	w := level_widgets()
	if w == nil || w.make_context_menu == nil || parent == 0 do return 0
	return w.make_context_menu(
		w.instance, EXT.ui_ctx, parent, raw_data(name), u32(len(name)), style, on_selected, user,
	)
}

@(private)
level_context_menu_set_items :: proc(widget: u64, items: []CoreUI.UI_Menu_Item) {
	w := level_widgets()
	if w == nil || w.context_menu_set_items == nil || widget == 0 do return
	w.context_menu_set_items(
		w.instance, EXT.ui_ctx, widget, raw_data(items), u32(len(items)),
	)
}

@(private)
level_context_menu_open :: proc(widget: u64, x, y: f32) {
	w := level_widgets()
	if w == nil || w.context_menu_open == nil || widget == 0 do return
	w.context_menu_open(w.instance, EXT.ui_ctx, widget, x, y)
}

@(private)
level_context_menu_close :: proc(widget: u64) {
	w := level_widgets()
	if w == nil || w.context_menu_close == nil || widget == 0 do return
	w.context_menu_close(w.instance, EXT.ui_ctx, widget)
}

@(private)
level_context_menu_is_open :: proc(widget: u64) -> bool {
	w := level_widgets()
	if w == nil || w.context_menu_is_open == nil || widget == 0 do return false
	return w.context_menu_is_open(w.instance, EXT.ui_ctx, widget)
}

@(private)
level_tab_container :: proc(parent: u64, name: string, style: ^CoreUI.UI_Widget_Style) -> u64 {
	w := level_widgets()
	if w == nil || w.make_tab_container == nil do return 0
	return w.make_tab_container(w.instance, EXT.ui_ctx, parent, raw_data(name), u32(len(name)), style)
}

@(private)
level_tree :: proc(parent: u64, name: string, offsets: [4]f32, style: ^CoreUI.UI_Widget_Style) -> u64 {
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
level_tree_set_icon :: proc(tree: u64, index: i32, texture: u32) {
	ui := EXT.ui
	if tree == 0 || index < 0 || texture == CoreUI.UI_ICON_NONE ||
	   ui == nil || ui.get_gui == nil || EXT.ui_ctx == nil {
		return
	}
	gui := cast(^CGUI.GUI)ui.get_gui(ui.instance, EXT.ui_ctx)
	if gui == nil do return
	handle := CGUI.Widget_ID {
		index      = u32(tree & 0xFFFF_FFFF),
		generation = u32(tree >> 32),
	}
	CGUI.Tree_Set_Item_Icon(gui, handle, int(index), CGUI.Texture_ID(texture))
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
level_tree_expanded :: proc(tree: u64, index: i32) -> bool {
	w := level_widgets()
	if w == nil || w.tree_expanded == nil || tree == 0 do return false
	return w.tree_expanded(w.instance, EXT.ui_ctx, tree, index)
}

@(private)
level_tree_set_expanded :: proc(tree: u64, index: i32, expanded: bool) {
	w := level_widgets()
	if w == nil || w.tree_set_expanded == nil || tree == 0 do return
	w.tree_set_expanded(w.instance, EXT.ui_ctx, tree, index, expanded)
}

@(private)
level_tree_set_color :: proc(
	tree: u64, index: i32, color: [4]f32, has_color: bool,
) {
	ui := EXT.ui
	if tree == 0 || index < 0 || ui == nil || ui.get_gui == nil || EXT.ui_ctx == nil do return
	gui := cast(^CGUI.GUI)ui.get_gui(ui.instance, EXT.ui_ctx)
	if gui == nil do return
	handle := CGUI.Widget_ID {
		index      = u32(tree & 0xFFFF_FFFF),
		generation = u32(tree >> 32),
	}
	CGUI.Tree_Set_Item_Color(
		gui, handle, int(index),
		CGUI.RGBA(color[0], color[1], color[2], color[3]), has_color,
	)
}

@(private)
level_label :: proc(parent: u64, name, text: string, style: ^CoreUI.UI_Widget_Style) -> u64 {
	return CoreUI.ui_editor_make_label(level_widgets(), EXT.ui_ctx, parent, name, text, style)
}

@(private)
level_label_tip :: proc(
	parent: u64, name, text: string, style: ^CoreUI.UI_Widget_Style, tip: string,
) -> u64 {
	widget := level_label(parent, name, text, style)
	level_tip(widget, tip)
	return widget
}

@(private)
level_button_tip :: proc(
	parent: u64, name, text: string, style: ^CoreUI.UI_Widget_Style,
	callback: CoreUI.UI_Widget_Pressed, user: rawptr, tip: string,
) -> u64 {
	widget := level_button(parent, name, text, style, callback, user)
	level_tip(widget, tip)
	return widget
}

@(private)
level_check_tip :: proc(
	parent: u64, name, text: string, style: ^CoreUI.UI_Widget_Style, on: bool, tip: string,
) -> u64 {
	widget := level_check(parent, name, text, style, on)
	level_tip(widget, tip)
	return widget
}

@(private)
level_text_box_tip :: proc(
	parent: u64, name, text: string, style: ^CoreUI.UI_Widget_Style,
	max_length: i32, tip: string,
) -> u64 {
	widget := level_text_box(parent, name, text, style, max_length)
	level_tip(widget, tip)
	return widget
}

@(private)
level_button :: proc(
	parent: u64, name, text: string,
	style: ^CoreUI.UI_Widget_Style, callback: CoreUI.UI_Widget_Pressed,
	user: rawptr = nil,
) -> u64 {
	return CoreUI.ui_editor_make_button(
		level_widgets(), EXT.ui_ctx, parent, name, text, style, callback, user,
	)
}

@(private)
level_check :: proc(parent: u64, name, text: string, style: ^CoreUI.UI_Widget_Style, on: bool) -> u64 {
	return CoreUI.ui_editor_make_check(level_widgets(), EXT.ui_ctx, parent, name, text, style, on)
}

@(private)
level_search_field :: proc(
	parent: u64, name, text, placeholder: string, offsets: [4]f32,
	style: ^CoreUI.UI_Widget_Style,
) -> u64 {
	w := level_widgets()
	if w == nil || w.make_search_field == nil do return 0
	return w.make_search_field(
		w.instance, EXT.ui_ctx, parent,
		raw_data(name), u32(len(name)),
		offsets, raw_data(text), u32(len(text)),
		raw_data(placeholder), u32(len(placeholder)),
		style, 0, nil, nil,
	)
}

@(private)
level_text_box :: proc(
	parent: u64, name, text: string,
	style: ^CoreUI.UI_Widget_Style, max_length: i32,
) -> u64 {
	return CoreUI.ui_editor_make_text_box(
		level_widgets(), EXT.ui_ctx, parent, name, text, style, max_length,
	)
}

@(private)
level_combo :: proc(
	parent: u64, name: string,
	style: ^CoreUI.UI_Widget_Style,
	items: []CoreUI.UI_Widget_String, selected: i32,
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
	style: ^CoreUI.UI_Widget_Style, opts: ^CoreUI.UI_Slider_Opts,
) -> u64 {
	return CoreUI.ui_editor_make_slider(level_widgets(), EXT.ui_ctx, parent, name, style, opts)
}

@(private)
level_get_text :: proc(widget: u64, buf: []u8) -> string {
	return CoreUI.ui_editor_get_text_raw(level_widgets(), EXT.ui_ctx, widget, buf)
}

@(private)
level_set_text :: proc(widget: u64, text: string) {
	CoreUI.ui_editor_set_text(level_widgets(), EXT.ui_ctx, widget, text)
}

// level_tip sets hover help for a control. The facade owns a copy of the text, so
// a temporary (fmt.tprintf) string is safe.
@(private)
level_tip :: proc(widget: u64, text: string) {
	CoreUI.ui_editor_set_tooltip(level_widgets(), EXT.ui_ctx, widget, text)
}

@(private)
level_get_selected :: proc(widget: u64) -> i32 {
	return CoreUI.ui_editor_get_combo(level_widgets(), EXT.ui_ctx, widget, -1)
}

@(private)
level_set_selected :: proc(widget: u64, index: i32) {
	CoreUI.ui_editor_set_combo(level_widgets(), EXT.ui_ctx, widget, index)
}

@(private)
level_focused :: proc() -> u64 {
	w := level_widgets()
	if w == nil || w.focused_widget == nil do return 0
	return w.focused_widget(w.instance, EXT.ui_ctx)
}

@(private)
level_get_slider :: proc(widget: u64) -> f32 {
	return CoreUI.ui_editor_get_slider(level_widgets(), EXT.ui_ctx, widget)
}

@(private)
level_set_slider :: proc(widget: u64, value: f32) {
	CoreUI.ui_editor_set_slider(level_widgets(), EXT.ui_ctx, widget, value)
}

@(private)
level_get_checked :: proc(widget: u64) -> bool {
	return CoreUI.ui_editor_get_checked(level_widgets(), EXT.ui_ctx, widget)
}

@(private)
level_set_checked :: proc(widget: u64, on: bool) {
	CoreUI.ui_editor_set_checked(level_widgets(), EXT.ui_ctx, widget, on)
}

@(private)
level_set_enabled :: proc(widget: u64, enabled: bool) {
	CoreUI.ui_editor_set_enabled(level_widgets(), EXT.ui_ctx, widget, enabled)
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
level_set_style :: proc(widget: u64, style: ^CoreUI.UI_Widget_Style) {
	w := level_widgets()
	if w == nil || w.set_style == nil || widget == 0 do return
	w.set_style(w.instance, EXT.ui_ctx, widget, style)
}

@(private)
level_set_mouse_filter :: proc(widget: u64, filter: CoreUI.UI_Mouse_Filter) {
	w := level_widgets()
	if w == nil || w.set_mouse_filter == nil || widget == 0 do return
	w.set_mouse_filter(w.instance, EXT.ui_ctx, widget, filter)
}

@(private)
level_create_texture :: proc(pixels: []u8, width, height: i32) -> u32 {
	w := level_widgets()
	if w == nil || w.create_texture == nil do return CoreUI.UI_ICON_NONE
	if len(pixels) < int(width) * int(height) * 4 do return CoreUI.UI_ICON_NONE
	return w.create_texture(w.instance, EXT.ui_ctx, raw_data(pixels), width, height)
}

@(private)
level_destroy_texture :: proc(texture: u32) {
	w := level_widgets()
	if w == nil || w.destroy_texture == nil || texture == CoreUI.UI_ICON_NONE do return
	w.destroy_texture(w.instance, EXT.ui_ctx, texture)
}

@(private)
level_make_texture_rect :: proc(
	parent: u64, name: string, offsets: [4]f32,
	style: ^CoreUI.UI_Widget_Style, texture: u32,
) -> u64 {
	w := level_widgets()
	if w == nil || w.make_texture_rect == nil do return 0
	return w.make_texture_rect(
		w.instance, EXT.ui_ctx, parent,
		raw_data(name), u32(len(name)),
		offsets, style, texture,
	)
}

@(private)
level_widget_visible :: proc(widget: u64) -> bool {
	w := level_widgets()
	if w == nil || w.get_visible == nil || widget == 0 do return false
	return w.get_visible(w.instance, EXT.ui_ctx, widget)
}

@(private)
level_widget_shown :: proc(widget: u64) -> bool {
	w := level_widgets()
	if w == nil || widget == 0 do return false
	if w.get_shown != nil {
		return w.get_shown(w.instance, EXT.ui_ctx, widget)
	}
	if w.get_visible == nil do return false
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
	CoreUI.ui_editor_set_visible(level_widgets(), EXT.ui_ctx, widget, visible)
}

@(private)
level_combo_item :: proc(text: string, index: int, items: []CoreUI.UI_Widget_String) {
	items[index] = CoreUI.UI_Widget_String{ptr = raw_data(text), len = u32(len(text))}
}

@(private)
level_combo_items :: proc(names: []string, items: []CoreUI.UI_Widget_String) {
	for name, i in names do level_combo_item(name, i, items)
}

@(private)
level_combo_set_item_disabled :: proc(widget: u64, index: i32, disabled: bool) {
	w := level_widgets()
	if w == nil || w.combo_box_set_item_disabled == nil || widget == 0 do return
	w.combo_box_set_item_disabled(w.instance, EXT.ui_ctx, widget, index, disabled)
}

@(private)
level_set_combo_items :: proc(widget: u64, texts: []string) {
	_ = CoreUI.ui_editor_set_combo_items(level_widgets(), EXT.ui_ctx, widget, texts)
}

@(private)
level_splat_layer_label :: proc(splat: ^LEVEL_SPLAT, layer: int) -> string {
	if layer <= 0 {
		name := level_splat_layer_name(splat, 0)
		if len(name) == 0 do name = "Base"
		return fmt.tprintf("%s (no splat)", name)
	}
	name := level_splat_layer_name(splat, u32(layer))
	if len(name) == 0 do return fmt.tprintf("Layer %d", layer)
	return name
}

@(private)
level_splat_material_count :: proc(terrain: ^LEVEL_TERRAIN) -> int {
	count := int(terrain.splat.layer_count) - 1
	if count < 0 do count = 0
	if count > LEVEL_SPLAT_MAX_LAYERS - 1 do count = LEVEL_SPLAT_MAX_LAYERS - 1
	return count
}

// level_splat_selected_layer maps the material-only combo index to its layer id.
// Returns the reserved base (0) when no material layer is selected.
@(private)
level_splat_selected_layer :: proc() -> i32 {
	index := level_get_selected(LEVEL.splat_layer)
	if index < 0 do return i32(LEVEL_SPLAT_BASE_LAYER)
	layer := index + 1
	if u32(layer) >= LEVEL_DOC_VALUE.terrain.splat.layer_count {
		return i32(LEVEL_SPLAT_BASE_LAYER)
	}
	return layer
}

@(private)
level_splat_setup_layers :: proc(select: i32) {
	terrain := &LEVEL_DOC_VALUE.terrain
	count := level_splat_material_count(terrain)
	names := make([dynamic]string, 0, count, context.temp_allocator)
	for i in 0 ..< count {
		append(&names, level_splat_layer_label(&terrain.splat, i + 1))
	}
	level_set_combo_items(LEVEL.splat_layer, names[:])
	LEVEL.splat_layers_last = i32(max(terrain.splat.layer_count, 1))
	index := int(select) - 1
	if select <= 0 || index < 0 || index >= count {
		index = count > 0 ? 0 : -1
	}
	if index >= 0 do level_set_selected(LEVEL.splat_layer, i32(index))
}

@(private)
level_note :: proc(parent: u64, text: string) {
	level_label(parent, fmt.tprintf("level.note.%s", text), text, &LEVEL_NOTE_STYLE)
}

@(private)
level_section_title :: proc(section: LEVEL_SECTION) -> string {
	switch section {
	case .Environment: return "Environment / HDR"
	case .Atmosphere:  return "Atmosphere / Sky"
	case .Climate_Weather: return "Climate / Weather"
	case .Post:        return "Post Processing"
	case .Volumetric_Fog: return "Volumetric Fog"
	case .Chunks:      return "Project Chunks"
	case .Terrain:     return "Terrain"
	case .Splat:       return "Splat Map"
	case .Sculpting:   return "Sculpting"

	case .Splines:     return "Splines"
	case .PCG:         return "PCG"
	case .Prefabs:     return "Prefabs"
	case .Layers:      return "Layers"
	case .Validation:  return "Validation"
	case .Optics:      return "Optics / NVG"
	}
	return ""
}

@(private)
level_section_tip :: proc(section: LEVEL_SECTION) -> string {
	switch section {
	case .Environment:
		return "Sky cubemap and interior lights. Apply rebakes the environment live."
	case .Atmosphere:
		return "Per-map Hillaire atmosphere and procedural cloud deck. Saved with the map, independent of project defaults."
	case .Climate_Weather:
		return "Per-map biome, season, latitude and elevation that condition the procedural weather seed. Saved with the map."
	case .Post:
		return "Per-level post chain and render quality. Post saves with the level; graphics quality saves to the project."
	case .Volumetric_Fog:
		return "Per-map froxel volumetric fog layered on the post-chain height fog (density, sun scatter, filtering)."
	case .Chunks:
		return "Project-wide world grid. Changing it needs a map rebake, and saved maps need a restart."
	case .Terrain:
		return "Terrain generation settings, regions, material bindings and streaming status. Size fields apply on the next Generate."
	case .Splat:
		return "Paint material layers over the reserved base (no splat). Left-drag over the terrain in Splat mode."
	case .Sculpting:
		return "Sculpt the heightfield with deterministic brushes. Left-drag over the terrain in Sculpt mode."

	case .Splines:
		return "Cubic Bezier splines. Create a spline, edit points and tangents, and select points in Scene Hierarchy for the shared gizmo."
	case .PCG:
		return "Procedural content generators. Create a generator, edit its PCG graph, and evaluate deterministic preview points on overlay layer 2."
	case .Prefabs:
		return "Place .bprefab assets as persisted instances. Instances unpack ordinary MapDB entities and edit their placement transform."
	case .Layers:
		return "Author editor-only layers with visibility and lock. Assign the selected authoring object and pick layers in Scene Hierarchy."
	case .Validation:
		return "Check the level for missing assets, graph files, stale mappings and invalid terrain or spline data, and build cooked level outputs. Reports to the terminal."
	case .Optics:
		return "Live scope / night-vision optics settings: hybrid magnification, lens mask and NVG tube inside the scope image."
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
	level_tip(state.header, level_section_tip(section))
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
level_section_scroll_request :: proc(section: LEVEL_SECTION) {
	LEVEL.section_scroll_pending = true
	LEVEL.section_scroll_target = section
	// Opening a section relayouts the column on the next UI pass; wait a couple
	// of extension ticks so the section's rect reflects the new arrangement.
	LEVEL.section_scroll_wait = 2
}

@(private)
level_section_scroll_step :: proc() {
	if !LEVEL.section_scroll_pending do return
	if LEVEL.section_scroll_wait > 0 {
		LEVEL.section_scroll_wait -= 1
		return
	}
	LEVEL.section_scroll_pending = false
	if LEVEL.scroll == 0 do return
	s := int(LEVEL.section_scroll_target)
	if s < 0 || s >= LEVEL_SECTION_COUNT do return
	container := LEVEL.sections[s].container
	if container == 0 do return
	scroll_rect, scroll_ok := level_rect(LEVEL.scroll)
	container_rect, container_ok := level_rect(container)
	if !scroll_ok || !container_ok do return
	offset := level_scroll_offset(LEVEL.scroll)
	next := offset + (container_rect[1] - scroll_rect[1])
	max_offset := level_scroll_max(LEVEL.scroll)
	if max_offset > 0 do next = clamp(next, 0, max_offset)
	level_scroll_set_offset(LEVEL.scroll, max(0, next))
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
	parent: u64, key, label_text: string, opts: CoreUI.UI_Slider_Opts,
) -> LEVEL_SLIDER {
	level_label(parent, fmt.tprintf("level.%s.label", key), label_text, &LEVEL_LABEL_STYLE)
	opts_local := opts
	slider := level_slider(parent, fmt.tprintf("level.%s", key), &LEVEL_CONTROL_STYLE, &opts_local)
	readout := level_label(parent, fmt.tprintf("level.%s.value", key), "", &LEVEL_NOTE_STYLE)
	return LEVEL_SLIDER{slider = slider, readout = readout}
}

// level_tight_slider_row lays a label, slider and readout on one compact row.
@(private)
level_tight_slider_row :: proc(
	parent: u64, key, label_text: string, opts: CoreUI.UI_Slider_Opts,
) -> LEVEL_SLIDER {
	row := level_hbox(parent, fmt.tprintf("level.%s.row", key), &LEVEL_TIGHT_ROW_STYLE)
	level_label(row, fmt.tprintf("level.%s.label", key), label_text, &LEVEL_TIGHT_LABEL_STYLE)
	opts_local := opts
	slider := level_slider(row, fmt.tprintf("level.%s", key), &LEVEL_TIGHT_CONTROL_STYLE, &opts_local)
	readout := level_label(row, fmt.tprintf("level.%s.value", key), "", &LEVEL_TIGHT_READOUT_STYLE)
	return LEVEL_SLIDER{slider = slider, readout = readout}
}

@(private)
level_tight_field_row :: proc(
	parent: u64, key, label_text, initial, tip: string, max_length: i32,
) -> u64 {
	row := level_hbox(parent, fmt.tprintf("level.%s.row", key), &LEVEL_TIGHT_ROW_STYLE)
	label := level_label(row, fmt.tprintf("level.%s.label", key), label_text, &LEVEL_TIGHT_LABEL_STYLE)
	level_tip(label, tip)
	return level_text_box_tip(
		row, fmt.tprintf("level.%s.box", key), initial, &LEVEL_TIGHT_FIELD_STYLE, max_length, tip,
	)
}

@(private)
level_slider_readout :: proc(row: LEVEL_SLIDER, format: string) {
	level_set_text(row.readout, fmt.tprintf(format, level_get_slider(row.slider)))
}

@(private)
level_labeled_field :: proc(
	parent: u64, key, label_text, initial, tip: string, max_length: i32,
) -> u64 {
	row := level_hbox(parent, fmt.tprintf("level.%s.row", key), &LEVEL_ROW_STYLE)
	label := level_label(row, fmt.tprintf("level.%s.label", key), label_text, &LEVEL_ROW_LABEL_STYLE)
	level_tip(label, tip)
	return level_text_box_tip(
		row, fmt.tprintf("level.%s.box", key), initial, &LEVEL_FIELD_STYLE, max_length, tip,
	)
}

@(private)
LEVEL_FIELD_FORMATS := [?]string{"%.0f", "%.1f", "%.2f", "%.3f", "%.4f"}

// Coloured axis chips matching the Inspector transform fields.
@(private)
LEVEL_AXIS_LABELS := [4]string{"X", "Y", "Z", "W"}
@(private)
LEVEL_AXIS_COLOURS := [4][4]f32{
	{0.62, 0.16, 0.18, 1},
	{0.16, 0.52, 0.24, 1},
	{0.18, 0.32, 0.70, 1},
	{0.38, 0.40, 0.46, 1},
}

@(private)
level_axis_label :: proc(parent: u64, name: string, index: int) -> u64 {
	style := CoreUI.UI_Widget_Style {
		has_box      = true,
		bg           = LEVEL_AXIS_COLOURS[clamp(index, 0, len(LEVEL_AXIS_COLOURS) - 1)],
		corner_radius = 2,
		min_size     = {14, 16},
		max_size     = {14, 16},
		size_flags_h = CoreUI.UI_SIZE_FILL,
		shrink_weight = 1,
		text         = {size = 10, colour = {1, 1, 1, 1}, align = 1, valign = 1},
	}
	return level_label(parent, name, LEVEL_AXIS_LABELS[clamp(index, 0, len(LEVEL_AXIS_LABELS) - 1)], &style)
}

// level_axis_field adds a coloured axis chip and its numeric box to a row.
@(private)
level_axis_field :: proc(
	row: u64, key: string, axis_widgets, fields: []u64, index, axis_index: int,
	initial, tip: string,
) {
	axis_widgets[index] = level_axis_label(row, fmt.tprintf("%s.axis.%d", key, index), axis_index)
	fields[index] = level_text_box_tip(
		row, fmt.tprintf("%s.%d", key, index), initial, &LEVEL_FIELD_STYLE, 24, tip,
	)
}

@(private)
level_field_show :: proc(
	widget, focused: u64, value: f32, decimals := 2,
) {
	if widget == 0 || widget == focused do return
	text_buf: [32]u8
	current_buf: [32]u8
	format := LEVEL_FIELD_FORMATS[clamp(decimals, 0, len(LEVEL_FIELD_FORMATS) - 1)]
	text := fmt.bprintf(text_buf[:], format, value)
	if level_get_text(widget, current_buf[:]) != text do level_set_text(widget, text)
}

// level_field_parse applies a focus-box edit and rewrites unfocused boxes from
// the document, matching the Inspector's transform fields.
@(private)
level_field_parse :: proc(
	widget, focused: u64, value: ^f32, decimals := 2,
) -> bool {
	if widget != 0 && widget == focused {
		buf: [32]u8
		text := level_get_text(widget, buf[:])
		if len(text) > 0 {
			if parsed, ok := strconv.parse_f32(text); ok && abs(parsed - value^) > 1e-4 {
				value^ = parsed
				return true
			}
		}
	}
	level_field_show(widget, focused, value^, decimals)
	return false
}

@(private)
level_set_brush_fields_visible :: proc(visible: bool) {
	f := &LEVEL.brush_fields
	f.visible = visible
	level_set_visible(f.texture_label, visible)
	level_set_visible(f.texture_box, visible)
	source_visible := visible && f.source_visible
	level_set_visible(f.source_label, source_visible)
	level_set_visible(f.source_box, source_visible)
	level_set_visible(f.source_browse, source_visible)
}

@(private)
level_set_brush_face_fields_visible :: proc(visible: bool) {
	f := &LEVEL.brush_face_fields
	f.visible = visible
	for widget in ([49]u64{
		f.combo_label, f.face_combo,
		f.material_label, f.material_box,
		f.material_combo_label, f.material_combo,
		f.uv_u_label, f.uv_u_row, f.uv_u[0], f.uv_u[1], f.uv_u[2],
		f.uv_u_axis[0], f.uv_u_axis[1], f.uv_u_axis[2],
		f.uv_v_label, f.uv_v_row, f.uv_v[0], f.uv_v[1], f.uv_v[2],
		f.uv_v_axis[0], f.uv_v_axis[1], f.uv_v_axis[2],
		f.uv_scale_label, f.uv_scale_row, f.uv_scale[0], f.uv_scale[1],
		f.uv_scale_axis[0], f.uv_scale_axis[1],
		f.uv_offset_label, f.uv_offset_row, f.uv_offset[0], f.uv_offset[1],
		f.uv_offset_axis[0], f.uv_offset_axis[1],
		f.uv_rot_label, f.uv_rot_box,
		f.apply_all, f.reset_uv,
		f.rotate_left, f.rotate_right, f.flip_u, f.flip_v, f.fit_uv,
		f.fit_aspect, f.align_uv, f.snap_face, f.justify_u, f.justify_v, f.unwrap_uv,
	}) {
		if widget != 0 do level_set_visible(widget, visible)
	}
	level_set_uv_editor_visible(visible)
}

@(private)
level_set_uv_editor_visible :: proc(visible: bool) {
	e := &LEVEL.uv_editor
	if e.snap != 0 do level_set_visible(e.snap, visible)
}

@(private)
level_brush_field_focused :: proc(focused: u64) -> bool {
	if focused == 0 do return false
	f := &LEVEL.brush_fields
	if focused == f.texture_box || focused == f.source_box do return true
	ff := &LEVEL.brush_face_fields
	if focused == ff.material_box || focused == ff.uv_rot_box do return true
	for widget in ff.uv_u do if focused == widget do return true
	for widget in ff.uv_v do if focused == widget do return true
	for widget in ff.uv_scale do if focused == widget do return true
	for widget in ff.uv_offset do if focused == widget do return true
	return false
}

@(private)
level_brush_source_browse_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	level_dialog_request(
		LEVEL_DIALOG_BRUSH_SOURCE, LEVEL_MESH_SOURCE_FILTERS[:],
		level_brush_source_dialog_location(), "primitive source: ",
	)
}

@(private)
level_brush_source_dialog :: proc "c" (user: rawptr, path: [^]u8, path_len: u32) {
	context = runtime.default_context()
	_ = user
	if path_len == 0 do return
	brush, has_brush := level_brush_edit_single_brush()
	if !has_brush || brush.kind != .Custom_Mesh do return
	source := level_custom_mesh_source_from_path(string(path[:path_len]), EXT.allocator)
	defer delete(source, EXT.allocator)
	if len(source) == 0 do return
	level_brush_edit_begin(brush)
	level_string_own(&brush.source, source, EXT.allocator)
	level_touch_authoring()
	level_set_text(LEVEL.brush_fields.source_box, brush.source)
}

@(private)
level_brush_edit_begin :: proc(brush: ^LEVEL_BRUSH) {
	f := &LEVEL.brush_fields
	if f.edit_active && f.edit_id == brush.id do return
	if f.edit_active do level_brush_edit_finish()
	f.edit_active = true
	f.edit_id = brush.id
	f.edit_before = level_brush_state_capture(brush, EXT.allocator)
}

@(private)
level_brush_edit_finish :: proc() {
	f := &LEVEL.brush_fields
	if !f.edit_active do return
	before := f.edit_before
	f.edit_before = {}
	f.edit_active = false
	f.edit_id = CoreEditor.LEVEL_OBJECT_ID_INVALID

	index := level_brush_index_by_id(before.id)
	if index < 0 {
		level_brush_state_free(&before, EXT.allocator)
		return
	}
	after := level_brush_state_capture(&LEVEL_DOC_VALUE.surface.brushes[index], EXT.allocator)
	if level_brush_state_equal(before, after) {
		level_brush_state_free(&before, EXT.allocator)
		level_brush_state_free(&after, EXT.allocator)
		return
	}
	before_slice := make([]LEVEL_BRUSH_STATE, 1, EXT.allocator)
	after_slice := make([]LEVEL_BRUSH_STATE, 1, EXT.allocator)
	before_slice[0] = before
	after_slice[0] = after
	_ = level_undo_push_brush_group(before_slice, after_slice, "Edit primitive")
}

@(private)
level_brush_edit_release :: proc() {
	f := &LEVEL.brush_fields
	if f.edit_active {
		level_brush_state_free(&f.edit_before, EXT.allocator)
		f.edit_before = {}
		f.edit_active = false
		f.edit_id = CoreEditor.LEVEL_OBJECT_ID_INVALID
	}
}

@(private)
level_set_prefab_fields_visible :: proc(visible: bool) {
	f := &LEVEL.prefab_fields
	f.visible = visible
	for widget in ([26]u64{
		f.pos_label, f.pos_row, f.pos[0], f.pos[1], f.pos[2],
		f.pos_axis[0], f.pos_axis[1], f.pos_axis[2],
		f.rot_label, f.rot_row, f.rot[0], f.rot[1], f.rot[2], f.rot[3],
		f.rot_axis[0], f.rot_axis[1], f.rot_axis[2], f.rot_axis[3],
		f.scale_label, f.scale_row, f.scale[0], f.scale[1], f.scale[2],
		f.scale_axis[0], f.scale_axis[1], f.scale_axis[2],
	}) {
		if widget != 0 do level_set_visible(widget, visible)
	}
}

@(private)
level_prefab_field_focused :: proc(focused: u64) -> bool {
	if focused == 0 do return false
	f := &LEVEL.prefab_fields
	for widget in f.pos do if focused == widget do return true
	for widget in f.rot do if focused == widget do return true
	for widget in f.scale do if focused == widget do return true
	return false
}

@(private)
level_prefab_edit_begin :: proc(instance: ^LEVEL_PREFAB_INSTANCE) {
	f := &LEVEL.prefab_fields
	if f.edit_active && f.edit_id == instance.id do return
	if f.edit_active do level_prefab_edit_finish()
	f.edit_active = true
	f.edit_id = instance.id
	f.edit_before = level_prefab_instance_clone(instance, EXT.allocator)
}

@(private)
level_prefab_edit_finish :: proc() {
	f := &LEVEL.prefab_fields
	if !f.edit_active do return
	before := f.edit_before
	f.edit_before = {}
	f.edit_active = false
	f.edit_id = CoreEditor.LEVEL_OBJECT_ID_INVALID

	index := level_prefab_instance_index_by_id(before.id)
	if index < 0 {
		level_prefab_instance_free(&before, EXT.allocator)
		return
	}
	live := &LEVEL_DOC_VALUE.prefabs[index]
	if level_prefab_instance_editable_equal(&before, live) {
		level_prefab_instance_free(&before, EXT.allocator)
		return
	}
	after := level_prefab_instance_clone(live, EXT.allocator)
	_ = level_undo_push_prefab_edit(before, after, nil, "Edit prefab instance")
}

@(private)
level_prefab_edit_release :: proc() {
	f := &LEVEL.prefab_fields
	if f.edit_active {
		level_prefab_instance_free(&f.edit_before, EXT.allocator)
		f.edit_before = {}
		f.edit_active = false
		f.edit_id = CoreEditor.LEVEL_OBJECT_ID_INVALID
	}
}

@(private)
level_prefab_gizmo_release :: proc() {
	ep := EXT.ep
	if LEVEL.prefab_gizmo_published && ep != nil && ep.clear_gizmo_object != nil {
		ep.clear_gizmo_object(ep.instance)
	}
	LEVEL.prefab_gizmo_published = false
	LEVEL.prefab_gizmo_dragging = false
	if LEVEL.prefab_gizmo_before_valid {
		level_prefab_instance_free(&LEVEL.prefab_gizmo_before, EXT.allocator)
		LEVEL.prefab_gizmo_before = {}
		LEVEL.prefab_gizmo_before_valid = false
	}
}

@(private)
level_prefab_gizmo_begin :: proc "c" (user: rawptr) {
	context = runtime.default_context()
	_ = user
	index := level_prefab_instance_index_by_id(LEVEL.selected_prefab_id)
	if index < 0 do return
	instance := &LEVEL_DOC_VALUE.prefabs[index]
	LEVEL.prefab_gizmo_dragging = true
	LEVEL.prefab_gizmo_start_pivot = LEVEL.prefab_gizmo_pivot
	LEVEL.prefab_gizmo_start_rotation = LEVEL.prefab_gizmo_rotation
	LEVEL.prefab_gizmo_start_scale = LEVEL.prefab_gizmo_scale
	for axis in 0 ..< 3 {
		if abs(LEVEL.prefab_gizmo_start_scale[axis]) <= 1e-4 {
			LEVEL.prefab_gizmo_start_scale[axis] = 1
		}
	}
	LEVEL.prefab_gizmo_start_transform = instance.transform
	if LEVEL.prefab_gizmo_before_valid {
		level_prefab_instance_free(&LEVEL.prefab_gizmo_before, EXT.allocator)
	}
	LEVEL.prefab_gizmo_before = level_prefab_instance_clone(instance, EXT.allocator)
	LEVEL.prefab_gizmo_before_valid = true
}

@(private)
level_prefab_gizmo_update :: proc "c" (user: rawptr, state: ^CoreUI.UI_Gizmo3D_State) {
	context = runtime.default_context()
	_ = user
	if state == nil || !LEVEL.prefab_gizmo_before_valid do return
	index := level_prefab_instance_index_by_id(LEVEL.prefab_gizmo_before.id)
	if index < 0 do return
	instance := &LEVEL_DOC_VALUE.prefabs[index]

	start_pivot := LEVEL.prefab_gizmo_start_pivot
	delta: [3]f32
	for axis in 0 ..< 3 do delta[axis] = state.position[axis] - start_pivot[axis]
	rotation := level_brush_quat_normalize(
		mth.quat_mul(state.rotation, mth.quat_conjugate(LEVEL.prefab_gizmo_start_rotation)),
	)
	scale := [3]f32{1, 1, 1}
	for axis in 0 ..< 3 {
		base := LEVEL.prefab_gizmo_start_scale[axis]
		if abs(base) <= 1e-4 do base = 1
		factor := state.scale[axis] / base
		if !(factor > 0) || factor != factor do factor = 1
		if abs(factor - 1) < 1e-6 do factor = 1
		scale[axis] = factor
	}
	next := level_prefab_instance_gizmo_transform(
		LEVEL.prefab_gizmo_start_transform, start_pivot, delta, rotation, scale,
	)
	_ = level_prefab_instance_set_transform(instance, next, nil)
}

@(private)
level_prefab_gizmo_end :: proc "c" (user: rawptr) {
	context = runtime.default_context()
	_ = user
	LEVEL.prefab_gizmo_dragging = false
	if !LEVEL.prefab_gizmo_before_valid do return
	before := LEVEL.prefab_gizmo_before
	LEVEL.prefab_gizmo_before = {}
	LEVEL.prefab_gizmo_before_valid = false
	index := level_prefab_instance_index_by_id(before.id)
	if index < 0 {
		level_prefab_instance_free(&before, EXT.allocator)
		return
	}
	after := level_prefab_instance_clone(&LEVEL_DOC_VALUE.prefabs[index], EXT.allocator)
	if level_prefab_transform_equal(before.transform, after.transform) {
		level_prefab_instance_free(&before, EXT.allocator)
		level_prefab_instance_free(&after, EXT.allocator)
		return
	}
	_ = level_undo_push_prefab_edit(before, after, nil, "Transform prefab instance")
}

@(private)
level_set_spline_transform_visible :: proc(visible: bool) {
	f := &LEVEL.spline_fields
	f.transform_visible = visible
	for widget in ([11]u64{
		f.space_label, f.space_combo,
		f.origin_label, f.origin_row, f.origin[0], f.origin[1], f.origin[2],
		f.rot_label, f.rot_row,
		f.parent_label, f.parent_box,
	}) {
		level_set_visible(widget, visible)
	}
	for widget in f.rot do level_set_visible(widget, visible)
	for widget in f.origin_axis do level_set_visible(widget, visible)
	for widget in f.rot_axis do level_set_visible(widget, visible)
	level_set_visible(f.label_label, visible)
	level_set_visible(f.label_box, visible)
	level_set_visible(f.tags_label, visible)
	level_set_visible(f.tags_box, visible)
}

@(private)
level_set_spline_fields_visible :: proc(visible: bool) {
	f := &LEVEL.spline_fields
	f.visible = visible
	for widget in ([24]u64{
		f.pos_label, f.pos_row, f.pos[0], f.pos[1], f.pos[2],
		f.pos_axis[0], f.pos_axis[1], f.pos_axis[2],
		f.in_label, f.in_row, f.in_tangent[0], f.in_tangent[1], f.in_tangent[2],
		f.in_axis[0], f.in_axis[1], f.in_axis[2],
		f.out_label, f.out_row, f.out_tangent[0], f.out_tangent[1], f.out_tangent[2],
		f.out_axis[0], f.out_axis[1], f.out_axis[2],
	}) {
		level_set_visible(widget, visible)
	}
	level_set_visible(f.width_label, visible)
	level_set_visible(f.width_box, visible)
	level_set_visible(f.roll_label, visible)
	level_set_visible(f.roll_box, visible)
	level_set_visible(f.mode_label, visible)
	level_set_visible(f.mode_combo, visible)
}

@(private)
level_spline_point_field_focused :: proc(focused: u64) -> bool {
	if focused == 0 do return false
	f := &LEVEL.spline_fields
	if focused == f.width_box || focused == f.roll_box || focused == f.mode_combo do return true
	for widget in f.pos do if focused == widget do return true
	for widget in f.in_tangent do if focused == widget do return true
	for widget in f.out_tangent do if focused == widget do return true
	return false
}

@(private)
level_spline_transform_field_focused :: proc(focused: u64) -> bool {
	if focused == 0 do return false
	f := &LEVEL.spline_fields
	if focused == f.space_combo || focused == f.parent_box ||
	   focused == f.label_box || focused == f.tags_box {
		return true
	}
	for widget in f.origin do if focused == widget do return true
	for widget in f.rot do if focused == widget do return true
	return false
}

@(private)
level_spline_field_focused :: proc(focused: u64) -> bool {
	return level_spline_point_field_focused(focused) ||
		level_spline_transform_field_focused(focused)
}

@(private)
level_spline_edit_begin :: proc(spline: ^LEVEL_SPLINE, point_index: int) {
	f := &LEVEL.spline_fields
	if f.edit_active && f.edit_spline_id == spline.id && f.edit_point_index == point_index do return
	if f.edit_active do level_spline_edit_finish()
	f.edit_active = true
	f.edit_spline_id = spline.id
	f.edit_point_index = point_index
	f.edit_network = len(LEVEL_DOC_VALUE.spline_branches) > 0
	if f.edit_network {
		f.edit_before_all = level_spline_clone_list(LEVEL_DOC_VALUE.splines[:], EXT.allocator)
		f.edit_before_branches = level_spline_branch_clone_list(LEVEL_DOC_VALUE.spline_branches[:], EXT.allocator)
	} else {
		f.edit_before = level_spline_clone(spline, EXT.allocator)
	}
}

@(private)
level_spline_edit_finish :: proc() {
	f := &LEVEL.spline_fields
	if !f.edit_active do return
	network := f.edit_network
	before := f.edit_before
	before_all := f.edit_before_all
	before_branches := f.edit_before_branches
	f.edit_active = false
	f.edit_network = false
	f.edit_before = {}
	f.edit_before_all = nil
	f.edit_before_branches = nil
	f.edit_spline_id = CoreEditor.LEVEL_OBJECT_ID_INVALID
	f.edit_point_index = -1

	if network {
		after_all := level_spline_clone_list(LEVEL_DOC_VALUE.splines[:], EXT.allocator)
		after_branches := level_spline_branch_clone_list(LEVEL_DOC_VALUE.spline_branches[:], EXT.allocator)
		if level_spline_lists_equal(before_all, after_all) &&
		   level_spline_branch_lists_equal(before_branches, after_branches) {
			level_spline_free_list(before_all, EXT.allocator)
			level_spline_free_list(after_all, EXT.allocator)
			level_spline_branch_free_list(before_branches, EXT.allocator)
			level_spline_branch_free_list(after_branches, EXT.allocator)
			return
		}
		_ = level_undo_push_spline_snapshot(
			before_all, after_all, before_branches, after_branches, "Edit spline",
		)
		return
	}

	index := level_spline_index_by_id(before.id)
	if index < 0 {
		level_spline_free(&before, EXT.allocator)
		return
	}
	after := level_spline_clone(&LEVEL_DOC_VALUE.splines[index], EXT.allocator)
	if level_spline_state_equal(before, after) {
		level_spline_free(&before, EXT.allocator)
		level_spline_free(&after, EXT.allocator)
		return
	}
	_ = level_undo_push_spline_edit(before, after, "Edit spline")
}

@(private)
level_spline_edit_release :: proc() {
	f := &LEVEL.spline_fields
	if f.edit_active {
		level_spline_free(&f.edit_before, EXT.allocator)
		f.edit_before = {}
		if f.edit_network {
			level_spline_free_list(f.edit_before_all, EXT.allocator)
			level_spline_branch_free_list(f.edit_before_branches, EXT.allocator)
			f.edit_before_all = nil
			f.edit_before_branches = nil
		}
		f.edit_active = false
		f.edit_network = false
		f.edit_spline_id = CoreEditor.LEVEL_OBJECT_ID_INVALID
		f.edit_point_index = -1
	}
}

// level_shared_init resets the shared extension state once, when the first
// panel content is built. Sockets, PCG and the Inspector sculpt page share the
// document handles with Level Tools, so later builds must not wipe them.
@(private)
level_shared_init :: proc() {
	if EXT.state_initialized do return
	EXT.state_initialized = true
	EXT.built = true
	log.info("[BF_Editor_Level] init: presets")
	level_free_presets()
	level_hierarchy_free()
	level_free_brush_wire()
	level_prefab_author_release()
	level_prefab_override_release()
	LEVEL = {}
	LEVEL.terrain_collider_enabled = true
	LEVEL.hierarchy_revision = ~u64(0)
	LEVEL.live_atmosphere = Core.atmosphere_settings_default()
	LEVEL.live_vfog = Core.volumetric_fog_settings_default()
	LEVEL.live_climate = Core.climate_settings_default()
	LEVEL.hierarchy_generator_signature = ~u64(0)
	LEVEL.hierarchy_prefab_signature = ~u64(0)
	LEVEL.hierarchy_socket_signature = ~u64(0)
	LEVEL.hierarchy_layer_signature = ~u64(0)
	LEVEL.hierarchy_portal_signature = ~u64(0)
	LEVEL.hierarchy_selection_signature = ~u64(0)
	LEVEL.brush_wire_revision = ~u64(0)
	LEVEL.brush_wire_selection_sig = ~u64(0)
	LEVEL.portal_list_signature = ~u64(0)
	LEVEL.portal_object_signature = ~u64(0)
	LEVEL.hierarchy_portal_signature = ~u64(0)
	LEVEL.hierarchy_selected = -1
	LEVEL.sculpt_tool_active = .Raise
	LEVEL.brush_select_mode = .Object
	LEVEL.select_method = .Single
	LEVEL.sculpt_tool_button_last = .Raise
	level_modes_init()
	level_pcg_state_ensure()
	level_discover_hdr_presets()
}

// level_build_column creates the standard full-panel scroll + content column.
// `top` is the dock header inset, or LEVEL_PAD inside a tab page.
@(private)
level_build_column :: proc(
	panel: u64, scroll_name: string, top: f32,
	scroll: ^u64, column: ^u64, column_name: string,
) -> bool {
	s := level_scroll(
		panel, scroll_name,
		{LEVEL_PAD, top, -LEVEL_PAD, -LEVEL_PAD},
		&LEVEL_SCROLL_STYLE,
	)
	if s == 0 do return false
	c := level_vbox(s, column_name, &LEVEL_COLUMN_STYLE)
	if c == 0 do return false
	scroll^ = s
	column^ = c
	return true
}

@(private)
level_build_panel :: proc "c" (
	user: rawptr,
	panel: u64,
	ui_ctx: rawptr,
	widgets: ^CoreUI.UI_Widget_Service,
) {
	context = runtime.default_context()
	EXT.ui_ctx = ui_ctx
	EXT.widgets = widgets
	EXT.panel = panel
	level_shared_init()
	log.info("[BF_Editor_Level] build panel: widgets")

	// Level Tools and Scene Hierarchy are tabs of one host. The tab container
	// always fills its parent, so a wrapper panel carries the header inset the
	// dock draws at the top of the tool panel.
	host := level_panel(panel, "level.tabhost", {0, LEVEL_HEADER, 0, 0}, &LEVEL_TAB_PAGE_STYLE)
	if host == 0 do return
	tabs := level_tab_container(host, "level.tabs", &LEVEL_TAB_STYLE)
	if tabs == 0 do return
	LEVEL.hierarchy_tabs = tabs
	if EXT.ep != nil && EXT.ep.api_version >= 31 && EXT.ep.register_tool_tab_host != nil {
		_ = EXT.ep.register_tool_tab_host(
			EXT.ep.instance, CoreEditor.editor_string(LEVEL_TOOL_KEY), tabs,
		)
	}

	level_page := level_panel(tabs, "Level", {0, 0, 0, 0}, &LEVEL_TAB_PAGE_STYLE)
	hierarchy_page := level_panel(tabs, "Scene Hierarchy", {0, 0, 0, 0}, &LEVEL_TAB_PAGE_STYLE)
	if level_page == 0 || hierarchy_page == 0 do return
	level_build_hierarchy(hierarchy_page)
	log.info("[BF_Editor_Level] build panel: hierarchy done")

	if !level_build_column(level_page, "level.scroll", LEVEL_PAD, &LEVEL.scroll, &LEVEL.column, "level.column") {
		return
	}

	log.info("[BF_Editor_Level] build panel: sections")
	level_build_hdr(LEVEL.column)
	level_build_atmosphere(LEVEL.column)
	level_build_climate(LEVEL.column)
	level_build_post(LEVEL.column)
	level_build_volumetric_fog(LEVEL.column)
	level_build_optics(LEVEL.column)
	level_build_chunks(LEVEL.column)
	level_build_terrain(LEVEL.column)
	level_build_splat(LEVEL.column)
	level_build_splines(LEVEL.column)
	level_build_prefabs(LEVEL.column)
	level_layers_build(LEVEL.column)
	level_build_validation(LEVEL.column)
	level_modes_gate()
	LEVEL.terrain_status_key = ~u64(0)
	LEVEL.geometry_status_key = -1
	level_sync_layer_status()

	level_load_project_fields()
	level_load_environment_field()
	level_load_post()
	level_load_atmosphere()
	level_load_climate()
	level_load_volumetric_fog()
	level_viewport_controls_build()
	log.info("[BF_Editor_Level] build panel: done")
}


@(private)
level_build_pcg_panel :: proc "c" (
	user: rawptr,
	panel: u64,
	ui_ctx: rawptr,
	widgets: ^CoreUI.UI_Widget_Service,
) {
	context = runtime.default_context()
	EXT.ui_ctx = ui_ctx
	EXT.widgets = widgets
	EXT.panel_pcg = panel
	level_shared_init()
	if !level_build_column(
		panel, "level.pcg.scroll", LEVEL_PAD,
		&LEVEL.pcg_scroll, &LEVEL.pcg_column, "level.pcg.column",
	) {
		return
	}
	level_build_pcg(LEVEL.pcg_column)
}

@(private)
level_build_sculpt_page :: proc "c" (
	user: rawptr,
	panel: u64,
	ui_ctx: rawptr,
	widgets: ^CoreUI.UI_Widget_Service,
) {
	context = runtime.default_context()
	EXT.ui_ctx = ui_ctx
	EXT.widgets = widgets
	level_shared_init()
	LEVEL.sculpt_page = panel
	if !level_build_column(
		panel, "level.sculpt.scroll", 0,
		&LEVEL.sculpt_scroll, &LEVEL.sculpt_column, "level.sculpt.column",
	) {
		return
	}
	level_build_sculpt_inspector(LEVEL.sculpt_column)
	level_modes_gate()
}

@(private)
level_build_hdr :: proc(parent: u64) {
	body := level_section(parent, .Environment, false)
	level_label_tip(
		body, "level.hdr.preset.label", "Cubemap", &LEVEL_LABEL_STYLE,
		"Preset in the project environment folder. Picking one fills the source path; Apply still rebakes.",
	)
	if len(LEVEL.hdr_names) > 0 {
		items := make([dynamic]CoreUI.UI_Widget_String, 0, len(LEVEL.hdr_names))
		defer delete(items)
		for name in LEVEL.hdr_names {
			append(&items, CoreUI.UI_Widget_String{ptr = raw_data(name), len = u32(len(name))})
		}
		LEVEL.hdr_combo = level_combo(body, "level.hdr.preset", &LEVEL_CONTROL_STYLE, items[:], -1)
		level_tip(LEVEL.hdr_combo, "Fills the source path from a discovered HDR/EXR preset. Press Apply to rebake.")
	}
	level_label_tip(
		body, "level.hdr.source.label", "Source path (empty = project default)", &LEVEL_LABEL_STYLE,
		"Relative to the project root. Empty uses the project environment_hdr.",
	)
	LEVEL.hdr_box = level_text_box_tip(
		body, "level.hdr.source", "", &LEVEL_CONTROL_STYLE, 512,
		"HDR/EXR path stored in this level. Empty uses the project environment_hdr.",
	)
	LEVEL.hdr_browse = level_button_tip(
		body, "level.hdr.browse", "Browse...", &LEVEL_BUTTON_STYLE,
		level_hdr_browse_pressed, nil, "Picks an HDR or EXR cubemap source.",
	)
	LEVEL.hdr_apply = level_button_tip(
		body, "level.hdr.apply", "Apply", &LEVEL_BUTTON_STYLE,
		level_hdr_apply_pressed, nil,
		"Writes the source to the current level and queues a live environment rebake.",
	)
	LEVEL.hdr_note = level_label(body, "level.hdr.note", "", &LEVEL_NOTE_STYLE)
	level_tip(LEVEL.hdr_note, "The environment source the renderer is actually using.")
}

@(private)
level_build_atmosphere :: proc(parent: u64) {
	body := level_section(parent, .Atmosphere, false)
	level_label_tip(
		body, "level.atmo.mode.label", "Sky mode", &LEVEL_LABEL_STYLE,
		"HDRI uses the baked environment cubemap; Hybrid layers procedural clouds and aerial perspective; Procedural renders the full Hillaire LUT atmosphere.",
	)
	mode_items: [3]CoreUI.UI_Widget_String
	level_combo_items(ATMOSPHERE_MODE_NAMES[:], mode_items[:])
	LEVEL.atmo_combo = level_combo(
		body, "level.atmo.mode", &LEVEL_CONTROL_STYLE, mode_items[:],
		i32(LEVEL.live_atmosphere.mode),
	)

	LEVEL.atmo_rayleigh = level_slider_row(
		body, "atmo.rayleigh", "Rayleigh scale",
		CoreUI.UI_Slider_Opts{min = 0, max = 4, value = LEVEL.live_atmosphere.rayleigh, step = 0.01},
	)
	LEVEL.atmo_mie = level_slider_row(
		body, "atmo.mie", "Mie scale",
		CoreUI.UI_Slider_Opts{min = 0, max = 4, value = LEVEL.live_atmosphere.mie, step = 0.01},
	)
	LEVEL.atmo_ozone = level_slider_row(
		body, "atmo.ozone", "Ozone scale",
		CoreUI.UI_Slider_Opts{min = 0, max = 4, value = LEVEL.live_atmosphere.ozone, step = 0.01},
	)
	LEVEL.atmo_haze = level_slider_row(
		body, "atmo.haze", "Haze",
		CoreUI.UI_Slider_Opts{min = 0, max = 4, value = LEVEL.live_atmosphere.haze, step = 0.01},
	)
	LEVEL.atmo_sun_intensity = level_slider_row(
		body, "atmo.sun_intensity", "Sun intensity",
		CoreUI.UI_Slider_Opts{min = 0, max = 32, value = LEVEL.live_atmosphere.sun_intensity, step = 0.05},
	)
	LEVEL.atmo_time_of_day = level_slider_row(
		body, "atmo.time_of_day", "Time of day (h)",
		CoreUI.UI_Slider_Opts{min = 0, max = 24, value = LEVEL.live_atmosphere.time_of_day, step = 0.05},
	)
	LEVEL.atmo_sun_azimuth = level_slider_row(
		body, "atmo.sun_azimuth", "Sun azimuth (rad)",
		CoreUI.UI_Slider_Opts{min = -6.2832, max = 6.2832, value = LEVEL.live_atmosphere.sun_azimuth, step = 0.01},
	)
	LEVEL.atmo_ground_albedo = level_slider_row(
		body, "atmo.ground_albedo", "Ground albedo",
		CoreUI.UI_Slider_Opts{min = 0, max = 1, value = LEVEL.live_atmosphere.ground_albedo, step = 0.01},
	)
	LEVEL.atmo_cloud_time_offset = level_slider_row(
		body, "atmo.cloud_time_offset", "Cloud time offset (s)",
		CoreUI.UI_Slider_Opts{min = -3600, max = 3600, value = clamp(LEVEL.live_atmosphere.cloud_time_offset, -3600, 3600), step = 1},
	)
	LEVEL.atmo_wind_direction = level_slider_row(
		body, "atmo.wind_direction", "Wind direction (rad)",
		CoreUI.UI_Slider_Opts{min = -6.2832, max = 6.2832, value = LEVEL.live_atmosphere.wind_direction, step = 0.01},
	)
	LEVEL.atmo_wind_speed = level_slider_row(
		body, "atmo.wind_speed", "Wind speed (m/s)",
		CoreUI.UI_Slider_Opts{min = 0, max = 60, value = LEVEL.live_atmosphere.wind_speed, step = 0.5},
	)
	LEVEL.atmo_day_seed = level_labeled_field(
		body, "atmo.day_seed", "Day seed", "0",
		"Deterministic daily weather seed. 0 keeps the authored look exact; non-zero varies overcast, visibility, haze, fog, clouds, moon and wind.",
		20,
	)
	LEVEL.atmo_seed_status = level_label(body, "level.atmo.seed_status", "", &LEVEL_NOTE_STYLE)

	for i in 0 ..< 3 {
		layer := LEVEL.live_atmosphere.cloud_layers[i]
		name := CLOUD_LAYER_NAMES[i]
		suffix := fmt.tprintf("%s clouds", name)
		LEVEL.atmo_layer_coverage[i] = level_slider_row(
			body, fmt.tprintf("atmo.layer%d.coverage", i), fmt.tprintf("%s coverage", suffix),
			CoreUI.UI_Slider_Opts{min = 0, max = 1, value = layer.coverage, step = 0.01},
		)
		LEVEL.atmo_layer_density[i] = level_slider_row(
			body, fmt.tprintf("atmo.layer%d.density", i), fmt.tprintf("%s density", suffix),
			CoreUI.UI_Slider_Opts{min = 0, max = 4, value = layer.density, step = 0.01},
		)
		LEVEL.atmo_layer_altitude[i] = level_slider_row(
			body, fmt.tprintf("atmo.layer%d.altitude", i), fmt.tprintf("%s altitude (m)", suffix),
			CoreUI.UI_Slider_Opts{min = 100, max = 30000, value = clamp(layer.altitude, 100, 30000), step = 25},
		)
		LEVEL.atmo_layer_speed[i] = level_slider_row(
			body, fmt.tprintf("atmo.layer%d.speed", i), fmt.tprintf("%s wind factor", suffix),
			CoreUI.UI_Slider_Opts{min = 0, max = 6, value = layer.speed, step = 0.01},
		)
		LEVEL.atmo_layer_scale[i] = level_slider_row(
			body, fmt.tprintf("atmo.layer%d.scale", i), fmt.tprintf("%s detail scale", suffix),
			CoreUI.UI_Slider_Opts{min = 0.1, max = 4, value = layer.scale, step = 0.01},
		)
		kind_items: [4]CoreUI.UI_Widget_String
		level_combo_items(CLOUD_TYPE_NAMES[:], kind_items[:])
		LEVEL.atmo_layer_kind[i] = level_combo(
			body, fmt.tprintf("level.atmo.layer%d.kind", i), &LEVEL_CONTROL_STYLE, kind_items[:],
			i32(layer.kind),
		)
		level_tip(LEVEL.atmo_layer_kind[i], fmt.tprintf("%s cloud type.", name))
		level_tip(LEVEL.atmo_layer_coverage[i].slider, fmt.tprintf("%s deck sky coverage (0 clear, 1 overcast).", name))
		level_tip(LEVEL.atmo_layer_density[i].slider, fmt.tprintf("%s deck optical thickness.", name))
		level_tip(LEVEL.atmo_layer_altitude[i].slider, fmt.tprintf("%s deck altitude in metres.", name))
		level_tip(LEVEL.atmo_layer_speed[i].slider, fmt.tprintf("%s deck speed multiplier on the macro wind.", name))
		level_tip(LEVEL.atmo_layer_scale[i].slider, fmt.tprintf("%s deck detail frequency multiplier.", name))
	}

	LEVEL.atmo_reset = level_button_tip(
		body, "level.atmo.reset", "Reset atmosphere", &LEVEL_BUTTON_STYLE,
		level_atmosphere_reset_pressed, nil,
		"Clears this map's atmosphere override and returns to engine defaults.",
	)
	LEVEL.atmo_status = level_label(body, "level.atmo.status", "", &LEVEL_NOTE_STYLE)

	level_tip(LEVEL.atmo_combo, "HDRI uses the baked environment sun and sky (atmosphere sliders disabled); Hybrid keeps the HDRI sun and sky, adding procedural clouds and aerial perspective (time of day, azimuth and sun intensity disabled); Procedural renders the full Hillaire LUT sky and sun.")
	level_tip(LEVEL.atmo_rayleigh.slider, "Rayleigh scattering density (Procedural and Hybrid skies).")
	level_tip(LEVEL.atmo_mie.slider, "Mie aerosol density; raises horizon haze (Procedural and Hybrid skies).")
	level_tip(LEVEL.atmo_ozone.slider, "Ozone absorption; deepens the zenith blue (Procedural and Hybrid skies).")
	level_tip(LEVEL.atmo_haze.slider, "Extra low-altitude haze blended into the scattering coefficients (Procedural and Hybrid skies).")
	level_tip(LEVEL.atmo_sun_intensity.slider, "Procedural sky only: scales the sun disc, direct sun light and sky ambient. HDRI/Hybrid keep the environment's baked sun.")
	level_tip(LEVEL.atmo_time_of_day.slider, "Procedural sky only: solar time in hours moves the sun and lighting (06:00 sunrise, 12:00 noon, 18:00 sunset). HDRI/Hybrid keep the environment's baked sun direction.")
	level_tip(LEVEL.atmo_sun_azimuth.slider, "Procedural sky only: rotates the sun arc around the vertical axis.")
	level_tip(LEVEL.atmo_ground_albedo.slider, "Ground albedo used by multiple-scattering and aerial perspective (Procedural and Hybrid skies).")
	level_tip(LEVEL.atmo_cloud_time_offset.slider, "Static time offset into the cloud animation.")
	level_tip(LEVEL.atmo_wind_direction.slider, "Macro wind direction (radians around +Y); drives cloud drift and the world wind field.")
	level_tip(LEVEL.atmo_wind_speed.slider, "Macro wind speed in m/s; scaled per cloud layer and per wind-field cell.")
}

@(private)
level_build_volumetric_fog :: proc(parent: u64) {
	body := level_section(parent, .Volumetric_Fog, false)
	LEVEL.vfog_check = level_check(
		body, "level.vfog.enabled", "Enable froxel volumetric fog",
		&LEVEL_CHECK_STYLE, LEVEL.live_vfog.enabled,
	)
	LEVEL.vfog_density_scale = level_slider_row(
		body, "vfog.density_scale", "Density scale",
		CoreUI.UI_Slider_Opts{min = 0, max = 8, value = clamp(LEVEL.live_vfog.density_scale, 0, 8), step = 0.01},
	)
	LEVEL.vfog_sun_scatter_scale = level_slider_row(
		body, "vfog.sun_scatter_scale", "Sun scatter scale",
		CoreUI.UI_Slider_Opts{min = 0, max = 8, value = clamp(LEVEL.live_vfog.sun_scatter_scale, 0, 8), step = 0.01},
	)
	LEVEL.vfog_filter_strength = level_slider_row(
		body, "vfog.filter_strength", "Filter strength",
		CoreUI.UI_Slider_Opts{min = 0, max = 2, value = clamp(LEVEL.live_vfog.filter_strength, 0, 2), step = 0.01},
	)
	LEVEL.vfog_height_fog_blend = level_slider_row(
		body, "vfog.height_fog_blend", "Height fog blend",
		CoreUI.UI_Slider_Opts{min = 0, max = 1, value = clamp(LEVEL.live_vfog.height_fog_blend, 0, 1), step = 0.01},
	)
	LEVEL.vfog_reset = level_button_tip(
		body, "level.vfog.reset", "Reset volumetric fog", &LEVEL_BUTTON_STYLE,
		level_volumetric_fog_reset_pressed, nil,
		"Clears this map's volumetric fog override and returns to engine defaults.",
	)
	LEVEL.vfog_status = level_label(body, "level.vfog.status", "", &LEVEL_NOTE_STYLE)

	level_tip(LEVEL.vfog_check, "Enables the spatial froxel fog volume. Low-tier devices keep it off.")
	level_tip(LEVEL.vfog_density_scale.slider, "Multiplies the post-chain height fog density inside the froxel grid.")
	level_tip(LEVEL.vfog_sun_scatter_scale.slider, "Multiplies in-scattering of the key light in fog volumes.")
	level_tip(LEVEL.vfog_filter_strength.slider, "Spatial filter blend for the volumetric result.")
	level_tip(LEVEL.vfog_height_fog_blend.slider, "Blends the analytic post-chain height fog into the froxel fog.")
}

@(private)
level_build_post :: proc(parent: u64) {
	body := level_section(parent, .Post, false)

	level_label(body, "level.post.exposure.label", "Exposure mode", &LEVEL_LABEL_STYLE)
	items: [3]CoreUI.UI_Widget_String
	level_combo_items(EXPOSURE_NAMES[:], items[:])
	LEVEL.exposure_combo = level_combo(
		body, "level.post.exposure", &LEVEL_CONTROL_STYLE, items[:],
		i32(LEVEL.live_post.exposure_mode),
	)

	LEVEL.exposure_ev = level_slider_row(
		body, "post.exposure_ev", "Exposure EV (Manual)",
		CoreUI.UI_Slider_Opts{min = -8, max = 20, value = LEVEL.live_post.exposure_ev, step = 0.05},
	)

	level_label(body, "level.post.tonemap.label", "Tonemap", &LEVEL_LABEL_STYLE)
	tonemap_items: [3]CoreUI.UI_Widget_String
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
		CoreUI.UI_Slider_Opts{min = 0, max = 4, value = LEVEL.live_post.bloom_strength, step = 0.01},
	)

	level_label(body, "level.post.ao.label", "Ambient occlusion", &LEVEL_LABEL_STYLE)
	ao_items: [5]CoreUI.UI_Widget_String
	level_combo_items(AO_NAMES[:], ao_items[:])
	LEVEL.ao_combo = level_combo(
		body, "level.post.ao", &LEVEL_CONTROL_STYLE, ao_items[:],
		i32(LEVEL.live_post.ao_mode),
	)

	LEVEL.ao_radius = level_slider_row(
		body, "post.ao_radius", "AO radius (m)",
		CoreUI.UI_Slider_Opts{min = 0.01, max = 8, value = LEVEL.live_post.ao_radius, step = 0.01},
	)
	LEVEL.ao_intensity = level_slider_row(
		body, "post.ao_intensity", "AO intensity",
		CoreUI.UI_Slider_Opts{min = 0, max = 4, value = LEVEL.live_post.ao_intensity, step = 0.01},
	)
	LEVEL.ao_power = level_slider_row(
		body, "post.ao_power", "AO power",
		CoreUI.UI_Slider_Opts{min = 0.25, max = 4, value = LEVEL.live_post.ao_power, step = 0.01},
	)

	level_label(body, "level.post.fog.label", "Height fog", &LEVEL_LABEL_STYLE)
	LEVEL.fog_density = level_slider_row(
		body, "post.fog_density", "Fog density",
		CoreUI.UI_Slider_Opts{min = 0, max = 1, value = clamp(LEVEL.live_post.fog_density, 0, 1), step = 0.001},
	)
	LEVEL.fog_falloff = level_slider_row(
		body, "post.fog_falloff", "Fog falloff",
		CoreUI.UI_Slider_Opts{min = 0, max = 1, value = clamp(LEVEL.live_post.fog_falloff, 0, 1), step = 0.005},
	)
	LEVEL.fog_base_height = level_slider_row(
		body, "post.fog_base_height", "Fog base height (m)",
		CoreUI.UI_Slider_Opts{min = -4096, max = 4096, value = clamp(LEVEL.live_post.fog_base_height, -4096, 4096), step = 0.5},
	)
	LEVEL.fog_start = level_slider_row(
		body, "post.fog_start", "Fog start (m)",
		CoreUI.UI_Slider_Opts{min = 0, max = 65536, value = clamp(LEVEL.live_post.fog_start, 0, 65536), step = 16},
	)
	LEVEL.fog_max_distance = level_slider_row(
		body, "post.fog_max_distance", "Fog max distance (m)",
		CoreUI.UI_Slider_Opts{min = 1, max = 65536, value = clamp(LEVEL.live_post.fog_max_distance, 1, 65536), step = 16},
	)
	LEVEL.fog_color_r = level_slider_row(
		body, "post.fog_color_r", "Fog colour R",
		CoreUI.UI_Slider_Opts{min = 0, max = 4, value = clamp(LEVEL.live_post.fog_color[0], 0, 4), step = 0.01},
	)
	LEVEL.fog_color_g = level_slider_row(
		body, "post.fog_color_g", "Fog colour G",
		CoreUI.UI_Slider_Opts{min = 0, max = 4, value = clamp(LEVEL.live_post.fog_color[1], 0, 4), step = 0.01},
	)
	LEVEL.fog_color_b = level_slider_row(
		body, "post.fog_color_b", "Fog colour B",
		CoreUI.UI_Slider_Opts{min = 0, max = 4, value = clamp(LEVEL.live_post.fog_color[2], 0, 4), step = 0.01},
	)
	LEVEL.fog_sun_scatter = level_slider_row(
		body, "post.fog_sun_scatter", "Fog sun scatter",
		CoreUI.UI_Slider_Opts{min = 0, max = 10, value = clamp(LEVEL.live_post.fog_sun_scatter, 0, 10), step = 0.05},
	)
	LEVEL.fog_anisotropy = level_slider_row(
		body, "post.fog_anisotropy", "Fog anisotropy",
		CoreUI.UI_Slider_Opts{min = -0.95, max = 0.95, value = clamp(LEVEL.live_post.fog_anisotropy, -0.95, 0.95), step = 0.01},
	)

	level_label(body, "level.post.grade.label", "Colour grading", &LEVEL_LABEL_STYLE)
	LEVEL.color_saturation = level_slider_row(
		body, "post.color_saturation", "Saturation",
		CoreUI.UI_Slider_Opts{min = 0, max = 4, value = clamp(LEVEL.live_post.color_saturation, 0, 4), step = 0.01},
	)
	LEVEL.color_contrast = level_slider_row(
		body, "post.color_contrast", "Contrast",
		CoreUI.UI_Slider_Opts{min = 0, max = 4, value = clamp(LEVEL.live_post.color_contrast, 0, 4), step = 0.01},
	)
	LEVEL.color_brightness = level_slider_row(
		body, "post.color_brightness", "Brightness",
		CoreUI.UI_Slider_Opts{min = -1, max = 1, value = clamp(LEVEL.live_post.color_brightness, -1, 1), step = 0.01},
	)
	LEVEL.color_gamma = level_slider_row(
		body, "post.color_gamma", "Gamma",
		CoreUI.UI_Slider_Opts{min = 0.1, max = 4, value = clamp(LEVEL.live_post.color_gamma, 0.1, 4), step = 0.01},
	)
	LEVEL.color_tint_r = level_slider_row(
		body, "post.color_tint_r", "Tint R",
		CoreUI.UI_Slider_Opts{min = 0, max = 4, value = clamp(LEVEL.live_post.color_tint[0], 0, 4), step = 0.01},
	)
	LEVEL.color_tint_g = level_slider_row(
		body, "post.color_tint_g", "Tint G",
		CoreUI.UI_Slider_Opts{min = 0, max = 4, value = clamp(LEVEL.live_post.color_tint[1], 0, 4), step = 0.01},
	)
	LEVEL.color_tint_b = level_slider_row(
		body, "post.color_tint_b", "Tint B",
		CoreUI.UI_Slider_Opts{min = 0, max = 4, value = clamp(LEVEL.live_post.color_tint[2], 0, 4), step = 0.01},
	)
	LEVEL.vignette_intensity = level_slider_row(
		body, "post.vignette_intensity", "Vignette intensity",
		CoreUI.UI_Slider_Opts{min = 0, max = 1, value = clamp(LEVEL.live_post.vignette_intensity, 0, 1), step = 0.01},
	)
	LEVEL.vignette_radius = level_slider_row(
		body, "post.vignette_radius", "Vignette radius",
		CoreUI.UI_Slider_Opts{min = 0, max = 0.99, value = clamp(LEVEL.live_post.vignette_radius, 0, 0.99), step = 0.01},
	)

	level_label(body, "level.post.graphics.label", "Graphics options (project-wide)", &LEVEL_LABEL_STYLE)
	level_label_tip(
		body, "level.post.quality.label", "Quality preset", &LEVEL_LABEL_STYLE,
		"Hardware-aware tier. Auto picks Low on integrated/low-tier devices and preserves authored settings on discrete GPUs; BF_GPU_PRESET overrides at startup.",
	)
	preset_items: [6]CoreUI.UI_Widget_String
	level_combo_items(QUALITY_PRESET_NAMES[:], preset_items[:])
	LEVEL.quality_preset_combo = level_combo(
		body, "level.post.quality_preset", &LEVEL_CONTROL_STYLE, preset_items[:],
		i32(LEVEL.live_gfx.quality_preset),
	)
	LEVEL.quality_preset_label = level_label(body, "level.post.quality_resolved", "", &LEVEL_NOTE_STYLE)
	level_tip(LEVEL.quality_preset_combo, "Applies render scale, AA, shadow taps, terrain distance, sky cube size and AO budget.")

	LEVEL.gtao_slices = level_slider_row(
		body, "post.gtao_slices", "GTAO slices",
		CoreUI.UI_Slider_Opts{min = 1, max = 8, value = f32(LEVEL.live_gfx.gtao_slices), step = 1},
	)
	LEVEL.gtao_steps = level_slider_row(
		body, "post.gtao_steps", "GTAO steps",
		CoreUI.UI_Slider_Opts{min = 1, max = 12, value = f32(LEVEL.live_gfx.gtao_steps), step = 1},
	)

	level_label(body, "level.post.aa.label", "Anti-aliasing", &LEVEL_LABEL_STYLE)
	aa_items: [9]CoreUI.UI_Widget_String
	level_combo_items(AA_NAMES[:], aa_items[:])
	LEVEL.aa_combo = level_combo(
		body, "level.post.aa", &LEVEL_CONTROL_STYLE, aa_items[:],
		i32(LEVEL.live_gfx.aa),
	)

	// CMAA2 controls live in their own box so the whole group can be hidden
	// (and leave the layout flow) when another AA mode is selected.
	LEVEL.cmaa2_box = level_vbox(body, "level.post.cmaa2", &LEVEL_BODY_STYLE)
	cmaa2 := LEVEL.cmaa2_box
	if cmaa2 == 0 do cmaa2 = body

	LEVEL.cmaa2_sharpness_check = level_check(
		cmaa2, "level.post.cmaa2.sharpness", "CMAA2 extra sharpness",
		&LEVEL_CHECK_STYLE, LEVEL.live_gfx.cmaa2_extra_sharpness,
	)
	LEVEL.cmaa2_geometry_check = level_check(
		cmaa2, "level.post.cmaa2.geometry", "CMAA2 depth edges (silhouettes)",
		&LEVEL_CHECK_STYLE, LEVEL.live_gfx.cmaa2_geometry_edges,
	)
	LEVEL.cmaa2_edge_threshold = level_slider_row(
		cmaa2, "post.cmaa2.edge_threshold", "CMAA2 edge threshold",
		CoreUI.UI_Slider_Opts{
			min = 0.02,
			max = 0.15,
			value = clamp(LEVEL.live_gfx.cmaa2_edge_threshold, 0.02, 0.15),
			step = 0.001,
		},
	)
	LEVEL.cmaa2_threshold = level_slider_row(
		cmaa2, "post.cmaa2.depth_threshold", "Depth edge threshold",
		CoreUI.UI_Slider_Opts{
			min = 0.002,
			max = 0.2,
			value = clamp(LEVEL.live_gfx.cmaa2_geometry_threshold, 0.002, 0.2),
			step = 0.001,
		},
	)
	LEVEL.cmaa2_visible = true
	level_set_cmaa2_visible(LEVEL.live_gfx.aa == .Cmaa2)

	level_label(body, "level.post.specular.label", "Specular", &LEVEL_LABEL_STYLE)
	LEVEL.specular_check = level_check(
		body, "level.post.specular_aa", "Normal-variance specular AA",
		&LEVEL_CHECK_STYLE, LEVEL.live_gfx.specular_antialiasing,
	)

	level_label(body, "level.post.shadow_quality.label", "Shadow quality", &LEVEL_LABEL_STYLE)
	shadow_items: [4]CoreUI.UI_Widget_String
	level_combo_items(SHADOW_QUALITY_NAMES[:], shadow_items[:])
	LEVEL.shadow_quality = level_combo(
		body, "level.post.shadow_quality", &LEVEL_CONTROL_STYLE, shadow_items[:],
		i32(Core.graphics_settings_shadow_quality(&LEVEL.live_gfx)),
	)
	LEVEL.shadow_angle = level_slider_row(
		body, "post.shadow_angle", "Sun angular size (deg)",
		CoreUI.UI_Slider_Opts{min = 0.05, max = 5, value = clamp(LEVEL.live_gfx.shadow_light_angular_deg, 0.05, 5), step = 0.01},
	)
	LEVEL.shadow_softness = level_slider_row(
		body, "post.shadow_softness", "Shadow softness",
		CoreUI.UI_Slider_Opts{min = 0.1, max = 16, value = clamp(LEVEL.live_gfx.shadow_softness, 0.1, 16), step = 0.05},
	)
	LEVEL.sun_contact_check = level_check(
		body, "level.post.sun_contact_shadows", "Screen-space sun contact shadows",
		&LEVEL_CHECK_STYLE, LEVEL.live_gfx.sun_contact_shadows,
	)

	level_label(body, "level.post.terrain_quality.label", "Terrain quality", &LEVEL_LABEL_STYLE)
	terrain_items: [6]CoreUI.UI_Widget_String
	level_combo_items(TERRAIN_QUALITY_NAMES[:], terrain_items[:])
	LEVEL.terrain_quality = level_combo(
		body, "level.post.terrain_quality", &LEVEL_CONTROL_STYLE, terrain_items[:],
		i32(Core.graphics_settings_terrain_quality(&LEVEL.live_gfx)),
	)
	LEVEL.terrain_view = level_slider_row(
		body, "post.terrain_view", "Terrain view distance (m)",
		CoreUI.UI_Slider_Opts{min = 0, max = 40960, value = clamp(LEVEL.live_gfx.terrain_view_distance, 0, 40960), step = 16},
	)
	LEVEL.terrain_lod_bias_label = level_label(
		body, "level.post.terrain_lod_bias", "", &LEVEL_NOTE_STYLE,
	)
	level_tip(
		LEVEL.terrain_lod_bias_label,
		"Preset LOD bias: High 0, Medium -1, Low -2. Negative biases coarsen the near terrain mesh by that many LOD levels (uniform triangle reduction).",
	)

	LEVEL.post_save = level_button_tip(
		body, "level.post.save", "Save post to level", &LEVEL_BUTTON_STYLE,
		level_post_save_pressed, nil,
		"Stores the level post/effects in the current level; graphics options are saved to config/project.toml.",
	)
	LEVEL.post_reset = level_button_tip(
		body, "level.post.reset", "Reset to project", &LEVEL_BUTTON_STYLE,
		level_post_reset_pressed, nil,
		"Clears this level's post override and reloads the post defaults from config/project.toml.",
	)
	LEVEL.post_status = level_label(body, "level.post.status", "", &LEVEL_NOTE_STYLE)
	level_label_tip(
		body, "level.post.note", "Environment mode derives exposure from the HDR.",
		&LEVEL_NOTE_STYLE, "Manual exposure uses the EV slider; Auto derives exposure from the environment.",
	)

	level_tip(LEVEL.exposure_combo, "Environment, Manual or Auto exposure. Manual uses the EV slider; Environment derives exposure from the HDR.")
	level_tip(LEVEL.exposure_ev.slider, "Manual exposure compensation in EV.")
	level_tip(LEVEL.tonemap_combo, "ACES, Reinhard or Neutral tone mapping.")
	level_tip(LEVEL.bloom_check, "Enables the bloom stage.")
	level_tip(LEVEL.bloom_strength.slider, "Bloom intensity multiplier.")
	level_tip(LEVEL.ao_combo, "Off, SSAO, GTAO, CORTAO or RTAO ambient occlusion.")
	level_tip(LEVEL.ao_radius.slider, "World-space ambient-occlusion horizon radius in metres.")
	level_tip(LEVEL.ao_intensity.slider, "Ambient-occlusion strength multiplier.")
	level_tip(LEVEL.ao_power.slider, "Exponent applied to visibility; above 1 darkens creases.")
	level_tip(LEVEL.gtao_slices.slider, "GTAO azimuth directions per pixel.")
	level_tip(LEVEL.gtao_steps.slider, "GTAO samples marched toward each horizon.")
	level_tip(LEVEL.aa_combo, "Anti-aliasing method. MSAA + SMAA combines per-sample geometry coverage with post SMAA. Set Render scale > 1 in project settings for SSAA. CMAA2 exposes extra controls below.")
	level_tip(LEVEL.cmaa2_sharpness_check, "CMAA2 extra-sharpness preset: less blur, crisper edges.")
	level_tip(LEVEL.cmaa2_geometry_check, "Adds depth-discontinuity edges so silhouettes are anti-aliased too.")
	level_tip(LEVEL.cmaa2_edge_threshold.slider, "CMAA2 colour-edge threshold. Lower blends more edges.")
	level_tip(LEVEL.cmaa2_threshold.slider, "CMAA2 depth-edge threshold. Lower catches more silhouettes.")
	level_tip(LEVEL.specular_check, "Normal-variance specular anti-aliasing. Recommended on for high-frequency normals.")
	level_tip(LEVEL.shadow_quality, "Directional shadow PCF taps: Off, Low, Medium or High.")
	level_tip(LEVEL.shadow_angle.slider, "Apparent sun angular size in degrees; PCSS derives its penumbra from it.")
	level_tip(LEVEL.shadow_softness.slider, "Artistic multiplier on the sun's angular size. 1 is physical.")
	level_tip(LEVEL.sun_contact_check, "Depth-marched screen-space sun shadows for fine contact detail CSM/PCSS miss. Enables the depth prepass; no cost when off.")
	level_tip(LEVEL.terrain_quality, "Rendering quality preset. Editing the view distance below switches this to Custom.")
	level_tip(LEVEL.terrain_view.slider, "Terrain draw distance in metres. 0 disables the distance cull. This is the single view-distance authority for fog and shadows.")
	level_tip(LEVEL.fog_density.slider, "Height fog density. 0 disables fog.")
	level_tip(LEVEL.fog_falloff.slider, "How quickly fog density drops with height.")
	level_tip(LEVEL.fog_base_height.slider, "World height where fog is densest.")
	level_tip(LEVEL.fog_start.slider, "Distance before fog starts accumulating.")
	level_tip(LEVEL.fog_max_distance.slider, "Farthest distance fog integrates to.")
	level_tip(LEVEL.fog_color_r.slider, "Fog ambient scatter colour (red channel).")
	level_tip(LEVEL.fog_color_g.slider, "Fog ambient scatter colour (green channel).")
	level_tip(LEVEL.fog_color_b.slider, "Fog ambient scatter colour (blue channel).")
	level_tip(LEVEL.fog_sun_scatter.slider, "How strongly the key light scatters through the fog.")
	level_tip(LEVEL.fog_anisotropy.slider, "Henyey-Greenstein phase anisotropy; positive scatters forward toward the sun.")
	level_tip(LEVEL.color_saturation.slider, "Display-referred saturation. 1 is neutral, 0 is greyscale.")
	level_tip(LEVEL.color_contrast.slider, "Display-referred contrast around mid-grey. 1 is neutral.")
	level_tip(LEVEL.color_brightness.slider, "Additive brightness offset after tonemapping. 0 is neutral.")
	level_tip(LEVEL.color_gamma.slider, "Display gamma. 1 is neutral, below 1 raises midtones.")
	level_tip(LEVEL.color_tint_r.slider, "Per-channel colour tint / white balance (red).")
	level_tip(LEVEL.color_tint_g.slider, "Per-channel colour tint / white balance (green).")
	level_tip(LEVEL.color_tint_b.slider, "Per-channel colour tint / white balance (blue).")
	level_tip(LEVEL.vignette_intensity.slider, "Corner darkening strength. 0 disables vignetting.")
	level_tip(LEVEL.vignette_radius.slider, "Normalized distance where the vignette begins (1 is the corner).")
}

@(private)
level_build_optics :: proc(parent: u64) {
	body := level_section(parent, .Optics, false)
	defaults := Optics.renderer_scope_settings_default()
	LEVEL.scope_settings = defaults
	LEVEL.scope_loaded = false
	LEVEL.optics_post_loaded = false

	level_label(body, "level.optics.mode.label", "Scope mode", &LEVEL_LABEL_STYLE)
	mode_items: [4]CoreUI.UI_Widget_String
	level_combo_items(SCOPE_MODE_NAMES[:], mode_items[:])
	LEVEL.scope_mode = level_combo(
		body, "level.optics.mode", &LEVEL_CONTROL_STYLE, mode_items[:],
		i32(defaults.mode),
	)

	LEVEL.scope_magnification = level_slider_row(
		body, "optics.magnification", "Magnification",
		CoreUI.UI_Slider_Opts{min = 1, max = 16, value = defaults.magnification, step = 0.1},
	)
	LEVEL.scope_nvg_check = level_check(
		body, "level.optics.nvg", "NVG inside scope", &LEVEL_CHECK_STYLE, defaults.nvg,
	)
	LEVEL.scope_resolution = level_slider_row(
		body, "optics.resolution", "Aux camera resolution (0 = auto)",
		CoreUI.UI_Slider_Opts{min = 0, max = 2048, value = f32(defaults.resolution), step = 64},
	)
	LEVEL.scope_lens_radius = level_slider_row(
		body, "optics.lens_radius", "Lens radius",
		CoreUI.UI_Slider_Opts{min = 0.05, max = 1.5, value = defaults.lens_radius, step = 0.005},
	)
	LEVEL.scope_lens_softness = level_slider_row(
		body, "optics.lens_softness", "Lens softness",
		CoreUI.UI_Slider_Opts{min = 0.001, max = 0.25, value = defaults.lens_softness, step = 0.001},
	)
	LEVEL.scope_near_plane = level_slider_row(
		body, "optics.near_plane", "Aux near plane (m)",
		CoreUI.UI_Slider_Opts{min = 0, max = 5, value = defaults.aux_near_plane, step = 0.05},
	)

	level_label(body, "level.optics.lens.label", "Lens optics", &LEVEL_LABEL_STYLE)
	LEVEL.scope_lens_distortion = level_slider_row(
		body, "optics.lens_distortion", "Lens distortion",
		CoreUI.UI_Slider_Opts{min = -0.2, max = 0.4, value = defaults.lens_distortion, step = 0.005},
	)
	LEVEL.scope_chromatic_aberration = level_slider_row(
		body, "optics.chromatic_aberration", "Chromatic aberration",
		CoreUI.UI_Slider_Opts{min = 0, max = 0.02, value = defaults.chromatic_aberration, step = 0.0002},
	)
	LEVEL.scope_edge_blur = level_slider_row(
		body, "optics.edge_blur", "Edge blur",
		CoreUI.UI_Slider_Opts{min = 0, max = 0.03, value = defaults.edge_blur, step = 0.0005},
	)
	LEVEL.scope_focus = level_slider_row(
		body, "optics.focus", "Focus blur",
		CoreUI.UI_Slider_Opts{min = 0, max = 1, value = defaults.focus, step = 0.01},
	)
	LEVEL.scope_vignette = level_slider_row(
		body, "optics.vignette", "Vignette",
		CoreUI.UI_Slider_Opts{min = 0, max = 1, value = defaults.vignette, step = 0.01},
	)
	LEVEL.scope_eye_relief = level_slider_row(
		body, "optics.eye_relief", "Eye relief shadow",
		CoreUI.UI_Slider_Opts{min = 0, max = 1, value = defaults.eye_relief, step = 0.01},
	)
	LEVEL.scope_parallax = level_slider_row(
		body, "optics.parallax", "Reticle parallax",
		CoreUI.UI_Slider_Opts{min = 0, max = 1, value = defaults.parallax, step = 0.01},
	)
	LEVEL.scope_reticle_brightness = level_slider_row(
		body, "optics.reticle_brightness", "Reticle brightness",
		CoreUI.UI_Slider_Opts{min = 0, max = 1, value = defaults.reticle_brightness, step = 0.01},
	)

	level_label(body, "level.optics.nvg.label", "NVG / thermal", &LEVEL_LABEL_STYLE)
	nvg_items: [8]CoreUI.UI_Widget_String
	level_combo_items(NVG_PRESET_NAMES[:], nvg_items[:])
	LEVEL.nvg_preset_combo = level_combo(
		body, "level.optics.nvg_preset", &LEVEL_CONTROL_STYLE, nvg_items[:],
		i32(Optics.NVG_Tube_Preset.Gen3_Filmed),
	)
	LEVEL.nvg_gain = level_slider_row(
		body, "optics.nvg_gain", "NVG gain",
		CoreUI.UI_Slider_Opts{min = 0, max = 200000, value = 50000, step = 1000},
	)
	level_label(body, "level.optics.thermal_mode.label", "Thermal type", &LEVEL_LABEL_STYLE)
	thermal_items: [4]CoreUI.UI_Widget_String
	level_combo_items(THERMAL_MODE_NAMES[:], thermal_items[:])
	LEVEL.thermal_mode_combo = level_combo(
		body, "level.optics.thermal_mode", &LEVEL_CONTROL_STYLE, thermal_items[:], 0,
	)
	level_label(body, "level.optics.thermal_polarity.label", "Thermal polarity", &LEVEL_LABEL_STYLE)
	polarity_items: [2]CoreUI.UI_Widget_String
	level_combo_items(THERMAL_POLARITY_NAMES[:], polarity_items[:])
	LEVEL.thermal_polarity_combo = level_combo(
		body, "level.optics.thermal_polarity", &LEVEL_CONTROL_STYLE, polarity_items[:], 0,
	)
	level_label(body, "level.optics.thermal_sensor.label", "Thermal sensor", &LEVEL_LABEL_STYLE)
	sensor_items: [4]CoreUI.UI_Widget_String
	level_combo_items(THERMAL_SENSOR_NAMES[:], sensor_items[:])
	LEVEL.thermal_sensor_combo = level_combo(
		body, "level.optics.thermal_sensor", &LEVEL_CONTROL_STYLE, sensor_items[:], 0,
	)
	LEVEL.thermal_gain = level_slider_row(
		body, "optics.thermal_gain", "Thermal gain",
		CoreUI.UI_Slider_Opts{min = 0.1, max = 10, value = 1, step = 0.05},
	)
	LEVEL.thermal_fov_scale = level_slider_row(
		body, "optics.thermal_fov_scale", "Thermal FOV scale",
		CoreUI.UI_Slider_Opts{min = 0.1, max = 4, value = 1, step = 0.01},
	)
	LEVEL.thermal_misalignment = level_slider_row(
		body, "optics.thermal_misalignment", "Thermal misalignment",
		CoreUI.UI_Slider_Opts{min = 0, max = 1, value = 0, step = 0.01},
	)
	LEVEL.thermal_integration = level_slider_row(
		body, "optics.thermal_integration", "Thermal integration (s)",
		CoreUI.UI_Slider_Opts{min = 0, max = 2, value = Optics.THERMAL_INTEGRATION_DEFAULT, step = 0.01},
	)
	LEVEL.thermal_hysteresis = level_slider_row(
		body, "optics.thermal_hysteresis", "Thermal hysteresis",
		CoreUI.UI_Slider_Opts{min = 0, max = 0.5, value = Optics.THERMAL_HYSTERESIS_DEFAULT, step = 0.005},
	)

	level_label(body, "level.optics.masks.label", "Mask planes", &LEVEL_LABEL_STYLE)
	LEVEL.optics_mask_attach = level_button_tip(
		body, "level.optics.mask_attach", "Attach selected plane", &LEVEL_BUTTON_STYLE,
		level_optics_mask_attach_pressed, nil,
		"Attaches the selected Plane/Quad/Box brush as an optics mask (NVG, thermal and scope) that tracks the brush transform. Multiple planes form multi-tube masks.",
	)
	LEVEL.optics_mask_clear = level_button_tip(
		body, "level.optics.mask_clear", "Clear mask planes", &LEVEL_BUTTON_STYLE,
		level_optics_mask_clear_pressed, nil,
		"Detaches every attached mask plane.",
	)
	LEVEL.optics_mask_status = level_label(
		body, "level.optics.mask_status", "No mask planes attached", &LEVEL_NOTE_STYLE,
	)

	level_tip(LEVEL.scope_mode, "Off, screen-space magnification, auxiliary scene view, or hybrid (screen-space below 3x, auxiliary above).")
	level_tip(LEVEL.scope_magnification.slider, "Optical magnification factor. Hybrid switches to the auxiliary view at 3x and above.")
	level_tip(LEVEL.scope_nvg_check, "Applies the NVG tube transfer inside the scope image instead of the full screen.")
	level_tip(LEVEL.scope_resolution.slider, "Auxiliary scope target edge in pixels. 0 picks 256/384/512/768 by magnification.")
	level_tip(LEVEL.scope_lens_radius.slider, "Radius of the circular scope mask in aspect-corrected normalized coordinates.")
	level_tip(LEVEL.scope_lens_softness.slider, "Edge feather width of the scope lens mask.")
	level_tip(LEVEL.scope_near_plane.slider, "Near plane override for the auxiliary view; use it to clear camera-mounted viewmodels.")
	level_tip(LEVEL.scope_lens_distortion.slider, "Signed radial lens distortion. Positive bows the image like a barrel; 0 is rectilinear.")
	level_tip(LEVEL.scope_chromatic_aberration.slider, "Radial red/blue fringing near the lens edge.")
	level_tip(LEVEL.scope_edge_blur.slider, "Field-curvature softness growing toward the edge of the lens.")
	level_tip(LEVEL.scope_focus.slider, "Global defocus blur. 0 is sharp; higher values model an out-of-focus optic.")
	level_tip(LEVEL.scope_vignette.slider, "Darkening toward the edge of the lens.")
	level_tip(LEVEL.scope_eye_relief.slider, "Asymmetric eye-relief shadow inside the eyepiece. The demo shifts it with camera rotation, movement and footsteps.")
	level_tip(LEVEL.scope_parallax.slider, "Reticle parallax from eye-box motion. The demo drives it from camera rotation, movement and footsteps.")
	level_tip(LEVEL.scope_reticle_brightness.slider, "Etched reticle brightness. 0 disables the reticle; higher values illuminate it.")
	level_tip(LEVEL.nvg_preset_combo, "Selects an image-intensifier tube preset. Choosing one applies its parameters and default gain; the gain slider can then be tuned.")
	level_tip(LEVEL.nvg_gain.slider, "Manual NVG gain. Higher gain lifts shadow detail and clarity up to saturation, while adding scintillation snow and sparse photon speckle; excessive gain degrades the image.")
	level_tip(LEVEL.thermal_mode_combo, "Thermal presentation: off, full thermal, patrol, or outline.")
	level_tip(LEVEL.thermal_polarity_combo, "White-hot or black-hot thermal polarity.")
	level_tip(LEVEL.thermal_sensor_combo, "Thermal sensor profile: resolution of the sensor G-buffer and its frame grid.")
	level_tip(LEVEL.thermal_gain.slider, "Thermal sensor gain applied to the temperature field.")
	level_tip(LEVEL.thermal_fov_scale.slider, "Crops the thermal field of view relative to the host view: 1 keeps the host FOV, smaller values zoom toward the optical axis.")
	level_tip(LEVEL.thermal_misalignment.slider, "COTI clamp misalignment: shifts the thermal image against the NV scene at close range and converges at distance.")
	level_tip(LEVEL.thermal_integration.slider, "Microbolometer temporal integration time constant in seconds. Higher values average sensor noise over time; 0 disables integration.")
	level_tip(LEVEL.thermal_hysteresis.slider, "Thermal hysteresis deadband. Suppresses small frame-to-frame drift while still following real scene changes.")
}

@(private)
level_build_chunks :: proc(parent: u64) {
	body := level_section(parent, .Chunks, false)
	LEVEL.chunk_info = level_label(body, "level.chunk.info", "", &LEVEL_NOTE_STYLE)
	level_tip(LEVEL.chunk_info, "The loaded map and its root entity count.")
	level_label_tip(
		body, "level.chunk.size.label", "Chunk size (cells)", &LEVEL_LABEL_STYLE,
		"Project-wide world chunk edge in cells. Used when a map is baked.",
	)
	LEVEL.chunk_box = level_text_box_tip(
		body, "level.chunk.size", "", &LEVEL_CONTROL_STYLE, 16,
		"Chunk size in cells, 1..4096. Apply needs a map rebake and restart.",
	)
	level_label_tip(
		body, "level.chunk.cell.label", "Cell size (metres)", &LEVEL_LABEL_STYLE,
		"Metres per cell. Together with chunk size this defines the world grid.",
	)
	LEVEL.cell_box = level_text_box_tip(
		body, "level.chunk.cell", "", &LEVEL_CONTROL_STYLE, 16,
		"Cell size in metres, 0.01..1024. Apply needs a map rebake and restart.",
	)
	LEVEL.cubic_check = level_check_tip(
		body, "level.chunk.cubic", "Cubic chunks", &LEVEL_CHECK_STYLE, false,
		"Bakes cubic (3D) chunk membership instead of a 2D grid.",
	)
	LEVEL.chunk_edge = level_label(body, "level.chunk.edge", "", &LEVEL_NOTE_STYLE)
	LEVEL.chunk_warning = level_label(body, "level.chunk.warning", "", &LEVEL_NOTE_STYLE)
	level_tip(LEVEL.chunk_warning, "The project grid is shared by every map in the project.")
	LEVEL.chunk_apply = level_button_tip(
		body, "level.chunk.apply", LEVEL_CHUNK_APPLY_TEXT, &LEVEL_BUTTON_STYLE,
		level_chunks_apply_pressed, nil,
		"First press validates and arms the change; the second press writes it to the project.",
	)
	LEVEL.chunk_cancel = level_button_tip(
		body, "level.chunk.cancel", "Cancel", &LEVEL_BUTTON_STYLE,
		level_chunks_cancel_pressed, nil, "Disarms a pending chunk change.",
	)
	level_set_enabled(LEVEL.chunk_cancel, false)
	LEVEL.chunk_bounds = level_check_tip(
		body, "level.chunk.bounds", "Show chunk bounds", &LEVEL_CHECK_STYLE, false,
		"Switches the viewport debug view to Chunk Bounds.",
	)
}

@(private)
level_build_terrain :: proc(parent: u64) {
	body := level_section(parent, .Terrain, false)
	LEVEL.terrain_status = level_label(body, "level.terrain.status", "", &LEVEL_NOTE_STYLE)

	nodegraph := level_button_tip(
		body, "level.terrain.nodegraph", "Edit Terrain Graph...",
		&LEVEL_BUTTON_STYLE, level_terrain_nodegraph_pressed, nil,
		"Opens the terrain node graph. Add a Terrain Output node there and press Generate Terrain.",
	)
	material_graph := level_button_tip(
		body, "level.terrain.material_graph", "Edit Terrain Material Graph...",
		&LEVEL_BUTTON_STYLE, level_terrain_material_graph_pressed, nil,
		"Opens the terrain material graph. Use Apply to Terrain there to bind it to this terrain.",
	)

	// The assigned material-graph asset is edited through the Inspector resource
	// slot (drag .bgraph or right-click Create new); the Level panel only opens
	// the material graph editor.

	LEVEL.terrain_auto_lod = level_check_tip(
		body, "level.terrain.auto_lod", "Auto LOD at distance", &LEVEL_CHECK_STYLE, true,
		"Lets the runtime drop terrain LOD levels with distance. Applied on the next Generate.",
	)
	level_label_tip(
		body, "level.terrain.lod.label", "LOD distance (m)", &LEVEL_LABEL_STYLE,
		"Distance where terrain LOD starts. 0 disables the distance cull.",
	)
	LEVEL.terrain_lod_box = level_text_box_tip(
		body, "level.terrain.lod", "16", &LEVEL_CONTROL_STYLE, 16,
		"LOD distance in metres. Applied on the next Generate.",
	)
	LEVEL.terrain_detail = level_slider_row(
		body, "terrain.detail", "Mesh detail",
		CoreUI.UI_Slider_Opts{min = 0.05, max = 2.0, value = 0.5, step = 0.05},
	)
	level_tip(
		LEVEL.terrain_detail.slider,
		"Terrain mesh density. Below 0.5 each step coarsens the near mesh by a whole LOD (doubles the sample spacing, quarters the triangle count), so lowering it reduces triangles uniformly at every distance. Applied live and saved with Save to project.",
	)

	level_label_tip(
		body, "level.terrain.chunks.label", "Chunks per side (square)", &LEVEL_LABEL_STYLE,
		"Terrain size in 16-cell chunks per side. Changing it does not resize an existing terrain; regenerate to apply.",
	)
	LEVEL.terrain_chunks_box = level_text_box_tip(
		body, "level.terrain.chunks", "16", &LEVEL_CONTROL_STYLE, 16,
		"Square terrain size in chunks. Range 1..4096; each chunk is 16 cells. Above 256 chunks (4096 cells) the terrain is generated tiled and paged from disk.",
	)
	LEVEL.terrain_size_label = level_label(
		body, "level.terrain.size", "", &LEVEL_NOTE_STYLE,
	)
	LEVEL.terrain_pages_label = level_label(
		body, "level.terrain.pages", "", &LEVEL_NOTE_STYLE,
	)
	level_tip(LEVEL.terrain_pages_label, "Live terrain streaming statistics from the renderer.")

	// Terrain regions: each region is an independent authored heightfield, published
	// to its own renderer terrain instance.
	LEVEL.terrain_region_label = level_label(
		body, "level.terrain.region", "", &LEVEL_NOTE_STYLE,
	)
	level_tip(LEVEL.terrain_region_label, "The region the authoring tools edit. Each region is an independent heightfield.")
	level_label_tip(
		body, "level.terrain.region.select.label", "Active region", &LEVEL_LABEL_STYLE,
		"Selects the region edited by the terrain, splat and sculpt tools.",
	)
	region_count := level_terrain_region_count()
	region_items := make([]CoreUI.UI_Widget_String, region_count, context.temp_allocator)
	for i in 0 ..< region_count {
		region := level_terrain_region_at(i)
		label := level_terrain_region_display_name(region)
		level_combo_item(label, i, region_items)
	}
	LEVEL.terrain_region_combo = level_combo(
		body, "level.terrain.region.select", &LEVEL_CONTROL_STYLE, region_items, 0,
	)
	level_tip(LEVEL.terrain_region_combo, "Switches the active authoring region. Region 0 is the active slot; names are saved in .blevel.")
	LEVEL.terrain_region_last = 0
	LEVEL.terrain_region_sig = ~u64(0)
	LEVEL.terrain_region_name_id = ~u64(0)
	LEVEL.terrain_region_name_box = level_labeled_field(
		body, "level.terrain.region.name", "Region name", "",
		"Authored display name for the active region. Empty shows Region <id>.", 48,
	)
	LEVEL.terrain_region_add = level_button_tip(
		body, "level.terrain.region.add", "Add Region",
		&LEVEL_BUTTON_STYLE, level_region_add_pressed, nil,
		"Creates a flat region beside the active one, copying its size, cell size, height scale, method and LOD.",
	)
	LEVEL.terrain_region_duplicate = level_button_tip(
		body, "level.terrain.region.duplicate", "Duplicate Region",
		&LEVEL_BUTTON_STYLE, level_region_duplicate_pressed, nil,
		"Copies the active region beside it with its heightfield, deformation, splat and look settings.",
	)
	LEVEL.terrain_region_remove = level_button_tip(
		body, "level.terrain.region.remove", "Remove Active Region",
		&LEVEL_BUTTON_STYLE, level_region_remove_pressed, nil,
		"Deletes the active region. The last remaining region cannot be removed.",
	)
	LEVEL.terrain_region_next = level_button_tip(
		body, "level.terrain.region.next", "Next Region",
		&LEVEL_BUTTON_STYLE, level_region_next_pressed, nil,
		"Cycles the active region in ascending stable region id.",
	)
	LEVEL.terrain_region_resize = level_button_tip(
		body, "level.terrain.region.resize", "Resize Active Region",
		&LEVEL_BUTTON_STYLE, level_region_resize_pressed, nil,
		"Resamples the active materialized region to the chunks, cell size and height scale above, keeping its world centre. Not undoable; source generation is not re-run.",
	)
	level_label_tip(
		body, "level.terrain.cell.label", "Cell size (m)", &LEVEL_LABEL_STYLE,
		"Metres per heightfield cell. Applied on the next Generate.",
	)
	LEVEL.terrain_cell_box = level_text_box_tip(
		body, "level.terrain.cell", "1.0", &LEVEL_CONTROL_STYLE, 16,
		"Cell size in metres. Range 0.01..1024. Applied on the next Generate.",
	)
	level_label_tip(
		body, "level.terrain.height.label", "Height scale (m)", &LEVEL_LABEL_STYLE,
		"Vertical range that a white heightmap value maps to. Applied on the next Generate.",
	)
	LEVEL.terrain_height_box = level_text_box_tip(
		body, "level.terrain.height", "16", &LEVEL_CONTROL_STYLE, 16,
		"Height scale in metres. Range 0.01..100000. Applied on the next Generate.",
	)
	level_label_tip(
		body, "level.terrain.curve.label", "Heightmap filter", &LEVEL_LABEL_STYLE,
		"How heightmap texels are filtered: Linear, Smooth (smoothstep), or Cubic (Catmull-Rom).",
	)
	curve_items: [3]CoreUI.UI_Widget_String
	level_combo_item("Linear", 0, curve_items[:])
	level_combo_item("Smooth", 1, curve_items[:])
	level_combo_item("Cubic (bicubic)", 2, curve_items[:])
	LEVEL.terrain_curve_combo = level_combo(
		body, "level.terrain.curve", &LEVEL_CONTROL_STYLE, curve_items[:], 0,
	)
	level_tip(LEVEL.terrain_curve_combo, "Heightmap resampling filter used by Generate. Applied on the next Generate.")
	LEVEL.terrain_heightmap = level_button_tip(
		body, "level.terrain.heightmap", "Generate from Heightmap...",
		&LEVEL_BUTTON_STYLE, level_heightmap_browse_pressed, nil,
		"Generates from an 8- or 16-bit PNG, resampled to the chosen chunk resolution. Existing splat and deformation sidecars load automatically.",
	)
	LEVEL.terrain_regenerate = level_button_tip(
		body, "level.terrain.regenerate", "Regenerate Terrain",
		&LEVEL_BUTTON_STYLE, level_terrain_regenerate_pressed, nil,
		"Re-runs generation with the values above and the existing source (heightmap or terrain graph). Keeps the terrain position and material bindings.",
	)
	LEVEL.terrain_new = level_button_tip(
		body, "level.terrain.new", "New Blank Terrain",
		&LEVEL_BUTTON_STYLE, level_terrain_new_pressed, nil,
		"Reserves a flat terrain with the chunks, cell size, height scale, filter and mesh method above. Stops any background build and replaces the active region's grid.",
	)
	LEVEL.terrain_clear_deform = level_button_tip(
		body, "level.terrain.clear_deform", "Clear Deformation",
		&LEVEL_BUTTON_STYLE, level_terrain_clear_deform_pressed, nil,
		"Resets every sculpt delta back to the undeformed heightmap base. Undoable as one sculpt command.",
	)
	LEVEL.terrain_delete = level_button_tip(
		body, "level.terrain.delete", "Delete Terrain",
		&LEVEL_BUTTON_STYLE, level_terrain_delete_pressed, nil,
		"Removes the active region and its backing Terrain node; deleting the last region clears the terrain. Not undoable.",
	)
	LEVEL.terrain_grid = level_check_tip(
		body, "level.terrain.grid", "Show terrain grid", &LEVEL_CHECK_STYLE, false,
		"Draws the editor terrain grid over the heightfield. Independent of the chunk grid and the Wireframe view.",
	)
	collider_row := level_hbox(body, "level.terrain.collider.row", &LEVEL_ROW_STYLE)
	LEVEL.terrain_collider_check = level_check_tip(
		collider_row, "level.terrain.collider", "Physics collider", &LEVEL_CHECK_STYLE, true,
		"Publishes the authored heightfield as a static physics collider. Off destroys the heightfield collider.",
	)
	LEVEL.terrain_collider_status = level_label(
		body, "level.terrain.collider.status", "", &LEVEL_NOTE_STYLE,
	)
	level_tip(LEVEL.terrain_collider_status, "Current physics heightfield collider state for the active region.")
	LEVEL.terrain_shelved[0] = level_button(
		body, "level.terrain.runtime", "Generate at Runtime",
		&LEVEL_BUTTON_STYLE, level_shelved_pressed,
	)
	level_tip(LEVEL.terrain_shelved[0], "Not implemented: runtime generation is disabled. Generation is editor-time only.")
	level_label_tip(
		body, "level.terrain.runtime.note", "Runtime generation is not implemented yet.",
		&LEVEL_NOTE_STYLE, "Terrain is generated in the editor and saved with the level.",
	)

	LEVEL.terrain_live = {
		LEVEL.terrain_chunks_box,
		LEVEL.terrain_cell_box,
		LEVEL.terrain_height_box,
		LEVEL.terrain_curve_combo,
		LEVEL.terrain_heightmap,
		LEVEL.terrain_regenerate,
		nodegraph,
		material_graph,
		LEVEL.terrain_auto_lod,
		LEVEL.terrain_lod_box,
		LEVEL.terrain_detail.slider,
		LEVEL.terrain_new,
		LEVEL.terrain_clear_deform,
		LEVEL.terrain_delete,
	}
	for id in LEVEL.terrain_shelved do level_set_enabled(id, false)
}

@(private)
level_build_splat :: proc(parent: u64) {
	body := level_section(parent, .Splat, false)
	LEVEL.splat_status = level_label(body, "level.splat.status", "", &LEVEL_NOTE_STYLE)
	LEVEL.splat_status_key = ~u64(0)
	LEVEL.splat_status_layer = -2
	LEVEL.splat_layers_last = -1
	LEVEL.splat_name_layer = -2
	LEVEL.splat_name_doc = ~u64(0)
	LEVEL.splat_name_layers = 0

	level_label_tip(
		body, "level.splat.asset.label", "Splat layer asset", &LEVEL_LABEL_STYLE,
		"The .slayer asset that defines this splat map's named layer slots. A shared asset can be bound by several levels.",
	)
	LEVEL.splat_layer_asset_box = level_text_box_tip(
		body, "level.splat.asset", "", &LEVEL_CONTROL_STYLE, 512,
		"Path of the .slayer bound to this terrain. A default .slayer is created beside the .blevel on save.",
	)
	LEVEL.splat_layer_pick = level_button_tip(
		body, "level.splat.asset.bind", "Bind .slayer...", &LEVEL_BUTTON_STYLE,
		level_splat_layer_pick_pressed, nil,
		"Binds an existing .slayer to this terrain, preserving the splat map's painted texels.",
	)

	level_label_tip(
		body, "level.splat.layer.label", "Layer", &LEVEL_LABEL_STYLE,
		"The material layer being painted. Value 0 is the reserved base (no splat).",
	)
	count := level_splat_material_count(&LEVEL_DOC_VALUE.terrain)
	items := make([]CoreUI.UI_Widget_String, count, context.temp_allocator)
	for i in 0 ..< count {
		level_combo_item(level_splat_layer_label(&LEVEL_DOC_VALUE.terrain.splat, i + 1), i, items)
	}
	selected := i32(-1)
	if count > 0 do selected = 0
	LEVEL.splat_layer = level_combo(
		body, "level.splat.layer", &LEVEL_CONTROL_STYLE, items, selected,
	)
	LEVEL.splat_layers_last = i32(max(LEVEL_DOC_VALUE.terrain.splat.layer_count, 1))
	level_tip(LEVEL.splat_layer, "Painting writes the active layer value into the greyscale splat map.")

	add_row := level_hbox(body, "level.splat.add.row", &LEVEL_ROW_STYLE)
	LEVEL.splat_add_layer = level_button_tip(
		add_row, "level.splat.add", "Add Layer", &LEVEL_ROW_BUTTON_STYLE,
		level_splat_add_layer_pressed, nil,
		"Assigns the next greyscale layer value and selects it.",
	)
	LEVEL.splat_delete = level_button_tip(
		add_row, "level.splat.delete", "Delete Current Layer", &LEVEL_ROW_BUTTON_STYLE,
		level_splat_delete_pressed, nil,
		"Removes the selected material layer and clears its texels to the base.",
	)

	LEVEL.splat_name_box = level_text_box_tip(
		body, "level.splat.name", "", &LEVEL_CONTROL_STYLE,
		i32(LEVEL_SPLAT_NAME_CAP), "Name of the selected layer.",
	)

	LEVEL.splat_erase = level_check_tip(
		body, "level.splat.erase", "Erase tool", &LEVEL_CHECK_STYLE, false,
		"Painting writes the base layer (no splat) so the brush erases coverage.",
	)

	LEVEL.splat_radius = level_slider_row(body, "splat.radius", "Radius (m)", {1, 64, 12, 0.5})
	LEVEL.splat_strength = level_slider_row(body, "splat.strength", "Strength", {0.05, 1, 0.5, 0.05})
	LEVEL.splat_falloff = level_slider_row(body, "splat.falloff", "Falloff", {0, 1, 0.6, 0.05})
	level_tip(LEVEL.splat_radius.slider, "Splat brush radius in metres.")
	level_tip(LEVEL.splat_strength.slider, "How much of the falloff footprint reaches the paint threshold.")
	level_tip(LEVEL.splat_falloff.slider, "0 is a soft edge, 1 is a hard core.")

	fill_row := level_hbox(body, "level.splat.fill.row", &LEVEL_ROW_STYLE)
	LEVEL.splat_fill = level_button_tip(
		fill_row, "level.splat.fill", "Fill Layer", &LEVEL_ROW_BUTTON_STYLE,
		level_splat_fill_pressed, nil,
		"Makes the selected layer cover the whole terrain.",
	)
	LEVEL.splat_reset_layer = level_button_tip(
		fill_row, "level.splat.reset_layer", "Reset Layer", &LEVEL_ROW_BUTTON_STYLE,
		level_splat_reset_layer_pressed, nil,
		"Clears the selected layer's coverage back to the base layer.",
	)
	LEVEL.splat_reset = level_button_tip(
		fill_row, "level.splat.reset", "Reset to Layer 1", &LEVEL_ROW_BUTTON_STYLE,
		level_splat_reset_pressed, nil,
		"Makes layer 1 cover the whole terrain.",
	)
	reset_row := level_hbox(body, "level.splat.invert.row", &LEVEL_ROW_STYLE)
	LEVEL.splat_invert = level_button_tip(
		reset_row, "level.splat.invert", "Invert Layer", &LEVEL_ROW_BUTTON_STYLE,
		level_splat_invert_pressed, nil,
		"Swaps the selected layer with the reserved base layer; other material layers are untouched.",
	)
	LEVEL.splat_res_box = level_labeled_field(
		body, "level.splat.res", "Resolution", "",
		"Splat map resolution per side (16..4096 texels). Applied by Resize Splat; resampling is not undoable.",
		8,
	)
	LEVEL.splat_res_apply = level_button_tip(
		body, "level.splat.res.apply", "Resize Splat", &LEVEL_BUTTON_STYLE,
		level_splat_res_apply_pressed, nil,
		"Resamples the splat map to the square resolution above, preserving layer ids and names. Not undoable.",
	)
	LEVEL.splat_res_last = 0

	LEVEL.splat_tools = {
		LEVEL.splat_layer,
		LEVEL.splat_layer_asset_box,
		LEVEL.splat_layer_pick,
		LEVEL.splat_add_layer,
		LEVEL.splat_delete,
		LEVEL.splat_name_box,
		LEVEL.splat_erase,
		LEVEL.splat_radius.slider,
		LEVEL.splat_strength.slider,
		LEVEL.splat_falloff.slider,
		LEVEL.splat_fill,
		LEVEL.splat_reset_layer,
		LEVEL.splat_reset,
		LEVEL.splat_invert,
		LEVEL.splat_res_box,
		LEVEL.splat_res_apply,
	}
	level_label_tip(
		body, "level.splat.note", "Left-drag over the terrain to paint the active layer. Use the viewport view picker's Splat Map view to see layer ids over the lit terrain.",
		&LEVEL_NOTE_STYLE, "Requires Splat mode and a generated terrain.",
	)
}

@(private)
level_build_sculpt_inspector :: proc(parent: u64) {
	LEVEL.sculpt_status = level_label(parent, "level.sculpt.status", "", &LEVEL_NOTE_STYLE)
	level_label_tip(
		parent, "level.sculpt.tool.note",
		"Pick a sculpt tool from the column on the left of the viewport while Sculpt mode is active.",
		&LEVEL_NOTE_STYLE,
		"Blender-style brush column. Hotkeys: B / Shift+B cycle tools; 1..5 switch modes.",
	)

	LEVEL.sculpt_radius = level_tight_slider_row(parent, "sculpt.radius", "Radius", {1, 64, 8, 0.5})
	LEVEL.sculpt_strength = level_tight_slider_row(parent, "sculpt.strength", "Strength", {0.05, 1, 0.5, 0.05})
	LEVEL.sculpt_falloff = level_tight_slider_row(parent, "sculpt.falloff", "Falloff", {0, 1, 0.6, 0.05})
	level_tip(LEVEL.sculpt_radius.slider, "Brush radius in metres.")
	level_tip(
		LEVEL.sculpt_strength.slider,
		"Displacement tools use metres per second scaled by radius; blend tools use a 0..1 blend.",
	)
	level_tip(LEVEL.sculpt_falloff.slider, "0 is a soft edge, 1 is a hard core.")

	level_label_tip(
		parent, "level.sculpt.noise.label", "Seeded noise", &LEVEL_LABEL_STYLE,
		"Modulates displacement per sample. Amplitude 0 disables noise.",
	)
	LEVEL.sculpt_noise_amp = level_tight_slider_row(parent, "sculpt.noise.amp", "Amplitude", {0, 1, 0, 0.05})
	LEVEL.sculpt_noise_freq = level_tight_slider_row(parent, "sculpt.noise.freq", "Frequency", {0.02, 2, 0.25, 0.02})
	level_tip(LEVEL.sculpt_noise_amp.slider, "Seeded noise amplitude as a fraction of the brush strength (0..1).")
	level_tip(LEVEL.sculpt_noise_freq.slider, "Noise frequency in world units. Higher values make finer variation.")
	LEVEL.sculpt_noise_octaves = level_tight_field_row(
		parent, "sculpt.noise.octaves", "Octaves", "1",
		"Noise octave count (1..6). More octaves add detail at half-amplitude steps.", 4,
	)
	LEVEL.sculpt_seed = level_tight_field_row(
		parent, "sculpt.seed", "Seed", "0",
		"Seed for the deterministic sculpt noise. Same seed and footprint replays the same dab.", 12,
	)

	level_label_tip(
		parent, "level.sculpt.rim.label", "Squash rim", &LEVEL_LABEL_STYLE,
		"Controls the raised ring around a Squash dab.",
	)
	LEVEL.sculpt_rim_offset = level_tight_slider_row(parent, "sculpt.rim.offset", "Rim offset", {0, 1, 0.7, 0.05})
	LEVEL.sculpt_rim_width = level_tight_slider_row(parent, "sculpt.rim.width", "Rim width", {0.05, 0.5, 0.2, 0.05})
	LEVEL.sculpt_rim_gain = level_tight_slider_row(parent, "sculpt.rim.gain", "Rim gain", {0, 2, 1, 0.05})
	level_tip(LEVEL.sculpt_rim_offset.slider, "Normalised radius of the Squash rim (0..1).")
	level_tip(LEVEL.sculpt_rim_width.slider, "Width of the Squash rim in normalised radius units.")
	level_tip(LEVEL.sculpt_rim_gain.slider, "Strength multiplier of the Squash rim. 0 removes the rim.")
	LEVEL.sculpt_max_depth = level_tight_slider_row(parent, "sculpt.max_depth", "Depth cap", {0, 64, 0, 0.5})
	level_tip(
		LEVEL.sculpt_max_depth.slider,
		"Maximum absolute deformation in metres for displacement tools. 0 is unbounded; per-layer rules override it.",
	)

	rule_row := level_hbox(parent, "level.sculpt.rule.row", &LEVEL_TIGHT_ROW_STYLE)
	rule_label := level_label(rule_row, "level.sculpt.rule.label", "Surface rule", &LEVEL_TIGHT_LABEL_STYLE)
	level_tip(rule_label, "Per-splat-layer deformation gate: softness scales the brush, max depth caps displacement.")
	rule_items: [LEVEL_SPLAT_CHANNELS]CoreUI.UI_Widget_String
	for i in 0 ..< LEVEL_SPLAT_CHANNELS {
		level_combo_item(fmt.tprintf("Surface %d", i), i, rule_items[:])
	}
	LEVEL.sculpt_rule_layer = level_combo(
		rule_row, "level.sculpt.rule.layer", &LEVEL_TIGHT_CONTROL_STYLE, rule_items[:], 0,
	)
	level_tip(LEVEL.sculpt_rule_layer, "Splat layer id whose surface rule is edited below (0..3).")
	LEVEL.sculpt_rule_layer_last = -1
	LEVEL.sculpt_rule_softness = level_tight_slider_row(parent, "sculpt.rule.softness", "Softness", {0, 1, 1, 0.05})
	LEVEL.sculpt_rule_depth = level_tight_slider_row(parent, "sculpt.rule.depth", "Rule depth", {0, 64, 0, 0.5})
	level_tip(LEVEL.sculpt_rule_softness.slider, "0 makes the surface rigid; 1 applies full brush strength.")
	level_tip(LEVEL.sculpt_rule_depth.slider, "Per-layer maximum deformation in metres. 0 is unbounded.")

	// Micro-decal authoring: a footprint is a normal-depth mark, not geometry.
	level_label_tip(
		parent, "level.sculpt.decal.label", "Decals", &LEVEL_LABEL_STYLE,
		"Normal-depth footprints and tracks. They shade the terrain surface, never the height field or collider, and are saved in .blevel.",
	)
	LEVEL.decal_radius = level_tight_slider_row(parent, "sculpt.decal.radius", "Radius", {0.05, 16, 0.5, 0.05})
	LEVEL.decal_depth = level_tight_slider_row(parent, "sculpt.decal.depth", "Depth", {0, 1, 0.25, 0.05})
	LEVEL.decal_strength = level_tight_slider_row(parent, "sculpt.decal.strength", "Strength", {0, 1, 1, 0.05})
	LEVEL.decal_shoulder = level_tight_slider_row(parent, "sculpt.decal.shoulder", "Shoulder", {0, 1, 0, 0.05})
	LEVEL.decal_rotation = level_tight_slider_row(parent, "sculpt.decal.rotation", "Rotation", {-180, 180, 0, 5})
	LEVEL.decal_texture_box = level_tight_field_row(
		parent, "sculpt.decal.texture", "Texture", "",
		"Optional asset-root-relative texture path (.btex/.png). Empty places a normal-depth mark; a texture blends its albedo over the mark.", 96,
	)
	level_tip(LEVEL.decal_radius.slider, "Half-length of a footprint or track mark in metres.")
	level_tip(LEVEL.decal_depth.slider, "Visual occlusion depth of the mark, 0..1.")
	level_tip(LEVEL.decal_strength.slider, "Coverage weight of each decal mark, 0..1.")
	level_tip(
		LEVEL.decal_shoulder.slider,
		"Falloff shape: 0 is a soft smooth falloff, 1 flattens the core and tightens the edge transition.",
	)
	level_tip(LEVEL.decal_rotation.slider, "Rotation in degrees of a textured decal's U axis around its centre.")
	decal_row := level_hbox(parent, "level.sculpt.decal.actions", &LEVEL_TIGHT_ROW_STYLE)
	LEVEL.decal_stamp = level_button_tip(
		decal_row, "level.sculpt.decal", "Place Decal", &LEVEL_ROW_BUTTON_STYLE,
		level_decal_stamp_pressed, nil,
		"Places one footprint decal at the current brush cursor. Hover the terrain first; it changes shading, not height.",
	)
	LEVEL.decal_clear = level_button_tip(
		decal_row, "level.sculpt.decal.clear", "Clear", &LEVEL_ROW_BUTTON_STYLE,
		level_decal_clear_pressed, nil,
		"Removes every terrain decal. Undoable.",
	)
	LEVEL.decal_track = level_check_tip(
		parent, "level.sculpt.decal.track", "Track Drag", &LEVEL_CHECK_STYLE, false,
		"When enabled, left-dragging over the terrain stamps a connected track of decals instead of sculpting. One undo command per drag.",
	)

	LEVEL.sculpt_tools = {
		LEVEL.sculpt_radius.slider,
		LEVEL.sculpt_strength.slider,
		LEVEL.sculpt_falloff.slider,
		LEVEL.sculpt_noise_amp.slider,
		LEVEL.sculpt_noise_freq.slider,
		LEVEL.sculpt_noise_octaves,
		LEVEL.sculpt_seed,
		LEVEL.sculpt_rim_offset.slider,
		LEVEL.sculpt_rim_width.slider,
		LEVEL.sculpt_rim_gain.slider,
		LEVEL.sculpt_max_depth.slider,
		LEVEL.sculpt_rule_layer,
		LEVEL.sculpt_rule_softness.slider,
		LEVEL.sculpt_rule_depth.slider,
		LEVEL.decal_stamp,
		LEVEL.decal_clear,
		LEVEL.decal_radius.slider,
		LEVEL.decal_depth.slider,
		LEVEL.decal_strength.slider,
		LEVEL.decal_shoulder.slider,
		LEVEL.decal_rotation.slider,
		LEVEL.decal_texture_box,
		LEVEL.decal_track,
	}
	level_modes_gate()
}

@(private)
level_build_uv_panel :: proc(body: u64) {
	LEVEL.geometry_status = level_label(body, "level.uv.status", "", &LEVEL_NOTE_STYLE)
	level_label_tip(
		body, "level.uv.note",
		"Drag in the UV canvas to move, scale and rotate the selected UVs (vertices, edges, faces or the whole mesh selected in the viewport). Drop a texture or material from the Asset Browser onto the canvas or a brush face.",
		&LEVEL_NOTE_STYLE,
		"UV mode (7) opens this Inspector tab. Box/Ctrl selection works in the viewport; right-click for geometry operations.",
	)

	uv_style := CoreUI.UI_Widget_Style {
		has_box       = true,
		bg            = {0.05, 0.06, 0.08, 1},
		border        = {0.25, 0.30, 0.38, 1},
		border_width  = 1,
		corner_radius = 2,
		min_size      = {0, 220},
		size_flags_h  = CoreUI.UI_SIZE_FILL,
		size_flags_v  = CoreUI.UI_SIZE_FILL | CoreUI.UI_SIZE_EXPAND,
		shrink_weight = 1,
		clip          = true,
	}
	LEVEL.uv_editor.canvas = 0
	if w := level_widgets(); w != nil && w.make_canvas != nil {
		name := "level.uv.editor"
		LEVEL.uv_editor.canvas = w.make_canvas(
			w.instance, EXT.ui_ctx, body, raw_data(name), u32(len(name)),
			{0, 0, 0, 0}, &uv_style, 0, level_uv_canvas_paint, nil,
		)
		level_tip(
			LEVEL.uv_editor.canvas,
			"UV canvas: drag to move the selected UVs, red/green handles scale, yellow ring or Ctrl+drag rotates around the selection. Drop a texture or material here to assign it to the selected faces.",
		)
	}
	LEVEL.uv_editor.snap = level_check_tip(
		body, "level.uv.snap", "Snap", &LEVEL_CHECK_STYLE, true,
		"Snaps UV translation and scale to 1/16 and rotation to 15 degree steps while dragging in the UV canvas.",
	)

	// Default material and per-face material / planar UV editing.
	fields := &LEVEL.brush_fields
	fields.texture_label = level_label_tip(
		body, "level.brush.texture.label", "Primitive material / texture", &LEVEL_LABEL_STYLE,
		"Default material path or key for every face without its own material. Empty uses the default material.",
	)
	fields.texture_box = level_text_box_tip(
		body, "level.brush.texture", "", &LEVEL_FIELD_STYLE, 256,
		"Default material path or key for every face without its own material. Empty uses the default material.",
	)
	fields.source_label = level_label_tip(
		body, "level.brush.source.label", "Mesh source (.bmodel / .bmesh)", &LEVEL_LABEL_STYLE,
		"Path to an existing cooked model or mesh for a Custom Mesh primitive. Relative to the asset root or project root; absolute paths also work.",
	)
	fields.source_box = level_text_box_tip(
		body, "level.brush.source", "", &LEVEL_FIELD_STYLE, 256,
		"Path to an existing cooked model or mesh for a Custom Mesh primitive.",
	)
	fields.source_browse = level_button_tip(
		body, "level.brush.source.browse", "Browse...", &LEVEL_BUTTON_STYLE,
		level_brush_source_browse_pressed, nil,
		"Picks an existing cooked .bmodel or .bmesh for the selected Custom Mesh primitive.",
	)

	ff := &LEVEL.brush_face_fields
	ff.combo_label = level_label_tip(
		body, "level.brush.face.label", "Face", &LEVEL_LABEL_STYLE,
		"Selects the face whose material and planar UV mapping are edited. Click a face in Face mode or pick it here.",
	)
	empty_face_items := [1]CoreUI.UI_Widget_String{{}}
	ff.face_combo = level_combo(body, "level.brush.face", &LEVEL_CONTROL_STYLE, empty_face_items[:], -1)
	level_tip(ff.face_combo, "Selects the face whose material and planar UV mapping are edited.")
	ff.face_last = -1
	ff.face_sig = ~u64(0)
	ff.face_brush_id = CoreEditor.LEVEL_OBJECT_ID_INVALID

	ff.material_combo_label = level_label_tip(
		body, "level.brush.face.material_pick.label", "Material library", &LEVEL_LABEL_STYLE,
		"Material names read from the project's materials.bmat. Pick one to assign it to the selected face; the first entry clears the face override.",
	)
	empty_material_items := [1]CoreUI.UI_Widget_String{{}}
	ff.material_combo = level_combo(
		body, "level.brush.face.material_pick", &LEVEL_CONTROL_STYLE, empty_material_items[:], -1,
	)
	level_tip(ff.material_combo, "Pick a project material for the selected face. The first entry uses the primitive's material.")
	ff.material_last = -1
	ff.material_sig = ~u64(0)

	ff.material_label = level_label_tip(
		body, "level.brush.face.material.label", "Face material", &LEVEL_LABEL_STYLE,
		"Material path or key for the selected face. Empty falls back to the primitive's material.",
	)
	ff.material_box = level_text_box_tip(
		body, "level.brush.face.material", "", &LEVEL_FIELD_STYLE, 256,
		"Material path or key for the selected face. Empty falls back to the primitive's material.",
	)

	level_label_tip(
		body, "level.brush.face.uv.label", "UV mapping", &LEVEL_LABEL_STYLE,
		"Planar UV projection of the selected face: U/V axes, world-space repeat scale, offset and rotation.",
	)
	ff.uv_u_label = level_label_tip(
		body, "level.brush.face.uv_u.label", "UV U axis (x, y, z)", &LEVEL_LABEL_STYLE,
		"Planar UV U direction in primitive-local space.",
	)
	ff.uv_u_row = level_hbox(body, "level.brush.face.uv_u.row", &LEVEL_ROW_STYLE)
	for i in 0 ..< 3 {
		level_axis_field(
			ff.uv_u_row, "level.brush.face.uv_u", ff.uv_u_axis[:], ff.uv_u[:], i, i, "",
			"Planar UV U axis component.",
		)
	}
	ff.uv_v_label = level_label_tip(
		body, "level.brush.face.uv_v.label", "UV V axis (x, y, z)", &LEVEL_LABEL_STYLE,
		"Planar UV V direction in primitive-local space.",
	)
	ff.uv_v_row = level_hbox(body, "level.brush.face.uv_v.row", &LEVEL_ROW_STYLE)
	for i in 0 ..< 3 {
		level_axis_field(
			ff.uv_v_row, "level.brush.face.uv_v", ff.uv_v_axis[:], ff.uv_v[:], i, i, "",
			"Planar UV V axis component.",
		)
	}
	ff.uv_scale_label = level_label_tip(
		body, "level.brush.face.uv_scale.label", "UV scale (u, v)", &LEVEL_LABEL_STYLE,
		"Texture repeats per metre along the rotated U and V axes.",
	)
	ff.uv_scale_row = level_hbox(body, "level.brush.face.uv_scale.row", &LEVEL_ROW_STYLE)
	for i in 0 ..< 2 {
		level_axis_field(
			ff.uv_scale_row, "level.brush.face.uv_scale", ff.uv_scale_axis[:], ff.uv_scale[:],
			i, i, "", "UV scale factor along this axis.",
		)
	}
	ff.uv_offset_label = level_label_tip(
		body, "level.brush.face.uv_offset.label", "UV offset (u, v)", &LEVEL_LABEL_STYLE,
		"Offset added to the projected UVs after scale.",
	)
	ff.uv_offset_row = level_hbox(body, "level.brush.face.uv_offset.row", &LEVEL_ROW_STYLE)
	for i in 0 ..< 2 {
		level_axis_field(
			ff.uv_offset_row, "level.brush.face.uv_offset", ff.uv_offset_axis[:], ff.uv_offset[:],
			i, i, "", "UV offset along this axis.",
		)
	}
	ff.uv_rot_label = level_label_tip(
		body, "level.brush.face.uv_rot.label", "UV rotation (rad)", &LEVEL_LABEL_STYLE,
		"Rotation in radians applied to the planar UV axes before scale and offset.",
	)
	ff.uv_rot_box = level_text_box_tip(
		body, "level.brush.face.uv_rot", "", &LEVEL_FIELD_STYLE, 24,
		"Rotation in radians applied to the planar UV axes before scale and offset.",
	)
	uv_actions := level_hbox(body, "level.uv.actions", &LEVEL_ROW_STYLE)
	ff.rotate_left = level_button_tip(
		uv_actions, "level.uv.rotate_left", "Rotate -90", &LEVEL_ROW_BUTTON_STYLE,
		level_uv_action_pressed, rawptr(uintptr(LEVEL_UV_ACTION.Rotate_Left)),
		"Rotate the selected faces' texture by -90 degrees.",
	)
	ff.rotate_right = level_button_tip(
		uv_actions, "level.uv.rotate_right", "Rotate +90", &LEVEL_ROW_BUTTON_STYLE,
		level_uv_action_pressed, rawptr(uintptr(LEVEL_UV_ACTION.Rotate_Right)),
		"Rotate the selected faces' texture by +90 degrees.",
	)
	ff.flip_u = level_button_tip(
		uv_actions, "level.uv.flip_u", "Flip U", &LEVEL_ROW_BUTTON_STYLE,
		level_uv_action_pressed, rawptr(uintptr(LEVEL_UV_ACTION.Flip_U)),
		"Mirror the selected faces' texture along U.",
	)
	ff.flip_v = level_button_tip(
		uv_actions, "level.uv.flip_v", "Flip V", &LEVEL_ROW_BUTTON_STYLE,
		level_uv_action_pressed, rawptr(uintptr(LEVEL_UV_ACTION.Flip_V)),
		"Mirror the selected faces' texture along V.",
	)
	ff.fit_uv = level_button_tip(
		uv_actions, "level.uv.fit", "Fit UV", &LEVEL_ROW_BUTTON_STYLE,
		level_uv_action_pressed, rawptr(uintptr(LEVEL_UV_ACTION.Fit_UV)),
		"Fit the selected faces' planar UV projection to the 0..1 texture square.",
	)
	ff.fit_aspect = level_button_tip(
		uv_actions, "level.uv.fit_aspect", "Fit Aspect", &LEVEL_ROW_BUTTON_STYLE,
		level_uv_action_pressed, rawptr(uintptr(LEVEL_UV_ACTION.Fit_Aspect)),
		"Fit the selected faces' planar UV projection to 0..1 while keeping the texture aspect ratio.",
	)
	uv_align_actions := level_hbox(body, "level.uv.align.actions", &LEVEL_ROW_STYLE)
	ff.align_uv = level_button_tip(
		uv_align_actions, "level.uv.align", "Align", &LEVEL_ROW_BUTTON_STYLE,
		level_uv_action_pressed, rawptr(uintptr(LEVEL_UV_ACTION.Align)),
		"Align the selected faces' UV axes to the face plane (TrenchBroom-style face alignment).",
	)
	ff.justify_u = level_button_tip(
		uv_align_actions, "level.uv.justify_u", "Justify U", &LEVEL_ROW_BUTTON_STYLE,
		level_uv_action_pressed, rawptr(uintptr(LEVEL_UV_ACTION.Justify_U)),
		"Shift the selected faces' texture so the minimum U sits at 0.",
	)
	ff.justify_v = level_button_tip(
		uv_align_actions, "level.uv.justify_v", "Justify V", &LEVEL_ROW_BUTTON_STYLE,
		level_uv_action_pressed, rawptr(uintptr(LEVEL_UV_ACTION.Justify_V)),
		"Shift the selected faces' texture so the minimum V sits at 0.",
	)
	uv_snap_actions := level_hbox(body, "level.uv.snap.actions", &LEVEL_ROW_STYLE)
	ff.snap_face = level_button_tip(
		uv_snap_actions, "level.uv.snap_face", "Snap to Face", &LEVEL_ROW_BUTTON_STYLE,
		level_uv_action_pressed, rawptr(uintptr(LEVEL_UV_ACTION.Snap_To_Face)),
		"Align the selected faces' UV axes to the face plane and fit the texture to the face.",
	)
	ff.unwrap_uv = level_button_tip(
		uv_snap_actions, "level.uv.unwrap", "Unwrap UVs", &LEVEL_ROW_BUTTON_STYLE,
		level_uv_action_pressed, rawptr(uintptr(LEVEL_UV_ACTION.Unwrap)),
		"PartUV unwrap: simplify the selected faces into part-aligned charts and pack them into one 0..1 UV atlas.",
	)
	ff.reset_uv = level_button_tip(
		body, "level.brush.face.uv_reset", "Reset Face UV", &LEVEL_BUTTON_STYLE,
		level_brush_face_reset_uv_pressed, nil,
		"Rebuilds the selected face's planar UV axes, scale, offset and rotation from its current plane.",
	)
	ff.apply_all = level_button_tip(
		body, "level.brush.face.apply_all", "Apply Material to All Faces", &LEVEL_BUTTON_STYLE,
		level_brush_face_apply_all_pressed, nil,
		"Copies the selected face's material to every face of the selected primitive.",
	)

	fields.source_visible = false
	LEVEL.brush_edit_fields = {
		brush_id = CoreEditor.LEVEL_OBJECT_ID_INVALID,
		vertex_last = -1,
		edge_last = -1,
		edge_second_last = -1,
	}
	level_set_brush_fields_visible(false)
	level_set_brush_face_fields_visible(false)
}
@(private)
level_build_splines :: proc(parent: u64) {
	body := level_section(parent, .Splines, false)
	LEVEL.spline_status = level_label(body, "level.spline.status", "Splines: none", &LEVEL_NOTE_STYLE)
	LEVEL.spline_branch_status = level_label(
		body, "level.spline.branch_status", "Branches: none", &LEVEL_NOTE_STYLE,
	)
	level_label_tip(
		body, "level.spline.note", "Create a spline and edit its points and tangents in the Splines section or Scene Hierarchy.",
		&LEVEL_NOTE_STYLE, "Splines persist in .blevel and are sampled in world space for PCG and terrain tools.",
	)

	LEVEL.spline_add = level_button_tip(
		body, "level.spline.add", "Add Spline", &LEVEL_BUTTON_STYLE,
		level_spline_add_pressed, nil,
		"Adds a new open cubic Bezier spline with three control points near the world origin.",
	)
	LEVEL.spline_add_point = level_button_tip(
		body, "level.spline.add_point", "Add Point", &LEVEL_BUTTON_STYLE,
		level_spline_add_point_pressed, nil,
		"Appends a control point to the selected spline and selects it for the shared gizmo.",
	)
	LEVEL.spline_delete_point = level_button_tip(
		body, "level.spline.delete_point", "Delete Point", &LEVEL_BUTTON_STYLE,
		level_spline_delete_point_pressed, nil,
		"Deletes the selected control point from its spline.",
	)
	LEVEL.spline_close = level_button_tip(
		body, "level.spline.close", "Toggle Closed", &LEVEL_BUTTON_STYLE,
		level_spline_close_pressed, nil,
		"Opens or closes the selected spline so its last point connects back to the first.",
	)
	LEVEL.spline_reverse = level_button_tip(
		body, "level.spline.reverse", "Reverse Spline", &LEVEL_BUTTON_STYLE,
		level_spline_reverse_pressed, nil,
		"Reverses point order and swaps in/out tangents on the selected spline.",
	)
	LEVEL.spline_split = level_button_tip(
		body, "level.spline.split", "Split at Point", &LEVEL_BUTTON_STYLE,
		level_spline_split_pressed, nil,
		"Splits an open spline at the selected interior point into two open splines sharing that point.",
	)
	LEVEL.spline_join = level_button_tip(
		body, "level.spline.join", "Join Nearest Spline", &LEVEL_BUTTON_STYLE,
		level_spline_join_pressed, nil,
		"Appends the nearest endpoint of another open spline to the selected spline's last point.",
	)
	LEVEL.spline_branch_add = level_button_tip(
		body, "level.spline.branch.add", "Branch Spline from Point", &LEVEL_BUTTON_STYLE,
		level_spline_branch_add_pressed, nil,
		"Creates a new spline branching from the selected point and links the two points in a spline network.",
	)
	LEVEL.spline_branch_connect = level_button_tip(
		body, "level.spline.branch.connect", "Connect Point to Nearest", &LEVEL_BUTTON_STYLE,
		level_spline_branch_connect_pressed, nil,
		"Links the selected point to the nearest point on another spline within the connect radius, welding the points together.",
	)
	LEVEL.spline_branch_disconnect = level_button_tip(
		body, "level.spline.branch.disconnect", "Disconnect Point", &LEVEL_BUTTON_STYLE,
		level_spline_branch_disconnect_pressed, nil,
		"Removes every spline branch link attached to the selected point.",
	)
	LEVEL.spline_branch_sync = level_button_tip(
		body, "level.spline.branch.sync", "Sync Branch Network", &LEVEL_BUTTON_STYLE,
		level_spline_branch_sync_pressed, nil,
		"Moves every point connected to the selected point through branches to match it.",
	)
	LEVEL.spline_branch_radius = level_labeled_field(
		body, "level.spline.branch.radius", "Branch connect radius (m)", "5.0",
		"Maximum distance from the selected spline point to another spline point for Connect Point to Nearest.", 8,
	)
	LEVEL.spline_snap = level_button_tip(
		body, "level.spline.snap", "Snap Point to Terrain", &LEVEL_BUTTON_STYLE,
		level_spline_snap_pressed, nil,
		"Moves the selected point's Y to the active terrain height at its XZ position.",
	)
	LEVEL.spline_snap_mesh = level_button_tip(
		body, "level.spline.snap_mesh", "Snap Point to Primitive Mesh", &LEVEL_BUTTON_STYLE,
		level_spline_snap_mesh_pressed, nil,
		"Moves selected points onto the nearest visible primitive surface within the mesh snap radius.",
	)
	LEVEL.spline_mesh_radius = level_labeled_field(
		body, "level.spline.mesh_radius", "Mesh snap radius (m)", "1.0",
		"Maximum distance in metres from a selected spline point to a visible primitive surface for mesh snapping.", 8,
	)
	terrain_mode_items: [5]CoreUI.UI_Widget_String
	level_combo_item("Flatten to spline", 0, terrain_mode_items[:])
	level_combo_item("Raise toward spline", 1, terrain_mode_items[:])
	level_combo_item("Carve toward spline", 2, terrain_mode_items[:])
	level_combo_item("Smooth corridor", 3, terrain_mode_items[:])
	level_combo_item("Restore base terrain", 4, terrain_mode_items[:])
	LEVEL.spline_terrain_mode = level_combo(
		body, "level.spline.terrain_mode", &LEVEL_CONTROL_STYLE, terrain_mode_items[:], 0,
	)
	level_tip(
		LEVEL.spline_terrain_mode,
		"Flatten blends both ways; Raise only raises above the spline; Carve only lowers below it; Smooth averages neighbouring heights inside the corridor; Restore removes deformation back to the base grid.",
	)
	LEVEL.spline_apply_terrain = level_button_tip(
		body, "level.spline.apply_terrain", "Apply Spline to Terrain", &LEVEL_BUTTON_STYLE,
		level_spline_apply_terrain_pressed, nil,
		"Applies the selected terrain mode to the active terrain along the spline corridor, writing deformation deltas and one undo command.",
	)
	LEVEL.spline_terrain_width = level_labeled_field(
		body, "level.spline.terrain_width", "Terrain width scale", "1.0",
		"Multiplier on each spline point's width (full corridor width in metres).", 8,
	)
	LEVEL.spline_terrain_strength = level_labeled_field(
		body, "level.spline.terrain_strength", "Terrain strength (0..1)", "1.0",
		"Blend strength applied to terrain heights and splat coverage under the spline corridor.", 8,
	)
	LEVEL.spline_terrain_offset = level_labeled_field(
		body, "level.spline.terrain_offset", "Terrain height offset (m)", "0",
		"Vertical offset added to the spline profile height before blending.", 8,
	)
	LEVEL.spline_paint_splat = level_button_tip(
		body, "level.spline.paint_splat", "Paint Splat to Spline", &LEVEL_BUTTON_STYLE,
		level_spline_paint_splat_pressed, nil,
		"Paints the chosen splat layer along the spline corridor using the terrain width scale and strength, with one undo command.",
	)
	LEVEL.spline_clear_splat = level_button_tip(
		body, "level.spline.clear_splat", "Clear Splat to Spline", &LEVEL_BUTTON_STYLE,
		level_spline_clear_splat_pressed, nil,
		"Erases the chosen splat layer back to the base along the spline corridor using the terrain width scale and strength, with one undo command.",
	)
	LEVEL.spline_splat_layer = level_labeled_field(
		body, "level.spline.splat_layer", "Splat layer id", "1",
		"Material splat layer id painted or cleared along the spline (1..255).", 4,
	)
	LEVEL.spline_duplicate = level_button_tip(
		body, "level.spline.duplicate", "Duplicate Spline", &LEVEL_BUTTON_STYLE,
		level_spline_duplicate_pressed, nil,
		"Copies the selected spline with a fresh stable ID, offset along +X.",
	)
	LEVEL.spline_delete = level_button_tip(
		body, "level.spline.delete", "Delete Spline", &LEVEL_BUTTON_STYLE,
		level_spline_delete_pressed, nil,
		"Deletes the selected spline from the level.",
	)
	LEVEL.spline_offset_label = level_label_tip(
		body, "level.spline.offset.label", "Offset spline (x, y, z)", &LEVEL_LABEL_STYLE,
		"Translation in spline space applied to every control point by Offset Spline.",
	)
	LEVEL.spline_offset_row = level_hbox(body, "level.spline.offset.row", &LEVEL_ROW_STYLE)
	for i in 0 ..< 3 {
		level_axis_field(
			LEVEL.spline_offset_row, "level.spline.offset", LEVEL.spline_offset_axis[:],
			LEVEL.spline_offset[:], i, i, "0", "Spline offset axis in metres.",
		)
	}
	LEVEL.spline_offset_apply = level_button_tip(
		body, "level.spline.offset.apply", "Offset Spline", &LEVEL_BUTTON_STYLE,
		level_spline_offset_pressed, nil,
		"Translates every control point of the selected spline by the offset above under one undo command.",
	)

	f := &LEVEL.spline_fields
	f.space_label = level_label_tip(
		body, "level.spline.space.label", "Spline space", &LEVEL_LABEL_STYLE,
		"World uses point positions directly; Local applies the spline position and rotation.",
	)
	space_items: [2]CoreUI.UI_Widget_String
	level_combo_item("World", 0, space_items[:])
	level_combo_item("Local", 1, space_items[:])
	f.space_combo = level_combo(body, "level.spline.space", &LEVEL_CONTROL_STYLE, space_items[:], 0)
	level_tip(f.space_combo, "World or Local space for point positions and tangents.")
	f.space_last = -1
	f.origin_label = level_label_tip(
		body, "level.spline.origin.label", "Spline offset (x, y, z)", &LEVEL_LABEL_STYLE,
		"Local-space transform origin when the spline uses Local space.",
	)
	f.origin_row = level_hbox(body, "level.spline.origin.row", &LEVEL_ROW_STYLE)
	for i in 0 ..< 3 {
		level_axis_field(
			f.origin_row, "level.spline.origin", f.origin_axis[:], f.origin[:], i, i, "",
			"Spline local transform origin axis in metres.",
		)
	}
	f.rot_label = level_label_tip(
		body, "level.spline.rot.label", "Spline rotation (x, y, z, w)", &LEVEL_LABEL_STYLE,
		"Local-space transform rotation quaternion. Normalized on edit.",
	)
	f.rot_row = level_hbox(body, "level.spline.rot.row", &LEVEL_ROW_STYLE)
	for i in 0 ..< 4 {
		level_axis_field(
			f.rot_row, "level.spline.rot", f.rot_axis[:], f.rot[:], i, i, "",
			"Rotation quaternion component (XYZW).",
		)
	}
	f.parent_label = level_label_tip(
		body, "level.spline.parent.label", "Parent object ID", &LEVEL_LABEL_STYLE,
		"Optional stable authoring object ID parent, or empty for none.",
	)
	f.parent_box = level_text_box_tip(
		body, "level.spline.parent", "", &LEVEL_FIELD_STYLE, 32,
		"Stable object ID of the parent authoring object, or empty for none.",
	)
	f.label_label = level_label_tip(
		body, "level.spline.name.label", "Label", &LEVEL_LABEL_STYLE,
		"Optional spline label shown in the Scene Hierarchy.",
	)
	f.label_box = level_text_box_tip(
		body, "level.spline.name", "", &LEVEL_FIELD_STYLE, 64,
		"Optional spline label stored in .blevel.",
	)
	f.tags_label = level_label_tip(
		body, "level.spline.tags.label", "Tags", &LEVEL_LABEL_STYLE,
		"Comma-separated spline tags stored in .blevel.",
	)
	f.tags_box = level_text_box_tip(
		body, "level.spline.tags", "", &LEVEL_FIELD_STYLE, 128,
		"Optional comma-separated tags stored in .blevel.",
	)
	f.pos_label = level_label_tip(
		body, "level.spline.pos.label", "Point position (x, y, z)", &LEVEL_LABEL_STYLE,
		"Selected control point in spline space (world space unless the spline uses Local).",
	)
	f.pos_row = level_hbox(body, "level.spline.pos.row", &LEVEL_ROW_STYLE)
	for i in 0 ..< 3 {
		level_axis_field(
			f.pos_row, "level.spline.pos", f.pos_axis[:], f.pos[:], i, i, "",
			"Control point position axis in metres.",
		)
	}
	f.in_label = level_label_tip(
		body, "level.spline.in.label", "In tangent (x, y, z)", &LEVEL_LABEL_STYLE,
		"Incoming Bezier tangent offset from the point in metres.",
	)
	f.in_row = level_hbox(body, "level.spline.in.row", &LEVEL_ROW_STYLE)
	for i in 0 ..< 3 {
		level_axis_field(
			f.in_row, "level.spline.in", f.in_axis[:], f.in_tangent[:], i, i, "",
			"Incoming tangent offset axis in metres.",
		)
	}
	f.out_label = level_label_tip(
		body, "level.spline.out.label", "Out tangent (x, y, z)", &LEVEL_LABEL_STYLE,
		"Outgoing Bezier tangent offset from the point in metres.",
	)
	f.out_row = level_hbox(body, "level.spline.out.row", &LEVEL_ROW_STYLE)
	for i in 0 ..< 3 {
		level_axis_field(
			f.out_row, "level.spline.out", f.out_axis[:], f.out_tangent[:], i, i, "",
			"Outgoing tangent offset axis in metres.",
		)
	}
	f.width_label = level_label_tip(
		body, "level.spline.width.label", "Width", &LEVEL_LABEL_STYLE,
		"Per-point width carried into Level_Spline_Sample.width.",
	)
	f.width_box = level_text_box_tip(
		body, "level.spline.width", "1", &LEVEL_FIELD_STYLE, 24,
		"Per-point width in metres (clamped above zero).",
	)
	f.roll_label = level_label_tip(
		body, "level.spline.roll.label", "Roll (rad)", &LEVEL_LABEL_STYLE,
		"Per-point roll in radians applied to the sample frame around the tangent.",
	)
	f.roll_box = level_text_box_tip(
		body, "level.spline.roll", "0", &LEVEL_FIELD_STYLE, 24,
		"Per-point roll in radians.",
	)
	f.mode_label = level_label_tip(
		body, "level.spline.mode.label", "Tangent mode", &LEVEL_LABEL_STYLE,
		"Free edits tangents independently; Aligned keeps opposite directions; Mirrored keeps equal opposite vectors.",
	)
	mode_items: [3]CoreUI.UI_Widget_String
	level_combo_item("Free", 0, mode_items[:])
	level_combo_item("Aligned", 1, mode_items[:])
	level_combo_item("Mirrored", 2, mode_items[:])
	f.mode_combo = level_combo(body, "level.spline.mode", &LEVEL_CONTROL_STYLE, mode_items[:], 1)
	level_tip(f.mode_combo, "Free, Aligned or Mirrored tangent coupling for the selected point.")
	f.mode_last = -1
	f.sync_spline_id = CoreEditor.LEVEL_OBJECT_ID_INVALID
	f.sync_point_index = -1
	f.edit_spline_id = CoreEditor.LEVEL_OBJECT_ID_INVALID
	f.edit_point_index = -1
	level_set_spline_transform_visible(false)
	level_set_spline_fields_visible(false)
}

@(private)
level_build_pcg :: proc(parent: u64) {
	level_pcg_state_ensure()
	body := parent
	LEVEL.pcg_status = level_label(body, "level.pcg.status", "PCG: none", &LEVEL_NOTE_STYLE)
	level_label_tip(
		body, "level.pcg.note",
		"Generators evaluate a PCG graph into preview points and can commit bounded MapDB entities with a stable-ID mapping.",
		&LEVEL_NOTE_STYLE,
		"PCG records, model assets and committed entity mappings persist in .blevel. Preview geometry stays separate from committed output.",
	)
	LEVEL.pcg_add = level_button_tip(
		body, "level.pcg.add", "Add Bounds", &LEVEL_BUTTON_STYLE,
		level_pcg_add_pressed, nil,
		"Adds a PCG bounds object bound to assets/graphs/pcg/pcg.bgraph.",
	)
	LEVEL.pcg_delete = level_button_tip(
		body, "level.pcg.delete", "Delete Bounds", &LEVEL_BUTTON_STYLE,
		level_pcg_delete_pressed, nil,
		"Deletes the PCG bounds selected in Scene Hierarchy.",
	)
	LEVEL.pcg_duplicate = level_button_tip(
		body, "level.pcg.duplicate", "Duplicate Bounds", &LEVEL_BUTTON_STYLE,
		level_pcg_duplicate_pressed, nil,
		"Duplicates the selected PCG bounds with a new ID and seed offset.",
	)
	LEVEL.pcg_evaluate = level_button_tip(
		body, "level.pcg.evaluate", "Evaluate Bounds", &LEVEL_BUTTON_STYLE,
		level_pcg_evaluate_pressed, nil,
		"Evaluates the selected PCG bounds graph on one editor job and updates its preview.",
	)
	LEVEL.pcg_name_box = level_text_box_tip(
		body, "level.pcg.name", "", &LEVEL_FIELD_STYLE, 128,
		"Display name for the selected PCG bounds.",
	)
	LEVEL.pcg_seed_box = level_text_box_tip(
		body, "level.pcg.seed", "1337", &LEVEL_FIELD_STYLE, 24,
		"Deterministic seed for the selected PCG bounds.",
	)
	level_label_tip(
		body, "level.pcg.shape.label", "Bounds shape", &LEVEL_NOTE_STYLE,
		"Box, Sphere, Capsule, Spline or Terrain Region volume used by the graph.",
	)
	shape_items: [5]CoreUI.UI_Widget_String
	level_combo_item("Box", 0, shape_items[:])
	level_combo_item("Sphere", 1, shape_items[:])
	level_combo_item("Capsule", 2, shape_items[:])
	level_combo_item("Spline", 3, shape_items[:])
	level_combo_item("Terrain Region", 4, shape_items[:])
	LEVEL.pcg_shape = level_combo(
		body, "level.pcg.shape", &LEVEL_CONTROL_STYLE, shape_items[:], 0,
	)
	level_tip(LEVEL.pcg_shape, "Bounds volume shape. Box uses the local AABB; Sphere/Capsule use shape parameters; Spline/Terrain Region derive their extent from the input.")
	LEVEL.pcg_shape_last = -1
	LEVEL.pcg_shape_generator = CoreEditor.LEVEL_OBJECT_ID_INVALID
	LEVEL.pcg_fields_generator = CoreEditor.LEVEL_OBJECT_ID_INVALID
	LEVEL.pcg_open_graph = level_button_tip(
		body, "level.pcg.open_graph", "Open PCG Graph", &LEVEL_BUTTON_STYLE,
		level_pcg_open_graph_pressed, nil,
		"Opens the PCG node graph panel.",
	)
	LEVEL.pcg_preview_check = level_check_tip(
		body, "level.pcg.preview", "Show preview", &LEVEL_CHECK_STYLE,
		LEVEL_PCG_STATE_VALUE.show_preview,
		"Draws evaluated PCG ghosts on overlay line layer 2 and marker meshes on mesh layer 2.",
	)
	LEVEL.pcg_preview_bounds = level_check_tip(
		body, "level.pcg.preview.bounds", "Bounds ghost", &LEVEL_CHECK_STYLE, true,
		"Draws the selected bounds shape envelope.",
	)
	LEVEL.pcg_preview_spacing = level_check_tip(
		body, "level.pcg.preview.spacing", "Spacing ghost", &LEVEL_CHECK_STYLE, true,
		"Draws sampler grid lattice, min-spacing discs and spline sample ticks from sampler metadata.",
	)
	LEVEL.pcg_preview_applied = level_check_tip(
		body, "level.pcg.preview.applied", "Applied ghost", &LEVEL_CHECK_STYLE, true,
		"Draws ghost placements tinted by pipeline and splat layer.",
	)
	LEVEL.pcg_preview_excluded = level_check_tip(
		body, "level.pcg.preview.excluded", "Excluded marks", &LEVEL_CHECK_STYLE, false,
		"Draws clipped and rejected points as dim crosses.",
	)
	LEVEL.pcg_preview_density = level_check_tip(
		body, "level.pcg.preview.density", "Density tint", &LEVEL_CHECK_STYLE, false,
		"Scales applied ghost marker brightness by point density.",
	)
	LEVEL.pcg_preview_splat = level_check_tip(
		body, "level.pcg.preview.splat", "Splat layer tint", &LEVEL_CHECK_STYLE, true,
		"Keeps applied ghost colors keyed by splat layer and pipeline.",
	)
	LEVEL.pcg_ghost_all = level_check_tip(
		body, "level.pcg.ghost.all", "Show all ghost bounds", &LEVEL_CHECK_STYLE, false,
		"Draws full spacing and applied ghosts for every visible bounds, not only the selected one (budgeted).",
	)
	LEVEL.pcg_ghost_status = level_label(
		body, "level.pcg.ghost_status", "Ghost: none", &LEVEL_NOTE_STYLE,
	)
	LEVEL.pcg_graph_status = level_label(
		body, "level.pcg.graph_status", "Graph: select a generator", &LEVEL_NOTE_STYLE,
	)
	LEVEL.pcg_node_debug = level_label(
		body, "level.pcg.node_debug", "Nodes: select a generator", &LEVEL_NOTE_STYLE,
	)
	empty_attr_items: [1]CoreUI.UI_Widget_String
	LEVEL.pcg_attribute_picker = level_combo(
		body, "level.pcg.attribute", &LEVEL_CONTROL_STYLE, empty_attr_items[:], -1,
	)
	level_tip(
		LEVEL.pcg_attribute_picker,
		"Selects an evaluated point attribute to inspect with per-column statistics and a sample value.",
	)
	LEVEL.pcg_attribute_status = level_label(
		body, "level.pcg.attribute_status", "Attributes: none", &LEVEL_NOTE_STYLE,
	)
	LEVEL.pcg_attribute_generator = CoreEditor.LEVEL_OBJECT_ID_INVALID
	LEVEL.pcg_attribute_last = -1
	LEVEL.pcg_attribute_key = 0
	LEVEL.pcg_pick_graph = level_button_tip(
		body, "level.pcg.pick_graph", "Pick Graph...", &LEVEL_BUTTON_STYLE,
		level_pcg_pick_graph_pressed, nil,
		"Selects the PCG graph file used by the selected generator.",
	)
	LEVEL.pcg_param_status = level_label(
		body, "level.pcg.param_status", "Parameters: select a generator", &LEVEL_NOTE_STYLE,
	)
	LEVEL.pcg_param_name_box = level_text_box_tip(
		body, "level.pcg.param_name", "", &LEVEL_FIELD_STYLE, 64,
		"Graph parameter name declared in .bgraph metadata (parameter:Name). Built-ins Scale and Variation are always available per volume.",
	)
	LEVEL.pcg_param_value_box = level_text_box_tip(
		body, "level.pcg.param_value", "", &LEVEL_FIELD_STYLE, 32,
		"Bounds parameter override value; clamped to the declared range. Try Scale 0.4 with Variation 0.25 for a young stand, or Scale 1.8 with Variation 1.4 for old growth.",
	)
	LEVEL.pcg_param_set = level_button_tip(
		body, "level.pcg.param_set", "Set Parameter", &LEVEL_BUTTON_STYLE,
		level_pcg_param_set_pressed, nil,
		"Adds or updates a bounds override for a graph parameter declared in the selected graph.",
	)
	LEVEL.pcg_param_reset = level_button_tip(
		body, "level.pcg.param_reset", "Reset Parameters", &LEVEL_BUTTON_STYLE,
		level_pcg_param_reset_pressed, nil,
		"Removes all bounds parameter overrides so the graph defaults apply.",
	)
	LEVEL.pcg_asset_status = level_label(
		body, "level.pcg.asset_status", "Assets: select a generator", &LEVEL_NOTE_STYLE,
	)
	LEVEL.pcg_add_asset = level_button_tip(
		body, "level.pcg.add_asset", "Add Model Asset...", &LEVEL_BUTTON_STYLE,
		level_pcg_add_asset_pressed, nil,
		"Adds a cooked .bmodel asset or expands a .bvar foliage variation-set manifest into variant model assets.",
	)
	LEVEL.pcg_reimport_assets = level_button_tip(
		body, "level.pcg.reimport_assets", "Reimport Assets", &LEVEL_BUTTON_STYLE,
		level_pcg_reimport_assets_pressed, nil,
		"Reimports the referenced model assets from their recorded source scenes, without opening a file picker.",
	)
	LEVEL.pcg_clear_assets = level_button_tip(
		body, "level.pcg.clear_assets", "Clear Assets", &LEVEL_BUTTON_STYLE,
		level_pcg_clear_assets_pressed, nil,
		"Removes all model asset references from the selected generator.",
	)
	policy_items: [3]CoreUI.UI_Widget_String
	level_combo_item("Preview only", 0, policy_items[:])
	level_combo_item("Commit entities", 1, policy_items[:])
	level_combo_item("Bake assets", 2, policy_items[:])
	LEVEL.pcg_policy = level_combo(
		body, "level.pcg.policy", &LEVEL_CONTROL_STYLE, policy_items[:], 0,
	)
	level_tip(
		LEVEL.pcg_policy,
		"Output policy: Preview only never touches the map; Commit entities creates bounded MapDB entities reconciled by stable point ID; Bake assets writes a cooked .bmesh/.bmodel under pcg/.",
	)
	LEVEL.pcg_policy_last = -1
	LEVEL.pcg_policy_generator = CoreEditor.LEVEL_OBJECT_ID_INVALID
	LEVEL.pcg_commit = level_button_tip(
		body, "level.pcg.commit", "Commit Generator", &LEVEL_BUTTON_STYLE,
		level_pcg_commit_pressed, nil,
		"Runs the selected generator's output policy: commits bounded MapDB entities or bakes a cooked .bmesh/.bmodel under pcg/.",
	)
	LEVEL.pcg_clear_overrides = level_button_tip(
		body, "level.pcg.clear_overrides", "Clear Overrides", &LEVEL_BUTTON_STYLE,
		level_pcg_clear_overrides_pressed, nil,
		"Removes all manual transform override records for the selected generator. Manual entity transforms are captured as overrides during commit.",
	)
	LEVEL.pcg_committed_status = level_label(
		body, "level.pcg.committed_status", "Committed: none", &LEVEL_NOTE_STYLE,
	)
	LEVEL.pcg_spline_status = level_label(
		body, "level.pcg.spline_status", "Spline input: select a generator", &LEVEL_NOTE_STYLE,
	)
	LEVEL.pcg_bind_spline = level_button_tip(
		body, "level.pcg.bind_spline", "Bind Selected Spline", &LEVEL_BUTTON_STYLE,
		level_pcg_bind_spline_pressed, nil,
		"Binds the spline selected in Scene Hierarchy as the generator's input.",
	)
	LEVEL.pcg_clear_spline = level_button_tip(
		body, "level.pcg.clear_spline", "Clear Spline Input", &LEVEL_BUTTON_STYLE,
		level_pcg_clear_spline_pressed, nil,
		"Clears the generator's spline input.",
	)
	LEVEL.pcg_handle_status = level_label(
		body, "level.pcg.handle_status", "Bounds handle: none", &LEVEL_NOTE_STYLE,
	)
	handle_axis_items: [3]CoreUI.UI_Widget_String
	level_combo_item("X", 0, handle_axis_items[:])
	level_combo_item("Y", 1, handle_axis_items[:])
	level_combo_item("Z", 2, handle_axis_items[:])
	LEVEL.pcg_handle_axis = level_combo(
		body, "level.pcg.handle_axis", &LEVEL_CONTROL_STYLE, handle_axis_items[:], 0,
	)
	level_tip(
		LEVEL.pcg_handle_axis,
		"Shape handle axis: box extent, sphere radius, capsule radius/half-height, spline width/height or terrain inset.",
	)
	LEVEL.pcg_handle_delta = level_labeled_field(
		body, "pcg.handle_delta", "Handle delta", "1.0",
		"Signed amount added to the selected shape handle.", 24,
	)
	LEVEL.pcg_handle_apply = level_button_tip(
		body, "level.pcg.handle_apply", "Adjust Handle", &LEVEL_BUTTON_STYLE,
		level_pcg_handle_apply_pressed, nil,
		"Adjusts the selected bounds shape handle (spline width/height, terrain inset, box/sphere/capsule extents).",
	)
	runtime_policy_items: [3]CoreUI.UI_Widget_String
	level_combo_item("Editor only", 0, runtime_policy_items[:])
	level_combo_item("Bake for runtime", 1, runtime_policy_items[:])
	level_combo_item("Runtime opt-in", 2, runtime_policy_items[:])
	LEVEL.pcg_runtime_policy = level_combo(
		body, "level.pcg.runtime_policy", &LEVEL_CONTROL_STYLE, runtime_policy_items[:], 0,
	)
	level_tip(
		LEVEL.pcg_runtime_policy,
		"Runtime evaluation policy: editor-only records are never streamed; bake-for-runtime and runtime opt-in records mark partitioned bake output for runtime loading.",
	)
	LEVEL.pcg_runtime_policy_last = -1
	LEVEL.pcg_runtime_policy_generator = CoreEditor.LEVEL_OBJECT_ID_INVALID
	LEVEL.pcg_partition_cell = level_labeled_field(
		body, "pcg.partition_cell", "Partition cell", "0",
		"XZ cell size for partitioned runtime bake batches. 0 uses the merged single-mesh bake.", 24,
	)
	LEVEL.pcg_override_status = level_label(
		body, "level.pcg.override_status", "Overrides: none", &LEVEL_NOTE_STYLE,
	)
	empty_override_items: [1]CoreUI.UI_Widget_String
	LEVEL.pcg_override_picker = level_combo(
		body, "level.pcg.override_picker", &LEVEL_CONTROL_STYLE, empty_override_items[:], -1,
	)
	level_tip(
		LEVEL.pcg_override_picker,
		"Selects a manual override record by stable point ID for transform/variant editing.",
	)
	LEVEL.pcg_override_picker_last = -1
	LEVEL.pcg_override_generator = CoreEditor.LEVEL_OBJECT_ID_INVALID
	LEVEL.pcg_override_key = 0
	LEVEL.pcg_override_move_box = level_labeled_field(
		body, "pcg.override_move", "Move delta", "0,0,0",
		"World-space override translation as dx,dy,dz.", 64,
	)
	LEVEL.pcg_override_move = level_button_tip(
		body, "level.pcg.override_move", "Move Override", &LEVEL_BUTTON_STYLE,
		level_pcg_override_move_pressed, nil,
		"Translates the selected manual override by the move delta.",
	)
	LEVEL.pcg_override_rotate_box = level_labeled_field(
		body, "pcg.override_rotate", "Rotate degrees", "15",
		"Y-axis rotation in degrees applied to the selected override.", 24,
	)
	LEVEL.pcg_override_rotate = level_button_tip(
		body, "level.pcg.override_rotate", "Rotate Override", &LEVEL_BUTTON_STYLE,
		level_pcg_override_rotate_pressed, nil,
		"Rotates the selected manual override around world Y by the entered degrees.",
	)
	LEVEL.pcg_override_scale_box = level_labeled_field(
		body, "pcg.override_scale", "Scale factor", "1.0",
		"Uniform scale multiplier applied to the selected override.", 24,
	)
	LEVEL.pcg_override_scale = level_button_tip(
		body, "level.pcg.override_scale", "Scale Override", &LEVEL_BUTTON_STYLE,
		level_pcg_override_scale_pressed, nil,
		"Scales the selected manual override by the entered uniform factor.",
	)
	LEVEL.pcg_override_variant_box = level_labeled_field(
		body, "pcg.override_variant", "Variant slot", "0",
		"Asset slot index assigned to the selected override's point.", 16,
	)
	LEVEL.pcg_override_variant = level_button_tip(
		body, "level.pcg.override_variant", "Set Variant", &LEVEL_BUTTON_STYLE,
		level_pcg_override_variant_pressed, nil,
		"Replaces the selected override's variant with the given asset slot index.",
	)
	LEVEL.pcg_override_delete = level_button_tip(
		body, "level.pcg.override_delete", "Delete Override", &LEVEL_BUTTON_STYLE,
		level_pcg_override_delete_pressed, nil,
		"Removes the selected manual override record.",
	)
}

@(private)
level_build_prefabs :: proc(parent: u64) {
	body := level_section(parent, .Prefabs, false)
	LEVEL.prefab_status = level_label(body, "level.prefab.status", "Prefabs: none", &LEVEL_NOTE_STYLE)
	level_label_tip(
		body, "level.prefab.note",
		"Place a .bprefab asset as an instance. Instances persist in .blevel and unpack ordinary MapDB entities.",
		&LEVEL_NOTE_STYLE,
		"The instance row lives under Prefabs in Scene Hierarchy. Edit its transform here; the spawned entity root follows.",
	)
	level_label_tip(
		body, "level.prefab.drag_note", "Drag a .bprefab from the Asset Browser into the viewport to place it.",
		&LEVEL_NOTE_STYLE, "Prefab placement uses the same drag-and-drop as models.",
	)
	LEVEL.prefab_delete = level_button_tip(
		body, "level.prefab.delete", "Delete Instance", &LEVEL_BUTTON_STYLE,
		level_prefab_delete_pressed, nil,
		"Deletes the prefab instance selected in Scene Hierarchy and removes its spawned entities.",
	)

	fields := &LEVEL.prefab_fields
	fields.pos_label = level_label_tip(
		body, "level.prefab.pos.label", "Position (x, y, z)", &LEVEL_LABEL_STYLE,
		"Instance placement position in metres. Root entities move with this transform.",
	)
	fields.pos_row = level_hbox(body, "level.prefab.pos.row", &LEVEL_ROW_STYLE)
	for i in 0 ..< 3 {
		level_axis_field(
			fields.pos_row, "level.prefab.pos", fields.pos_axis[:], fields.pos[:], i, i, "",
			"Placement position axis in metres.",
		)
	}
	fields.rot_label = level_label_tip(
		body, "level.prefab.rot.label", "Rotation (x, y, z, w)", &LEVEL_LABEL_STYLE,
		"Instance rotation quaternion. The values are normalised when written.",
	)
	fields.rot_row = level_hbox(body, "level.prefab.rot.row", &LEVEL_ROW_STYLE)
	for i in 0 ..< 4 {
		level_axis_field(
			fields.rot_row, "level.prefab.rot", fields.rot_axis[:], fields.rot[:], i, i, "",
			"Quaternion component (x, y, z, w), not Euler degrees.",
		)
	}
	fields.scale_label = level_label_tip(
		body, "level.prefab.scale.label", "Scale (x, y, z)", &LEVEL_LABEL_STYLE,
		"Instance scale factors.",
	)
	fields.scale_row = level_hbox(body, "level.prefab.scale.row", &LEVEL_ROW_STYLE)
	for i in 0 ..< 3 {
		level_axis_field(
			fields.scale_row, "level.prefab.scale", fields.scale_axis[:], fields.scale[:], i, i, "",
			"Scale factor along this axis.",
		)
	}
	level_set_prefab_fields_visible(false)

	of := &LEVEL.prefab_override_fields
	of.status = level_label(
		body, "level.prefab.override.status", "Overrides: select a prefab instance", &LEVEL_NOTE_STYLE,
	)
	level_label_tip(
		body, "level.prefab.override.note", "Instance overrides", &LEVEL_LABEL_STYLE,
		"Sparse per-node overrides stored with this prefab instance beyond its placement transform.",
	)
	of.node_label = level_label_tip(
		body, "level.prefab.override.node.label", "Override node", &LEVEL_LABEL_STYLE,
		"Prefab node to override for the selected instance.",
	)
	empty_override_items := [1]CoreUI.UI_Widget_String{{}}
	of.node_combo = level_combo(
		body, "level.prefab.override.node", &LEVEL_CONTROL_STYLE, empty_override_items[:], -1,
	)
	level_tip(of.node_combo, "Prefab node to override for the selected instance.")
	of.node_last = -1
	of.name_label = level_label_tip(
		body, "level.prefab.override.name.label", "Name override", &LEVEL_LABEL_STYLE,
		"Replaces the node's entity name when this instance is unpacked.",
	)
	of.name_box = level_text_box_tip(
		body, "level.prefab.override.name", "", &LEVEL_FIELD_STYLE, 96,
		"Replaces the node's entity name when this instance is unpacked.",
	)
	of.set_name = level_button_tip(
		body, "level.prefab.override.name.set", "Set Name Override", &LEVEL_BUTTON_STYLE,
		level_prefab_override_name_pressed, nil,
		"Stores a Name override for the selected node and rebuilds the instance entities.",
	)
	of.asset_label = level_label_tip(
		body, "level.prefab.override.asset.label", "Asset source override", &LEVEL_LABEL_STYLE,
		"Replaces the node's model asset source when this instance is unpacked.",
	)
	of.asset_box = level_text_box_tip(
		body, "level.prefab.override.asset", "", &LEVEL_FIELD_STYLE, 256,
		"Replaces the node's model asset source when this instance is unpacked.",
	)
	of.set_asset = level_button_tip(
		body, "level.prefab.override.asset.set", "Set Asset Override", &LEVEL_BUTTON_STYLE,
		level_prefab_override_asset_pressed, nil,
		"Stores an Asset override for the selected node and rebuilds the instance entities.",
	)
	of.pos_label = level_label_tip(
		body, "level.prefab.override.pos.label", "Transform override position (x, y, z)", &LEVEL_LABEL_STYLE,
		"Local node position in metres for the Transform override.",
	)
	of.pos_row = level_hbox(body, "level.prefab.override.pos.row", &LEVEL_ROW_STYLE)
	for i in 0 ..< 3 {
		level_axis_field(
			of.pos_row, "level.prefab.override.pos", of.pos_axis[:], of.pos[:], i, i, "",
			"Transform override position axis in metres.",
		)
	}
	of.rot_label = level_label_tip(
		body, "level.prefab.override.rot.label", "Transform override rotation (x, y, z, w)", &LEVEL_LABEL_STYLE,
		"Transform override rotation quaternion.",
	)
	of.rot_row = level_hbox(body, "level.prefab.override.rot.row", &LEVEL_ROW_STYLE)
	for i in 0 ..< 4 {
		level_axis_field(
			of.rot_row, "level.prefab.override.rot", of.rot_axis[:], of.rot[:], i, i, "",
			"Transform override quaternion component (XYZW).",
		)
	}
	of.scale_label = level_label_tip(
		body, "level.prefab.override.scale.label", "Transform override scale (x, y, z)", &LEVEL_LABEL_STYLE,
		"Transform override scale factors.",
	)
	of.scale_row = level_hbox(body, "level.prefab.override.scale.row", &LEVEL_ROW_STYLE)
	for i in 0 ..< 3 {
		level_axis_field(
			of.scale_row, "level.prefab.override.scale", of.scale_axis[:], of.scale[:], i, i, "",
			"Transform override scale factor along this axis.",
		)
	}
	of.set_transform = level_button_tip(
		body, "level.prefab.override.transform.set", "Set Transform Override", &LEVEL_BUTTON_STYLE,
		level_prefab_override_transform_pressed, nil,
		"Stores a Transform override for the selected node and rebuilds the instance entities.",
	)
	of.bounds_label = level_label_tip(
		body, "level.prefab.override.bounds.label", "Bounds override (min xyz, max xyz)", &LEVEL_LABEL_STYLE,
		"Local-space bounds override in metres.",
	)
	of.bounds_row = level_hbox(body, "level.prefab.override.bounds.row", &LEVEL_ROW_STYLE)
	for i in 0 ..< 6 {
		level_axis_field(
			of.bounds_row, "level.prefab.override.bounds", of.bounds_axis[:], of.bounds[:],
			i, i % 3, "",
			i < 3 ? "Bounds override minimum axis in metres." : "Bounds override maximum axis in metres.",
		)
	}
	of.set_bounds = level_button_tip(
		body, "level.prefab.override.bounds.set", "Set Bounds Override", &LEVEL_BUTTON_STYLE,
		level_prefab_override_bounds_pressed, nil,
		"Stores a Bounds override for the selected node and rebuilds the instance entities.",
	)
	of.light_label = level_label_tip(
		body, "level.prefab.override.light.label", "Light override", &LEVEL_LABEL_STYLE,
		"Replaces the node's light when this instance is unpacked.",
	)
	of.light_kind_label = level_label_tip(
		body, "level.prefab.override.light.kind.label", "Light kind", &LEVEL_LABEL_STYLE,
		"Light override kind: Directional, Point, Spot or Area.",
	)
	light_kind_items: [4]CoreUI.UI_Widget_String
	level_combo_items(LEVEL_PREFAB_LIGHT_KIND_NAMES[:], light_kind_items[:])
	of.light_kind = level_combo(
		body, "level.prefab.override.light.kind", &LEVEL_CONTROL_STYLE, light_kind_items[:], -1,
	)
	level_tip(of.light_kind, "Light override kind: Directional, Point, Spot or Area.")
	of.light_color_label = level_label_tip(
		body, "level.prefab.override.light.color.label", "Light colour (r, g, b)", &LEVEL_LABEL_STYLE,
		"Linear RGB light colour override.",
	)
	of.light_color_row = level_hbox(body, "level.prefab.override.light.color.row", &LEVEL_ROW_STYLE)
	for i in 0 ..< 3 {
		of.light_color[i] = level_text_box_tip(
			of.light_color_row, fmt.tprintf("level.prefab.override.light.color.%d", i), "", &LEVEL_FIELD_STYLE, 24,
			"Linear RGB light colour channel.",
		)
	}
	of.light_intensity_label = level_label_tip(
		body, "level.prefab.override.light.intensity.label", "Light intensity", &LEVEL_LABEL_STYLE,
		"Light intensity override; 0 disables the light.",
	)
	of.light_intensity = level_text_box_tip(
		body, "level.prefab.override.light.intensity", "", &LEVEL_FIELD_STYLE, 24,
		"Light intensity override; 0 disables the light.",
	)
	of.light_range_label = level_label_tip(
		body, "level.prefab.override.light.range.label", "Light range (m)", &LEVEL_LABEL_STYLE,
		"Point/spot attenuation range in metres; 0 uses the renderer default.",
	)
	of.light_range = level_text_box_tip(
		body, "level.prefab.override.light.range", "", &LEVEL_FIELD_STYLE, 24,
		"Point/spot attenuation range in metres; 0 uses the renderer default.",
	)
	of.light_cone_label = level_label_tip(
		body, "level.prefab.override.light.cone.label", "Spot cones (inner, outer, radians)", &LEVEL_LABEL_STYLE,
		"Spot light inner/outer cone half-angles in radians; directional/point ignore them.",
	)
	of.light_cone_row = level_hbox(body, "level.prefab.override.light.cone.row", &LEVEL_ROW_STYLE)
	of.light_inner = level_text_box_tip(
		of.light_cone_row, "level.prefab.override.light.cone.inner", "", &LEVEL_FIELD_STYLE, 24,
		"Spot light inner cone half-angle in radians.",
	)
	of.light_outer = level_text_box_tip(
		of.light_cone_row, "level.prefab.override.light.cone.outer", "", &LEVEL_FIELD_STYLE, 24,
		"Spot light outer cone half-angle in radians; 0 means a full cone.",
	)
	of.light_shadow = level_check_tip(
		body, "level.prefab.override.light.shadow", "Casts shadow", &LEVEL_CHECK_STYLE, false,
		"Whether the overridden light casts shadows.",
	)
	of.set_light = level_button_tip(
		body, "level.prefab.override.light.set", "Set Light Override", &LEVEL_BUTTON_STYLE,
		level_prefab_override_light_pressed, nil,
		"Stores a Light override for the selected node and rebuilds the instance entities.",
	)
	of.clear = level_button_tip(
		body, "level.prefab.override.clear", "Clear Node Overrides", &LEVEL_BUTTON_STYLE,
		level_prefab_override_clear_pressed, nil,
		"Removes Name, Asset, Transform, Bounds and Light overrides for the selected node and rebuilds the instance entities.",
	)
	of.prefab = {}
	of.prefab_valid = false
	of.prefab_key = ~u64(0)

	// Prefab authoring draft: build a .bprefab in the panel, then save or unpack.
	level_label_tip(
		body, "level.prefab.author.label", "Prefab authoring", &LEVEL_LABEL_STYLE,
		"Create or load a .bprefab draft, add nodes, save it, or unpack it into MapDB entities.",
	)
	LEVEL.prefab_author_status = level_label(body, "level.prefab.author.status", "Authoring: no draft", &LEVEL_NOTE_STYLE)
	author_row := level_hbox(body, "level.prefab.author.row", &LEVEL_ROW_STYLE)
	LEVEL.prefab_author_new = level_button_tip(
		author_row, "level.prefab.author.new", "New Draft", &LEVEL_BUTTON_STYLE,
		level_prefab_author_new_pressed, nil,
		"Starts a new prefab draft with one Root node.",
	)
	LEVEL.prefab_author_load = level_button_tip(
		author_row, "level.prefab.author.load", "Load...", &LEVEL_BUTTON_STYLE,
		level_prefab_author_load_pressed, nil,
		"Loads an existing .bprefab into the authoring draft.",
	)
	LEVEL.prefab_author_save = level_button_tip(
		author_row, "level.prefab.author.save", "Save...", &LEVEL_BUTTON_STYLE,
		level_prefab_author_save_pressed, nil,
		"Saves the draft to a .bprefab file.",
	)
	LEVEL.prefab_author_unpack = level_button_tip(
		author_row, "level.prefab.author.unpack", "Unpack Draft", &LEVEL_BUTTON_STYLE,
		level_prefab_author_unpack_pressed, nil,
		"Unpacks the draft into ordinary MapDB entities in the open level.",
	)
	LEVEL.prefab_author_name_box = level_text_box_tip(
		body, "level.prefab.author.name", "Prefab", &LEVEL_FIELD_STYLE, 64,
		"Prefab display name saved in the .bprefab file.",
	)
	level_label_tip(
		body, "level.prefab.author.node.kind.label", "Node kind", &LEVEL_LABEL_STYLE,
		"Node, Mesh, Light or nested Prefab Ref.",
	)
	kind_items: [4]CoreUI.UI_Widget_String
	level_combo_items(PREFAB_AUTHOR_KIND_NAMES[:], kind_items[:])
	LEVEL.prefab_author_node_kind = level_combo(
		body, "level.prefab.author.node.kind", &LEVEL_CONTROL_STYLE, kind_items[:], 0,
	)
	level_tip(LEVEL.prefab_author_node_kind, "Kind of the node added by Add Node.")
	LEVEL.prefab_author_node_name = level_text_box_tip(
		body, "level.prefab.author.node.name", "Node", &LEVEL_FIELD_STYLE, 64,
		"Name for the new node. Empty uses the kind default.",
	)
	LEVEL.prefab_author_node_parent = level_text_box_tip(
		body, "level.prefab.author.node.parent", "-1", &LEVEL_FIELD_STYLE, 16,
		"Parent node index, or -1 for the prefab root.",
	)
	LEVEL.prefab_author_node_source = level_text_box_tip(
		body, "level.prefab.author.node.source", "", &LEVEL_FIELD_STYLE, 256,
		"Asset source for a Mesh (.bmodel) or nested Prefab Ref (.bprefab) node.",
	)
	LEVEL.prefab_author_pick_source = level_button_tip(
		body, "level.prefab.author.node.pick_source", "Pick Source...", &LEVEL_BUTTON_STYLE,
		level_prefab_author_pick_source_pressed, nil,
		"Picks the source for the selected node kind: .bmodel for Mesh, .bprefab for Prefab Ref.",
	)
	LEVEL.prefab_author_add_node = level_button_tip(
		body, "level.prefab.author.add_node", "Add Node", &LEVEL_BUTTON_STYLE,
		level_prefab_author_add_node_pressed, nil,
		"Adds a node to the prefab draft. The parent index is clamped to the draft's nodes.",
	)
}

@(private)
PREFAB_AUTHOR_KIND_NAMES := [4]string{"Node", "Mesh", "Light", "Prefab Ref"}

@(private)
LEVEL_PREFAB_LIGHT_KIND_NAMES := [4]string{"Directional", "Point", "Spot", "Area"}

@(private)
LEVEL_PREFAB_MESH_FILTERS := [?]CoreEditor.File_Dialog_Filter {
	{name = cstring("Cooked models"), pattern = cstring("bmodel")},
	{name = cstring("All files"), pattern = cstring("*")},
}

@(private)
LEVEL_PREFAB_FILTERS := [?]CoreEditor.File_Dialog_Filter {
	{name = cstring("Prefabs"), pattern = cstring("bprefab")},
	{name = cstring("All files"), pattern = cstring("*")},
}


@(private)
level_prefab_dialog :: proc "c" (user: rawptr, path: [^]u8, path_len: u32) {
	context = runtime.default_context()
	_ = user
	if path_len == 0 do return
	source := level_pcg_project_relative(string(path[:path_len]))
	position := level_viewport_placement_position()
	if LEVEL.prefab_place_have do position = LEVEL.prefab_place_point
	id, ok := level_prefab_instance_place(source, "", position, nil)
	if !ok {
		level_log(fmt.tprintf("prefab: could not place %s\n", source), reveal = true)
		delete(source, EXT.allocator)
		return
	}
	delete(source, EXT.allocator)
	_ = level_prefab_selection_set(id)
	if index := level_prefab_instance_index_by_id(id); index >= 0 {
		_ = level_undo_push_prefab_add(index)
	}
	level_log(fmt.tprintf("prefab: placed instance #%v\n", u64(id)), reveal = true)
}

@(private)
level_prefab_delete_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	level_prefab_selection_prune()
	if LEVEL.selected_prefab_id == CoreEditor.LEVEL_OBJECT_ID_INVALID {
		level_log("prefab: select a prefab instance in Scene Hierarchy first\n", reveal = true)
		return
	}
	if !level_prefab_instance_delete(LEVEL.selected_prefab_id, nil) {
		level_log("prefab: delete failed\n", reveal = true)
		return
	}
	level_log("prefab: deleted instance\n", reveal = true)
}

@(private)
level_prefab_author_release :: proc() {
	if LEVEL.prefab_author_active || len(LEVEL.prefab_author.name) > 0 ||
	   LEVEL.prefab_author.nodes != nil {
		prefab_destroy(&LEVEL.prefab_author)
	}
	LEVEL.prefab_author = {}
	LEVEL.prefab_author_active = false
	if len(LEVEL.prefab_author_path) > 0 {
		delete(LEVEL.prefab_author_path, EXT.allocator)
		LEVEL.prefab_author_path = ""
	}
}

@(private)
level_prefab_author_ensure_draft :: proc() -> bool {
	if LEVEL.prefab_author_active do return true
	buf: [96]u8
	name := level_get_text(LEVEL.prefab_author_name_box, buf[:])
	LEVEL.prefab_author = prefab_author_create(name, EXT.allocator)
	LEVEL.prefab_author_active = true
	if len(name) == 0 do level_set_text(LEVEL.prefab_author_name_box, "Prefab")
	return true
}

@(private)
level_prefab_author_kind :: proc() -> PREFAB_NODE_KIND {
	index := int(level_get_selected(LEVEL.prefab_author_node_kind))
	switch index {
	case 1: return .Mesh
	case 2: return .Light
	case 3: return .Prefab_Ref
	}
	return .Node
}

@(private)
level_prefab_author_new_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	buf: [96]u8
	name := level_get_text(LEVEL.prefab_author_name_box, buf[:])
	if len(name) == 0 do name = "Prefab"
	level_prefab_author_release()
	LEVEL.prefab_author = prefab_author_create(name, EXT.allocator)
	LEVEL.prefab_author_active = true
	level_set_text(LEVEL.prefab_author_name_box, name)
	level_log(fmt.tprintf("prefab author: new draft '%s'\n", name))
}

@(private)
level_prefab_author_load_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	level_dialog_request(
		LEVEL_DIALOG_PREFAB_LOAD, LEVEL_PREFAB_FILTERS[:],
		level_dialog_location("assets/prefabs"), "prefab author: ",
	)
}

@(private)
level_prefab_author_load_dialog :: proc "c" (user: rawptr, path: [^]u8, path_len: u32) {
	context = runtime.default_context()
	_ = user
	if path_len == 0 do return
	abs := string(path[:path_len])
	loaded, ok := prefab_load(abs, EXT.allocator)
	if !ok {
		level_log(fmt.tprintf("prefab author: could not load %s\n", abs), reveal = true)
		return
	}
	level_prefab_author_release()
	LEVEL.prefab_author = loaded
	LEVEL.prefab_author_active = true
	level_string_own(&LEVEL.prefab_author_path, abs, EXT.allocator)
	level_set_text(LEVEL.prefab_author_name_box, loaded.name)
	level_log(fmt.tprintf("prefab author: loaded %s (%d nodes)\n", abs, len(loaded.nodes)))
}

@(private)
level_prefab_author_save_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	if !level_prefab_author_ensure_draft() do return
	buf: [96]u8
	name := level_get_text(LEVEL.prefab_author_name_box, buf[:])
	if len(name) > 0 {
		level_string_own(&LEVEL.prefab_author.name, name, LEVEL.prefab_author.allocator)
	}
	level_dialog_request(
		LEVEL_DIALOG_PREFAB_SAVE, LEVEL_PREFAB_FILTERS[:],
		level_dialog_location("assets/prefabs"), "prefab author: ",
		kind = .Save,
	)
}

@(private)
level_prefab_author_save_dialog :: proc "c" (user: rawptr, path: [^]u8, path_len: u32) {
	context = runtime.default_context()
	_ = user
	if path_len == 0 do return
	if !LEVEL.prefab_author_active do return
	abs := string(path[:path_len])
	save_path := abs
	if !strings.equal_fold(filepath.ext(abs), ".bprefab") {
		save_path = fmt.tprintf("%s.bprefab", abs)
	}
	if !prefab_save(&LEVEL.prefab_author, save_path) {
		level_log(fmt.tprintf("prefab author: could not save %s\n", save_path), reveal = true)
		return
	}
	level_string_own(&LEVEL.prefab_author_path, save_path, EXT.allocator)
	level_log(fmt.tprintf("prefab author: saved %s (%d nodes)\n", save_path, len(LEVEL.prefab_author.nodes)))
}

@(private)
level_prefab_author_pick_source_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	switch level_prefab_author_kind() {
	case .Mesh:
		level_dialog_request(
			LEVEL_DIALOG_PREFAB_SOURCE, LEVEL_PREFAB_MESH_FILTERS[:],
			level_dialog_location("assets"), "prefab source: ",
		)
	case .Prefab_Ref:
		level_dialog_request(
			LEVEL_DIALOG_PREFAB_SOURCE, LEVEL_PREFAB_FILTERS[:],
			level_dialog_location("assets/prefabs"), "prefab source: ",
		)
	case .Node, .Light:
		level_log("prefab author: Node and Light nodes take no source\n")
	}
}

@(private)
level_prefab_author_source_dialog :: proc "c" (user: rawptr, path: [^]u8, path_len: u32) {
	context = runtime.default_context()
	_ = user
	if path_len == 0 do return
	level_set_text(LEVEL.prefab_author_node_source, string(path[:path_len]))
}

@(private)
level_build_validation :: proc(parent: u64) {
	body := level_section(parent, .Validation, false)
	LEVEL.validation_status = level_label(
		body, "level.validation.status", "Validation: not run", &LEVEL_NOTE_STYLE,
	)
	level_label_tip(
		body, "level.validation.note",
		"Checks missing/failed asset references, graph files, terrain dimensions, degenerate spline segments, generator inputs/mappings and prefab sources. The full report goes to the terminal.",
		&LEVEL_NOTE_STYLE,
		"Build Level validates first, cooks visible primitives to mesh/model and collision hulls, bakes the nav grid and writes a deterministic manifest under levels/<level>/.",
	)
	LEVEL.validation_run = level_button_tip(
		body, "level.validation.run", "Validate Level", &LEVEL_BUTTON_STYLE,
		level_validation_pressed, nil,
		"Runs level validation and logs every issue to the terminal.",
	)
	LEVEL.validation_build_status = level_label(
		body, "level.validation.build_status", "Build: not run", &LEVEL_NOTE_STYLE,
	)
	LEVEL.validation_build = level_button_tip(
		body, "level.validation.build", "Build Level", &LEVEL_BUTTON_STYLE,
		level_build_level_pressed, nil,
		"Validates, cooks visible primitives and collision hulls, bakes the nav grid and writes levels/<level>/level.bbuild. Fails on validation errors.",
	)
}

@(private)
level_validation_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	if !level_doc_open() {
		level_log("validation: open a level first\n", reveal = true)
		return
	}
	result := level_validate_document(EXT.allocator)
	defer level_validation_result_free(&result, EXT.allocator)
	report := level_validation_report(&result, context.temp_allocator)
	level_log(report, reveal = len(result.issues) > 0)
	level_set_text(LEVEL.validation_status, level_validation_summary(&result, context.temp_allocator))
}

@(private)
level_build_level_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	if !level_doc_open() {
		level_log("build: open a level first\n", reveal = true)
		return
	}
	result := level_build_document({}, EXT.allocator)
	defer level_build_result_free(&result, EXT.allocator)
	if !result.ok {
		level_log(fmt.tprintf("build: failed: %s\n", result.message), reveal = true)
		level_set_text(LEVEL.validation_build_status, fmt.tprintf("Build: failed (%s)", result.message))
		return
	}
	level_log(
		fmt.tprintf(
			"build: %s -> %s (%d artifact(s), %d primitive(s), %d tri, %d hull(s), nav %dx%d %d walkable)\n",
			result.message, result.output_dir, result.artifact_count, result.brush_count,
			result.brush_triangle_count, result.collider_hull_count,
			result.nav_grid_width, result.nav_grid_height, result.nav_walkable_count,
		),
		reveal = true,
	)
	level_set_text(
		LEVEL.validation_build_status,
		fmt.tprintf("%s -> %s", result.message, result.output_dir),
	)
}

@(private)
level_prefab_author_add_node_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	if !level_prefab_author_ensure_draft() do return
	kind := level_prefab_author_kind()

	name_buf: [96]u8
	node_name := level_get_text(LEVEL.prefab_author_node_name, name_buf[:])
	parent_buf: [24]u8
	parent_text := level_get_text(LEVEL.prefab_author_node_parent, parent_buf[:])
	parent_index := -1
	if len(parent_text) > 0 {
		if parsed, parse_ok := strconv.parse_int(parent_text); parse_ok {
			parent_index = parsed
		}
	}
	source_buf: [512]u8
	source := level_get_text(LEVEL.prefab_author_node_source, source_buf[:])
	source_to_add := source
	delete_source := false
	switch kind {
	case .Mesh:
		if len(source) > 0 {
			source_to_add = level_pcg_asset_source(source)
			delete_source = true
		}
	case .Prefab_Ref:
		if len(source) > 0 && len(LEVEL.prefab_author_path) > 0 && filepath.is_abs(source) {
			if rel, rel_err := filepath.rel(
				filepath.dir(LEVEL.prefab_author_path), source, context.temp_allocator,
			); rel_err == nil && !strings.has_prefix(rel, "..") {
				source_to_add = rel
			}
		}
	case .Node, .Light:
		source_to_add = ""
	}
	defer if delete_source && len(source_to_add) > 0 {
		delete(source_to_add, EXT.allocator)
	}

	index, ok := prefab_author_add_node(
		&LEVEL.prefab_author, kind, node_name, parent_index, source_to_add,
	)
	if !ok {
		level_log("prefab author: could not add node\n", reveal = true)
		return
	}
	level_log(fmt.tprintf("prefab author: added node #%d\n", index))
}

@(private)
level_prefab_author_unpack_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	if !LEVEL.prefab_author_active {
		level_log("prefab author: create or load a draft first\n", reveal = true)
		return
	}
	if !level_doc_open() {
		level_log("prefab author: open a level first\n", reveal = true)
		return
	}
	entities, _, err := prefab_unpack(
		&LEVEL.prefab_author, LEVEL.prefab_author_path, 0, false,
		PREFAB_SPAWN_VIA_MAPDB, nil, EXT.allocator,
	)
	if err != .None {
		level_log(fmt.tprintf("prefab author: unpack failed (%v)\n", err), reveal = true)
		return
	}
	level_log(fmt.tprintf("prefab author: unpacked %d entities\n", len(entities)))
	delete(entities, EXT.allocator)
}

@(private)
level_pcg_add_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	if level_pcg_add_default_generator_entry() < 0 {
		level_log("pcg: open a level first\n", true)
		return
	}
	level_log(fmt.tprintf("pcg: added generator (%d generators)\n", len(LEVEL_DOC_VALUE.generators)), true)
}

@(private)
level_pcg_delete_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	if !level_pcg_delete_selected_generator() {
		level_log("pcg: select a bounds object first\n", true)
		return
	}
	level_log("pcg: deleted bounds\n", true)
}

@(private)
level_pcg_duplicate_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	if level_pcg_duplicate_selected_generator() < 0 {
		level_log("pcg: select a bounds object first\n", true)
		return
	}
	level_log("pcg: duplicated bounds\n", true)
}

@(private)
level_pcg_evaluate_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	level_pcg_selection_prune()
	if LEVEL.selected_generator_id == CoreEditor.LEVEL_OBJECT_ID_INVALID {
		level_log("pcg: select a generator first\n", true)
		return
	}
	if !level_pcg_evaluate_generator(LEVEL.selected_generator_id) {
		level_log("pcg: evaluation failed\n", true)
		return
	}
	level_log("pcg: evaluation started\n", true)
}

@(private)
level_pcg_open_graph_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	level_terrain_graph_pressed(LEVEL_PCG_GRAPH_TOOL_KEY, "pcg")
}

@(private)
level_pcg_push_edit :: proc(before: LEVEL_PCG_GENERATOR, generator: ^LEVEL_PCG_GENERATOR, label: string) {
	after := level_pcg_generator_clone(generator, EXT.allocator)
	same_refs := len(before.input_refs) == len(after.input_refs)
	if same_refs {
		for ref, i in before.input_refs {
			if after.input_refs[i] != ref {
				same_refs = false
				break
			}
		}
	}
	same_assets := len(before.assets) == len(after.assets)
	if same_assets {
		for asset, i in before.assets {
			other := after.assets[i]
			if asset.asset_id != other.asset_id || asset.weight != other.weight ||
			   !strings.equal_fold(asset.source, other.source) ||
			   !strings.equal_fold(asset.tags, other.tags) {
				same_assets = false
				break
			}
		}
	}
	before_copy := before
	after_copy := after
	if same_refs && same_assets && before.id == after.id && before.seed == after.seed &&
	   before.name == after.name && before.graph_path == after.graph_path &&
	   before.graph_version == after.graph_version &&
	   before.graph_asset == after.graph_asset &&
	   before.preview_flags == after.preview_flags &&
	   before.output_policy == after.output_policy &&
	   before.runtime_policy == after.runtime_policy &&
	   before.partition_cell_size == after.partition_cell_size &&
	   level_pcg_overrides_equal(before.overrides[:], after.overrides[:]) &&
	   level_pcg_committed_equal(before.committed[:], after.committed[:]) &&
	   level_pcg_bounds_record_equal(&before_copy, &after_copy) &&
	   level_pcg_bounds_parameters_equal(&before_copy, &after_copy) {
		before_local := before
		after_local := after
		level_pcg_generator_free(&before_local, EXT.allocator)
		level_pcg_generator_free(&after_local, EXT.allocator)
		return
	}
	_ = level_undo_push_pcg_edit(before, after, label)
}

@(private)
LEVEL_PCG_GRAPH_PATH_FILTERS := [?]CoreEditor.File_Dialog_Filter {
	{name = cstring("PCG graphs"), pattern = cstring("bgraph")},
	{name = cstring("All files"), pattern = cstring("*")},
}

@(private)
LEVEL_PCG_ASSET_FILTERS := [?]CoreEditor.File_Dialog_Filter {
	{name = cstring("Cooked models"), pattern = cstring("bmodel")},
	{name = cstring("Foliage variation sets"), pattern = cstring("bvar")},
	{name = cstring("All files"), pattern = cstring("*")},
}

@(private)
level_pcg_project_relative :: proc(path: string) -> string {
	root, ok := level_project_root(EXT.allocator)
	if ok {
		defer delete(root, EXT.allocator)
		if rel, err := filepath.rel(root, path, EXT.allocator); err == nil {
			if !strings.has_prefix(rel, "..") do return rel
			delete(rel, EXT.allocator)
		}
	}
	return strings.clone(path, EXT.allocator)
}

@(private)
level_pcg_asset_source :: proc(path: string) -> string {
	if ps := EXT.settings; ps != nil && len(ps.asset_root_absolute) > 0 {
		if rel, err := filepath.rel(ps.asset_root_absolute, path, EXT.allocator); err == nil {
			if !strings.has_prefix(rel, "..") do return rel
			delete(rel, EXT.allocator)
		}
	}
	return strings.clone(path, EXT.allocator)
}

@(private)
level_pcg_pick_graph_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	level_pcg_selection_prune()
	if level_pcg_generator_index_by_id(LEVEL.selected_generator_id) < 0 {
		level_log("pcg: select a generator first\n", reveal = true)
		return
	}
	location: cstring
	if index := level_pcg_generator_index_by_id(LEVEL.selected_generator_id); index >= 0 {
		path := LEVEL_DOC_VALUE.generators[index].graph_path
		if len(path) > 0 {
			dir := level_pcg_resolve_graph_path(path, context.temp_allocator)
			if len(dir) > 0 {
				trimmed := filepath.dir(dir)
				if os.is_directory(trimmed) {
					location = strings.clone_to_cstring(trimmed, context.temp_allocator)
				}
			}
		}
	}
	if location == nil do location = level_dialog_location("assets/graphs/pcg")
	level_dialog_request(LEVEL_DIALOG_PCG_GRAPH_PATH, LEVEL_PCG_GRAPH_PATH_FILTERS[:], location, "pcg graph: ")
}

@(private)
level_pcg_graph_path_dialog :: proc "c" (user: rawptr, path: [^]u8, path_len: u32) {
	context = runtime.default_context()
	_ = user
	if path_len == 0 do return
	level_pcg_selection_prune()
	index := level_pcg_generator_index_by_id(LEVEL.selected_generator_id)
	if index < 0 do return
	generator := &LEVEL_DOC_VALUE.generators[index]
	before := level_pcg_generator_clone(generator, EXT.allocator)
	relative := level_pcg_project_relative(string(path[:path_len]))
	level_pcg_generator_set_graph_source(generator, relative, EXT.allocator)
	delete(relative, EXT.allocator)
	level_pcg_push_edit(before, generator, "Set PCG graph source")
	_ = level_pcg_evaluate_generator(generator.id, true)
	level_log(fmt.tprintf("pcg: graph source set to %s\n", generator.graph_path), reveal = true)
}

@(private)
level_pcg_add_asset_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	level_pcg_selection_prune()
	if level_pcg_generator_index_by_id(LEVEL.selected_generator_id) < 0 {
		level_log("pcg: select a generator first\n", reveal = true)
		return
	}
	level_dialog_request(LEVEL_DIALOG_PCG_ASSET, LEVEL_PCG_ASSET_FILTERS[:], level_dialog_location("assets"), "pcg asset: ")
}

@(private)
level_pcg_asset_dialog :: proc "c" (user: rawptr, path: [^]u8, path_len: u32) {
	context = runtime.default_context()
	_ = user
	if path_len == 0 do return
	level_pcg_selection_prune()
	index := level_pcg_generator_index_by_id(LEVEL.selected_generator_id)
	if index < 0 do return
	generator := &LEVEL_DOC_VALUE.generators[index]
	before := level_pcg_generator_clone(generator, EXT.allocator)
	source := level_pcg_asset_source(string(path[:path_len]))
	asset_index := level_pcg_generator_add_asset(generator, Core.ASSET_INVALID, source, 1, EXT.allocator)
	delete(source, EXT.allocator)
	if asset_index < 0 {
		level_pcg_generator_free(&before, EXT.allocator)
		return
	}
	level_pcg_push_edit(before, generator, "Add PCG model asset")
	level_log(fmt.tprintf("pcg: bound model asset %s\n", generator.assets[asset_index].source), reveal = true)
}

@(private)
level_pcg_reimport_assets_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	level_pcg_selection_prune()
	index := level_pcg_generator_index_by_id(LEVEL.selected_generator_id)
	if index < 0 {
		level_log("pcg: select a generator first\n", reveal = true)
		return
	}
	generator := &LEVEL_DOC_VALUE.generators[index]
	if len(generator.assets) == 0 {
		level_log("pcg: the selected generator references no model assets\n", reveal = true)
		return
	}
	ep := EXT.ep
	if ep == nil || ep.api_version < 40 || ep.reimport_asset == nil {
		level_log("pcg: the editor does not provide asset reimport\n", reveal = true)
		return
	}
	queued := 0
	for asset in generator.assets {
		if len(asset.source) == 0 do continue
		source := CoreEditor.Editor_String{data = raw_data(asset.source), len = u32(len(asset.source))}
		if ep.reimport_asset(ep.instance, source) do queued += 1
	}
	if queued == 0 do level_log("pcg: no referenced asset could be reimported\n", reveal = true)
}

@(private)
level_pcg_param_set_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	level_pcg_selection_prune()
	index := level_pcg_generator_index_by_id(LEVEL.selected_generator_id)
	if index < 0 {
		level_log("pcg: select a bounds object first\n", reveal = true)
		return
	}
	generator := &LEVEL_DOC_VALUE.generators[index]
	name_buf: [128]u8
	name := strings.trim_space(level_get_text(LEVEL.pcg_param_name_box, name_buf[:]))
	if len(name) == 0 {
		level_log("pcg: enter a graph parameter name first\n", reveal = true)
		return
	}
	value_buf: [64]u8
	value_text := strings.trim_space(level_get_text(LEVEL.pcg_param_value_box, value_buf[:]))
	value, parsed := strconv.parse_f32(value_text)
	if !parsed {
		level_log("pcg: parameter value must be a number\n", reveal = true)
		return
	}
	cache_index := level_pcg_graph_cache_refresh(generator)
	if cache_index < 0 {
		level_log("pcg: graph metadata is unavailable\n", reveal = true)
		return
	}
	defs := LEVEL_PCG_STATE_VALUE.graph_cache[cache_index].parameters[:]
	effective_defs := level_pcg_parameter_defs_effective(defs, EXT.allocator)
	defer level_pcg_parameter_defs_free(&effective_defs, EXT.allocator)
	defs = effective_defs[:]
	if len(defs) == 0 {
		level_log("pcg: the selected graph declares no parameters\n", reveal = true)
		return
	}
	def_index, clamped, status := level_pcg_parameters_validate(defs, name, value)
	switch status {
	case .Unknown:
		level_log(fmt.tprintf("pcg: unknown graph parameter %s\n", name), reveal = true)
		return
	case .Invalid_Value:
		level_log(fmt.tprintf("pcg: parameter %s has an invalid value\n", name), reveal = true)
		return
	case .Ok, .Clamped:
	}
	canonical := defs[def_index].name
	before := level_pcg_generator_clone(generator, EXT.allocator)
	level_pcg_bounds_parameter_set(generator, canonical, clamped, EXT.allocator)
	level_pcg_push_edit(before, generator, "Set PCG parameter")
	if status == .Clamped {
		level_log(fmt.tprintf("pcg: parameter %s clamped to %v\n", canonical, clamped), reveal = true)
	} else {
		level_log(fmt.tprintf("pcg: parameter %s = %v\n", canonical, clamped), reveal = true)
	}
	_ = level_pcg_evaluate_generator(generator.id, true)
}

@(private)
level_pcg_param_reset_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	level_pcg_selection_prune()
	index := level_pcg_generator_index_by_id(LEVEL.selected_generator_id)
	if index < 0 do return
	generator := &LEVEL_DOC_VALUE.generators[index]
	if len(generator.parameters) == 0 {
		level_log("pcg: no parameter overrides to reset\n", reveal = true)
		return
	}
	before := level_pcg_generator_clone(generator, EXT.allocator)
	removed := level_pcg_bounds_parameters_reset(generator, EXT.allocator)
	if removed <= 0 {
		level_pcg_generator_free(&before, EXT.allocator)
		return
	}
	level_pcg_push_edit(before, generator, "Reset PCG parameters")
	_ = level_pcg_evaluate_generator(generator.id, true)
	level_log(fmt.tprintf("pcg: reset %d parameter override(s)\n", removed), reveal = true)
}

@(private)
level_pcg_clear_overrides_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	level_pcg_selection_prune()
	index := level_pcg_generator_index_by_id(LEVEL.selected_generator_id)
	if index < 0 do return
	generator := &LEVEL_DOC_VALUE.generators[index]
	if len(generator.overrides) == 0 do return
	before := level_pcg_generator_clone(generator, EXT.allocator)
	_ = level_pcg_generator_clear_overrides(generator)
	level_pcg_push_edit(before, generator, "Clear PCG overrides")
	level_log("pcg: cleared manual overrides\n", reveal = true)
}

@(private)
level_pcg_clear_assets_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	level_pcg_selection_prune()
	index := level_pcg_generator_index_by_id(LEVEL.selected_generator_id)
	if index < 0 do return
	generator := &LEVEL_DOC_VALUE.generators[index]
	if len(generator.assets) == 0 do return
	before := level_pcg_generator_clone(generator, EXT.allocator)
	for &asset in generator.assets {
		if len(asset.source) > 0 do delete(asset.source, EXT.allocator)
		if len(asset.tags) > 0 do delete(asset.tags, EXT.allocator)
	}
	clear(&generator.assets)
	for i := len(generator.overrides) - 1; i >= 0; i -= 1 {
		override := &generator.overrides[i]
		override.has_asset_slot = false
		override.asset_slot = 0
		if !override.has_transform do ordered_remove(&generator.overrides, i)
	}
	level_touch_authoring()
	level_pcg_push_edit(before, generator, "Clear PCG model assets")
}

@(private)
level_pcg_commit_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	level_pcg_selection_prune()
	index := level_pcg_generator_index_by_id(LEVEL.selected_generator_id)
	if index < 0 {
		level_log("pcg: select a generator first\n", reveal = true)
		return
	}
	generator := &LEVEL_DOC_VALUE.generators[index]
	id := generator.id
	bake := generator.output_policy == .Bake_Assets
	if bake {
		if level_pcg_bake_generator(id) {
			level_log(fmt.tprintf("pcg: %s\n", generator.status_message), reveal = true)
		} else {
			level_log(fmt.tprintf("pcg: bake failed: %s\n", generator.status_message), reveal = true)
		}
		return
	}
	if level_pcg_commit_generator(id) {
		level_log(fmt.tprintf("pcg: %s\n", generator.status_message), reveal = true)
	} else {
		level_log(fmt.tprintf("pcg: commit failed: %s\n", generator.status_message), reveal = true)
	}
}

@(private)
level_pcg_bind_spline_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	level_pcg_selection_prune()
	index := level_pcg_generator_index_by_id(LEVEL.selected_generator_id)
	if index < 0 {
		level_log("pcg: select a generator first\n", true)
		return
	}
	spline_id := LEVEL.selected_spline_id
	if spline_id == CoreEditor.LEVEL_OBJECT_ID_INVALID do spline_id = LEVEL.last_spline_id
	if spline_id == CoreEditor.LEVEL_OBJECT_ID_INVALID || level_spline_index_by_id(spline_id) < 0 {
		level_log("pcg: select a spline in Scene Hierarchy first\n", true)
		return
	}
	generator := &LEVEL_DOC_VALUE.generators[index]
	before := level_pcg_generator_clone(generator, EXT.allocator)
	level_pcg_generator_set_spline_input(generator, spline_id)
	level_pcg_push_edit(before, generator, "Bind PCG spline input")
}

@(private)
level_pcg_clear_spline_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	level_pcg_selection_prune()
	index := level_pcg_generator_index_by_id(LEVEL.selected_generator_id)
	if index < 0 do return
	generator := &LEVEL_DOC_VALUE.generators[index]
	before := level_pcg_generator_clone(generator, EXT.allocator)
	level_pcg_generator_set_spline_input(generator, CoreEditor.LEVEL_OBJECT_ID_INVALID)
	level_pcg_push_edit(before, generator, "Clear PCG spline input")
}

@(private)
level_pcg_selected_generator_override :: proc() -> (generator: ^LEVEL_PCG_GENERATOR, override: ^LEVEL_PCG_OVERRIDE, ok: bool) {
	level_pcg_selection_prune()
	index := level_pcg_generator_index_by_id(LEVEL.selected_generator_id)
	if index < 0 do return nil, nil, false
	generator = &LEVEL_DOC_VALUE.generators[index]
	selected, selected_index := level_pcg_generator_selected_override(generator)
	if selected_index < 0 do return generator, nil, false
	return generator, selected, true
}

@(private)
level_pcg_handle_apply_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	level_pcg_selection_prune()
	index := level_pcg_generator_index_by_id(LEVEL.selected_generator_id)
	if index < 0 {
		level_log("pcg: select a bounds object first\n", reveal = true)
		return
	}
	generator := &LEVEL_DOC_VALUE.generators[index]
	axis := int(level_get_selected(LEVEL.pcg_handle_axis))
	if axis < 0 || axis > 2 do axis = 0
	delta := level_spline_field_f32(LEVEL.pcg_handle_delta, 0)
	if delta == 0 {
		level_log("pcg: enter a non-zero handle delta\n", reveal = true)
		return
	}
	before := level_pcg_generator_clone(generator, EXT.allocator)
	if !level_pcg_bounds_adjust_shape_handle(generator, axis, delta) {
		level_pcg_generator_free(&before, EXT.allocator)
		level_log("pcg: handle unchanged\n", reveal = true)
		return
	}
	level_pcg_push_edit(before, generator, "Adjust PCG bounds handle")
	_ = level_pcg_evaluate_generator(generator.id, true)
	level_log(fmt.tprintf("pcg: %s\n", level_pcg_bounds_handle_text(generator)), reveal = true)
}

@(private)
level_pcg_override_move_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	generator, _, ok := level_pcg_selected_generator_override()
	if !ok {
		level_log("pcg: select a manual override first\n", reveal = true)
		return
	}
	buf: [96]u8
	text := strings.trim_space(level_get_text(LEVEL.pcg_override_move_box, buf[:]))
	parts := strings.split(text, ",", context.temp_allocator)
	defer delete(parts, context.temp_allocator)
	if len(parts) != 3 {
		level_log("pcg: move delta must be dx,dy,dz\n", reveal = true)
		return
	}
	delta: [3]f32
	for i in 0 ..< 3 {
		parsed, parsed_ok := strconv.parse_f32(strings.trim_space(parts[i]))
		if !parsed_ok {
			level_log("pcg: move delta must be numeric\n", reveal = true)
			return
		}
		delta[i] = parsed
	}
	before := level_pcg_generator_clone(generator, EXT.allocator)
	if !level_pcg_override_translate_selected(generator, delta) {
		level_pcg_generator_free(&before, EXT.allocator)
		return
	}
	level_pcg_push_edit(before, generator, "Move PCG override")
	_ = level_pcg_evaluate_generator(generator.id, true)
}

@(private)
level_pcg_override_rotate_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	generator, _, ok := level_pcg_selected_generator_override()
	if !ok {
		level_log("pcg: select a manual override first\n", reveal = true)
		return
	}
	buf: [32]u8
	text := strings.trim_space(level_get_text(LEVEL.pcg_override_rotate_box, buf[:]))
	degrees, parsed := strconv.parse_f32(text)
	if !parsed {
		level_log("pcg: rotate degrees must be numeric\n", reveal = true)
		return
	}
	rotation := level_pcg_quat_from_axis_angle({0, 1, 0}, degrees * f32(math.PI / 180.0))
	before := level_pcg_generator_clone(generator, EXT.allocator)
	if !level_pcg_override_rotate_selected(generator, rotation) {
		level_pcg_generator_free(&before, EXT.allocator)
		return
	}
	level_pcg_push_edit(before, generator, "Rotate PCG override")
	_ = level_pcg_evaluate_generator(generator.id, true)
}

@(private)
level_pcg_override_scale_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	generator, _, ok := level_pcg_selected_generator_override()
	if !ok {
		level_log("pcg: select a manual override first\n", reveal = true)
		return
	}
	buf: [32]u8
	text := strings.trim_space(level_get_text(LEVEL.pcg_override_scale_box, buf[:]))
	factor, parsed := strconv.parse_f32(text)
	if !parsed || factor <= 0 {
		level_log("pcg: scale factor must be a positive number\n", reveal = true)
		return
	}
	before := level_pcg_generator_clone(generator, EXT.allocator)
	if !level_pcg_override_scale_selected(generator, {factor, factor, factor}) {
		level_pcg_generator_free(&before, EXT.allocator)
		return
	}
	level_pcg_push_edit(before, generator, "Scale PCG override")
	_ = level_pcg_evaluate_generator(generator.id, true)
}

@(private)
level_pcg_override_variant_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	generator, _, ok := level_pcg_selected_generator_override()
	if !ok {
		level_log("pcg: select a manual override first\n", reveal = true)
		return
	}
	buf: [16]u8
	text := strings.trim_space(level_get_text(LEVEL.pcg_override_variant_box, buf[:]))
	slot, parsed := strconv.parse_int(text)
	if !parsed || slot < 0 {
		level_log("pcg: variant slot must be a non-negative integer\n", reveal = true)
		return
	}
	before := level_pcg_generator_clone(generator, EXT.allocator)
	if !level_pcg_override_replace_selected_variant(generator, u32(slot), EXT.allocator) {
		level_pcg_generator_free(&before, EXT.allocator)
		level_log("pcg: variant slot is out of range\n", reveal = true)
		return
	}
	level_pcg_push_edit(before, generator, "Replace PCG override variant")
	_ = level_pcg_evaluate_generator(generator.id, true)
}

@(private)
level_pcg_override_delete_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	generator, _, ok := level_pcg_selected_generator_override()
	if !ok {
		level_log("pcg: select a manual override first\n", reveal = true)
		return
	}
	before := level_pcg_generator_clone(generator, EXT.allocator)
	if !level_pcg_override_delete_selected(generator) {
		level_pcg_generator_free(&before, EXT.allocator)
		return
	}
	level_pcg_push_edit(before, generator, "Delete PCG override")
	_ = level_pcg_evaluate_generator(generator.id, true)
}

@(private)
level_sync_pcg_status :: proc() {
	if LEVEL.pcg_status == 0 do return
	level_pcg_state_ensure()
	level_pcg_selection_prune()
	if LEVEL.pcg_preview_check != 0 {
		on := level_get_checked(LEVEL.pcg_preview_check)
		if on != LEVEL_PCG_STATE_VALUE.show_preview {
			LEVEL_PCG_STATE_VALUE.show_preview = on
			if on do level_pcg_ghost_rebuild_all()
		}
	}
	if LEVEL.pcg_ghost_all != 0 {
		on := level_get_checked(LEVEL.pcg_ghost_all)
		if on != LEVEL_PCG_STATE_VALUE.ghost_show_all {
			LEVEL_PCG_STATE_VALUE.ghost_show_all = on
		}
	}
	index := level_pcg_generator_index_by_id(LEVEL.selected_generator_id)
	has_selected := index >= 0
	level_set_enabled(LEVEL.pcg_add, true)
	level_set_enabled(LEVEL.pcg_delete, has_selected)
	level_set_enabled(LEVEL.pcg_duplicate, has_selected)
	level_set_enabled(LEVEL.pcg_evaluate, has_selected)
	level_set_enabled(LEVEL.pcg_open_graph, EXT.ep != nil)
	level_set_enabled(LEVEL.pcg_shape, has_selected)
	level_set_enabled(LEVEL.pcg_name_box, has_selected)
	level_set_enabled(LEVEL.pcg_seed_box, has_selected)
	spline_candidate := LEVEL.selected_spline_id
	if spline_candidate == CoreEditor.LEVEL_OBJECT_ID_INVALID do spline_candidate = LEVEL.last_spline_id
	level_set_enabled(LEVEL.pcg_bind_spline, has_selected && spline_candidate != CoreEditor.LEVEL_OBJECT_ID_INVALID)
	has_spline_input := false
	if has_selected {
		generator := &LEVEL_DOC_VALUE.generators[index]
		has_spline_input = level_pcg_generator_input_spline_id(generator) != CoreEditor.LEVEL_OBJECT_ID_INVALID
	}
	level_set_enabled(LEVEL.pcg_clear_spline, has_selected && has_spline_input)
	level_set_enabled(LEVEL.pcg_pick_graph, has_selected)
	level_set_enabled(LEVEL.pcg_add_asset, has_selected)
	level_set_enabled(LEVEL.pcg_reimport_assets, has_selected)
	level_set_enabled(LEVEL.pcg_policy, has_selected)
	if !has_selected {
		count := len(LEVEL_DOC_VALUE.generators)
		if count == 0 {
			level_set_text(LEVEL.pcg_status, "PCG: none")
		} else {
			level_set_text(LEVEL.pcg_status, fmt.tprintf("PCG: %d generator(s) (select a row in Scene Hierarchy)", count))
		}
		level_set_text(LEVEL.pcg_spline_status, "Spline input: select a generator")
		level_set_text(LEVEL.pcg_graph_status, "Graph: select a generator")
		if LEVEL.pcg_node_debug != 0 do level_set_text(LEVEL.pcg_node_debug, "Nodes: select a generator")
		if LEVEL.pcg_attribute_status != 0 do level_set_text(LEVEL.pcg_attribute_status, "Attributes: none")
		level_set_enabled(LEVEL.pcg_attribute_picker, false)
		level_set_enabled(LEVEL.pcg_attribute_status, false)
		LEVEL.pcg_attribute_generator = CoreEditor.LEVEL_OBJECT_ID_INVALID
		LEVEL.pcg_attribute_last = -1
		LEVEL.pcg_attribute_key = 0
		level_set_text(LEVEL.pcg_param_status, "Parameters: select a generator")
		if LEVEL.pcg_param_name_box != 0 do level_set_text(LEVEL.pcg_param_name_box, "")
		if LEVEL.pcg_param_value_box != 0 do level_set_text(LEVEL.pcg_param_value_box, "")
		level_set_enabled(LEVEL.pcg_param_name_box, false)
		level_set_enabled(LEVEL.pcg_param_value_box, false)
		level_set_enabled(LEVEL.pcg_param_set, false)
		level_set_enabled(LEVEL.pcg_param_reset, false)
		level_set_text(LEVEL.pcg_asset_status, "Assets: select a generator")
		level_set_text(LEVEL.pcg_committed_status, "Committed: none")
		level_set_enabled(LEVEL.pcg_reimport_assets, false)
		level_set_enabled(LEVEL.pcg_clear_assets, false)
		level_set_enabled(LEVEL.pcg_clear_overrides, false)
		level_set_enabled(LEVEL.pcg_commit, false)
		level_set_enabled(LEVEL.pcg_handle_axis, false)
		level_set_enabled(LEVEL.pcg_handle_delta, false)
		level_set_enabled(LEVEL.pcg_handle_apply, false)
		if LEVEL.pcg_handle_status != 0 do level_set_text(LEVEL.pcg_handle_status, "Bounds handle: none")
		level_set_enabled(LEVEL.pcg_runtime_policy, false)
		level_set_enabled(LEVEL.pcg_partition_cell, false)
		LEVEL.pcg_runtime_policy_generator = CoreEditor.LEVEL_OBJECT_ID_INVALID
		LEVEL.pcg_runtime_policy_last = -1
		LEVEL.pcg_partition_generator = CoreEditor.LEVEL_OBJECT_ID_INVALID
		if LEVEL.pcg_override_status != 0 do level_set_text(LEVEL.pcg_override_status, "Overrides: none")
		level_set_enabled(LEVEL.pcg_override_picker, false)
		level_set_enabled(LEVEL.pcg_override_move_box, false)
		level_set_enabled(LEVEL.pcg_override_move, false)
		level_set_enabled(LEVEL.pcg_override_rotate_box, false)
		level_set_enabled(LEVEL.pcg_override_rotate, false)
		level_set_enabled(LEVEL.pcg_override_scale_box, false)
		level_set_enabled(LEVEL.pcg_override_scale, false)
		level_set_enabled(LEVEL.pcg_override_variant_box, false)
		level_set_enabled(LEVEL.pcg_override_variant, false)
		level_set_enabled(LEVEL.pcg_override_delete, false)
		LEVEL.pcg_override_generator = CoreEditor.LEVEL_OBJECT_ID_INVALID
		LEVEL.pcg_override_picker_last = -1
		LEVEL.pcg_override_key = 0
		for widget in ([6]u64{
			LEVEL.pcg_preview_bounds, LEVEL.pcg_preview_spacing, LEVEL.pcg_preview_applied,
			LEVEL.pcg_preview_excluded, LEVEL.pcg_preview_density, LEVEL.pcg_preview_splat,
		}) {
			if widget != 0 do level_set_enabled(widget, false)
		}
		if LEVEL.pcg_ghost_status != 0 do level_set_text(LEVEL.pcg_ghost_status, "Ghost: none")
		LEVEL.pcg_preview_generator = CoreEditor.LEVEL_OBJECT_ID_INVALID
		if LEVEL.pcg_name_box != 0 do level_set_text(LEVEL.pcg_name_box, "")
		if LEVEL.pcg_seed_box != 0 do level_set_text(LEVEL.pcg_seed_box, "")
		LEVEL.pcg_fields_generator = CoreEditor.LEVEL_OBJECT_ID_INVALID
		return
	}
	generator := &LEVEL_DOC_VALUE.generators[index]
	if level_pcg_bounds_uses_transform(generator) do level_pcg_generator_sync_bounds(generator)
	if LEVEL.pcg_fields_generator != generator.id {
		LEVEL.pcg_fields_generator = generator.id
		if LEVEL.pcg_name_box != 0 do level_set_text(LEVEL.pcg_name_box, generator.name)
		if LEVEL.pcg_seed_box != 0 do level_set_text(LEVEL.pcg_seed_box, fmt.tprintf("%v", generator.seed))
	} else {
		focused := level_focused()
		if LEVEL.pcg_name_box != 0 && focused != LEVEL.pcg_name_box {
			buf: [256]u8
			text := strings.trim_space(level_get_text(LEVEL.pcg_name_box, buf[:]))
			if text != generator.name {
				before := level_pcg_generator_clone(generator, EXT.allocator)
				level_string_own(&generator.name, text, EXT.allocator)
				level_touch_authoring()
				level_pcg_push_edit(before, generator, "Rename PCG bounds")
			}
			level_set_text(LEVEL.pcg_name_box, generator.name)
		}
		if LEVEL.pcg_seed_box != 0 && focused != LEVEL.pcg_seed_box {
			buf: [32]u8
			text := strings.trim_space(level_get_text(LEVEL.pcg_seed_box, buf[:]))
			if parsed, parsed_ok := strconv.parse_u64(text); parsed_ok && parsed != generator.seed {
				before := level_pcg_generator_clone(generator, EXT.allocator)
				generator.seed = parsed
				level_touch_authoring()
				level_pcg_push_edit(before, generator, "Set PCG bounds seed")
				_ = level_pcg_evaluate_generator(generator.id, true)
			}
			level_set_text(LEVEL.pcg_seed_box, fmt.tprintf("%v", generator.seed))
		}
	}
	shape_index := i32(generator.shape)
	if LEVEL.pcg_shape_generator != generator.id {
		LEVEL.pcg_shape_generator = generator.id
		LEVEL.pcg_shape_last = shape_index
		level_set_selected(LEVEL.pcg_shape, shape_index)
	} else {
		selected := level_get_selected(LEVEL.pcg_shape)
		if selected != LEVEL.pcg_shape_last && selected >= 0 &&
		   selected <= i32(LEVEL_PCG_BOUNDS_SHAPE.Terrain_Region) {
			LEVEL.pcg_shape_last = selected
			next_shape := LEVEL_PCG_BOUNDS_SHAPE(selected)
			if next_shape != generator.shape {
				before := level_pcg_generator_clone(generator, EXT.allocator)
				level_pcg_bounds_set_shape(generator, next_shape)
				level_touch_authoring()
				level_pcg_push_edit(before, generator, "Set PCG bounds shape")
				_ = level_pcg_evaluate_generator(generator.id, true)
			}
			shape_index = selected
		} else if selected != shape_index {
			LEVEL.pcg_shape_last = shape_index
			level_set_selected(LEVEL.pcg_shape, shape_index)
		}
	}
	level_set_enabled(LEVEL.pcg_clear_assets, len(generator.assets) > 0)
	level_set_enabled(LEVEL.pcg_reimport_assets, len(generator.assets) > 0)
	level_set_enabled(LEVEL.pcg_clear_overrides, len(generator.overrides) > 0)
	policy := i32(generator.output_policy)
	if LEVEL.pcg_policy_generator != generator.id {
		LEVEL.pcg_policy_generator = generator.id
		LEVEL.pcg_policy_last = policy
		level_set_selected(LEVEL.pcg_policy, policy)
	} else {
		selected := level_get_selected(LEVEL.pcg_policy)
		if selected != LEVEL.pcg_policy_last && selected >= 0 &&
		   selected <= i32(LEVEL_PCG_OUTPUT_POLICY.Bake_Assets) {
			LEVEL.pcg_policy_last = selected
			if LEVEL_PCG_OUTPUT_POLICY(selected) != generator.output_policy {
				before := level_pcg_generator_clone(generator, EXT.allocator)
				generator.output_policy = LEVEL_PCG_OUTPUT_POLICY(selected)
				level_pcg_push_edit(before, generator, "Set PCG output policy")
				policy = selected
			}
		} else if selected != policy {
			LEVEL.pcg_policy_last = policy
			level_set_selected(LEVEL.pcg_policy, policy)
		}
	}
	level_set_enabled(
		LEVEL.pcg_commit,
		(generator.output_policy == .Commit_Entities ||
		generator.output_policy == .Bake_Assets) && len(generator.assets) > 0,
	)
	preview_widgets := [6]u64{
		LEVEL.pcg_preview_bounds, LEVEL.pcg_preview_spacing, LEVEL.pcg_preview_applied,
		LEVEL.pcg_preview_excluded, LEVEL.pcg_preview_density, LEVEL.pcg_preview_splat,
	}
	for widget in preview_widgets do if widget != 0 do level_set_enabled(widget, true)
	preview_flags := [6]LEVEL_PCG_PREVIEW_FLAG{
		.Bounds, .Spacing, .Applied, .Excluded, .Density, .Splat_Mask,
	}
	flags := generator.preview_flags
	if LEVEL.pcg_preview_generator != generator.id {
		LEVEL.pcg_preview_generator = generator.id
		LEVEL.pcg_preview_flags_last = flags
		for flag, i in preview_flags {
			if preview_widgets[i] != 0 do level_set_checked(preview_widgets[i], flag in flags)
		}
	} else {
		wanted := flags
		changed := false
		for flag, i in preview_flags {
			widget := preview_widgets[i]
			if widget == 0 do continue
			on := level_get_checked(widget)
			current := flag in flags
			last := flag in LEVEL.pcg_preview_flags_last
			if on != current && on != last {
				if on {
					wanted += {flag}
				} else {
					wanted -= {flag}
				}
				changed = true
			} else if on != current && on == last {
				level_set_checked(widget, current)
			}
		}
		LEVEL.pcg_preview_flags_last = wanted
		if changed {
			before := level_pcg_generator_clone(generator, EXT.allocator)
			generator.preview_flags = wanted
			level_touch_authoring()
			level_pcg_push_edit(before, generator, "Set PCG preview flags")
			level_pcg_ghost_rebuild(generator.id)
		}
	}
	graph_path := len(generator.graph_path) > 0 ? generator.graph_path : "none"
	cache_index := level_pcg_graph_cache_refresh(generator)
	defs: []formats.PCG_Graph_Parameter
	if cache_index >= 0 {
		cache := &LEVEL_PCG_STATE_VALUE.graph_cache[cache_index]
		if len(cache.parameters) > 0 do defs = cache.parameters[:]
		if cache.ok {
			summary := fmt.tprintf(
				"%s (%d nodes, %d deps)", cache.display_name, cache.node_count, cache.dependency_count,
			)
			if len(cache.description) > 0 {
				summary = fmt.tprintf("%s - %s", summary, cache.description)
			}
			if generator.graph_asset.id != Core.ASSET_INVALID {
				level_set_text(
					LEVEL.pcg_graph_status,
					fmt.tprintf(
						"Graph: %s (#%v v%v) | %s",
						graph_path, u32(generator.graph_asset.id), generator.graph_version, summary,
					),
				)
			} else {
				level_set_text(
					LEVEL.pcg_graph_status,
					fmt.tprintf("Graph: %s | %s", graph_path, summary),
				)
			}
		} else if generator.graph_asset.id != Core.ASSET_INVALID {
			level_set_text(
				LEVEL.pcg_graph_status,
				fmt.tprintf("Graph: %s (#%v v%v) | unavailable", graph_path, u32(generator.graph_asset.id), generator.graph_version),
			)
		} else {
			level_set_text(LEVEL.pcg_graph_status, fmt.tprintf("Graph: %s | unavailable", graph_path))
		}
	} else if generator.graph_asset.id != Core.ASSET_INVALID {
		level_set_text(
			LEVEL.pcg_graph_status,
			fmt.tprintf("Graph: %s (#%v v%v)", graph_path, u32(generator.graph_asset.id), generator.graph_version),
		)
	} else {
		level_set_text(LEVEL.pcg_graph_status, fmt.tprintf("Graph: %s", graph_path))
	}
	if LEVEL.pcg_node_debug != 0 {
		if preview_index := level_pcg_preview_find(generator.id); preview_index >= 0 {
			level_set_text(
				LEVEL.pcg_node_debug,
				level_pcg_preview_debug_text_for(&LEVEL_PCG_STATE_VALUE.previews[preview_index]),
			)
		} else {
			level_set_text(LEVEL.pcg_node_debug, "Nodes: none")
		}
	}
	if LEVEL.pcg_param_status != 0 {
		level_set_text(
			LEVEL.pcg_param_status,
			level_pcg_parameters_status_text(defs, generator.parameters[:]),
		)
	}
	level_set_enabled(LEVEL.pcg_param_name_box, true)
	level_set_enabled(LEVEL.pcg_param_value_box, true)
	level_set_enabled(LEVEL.pcg_param_set, true)
	level_set_enabled(LEVEL.pcg_param_reset, len(generator.parameters) > 0)
	if LEVEL.pcg_attribute_status != 0 {
		preview_index := level_pcg_preview_find(generator.id)
		store: ^LEVEL_PCG_ATTRIBUTE_STORE
		preview: ^LEVEL_PCG_PREVIEW
		if preview_index >= 0 {
			preview = &LEVEL_PCG_STATE_VALUE.previews[preview_index]
			store = &preview.attribute_store
		}
		def_count := store != nil ? len(store.defs) : 0
		key := preview != nil ? preview.source_hash : u64(0)
		if store != nil {
			for def in store.defs {
				for c in def.name do key = level_pcg_hash_combine(key, u64(c))
				key = level_pcg_hash_combine(key, u64(def.type))
			}
		}
		key = level_pcg_hash_combine(key, u64(def_count))
		if LEVEL.pcg_attribute_generator != generator.id || LEVEL.pcg_attribute_key != key {
			LEVEL.pcg_attribute_generator = generator.id
			LEVEL.pcg_attribute_key = key
			items := make([]string, def_count + 1, context.temp_allocator)
			items[0] = "All attributes"
			if store != nil {
				for def, i in store.defs {
					items[i + 1] = fmt.tprintf("%s (%s)", def.name, level_pcg_attribute_type_name(def.type))
				}
			}
			level_set_combo_items(LEVEL.pcg_attribute_picker, items)
			selected := i32(0)
			if LEVEL.pcg_attribute_last > 0 && int(LEVEL.pcg_attribute_last) <= def_count {
				selected = LEVEL.pcg_attribute_last
			}
			level_set_selected(LEVEL.pcg_attribute_picker, selected)
			LEVEL.pcg_attribute_last = selected
		}
		selected := level_get_selected(LEVEL.pcg_attribute_picker)
		if selected != LEVEL.pcg_attribute_last {
			LEVEL.pcg_attribute_last = selected
		}
		if preview != nil && def_count > 0 {
			def_index := int(LEVEL.pcg_attribute_last) - 1
			if def_index >= def_count do def_index = -1
			level_set_text(
				LEVEL.pcg_attribute_status,
				level_pcg_attribute_store_inspector_text(store, preview.points, def_index),
			)
		} else {
			level_set_text(LEVEL.pcg_attribute_status, "Attributes: none")
		}
		level_set_enabled(LEVEL.pcg_attribute_picker, def_count > 0)
		level_set_enabled(LEVEL.pcg_attribute_status, def_count > 0)
	}
	if len(generator.assets) == 0 {
		level_set_text(LEVEL.pcg_asset_status, "Assets: none")
	} else {
		last := &generator.assets[len(generator.assets) - 1]
		tags_suffix := len(last.tags) > 0 ? fmt.tprintf(" [%s]", last.tags) : ""
		level_set_text(
			LEVEL.pcg_asset_status,
			fmt.tprintf("Assets: %d (%s)%s", len(generator.assets), filepath.base(last.source), tags_suffix),
		)
	}
	if len(generator.committed) == 0 {
		if len(generator.overrides) > 0 {
			level_set_text(
				LEVEL.pcg_committed_status,
				fmt.tprintf("Committed: none (%d override(s))", len(generator.overrides)),
			)
		} else {
			level_set_text(LEVEL.pcg_committed_status, "Committed: none")
		}
	} else {
		level_set_text(
			LEVEL.pcg_committed_status,
			fmt.tprintf(
				"Committed: %d entities (%d override(s))",
				len(generator.committed), len(generator.overrides),
			),
		)
	}
	points := 0
	output_suffix := ""
	if preview_index := level_pcg_preview_find(generator.id); preview_index >= 0 {
		preview := &LEVEL_PCG_STATE_VALUE.previews[preview_index]
		points = len(preview.points)
		if len(preview.output_type) > 0 {
			if preview.output_cap > 0 {
				output_suffix = fmt.tprintf(" [%s cap %d]", preview.output_type, preview.output_cap)
			} else {
				output_suffix = fmt.tprintf(" [%s]", preview.output_type)
			}
		}
	}
	label := len(generator.name) > 0 ? generator.name : fmt.tprintf("#%v", u64(generator.id))
	status := level_pcg_status_name(generator.last_status)
	shape_name := level_pcg_bounds_shape_name(generator.shape)
	if len(generator.status_message) > 0 {
		level_set_text(LEVEL.pcg_status, fmt.tprintf("PCG %s [%s]: %s (%d pts)%s - %s", label, shape_name, status, points, output_suffix, generator.status_message))
	} else {
		level_set_text(LEVEL.pcg_status, fmt.tprintf("PCG %s [%s]: %s (%d pts)%s", label, shape_name, status, points, output_suffix))
	}
	if LEVEL.pcg_ghost_status != 0 {
		if ghost_index := level_pcg_ghost_find(generator.id); ghost_index >= 0 {
			ghost := &LEVEL_PCG_STATE_VALUE.ghosts[ghost_index]
			text := level_pcg_ghost_stats_text(&ghost.stats)
			if ghost.stale do text = fmt.tprintf("%s (stale)", text)
			level_set_text(LEVEL.pcg_ghost_status, text)
		} else {
			level_set_text(LEVEL.pcg_ghost_status, "Ghost: none")
		}
	}

	// Dedicated bounds shape handle controls.
	level_set_enabled(LEVEL.pcg_handle_axis, true)
	level_set_enabled(LEVEL.pcg_handle_delta, true)
	level_set_enabled(LEVEL.pcg_handle_apply, true)
	if LEVEL.pcg_handle_status != 0 {
		level_set_text(
			LEVEL.pcg_handle_status,
			fmt.tprintf("Bounds handle: %s", level_pcg_bounds_handle_text(generator)),
		)
	}

	// Runtime evaluation policy and partitioned bake cell size.
	level_set_enabled(LEVEL.pcg_runtime_policy, true)
	level_set_enabled(LEVEL.pcg_partition_cell, true)
	runtime_policy := i32(generator.runtime_policy)
	if LEVEL.pcg_runtime_policy_generator != generator.id {
		LEVEL.pcg_runtime_policy_generator = generator.id
		LEVEL.pcg_runtime_policy_last = runtime_policy
		level_set_selected(LEVEL.pcg_runtime_policy, runtime_policy)
	} else {
		selected := level_get_selected(LEVEL.pcg_runtime_policy)
		if selected != LEVEL.pcg_runtime_policy_last && selected >= 0 &&
		   selected <= i32(LEVEL_PCG_RUNTIME_POLICY.Runtime_Opt_In) {
			LEVEL.pcg_runtime_policy_last = selected
			if LEVEL_PCG_RUNTIME_POLICY(selected) != generator.runtime_policy {
				before := level_pcg_generator_clone(generator, EXT.allocator)
				generator.runtime_policy = LEVEL_PCG_RUNTIME_POLICY(selected)
				level_touch_authoring()
				level_pcg_push_edit(before, generator, "Set PCG runtime policy")
				runtime_policy = selected
			}
		} else if selected != runtime_policy {
			LEVEL.pcg_runtime_policy_last = runtime_policy
			level_set_selected(LEVEL.pcg_runtime_policy, runtime_policy)
		}
	}
	if LEVEL.pcg_partition_cell != 0 {
		if LEVEL.pcg_partition_generator != generator.id {
			LEVEL.pcg_partition_generator = generator.id
			level_set_text(LEVEL.pcg_partition_cell, fmt.tprintf("%v", generator.partition_cell_size))
		} else if level_focused() != LEVEL.pcg_partition_cell {
			buf: [32]u8
			text := strings.trim_space(level_get_text(LEVEL.pcg_partition_cell, buf[:]))
			value: f32 = 0
			if len(text) > 0 {
				if parsed, parsed_ok := strconv.parse_f32(text); parsed_ok && parsed > 0 {
					value = parsed
				}
			}
			if abs(value - generator.partition_cell_size) > 1e-4 {
				before := level_pcg_generator_clone(generator, EXT.allocator)
				generator.partition_cell_size = value
				level_touch_authoring()
				level_pcg_push_edit(before, generator, "Set PCG partition cell size")
			}
			level_set_text(LEVEL.pcg_partition_cell, value > 0 ? fmt.tprintf("%v", value) : "0")
		}
	}

	// Manual override selection and transform/variant operations.
	override, override_index := level_pcg_generator_selected_override(generator)
	if LEVEL.pcg_override_status != 0 {
		if len(generator.overrides) == 0 {
			level_set_text(LEVEL.pcg_override_status, "Overrides: none")
		} else if override != nil {
			level_set_text(
				LEVEL.pcg_override_status,
				fmt.tprintf(
					"Overrides: %d | #%v pos %.2f,%.2f,%.2f scale %.2f,%.2f,%.2f%s",
					len(generator.overrides), u64(override.stable_id),
					override.position.x, override.position.y, override.position.z,
					override.scale.x, override.scale.y, override.scale.z,
					override.has_asset_slot ? fmt.tprintf(" slot %d", override.asset_slot) : "",
				),
			)
		} else {
			level_set_text(
				LEVEL.pcg_override_status,
				fmt.tprintf("Overrides: %d (select one)", len(generator.overrides)),
			)
		}
	}
	if LEVEL.pcg_override_picker != 0 {
		override_key := level_pcg_hash_combine(u64(generator.id), u64(len(generator.overrides)))
		for entry in generator.overrides {
			override_key = level_pcg_hash_combine(override_key, u64(entry.stable_id))
			override_key = level_pcg_hash_combine(override_key, u64(entry.stable_id >> 64))
		}
		if LEVEL.pcg_override_generator != generator.id || LEVEL.pcg_override_key != override_key {
			LEVEL.pcg_override_generator = generator.id
			LEVEL.pcg_override_key = override_key
			names := make([dynamic]string, 0, len(generator.overrides), context.temp_allocator)
			selected: i32 = -1
			for entry, i in generator.overrides {
				if entry.stable_id == LEVEL_PCG_STATE_VALUE.selected_override_id do selected = i32(i)
				append(&names, fmt.tprintf("Override #%v", u64(entry.stable_id)))
			}
			level_set_combo_items(LEVEL.pcg_override_picker, names[:])
			level_set_selected(LEVEL.pcg_override_picker, selected)
			LEVEL.pcg_override_picker_last = selected
		} else {
			selected := level_get_selected(LEVEL.pcg_override_picker)
			if selected != LEVEL.pcg_override_picker_last && selected >= 0 &&
			   int(selected) < len(generator.overrides) {
				LEVEL.pcg_override_picker_last = selected
				_ = level_pcg_override_select(generator.overrides[selected].stable_id)
			} else if selected != LEVEL.pcg_override_picker_last && selected < 0 {
				LEVEL.pcg_override_picker_last = selected
				_ = level_pcg_override_select(CoreEditor.LEVEL_OBJECT_ID_INVALID)
			}
		}
	}
	has_override := override_index >= 0
	level_set_enabled(LEVEL.pcg_override_picker, len(generator.overrides) > 0)
	level_set_enabled(LEVEL.pcg_override_move_box, has_override)
	level_set_enabled(LEVEL.pcg_override_move, has_override)
	level_set_enabled(LEVEL.pcg_override_rotate_box, has_override)
	level_set_enabled(LEVEL.pcg_override_rotate, has_override)
	level_set_enabled(LEVEL.pcg_override_scale_box, has_override)
	level_set_enabled(LEVEL.pcg_override_scale, has_override)
	level_set_enabled(LEVEL.pcg_override_variant_box, has_override)
	level_set_enabled(LEVEL.pcg_override_variant, has_override)
	level_set_enabled(LEVEL.pcg_override_delete, has_override)

	spline_id := level_pcg_generator_input_spline_id(generator)
	if spline_id == CoreEditor.LEVEL_OBJECT_ID_INVALID {
		level_set_text(LEVEL.pcg_spline_status, "Spline input: none")
	} else if level_spline_index_by_id(spline_id) < 0 {
		level_set_text(LEVEL.pcg_spline_status, fmt.tprintf("Spline input: missing #%v", u64(spline_id)))
	} else {
		level_set_text(LEVEL.pcg_spline_status, fmt.tprintf("Spline input: #%v", u64(spline_id)))
	}
}

@(private)
level_sync_prefab_fields :: proc() {
	f := &LEVEL.prefab_fields
	if f.pos_row == 0 do return
	level_prefab_selection_prune()
	index := level_prefab_instance_index_by_id(LEVEL.selected_prefab_id)
	if index < 0 {
		level_prefab_edit_finish()
		if f.visible do level_set_prefab_fields_visible(false)
		return
	}
	instance := &LEVEL_DOC_VALUE.prefabs[index]
	if !f.visible do level_set_prefab_fields_visible(true)

	focused := level_focused()
	if f.edit_active && (f.edit_id != instance.id || !level_prefab_field_focused(focused)) {
		level_prefab_edit_finish()
	}

	pos := instance.transform.position
	rot := [4]f32 {
		instance.transform.rotation.x, instance.transform.rotation.y,
		instance.transform.rotation.z, instance.transform.rotation.w,
	}
	scale := instance.transform.scale
	changed := false
	for i in 0 ..< 3 {
		if level_field_parse(f.pos[i], focused, &pos[i], 3) do changed = true
	}
	for i in 0 ..< 4 {
		if level_field_parse(f.rot[i], focused, &rot[i], 4) do changed = true
	}
	for i in 0 ..< 3 {
		if level_field_parse(f.scale[i], focused, &scale[i], 3) do changed = true
	}
	if !changed do return
	level_prefab_edit_begin(instance)
	next := instance.transform
	next.position = pos
	next.rotation = level_brush_quat_normalize(
		quaternion(x = rot[0], y = rot[1], z = rot[2], w = rot[3]),
	)
	for i in 0 ..< 3 do next.scale[i] = max(scale[i], 0.01)
	_ = level_prefab_instance_set_transform(instance, next, nil)
}

@(private)
level_prefab_override_release :: proc() {
	of := &LEVEL.prefab_override_fields
	if of.prefab_valid do prefab_destroy(&of.prefab)
	of.prefab = {}
	of.prefab_valid = false
	of.prefab_key = ~u64(0)
	of.node_last = -1
}

@(private)
level_prefab_override_source_key :: proc(instance: ^LEVEL_PREFAB_INSTANCE) -> u64 {
	if instance == nil do return 0
	key: u64 = 14695981039346656037
	key = key * 1099511628211 ~ u64(instance.id)
	for c in instance.source do key = (key ~ u64(c)) * 1099511628211
	return key
}

@(private)
level_prefab_override_load :: proc(instance: ^LEVEL_PREFAB_INSTANCE) -> bool {
	of := &LEVEL.prefab_override_fields
	key := level_prefab_override_source_key(instance)
	if of.prefab_valid && of.prefab_key == key do return true
	level_prefab_override_release()
	if instance == nil || len(instance.source) == 0 do return false
	path := level_prefab_source_resolve(instance.source, EXT.allocator)
	if len(path) == 0 do return false
	defer delete(path, EXT.allocator)
	prefab, loaded := prefab_load(path, EXT.allocator)
	if !loaded do return false
	of.prefab = prefab
	of.prefab_valid = true
	of.prefab_key = key
	of.node_last = -1
	if of.node_combo != 0 {
		names := make([dynamic]string, 0, len(prefab.nodes), context.temp_allocator)
		for node in prefab.nodes {
			append(&names, fmt.tprintf("%v: %s", u64(node.id), node.name))
		}
		level_set_combo_items(of.node_combo, names[:])
		level_set_selected(of.node_combo, len(names) > 0 ? 0 : -1)
	}
	return true
}

@(private)
level_prefab_override_populate :: proc(
	instance: ^LEVEL_PREFAB_INSTANCE,
	node: ^PREFAB_NODE,
) {
	of := &LEVEL.prefab_override_fields
	if instance == nil || node == nil do return
	name_text := ""
	asset_text := ""
	transform := node.has_transform ? node.transform : level_prefab_transform_identity()
	if index := level_prefab_instance_override_index(instance, node.id, .Name); index >= 0 {
		name_text = instance.overrides[index].name
	}
	if index := level_prefab_instance_override_index(instance, node.id, .Asset); index >= 0 {
		asset_text = instance.overrides[index].asset_source
	}
	if index := level_prefab_instance_override_index(instance, node.id, .Transform); index >= 0 {
		if instance.overrides[index].has_transform {
			transform = instance.overrides[index].transform
		}
	}
	bounds := node.has_bounds ? node.bounds : mth.AABB{}
	if index := level_prefab_instance_override_index(instance, node.id, .Bounds); index >= 0 {
		if instance.overrides[index].has_bounds {
			bounds = instance.overrides[index].bounds
		}
	}
	light := node.has_light ? node.light : Core.Map_DB_Light {
		kind      = .Point,
		color     = {1, 1, 1},
		intensity = 1,
		range     = 10,
	}
	if index := level_prefab_instance_override_index(instance, node.id, .Light); index >= 0 {
		if instance.overrides[index].has_light {
			light = instance.overrides[index].light
		}
	}
	level_set_text(of.name_box, name_text)
	level_set_text(of.asset_box, asset_text)
	for i in 0 ..< 3 {
		level_set_text(of.pos[i], fmt.tprintf("%.3g", transform.position[i]))
		level_set_text(of.scale[i], fmt.tprintf("%.3g", transform.scale[i]))
	}
	rot := [4]f32{transform.rotation.x, transform.rotation.y, transform.rotation.z, transform.rotation.w}
	for i in 0 ..< 4 {
		level_set_text(of.rot[i], fmt.tprintf("%.4g", rot[i]))
	}
	for i in 0 ..< 3 {
		level_set_text(of.bounds[i], fmt.tprintf("%.3g", bounds.min[i]))
		level_set_text(of.bounds[3 + i], fmt.tprintf("%.3g", bounds.max[i]))
	}
	level_set_selected(of.light_kind, i32(light.kind))
	for i in 0 ..< 3 do level_set_text(of.light_color[i], fmt.tprintf("%.3g", light.color[i]))
	level_set_text(of.light_intensity, fmt.tprintf("%.3g", light.intensity))
	level_set_text(of.light_range, fmt.tprintf("%.3g", light.range))
	level_set_text(of.light_inner, fmt.tprintf("%.3g", light.inner_cone))
	level_set_text(of.light_outer, fmt.tprintf("%.3g", light.outer_cone))
	level_set_checked(of.light_shadow, light.casts_shadow)
}

@(private)
level_prefab_override_selected_node :: proc(
	instance: ^LEVEL_PREFAB_INSTANCE,
) -> (node: ^PREFAB_NODE, node_index: int, ok: bool) {
	of := &LEVEL.prefab_override_fields
	if instance == nil || !of.prefab_valid || of.node_combo == 0 do return nil, -1, false
	node_index = int(level_get_selected(of.node_combo))
	if node_index < 0 || node_index >= len(of.prefab.nodes) do return nil, -1, false
	return &of.prefab.nodes[node_index], node_index, true
}

@(private)
level_prefab_override_enable_buttons :: proc(enabled: bool) {
	of := &LEVEL.prefab_override_fields
	for widget in ([6]u64{of.set_name, of.set_asset, of.set_transform, of.set_bounds, of.set_light, of.clear}) {
		if widget != 0 do level_set_enabled(widget, enabled)
	}
}

@(private)
level_sync_prefab_overrides :: proc(instance: ^LEVEL_PREFAB_INSTANCE) {
	of := &LEVEL.prefab_override_fields
	if of.status == 0 do return
	if instance == nil {
		level_prefab_override_release()
		level_set_text(of.status, "Overrides: select a prefab instance")
		level_prefab_override_enable_buttons(false)
		return
	}
	if !level_prefab_override_load(instance) || len(of.prefab.nodes) == 0 {
		level_set_text(of.status, "Overrides: prefab source unavailable")
		level_prefab_override_enable_buttons(false)
		return
	}
	node, node_index, ok := level_prefab_override_selected_node(instance)
	if !ok {
		level_set_text(of.status, fmt.tprintf("Overrides: %d", len(instance.overrides)))
		level_prefab_override_enable_buttons(false)
		return
	}
	if of.node_last != i32(node_index) {
		of.node_last = i32(node_index)
		level_prefab_override_populate(instance, node)
	}
	level_set_text(
		of.status,
		fmt.tprintf(
			"Overrides: %d (%d node(s)) on %s", len(instance.overrides), len(of.prefab.nodes),
			level_prefab_instance_label(instance, context.temp_allocator),
		),
	)
	level_prefab_override_enable_buttons(true)
}

@(private)
level_prefab_override_commit :: proc(instance: ^LEVEL_PREFAB_INSTANCE, label: string) -> bool {
	before := level_prefab_instance_clone(instance, EXT.allocator)
	if level_prefab_instance_rebuild(instance, nil) != .None {
		level_prefab_instance_free(&before, EXT.allocator)
		level_log(fmt.tprintf("prefab: %s failed to respawn the instance\n", label), reveal = true)
		return false
	}
	after := level_prefab_instance_clone(instance, EXT.allocator)
	_ = level_undo_push_prefab_edit(before, after, nil, label)
	level_touch_authoring()
	LEVEL.prefab_override_fields.node_last = -1
	return true
}

@(private)
level_prefab_override_name_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	index := level_prefab_instance_index_by_id(LEVEL.selected_prefab_id)
	if index < 0 do return
	instance := &LEVEL_DOC_VALUE.prefabs[index]
	node, _, ok := level_prefab_override_selected_node(instance)
	if !ok do return
	buf: [128]u8
	name := level_get_text(LEVEL.prefab_override_fields.name_box, buf[:])
	override := PREFAB_OVERRIDE{node_id = node.id, kind = .Name, name = name}
	if level_prefab_instance_set_override(instance, override, EXT.allocator) {
		_ = level_prefab_override_commit(instance, "Override prefab node name")
	}
}

@(private)
level_prefab_override_asset_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	index := level_prefab_instance_index_by_id(LEVEL.selected_prefab_id)
	if index < 0 do return
	instance := &LEVEL_DOC_VALUE.prefabs[index]
	node, _, ok := level_prefab_override_selected_node(instance)
	if !ok do return
	buf: [512]u8
	source := strings.trim_space(level_get_text(LEVEL.prefab_override_fields.asset_box, buf[:]))
	override := PREFAB_OVERRIDE{
		node_id = node.id,
		kind = .Asset,
		has_asset = true,
		asset_id = Core.ASSET_INVALID,
		asset_source = source,
	}
	if level_prefab_instance_set_override(instance, override, EXT.allocator) {
		_ = level_prefab_override_commit(instance, "Override prefab node asset")
	}
}

@(private)
level_prefab_override_transform_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	index := level_prefab_instance_index_by_id(LEVEL.selected_prefab_id)
	if index < 0 do return
	instance := &LEVEL_DOC_VALUE.prefabs[index]
	node, _, ok := level_prefab_override_selected_node(instance)
	if !ok do return
	of := &LEVEL.prefab_override_fields
	transform := level_prefab_transform_identity()
	for i in 0 ..< 3 {
		transform.position[i] = level_spline_field_f32(of.pos[i], transform.position[i])
		transform.scale[i] = level_spline_field_f32(of.scale[i], transform.scale[i])
	}
	rot := [4]f32 {
		level_spline_field_f32(of.rot[0], 0),
		level_spline_field_f32(of.rot[1], 0),
		level_spline_field_f32(of.rot[2], 0),
		level_spline_field_f32(of.rot[3], 1),
	}
	transform.rotation = level_brush_quat_normalize(
		quaternion(x = rot[0], y = rot[1], z = rot[2], w = rot[3]),
	)
	override := PREFAB_OVERRIDE{
		node_id = node.id,
		kind = .Transform,
		has_transform = true,
		transform = transform,
	}
	if level_prefab_instance_set_override(instance, override, EXT.allocator) {
		_ = level_prefab_override_commit(instance, "Override prefab node transform")
	}
}

@(private)
level_prefab_override_bounds_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	index := level_prefab_instance_index_by_id(LEVEL.selected_prefab_id)
	if index < 0 do return
	instance := &LEVEL_DOC_VALUE.prefabs[index]
	node, _, ok := level_prefab_override_selected_node(instance)
	if !ok do return
	of := &LEVEL.prefab_override_fields
	bounds := mth.AABB{}
	for i in 0 ..< 3 {
		bounds.min[i] = level_spline_field_f32(of.bounds[i], 0)
		bounds.max[i] = level_spline_field_f32(of.bounds[3 + i], 0)
		if bounds.min[i] > bounds.max[i] {
			lo := bounds.min[i]
			bounds.min[i] = bounds.max[i]
			bounds.max[i] = lo
		}
	}
	override := PREFAB_OVERRIDE{
		node_id    = node.id,
		kind       = .Bounds,
		has_bounds = true,
		bounds     = bounds,
	}
	if level_prefab_instance_set_override(instance, override, EXT.allocator) {
		_ = level_prefab_override_commit(instance, "Override prefab node bounds")
	}
}

@(private)
level_prefab_override_light_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	index := level_prefab_instance_index_by_id(LEVEL.selected_prefab_id)
	if index < 0 do return
	instance := &LEVEL_DOC_VALUE.prefabs[index]
	node, _, ok := level_prefab_override_selected_node(instance)
	if !ok do return
	of := &LEVEL.prefab_override_fields
	kind_index := int(level_get_selected(of.light_kind))
	if kind_index < 0 || kind_index > 3 do kind_index = 1
	light := Core.Map_DB_Light {
		kind      = Core.Map_DB_Light_Kind(kind_index),
		color     = {1, 1, 1},
		intensity = 1,
		range     = 10,
	}
	for i in 0 ..< 3 {
		light.color[i] = level_spline_field_f32(of.light_color[i], light.color[i])
	}
	light.intensity = max(level_spline_field_f32(of.light_intensity, light.intensity), 0)
	light.range = max(level_spline_field_f32(of.light_range, light.range), 0)
	light.inner_cone = max(level_spline_field_f32(of.light_inner, light.inner_cone), 0)
	light.outer_cone = max(level_spline_field_f32(of.light_outer, light.outer_cone), 0)
	light.casts_shadow = level_get_checked(of.light_shadow)
	override := PREFAB_OVERRIDE{
		node_id   = node.id,
		kind      = .Light,
		has_light = true,
		light     = light,
	}
	if level_prefab_instance_set_override(instance, override, EXT.allocator) {
		_ = level_prefab_override_commit(instance, "Override prefab node light")
	}
}

@(private)
level_prefab_override_clear_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	index := level_prefab_instance_index_by_id(LEVEL.selected_prefab_id)
	if index < 0 do return
	instance := &LEVEL_DOC_VALUE.prefabs[index]
	node, _, ok := level_prefab_override_selected_node(instance)
	if !ok do return
	changed := false
	for kind in ([5]PREFAB_OVERRIDE_KIND{.Name, .Asset, .Transform, .Bounds, .Light}) {
		if level_prefab_instance_clear_override(instance, node.id, kind, EXT.allocator) {
			changed = true
		}
	}
	if changed {
		_ = level_prefab_override_commit(instance, "Clear prefab node overrides")
	}
}

@(private)
level_prefab_track_cursor :: proc() {
	hit, _, ok := level_pick_terrain(&LEVEL_DOC_VALUE.terrain)
	if !ok do return
	LEVEL.prefab_place_point = hit
	LEVEL.prefab_place_have = true
}

@(private)
level_sync_prefab_status :: proc() {
	if LEVEL.prefab_status == 0 do return
	level_prefab_track_cursor()
	level_sync_prefab_fields()
	if LEVEL.prefab_author_status != 0 {
		if LEVEL.prefab_author_active {
			path := LEVEL.prefab_author_path
			if len(path) == 0 do path = "unsaved"
			level_set_text(
				LEVEL.prefab_author_status,
				fmt.tprintf(
					"Authoring: %s (%d nodes, %s)",
					LEVEL.prefab_author.name, len(LEVEL.prefab_author.nodes), path,
				),
			)
		} else {
			level_set_text(LEVEL.prefab_author_status, "Authoring: no draft")
		}
		level_set_enabled(LEVEL.prefab_author_save, LEVEL.prefab_author_active)
		level_set_enabled(LEVEL.prefab_author_unpack, LEVEL.prefab_author_active && level_doc_open())
	}

	index := level_prefab_instance_index_by_id(LEVEL.selected_prefab_id)
	has_selected := index >= 0
	level_set_enabled(LEVEL.prefab_delete, has_selected)
	if !has_selected {
		level_prefab_override_release()
		level_sync_prefab_overrides(nil)
		count := len(LEVEL_DOC_VALUE.prefabs)
		if count == 0 {
			level_set_text(LEVEL.prefab_status, "Prefabs: none")
		} else {
			level_set_text(
				LEVEL.prefab_status,
				fmt.tprintf("Prefabs: %d instance(s) (select a row in Scene Hierarchy)", count),
			)
		}
		return
	}
	instance := &LEVEL_DOC_VALUE.prefabs[index]
	label := level_prefab_instance_label(instance, context.temp_allocator)
	level_set_text(
		LEVEL.prefab_status,
		fmt.tprintf(
			"Prefabs: %s (%d entities, %s)",
			label, len(instance.entities), filepath.base(instance.source),
		),
	)
	level_sync_prefab_overrides(instance)
}

level_step :: proc "c" (user: rawptr, dt: f32) {
	context = runtime.default_context()
	_ = user
	_ = dt
	if !EXT.built do return


	// The document and the viewport preview follow the level even while the
	// panel is toggled off, so they refresh before the visibility gate.
	if level_doc_refresh() do level_modes_gate()
	shared_session_step()
	preview_active := level_preview_mode_active()
	if preview_active && !LEVEL.preview_mode_seen do level_clear_selection_for_preview()
	LEVEL.preview_mode_seen = preview_active
	if level_doc_version() != LEVEL.post_doc_version {
		level_load_post()
	}
	if level_doc_version() != LEVEL.atmo_doc_version {
		level_load_atmosphere()
	}
	if level_doc_version() != LEVEL.vfog_doc_version {
		level_load_volumetric_fog()
	}
	if level_doc_version() != LEVEL.clim_doc_version {
		level_load_climate()
	}
	if level_doc_version() != LEVEL.hdr_doc_version {
		level_load_environment_field()
	}
	// Undo re-adds a deleted Terrain node with the same entity index; restore the
	// retained layer before the sync loop so it is usable again this frame.
	level_terrain_tombstone_restore()
	// Terrain is a MapDB node: create it once a map is open and mirror the
	// node's transform onto each region's heightfield before anything reads it.
	for i in 0 ..< level_terrain_region_count() {
		region := level_terrain_region_at(i)
		if region == nil do continue
		level_terrain_entity_ensure(region)
		level_terrain_entity_sync(region)
	}
	// A delete through the generic entity path vanished the node; drop the layer
	// here, after every region had a chance to observe the removal.
	level_terrain_apply_deletions()
	// Poll a background tiled generation and install it when it finishes. Runs even
	// while the panel is hidden so a build always completes.
	level_terrain_generation_step()
	level_layer_entity_sync_step()
	level_hierarchy_step()
	level_brush_viewport_step()
	level_brush_handle_step()
	level_geometry_marquee_step()
	level_geometry_operator_step()
	level_sync_brush_gizmo()
	level_graph_step()
	level_material_graph_step()
	level_material_file_step()
	level_pcg_graph_step()
	level_script_graph_step()
	level_splat_step()
	level_viewport_controls_step()
	level_section_scroll_step()
	level_sculpt_step()
	level_portal_step()
	level_sync_overlay()
	level_decals_sync()

	visible := level_visible()
	if visible != LEVEL.visible {
		LEVEL.visible = visible
		// Another surface may have moved the post chain or the project file while
		// this panel was hidden; re-read instead of pushing a stale copy.
		if visible {
			level_load_project_fields()
			level_load_post()
			level_load_atmosphere()
			level_load_climate()
			level_load_volumetric_fog()
			LEVEL.scope_loaded = false
			LEVEL.optics_post_loaded = false
			level_refresh_chunk_info()
		}
	}
	if !visible do return

	if version := level_doc_version(); version != LEVEL.chunk_info_version {
		LEVEL.chunk_info_version = version
		level_refresh_chunk_info()
	}

	level_sync_content_width()
	level_sync_panel_width(LEVEL.pcg_scroll, LEVEL.pcg_column, &LEVEL.pcg_last_content_w)
	level_sync_panel_width(LEVEL.sculpt_scroll, LEVEL.sculpt_column, &LEVEL.sculpt_last_content_w)
	level_sync_panel_width(LEVEL.portal_scroll, LEVEL.portal_column, &LEVEL.portal_last_content_w)
	level_sync_panel_width(LEVEL.uv_scroll, LEVEL.uv_column, &LEVEL.uv_last_content_w)
	level_sync_panel_width(LEVEL.socket_scroll, LEVEL.socket_column, &LEVEL.socket_last_content_w)
	level_sync_hdr()
	level_sync_post()
	level_sync_atmosphere()
	level_sync_climate()
	level_sync_volumetric_fog()
	level_sync_optics()
	level_sync_gfx()
	level_sync_terrain_size()
	level_sync_terrain_fields()
	level_sync_terrain_regions()
	level_sync_terrain_pages()
	level_sync_terrain_collider()
	level_sync_layer_status()
	level_brush_elements_sync()
	level_sync_brush_fields()
	level_sync_brush_faces()
	level_uv_editor_sync()
	level_uv_editor_step()
	level_sync_socket_fields()
	level_sync_spline_status()
	level_sync_spline_fields()
	level_sync_pcg_status()
	level_sync_prefab_status()
	level_layers_sync()
	level_sync_sculpt()
	level_sync_splat_status()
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
	if w == nil || (w.get_visible == nil && w.get_shown == nil) do return true
	pages := [?]u64 {
		EXT.panel, EXT.panel_pcg, LEVEL.sculpt_page, LEVEL.portal_page,
		LEVEL.uv_page, LEVEL.socket_page,
	}
	has_page := false
	for panel in pages {
		if panel == 0 do continue
		has_page = true
		if level_widget_shown(panel) do return true
	}
	return !has_page
}

// level_sync_content_width pins the content column to the scroll viewport. A
// manual width wins over the column's text-derived minimum so long notes
// ellipsise inside the dock cell.
@(private)
level_sync_content_width :: proc() {
	level_sync_panel_width(LEVEL.scroll, LEVEL.column, &LEVEL.last_content_w)
}

@(private)
level_sync_panel_width :: proc(scroll, column: u64, last_w: ^f32) {
	if scroll == 0 || column == 0 do return
	if rect, ok := level_rect(scroll); ok {
		width := rect[2] - 16
		if width > 40 && abs(width - last_w^) > 1 {
			level_set_manual_size(column, width, 0)
			last_w^ = width
		}
	}
}


@(private)
level_sync_layer_status :: proc() {
	// While generating, the progress poll owns the terrain status line.
	if level_terrain_generation_active() do return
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
			text := "Primitives: none"
			if count > 0 do text = fmt.tprintf("Primitives: %d", count)
			level_set_text(LEVEL.geometry_status, text)
		}
	}
}

@(private)
level_brush_gizmo_release :: proc() {
	ep := EXT.ep
	if LEVEL.brush_gizmo_published && ep != nil && ep.clear_gizmo_object != nil {
		ep.clear_gizmo_object(ep.instance)
	}
	LEVEL.brush_gizmo_published = false
	LEVEL.brush_gizmo_dragging = false
	LEVEL.brush_gizmo_elem_active = false
	LEVEL.brush_gizmo_local_delta = {}
	clear(&LEVEL.brush_gizmo_vertices)
	clear(&LEVEL.brush_gizmo_edges)
	clear(&LEVEL.brush_gizmo_faces)
	clear(&LEVEL.brush_gizmo_face_normals)
	for &state in LEVEL.brush_gizmo_start_states {
		level_brush_state_free(&state, EXT.allocator)
	}
	clear(&LEVEL.brush_gizmo_start_states)
}

@(private)
level_brush_gizmo_pose :: proc() -> (pivot: [3]f32, rotation: quaternion128, ok: bool) {
	if LEVEL.brush_select_mode == .Vertex || LEVEL.brush_select_mode == .Edge ||
	   LEVEL.brush_select_mode == .Face {
		brush, has_brush := level_brush_edit_single_brush()
		if !has_brush do return {}, {}, false
		center, centroid_ok := level_brush_elements_centroid_world(brush)
		if !centroid_ok do return {}, {}, false
		return center, level_brush_quat_normalize(brush.rotation), true
	}
	count := 0
	sum: [3]f32
	rotation = quaternion(w = 1, x = 0, y = 0, z = 0)
	for id in LEVEL.selected_brush_ids {
		index := level_brush_index_by_id(id)
		if index < 0 do continue
		brush := &LEVEL_DOC_VALUE.surface.brushes[index]
		for axis in 0 ..< 3 do sum[axis] += brush.position[axis]
		if count == 0 do rotation = brush.rotation
		count += 1
	}
	if count == 0 do return {}, rotation, false
	for axis in 0 ..< 3 do pivot[axis] = sum[axis] / f32(count)
	if count != 1 do rotation = quaternion(w = 1, x = 0, y = 0, z = 0)
	return pivot, level_brush_quat_normalize(rotation), true
}

@(private)
level_brush_gizmo_begin :: proc "c" (user: rawptr) {
	context = runtime.default_context()
	_ = user
	LEVEL.brush_gizmo_dragging = true
	LEVEL.brush_gizmo_elem_active = false
	LEVEL.brush_gizmo_local_delta = {}
	clear(&LEVEL.brush_gizmo_vertices)
	clear(&LEVEL.brush_gizmo_edges)
	clear(&LEVEL.brush_gizmo_faces)
	clear(&LEVEL.brush_gizmo_face_normals)
	for &state in LEVEL.brush_gizmo_start_states {
		level_brush_state_free(&state, EXT.allocator)
	}
	clear(&LEVEL.brush_gizmo_start_states)
	LEVEL.brush_gizmo_start_pivot = LEVEL.brush_gizmo_pivot
	LEVEL.brush_gizmo_start_rotation = LEVEL.brush_gizmo_rotation
	LEVEL.brush_gizmo_start_scale = LEVEL.brush_gizmo_scale
	for axis in 0 ..< 3 {
		if abs(LEVEL.brush_gizmo_start_scale[axis]) <= 1e-4 {
			LEVEL.brush_gizmo_start_scale[axis] = 1
		}
	}
	for id in LEVEL.selected_brush_ids {
		index := level_brush_index_by_id(id)
		if index < 0 do continue
		append(
			&LEVEL.brush_gizmo_start_states,
			level_brush_state_capture(&LEVEL_DOC_VALUE.surface.brushes[index], EXT.allocator),
		)
	}
	mode := LEVEL.brush_select_mode
	if (mode == .Vertex || mode == .Edge || mode == .Face) && len(LEVEL.selected_brush_ids) == 1 {
		index := level_brush_index_by_id(LEVEL.selected_brush_ids[0])
		if index >= 0 {
			brush := &LEVEL_DOC_VALUE.surface.brushes[index]
			if level_brush_kind_is_editable(brush.kind) {
				LEVEL.brush_gizmo_elem_active = true
				LEVEL.brush_gizmo_elem_mode = mode
				LEVEL.brush_gizmo_brush_id = brush.id
				if mode == .Vertex {
					for v in LEVEL.brush_elem_vertices do append(&LEVEL.brush_gizmo_vertices, v)
				} else if mode == .Edge {
					for e in LEVEL.brush_elem_edges do append(&LEVEL.brush_gizmo_edges, e)
				} else {
					for id in LEVEL.brush_elem_faces {
						face_index := level_brush_face_index_by_id(brush, id)
						if face_index < 0 do continue
						plane, plane_ok := level_brush_face_world_plane(brush, brush.faces[face_index])
						if !plane_ok do continue
						append(&LEVEL.brush_gizmo_faces, id)
						append(&LEVEL.brush_gizmo_face_normals, plane.normal)
					}
				}
			}
		}
	}
}

@(private)
level_brush_gizmo_update :: proc "c" (user: rawptr, state: ^CoreUI.UI_Gizmo3D_State) {
	context = runtime.default_context()
	_ = user
	if state == nil || len(LEVEL.brush_gizmo_start_states) == 0 do return

	start_pivot := LEVEL.brush_gizmo_start_pivot
	delta: [3]f32
	for axis in 0 ..< 3 do delta[axis] = state.position[axis] - start_pivot[axis]

	if LEVEL.brush_gizmo_elem_active {
		index := level_brush_index_by_id(LEVEL.brush_gizmo_brush_id)
		if index < 0 do return
		start: ^LEVEL_BRUSH_STATE
		for &candidate in LEVEL.brush_gizmo_start_states {
			if candidate.id == LEVEL.brush_gizmo_brush_id {
				start = &candidate
				break
			}
		}
		if start == nil do return
		brush := &LEVEL_DOC_VALUE.surface.brushes[index]
		level_brush_state_apply(brush, start^, EXT.allocator)
		local_delta := brush_quat_inverse_rotate(start.rotation, delta)
		LEVEL.brush_gizmo_local_delta = local_delta
		moved := false
		switch LEVEL.brush_gizmo_elem_mode {
		case .Vertex:
			_, moved = level_brush_vertices_translate(
				brush, LEVEL.brush_gizmo_vertices[:], local_delta, EXT.allocator,
			)
		case .Edge:
			_, moved = level_brush_edges_translate(
				brush, LEVEL.brush_gizmo_edges[:], local_delta, EXT.allocator,
			)
		case .Face:
			if len(LEVEL.brush_gizmo_faces) > 0 {
				offsets := make([dynamic]f32, 0, len(LEVEL.brush_gizmo_faces), EXT.allocator)
				defer delete(offsets)
				for normal in LEVEL.brush_gizmo_face_normals {
					append(&offsets, brush_dot3(delta, normal))
				}
				_, moved = level_brush_faces_push_offsets(
					brush, LEVEL.brush_gizmo_faces[:], offsets[:], EXT.allocator,
				)
			}
		case .Object, .Pivot:
		}
		if moved do level_touch_authoring()
		return
	}

	rotation := level_brush_quat_normalize(
		mth.quat_mul(state.rotation, mth.quat_conjugate(LEVEL.brush_gizmo_start_rotation)),
	)
	scale := [3]f32{1, 1, 1}
	for axis in 0 ..< 3 {
		base := LEVEL.brush_gizmo_start_scale[axis]
		if abs(base) <= 1e-4 do base = 1
		factor := state.scale[axis] / base
		if !(factor > 0) || factor != factor do factor = 1
		if abs(factor - 1) < 1e-6 do factor = 1
		scale[axis] = factor
	}

	changed := false
	for start in LEVEL.brush_gizmo_start_states {
		index := level_brush_index_by_id(start.id)
		if index < 0 do continue
		level_brush_transform_apply(
			&LEVEL_DOC_VALUE.surface.brushes[index], start,
			start_pivot, delta, rotation, scale, EXT.allocator,
		)
		changed = true
	}
	if changed do level_touch_authoring()
}

@(private)
level_brush_gizmo_end :: proc "c" (user: rawptr) {
	context = runtime.default_context()
	_ = user
	elem_active := LEVEL.brush_gizmo_elem_active
	elem_brush_id := LEVEL.brush_gizmo_brush_id
	elem_delta := LEVEL.brush_gizmo_local_delta
	LEVEL.brush_gizmo_dragging = false
	LEVEL.brush_gizmo_elem_active = false
	LEVEL.brush_gizmo_local_delta = {}
	clear(&LEVEL.brush_gizmo_vertices)
	clear(&LEVEL.brush_gizmo_edges)
	clear(&LEVEL.brush_gizmo_faces)
	clear(&LEVEL.brush_gizmo_face_normals)
	if len(LEVEL.brush_gizmo_start_states) == 0 do return

	existing := 0
	for state in LEVEL.brush_gizmo_start_states {
		if level_brush_index_by_id(state.id) >= 0 do existing += 1
	}
	if existing == 0 {
		for &state in LEVEL.brush_gizmo_start_states do level_brush_state_free(&state, EXT.allocator)
		clear(&LEVEL.brush_gizmo_start_states)
		return
	}

	before := make([]LEVEL_BRUSH_STATE, existing, EXT.allocator)
	after := make([]LEVEL_BRUSH_STATE, existing, EXT.allocator)
	changed := false
	filled := 0
	for &state in LEVEL.brush_gizmo_start_states {
		index := level_brush_index_by_id(state.id)
		if index < 0 {
			level_brush_state_free(&state, EXT.allocator)
			continue
		}
		before[filled] = state
		state.planes = nil
		state.texture = ""
		state.faces = nil
		state.face_vertices = nil
		after[filled] = level_brush_state_capture(&LEVEL_DOC_VALUE.surface.brushes[index], EXT.allocator)
		if !level_brush_state_equal(before[filled], after[filled]) do changed = true
		filled += 1
	}
	clear(&LEVEL.brush_gizmo_start_states)

	if !changed {
		for i in 0 ..< filled {
			level_brush_state_free(&before[i], EXT.allocator)
			level_brush_state_free(&after[i], EXT.allocator)
		}
		delete(before, EXT.allocator)
		delete(after, EXT.allocator)
		return
	}
	if elem_active {
		index := level_brush_index_by_id(elem_brush_id)
		if index >= 0 {
			for i in 0 ..< filled {
				if before[i].id != elem_brush_id do continue
				level_brush_elements_remap(
					&LEVEL_DOC_VALUE.surface.brushes[index], &before[i], elem_delta,
				)
				break
			}
		}
	}
	_ = level_undo_push_brush_group(before, after)
}

@(private)
level_spline_gizmo_release :: proc() {
	ep := EXT.ep
	if LEVEL.spline_gizmo_published && ep != nil && ep.clear_gizmo_object != nil {
		ep.clear_gizmo_object(ep.instance)
	}
	LEVEL.spline_gizmo_published = false
	LEVEL.spline_gizmo_dragging = false
	LEVEL.spline_gizmo_point_index = -1
	clear(&LEVEL.spline_gizmo_point_indices)
	if LEVEL.spline_gizmo_before_valid {
		level_spline_free(&LEVEL.spline_gizmo_before, EXT.allocator)
		LEVEL.spline_gizmo_before = {}
		LEVEL.spline_gizmo_before_valid = false
	}
	if LEVEL.spline_gizmo_network {
		level_spline_free_list(LEVEL.spline_gizmo_before_all, EXT.allocator)
		level_spline_branch_free_list(LEVEL.spline_gizmo_before_branches, EXT.allocator)
		LEVEL.spline_gizmo_before_all = nil
		LEVEL.spline_gizmo_before_branches = nil
		LEVEL.spline_gizmo_network = false
	}
}

@(private)
level_spline_gizmo_pose :: proc() -> (pivot: [3]f32, rotation: quaternion128, ok: bool) {
	rotation = quaternion(w = 1, x = 0, y = 0, z = 0)
	index := level_spline_index_by_id(LEVEL.selected_spline_id)
	if index < 0 do return {}, rotation, false
	spline := &LEVEL_DOC_VALUE.splines[index]
	if len(spline.points) == 0 do return {}, rotation, false
	if LEVEL.selected_spline_point >= 0 {
		sum: [3]f32
		count := 0
		for point, point_index in spline.points {
			if !level_spline_point_selected(point_index) do continue
			world := level_spline_point_world(spline, point)
			for axis in 0 ..< 3 do sum[axis] += world[axis]
			count += 1
		}
		if count > 0 {
			for axis in 0 ..< 3 do pivot[axis] = sum[axis] / f32(count)
			return pivot, rotation, true
		}
	}
	sum: [3]f32
	for point in spline.points {
		world := level_spline_point_world(spline, point)
		for axis in 0 ..< 3 do sum[axis] += world[axis]
	}
	for axis in 0 ..< 3 do pivot[axis] = sum[axis] / f32(len(spline.points))
	return pivot, rotation, true
}

@(private)
level_spline_gizmo_begin :: proc "c" (user: rawptr) {
	context = runtime.default_context()
	_ = user
	LEVEL.spline_gizmo_dragging = true
	LEVEL.spline_gizmo_start_pivot = LEVEL.spline_gizmo_pivot
	LEVEL.spline_gizmo_start_rotation = LEVEL.spline_gizmo_rotation
	LEVEL.spline_gizmo_start_scale = LEVEL.spline_gizmo_scale
	for axis in 0 ..< 3 {
		if abs(LEVEL.spline_gizmo_start_scale[axis]) <= 1e-4 {
			LEVEL.spline_gizmo_start_scale[axis] = 1
		}
	}
	if LEVEL.spline_gizmo_before_valid {
		level_spline_free(&LEVEL.spline_gizmo_before, EXT.allocator)
		LEVEL.spline_gizmo_before = {}
		LEVEL.spline_gizmo_before_valid = false
	}
	if LEVEL.spline_gizmo_network {
		level_spline_free_list(LEVEL.spline_gizmo_before_all, EXT.allocator)
		level_spline_branch_free_list(LEVEL.spline_gizmo_before_branches, EXT.allocator)
		LEVEL.spline_gizmo_before_all = nil
		LEVEL.spline_gizmo_before_branches = nil
		LEVEL.spline_gizmo_network = false
	}
	LEVEL.spline_gizmo_point_index = -1
	level_spline_gizmo_points_ensure()
	clear(&LEVEL.spline_gizmo_point_indices)
	index := level_spline_index_by_id(LEVEL.selected_spline_id)
	if index >= 0 {
		spline := &LEVEL_DOC_VALUE.splines[index]
		if LEVEL.selected_spline_point >= 0 {
			for _, point_index in spline.points {
				if level_spline_point_selected(point_index) {
					append(&LEVEL.spline_gizmo_point_indices, point_index)
				}
			}
			if len(LEVEL.spline_gizmo_point_indices) == 0 {
				LEVEL.spline_gizmo_point_index = LEVEL.selected_spline_point
			}
		}
		LEVEL.spline_gizmo_before = level_spline_clone(spline, EXT.allocator)
		LEVEL.spline_gizmo_before_valid = true
		LEVEL.spline_gizmo_network = len(LEVEL_DOC_VALUE.spline_branches) > 0
		if LEVEL.spline_gizmo_network {
			LEVEL.spline_gizmo_before_all = level_spline_clone_list(
				LEVEL_DOC_VALUE.splines[:], EXT.allocator,
			)
			LEVEL.spline_gizmo_before_branches = level_spline_branch_clone_list(
				LEVEL_DOC_VALUE.spline_branches[:], EXT.allocator,
			)
		}
	}
}

@(private)
level_gizmo_translate_only :: proc(rotation: quaternion128, scale: [3]f32) -> bool {
	q := level_brush_quat_normalize(rotation)
	if abs(abs(q.w) - 1) > 1e-4 do return false
	for axis in 0 ..< 3 {
		if abs(scale[axis] - 1) > 1e-4 do return false
	}
	return true
}

@(private)
level_spline_gizmo_update :: proc "c" (user: rawptr, state: ^CoreUI.UI_Gizmo3D_State) {
	context = runtime.default_context()
	_ = user
	if state == nil || !LEVEL.spline_gizmo_before_valid do return
	index := level_spline_index_by_id(LEVEL.spline_gizmo_before.id)
	if index < 0 do return
	spline := &LEVEL_DOC_VALUE.splines[index]

	start_pivot := LEVEL.spline_gizmo_start_pivot
	delta: [3]f32
	for axis in 0 ..< 3 do delta[axis] = state.position[axis] - start_pivot[axis]
	rotation := level_brush_quat_normalize(
		mth.quat_mul(state.rotation, mth.quat_conjugate(LEVEL.spline_gizmo_start_rotation)),
	)
	scale := [3]f32{1, 1, 1}
	for axis in 0 ..< 3 {
		base := LEVEL.spline_gizmo_start_scale[axis]
		if abs(base) <= 1e-4 do base = 1
		factor := state.scale[axis] / base
		if !(factor > 0) || factor != factor do factor = 1
		if abs(factor - 1) < 1e-6 do factor = 1
		scale[axis] = factor
	}

	level_spline_transform_apply(
		spline, LEVEL.spline_gizmo_before, start_pivot, delta, rotation, scale,
		LEVEL.spline_gizmo_point_index, LEVEL.spline_gizmo_point_indices[:],
	)

	if LEVEL.spline_gizmo_network {
		all := LEVEL.spline_gizmo_point_index < 0 &&
		       len(LEVEL.spline_gizmo_point_indices) == 0
		_ = level_spline_branch_propagate(
			LEVEL_DOC_VALUE.splines[:], LEVEL_DOC_VALUE.spline_branches[:],
			spline.id, LEVEL.spline_gizmo_point_index,
			LEVEL.spline_gizmo_point_indices[:], all,
		)
	}
}

@(private)
level_spline_gizmo_end :: proc "c" (user: rawptr) {
	context = runtime.default_context()
	_ = user
	LEVEL.spline_gizmo_dragging = false
	if !LEVEL.spline_gizmo_before_valid do return
	before := LEVEL.spline_gizmo_before
	LEVEL.spline_gizmo_before = {}
	LEVEL.spline_gizmo_before_valid = false
	network := LEVEL.spline_gizmo_network
	before_all := LEVEL.spline_gizmo_before_all
	before_branches := LEVEL.spline_gizmo_before_branches
	LEVEL.spline_gizmo_network = false
	LEVEL.spline_gizmo_before_all = nil
	LEVEL.spline_gizmo_before_branches = nil
	LEVEL.spline_gizmo_point_index = -1
	clear(&LEVEL.spline_gizmo_point_indices)
	if network {
		after_all := level_spline_clone_list(LEVEL_DOC_VALUE.splines[:], EXT.allocator)
		after_branches := level_spline_branch_clone_list(LEVEL_DOC_VALUE.spline_branches[:], EXT.allocator)
		level_spline_free(&before, EXT.allocator)
		if level_spline_lists_equal(before_all, after_all) &&
		   level_spline_branch_lists_equal(before_branches, after_branches) {
			level_spline_free_list(before_all, EXT.allocator)
			level_spline_free_list(after_all, EXT.allocator)
			level_spline_branch_free_list(before_branches, EXT.allocator)
			level_spline_branch_free_list(after_branches, EXT.allocator)
			return
		}
		_ = level_undo_push_spline_snapshot(
			before_all, after_all, before_branches, after_branches, "Transform spline",
		)
		return
	}
	index := level_spline_index_by_id(before.id)
	if index < 0 {
		level_spline_free(&before, EXT.allocator)
		return
	}
	after := level_spline_clone(&LEVEL_DOC_VALUE.splines[index], EXT.allocator)
	if level_spline_state_equal(before, after) {
		level_spline_free(&before, EXT.allocator)
		level_spline_free(&after, EXT.allocator)
		return
	}
	_ = level_undo_push_spline_edit(before, after, "Transform spline")
}

@(private)
level_pcg_gizmo_release :: proc() {
	ep := EXT.ep
	if LEVEL.pcg_gizmo_published && ep != nil && ep.clear_gizmo_object != nil {
		ep.clear_gizmo_object(ep.instance)
	}
	LEVEL.pcg_gizmo_published = false
	LEVEL.pcg_gizmo_dragging = false
	for &generator in LEVEL.pcg_gizmo_start_generators {
		level_pcg_generator_free(&generator, EXT.allocator)
	}
	clear(&LEVEL.pcg_gizmo_start_generators)
}

@(private)
level_pcg_gizmo_pose :: proc() -> (pivot: [3]f32, rotation: quaternion128, ok: bool) {
	rotation = quaternion(w = 1, x = 0, y = 0, z = 0)
	lo := [3]f32{1e30, 1e30, 1e30}
	hi := [3]f32{-1e30, -1e30, -1e30}
	for id in LEVEL.selected_generator_ids {
		index := level_pcg_generator_index_by_id(id)
		if index < 0 do continue
		generator := &LEVEL_DOC_VALUE.generators[index]
		if level_pcg_bounds_uses_transform(generator) do level_pcg_generator_sync_bounds(generator)
		if !generator.have_bounds do continue
		world := level_pcg_bounds_world_aabb(generator)
		if !level_pcg_bounds_local_valid(world) do continue
		for axis in 0 ..< 3 {
			lo[axis] = min(lo[axis], world.min[axis])
			hi[axis] = max(hi[axis], world.max[axis])
		}
		ok = true
	}
	if !ok do return {}, rotation, false
	pivot = {
		(lo[0] + hi[0]) * 0.5,
		(lo[1] + hi[1]) * 0.5,
		(lo[2] + hi[2]) * 0.5,
	}
	return pivot, rotation, true
}

@(private)
level_pcg_gizmo_begin :: proc "c" (user: rawptr) {
	context = runtime.default_context()
	_ = user
	LEVEL.pcg_gizmo_dragging = true
	for id in LEVEL.selected_generator_ids do level_pcg_ghost_set_dragging(id, true)
	LEVEL.pcg_gizmo_start_pivot = LEVEL.pcg_gizmo_pivot
	LEVEL.pcg_gizmo_start_rotation = LEVEL.pcg_gizmo_rotation
	LEVEL.pcg_gizmo_start_scale = LEVEL.pcg_gizmo_scale
	for axis in 0 ..< 3 {
		if abs(LEVEL.pcg_gizmo_start_scale[axis]) <= 1e-4 {
			LEVEL.pcg_gizmo_start_scale[axis] = 1
		}
	}
	for &generator in LEVEL.pcg_gizmo_start_generators {
		level_pcg_generator_free(&generator, EXT.allocator)
	}
	clear(&LEVEL.pcg_gizmo_start_generators)
	for id in LEVEL.selected_generator_ids {
		index := level_pcg_generator_index_by_id(id)
		if index < 0 do continue
		append(
			&LEVEL.pcg_gizmo_start_generators,
			level_pcg_generator_clone(&LEVEL_DOC_VALUE.generators[index], EXT.allocator),
		)
	}
}

@(private)
level_pcg_gizmo_update :: proc "c" (user: rawptr, state: ^CoreUI.UI_Gizmo3D_State) {
	context = runtime.default_context()
	_ = user
	if state == nil || len(LEVEL.pcg_gizmo_start_generators) == 0 do return

	start_pivot := LEVEL.pcg_gizmo_start_pivot
	delta: [3]f32
	for axis in 0 ..< 3 do delta[axis] = state.position[axis] - start_pivot[axis]
	rotation := level_brush_quat_normalize(
		mth.quat_mul(state.rotation, mth.quat_conjugate(LEVEL.pcg_gizmo_start_rotation)),
	)
	scale := [3]f32{1, 1, 1}
	for axis in 0 ..< 3 {
		base := LEVEL.pcg_gizmo_start_scale[axis]
		if abs(base) <= 1e-4 do base = 1
		factor := state.scale[axis] / base
		if !(factor > 0) || factor != factor do factor = 1
		if abs(factor - 1) < 1e-6 do factor = 1
		scale[axis] = factor
	}

	changed := false
	for &start in LEVEL.pcg_gizmo_start_generators {
		index := level_pcg_generator_index_by_id(start.id)
		if index < 0 do continue
		generator := &LEVEL_DOC_VALUE.generators[index]
		if !start.have_bounds && !level_pcg_bounds_uses_transform(&start) do continue
		// Transform a fresh copy every frame so repeated updates never compound.
		work: LEVEL_PCG_GENERATOR = start
		if !level_pcg_bounds_gizmo_update(
			&work, start_pivot, delta, rotation, scale,
		) {
			continue
		}
		old_transform := generator.transform
		old_bounds := generator.bounds
		// Copy the transformed state onto the live record (keeping strings/arrays
		// owned by the document).
		generator.shape = work.shape
		generator.local_bounds = work.local_bounds
		generator.shape_params = work.shape_params
		generator.transform = work.transform
		generator.bounds = work.bounds
		generator.have_bounds = work.have_bounds
		// Carry manual overrides with the bounds transform so their points stay
		// attached to the same authored bounds while it moves/rotates/scales.
		if level_pcg_bounds_uses_transform(generator) {
			_ = level_pcg_bounds_rebase_overrides(generator, old_transform, generator.transform)
		} else if len(generator.overrides) > 0 && !level_pcg_bounds_equal(old_bounds, generator.bounds) {
			offset := [3]f32 {
				generator.bounds.min.x - old_bounds.min.x,
				generator.bounds.min.y - old_bounds.min.y,
				generator.bounds.min.z - old_bounds.min.z,
			}
			for &override in generator.overrides do override.position += offset
		}
		generator.have_bounds = true
		changed = true
	}
	if changed {
		level_touch_authoring()
		for id in LEVEL.selected_generator_ids do level_pcg_ghost_mark_dirty(id)
	}
}

@(private)
level_pcg_gizmo_end :: proc "c" (user: rawptr) {
	context = runtime.default_context()
	_ = user
	LEVEL.pcg_gizmo_dragging = false
	for id in LEVEL.selected_generator_ids do level_pcg_ghost_set_dragging(id, false)
	if len(LEVEL.pcg_gizmo_start_generators) == 0 do return

	before := make([dynamic]LEVEL_PCG_GENERATOR, 0, len(LEVEL.pcg_gizmo_start_generators), EXT.allocator)
	after := make([dynamic]LEVEL_PCG_GENERATOR, 0, len(LEVEL.pcg_gizmo_start_generators), EXT.allocator)
	for i in 0 ..< len(LEVEL.pcg_gizmo_start_generators) {
		start := &LEVEL.pcg_gizmo_start_generators[i]
		index := level_pcg_generator_index_by_id(start.id)
		if index < 0 {
			level_pcg_generator_free(start, EXT.allocator)
			continue
		}
		current := &LEVEL_DOC_VALUE.generators[index]
		if start.have_bounds == current.have_bounds &&
		   level_pcg_bounds_record_equal(start, current) {
			level_pcg_generator_free(start, EXT.allocator)
			continue
		}
		append(&before, start^)
		start^ = {}
		append(&after, level_pcg_generator_clone(current, EXT.allocator))
	}
	clear(&LEVEL.pcg_gizmo_start_generators)
	if len(before) == 0 {
		delete(before)
		delete(after)
		return
	}
	before_slice := make([]LEVEL_PCG_GENERATOR, len(before), EXT.allocator)
	copy(before_slice, before[:])
	delete(before)
	after_slice := make([]LEVEL_PCG_GENERATOR, len(after), EXT.allocator)
	copy(after_slice, after[:])
	delete(after)
	_ = level_undo_push_pcg_group(before_slice, after_slice, "Transform PCG bounds")
	for id in LEVEL.selected_generator_ids {
		_ = level_pcg_evaluate_generator(id, true)
	}
}

@(private)
level_publish_gizmo :: proc(
	state: CoreUI.UI_Gizmo3D_State,
	begin: CoreEditor.Editor_Gizmo_Object_Begin,
	update: CoreEditor.Editor_Gizmo_Object_Update,
	end: CoreEditor.Editor_Gizmo_Object_End,
	begin_pane: CoreEditor.Editor_Gizmo_Object_Begin_Pane,
	update_pane: CoreEditor.Editor_Gizmo_Object_Update_Pane,
	end_pane: CoreEditor.Editor_Gizmo_Object_End_Pane,
) -> bool {
	ep := EXT.ep
	if ep == nil do return false
	local := state
	if ep.api_version >= 28 && ep.set_gizmo_object_pane != nil {
		return ep.set_gizmo_object_pane(
			ep.instance, &local, rawptr(&EXT), begin_pane, update_pane, end_pane,
		)
	}
	if ep.set_gizmo_object == nil do return false
	return ep.set_gizmo_object(ep.instance, &local, rawptr(&EXT), begin, update, end)
}

@(private)
level_prefab_gizmo_begin_pane :: proc "c" (user: rawptr, pane: u32) {
	_ = pane
	level_prefab_gizmo_begin(user)
}

@(private)
level_prefab_gizmo_update_pane :: proc "c" (
	user: rawptr,
	pane: u32,
	state: ^CoreUI.UI_Gizmo3D_State,
) {
	_ = pane
	level_prefab_gizmo_update(user, state)
}

@(private)
level_prefab_gizmo_end_pane :: proc "c" (user: rawptr, pane: u32) {
	_ = pane
	level_prefab_gizmo_end(user)
}

@(private)
level_spline_gizmo_begin_pane :: proc "c" (user: rawptr, pane: u32) {
	_ = pane
	level_spline_gizmo_begin(user)
}

@(private)
level_spline_gizmo_update_pane :: proc "c" (
	user: rawptr,
	pane: u32,
	state: ^CoreUI.UI_Gizmo3D_State,
) {
	_ = pane
	level_spline_gizmo_update(user, state)
}

@(private)
level_spline_gizmo_end_pane :: proc "c" (user: rawptr, pane: u32) {
	_ = pane
	level_spline_gizmo_end(user)
}

@(private)
level_brush_gizmo_begin_pane :: proc "c" (user: rawptr, pane: u32) {
	_ = pane
	level_brush_gizmo_begin(user)
}

@(private)
level_brush_gizmo_update_pane :: proc "c" (
	user: rawptr,
	pane: u32,
	state: ^CoreUI.UI_Gizmo3D_State,
) {
	_ = pane
	level_brush_gizmo_update(user, state)
}

@(private)
level_brush_gizmo_end_pane :: proc "c" (user: rawptr, pane: u32) {
	_ = pane
	level_brush_gizmo_end(user)
}

level_sync_pcg_gizmo :: proc() {
	level_pcg_selection_prune()
	ep := EXT.ep
	if ep == nil do return
	if len(LEVEL.selected_generator_ids) == 0 {
		if LEVEL.pcg_gizmo_published || LEVEL.pcg_gizmo_dragging {
			level_pcg_gizmo_release()
		}
		level_sync_socket_gizmo()
		return
	}
	if ep.set_gizmo_object == nil || LEVEL.pcg_gizmo_dragging do return
	level_socket_gizmo_release()
	pivot, rotation, ok := level_pcg_gizmo_pose()
	if !ok {
		if LEVEL.pcg_gizmo_published || LEVEL.pcg_gizmo_dragging {
			level_pcg_gizmo_release()
		}
		return
	}
	state := CoreUI.UI_Gizmo3D_State {
		position = pivot,
		rotation = rotation,
		scale    = {1, 1, 1},
	}
	if !ep.set_gizmo_object(
		ep.instance, &state, rawptr(&EXT),
		level_pcg_gizmo_begin, level_pcg_gizmo_update, level_pcg_gizmo_end,
	) {
		return
	}
	LEVEL.pcg_gizmo_published = true
	LEVEL.pcg_gizmo_pivot = pivot
	LEVEL.pcg_gizmo_rotation = rotation
	LEVEL.pcg_gizmo_scale = {1, 1, 1}
}

@(private)
level_sync_prefab_gizmo :: proc() {
	level_prefab_selection_prune()
	ep := EXT.ep
	if ep == nil do return
	index := level_prefab_instance_index_by_id(LEVEL.selected_prefab_id)
	if index < 0 {
		if LEVEL.prefab_gizmo_published || LEVEL.prefab_gizmo_dragging {
			level_prefab_gizmo_release()
		}
		level_sync_pcg_gizmo()
		return
	}
	if LEVEL.pcg_gizmo_published || LEVEL.pcg_gizmo_dragging {
		level_pcg_gizmo_release()
	}
	level_socket_gizmo_release()
	if LEVEL.prefab_gizmo_dragging do return
	instance := &LEVEL_DOC_VALUE.prefabs[index]
	pivot := instance.transform.position
	rotation := level_brush_quat_normalize(instance.transform.rotation)
	state := CoreUI.UI_Gizmo3D_State {
		position = pivot,
		rotation = rotation,
		scale    = {1, 1, 1},
	}
	if !level_publish_gizmo(
		state,
		level_prefab_gizmo_begin, level_prefab_gizmo_update, level_prefab_gizmo_end,
		level_prefab_gizmo_begin_pane, level_prefab_gizmo_update_pane, level_prefab_gizmo_end_pane,
	) {
		return
	}
	LEVEL.prefab_gizmo_published = true
	LEVEL.prefab_gizmo_pivot = pivot
	LEVEL.prefab_gizmo_rotation = rotation
	LEVEL.prefab_gizmo_scale = {1, 1, 1}
}

@(private)
level_sync_spline_gizmo :: proc() {
	ep := EXT.ep
	if ep == nil do return
	if LEVEL.selected_spline_id == CoreEditor.LEVEL_OBJECT_ID_INVALID {
		if LEVEL.spline_gizmo_published || LEVEL.spline_gizmo_dragging {
			level_spline_gizmo_release()
		}
		level_sync_prefab_gizmo()
		return
	}
	if LEVEL.prefab_gizmo_published || LEVEL.prefab_gizmo_dragging {
		level_prefab_gizmo_release()
	}
	if LEVEL.pcg_gizmo_published || LEVEL.pcg_gizmo_dragging {
		level_pcg_gizmo_release()
	}
	level_socket_gizmo_release()
	if LEVEL.spline_gizmo_dragging do return
	pivot, rotation, ok := level_spline_gizmo_pose()
	if !ok {
		if LEVEL.spline_gizmo_published || LEVEL.spline_gizmo_dragging {
			level_spline_gizmo_release()
		}
		return
	}
	state := CoreUI.UI_Gizmo3D_State {
		position = pivot,
		rotation = rotation,
		scale    = {1, 1, 1},
	}
	if !level_publish_gizmo(
		state,
		level_spline_gizmo_begin, level_spline_gizmo_update, level_spline_gizmo_end,
		level_spline_gizmo_begin_pane, level_spline_gizmo_update_pane, level_spline_gizmo_end_pane,
	) {
		return
	}
	LEVEL.spline_gizmo_published = true
	LEVEL.spline_gizmo_pivot = pivot
	LEVEL.spline_gizmo_rotation = rotation
	LEVEL.spline_gizmo_scale = {1, 1, 1}
}

@(private)
level_sync_brush_gizmo :: proc() {
	level_brush_selection_prune()
	level_spline_selection_prune()
	level_pcg_selection_prune()
	level_socket_selection_prune()
	ep := EXT.ep
	if ep == nil do return
	if !level_viewport_shown() {
		if LEVEL.brush_gizmo_published || LEVEL.brush_gizmo_dragging do level_brush_gizmo_release()
		if LEVEL.spline_gizmo_published || LEVEL.spline_gizmo_dragging do level_spline_gizmo_release()
		if LEVEL.prefab_gizmo_published || LEVEL.prefab_gizmo_dragging do level_prefab_gizmo_release()
		if LEVEL.pcg_gizmo_published || LEVEL.pcg_gizmo_dragging do level_pcg_gizmo_release()
		level_socket_gizmo_release()
		return
	}

	// One gizmo at a time: an entity selection wins over authoring objects, and
	// brush selection wins over spline selection.
	if ep.selected_entity != nil {
		entity: u32
		if ep.selected_entity(ep.instance, &entity) {
			level_brush_selection_clear()
			level_spline_selection_clear()
			level_pcg_selection_clear()
			if LEVEL.brush_gizmo_published || LEVEL.brush_gizmo_dragging {
				level_brush_gizmo_release()
			}
			if LEVEL.spline_gizmo_published || LEVEL.spline_gizmo_dragging {
				level_spline_gizmo_release()
			}
			if LEVEL.prefab_gizmo_published || LEVEL.prefab_gizmo_dragging {
				level_prefab_gizmo_release()
			}
			if LEVEL.pcg_gizmo_published || LEVEL.pcg_gizmo_dragging {
				level_pcg_gizmo_release()
			}
			level_socket_gizmo_release()
			return
		}
	}

	if len(LEVEL.selected_brush_ids) == 0 {
		if LEVEL.brush_gizmo_published || LEVEL.brush_gizmo_dragging {
			level_brush_gizmo_release()
		}
		level_sync_spline_gizmo()
		return
	}
	if LEVEL.spline_gizmo_published || LEVEL.spline_gizmo_dragging {
		level_spline_gizmo_release()
	}
	if LEVEL.prefab_gizmo_published || LEVEL.prefab_gizmo_dragging {
		level_prefab_gizmo_release()
	}
	if LEVEL.pcg_gizmo_published || LEVEL.pcg_gizmo_dragging {
		level_pcg_gizmo_release()
	}
	level_socket_gizmo_release()
	if LEVEL.brush_gizmo_dragging do return

	pivot, rotation, ok := level_brush_gizmo_pose()
	if !ok {
		if LEVEL.brush_gizmo_published || LEVEL.brush_gizmo_dragging {
			level_brush_gizmo_release()
		}
		return
	}
	state := CoreUI.UI_Gizmo3D_State {
		position = pivot,
		rotation = rotation,
		scale    = {1, 1, 1},
	}
	if !level_publish_gizmo(
		state,
		level_brush_gizmo_begin, level_brush_gizmo_update, level_brush_gizmo_end,
		level_brush_gizmo_begin_pane, level_brush_gizmo_update_pane, level_brush_gizmo_end_pane,
	) {
		return
	}
	LEVEL.brush_gizmo_published = true
	LEVEL.brush_gizmo_pivot = pivot
	LEVEL.brush_gizmo_rotation = rotation
	LEVEL.brush_gizmo_scale = {1, 1, 1}
}

@(private)
level_sync_spline_status :: proc() {
	if LEVEL.spline_status == 0 do return
	level_spline_selection_prune()
	index := level_spline_index_by_id(LEVEL.selected_spline_id)
	has_spline := index >= 0
	point_count := level_spline_point_selection_count()
	has_point := point_count > 0
	split_ok := false
	if has_spline {
		spline := &LEVEL_DOC_VALUE.splines[index]
		if point_count == 1 && !spline.closed {
			point_index := LEVEL.selected_spline_point
			split_ok = point_index > 0 && point_index < len(spline.points) - 1
		}
	}
	if LEVEL.spline_add != 0 do level_set_enabled(LEVEL.spline_add, true)
	for widget in ([5]u64{
		LEVEL.spline_add_point,
		LEVEL.spline_close,
		LEVEL.spline_reverse,
		LEVEL.spline_duplicate,
		LEVEL.spline_delete,
	}) {
		if widget != 0 do level_set_enabled(widget, has_spline)
	}
	if LEVEL.spline_split != 0 do level_set_enabled(LEVEL.spline_split, split_ok)
	if LEVEL.spline_join != 0 {
		level_set_enabled(LEVEL.spline_join, has_spline && len(LEVEL_DOC_VALUE.splines) > 1)
	}
	branch_ok := has_spline && point_count == 1
	for widget in ([4]u64{
		LEVEL.spline_branch_add,
		LEVEL.spline_branch_connect,
		LEVEL.spline_branch_disconnect,
		LEVEL.spline_branch_sync,
	}) {
		if widget != 0 do level_set_enabled(widget, branch_ok)
	}
	if LEVEL.spline_branch_status != 0 {
		branch_count := len(LEVEL_DOC_VALUE.spline_branches)
		if branch_count == 0 {
			level_set_text(LEVEL.spline_branch_status, "Branches: none")
		} else if branch_ok {
			links := level_spline_branch_incident_count(
				LEVEL_DOC_VALUE.spline_branches[:],
				LEVEL_DOC_VALUE.splines[index].id,
				LEVEL.selected_spline_point,
			)
			level_set_text(
				LEVEL.spline_branch_status,
				fmt.tprintf("Branches: %d (selected point: %d link(s))", branch_count, links),
			)
		} else {
			level_set_text(
				LEVEL.spline_branch_status,
				fmt.tprintf("Branches: %d (select one spline point)", branch_count),
			)
		}
	}
	if LEVEL.spline_delete_point != 0 do level_set_enabled(LEVEL.spline_delete_point, has_point)
	if LEVEL.spline_snap != 0 do level_set_enabled(LEVEL.spline_snap, has_point)
	if LEVEL.spline_snap_mesh != 0 do level_set_enabled(LEVEL.spline_snap_mesh, has_point)
	if LEVEL.spline_apply_terrain != 0 {
		terrain := &LEVEL_DOC_VALUE.terrain
		can_apply := has_spline && terrain.cells > 0 && terrain.heights != nil &&
			!terrain.source_tiled
		level_set_enabled(LEVEL.spline_apply_terrain, can_apply)
		if LEVEL.spline_paint_splat != 0 {
			can_splat := can_apply && terrain.splat.texels != nil &&
				terrain.splat.width > 0 && terrain.splat.height > 0
			level_set_enabled(LEVEL.spline_paint_splat, can_splat)
			if LEVEL.spline_clear_splat != 0 do level_set_enabled(LEVEL.spline_clear_splat, can_splat)
		}
	}

	if !has_spline {
		count := len(LEVEL_DOC_VALUE.splines)
		if count == 0 {
			level_set_text(LEVEL.spline_status, "Splines: none")
		} else {
			level_set_text(LEVEL.spline_status, fmt.tprintf("Splines: %d (select a row in Scene Hierarchy)", count))
		}
		return
	}
	spline := &LEVEL_DOC_VALUE.splines[index]
	if point_count > 1 {
		level_set_text(
			LEVEL.spline_status,
			fmt.tprintf("Spline #%v: %d points selected", u64(spline.id), point_count),
		)
		return
	}
	if point_count == 1 {
		point_index := LEVEL.selected_spline_point
		if point_index >= 0 && point_index < len(spline.points) {
			point := spline.points[point_index]
			level_set_text(
				LEVEL.spline_status,
				fmt.tprintf(
					"Spline #%v: point %d/%d at (%.2f, %.2f, %.2f)",
					u64(spline.id), point_index + 1, len(spline.points),
					point.position.x, point.position.y, point.position.z,
				),
			)
			return
		}
	}
	closed := spline.closed ? "closed" : "open"
	space := spline.space == .Local ? "local" : "world"
	level_set_text(
		LEVEL.spline_status,
		fmt.tprintf("Spline #%v: %d point(s), %s, %s", u64(spline.id), len(spline.points), closed, space),
	)
}

@(private)
level_sync_spline_fields :: proc() {
	f := &LEVEL.spline_fields
	if f.pos_row == 0 do return
	level_spline_selection_prune()
	index := level_spline_index_by_id(LEVEL.selected_spline_id)
	has_spline := index >= 0
	transform_visible := has_spline
	point_visible := false
	if has_spline {
		count := level_spline_point_selection_count()
		point_visible = count == 1 && LEVEL.selected_spline_point >= 0 &&
			LEVEL.selected_spline_point < len(LEVEL_DOC_VALUE.splines[index].points)
	}
	if f.transform_visible != transform_visible {
		level_set_spline_transform_visible(transform_visible)
	}
	if f.visible != point_visible do level_set_spline_fields_visible(point_visible)
	if !has_spline {
		level_spline_edit_finish()
		return
	}

	spline := &LEVEL_DOC_VALUE.splines[index]
	focused := level_focused()
	focused_group := -2
	if focused != 0 {
		if level_spline_transform_field_focused(focused) {
			focused_group = -1
		} else if point_visible && level_spline_point_field_focused(focused) {
			focused_group = LEVEL.selected_spline_point
		}
	}
	if f.edit_active && (f.edit_spline_id != spline.id ||
	   f.edit_point_index != focused_group) {
		level_spline_edit_finish()
	}

	sync_point := point_visible ? LEVEL.selected_spline_point : -1
	selection_changed := f.sync_spline_id != spline.id || f.sync_point_index != sync_point
	if selection_changed {
		f.sync_spline_id = spline.id
		f.sync_point_index = sync_point
		f.space_last = i32(spline.space)
		level_set_selected(f.space_combo, f.space_last)
		if point_visible {
			f.mode_last = i32(spline.points[sync_point].tangent_mode)
			level_set_selected(f.mode_combo, f.mode_last)
		}
	} else {
		space_index := level_get_selected(f.space_combo)
		if space_index != f.space_last {
			f.space_last = space_index
			if space_index >= 0 && space_index <= i32(LEVEL_SPLINE_SPACE.Local) {
				next_space := LEVEL_SPLINE_SPACE(space_index)
				if next_space != spline.space {
					level_spline_edit_begin(spline, -1)
					spline.space = next_space
					level_touch_authoring()
				}
			}
		} else if focused != f.space_combo && space_index != i32(spline.space) {
			f.space_last = i32(spline.space)
			level_set_selected(f.space_combo, f.space_last)
		}
	}

	origin := spline.position
	rot := [4]f32{spline.rotation.x, spline.rotation.y, spline.rotation.z, spline.rotation.w}
	transform_changed := false
	for i in 0 ..< 3 {
		if level_field_parse(f.origin[i], focused, &origin[i], 3) do transform_changed = true
	}
	for i in 0 ..< 4 {
		if level_field_parse(f.rot[i], focused, &rot[i], 4) do transform_changed = true
	}
	if transform_changed {
		level_spline_edit_begin(spline, -1)
		spline.position = origin
		spline.rotation = level_brush_quat_normalize(
			quaternion(x = rot[0], y = rot[1], z = rot[2], w = rot[3]),
		)
		if len(LEVEL_DOC_VALUE.spline_branches) > 0 {
			_ = level_spline_branch_propagate(
				LEVEL_DOC_VALUE.splines[:], LEVEL_DOC_VALUE.spline_branches[:],
				spline.id, -1, nil, true,
			)
		}
		level_touch_authoring()
	}

	if focused == f.parent_box {
		buf: [32]u8
		text := level_get_text(f.parent_box, buf[:])
		parent_value := CoreEditor.LEVEL_OBJECT_ID_INVALID
		text_valid := len(text) == 0
		if !text_valid {
			if parsed, ok := strconv.parse_u64(text); ok {
				parent_value = CoreEditor.Level_Object_ID(parsed)
				text_valid = true
			}
		}
		if text_valid && parent_value != spline.parent {
			level_spline_edit_begin(spline, -1)
			spline.parent = parent_value
			level_touch_authoring()
		}
	} else {
		buf: [32]u8
		expected_buf: [32]u8
		expected := ""
		if spline.parent != CoreEditor.LEVEL_OBJECT_ID_INVALID {
			expected = fmt.bprintf(expected_buf[:], "%v", u64(spline.parent))
		}
		if level_get_text(f.parent_box, buf[:]) != expected {
			level_set_text(f.parent_box, expected)
		}
	}

	if focused == f.label_box {
		buf: [128]u8
		text := level_get_text(f.label_box, buf[:])
		if text != spline.label {
			level_spline_edit_begin(spline, -1)
			level_string_own(&spline.label, text, EXT.allocator)
			level_touch_authoring()
		}
	} else {
		buf: [128]u8
		if level_get_text(f.label_box, buf[:]) != spline.label {
			level_set_text(f.label_box, spline.label)
		}
	}

	if focused == f.tags_box {
		buf: [256]u8
		text := level_get_text(f.tags_box, buf[:])
		if text != spline.tags {
			level_spline_edit_begin(spline, -1)
			level_string_own(&spline.tags, text, EXT.allocator)
			level_touch_authoring()
		}
	} else {
		buf: [256]u8
		if level_get_text(f.tags_box, buf[:]) != spline.tags {
			level_set_text(f.tags_box, spline.tags)
		}
	}

	if !point_visible do return
	point_index := LEVEL.selected_spline_point
	if point_index < 0 || point_index >= len(spline.points) do return
	point := &spline.points[point_index]
	if !selection_changed {
		mode_index := level_get_selected(f.mode_combo)
		if mode_index != f.mode_last {
			f.mode_last = mode_index
			if mode_index >= 0 && mode_index <= i32(LEVEL_SPLINE_TANGENT_MODE.Mirrored) {
				level_spline_edit_begin(spline, point_index)
				point = &spline.points[point_index]
				point.tangent_mode = LEVEL_SPLINE_TANGENT_MODE(mode_index)
				level_spline_point_enforce_mode(point)
				level_touch_authoring()
			}
		} else if focused != f.mode_combo && mode_index != i32(point.tangent_mode) {
			f.mode_last = i32(point.tangent_mode)
			level_set_selected(f.mode_combo, f.mode_last)
		}
	}

	position := point.position
	in_tangent := point.in_tangent
	out_tangent := point.out_tangent
	width := point.width
	roll := point.roll
	position_changed := false
	in_changed := false
	out_changed := false
	for i in 0 ..< 3 {
		if level_field_parse(f.pos[i], focused, &position[i], 3) do position_changed = true
		if level_field_parse(f.in_tangent[i], focused, &in_tangent[i], 3) do in_changed = true
		if level_field_parse(f.out_tangent[i], focused, &out_tangent[i], 3) do out_changed = true
	}
	width_changed := level_field_parse(f.width_box, focused, &width, 3)
	roll_changed := level_field_parse(f.roll_box, focused, &roll, 3)
	if !position_changed && !in_changed && !out_changed && !width_changed && !roll_changed {
		return
	}

	level_spline_edit_begin(spline, point_index)
	point = &spline.points[point_index]
	if position_changed do point.position = position
	if in_changed do level_spline_point_set_in_tangent(point, in_tangent)
	if out_changed do level_spline_point_set_out_tangent(point, out_tangent)
	if width_changed do point.width = max(width, 0.001)
	if roll_changed do point.roll = roll
	if position_changed && len(LEVEL_DOC_VALUE.spline_branches) > 0 {
		_ = level_spline_branch_propagate(
			LEVEL_DOC_VALUE.splines[:], LEVEL_DOC_VALUE.spline_branches[:],
			spline.id, point_index, nil, false,
		)
	}
	level_touch_authoring()
}

// level_sync_brush_fields edits the selected brush's default material key. It
// shares the brush field focus session so edits coalesce into one undo command.
@(private)
level_sync_brush_fields :: proc() {
	f := &LEVEL.brush_fields
	if f.texture_box == 0 do return
	level_brush_selection_prune()
	single := len(LEVEL.selected_brush_ids) == 1
	index := -1
	if single do index = level_brush_index_by_id(LEVEL.selected_brush_ids[0])
	if index < 0 do single = false
	if f.visible != single do level_set_brush_fields_visible(single)
	if !single {
		level_brush_edit_finish()
		return
	}
	brush := &LEVEL_DOC_VALUE.surface.brushes[index]
	focused := level_focused()
	if f.edit_active && (f.edit_id != brush.id || !level_brush_field_focused(focused)) {
		level_brush_edit_finish()
	}
	if focused == f.texture_box {
		buf: [256]u8
		text := level_get_text(f.texture_box, buf[:])
		if text != brush.texture {
			level_brush_edit_begin(brush)
			level_string_own(&brush.texture, text, EXT.allocator)
			level_touch_authoring()
		}
	} else {
		buf: [256]u8
		if level_get_text(f.texture_box, buf[:]) != brush.texture {
			level_set_text(f.texture_box, brush.texture)
		}
	}

	source_visible := brush.kind == .Custom_Mesh
	if f.source_visible != source_visible {
		f.source_visible = source_visible
		level_set_visible(f.source_label, f.visible && source_visible)
		level_set_visible(f.source_box, f.visible && source_visible)
		level_set_visible(f.source_browse, f.visible && source_visible)
	}
	if source_visible {
		if focused == f.source_box {
			buf: [256]u8
			text := strings.trim_space(level_get_text(f.source_box, buf[:]))
			if text != brush.source {
				level_brush_edit_begin(brush)
				level_string_own(&brush.source, text, EXT.allocator)
				level_touch_authoring()
			}
		} else {
			buf: [256]u8
			if level_get_text(f.source_box, buf[:]) != brush.source {
				level_set_text(f.source_box, brush.source)
			}
		}
	}
}

@(private)
level_brush_face_signature :: proc(brush: ^LEVEL_BRUSH) -> u64 {
	sig := u64(14695981039346656037)
	mix :: proc(hash: u64, value: u64) -> u64 {
		return (hash ~ value) * 1099511628211
	}
	sig = mix(sig, u64(brush.id))
	sig = mix(sig, u64(len(brush.faces)))
	for face in brush.faces {
		sig = mix(sig, u64(face.id))
		for c in face.material do sig = mix(sig, u64(c))
		sig = mix(sig, 0xFF)
	}
	return sig
}

// level_sync_brush_faces edits the selected face's material and planar UV data
// for the single selected brush. It shares the brush field focus session so edits
// coalesce into one undo command.
@(private)
level_sync_brush_faces :: proc() {
	ff := &LEVEL.brush_face_fields
	if ff.face_combo == 0 do return
	level_brush_selection_prune()
	single := len(LEVEL.selected_brush_ids) == 1
	index := -1
	if single do index = level_brush_index_by_id(LEVEL.selected_brush_ids[0])
	if index < 0 do single = false
	brush: ^LEVEL_BRUSH
	if single do brush = &LEVEL_DOC_VALUE.surface.brushes[index]
	edit := &LEVEL.brush_edit_fields
	if single && brush != nil {
		if edit.brush_id != brush.id {
			edit.brush_id = brush.id
			edit.vertex_last = -1
			edit.edge_last = -1
			edit.edge_second_last = -1
		} else if level_brush_kind_is_editable(brush.kind) {
			topology, topo_error := level_brush_local_topology(brush, context.temp_allocator)
			defer if topo_error == .None do level_brush_topology_free(&topology)
			if topo_error == .None {
				if int(edit.vertex_last) >= len(topology.vertices) do edit.vertex_last = -1
				if int(edit.edge_last) >= len(topology.edges) do edit.edge_last = -1
				if int(edit.edge_second_last) >= len(topology.edges) do edit.edge_second_last = -1
			}
		}
	} else {
		edit.brush_id = CoreEditor.LEVEL_OBJECT_ID_INVALID
		edit.vertex_last = -1
		edit.edge_last = -1
		edit.edge_second_last = -1
	}
	has_faces := single && len(brush.faces) > 0
	if ff.visible != has_faces do level_set_brush_face_fields_visible(has_faces)
	if !has_faces {
		ff.face_brush_id = CoreEditor.LEVEL_OBJECT_ID_INVALID
		ff.face_id = 0
		ff.face_sig = ~u64(0)
		ff.face_last = -1
		ff.material_last = -1
		ff.material_sig = ~u64(0)
		return
	}
	if ff.face_brush_id != brush.id {
		ff.face_brush_id = brush.id
		ff.face_id = 0
		ff.face_sig = ~u64(0)
		ff.face_last = -1
		ff.material_last = -1
		ff.material_sig = ~u64(0)
	}

	sig := level_brush_face_signature(brush)
	if sig != ff.face_sig {
		names := make([dynamic]string, 0, len(brush.faces), context.temp_allocator)
		for face, i in brush.faces {
			if len(face.material) > 0 {
				append(&names, fmt.tprintf("Face %d (%s)", i + 1, face.material))
			} else {
				append(&names, fmt.tprintf("Face %d", i + 1))
			}
		}
		level_set_combo_items(ff.face_combo, names[:])
		ff.face_sig = sig
	}
	face_index := level_brush_face_index_by_id(brush, ff.face_id)
	selected := level_get_selected(ff.face_combo)
	if selected != ff.face_last {
		if selected >= 0 && int(selected) < len(brush.faces) {
			face_index = int(selected)
			ff.face_id = brush.faces[face_index].id
			LEVEL.brush_elem_brush_id = brush.id
			clear(&LEVEL.brush_elem_faces)
			level_brush_elements_add_face(ff.face_id)
		} else if ff.face_last >= 0 {
			level_set_selected(ff.face_combo, ff.face_last)
		}
	}
	if face_index < 0 {
		face_index = 0
		ff.face_id = brush.faces[0].id
	}
	ff.face_last = i32(face_index)
	if level_get_selected(ff.face_combo) != ff.face_last {
		level_set_selected(ff.face_combo, ff.face_last)
	}
	face := &brush.faces[face_index]
	focused := level_focused()

	material_changed := false
	material_buf: [256]u8
	material_text := ""
	if focused == ff.material_box {
		material_text = level_get_text(ff.material_box, material_buf[:])
		if material_text != face.material do material_changed = true
	} else {
		if level_get_text(ff.material_box, material_buf[:]) != face.material {
			level_set_text(ff.material_box, face.material)
		}
	}

	if ff.material_combo != 0 {
		if !LEVEL.material_palette_loaded do level_material_palette_refresh()
		names, material_index, material_sig := level_brush_material_items(face.material)
		if material_sig != ff.material_sig {
			ff.material_sig = material_sig
			level_set_combo_items(ff.material_combo, names[:])
			level_set_selected(ff.material_combo, material_index)
			ff.material_last = material_index
		} else {
			combo_selected := level_get_selected(ff.material_combo)
			if combo_selected != ff.material_last {
				if combo_selected >= 0 && int(combo_selected) < len(names) {
					ff.material_last = combo_selected
					material_text = combo_selected == 0 ? "" : names[int(combo_selected)]
					if material_text != face.material do material_changed = true
				} else {
					level_set_selected(ff.material_combo, material_index)
					ff.material_last = material_index
				}
			} else if combo_selected != material_index {
				level_set_selected(ff.material_combo, material_index)
				ff.material_last = material_index
			}
		}
	}

	uv_u := face.uv_u
	uv_v := face.uv_v
	uv_scale := face.uv_scale
	uv_offset := face.uv_offset
	uv_rotation := face.uv_rotation
	changed := false
	for i in 0 ..< 3 {
		if level_field_parse(ff.uv_u[i], focused, &uv_u[i], 3) do changed = true
		if level_field_parse(ff.uv_v[i], focused, &uv_v[i], 3) do changed = true
	}
	for i in 0 ..< 2 {
		if level_field_parse(ff.uv_scale[i], focused, &uv_scale[i], 3) do changed = true
		if level_field_parse(ff.uv_offset[i], focused, &uv_offset[i], 3) do changed = true
	}
	if level_field_parse(ff.uv_rot_box, focused, &uv_rotation, 3) do changed = true

	if !changed && !material_changed do return
	level_brush_edit_begin(brush)
	selected_indices := make([dynamic]int, 0, len(LEVEL.brush_elem_faces) + 1, EXT.allocator)
	defer delete(selected_indices)
	for id in LEVEL.brush_elem_faces {
		index := level_brush_face_index_by_id(brush, id)
		if index < 0 do continue
		seen := false
		for existing in selected_indices {
			if existing == index do seen = true
		}
		if !seen do append(&selected_indices, index)
	}
	if len(selected_indices) == 0 do append(&selected_indices, face_index)
	for index in selected_indices {
		target := &brush.faces[index]
		if material_changed do level_string_own(&target.material, material_text, EXT.allocator)
		if changed {
			target.uv_u = uv_u
			target.uv_v = uv_v
			target.uv_scale = uv_scale
			target.uv_offset = uv_offset
			target.uv_rotation = uv_rotation
		}
	}
	level_touch_authoring()
}

@(private)
level_brush_edit_single_brush :: proc() -> (brush: ^LEVEL_BRUSH, ok: bool) {
	level_brush_selection_prune()
	if len(LEVEL.selected_brush_ids) != 1 do return nil, false
	index := level_brush_index_by_id(LEVEL.selected_brush_ids[0])
	if index < 0 do return nil, false
	return &LEVEL_DOC_VALUE.surface.brushes[index], true
}

@(private)
level_brush_edit_commit_undo :: proc(
	brush: ^LEVEL_BRUSH,
	before: LEVEL_BRUSH_STATE,
	label: string,
) {
	after := level_brush_state_capture(brush, EXT.allocator)
	level_touch_authoring()
	before_slice := make([]LEVEL_BRUSH_STATE, 1, EXT.allocator)
	after_slice := make([]LEVEL_BRUSH_STATE, 1, EXT.allocator)
	before_slice[0] = before
	after_slice[0] = after
	_ = level_undo_push_brush_group(before_slice, after_slice, label)
	LEVEL.geometry_status_key = -1
	LEVEL.brush_face_fields.face_sig = ~u64(0)
}

@(private)
level_brush_face_push_apply :: proc(extrude: bool, offset: f32) -> bool {
	brush, has_brush := level_brush_edit_single_brush()
	if !has_brush {
		level_log("geometry: select one primitive first\n", true)
		return false
	}
	ids := make([dynamic]u32, 0, len(LEVEL.brush_elem_faces) + 1, EXT.allocator)
	defer delete(ids)
	for id in LEVEL.brush_elem_faces {
		if level_brush_face_index_by_id(brush, id) >= 0 do append(&ids, id)
	}
	if len(ids) == 0 {
		face_id := LEVEL.brush_face_fields.face_id
		if face_id != 0 && level_brush_face_index_by_id(brush, face_id) >= 0 {
			append(&ids, face_id)
		}
	}
	if len(ids) == 0 {
		level_log("geometry: select a face first\n", true)
		return false
	}
	if !(offset > 0) do return false
	move := extrude ? offset : -offset
	offsets := make([dynamic]f32, 0, len(ids), EXT.allocator)
	defer delete(offsets)
	for _ in ids do append(&offsets, move)
	level_brush_edit_finish()
	before := level_brush_state_capture(brush, EXT.allocator)
	error, pushed := level_brush_faces_push_offsets(brush, ids[:], offsets[:], EXT.allocator)
	if !pushed {
		level_brush_state_free(&before, EXT.allocator)
		level_log(
			fmt.tprintf("geometry: face edit failed: %s\n", level_brush_edit_error_text(error)),
			true,
		)
		return false
	}
	level_brush_edit_commit_undo(
		brush, before, extrude ? "Extrude primitive faces" : "Inset primitive faces",
	)
	level_log(
		fmt.tprintf(
			"geometry: %s %d face(s) by %.2f m\n",
			extrude ? "extruded" : "inset", len(ids), abs(move),
		),
		true,
	)
	return true
}

@(private)
level_brush_face_reset_uv_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	brush, has_brush := level_brush_edit_single_brush()
	if !has_brush {
		level_log("geometry: select one primitive first\n", true)
		return
	}
	indices := make([dynamic]int, 0, len(LEVEL.brush_elem_faces) + 1, EXT.allocator)
	defer delete(indices)
	for id in LEVEL.brush_elem_faces {
		index := level_brush_face_index_by_id(brush, id)
		if index >= 0 do append(&indices, index)
	}
	if len(indices) == 0 {
		face_index := level_brush_face_index_by_id(brush, LEVEL.brush_face_fields.face_id)
		if face_index >= 0 do append(&indices, face_index)
	}
	if len(indices) == 0 {
		level_log("geometry: select a face first\n", true)
		return
	}
	level_brush_edit_finish()
	before := level_brush_state_capture(brush, EXT.allocator)
	reset_any := false
	for index in indices {
		if index >= 0 && level_brush_face_reset_uv(brush, index) do reset_any = true
	}
	if !reset_any {
		level_brush_state_free(&before, EXT.allocator)
		level_log("geometry: could not reset the face UV projection\n", true)
		return
	}
	level_brush_edit_commit_undo(brush, before, "Reset face UV")
	level_log("geometry: reset face UV projection\n", true)
}

@(private)
level_brush_face_apply_all_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	brush, has_brush := level_brush_edit_single_brush()
	if !has_brush {
		level_log("geometry: select one primitive first\n", true)
		return
	}
	face_id := LEVEL.brush_face_fields.face_id
	face_index := level_brush_face_index_by_id(brush, face_id)
	if face_index < 0 {
		level_log("geometry: select a face first\n", true)
		return
	}
	level_brush_edit_finish()
	source := strings.clone(brush.faces[face_index].material, EXT.allocator)
	defer if len(source) > 0 do delete(source, EXT.allocator)
	before := level_brush_state_capture(brush, EXT.allocator)
	for &face in brush.faces do level_string_own(&face.material, source, EXT.allocator)
	level_brush_edit_commit_undo(brush, before, "Apply face material to all faces")
	level_log("geometry: applied the face material to all faces\n", true)
}

@(private)
level_brush_edge_bevel_apply :: proc(depth: f32) -> bool {
	brush, has_brush := level_brush_edit_single_brush()
	if !has_brush {
		level_log("geometry: select one primitive first\n", true)
		return false
	}
	edge_index := int(LEVEL.brush_edit_fields.edge_last)
	if edge_index < 0 {
		level_log("geometry: select an edge first\n", true)
		return false
	}
	if !(depth > 0) do return false
	level_brush_edit_finish()
	before := level_brush_state_capture(brush, EXT.allocator)
	error, bevelled := level_brush_edge_bevel(brush, edge_index, depth, EXT.allocator)
	if !bevelled {
		level_brush_state_free(&before, EXT.allocator)
		level_log(
			fmt.tprintf("geometry: edge bevel failed: %s\n", level_brush_edit_error_text(error)),
			true,
		)
		return false
	}
	level_brush_edit_commit_undo(brush, before, "Bevel primitive edge")
	level_log(fmt.tprintf("geometry: bevelled edge %d by %.2f m\n", edge_index + 1, depth), true)
	return true
}

@(private)
level_brush_replace_selected_with_split :: proc(
	index: int, split: ^BRUSH_SPLIT, label: string,
) -> bool {
	if split == nil do return false
	surface := &LEVEL_DOC_VALUE.surface
	if index < 0 || index >= len(surface.brushes) do return false
	kept := make([dynamic]LEVEL_BRUSH, 0, 2, EXT.allocator)
	defer {
		for &part in kept do level_brush_free(&part, EXT.allocator)
		delete(kept)
	}
	if split.front_valid {
		append(&kept, split.front)
		split.front_valid = false
	}
	if split.back_valid {
		append(&kept, split.back)
		split.back_valid = false
	}
	if len(kept) == 0 do return false
	for &part in kept do level_brush_recenter_convex(&part, EXT.allocator)

	before := level_brush_clone(&surface.brushes[index], EXT.allocator)
	after := make([]LEVEL_BRUSH, len(kept), EXT.allocator)
	for &part, i in kept do after[i] = level_brush_clone(&part, EXT.allocator)
	if !level_brush_replace_span(surface, index, 1, kept[:], EXT.allocator) {
		level_brush_free(&before, EXT.allocator)
		for &part in after do level_brush_free(&part, EXT.allocator)
		delete(after, EXT.allocator)
		return false
	}
	entries := make([]LEVEL_UNDO_BRUSH_REPLACE_ENTRY, 1, EXT.allocator)
	entries[0] = LEVEL_UNDO_BRUSH_REPLACE_ENTRY {
		before_index = index,
		before       = before,
		after        = after,
		after_index  = index,
	}
	produced_ids := make([dynamic]CoreEditor.Level_Object_ID, 0, len(kept), EXT.allocator)
	defer delete(produced_ids)
	for &part in kept do append(&produced_ids, part.id)
	level_touch_authoring()
	_ = level_undo_push_brush_replace(entries, label)
	level_brush_selection_clear()
	for id in produced_ids do _ = level_brush_selection_add(id)
	LEVEL.geometry_status_key = -1
	LEVEL.brush_face_fields.face_sig = ~u64(0)
	return true
}


@(private)
level_asset_output_root :: proc(allocator: mem.Allocator) -> (string, bool) {
	if EXT.settings != nil && len(EXT.settings.asset_root_absolute) > 0 {
		cleaned, clean_err := filepath.clean(EXT.settings.asset_root_absolute, allocator)
		if clean_err == nil do return cleaned, true
		return strings.clone(EXT.settings.asset_root_absolute, allocator), true
	}
	root, root_ok := level_project_root(allocator)
	if !root_ok do return "", false
	defer delete(root, allocator)
	asset_root := "import"
	if EXT.settings != nil && len(EXT.settings.asset_root) > 0 {
		asset_root = EXT.settings.asset_root
	}
	joined, join_err := filepath.join({root, asset_root}, allocator)
	if join_err != nil do return "", false
	return joined, true
}

// level_brush_duplicate_selected copies every selected brush beside the source
// with a fresh stable id and selects the copies. The copies are undoable as one
// add-many command.
@(private)
level_brush_duplicate_selected :: proc() -> int {
	level_brush_selection_prune()
	if len(LEVEL.selected_brush_ids) == 0 do return 0
	surface := &LEVEL_DOC_VALUE.surface
	original := len(surface.brushes)
	if original == 0 do return 0

	entries := make([dynamic]LEVEL_UNDO_BRUSH_ENTRY, 0, len(LEVEL.selected_brush_ids), EXT.allocator)
	added_ids := make([dynamic]CoreEditor.Level_Object_ID, 0, len(LEVEL.selected_brush_ids), EXT.allocator)
	defer delete(added_ids)

	for i in 0 ..< original {
		brush := &surface.brushes[i]
		if !level_brush_selection_has(brush.id) do continue
		dupe := level_brush_clone(brush, EXT.allocator)
		dupe.id = level_id_next()
		offset := dupe.size.x + 1
		if offset <= 0.5 do offset = 3
		dupe.position.x += offset
		append(&entries, LEVEL_UNDO_BRUSH_ENTRY {
			index = len(surface.brushes),
			brush = level_brush_clone(&dupe, EXT.allocator),
		})
		append(&surface.brushes, dupe)
		append(&added_ids, dupe.id)
	}
	if len(entries) == 0 {
		delete(entries)
		return 0
	}

	level_touch_authoring()
	_ = level_undo_push_brush_add_many(entries[:])
	level_brush_selection_clear()
	for id in added_ids do _ = level_brush_selection_add(id)
	LEVEL.geometry_status_key = -1
	return len(added_ids)
}

@(private)
level_brush_mirror_selected :: proc(axis: int, offset: f32) -> int {
	level_brush_selection_prune()
	if len(LEVEL.selected_brush_ids) == 0 do return 0
	surface := &LEVEL_DOC_VALUE.surface
	original := len(surface.brushes)
	if original == 0 do return 0

	entries := make([dynamic]LEVEL_UNDO_BRUSH_ENTRY, 0, len(LEVEL.selected_brush_ids), EXT.allocator)
	added_ids := make([dynamic]CoreEditor.Level_Object_ID, 0, len(LEVEL.selected_brush_ids), EXT.allocator)
	defer delete(added_ids)

	for i in 0 ..< original {
		brush := &surface.brushes[i]
		if !level_brush_selection_has(brush.id) do continue
		mirrored, ok := level_brush_mirror_axis(brush, axis, offset, EXT.allocator)
		if !ok do continue
		mirrored.id = level_id_next()
		append(&entries, LEVEL_UNDO_BRUSH_ENTRY {
			index = len(surface.brushes),
			brush = level_brush_clone(&mirrored, EXT.allocator),
		})
		append(&surface.brushes, mirrored)
		append(&added_ids, mirrored.id)
	}
	if len(entries) == 0 {
		delete(entries)
		return 0
	}

	level_touch_authoring()
	_ = level_undo_push_brush_add_many(entries[:], "Mirror primitives")
	level_brush_selection_clear()
	for id in added_ids do _ = level_brush_selection_add(id)
	LEVEL.geometry_status_key = -1
	return len(added_ids)
}

@(private)
level_brush_array_selected :: proc(axis: int, spacing: f32, copies: int) -> int {
	level_brush_selection_prune()
	if len(LEVEL.selected_brush_ids) == 0 do return 0
	copy_count := copies
	if copy_count < 1 do copy_count = 1
	if copy_count > LEVEL_BRUSH_ARRAY_MAX_COPIES do copy_count = LEVEL_BRUSH_ARRAY_MAX_COPIES
	surface := &LEVEL_DOC_VALUE.surface
	original := len(surface.brushes)
	if original == 0 do return 0

	entries := make([dynamic]LEVEL_UNDO_BRUSH_ENTRY, 0, len(LEVEL.selected_brush_ids) * copy_count, EXT.allocator)
	added_ids := make([dynamic]CoreEditor.Level_Object_ID, 0, len(LEVEL.selected_brush_ids) * copy_count, EXT.allocator)
	defer delete(added_ids)

	for i in 0 ..< original {
		brush := &surface.brushes[i]
		if !level_brush_selection_has(brush.id) do continue
		for step in 1 ..= copy_count {
			copy, ok := level_brush_array_copy(brush, axis, spacing, step, EXT.allocator)
			if !ok do continue
			copy.id = level_id_next()
			append(&entries, LEVEL_UNDO_BRUSH_ENTRY {
				index = len(surface.brushes),
				brush = level_brush_clone(&copy, EXT.allocator),
			})
			append(&surface.brushes, copy)
			append(&added_ids, copy.id)
		}
	}
	if len(entries) == 0 {
		delete(entries)
		return 0
	}

	level_touch_authoring()
	_ = level_undo_push_brush_add_many(entries[:], "Array primitives")
	level_brush_selection_clear()
	for id in added_ids do _ = level_brush_selection_add(id)
	LEVEL.geometry_status_key = -1
	return len(added_ids)
}

@(private)
level_brush_delete_selected :: proc() -> int {
	level_brush_selection_prune()
	if len(LEVEL.selected_brush_ids) == 0 do return 0
	surface := &LEVEL_DOC_VALUE.surface
	selected_count := len(LEVEL.selected_brush_ids)
	entries := make([dynamic]LEVEL_UNDO_BRUSH_ENTRY, 0, selected_count, EXT.allocator)
	for &brush, index in surface.brushes {
		if level_brush_selection_has(brush.id) {
			append(&entries, LEVEL_UNDO_BRUSH_ENTRY {
				index = index,
				brush = level_brush_clone(&brush, EXT.allocator),
			})
		}
	}
	if len(entries) == 0 {
		delete(entries)
		level_brush_selection_clear()
		return 0
	}
	_ = level_undo_push_brush_remove_many(entries[:])
	for index := len(surface.brushes) - 1; index >= 0; index -= 1 {
		if level_brush_selection_has(surface.brushes[index].id) {
			_ = level_brush_remove(surface, index, EXT.allocator)
		}
	}
	level_brush_selection_clear()
	LEVEL.hierarchy_selected = -1
	level_tree_set_selected(LEVEL.hierarchy_tree, -1)
	LEVEL.geometry_status_key = -1
	level_log(
		fmt.tprintf(
			"geometry: deleted %d primitives (%d primitives)\n",
			selected_count, len(surface.brushes),
		),
		true,
	)
	return selected_count
}

@(private)
level_brush_clip_selected :: proc(
	axis: int, offset: f32, keep: LEVEL_BRUSH_CLIP_KEEP,
) -> (replaced, produced, failed: int) {
	level_brush_selection_prune()
	if len(LEVEL.selected_brush_ids) == 0 do return 0, 0, 0
	if axis < 0 || axis >= 3 do return 0, 0, 0
	surface := &LEVEL_DOC_VALUE.surface

	indices := make([dynamic]int, 0, len(LEVEL.selected_brush_ids), EXT.allocator)
	defer delete(indices)
	for &brush, index in surface.brushes {
		if level_brush_selection_has(brush.id) do append(&indices, index)
	}
	if len(indices) == 0 do return 0, 0, 0

	normal: [3]f32
	normal[axis] = 1
	plane := LEVEL_PLANE{normal = normal, distance = offset}

	entries := make([dynamic]LEVEL_UNDO_BRUSH_REPLACE_ENTRY, 0, len(indices), EXT.allocator)
	produced_ids := make([dynamic]CoreEditor.Level_Object_ID, 0, len(indices) * 2, EXT.allocator)
	defer delete(produced_ids)
	failed_ids := make([dynamic]CoreEditor.Level_Object_ID, 0, len(indices), EXT.allocator)
	defer delete(failed_ids)

	for ii := len(indices) - 1; ii >= 0; ii -= 1 {
		index := indices[ii]
		if index < 0 || index >= len(surface.brushes) do continue
		brush := &surface.brushes[index]
		brush_id := brush.id
		split, split_ok := level_brush_clip(brush, plane, EXT.allocator)
		if !split_ok {
			append(&failed_ids, brush_id)
			failed += 1
			continue
		}

		kept := make([dynamic]LEVEL_BRUSH, 0, 2, EXT.allocator)
		if (keep == .Back || keep == .Both) && split.back_valid {
			append(&kept, split.back)
			split.back_valid = false
		}
		if (keep == .Front || keep == .Both) && split.front_valid {
			append(&kept, split.front)
			split.front_valid = false
		}
		if split.front_valid do level_brush_free(&split.front, EXT.allocator)
		if split.back_valid do level_brush_free(&split.back, EXT.allocator)
		for &part in kept do level_brush_recenter_convex(&part, EXT.allocator)

		before := level_brush_clone(brush, EXT.allocator)
		after: []LEVEL_BRUSH
		if len(kept) > 0 {
			after = make([]LEVEL_BRUSH, len(kept), EXT.allocator)
			for &part, i in kept do after[i] = level_brush_clone(&part, EXT.allocator)
		}
		if !level_brush_replace_span(surface, index, 1, kept[:], EXT.allocator) {
			level_brush_free(&before, EXT.allocator)
			for &part in after do level_brush_free(&part, EXT.allocator)
			if after != nil do delete(after, EXT.allocator)
			for &part in kept do level_brush_free(&part, EXT.allocator)
			delete(kept)
			continue
		}
		for &part in kept do append(&produced_ids, part.id)
		for &part in kept do level_brush_free(&part, EXT.allocator)
		delete(kept)
		append(&entries, LEVEL_UNDO_BRUSH_REPLACE_ENTRY {
			before_index = index,
			before       = before,
			after        = after,
		})
		replaced += 1
		produced += len(after)
	}

	if len(entries) == 0 {
		delete(entries)
		return 0, 0, failed
	}

	// Entries were collected from the highest index down; undo walks ascending
	// before-indices and computes each replacement's post-edit index.
	for i in 0 ..< len(entries) / 2 {
		j := len(entries) - 1 - i
		entries[i], entries[j] = entries[j], entries[i]
	}
	delta := 0
	for &entry in entries {
		entry.after_index = entry.before_index + delta
		delta += len(entry.after) - 1
	}

	level_touch_authoring()
	_ = level_undo_push_brush_replace(entries[:], "Clip primitives")
	level_brush_selection_clear()
	for id in produced_ids do _ = level_brush_selection_add(id)
	for id in failed_ids do _ = level_brush_selection_add(id)
	LEVEL.geometry_status_key = -1
	return replaced, produced, failed
}

@(private)
level_brush_hollow_selected :: proc(thickness: f32) -> (replaced, produced, failed: int) {
	level_brush_selection_prune()
	if len(LEVEL.selected_brush_ids) == 0 do return 0, 0, 0
	if !(thickness > 0) do return 0, 0, 0
	surface := &LEVEL_DOC_VALUE.surface

	indices := make([dynamic]int, 0, len(LEVEL.selected_brush_ids), EXT.allocator)
	defer delete(indices)
	for &brush, index in surface.brushes {
		if level_brush_selection_has(brush.id) do append(&indices, index)
	}
	if len(indices) == 0 do return 0, 0, 0

	entries := make([dynamic]LEVEL_UNDO_BRUSH_REPLACE_ENTRY, 0, len(indices), EXT.allocator)
	produced_ids := make([dynamic]CoreEditor.Level_Object_ID, 0, len(indices) * 4, EXT.allocator)
	defer delete(produced_ids)
	failed_ids := make([dynamic]CoreEditor.Level_Object_ID, 0, len(indices), EXT.allocator)
	defer delete(failed_ids)

	for ii := len(indices) - 1; ii >= 0; ii -= 1 {
		index := indices[ii]
		if index < 0 || index >= len(surface.brushes) do continue
		brush := &surface.brushes[index]
		brush_id := brush.id
		pieces, hollow_ok := level_brush_hollow(brush, thickness, EXT.allocator)
		if !hollow_ok {
			append(&failed_ids, brush_id)
			failed += 1
			continue
		}

		before := level_brush_clone(brush, EXT.allocator)
		after := make([]LEVEL_BRUSH, len(pieces), EXT.allocator)
		for &piece, i in pieces do after[i] = level_brush_clone(&piece, EXT.allocator)
		if !level_brush_replace_span(surface, index, 1, pieces, EXT.allocator) {
			level_brush_free(&before, EXT.allocator)
			for &brush_after in after do level_brush_free(&brush_after, EXT.allocator)
			delete(after, EXT.allocator)
			for &piece in pieces do level_brush_free(&piece, EXT.allocator)
			delete(pieces, EXT.allocator)
			continue
		}
		for &piece in pieces {
			append(&produced_ids, piece.id)
			level_brush_free(&piece, EXT.allocator)
		}
		delete(pieces, EXT.allocator)
		append(&entries, LEVEL_UNDO_BRUSH_REPLACE_ENTRY {
			before_index = index,
			before       = before,
			after        = after,
		})
		replaced += 1
		produced += len(after)
	}

	if len(entries) == 0 {
		delete(entries)
		return 0, 0, failed
	}

	for i in 0 ..< len(entries) / 2 {
		j := len(entries) - 1 - i
		entries[i], entries[j] = entries[j], entries[i]
	}
	delta := 0
	for &entry in entries {
		entry.after_index = entry.before_index + delta
		delta += len(entry.after) - 1
	}

	level_touch_authoring()
	_ = level_undo_push_brush_replace(entries[:], "Hollow primitives")
	level_brush_selection_clear()
	for id in produced_ids do _ = level_brush_selection_add(id)
	for id in failed_ids do _ = level_brush_selection_add(id)
	LEVEL.geometry_status_key = -1
	return replaced, produced, failed
}

// level_brush_subtract_selected subtracts every selected brush after the first
// (the target) from the first-selected brush in order. Cutters stay untouched.
// The target is replaced by convex fragments as one undo command.
@(private)
level_brush_subtract_selected :: proc() -> (produced: int, ok: bool) {
	level_brush_selection_prune()
	if len(LEVEL.selected_brush_ids) < 2 do return 0, false
	surface := &LEVEL_DOC_VALUE.surface
	target_index := level_brush_index_by_id(LEVEL.selected_brush_ids[0])
	if target_index < 0 do return 0, false

	current := make([dynamic]LEVEL_BRUSH, 0, 4, EXT.allocator)
	append(&current, level_brush_clone(&surface.brushes[target_index], EXT.allocator))

	for cutter_id in LEVEL.selected_brush_ids[1:] {
		cutter_index := level_brush_index_by_id(cutter_id)
		if cutter_index < 0 do continue
		cutter := &surface.brushes[cutter_index]
		next := make([dynamic]LEVEL_BRUSH, 0, len(current) + 4, EXT.allocator)
		failed := false
		for &piece, pi in current {
			fragments, sub_ok := level_brush_subtract(&piece, cutter, EXT.allocator)
			if !sub_ok {
				level_brush_free(&piece, EXT.allocator)
				for j in pi + 1 ..< len(current) do level_brush_free(&current[j], EXT.allocator)
				failed = true
				break
			}
			for fragment in fragments do append(&next, fragment)
			if fragments != nil do delete(fragments)
			level_brush_free(&piece, EXT.allocator)
		}
		if failed {
			for &piece in next do level_brush_free(&piece, EXT.allocator)
			delete(next)
			delete(current)
			return 0, false
		}
		delete(current)
		current = next
	}

	for &piece in current do level_brush_recenter_convex(&piece, EXT.allocator)
	before := level_brush_clone(&surface.brushes[target_index], EXT.allocator)
	after: []LEVEL_BRUSH
	produced_ids := make([dynamic]CoreEditor.Level_Object_ID, 0, len(current), EXT.allocator)
	defer delete(produced_ids)
	if len(current) > 0 {
		after = make([]LEVEL_BRUSH, len(current), EXT.allocator)
		for &piece, i in current {
			after[i] = level_brush_clone(&piece, EXT.allocator)
			append(&produced_ids, piece.id)
		}
	}
	if !level_brush_replace_span(surface, target_index, 1, current[:], EXT.allocator) {
		level_brush_free(&before, EXT.allocator)
		for &piece in after do level_brush_free(&piece, EXT.allocator)
		if after != nil do delete(after, EXT.allocator)
		for &piece in current do level_brush_free(&piece, EXT.allocator)
		delete(current)
		return 0, false
	}
	for &piece in current do level_brush_free(&piece, EXT.allocator)
	delete(current)

	entries := make([]LEVEL_UNDO_BRUSH_REPLACE_ENTRY, 1, EXT.allocator)
	entries[0] = LEVEL_UNDO_BRUSH_REPLACE_ENTRY {
		before_index = target_index,
		after_index  = target_index,
		before       = before,
		after        = after,
	}
	level_touch_authoring()
	_ = level_undo_push_brush_replace(entries[:], "Subtract primitives")
	level_brush_selection_clear()
	for id in produced_ids do _ = level_brush_selection_add(id)
	LEVEL.geometry_status_key = -1
	return len(produced_ids), true
}

@(private)
level_brush_csg_diagnostic_text :: proc(diagnostic: BRUSH_CSG_DIAGNOSTIC) -> string {
	switch diagnostic {
	case .None:
		return "ok"
	case .Unsupported_Kind:
		return "This primitive kind has no convex solid"
	case .No_Overlap:
		return "primitives do not overlap"
	case .Limit_Exceeded:
		return "too many convex pieces"
	case .Invalid_Input:
		return "invalid convex primitive"
	}
	return "unknown CSG error"
}

@(private)
level_brush_union_selected :: proc() -> (produced, consumed: int, ok: bool) {
	level_brush_selection_prune()
	if len(LEVEL.selected_brush_ids) < 2 do return 0, 0, false
	surface := &LEVEL_DOC_VALUE.surface
	target_index := level_brush_index_by_id(LEVEL.selected_brush_ids[0])
	if target_index < 0 do return 0, 0, false

	indices := make([dynamic]int, 0, len(LEVEL.selected_brush_ids), EXT.allocator)
	defer delete(indices)
	for &brush, index in surface.brushes {
		if level_brush_selection_has(brush.id) do append(&indices, index)
	}
	if len(indices) < 2 do return 0, 0, false

	current := make([dynamic]LEVEL_BRUSH, 0, 8, EXT.allocator)
	defer {
		for &piece in current do level_brush_free(&piece, EXT.allocator)
		delete(current)
	}
	first := level_brush_clone(&surface.brushes[target_index], EXT.allocator)
	first.id = level_id_next()
	level_brush_sync_faces(&first, EXT.allocator)
	append(&current, first)

	for other_id in LEVEL.selected_brush_ids[1:] {
		other_index := level_brush_index_by_id(other_id)
		if other_index < 0 do continue
		cutter := &surface.brushes[other_index]
		parts := make([dynamic]LEVEL_BRUSH, 0, 4, EXT.allocator)
		append(&parts, level_brush_clone(cutter, EXT.allocator))

		for &piece in current {
			if len(parts) == 0 do break
			next := make([dynamic]LEVEL_BRUSH, 0, len(parts) + 2, EXT.allocator)
			failed := false
			for pi in 0 ..< len(parts) {
				fragments, sub_ok := level_brush_subtract(&parts[pi], &piece, EXT.allocator)
				if !sub_ok {
					failed = true
					break
				}
				for fi in 0 ..< len(fragments) {
					if len(current) + len(next) >= BRUSH_CSG_MAX_PIECES {
						for j in fi ..< len(fragments) {
							level_brush_free(&fragments[j], EXT.allocator)
						}
						failed = true
						break
					}
					append(&next, fragments[fi])
				}
				if fragments != nil do delete(fragments)
				if failed do break
			}
			for &part in parts do level_brush_free(&part, EXT.allocator)
			delete(parts)
			if failed {
				for &piece_next in next do level_brush_free(&piece_next, EXT.allocator)
				delete(next)
				return 0, 0, false
			}
			parts = next
		}
		for &remainder in parts {
			level_brush_recenter_convex(&remainder, EXT.allocator)
			append(&current, remainder)
		}
		// Ownership of the remainder structs moved into `current`.
		delete(parts)
	}

	produced = len(current)
	consumed = len(indices)
	entries := make([dynamic]LEVEL_UNDO_BRUSH_REPLACE_ENTRY, 0, len(indices), EXT.allocator)
	delta := 0
	for index in indices {
		entry := LEVEL_UNDO_BRUSH_REPLACE_ENTRY {
			before_index = index,
			before = level_brush_clone(&surface.brushes[index], EXT.allocator),
			after_index = index + delta,
		}
		if index == target_index {
			entry.after = make([]LEVEL_BRUSH, len(current), EXT.allocator)
			for &piece, i in current {
				entry.after[i] = level_brush_clone(&piece, EXT.allocator)
			}
		}
		delta += len(entry.after) - 1
		append(&entries, entry)
	}

	applied_all := true
	for ii := len(indices) - 1; ii >= 0; ii -= 1 {
		index := indices[ii]
		inserts: []LEVEL_BRUSH
		if index == target_index do inserts = current[:]
		if !level_brush_replace_span(surface, index, 1, inserts, EXT.allocator) {
			applied_all = false
			break
		}
	}
	if !applied_all {
		for &entry in entries {
			level_brush_free(&entry.before, EXT.allocator)
			for &brush in entry.after do level_brush_free(&brush, EXT.allocator)
			if entry.after != nil do delete(entry.after, EXT.allocator)
		}
		delete(entries)
		return 0, 0, false
	}

	level_touch_authoring()
	_ = level_undo_push_brush_replace(entries[:], "Union primitives")
	level_brush_selection_clear()
	for &piece in current do _ = level_brush_selection_add(piece.id)
	LEVEL.geometry_status_key = -1
	return produced, consumed, true
}

@(private)
level_brush_intersect_selected :: proc() -> (diagnostic: BRUSH_CSG_DIAGNOSTIC, ok: bool) {
	level_brush_selection_prune()
	if len(LEVEL.selected_brush_ids) < 2 do return .Invalid_Input, false
	surface := &LEVEL_DOC_VALUE.surface
	target_index := level_brush_index_by_id(LEVEL.selected_brush_ids[0])
	if target_index < 0 do return .Invalid_Input, false

	indices := make([dynamic]int, 0, len(LEVEL.selected_brush_ids), EXT.allocator)
	defer delete(indices)
	for &brush, index in surface.brushes {
		if level_brush_selection_has(brush.id) do append(&indices, index)
	}
	if len(indices) < 2 do return .Invalid_Input, false

	current := level_brush_clone(&surface.brushes[target_index], EXT.allocator)
	defer level_brush_free(&current, EXT.allocator)
	for other_id in LEVEL.selected_brush_ids[1:] {
		other_index := level_brush_index_by_id(other_id)
		if other_index < 0 do continue
		next, diag, hit := level_brush_intersect(
			&current, &surface.brushes[other_index], EXT.allocator,
		)
		if !hit {
			return diag, false
		}
		level_brush_free(&current, EXT.allocator)
		current = next
	}

	entries := make([dynamic]LEVEL_UNDO_BRUSH_REPLACE_ENTRY, 0, len(indices), EXT.allocator)
	delta := 0
	for index in indices {
		entry := LEVEL_UNDO_BRUSH_REPLACE_ENTRY {
			before_index = index,
			before = level_brush_clone(&surface.brushes[index], EXT.allocator),
			after_index = index + delta,
		}
		if index == target_index {
			entry.after = make([]LEVEL_BRUSH, 1, EXT.allocator)
			entry.after[0] = level_brush_clone(&current, EXT.allocator)
		}
		delta += len(entry.after) - 1
		append(&entries, entry)
	}

	applied_all := true
	for ii := len(indices) - 1; ii >= 0; ii -= 1 {
		index := indices[ii]
		inserts: []LEVEL_BRUSH
		if index == target_index {
			single := [1]LEVEL_BRUSH{current}
			inserts = single[:]
		}
		if !level_brush_replace_span(surface, index, 1, inserts, EXT.allocator) {
			applied_all = false
			break
		}
	}
	if !applied_all {
		for &entry in entries {
			level_brush_free(&entry.before, EXT.allocator)
			for &brush in entry.after do level_brush_free(&brush, EXT.allocator)
			if entry.after != nil do delete(entry.after, EXT.allocator)
		}
		delete(entries)
		return .Invalid_Input, false
	}

	level_touch_authoring()
	_ = level_undo_push_brush_replace(entries[:], "Intersect primitives")
	level_brush_selection_clear()
	_ = level_brush_selection_add(current.id)
	LEVEL.geometry_status_key = -1
	return .None, true
}

@(private)
level_brush_visibility_toggle_selected :: proc() -> int {
	level_brush_selection_prune()
	if len(LEVEL.selected_brush_ids) == 0 do return 0
	surface := &LEVEL_DOC_VALUE.surface
	count := 0
	for &brush in surface.brushes {
		if level_brush_selection_has(brush.id) do count += 1
	}
	if count == 0 do return 0

	before := make([]LEVEL_BRUSH_STATE, count, EXT.allocator)
	after := make([]LEVEL_BRUSH_STATE, count, EXT.allocator)
	filled := 0
	for &brush in surface.brushes {
		if !level_brush_selection_has(brush.id) do continue
		before[filled] = level_brush_state_capture(&brush, EXT.allocator)
		after[filled] = level_brush_state_capture(&brush, EXT.allocator)
		after[filled].hidden = !after[filled].hidden
		brush.hidden = !brush.hidden
		filled += 1
	}
	level_touch_authoring()
	_ = level_undo_push_brush_group(before, after, "Toggle primitive visibility")
	LEVEL.geometry_status_key = -1
	return count
}

// === Geometry viewport context menu ===

@(private)
LEVEL_GEOMETRY_CONTEXT_STYLE := CoreUI.UI_Widget_Style {
	has_anchors = true,
	anchors     = {0, 0, 0, 0},
	no_margin   = true,
}

@(private)
LEVEL_BRUSH_DEFAULT_EXTRUDE :: f32(0.5)
@(private)
LEVEL_BRUSH_DEFAULT_INSET   :: f32(0.25)
@(private)
LEVEL_BRUSH_DEFAULT_BEVEL   :: f32(0.25)

@(private)
LEVEL_GEOMETRY_CONTEXT_ITEM :: enum i32 {
	Subdivide = 0,
	Loop_Cut = 1,
	Separator_A = 2,
	Extrude_Face = 3,
	Inset_Face = 4,
	Bevel_Edge = 5,
	Separator_B = 6,
	Join = 7,
	Subtract = 8,
	Intersect = 9,
	Separator_C = 10,
	Duplicate = 11,
	Delete = 12,
	Toggle_Visibility = 13,
	Count = 14,
}

@(private)
level_geometry_context_item :: proc(label: string, enabled: bool) -> CoreUI.UI_Menu_Item {
	flags: u32
	if !enabled do flags |= CoreUI.UI_MENU_ITEM_DISABLED
	return CoreUI.UI_Menu_Item {
		text     = cast([^]u8)raw_data(label),
		text_len = u32(len(label)),
		flags    = flags,
		icon     = CoreUI.UI_ICON_NONE,
	}
}

@(private)
level_geometry_context_build :: proc() {
	if LEVEL.geometry_context != 0 do return
	ep := EXT.ep
	if ep == nil || ep.root == nil || EXT.widgets == nil || EXT.ui_ctx == nil do return
	root := ep.root(ep.instance)
	if root == 0 do return
	LEVEL.geometry_context = level_context_menu(
		root, "level.geometry.context", &LEVEL_GEOMETRY_CONTEXT_STYLE,
		level_geometry_context_selected, nil,
	)
}

@(private)
level_geometry_context_close :: proc() {
	if LEVEL.geometry_context != 0 && level_context_menu_is_open(LEVEL.geometry_context) {
		level_context_menu_close(LEVEL.geometry_context)
	}
}


@(private)
level_geometry_context_open :: proc(x, y: f32) -> bool {
	if LEVEL.geometry_context == 0 do return false
	level_brush_selection_prune()
	level_brush_elements_sync()
	single_brush: ^LEVEL_BRUSH
	if len(LEVEL.selected_brush_ids) == 1 {
		index := level_brush_index_by_id(LEVEL.selected_brush_ids[0])
		if index >= 0 do single_brush = &LEVEL_DOC_VALUE.surface.brushes[index]
	}
	selected_count := len(LEVEL.selected_brush_ids)
	editable_single := single_brush != nil && level_brush_kind_is_editable(single_brush.kind)
	face_ready := false
	edge_ready := false
	if editable_single {
		ff := &LEVEL.brush_face_fields
		face_ready = len(LEVEL.brush_elem_faces) > 0 ||
			(ff.face_id != 0 && level_brush_face_index_by_id(single_brush, ff.face_id) >= 0)
		edge_ready = len(LEVEL.brush_elem_edges) > 0 ||
			int(LEVEL.brush_edit_fields.edge_last) >= 0
	}
	mode := LEVEL.brush_select_mode
	extrude_ready := editable_single && face_ready && mode == .Face
	bevel_ready := editable_single && edge_ready && mode == .Edge
	loop_cut_ready := editable_single &&
		((mode == .Face && face_ready) || (mode == .Edge && edge_ready))
	delete_ready := selected_count > 0
	#partial switch mode {
	case .Vertex:
		delete_ready = editable_single && len(LEVEL.brush_elem_vertices) > 0
	case .Edge:
		delete_ready = editable_single && len(LEVEL.brush_elem_edges) > 0
	case .Face:
		delete_ready = editable_single && len(LEVEL.brush_elem_faces) > 0
	}
	subdivide_ready := false
	for &brush in LEVEL_DOC_VALUE.surface.brushes {
		if level_brush_selection_has(brush.id) && level_brush_kind_is_editable(brush.kind) {
			subdivide_ready = true
			break
		}
	}
	boolean_ready := selected_count >= 2

	items: [int(LEVEL_GEOMETRY_CONTEXT_ITEM.Count)]CoreUI.UI_Menu_Item
	items[int(LEVEL_GEOMETRY_CONTEXT_ITEM.Subdivide)] = level_geometry_context_item(
		"Subdivide", subdivide_ready,
	)
	items[int(LEVEL_GEOMETRY_CONTEXT_ITEM.Loop_Cut)] = level_geometry_context_item(
		"Loop Cut", loop_cut_ready,
	)
	items[int(LEVEL_GEOMETRY_CONTEXT_ITEM.Separator_A)] = CoreUI.UI_Menu_Item {
		flags = CoreUI.UI_MENU_ITEM_SEPARATOR,
	}
	items[int(LEVEL_GEOMETRY_CONTEXT_ITEM.Extrude_Face)] = level_geometry_context_item(
		"Extrude Face", extrude_ready,
	)
	items[int(LEVEL_GEOMETRY_CONTEXT_ITEM.Inset_Face)] = level_geometry_context_item(
		"Inset Face", extrude_ready,
	)
	items[int(LEVEL_GEOMETRY_CONTEXT_ITEM.Bevel_Edge)] = level_geometry_context_item(
		"Bevel Edge", bevel_ready,
	)
	items[int(LEVEL_GEOMETRY_CONTEXT_ITEM.Separator_B)] = CoreUI.UI_Menu_Item {
		flags = CoreUI.UI_MENU_ITEM_SEPARATOR,
	}
	items[int(LEVEL_GEOMETRY_CONTEXT_ITEM.Join)] = level_geometry_context_item(
		"Join (Boolean Union)", boolean_ready,
	)
	items[int(LEVEL_GEOMETRY_CONTEXT_ITEM.Subtract)] = level_geometry_context_item(
		"Boolean Subtract", boolean_ready,
	)
	items[int(LEVEL_GEOMETRY_CONTEXT_ITEM.Intersect)] = level_geometry_context_item(
		"Boolean Intersect", boolean_ready,
	)
	items[int(LEVEL_GEOMETRY_CONTEXT_ITEM.Separator_C)] = CoreUI.UI_Menu_Item {
		flags = CoreUI.UI_MENU_ITEM_SEPARATOR,
	}
	items[int(LEVEL_GEOMETRY_CONTEXT_ITEM.Duplicate)] = level_geometry_context_item(
		"Duplicate", selected_count > 0,
	)
	items[int(LEVEL_GEOMETRY_CONTEXT_ITEM.Delete)] = level_geometry_context_item(
		"Delete", delete_ready,
	)
	items[int(LEVEL_GEOMETRY_CONTEXT_ITEM.Toggle_Visibility)] = level_geometry_context_item(
		"Toggle Visibility", selected_count > 0,
	)

	LEVEL.geometry_context_pointer = {x, y}
	LEVEL.geometry_context_has_pointer = true
	level_context_menu_set_items(LEVEL.geometry_context, items[:])
	level_context_menu_open(LEVEL.geometry_context, x, y)
	return true
}

@(private)
level_geometry_context_selected :: proc "c" (user: rawptr, widget: u64, index: i32) {
	context = runtime.default_context()
	_ = user
	_ = widget
	if !EXT.built || index < 0 || index >= i32(LEVEL_GEOMETRY_CONTEXT_ITEM.Count) do return
	#partial switch LEVEL_GEOMETRY_CONTEXT_ITEM(index) {
	case .Subdivide:
		_ = level_geometry_operator_begin(.Subdivide)
	case .Loop_Cut:
		_ = level_geometry_operator_begin(.Loop_Cut)
	case .Extrude_Face:
		_ = level_brush_face_push_apply(true, LEVEL_BRUSH_DEFAULT_EXTRUDE)
	case .Inset_Face:
		_ = level_brush_face_push_apply(false, LEVEL_BRUSH_DEFAULT_INSET)
	case .Bevel_Edge:
		_ = level_brush_edge_bevel_apply(LEVEL_BRUSH_DEFAULT_BEVEL)
	case .Join:
		produced, consumed, ok := level_brush_union_selected()
		if !ok {
			level_log(
				"geometry: join needs two or more selected convex primitives; Stairs and mesh primitives are unsupported\n",
				true,
			)
		} else {
			level_log(
				fmt.tprintf(
					"geometry: joined %d primitive(s) into %d convex piece(s)\n", consumed, produced,
				),
				true,
			)
		}
	case .Subtract:
		produced, ok := level_brush_subtract_selected()
		if !ok {
			level_log(
				"geometry: subtract needs two or more selected convex primitives; the first selected is the target\n",
				true,
			)
		} else {
			level_log(
				fmt.tprintf("geometry: subtracted target into %d fragment(s)\n", produced), true,
			)
		}
	case .Intersect:
		diagnostic, ok := level_brush_intersect_selected()
		if !ok {
			level_log(
				fmt.tprintf(
					"geometry: intersect failed: %s\n",
					level_brush_csg_diagnostic_text(diagnostic),
				),
				true,
			)
		} else {
			level_log("geometry: intersected selected primitives into one convex primitive\n", true)
		}
	case .Duplicate:
		count := level_brush_duplicate_selected()
		if count == 0 {
			level_log("geometry: select a primitive to duplicate\n", true)
		} else {
			level_log(
				fmt.tprintf(
					"geometry: duplicated %d primitive(s) (%d primitives)\n",
					count, len(LEVEL_DOC_VALUE.surface.brushes),
				),
				true,
			)
		}
	case .Delete:
		_ = level_brush_delete_selected_elements()
	case .Toggle_Visibility:
		count := level_brush_visibility_toggle_selected()
		if count > 0 {
			level_log(fmt.tprintf("geometry: toggled visibility for %d primitive(s)\n", count), true)
		}
	}
}

@(private)
level_geometry_viewport_context_pane :: proc "c" (
	user: rawptr,
	pane: u32,
	x, y: f32,
	mods: u32,
) -> bool {
	context = runtime.default_context()
	_ = user
	_ = pane
	_ = mods
	if !EXT.built || !level_brush_selection_available() do return false
	if level_pointer_over_controls(x, y) do return false
	if _, _, in_viewport := level_viewport_rect_for_point(x, y); !in_viewport do return false
	if LEVEL.brush_handle_pending || LEVEL.brush_handle_dragging ||
	   LEVEL.brush_viewport_pending || LEVEL.brush_viewport_dragging {
		return false
	}
	return level_geometry_context_open(x, y)
}

@(private)
level_geometry_viewport_pointer_blocked :: proc "c" (user: rawptr, x, y: f32) -> bool {
	context = runtime.default_context()
	_ = user
	if !EXT.built do return false
	if LEVEL.geometry_context != 0 && level_context_menu_is_open(LEVEL.geometry_context) do return true
	if LEVEL.select_method_context != 0 && level_context_menu_is_open(LEVEL.select_method_context) do return true
	if level_geometry_operator_is_open() do return true
	if level_brush_selection_available() && level_pointer_over_controls(x, y) do return true
	return false
}


@(private)
level_spline_push_difference :: proc(before: LEVEL_SPLINE, spline: ^LEVEL_SPLINE, label: string) {
	after := level_spline_clone(spline, EXT.allocator)
	if level_spline_state_equal(before, after) {
		before_local := before
		after_local := after
		level_spline_free(&before_local, EXT.allocator)
		level_spline_free(&after_local, EXT.allocator)
		return
	}
	_ = level_undo_push_spline_edit(before, after, label)
}

@(private)
level_spline_add_default_entry :: proc() -> int {
	position := level_viewport_placement_position()
	index := level_spline_add_default(&LEVEL_DOC_VALUE.splines, position, EXT.allocator)
	if index < 0 do return -1
	_ = level_undo_push_spline_add(index)
	level_brush_selection_clear()
	_ = level_spline_selection_set(LEVEL_DOC_VALUE.splines[index].id, -1)
	if ep := EXT.ep; ep != nil && ep.clear_selection != nil {
		ep.clear_selection(ep.instance)
	}
	return index
}

@(private)
level_spline_extend_selected :: proc() -> int {
	level_spline_selection_prune()
	index := level_spline_index_by_id(LEVEL.selected_spline_id)
	if index < 0 do return -1
	spline := &LEVEL_DOC_VALUE.splines[index]
	position := [3]f32{0, 0, 0}
	if len(spline.points) > 0 {
		last := spline.points[len(spline.points) - 1]
		direction := last.out_tangent
		length := mth.vec3_len(direction)
		if length > LEVEL_SPLINE_EPSILON {
			position = last.position + mth.vec3_norm(direction) * max(length, 2)
		} else {
			position = last.position + {2, 0, 0}
		}
	}
	before := level_spline_clone(spline, EXT.allocator)
	new_index := level_spline_add_point(spline, position, EXT.allocator)
	if new_index < 0 {
		level_spline_free(&before, EXT.allocator)
		return -1
	}
	if len(spline.points) > 1 {
		point := &spline.points[new_index]
		point.in_tangent = {-1, 0, 0}
		point.out_tangent = {1, 0, 0}
		point.tangent_mode = .Aligned
	}
	level_spline_push_difference(before, spline, "Add spline point")
	_ = level_spline_selection_set(LEVEL_DOC_VALUE.splines[index].id, new_index)
	f := &LEVEL.spline_fields
	f.sync_spline_id = CoreEditor.LEVEL_OBJECT_ID_INVALID
	return new_index
}

@(private)
level_spline_delete_selected_point :: proc() -> bool {
	level_spline_selection_prune()
	index := level_spline_index_by_id(LEVEL.selected_spline_id)
	if index < 0 do return false
	spline := &LEVEL_DOC_VALUE.splines[index]
	if level_spline_point_selection_count() <= 0 do return false
	spline_id := spline.id
	primary := LEVEL.selected_spline_point
	has_branches := len(LEVEL_DOC_VALUE.spline_branches) > 0
	before_all: []LEVEL_SPLINE
	before_branches: []LEVEL_SPLINE_BRANCH
	before := LEVEL_SPLINE{}
	selected_flags: []bool
	if has_branches {
		before_all = level_spline_clone_list(LEVEL_DOC_VALUE.splines[:], EXT.allocator)
		before_branches = level_spline_branch_clone_list(LEVEL_DOC_VALUE.spline_branches[:], EXT.allocator)
		selected_flags = make([]bool, len(spline.points), EXT.allocator)
		for i in 0 ..< len(spline.points) {
			if level_spline_point_selected(i) do selected_flags[i] = true
		}
	} else {
		before = level_spline_clone(spline, EXT.allocator)
	}
	removed := 0
	for i := len(spline.points) - 1; i >= 0; i -= 1 {
		if !level_spline_point_selected(i) do continue
		level_spline_remove_point(spline, i)
		removed += 1
	}
	if removed == 0 {
		if has_branches {
			level_spline_free_list(before_all, EXT.allocator)
			level_spline_branch_free_list(before_branches, EXT.allocator)
			delete(selected_flags, EXT.allocator)
		} else {
			level_spline_free(&before, EXT.allocator)
		}
		return false
	}
	label := removed > 1 ? "Delete spline points" : "Delete spline point"
	if has_branches {
		level_spline_branch_on_points_removed(
			&LEVEL_DOC_VALUE.spline_branches, spline_id, selected_flags,
		)
		delete(selected_flags, EXT.allocator)
		after_all := level_spline_clone_list(LEVEL_DOC_VALUE.splines[:], EXT.allocator)
		after_branches := level_spline_branch_clone_list(LEVEL_DOC_VALUE.spline_branches[:], EXT.allocator)
		_ = level_undo_push_spline_snapshot(
			before_all, after_all, before_branches, after_branches, label,
		)
	} else {
		level_spline_push_difference(before, spline, label)
	}
	if len(spline.points) == 0 {
		_ = level_spline_selection_set(spline_id, -1)
	} else {
		_ = level_spline_selection_set(spline_id, min(primary, len(spline.points) - 1))
	}
	return true
}

@(private)
level_spline_toggle_closed :: proc() -> bool {
	level_spline_selection_prune()
	index := level_spline_index_by_id(LEVEL.selected_spline_id)
	if index < 0 do return false
	spline := &LEVEL_DOC_VALUE.splines[index]
	before := level_spline_clone(spline, EXT.allocator)
	spline.closed = !spline.closed
	level_touch_authoring()
	level_spline_push_difference(before, spline, "Toggle spline closed")
	return true
}

@(private)
level_spline_reverse_selected :: proc() -> bool {
	level_spline_selection_prune()
	index := level_spline_index_by_id(LEVEL.selected_spline_id)
	if index < 0 do return false
	spline := &LEVEL_DOC_VALUE.splines[index]
	if len(LEVEL_DOC_VALUE.spline_branches) > 0 {
		spline_id := spline.id
		point_count := len(spline.points)
		before_all := level_spline_clone_list(LEVEL_DOC_VALUE.splines[:], EXT.allocator)
		before_branches := level_spline_branch_clone_list(LEVEL_DOC_VALUE.spline_branches[:], EXT.allocator)
		level_spline_reverse(spline)
		level_spline_branch_on_reversed_points(
			&LEVEL_DOC_VALUE.spline_branches, spline_id, point_count,
		)
		after_all := level_spline_clone_list(LEVEL_DOC_VALUE.splines[:], EXT.allocator)
		after_branches := level_spline_branch_clone_list(LEVEL_DOC_VALUE.spline_branches[:], EXT.allocator)
		_ = level_undo_push_spline_snapshot(
			before_all, after_all, before_branches, after_branches, "Reverse spline",
		)
		return true
	}
	before := level_spline_clone(spline, EXT.allocator)
	level_spline_reverse(spline)
	level_spline_push_difference(before, spline, "Reverse spline")
	return true
}

@(private)
level_spline_split_selected :: proc() -> bool {
	level_spline_selection_prune()
	index := level_spline_index_by_id(LEVEL.selected_spline_id)
	if index < 0 do return false
	if level_spline_point_selection_count() != 1 do return false
	spline := &LEVEL_DOC_VALUE.splines[index]
	point_index := LEVEL.selected_spline_point
	if spline.closed || point_index <= 0 || point_index >= len(spline.points) - 1 do return false
	spline_id := spline.id
	before := level_spline_clone_list(LEVEL_DOC_VALUE.splines[:], EXT.allocator)
	before_branches := level_spline_branch_clone_list(LEVEL_DOC_VALUE.spline_branches[:], EXT.allocator)
	new_id := level_id_next()
	second, ok := level_spline_split_at(spline, point_index, new_id, EXT.allocator)
	if !ok {
		level_spline_free_list(before, EXT.allocator)
		level_spline_branch_free_list(before_branches, EXT.allocator)
		return false
	}
	append(&LEVEL_DOC_VALUE.splines, second)
	for &branch in LEVEL_DOC_VALUE.spline_branches {
		if branch.from_spline == spline_id && branch.from_point > point_index {
			branch.from_spline = new_id
			branch.from_point -= point_index
		}
		if branch.to_spline == spline_id && branch.to_point > point_index {
			branch.to_spline = new_id
			branch.to_point -= point_index
		}
	}
	after := level_spline_clone_list(LEVEL_DOC_VALUE.splines[:], EXT.allocator)
	after_branches := level_spline_branch_clone_list(LEVEL_DOC_VALUE.spline_branches[:], EXT.allocator)
	_ = level_undo_push_spline_snapshot(
		before, after, before_branches, after_branches, "Split spline",
	)
	level_touch_authoring()
	_ = level_spline_selection_set(spline_id, point_index)
	return true
}

@(private)
level_spline_join_selected :: proc() -> bool {
	level_spline_selection_prune()
	index := level_spline_index_by_id(LEVEL.selected_spline_id)
	if index < 0 do return false
	splines := &LEVEL_DOC_VALUE.splines
	if len(splines^) < 2 do return false
	target := &splines^[index]
	if target.closed || len(target.points) == 0 do return false
	target_id := target.id
	target_last := level_spline_point_world(target, target.points[len(target.points) - 1])
	best_other := -1
	best_distance := f32(0)
	best_reverse := false
	for &other, other_index in splines^ {
		if other.id == target_id || other.closed || len(other.points) == 0 do continue
		first := level_spline_point_world(&other, other.points[0])
		last := level_spline_point_world(&other, other.points[len(other.points) - 1])
		distance := mth.vec3_len(first - target_last)
		reverse := false
		if len(other.points) > 1 {
			last_distance := mth.vec3_len(last - target_last)
			if last_distance < distance {
				distance = last_distance
				reverse = true
			}
		}
		if best_other < 0 || distance < best_distance {
			best_other = other_index
			best_distance = distance
			best_reverse = reverse
		}
	}
	if best_other < 0 do return false
	other_id := splines^[best_other].id
	other_count := len(splines^[best_other].points)
	before := level_spline_clone_list(splines^[:], EXT.allocator)
	before_branches := level_spline_branch_clone_list(LEVEL_DOC_VALUE.spline_branches[:], EXT.allocator)
	target = &splines^[index]
	other := &splines^[best_other]
	target_last_index := len(target.points) - 1
	if !level_spline_join(target, other, best_reverse, EXT.allocator) {
		level_spline_free_list(before, EXT.allocator)
		level_spline_branch_free_list(before_branches, EXT.allocator)
		return false
	}
	remove_index := level_spline_index_by_id(other_id)
	if remove_index < 0 {
		level_spline_free_list(before, EXT.allocator)
		level_spline_branch_free_list(before_branches, EXT.allocator)
		return false
	}
	level_spline_free(&splines^[remove_index], EXT.allocator)
	ordered_remove(splines, remove_index)
	for &branch in LEVEL_DOC_VALUE.spline_branches {
		if branch.from_spline == other_id {
			j := branch.from_point
			if other_count <= 1 {
				j = target_last_index
			} else if best_reverse {
				j = j == other_count - 1 ? target_last_index : target_last_index + (other_count - 1 - j)
			} else {
				j = j == 0 ? target_last_index : target_last_index + j
			}
			branch.from_spline = target_id
			branch.from_point = j
		}
		if branch.to_spline == other_id {
			j := branch.to_point
			if other_count <= 1 {
				j = target_last_index
			} else if best_reverse {
				j = j == other_count - 1 ? target_last_index : target_last_index + (other_count - 1 - j)
			} else {
				j = j == 0 ? target_last_index : target_last_index + j
			}
			branch.to_spline = target_id
			branch.to_point = j
		}
	}
	after := level_spline_clone_list(splines^[:], EXT.allocator)
	after_branches := level_spline_branch_clone_list(LEVEL_DOC_VALUE.spline_branches[:], EXT.allocator)
	_ = level_undo_push_spline_snapshot(
		before, after, before_branches, after_branches, "Join splines",
	)
	level_touch_authoring()
	_ = level_spline_selection_set(target_id, -1)
	return true
}

@(private)
level_spline_duplicate_selected :: proc() -> int {
	level_spline_selection_prune()
	index := level_spline_index_by_id(LEVEL.selected_spline_id)
	if index < 0 do return -1
	dupe := level_spline_clone(&LEVEL_DOC_VALUE.splines[index], EXT.allocator)
	dupe.id = level_id_next()
	level_spline_offset(&dupe, {4, 0, 0})
	append(&LEVEL_DOC_VALUE.splines, dupe)
	level_touch_authoring()
	new_index := len(LEVEL_DOC_VALUE.splines) - 1
	_ = level_undo_push_spline_add(new_index)
	level_brush_selection_clear()
	_ = level_spline_selection_set(dupe.id, -1)
	if ep := EXT.ep; ep != nil && ep.clear_selection != nil {
		ep.clear_selection(ep.instance)
	}
	return new_index
}

@(private)
level_spline_offset_selected :: proc() -> bool {
	level_spline_selection_prune()
	index := level_spline_index_by_id(LEVEL.selected_spline_id)
	if index < 0 do return false
	offset := [3]f32 {
		level_spline_field_f32(LEVEL.spline_offset[0], 0),
		level_spline_field_f32(LEVEL.spline_offset[1], 0),
		level_spline_field_f32(LEVEL.spline_offset[2], 0),
	}
	if abs(offset[0]) <= 1e-6 && abs(offset[1]) <= 1e-6 && abs(offset[2]) <= 1e-6 do return false
	spline := &LEVEL_DOC_VALUE.splines[index]
	if len(LEVEL_DOC_VALUE.spline_branches) > 0 {
		spline_id := spline.id
		before_all := level_spline_clone_list(LEVEL_DOC_VALUE.splines[:], EXT.allocator)
		before_branches := level_spline_branch_clone_list(LEVEL_DOC_VALUE.spline_branches[:], EXT.allocator)
		level_spline_offset(spline, offset)
		_ = level_spline_branch_propagate(
			LEVEL_DOC_VALUE.splines[:], LEVEL_DOC_VALUE.spline_branches[:],
			spline_id, -1, nil, true,
		)
		after_all := level_spline_clone_list(LEVEL_DOC_VALUE.splines[:], EXT.allocator)
		after_branches := level_spline_branch_clone_list(LEVEL_DOC_VALUE.spline_branches[:], EXT.allocator)
		_ = level_undo_push_spline_snapshot(
			before_all, after_all, before_branches, after_branches, "Offset spline",
		)
		return true
	}
	before := level_spline_clone(spline, EXT.allocator)
	level_spline_offset(spline, offset)
	level_spline_push_difference(before, spline, "Offset spline")
	return true
}

@(private)
level_spline_offset_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	if !level_spline_offset_selected() {
		level_log("splines: select a spline and enter a nonzero offset\n", true)
	}
}

@(private)
level_spline_single_selected_point :: proc() -> (spline_index, point_index: int, ok: bool) {
	level_spline_selection_prune()
	if level_spline_point_selection_count() != 1 do return -1, -1, false
	spline_index = level_spline_index_by_id(LEVEL.selected_spline_id)
	point_index = LEVEL.selected_spline_point
	if spline_index < 0 || point_index < 0 ||
	   point_index >= len(LEVEL_DOC_VALUE.splines[spline_index].points) {
		return -1, -1, false
	}
	return spline_index, point_index, true
}

// level_spline_branch_selected creates a new spline attached to the selected
// point and records the branch link; undo restores both spline and branch lists.
@(private)
level_spline_branch_selected :: proc() -> (new_index: int, ok: bool) {
	source_index, anchor_index, valid := level_spline_single_selected_point()
	if !valid do return -1, false
	source := &LEVEL_DOC_VALUE.splines[source_index]
	source_id := source.id
	point := source.points[anchor_index]
	anchor_world := level_spline_point_world(source, point)
	direction: [3]f32
	out_world := level_spline_tangent_world(source, point.out_tangent)
	if mth.vec3_len(out_world) > LEVEL_SPLINE_EPSILON {
		direction = mth.vec3_norm(out_world)
	} else {
		in_world := level_spline_tangent_world(source, point.in_tangent)
		if mth.vec3_len(in_world) > LEVEL_SPLINE_EPSILON {
			direction = -mth.vec3_norm(in_world)
		} else {
			direction = {1, 0, 0}
		}
	}
	width := point.width > 0 ? point.width : f32(1)

	before := level_spline_clone_list(LEVEL_DOC_VALUE.splines[:], EXT.allocator)
	before_branches := level_spline_branch_clone_list(LEVEL_DOC_VALUE.spline_branches[:], EXT.allocator)
	points := make([dynamic]LEVEL_SPLINE_POINT, 0, 3, EXT.allocator)
	handle := f32(2.0)
	for step in 0 ..< 3 {
		p := level_spline_default_point(anchor_world + direction * (f32(step) * 3.0))
		p.in_tangent = direction * -handle
		p.out_tangent = direction * handle
		p.tangent_mode = .Aligned
		p.width = width
		p.roll = 0
		append(&points, p)
	}
	new_id := level_id_next()
	append(&LEVEL_DOC_VALUE.splines, LEVEL_SPLINE{
		id       = new_id,
		space    = .World,
		rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
		points   = points,
	})
	level_touch_authoring()
	if _, added := level_spline_branch_add(
		&LEVEL_DOC_VALUE.spline_branches,
		LEVEL_DOC_VALUE.splines[:],
		source_id, anchor_index,
		new_id, 0,
		EXT.allocator,
	); !added {
		level_spline_clear(&LEVEL_DOC_VALUE.splines, EXT.allocator)
		LEVEL_DOC_VALUE.splines = make([dynamic]LEVEL_SPLINE, 0, len(before), EXT.allocator)
		for &spline in before do append(&LEVEL_DOC_VALUE.splines, level_spline_clone(&spline, EXT.allocator))
		level_spline_free_list(before, EXT.allocator)
		level_spline_branch_free_list(before_branches, EXT.allocator)
		return -1, false
	}
	new_index = len(LEVEL_DOC_VALUE.splines) - 1
	after := level_spline_clone_list(LEVEL_DOC_VALUE.splines[:], EXT.allocator)
	after_branches := level_spline_branch_clone_list(LEVEL_DOC_VALUE.spline_branches[:], EXT.allocator)
	_ = level_undo_push_spline_snapshot(
		before, after, before_branches, after_branches, "Branch spline",
	)
	level_brush_selection_clear()
	_ = level_spline_selection_set(new_id, 0)
	if ep := EXT.ep; ep != nil && ep.clear_selection != nil {
		ep.clear_selection(ep.instance)
	}
	return new_index, true
}

@(private)
level_spline_branch_connect_selected :: proc() -> bool {
	source_index, anchor_index, valid := level_spline_single_selected_point()
	if !valid do return false
	radius := level_spline_field_f32(LEVEL.spline_branch_radius, 5.0)
	if !(radius > 0) do radius = 5.0
	source := &LEVEL_DOC_VALUE.splines[source_index]
	source_id := source.id
	source_world := level_spline_point_world(source, source.points[anchor_index])
	best_spline := -1
	best_point := -1
	best_distance := radius + LEVEL_SPLINE_EPSILON
	for &other, other_index in LEVEL_DOC_VALUE.splines {
		if other.id == source_id do continue
		for point, point_index in other.points {
			if level_spline_branch_duplicate(
				LEVEL_DOC_VALUE.spline_branches[:],
				source_id, anchor_index, other.id, point_index,
			) {
				continue
			}
			world := level_spline_point_world(&other, point)
			distance := mth.vec3_len(world - source_world)
			if distance <= best_distance {
				best_distance = distance
				best_spline = other_index
				best_point = point_index
			}
		}
	}
	if best_spline < 0 || best_point < 0 do return false
	target_id := LEVEL_DOC_VALUE.splines[best_spline].id
	target_original_point := LEVEL_DOC_VALUE.splines[best_spline].points[best_point]
	before := level_spline_clone_list(LEVEL_DOC_VALUE.splines[:], EXT.allocator)
	before_branches := level_spline_branch_clone_list(LEVEL_DOC_VALUE.spline_branches[:], EXT.allocator)
	if _, added := level_spline_branch_add(
		&LEVEL_DOC_VALUE.spline_branches,
		LEVEL_DOC_VALUE.splines[:],
		source_id, anchor_index,
		target_id, best_point,
		EXT.allocator,
	); !added {
		level_spline_free_list(before, EXT.allocator)
		level_spline_branch_free_list(before_branches, EXT.allocator)
		return false
	}
	// branch_add welds `to` onto `from` for kernel callers; for the selected-point
	// connect action the selected point snaps onto the untouched nearest target.
	if best_spline >= 0 && best_spline < len(LEVEL_DOC_VALUE.splines) {
		LEVEL_DOC_VALUE.splines[best_spline].points[best_point] = target_original_point
		target_world := level_spline_point_world(
			&LEVEL_DOC_VALUE.splines[best_spline], target_original_point,
		)
		if source_now := level_spline_index_by_id(source_id); source_now >= 0 {
			source_spline := &LEVEL_DOC_VALUE.splines[source_now]
			if anchor_index >= 0 && anchor_index < len(source_spline.points) {
				source_spline.points[anchor_index].position =
					level_spline_position_to_space(source_spline, target_world)
				level_touch_authoring()
			}
		}
	}
	after := level_spline_clone_list(LEVEL_DOC_VALUE.splines[:], EXT.allocator)
	after_branches := level_spline_branch_clone_list(LEVEL_DOC_VALUE.spline_branches[:], EXT.allocator)
	_ = level_undo_push_spline_snapshot(
		before, after, before_branches, after_branches, "Connect spline branch",
	)
	return true
}

@(private)
level_spline_branch_disconnect_selected :: proc() -> bool {
	source_index, anchor_index, valid := level_spline_single_selected_point()
	if !valid do return false
	source_id := LEVEL_DOC_VALUE.splines[source_index].id
	if level_spline_branch_incident_count(
		LEVEL_DOC_VALUE.spline_branches[:], source_id, anchor_index,
	) <= 0 {
		return false
	}
	before := level_spline_clone_list(LEVEL_DOC_VALUE.splines[:], EXT.allocator)
	before_branches := level_spline_branch_clone_list(LEVEL_DOC_VALUE.spline_branches[:], EXT.allocator)
	_ = level_spline_branch_remove_incident(
		&LEVEL_DOC_VALUE.spline_branches, source_id, anchor_index,
	)
	after := level_spline_clone_list(LEVEL_DOC_VALUE.splines[:], EXT.allocator)
	after_branches := level_spline_branch_clone_list(LEVEL_DOC_VALUE.spline_branches[:], EXT.allocator)
	_ = level_undo_push_spline_snapshot(
		before, after, before_branches, after_branches, "Disconnect spline point",
	)
	return true
}

@(private)
level_spline_branch_sync_selected :: proc() -> bool {
	source_index, anchor_index, valid := level_spline_single_selected_point()
	if !valid do return false
	source_id := LEVEL_DOC_VALUE.splines[source_index].id
	if len(LEVEL_DOC_VALUE.spline_branches) <= 0 do return false
	before := level_spline_clone_list(LEVEL_DOC_VALUE.splines[:], EXT.allocator)
	before_branches := level_spline_branch_clone_list(LEVEL_DOC_VALUE.spline_branches[:], EXT.allocator)
	updated := level_spline_branch_propagate(
		LEVEL_DOC_VALUE.splines[:], LEVEL_DOC_VALUE.spline_branches[:],
		source_id, anchor_index, nil, false,
	)
	if updated <= 0 {
		level_spline_free_list(before, EXT.allocator)
		level_spline_branch_free_list(before_branches, EXT.allocator)
		return false
	}
	after := level_spline_clone_list(LEVEL_DOC_VALUE.splines[:], EXT.allocator)
	after_branches := level_spline_branch_clone_list(LEVEL_DOC_VALUE.spline_branches[:], EXT.allocator)
	_ = level_undo_push_spline_snapshot(
		before, after, before_branches, after_branches, "Sync spline network",
	)
	return true
}

@(private)
level_spline_branch_add_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	if _, ok := level_spline_branch_selected(); !ok {
		level_log("splines: select one spline point to branch from\n", true)
		return
	}
	level_log(fmt.tprintf("splines: branched (%d branches)\n", len(LEVEL_DOC_VALUE.spline_branches)), true)
}

@(private)
level_spline_branch_connect_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	if !level_spline_branch_connect_selected() {
		level_log("splines: no other spline point within the branch connect radius\n", true)
		return
	}
	level_log(fmt.tprintf("splines: connected branch (%d branches)\n", len(LEVEL_DOC_VALUE.spline_branches)), true)
}

@(private)
level_spline_branch_disconnect_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	if !level_spline_branch_disconnect_selected() {
		level_log("splines: select a linked spline point to disconnect\n", true)
	}
}

@(private)
level_spline_branch_sync_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	if !level_spline_branch_sync_selected() {
		level_log("splines: select a linked spline point to sync its network\n", true)
	}
}

@(private)
level_spline_delete_selected :: proc() -> bool {
	level_spline_selection_prune()
	index := level_spline_index_by_id(LEVEL.selected_spline_id)
	if index < 0 do return false
	spline_id := LEVEL_DOC_VALUE.splines[index].id
	has_branches := false
	for branch in LEVEL_DOC_VALUE.spline_branches {
		if branch.from_spline == spline_id || branch.to_spline == spline_id {
			has_branches = true
			break
		}
	}
	if has_branches {
		before := level_spline_clone_list(LEVEL_DOC_VALUE.splines[:], EXT.allocator)
		before_branches := level_spline_branch_clone_list(LEVEL_DOC_VALUE.spline_branches[:], EXT.allocator)
		_ = level_spline_branch_remove_for_spline(&LEVEL_DOC_VALUE.spline_branches, spline_id)
		level_spline_remove_at(&LEVEL_DOC_VALUE.splines, index, EXT.allocator)
		after := level_spline_clone_list(LEVEL_DOC_VALUE.splines[:], EXT.allocator)
		after_branches := level_spline_branch_clone_list(LEVEL_DOC_VALUE.spline_branches[:], EXT.allocator)
		_ = level_undo_push_spline_snapshot(
			before, after, before_branches, after_branches, "Delete spline",
		)
	} else {
		_ = level_undo_push_spline_remove(index)
		level_spline_remove_at(&LEVEL_DOC_VALUE.splines, index, EXT.allocator)
	}
	level_spline_selection_clear()
	LEVEL.hierarchy_selected = -1
	level_tree_set_selected(LEVEL.hierarchy_tree, -1)
	return true
}

@(private)
level_spline_snap_selected_point :: proc() -> bool {
	level_spline_selection_prune()
	index := level_spline_index_by_id(LEVEL.selected_spline_id)
	if index < 0 do return false
	spline := &LEVEL_DOC_VALUE.splines[index]
	if level_spline_point_selection_count() <= 0 do return false
	has_branches := len(LEVEL_DOC_VALUE.spline_branches) > 0
	before_all: []LEVEL_SPLINE
	before_branches: []LEVEL_SPLINE_BRANCH
	before := LEVEL_SPLINE{}
	if has_branches {
		before_all = level_spline_clone_list(LEVEL_DOC_VALUE.splines[:], EXT.allocator)
		before_branches = level_spline_branch_clone_list(LEVEL_DOC_VALUE.spline_branches[:], EXT.allocator)
	} else {
		before = level_spline_clone(spline, EXT.allocator)
	}
	snapped := 0
	for i in 0 ..< len(spline.points) {
		if !level_spline_point_selected(i) do continue
		point := &spline.points[i]
		world := level_spline_point_world(spline, point^)
		height, ok := level_terrain_height_at(&LEVEL_DOC_VALUE.terrain, world.x, world.z)
		if !ok do continue
		new_world := [3]f32{world.x, height, world.z}
		if spline.space == .Local {
			inverse := mth.quat_conjugate(level_brush_quat_normalize(spline.rotation))
			point.position = brush_quat_rotate(inverse, new_world - spline.position)
		} else {
			point.position = new_world
		}
		snapped += 1
	}
	if snapped == 0 {
		if has_branches {
			level_spline_free_list(before_all, EXT.allocator)
			level_spline_branch_free_list(before_branches, EXT.allocator)
		} else {
			level_spline_free(&before, EXT.allocator)
		}
		return false
	}
	label := snapped > 1 ? "Snap spline points to terrain" : "Snap spline point to terrain"
	if has_branches {
		spline_id := spline.id
		moved := make([dynamic]int, 0, snapped, context.temp_allocator)
		defer delete(moved)
		for i in 0 ..< len(spline.points) {
			if level_spline_point_selected(i) do append(&moved, i)
		}
		_ = level_spline_branch_propagate(
			LEVEL_DOC_VALUE.splines[:], LEVEL_DOC_VALUE.spline_branches[:],
			spline_id, -1, moved[:], false,
		)
		after_all := level_spline_clone_list(LEVEL_DOC_VALUE.splines[:], EXT.allocator)
		after_branches := level_spline_branch_clone_list(LEVEL_DOC_VALUE.spline_branches[:], EXT.allocator)
		_ = level_undo_push_spline_snapshot(
			before_all, after_all, before_branches, after_branches, label,
		)
	} else {
		level_spline_push_difference(before, spline, label)
	}
	level_touch_authoring()
	return true
}

@(private)
level_spline_field_f32 :: proc(widget: u64, fallback: f32) -> f32 {
	if widget == 0 do return fallback
	buf: [32]u8
	text := strings.trim_space(level_get_text(widget, buf[:]))
	if len(text) == 0 do return fallback
	if parsed, ok := strconv.parse_f32(text); ok do return parsed
	return fallback
}

@(private)
level_spline_snap_selected_point_to_mesh :: proc() -> bool {
	level_spline_selection_prune()
	index := level_spline_index_by_id(LEVEL.selected_spline_id)
	if index < 0 do return false
	spline := &LEVEL_DOC_VALUE.splines[index]
	if level_spline_point_selection_count() <= 0 do return false
	radius := level_spline_field_f32(LEVEL.spline_mesh_radius, 1.0)
	if !(radius > 0) do radius = 1.0
	has_branches := len(LEVEL_DOC_VALUE.spline_branches) > 0
	before_all: []LEVEL_SPLINE
	before_branches: []LEVEL_SPLINE_BRANCH
	before := LEVEL_SPLINE{}
	if has_branches {
		before_all = level_spline_clone_list(LEVEL_DOC_VALUE.splines[:], EXT.allocator)
		before_branches = level_spline_branch_clone_list(LEVEL_DOC_VALUE.spline_branches[:], EXT.allocator)
	} else {
		before = level_spline_clone(spline, EXT.allocator)
	}
	snapped := 0
	for i in 0 ..< len(spline.points) {
		if !level_spline_point_selected(i) do continue
		if level_spline_snap_point_to_mesh(
			spline, i, &LEVEL_DOC_VALUE.surface, radius, EXT.allocator,
		) {
			snapped += 1
		}
	}
	if snapped == 0 {
		if has_branches {
			level_spline_free_list(before_all, EXT.allocator)
			level_spline_branch_free_list(before_branches, EXT.allocator)
		} else {
			level_spline_free(&before, EXT.allocator)
		}
		return false
	}
	label := snapped > 1 ? "Snap spline points to primitive mesh" : "Snap spline point to primitive mesh"
	if has_branches {
		spline_id := spline.id
		moved := make([dynamic]int, 0, snapped, context.temp_allocator)
		defer delete(moved)
		for i in 0 ..< len(spline.points) {
			if level_spline_point_selected(i) do append(&moved, i)
		}
		_ = level_spline_branch_propagate(
			LEVEL_DOC_VALUE.splines[:], LEVEL_DOC_VALUE.spline_branches[:],
			spline_id, -1, moved[:], false,
		)
		after_all := level_spline_clone_list(LEVEL_DOC_VALUE.splines[:], EXT.allocator)
		after_branches := level_spline_branch_clone_list(LEVEL_DOC_VALUE.spline_branches[:], EXT.allocator)
		_ = level_undo_push_spline_snapshot(
			before_all, after_all, before_branches, after_branches, label,
		)
	} else {
		level_spline_push_difference(before, spline, label)
	}
	return true
}

@(private)
level_spline_terrain_mode_selected :: proc() -> LEVEL_SPLINE_TERRAIN_MODE {
	if LEVEL.spline_terrain_mode == 0 do return .Flatten
	switch level_get_selected(LEVEL.spline_terrain_mode) {
	case 1: return .Raise
	case 2: return .Carve
	case 3: return .Smooth
	case 4: return .Restore
	}
	return .Flatten
}

// level_spline_apply_terrain_selected runs the selected corridor mode against the
// active terrain and records one deformation undo command.
@(private)
level_spline_apply_terrain_selected :: proc() -> (changed: int, ok: bool) {
	level_spline_selection_prune()
	index := level_spline_index_by_id(LEVEL.selected_spline_id)
	if index < 0 do return 0, false
	terrain := &LEVEL_DOC_VALUE.terrain
	if terrain.cells == 0 || terrain.heights == nil || terrain.source_tiled {
		return 0, false
	}
	spline := &LEVEL_DOC_VALUE.splines[index]
	mode := level_spline_terrain_mode_selected()
	width_scale := level_spline_field_f32(LEVEL.spline_terrain_width, 1.0)
	strength := level_spline_field_f32(LEVEL.spline_terrain_strength, 1.0)
	height_offset := level_spline_field_f32(LEVEL.spline_terrain_offset, 0)
	if !(width_scale > 0) do width_scale = 1.0
	if !(strength > 0) do strength = 1.0

	record := len(terrain.heights) <= LEVEL_UNDO_TERRAIN_MAX_SAMPLES
	before: []f32
	if record do before = level_undo_copy_f32(terrain.heights, EXT.allocator)
	changed_count, applied := level_spline_apply_terrain(
		terrain, spline, mode, width_scale, strength, height_offset, EXT.allocator,
	)
	if !applied || changed_count == 0 {
		if before != nil do delete(before, EXT.allocator)
		return 0, applied
	}
	if record {
		after := level_undo_copy_f32(terrain.heights, EXT.allocator)
		label := "Flatten terrain to spline"
		#partial switch mode {
		case .Raise: label = "Raise terrain to spline"
		case .Carve: label = "Carve terrain to spline"
		case .Smooth: label = "Smooth terrain corridor"
		case .Restore: label = "Restore terrain along spline"
		}
		_ = level_undo_push_terrain(before, after, terrain.region_id, label)
	}
	_ = level_terrain_save_delta_sidecar(terrain, EXT.allocator)
	LEVEL.terrain_status_key = ~u64(0)
	return changed_count, true
}

// level_spline_paint_splat_selected paints the configured splat layer along the
// selected spline corridor and records one splat undo command.
@(private)
level_spline_paint_splat_selected :: proc() -> (changed: int, ok: bool) {
	level_spline_selection_prune()
	index := level_spline_index_by_id(LEVEL.selected_spline_id)
	if index < 0 do return 0, false
	terrain := &LEVEL_DOC_VALUE.terrain
	if terrain.cells == 0 || terrain.source_tiled do return 0, false
	splat := &terrain.splat
	if splat.texels == nil || splat.width == 0 || splat.height == 0 do return 0, false
	spline := &LEVEL_DOC_VALUE.splines[index]
	width_scale := level_spline_field_f32(LEVEL.spline_terrain_width, 1.0)
	strength := level_spline_field_f32(LEVEL.spline_terrain_strength, 1.0)
	if !(width_scale > 0) do width_scale = 1.0
	if !(strength > 0) do strength = 1.0
	layer_value := int(level_spline_field_f32(LEVEL.spline_splat_layer, 1))
	layer_value = clamp(layer_value, 1, LEVEL_SPLAT_MAX_LAYERS - 1)
	layer := u8(layer_value)

	record := len(splat.texels) <= LEVEL_UNDO_SPLAT_MAX_BYTES
	before: []u8
	if record do before = level_undo_copy_u8(splat.texels, EXT.allocator)
	changed_count, applied := level_spline_paint_splat(
		terrain, spline, layer, width_scale, strength, EXT.allocator,
	)
	if !applied || changed_count == 0 {
		if before != nil do delete(before, EXT.allocator)
		return 0, applied
	}
	if record {
		after := level_undo_copy_u8(splat.texels, EXT.allocator)
		_ = level_undo_push_splat(before, after, terrain.region_id)
	}
	LEVEL.splat_status_key = ~u64(0)
	return changed_count, true
}

// level_spline_clear_splat_selected erases the configured splat layer along the
// selected spline corridor and records one splat undo command.
@(private)
level_spline_clear_splat_selected :: proc() -> (changed: int, ok: bool) {
	level_spline_selection_prune()
	index := level_spline_index_by_id(LEVEL.selected_spline_id)
	if index < 0 do return 0, false
	terrain := &LEVEL_DOC_VALUE.terrain
	if terrain.cells == 0 || terrain.source_tiled do return 0, false
	splat := &terrain.splat
	if splat.texels == nil || splat.width == 0 || splat.height == 0 do return 0, false
	spline := &LEVEL_DOC_VALUE.splines[index]
	width_scale := level_spline_field_f32(LEVEL.spline_terrain_width, 1.0)
	strength := level_spline_field_f32(LEVEL.spline_terrain_strength, 1.0)
	if !(width_scale > 0) do width_scale = 1.0
	if !(strength > 0) do strength = 1.0
	layer_value := int(level_spline_field_f32(LEVEL.spline_splat_layer, 1))
	layer_value = clamp(layer_value, 1, LEVEL_SPLAT_MAX_LAYERS - 1)
	layer := u8(layer_value)

	record := len(splat.texels) <= LEVEL_UNDO_SPLAT_MAX_BYTES
	before: []u8
	if record do before = level_undo_copy_u8(splat.texels, EXT.allocator)
	changed_count, applied := level_spline_clear_splat(
		terrain, spline, layer, width_scale, strength, EXT.allocator,
	)
	if !applied || changed_count == 0 {
		if before != nil do delete(before, EXT.allocator)
		return 0, applied
	}
	if record {
		after := level_undo_copy_u8(splat.texels, EXT.allocator)
		_ = level_undo_push_splat(before, after, terrain.region_id, "Clear splat along spline")
	}
	LEVEL.splat_status_key = ~u64(0)
	return changed_count, true
}

@(private)
level_spline_add_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	if level_spline_add_default_entry() < 0 {
		level_log("splines: open a level first\n", true)
		return
	}
	level_log(fmt.tprintf("splines: added spline (%d splines)\n", len(LEVEL_DOC_VALUE.splines)), true)
}

@(private)
level_spline_add_point_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	if level_spline_extend_selected() < 0 do level_log("splines: select a spline first\n", true)
}

@(private)
level_spline_delete_point_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	if !level_spline_delete_selected_point() do level_log("splines: select a spline point first\n", true)
}

@(private)
level_spline_close_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	if !level_spline_toggle_closed() do level_log("splines: select a spline first\n", true)
}

@(private)
level_spline_reverse_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	if !level_spline_reverse_selected() do level_log("splines: select a spline first\n", true)
}

@(private)
level_spline_split_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	if !level_spline_split_selected() {
		level_log("splines: select an interior point on an open spline\n", true)
	}
}

@(private)
level_spline_join_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	if !level_spline_join_selected() {
		level_log("splines: select an open spline with another open spline to join\n", true)
	}
}

@(private)
level_spline_snap_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	if !level_spline_snap_selected_point() {
		level_log("splines: select a point over the active terrain\n", true)
	}
}

@(private)
level_spline_snap_mesh_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	if !level_spline_snap_selected_point_to_mesh() {
		level_log("splines: select a point near a visible primitive surface\n", true)
	}
}

@(private)
level_spline_apply_terrain_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	changed, ok := level_spline_apply_terrain_selected()
	if !ok {
		level_log("splines: select a spline over materialized terrain\n", true)
		return
	}
	if changed == 0 {
		level_log("splines: terrain already matches the spline corridor\n", true)
		return
	}
	level_log(fmt.tprintf("splines: updated %d terrain sample(s) from the spline\n", changed), true)
}

@(private)
level_spline_paint_splat_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	changed, ok := level_spline_paint_splat_selected()
	if !ok {
		level_log("splines: select a spline over materialized terrain with a splat map\n", true)
		return
	}
	if changed == 0 {
		level_log("splines: splat corridor already matches the selected layer\n", true)
		return
	}
	level_log(fmt.tprintf("splines: painted %d splat texel(s) along the spline\n", changed), true)
}

@(private)
level_spline_clear_splat_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	changed, ok := level_spline_clear_splat_selected()
	if !ok {
		level_log("splines: select a spline over materialized terrain with a splat map\n", true)
		return
	}
	if changed == 0 {
		level_log("splines: no selected splat layer texels along the corridor\n", true)
		return
	}
	level_log(fmt.tprintf("splines: cleared %d splat texel(s) along the spline\n", changed), true)
}

@(private)
level_spline_duplicate_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	if level_spline_duplicate_selected() < 0 do level_log("splines: select a spline first\n", true)
}

@(private)
level_spline_delete_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	if !level_spline_delete_selected() do level_log("splines: select a spline first\n", true)
}

@(private)
level_preview_mode_active :: proc() -> bool {
	ep := EXT.ep
	if ep == nil || ep.preview_mode == nil do return false
	return ep.preview_mode(ep.instance)
}

// level_clear_selection_for_preview drops every level authoring selection when
// another tool's map-free preview takes over the viewport, matching the editor
// rule that switching viewports deselects the previous viewport's objects.
@(private)
level_clear_selection_for_preview :: proc() {
	level_brush_selection_clear()
	level_spline_selection_clear()
	level_pcg_selection_clear()
	level_prefab_selection_clear()
	level_socket_selection_clear()
	LEVEL.hierarchy_selected = -1
	level_tree_set_selected(LEVEL.hierarchy_tree, -1)
	if ep := EXT.ep; ep != nil && ep.clear_selection != nil {
		ep.clear_selection(ep.instance)
	}
}

// level_viewport_shown reports whether the Viewport tab is the active tab of
// the viewport cell and no other tool owns the map-free preview. A graph editor
// covering the cell or a map-free tool preview must suppress the world overlays,
// or its panels let the wireframes and terrain show through.
@(private)
level_viewport_shown :: proc() -> bool {
	if level_preview_mode_active() do return false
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
level_clear_spline_overlay :: proc(renderer: ^Core.Renderer_Service_ABI) {
	if LEVEL.spline_overlay_active && renderer.overlay_layer_lines_clear != nil {
		renderer.overlay_layer_lines_clear(1)
		LEVEL.spline_overlay_active = false
	}
}

@(private)
level_clear_overlays :: proc(renderer: ^Core.Renderer_Service_ABI) {
	level_clear_overlay_lines(renderer)
	level_clear_spline_overlay(renderer)
	if LEVEL.mesh_active && renderer.terrain_mesh_clear != nil {
		renderer.terrain_mesh_clear()
		LEVEL.mesh_active = false
	}
	LEVEL.mesh_hidden = false
	if LEVEL.brush_mesh_active && renderer.overlay_layer_mesh_clear != nil {
		renderer.overlay_layer_mesh_clear(1)
		LEVEL.brush_mesh_active = false
	}
	level_pcg_clear_overlay(renderer)
	level_socket_clear_overlay(renderer)
}

@(private)
level_free_brush_wire :: proc() {
	level_brush_edit_release()
	level_brush_viewport_release()
	level_brush_handle_release()
	level_material_palette_free()
	delete(LEVEL.brush_viewport_start_states)
	LEVEL.brush_viewport_start_states = nil
	if LEVEL.spline_overlay_active && EXT.renderer != nil &&
	   EXT.renderer.overlay_layer_lines_clear != nil {
		EXT.renderer.overlay_layer_lines_clear(1)
	}
	LEVEL.spline_overlay_active = false
	delete(LEVEL.brush_wire_vertices)
	delete(LEVEL.brush_wire_edges)
	delete(LEVEL.brush_wire_colors)
	LEVEL.brush_wire_vertices = nil
	LEVEL.brush_wire_edges = nil
	LEVEL.brush_wire_colors = nil
	LEVEL.brush_wire_revision = ~u64(0)
	LEVEL.brush_wire_selection_sig = ~u64(0)
	LEVEL_BRUSH_MESH_COUNT = 0
	LEVEL.brush_mesh_active = false
	LEVEL.brush_mesh_revision = ~u64(0)
}

@(private)
level_material_palette_free :: proc() {
	for name in LEVEL.material_palette do delete(name, EXT.allocator)
	delete(LEVEL.material_palette)
	LEVEL.material_palette = nil
	LEVEL.material_palette_loaded = false
}

// level_material_palette_refresh reloads the material names shown by the face
// material picker from the project's materials.bmat. Missing files leave the
// palette empty so the picker still offers only the brush-material entry.
@(private)
level_material_palette_refresh :: proc() {
	if EXT.allocator.procedure == nil do return
	for name in LEVEL.material_palette do delete(name, EXT.allocator)
	if LEVEL.material_palette == nil {
		LEVEL.material_palette = make([dynamic]string, 0, 16, EXT.allocator)
	} else {
		clear(&LEVEL.material_palette)
	}
	LEVEL.material_palette_loaded = true

	root, root_ok := level_asset_output_root(context.temp_allocator)
	if !root_ok do return
	path, join_err := filepath.join({root, "materials", "materials.bmat"}, context.temp_allocator)
	if join_err != nil do return
	data, read_err := os.read_entire_file(path, EXT.allocator)
	if read_err != nil do return
	defer delete(data, EXT.allocator)
	view, parsed := formats.bmat_view_parse(data, EXT.allocator)
	if !parsed do return
	defer formats.bmat_view_destroy(&view)
	for &material in view.materials {
		name := formats.bmat_material_name(&view, &material)
		if len(name) == 0 do continue
		duplicate := false
		for existing in LEVEL.material_palette {
			if existing == name {
				duplicate = true
				break
			}
		}
		if !duplicate {
			append(&LEVEL.material_palette, strings.clone(name, EXT.allocator))
		}
	}
}

@(private)
LEVEL_MATERIAL_ITEM_CAP :: 64

// level_brush_material_items builds the face material picker entries: the
// brush-material fallback, every project material, and the face's custom
// material when it is not in the library. `selected` is the entry matching
// `face_material` and `sig` changes only when the entry list changes.
@(private)
level_brush_material_items :: proc(
	face_material: string,
) -> (names: [dynamic]string, selected: i32, sig: u64) {
	names = make([dynamic]string, 0, 16, context.temp_allocator)
	append(&names, "(primitive material)")
	sig = u64(14695981039346656037)
	for name in names {
		for c in name do sig = (sig ~ u64(c)) * 1099511628211
	}
	selected = 0
	for name in LEVEL.material_palette {
		if len(names) >= LEVEL_MATERIAL_ITEM_CAP - 1 do break
		append(&names, name)
		if len(face_material) > 0 && name == face_material do selected = i32(len(names) - 1)
		for c in name do sig = (sig ~ u64(c)) * 1099511628211
	}
	if len(face_material) > 0 && selected == 0 && len(names) < LEVEL_MATERIAL_ITEM_CAP {
		append(&names, face_material)
		selected = i32(len(names) - 1)
		for c in face_material do sig = (sig ~ u64(c)) * 1099511628211
	}
	return
}

// Preview colours for faces without an explicit material: deterministic
// per-material tints make face assignment visible in the solid preview.
@(private)
LEVEL_BRUSH_PREVIEW_COLOURS := [?][4]f32 {
	{0.86, 0.62, 0.28, 1},
	{0.55, 0.72, 0.86, 1},
	{0.74, 0.57, 0.86, 1},
	{0.62, 0.82, 0.55, 1},
	{0.88, 0.55, 0.55, 1},
	{0.86, 0.80, 0.45, 1},
}

@(private)
level_brush_material_preview_color :: proc(material: string, fallback: [4]f32) -> [4]f32 {
	if len(material) == 0 do return fallback
	hash := u64(14695981039346656037)
	for c in material do hash = (hash ~ u64(c)) * 1099511628211
	return LEVEL_BRUSH_PREVIEW_COLOURS[hash % u64(len(LEVEL_BRUSH_PREVIEW_COLOURS))]
}

@(private)
level_brush_preview_append_wire :: proc(topology: ^BRUSH_TOPOLOGY, color: [4]f32) {
	base := u32(len(LEVEL.brush_wire_vertices))
	for vertex in topology.vertices {
		append(&LEVEL.brush_wire_vertices, vertex)
		append(&LEVEL.brush_wire_colors, color)
	}
	for edge in topology.edges {
		append(&LEVEL.brush_wire_edges, [2]u32{base + edge[0], base + edge[1]})
	}
}

@(private)
level_brush_preview_append_solid_topology :: proc(topology: ^BRUSH_TOPOLOGY, color: [4]f32) {
	for face in topology.faces {
		if face.count < 3 || face.first < 0 do continue
		if int(face.first) + face.count > len(topology.indices) do continue
		first := topology.indices[face.first]
		for k in 1 ..< face.count - 1 {
			if LEVEL_BRUSH_MESH_COUNT + 3 > LEVEL_BRUSH_MESH_CAP do return
			for index in ([3]u32{first, topology.indices[face.first + k], topology.indices[face.first + k + 1]}) {
				p := topology.vertices[index]
				LEVEL_BRUSH_MESH_VERTS[LEVEL_BRUSH_MESH_COUNT] = {
					position = {p[0], p[1], p[2]},
					color    = color,
				}
				LEVEL_BRUSH_MESH_COUNT += 1
			}
		}
	}
}

// level_brush_preview_append_solid_faces builds the solid preview from the
// authored face records so per-face materials and the selected face show up.
@(private)
level_brush_preview_append_solid_faces :: proc(
	brush: ^LEVEL_BRUSH,
	base: [4]f32,
	selected: bool,
) {
	ff := &LEVEL.brush_face_fields
	for face in brush.faces {
		loop := brush_face_loop(brush, face)
		if len(loop) < 3 do continue
		material := len(face.material) > 0 ? face.material : brush.texture
		color := level_brush_material_preview_color(material, base)
		if selected {
			color = {color[0] * 1.2, color[1] * 1.2, color[2] * 1.2, 1}
		}
		face_selected := selected && face.id != 0 && ff.face_id == face.id &&
			(ff.face_brush_id == CoreEditor.LEVEL_OBJECT_ID_INVALID || ff.face_brush_id == brush.id)
		if face_selected do color = {1.9, 1.45, 0.3, 1}
		p0 := level_brush_local_to_world(brush, loop[0])
		for i in 1 ..< len(loop) - 1 {
			if LEVEL_BRUSH_MESH_COUNT + 3 > LEVEL_BRUSH_MESH_CAP do return
			p1 := level_brush_local_to_world(brush, loop[i])
			p2 := level_brush_local_to_world(brush, loop[i + 1])
			for point in ([3][3]f32{p0, p1, p2}) {
				LEVEL_BRUSH_MESH_VERTS[LEVEL_BRUSH_MESH_COUNT] = {
					position = point,
					color    = color,
				}
				LEVEL_BRUSH_MESH_COUNT += 1
			}
		}
	}
}

@(private)
level_brush_preview_append_mesh_wire :: proc(
	brush: ^LEVEL_BRUSH,
	mesh: ^LEVEL_MESH_PRIMITIVE,
	color: [4]f32,
) {
	base := u32(len(LEVEL.brush_wire_vertices))
	for local in mesh.positions {
		append(&LEVEL.brush_wire_vertices, level_brush_local_to_world(brush, local))
		append(&LEVEL.brush_wire_colors, color)
	}
	for edge in mesh.wire_edges {
		append(&LEVEL.brush_wire_edges, [2]u32{base + edge[0], base + edge[1]})
	}
}

@(private)
level_brush_preview_append_mesh_solid :: proc(
	brush: ^LEVEL_BRUSH,
	mesh: ^LEVEL_MESH_PRIMITIVE,
	color: [4]f32,
) {
	for i := 0; i + 2 < len(mesh.indices); i += 3 {
		if LEVEL_BRUSH_MESH_COUNT + 3 > LEVEL_BRUSH_MESH_CAP do return
		ia := mesh.indices[i]
		ib := mesh.indices[i + 1]
		ic := mesh.indices[i + 2]
		if int(ia) >= len(mesh.positions) || int(ib) >= len(mesh.positions) ||
		   int(ic) >= len(mesh.positions) {
			continue
		}
		for local in ([3][3]f32{mesh.positions[ia], mesh.positions[ib], mesh.positions[ic]}) {
			world := level_brush_local_to_world(brush, local)
			LEVEL_BRUSH_MESH_VERTS[LEVEL_BRUSH_MESH_COUNT] = {
				position = {world[0], world[1], world[2]},
				color    = color,
			}
			LEVEL_BRUSH_MESH_COUNT += 1
		}
	}
}

// level_brush_preview_selection_signature covers the inputs the brush preview
// needs beyond the authoring revision: which brushes are selected, the selected
// face and the active edit mode.
@(private)
level_brush_preview_selection_signature :: proc() -> u64 {
	sig := u64(len(LEVEL.selected_brush_ids))
	for id in LEVEL.selected_brush_ids do sig = (sig ~ u64(id)) * 0x100_0000_01B3
	sig = (sig ~ u64(LEVEL.brush_face_fields.face_id)) * 0x100_0000_01B3
	sig = (sig ~ u64(LEVEL.brush_select_mode)) * 0x100_0000_01B3
	return sig
}

@(private)
level_brush_preview_sync :: proc() {
	sel_sig := level_brush_preview_selection_signature()
	if LEVEL.brush_wire_revision == LEVEL_AUTHORING_REVISION &&
	   LEVEL.brush_wire_selection_sig == sel_sig {
		return
	}
	level_rebuild_brush_wire()
	LEVEL.brush_wire_selection_sig = sel_sig
}

// level_rebuild_brush_wire caches each brush's world-space edges. Deriving
// topology is too costly to repeat every frame, so it reruns only when the
// authoring revision changes.
@(private)
level_rebuild_brush_wire :: proc() {
	if LEVEL.brush_wire_vertices == nil {
		LEVEL.brush_wire_vertices = make([dynamic][3]f32, 0, 256, EXT.allocator)
		LEVEL.brush_wire_edges = make([dynamic][2]u32, 0, 256, EXT.allocator)
		LEVEL.brush_wire_colors = make([dynamic][4]f32, 0, 256, EXT.allocator)
	}
	clear(&LEVEL.brush_wire_vertices)
	clear(&LEVEL.brush_wire_edges)
	clear(&LEVEL.brush_wire_colors)

	LEVEL_BRUSH_MESH_COUNT = 0
	for &brush in LEVEL_DOC_VALUE.surface.brushes {
		if brush.hidden || !level_layer_object_visible(brush.id) do continue
		selected := level_brush_selection_has(brush.id)
		wire_color := selected ? [4]f32{1.7, 1.0, 0.3, 1} : [4]f32{0.55, 0.36, 0.17, 1}
		solid_base := selected ? [4]f32{0.8, 0.56, 0.28, 1} : [4]f32{0.58, 0.42, 0.24, 1}

		if level_brush_kind_is_mesh_primitive(brush.kind) {
			primitive, built := level_mesh_primitive_build(&brush, EXT.allocator)
			if !built {
				level_mesh_primitive_free(&primitive)
				continue
			}
			solid_color := level_brush_material_preview_color(brush.texture, solid_base)
			if selected {
				solid_color = {solid_color[0] * 1.2, solid_color[1] * 1.2, solid_color[2] * 1.2, 1}
			}
			level_brush_preview_append_mesh_wire(&brush, &primitive, wire_color)
			level_brush_preview_append_mesh_solid(&brush, &primitive, solid_color)
			level_mesh_primitive_free(&primitive)
			continue
		}

		if brush.kind == .Stairs {
			boxes := level_brush_stairs_boxes(&brush, EXT.allocator)
			defer delete(boxes, EXT.allocator)
			stairs_solid := level_brush_material_preview_color(brush.texture, solid_base)
			for &box in boxes {
				topology, error := level_brush_topology(&box, EXT.allocator)
				if error != .None {
					level_brush_topology_free(&topology)
					continue
				}
				level_brush_preview_append_wire(&topology, wire_color)
				level_brush_preview_append_solid_topology(&topology, stairs_solid)
				level_brush_topology_free(&topology)
			}
			continue
		}

		topology, error := level_brush_topology(&brush, EXT.allocator)
		if error != .None {
			level_brush_topology_free(&topology)
			continue
		}
		level_brush_preview_append_wire(&topology, wire_color)
		if len(brush.faces) > 0 {
			level_brush_preview_append_solid_faces(&brush, solid_base, selected)
		} else {
			level_brush_preview_append_solid_topology(&topology, solid_base)
		}
		level_brush_topology_free(&topology)
	}
	LEVEL.brush_wire_revision = LEVEL_AUTHORING_REVISION
	LEVEL.brush_wire_build += 1
}

// level_overlay_brush_handles draws sub-element handles for the single selected
// brush according to the active Edit mode: vertex crosses, edge midpoint
// diamonds with the selected edge highlighted, or face centroids with the
// selected face outline.
@(private)
level_overlay_brush_handles :: proc(count: ^int) {
	mode := LEVEL.brush_select_mode
	if mode == .Object || mode == .Pivot {
		for &brush in LEVEL_DOC_VALUE.surface.brushes {
			if brush.hidden || !level_layer_object_visible(brush.id) do continue
			selected := level_brush_selection_has(brush.id)
			if mode == .Object && !selected do continue
			color := selected ? [4]f32{2.6, 1.0, 0.25, 1} : [4]f32{0.4, 1.6, 2.2, 1}
			size := selected ? f32(0.16) : f32(0.09)
			pivot := brush.position
			level_overlay_line(count, pivot - {size, 0, 0}, pivot + {size, 0, 0}, color)
			level_overlay_line(count, pivot - {0, size, 0}, pivot + {0, size, 0}, color)
			level_overlay_line(count, pivot - {0, 0, size}, pivot + {0, 0, size}, color)
			level_overlay_line(
				count, pivot - {size, size, 0}, pivot + {size, size, 0}, color,
			)
			level_overlay_line(
				count, pivot - {size, -size, 0}, pivot + {size, -size, 0}, color,
			)
		}
		return
	}
	if len(LEVEL.selected_brush_ids) != 1 do return
	index := level_brush_index_by_id(LEVEL.selected_brush_ids[0])
	if index < 0 do return
	brush := &LEVEL_DOC_VALUE.surface.brushes[index]
	{
		pivot := brush.position
		color := [4]f32{1.0, 0.75, 0.25, 1}
		size := f32(0.07)
		level_overlay_line(count, pivot - {size, 0, 0}, pivot + {size, 0, 0}, color)
		level_overlay_line(count, pivot - {0, size, 0}, pivot + {0, size, 0}, color)
		level_overlay_line(count, pivot - {0, 0, size}, pivot + {0, 0, size}, color)
	}

	if mode == .Face {
		for face in brush.faces {
			centroid, centroid_ok := level_brush_face_centroid(brush, face)
			if !centroid_ok do continue
			selected := face.id != 0 && level_brush_elements_has_face(face.id)
			color := selected ? [4]f32{2.6, 1.0, 0.25, 1} : [4]f32{0.45, 1.5, 2.2, 1}
			size := selected ? f32(0.16) : f32(0.09)
			level_overlay_line(count, centroid - {size, 0, 0}, centroid + {size, 0, 0}, color)
			level_overlay_line(count, centroid - {0, size, 0}, centroid + {0, size, 0}, color)
			level_overlay_line(count, centroid - {0, 0, size}, centroid + {0, 0, size}, color)
			if selected {
				loop := brush_face_loop(brush, face)
				for i in 0 ..< len(loop) {
					a := level_brush_local_to_world(brush, loop[i])
					b := level_brush_local_to_world(brush, loop[(i + 1) % len(loop)])
					level_overlay_line(count, a, b, color)
				}
				u_axis := brush_quat_rotate(brush.rotation, face.uv_u)
				v_axis := brush_quat_rotate(brush.rotation, face.uv_v)
				u_len := math.sqrt(brush_dot3(u_axis, u_axis))
				v_len := math.sqrt(brush_dot3(v_axis, v_axis))
				if u_len > 1e-6 {
					u_axis = {u_axis[0] / u_len, u_axis[1] / u_len, u_axis[2] / u_len}
					level_overlay_line(count, centroid, centroid + u_axis * 0.35, {1.7, 0.35, 0.35, 1})
				}
				if v_len > 1e-6 {
					v_axis = {v_axis[0] / v_len, v_axis[1] / v_len, v_axis[2] / v_len}
					level_overlay_line(count, centroid, centroid + v_axis * 0.35, {0.35, 1.7, 0.45, 1})
				}
			}
		}
		return
	}

	topology, topo_error := level_brush_local_topology(brush, context.temp_allocator)
	defer if topo_error == .None do level_brush_topology_free(&topology)
	if topo_error != .None do return

	if mode == .Vertex {
		selected_vertex := int(LEVEL.brush_edit_fields.vertex_last)
		for vertex, vertex_index in topology.vertices {
			world := level_brush_local_to_world(brush, vertex)
			selected := level_brush_elements_has_vertex(vertex_index) ||
				vertex_index == selected_vertex
			color := selected ? [4]f32{2.6, 1.0, 0.25, 1} : [4]f32{0.4, 1.6, 2.2, 1}
			size := selected ? f32(0.14) : f32(0.08)
			level_overlay_line(count, world - {size, 0, 0}, world + {size, 0, 0}, color)
			level_overlay_line(count, world - {0, size, 0}, world + {0, size, 0}, color)
			level_overlay_line(count, world - {0, 0, size}, world + {0, 0, size}, color)
		}
		return
	}

	// Edge mode: highlight selected edges and mark every edge midpoint.
	selected_edge := int(LEVEL.brush_edit_fields.edge_last)
	for edge, edge_index in topology.edges {
		if int(edge[0]) >= len(topology.vertices) || int(edge[1]) >= len(topology.vertices) {
			continue
		}
		a_world := level_brush_local_to_world(brush, topology.vertices[edge[0]])
		b_world := level_brush_local_to_world(brush, topology.vertices[edge[1]])
		selected := level_brush_elements_has_edge(edge_index) || edge_index == selected_edge
		color := selected ? [4]f32{2.6, 1.0, 0.25, 1} : [4]f32{1.6, 1.0, 0.4, 1}
		if selected do level_overlay_line(count, a_world, b_world, color)
		mid := (a_world + b_world) * 0.5
		size := selected ? f32(0.12) : f32(0.06)
		level_overlay_line(count, mid - {size, size, 0}, mid + {size, size, 0}, color)
		level_overlay_line(count, mid - {size, -size, 0}, mid + {size, -size, 0}, color)
	}
}

// level_sync_splat_render publishes the active region's layer-id map for the
// terrain shaders: the Splat Map material node samples it, and the Splat Map
// view draws its overlay over the lit surface.
@(private)
level_sync_splat_render :: proc(renderer: ^Core.Renderer_Service_ABI) {
	if renderer == nil || renderer.terrain_splat_set == nil do return
	terrain := &LEVEL_DOC_VALUE.terrain
	if !level_terrain_entity_visible(terrain) {
		if LEVEL.splat_sent_valid {
			if renderer.terrain_splat_clear != nil do renderer.terrain_splat_clear()
			LEVEL.splat_sent_valid = false
		}
		return
	}
	if terrain.splat.texels == nil || terrain.splat.width == 0 || terrain.splat.height == 0 {
		if LEVEL.splat_sent_valid {
			if renderer.terrain_splat_clear != nil do renderer.terrain_splat_clear()
			LEVEL.splat_sent_valid = false
		}
		return
	}
	span := f32(terrain.cells) * terrain.cell_size
	if !(span > 0) do return
	active := level_splat_selected_layer()
	doc := level_doc_version()
	if LEVEL.splat_sent_valid &&
	   LEVEL.splat_sent_revision == terrain.splat.revision &&
	   LEVEL.splat_sent_doc == doc &&
	   LEVEL.splat_sent_layer == active &&
	   LEVEL.splat_sent_layers == terrain.splat.layer_count &&
	   LEVEL.splat_sent_width == terrain.splat.width &&
	   LEVEL.splat_sent_height == terrain.splat.height &&
	   LEVEL.splat_sent_origin == {terrain.origin.x, terrain.origin.z} &&
	   LEVEL.splat_sent_span == span {
		return
	}
	if !renderer.terrain_splat_set(
		terrain.origin.x, terrain.origin.z, span,
		terrain.splat.width, terrain.splat.height,
		raw_data(terrain.splat.texels), u32(len(terrain.splat.texels)),
		u32(active), terrain.splat.layer_count,
	) {
		return
	}
	LEVEL.splat_sent_revision = terrain.splat.revision
	LEVEL.splat_sent_doc = doc
	LEVEL.splat_sent_layer = active
	LEVEL.splat_sent_layers = terrain.splat.layer_count
	LEVEL.splat_sent_width = terrain.splat.width
	LEVEL.splat_sent_height = terrain.splat.height
	LEVEL.splat_sent_origin = {terrain.origin.x, terrain.origin.z}
	LEVEL.splat_sent_span = span
	LEVEL.splat_sent_valid = true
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
	level_sync_spline_overlay(renderer)
	level_pcg_sync_overlay(renderer)
	level_sockets_sync_overlay(renderer)

	debug_view: Core.Debug_View = .Off
	if renderer.get_debug_view != nil do debug_view = renderer.get_debug_view()

	terrain := &LEVEL_DOC_VALUE.terrain
	surface := &LEVEL_DOC_VALUE.surface
	terrain_visible := level_terrain_entity_visible(terrain)
	// has_field is a real authored grid; has_surface also covers a paged tiled
	// source, which the renderer can draw but the overlays cannot sample.
	has_field := terrain.cells > 0 && terrain.heights != nil
	has_surface := has_field || (terrain.cells > 0 && terrain.source_tiled)
	has_brushes := len(surface.brushes) > 0
	show_brush_wire := true
	show_brush_fill := true
	show_terrain_grid := LEVEL.terrain_grid != 0 && level_get_checked(LEVEL.terrain_grid)
	// The brush wireframe and sculpt/paint rings are always part of the layer
	// preview; the terrain grid is an explicit editor toggle layered over the
	// renderer's Wireframe fallback.
	layer_pass := has_surface || has_brushes || LEVEL.sculpt_hit

	// The solid terrain surface stays visible whenever terrain exists, whatever
	// the debug line overlays are doing.
	if has_brushes do level_brush_preview_sync()
	level_sync_terrain_mesh(renderer, has_surface)
	level_sync_splat_render(renderer)
	level_sync_brush_mesh(renderer, has_brushes && show_brush_fill)

	if !layer_pass {
		level_clear_overlay_lines(renderer)
		return
	}
	if renderer.overlay_lines_set == nil do return

	count := 0
	fallback_brush_color := [4]f32{1.8, 1.0, 0.35, 1.0}

	// The explicit grid checkbox wins in any view; the Wireframe fallback only
	// draws when the editor toggle is off and the runtime mesh is not drawing
	// the heightfield (otherwise it would paint over occlusion-culled chunks).
	if layer_pass && terrain_visible && has_field &&
	   (show_terrain_grid || (debug_view == .Wireframe && !LEVEL.mesh_active)) {
		level_overlay_terrain_grid(&count, terrain)
	}

	if layer_pass && has_brushes && show_brush_wire {
		level_brush_preview_sync()
		for edge in LEVEL.brush_wire_edges {
			color := fallback_brush_color
			if int(edge[0]) < len(LEVEL.brush_wire_colors) {
				color = LEVEL.brush_wire_colors[edge[0]]
			}
			level_overlay_line(
				&count,
				LEVEL.brush_wire_vertices[edge[0]],
				LEVEL.brush_wire_vertices[edge[1]],
				color,
			)
		}
	}
	if layer_pass && has_brushes && level_brush_selection_available() {
		level_brush_preview_sync()
		level_overlay_brush_handles(&count)
	}
	if layer_pass && has_brushes {
		level_uv_drop_overlay(&count)
	}

	if layer_pass && terrain_visible && LEVEL.sculpt_hit && LEVEL_MODES.active == .Sculpt {
		level_overlay_brush_ring(&count, terrain)
	}

	if layer_pass && terrain_visible && LEVEL.splat_hit && LEVEL_MODES.active == .Splat {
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

// LEVEL_MESH_REGION0_SOURCE remembers whether instance 0 was last published from
// a paged tiled source. A tiled->materialized transition must stop that instance's
// build worker before set_terrain frees the document tiles; only then is clearing
// (which also drops decals) necessary.
@(private)
LEVEL_MESH_REGION0_SOURCE: bool

// level_sync_terrain_mesh publishes every authored region as an independent
// renderer terrain instance (region 0 is the active region at instance 0). The
// renderer derives its own clipmap per instance from the height field, so no
// mesh/indices are built here. Republishing is gated on the region layout and
// revisions so a static document does not re-upload every frame.
@(private)
level_sync_terrain_mesh :: proc(renderer: ^Core.Renderer_Service_ABI, wanted: bool) {
	if !wanted {
		if LEVEL.mesh_active && renderer.terrain_mesh_clear != nil {
			renderer.terrain_mesh_clear()
			LEVEL.mesh_active = false
		}
		LEVEL.mesh_hidden = false
		LEVEL_MESH_REGION0_SOURCE = false
		return
	}
	if renderer.terrain_mesh_set_at == nil do return

	// The BF_GPU headless terrain scaffold (BF_GPU_TERRAIN_TEST_CELLS) owns
	// renderer instance 0 on those runs; the editor's authored region must not
	// overwrite it, or the scaffold would only survive a few frames.
	test_cells := os.get_env("BF_GPU_TERRAIN_TEST_CELLS", context.allocator)
	defer delete(test_cells)
	if len(test_cells) > 0 && test_cells != "0" do return

	signature := level_terrain_regions_signature()
	if (LEVEL.mesh_active || LEVEL.mesh_hidden) &&
	   LEVEL.mesh_version == LEVEL_DOC_VALUE.version &&
	   LEVEL.mesh_signature == signature {
		return
	}
	was_source := LEVEL_MESH_REGION0_SOURCE

	// Feed the dedicated terrain surface pipeline the authored material: the
	// base colour and the prototype world-aligned grid. This is the same value
	// set a future graph-compiled material would replace.
	terrain := &LEVEL_DOC_VALUE.terrain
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
	   !level_material_has_saved_applied() && renderer.terrain_use_prototype != nil {
		renderer.terrain_use_prototype()
	}

	count := level_terrain_region_count()
	published := 0
	any_visible := false
	for i in 0 ..< count {
		if i >= Core.TERRAIN_MAX_INSTANCES do break
		region := level_terrain_region_at(i)
		if region == nil || region.cells == 0 || !(region.cell_size > 0) {
			renderer.terrain_mesh_clear_at(u32(i))
			continue
		}
		if !level_terrain_entity_visible(region) {
			renderer.terrain_mesh_clear_at(u32(i))
			continue
		}
		any_visible = true
		if region.source_tiled {
			// A paged tiled region: hand the renderer the .bmap source directly.
			src: Core.Terrain_Source_Desc
			if !Core.engine_mapdb_terrain_source(&src) {
				renderer.terrain_mesh_clear_at(u32(i))
				continue
			}
			src_desc := Core.Terrain_Mesh_Desc {
				cell_size = src.cell_size,
				origin    = src.origin,
				source    = &src,
			}
			if renderer.terrain_mesh_set_at(u32(i), &src_desc) {
				published += 1
			} else {
				renderer.terrain_mesh_clear_at(u32(i))
			}
			continue
		}
		if region.heights == nil {
			renderer.terrain_mesh_clear_at(u32(i))
			continue
		}
		desc := Core.Terrain_Mesh_Desc {
			heights      = &region.heights[0],
			height_width = u32(region.cells) + 1,
			cell_size    = region.cell_size,
			origin       = region.origin,
			lod_distance = region.lod_distance,
			auto_lod     = region.auto_lod,
		}
		// Mirror the active region into the .bmap document so the runtime map owns
		// the height source (the TERRAIN section). Runs only on a terrain change
		// because this function is signature-gated above.
		if i == 0 && Core.engine_mapdb_has_map() {
			// Coming from a paged tiled source: set_terrain frees its tiles, so stop
			// this instance's build worker first so it cannot read the freed scratch.
			if was_source && renderer.terrain_mesh_clear_at != nil {
				renderer.terrain_mesh_clear_at(u32(i))
			}
			_ = Core.engine_mapdb_set_terrain(
				region.cells, region.cell_size, region.height_scale, region.origin,
				&region.heights[0],
			)
		}
		if renderer.terrain_mesh_set_at(u32(i), &desc) {
			published += 1
		} else {
			renderer.terrain_mesh_clear_at(u32(i))
		}
	}
	// Drop instances for regions that no longer exist so a removed region stops
	// drawing.
	for i in count ..< Core.TERRAIN_MAX_INSTANCES {
		renderer.terrain_mesh_clear_at(u32(i))
	}

	LEVEL_MESH_REGION0_SOURCE = LEVEL_DOC_VALUE.terrain.source_tiled
	LEVEL.mesh_version = LEVEL_DOC_VALUE.version
	LEVEL.mesh_signature = signature
	LEVEL.mesh_active = published > 0
	LEVEL.mesh_hidden = published == 0 && !any_visible && count > 0
	level_decals_invalidate()
}

// level_sync_terrain_collider publishes the authored base+delta surface to the
// physics module as a static height field. It runs in the same level step as the
// render mesh, so collision and visuals share one source of truth. A rebuild is
// deferred while a sculpt stroke is active because Box3D height-field data is
// immutable and rebuilding every dab would hitch.
@(private)
level_terrain_collider_drop_region :: proc(terrain: ^LEVEL_TERRAIN) {
	if terrain.collider_handle != Core.PHYSICS_HEIGHTFIELD_HANDLE_INVALID {
		_ = Core.engine_physics_heightfield_destroy(terrain.collider_handle)
		terrain.collider_handle = Core.PHYSICS_HEIGHTFIELD_HANDLE_INVALID
	}
	terrain.collider_revision = 0
}

@(private)
level_sync_terrain_collider :: proc() {
	if LEVEL.terrain_collider_check != 0 && !level_get_checked(LEVEL.terrain_collider_check) {
		LEVEL.terrain_collider_enabled = false
		level_terrain_collider_drop_region(&LEVEL_DOC_VALUE.terrain)
		for &region in LEVEL_DOC_VALUE.other_terrains {
			level_terrain_collider_drop_region(&region)
		}
		if LEVEL.terrain_collider_status != 0 {
			level_set_text(LEVEL.terrain_collider_status, "Collider: disabled")
		}
		return
	}
	LEVEL.terrain_collider_enabled = true
	level_sync_terrain_collider_region(&LEVEL_DOC_VALUE.terrain)
	for &region in LEVEL_DOC_VALUE.other_terrains {
		level_sync_terrain_collider_region(&region)
	}
	if LEVEL.terrain_collider_status != 0 {
		active := &LEVEL_DOC_VALUE.terrain
		text := "Collider: none"
		if active.cells > 0 && active.heights != nil {
			if active.collider_handle != Core.PHYSICS_HEIGHTFIELD_HANDLE_INVALID {
				text = fmt.tprintf(
					"Collider: active (%d cells, %.3g m)", active.cells, active.cell_size,
				)
			} else {
				text = "Collider: not built (physics service unavailable)"
			}
		}
		level_set_text(LEVEL.terrain_collider_status, text)
	}
}

// level_sync_terrain_collider_region publishes one region's base+delta surface.
@(private)
level_sync_terrain_collider_region :: proc(terrain: ^LEVEL_TERRAIN) {
	if terrain.heights == nil || terrain.cells == 0 {
		if terrain.collider_handle != Core.PHYSICS_HEIGHTFIELD_HANDLE_INVALID {
			_ = Core.engine_physics_heightfield_destroy(terrain.collider_handle)
			terrain.collider_handle = Core.PHYSICS_HEIGHTFIELD_HANDLE_INVALID
			terrain.collider_revision = 0
		}
		return
	}
	if LEVEL.sculpt_stroking do return
	if terrain.collider_handle != Core.PHYSICS_HEIGHTFIELD_HANDLE_INVALID &&
	   terrain.collider_revision == terrain.revision {
		return
	}

	// A resize or XZ move changes the collider's grid/placement; Box3D's rebuild
	// keeps the old layout, so those cases recreate instead.
	layout_changed := terrain.collider_handle == Core.PHYSICS_HEIGHTFIELD_HANDLE_INVALID ||
		terrain.collider_cells != terrain.cells ||
		terrain.collider_cell_size != terrain.cell_size ||
		terrain.collider_origin != terrain.origin
	if layout_changed {
		if terrain.collider_handle != Core.PHYSICS_HEIGHTFIELD_HANDLE_INVALID {
			_ = Core.engine_physics_heightfield_destroy(terrain.collider_handle)
			terrain.collider_handle = Core.PHYSICS_HEIGHTFIELD_HANDLE_INVALID
		}
		handle, result := Core.engine_physics_heightfield_create_base_delta(
			terrain.origin,
			terrain.cell_size,
			terrain.cells,
			raw_data(terrain.base),
			raw_data(terrain.deltas),
		)
		if result.error == .None {
			terrain.collider_handle = handle
			terrain.collider_revision = terrain.revision
			terrain.collider_cells = terrain.cells
			terrain.collider_cell_size = terrain.cell_size
			terrain.collider_origin = terrain.origin
		} else if result.error != .Service_Missing {
			level_log("terrain: physics collider create failed\n")
		}
		return
	}

	result := Core.engine_physics_heightfield_rebuild(
		terrain.collider_handle, raw_data(terrain.heights),
	)
	if result.error == .None {
		terrain.collider_revision = terrain.revision
	} else if result.error != .Service_Missing {
		level_log("terrain: physics collider rebuild failed\n")
	}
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
	if LEVEL.brush_mesh_active && LEVEL.brush_mesh_revision == LEVEL.brush_wire_build do return
	renderer.overlay_layer_mesh_set(1, &LEVEL_BRUSH_MESH_VERTS[0], u32(LEVEL_BRUSH_MESH_COUNT))
	LEVEL.brush_mesh_revision = LEVEL.brush_wire_build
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
	radius := level_get_slider(LEVEL.decal_radius.slider)
	if !LEVEL.decal_track_mode {
		radius = level_get_slider(LEVEL.sculpt_radius.slider)
	}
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
) -> (hit: [3]f32, ptr: CoreUI.UI_Pointer_State, ok: bool) {
	ptr = level_pointer()
	if !ptr.known || ptr.width <= 1 || ptr.height <= 1 do return
	rect, pane, has_rect := level_viewport_rect_for_point(ptr.x, ptr.y)
	if !has_rect do return
	if ptr.x < rect[0] || ptr.x > rect[0] + rect[2] ||
	   ptr.y < rect[1] || ptr.y > rect[1] + rect[3] {
		return
	}
	if level_pointer_over_controls(ptr.x, ptr.y) do return
	origin, direction, ray_ok := level_pointer_ray(ptr, rect, pane)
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
	if LEVEL.decal_track != 0 {
		LEVEL.decal_track_mode = level_get_checked(LEVEL.decal_track)
	}
	if LEVEL_MODES.active != .Sculpt {
		level_decal_track_finish()
		if LEVEL.sculpt_stroking || LEVEL.sculpt_undo_before != nil do level_undo_end_terrain_stroke()
		LEVEL.sculpt_stroking = false
		return
	}
	terrain := &LEVEL_DOC_VALUE.terrain
	if terrain.cells == 0 || terrain.heights == nil {
		level_decal_track_finish()
		if LEVEL.sculpt_stroking || LEVEL.sculpt_undo_before != nil do level_undo_end_terrain_stroke()
		LEVEL.sculpt_stroking = false
		return
	}

	hit, ptr, picked := level_pick_terrain(terrain)
	if !picked {
		level_decal_track_finish()
		if LEVEL.sculpt_stroking || LEVEL.sculpt_undo_before != nil do level_undo_end_terrain_stroke()
		LEVEL.sculpt_stroking = false
		return
	}
	LEVEL.sculpt_point = hit
	LEVEL.sculpt_hit = true

	if LEVEL.decal_track_mode {
		if LEVEL.sculpt_stroking || LEVEL.sculpt_undo_before != nil do level_undo_end_terrain_stroke()
		LEVEL.sculpt_stroking = false
		level_decal_track_step(terrain, hit, ptr)
		return
	}
	level_decal_track_finish()

	if !ptr.down {
		was_stroking := LEVEL.sculpt_stroking
		if LEVEL.sculpt_stroking || LEVEL.sculpt_undo_before != nil do level_undo_end_terrain_stroke()
		LEVEL.sculpt_stroking = false
		// A finished stem persists its delta checkpoint beside the source so the
		// deformation survives a reload without regenerating geometry.
		if was_stroking && level_terrain_save_delta_sidecar(terrain, EXT.allocator) {
			level_log("terrain: deformation saved beside the terrain\n")
		}
		return
	}

	if !LEVEL.sculpt_stroking do level_undo_begin_terrain_stroke()
	dt := level_stroke_dt(&LEVEL.sculpt_stroking, &LEVEL.sculpt_last_tick)

	tool_index := int(LEVEL.sculpt_tool_active)
	if tool_index < 0 || tool_index >= LEVEL_SCULPT_TOOL_COUNT do return
	tool := LEVEL_SCULPT_TOOL(tool_index)
	radius := level_get_slider(LEVEL.sculpt_radius.slider)
	strength := level_get_slider(LEVEL.sculpt_strength.slider)
	falloff := level_get_slider(LEVEL.sculpt_falloff.slider)
	if !(radius > 0) do return

	amount := strength
	if terrain_brush_is_displacement(tool) {
		// Metres per second scaled by the brush size, so a wider brush moves more.
		amount = strength * radius * dt * 1.5
	} else {
		amount = clamp(strength * dt * 6, 0, 1)
	}

	settings := TERRAIN_SCULPT_SETTINGS_DEFAULT
	settings.noise_amplitude = level_get_slider(LEVEL.sculpt_noise_amp.slider)
	settings.noise_frequency = level_get_slider(LEVEL.sculpt_noise_freq.slider)
	octaves_buf: [16]u8
	if parsed, ok := strconv.parse_int(
		level_get_text(LEVEL.sculpt_noise_octaves, octaves_buf[:]),
	); ok && parsed > 0 {
		settings.noise_octaves = u32(clamp(parsed, 1, 6))
	}
	seed_buf: [24]u8
	if parsed, ok := strconv.parse_int(level_get_text(LEVEL.sculpt_seed, seed_buf[:]));
	   ok && parsed >= 0 {
		settings.seed = u32(parsed & 0xFFFFFFFF)
	}
	settings.rim_offset = level_get_slider(LEVEL.sculpt_rim_offset.slider)
	settings.rim_width = level_get_slider(LEVEL.sculpt_rim_width.slider)
	settings.rim_gain = level_get_slider(LEVEL.sculpt_rim_gain.slider)
	settings.max_depth = level_get_slider(LEVEL.sculpt_max_depth.slider)

	level_terrain_sculpt_settings(terrain, hit, radius, amount, falloff, tool, settings)
}

// level_decal_normal_at samples the terrain normal at a world point for the
// footprint's shading perturbation.
@(private)
level_decal_normal_at :: proc(terrain: ^LEVEL_TERRAIN, point: [3]f32) -> [3]f32 {
	fx := (point.x - terrain.origin.x) / terrain.cell_size
	fz := (point.z - terrain.origin.z) / terrain.cell_size
	cx := int(clamp(math.floor(fx + 0.5), 0, f32(terrain.cells)))
	cz := int(clamp(math.floor(fz + 0.5), 0, f32(terrain.cells)))
	return level_terrain_normal(terrain, cx, cz)
}

@(private)
level_decal_texture_path :: proc(buf: []u8) -> string {
	if LEVEL.decal_texture_box == 0 do return ""
	return level_get_text(LEVEL.decal_texture_box, buf)
}

@(private)
level_decal_rotation_radians :: proc() -> f32 {
	return level_get_slider(LEVEL.decal_rotation.slider) * (math.PI / 180)
}

// level_decal_stamp_pressed paints one footprint at the current sculpt hit. The
// terrain normal becomes the decal's shading perturbation so the mark follows
// the slope, while the height field and collider stay untouched.
@(private)
level_decal_stamp_pressed :: proc "c" (user: rawptr, widget: u64) {
	_ = user
	_ = widget
	context = runtime.default_context()
	terrain := &LEVEL_DOC_VALUE.terrain
	if terrain.cells == 0 || !LEVEL.sculpt_hit do return

	radius := max(level_get_slider(LEVEL.decal_radius.slider), 0.05)
	normal := level_decal_normal_at(terrain, LEVEL.sculpt_point)
	texture_buf: [256]u8
	ok := level_decal_record_add_undo(Terrain_Decal_Desc {
		position = LEVEL.sculpt_point,
		radius   = radius,
		normal   = {normal.x, normal.z},
		depth    = clamp(level_get_slider(LEVEL.decal_depth.slider), 0, 1),
		strength = clamp(level_get_slider(LEVEL.decal_strength.slider), 0, 1),
		shoulder = clamp(level_get_slider(LEVEL.decal_shoulder.slider), 0, 1),
		rotation = level_decal_rotation_radians(),
		region_id = terrain.region_id,
		texture  = level_decal_texture_path(texture_buf[:]),
	})
	if ok do level_log("terrain: footprint decal placed\n")
}

@(private)
level_decal_clear_pressed :: proc "c" (user: rawptr, widget: u64) {
	_ = user
	_ = widget
	context = runtime.default_context()
	if level_decals_clear_undo() {
		level_log("terrain: decals cleared\n")
	}
}

// level_decal_track_step extends or finishes the active Track Drag decal stroke.
@(private)
level_decal_track_step :: proc(terrain: ^LEVEL_TERRAIN, hit: [3]f32, ptr: CoreUI.UI_Pointer_State) {
	if !ptr.down {
		level_decal_track_finish()
		return
	}
	radius := max(level_get_slider(LEVEL.decal_radius.slider), 0.05)
	depth := clamp(level_get_slider(LEVEL.decal_depth.slider), 0, 1)
	strength := clamp(level_get_slider(LEVEL.decal_strength.slider), 0, 1)
	shoulder := clamp(level_get_slider(LEVEL.decal_shoulder.slider), 0, 1)
	if !LEVEL_DECALS.track_active {
		_ = level_decal_track_begin()
	}
	normal := level_decal_normal_at(terrain, hit)
	texture_buf: [256]u8
	_ = level_decal_track_add_point(
		hit, normal, radius, depth, strength, shoulder,
		level_decal_texture_path(texture_buf[:]),
	)
}

// level_splat_step paints the active layer while the left button is held in the
// Splat mode. The layer-id map is saved with the .blevel sidecar.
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
		}
		return
	}

	span := f32(terrain.cells) * terrain.cell_size
	if !(span > 0) do return
	u := (hit.x - terrain.origin.x) / span
	v := (hit.z - terrain.origin.z) / span

	was_stroking := LEVEL.splat_stroking
	_ = level_stroke_dt(&LEVEL.splat_stroking, &LEVEL.splat_last_tick)

	erase := level_get_checked(LEVEL.splat_erase)
	layer := level_splat_selected_layer()
	if erase {
		layer = i32(LEVEL_SPLAT_BASE_LAYER)
	} else if layer <= i32(LEVEL_SPLAT_BASE_LAYER) {
		// The base layer is reserved (no splat): only the Erase tool writes it.
		return
	}
	if layer < 0 || u32(layer) >= terrain.splat.layer_count do return
	radius := level_get_slider(LEVEL.splat_radius.slider)
	strength := level_get_slider(LEVEL.splat_strength.slider)
	falloff := level_get_slider(LEVEL.splat_falloff.slider)
	if !(radius > 0) do return

	if !was_stroking do level_undo_begin_splat_stroke()
	_ = level_splat_paint(&terrain.splat, u, v, radius / span, strength, falloff, u8(layer))
}

@(private)
level_sync_splat_status :: proc() {
	if LEVEL.splat_status == 0 do return
	level_slider_readout(LEVEL.splat_radius, "%.1f m")
	level_slider_readout(LEVEL.splat_strength, "%.2f")
	level_slider_readout(LEVEL.splat_falloff, "%.2f")
	terrain := &LEVEL_DOC_VALUE.terrain
	if LEVEL.splat_layer_asset_box != 0 {
		path := terrain.splat_layer_asset
		text := len(path) > 0 ? path : "(default .slayer created on save)"
		buf: [512]u8
		if level_get_text(LEVEL.splat_layer_asset_box, buf[:]) != text {
			level_set_text(LEVEL.splat_layer_asset_box, text)
		}
	}
	if LEVEL.splat_res_box != 0 {
		if terrain.splat.width == 0 {
			if LEVEL.splat_res_last != 0 {
				LEVEL.splat_res_last = 0
				level_set_text(LEVEL.splat_res_box, "")
			}
		} else if terrain.splat.width != LEVEL.splat_res_last {
			LEVEL.splat_res_last = terrain.splat.width
			level_set_text(LEVEL.splat_res_box, fmt.tprintf("%d", terrain.splat.width))
		}
	}
	count := i32(max(terrain.splat.layer_count, 1))
	layer := level_splat_selected_layer()
	if count != LEVEL.splat_layers_last {
		level_splat_setup_layers(layer)
		layer = level_splat_selected_layer()
	}
	level_sync_splat_name(layer)
	key := u64(terrain.splat.width) << 32 | u64(terrain.splat.height)
	key ~= u64(terrain.splat.layer_count) << 16
	if key == LEVEL.splat_status_key && layer == LEVEL.splat_status_layer do return
	LEVEL.splat_status_key = key
	LEVEL.splat_status_layer = layer
	text := "Splat: none"
	if terrain.splat.texels != nil {
		painting := "no material layer"
		if layer > 0 {
			painting = level_splat_layer_label(&terrain.splat, int(layer))
		}
		text = fmt.tprintf(
			"Splat: %d x %d, %d material layer(s), painting %s",
			terrain.splat.width, terrain.splat.height,
			level_splat_material_count(terrain), painting,
		)
	}
	level_set_text(LEVEL.splat_status, text)
}

@(private)
level_sync_splat_name :: proc(layer: i32) {
	if LEVEL.splat_name_box == 0 do return
	terrain := &LEVEL_DOC_VALUE.terrain
	doc := level_doc_version()
	count := terrain.splat.layer_count
	name := ""
	valid := terrain.splat.texels != nil && layer > 0 && u32(layer) < count
	if valid do name = level_splat_layer_name(&terrain.splat, u32(layer))

	force := layer != LEVEL.splat_name_layer ||
		doc != LEVEL.splat_name_doc ||
		count != LEVEL.splat_name_layers
	if force {
		LEVEL.splat_name_layer = layer
		LEVEL.splat_name_doc = doc
		LEVEL.splat_name_layers = count
		level_set_text(LEVEL.splat_name_box, name)
		return
	}
	if !valid do return
	buf: [LEVEL_SPLAT_NAME_CAP]u8
	text := level_get_text(LEVEL.splat_name_box, buf[:])
	if text == name do return
	if level_splat_set_layer_name(&terrain.splat, u32(layer), text) {
		level_splat_setup_layers(layer)
		level_splat_persist_layers()
	}
}

@(private)
level_splat_persist_layers :: proc() {
	terrain := &LEVEL_DOC_VALUE.terrain
	if terrain.splat.texels == nil do return
	if !level_terrain_save_splat_layers(terrain, EXT.allocator) &&
	   len(terrain.splat_layer_asset) > 0 {
		level_log(fmt.tprintf("splat: could not save %s\n", terrain.splat_layer_asset))
	}
}

@(private)
LEVEL_SLAYER_FILTERS := [?]CoreEditor.File_Dialog_Filter {
	{name = cstring("Splat layer assets"), pattern = cstring("slayer")},
	{name = cstring("All files"), pattern = cstring("*")},
}

@(private)
level_splat_layer_pick_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	if LEVEL_DOC_VALUE.terrain.splat.texels == nil {
		level_log("splat: generate a terrain before binding a splat layer asset\n", reveal = true)
		return
	}
	location := level_dialog_location("assets")
	if len(LEVEL_DOC_VALUE.terrain.splat_layer_asset) > 0 {
		resolved := level_slayer_resolve_path(
			LEVEL_DOC_VALUE.terrain.splat_layer_asset, EXT.allocator,
		)
		defer delete(resolved, EXT.allocator)
		if len(resolved) > 0 {
			dir := filepath.dir(resolved)
			if len(dir) > 0 && os.is_directory(dir) {
				location = strings.clone_to_cstring(dir, context.temp_allocator)
			}
		}
	}
	level_dialog_request(
		LEVEL_DIALOG_SLAYER, LEVEL_SLAYER_FILTERS[:], location, "splat layer asset: ",
	)
}

@(private)
level_splat_layer_dialog :: proc "c" (user: rawptr, path: [^]u8, path_len: u32) {
	context = runtime.default_context()
	_ = user
	if path_len == 0 do return
	terrain := &LEVEL_DOC_VALUE.terrain
	if terrain.splat.texels == nil do return
	file := string(path[:path_len])
	if !level_terrain_bind_splat_layer_asset(terrain, file, EXT.allocator) {
		level_log(fmt.tprintf("splat: could not load %s\n", filepath.base(file)), reveal = true)
		return
	}
	LEVEL.splat_status_key = ~u64(0)
	LEVEL.splat_status_layer = -2
	LEVEL.splat_layers_last = -1
	LEVEL.splat_name_layer = -2
	LEVEL.splat_name_doc = ~u64(0)
	level_log(
		fmt.tprintf("splat: bound layer asset %s\n", terrain.splat_layer_asset), reveal = true,
	)
}

@(private)
level_splat_add_layer_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	terrain := &LEVEL_DOC_VALUE.terrain
	if terrain.splat.texels == nil do return
	layer, ok := level_splat_add_layer(&terrain.splat)
	if !ok do return
	level_splat_setup_layers(i32(layer))
	level_splat_persist_layers()
	level_log(fmt.tprintf("splat: added layer value %d\n", layer))
}

@(private)
level_splat_delete_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	terrain := &LEVEL_DOC_VALUE.terrain
	if terrain.splat.texels == nil do return
	layer := level_splat_selected_layer()
	if layer <= i32(LEVEL_SPLAT_BASE_LAYER) do return
	if !level_splat_delete_layer(&terrain.splat, u8(layer)) do return
	next := min(layer, i32(terrain.splat.layer_count) - 1)
	if next < 0 do next = 0
	level_splat_setup_layers(next)
	level_splat_persist_layers()
	level_log(fmt.tprintf("splat: deleted layer value %d\n", layer))
}

@(private)
level_splat_fill_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	terrain := &LEVEL_DOC_VALUE.terrain
	if terrain.splat.texels == nil do return
	layer := level_splat_selected_layer()
	if layer <= i32(LEVEL_SPLAT_BASE_LAYER) do return
	if u32(layer) >= terrain.splat.layer_count do return
	if !level_splat_fill(&terrain.splat, u8(layer)) do return
	level_splat_persist_layers()
	level_log(fmt.tprintf("splat: layer value %d filled\n", layer))
}

@(private)
level_splat_reset_layer_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	terrain := &LEVEL_DOC_VALUE.terrain
	if terrain.splat.texels == nil do return
	layer := level_splat_selected_layer()
	if layer <= i32(LEVEL_SPLAT_BASE_LAYER) do return
	if !level_splat_clear_layer(&terrain.splat, u8(layer)) do return
	level_log(fmt.tprintf("splat: layer value %d reset\n", layer))
}

@(private)
level_splat_reset_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	terrain := &LEVEL_DOC_VALUE.terrain
	if terrain.splat.texels == nil do return
	if level_splat_fill(&terrain.splat, 1) {
		level_splat_setup_layers(1)
		level_splat_persist_layers()
		level_log("splat: reset to layer 1\n")
	}
}

@(private)
level_splat_invert_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	terrain := &LEVEL_DOC_VALUE.terrain
	if terrain.splat.texels == nil do return
	layer := level_splat_selected_layer()
	if layer <= i32(LEVEL_SPLAT_BASE_LAYER) {
		level_log("splat: select a material layer to invert\n")
		return
	}
	if !level_splat_invert_layer(&terrain.splat, u8(layer)) do return
	LEVEL.splat_status_key = ~u64(0)
	level_log(fmt.tprintf("splat: inverted layer value %d\n", layer))
}

@(private)
level_splat_res_apply_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	terrain := &LEVEL_DOC_VALUE.terrain
	if terrain.cells == 0 do return
	buf: [16]u8
	text := level_get_text(LEVEL.splat_res_box, buf[:])
	parsed, ok := strconv.parse_int(text)
	if !ok || parsed < int(LEVEL_SPLAT_MIN_RES) || parsed > int(LEVEL_SPLAT_MAX_RES) {
		level_log(
			fmt.tprintf(
				"splat: resolution must be %d..%d texels per side\n",
				LEVEL_SPLAT_MIN_RES, LEVEL_SPLAT_MAX_RES,
			),
			reveal = true,
		)
		return
	}
	res := u32(parsed)
	if LEVEL.splat_stroking || LEVEL.splat_undo_before != nil do level_undo_end_splat_stroke()
	LEVEL.splat_stroking = false
	if !level_splat_set_resolution(&terrain.splat, res, res, EXT.allocator) {
		level_log("splat: could not resize the splat map\n", reveal = true)
		return
	}
	LEVEL.splat_status_key = ~u64(0)
	LEVEL.splat_layers_last = -1
	LEVEL.splat_res_last = 0
	LEVEL.splat_name_layer = -2
	level_log(fmt.tprintf("splat: resolution set to %d x %d\n", res, res), reveal = true)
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
level_terrain_pick_entity_pane :: proc "c" (
	user: rawptr,
	pane: u32,
	origin: [3]f32,
	direction: [3]f32,
	max_distance: f32,
	out_entity_index: ^u32,
) -> bool {
	_ = pane
	return level_terrain_pick_entity(user, origin, direction, max_distance, out_entity_index)
}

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

	// Every authored region is a candidate; pick the nearest crossing. Regions
	// with only a paged source cannot be sampled here, so they are skipped.
	best_entity: u32
	best_distance: f32
	have_hit := false
	for i in 0 ..< level_terrain_region_count() {
		terrain := level_terrain_region_at(i)
		if terrain == nil || !terrain.has_entity || terrain.cells == 0 || terrain.heights == nil {
			continue
		}
		if !level_terrain_entity_visible(terrain) do continue
		limit := max_distance
		if !(limit > 0) {
			// The editor passes 0 for "unbounded". Bound the march to the grid's
			// XZ footprint instead of a fixed distance: an auto-framed large terrain
			// sits much farther than LEVEL_SCULPT_RAY_MAX from the camera and could
			// not be clicked.
			exit, exit_ok := level_terrain_ray_xz_exit(terrain, origin, direction)
			if !exit_ok do continue
			limit = exit
		}
		hit: [3]f32
		if !level_terrain_raycast(terrain, origin, direction, limit, &hit) do continue
		distance := mth.vec3_len(mth.vec3_sub(hit, origin))
		if !have_hit || distance < best_distance {
			have_hit = true
			best_distance = distance
			best_entity = terrain.entity
		}
	}
	if !have_hit do return false
	out_entity_index^ = best_entity
	return true
}

@(private)
level_pointer :: proc() -> CoreUI.UI_Pointer_State {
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

// level_viewport_ndc maps a window-space pointer into the camera NDC of the 3D
// viewport cell. Docked panels cover the rest of the window, so pointer positions
// must be remapped relative to the cell, not the whole window.
@(private)
level_viewport_ndc :: #force_inline proc(x, y: f32, cell: [4]f32) -> [2]f32 {
	return {(x - cell[0]) / cell[2] * 2 - 1, 1 - (y - cell[1]) / cell[3] * 2}
}

// level_pointer_ray unprojects the pointer through pane `pane`'s camera (or
// the focused/legacy camera when pane < 0). NDC is relative to `cell`.
@(private)
level_pointer_ray :: proc(
	ptr: CoreUI.UI_Pointer_State,
	cell: [4]f32,
	pane := -1,
) -> (origin, direction: [3]f32, ok: bool) {
	resolved := pane
	if resolved < 0 do resolved = level_viewport_pane_at(ptr.x, ptr.y)
	return level_viewport_pointer_ray(ptr.x, ptr.y, cell, resolved)
}


// level_sync_sculpt_surface_rule keeps the surface-rule sliders aligned with the
// selected splat layer's rule. Slider edits write the rule back to the region.
@(private)
level_sync_sculpt_surface_rule :: proc() {
	terrain := &LEVEL_DOC_VALUE.terrain
	if LEVEL.sculpt_rule_layer == 0 || LEVEL.sculpt_rule_softness.slider == 0 do return
	layer := level_get_selected(LEVEL.sculpt_rule_layer)
	if layer < 0 || int(layer) >= LEVEL_SPLAT_CHANNELS do layer = 0
	identity := (level_doc_version() * 0x9E3779B97F4A7C15) ~ terrain.region_id ~ (u64(layer) << 56)
	if identity != LEVEL.sculpt_rule_key {
		LEVEL.sculpt_rule_key = identity
		LEVEL.sculpt_rule_layer_last = layer
		rule := terrain.surface_rules[layer]
		level_set_slider(LEVEL.sculpt_rule_softness.slider, rule.softness)
		level_set_slider(LEVEL.sculpt_rule_depth.slider, rule.max_depth)
		return
	}
	softness := clamp(level_get_slider(LEVEL.sculpt_rule_softness.slider), 0, 1)
	depth := max(level_get_slider(LEVEL.sculpt_rule_depth.slider), 0)
	rule := terrain.surface_rules[layer]
	if abs(softness - rule.softness) > 1e-4 || abs(depth - rule.max_depth) > 1e-4 {
		_ = level_terrain_set_surface_rule(terrain, int(layer), {softness = softness, max_depth = depth})
	}
}

@(private)
level_sync_sculpt :: proc() {
	if LEVEL.sculpt_status != 0 {
		tool_name := "Raise"
		if i := int(LEVEL.sculpt_tool_active); i >= 0 && i < LEVEL_SCULPT_TOOL_COUNT {
			tool_name = LEVEL_SCULPT_TOOL_NAMES[i]
		}
		text := fmt.tprintf("%s | brush: move over the terrain", tool_name)
		if LEVEL.sculpt_hit {
			text = fmt.tprintf(
				"%s | %.1f, %.1f  |  height %.2f m",
				tool_name, LEVEL.sculpt_point.x, LEVEL.sculpt_point.z, LEVEL.sculpt_point.y,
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
	level_slider_readout(LEVEL.sculpt_noise_amp, "%.2f")
	level_slider_readout(LEVEL.sculpt_noise_freq, "%.2f")
	level_slider_readout(LEVEL.sculpt_rim_offset, "%.2f")
	level_slider_readout(LEVEL.sculpt_rim_width, "%.2f")
	level_slider_readout(LEVEL.sculpt_rim_gain, "%.2f")
	level_slider_readout(LEVEL.sculpt_max_depth, "%.1f m")
	level_slider_readout(LEVEL.sculpt_rule_softness, "%.2f")
	level_slider_readout(LEVEL.sculpt_rule_depth, "%.1f m")
	level_slider_readout(LEVEL.decal_radius, "%.2f m")
	level_slider_readout(LEVEL.decal_depth, "%.2f")
	level_slider_readout(LEVEL.decal_strength, "%.2f")
	level_slider_readout(LEVEL.decal_shoulder, "%.2f")
	level_slider_readout(LEVEL.decal_rotation, "%.0f deg")
	level_sync_sculpt_surface_rule()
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
level_spline_overlay_line :: proc(
	count: ^int,
	a, b: [3]f32,
	color: [4]f32,
) {
	if count^ + 2 > LEVEL_SPLINE_OVERLAY_CAP do return
	LEVEL_SPLINE_OVERLAY_VERTS[count^] = Core.Overlay_Line_Vertex{position = a, color = color}
	count^ += 1
	LEVEL_SPLINE_OVERLAY_VERTS[count^] = Core.Overlay_Line_Vertex{position = b, color = color}
	count^ += 1
}

// level_sync_spline_overlay publishes all spline curves, tangent handles and
// point markers on overlay line layer 1 so they cannot overwrite layer 0.
@(private)
level_sync_spline_overlay :: proc(renderer: ^Core.Renderer_Service_ABI) {
	if renderer == nil do return
	if len(LEVEL_DOC_VALUE.splines) == 0 {
		level_clear_spline_overlay(renderer)
		return
	}
	if renderer.overlay_layer_lines_set == nil do return

	count := 0
	for &spline in LEVEL_DOC_VALUE.splines {
		if !level_layer_object_visible(spline.id) do continue
		selected_spline := spline.id == LEVEL.selected_spline_id
		curve_color := selected_spline ? [4]f32{2.2, 1.4, 0.35, 1} : [4]f32{0.8, 0.9, 1.8, 1}
		handle_color := [4]f32{0.75, 0.55, 0.35, 1}
		shape_spans := level_spline_span_count(&spline)
		for span in 0 ..< shape_spans {
			previous := level_spline_eval_span(&spline, span, 0)
			for step in 1 ..= LEVEL_SPLINE_OVERLAY_SEGMENTS {
				u := f32(step) / f32(LEVEL_SPLINE_OVERLAY_SEGMENTS)
				current := level_spline_eval_span(&spline, span, u)
				level_spline_overlay_line(&count, previous, current, curve_color)
				previous = current
			}
		}
		for point, point_index in spline.points {
			position := level_spline_point_world(&spline, point)
			out_end := position + level_spline_tangent_world(&spline, point.out_tangent)
			in_end := position + level_spline_tangent_world(&spline, point.in_tangent)
			level_spline_overlay_line(&count, position, out_end, handle_color)
			level_spline_overlay_line(&count, position, in_end, handle_color)
			selected_point := selected_spline && level_spline_point_selected(point_index)
			point_color := selected_point ? [4]f32{2.6, 1.0, 0.25, 1} : [4]f32{1.6, 0.55, 1.2, 1}
			size := selected_point ? f32(0.24) : f32(0.16)
			level_spline_overlay_line(&count, position - {size, 0, 0}, position + {size, 0, 0}, point_color)
			level_spline_overlay_line(&count, position - {0, size, 0}, position + {0, size, 0}, point_color)
			level_spline_overlay_line(&count, position - {0, 0, size}, position + {0, 0, size}, point_color)
		}
	}

	branch_color := [4]f32{0.25, 1.8, 0.95, 1}
	for branch in LEVEL_DOC_VALUE.spline_branches {
		from_index := level_spline_list_index_by_id(LEVEL_DOC_VALUE.splines[:], branch.from_spline)
		to_index := level_spline_list_index_by_id(LEVEL_DOC_VALUE.splines[:], branch.to_spline)
		if from_index < 0 || to_index < 0 do continue
		if branch.from_point < 0 || branch.from_point >= len(LEVEL_DOC_VALUE.splines[from_index].points) do continue
		if branch.to_point < 0 || branch.to_point >= len(LEVEL_DOC_VALUE.splines[to_index].points) do continue
		if level_layer_object_visible(branch.from_spline) {
			position := level_spline_point_world(
				&LEVEL_DOC_VALUE.splines[from_index],
				LEVEL_DOC_VALUE.splines[from_index].points[branch.from_point],
			)
			size := f32(0.3)
			level_spline_overlay_line(&count, position - {size, size, 0}, position + {size, size, 0}, branch_color)
			level_spline_overlay_line(&count, position - {size, -size, 0}, position + {size, -size, 0}, branch_color)
		}
		if level_layer_object_visible(branch.to_spline) {
			position := level_spline_point_world(
				&LEVEL_DOC_VALUE.splines[to_index],
				LEVEL_DOC_VALUE.splines[to_index].points[branch.to_point],
			)
			size := f32(0.3)
			level_spline_overlay_line(&count, position - {size, size, 0}, position + {size, size, 0}, branch_color)
			level_spline_overlay_line(&count, position - {size, -size, 0}, position + {size, -size, 0}, branch_color)
		}
	}

	if count == 0 {
		level_clear_spline_overlay(renderer)
		return
	}
	if renderer.overlay_layer_lines_set(1, &LEVEL_SPLINE_OVERLAY_VERTS[0], u32(count)) {
		LEVEL.spline_overlay_active = true
	}
}

@(private)
level_apply_atmosphere_to_renderer :: proc(settings: ^Core.Atmosphere_Settings) {
	renderer := EXT.renderer
	if renderer == nil || renderer.set_atmosphere_settings == nil do return
	renderer.set_atmosphere_settings(settings)
}

@(private)
level_apply_volumetric_fog_to_renderer :: proc(settings: ^Core.Volumetric_Fog_Settings) {
	renderer := EXT.renderer
	if renderer == nil || renderer.set_volumetric_fog_settings == nil do return
	renderer.set_volumetric_fog_settings(settings)
}

@(private)
level_load_atmosphere :: proc() {
	settings := Core.atmosphere_settings_default()
	if LEVEL_DOC_VALUE.has_atmosphere {
		settings = LEVEL_DOC_VALUE.atmosphere
	} else if Core.engine_mapdb_atmosphere_settings(&settings) {
		LEVEL_DOC_VALUE.atmosphere = settings
		LEVEL_DOC_VALUE.has_atmosphere = true
	}
	LEVEL.live_atmosphere = settings
	LEVEL.atmo_loaded = true
	LEVEL.atmo_doc_version = level_doc_version()
	level_apply_atmosphere_to_renderer(&settings)
	level_push_atmosphere(&settings)
}

@(private)
level_push_atmosphere :: proc(settings: ^Core.Atmosphere_Settings) {
	level_set_selected(LEVEL.atmo_combo, i32(settings.mode))
	level_set_slider(LEVEL.atmo_rayleigh.slider, settings.rayleigh)
	level_set_slider(LEVEL.atmo_mie.slider, settings.mie)
	level_set_slider(LEVEL.atmo_ozone.slider, settings.ozone)
	level_set_slider(LEVEL.atmo_haze.slider, settings.haze)
	level_set_slider(LEVEL.atmo_sun_intensity.slider, settings.sun_intensity)
	level_set_slider(LEVEL.atmo_time_of_day.slider, settings.time_of_day)
	level_set_slider(LEVEL.atmo_sun_azimuth.slider, settings.sun_azimuth)
	level_set_slider(LEVEL.atmo_ground_albedo.slider, settings.ground_albedo)
	level_set_slider(LEVEL.atmo_cloud_time_offset.slider, settings.cloud_time_offset)
	level_set_slider(LEVEL.atmo_wind_direction.slider, settings.wind_direction)
	level_set_slider(LEVEL.atmo_wind_speed.slider, settings.wind_speed)
	level_set_text(LEVEL.atmo_day_seed, fmt.tprintf("%v", settings.day_seed))
	for i in 0 ..< 3 {
		layer := settings.cloud_layers[i]
		level_set_slider(LEVEL.atmo_layer_coverage[i].slider, layer.coverage)
		level_set_slider(LEVEL.atmo_layer_density[i].slider, layer.density)
		level_set_slider(LEVEL.atmo_layer_altitude[i].slider, layer.altitude)
		level_set_slider(LEVEL.atmo_layer_speed[i].slider, layer.speed)
		level_set_slider(LEVEL.atmo_layer_scale[i].slider, layer.scale)
		level_set_selected(LEVEL.atmo_layer_kind[i], i32(layer.kind))
	}
	level_write_atmosphere_readouts(settings)
	level_sync_atmosphere_status(settings)
}

@(private)
level_write_atmosphere_readouts :: proc(settings: ^Core.Atmosphere_Settings) {
	level_set_text(LEVEL.atmo_rayleigh.readout, fmt.tprintf("%.2f", settings.rayleigh))
	level_set_text(LEVEL.atmo_mie.readout, fmt.tprintf("%.2f", settings.mie))
	level_set_text(LEVEL.atmo_ozone.readout, fmt.tprintf("%.2f", settings.ozone))
	level_set_text(LEVEL.atmo_haze.readout, fmt.tprintf("%.2f", settings.haze))
	level_set_text(LEVEL.atmo_sun_intensity.readout, fmt.tprintf("%.2f", settings.sun_intensity))
	level_set_text(LEVEL.atmo_time_of_day.readout, fmt.tprintf("%.2f h", settings.time_of_day))
	level_set_text(LEVEL.atmo_sun_azimuth.readout, fmt.tprintf("%.2f", settings.sun_azimuth))
	level_set_text(LEVEL.atmo_ground_albedo.readout, fmt.tprintf("%.2f", settings.ground_albedo))
	level_set_text(LEVEL.atmo_cloud_time_offset.readout, fmt.tprintf("%.0f s", settings.cloud_time_offset))
	level_set_text(LEVEL.atmo_wind_direction.readout, fmt.tprintf("%.2f rad", settings.wind_direction))
	level_set_text(LEVEL.atmo_wind_speed.readout, fmt.tprintf("%.1f m/s", settings.wind_speed))
	for i in 0 ..< 3 {
		layer := settings.cloud_layers[i]
		level_set_text(LEVEL.atmo_layer_coverage[i].readout, fmt.tprintf("%.2f", layer.coverage))
		level_set_text(LEVEL.atmo_layer_density[i].readout, fmt.tprintf("%.2f", layer.density))
		level_set_text(LEVEL.atmo_layer_altitude[i].readout, fmt.tprintf("%.0f m", layer.altitude))
		level_set_text(LEVEL.atmo_layer_speed[i].readout, fmt.tprintf("%.2f", layer.speed))
		level_set_text(LEVEL.atmo_layer_scale[i].readout, fmt.tprintf("%.2f", layer.scale))
	}
	weather := Core.weather_day_sample(settings^, LEVEL.live_climate)
	if settings.day_seed == 0 {
		level_set_text(LEVEL.atmo_seed_status, "Seed 0: authored look (no day variation)")
	} else {
		level_set_text(
			LEVEL.atmo_seed_status,
			fmt.tprintf(
				"Overcast %.2f | Visibility %.2f | Ground fog %.2f | Froxel fog %.2f | Wind %.1f m/s",
				weather.overcast, weather.visibility, weather.ground_fog,
				weather.froxel_fog, weather.wind_speed,
			),
		)
	}
}

@(private)
level_sync_atmosphere_status :: proc(settings: ^Core.Atmosphere_Settings) {
	_ = settings
	if LEVEL_DOC_VALUE.has_atmosphere {
		level_set_text(LEVEL.atmo_status, "Per-map override (saved with the map)")
	} else {
		level_set_text(LEVEL.atmo_status, "Using engine defaults")
	}
}

// level_sync_atmosphere_enabled disables sliders the active sky mode ignores so
// the panel matches what the renderer actually consumes.
@(private)
level_sync_atmosphere_enabled :: proc(mode: Core.Atmosphere_Mode) {
	hdri := mode == .HDRI
	procedural := mode == .Procedural
	level_set_enabled(LEVEL.atmo_rayleigh.slider, !hdri)
	level_set_enabled(LEVEL.atmo_mie.slider, !hdri)
	level_set_enabled(LEVEL.atmo_ozone.slider, !hdri)
	level_set_enabled(LEVEL.atmo_haze.slider, !hdri)
	level_set_enabled(LEVEL.atmo_ground_albedo.slider, !hdri)
	level_set_enabled(LEVEL.atmo_sun_intensity.slider, procedural)
	level_set_enabled(LEVEL.atmo_time_of_day.slider, procedural)
	level_set_enabled(LEVEL.atmo_sun_azimuth.slider, procedural)
	level_set_enabled(LEVEL.atmo_cloud_time_offset.slider, !hdri)
	for i in 0 ..< 3 {
		level_set_enabled(LEVEL.atmo_layer_coverage[i].slider, !hdri)
		level_set_enabled(LEVEL.atmo_layer_density[i].slider, !hdri)
		level_set_enabled(LEVEL.atmo_layer_altitude[i].slider, !hdri)
		level_set_enabled(LEVEL.atmo_layer_speed[i].slider, !hdri)
		level_set_enabled(LEVEL.atmo_layer_scale[i].slider, !hdri)
		level_set_enabled(LEVEL.atmo_layer_kind[i], !hdri)
	}
}

@(private)
level_sync_atmosphere :: proc() {
	if !LEVEL.atmo_loaded {
		level_load_atmosphere()
		return
	}
	next := LEVEL.live_atmosphere
	if idx := level_get_selected(LEVEL.atmo_combo); idx >= 0 && idx < i32(len(ATMOSPHERE_MODE_NAMES)) {
		next.mode = Core.Atmosphere_Mode(idx)
	}
	level_sync_atmosphere_enabled(next.mode)
	next.rayleigh = level_get_slider(LEVEL.atmo_rayleigh.slider)
	next.mie = level_get_slider(LEVEL.atmo_mie.slider)
	next.ozone = level_get_slider(LEVEL.atmo_ozone.slider)
	next.haze = level_get_slider(LEVEL.atmo_haze.slider)
	next.sun_intensity = level_get_slider(LEVEL.atmo_sun_intensity.slider)
	next.time_of_day = level_get_slider(LEVEL.atmo_time_of_day.slider)
	next.sun_azimuth = level_get_slider(LEVEL.atmo_sun_azimuth.slider)
	next.ground_albedo = level_get_slider(LEVEL.atmo_ground_albedo.slider)
	next.cloud_time_offset = level_get_slider(LEVEL.atmo_cloud_time_offset.slider)
	next.wind_direction = level_get_slider(LEVEL.atmo_wind_direction.slider)
	next.wind_speed = level_get_slider(LEVEL.atmo_wind_speed.slider)
	if LEVEL.atmo_day_seed != 0 {
		seed_buf: [32]u8
		focused := level_focused()
		seed_text := strings.trim_space(level_get_text(LEVEL.atmo_day_seed, seed_buf[:]))
		if len(seed_text) == 0 {
			next.day_seed = 0
			if focused != LEVEL.atmo_day_seed do level_set_text(LEVEL.atmo_day_seed, "0")
		} else if parsed, ok := strconv.parse_u64(seed_text, 10); ok {
			next.day_seed = parsed
		} else if focused != LEVEL.atmo_day_seed {
			level_set_text(LEVEL.atmo_day_seed, fmt.tprintf("%v", LEVEL.live_atmosphere.day_seed))
		}
	}
	for i in 0 ..< 3 {
		layer := &next.cloud_layers[i]
		layer.coverage = level_get_slider(LEVEL.atmo_layer_coverage[i].slider)
		layer.density = level_get_slider(LEVEL.atmo_layer_density[i].slider)
		layer.altitude = level_get_slider(LEVEL.atmo_layer_altitude[i].slider)
		layer.speed = level_get_slider(LEVEL.atmo_layer_speed[i].slider)
		layer.scale = level_get_slider(LEVEL.atmo_layer_scale[i].slider)
		if idx := level_get_selected(LEVEL.atmo_layer_kind[i]); idx >= 0 && idx < i32(len(CLOUD_TYPE_NAMES)) {
			layer.kind = Core.Cloud_Type(idx)
		}
	}
	if next == LEVEL.live_atmosphere do return
	LEVEL.live_atmosphere = next
	level_apply_atmosphere_to_renderer(&next)
	if level_doc_open() {
		_ = Core.engine_mapdb_set_atmosphere_settings(&next)
		LEVEL_DOC_VALUE.atmosphere = next
		LEVEL_DOC_VALUE.has_atmosphere = true
	}
	level_write_atmosphere_readouts(&next)
	level_sync_atmosphere_status(&next)
}

@(private)
level_atmosphere_reset_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	settings := Core.atmosphere_settings_default()
	LEVEL.live_atmosphere = settings
	LEVEL_DOC_VALUE.atmosphere = {}
	LEVEL_DOC_VALUE.has_atmosphere = false
	_ = Core.engine_mapdb_set_atmosphere_settings(nil)
	level_apply_atmosphere_to_renderer(&settings)
	level_push_atmosphere(&settings)
}

@(private)
level_load_volumetric_fog :: proc() {
	settings := Core.volumetric_fog_settings_default()
	if LEVEL_DOC_VALUE.has_volumetric_fog {
		settings = LEVEL_DOC_VALUE.volumetric_fog
	} else if Core.engine_mapdb_volumetric_fog_settings(&settings) {
		LEVEL_DOC_VALUE.volumetric_fog = settings
		LEVEL_DOC_VALUE.has_volumetric_fog = true
	}
	LEVEL.live_vfog = settings
	LEVEL.vfog_loaded = true
	LEVEL.vfog_doc_version = level_doc_version()
	level_apply_volumetric_fog_to_renderer(&settings)
	level_push_volumetric_fog(&settings)
}

@(private)
level_push_volumetric_fog :: proc(settings: ^Core.Volumetric_Fog_Settings) {
	level_set_checked(LEVEL.vfog_check, settings.enabled)
	level_set_slider(LEVEL.vfog_density_scale.slider, settings.density_scale)
	level_set_slider(LEVEL.vfog_sun_scatter_scale.slider, settings.sun_scatter_scale)
	level_set_slider(LEVEL.vfog_filter_strength.slider, settings.filter_strength)
	level_set_slider(LEVEL.vfog_height_fog_blend.slider, settings.height_fog_blend)
	level_write_volumetric_fog_readouts(settings)
	level_sync_volumetric_fog_status(settings)
}

@(private)
level_write_volumetric_fog_readouts :: proc(settings: ^Core.Volumetric_Fog_Settings) {
	level_set_text(LEVEL.vfog_density_scale.readout, fmt.tprintf("%.2f", settings.density_scale))
	level_set_text(LEVEL.vfog_sun_scatter_scale.readout, fmt.tprintf("%.2f", settings.sun_scatter_scale))
	level_set_text(LEVEL.vfog_filter_strength.readout, fmt.tprintf("%.2f", settings.filter_strength))
	level_set_text(LEVEL.vfog_height_fog_blend.readout, fmt.tprintf("%.2f", settings.height_fog_blend))
}

@(private)
level_sync_volumetric_fog_status :: proc(settings: ^Core.Volumetric_Fog_Settings) {
	_ = settings
	if LEVEL_DOC_VALUE.has_volumetric_fog {
		level_set_text(LEVEL.vfog_status, "Per-map override (saved with the map)")
	} else {
		level_set_text(LEVEL.vfog_status, "Using engine defaults")
	}
}

@(private)
level_sync_volumetric_fog :: proc() {
	if !LEVEL.vfog_loaded {
		level_load_volumetric_fog()
		return
	}
	next := LEVEL.live_vfog
	next.enabled = level_get_checked(LEVEL.vfog_check)
	next.density_scale = level_get_slider(LEVEL.vfog_density_scale.slider)
	next.sun_scatter_scale = level_get_slider(LEVEL.vfog_sun_scatter_scale.slider)
	next.filter_strength = level_get_slider(LEVEL.vfog_filter_strength.slider)
	next.height_fog_blend = level_get_slider(LEVEL.vfog_height_fog_blend.slider)
	if next == LEVEL.live_vfog do return
	LEVEL.live_vfog = next
	level_apply_volumetric_fog_to_renderer(&next)
	if level_doc_open() {
		_ = Core.engine_mapdb_set_volumetric_fog_settings(&next)
		LEVEL_DOC_VALUE.volumetric_fog = next
		LEVEL_DOC_VALUE.has_volumetric_fog = true
	}
	level_write_volumetric_fog_readouts(&next)
	level_sync_volumetric_fog_status(&next)
}

@(private)
level_volumetric_fog_reset_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	settings := Core.volumetric_fog_settings_default()
	LEVEL.live_vfog = settings
	LEVEL_DOC_VALUE.volumetric_fog = {}
	LEVEL_DOC_VALUE.has_volumetric_fog = false
	_ = Core.engine_mapdb_set_volumetric_fog_settings(nil)
	level_apply_volumetric_fog_to_renderer(&settings)
	level_push_volumetric_fog(&settings)
}

@(private)
level_apply_post_to_renderer :: proc(post: ^Core.Level_Post_Settings) {
	renderer := EXT.renderer
	if renderer == nil || renderer.set_post_settings == nil do return
	base: Core.Renderer_Post_Settings
	if renderer.post_settings != nil {
		renderer.post_settings(&base)
	} else if !Core.engine_renderer_post_settings(&base) {
		return
	}
	full := Core.renderer_post_settings_apply_level(base, post^)
	renderer.set_post_settings(&full)
}

@(private)
level_load_post :: proc() {
	renderer := EXT.renderer
	if renderer == nil || renderer.set_post_settings == nil {
		LEVEL.post_doc_version = level_doc_version()
		return
	}
	post: Core.Level_Post_Settings
	if LEVEL_DOC_VALUE.has_post {
		post = LEVEL_DOC_VALUE.post
	} else if Core.engine_mapdb_post_settings(&post) {
		LEVEL_DOC_VALUE.post = post
		LEVEL_DOC_VALUE.has_post = true
	} else {
		post = LEVEL.project_post
	}
	LEVEL.live_post = post
	LEVEL.post_loaded = true
	LEVEL.post_doc_version = level_doc_version()
	level_apply_post_to_renderer(&post)
	level_push_post(&post)
}

@(private)
level_push_post :: proc(post: ^Core.Level_Post_Settings) {
	level_set_selected(LEVEL.exposure_combo, i32(post.exposure_mode))
	level_set_slider(LEVEL.exposure_ev.slider, post.exposure_ev)
	level_set_selected(LEVEL.tonemap_combo, i32(post.tonemap))
	level_set_checked(LEVEL.bloom_check, post.bloom)
	level_set_slider(LEVEL.bloom_strength.slider, post.bloom_strength)
	level_set_selected(LEVEL.ao_combo, i32(post.ao_mode))
	level_set_slider(LEVEL.ao_radius.slider, post.ao_radius)
	level_set_slider(LEVEL.ao_intensity.slider, post.ao_intensity)
	level_set_slider(LEVEL.ao_power.slider, post.ao_power)
	level_set_slider(LEVEL.fog_density.slider, post.fog_density)
	level_set_slider(LEVEL.fog_falloff.slider, post.fog_falloff)
	level_set_slider(LEVEL.fog_base_height.slider, post.fog_base_height)
	level_set_slider(LEVEL.fog_start.slider, post.fog_start)
	level_set_slider(LEVEL.fog_max_distance.slider, post.fog_max_distance)
	level_set_slider(LEVEL.fog_color_r.slider, post.fog_color[0])
	level_set_slider(LEVEL.fog_color_g.slider, post.fog_color[1])
	level_set_slider(LEVEL.fog_color_b.slider, post.fog_color[2])
	level_set_slider(LEVEL.fog_sun_scatter.slider, post.fog_sun_scatter)
	level_set_slider(LEVEL.fog_anisotropy.slider, post.fog_anisotropy)
	level_set_slider(LEVEL.color_saturation.slider, post.color_saturation)
	level_set_slider(LEVEL.color_contrast.slider, post.color_contrast)
	level_set_slider(LEVEL.color_brightness.slider, post.color_brightness)
	level_set_slider(LEVEL.color_gamma.slider, post.color_gamma)
	level_set_slider(LEVEL.color_tint_r.slider, post.color_tint[0])
	level_set_slider(LEVEL.color_tint_g.slider, post.color_tint[1])
	level_set_slider(LEVEL.color_tint_b.slider, post.color_tint[2])
	level_set_slider(LEVEL.vignette_intensity.slider, post.vignette_intensity)
	level_set_slider(LEVEL.vignette_radius.slider, post.vignette_radius)
	level_write_post_readouts(post)
	level_sync_post_status(post)
}

@(private)
level_write_post_readouts :: proc(post: ^Core.Level_Post_Settings) {
	level_set_text(LEVEL.exposure_ev.readout, fmt.tprintf("%.2f EV", post.exposure_ev))
	level_set_text(LEVEL.bloom_strength.readout, fmt.tprintf("%.2f", post.bloom_strength))
	level_set_text(LEVEL.ao_radius.readout, fmt.tprintf("%.2f m", post.ao_radius))
	level_set_text(LEVEL.ao_intensity.readout, fmt.tprintf("%.2f", post.ao_intensity))
	level_set_text(LEVEL.ao_power.readout, fmt.tprintf("%.2f", post.ao_power))
	level_set_text(LEVEL.fog_density.readout, fmt.tprintf("%.3f", post.fog_density))
	level_set_text(LEVEL.fog_falloff.readout, fmt.tprintf("%.3f", post.fog_falloff))
	level_set_text(LEVEL.fog_base_height.readout, fmt.tprintf("%.1f m", post.fog_base_height))
	level_set_text(LEVEL.fog_start.readout, fmt.tprintf("%.0f m", post.fog_start))
	level_set_text(LEVEL.fog_max_distance.readout, fmt.tprintf("%.0f m", post.fog_max_distance))
	level_set_text(LEVEL.fog_color_r.readout, fmt.tprintf("%.2f", post.fog_color[0]))
	level_set_text(LEVEL.fog_color_g.readout, fmt.tprintf("%.2f", post.fog_color[1]))
	level_set_text(LEVEL.fog_color_b.readout, fmt.tprintf("%.2f", post.fog_color[2]))
	level_set_text(LEVEL.fog_sun_scatter.readout, fmt.tprintf("%.2f", post.fog_sun_scatter))
	level_set_text(LEVEL.fog_anisotropy.readout, fmt.tprintf("%.2f", post.fog_anisotropy))
	level_set_text(LEVEL.color_saturation.readout, fmt.tprintf("%.2f", post.color_saturation))
	level_set_text(LEVEL.color_contrast.readout, fmt.tprintf("%.2f", post.color_contrast))
	level_set_text(LEVEL.color_brightness.readout, fmt.tprintf("%+.2f", post.color_brightness))
	level_set_text(LEVEL.color_gamma.readout, fmt.tprintf("%.2f", post.color_gamma))
	level_set_text(LEVEL.color_tint_r.readout, fmt.tprintf("%.2f", post.color_tint[0]))
	level_set_text(LEVEL.color_tint_g.readout, fmt.tprintf("%.2f", post.color_tint[1]))
	level_set_text(LEVEL.color_tint_b.readout, fmt.tprintf("%.2f", post.color_tint[2]))
	level_set_text(LEVEL.vignette_intensity.readout, fmt.tprintf("%.2f", post.vignette_intensity))
	level_set_text(LEVEL.vignette_radius.readout, fmt.tprintf("%.2f", post.vignette_radius))
}

@(private)
level_sync_post_status :: proc(post: ^Core.Level_Post_Settings) {
	if LEVEL_DOC_VALUE.has_post {
		level_set_text(LEVEL.post_status, "Per-level override (saved with the level)")
	} else if post^ == LEVEL.project_post {
		level_set_text(LEVEL.post_status, "Using project defaults")
	} else {
		level_set_text(LEVEL.post_status, "Preview only (no level open)")
	}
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
	if idx := level_get_selected(LEVEL.ao_combo); idx >= 0 && idx < 5 {
		next.ao_mode = Core.Ambient_Occlusion_Mode(idx)
	}
	next.ao_radius = level_get_slider(LEVEL.ao_radius.slider)
	next.ao_intensity = level_get_slider(LEVEL.ao_intensity.slider)
	next.ao_power = level_get_slider(LEVEL.ao_power.slider)
	next.fog_density = level_get_slider(LEVEL.fog_density.slider)
	next.fog_falloff = level_get_slider(LEVEL.fog_falloff.slider)
	next.fog_base_height = level_get_slider(LEVEL.fog_base_height.slider)
	next.fog_start = level_get_slider(LEVEL.fog_start.slider)
	next.fog_max_distance = level_get_slider(LEVEL.fog_max_distance.slider)
	next.fog_color = [3]f32{
		level_get_slider(LEVEL.fog_color_r.slider),
		level_get_slider(LEVEL.fog_color_g.slider),
		level_get_slider(LEVEL.fog_color_b.slider),
	}
	next.fog_sun_scatter = level_get_slider(LEVEL.fog_sun_scatter.slider)
	next.fog_anisotropy = level_get_slider(LEVEL.fog_anisotropy.slider)
	next.color_saturation = level_get_slider(LEVEL.color_saturation.slider)
	next.color_contrast = level_get_slider(LEVEL.color_contrast.slider)
	next.color_brightness = level_get_slider(LEVEL.color_brightness.slider)
	next.color_gamma = level_get_slider(LEVEL.color_gamma.slider)
	next.color_tint = [3]f32{
		level_get_slider(LEVEL.color_tint_r.slider),
		level_get_slider(LEVEL.color_tint_g.slider),
		level_get_slider(LEVEL.color_tint_b.slider),
	}
	next.vignette_intensity = level_get_slider(LEVEL.vignette_intensity.slider)
	next.vignette_radius = level_get_slider(LEVEL.vignette_radius.slider)

	if next == LEVEL.live_post do return
	level_apply_post_to_renderer(&next)
	LEVEL.live_post = next
	if level_doc_open() {
		_ = Core.engine_mapdb_set_post_settings(&next)
		LEVEL_DOC_VALUE.post = next
		LEVEL_DOC_VALUE.has_post = true
	}
	level_write_post_readouts(&next)
	level_sync_post_status(&next)
}

@(private)
level_optics_mask_attach_pressed :: proc "c" (user: rawptr, widget: u64) {
	_ = user
	_ = widget
	context = runtime.default_context()
	if len(LEVEL.selected_brush_ids) == 0 do return
	id := LEVEL.selected_brush_ids[0]
	idx := level_brush_index_by_id(id)
	if idx < 0 do return
	brush := &LEVEL_DOC_VALUE.surface.brushes[idx]
	if brush.kind != .Plane && brush.kind != .Quad && brush.kind != .Box do return
	for i in 0 ..< LEVEL.optics_mask_count {
		if LEVEL.optics_mask_brush_ids[i] == id do return
	}
	if LEVEL.optics_mask_count >= len(LEVEL.optics_mask_brush_ids) do return
	LEVEL.optics_mask_brush_ids[LEVEL.optics_mask_count] = id
	LEVEL.optics_mask_count += 1
}

@(private)
level_optics_mask_clear_pressed :: proc "c" (user: rawptr, widget: u64) {
	_ = user
	_ = widget
	context = runtime.default_context()
	LEVEL.optics_mask_count = 0
	LEVEL.optics_mask_brush_ids = {}
}

// level_optics_plane_from_brush derives the world-space optics mask plane from a
// Plane (X/Z), Quad or Box (X/Y) brush. The mask follows the brush transform.
@(private)
level_optics_plane_from_brush :: proc(brush: ^LEVEL_BRUSH) -> (mask: Optics.Optics_Plane_Mask, ok: bool) {
	if brush == nil do return {}, false
	right_local, up_local: [3]f32
	hw, hh: f32
	#partial switch brush.kind {
	case .Plane:
		right_local = {1, 0, 0}
		up_local = {0, 0, 1}
		hw = brush.size.x * 0.5
		hh = brush.size.z * 0.5
	case .Quad, .Box:
		right_local = {1, 0, 0}
		up_local = {0, 1, 0}
		hw = brush.size.x * 0.5
		hh = brush.size.y * 0.5
	case:
		return {}, false
	}
	if hw <= 1.0e-4 || hh <= 1.0e-4 do return {}, false
	q := brush.rotation
	qlen := math.sqrt(q.w * q.w + q.x * q.x + q.y * q.y + q.z * q.z)
	if qlen > 1.0e-6 {
		q = quaternion(w = q.w / qlen, x = q.x / qlen, y = q.y / qlen, z = q.z / qlen)
	}
	mask = Optics.optics_plane_mask_default()
	mask.enabled = true
	mask.nvg = true
	mask.thermal = true
	mask.scope = true
	mask.shape = .Circle
	mask.center = brush.position
	mask.right = brush_quat_rotate(q, right_local)
	mask.up = brush_quat_rotate(q, up_local)
	mask.half_width = hw
	mask.half_height = hh
	mask.softness = 0.06
	return mask, true
}

@(private)
level_write_optics_readouts :: proc(settings: ^Optics.Renderer_Scope_Settings) {
	level_set_text(LEVEL.scope_magnification.readout, fmt.tprintf("%.1fx", settings.magnification))
	if settings.resolution == 0 {
		level_set_text(LEVEL.scope_resolution.readout, "Auto")
	} else {
		level_set_text(LEVEL.scope_resolution.readout, fmt.tprintf("%dx%d", settings.resolution, settings.resolution))
	}
	level_set_text(LEVEL.scope_lens_radius.readout, fmt.tprintf("%.3f", settings.lens_radius))
	level_set_text(LEVEL.scope_lens_softness.readout, fmt.tprintf("%.3f", settings.lens_softness))
	level_set_text(LEVEL.scope_near_plane.readout, fmt.tprintf("%.2f m", settings.aux_near_plane))
	level_set_text(LEVEL.scope_lens_distortion.readout, fmt.tprintf("%+.3f", settings.lens_distortion))
	level_set_text(LEVEL.scope_chromatic_aberration.readout, fmt.tprintf("%.4f", settings.chromatic_aberration))
	level_set_text(LEVEL.scope_edge_blur.readout, fmt.tprintf("%.4f", settings.edge_blur))
	level_set_text(LEVEL.scope_focus.readout, fmt.tprintf("%.2f", settings.focus))
	level_set_text(LEVEL.scope_vignette.readout, fmt.tprintf("%.2f", settings.vignette))
	level_set_text(LEVEL.scope_eye_relief.readout, fmt.tprintf("%.2f", settings.eye_relief))
	level_set_text(LEVEL.scope_parallax.readout, fmt.tprintf("%.2f", settings.parallax))
	level_set_text(LEVEL.scope_reticle_brightness.readout, fmt.tprintf("%.2f", settings.reticle_brightness))
}

@(private)
level_write_optics_post_readouts :: proc(post: ^Optics.Optics_Post_Settings) {
	level_set_text(LEVEL.nvg_gain.readout, fmt.tprintf("%.0f", post.nvg_gain))
	level_set_text(LEVEL.thermal_gain.readout, fmt.tprintf("%.2f", post.thermal_gain))
	level_set_text(LEVEL.thermal_fov_scale.readout, fmt.tprintf("%.2f", post.thermal_fov_scale))
	level_set_text(LEVEL.thermal_misalignment.readout, fmt.tprintf("%.2f", post.thermal_misalignment))
	level_set_text(LEVEL.thermal_integration.readout, fmt.tprintf("%.2f s", post.thermal_integration))
	level_set_text(LEVEL.thermal_hysteresis.readout, fmt.tprintf("%.3f", post.thermal_hysteresis))
}

@(private)
level_push_optics_post :: proc(post: ^Optics.Optics_Post_Settings) {
	level_set_selected(LEVEL.nvg_preset_combo, i32(post.nvg_preset))
	level_set_slider(LEVEL.nvg_gain.slider, post.nvg_gain)
	level_set_selected(LEVEL.thermal_mode_combo, i32(post.thermal_mode))
	level_set_selected(LEVEL.thermal_polarity_combo, i32(post.thermal_polarity))
	level_set_selected(LEVEL.thermal_sensor_combo, i32(post.thermal_sensor))
	level_set_slider(LEVEL.thermal_gain.slider, post.thermal_gain)
	level_set_slider(LEVEL.thermal_fov_scale.slider, post.thermal_fov_scale)
	level_set_slider(LEVEL.thermal_misalignment.slider, post.thermal_misalignment)
	level_set_slider(LEVEL.thermal_integration.slider, post.thermal_integration)
	level_set_slider(LEVEL.thermal_hysteresis.slider, post.thermal_hysteresis)
	level_write_optics_post_readouts(post)
}

@(private)
level_sync_optics :: proc() {
	optics := level_optics_service()
	if optics == nil || optics.scope_settings == nil || optics.set_scope_settings == nil do return
	if LEVEL.optics_mask_status != 0 && LEVEL.optics_mask_status_count != LEVEL.optics_mask_count {
		LEVEL.optics_mask_status_count = LEVEL.optics_mask_count
		if LEVEL.optics_mask_count == 0 {
			level_set_text(LEVEL.optics_mask_status, "No mask planes attached")
		} else {
			level_set_text(
				LEVEL.optics_mask_status,
				fmt.tprintf("%d mask plane(s) attached", LEVEL.optics_mask_count),
			)
		}
	}
	if !LEVEL.scope_loaded {
		cur: Optics.Renderer_Scope_Settings
		optics.scope_settings(&cur)
		LEVEL.scope_settings = cur
		LEVEL.scope_loaded = true
		level_set_selected(LEVEL.scope_mode, i32(cur.mode))
		level_set_slider(LEVEL.scope_magnification.slider, cur.magnification)
		level_set_checked(LEVEL.scope_nvg_check, cur.nvg)
		level_set_slider(LEVEL.scope_resolution.slider, f32(cur.resolution))
		level_set_slider(LEVEL.scope_lens_radius.slider, cur.lens_radius)
		level_set_slider(LEVEL.scope_lens_softness.slider, cur.lens_softness)
		level_set_slider(LEVEL.scope_near_plane.slider, cur.aux_near_plane)
		level_set_slider(LEVEL.scope_lens_distortion.slider, cur.lens_distortion)
		level_set_slider(LEVEL.scope_chromatic_aberration.slider, cur.chromatic_aberration)
		level_set_slider(LEVEL.scope_edge_blur.slider, cur.edge_blur)
		level_set_slider(LEVEL.scope_focus.slider, cur.focus)
		level_set_slider(LEVEL.scope_vignette.slider, cur.vignette)
		level_set_slider(LEVEL.scope_eye_relief.slider, cur.eye_relief)
		level_set_slider(LEVEL.scope_parallax.slider, cur.parallax)
		level_set_slider(LEVEL.scope_reticle_brightness.slider, cur.reticle_brightness)
		level_write_optics_readouts(&cur)
	} else {
		next := LEVEL.scope_settings
		if idx := level_get_selected(LEVEL.scope_mode); idx >= 0 && idx < i32(len(SCOPE_MODE_NAMES)) {
			next.mode = Optics.Renderer_Scope_Mode(idx)
		}
		next.magnification = level_get_slider(LEVEL.scope_magnification.slider)
		next.nvg = level_get_checked(LEVEL.scope_nvg_check)
		next.resolution = u32(max(level_get_slider(LEVEL.scope_resolution.slider), 0))
		next.lens_radius = level_get_slider(LEVEL.scope_lens_radius.slider)
		next.lens_softness = level_get_slider(LEVEL.scope_lens_softness.slider)
		next.aux_near_plane = level_get_slider(LEVEL.scope_near_plane.slider)
		next.lens_distortion = level_get_slider(LEVEL.scope_lens_distortion.slider)
		next.chromatic_aberration = level_get_slider(LEVEL.scope_chromatic_aberration.slider)
		next.edge_blur = level_get_slider(LEVEL.scope_edge_blur.slider)
		next.focus = level_get_slider(LEVEL.scope_focus.slider)
		next.vignette = level_get_slider(LEVEL.scope_vignette.slider)
		next.eye_relief = level_get_slider(LEVEL.scope_eye_relief.slider)
		next.parallax = level_get_slider(LEVEL.scope_parallax.slider)
		next.reticle_brightness = level_get_slider(LEVEL.scope_reticle_brightness.slider)
		if next != LEVEL.scope_settings {
			optics.set_scope_settings(&next)
			LEVEL.scope_settings = next
			level_write_optics_readouts(&next)
		}
	}

	if optics.post_settings == nil || optics.set_post_settings == nil do return
	cur_post: Optics.Optics_Post_Settings
	optics.post_settings(&cur_post)
	if !LEVEL.optics_post_loaded {
		LEVEL.optics_post_loaded = true
		LEVEL.optics_post = cur_post
		level_push_optics_post(&cur_post)
		return
	}

	next_post := cur_post
	preset_applied := false
	if idx := level_get_selected(LEVEL.nvg_preset_combo); idx >= 0 && idx < i32(len(NVG_PRESET_NAMES)) {
		preset := Optics.NVG_Tube_Preset(idx)
		if preset != cur_post.nvg_preset {
			if preset == .Custom {
				next_post.nvg_preset = .Custom
			} else {
				Optics.nvg_apply_tube_preset(&next_post, preset)
				level_set_slider(LEVEL.nvg_gain.slider, next_post.nvg_gain)
				preset_applied = true
			}
		}
	}
	if !preset_applied {
		next_post.nvg_gain = level_get_slider(LEVEL.nvg_gain.slider)
	}
	if idx := level_get_selected(LEVEL.thermal_mode_combo); idx >= 0 && idx < i32(len(THERMAL_MODE_NAMES)) {
		next_post.thermal_mode = Optics.Thermal_Overlay_Mode(idx)
	}
	if idx := level_get_selected(LEVEL.thermal_polarity_combo); idx >= 0 && idx < i32(len(THERMAL_POLARITY_NAMES)) {
		next_post.thermal_polarity = Optics.Thermal_Polarity(idx)
	}
	if idx := level_get_selected(LEVEL.thermal_sensor_combo); idx >= 0 && idx < i32(len(THERMAL_SENSOR_NAMES)) {
		next_post.thermal_sensor = Optics.Thermal_Sensor_Preset(idx)
	}
	next_post.thermal_gain = level_get_slider(LEVEL.thermal_gain.slider)
	next_post.thermal_fov_scale = level_get_slider(LEVEL.thermal_fov_scale.slider)
	next_post.thermal_misalignment = level_get_slider(LEVEL.thermal_misalignment.slider)
	next_post.thermal_integration = level_get_slider(LEVEL.thermal_integration.slider)
	next_post.thermal_hysteresis = level_get_slider(LEVEL.thermal_hysteresis.slider)
	desired_masks: [Optics.OPTICS_MAX_PLANES]Optics.Optics_Plane_Mask
	active_masks := 0
	for i in 0 ..< LEVEL.optics_mask_count {
		id := LEVEL.optics_mask_brush_ids[i]
		idx := level_brush_index_by_id(id)
		if idx < 0 do continue
		if mask, ok := level_optics_plane_from_brush(&LEVEL_DOC_VALUE.surface.brushes[idx]); ok {
			if active_masks < len(desired_masks) {
				desired_masks[active_masks] = mask
				LEVEL.optics_mask_brush_ids[active_masks] = id
				active_masks += 1
			}
		}
	}
	if active_masks != LEVEL.optics_mask_count {
		for i in active_masks ..< LEVEL.optics_mask_count {
			LEVEL.optics_mask_brush_ids[i] = CoreEditor.LEVEL_OBJECT_ID_INVALID
		}
		LEVEL.optics_mask_count = active_masks
	}
	next_post.masks = desired_masks
	if next_post != cur_post {
		optics.set_post_settings(&next_post)
		LEVEL.optics_post = next_post
		level_write_optics_post_readouts(&next_post)
	}
}

// level_terrain_chunk_edge is the world chunk edge in metres (project
// Spatial_Settings chunk_size * cell_size), or a preset fallback when unset.
@(private)
level_terrain_chunk_edge :: proc() -> f32 {
	if ps := EXT.settings; ps != nil {
		edge := Core.spatial_chunk_edge(ps.spatial_settings.chunk_size, ps.spatial_settings.cell_size)
		if edge > 0 do return edge
	}
	return f32(LEVEL_TERRAIN_PRESET_CHUNK_CELLS) * LEVEL_DOC_VALUE.terrain.cell_size
}

// level_terrain_view_readout shows the terrain draw distance in metres and in
// world chunks, since the chunk grid is how far the streamer loads/unloads.
@(private)
level_terrain_view_readout :: proc(metres: f32) -> string {
	edge := level_terrain_chunk_edge()
	if edge > 0 do return fmt.tprintf("%.0f m (~%.1f chunks)", metres, metres / edge)
	return fmt.tprintf("%.0f m", metres)
}

@(private)
level_push_gfx :: proc(g: ^Core.Graphics_Settings) {
	level_set_selected(LEVEL.quality_preset_combo, i32(g.quality_preset))
	level_set_slider(LEVEL.gtao_slices.slider, f32(g.gtao_slices))
	level_set_slider(LEVEL.gtao_steps.slider, f32(g.gtao_steps))
	level_set_selected(LEVEL.aa_combo, i32(g.aa))
	level_set_cmaa2_visible(g.aa == .Cmaa2)
	level_set_checked(LEVEL.cmaa2_sharpness_check, g.cmaa2_extra_sharpness)
	level_set_checked(LEVEL.cmaa2_geometry_check, g.cmaa2_geometry_edges)
	level_set_slider(LEVEL.cmaa2_edge_threshold.slider, g.cmaa2_edge_threshold)
	level_set_slider(LEVEL.cmaa2_threshold.slider, g.cmaa2_geometry_threshold)
	level_set_checked(LEVEL.specular_check, g.specular_antialiasing)
	level_set_selected(LEVEL.shadow_quality, i32(Core.graphics_settings_shadow_quality(g)))
	level_set_slider(LEVEL.shadow_angle.slider, g.shadow_light_angular_deg)
	level_set_slider(LEVEL.shadow_softness.slider, g.shadow_softness)
	level_set_checked(LEVEL.sun_contact_check, g.sun_contact_shadows)
	level_set_selected(LEVEL.terrain_quality, i32(Core.graphics_settings_terrain_quality(g)))
	level_set_slider(LEVEL.terrain_view.slider, g.terrain_view_distance)
	level_set_slider(LEVEL.terrain_detail.slider, g.terrain_lod_subdivide)
	level_write_gfx_readouts(g)
}

@(private)
level_write_gfx_readouts :: proc(g: ^Core.Graphics_Settings) {
	level_set_text(
		LEVEL.quality_preset_label,
		fmt.tprintf(
			"Resolved: %s  |  render scale %.2f",
			Core.quality_preset_name(g.quality_preset_resolved), g.resolution_scale,
		),
	)
	level_set_text(LEVEL.gtao_slices.readout, fmt.tprintf("%d", g.gtao_slices))
	level_set_text(LEVEL.gtao_steps.readout, fmt.tprintf("%d", g.gtao_steps))
	level_set_text(LEVEL.cmaa2_threshold.readout, fmt.tprintf("%.3f", g.cmaa2_geometry_threshold))
	level_set_text(LEVEL.cmaa2_edge_threshold.readout, fmt.tprintf("%.3f", g.cmaa2_edge_threshold))
	level_set_text(LEVEL.shadow_angle.readout, fmt.tprintf("%.2f deg", g.shadow_light_angular_deg))
	level_set_text(LEVEL.shadow_softness.readout, fmt.tprintf("%.2f", g.shadow_softness))
	level_set_text(LEVEL.terrain_view.readout, level_terrain_view_readout(g.terrain_view_distance))
	mult := f32(math.pow(2.0, f64(g.terrain_lod_bias)))
	effective := g.terrain_lod_subdivide * mult
	base := Core.terrain_lod_base_level(effective)
	step := u64(1) << uint(base)
	tris := u64(1) << uint(2 * base)
	level_set_text(
		LEVEL.terrain_detail.readout,
		fmt.tprintf("near LOD +%d: step %dx, 1/%dx tris", base, step, tris),
	)
	level_set_text(LEVEL.terrain_lod_bias_label, fmt.tprintf("Mesh LOD bias: %+.0f", g.terrain_lod_bias))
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
	if idx := level_get_selected(LEVEL.quality_preset_combo); idx >= 0 && int(idx) < len(QUALITY_PRESET_NAMES) {
		preset := Core.Quality_Preset(idx)
		if preset != cur.quality_preset {
			next.quality_preset = preset
			renderer.set_graphics_settings(&next)
			if renderer.graphics_settings != nil {
				renderer.graphics_settings(&cur)
			}
			LEVEL.live_gfx = cur
			level_push_gfx(&cur)
			return
		}
	}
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
	next.specular_antialiasing = level_get_checked(LEVEL.specular_check)
	if idx := level_get_selected(LEVEL.shadow_quality); idx >= 0 && int(idx) < len(SHADOW_QUALITY_NAMES) {
		Core.graphics_settings_set_shadow_quality(&next, Core.Shadow_Quality(idx))
	}
	next.shadow_light_angular_deg = level_get_slider(LEVEL.shadow_angle.slider)
	next.shadow_softness = level_get_slider(LEVEL.shadow_softness.slider)
	next.sun_contact_shadows = level_get_checked(LEVEL.sun_contact_check)
	next.terrain_lod_subdivide = level_get_slider(LEVEL.terrain_detail.slider)

	// Terrain quality: presets derive the chunk-unit view distance from the world
	// chunk edge (the same grid the streaming controller uses). Editing the slider
	// directly switches to .Custom.
	chunk_edge := level_terrain_chunk_edge()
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
level_apply_project_values :: proc(chunk_size: u32, cell_size: f32, cubic: bool) {
	level_set_text(LEVEL.chunk_box, fmt.tprintf("%d", chunk_size))
	level_set_text(LEVEL.cell_box, fmt.tprintf("%v", cell_size))
	level_set_checked(LEVEL.cubic_check, cubic)
	level_chunk_summary(chunk_size, cell_size, false)
}

// level_load_project_fields fills the chunk fields from config/project.toml, so
// the panel shows what is on disk rather than the settings the editor booted with.
@(private)
level_load_project_fields :: proc() {
	ps: Core.Project_Settings
	if level_project_read(&ps) {
		level_apply_project_fields(&ps)
		return
	}

	// The file is unreadable; fall back to the boot snapshot.
	settings := EXT.settings
	if settings == nil {
		LEVEL.project_post = Core.level_post_settings_from_settings(Core.DEFAULT_RENDERER_SETTINGS)
		return
	}
	level_apply_project_values(
		settings.spatial_settings.chunk_size,
		settings.spatial_settings.cell_size,
		settings.spatial_settings.cubic,
	)
	LEVEL.project_post = Core.level_post_settings_from_settings(settings.renderer_settings)
}

@(private)
level_apply_project_fields :: proc(ps: ^Core.Project_Settings) {
	level_apply_project_values(
		ps.spatial_settings.chunk_size,
		ps.spatial_settings.cell_size,
		ps.spatial_settings.cubic,
	)
	LEVEL.project_post = Core.level_post_settings_from_settings(ps.renderer_settings)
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

// level_load_environment_field fills the source box from the active level's
// environment override. Empty means the level inherits the project setting.
@(private)
level_load_environment_field :: proc() {
	path := level_doc_open() ? Core.engine_mapdb_environment_hdr() : ""
	level_set_text(LEVEL.hdr_box, path)
	level_sync_hdr_selection(path)
	LEVEL.hdr_doc_version = level_doc_version()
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

// Terrain region controls. Region 0 is the active region, so "remove" always
// removes the one the tools edit; "next" cycles by stable region id.
@(private)
level_region_add_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	before, captured := level_undo_capture_terrain_state()
	if level_terrain_region_add(EXT.allocator) != 0 {
		if captured do _ = level_undo_push_terrain_state(before, "Add terrain region")
	} else if captured {
		level_terrain_doc_snapshot_free(&before, EXT.allocator)
	}
}

@(private)
level_region_remove_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	before, captured := level_undo_capture_terrain_state()
	if level_terrain_region_remove(0, EXT.allocator) {
		if captured do _ = level_undo_push_terrain_state(before, "Remove terrain region")
	} else if captured {
		level_terrain_doc_snapshot_free(&before, EXT.allocator)
	}
}

@(private)
level_region_next_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = level_terrain_region_next()
}

@(private)
level_region_duplicate_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	before, captured := level_undo_capture_terrain_state()
	if id := level_terrain_region_duplicate(0, EXT.allocator); id != 0 {
		if captured do _ = level_undo_push_terrain_state(before, "Duplicate terrain region")
		level_log(fmt.tprintf("terrain: duplicated active region as region %d\n", id), reveal = true)
	} else {
		if captured do level_terrain_doc_snapshot_free(&before, EXT.allocator)
		level_log("terrain: could not duplicate the active region\n", reveal = true)
	}
}

@(private)
level_region_resize_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	cells, cell_size, height_scale, _, fields_ok := level_terrain_read_fields()
	if !fields_ok do return
	before, captured := level_undo_capture_terrain_state()
	if !level_terrain_region_resize(0, cells, cell_size, height_scale, EXT.allocator) {
		if captured do level_terrain_doc_snapshot_free(&before, EXT.allocator)
		level_log(
			"terrain: resize failed (the active region must be materialized and at most 4096 cells)\n",
			reveal = true,
		)
		return
	}
	if captured do _ = level_undo_push_terrain_state(before, "Resize terrain region")
	LEVEL.terrain_status_key = ~u64(0)
	LEVEL.terrain_fields_key = ~u64(0)
	LEVEL.terrain_region_sig = ~u64(0)
	level_log(
		fmt.tprintf(
			"terrain: active region resized to %d cells, %.3g m cells, %.3g m tall\n",
			cells, cell_size, height_scale,
		),
		reveal = true,
	)
}

@(private)
level_terrain_new_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	if level_terrain_generation_active() do level_terrain_generation_cancel()
	cells, cell_size, height_scale, curve, fields_ok := level_terrain_read_fields()
	if !fields_ok do return
	auto_lod, lod_distance, build_ok := level_terrain_read_build()
	if !build_ok do return

	// The active region's stable id and name survive a blank rebuild so selection,
	// undo and persisted names still point at the same region.
	region_id := LEVEL_DOC_VALUE.terrain.region_id
	name := strings.clone(LEVEL_DOC_VALUE.terrain.name, EXT.allocator)
	defer delete(name, EXT.allocator)
	before, captured := level_undo_capture_terrain_state()

	terrain, started := level_terrain_start(cells, cell_size, height_scale)
	if !started {
		if captured do level_terrain_doc_snapshot_free(&before, EXT.allocator)
		return
	}
	level_terrain_set_build(terrain, auto_lod, lod_distance)
	level_terrain_set_height_curve(terrain, curve)
	terrain.region_id = region_id
	if len(name) > 0 do level_string_own(&terrain.name, name, EXT.allocator)
	level_terrain_finish(terrain, "")
	if captured do _ = level_undo_push_terrain_state(before, "Create blank terrain")
	LEVEL.terrain_fields_key = ~u64(0)
	LEVEL.terrain_region_sig = ~u64(0)
	LEVEL.terrain_region_name_id = ~u64(0)
	level_log(
		fmt.tprintf("terrain: created blank %d x %d grid\n", cells, cells), reveal = true,
	)
}

@(private)
level_terrain_clear_deform_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	terrain := &LEVEL_DOC_VALUE.terrain
	if terrain.cells == 0 || terrain.heights == nil do return

	record := len(terrain.heights) <= LEVEL_UNDO_TERRAIN_MAX_SAMPLES
	before: []f32
	if record do before = level_undo_copy_f32(terrain.heights, EXT.allocator)
	if !level_terrain_clear_deformation(terrain) {
		if before != nil do delete(before, EXT.allocator)
		level_log("terrain: no deformation to clear\n")
		return
	}
	if record {
		after := level_undo_copy_f32(terrain.heights, EXT.allocator)
		_ = level_undo_push_terrain(before, after, terrain.region_id, "Clear terrain deformation")
	} else if before != nil {
		delete(before, EXT.allocator)
	}
	level_log("terrain: cleared deformation layer\n", reveal = true)
}

@(private)
level_terrain_delete_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	if level_terrain_generation_active() do level_terrain_generation_cancel()
	if LEVEL.sculpt_stroking || LEVEL.sculpt_undo_before != nil do level_undo_end_terrain_stroke()
	LEVEL.sculpt_stroking = false
	if LEVEL.splat_stroking || LEVEL.splat_undo_before != nil do level_undo_end_splat_stroke()
	LEVEL.splat_stroking = false
	before, captured := level_undo_capture_terrain_state()
	if !level_terrain_delete_active(EXT.allocator) {
		if captured do level_terrain_doc_snapshot_free(&before, EXT.allocator)
		level_log("terrain: nothing to delete\n")
		return
	}
	if captured do _ = level_undo_push_terrain_state(before, "Delete terrain")
	LEVEL.terrain_status_key = ~u64(0)
	LEVEL.splat_status_key = ~u64(0)
	LEVEL.splat_layers_last = -1
	LEVEL.terrain_fields_key = ~u64(0)
	LEVEL.terrain_region_sig = ~u64(0)
	LEVEL.terrain_region_name_id = ~u64(0)
	LEVEL.mesh_active = false
	level_log("terrain: deleted active region\n", reveal = true)
}

@(private)
level_terrain_graph_dialog :: proc "c" (user: rawptr, path: [^]u8, path_len: u32) {
	context = runtime.default_context()
	if path_len == 0 do return
	_ = level_material_bind_graph_path(string(path[:path_len]))
}

// level_geometry_add places the brush type at `type_index` at the centre of the
// viewport in front of the camera. `param` overrides the type's default
// cylinder sides or stair step count when positive. Returns false for a bad index.
@(private)
level_geometry_add :: proc(type_index: int, param: u32 = 0) -> bool {
	if type_index < 0 || type_index >= LEVEL_BRUSH_TYPE_COUNT do return false
	t := LEVEL_BRUSH_TYPES[type_index]
	position := level_viewport_placement_position()
	rotation: quaternion128 = quaternion(w = 1, x = 0, y = 0, z = 0)
	added := -1
	if t.kind == .Convex {
		planes := level_brush_convex_planes(t.size, EXT.allocator)
		added = level_brush_add_convex(
			&LEVEL_DOC_VALUE.surface, position, rotation, planes, "", EXT.allocator,
		)
		if planes != nil do delete(planes, EXT.allocator)
	} else {
		brush_param := t.param
		if param > 0 do brush_param = param
		added = level_brush_add_primitive(
			&LEVEL_DOC_VALUE.surface, t.kind, position, rotation, t.size, brush_param,
			EXT.allocator,
		)
	}
	if added >= 0 {
		LEVEL_DOC_VALUE.surface.brushes[added].size = t.size
		_ = level_undo_push_brush_add(added)
		level_brush_selection_set(LEVEL_DOC_VALUE.surface.brushes[added].id)
	}
	LEVEL.geometry_status_key = -1
	return true
}

// level_dialog_location resolves a project-relative default folder, falling back
// to the project root, on the frame's temp arena.
@(private)
level_dialog_location :: proc(subdir: string) -> cstring {
	return CoreEditor.editor_file_dialog_location(subdir)
}

@(private)
level_brush_source_dialog_location :: proc() -> cstring {
	if root, ok := level_pcg_bake_root(context.temp_allocator); ok {
		return strings.clone_to_cstring(root, context.temp_allocator)
	}
	return level_dialog_location("assets")
}

@(private)
level_dialog_request :: proc(
	key: string,
	filters: []CoreEditor.File_Dialog_Filter,
	location: cstring,
	prefix: string = "level: ",
	kind: CoreEditor.File_Dialog_Kind = .Open,
) {
	err := CoreEditor.editor_file_dialog_request(
		EXT.dialogs, CoreEditor.editor_dialog_id(key), filters, location, kind,
	)
	if err != .None {
		level_log(
			fmt.tprintf("%s%s\n", prefix, CoreEditor.editor_file_dialog_error_text(err)),
			reveal = true,
		)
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
	level_material_sync_base_to_mapdb()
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

// level_sync_terrain_regions updates the region readout, selector and name field,
// and enables region controls only when the active region can be managed.
@(private)
level_sync_terrain_regions :: proc() {
	count := level_terrain_region_count()
	if LEVEL.terrain_region_label != 0 {
		active := &LEVEL_DOC_VALUE.terrain
		level_set_text(
			LEVEL.terrain_region_label,
			fmt.tprintf(
				"Region %d / %d total - %s",
				active.region_id, count, level_terrain_region_display_name(active),
			),
		)
	}

	if LEVEL.terrain_region_combo != 0 {
		sig: u64 = 14695981039346656037
		level_hash_mix(&sig, u64(count))
		level_hash_mix(&sig, level_doc_version())
		for i in 0 ..< count {
			region := level_terrain_region_at(i)
			if region == nil do continue
			level_hash_mix(&sig, region.region_id)
			for c in region.name do level_hash_mix(&sig, u64(c))
			level_hash_mix(&sig, 0xFF)
		}
		if sig != LEVEL.terrain_region_sig {
			names := make([dynamic]string, 0, count, context.temp_allocator)
			for i in 0 ..< count {
				append(&names, level_terrain_region_display_name(level_terrain_region_at(i)))
			}
			level_set_combo_items(LEVEL.terrain_region_combo, names[:])
			LEVEL.terrain_region_sig = sig
			LEVEL.terrain_region_last = 0
			level_set_selected(LEVEL.terrain_region_combo, 0)
		} else {
			selected := level_get_selected(LEVEL.terrain_region_combo)
			if selected != LEVEL.terrain_region_last {
				if selected > 0 && int(selected) < count {
					_ = level_terrain_region_set_active(int(selected))
					LEVEL.terrain_region_last = 0
					LEVEL.terrain_region_sig = ~u64(0)
					LEVEL.terrain_fields_key = ~u64(0)
					LEVEL.terrain_status_key = ~u64(0)
					LEVEL.splat_status_key = ~u64(0)
					LEVEL.splat_layers_last = -1
				} else if selected < 0 || int(selected) >= count {
					level_set_selected(LEVEL.terrain_region_combo, LEVEL.terrain_region_last)
				}
			}
		}
	}

	if LEVEL.terrain_region_name_box != 0 {
		active := &LEVEL_DOC_VALUE.terrain
		key := active.region_id ~ (level_doc_version() * 0x9E3779B97F4A7C15)
		if key != LEVEL.terrain_region_name_id {
			LEVEL.terrain_region_name_id = key
			level_set_text(LEVEL.terrain_region_name_box, active.name)
		} else {
			buf: [64]u8
			text := level_get_text(LEVEL.terrain_region_name_box, buf[:])
			if text != active.name {
				_ = level_terrain_region_rename(0, text, EXT.allocator)
				LEVEL.terrain_region_sig = ~u64(0)
			}
		}
	}

	active := &LEVEL_DOC_VALUE.terrain
	can_manage := active.cells > 0 && !active.source_tiled
	level_set_enabled(LEVEL.terrain_region_duplicate, can_manage)
	level_set_enabled(LEVEL.terrain_region_resize, can_manage)
	level_set_enabled(LEVEL.terrain_region_remove, count > 1)
	level_set_enabled(LEVEL.terrain_region_next, count > 1)
}

// level_sync_terrain_fields seeds the generation controls from the active region
// when that region's authored configuration changes (load, region switch,
// regenerate). It never overwrites a value the user is typing: the key only moves
// when the terrain itself does.
@(private)
level_sync_terrain_fields :: proc() {
	if LEVEL.terrain_chunks_box == 0 || LEVEL.terrain_cell_box == 0 do return
	terrain := &LEVEL_DOC_VALUE.terrain

	key: u64 = 14695981039346656037
	level_hash_mix(&key, u64(terrain.cells))
	level_hash_mix(&key, u64(transmute(u32)terrain.cell_size))
	level_hash_mix(&key, u64(transmute(u32)terrain.height_scale))
	level_hash_mix(&key, u64(terrain.height_curve))
	level_hash_mix(&key, terrain.auto_lod ? 1 : 0)
	level_hash_mix(&key, u64(transmute(u32)terrain.lod_distance))
	level_hash_mix(&key, terrain.region_id)
	if LEVEL.terrain_fields_key == key do return
	LEVEL.terrain_fields_key = key
	if terrain.cells == 0 do return

	chunks := terrain.cells / LEVEL_TERRAIN_CHUNK_CELLS
	if chunks * LEVEL_TERRAIN_CHUNK_CELLS < terrain.cells do chunks += 1
	if chunks < 1 do chunks = 1
	level_set_text(LEVEL.terrain_chunks_box, fmt.tprintf("%d", chunks))
	level_set_text(LEVEL.terrain_cell_box, fmt.tprintf("%.4g", terrain.cell_size))
	level_set_text(LEVEL.terrain_height_box, fmt.tprintf("%.4g", terrain.height_scale))
	if int(terrain.height_curve) <= int(LEVEL_TERRAIN_HEIGHT_CURVE.Cubic) {
		level_set_selected(LEVEL.terrain_curve_combo, i32(terrain.height_curve))
	}
	level_set_checked(LEVEL.terrain_auto_lod, terrain.auto_lod)
	level_set_text(LEVEL.terrain_lod_box, fmt.tprintf("%.4g", terrain.lod_distance))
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

// level_sync_terrain_pages shows the streaming page inspector: resident pages,
// the follow window, resident chunks and the bounded GPU height memory. The
// values come through engine_renderer_stats, so it reflects the live streamer.
@(private)
level_sync_terrain_pages :: proc() {
	if LEVEL.terrain_pages_label == 0 do return
	stats: Core.Renderer_Stats
	text := "Stream: no resident pages"
	if Core.engine_renderer_stats(&stats) && stats.terrain.resident_pages > 0 {
		ts := stats.terrain
		text = fmt.tprintf(
			"Stream: %d/%d pages, window %dx%d, chunks %d/%d, %d LODs, %.1f MiB",
			ts.resident_pages, ts.page_cap,
			ts.window_pages_x, ts.window_pages_z,
			ts.resident_chunks, ts.world_chunks,
			ts.lod_count,
			f64(ts.resident_bytes) / (1024.0 * 1024.0),
		)
	}
	// Only rewrite the label when the text changes (an idle panel allocates
	// nothing); the fixed buffer avoids owning the temp string.
	n := min(len(text), len(LEVEL.terrain_pages_text))
	if n == LEVEL.terrain_pages_len && string(LEVEL.terrain_pages_text[:n]) == text do return
	for i in 0 ..< n do LEVEL.terrain_pages_text[i] = text[i]
	LEVEL.terrain_pages_len = n
	level_set_text(LEVEL.terrain_pages_label, text)
}

// level_ensure_map gives the level a real MapDB document so authored terrain has
// a backing node (hierarchy row, selection/gizmo and save). A brand-new editor
// has no document until New Level or the first generated terrain; generating
// terrain implicitly starts an untitled level rather than silently dropping the
// heightfield (which left it out of the hierarchy and unselectable).
@(private)
level_ensure_map :: proc() -> bool {
	if Core.engine_mapdb_has_map() do return true
	res := Core.engine_mapdb_new_bmap()
	if res.error != .None {
		level_log(
			fmt.tprintf("terrain: could not start a level: %v (%s)\n", res.error, res.message),
			reveal = true,
		)
		return false
	}
	// The new document is a different identity; drop the previous level's cached
	// authoring layers before the fresh grid is reserved.
	_ = level_doc_refresh()
	return true
}

// level_terrain_start reserves a terrain centred on the world origin, so the grid
// spans [-span/2, +span/2] on X and Z.
@(private)
level_terrain_start :: proc(
	cells: u32,
	cell_size, height_scale: f32,
) -> (terrain: ^LEVEL_TERRAIN, ok: bool) {
	level_ensure_map()
	terrain = &LEVEL_DOC_VALUE.terrain
	old_splat_layers := strings.clone(terrain.splat_layer_asset, EXT.allocator)
	defer delete(old_splat_layers, EXT.allocator)
	span := f32(cells) * cell_size
	origin := [3]f32{-span * 0.5, 0, -span * 0.5}
	if !level_terrain_reserve(terrain, cells, cell_size, height_scale, origin, EXT.allocator) {
		level_log("terrain: could not allocate the heightfield\n", reveal = true)
		return terrain, false
	}
	if len(old_splat_layers) > 0 {
		_ = level_splat_layers_adopt_path(terrain, old_splat_layers, EXT.allocator, false)
	}
	return terrain, true
}

// level_terrain_frame_camera anchors the viewport at the terrain centre from a
// capped near distance. Generation and a sidecar reload both use it so a large
// field is not fitted whole (which flings the camera kilometres away and makes
// the surface look flat or disappear past the far plane).
@(private)
level_terrain_frame_camera :: proc(terrain: ^LEVEL_TERRAIN) {
	ep := EXT.ep
	if ep == nil || ep.set_camera_pose == nil || terrain.cells == 0 do return
	span := f32(terrain.cells) * terrain.cell_size
	cx := terrain.origin.x + span * 0.5
	cz := terrain.origin.z + span * 0.5
	center_h, center_ok := level_terrain_height_at(terrain, cx, cz)
	if !center_ok do center_h = terrain.origin.y
	d := clamp(span * 0.15, f32(48), f32(256))
	_ = ep.set_camera_pose(
		ep.instance,
		[3]f32{cx, center_h + d * 0.6, cz + d},
		[3]f32{cx, center_h, cz},
	)
}

// level_terrain_finish records the source, selects the fresh terrain and frames
// the viewport on it, so its node appears in the hierarchy/gizmo at once and the
// surface is on screen instead of leaving the camera parked at the origin.
@(private)
level_terrain_finish :: proc(terrain: ^LEVEL_TERRAIN, source: string) {
	level_terrain_set_source(terrain, source, EXT.allocator)
	LEVEL_DOC_VALUE.version += 1
	LEVEL.terrain_status_key = ~u64(0)
	LEVEL.splat_status_key = ~u64(0)
	LEVEL.splat_layers_last = -1

	ep := EXT.ep
	if ep == nil do return
	// The fill moved the centre height, so re-seat the gizmo handle on the
	// authored origin before selecting it.
	_ = level_terrain_entity_bind(terrain)
	if terrain.has_entity && ep.select_entity != nil {
		_ = ep.select_entity(ep.instance, terrain.entity)
	}
	level_terrain_frame_camera(terrain)
}

@(private)
level_terrain_regenerate_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	// While a background build runs this button cancels it.
	if level_terrain_generation_active() {
		level_terrain_generation_cancel()
		return
	}
	_ = level_terrain_regenerate()
}

// level_terrain_regenerate re-runs the existing source with the current field
// values, preserving the terrain's world position and material bindings. Editing
// the size, cell size, height scale, filter or mesh method and pressing this is
// the "update values" path.
@(private)
level_terrain_regenerate :: proc() -> bool {
	terrain := &LEVEL_DOC_VALUE.terrain
	if terrain.cells == 0 || (terrain.heights == nil && !terrain.source_tiled) {
		level_log("terrain: generate a terrain before regenerating\n", reveal = true)
		return false
	}
	if len(terrain.source) == 0 {
		level_log("terrain: this terrain has no source to regenerate from\n", reveal = true)
		return false
	}

	// The generators clear and replace the active terrain, so clone what must
	// survive the round trip.
	source := strings.clone(terrain.source, EXT.allocator)
	defer delete(source, EXT.allocator)
	material := strings.clone(terrain.material, EXT.allocator)
	defer if len(material) > 0 do delete(material, EXT.allocator)
	material_graph := strings.clone(terrain.material_graph, EXT.allocator)
	defer if len(material_graph) > 0 do delete(material_graph, EXT.allocator)
	region_name := strings.clone(terrain.name, EXT.allocator)
	defer delete(region_name, EXT.allocator)
	base_color := terrain.base_color
	region_id := terrain.region_id
	old_center := level_terrain_center(terrain)
	old_floor := terrain.origin.y

	is_graph := filepath.ext(source) == ".bgraph"
	generated: bool
	if is_graph {
		if LEVEL_GRAPH.gui == nil || LEVEL_GRAPH.graph.index == 0 {
			level_log(
				"terrain: open the Terrain Graph once to regenerate from it\n", reveal = true,
			)
			return false
		}
		generated = level_graph_generate()
	} else {
		generated = level_terrain_generate(source)
	}
	if !generated do return false
	// A tiled generation runs in the background; its install step applies the
	// carried material and framing, so there is nothing synchronous to do here.
	if level_terrain_generation_active() do return true

	fresh := &LEVEL_DOC_VALUE.terrain
	if len(material) > 0 do level_terrain_set_material(fresh, material, base_color, EXT.allocator)
	if len(material_graph) > 0 {
		level_terrain_set_material_graph(fresh, material_graph, EXT.allocator)
	}
	level_material_sync_base_to_mapdb()
	fresh.region_id = region_id
	if len(region_name) > 0 do level_string_own(&fresh.name, region_name, EXT.allocator)

	// Keep the same world centre and floor height even when the new size differs.
	// A tiled region is built at a centred origin its .bmap tiles carry, so
	// translating the editor grid would desync it from the rendered source.
	if !fresh.source_tiled {
		span := f32(fresh.cells) * fresh.cell_size
		target_origin := [3]f32{old_center.x - span * 0.5, old_floor, old_center.z - span * 0.5}
		level_terrain_translate_to(fresh, target_origin)
	}
	_ = level_terrain_entity_bind(fresh)
	level_terrain_frame_camera(fresh)
	LEVEL_DOC_VALUE.version += 1
	level_touch_authoring()

	level_log(
		fmt.tprintf(
			"terrain: regenerated %d x %d cells from %s\n",
			fresh.cells, fresh.cells, fresh.source,
		),
		reveal = true,
	)
	return true
}

// level_terrain_read_build reads the LOD controls for the CDLOD grid builder.
@(private)
level_terrain_read_build :: proc() -> (
	auto_lod: bool,
	lod_distance: f32,
	ok: bool,
) {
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
		return false, 0, false
	}
	return level_get_checked(LEVEL.terrain_auto_lod), lod, true
}

// level_terrain_generate resamples an 8- or 16-bit PNG heightmap into the document
// heightfield. The image is decoded first so a bad file never clears a terrain.
@(private)
level_terrain_generate :: proc(path: string) -> bool {
	cells, cell_size, height_scale, curve, fields_ok := level_terrain_read_fields()
	if !fields_ok do return false
	auto_lod, lod_distance, build_ok := level_terrain_read_build()
	if !build_ok do return false
	if level_terrain_generation_active() {
		level_log("terrain: a generation is already running\n", reveal = true)
		return false
	}

	saved := context.allocator
	img, err := png.load_from_file(path, {}, EXT.allocator)
	context.allocator = saved
	if err != nil {
		level_log(fmt.tprintf("terrain: could not load %s\n", filepath.base(path)), reveal = true)
		return false
	}
	// The tiled build takes ownership of `img`; every other path frees it here.
	transferred := false
	defer if !transferred do image.destroy(img, EXT.allocator)

	if img.width <= 0 || img.height <= 0 || img.channels < 1 {
		level_log("terrain: the heightmap has no pixels\n", reveal = true)
		return false
	}
	if img.depth != 8 && img.depth != 16 {
		level_log("terrain: heightmap must be an 8- or 16-bit PNG\n", reveal = true)
		return false
	}

	// Above the materialize cap, resample the image straight into the paged .bmap
	// tiled section instead of allocating a full flat field. This runs in the
	// background and keeps `img` alive until it finishes.
	if cells > TERRAIN_EDITOR_MATERIALIZE_MAX_CELLS {
		state := LEVEL_TILED_SAMPLE{image = img}
		started := level_terrain_generate_tiled(
			cells, cell_size, height_scale, state, path,
			auto_lod, lod_distance, curve,
		)
		if started do transferred = true
		return started
	}

	terrain, started := level_terrain_start(cells, cell_size, height_scale)
	if !started do return false
	level_terrain_set_build(terrain, auto_lod, lod_distance)
	level_terrain_set_height_curve(terrain, curve)

	if !level_terrain_fill(
		terrain, img.pixels[:], img.width, img.height, img.channels, img.depth, curve,
	) {
		level_log("terrain: could not resample the heightmap\n", reveal = true)
		return false
	}

	level_terrain_finish(terrain, path)
	if level_terrain_load_delta_sidecar(terrain, EXT.allocator) {
		level_log(fmt.tprintf("terrain: loaded deformation beside %s\n", filepath.base(path)))
	}
	level_log(
		fmt.tprintf("terrain: generated %d x %d cells from %s\n", cells, cells, path),
		reveal = true,
	)
	return true
}

// level_hdr_apply_pressed stores the source on the current level and queues a
// live rebake, which the renderer consumes on its submit worker.
@(private)
level_hdr_apply_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()

	if !level_doc_open() {
		level_log("level: open a level to set its environment\n", reveal = true)
		return
	}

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

	if !Core.engine_mapdb_set_environment_hdr(path) {
		level_log("level: could not store the environment on the level\n", reveal = true)
		return
	}
	level_set_text(LEVEL.hdr_box, path)
	level_sync_hdr_selection(path)

	if len(path) > 0 {
		level_log(fmt.tprintf("level: environment set to %s; rebaking\n", path), reveal = true)
	} else {
		level_log("level: environment cleared; using the project default\n", reveal = true)
	}
	level_refresh_live_source()
}

@(private)
level_post_save_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	if !level_doc_open() {
		level_log("level: open a level to save post settings\n", reveal = true)
		return
	}
	if !Core.engine_mapdb_set_post_settings(&LEVEL.live_post) {
		level_log("level: could not store post settings on the level\n", reveal = true)
		return
	}
	LEVEL_DOC_VALUE.post = LEVEL.live_post
	LEVEL_DOC_VALUE.has_post = true

	gfx := LEVEL.live_gfx
	if renderer := EXT.renderer; renderer != nil && renderer.graphics_settings != nil {
		renderer.graphics_settings(&gfx)
	}
	wrote := level_project_write({
		set_gfx = true,
		quality_preset = gfx.quality_preset,
		aa = gfx.aa,
		cmaa2_extra_sharpness = gfx.cmaa2_extra_sharpness,
		cmaa2_geometry_edges = gfx.cmaa2_geometry_edges,
		cmaa2_geometry_threshold = gfx.cmaa2_geometry_threshold,
		cmaa2_edge_threshold = gfx.cmaa2_edge_threshold,
		gtao_slices = gfx.gtao_slices,
		gtao_steps = gfx.gtao_steps,
		specular_antialiasing = gfx.specular_antialiasing,
		shadow_pcf_taps = gfx.shadow_pcf_taps,
		shadow_light_angular_deg = gfx.shadow_light_angular_deg,
		shadow_softness = gfx.shadow_softness,
		sun_contact_shadows = gfx.sun_contact_shadows,
		terrain_lod_subdivide = gfx.terrain_lod_subdivide,
	})
	if !wrote do return
	level_sync_post_status(&LEVEL.live_post)
	level_log("level: post settings stored in the level; graphics settings saved to config/project.toml\n", reveal = true)
}

@(private)
level_post_reset_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()

	ps: Core.Project_Settings
	if !level_project_read(&ps) do return
	post := Core.level_post_settings_from_settings(ps.renderer_settings)
	LEVEL.project_post = post
	LEVEL.live_post = post
	_ = Core.engine_mapdb_set_post_settings(nil)
	LEVEL_DOC_VALUE.post = {}
	LEVEL_DOC_VALUE.has_post = false
	level_apply_post_to_renderer(&post)
	level_push_post(&post)

	// Graphics-quality fields live on the same renderer_settings block.
	gfx: Core.Graphics_Settings
	if renderer := EXT.renderer; renderer != nil && renderer.graphics_settings != nil {
		renderer.graphics_settings(&gfx)
	}
	gfx.quality_preset           = ps.renderer_settings.quality_preset
	gfx.ambient_light            = ps.renderer_settings.ambient_light
	gfx.aa                       = ps.renderer_settings.aa
	gfx.cmaa2_extra_sharpness    = ps.renderer_settings.cmaa2_extra_sharpness
	gfx.cmaa2_geometry_edges     = ps.renderer_settings.cmaa2_geometry_edges
	gfx.cmaa2_geometry_threshold = ps.renderer_settings.cmaa2_geometry_threshold
	gfx.cmaa2_edge_threshold     = ps.renderer_settings.cmaa2_edge_threshold
	gfx.gtao_slices              = ps.renderer_settings.gtao_slices
	gfx.gtao_steps               = ps.renderer_settings.gtao_steps
	gfx.specular_antialiasing    = ps.renderer_settings.specular_antialiasing
	gfx.shadow_pcf_taps          = ps.renderer_settings.shadow_pcf_taps
	gfx.shadow_light_angular_deg = ps.renderer_settings.shadow_light_angular_deg
	gfx.shadow_softness          = ps.renderer_settings.shadow_softness
	gfx.sun_contact_shadows      = ps.renderer_settings.sun_contact_shadows
	gfx.terrain_lod_subdivide    = ps.renderer_settings.terrain_lod_subdivide
	LEVEL.live_gfx = gfx
	if renderer := EXT.renderer; renderer != nil && renderer.set_graphics_settings != nil {
		renderer.set_graphics_settings(&gfx)
	}
	level_push_gfx(&gfx)
	level_log("level: post settings reset to project defaults\n", reveal = true)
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
	set_chunks: bool,
	chunk_size: u32,
	cell_size:  f32,
	cubic:      bool,

	// Graphics-quality fields (top-level renderer settings, not the post chain).
	set_gfx:                  bool,
	quality_preset:           Core.Quality_Preset,
	aa:                       Core.Anti_Aliasing_Mode,
	cmaa2_extra_sharpness:    bool,
	cmaa2_geometry_edges:     bool,
	cmaa2_geometry_threshold: f32,
	cmaa2_edge_threshold:     f32,
	gtao_slices:              u32,
	gtao_steps:               u32,
	specular_antialiasing:    bool,
	shadow_pcf_taps:          u32,
	shadow_light_angular_deg: f32,
	shadow_softness:          f32,
	sun_contact_shadows:      bool,
	terrain_lod_subdivide:    f32,
}

@(private)
level_project_root :: proc(allocator: mem.Allocator = context.allocator) -> (string, bool) {
	return CoreEditor.editor_project_root(allocator)
}

@(private)
level_project_config_path :: proc(allocator: mem.Allocator) -> (string, bool) {
	root, ok := level_project_root(allocator)
	if !ok do return "", false
	defer delete(root, allocator)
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
	return ProjectIO.load_project_settings_into(out, path)
}

// level_project_write_file loads the file first: writing a whole-file snapshot
// from the boot settings would revert a field another surface changed.
@(private)
level_project_write_file :: proc(path: string, patch: Level_Project_Patch) -> bool {
	old := context.allocator
	context.allocator = context.temp_allocator
	defer context.allocator = old

	next: Core.Project_Settings
	if !ProjectIO.load_project_settings_into(&next, path) {
		level_log("level: could not read config/project.toml\n", reveal = true)
		return false
	}

	if patch.set_chunks {
		next.spatial_settings.chunk_size = patch.chunk_size
		next.spatial_settings.cell_size  = patch.cell_size
		next.spatial_settings.cubic      = patch.cubic
	}
	if patch.set_gfx {
		next.renderer_settings.quality_preset           = patch.quality_preset
		next.renderer_settings.aa                       = patch.aa
		next.renderer_settings.cmaa2_extra_sharpness    = patch.cmaa2_extra_sharpness
		next.renderer_settings.cmaa2_geometry_edges     = patch.cmaa2_geometry_edges
		next.renderer_settings.cmaa2_geometry_threshold = patch.cmaa2_geometry_threshold
		next.renderer_settings.cmaa2_edge_threshold     = patch.cmaa2_edge_threshold
		next.renderer_settings.gtao_slices              = patch.gtao_slices
		next.renderer_settings.gtao_steps               = patch.gtao_steps
		next.renderer_settings.specular_antialiasing    = patch.specular_antialiasing
		next.renderer_settings.shadow_pcf_taps          = patch.shadow_pcf_taps
		next.renderer_settings.shadow_light_angular_deg = patch.shadow_light_angular_deg
		next.renderer_settings.shadow_softness          = patch.shadow_softness
		next.renderer_settings.sun_contact_shadows      = patch.sun_contact_shadows
		next.renderer_settings.terrain_lod_subdivide    = patch.terrain_lod_subdivide
	}

	if !ProjectIO.save_project_settings_into(&next, path) {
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
	ep.log(ep.instance, CoreEditor.Editor_String{data = raw_data(text), len = u32(len(text))})
}
