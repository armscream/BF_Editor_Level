// `.slayer` splat-layer asset: the named layer slots a splat map can use.
// Each `.blevel` keeps its own splat texels and points at one `.slayer`, so
// several levels can share the same layer definitions. The file uses the shared
// asset container envelope.
package BF_Editor_Level

import "core:fmt"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"
import formats "../../Shared/Asset_Formats"

SLAYER_FILE_MAGIC :: [4]u8{'S', 'L', 'A', 'Y'}
SLAYER_FILE_VERSION_MAJOR :: u32(1)
SLAYER_FILE_VERSION :: u32(SLAYER_FILE_VERSION_MAJOR << 24)

SLAYER_SECTION_LAYERS :: u32(1)

SLAYER_LAYERS :: struct {
	layer_count: u32,
	names:       [LEVEL_SPLAT_MAX_LAYERS]LEVEL_SPLAT_Layer_Name,
}

@(private)
level_slayer_encode :: proc(
	splat: ^LEVEL_SPLAT,
	allocator := context.allocator,
) -> (data: []u8, ok: bool) {
	if splat == nil do return nil, false
	count := clamp(splat.layer_count, 1, u32(LEVEL_SPLAT_MAX_LAYERS))

	w: LEVEL_WRITER
	defer delete(w.buf)
	level_writer_u32(&w, count)
	for i in 0 ..< int(count) {
		level_writer_u8(&w, u8(i))
		level_writer_string(&w, level_splat_layer_name(splat, u32(i)))
	}
	section := formats.Container_Section_Data{id = SLAYER_SECTION_LAYERS, data = w.buf[:]}
	return formats.container_encode(
		SLAYER_FILE_MAGIC, SLAYER_FILE_VERSION, 0,
		[]formats.Container_Section_Data{section}, allocator,
	)
}

@(private)
level_slayer_decode :: proc(
	data: []u8,
	allocator := context.allocator,
) -> (layers: SLAYER_LAYERS, ok: bool) {
	container, parsed := formats.container_parse(data, SLAYER_FILE_MAGIC, allocator)
	if !parsed do return {}, false
	defer formats.container_destroy(&container, allocator)
	if formats.container_version_major(container.header.version) != SLAYER_FILE_VERSION_MAJOR {
		return {}, false
	}
	bytes := formats.container_section(&container, SLAYER_SECTION_LAYERS)
	if bytes == nil do return {}, false

	reader := LEVEL_READER{data = bytes}
	count, count_ok := level_reader_u32(&reader)
	if !count_ok || count == 0 || count > LEVEL_SPLAT_MAX_LAYERS do return {}, false

	seen: [LEVEL_SPLAT_MAX_LAYERS]bool
	max_slot: u32
	for _ in 0 ..< int(count) {
		slot, slot_ok := level_reader_u8(&reader)
		if !slot_ok || seen[slot] do return {}, false
		seen[slot] = true
		if u32(slot) > max_slot do max_slot = u32(slot)
		length, length_ok := level_reader_u32(&reader)
		if !length_ok || length > LEVEL_SPLAT_NAME_CAP ||
		   int(length) > len(reader.data) - reader.offset {
			return {}, false
		}
		entry := &layers.names[slot]
		for k in 0 ..< int(length) do entry.buf[k] = reader.data[reader.offset + k]
		entry.len = u8(length)
		reader.offset += int(length)
	}
	if reader.offset != len(reader.data) do return {}, false
	layers.layer_count = max_slot + 1
	return layers, true
}

@(private)
level_slayer_save :: proc(
	path: string,
	splat: ^LEVEL_SPLAT,
	allocator := context.allocator,
) -> bool {
	if len(path) == 0 do return false
	data, ok := level_slayer_encode(splat, allocator)
	if !ok do return false
	defer delete(data, allocator)

	tmp := fmt.aprintf("%s.tmp", path, allocator = allocator)
	defer delete(tmp, allocator)
	if write_err := os.write_entire_file(tmp, data); write_err != nil {
		_ = os.remove(tmp)
		return false
	}
	if rename_err := os.rename(tmp, path); rename_err != nil {
		_ = os.remove(tmp)
		return false
	}
	return true
}

@(private)
level_slayer_load :: proc(
	path: string,
	allocator := context.allocator,
) -> (layers: SLAYER_LAYERS, ok: bool) {
	if len(path) == 0 do return {}, false
	data, read_err := os.read_entire_file(path, allocator)
	if read_err != nil do return {}, false
	defer delete(data, allocator)
	return level_slayer_decode(data, allocator)
}

// level_slayer_find_layer resolves a layer name in a loaded `.slayer` asset.
@(private)
level_slayer_find_layer :: proc(layers: ^SLAYER_LAYERS, name: string) -> (slot: u8, ok: bool) {
	if layers == nil || len(name) == 0 do return 0, false
	for i in 0 ..< int(layers.layer_count) {
		entry := &layers.names[i]
		n := min(int(entry.len), LEVEL_SPLAT_NAME_CAP)
		if string(entry.buf[:n]) == name do return u8(i), true
	}
	return 0, false
}

@(private)
level_splat_apply_slayer_layers :: proc(splat: ^LEVEL_SPLAT, layers: SLAYER_LAYERS) -> bool {
	if splat == nil do return false
	count := clamp(layers.layer_count, 1, u32(LEVEL_SPLAT_MAX_LAYERS))
	splat.names = layers.names
	splat.layer_count = count
	for i in 0 ..< int(count) {
		if splat.names[i].len == 0 do level_splat_set_default_name(splat, u32(i))
	}
	if splat.texels != nil {
		for &texel in splat.texels {
			if u32(texel) >= count do texel = LEVEL_SPLAT_BASE_LAYER
		}
	}
	level_splat_touch(splat)
	return true
}

@(private)
level_slayer_same_path :: proc(a, b: string) -> bool {
	if len(a) == 0 || len(b) == 0 do return false
	ca, a_err := filepath.clean(a, context.temp_allocator)
	cb, b_err := filepath.clean(b, context.temp_allocator)
	if a_err != nil do ca = a
	if b_err != nil do cb = b
	return strings.equal_fold(ca, cb)
}

@(private)
level_slayer_store_path :: proc(path: string, allocator := context.allocator) -> string {
	if len(path) == 0 do return ""
	if !filepath.is_abs(path) do return strings.clone(path, allocator)
	if root, ok := level_project_root(allocator); ok {
		if rel, err := filepath.rel(root, path, allocator); err == nil {
			if len(rel) > 0 && !strings.has_prefix(rel, "..") && !filepath.is_abs(rel) {
				delete(root, allocator)
				return rel
			}
			delete(rel, allocator)
		}
		delete(root, allocator)
	}
	return strings.clone(path, allocator)
}

@(private)
level_slayer_resolve_path :: proc(path: string, allocator := context.allocator) -> string {
	if len(path) == 0 do return ""
	if filepath.is_abs(path) do return strings.clone(path, allocator)

	candidate := ""
	has_candidate := false
	if root, ok := level_project_root(allocator); ok {
		if joined, err := filepath.join({root, path}, allocator); err == nil {
			delete(root, allocator)
			if os.exists(joined) do return joined
			candidate = joined
			has_candidate = true
		} else {
			delete(root, allocator)
		}
	}
	if ps := EXT.settings; ps != nil && len(ps.asset_root_absolute) > 0 {
		if joined, err := filepath.join({ps.asset_root_absolute, path}, allocator); err == nil {
			if os.exists(joined) {
				if has_candidate do delete(candidate, allocator)
				return joined
			}
			delete(joined, allocator)
		}
	}
	if os.exists(path) do return strings.clone(path, allocator)
	if has_candidate do return candidate
	return strings.clone(path, allocator)
}

@(private)
level_slayer_default_path_from_blevel :: proc(
	blevel_path: string,
	allocator := context.allocator,
) -> (path: string, ok: bool) {
	if len(blevel_path) == 0 do return "", false
	ext := filepath.ext(blevel_path)
	stem := blevel_path
	if len(ext) > 0 do stem = blevel_path[:len(blevel_path) - len(ext)]
	if len(stem) == 0 do return "", false
	return fmt.aprintf("%s.slayer", stem, allocator = allocator), true
}

// level_splat_default_path_for_level derives the default `.slayer` path from
// the open level's `.blevel` sidecar.
@(private)
level_splat_default_path_for_level :: proc(
	allocator := context.allocator,
) -> (path: string, ok: bool) {
	if len(LEVEL_DOC_VALUE.path) == 0 do return "", false
	blevel, blevel_ok := level_blevel_path(LEVEL_DOC_VALUE.path, allocator)
	if !blevel_ok do return "", false
	defer delete(blevel, allocator)
	return level_slayer_default_path_from_blevel(blevel, allocator)
}

@(private)
level_splat_apply_slayer_path :: proc(
	terrain: ^LEVEL_TERRAIN,
	path: string,
	allocator := context.allocator,
) {
	if terrain == nil || terrain.splat.texels == nil do return
	if len(path) == 0 && len(terrain.splat_layer_asset) == 0 do return
	source := path
	if len(source) == 0 do source = terrain.splat_layer_asset
	if len(source) == 0 do return

	resolved := level_slayer_resolve_path(source, allocator)
	defer delete(resolved, allocator)
	if len(path) > 0 {
		stored := level_slayer_store_path(len(resolved) > 0 ? resolved : path, allocator)
		level_string_own(&terrain.splat_layer_asset, stored, allocator)
		delete(stored, allocator)
	}
	if len(resolved) == 0 || !os.exists(resolved) do return
	if layers, loaded := level_slayer_load(resolved, allocator); loaded {
		_ = level_splat_apply_slayer_layers(&terrain.splat, layers)
	}
}

// level_splat_layers_adopt_path binds an explicit `.slayer` path to a terrain
// and loads its definitions. `require_valid` refuses missing or malformed files.
@(private)
level_splat_layers_adopt_path :: proc(
	terrain: ^LEVEL_TERRAIN,
	path: string,
	allocator := context.allocator,
	require_valid: bool,
) -> bool {
	if terrain == nil || terrain.splat.texels == nil || len(path) == 0 do return false
	resolved := level_slayer_resolve_path(path, allocator)
	defer delete(resolved, allocator)
	exists := len(resolved) > 0 && os.exists(resolved)
	layers: SLAYER_LAYERS
	loaded := false
	if exists {
		got, ok := level_slayer_load(resolved, allocator)
		if !ok {
			if require_valid do return false
		} else {
			layers = got
			loaded = true
		}
	} else if require_valid {
		return false
	}
	stored := level_slayer_store_path(len(resolved) > 0 ? resolved : path, allocator)
	level_string_own(&terrain.splat_layer_asset, stored, allocator)
	delete(stored, allocator)
	if loaded do _ = level_splat_apply_slayer_layers(&terrain.splat, layers)
	return true
}

@(private)
level_splat_layers_ensure_default_path :: proc(
	terrain: ^LEVEL_TERRAIN,
	allocator := context.allocator,
) -> bool {
	if terrain == nil || terrain.splat.texels == nil do return false
	if len(terrain.splat_layer_asset) > 0 do return true
	default, ok := level_splat_default_path_for_level(allocator)
	if !ok do return false
	stored := level_slayer_store_path(default, allocator)
	delete(default, allocator)
	level_string_own(&terrain.splat_layer_asset, stored, allocator)
	delete(stored, allocator)
	return len(terrain.splat_layer_asset) > 0
}

@(private)
level_splat_layers_prepare_loaded :: proc(
	terrain: ^LEVEL_TERRAIN,
	blevel_path: string,
	allocator: mem.Allocator,
) {
	if terrain == nil || terrain.splat.texels == nil do return
	if len(terrain.splat_layer_asset) == 0 && len(blevel_path) > 0 {
		if default, ok := level_slayer_default_path_from_blevel(blevel_path, allocator); ok {
			stored := level_slayer_store_path(default, allocator)
			delete(default, allocator)
			level_string_own(&terrain.splat_layer_asset, stored, allocator)
			delete(stored, allocator)
		}
	}
	level_splat_apply_slayer_path(terrain, "", allocator)
}


// level_splat_layers_prepare_save writes every terrain's `.slayer` asset and
// assigns the per-level default path when none is bound yet.
@(private)
level_splat_layers_prepare_save :: proc(
	blevel_path: string,
	allocator := context.allocator,
) -> bool {
	if len(blevel_path) == 0 do return false
	seen: [dynamic]string
	defer {
		for path in seen do delete(path, allocator)
		delete(seen)
	}

	save_one :: proc(
		terrain: ^LEVEL_TERRAIN,
		blevel_path: string,
		seen: ^[dynamic]string,
		allocator: mem.Allocator,
	) -> bool {
		if terrain == nil || terrain.splat.texels == nil do return true
		if len(terrain.splat_layer_asset) == 0 {
			default, ok := level_slayer_default_path_from_blevel(blevel_path, allocator)
			if !ok do return false
			stored := level_slayer_store_path(default, allocator)
			delete(default, allocator)
			level_string_own(&terrain.splat_layer_asset, stored, allocator)
			delete(stored, allocator)
		}
		resolved := level_slayer_resolve_path(terrain.splat_layer_asset, allocator)
		if len(resolved) == 0 do return false
		for path in seen^ {
			if level_slayer_same_path(path, resolved) {
				delete(resolved, allocator)
				return true
			}
		}
		if !level_slayer_save(resolved, &terrain.splat, allocator) {
			delete(resolved, allocator)
			return false
		}
		append(seen, resolved)
		return true
	}

	if !save_one(&LEVEL_DOC_VALUE.terrain, blevel_path, &seen, allocator) do return false
	for &region in LEVEL_DOC_VALUE.other_terrains {
		if !save_one(&region, blevel_path, &seen, allocator) do return false
	}
	return true
}

// level_terrain_bind_splat_layer_asset binds an existing `.slayer` to a terrain,
// loads its layer names and slots, and keeps the map's texels (sanitizing ids
// that no longer exist in the asset).
@(private)
level_terrain_bind_splat_layer_asset :: proc(
	terrain: ^LEVEL_TERRAIN,
	path: string,
	allocator := context.allocator,
) -> bool {
	return level_splat_layers_adopt_path(terrain, path, allocator, true)
}

// level_terrain_save_splat_layers persists the terrain's current layer
// definitions to its `.slayer` asset.
@(private)
level_terrain_save_splat_layers :: proc(
	terrain: ^LEVEL_TERRAIN,
	allocator := context.allocator,
) -> bool {
	if terrain == nil || terrain.splat.texels == nil do return false
	if !level_splat_layers_ensure_default_path(terrain, allocator) do return false
	resolved := level_slayer_resolve_path(terrain.splat_layer_asset, allocator)
	defer delete(resolved, allocator)
	if len(resolved) == 0 do return false
	return level_slayer_save(resolved, &terrain.splat, allocator)
}
