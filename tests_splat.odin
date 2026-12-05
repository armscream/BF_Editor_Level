// Engine/src/Extensions/BF_Editor_Level/tests_splat.odin
//
// The splat-map layer: default coverage, fills, brush painting and the `.splat`
// sidecar. These use only the data helpers, so they need no terrain, document or
// GUI.
package BF_Editor_Level

import "core:os"
import "core:path/filepath"
import "core:testing"

@(test)
test_splat_reserve_defaults_to_layer_zero :: proc(t: ^testing.T) {
	splat: LEVEL_SPLAT
	defer level_splat_clear(&splat, context.allocator)

	testing.expect(t, level_splat_reserve(&splat, 8, 4, context.allocator))
	testing.expect_value(t, splat.width, u32(8))
	testing.expect_value(t, splat.height, u32(4))
	testing.expect_value(t, len(splat.texels), 8 * 4 * LEVEL_SPLAT_CHANNELS)
	testing.expect_value(t, level_splat_sample(&splat, 0.5, 0.5), [LEVEL_SPLAT_CHANNELS]f32{1, 0, 0, 0})
}

@(test)
test_splat_fill_selects_one_layer :: proc(t: ^testing.T) {
	splat: LEVEL_SPLAT
	defer level_splat_clear(&splat, context.allocator)
	testing.expect(t, level_splat_reserve(&splat, 4, 4, context.allocator))

	testing.expect(t, level_splat_fill(&splat, 2))
	testing.expect_value(t, level_splat_sample(&splat, 0.25, 0.75), [LEVEL_SPLAT_CHANNELS]f32{0, 0, 1, 0})
	testing.expect(t, !level_splat_fill(&splat, LEVEL_SPLAT_CHANNELS), "out-of-range layer is refused")
}

@(test)
test_splat_paint_moves_coverage :: proc(t: ^testing.T) {
	splat: LEVEL_SPLAT
	defer level_splat_clear(&splat, context.allocator)
	testing.expect(t, level_splat_reserve(&splat, 32, 32, context.allocator))

	testing.expect(t, level_splat_paint(&splat, 0.5, 0.5, 0.25, 1, 0.5, 1))
	centre := level_splat_sample(&splat, 0.5, 0.5)
	sum := centre[0] + centre[1] + centre[2] + centre[3]
	testing.expectf(t, abs(sum - 1) < 0.02, "channels stay normalised, got %v", sum)
	testing.expect(t, centre[1] > 0.1, "the painted layer took coverage")
	testing.expect(t, centre[0] < 0.9, "layer 0 gave coverage up")

	// Outside the brush footprint the map is untouched.
	corner := level_splat_sample(&splat, 0, 0)
	testing.expect_value(t, corner, [LEVEL_SPLAT_CHANNELS]f32{1, 0, 0, 0})
}

@(test)
test_splat_sidecar_roundtrip :: proc(t: ^testing.T) {
	dir, dir_err := os.temp_directory(context.allocator)
	if dir_err != nil {
		testing.fail_now(t, "no temp directory")
	}
	defer delete(dir, context.allocator)
	path, join_err := filepath.join({dir, "bf_editor_level_splat_test.splat"}, context.allocator)
	if join_err != nil {
		testing.fail_now(t, "could not build a temp path")
	}
	defer {
		delete(path, context.allocator)
		_ = os.remove(path)
	}

	saved: LEVEL_SPLAT
	defer level_splat_clear(&saved, context.allocator)
	testing.expect(t, level_splat_reserve(&saved, 6, 3, context.allocator))
	testing.expect(t, level_splat_fill(&saved, 3))
	testing.expect(t, level_splat_save(&saved, path), "save")

	loaded: LEVEL_SPLAT
	defer level_splat_clear(&loaded, context.allocator)
	testing.expect(t, level_splat_load(&loaded, path, context.allocator), "load")
	testing.expect_value(t, loaded.width, saved.width)
	testing.expect_value(t, loaded.height, saved.height)
	testing.expect_value(t, len(loaded.texels), len(saved.texels))
	for value, i in saved.texels {
		if loaded.texels[i] != value do testing.fail_now(t, "texel mismatch after round-trip")
	}
}
