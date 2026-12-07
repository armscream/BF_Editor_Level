// Editor-only `.blevel` sidecar: terrain, splat, brush and stable-ID state that
// belongs to a `.bmap` but must not travel with the runtime document. The file
// uses the shared asset container envelope so readers can skip future sections.
package BF_Editor_Level

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import Core "../../Core"
import formats "../../Shared/Asset_Formats"

LEVEL_FILE_MAGIC :: [4]u8{'B', 'L', 'E', 'V'}
LEVEL_FILE_VERSION_MAJOR :: u32(1)
LEVEL_FILE_VERSION :: u32(LEVEL_FILE_VERSION_MAJOR << 24)

LEVEL_FILE_SECTION_DOC     :: u32(1)
LEVEL_FILE_SECTION_TERRAIN :: u32(2)
LEVEL_FILE_SECTION_SPLAT   :: u32(3)
LEVEL_FILE_SECTION_BRUSHES :: u32(4)

LEVEL_FILE_MAX_TERRAIN_SAMPLES :: u32(1 << 22)
LEVEL_FILE_MAX_BRUSHES :: u32(1 << 16)
LEVEL_FILE_MAX_STRING :: u32(1 << 20)

@(private)
LEVEL_FILE_SECTION :: struct {
	id:   u32,
	data: [dynamic]u8,
}

@(private)
LEVEL_WRITER :: struct {
	buf: [dynamic]u8,
}

@(private)
LEVEL_READER :: struct {
	data:   []u8,
	offset: int,
}

@(private)
level_file_section_free :: proc(section: ^LEVEL_FILE_SECTION) {
	delete(section.data)
	section.data = nil
}

@(private)
level_file_sections_free :: proc(sections: ^[dynamic]LEVEL_FILE_SECTION) {
	for &section in sections^ do level_file_section_free(&section)
	delete(sections^)
	sections^ = nil
}

@(private)
level_file_push_section :: proc(
	sections: ^[dynamic]LEVEL_FILE_SECTION,
	id: u32,
	writer: ^LEVEL_WRITER,
) {
	append(sections, LEVEL_FILE_SECTION{id = id, data = writer.buf})
	writer.buf = nil
}

@(private)
level_writer_u8 :: proc(w: ^LEVEL_WRITER, value: u8) {
	append(&w.buf, value)
}

@(private)
level_writer_u32 :: proc(w: ^LEVEL_WRITER, value: u32) {
	for shift in 0 ..< 4 do append(&w.buf, u8(value >> u32(shift * 8)))
}

@(private)
level_writer_u64 :: proc(w: ^LEVEL_WRITER, value: u64) {
	for shift in 0 ..< 8 do append(&w.buf, u8(value >> u32(shift * 8)))
}

@(private)
level_writer_f32 :: proc(w: ^LEVEL_WRITER, value: f32) {
	level_writer_u32(w, transmute(u32)value)
}

@(private)
level_writer_string :: proc(w: ^LEVEL_WRITER, value: string) {
	level_writer_u32(w, u32(len(value)))
	for i in 0 ..< len(value) do append(&w.buf, value[i])
}

@(private)
level_writer_brush :: proc(w: ^LEVEL_WRITER, brush: ^LEVEL_BRUSH) {
	level_writer_u64(w, u64(brush.id))
	level_writer_u64(w, u64(brush.id >> 64))
	level_writer_u8(w, u8(brush.kind))
	for v in brush.position do level_writer_f32(w, v)
	level_writer_f32(w, brush.rotation.x)
	level_writer_f32(w, brush.rotation.y)
	level_writer_f32(w, brush.rotation.z)
	level_writer_f32(w, brush.rotation.w)
	for v in brush.size do level_writer_f32(w, v)
	level_writer_u32(w, brush.param)
	level_writer_string(w, brush.texture)
	level_writer_u32(w, u32(len(brush.planes)))
	for plane in brush.planes {
		for v in plane.normal do level_writer_f32(w, v)
		level_writer_f32(w, plane.distance)
	}
}

@(private)
level_file_write_terrain :: proc(w: ^LEVEL_WRITER, terrain: ^LEVEL_TERRAIN) {
	level_writer_u32(w, terrain.cells)
	level_writer_f32(w, terrain.cell_size)
	level_writer_f32(w, terrain.height_scale)
	for v in terrain.origin do level_writer_f32(w, v)
	for v in terrain.base_color do level_writer_f32(w, v)
	level_writer_u8(w, u8(terrain.method))
	level_writer_u8(w, terrain.auto_lod ? 1 : 0)
	level_writer_u8(w, u8(terrain.height_curve))
	level_writer_u8(w, 0)
	level_writer_f32(w, terrain.lod_distance)
	level_writer_u32(w, terrain.entity)
	level_writer_u8(w, terrain.has_entity ? 1 : 0)
	level_writer_u32(w, u32(len(terrain.heights)))
	for height in terrain.heights do level_writer_f32(w, height)
	level_writer_string(w, terrain.source)
	level_writer_string(w, terrain.material)
	level_writer_string(w, terrain.material_graph)
}

@(private)
level_file_write_splat :: proc(w: ^LEVEL_WRITER, splat: ^LEVEL_SPLAT) {
	level_writer_u32(w, splat.width)
	level_writer_u32(w, splat.height)
	level_writer_u32(w, LEVEL_SPLAT_CHANNELS)
	level_writer_u32(w, u32(len(splat.texels)))
	for texel in splat.texels do level_writer_u8(w, texel)
}

@(private)
level_reader_u8 :: proc(r: ^LEVEL_READER) -> (u8, bool) {
	if r.offset >= len(r.data) do return 0, false
	value := r.data[r.offset]
	r.offset += 1
	return value, true
}

@(private)
level_reader_u32 :: proc(r: ^LEVEL_READER) -> (u32, bool) {
	if r.offset + 4 > len(r.data) do return 0, false
	value: u32
	for shift in 0 ..< 4 do value |= u32(r.data[r.offset + shift]) << u32(shift * 8)
	r.offset += 4
	return value, true
}

@(private)
level_reader_u64 :: proc(r: ^LEVEL_READER) -> (u64, bool) {
	if r.offset + 8 > len(r.data) do return 0, false
	value: u64
	for shift in 0 ..< 8 do value |= u64(r.data[r.offset + shift]) << u32(shift * 8)
	r.offset += 8
	return value, true
}

@(private)
level_reader_f32 :: proc(r: ^LEVEL_READER) -> (f32, bool) {
	bits, ok := level_reader_u32(r)
	if !ok do return 0, false
	return transmute(f32)bits, true
}

@(private)
level_reader_string :: proc(r: ^LEVEL_READER, allocator := context.allocator) -> (string, bool) {
	length, ok := level_reader_u32(r)
	if !ok || length > LEVEL_FILE_MAX_STRING do return "", false
	if int(length) > len(r.data) - r.offset do return "", false
	if length == 0 do return "", true
	value := strings.clone(string(r.data[r.offset:r.offset + int(length)]), allocator)
	r.offset += int(length)
	return value, true
}

@(private)
level_file_read_terrain :: proc(
	r: ^LEVEL_READER,
	allocator := context.allocator,
) -> (terrain: LEVEL_TERRAIN, ok: bool) {
	cells, cells_ok := level_reader_u32(r)
	cell_size, size_ok := level_reader_f32(r)
	height_scale, scale_ok := level_reader_f32(r)
	if !cells_ok || !size_ok || !scale_ok || cells == 0 || !(cell_size > 0) do return {}, false

	expected := (u64(cells) + 1) * (u64(cells) + 1)

	origin: [3]f32
	for &v in origin {
		value, value_ok := level_reader_f32(r)
		if !value_ok do return {}, false
		v = value
	}
	base_color: [4]f32
	for &v in base_color {
		value, value_ok := level_reader_f32(r)
		if !value_ok do return {}, false
		v = value
	}
	method, method_ok := level_reader_u8(r)
	auto_lod, auto_ok := level_reader_u8(r)
	curve, curve_ok := level_reader_u8(r)
	_, reserved_ok := level_reader_u8(r)
	lod_distance, lod_ok := level_reader_f32(r)
	entity, entity_ok := level_reader_u32(r)
	has_entity, has_entity_ok := level_reader_u8(r)
	if !method_ok || !auto_ok || !curve_ok || !reserved_ok || !lod_ok ||
	   !entity_ok || !has_entity_ok {
		return {}, false
	}

	count, count_ok := level_reader_u32(r)
	if !count_ok || u64(count) != expected || count > LEVEL_FILE_MAX_TERRAIN_SAMPLES {
		return {}, false
	}

	heights := make([]f32, int(count), allocator)
	source := ""
	material := ""
	material_graph := ""
	success := false
	defer {
		if !success {
			delete(heights, allocator)
			if len(source) > 0 do delete(source, allocator)
			if len(material) > 0 do delete(material, allocator)
			if len(material_graph) > 0 do delete(material_graph, allocator)
		}
	}

	for i in 0 ..< int(count) {
		height, height_ok := level_reader_f32(r)
		if !height_ok do return {}, false
		heights[i] = height
	}

	source, ok = level_reader_string(r, allocator)
	if !ok do return {}, false
	material, ok = level_reader_string(r, allocator)
	if !ok do return {}, false
	material_graph, ok = level_reader_string(r, allocator)
	if !ok do return {}, false

	terrain = LEVEL_TERRAIN {
		cells        = cells,
		cell_size    = cell_size,
		height_scale = height_scale,
		origin       = origin,
		heights      = heights,
		source       = source,
		material     = material,
		material_graph = material_graph,
		base_color   = base_color,
		method       = .Default,
		auto_lod     = auto_lod != 0,
		lod_distance = lod_distance,
		height_curve = .Linear,
		revision     = 1,
		entity       = entity,
		has_entity   = has_entity != 0,
	}
	if int(method) < LEVEL_TERRAIN_METHOD_COUNT do terrain.method = LEVEL_TERRAIN_METHOD(method)
	if int(curve) <= int(LEVEL_TERRAIN_HEIGHT_CURVE.Cubic) {
		terrain.height_curve = LEVEL_TERRAIN_HEIGHT_CURVE(curve)
	}
	success = true
	return terrain, true
}

@(private)
level_file_read_splat :: proc(
	r: ^LEVEL_READER,
	allocator := context.allocator,
) -> (splat: LEVEL_SPLAT, ok: bool) {
	width, width_ok := level_reader_u32(r)
	height, height_ok := level_reader_u32(r)
	channels, channels_ok := level_reader_u32(r)
	count, count_ok := level_reader_u32(r)
	if !width_ok || !height_ok || !channels_ok || !count_ok do return {}, false
	if channels != LEVEL_SPLAT_CHANNELS || width == 0 || height == 0 do return {}, false
	if width > LEVEL_SPLAT_MAX_RES || height > LEVEL_SPLAT_MAX_RES do return {}, false
	expected := width * height * LEVEL_SPLAT_CHANNELS
	if count != expected || int(count) > len(r.data) - r.offset do return {}, false

	texels := make([]u8, int(count), allocator)
	copy(texels, r.data[r.offset:r.offset + int(count)])
	r.offset += int(count)
	return LEVEL_SPLAT{width = width, height = height, texels = texels}, true
}

@(private)
level_file_read_brushes :: proc(
	r: ^LEVEL_READER,
	allocator := context.allocator,
) -> (surface: LEVEL_SURFACE, ok: bool) {
	count, count_ok := level_reader_u32(r)
	if !count_ok || count > LEVEL_FILE_MAX_BRUSHES do return {}, false
	level_surface_init(&surface, allocator)
	success := false
	defer {
		if !success do level_surface_clear(&surface, allocator)
	}

	for _ in 0 ..< int(count) {
		id_low, low_ok := level_reader_u64(r)
		id_high, high_ok := level_reader_u64(r)
		kind, kind_ok := level_reader_u8(r)
		if !low_ok || !high_ok || !kind_ok || int(kind) >= int(LEVEL_BRUSH_KIND.Convex) + 1 {
			return {}, false
		}

		position: [3]f32
		for &v in position {
			value, value_ok := level_reader_f32(r)
			if !value_ok do return {}, false
			v = value
		}
		rx, rx_ok := level_reader_f32(r)
		ry, ry_ok := level_reader_f32(r)
		rz, rz_ok := level_reader_f32(r)
		rw, rw_ok := level_reader_f32(r)
		if !rx_ok || !ry_ok || !rz_ok || !rw_ok do return {}, false
		size: [3]f32
		for &v in size {
			value, value_ok := level_reader_f32(r)
			if !value_ok do return {}, false
			v = value
		}
		param, param_ok := level_reader_u32(r)
		if !param_ok do return {}, false
		texture, texture_ok := level_reader_string(r, allocator)
		if !texture_ok do return {}, false
		plane_count, planes_ok := level_reader_u32(r)
		if !planes_ok || plane_count > LEVEL_FILE_MAX_BRUSHES {
			if len(texture) > 0 do delete(texture, allocator)
			return {}, false
		}

		planes: []LEVEL_PLANE
		if plane_count > 0 {
			planes = make([]LEVEL_PLANE, int(plane_count), allocator)
			for &plane in planes {
				for &v in plane.normal {
					value, value_ok := level_reader_f32(r)
					if !value_ok {
						delete(planes, allocator)
						if len(texture) > 0 do delete(texture, allocator)
						return {}, false
					}
					v = value
				}
				distance, distance_ok := level_reader_f32(r)
				if !distance_ok {
					delete(planes, allocator)
					if len(texture) > 0 do delete(texture, allocator)
					return {}, false
				}
				plane.distance = distance
			}
		}

		append(&surface.brushes, LEVEL_BRUSH {
			id = Core.Level_Object_ID((u128(id_high) << 64) | u128(id_low)),
			kind = LEVEL_BRUSH_KIND(kind),
			position = position,
			rotation = quaternion(x = rx, y = ry, z = rz, w = rw),
			size = size,
			param = param,
			texture = texture,
			planes = planes,
		})
	}
	success = true
	return surface, true
}

@(private)
level_file_save :: proc(path: string) -> bool {
	if len(path) == 0 || !LEVEL_DOC_VALUE.open do return false

	sections := make([dynamic]LEVEL_FILE_SECTION, 0, 4, EXT.allocator)
	defer level_file_sections_free(&sections)

	doc_writer: LEVEL_WRITER
	level_writer_u64(&doc_writer, LEVEL_NEXT_OBJECT_ID)
	level_file_push_section(&sections, LEVEL_FILE_SECTION_DOC, &doc_writer)

	terrain_writer: LEVEL_WRITER
	if LEVEL_DOC_VALUE.terrain.cells > 0 && LEVEL_DOC_VALUE.terrain.heights != nil {
		level_file_write_terrain(&terrain_writer, &LEVEL_DOC_VALUE.terrain)
		level_file_push_section(&sections, LEVEL_FILE_SECTION_TERRAIN, &terrain_writer)
	}

	if LEVEL_DOC_VALUE.terrain.splat.texels != nil {
		splat_writer: LEVEL_WRITER
		level_file_write_splat(&splat_writer, &LEVEL_DOC_VALUE.terrain.splat)
		level_file_push_section(&sections, LEVEL_FILE_SECTION_SPLAT, &splat_writer)
	}

	brushes_writer: LEVEL_WRITER
	level_writer_u32(&brushes_writer, u32(len(LEVEL_DOC_VALUE.surface.brushes)))
	for &brush in LEVEL_DOC_VALUE.surface.brushes do level_writer_brush(&brushes_writer, &brush)
	level_file_push_section(&sections, LEVEL_FILE_SECTION_BRUSHES, &brushes_writer)

	header_size := size_of(formats.File_Header)
	table_size := len(sections) * size_of(formats.Section_Header)
	payload_size := 0
	for section in sections do payload_size += len(section.data)
	total := header_size + table_size + payload_size

	out := make([]u8, total, EXT.allocator)
	defer delete(out, EXT.allocator)

	header := formats.File_Header {
		magic         = LEVEL_FILE_MAGIC,
		version       = LEVEL_FILE_VERSION,
		flags         = 0,
		section_count = u16(len(sections)),
		reserved      = 0,
	}
	runtime.mem_copy(raw_data(out), &header, size_of(header))

	payload_offset := header_size + table_size
	for section, index in sections {
		section_header := formats.Section_Header {
			id     = section.id,
			length = u32(len(section.data)),
			flags  = 0,
		}
		table_offset := header_size + index * size_of(formats.Section_Header)
		runtime.mem_copy(raw_data(out[table_offset:]), &section_header, size_of(section_header))
		if len(section.data) > 0 {
			runtime.mem_copy(raw_data(out[payload_offset:]), raw_data(section.data), len(section.data))
		}
		payload_offset += len(section.data)
	}

	tmp := fmt.aprintf("%s.tmp", path, allocator = EXT.allocator)
	defer delete(tmp, EXT.allocator)
	if err := os.write_entire_file(tmp, out); err != nil do return false
	_ = os.remove(path)
	if err := os.rename(tmp, path); err != nil {
		_ = os.remove(tmp)
		return false
	}
	return true
}

@(private)
level_file_load :: proc(path: string) -> bool {
	if len(path) == 0 || !LEVEL_DOC_VALUE.open do return false
	data, err := os.read_entire_file(path, EXT.allocator)
	if err != nil do return false
	defer delete(data, EXT.allocator)

	container, parsed := formats.container_parse(data, LEVEL_FILE_MAGIC, EXT.allocator)
	if !parsed do return false
	defer formats.container_destroy(&container, EXT.allocator)
	if formats.container_version_major(container.header.version) != LEVEL_FILE_VERSION_MAJOR {
		return false
	}

	next_id: u64
	if bytes := formats.container_section(&container, LEVEL_FILE_SECTION_DOC); bytes != nil {
		reader := LEVEL_READER{data = bytes}
		value, ok := level_reader_u64(&reader)
		if !ok do return false
		next_id = value
	}

	terrain: LEVEL_TERRAIN
	surface: LEVEL_SURFACE
	success := false
	defer {
		if !success {
			level_terrain_free(&terrain, EXT.allocator)
			level_surface_clear(&surface, EXT.allocator)
		}
	}

	if bytes := formats.container_section(&container, LEVEL_FILE_SECTION_TERRAIN); bytes != nil {
		reader := LEVEL_READER{data = bytes}
		value, ok := level_file_read_terrain(&reader, EXT.allocator)
		if !ok do return false
		terrain = value
	}
	if bytes := formats.container_section(&container, LEVEL_FILE_SECTION_SPLAT); bytes != nil {
		reader := LEVEL_READER{data = bytes}
		value, ok := level_file_read_splat(&reader, EXT.allocator)
		if !ok do return false
		terrain.splat = value
	}
	if bytes := formats.container_section(&container, LEVEL_FILE_SECTION_BRUSHES); bytes != nil {
		reader := LEVEL_READER{data = bytes}
		value, ok := level_file_read_brushes(&reader, EXT.allocator)
		if !ok do return false
		surface = value
	}

	level_doc_reset_layers()
	LEVEL_DOC_VALUE.terrain = terrain
	LEVEL_DOC_VALUE.surface = surface
	LEVEL_NEXT_OBJECT_ID = next_id
	if LEVEL_DOC_VALUE.terrain.has_entity {
		info: Core.Map_DB_Entity_Info
		valid := Core.engine_mapdb_get_entity(LEVEL_DOC_VALUE.terrain.entity, &info).error == .None
		if valid {
			valid = info.name_length == 7 && string(info.name[:info.name_length]) == "Terrain"
		}
		if !valid {
			LEVEL_DOC_VALUE.terrain.entity = 0
			LEVEL_DOC_VALUE.terrain.has_entity = false
		}
	}
	level_terrain_entity_ensure(&LEVEL_DOC_VALUE.terrain)
	level_touch_authoring()
	success = true
	return true
}

@(private)
level_blevel_path :: proc(
	bmap_path: string,
	allocator := context.allocator,
) -> (path: string, ok: bool) {
	if len(bmap_path) == 0 do return "", false
	stem := filepath.stem(bmap_path)
	if len(stem) == 0 do return "", false
	name := fmt.tprintf("%s.blevel", stem)
	dir := filepath.dir(bmap_path)
	if len(dir) == 0 do return strings.clone(name, allocator), true
	joined, err := filepath.join({dir, name}, allocator)
	if err != nil do return "", false
	return joined, true
}
