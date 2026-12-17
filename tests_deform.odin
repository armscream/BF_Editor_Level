// Engine/src/Extensions/BF_Editor_Level/tests_deform.odin
//
// Deterministic terrain deformation: the brush kernel, material softness, seeded
// noise, squash rim, dirty gating and delta checkpoints. These drive the storage
// directly with the test allocator, so they are independent of the shared
// document and run in parallel.
package BF_Editor_Level

import "core:os"
import "core:path/filepath"
import "core:testing"

@(private)
test_brush_command :: proc(
	tool: LEVEL_SCULPT_TOOL,
	center: [3]f32,
	radius, strength, falloff: f32,
	sequence: u64,
) -> Terrain_Brush_Command {
	return Terrain_Brush_Command {
		tool     = tool,
		center_x = terrain_brush_quantize(center.x),
		center_z = terrain_brush_quantize(center.z),
		radius   = radius,
		strength = strength,
		falloff  = falloff,
		sequence = sequence,
	}
}

@(test)
test_sculpt_settings_forward_noise_rim_and_depth :: proc(t: ^testing.T) {
	terrain: LEVEL_TERRAIN
	defer level_terrain_clear(&terrain, context.allocator)
	testing.expect(t, level_terrain_reserve(&terrain, 24, 1.0, 8.0, {0, 0, 0}), "reserve")

	settings := TERRAIN_SCULPT_SETTINGS_DEFAULT
	settings.noise_amplitude = 0.5
	settings.seed = 77
	settings.max_depth = 1
	changed := level_terrain_sculpt_settings(
		&terrain, {12, 0, 12}, 8, 2, 0.5, .Raise, settings,
	)
	testing.expect(t, changed > 0, "settings dab writes")
	deep := false
	noisy := false
	for d in terrain.deltas {
		if abs(d) > 1.0001 do deep = true
		if d != 0 && abs(d - 2) > 1e-4 do noisy = true
	}
	testing.expect(t, !deep, "max_depth caps the displacement")
	testing.expect(t, noisy, "noise varies the displacement")

	// Squash rim controls reach the kernel through the settings wrapper.
	squashed: LEVEL_TERRAIN
	defer level_terrain_clear(&squashed, context.allocator)
	testing.expect(t, level_terrain_reserve(&squashed, 24, 1.0, 8.0, {0, 0, 0}), "reserve squash")
	rim_settings := TERRAIN_SCULPT_SETTINGS_DEFAULT
	rim_settings.rim_offset = 0.75
	rim_settings.rim_width = 0.15
	rim_settings.rim_gain = 1
	testing.expect(t, level_terrain_sculpt_settings(
		&squashed, {12, 0, 12}, 8, 1, 0, .Squash, rim_settings,
	) > 0, "squash writes")
	if h, ok := level_terrain_height_at(&squashed, 18, 12); ok {
		testing.expect(t, h > 0.01, "squash rim raises near the configured offset")
	}
}

@(test)
test_clear_deformation_restores_base :: proc(t: ^testing.T) {
	terrain: LEVEL_TERRAIN
	defer level_terrain_clear(&terrain, context.allocator)
	testing.expect(t, level_terrain_reserve(&terrain, 16, 1.0, 8.0, {0, 0, 0}), "reserve")
	testing.expect(t, level_terrain_sculpt(&terrain, {8, 0, 8}, 4, 2, 1, .Raise) > 0)
	testing.expect(t, level_terrain_clear_deformation(&terrain))
	for i in 0 ..< len(terrain.heights) {
		if terrain.heights[i] != terrain.base[i] || terrain.deltas[i] != 0 {
			testing.fail_now(t, "deformation reset should restore the base exactly")
		}
	}
	testing.expect(t, !level_terrain_clear_deformation(&terrain), "a clean grid is a no-op")
}

@(test)
test_brush_kernel_raise_lower :: proc(t: ^testing.T) {
	terrain: LEVEL_TERRAIN
	defer level_terrain_clear(&terrain, context.allocator)
	testing.expect(t, level_terrain_reserve(&terrain, 16, 1.0, 8.0, {0, 0, 0}), "reserve")

	result := terrain_brush_apply(&terrain, test_brush_command(.Raise, {8, 0, 8}, 4, 2, 1, 1))
	testing.expect(t, result.dirty && result.changed > 0, "raise writes samples")
	if h, ok := level_terrain_height_at(&terrain, 8, 8); ok {
		testing.expect(t, abs(h - 2) < 1e-3, "centre raised by strength")
	} else {
		testing.fail_now(t, "centre sample should be inside")
	}
	if h, ok := level_terrain_height_at(&terrain, 0, 0); ok {
		testing.expect_value(t, h, f32(0))
	} else {
		testing.fail_now(t, "outside sample should be inside the grid")
	}
	// The undeformed base never moves.
	testing.expect_value(t, terrain.base[8 * int(terrain.cells + 1) + 8], f32(0))
	testing.expect(t, terrain.brush_sequence == 1, "sequence advances")

	result = terrain_brush_apply(&terrain, test_brush_command(.Lower, {8, 0, 8}, 4, 2, 1, 2))
	testing.expect(t, result.changed > 0, "lower writes samples")
	if h, ok := level_terrain_height_at(&terrain, 8, 8); ok {
		testing.expect(t, abs(h) < 1e-3, "centre lowered back to flat")
	}
}

@(test)
test_brush_kernel_is_idempotent :: proc(t: ^testing.T) {
	terrain: LEVEL_TERRAIN
	defer level_terrain_clear(&terrain, context.allocator)
	testing.expect(t, level_terrain_reserve(&terrain, 16, 1.0, 8.0, {0, 0, 0}), "reserve")

	command := test_brush_command(.Raise, {8, 0, 8}, 4, 2, 1, 7)
	first := terrain_brush_apply(&terrain, command)
	revision := terrain.revision
	second := terrain_brush_apply(&terrain, command)
	testing.expect(t, first.changed > 0, "first apply writes")
	testing.expect_value(t, second.changed, 0)
	testing.expect_value(t, terrain.revision, revision)
}

@(test)
test_brush_softness_gates_hard_surface :: proc(t: ^testing.T) {
	terrain: LEVEL_TERRAIN
	defer level_terrain_clear(&terrain, context.allocator)
	testing.expect(t, level_terrain_reserve(&terrain, 16, 1.0, 8.0, {0, 0, 0}), "reserve")
	testing.expect(t, level_terrain_set_surface_rule(&terrain, 0, {softness = 0}))

	revision := terrain.revision
	result := terrain_brush_apply(&terrain, test_brush_command(.Raise, {8, 0, 8}, 4, 2, 1, 1))
	testing.expect_value(t, result.changed, 0)
	testing.expect(t, !result.dirty, "a rigid dab marks nothing dirty")
	testing.expect_value(t, terrain.revision, revision)

	// Half softness halves the edit.
	testing.expect(t, level_terrain_set_surface_rule(&terrain, 0, {softness = 0.5}))
	terrain_brush_apply(&terrain, test_brush_command(.Raise, {8, 0, 8}, 4, 2, 1, 2))
	if h, ok := level_terrain_height_at(&terrain, 8, 8); ok {
		testing.expect(t, abs(h - 1) < 1e-3, "softness scales the delta")
	}
}

@(test)
test_brush_seeded_noise_is_deterministic :: proc(t: ^testing.T) {
	a, b, c: LEVEL_TERRAIN
	defer level_terrain_clear(&a, context.allocator)
	defer level_terrain_clear(&b, context.allocator)
	defer level_terrain_clear(&c, context.allocator)
	testing.expect(t, level_terrain_reserve(&a, 32, 1.0, 8.0, {0, 0, 0}), "reserve a")
	testing.expect(t, level_terrain_reserve(&b, 32, 1.0, 8.0, {0, 0, 0}), "reserve b")
	testing.expect(t, level_terrain_reserve(&c, 32, 1.0, 8.0, {0, 0, 0}), "reserve c")

	make := proc(seed: u32, sequence: u64) -> Terrain_Brush_Command {
		command := test_brush_command(.Raise, {16, 0, 16}, 10, 1, 0.5, sequence)
		command.seed = seed
		command.noise_amplitude = 0.5
		command.noise_frequency = 0.35
		command.noise_octaves = 2
		return command
	}

	terrain_brush_apply(&a, make(1234, 1))
	terrain_brush_apply(&b, make(1234, 1))
	terrain_brush_apply(&c, make(9999, 1))

	identical := true
	varied := false
	total := len(a.deltas)
	for i in 0 ..< total {
		if a.deltas[i] != b.deltas[i] do identical = false
		if abs(a.deltas[i] - c.deltas[i]) > 1e-5 do varied = true
	}
	testing.expect(t, identical, "same seed reproduces the same dab")
	testing.expect(t, varied, "different seeds produce a different dab")

	// Noise stays bounded: strength 1, amplitude 0.5 -> |delta| <= 1.5.
	bounded := true
	for d in a.deltas {
		if abs(d) > 1.5 + 1e-4 do bounded = false
	}
	testing.expect(t, bounded, "noise amplitude stays bounded")
}

@(test)
test_brush_squash_lowers_centre_and_raises_rim :: proc(t: ^testing.T) {
	terrain: LEVEL_TERRAIN
	defer level_terrain_clear(&terrain, context.allocator)
	testing.expect(t, level_terrain_reserve(&terrain, 24, 1.0, 8.0, {0, 0, 0}), "reserve")

	command := test_brush_command(.Squash, {12, 0, 12}, 8, 1, 0, 1)
	command.rim_offset = 0.7
	command.rim_width = 0.2
	command.rim_gain = 1
	result := terrain_brush_apply(&terrain, command)
	testing.expect(t, result.changed > 0, "squash writes samples")

	if h, ok := level_terrain_height_at(&terrain, 12, 12); ok {
		testing.expect(t, h < -0.9, "squash lowers the centre")
	}
	// x = 18 is d = 0.75, safely inside the raised ring (offset 0.7, width 0.2).
	if h, ok := level_terrain_height_at(&terrain, 18, 12); ok {
		testing.expect(t, h > 0.01, "squash raises the rim")
	}

	// rim_gain = 0 removes the ring and leaves only the depression.
	ringless: LEVEL_TERRAIN
	defer level_terrain_clear(&ringless, context.allocator)
	testing.expect(t, level_terrain_reserve(&ringless, 24, 1.0, 8.0, {0, 0, 0}), "reserve ringless")
	command.rim_gain = 0
	terrain_brush_apply(&ringless, command)
	if h, ok := level_terrain_height_at(&ringless, 18, 12); ok {
		testing.expect(t, h <= 1e-5, "rim_gain 0 leaves no rim")
	}
}

@(test)
test_brush_depth_limit_bounds_repeated_digs :: proc(t: ^testing.T) {
	terrain: LEVEL_TERRAIN
	defer level_terrain_clear(&terrain, context.allocator)
	testing.expect(t, level_terrain_reserve(&terrain, 16, 1.0, 8.0, {0, 0, 0}), "reserve")

	for i in 1 ..= 10 {
		command := test_brush_command(.Lower, {8, 0, 8}, 4, 2, 1, u64(i))
		command.max_depth = 3
		terrain_brush_apply(&terrain, command)
	}
	if h, ok := level_terrain_height_at(&terrain, 8, 8); ok {
		testing.expect(t, h >= -3 - 1e-3, "repeated digs clamp at max_depth")
	}
}

@(test)
test_brush_kernel_extended_sculpt_tools :: proc(t: ^testing.T) {
	for i in 0 ..< LEVEL_SCULPT_TOOL_COUNT {
		tool := LEVEL_SCULPT_TOOL(i)
		displacement := tool != .Crease && tool != .Smooth && tool != .Flatten &&
			tool != .Pinch && tool != .Scrape && tool != .Fill
		testing.expect(t, terrain_brush_is_displacement(tool) == displacement, "tool class")
	}

	flat_tools := [7]LEVEL_SCULPT_TOOL{.DrawSharp, .Clay, .ClayStrips, .Layer, .Inflate, .Stamp, .Squash}
	for tool in flat_tools {
		terrain: LEVEL_TERRAIN
		defer level_terrain_clear(&terrain, context.allocator)
		testing.expect(t, level_terrain_reserve(&terrain, 24, 1.0, 8.0, {0, 0, 0}), "reserve")
		result := terrain_brush_apply(&terrain, test_brush_command(tool, {12, 0, 12}, 8, 1, 0, 1))
		testing.expect(t, result.changed > 0, "displacement tool writes")
	}

	// DrawSharp concentrates the edit at the centre; Scrape removes bumps and Fill
	// lifts hollows toward their neighbour average.
	terrain: LEVEL_TERRAIN
	defer level_terrain_clear(&terrain, context.allocator)
	testing.expect(t, level_terrain_reserve(&terrain, 24, 1.0, 8.0, {0, 0, 0}), "reserve")
	terrain_brush_apply(&terrain, test_brush_command(.DrawSharp, {12, 0, 12}, 8, 1, 0, 1))
	center, center_ok := level_terrain_height_at(&terrain, 12, 12)
	edge, edge_ok := level_terrain_height_at(&terrain, 16, 12)
	testing.expect(t, center_ok && edge_ok, "samples inside")
	testing.expect(t, center > edge && edge >= 0, "DrawSharp peaks at the centre")

	bump: LEVEL_TERRAIN
	defer level_terrain_clear(&bump, context.allocator)
	testing.expect(t, level_terrain_reserve(&bump, 24, 1.0, 8.0, {0, 0, 0}), "reserve bump")
	terrain_brush_apply(&bump, test_brush_command(.Raise, {12, 0, 12}, 10, 2, 0, 1))
	before, ok_before := level_terrain_height_at(&bump, 12, 12)
	terrain_brush_apply(&bump, test_brush_command(.Scrape, {12, 0, 12}, 10, 1, 0, 2))
	after, ok_after := level_terrain_height_at(&bump, 12, 12)
	testing.expect(t, ok_before && ok_after && after < before, "Scrape lowers a bump")

	hollow: LEVEL_TERRAIN
	defer level_terrain_clear(&hollow, context.allocator)
	testing.expect(t, level_terrain_reserve(&hollow, 24, 1.0, 8.0, {0, 0, 0}), "reserve hollow")
	terrain_brush_apply(&hollow, test_brush_command(.Lower, {12, 0, 12}, 10, 2, 0, 1))
	low_before, low_before_ok := level_terrain_height_at(&hollow, 12, 12)
	terrain_brush_apply(&hollow, test_brush_command(.Fill, {12, 0, 12}, 10, 1, 0, 2))
	low_after, low_after_ok := level_terrain_height_at(&hollow, 12, 12)
	testing.expect(t, low_before_ok && low_after_ok && low_after > low_before, "Fill raises a hollow")
}

@(test)
test_brush_delta_checkpoint_roundtrip :: proc(t: ^testing.T) {
	dir, dir_err := os.temp_directory(context.allocator)
	if dir_err != nil do testing.fail_now(t, "no temp directory")
	defer delete(dir, context.allocator)
	path, join_err := filepath.join({dir, "bf_editor_level_delta_test.delta"}, context.allocator)
	if join_err != nil do testing.fail_now(t, "could not build a temp path")
	defer {
		delete(path, context.allocator)
		_ = os.remove(path)
	}

	terrain: LEVEL_TERRAIN
	defer level_terrain_clear(&terrain, context.allocator)
	testing.expect(t, level_terrain_reserve(&terrain, 96, 1.0, 12.0, {0, 0, 0}), "reserve")

	terrain_brush_apply(&terrain, test_brush_command(.Raise, {20, 0, 30}, 12, 2.5, 0.5, 1))
	terrain_brush_apply(&terrain, test_brush_command(.Lower, {70, 0, 70}, 9, 1.25, 0.5, 2))

	saved := make([]f32, len(terrain.deltas), context.temp_allocator)
	copy(saved, terrain.deltas)
	sequence := terrain.brush_sequence
	testing.expect(t, level_terrain_delta_save(&terrain, path), "save")

	// Wipe the delta layer, then restore it from the checkpoint.
	for &d in terrain.deltas do d = 0
	level_terrain_rebuild_heights(&terrain)
	testing.expect(t, level_terrain_delta_load(&terrain, path, context.allocator), "load")
	testing.expect_value(t, terrain.brush_sequence, sequence)

	worst: f32
	for d, i in terrain.deltas {
		worst = max(worst, abs(d - saved[i]))
	}
	// Per-page i16 quantization over a small delta range stays well under 1 mm.
	testing.expect(t, worst < 1e-3, "checkpoint restores heights within budget")

	for i in 0 ..< len(terrain.deltas) {
		expect_h := terrain.base[i] + terrain.deltas[i]
		if abs(terrain.heights[i] - expect_h) > 1e-6 {
			testing.fail_now(t, "base + delta invariant after load")
		}
	}
}

@(test)
test_brush_noise_is_smooth_and_seeded :: proc(t: ^testing.T) {
	same_a := terrain_brush_noise(3.5, 7.25, 42, 1, 3)
	same_b := terrain_brush_noise(3.5, 7.25, 42, 1, 3)
	testing.expect_value(t, same_a, same_b)
	testing.expect(t, abs(terrain_brush_noise(3.5, 7.25, 43, 1, 3) - same_a) > 1e-6, "seed changes noise")
	values := [2]f32 {
		terrain_brush_noise(0, 0, 1, 1, 1),
		terrain_brush_noise(10.5, -4.25, 7, 0.5, 4),
	}
	for v in values {
		testing.expect(t, v >= -1.0001 && v <= 1.0001, "noise stays in [-1, 1]")
	}
}
