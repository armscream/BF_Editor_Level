// Engine/src/Extensions/BF_Editor_Level/tests_splat.odin
//
// The splat-map layer: reserved base, layer values, names, fills, clears and
// brush painting. These use only the data helpers, so they need no terrain,
// document or GUI.
package BF_Editor_Level

import "core:testing"

@(test)
test_splat_reserve_defaults_to_base_layer :: proc(t: ^testing.T) {
	splat: LEVEL_SPLAT
	defer level_splat_clear(&splat, context.allocator)

	testing.expect(t, level_splat_reserve(&splat, 8, 4, context.allocator))
	testing.expect_value(t, splat.width, u32(8))
	testing.expect_value(t, splat.height, u32(4))
	testing.expect_value(t, splat.layer_count, u32(1))
	testing.expect_value(t, len(splat.texels), 8 * 4)
	testing.expect_value(t, level_splat_layer_at(&splat, 0.5, 0.5), LEVEL_SPLAT_BASE_LAYER)
	testing.expect_value(t, level_splat_sample(&splat, 0.5, 0.5), [LEVEL_SPLAT_CHANNELS]f32{1, 0, 0, 0})
	testing.expect_value(t, level_splat_layer_name(&splat, 0), "Base")
}

@(test)
test_splat_add_layer_assigns_the_next_value :: proc(t: ^testing.T) {
	splat: LEVEL_SPLAT
	defer level_splat_clear(&splat, context.allocator)
	testing.expect(t, level_splat_reserve(&splat, 4, 4, context.allocator))

	layer, ok := level_splat_add_layer(&splat)
	testing.expect(t, ok)
	testing.expect_value(t, layer, u8(1))
	testing.expect_value(t, splat.layer_count, u32(2))
	testing.expect_value(t, level_splat_layer_name(&splat, 1), "Layer 1")

	layer, ok = level_splat_add_layer(&splat)
	testing.expect(t, ok)
	testing.expect_value(t, layer, u8(2))
	testing.expect_value(t, splat.layer_count, u32(3))
	testing.expect_value(t, level_splat_layer_name(&splat, 2), "Layer 2")
}

@(test)
test_splat_fill_selects_one_layer :: proc(t: ^testing.T) {
	splat: LEVEL_SPLAT
	defer level_splat_clear(&splat, context.allocator)
	testing.expect(t, level_splat_reserve(&splat, 4, 4, context.allocator))

	testing.expect(t, level_splat_fill(&splat, 2))
	testing.expect_value(t, level_splat_sample(&splat, 0.25, 0.75), [LEVEL_SPLAT_CHANNELS]f32{0, 0, 1, 0})
	testing.expect_value(t, splat.layer_count, u32(3))
	testing.expect_value(t, level_splat_layer_at(&splat, 0.25, 0.75), u8(2))
}

@(test)
test_splat_paint_writes_last_layer_id :: proc(t: ^testing.T) {
	splat: LEVEL_SPLAT
	defer level_splat_clear(&splat, context.allocator)
	testing.expect(t, level_splat_reserve(&splat, 32, 32, context.allocator))

	testing.expect(t, level_splat_paint(&splat, 0.5, 0.5, 0.25, 1, 0.5, 1))
	testing.expect_value(t, level_splat_layer_at(&splat, 0.5, 0.5), u8(1))

	// Outside the brush footprint the map is untouched.
	testing.expect_value(t, level_splat_layer_at(&splat, 0, 0), u8(0))
}

@(test)
test_splat_paint_fills_the_layer_without_adding_coverage_elsewhere :: proc(t: ^testing.T) {
	splat: LEVEL_SPLAT
	defer level_splat_clear(&splat, context.allocator)
	testing.expect(t, level_splat_reserve(&splat, 16, 16, context.allocator))

	testing.expect(t, level_splat_paint(&splat, 0.5, 0.5, 0.5, 1, 0.6, 3))
	for texel in splat.texels {
		if texel != 0 && texel != 3 do testing.fail_now(t, "paint wrote an unexpected layer value")
	}
	testing.expect_value(t, level_splat_layer_at(&splat, 0.5, 0.5), u8(3))
	testing.expect_value(t, splat.layer_count, u32(4))
}

@(test)
test_splat_names_can_be_renamed :: proc(t: ^testing.T) {
	splat: LEVEL_SPLAT
	defer level_splat_clear(&splat, context.allocator)
	testing.expect(t, level_splat_reserve(&splat, 4, 4, context.allocator))
	_, _ = level_splat_add_layer(&splat)

	testing.expect(t, level_splat_set_layer_name(&splat, 1, "Rock"))
	testing.expect_value(t, level_splat_layer_name(&splat, 1), "Rock")
	testing.expect_value(t, level_splat_layer_pin_name(&splat, 1), "Rock")

	testing.expect(t, level_splat_set_layer_name(&splat, 1, ""))
	testing.expect_value(t, level_splat_layer_pin_name(&splat, 1), "Layer 1")
}

@(test)
test_splat_delete_layer_clears_and_renumbers :: proc(t: ^testing.T) {
	splat: LEVEL_SPLAT
	defer level_splat_clear(&splat, context.allocator)
	testing.expect(t, level_splat_reserve(&splat, 16, 16, context.allocator))
	_, _ = level_splat_add_layer(&splat)
	_, _ = level_splat_add_layer(&splat)
	_, _ = level_splat_add_layer(&splat)

	testing.expect(t, level_splat_fill(&splat, 2))
	testing.expect(t, level_splat_paint(&splat, 0.5, 0.5, 0.25, 1, 0.5, 3))
	testing.expect(t, level_splat_set_layer_name(&splat, 3, "Sand"))

	testing.expect(t, level_splat_delete_layer(&splat, 1))
	testing.expect_value(t, splat.layer_count, u32(3))
	testing.expect_value(t, level_splat_layer_at(&splat, 0.25, 0.75), u8(1))
	testing.expect_value(t, level_splat_layer_at(&splat, 0.5, 0.5), u8(2))
	testing.expect_value(t, level_splat_layer_name(&splat, 1), "Layer 2")
	testing.expect_value(t, level_splat_layer_name(&splat, 2), "Sand")

	// The reserved base layer cannot be deleted.
	testing.expect(t, !level_splat_delete_layer(&splat, 0))
}

@(test)
test_splat_clear_layer_resets_to_base :: proc(t: ^testing.T) {
	splat: LEVEL_SPLAT
	defer level_splat_clear(&splat, context.allocator)
	testing.expect(t, level_splat_reserve(&splat, 16, 16, context.allocator))
	_, _ = level_splat_add_layer(&splat)
	_, _ = level_splat_add_layer(&splat)

	testing.expect(t, level_splat_fill(&splat, 1))
	testing.expect(t, level_splat_paint(&splat, 0.5, 0.5, 0.25, 1, 0.5, 2))

	testing.expect(t, level_splat_clear_layer(&splat, 1))
	testing.expect_value(t, level_splat_layer_at(&splat, 0.25, 0.75), LEVEL_SPLAT_BASE_LAYER)
	testing.expect_value(t, level_splat_layer_at(&splat, 0.5, 0.5), u8(2))
	testing.expect(t, !level_splat_clear_layer(&splat, 0))
}
