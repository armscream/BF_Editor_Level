// `.blevel` sidecar plumbing. The editor calls the registered IO handler after
// a successful `.bmap` save/load; this file maps that to the sidecar path and
// the File.odin reader/writer.
package BF_Editor_Level

import "base:runtime"
import "core:fmt"
import "core:os"
import Core "../../Core"

@(private)
level_io_register :: proc() -> bool {
	ep := EXT.ep
	if ep == nil || ep.api_version < 11 do return false
	if ep.add_level_io_handler == nil do return false
	handler := Core.Editor_Level_IO_Handler {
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

	path, ok := level_blevel_path(string(bmap_path[:path_len]), EXT.allocator)
	if !ok do return false
	defer delete(path, EXT.allocator)
	if !level_file_save(path) {
		level_log(fmt.tprintf("authoring: could not save %s\n", path))
		return false
	}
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

	// The .bmap load changed the document identity; drop the previous layers
	// before the sidecar decides what to restore.
	_ = level_doc_refresh()
	if !level_doc_open() do return true

	path, ok := level_blevel_path(string(bmap_path[:path_len]), EXT.allocator)
	if !ok do return false
	defer delete(path, EXT.allocator)
	if !os.exists(path) do return true
	if !level_file_load(path) {
		level_log(fmt.tprintf("authoring: could not load %s\n", path))
		return false
	}
	return true
}
