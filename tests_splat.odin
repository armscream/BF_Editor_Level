// Engine/src/Extensions/BF_Editor_Level/tests_splat.odin
//
// The splat-map layer: reserved base, layer values, names, fills, clears and
// brush painting. These use only the data helpers, so they need no terrain,
// document or GUI.
package BF_Editor_Level

import "core:testing"
import formats "../../Shared/Asset_Formats"

@(test)
test_splat_layers_roundtrip_through_slayer :: proc(t: ^testing.T) {
	splat: LEVEL_SPLAT
	defer level_splat_clear(&splat, context.allocator)
	testing.expect(t, level_splat_reserve(&splat, 4, 4, context.allocator))
	testing.expect(t, level_splat_fill(&splat, 2))
	testing.expect(t, level_splat_set_layer_name(&splat, 1, "Grass"))
	testing.expect(t, level_splat_set_layer_name(&splat, 2, "Rock"))

	data, encoded := level_slayer_encode(&splat, context.allocator)
	defer if data != nil do delete(data, context.allocator)
	testing.expect(t, encoded, "slayer encodes")
	layers, decoded := level_slayer_decode(data, context.allocator)
	testing.expect(t, decoded, "slayer decodes")
	testing.expect_value(t, layers.layer_count, u32(3))
	slot, found := level_slayer_find_layer(&layers, "Rock")
	testing.expect(t, found)
	testing.expect_value(t, slot, u8(2))
	_, missing := level_slayer_find_layer(&layers, "Sand")
	testing.expect(t, !missing, "unknown layer name is rejected")
}

@(test)
test_splat_layers_reject_duplicate_slots :: proc(t: ^testing.T) {
	// Hand-build a malformed payload with two entries for slot 0.
	payload: [dynamic]u8
	defer delete(payload)
	append(&payload, 2, 0, 0, 0) // count = 2
	append(&payload, 0, 1, 0, 0, 0, 'A') // slot 0, name "A"
	append(&payload, 0, 1, 0, 0, 0, 'B') // duplicate slot 0, name "B"
	section := formats.Container_Section_Data{id = SLAYER_SECTION_LAYERS, data = payload[:]}
	data, encoded := formats.container_encode(
		SLAYER_FILE_MAGIC, SLAYER_FILE_VERSION, 0,
		[]formats.Container_Section_Data{section}, context.allocator,
	)
	defer if data != nil do delete(data, context.allocator)
	testing.expect(t, encoded, "malformed slayer encodes")
	_, decoded := level_slayer_decode(data, context.allocator)
	testing.expect(t, !decoded, "duplicate slots are rejected")
}

@(test)
test_splat_invert_layer_swaps_with_base :: proc(t: ^testing.T) {
	splat: LEVEL_SPLAT
	defer level_splat_clear(&splat, context.allocator)
	testing.expect(t, level_splat_reserve(&splat, 4, 4, context.allocator))
	testing.expect(t, level_splat_fill(&splat, 1))
	_, added := level_splat_add_layer(&splat)
	testing.expect(t, added, "second layer")
	// Carve a patch of layer 2 into the layer 1 fill.
	splat.texels[0] = 2
	testing.expect(t, level_splat_invert_layer(&splat, 2))
	// The local base texel becomes layer 2 and the layer 2 patch becomes base;
	// layer 1 is untouched.
	testing.expect_value(t, splat.texels[0], u8(0))
	// Invert a second time with another base texel to swap base back to layer 2
	// while the first patch remains base.
	splat.texels[1] = 0
	testing.expect(t, level_splat_invert_layer(&splat, 2))
	testing.expect_value(t, splat.texels[0], u8(2))
	// Layer 1 texels are never rewritten.
	testing.expect_value(t, splat.texels[2], u8(1))
	testing.expect(t, !level_splat_invert_layer(&splat, 0), "base cannot be inverted")
}

@(test)
test_splat_set_resolution_resamples_and_reserves :: proc(t: ^testing.T) {
	splat: LEVEL_SPLAT
	defer level_splat_clear(&splat, context.allocator)
	testing.expect(t, level_splat_set_resolution(&splat, 8, 8, context.allocator), "reserve")
	testing.expect_value(t, splat.width, u32(8))
	testing.expect(t, level_splat_fill(&splat, 2))
	splat.texels[0] = 0
	testing.expect(t, level_splat_set_resolution(&splat, 16, 16, context.allocator), "resample")
	testing.expect_value(t, splat.width, u32(16))
	testing.expect_value(t, splat.layer_count, u32(3))
	testing.expect_value(t, splat.texels[0], u8(0))
	testing.expect_value(t, level_splat_layer_at(&splat, 0.75, 0.75), u8(2))
	testing.expect(t, !level_splat_set_resolution(&splat, 0, 8), "zero width rejected")
}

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
test_splat_paint_respects_radius :: proc(t: ^testing.T) {
	small, large: LEVEL_SPLAT
	defer level_splat_clear(&small, context.allocator)
	defer level_splat_clear(&large, context.allocator)
	testing.expect(t, level_splat_reserve(&small, 96, 96, context.allocator))
	testing.expect(t, level_splat_reserve(&large, 96, 96, context.allocator))

	testing.expect(t, level_splat_paint(&small, 0.5, 0.5, 0.08, 1, 0, 1))
	testing.expect(t, level_splat_paint(&large, 0.5, 0.5, 0.25, 1, 0, 1))
	small_count, large_count := 0, 0
	for texel in small.texels do if texel == 1 do small_count += 1
	for texel in large.texels do if texel == 1 do large_count += 1
	testing.expectf(t, large_count > small_count, "radius changes the footprint")
}

@(test)
test_splat_paint_respects_falloff_and_strength :: proc(t: ^testing.T) {
	soft, hard, weak: LEVEL_SPLAT
	defer level_splat_clear(&soft, context.allocator)
	defer level_splat_clear(&hard, context.allocator)
	defer level_splat_clear(&weak, context.allocator)
	testing.expect(t, level_splat_reserve(&soft, 96, 96, context.allocator))
	testing.expect(t, level_splat_reserve(&hard, 96, 96, context.allocator))
	testing.expect(t, level_splat_reserve(&weak, 96, 96, context.allocator))

	testing.expect(t, level_splat_paint(&soft, 0.5, 0.5, 0.35, 1, 0, 1))
	testing.expect(t, level_splat_paint(&hard, 0.5, 0.5, 0.35, 1, 1, 1))
	testing.expect(t, level_splat_paint(&weak, 0.5, 0.5, 0.35, 0.25, 0, 1))
	soft_count, hard_count, weak_count := 0, 0, 0
	for texel in soft.texels do if texel == 1 do soft_count += 1
	for texel in hard.texels do if texel == 1 do hard_count += 1
	for texel in weak.texels do if texel == 1 do weak_count += 1
	testing.expectf(t, hard_count > soft_count, "falloff sharpens the footprint")
	testing.expectf(t, soft_count > weak_count, "strength scales coverage")
}

@(test)
test_splat_resample_preserves_layers_and_placement :: proc(t: ^testing.T) {
	splat: LEVEL_SPLAT
	defer level_splat_clear(&splat, context.allocator)
	testing.expect(t, level_splat_reserve(&splat, 8, 8, context.allocator))
	testing.expect(t, level_splat_fill(&splat, 2))
	testing.expect(t, level_splat_paint(&splat, 0.25, 0.25, 0.1, 1, 0.5, 3))
	testing.expect(t, level_splat_set_layer_name(&splat, 3, "Sand"))

	testing.expect(t, level_splat_resample(&splat, 32, 32, context.allocator))
	testing.expect_value(t, splat.width, u32(32))
	testing.expect_value(t, splat.height, u32(32))
	testing.expect_value(t, len(splat.texels), 32 * 32)
	testing.expect_value(t, splat.layer_count, u32(4))
	testing.expect_value(t, level_splat_layer_name(&splat, 3), "Sand")
	testing.expect_value(t, level_splat_layer_at(&splat, 0.8, 0.8), u8(2))
	testing.expect_value(t, level_splat_layer_at(&splat, 0.25, 0.25), u8(3))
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

	_, _ = level_splat_add_layer(&splat)
	level_splat_set_layer_name(&splat, 2, "Rock")
	labels := level_splat_pin_labels(&splat, 2)
	testing.expect_value(t, len(labels), 2)
	if len(labels) == 2 {
		testing.expect_value(t, labels[0], "Rock")
		testing.expect_value(t, labels[1], "Rock (2)")
	}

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
