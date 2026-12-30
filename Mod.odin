// Level authoring extension for BF_Editor: the Level Tools panel, the terrain
// and terrain-material graphs, and their editor-time actions.
package BF_Editor_Level

import "core:log"
import "core:mem"
import "../../Core"

import CoreEditor "../../Core/Editor"
import CoreSchema "../../Core/Schema"
import CoreUI "../../Core/UI"
import Optics "../../Shared/Optics_ABI"
// === MODULE_IDENTITY (parsed by rbs) ===
IDENTITY :: Core.Lib_Descriptor {
	api_version    = Core.LIB_API_VERSION,
	name           = "BF_Editor_Level",
	version        = Core.Version{0, 1, 0},
	author         = "armscream",
	description    = "Level authoring tool extension for BF_Editor (environment, HDR, chunks, terrain/sculpt/geometry sections).",
	component_kind = .Extension,
	type           = .Editor,
	flags          = {.Editor_Only},
	capabilities   = {.Editor},
	dependencies   = {
		{
			name            = "BF_Editor",
			min_version     = Core.Version{0, 2, 0},
			max_version     = Core.Version{9, 9, 9},
			has_min_version = true,
			has_max_version = true,
			optional        = false,
		},
		{
			name            = "BF_GPU",
			min_version     = Core.Version{0, 0, 1},
			max_version     = Core.Version{9, 9, 9},
			has_min_version = true,
			has_max_version = true,
			optional        = false,
		},
		{
			name            = "BF_UI",
			min_version     = Core.Version{0, 2, 0},
			max_version     = Core.Version{9, 9, 9},
			has_min_version = true,
			has_max_version = true,
			optional        = false,
		},
	},
	dependency_count = 3,
}
// === END MODULE_IDENTITY ===

LEVEL_PCG_TOOL_KEY :: "level_pcg"
LEVEL_TOOL_KEY     :: "level_editor"

LEVEL_MATERIAL_GRAPH_INSPECTOR_KEY      :: "level_terrain_material_graph_node"
LEVEL_MATERIAL_FILE_INSPECTOR_KEY       :: "level_material_graph_node"
LEVEL_PCG_GRAPH_INSPECTOR_KEY           :: "level_pcg_graph_node"
LEVEL_SCRIPT_GRAPH_INSPECTOR_KEY        :: "level_script_graph_node"

@(private)
level_terrain_graph_inspector_target: LEVEL_GRAPH_INSPECTOR_TARGET
@(private)
level_material_graph_inspector_target: LEVEL_GRAPH_INSPECTOR_TARGET
@(private)
level_material_file_inspector_target: LEVEL_GRAPH_INSPECTOR_TARGET
@(private)
level_pcg_graph_inspector_target: LEVEL_GRAPH_INSPECTOR_TARGET
@(private)
level_script_graph_inspector_target: LEVEL_GRAPH_INSPECTOR_TARGET

// Target_Decl mirrors the manifest target shape (module name + version range).
@(private)
Target_Decl :: CoreEditor.Target_Decl

// === TARGETS (parsed by rbs) ===
TARGETS := [?]Target_Decl {
	{
		module          = "BF_Editor",
		min_version     = Core.Version{0, 2, 0},
		max_version     = Core.Version{9, 9, 9},
		has_min_version = true,
		has_max_version = true,
	},
}
// === END TARGETS ===

MODULE_API := Core.LIB_API {
	descriptor = IDENTITY,
	load       = module_load,
	register   = module_register,
	activate   = module_activate,
	deactivate = module_deactivate,
	unload     = module_unload,
}

when #config(BUILDING_BF_EDITOR_LEVEL_DLL, false) {
	@(export)
	bifrost_lib_get_api :: proc() -> ^Core.LIB_API {
		return &MODULE_API
	}
}

EXT_STATE :: struct {
	allocator: mem.Allocator,
	settings:  ^Core.Project_Settings,
	services:  ^Core.Service_Registry,
	widgets:   ^CoreUI.UI_Widget_Service,
	ui:        ^CoreUI.UI_Service,
	renderer:  ^Core.Renderer_Service_ABI,
	optics:    ^Optics.Optics_Service_ABI,
	dialogs:   ^CoreEditor.File_Dialog_Service_ABI,
	mapdb:     ^Core.Map_DB_Service_ABI,
	schemas:   ^CoreSchema.Schema_Registry,
	ep:        ^CoreEditor.Editor_Extension_Point,
	ui_ctx:    rawptr,

	panel:         u64,
	panel_pcg:     u64,
	built:         bool,
	state_initialized: bool,
	handle:        u64,

	dialog_registered:              bool,
	heightmap_dialog_registered:    bool,
	graph_dialog_registered:        bool,
	pcg_graph_dialog_registered:    bool,
	pcg_graph_path_dialog_registered: bool,
	script_graph_dialog_registered: bool,
	pcg_asset_dialog_registered:    bool,
	prefab_dialog_registered:       bool,
	prefab_load_dialog_registered:  bool,
	prefab_save_dialog_registered:  bool,
	prefab_source_dialog_registered: bool,
	material_dialog_registered:     bool,
	material_graph_dialog_registered: bool,
	material_graph_save_dialog_registered: bool,
	material_file_graph_dialog_registered: bool,
	material_file_graph_save_dialog_registered: bool,
	material_texture_dialog_registered: bool,
	terrain_graph_dialog_registered: bool,
	level_io_registered:            bool,
	slayer_dialog_registered:       bool,
	pcg_slayer_dialog_registered:   bool,
	brush_source_dialog_registered: bool,
	socket_preview_dialog_registered: bool,
}

EXT := EXT_STATE{}

module_load :: proc(ctx: ^Core.Lib_Context) -> bool {
	EXT.allocator = context.allocator
	shared_session_init(EXT.allocator)
	log.info("[BF_Editor_Level] loaded")
	return true
}

module_register :: proc(ctx: ^Core.Lib_Context) -> bool {
	EXT.settings = Core.project_settings_from_lib(ctx)
	reg := CoreEditor.editor_service_registry(ctx)
	EXT.services = reg
	// A module DLL links its own Core, so the SDK helpers (engine_mapdb_*,
	// used to back the terrain with a MapDB node) must be pointed at the
	// host-owned registry. Mirrors BF_Editor.module_register.
	if reg != nil do Core.engine_sdk_bind_registry(reg)
	if reg != nil {
		EXT.widgets  = cast(^CoreUI.UI_Widget_Service)CoreEditor.editor_find_service(reg, CoreUI.UI_WIDGET_SERVICE_NAME)
		EXT.ui       = cast(^CoreUI.UI_Service)CoreEditor.editor_find_service(reg, CoreUI.UI_SERVICE_NAME)
		EXT.renderer = cast(^Core.Renderer_Service_ABI)CoreEditor.editor_find_service(reg, Core.RENDERER_SERVICE_NAME)
		EXT.optics   = cast(^Optics.Optics_Service_ABI)CoreEditor.editor_find_service(reg, Optics.OPTICS_SERVICE_NAME)
		EXT.dialogs  = cast(^CoreEditor.File_Dialog_Service_ABI)CoreEditor.editor_find_service(reg, CoreEditor.FILE_DIALOG_SERVICE_NAME)
		EXT.mapdb    = cast(^Core.Map_DB_Service_ABI)CoreEditor.editor_find_service(reg, Core.MAPDB_SERVICE_NAME)
		EXT.ep       = cast(^CoreEditor.Editor_Extension_Point)CoreEditor.editor_find_service(
			reg, CoreEditor.EDITOR_EXTENSION_POINT_SERVICE_NAME,
		)
	}
	if raw := Core.lib_context_query(
		ctx,
		Core.CORE_LIB_INTERFACE_SCHEMA_REGISTRY,
		Core.SCHEMA_REGISTRY_API_VERSION,
	); raw != nil {
		EXT.schemas = cast(^CoreSchema.Schema_Registry)raw
	}

	if EXT.ep == nil {
		log.warn("[BF_Editor_Level] editor extension point not found; Level Tools is disabled")
	} else {
		if EXT.ep.api_version >= 37 && EXT.ep.set_preview_provider != nil {
			_ = EXT.ep.set_preview_provider(EXT.ep, rawptr(&EXT), level_preview_material_provider)
		}
		level_register_hotkeys()
		level_register_cancel_handler()
		level_register_delete_handler()
		if EXT.ep.api_version >= 27 && EXT.ep.set_terrain_material_graph_handler != nil {
			handler := CoreEditor.Editor_Terrain_Graph_Handler{
				user       = rawptr(&EXT),
				is_terrain = level_terrain_graph_is_terrain,
				get_path   = level_terrain_graph_get_path,
				set_path   = level_terrain_graph_set_path,
				create_new = level_terrain_graph_create,
			}
			_ = EXT.ep.set_terrain_material_graph_handler(EXT.ep, &handler)
		}
		if EXT.ep.api_version >= 38 && EXT.ep.set_material_graph_handler != nil {
			handler := CoreEditor.Editor_Material_Graph_Handler{
				user = rawptr(&EXT),
				open = level_material_file_open_for_material,
			}
			_ = EXT.ep.set_material_graph_handler(EXT.ep, &handler)
		}
	}

	// Registration order is module-first: BF_Editor.UiStep (which applies tool
	// visibility) runs before this panel's sync.
	if api_raw := Core.lib_context_query(
		ctx,
		Core.CORE_LIB_INTERFACE_COMPONENT_REGISTRATION,
		Core.COMPONENT_REGISTRATION_API_VERSION,
	); api_raw != nil {
		api := cast(^Core.Component_Registration_API)api_raw
		if !level_service_register(ctx, api) {
			log.warn("[BF_Editor_Level] failed to register the Level Authoring Service")
		}
		if !api.add_system(ctx, Core.System_Registration {
			name    = LEVEL_MATERIAL_BAKE_SYSTEM_NAME,
			execute = level_material_bake_step,
			info    = Core.System_Info{stage = .Update, domain = .Editor},
		}) {
			log.warn("[BF_Editor_Level] failed to register the material bake system")
		}
	}
	if EXT.ep != nil && EXT.ep.api_version >= 32 && EXT.ep.add_step != nil {
		_ = EXT.ep.add_step(EXT.ep, rawptr(&EXT), level_step)
		_ = EXT.ep.add_step(EXT.ep, rawptr(&EXT), level_pcg_step)
	} else {
		log.warn("[BF_Editor_Level] editor extension point has no step hook; Level tools stay idle")
	}
	return true
}

module_activate :: proc(ctx: ^Core.Lib_Context) -> bool {
	if EXT.ep == nil do return true
	log.info("[BF_Editor_Level] activate: hotkeys")
	level_register_hotkeys()
	level_register_cancel_handler()
	level_register_delete_handler()
	log.info("[BF_Editor_Level] activate: Level Tools")

	EXT.handle = level_add_tool(
		LEVEL_TOOL_KEY, "Level Tools", "Level Editor", .Top, true,
		LEVEL_PANEL_MIN_W, level_build_panel,
	)
	if EXT.handle == 0 {
		log.warn("[BF_Editor_Level] failed to register the Level Tools panel")
	}
	log.info("[BF_Editor_Level] activate: Terrain Graph")

	// The graphs dock as tabs of the viewport host: whole-cell, minimised by
	// selecting the Viewport tab, restored from the Tools menu. The terrain graph
	// opens from the Terrain section.
	if level_add_tool(
		LEVEL_GRAPH_TOOL_KEY, "Terrain Graph", "Terrain Graph", .Center, false, 0, level_graph_build,
	) == 0 {
		log.warn("[BF_Editor_Level] failed to register the Terrain Graph panel")
	}
	log.info("[BF_Editor_Level] activate: Terrain Material Graph")
	if level_add_tool(
		LEVEL_MATERIAL_GRAPH_TOOL_KEY, "Terrain Material Graph", "Terrain Material Graph",
		.Center, false, 0, level_material_graph_build,
	) == 0 {
		log.warn("[BF_Editor_Level] failed to register the Terrain Material Graph panel")
	}
	log.info("[BF_Editor_Level] activate: Material Graph")
	if level_add_tool(
		LEVEL_MATERIAL_FILE_TOOL_KEY, "Material Graph", "Material Graph",
		.Center, false, 0, level_material_file_build,
	) == 0 {
		log.warn("[BF_Editor_Level] failed to register the Material Graph panel")
	}
	log.info("[BF_Editor_Level] activate: PCG")
	if level_add_tool(
		LEVEL_PCG_TOOL_KEY, "PCG", "PCG", .Top, false, LEVEL_PANEL_MIN_W,
		level_build_pcg_panel, "level_editor",
	) == 0 {
		log.warn("[BF_Editor_Level] failed to register the PCG panel")
	}
	log.info("[BF_Editor_Level] activate: Inspector tabs")
	if EXT.ep.api_version >= 25 && EXT.ep.add_tool_tab != nil {
		sculpt := CoreEditor.Editor_Tool_Tab_Desc {
			host_key = CoreEditor.editor_string("inspector"),
			key      = CoreEditor.editor_string("level_sculpt"),
			title    = CoreEditor.editor_string("Sculpt"),
			build    = level_build_sculpt_page,
			user     = rawptr(&EXT),
		}
		if EXT.ep.add_tool_tab(EXT.ep, &sculpt) == 0 {
			log.warn("[BF_Editor_Level] failed to register the Sculpt inspector page")
		}
		portal := CoreEditor.Editor_Tool_Tab_Desc {
			host_key = CoreEditor.editor_string("inspector"),
			key      = CoreEditor.editor_string("level_portal"),
			title    = CoreEditor.editor_string("Culling Portal"),
			build    = level_build_portal_page,
			user     = rawptr(&EXT),
		}
		if EXT.ep.add_tool_tab(EXT.ep, &portal) == 0 {
			log.warn("[BF_Editor_Level] failed to register the Culling Portal inspector page")
		}
		uv := CoreEditor.Editor_Tool_Tab_Desc {
			host_key = CoreEditor.editor_string("inspector"),
			key      = CoreEditor.editor_string("level_uv"),
			title    = CoreEditor.editor_string("UV"),
			build    = level_build_uv_page,
			user     = rawptr(&EXT),
		}
		if EXT.ep.add_tool_tab(EXT.ep, &uv) == 0 {
			log.warn("[BF_Editor_Level] failed to register the UV inspector page")
		}
		sockets := CoreEditor.Editor_Tool_Tab_Desc {
			host_key = CoreEditor.editor_string("inspector"),
			key      = CoreEditor.editor_string("level_socket"),
			title    = CoreEditor.editor_string("Sockets"),
			build    = level_build_socket_page,
			user     = rawptr(&EXT),
		}
		if EXT.ep.add_tool_tab(EXT.ep, &sockets) == 0 {
			log.warn("[BF_Editor_Level] failed to register the Socket inspector page")
		}
	}
	log.info("[BF_Editor_Level] activate: PCG Graph")
	if level_add_tool(
		LEVEL_PCG_GRAPH_TOOL_KEY, "PCG Graph", "PCG Graph", .Center, false, 0,
		level_pcg_graph_build,
	) == 0 {
		log.warn("[BF_Editor_Level] failed to register the PCG Graph panel")
	}
	log.info("[BF_Editor_Level] activate: Script Graph")
	if level_add_tool(
		LEVEL_SCRIPT_GRAPH_TOOL_KEY, "Script Graph", "Script Graph", .Center, false, 0,
		level_script_graph_build,
	) == 0 {
		log.warn("[BF_Editor_Level] failed to register the Script Graph panel")
	}
	log.info("[BF_Editor_Level] activate: graph node inspectors")
	if EXT.ep.api_version >= 25 && EXT.ep.add_tool_tab != nil {
		level_terrain_graph_inspector_target = LEVEL_GRAPH_INSPECTOR_TARGET {
			name      = "level.terrain.inspector",
			graph     = &LEVEL_GRAPH.graph,
			inspector = &LEVEL_GRAPH.inspector,
		}
		level_material_graph_inspector_target = LEVEL_GRAPH_INSPECTOR_TARGET {
			name      = "level.mat.inspector",
			graph     = &LEVEL_MATERIAL.graph,
			inspector = &LEVEL_MATERIAL.inspector,
		}
		level_material_file_inspector_target = LEVEL_GRAPH_INSPECTOR_TARGET {
			name      = "level.matfile.inspector",
			graph     = &LEVEL_MATERIAL_FILE.graph,
			inspector = &LEVEL_MATERIAL_FILE.inspector,
		}
		level_pcg_graph_inspector_target = LEVEL_GRAPH_INSPECTOR_TARGET {
			name      = "level.pcg.inspector",
			graph     = &LEVEL_PCG_GRAPH.graph,
			inspector = &LEVEL_PCG_GRAPH.inspector,
		}
		level_script_graph_inspector_target = LEVEL_GRAPH_INSPECTOR_TARGET {
			name      = "level.script.inspector",
			graph     = &LEVEL_SCRIPT.graph,
			inspector = &LEVEL_SCRIPT.inspector,
		}
		level_register_graph_inspector_tab(
			LEVEL_GRAPH_INSPECTOR_KEY, "Terrain Graph Node", &level_terrain_graph_inspector_target,
		)
		level_register_graph_inspector_tab(
			LEVEL_MATERIAL_GRAPH_INSPECTOR_KEY, "Terrain Material Node",
			&level_material_graph_inspector_target,
		)
		level_register_graph_inspector_tab(
			LEVEL_MATERIAL_FILE_INSPECTOR_KEY, "Material Node",
			&level_material_file_inspector_target,
		)
		level_register_graph_inspector_tab(
			LEVEL_PCG_GRAPH_INSPECTOR_KEY, "PCG Graph Node", &level_pcg_graph_inspector_target,
		)
		level_register_graph_inspector_tab(
			LEVEL_SCRIPT_GRAPH_INSPECTOR_KEY, "Script Graph Node",
			&level_script_graph_inspector_target,
		)
	}
	log.info("[BF_Editor_Level] activate: workspaces")
	level_register_workspaces()
	log.info("[BF_Editor_Level] activate: dialogs")

	EXT.dialog_registered = level_add_dialog(LEVEL_DIALOG_HDR, level_dialog_result)
	EXT.heightmap_dialog_registered = level_add_dialog(LEVEL_DIALOG_HEIGHTMAP, level_heightmap_dialog)
	EXT.graph_dialog_registered = level_add_dialog(LEVEL_DIALOG_GRAPH, level_graph_dialog)
	EXT.pcg_graph_dialog_registered = level_add_dialog(
		LEVEL_DIALOG_PCG_GRAPH, level_pcg_graph_dialog,
	)
	EXT.pcg_graph_path_dialog_registered = level_add_dialog(
		LEVEL_DIALOG_PCG_GRAPH_PATH, level_pcg_graph_path_dialog,
	)
	EXT.script_graph_dialog_registered = level_add_dialog(
		LEVEL_DIALOG_SCRIPT_GRAPH, level_script_graph_dialog,
	)
	EXT.pcg_asset_dialog_registered = level_add_dialog(
		LEVEL_DIALOG_PCG_ASSET, level_pcg_asset_dialog,
	)
	EXT.prefab_dialog_registered = level_add_dialog(
		LEVEL_DIALOG_PREFAB, level_prefab_dialog,
	)
	EXT.prefab_load_dialog_registered = level_add_dialog(
		LEVEL_DIALOG_PREFAB_LOAD, level_prefab_author_load_dialog,
	)
	EXT.prefab_save_dialog_registered = level_add_dialog(
		LEVEL_DIALOG_PREFAB_SAVE, level_prefab_author_save_dialog,
	)
	EXT.prefab_source_dialog_registered = level_add_dialog(
		LEVEL_DIALOG_PREFAB_SOURCE, level_prefab_author_source_dialog,
	)
	EXT.material_dialog_registered = level_add_dialog(LEVEL_DIALOG_MATERIAL, level_material_dialog)
	EXT.material_graph_dialog_registered = level_add_dialog(
		LEVEL_DIALOG_MATERIAL_GRAPH, level_material_graph_dialog,
	)
	EXT.material_graph_save_dialog_registered = level_add_dialog(
		LEVEL_DIALOG_MATERIAL_GRAPH_SAVE, level_material_graph_save_dialog,
	)
	EXT.material_file_graph_dialog_registered = level_add_dialog(
		LEVEL_DIALOG_MATERIAL_FILE_GRAPH, level_material_file_graph_dialog,
	)
	EXT.material_file_graph_save_dialog_registered = level_add_dialog(
		LEVEL_DIALOG_MATERIAL_FILE_GRAPH_SAVE, level_material_file_graph_save_dialog,
	)
	EXT.material_texture_dialog_registered = level_add_dialog(
		LEVEL_DIALOG_MATERIAL_TEXTURE, level_material_texture_dialog,
	)
	EXT.terrain_graph_dialog_registered = level_add_dialog(
		LEVEL_DIALOG_TERRAIN_GRAPH, level_terrain_graph_dialog,
	)
	EXT.slayer_dialog_registered = level_add_dialog(LEVEL_DIALOG_SLAYER, level_splat_layer_dialog)
	EXT.pcg_slayer_dialog_registered = level_add_dialog(
		LEVEL_DIALOG_PCG_SLAYER, level_pcg_slayer_dialog,
	)
	EXT.brush_source_dialog_registered = level_add_dialog(
		LEVEL_DIALOG_BRUSH_SOURCE, level_brush_source_dialog,
	)
	EXT.socket_preview_dialog_registered = level_add_dialog(
		LEVEL_DIALOG_SOCKET_PREVIEW, level_socket_preview_dialog,
	)
	if !level_io_register() {
		log.warn("[BF_Editor_Level] .blevel sidecar hook unavailable")
	}
	log.info("[BF_Editor_Level] activate: pick provider")

	// The terrain has no render mesh, so it supplies the viewport pick. A hit
	// selects its backing MapDB node, which gives it the standard Inspector,
	// undo and shared gizmo.
	if EXT.ep.api_version >= 28 && EXT.ep.set_pick_provider_pane != nil {
		_ = EXT.ep.set_pick_provider_pane(EXT.ep, rawptr(&EXT), level_terrain_pick_entity_pane)
	} else if EXT.ep.set_pick_provider != nil {
		_ = EXT.ep.set_pick_provider(EXT.ep, rawptr(&EXT), level_terrain_pick_entity)
	}
	if EXT.ep.api_version >= 28 && EXT.ep.set_viewport_press_handler_pane != nil {
		_ = EXT.ep.set_viewport_press_handler_pane(
			EXT.ep, rawptr(&EXT), level_geometry_viewport_press_pane,
		)
	} else if EXT.ep.api_version >= 20 && EXT.ep.set_viewport_press_handler != nil {
		_ = EXT.ep.set_viewport_press_handler(EXT.ep, rawptr(&EXT), level_geometry_viewport_press)
	}
	if EXT.ep.api_version >= 35 && EXT.ep.set_viewport_context_handler_pane != nil {
		_ = EXT.ep.set_viewport_context_handler_pane(
			EXT.ep, rawptr(&EXT), level_geometry_viewport_context_pane,
		)
	}
	if EXT.ep.api_version >= 35 && EXT.ep.set_viewport_pointer_blocked_handler != nil {
		_ = EXT.ep.set_viewport_pointer_blocked_handler(
			EXT.ep, rawptr(&EXT), level_geometry_viewport_pointer_blocked,
		)
	}
	if EXT.ep.api_version >= 28 && EXT.ep.set_icon_provider != nil {
		_ = EXT.ep.set_icon_provider(EXT.ep, rawptr(&EXT), level_icon_provider, level_icon_click)
	}
	if EXT.ep.api_version >= 21 && EXT.ep.set_asset_drop_handler != nil {
		_ = EXT.ep.set_asset_drop_handler(EXT.ep, rawptr(&EXT), level_asset_drop)
	}
	if EXT.ep.api_version >= 24 && EXT.ep.set_asset_drag_handler != nil {
		_ = EXT.ep.set_asset_drag_handler(EXT.ep, rawptr(&EXT), level_asset_drag)
	}
	if EXT.ep.api_version >= 30 && EXT.ep.set_asset_open_handler != nil {
		_ = EXT.ep.set_asset_open_handler(EXT.ep, rawptr(&EXT), level_material_file_asset_open)
	}
	log.info("[BF_Editor_Level] activate: done")
	return true
}

module_deactivate :: proc(ctx: ^Core.Lib_Context) {
	EXT.built = false
	EXT.state_initialized = false
	shared_session_shutdown()
	level_clear_cancel_handler()
	level_clear_delete_handler()
	level_io_unregister()
	level_undo_drop_all()
	if EXT.ep != nil && EXT.ep.api_version >= 28 {
		if EXT.ep.set_pick_provider_pane != nil {
			_ = EXT.ep.set_pick_provider_pane(EXT.ep, rawptr(&EXT), nil)
		}
		if EXT.ep.set_viewport_press_handler_pane != nil {
			_ = EXT.ep.set_viewport_press_handler_pane(EXT.ep, rawptr(&EXT), nil)
		}
		if EXT.ep.api_version >= 35 && EXT.ep.set_viewport_context_handler_pane != nil {
			_ = EXT.ep.set_viewport_context_handler_pane(EXT.ep, rawptr(&EXT), nil)
		}
		if EXT.ep.api_version >= 35 && EXT.ep.set_viewport_pointer_blocked_handler != nil {
			_ = EXT.ep.set_viewport_pointer_blocked_handler(EXT.ep, rawptr(&EXT), nil)
		}
		if EXT.ep.set_icon_provider != nil {
			_ = EXT.ep.set_icon_provider(EXT.ep, rawptr(&EXT), nil, nil)
		}
	}
	if EXT.ep != nil && EXT.ep.set_pick_provider != nil {
		_ = EXT.ep.set_pick_provider(EXT.ep, rawptr(&EXT), nil)
	}
	if EXT.ep != nil && EXT.ep.api_version >= 20 && EXT.ep.set_viewport_press_handler != nil {
		_ = EXT.ep.set_viewport_press_handler(EXT.ep, rawptr(&EXT), nil)
	}
	if EXT.ep != nil && EXT.ep.api_version >= 21 && EXT.ep.set_asset_drop_handler != nil {
		_ = EXT.ep.set_asset_drop_handler(EXT.ep, rawptr(&EXT), nil)
	}
	if EXT.ep != nil && EXT.ep.api_version >= 24 && EXT.ep.set_asset_drag_handler != nil {
		_ = EXT.ep.set_asset_drag_handler(EXT.ep, rawptr(&EXT), nil)
	}
	if EXT.ep != nil && EXT.ep.api_version >= 30 && EXT.ep.set_asset_open_handler != nil {
		_ = EXT.ep.set_asset_open_handler(EXT.ep, rawptr(&EXT), nil)
	}
	if EXT.ep != nil && EXT.ep.api_version >= 37 && EXT.ep.set_preview_provider != nil {
		_ = EXT.ep.set_preview_provider(EXT.ep, rawptr(&EXT), nil)
	}
	if EXT.ep != nil && EXT.ep.api_version >= 27 && EXT.ep.set_terrain_material_graph_handler != nil {
		_ = EXT.ep.set_terrain_material_graph_handler(EXT.ep, nil)
	}
	if EXT.ep != nil && EXT.ep.api_version >= 38 && EXT.ep.set_material_graph_handler != nil {
		_ = EXT.ep.set_material_graph_handler(EXT.ep, nil)
	}
	level_remove_dialog(LEVEL_DIALOG_HDR, &EXT.dialog_registered)
	level_remove_dialog(LEVEL_DIALOG_HEIGHTMAP, &EXT.heightmap_dialog_registered)
	level_remove_dialog(LEVEL_DIALOG_GRAPH, &EXT.graph_dialog_registered)
	level_remove_dialog(LEVEL_DIALOG_PCG_GRAPH, &EXT.pcg_graph_dialog_registered)
	level_remove_dialog(LEVEL_DIALOG_PCG_GRAPH_PATH, &EXT.pcg_graph_path_dialog_registered)
	level_remove_dialog(LEVEL_DIALOG_SCRIPT_GRAPH, &EXT.script_graph_dialog_registered)
	level_remove_dialog(LEVEL_DIALOG_PCG_ASSET, &EXT.pcg_asset_dialog_registered)
	level_remove_dialog(LEVEL_DIALOG_PREFAB, &EXT.prefab_dialog_registered)
	level_remove_dialog(LEVEL_DIALOG_PREFAB_LOAD, &EXT.prefab_load_dialog_registered)
	level_remove_dialog(LEVEL_DIALOG_PREFAB_SAVE, &EXT.prefab_save_dialog_registered)
	level_remove_dialog(LEVEL_DIALOG_PREFAB_SOURCE, &EXT.prefab_source_dialog_registered)
	level_remove_dialog(LEVEL_DIALOG_MATERIAL, &EXT.material_dialog_registered)
	level_remove_dialog(LEVEL_DIALOG_MATERIAL_GRAPH, &EXT.material_graph_dialog_registered)
	level_remove_dialog(LEVEL_DIALOG_MATERIAL_GRAPH_SAVE, &EXT.material_graph_save_dialog_registered)
	level_remove_dialog(LEVEL_DIALOG_MATERIAL_FILE_GRAPH, &EXT.material_file_graph_dialog_registered)
	level_remove_dialog(LEVEL_DIALOG_MATERIAL_FILE_GRAPH_SAVE, &EXT.material_file_graph_save_dialog_registered)
	level_remove_dialog(LEVEL_DIALOG_MATERIAL_TEXTURE, &EXT.material_texture_dialog_registered)
	level_remove_dialog(LEVEL_DIALOG_TERRAIN_GRAPH, &EXT.terrain_graph_dialog_registered)
	level_remove_dialog(LEVEL_DIALOG_SLAYER, &EXT.slayer_dialog_registered)
	level_remove_dialog(LEVEL_DIALOG_PCG_SLAYER, &EXT.pcg_slayer_dialog_registered)
	level_remove_dialog(LEVEL_DIALOG_BRUSH_SOURCE, &EXT.brush_source_dialog_registered)
	level_remove_dialog(LEVEL_DIALOG_SOCKET_PREVIEW, &EXT.socket_preview_dialog_registered)
	level_destroy_viewport_icons()
	level_climate_preview_on_deactivate()
	level_free_all()
}

module_unload :: proc(ctx: ^Core.Lib_Context) {
	if EXT.ep != nil && EXT.ep.remove_step != nil {
		_ = EXT.ep.remove_step(EXT.ep, rawptr(&EXT))
	}
	shared_session_shutdown()
	level_clear_cancel_handler()
	level_clear_delete_handler()
	level_remove_hotkeys()
	level_io_unregister()
	level_undo_drop_all()
	level_free_all()
	level_material_bake_shutdown()
	LEVEL = {}
	LEVEL_AUTHORING_REVISION = 0
	LEVEL_NEXT_OBJECT_ID = 0
	LEVEL_SERVICE_STATE_VALUE = {}
	LEVEL_SERVICE = {}
	EXT = {}
	log.info("[BF_Editor_Level] unloaded")
}

// level_optics_service resolves the optional optics extension lazily so the
// editor still works when BF_GPU_Optics is not loaded.
level_optics_service :: proc() -> ^Optics.Optics_Service_ABI {
	if EXT.optics != nil do return EXT.optics
	if EXT.services != nil {
		if raw := CoreEditor.editor_find_service(EXT.services, Optics.OPTICS_SERVICE_NAME); raw != nil {
			EXT.optics = cast(^Optics.Optics_Service_ABI)raw
			return EXT.optics
		}
	}
	if svc := Optics.optics_service_from_registry(Core.engine_service_registry()); svc != nil {
		EXT.optics = svc
		return svc
	}
	return nil
}

@(private)
level_register_workspaces :: proc() {
	if EXT.ep == nil do return
	level_viewport_triggers := [?]CoreEditor.Editor_Tab_Ref {
		CoreEditor.editor_tab_ref(CoreEditor.EDITOR_TAB_HOST_VIEWPORT, "", 0),
		CoreEditor.editor_tab_ref(CoreEditor.EDITOR_TAB_HOST_INSPECTOR, "", 0),
		CoreEditor.editor_tab_ref(CoreEditor.EDITOR_TAB_HOST_INSPECTOR, "", 1),
		CoreEditor.editor_tab_ref(CoreEditor.EDITOR_TAB_HOST_INSPECTOR, "level_sculpt"),
		CoreEditor.editor_tab_ref(CoreEditor.EDITOR_TAB_HOST_INSPECTOR, "level_portal"),
		CoreEditor.editor_tab_ref(CoreEditor.EDITOR_TAB_HOST_LEFT, LEVEL_TOOL_KEY),
		CoreEditor.editor_tab_ref(LEVEL_TOOL_KEY, "", 0),
		CoreEditor.editor_tab_ref(LEVEL_TOOL_KEY, "", 1),
	}
	level_viewports := [?]string{""}
	level_side_tabs := [?]CoreEditor.Editor_Tab_Ref {
		CoreEditor.editor_tab_ref(LEVEL_TOOL_KEY, "", 1),
		CoreEditor.editor_tab_ref(CoreEditor.EDITOR_TAB_HOST_INSPECTOR, "", 0),
	}
	_ = CoreEditor.editor_add_workspace(
		EXT.ep, level_viewport_triggers[:], level_viewports[:], level_side_tabs[:],
	)

	level_graph_triggers := [?]CoreEditor.Editor_Tab_Ref {
		CoreEditor.editor_tab_ref(CoreEditor.EDITOR_TAB_HOST_VIEWPORT, LEVEL_GRAPH_TOOL_KEY),
		CoreEditor.editor_tab_ref(CoreEditor.EDITOR_TAB_HOST_INSPECTOR, LEVEL_GRAPH_INSPECTOR_KEY),
	}
	terrain_viewports := [?]string{LEVEL_GRAPH_TOOL_KEY}
	terrain_side_tabs := [?]CoreEditor.Editor_Tab_Ref {
		CoreEditor.editor_tab_ref(LEVEL_TOOL_KEY, "", 0),
		CoreEditor.editor_tab_ref(CoreEditor.EDITOR_TAB_HOST_INSPECTOR, LEVEL_GRAPH_INSPECTOR_KEY),
	}
	_ = CoreEditor.editor_add_workspace(
		EXT.ep, level_graph_triggers[:], terrain_viewports[:], terrain_side_tabs[:],
	)

	material_triggers := [?]CoreEditor.Editor_Tab_Ref {
		CoreEditor.editor_tab_ref(
			CoreEditor.EDITOR_TAB_HOST_VIEWPORT, LEVEL_MATERIAL_GRAPH_TOOL_KEY,
		),
		CoreEditor.editor_tab_ref(
			CoreEditor.EDITOR_TAB_HOST_INSPECTOR, LEVEL_MATERIAL_GRAPH_INSPECTOR_KEY,
		),
	}
	material_viewports := [?]string{LEVEL_MATERIAL_GRAPH_TOOL_KEY}
	material_side_tabs := [?]CoreEditor.Editor_Tab_Ref {
		CoreEditor.editor_tab_ref(LEVEL_TOOL_KEY, "", 0),
		CoreEditor.editor_tab_ref(CoreEditor.EDITOR_TAB_HOST_LEFT, CoreEditor.EDITOR_PREVIEW_TOOL_KEY),
		CoreEditor.editor_tab_ref(
			CoreEditor.EDITOR_TAB_HOST_INSPECTOR, LEVEL_MATERIAL_GRAPH_INSPECTOR_KEY,
		),
	}
	_ = CoreEditor.editor_add_workspace(
		EXT.ep, material_triggers[:], material_viewports[:], material_side_tabs[:],
	)

	material_file_triggers := [?]CoreEditor.Editor_Tab_Ref {
		CoreEditor.editor_tab_ref(
			CoreEditor.EDITOR_TAB_HOST_VIEWPORT, LEVEL_MATERIAL_FILE_TOOL_KEY,
		),
		CoreEditor.editor_tab_ref(
			CoreEditor.EDITOR_TAB_HOST_INSPECTOR, LEVEL_MATERIAL_FILE_INSPECTOR_KEY,
		),
	}
	material_file_viewports := [?]string{LEVEL_MATERIAL_FILE_TOOL_KEY}
	material_file_side_tabs := [?]CoreEditor.Editor_Tab_Ref {
		CoreEditor.editor_tab_ref(LEVEL_TOOL_KEY, "", 0),
		CoreEditor.editor_tab_ref(CoreEditor.EDITOR_TAB_HOST_LEFT, CoreEditor.EDITOR_PREVIEW_TOOL_KEY),
		CoreEditor.editor_tab_ref(
			CoreEditor.EDITOR_TAB_HOST_INSPECTOR, LEVEL_MATERIAL_FILE_INSPECTOR_KEY,
		),
	}
	_ = CoreEditor.editor_add_workspace(
		EXT.ep, material_file_triggers[:], material_file_viewports[:],
		material_file_side_tabs[:],
	)

	pcg_triggers := [?]CoreEditor.Editor_Tab_Ref {
		CoreEditor.editor_tab_ref(CoreEditor.EDITOR_TAB_HOST_VIEWPORT, LEVEL_PCG_GRAPH_TOOL_KEY),
		CoreEditor.editor_tab_ref(CoreEditor.EDITOR_TAB_HOST_INSPECTOR, LEVEL_PCG_GRAPH_INSPECTOR_KEY),
		CoreEditor.editor_tab_ref(LEVEL_TOOL_KEY, LEVEL_PCG_TOOL_KEY),
	}
	pcg_viewports := [?]string{LEVEL_PCG_GRAPH_TOOL_KEY}
	pcg_side_tabs := [?]CoreEditor.Editor_Tab_Ref {
		CoreEditor.editor_tab_ref(LEVEL_TOOL_KEY, LEVEL_PCG_TOOL_KEY),
		CoreEditor.editor_tab_ref(CoreEditor.EDITOR_TAB_HOST_INSPECTOR, LEVEL_PCG_GRAPH_INSPECTOR_KEY),
	}
	_ = CoreEditor.editor_add_workspace(
		EXT.ep, pcg_triggers[:], pcg_viewports[:], pcg_side_tabs[:],
	)

	script_triggers := [?]CoreEditor.Editor_Tab_Ref {
		CoreEditor.editor_tab_ref(CoreEditor.EDITOR_TAB_HOST_VIEWPORT, LEVEL_SCRIPT_GRAPH_TOOL_KEY),
		CoreEditor.editor_tab_ref(
			CoreEditor.EDITOR_TAB_HOST_INSPECTOR, LEVEL_SCRIPT_GRAPH_INSPECTOR_KEY,
		),
	}
	script_viewports := [?]string{LEVEL_SCRIPT_GRAPH_TOOL_KEY}
	script_side_tabs := [?]CoreEditor.Editor_Tab_Ref {
		CoreEditor.editor_tab_ref(LEVEL_TOOL_KEY, "", 0),
		CoreEditor.editor_tab_ref(
			CoreEditor.EDITOR_TAB_HOST_INSPECTOR, LEVEL_SCRIPT_GRAPH_INSPECTOR_KEY,
		),
	}
	_ = CoreEditor.editor_add_workspace(
		EXT.ep, script_triggers[:], script_viewports[:], script_side_tabs[:],
	)
}

@(private)
level_register_graph_inspector_tab :: proc(
	key, title: string,
	target: ^LEVEL_GRAPH_INSPECTOR_TARGET,
) {
	if EXT.ep == nil || EXT.ep.add_tool_tab == nil do return
	desc := CoreEditor.Editor_Tool_Tab_Desc {
		host_key = CoreEditor.editor_string("inspector"),
		key      = CoreEditor.editor_string(key),
		title    = CoreEditor.editor_string(title),
		build    = level_graph_inspector_page_build,
		user     = rawptr(target),
	}
	if EXT.ep.add_tool_tab(EXT.ep, &desc) == 0 {
		log.warnf("[BF_Editor_Level] failed to register the %s inspector page", title)
	}
}

@(private)
level_add_tool :: proc(
	key, title, menu: string,
	dock: CoreEditor.Editor_Dock,
	default_on: bool,
	min_width: f32,
	build: CoreEditor.Editor_Tool_Build,
	tab_host := "",
) -> u64 {
	return CoreEditor.editor_add_tool(
		EXT.ep, key, title, menu, dock, default_on, min_width, build,
		rawptr(&EXT), tab_host,
	)
}

@(private)
level_add_dialog :: proc(key: string, callback: CoreEditor.Editor_Dialog_Callback) -> bool {
	return EXT.ep.add_dialog_handler(
		EXT.ep, CoreEditor.editor_dialog_id(key), callback, rawptr(&EXT),
	)
}

@(private)
level_remove_dialog :: proc(key: string, registered: ^bool) {
	if registered^ && EXT.ep != nil {
		EXT.ep.remove_dialog_handler(EXT.ep, CoreEditor.editor_dialog_id(key))
		registered^ = false
	}
}

// level_destroy_viewport_icons releases the icon textures while the UI backend
// is still alive; called from module_deactivate, never from module_unload.
@(private)
level_destroy_viewport_icons :: proc() {
	if EXT.widgets == nil || EXT.ui_ctx == nil do return
	for i in 0 ..< LEVEL_MODE_COUNT {
		level_destroy_texture(LEVEL.mode_icon_textures[i])
		LEVEL.mode_icon_textures[i] = CoreUI.UI_ICON_NONE
	}
	for i in 0 ..< LEVEL_SCULPT_TOOL_COUNT {
		level_destroy_texture(LEVEL.sculpt_icon_textures[i])
		LEVEL.sculpt_icon_textures[i] = CoreUI.UI_ICON_NONE
	}
	for i in 0 ..< LEVEL_BRUSH_SELECT_MODE_COUNT {
		level_destroy_texture(LEVEL.brush_mode_icon_textures[i])
		LEVEL.brush_mode_icon_textures[i] = CoreUI.UI_ICON_NONE
	}
	level_destroy_texture(LEVEL.socket_icon_texture)
	LEVEL.socket_icon_texture = CoreUI.UI_ICON_NONE
}

@(private)
level_free_all :: proc() {
	LEVEL.viewport_overlay = 0
	LEVEL.viewport_overlay_ready = false
	LEVEL.viewport_overlay_shown = false
	LEVEL.mode_buttons = {}
	LEVEL.sculpt_tool_buttons = {}
	LEVEL.select_method_button = 0
	LEVEL.select_method_context = 0
	LEVEL.select_method_button_last = -1
	LEVEL.select_method_rect = {}
	LEVEL.brush_mode_buttons = {}
	LEVEL.brush_mode_button_last = -1
	level_geometry_operator_shutdown()
	LEVEL.geometry_context = 0
	LEVEL.brush_bar_rect = {}
	LEVEL.sculpt_page = 0
	LEVEL.uv_page = 0
	LEVEL.uv_scroll = 0
	LEVEL.uv_column = 0
	LEVEL.socket_page = 0
	LEVEL.socket_scroll = 0
	LEVEL.socket_column = 0
	LEVEL.portal_page = 0
	LEVEL.portal_scroll = 0
	LEVEL.portal_column = 0
	LEVEL.portal_last_content_w = 0
	LEVEL.portal_status = 0
	LEVEL.portal_note = 0
	LEVEL.portal_add = 0
	LEVEL.portal_add_row = 0
	LEVEL.portal_add_box = 0
	LEVEL.portal_add_text = 0
	LEVEL.portal_list = 0
	LEVEL.portal_selected_entity = 0
	LEVEL.portal_list_signature = ~u64(0)
	LEVEL.portal_auto_entity = 0
	LEVEL.portal_auto_valid = false
	LEVEL.portal_object_entity = 0
	LEVEL.portal_object_signature = ~u64(0)
	LEVEL.portal_object_mode = false
	EXT.panel_pcg = 0
	level_hierarchy_free()
	level_preview_material_cache_free()
	level_free_presets()
	level_free_brush_wire()
	level_doc_free()
	level_graph_free()
	level_material_graph_free()
	level_material_bake_cancel_work()
	level_material_file_free()
	level_pcg_graph_free()
	level_script_graph_free()
	level_pcg_state_free_all()
	level_prefab_author_release()
	level_prefab_override_release()
	level_socket_fields_release()
	level_brush_elements_free()
	level_uv_editor_free()
}
