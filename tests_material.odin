// Engine/src/Extensions/BF_Editor_Level/tests_material.odin
//
// The terrain prototype material and the .bmat override path. These tests use
// only the model helpers and a hand-built material container, so they need no
// GUI, no file dialog and no package state.
package BF_Editor_Level

import "base:runtime"
import "core:mem"
import "core:testing"
import formats "../../Shared/Asset_Formats"

// test_bmat_bytes builds the smallest valid .bmat: a string table, a header and
// one material. Shared/Asset_Formats has a reader but no writer, so the test
// lays the container out by hand.
@(private)
test_bmat_bytes :: proc(base: [4]f32, allocator: mem.Allocator) -> []u8 {
	strings := [1]u8{0}
	header := formats.BMAT_Header_Info{material_count = 1}
	material := formats.BMAT_Material{base_color_factor = base}

	table_size := size_of(formats.BMAT_File_Header) + 3 * size_of(formats.BMAT_Section_Header)
	strings_at := table_size
	header_at := strings_at + len(strings)
	materials_at := header_at + size_of(header)
	total := materials_at + size_of(material)

	buf := make([]u8, total, allocator)
	file := formats.BMAT_File_Header {
		magic         = formats.BMAT_MAGIC,
		version       = formats.BMAT_VERSION,
		flags         = formats.BMAT_FLAG_LITTLE_ENDIAN,
		section_count = 3,
	}
	runtime.mem_copy(raw_data(buf), &file, size_of(file))

	sections := [3]formats.BMAT_Section_Header {
		{id = formats.BMAT_SECTION_STRINGS, length = u32(len(strings))},
		{id = formats.BMAT_SECTION_HEADER, length = u32(size_of(header))},
		{id = formats.BMAT_SECTION_MATERIALS, length = u32(size_of(material))},
	}
	for i in 0 ..< len(sections) {
		at := size_of(formats.BMAT_File_Header) + i * size_of(formats.BMAT_Section_Header)
		runtime.mem_copy(raw_data(buf[at:]), &sections[i], size_of(formats.BMAT_Section_Header))
	}

	runtime.mem_copy(raw_data(buf[strings_at:]), raw_data(strings[:]), len(strings))
	runtime.mem_copy(raw_data(buf[header_at:]), &header, size_of(header))
	runtime.mem_copy(raw_data(buf[materials_at:]), &material, size_of(material))
	return buf
}

@(test)
test_terrain_reserve_sets_prototype_material :: proc(t: ^testing.T) {
	terrain: LEVEL_TERRAIN
	defer level_terrain_clear(&terrain, context.allocator)

	testing.expect(t, level_terrain_reserve(&terrain, 4, 1, 8, {}, context.allocator))
	testing.expect_value(t, len(terrain.material), 0)
	testing.expect_value(t, terrain.base_color, LEVEL_TERRAIN_PROTOTYPE_BASE)
}

@(test)
test_terrain_material_override_and_clear :: proc(t: ^testing.T) {
	terrain: LEVEL_TERRAIN
	defer level_terrain_clear(&terrain, context.allocator)
	testing.expect(t, level_terrain_reserve(&terrain, 2, 1, 1, {}, context.allocator))

	override := [4]f32{0.10, 0.20, 0.30, 1}
	level_terrain_set_material(&terrain, "assets/materials/rock.bmat", override, context.allocator)
	testing.expect_value(t, terrain.material, "assets/materials/rock.bmat")
	testing.expect_value(t, terrain.base_color, override)

	// An empty path is the "use the prototype" action.
	level_terrain_set_material(&terrain, "", {}, context.allocator)
	testing.expect_value(t, len(terrain.material), 0)
	testing.expect_value(t, terrain.base_color, LEVEL_TERRAIN_PROTOTYPE_BASE)

	// A fresh generation drops any override.
	level_terrain_set_material(&terrain, "assets/materials/sand.bmat", override, context.allocator)
	testing.expect(t, level_terrain_reserve(&terrain, 2, 1, 1, {}, context.allocator))
	testing.expect_value(t, len(terrain.material), 0)
	testing.expect_value(t, terrain.base_color, LEVEL_TERRAIN_PROTOTYPE_BASE)
}

@(test)
test_material_bytes_parse_to_base_colour :: proc(t: ^testing.T) {
	want := [4]f32{0.20, 0.40, 0.60, 1.0}
	data := test_bmat_bytes(want, context.allocator)
	defer delete(data, context.allocator)

	color, ok := level_material_base_color(data, context.allocator)
	testing.expect(t, ok, "the hand-built .bmat should parse")
	testing.expect_value(t, color, want)
}

@(test)
test_material_bytes_reject_other_payload :: proc(t: ^testing.T) {
	data := []u8{'N', 'O', 'P', 'E', 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0}
	_, ok := level_material_base_color(data, context.allocator)
	testing.expect(t, !ok, "a non-.bmat payload must not apply")
}
