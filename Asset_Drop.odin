// Asset Browser drop support for the level extension. The host places
// `.bmodel` tiles itself; `.bprefab` tiles arrive here with an asset-root
// relative source and a world position, and become persisted prefab instances.
package BF_Editor_Level

import "base:runtime"
import "core:fmt"
import "core:path/filepath"
import "core:strings"
import CoreEditor "../../Core/Editor"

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
level_asset_drop :: proc "c" (
	user: rawptr,
	source: CoreEditor.Editor_String,
	position: [3]f32,
) -> bool {
	context = runtime.default_context()
	_ = user
	if source.len == 0 || source.data == nil do return false
	asset_source := string(source.data[:source.len])
	if !strings.equal_fold(filepath.ext(asset_source), ".bprefab") do return false
	return level_asset_drop_prefab(asset_source, position)
}
