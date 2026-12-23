// Per-pane viewport routing and extension icon provider tests. The mock
// extension point exercises pane lookup, pane view-projection and pane rects
// without a host window.
package BF_Editor_Level

import "core:sync"
import "core:testing"
import CoreEditor "../../Core/Editor"
import mth "../../Core/BF_Math"

@(private)
VIEWPORT_PANE_TEST_STATE :: struct {
	count:    int,
	rects:    [2][4]f32,
	vps:      [2][16]f32,
	positions: [2][3]f32,
}

@(private)
viewport_test_count :: proc "c" (instance: rawptr) -> u32 {
	state := cast(^VIEWPORT_PANE_TEST_STATE)instance
	return state == nil ? 0 : u32(state.count)
}

@(private)
viewport_test_info :: proc "c" (
	instance: rawptr,
	index: u32,
	out: ^CoreEditor.Editor_Viewport_Info,
) -> bool {
	state := cast(^VIEWPORT_PANE_TEST_STATE)instance
	if state == nil || out == nil || int(index) >= state.count do return false
	out^ = CoreEditor.Editor_Viewport_Info {
		rect    = state.rects[index],
		visible = true,
		focused = index == 0,
	}
	return true
}

@(private)
viewport_test_view_proj :: proc "c" (
	instance: rawptr,
	index: u32,
	out_view_proj: ^[16]f32,
	out_position: ^[3]f32,
) -> bool {
	state := cast(^VIEWPORT_PANE_TEST_STATE)instance
	if state == nil || int(index) >= state.count do return false
	if out_view_proj != nil do out_view_proj^ = state.vps[index]
	if out_position != nil do out_position^ = state.positions[index]
	return true
}

@(test)
test_viewport_pane_routing_uses_pane_info_and_view_proj :: proc(t: ^testing.T) {
	state := VIEWPORT_PANE_TEST_STATE {
		count = 2,
		rects = {
			{0, 0, 100, 100},
			{100, 0, 100, 100},
		},
		vps = {
			mth.MAT4_IDENTITY,
			mth.MAT4_IDENTITY,
		},
	}
	state.vps[1][0] = 2
	state.positions[1] = {3, 4, 5}

	old_ep := EXT.ep
	defer EXT.ep = old_ep
	EXT.ep = &CoreEditor.Editor_Extension_Point {
		instance          = rawptr(&state),
		api_version       = 28,
		viewport_count    = viewport_test_count,
		viewport_info     = viewport_test_info,
		viewport_view_proj = viewport_test_view_proj,
	}

	testing.expect_value(t, level_viewport_pane_at(25, 25), 0)
	testing.expect_value(t, level_viewport_pane_at(150, 50), 1)
	testing.expect_value(t, level_viewport_pane_at(250, 50), -1)

	rect, pane, ok := level_viewport_rect_for_point(150, 50)
	testing.expect(t, ok, "pane 1 has a rect")
	testing.expect_value(t, pane, 1)
	testing.expect_value(t, rect, [4]f32{100, 0, 100, 100})

	vp, position, vp_ok := level_viewport_view_proj(1)
	testing.expect(t, vp_ok, "pane 1 has a view-projection")
	testing.expect_value(t, vp[0], f32(2))
	testing.expect_value(t, position, [3]f32{3, 4, 5})

	vp0, _, vp0_ok := level_viewport_view_proj(0)
	testing.expect(t, vp0_ok, "pane 0 has a view-projection")
	testing.expect_value(t, vp0[0], f32(1))

	// The ray unprojects through the selected pane's matrix, not the focused one.
	origin_a, _, ray_a := level_viewport_pointer_ray(125, 50, state.rects[1], 0)
	origin_b, _, ray_b := level_viewport_pointer_ray(125, 50, state.rects[1], 1)
	testing.expect(t, ray_a && ray_b, "both panes produce rays")
	testing.expect(t, abs(origin_a[0] - origin_b[0]) > 1e-3, "pane matrices change the ray")
}

@(test)
test_viewport_placement_uses_focused_pane_center :: proc(t: ^testing.T) {
	state := VIEWPORT_PANE_TEST_STATE {
		count = 1,
		rects = {{0, 0, 800, 600}, {}},
		vps   = {mth.MAT4_IDENTITY, {}},
	}
	state.positions[0] = {1, 2, 3}

	old_ep := EXT.ep
	defer EXT.ep = old_ep
	EXT.ep = &CoreEditor.Editor_Extension_Point {
		instance           = rawptr(&state),
		api_version        = 28,
		viewport_count     = viewport_test_count,
		viewport_info      = viewport_test_info,
		viewport_view_proj = viewport_test_view_proj,
	}

	position := level_viewport_placement_position(6)
	testing.expect(t, abs(position[0] - 1) < 1e-4, "x at camera plane")
	testing.expect(t, abs(position[1] - 2) < 1e-4, "y at camera plane")
	testing.expect(t, abs(position[2] - 9) < 1e-4, "z six metres in front of the camera")
}

@(private)
viewport_test_find_icon :: proc(
	entries: []CoreEditor.Editor_Icon_Entry,
	kind: u8,
) -> (index: int) {
	for entry, i in entries {
		if entry.kind == kind do return i
	}
	return -1
}

@(test)
test_viewport_icon_provider_and_click_route_authoring_objects :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)
	defer {
		level_spline_clear(&LEVEL_DOC_VALUE.splines, context.allocator)
		level_pcg_generators_clear(&LEVEL_DOC_VALUE.generators, context.allocator)
	}

	testing.expect(t, level_spline_add_default_entry() >= 0, "add spline")
	spline_id := LEVEL_DOC_VALUE.splines[0].id
	generator_index := level_pcg_generator_add_default(
		&LEVEL_DOC_VALUE.generators, context.allocator,
	)
	testing.expect(t, generator_index >= 0, "add generator")
	generator_id := LEVEL_DOC_VALUE.generators[generator_index].id

	entries: [8]CoreEditor.Editor_Icon_Entry
	count := level_icon_provider(nil, 0, &entries[0], u32(len(entries)))
	testing.expect_value(t, count, u32(2))

	spline_index := viewport_test_find_icon(entries[:int(count)], LEVEL_ICON_KIND_SPLINE)
	generator_index_entry := viewport_test_find_icon(entries[:int(count)], LEVEL_ICON_KIND_GENERATOR)
	testing.expect(t, spline_index >= 0, "spline icon emitted")
	testing.expect(t, generator_index_entry >= 0, "generator icon emitted")
	if spline_index >= 0 {
		entry := entries[spline_index]
		testing.expect_value(t, entry.glyph, u8('S'))
		testing.expect_value(t, entry.id, spline_id)
		testing.expect(t, entry.selected, "the newly added spline is selected")
		testing.expect(t, entry.label.len > 0, "spline icon has a label")
	}
	if generator_index_entry >= 0 {
		entry := entries[generator_index_entry]
		testing.expect_value(t, entry.glyph, u8('G'))
		testing.expect_value(t, entry.id, generator_id)
		testing.expect(t, !entry.selected, "the generator starts unselected")
		testing.expect(t, entry.label.len > 0, "generator icon has a label")
	}

	testing.expect(t, level_icon_click(nil, LEVEL_ICON_KIND_GENERATOR, generator_id, false, false))
	testing.expect(t, level_pcg_selection_has(generator_id), "click selects the generator")
	testing.expect(
		t, LEVEL.selected_spline_id == CoreEditor.LEVEL_OBJECT_ID_INVALID,
		"selecting a generator clears the spline selection",
	)

	count = level_icon_provider(nil, 0, &entries[0], u32(len(entries)))
	generator_index_entry = viewport_test_find_icon(entries[:int(count)], LEVEL_ICON_KIND_GENERATOR)
	testing.expect(t, generator_index_entry >= 0)
	if generator_index_entry >= 0 {
		testing.expect(t, entries[generator_index_entry].selected, "clicked icon reports selected")
	}
}
