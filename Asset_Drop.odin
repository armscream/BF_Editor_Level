// Asset Browser drop support for the level extension. The host places
// `.bmodel` tiles itself; `.bprefab` tiles arrive here with an asset-root
// relative source and a world position, and become persisted prefab instances.
package BF_Editor_Level

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import CoreEditor "../../Core/Editor"
import mth "../../Core/BF_Math"
import formats "../../Shared/Asset_Formats"

// level_asset_drop_project_source converts an asset-root-relative browser path
// into the project-relative (or absolute) source stored in prefab instances.
@(private)
level_asset_drop_project_source :: proc(
	asset_source: string,
	allocator := context.allocator,
) -> string {
	if len(asset_source) == 0 do return ""
	if filepath.is_abs(asset_source) do return strings.clone(asset_source, allocator)
	if ps := EXT.settings; ps != nil && len(ps.asset_root) > 0 {
		if joined, err := filepath.join({ps.asset_root, asset_source}, allocator); err == nil {
			return joined
		}
	}
	return strings.clone(asset_source, allocator)
}

@(private)
level_asset_drop_prefab :: proc(
	asset_source: string,
	position: [3]f32,
	hooks_arg: ^LEVEL_PREFAB_INSTANCE_HOOKS = nil,
) -> bool {
	if len(asset_source) == 0 do return false
	if !level_doc_open() {
		level_log("prefab: open a level first\n", reveal = true)
		return false
	}
	project_source := level_asset_drop_project_source(asset_source, EXT.allocator)
	defer delete(project_source, EXT.allocator)
	if len(project_source) == 0 do return false

	id, ok := level_prefab_instance_place(project_source, "", position, hooks_arg)
	if !ok {
		level_log(
			fmt.tprintf("prefab: could not place %s\n", project_source), reveal = true,
		)
		return false
	}
	_ = level_prefab_selection_set(id)
	if index := level_prefab_instance_index_by_id(id); index >= 0 {
		_ = level_undo_push_prefab_add(index, hooks_arg)
	}
	level_log(fmt.tprintf("prefab: placed instance #%v\n", u64(id)), reveal = true)
	return true
}

@(private)
level_pcg_drag_clear :: proc() {
	if !LEVEL_PCG_STATE_VALUE.initialized do return
	LEVEL_PCG_STATE_VALUE.drag_active = false
	if len(LEVEL_PCG_STATE_VALUE.drag_source) > 0 {
		delete(LEVEL_PCG_STATE_VALUE.drag_source, EXT.allocator)
	}
	LEVEL_PCG_STATE_VALUE.drag_source = ""
}

@(private)
level_pcg_drag_hover_update :: proc(asset_source: string, position: [3]f32, active: bool) {
	if !active {
		level_pcg_drag_clear()
		return
	}
	if len(asset_source) == 0 || !level_doc_open() {
		level_pcg_drag_clear()
		return
	}
	if !strings.equal_fold(filepath.ext(asset_source), ".bgraph") {
		level_pcg_drag_clear()
		return
	}
	project_source := level_asset_drop_project_source(asset_source, EXT.allocator)
	defer delete(project_source, EXT.allocator)
	resolved := level_pcg_resolve_graph_path(project_source, context.temp_allocator)
	if len(resolved) == 0 {
		level_pcg_drag_clear()
		return
	}
	data, read_err := os.read_entire_file(resolved, context.temp_allocator)
	if read_err != nil || len(data) == 0 {
		if data != nil do delete(data, context.temp_allocator)
		level_pcg_drag_clear()
		return
	}
	if !formats.pcg_graph_text_is_pcg(string(data)) {
		delete(data, context.temp_allocator)
		level_pcg_drag_clear()
		return
	}
	delete(data, context.temp_allocator)
	level_pcg_state_ensure()
	LEVEL_PCG_STATE_VALUE.drag_active = true
	level_string_own(&LEVEL_PCG_STATE_VALUE.drag_source, project_source, EXT.allocator)
	LEVEL_PCG_STATE_VALUE.drag_position = position
	center := [3]f32{position.x, position.y + LEVEL_PCG_BOUNDS_DEFAULT_HALF_Y, position.z}
	LEVEL_PCG_STATE_VALUE.drag_bounds = mth.AABB{
		min = {center.x - LEVEL_PCG_BOUNDS_DEFAULT_HALF_X, center.y - LEVEL_PCG_BOUNDS_DEFAULT_HALF_Y, center.z - LEVEL_PCG_BOUNDS_DEFAULT_HALF_Z},
		max = {center.x + LEVEL_PCG_BOUNDS_DEFAULT_HALF_X, center.y + LEVEL_PCG_BOUNDS_DEFAULT_HALF_Y, center.z + LEVEL_PCG_BOUNDS_DEFAULT_HALF_Z},
	}
}

@(private)
level_asset_drag :: proc "c" (
	user: rawptr,
	source: CoreEditor.Editor_String,
	position: [3]f32,
	active: bool,
) {
	context = runtime.default_context()
	_ = user
	if source.len == 0 || source.data == nil {
		level_pcg_drag_clear()
		level_uv_drop_hover_clear()
		level_material_texture_drop_clear()
		return
	}
	text := string(source.data[:source.len])
	level_pcg_drag_hover_update(text, position, active)
	level_material_texture_drop_hover(text)
	uv_active := active
	if ptr := level_pointer(); ptr.known && level_uv_editor_pointer_in_canvas(ptr.x, ptr.y) {
		uv_active = true
	}
	level_uv_drop_hover_update(text, uv_active)
}

@(private)
level_asset_drop :: proc "c" (
	user: rawptr,
	source: CoreEditor.Editor_String,
	position: [3]f32,
) -> bool {
	context = runtime.default_context()
	_ = user
	if source.len == 0 || source.data == nil do return false
	asset_source := string(source.data[:source.len])
	level_material_texture_drop_clear()
	if strings.equal_fold(filepath.ext(asset_source), ".bprefab") {
		return level_asset_drop_prefab(asset_source, position)
	}
	if strings.equal_fold(filepath.ext(asset_source), ".bgraph") {
		level_pcg_drag_clear()
		project_source := level_asset_drop_project_source(asset_source, EXT.allocator)
		defer delete(project_source, EXT.allocator)
		return level_pcg_bounds_place_from_graph(project_source, position)
	}
	if level_material_texture_drop_apply(asset_source) {
		level_pcg_drag_clear()
		return true
	}
	if level_uv_asset_is_material_or_texture(asset_source) {
		level_pcg_drag_clear()
		return level_uv_asset_drop_material(asset_source)
	}
	return false
}
