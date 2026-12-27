// `.blevel` sidecar plumbing. The editor calls the registered IO handler after
// a successful `.bmap` save/load; this file maps that to the sidecar path and
// the File.odin reader/writer.
package BF_Editor_Level

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"
import Core "../../Core"

import CoreEditor "../../Core/Editor"
@(private)
level_io_register :: proc() -> bool {
	ep := EXT.ep
	if ep == nil || ep.api_version < 11 do return false
	if ep.add_level_io_handler == nil do return false
	handler := CoreEditor.Editor_Level_IO_Handler {
		user = rawptr(&EXT),
		save = level_io_save,
		load = level_io_load,
	}
	if !ep.add_level_io_handler(ep.instance, &handler) do return false
	EXT.level_io_registered = true
	return true
}

@(private)
level_io_unregister :: proc() {
	if !EXT.level_io_registered do return
	if EXT.ep != nil && EXT.ep.remove_level_io_handler != nil {
		_ = EXT.ep.remove_level_io_handler(EXT.ep.instance, rawptr(&EXT))
	}
	EXT.level_io_registered = false
}

@(private)
level_io_save :: proc "c" (
	user: rawptr,
	bmap_path: [^]u8,
	path_len: u32,
) -> bool {
	context = runtime.default_context()
	_ = user
	if bmap_path == nil || path_len == 0 || !level_doc_open() do return true

	bmap := string(bmap_path[:path_len])
	path, ok := level_blevel_path(bmap, EXT.allocator)
	if !ok do return false
	defer delete(path, EXT.allocator)

	// The level owns the binding, but the graph body lives in its .bgraph asset.
	// Flush a bound, applied graph first so the path restored on load points at
	// the edits the user is looking at.
	if LEVEL_MATERIAL.built && LEVEL_MATERIAL.applied && level_material_graph_is_active() {
		if !level_material_graph_save() {
			level_log("authoring: could not save the terrain material graph\n")
		}
	}

	if !level_file_save(path) {
		level_log(fmt.tprintf("authoring: could not save %s\n", path))
		return false
	}

	// The editor saves into the canonical asset tree while the running document
	// may have been opened from the live bin copy. Mirror the sidecar next to the
	// live map too, so a restart's boot map finds its terrain without waiting for
	// the build watcher.
	if live := LEVEL_DOC_VALUE.path; len(live) > 0 && live != bmap {
		if live_path, live_ok := level_blevel_path(live, EXT.allocator); live_ok {
			defer delete(live_path, EXT.allocator)
			if live_path != path {
				if err := os.copy_file(live_path, path); err != nil {
					level_log(fmt.tprintf("authoring: could not mirror %s\n", live_path))
				}
			}
		}
	}

	// A Save As moves the MapDB path. Follow it here so the next document refresh
	// sees the same identity and does not drop the layers that were just saved.
	level_string_own(&LEVEL_DOC_VALUE.path, bmap, EXT.allocator)
	return true
}

@(private)
level_io_load :: proc "c" (
	user: rawptr,
	bmap_path: [^]u8,
	path_len: u32,
) -> bool {
	context = runtime.default_context()
	_ = user
	if bmap_path == nil || path_len == 0 do return true

	// The .bmap load changed the document identity; level_doc_refresh drops the
	// previous layers and restores the sidecar for the new document. Reopening the
	// same map does not change the identity, so reload explicitly in that case.
	changed := level_doc_refresh()
	if !level_doc_open() do return true
	if changed do return true

	if !level_file_load_for_bmap(LEVEL_DOC_VALUE.path, EXT.allocator) {
		level_log(fmt.tprintf("authoring: could not load %s\n", LEVEL_DOC_VALUE.path))
		return false
	}
	return true
}

// Editor authoring still needs a full field for sculpt/raycast/collider, so a
// tiled .bmap is expanded up to this cell count. Larger worlds load only in the
// runtime (which pages the tiled source instead of materializing it).
TERRAIN_EDITOR_MATERIALIZE_MAX_CELLS :: u32(4096)

// level_terrain_pull_from_bmap fills the active region from the .bmap TERRAIN
// section, but only when the sidecar did not already provide terrain, so the
// .blevel authoring layers (splat, material, sculpt history) keep precedence when
// present.
@(private)
level_terrain_pull_from_bmap :: proc() {
	terrain := &LEVEL_DOC_VALUE.terrain
	if terrain.cells != 0 && terrain.heights != nil do return
	info: Core.Map_DB_Terrain_Info
	if !Core.engine_mapdb_terrain_info(&info) do return
	if info.cells == 0 do return
	if info.tiled && info.cells > TERRAIN_EDITOR_MATERIALIZE_MAX_CELLS {
		// Page it instead of materializing: the editor renders the source and
		// disables the tools that need a full field.
		terrain.cells = info.cells
		terrain.cell_size = info.cell_size
		terrain.height_scale = info.height_scale
		terrain.origin = info.origin
		terrain.source_tiled = true
		terrain.revision += 1
		level_touch_authoring()
		// Adopt the saved "Terrain" node (or create one) so a reloaded huge map is
		// still selectable and movable in the hierarchy.
		level_terrain_entity_ensure(terrain)
		_ = level_terrain_entity_bind(terrain)
		level_log(fmt.tprintf(
			"authoring: tiled terrain %d cells loaded as a paged source (materialize cap %d)\n",
			info.cells, TERRAIN_EDITOR_MATERIALIZE_MAX_CELLS,
		))
		return
	}
	if !info.tiled && info.samples == 0 do return
	if !level_terrain_reserve(terrain, info.cells, info.cell_size, info.height_scale, info.origin, EXT.allocator) {
		return
	}
	if info.tiled {
		if !Core.engine_mapdb_terrain_materialize(&terrain.heights[0], u32(len(terrain.heights))) {
			level_terrain_clear(terrain, EXT.allocator)
			return
		}
	} else {
		if !Core.engine_mapdb_terrain_copy(&terrain.heights[0], u32(len(terrain.heights))) {
			level_terrain_clear(terrain, EXT.allocator)
			return
		}
	}
	if terrain.base != nil && len(terrain.base) == len(terrain.heights) {
		copy(terrain.base, terrain.heights)
	}
	terrain.revision += 1
	level_touch_authoring()
}

// level_file_load_for_bmap restores the sidecar that belongs to `bmap_path`.
// A missing sidecar is not an error: a map may have no authored terrain. When the
// sidecar supplied no terrain (or is absent) the active region is filled from the
// .bmap TERRAIN section, so a map shipped without its editor sidecar still renders.
// This is the single hook both the boot-map (level_doc_refresh) and an explicit
// reopen (level_io_load) go through.
@(private)
level_file_load_for_bmap :: proc(bmap_path: string, allocator: mem.Allocator) -> bool {
	if len(bmap_path) == 0 do return true
	loaded_ok := true
	if path, ok := level_blevel_path_for_load(bmap_path, allocator); ok {
		defer delete(path, allocator)
		if os.exists(path) && !level_file_load(path) {
			loaded_ok = false
			level_log(
				fmt.tprintf("authoring: could not decode %s; using the map terrain\n", filepath.base(path)),
				reveal = true,
			)
		}
	}
	// Even a corrupt sidecar must not hide the terrain that already lives in the
	// .bmap, so fall back to it before reporting the failure.
	level_terrain_pull_from_bmap()
	level_post_sync_on_load()
	level_atmosphere_sync_on_load()
	level_volumetric_fog_sync_on_load()
	level_climate_sync_on_load()
	level_material_sync_from_mapdb_on_load()
	// Restoring a level must put the viewport on the terrain it just loaded, not
	// leave the camera where the editor's whole-scene auto-frame would fling it.
	level_terrain_frame_camera(&LEVEL_DOC_VALUE.terrain)
	return loaded_ok
}

// level_post_sync_on_load reconciles the authoring post cache with the .bmap
// document. A sidecar post section is the editor's authored override and is
// pushed into the document (so a .bmap save keeps the runtime in sync) and the
// renderer. Without one, the map's own POST section fills the cache; when
// neither has a post the project defaults stay in effect.
@(private)
level_post_sync_on_load :: proc() {
	if LEVEL_DOC_VALUE.has_post {
		post := LEVEL_DOC_VALUE.post
		_ = Core.engine_mapdb_set_post_settings(&post)
		level_apply_post_to_renderer(&post)
		return
	}
	post: Core.Level_Post_Settings
	if Core.engine_mapdb_post_settings(&post) {
		LEVEL_DOC_VALUE.post = post
		LEVEL_DOC_VALUE.has_post = true
	}
}

// level_atmosphere_sync_on_load reconciles the authoring atmosphere cache with
// the .bmap document. A sidecar section is pushed into the map and renderer;
// without one the map's ATMOSPHERE section fills the cache, and when neither
// has an override the engine defaults stay in effect.
@(private)
level_atmosphere_sync_on_load :: proc() {
	if LEVEL_DOC_VALUE.has_atmosphere {
		settings := LEVEL_DOC_VALUE.atmosphere
		_ = Core.engine_mapdb_set_atmosphere_settings(&settings)
		level_apply_atmosphere_to_renderer(&settings)
		return
	}
	settings: Core.Atmosphere_Settings
	if Core.engine_mapdb_atmosphere_settings(&settings) {
		LEVEL_DOC_VALUE.atmosphere = settings
		LEVEL_DOC_VALUE.has_atmosphere = true
	}
}

// level_volumetric_fog_sync_on_load mirrors the atmosphere reconciler for the
// froxel volumetric fog configuration.
@(private)
level_volumetric_fog_sync_on_load :: proc() {
	if LEVEL_DOC_VALUE.has_volumetric_fog {
		settings := LEVEL_DOC_VALUE.volumetric_fog
		_ = Core.engine_mapdb_set_volumetric_fog_settings(&settings)
		level_apply_volumetric_fog_to_renderer(&settings)
		return
	}
	settings: Core.Volumetric_Fog_Settings
	if Core.engine_mapdb_volumetric_fog_settings(&settings) {
		LEVEL_DOC_VALUE.volumetric_fog = settings
		LEVEL_DOC_VALUE.has_volumetric_fog = true
	}
}

// level_climate_sync_on_load mirrors the atmosphere reconciler for the per-map
// climate. The renderer does not consume the climate yet; the editor preview
// and saved map sections are authoritative here.
@(private)
level_climate_sync_on_load :: proc() {
	if LEVEL_DOC_VALUE.has_climate {
		settings := LEVEL_DOC_VALUE.climate
		_ = Core.engine_mapdb_set_climate_settings(&settings)
		return
	}
	settings: Core.Climate_Settings
	if Core.engine_mapdb_climate_settings(&settings) {
		LEVEL_DOC_VALUE.climate = settings
		LEVEL_DOC_VALUE.has_climate = true
	}
}

// level_blevel_path_for_load picks the sidecar to read. Saves land in the
// canonical project tree, so when the document was opened from the live bin copy
// the canonical sidecar is the newer source of truth. It falls back to the copy
// next to the map when no canonical counterpart exists.
@(private)
level_blevel_path_for_load :: proc(
	bmap_path: string,
	allocator: mem.Allocator,
) -> (path: string, ok: bool) {
	direct, direct_ok := level_blevel_path(bmap_path, allocator)
	if !direct_ok do return "", false

	if canonical, canonical_ok := level_canonical_bmap_path(bmap_path, allocator); canonical_ok {
		defer delete(canonical, allocator)
		if canonical_path, path_ok := level_blevel_path(canonical, allocator); path_ok {
			if canonical_path != direct && os.exists(canonical_path) {
				delete(direct, allocator)
				return canonical_path, true
			}
			delete(canonical_path, allocator)
		}
	}
	return direct, true
}

// level_canonical_bmap_path maps a path under the live asset root back into the
// canonical <project>/<asset_root> tree. The editor's Save does the same remap.
@(private)
level_canonical_bmap_path :: proc(
	bmap_path: string,
	allocator: mem.Allocator,
) -> (path: string, ok: bool) {
	ps := EXT.settings
	if ps == nil || len(ps.asset_root) == 0 || len(ps.asset_root_absolute) == 0 do return "", false
	if filepath.is_abs(ps.asset_root) do return "", false

	live, live_err := filepath.clean(ps.asset_root_absolute, allocator)
	if live_err != nil {
		if len(live) > 0 do delete(live, allocator)
		return "", false
	}
	defer delete(live, allocator)
	src, src_err := filepath.clean(bmap_path, context.temp_allocator)
	if src_err != nil do src = bmap_path
	if live == src || !strings.has_prefix(src, live) do return "", false
	if len(src) > len(live) {
		sep := src[len(live)]
		if sep != '/' && sep != '\\' do return "", false
	}

	exe_dir, exe_err := os.get_executable_directory(context.temp_allocator)
	if exe_err != nil do return "", false
	project_root, root_err := filepath.join({exe_dir, "..", ".."}, context.temp_allocator)
	if root_err != nil do return "", false
	canonical_root, canonical_err := filepath.join({project_root, ps.asset_root}, allocator)
	if canonical_err != nil do return "", false

	rel := strings.trim_left(src[len(live):], "\\/")
	if len(rel) == 0 {
		delete(canonical_root, allocator)
		return "", false
	}
	joined, join_err := filepath.join({canonical_root, rel}, allocator)
	delete(canonical_root, allocator)
	if join_err != nil do return "", false
	return joined, true
}
