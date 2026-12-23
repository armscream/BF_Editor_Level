// Undo/redo for authoring edits. The extension publishes commands through the
// editor's external-command bridge; these tests install a fake bridge so apply,
// revert and drop run without the BF_Editor module.
package BF_Editor_Level

import "base:runtime"
import "core:math"
import "core:mem"
import "core:sync"
import "core:testing"

import Core "../../Core"

import CoreEditor "../../Core/Editor"
@(private)
TEST_UNDO_STACK: [dynamic]CoreEditor.Editor_External_Command

@(private)
test_undo_push :: proc "c" (instance: rawptr, command: ^CoreEditor.Editor_External_Command) -> bool {
	context = runtime.default_context()
	context.allocator = EXT.allocator
	_ = instance
	append(&TEST_UNDO_STACK, command^)
	return true
}

@(private)
test_undo_drop :: proc "c" (instance: rawptr, owner: rawptr) {
	context = runtime.default_context()
	context.allocator = EXT.allocator
	_ = instance
	kept: [dynamic]CoreEditor.Editor_External_Command
	for command in TEST_UNDO_STACK {
		if command.owner == owner {
			if command.drop != nil do command.drop(command.user)
		} else {
			append(&kept, command)
		}
	}
	delete(TEST_UNDO_STACK)
	TEST_UNDO_STACK = kept
}

@(private)
TEST_UNDO_EP := CoreEditor.Editor_Extension_Point {
	api_version            = 11,
	push_external_command  = test_undo_push,
	drop_external_commands = test_undo_drop,
}

@(private)
test_undo_setup :: proc() -> (old_ep: ^CoreEditor.Editor_Extension_Point, old_alloc: mem.Allocator) {
	old_ep = EXT.ep
	old_alloc = EXT.allocator
	EXT.allocator = context.allocator
	EXT.ep = &TEST_UNDO_EP
	LEVEL_DOC_VALUE = {}
	LEVEL_DOC_VALUE.open = true
	return
}

@(private)
test_undo_teardown :: proc(old_ep: ^CoreEditor.Editor_Extension_Point, old_alloc: mem.Allocator) {
	level_undo_drop_all()
	for command in TEST_UNDO_STACK {
		if command.drop != nil do command.drop(command.user)
	}
	delete(TEST_UNDO_STACK)
	TEST_UNDO_STACK = nil
	LEVEL.sculpt_undo_before = nil
	LEVEL.splat_undo_before = nil
	level_brush_gizmo_release()
	level_brush_handle_release()
	level_spline_gizmo_release()
	level_pcg_gizmo_release()
	level_spline_selection_clear()
	level_pcg_selection_clear()
	delete(LEVEL.brush_gizmo_start_states)
	delete(LEVEL.selected_brush_ids)
	delete(LEVEL.selected_generator_ids)
	LEVEL.selected_generator_ids = nil
	delete(LEVEL.pcg_gizmo_start_generators)
	LEVEL.pcg_gizmo_start_generators = nil
	delete(LEVEL.selected_spline_points)
	delete(LEVEL.spline_gizmo_point_indices)
	LEVEL.brush_gizmo_start_states = nil
	LEVEL.selected_brush_ids = nil
	LEVEL.selected_spline_points = nil
	LEVEL.spline_gizmo_point_indices = nil
	level_brush_elements_free()
	LEVEL.brush_elem_brush_id = CoreEditor.LEVEL_OBJECT_ID_INVALID
	level_doc_reset_layers()
	LEVEL_DOC_VALUE = {}
	LEVEL_AUTHORING_REVISION = 0
	LEVEL_NEXT_OBJECT_ID = 0
	EXT.ep = old_ep
	EXT.allocator = old_alloc
}

@(test)
test_level_undo_terrain_stroke :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)

	terrain := &LEVEL_DOC_VALUE.terrain
	testing.expect(t, level_terrain_reserve(terrain, 4, 1.0, 8.0, {0, 0, 0}))

	level_undo_begin_terrain_stroke()
	testing.expect(t, level_terrain_set(terrain, 0, 0, 5))
	level_undo_end_terrain_stroke()
	testing.expect_value(t, len(TEST_UNDO_STACK), 1)
	if len(TEST_UNDO_STACK) != 1 do return

	command := TEST_UNDO_STACK[0]
	testing.expect(t, command.revert(command.user), "revert the stroke")
	testing.expect_value(t, terrain.heights[0], f32(0))
	testing.expect(t, command.apply(command.user), "redo the stroke")
	testing.expect_value(t, terrain.heights[0], f32(5))
}

@(test)
test_level_undo_terrain_region_lifecycle_and_resize :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)

	terrain := &LEVEL_DOC_VALUE.terrain
	testing.expect(t, level_terrain_reserve(terrain, 4, 1.0, 8.0, {0, 0, 0}))
	testing.expect(t, level_terrain_set(terrain, 0, 0, 7))

	// Duplicate region: undo restores the original active region and redo the copy.
	before, captured := level_undo_capture_terrain_state()
	testing.expect(t, captured)
	new_id := level_terrain_region_duplicate(0, context.allocator)
	testing.expect(t, new_id != 0)
	testing.expect(t, level_undo_push_terrain_state(before, "Duplicate terrain region"))
	testing.expect_value(t, len(TEST_UNDO_STACK), 1)
	if len(TEST_UNDO_STACK) != 1 do return
	command := TEST_UNDO_STACK[0]
	testing.expect(t, command.revert(command.user), "revert duplicate")
	testing.expect_value(t, level_terrain_region_count(), 1)
	testing.expect_value(t, level_terrain_active().region_id, u64(0))
	testing.expectf(t, abs(level_terrain_active().heights[0] - 7) < 1e-4, "restored height")
	testing.expect(t, command.apply(command.user), "redo duplicate")
	testing.expect_value(t, level_terrain_region_count(), 2)
	testing.expect_value(t, level_terrain_active().region_id, new_id)

	// Resize region: undo restores cells/height_scale/origin and redo reapplies.
	before, captured = level_undo_capture_terrain_state()
	testing.expect(t, captured)
	testing.expect(t, level_terrain_region_resize(0, 8, 1.0, 12.0, context.allocator))
	testing.expect(t, level_undo_push_terrain_state(before, "Resize terrain region"))
	testing.expect_value(t, len(TEST_UNDO_STACK), 2)
	if len(TEST_UNDO_STACK) != 2 do return
	command = TEST_UNDO_STACK[1]
	testing.expect(t, command.revert(command.user), "revert resize")
	testing.expect_value(t, level_terrain_active().cells, u32(4))
	testing.expect_value(t, level_terrain_active().height_scale, f32(8))
	testing.expectf(t, abs(level_terrain_active().origin.x - 5) < 1e-4, "restored origin %v", level_terrain_active().origin.x)
	testing.expect(t, command.apply(command.user), "redo resize")
	testing.expect_value(t, level_terrain_active().cells, u32(8))
	testing.expect_value(t, level_terrain_active().height_scale, f32(12))

	// Delete active region: undo brings it back, redo promotes the other region.
	before, captured = level_undo_capture_terrain_state()
	testing.expect(t, captured)
	testing.expect(t, level_terrain_delete_active(context.allocator))
	testing.expect(t, level_undo_push_terrain_state(before, "Delete terrain"))
	testing.expect_value(t, len(TEST_UNDO_STACK), 3)
	if len(TEST_UNDO_STACK) != 3 do return
	command = TEST_UNDO_STACK[2]
	testing.expect(t, command.revert(command.user), "revert delete")
	testing.expect_value(t, level_terrain_region_count(), 2)
	testing.expect_value(t, level_terrain_active().region_id, new_id)
	testing.expect_value(t, level_terrain_active().cells, u32(8))
	testing.expect(t, command.apply(command.user), "redo delete")
	testing.expect_value(t, level_terrain_region_count(), 1)
	testing.expect_value(t, level_terrain_active().region_id, u64(0))

	// Add region: undo and redo keep the region list consistent.
	before, captured = level_undo_capture_terrain_state()
	testing.expect(t, captured)
	added_id := level_terrain_region_add(context.allocator)
	testing.expect(t, added_id != 0)
	testing.expect(t, level_undo_push_terrain_state(before, "Add terrain region"))
	testing.expect_value(t, len(TEST_UNDO_STACK), 4)
	if len(TEST_UNDO_STACK) != 4 do return
	command = TEST_UNDO_STACK[3]
	testing.expect(t, command.revert(command.user), "revert add")
	testing.expect_value(t, level_terrain_region_count(), 1)
	testing.expect(t, command.apply(command.user), "redo add")
	testing.expect_value(t, level_terrain_region_count(), 2)
	testing.expect_value(t, level_terrain_active().region_id, added_id)
}

@(test)
test_level_undo_splat_stroke :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)

	terrain := &LEVEL_DOC_VALUE.terrain
	testing.expect(t, level_terrain_reserve(terrain, 4, 1.0, 8.0, {0, 0, 0}))
	testing.expect(t, terrain.splat.texels != nil, "reserve allocates a splat")
	testing.expect(t, level_splat_fill(&terrain.splat, 0))

	level_undo_begin_splat_stroke()
	testing.expect(t, level_splat_fill(&terrain.splat, 2))
	level_undo_end_splat_stroke()
	testing.expect_value(t, len(TEST_UNDO_STACK), 1)
	if len(TEST_UNDO_STACK) != 1 do return

	command := TEST_UNDO_STACK[0]
	testing.expect(t, command.revert(command.user), "revert the paint stroke")
	testing.expect_value(t, terrain.splat.texels[0], u8(0))
	testing.expect_value(t, terrain.splat.texels[2], u8(0))
	testing.expect(t, command.apply(command.user), "redo the paint stroke")
	testing.expect_value(t, terrain.splat.texels[0], u8(2))
}

@(test)
test_level_undo_brush_add :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)

	index := level_brush_add_primitive(
		&LEVEL_DOC_VALUE.surface, .Box, {1, 2, 3},
		quaternion(w = 1, x = 0, y = 0, z = 0), {2, 4, 6}, 7, context.allocator,
	)
	testing.expect_value(t, index, 0)
	testing.expect(t, level_undo_push_brush_add(index))
	testing.expect_value(t, len(TEST_UNDO_STACK), 1)
	if len(TEST_UNDO_STACK) != 1 do return

	command := TEST_UNDO_STACK[0]
	testing.expect(t, command.revert(command.user), "revert the brush")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.surface.brushes), 0)
	testing.expect(t, command.apply(command.user), "redo the brush")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.surface.brushes), 1)
	if len(LEVEL_DOC_VALUE.surface.brushes) == 1 {
		testing.expect_value(t, LEVEL_DOC_VALUE.surface.brushes[0].param, u32(7))
	}
}

@(test)
test_level_brush_transform_and_state :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)

	planes := [6]LEVEL_PLANE {
		{normal = {1, 0, 0}, distance = 1},
		{normal = {-1, 0, 0}, distance = 1},
		{normal = {0, 1, 0}, distance = 1},
		{normal = {0, -1, 0}, distance = 1},
		{normal = {0, 0, 1}, distance = 1},
		{normal = {0, 0, -1}, distance = 1},
	}
	surface := &LEVEL_DOC_VALUE.surface
	index := level_brush_add_convex(
		surface, {2, 0, 0}, quaternion(w = 1, x = 0, y = 0, z = 0), planes[:], "", context.allocator,
	)
	if index < 0 do return
	brush := &surface.brushes[index]
	brush.size = {2, 4, 6}
	before := level_brush_state_capture(brush, context.allocator)
	defer level_brush_state_free(&before, context.allocator)

	level_brush_transform_apply(
		brush, before, {0, 0, 0}, {1, 2, 3}, quaternion(w = 1, x = 0, y = 0, z = 0),
		{2, 2, 2}, context.allocator,
	)
	for axis in 0 ..< 3 {
		want_pos := [3]f32{5, 2, 3}
		want_size := [3]f32{4, 8, 12}
		testing.expectf(
			t, abs(brush.position[axis] - want_pos[axis]) < 1e-4,
			"pos[%d] %v != %v", axis, brush.position[axis], want_pos[axis],
		)
		testing.expectf(
			t, abs(brush.size[axis] - want_size[axis]) < 1e-4,
			"size[%d] %v != %v", axis, brush.size[axis], want_size[axis],
		)
	}
	testing.expect_value(t, len(brush.planes), 6)
	if len(brush.planes) == 6 {
		testing.expect(t, abs(brush.planes[0].distance - 2) < 1e-4, "plane distance scaled")
	}

	after := level_brush_state_capture(brush, context.allocator)
	defer level_brush_state_free(&after, context.allocator)
	testing.expect(t, !level_brush_state_equal(before, after), "transform changes state")
	level_brush_state_apply(brush, before, context.allocator)
	restored := level_brush_state_capture(brush, context.allocator)
	defer level_brush_state_free(&restored, context.allocator)
	testing.expect(t, level_brush_state_equal(before, restored), "apply restores state")

	// A 90 degree world-Y rotation moves the offset to -Z and rotates the brush.
	half := f32(math.PI * 0.25)
	rot := quaternion(w = math.cos(half), x = 0, y = math.sin(half), z = 0)
	level_brush_transform_apply(brush, before, {0, 0, 0}, {0, 0, 0}, rot, {1, 1, 1}, context.allocator)
	testing.expect(t, abs(brush.position.x) < 1e-4 && abs(brush.position.z + 2) < 1e-4, "rotated around pivot")
}

@(test)
test_level_undo_brush_group :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)

	surface := &LEVEL_DOC_VALUE.surface
	_ = level_brush_add_primitive(
		surface, .Box, {0, 0, 0}, quaternion(w = 1, x = 0, y = 0, z = 0), {2, 2, 2}, 0, context.allocator,
	)
	_ = level_brush_add_primitive(
		surface, .Box, {4, 0, 0}, quaternion(w = 1, x = 0, y = 0, z = 0), {2, 2, 2}, 0, context.allocator,
	)
	before := make([]LEVEL_BRUSH_STATE, len(surface.brushes), context.allocator)
	for &brush, i in surface.brushes {
		before[i] = level_brush_state_capture(&brush, context.allocator)
	}
	for &brush in surface.brushes {
		start := level_brush_state_capture(&brush, context.allocator)
		level_brush_transform_apply(
			&brush, start, {2, 0, 0}, {0, 1, 0}, quaternion(w = 1, x = 0, y = 0, z = 0),
			{1, 1, 1}, context.allocator,
		)
		level_brush_state_free(&start, context.allocator)
	}
	after := make([]LEVEL_BRUSH_STATE, len(surface.brushes), context.allocator)
	for &brush, i in surface.brushes {
		after[i] = level_brush_state_capture(&brush, context.allocator)
	}
	testing.expect(t, level_undo_push_brush_group(before, after))
	testing.expect_value(t, len(TEST_UNDO_STACK), 1)
	if len(TEST_UNDO_STACK) != 1 do return

	command := TEST_UNDO_STACK[0]
	testing.expect(t, command.revert(command.user), "revert group transform")
	testing.expect_value(t, surface.brushes[0].position.y, f32(0))
	testing.expect_value(t, surface.brushes[1].position.y, f32(0))
	testing.expect(t, command.apply(command.user), "redo group transform")
	testing.expect_value(t, surface.brushes[0].position.y, f32(1))
	testing.expect_value(t, surface.brushes[1].position.y, f32(1))
}

@(test)
test_level_undo_brush_union :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)

	surface := &LEVEL_DOC_VALUE.surface
	_ = level_brush_add_primitive(
		surface, .Box, {0, 0, 0}, quaternion(w = 1, x = 0, y = 0, z = 0), {4, 4, 4}, 0, context.allocator,
	)
	_ = level_brush_add_primitive(
		surface, .Box, {2, 0, 0}, quaternion(w = 1, x = 0, y = 0, z = 0), {4, 4, 4}, 0, context.allocator,
	)
	id0 := surface.brushes[0].id
	id1 := surface.brushes[1].id
	level_brush_selection_clear()
	_ = level_brush_selection_add(id0)
	_ = level_brush_selection_add(id1)

	produced, consumed, ok := level_brush_union_selected()
	testing.expect(t, ok, "union selected succeeds")
	testing.expect_value(t, produced, 2)
	testing.expect_value(t, consumed, 2)
	testing.expect_value(t, len(surface.brushes), 2)
	if !ok || len(TEST_UNDO_STACK) != 1 do return

	command := TEST_UNDO_STACK[0]
	testing.expect(t, command.revert(command.user), "revert union")
	testing.expect_value(t, len(surface.brushes), 2)
	testing.expect_value(t, surface.brushes[0].id, id0)
	testing.expect_value(t, surface.brushes[1].id, id1)
	testing.expect(t, command.apply(command.user), "redo union")
	testing.expect_value(t, len(surface.brushes), 2)
}

@(test)
test_level_undo_brush_intersect :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)

	surface := &LEVEL_DOC_VALUE.surface
	_ = level_brush_add_primitive(
		surface, .Box, {0, 0, 0}, quaternion(w = 1, x = 0, y = 0, z = 0), {4, 4, 4}, 0, context.allocator,
	)
	_ = level_brush_add_primitive(
		surface, .Box, {2, 0, 0}, quaternion(w = 1, x = 0, y = 0, z = 0), {4, 4, 4}, 0, context.allocator,
	)
	id0 := surface.brushes[0].id
	id1 := surface.brushes[1].id
	level_brush_selection_clear()
	_ = level_brush_selection_add(id0)
	_ = level_brush_selection_add(id1)

	diagnostic, ok := level_brush_intersect_selected()
	testing.expect(t, ok, "intersect selected succeeds")
	testing.expect_value(t, diagnostic, BRUSH_CSG_DIAGNOSTIC.None)
	testing.expect_value(t, len(surface.brushes), 1)
	if !ok || len(TEST_UNDO_STACK) != 1 do return

	command := TEST_UNDO_STACK[0]
	testing.expect(t, command.revert(command.user), "revert intersect")
	testing.expect_value(t, len(surface.brushes), 2)
	testing.expect_value(t, surface.brushes[0].id, id0)
	testing.expect_value(t, surface.brushes[1].id, id1)
	testing.expect(t, command.apply(command.user), "redo intersect")
	testing.expect_value(t, len(surface.brushes), 1)
}

@(test)
test_level_undo_brush_remove_many :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)

	surface := &LEVEL_DOC_VALUE.surface
	for i in 0 ..< 3 {
		_ = level_brush_add_primitive(
			surface, .Box, {f32(i) * 4, 0, 0}, quaternion(w = 1, x = 0, y = 0, z = 0), {2, 2, 2}, 0,
			context.allocator,
		)
	}
	keep_id := surface.brushes[1].id
	entries := make([]LEVEL_UNDO_BRUSH_ENTRY, 2, context.allocator)
	entries[0] = LEVEL_UNDO_BRUSH_ENTRY{index = 0, brush = level_brush_clone(&surface.brushes[0], context.allocator)}
	entries[1] = LEVEL_UNDO_BRUSH_ENTRY{index = 2, brush = level_brush_clone(&surface.brushes[2], context.allocator)}
	testing.expect(t, level_undo_push_brush_remove_many(entries))
	_ = level_brush_remove(surface, 2, context.allocator)
	_ = level_brush_remove(surface, 0, context.allocator)
	testing.expect_value(t, len(surface.brushes), 1)
	testing.expect_value(t, surface.brushes[0].id, keep_id)
	if len(TEST_UNDO_STACK) != 1 do return

	command := TEST_UNDO_STACK[0]
	testing.expect(t, command.revert(command.user), "restore deleted brushes")
	testing.expect_value(t, len(surface.brushes), 3)
	testing.expect_value(t, surface.brushes[1].id, keep_id)
	testing.expect(t, command.apply(command.user), "re-delete brushes")
	testing.expect_value(t, len(surface.brushes), 1)
}

@(test)
test_level_brush_selection_helpers :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)

	surface := &LEVEL_DOC_VALUE.surface
	_ = level_brush_add_primitive(
		surface, .Box, {0, 0, 0}, quaternion(w = 1, x = 0, y = 0, z = 0), {2, 2, 2}, 0, context.allocator,
	)
	_ = level_brush_add_primitive(
		surface, .Box, {4, 0, 0}, quaternion(w = 1, x = 0, y = 0, z = 0), {2, 2, 2}, 0, context.allocator,
	)
	id0 := surface.brushes[0].id
	id1 := surface.brushes[1].id

	level_brush_selection_set(id0)
	testing.expect_value(t, len(LEVEL.selected_brush_ids), 1)
	testing.expect(t, level_brush_selection_add(id1))
	testing.expect_value(t, len(LEVEL.selected_brush_ids), 2)
	testing.expect_value(t, LEVEL.selected_brush_id, id1)
	testing.expect(t, level_brush_selection_has(id0) && level_brush_selection_has(id1))

	_ = level_brush_selection_toggle(id0)
	testing.expect_value(t, len(LEVEL.selected_brush_ids), 1)
	testing.expect(t, !level_brush_selection_has(id0))
	testing.expect_value(t, LEVEL.selected_brush_id, id1)

	level_brush_selection_clear()
	testing.expect_value(t, len(LEVEL.selected_brush_ids), 0)
	testing.expect_value(t, LEVEL.selected_brush_id, CoreEditor.LEVEL_OBJECT_ID_INVALID)
}

@(test)
test_level_undo_brush_property_edit :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)

	surface := &LEVEL_DOC_VALUE.surface
	index := level_brush_add_primitive(
		surface, .Cylinder, {1, 2, 3}, quaternion(w = 1, x = 0, y = 0, z = 0), {2, 4, 2}, 12,
		context.allocator,
	)
	if index < 0 do return
	brush := &surface.brushes[index]
	level_string_own(&brush.texture, "brick", context.allocator)
	before := level_brush_state_capture(brush, context.allocator)

	brush.position = {5, 6, 7}
	brush.rotation = quaternion(w = 0.5, x = 0, y = 0.5, z = 0)
	brush.size = {3, 4, 5}
	brush.param = 24
	level_string_own(&brush.texture, "metal", context.allocator)
	after := level_brush_state_capture(brush, context.allocator)
	testing.expect(t, !level_brush_state_equal(before, after), "property edit changes state")

	before_slice := make([]LEVEL_BRUSH_STATE, 1, context.allocator)
	after_slice := make([]LEVEL_BRUSH_STATE, 1, context.allocator)
	before_slice[0] = before
	after_slice[0] = after
	testing.expect(t, level_undo_push_brush_group(before_slice, after_slice, "Edit brush"))
	testing.expect_value(t, len(TEST_UNDO_STACK), 1)
	if len(TEST_UNDO_STACK) != 1 do return

	command := TEST_UNDO_STACK[0]
	testing.expect(t, command.revert(command.user), "revert property edit")
	restored := &LEVEL_DOC_VALUE.surface.brushes[index]
	for axis in 0 ..< 3 {
		want_pos := [3]f32{1, 2, 3}
		want_size := [3]f32{2, 4, 2}
		testing.expectf(t, abs(restored.position[axis] - want_pos[axis]) < 1e-4, "pos[%d]", axis)
		testing.expectf(t, abs(restored.size[axis] - want_size[axis]) < 1e-4, "size[%d]", axis)
	}
	testing.expect_value(t, restored.param, u32(12))
	testing.expect_value(t, restored.texture, "brick")
	testing.expect(t, abs(restored.rotation.w - 1) < 1e-4 && abs(restored.rotation.y) < 1e-4)

	testing.expect(t, command.apply(command.user), "redo property edit")
	redone := &LEVEL_DOC_VALUE.surface.brushes[index]
	testing.expect_value(t, redone.position, [3]f32{5, 6, 7})
	testing.expect_value(t, redone.size, [3]f32{3, 4, 5})
	testing.expect_value(t, redone.param, u32(24))
	testing.expect_value(t, redone.texture, "metal")
}

@(test)
test_level_undo_brush_face_edit :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)

	surface := &LEVEL_DOC_VALUE.surface
	index := level_brush_add_primitive(
		surface, .Box, {0, 0, 0}, quaternion(w = 1, x = 0, y = 0, z = 0), {2, 2, 2}, 0,
		context.allocator,
	)
	if index < 0 do return
	brush := &surface.brushes[index]
	face_id := brush.faces[0].id
	before := level_brush_state_capture(brush, context.allocator)

	face := &brush.faces[0]
	level_string_own(&face.material, "brick", context.allocator)
	face.uv_u = {1, 0, 0}
	face.uv_v = {0, 1, 0}
	face.uv_scale = {2, 3}
	face.uv_offset = {0.5, 0.25}
	face.uv_rotation = 0.5
	face.flags = 4
	after := level_brush_state_capture(brush, context.allocator)
	testing.expect(t, !level_brush_state_equal(before, after), "face edit changes state")

	before_slice := make([]LEVEL_BRUSH_STATE, 1, context.allocator)
	after_slice := make([]LEVEL_BRUSH_STATE, 1, context.allocator)
	before_slice[0] = before
	after_slice[0] = after
	testing.expect(t, level_undo_push_brush_group(before_slice, after_slice, "Edit brush face"))
	testing.expect_value(t, len(TEST_UNDO_STACK), 1)
	if len(TEST_UNDO_STACK) != 1 do return

	command := TEST_UNDO_STACK[0]
	testing.expect(t, command.revert(command.user), "revert face edit")
	reverted := &LEVEL_DOC_VALUE.surface.brushes[index]
	face_index := level_brush_face_index_by_id(reverted, face_id)
	testing.expect(t, face_index >= 0, "face id survives undo")
	if face_index >= 0 {
		restored := reverted.faces[face_index]
		testing.expect_value(t, restored.material, "")
		testing.expect_value(t, restored.uv_scale, [2]f32{1, 1})
		testing.expect_value(t, restored.flags, u32(0))
	}

	testing.expect(t, command.apply(command.user), "redo face edit")
	redone := &LEVEL_DOC_VALUE.surface.brushes[index]
	face_index = level_brush_face_index_by_id(redone, face_id)
	testing.expect(t, face_index >= 0, "face id survives redo")
	if face_index >= 0 {
		face = &redone.faces[face_index]
		testing.expect_value(t, face.material, "brick")
		testing.expect_value(t, face.uv_scale, [2]f32{2, 3})
		testing.expect_value(t, face.uv_offset, [2]f32{0.5, 0.25})
		testing.expect(t, abs(face.uv_rotation - 0.5) < 1e-5)
		testing.expect_value(t, face.flags, u32(4))
	}
}

@(test)
test_level_undo_brush_duplicate :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)

	surface := &LEVEL_DOC_VALUE.surface
	for i in 0 ..< 2 {
		_ = level_brush_add_primitive(
			surface, .Box, {f32(i) * 4, 0, 0}, quaternion(w = 1, x = 0, y = 0, z = 0),
			{2, 2, 2}, 0, context.allocator,
		)
		level_brush_selection_add(surface.brushes[i].id)
	}
	old_ids := [2]CoreEditor.Level_Object_ID{surface.brushes[0].id, surface.brushes[1].id}
	copies := level_brush_duplicate_selected()
	testing.expect_value(t, copies, 2)
	testing.expect_value(t, len(surface.brushes), 4)
	testing.expect_value(t, len(TEST_UNDO_STACK), 1)
	if len(surface.brushes) == 4 {
		testing.expect(t, surface.brushes[0].id == old_ids[0] && surface.brushes[1].id == old_ids[1])
		testing.expect(t, surface.brushes[2].id != surface.brushes[3].id)
		testing.expect(t, surface.brushes[2].id != old_ids[0] && surface.brushes[2].id != old_ids[1])
		testing.expect(t, abs(surface.brushes[2].position.x - 3) < 1e-4)
		testing.expect(t, abs(surface.brushes[3].position.x - 7) < 1e-4)
		testing.expect(t, level_brush_selection_has(surface.brushes[2].id))
		testing.expect(t, level_brush_selection_has(surface.brushes[3].id))
	}
	if len(TEST_UNDO_STACK) != 1 do return

	command := TEST_UNDO_STACK[0]
	testing.expect(t, command.revert(command.user), "revert duplicate")
	testing.expect_value(t, len(surface.brushes), 2)
	testing.expect(t, command.apply(command.user), "redo duplicate")
	testing.expect_value(t, len(surface.brushes), 4)
}

@(test)
test_level_geometry_add_param :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)

	testing.expect(t, level_geometry_add(1, 8), "add a cylinder with a custom side count")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.surface.brushes), 1)
	if len(LEVEL_DOC_VALUE.surface.brushes) == 1 {
		brush := &LEVEL_DOC_VALUE.surface.brushes[0]
		testing.expect_value(t, brush.kind, LEVEL_BRUSH_KIND.Cylinder)
		testing.expect_value(t, brush.param, u32(8))
	}
}

@(test)
test_level_brush_clip_selection_and_undo :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)

	surface := &LEVEL_DOC_VALUE.surface
	level_brush_add_primitive(
		surface, .Box, {0, 0, 0}, quaternion(w = 1, x = 0, y = 0, z = 0), {2, 2, 2}, 0,
		context.allocator,
	)
	original_id := surface.brushes[0].id
	level_brush_selection_set(original_id)

	replaced, produced, failed := level_brush_clip_selected(0, 0, .Both)
	testing.expect_value(t, replaced, 1)
	testing.expect_value(t, produced, 2)
	testing.expect_value(t, failed, 0)
	testing.expect_value(t, len(surface.brushes), 2)
	if len(surface.brushes) == 2 {
		testing.expect(t, surface.brushes[0].id != original_id)
		testing.expect(t, surface.brushes[1].id != original_id)
		testing.expect(t, surface.brushes[0].id != surface.brushes[1].id)
		centers := [2]f32{surface.brushes[0].position.x, surface.brushes[1].position.x}
		lo := min(centers[0], centers[1])
		hi := max(centers[0], centers[1])
		testing.expect(t, abs(lo + 0.5) < 1e-3, "back half centred at -0.5")
		testing.expect(t, abs(hi - 0.5) < 1e-3, "front half centred at +0.5")
		for &part in surface.brushes {
			topology, err := level_brush_topology(&part, context.allocator)
			testing.expect_value(t, err, BRUSH_TOPOLOGY_ERROR.None)
			testing.expect(t, abs(brush_test_volume(&topology) - 4) < 1e-2, "half volume")
			level_brush_topology_free(&topology)
		}
	}
	testing.expect_value(t, len(TEST_UNDO_STACK), 1)
	if len(TEST_UNDO_STACK) != 1 do return

	command := TEST_UNDO_STACK[0]
	testing.expect(t, command.revert(command.user), "revert clip")
	testing.expect_value(t, len(surface.brushes), 1)
	if len(surface.brushes) == 1 do testing.expect_value(t, surface.brushes[0].id, original_id)
	testing.expect(t, command.apply(command.user), "redo clip")
	testing.expect_value(t, len(surface.brushes), 2)
}

@(test)
test_level_subdivide_in_place_and_undo :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)

	surface := &LEVEL_DOC_VALUE.surface
	level_brush_add_primitive(
		surface, .Box, {0, 0, 0}, quaternion(w = 1, x = 0, y = 0, z = 0), {2, 2, 2}, 0,
		context.allocator,
	)
	original_id := surface.brushes[0].id
	level_brush_selection_set(original_id)

	testing.expect(t, level_geometry_operator_begin(.Subdivide), "start subdivide")
	level_geometry_operator_finish(true)
	testing.expect_value(t, len(surface.brushes), 1)
	if len(surface.brushes) != 1 do return
	mesh := &surface.brushes[0]
	testing.expect_value(t, mesh.id, original_id)
	testing.expect_value(t, mesh.kind, LEVEL_BRUSH_KIND.Mesh)
	testing.expect_value(t, len(mesh.faces), 24)
	topology, err := level_brush_topology(mesh, context.allocator)
	testing.expect_value(t, err, BRUSH_TOPOLOGY_ERROR.None)
	volume_total := brush_test_volume(&topology)
	level_brush_topology_free(&topology)
	testing.expect(t, abs(volume_total - 8) < 1e-2, "subdivide preserves volume")
	testing.expect_value(t, len(TEST_UNDO_STACK), 1)
	if len(TEST_UNDO_STACK) != 1 do return

	command := TEST_UNDO_STACK[0]
	testing.expect(t, command.revert(command.user), "revert subdivide")
	testing.expect_value(t, len(surface.brushes), 1)
	if len(surface.brushes) == 1 {
		testing.expect_value(t, surface.brushes[0].id, original_id)
		testing.expect_value(t, surface.brushes[0].kind, LEVEL_BRUSH_KIND.Box)
	}
	testing.expect(t, command.apply(command.user), "redo subdivide")
	testing.expect_value(t, len(surface.brushes), 1)
	if len(surface.brushes) == 1 {
		testing.expect_value(t, surface.brushes[0].kind, LEVEL_BRUSH_KIND.Mesh)
		testing.expect_value(t, len(surface.brushes[0].faces), 24)
	}
}

@(test)
test_level_loop_cut_in_place_slide_and_undo :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)
	old_mode := LEVEL.brush_select_mode
	defer LEVEL.brush_select_mode = old_mode
	defer level_brush_elements_clear()
	defer if LEVEL_OPERATOR.active do level_geometry_operator_finish(false)

	surface := &LEVEL_DOC_VALUE.surface
	level_brush_add_primitive(
		surface, .Box, {0, 0, 0}, quaternion(w = 1, x = 0, y = 0, z = 0), {2, 2, 2}, 0,
		context.allocator,
	)
	original_id := surface.brushes[0].id
	level_brush_selection_set(original_id)

	topology, err := level_brush_local_topology(&surface.brushes[0], context.temp_allocator)
	defer if err == .None do level_brush_topology_free(&topology)
	testing.expect_value(t, err, BRUSH_TOPOLOGY_ERROR.None)
	vertical_edge := -1
	for edge, edge_index in topology.edges {
		if int(edge[0]) >= len(topology.vertices) || int(edge[1]) >= len(topology.vertices) {
			continue
		}
		a := topology.vertices[edge[0]]
		b := topology.vertices[edge[1]]
		if abs(a.x - b.x) < 1e-4 && abs(a.z - b.z) < 1e-4 && abs(a.y - b.y) > 1 {
			vertical_edge = edge_index
			break
		}
	}
	testing.expect(t, vertical_edge >= 0, "box has a vertical edge")
	if vertical_edge < 0 do return

	LEVEL.brush_select_mode = .Edge
	level_brush_elements_clear()
	LEVEL.brush_elem_brush_id = original_id
	level_brush_elements_add_edge(vertical_edge)

	testing.expect(t, level_geometry_operator_begin(.Loop_Cut), "start loop cut")
	LEVEL_OPERATOR.cuts = 2
	LEVEL_OPERATOR.slide = 0.25
	testing.expect(t, level_operator_apply_current(), "apply slide preview")
	level_geometry_operator_finish(true)

	testing.expect_value(t, len(surface.brushes), 1)
	if len(surface.brushes) != 1 do return
	mesh := &surface.brushes[0]
	testing.expect_value(t, mesh.id, original_id)
	testing.expect_value(t, mesh.kind, LEVEL_BRUSH_KIND.Mesh)
	testing.expect_value(t, len(mesh.faces), 14)
	testing.expect_value(t, len(LEVEL.brush_elem_edges), 8)

	mesh_topology, mesh_err := level_brush_local_topology(mesh, context.temp_allocator)
	defer if mesh_err == .None do level_brush_topology_free(&mesh_topology)
	testing.expect_value(t, mesh_err, BRUSH_TOPOLOGY_ERROR.None)
	testing.expect_value(t, len(mesh_topology.vertices), 16)
	spacing := f32(1.0 / 3.0)
	offset := f32(0.25) * (spacing * f32(0.98))
	found_shift := false
	for sign in ([2]f32{-1, 1}) {
		expected_first := f32(-1) + f32(2) * (spacing + sign * offset)
		expected_second := f32(-1) + f32(2) * (spacing * f32(2) + sign * offset)
		found_first := false
		found_second := false
		for vertex in mesh_topology.vertices {
			if abs(vertex.y - expected_first) < 1e-3 do found_first = true
			if abs(vertex.y - expected_second) < 1e-3 do found_second = true
		}
		if found_first && found_second do found_shift = true
	}
	testing.expect(t, found_shift, "slide offsets both loop cuts")
	testing.expect_value(t, len(TEST_UNDO_STACK), 1)
	if len(TEST_UNDO_STACK) != 1 do return

	command := TEST_UNDO_STACK[0]
	testing.expect(t, command.revert(command.user), "revert loop cut")
	testing.expect_value(t, len(surface.brushes), 1)
	if len(surface.brushes) == 1 {
		testing.expect_value(t, surface.brushes[0].kind, LEVEL_BRUSH_KIND.Box)
		testing.expect_value(t, len(surface.brushes[0].faces), 6)
	}
	testing.expect(t, command.apply(command.user), "redo loop cut")
	testing.expect_value(t, len(surface.brushes), 1)
	if len(surface.brushes) == 1 {
		testing.expect_value(t, surface.brushes[0].kind, LEVEL_BRUSH_KIND.Mesh)
		testing.expect_value(t, len(surface.brushes[0].faces), 14)
	}
}

@(test)
test_level_loop_cut_on_open_quad_strip :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)
	old_mode := LEVEL.brush_select_mode
	defer LEVEL.brush_select_mode = old_mode
	defer level_brush_elements_clear()

	surface := &LEVEL_DOC_VALUE.surface
	level_surface_init(surface, context.allocator)
	vertices := make([][3]f32, 8, context.allocator)
	copy(vertices[:], [][3]f32 {
		{0, 0, 0}, {1, 0, 0}, {1, 1, 0}, {0, 1, 0},
		{1, 0, 0}, {2, 0, 0}, {2, 1, 0}, {1, 1, 0},
	})
	faces := make([]LEVEL_BRUSH_FACE, 2, context.allocator)
	faces[0] = LEVEL_BRUSH_FACE{id = 1, first = 0, count = 4}
	faces[1] = LEVEL_BRUSH_FACE{id = 2, first = 4, count = 4}
	append(&surface.brushes, LEVEL_BRUSH {
		id            = level_id_next(),
		kind          = .Mesh,
		rotation      = quaternion(w = 1, x = 0, y = 0, z = 0),
		faces         = faces,
		face_vertices = vertices,
	})
	defer level_brush_free(&surface.brushes[0], context.allocator)
	defer if LEVEL_OPERATOR.active do level_geometry_operator_finish(false)

	brush := &surface.brushes[0]
	level_brush_selection_set(brush.id)
	LEVEL.brush_select_mode = .Edge
	level_brush_elements_clear()
	LEVEL.brush_elem_brush_id = brush.id

	topology, topo_error := level_brush_local_topology(brush, context.temp_allocator)
	testing.expect_value(t, topo_error, BRUSH_TOPOLOGY_ERROR.None)
	shared := -1
	for edge_index, i in topology.edges {
		a := topology.vertices[edge_index[0]]
		b := topology.vertices[edge_index[1]]
		if (abs(a.x - 1) < 1e-4 && abs(a.y) < 1e-4 && abs(b.x - 1) < 1e-4 && abs(b.y - 1) < 1e-4) ||
		   (abs(b.x - 1) < 1e-4 && abs(b.y) < 1e-4 && abs(a.x - 1) < 1e-4 && abs(a.y - 1) < 1e-4) {
			shared = i
			break
		}
	}
	level_brush_topology_free(&topology)
	testing.expect(t, shared >= 0, "shared edge exists")
	if shared < 0 do return
	level_brush_elements_add_edge(shared)

	testing.expect(t, level_geometry_operator_begin(.Loop_Cut), "loop cut starts on open strip")
	testing.expect_value(t, len(surface.brushes), 1)
	if len(surface.brushes) == 1 {
		testing.expect_value(t, len(surface.brushes[0].faces), 4)
		testing.expect_value(t, len(LEVEL.brush_elem_edges), 2)
	}
	level_geometry_operator_finish(false)
	testing.expect_value(t, len(surface.brushes), 1)
	if len(surface.brushes) == 1 {
		testing.expect_value(t, len(surface.brushes[0].faces), 2)
	}
}

@(test)
test_level_loop_cut_face_axis_swap :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)
	old_mode := LEVEL.brush_select_mode
	defer LEVEL.brush_select_mode = old_mode
	old_built := EXT.built
	defer EXT.built = old_built
	old_face_fields := LEVEL.brush_face_fields
	defer LEVEL.brush_face_fields = old_face_fields
	defer level_brush_elements_clear()
	defer if LEVEL_OPERATOR.active do level_geometry_operator_finish(false)
	EXT.built = true
	LEVEL.brush_face_fields = {}

	surface := &LEVEL_DOC_VALUE.surface
	level_brush_add_primitive(
		surface, .Box, {0, 0, 0}, quaternion(w = 1, x = 0, y = 0, z = 0), {2, 2, 2}, 0,
		context.allocator,
	)
	brush := &surface.brushes[0]
	level_brush_selection_set(brush.id)
	LEVEL.brush_select_mode = .Face
	level_brush_elements_clear()
	LEVEL.brush_elem_brush_id = brush.id
	level_brush_elements_add_face(brush.faces[0].id)

	testing.expect(t, level_geometry_operator_begin(.Loop_Cut), "start face loop cut")
	testing.expect(t, LEVEL_OPERATOR.has_loop_edge, "primary loop axis captured")
	testing.expect(t, LEVEL_OPERATOR.has_alt_loop_edge, "alternate loop axis captured")
	primary_a := LEVEL_OPERATOR.loop_edge_a
	primary_b := LEVEL_OPERATOR.loop_edge_b
	alt_a := LEVEL_OPERATOR.alt_loop_edge_a
	alt_b := LEVEL_OPERATOR.alt_loop_edge_b
	d1, d1_ok := level_operator_edge_direction(primary_a, primary_b)
	d2, d2_ok := level_operator_edge_direction(alt_a, alt_b)
	testing.expect(t, d1_ok && d2_ok, "both loop axes have directions")
	testing.expect(t, abs(brush_dot3(d1, d2)) < 0.5, "alternate axis is perpendicular")
	testing.expect_value(t, len(surface.brushes[0].faces), 10)

	level_geometry_operator_flip_pressed(nil, 0)
	testing.expect(
		t,
		LEVEL_OPERATOR.loop_edge_a == alt_a && LEVEL_OPERATOR.loop_edge_b == alt_b,
		"swap selects the alternate loop axis",
	)
	testing.expect(
		t,
		LEVEL_OPERATOR.alt_loop_edge_a == primary_a && LEVEL_OPERATOR.alt_loop_edge_b == primary_b,
		"swap preserves the previous loop axis",
	)
	testing.expect_value(t, len(surface.brushes[0].faces), 10)

	level_geometry_operator_finish(false)
	testing.expect_value(t, len(surface.brushes[0].faces), 6)
}

@(test)
test_level_brush_delete_selected_elements_undo :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)
	old_mode := LEVEL.brush_select_mode
	defer LEVEL.brush_select_mode = old_mode
	defer level_brush_elements_clear()
	LEVEL.brush_select_mode = .Vertex

	surface := &LEVEL_DOC_VALUE.surface
	level_brush_add_primitive(
		surface, .Box, {0, 0, 0}, quaternion(w = 1, x = 0, y = 0, z = 0), {2, 2, 2}, 0,
		context.allocator,
	)
	original_id := surface.brushes[0].id
	level_brush_selection_set(original_id)
	level_brush_elements_clear()
	LEVEL.brush_elem_brush_id = original_id
	level_brush_elements_add_vertex(0)

	volume_before := level_brush_volume(&surface.brushes[0], context.allocator)
	testing.expect(t, level_brush_delete_selected_elements(), "delete selected vertex")
	testing.expect_value(t, len(surface.brushes), 1)
	volume_after := level_brush_volume(&surface.brushes[0], context.allocator)
	testing.expect(t, volume_after > 1e-3 && volume_after < volume_before - 1e-3,
		"vertex delete shrinks the convex brush")
	testing.expect_value(t, len(LEVEL.brush_elem_vertices), 0)
	testing.expect_value(t, len(TEST_UNDO_STACK), 1)
	if len(TEST_UNDO_STACK) != 1 do return

	command := TEST_UNDO_STACK[0]
	testing.expect(t, command.revert(command.user), "revert element delete")
	restored := level_brush_volume(&surface.brushes[0], context.allocator)
	testing.expect(t, abs(restored - volume_before) < 1e-4, "undo restores full volume")
	testing.expect(t, command.apply(command.user), "redo element delete")
	redone := level_brush_volume(&surface.brushes[0], context.allocator)
	testing.expect(t, abs(redone - volume_after) < 1e-4, "redo shrinks again")
}

@(test)
test_level_brush_delete_face_element_undo :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)
	old_mode := LEVEL.brush_select_mode
	defer LEVEL.brush_select_mode = old_mode
	defer level_brush_elements_clear()
	LEVEL.brush_select_mode = .Face

	surface := &LEVEL_DOC_VALUE.surface
	level_brush_add_primitive(
		surface, .Box, {0, 0, 0}, quaternion(w = 1, x = 0, y = 0, z = 0), {2, 2, 2}, 0,
		context.allocator,
	)
	brush := &surface.brushes[0]
	level_brush_selection_set(brush.id)
	level_brush_elements_clear()
	LEVEL.brush_elem_brush_id = brush.id
	face_id := brush.faces[0].id
	level_brush_elements_add_face(face_id)

	testing.expect(t, level_brush_delete_selected_elements(), "delete selected face")
	testing.expect_value(t, len(surface.brushes), 1)
	volume := level_brush_volume(&surface.brushes[0], context.allocator)
	testing.expect(t, volume > 1 && volume < 7.9, "face collapse shrinks the brush")
	testing.expect_value(t, len(surface.brushes[0].faces), 5)
	testing.expect_value(t, len(TEST_UNDO_STACK), 1)
}

@(test)
test_level_brush_subtract_selection_and_undo :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)

	surface := &LEVEL_DOC_VALUE.surface
	level_brush_add_primitive(
		surface, .Box, {0, 0, 0}, quaternion(w = 1, x = 0, y = 0, z = 0), {4, 4, 4}, 0,
		context.allocator,
	)
	level_brush_add_primitive(
		surface, .Box, {0, 0, 0}, quaternion(w = 1, x = 0, y = 0, z = 0), {2, 2, 2}, 0,
		context.allocator,
	)
	target_id := surface.brushes[0].id
	cutter_id := surface.brushes[1].id
	level_brush_selection_set(target_id)
	_ = level_brush_selection_add(cutter_id)

	produced, ok := level_brush_subtract_selected()
	testing.expect(t, ok, "subtract succeeds")
	testing.expect_value(t, produced, 6)
	testing.expect_value(t, len(surface.brushes), 7)
	for brush in surface.brushes do testing.expect(t, brush.id != target_id, "target replaced")
	total_volume := f32(0)
	for &brush in surface.brushes {
		topology, err := level_brush_topology(&brush, context.allocator)
		testing.expect_value(t, err, BRUSH_TOPOLOGY_ERROR.None)
		total_volume += brush_test_volume(&topology)
		level_brush_topology_free(&topology)
	}
	testing.expectf(t, abs(total_volume - 64) < 1e-1, "total volume %v != 64", total_volume)
	testing.expect_value(t, len(TEST_UNDO_STACK), 1)
	if len(TEST_UNDO_STACK) != 1 do return

	command := TEST_UNDO_STACK[0]
	testing.expect(t, command.revert(command.user), "revert subtract")
	testing.expect_value(t, len(surface.brushes), 2)
	if len(surface.brushes) == 2 {
		testing.expect_value(t, surface.brushes[0].id, target_id)
		testing.expect_value(t, surface.brushes[1].id, cutter_id)
	}
	testing.expect(t, command.apply(command.user), "redo subtract")
	testing.expect_value(t, len(surface.brushes), 7)
}

@(test)
test_level_delete_handler_removes_selected_brush :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)
	old_built := EXT.built
	EXT.built = true
	defer EXT.built = old_built

	level_brush_selection_ensure()
	testing.expect(t, level_geometry_add(0), "add a box")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.surface.brushes), 1)
	testing.expect(t, level_delete_handler(nil), "delete handler consumes the key")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.surface.brushes), 0)
	testing.expect(t, !level_delete_handler(nil), "nothing selected falls through")
}

@(test)
test_level_geometry_add_convex_primitive :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)

	convex_index := -1
	for entry, i in LEVEL_BRUSH_TYPES {
		if entry.kind == .Convex do convex_index = i
	}
	testing.expect(t, convex_index >= 0, "Convex is in the brush type menu")
	if convex_index < 0 do return
	testing.expect(t, level_geometry_add(convex_index))
	testing.expect_value(t, len(LEVEL_DOC_VALUE.surface.brushes), 1)
	if len(LEVEL_DOC_VALUE.surface.brushes) != 1 do return
	brush := &LEVEL_DOC_VALUE.surface.brushes[0]
	testing.expect_value(t, brush.kind, LEVEL_BRUSH_KIND.Convex)
	testing.expect_value(t, len(brush.planes), 5)
	topology, err := level_brush_topology(brush, context.allocator)
	defer level_brush_topology_free(&topology)
	testing.expect_value(t, err, BRUSH_TOPOLOGY_ERROR.None)
	testing.expect_value(t, len(topology.faces), 5)
	testing.expect(t, abs(brush_test_volume(&topology) - 8.0 / 3.0) < 1e-2, "pyramid volume")
}

@(test)
test_level_brush_visibility_toggle :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)

	surface := &LEVEL_DOC_VALUE.surface
	for i in 0 ..< 2 {
		level_brush_add_primitive(
			surface, .Box, {f32(i) * 4, 0, 0}, quaternion(w = 1, x = 0, y = 0, z = 0),
			{2, 2, 2}, 0, context.allocator,
		)
		_ = level_brush_selection_add(surface.brushes[i].id)
	}
	testing.expect_value(t, level_brush_visibility_toggle_selected(), 2)
	for brush in surface.brushes do testing.expect(t, brush.hidden)
	testing.expect_value(t, len(TEST_UNDO_STACK), 1)
	if len(TEST_UNDO_STACK) != 1 do return

	command := TEST_UNDO_STACK[0]
	testing.expect(t, command.revert(command.user), "revert visibility")
	for brush in surface.brushes do testing.expect(t, !brush.hidden)
	testing.expect(t, command.apply(command.user), "redo visibility")
	for brush in surface.brushes do testing.expect(t, brush.hidden)
}

@(test)
test_level_brush_hollow_selection_and_undo :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)

	surface := &LEVEL_DOC_VALUE.surface
	level_brush_add_primitive(
		surface, .Box, {0, 0, 0}, quaternion(w = 1, x = 0, y = 0, z = 0), {4, 4, 4}, 0,
		context.allocator,
	)
	original_id := surface.brushes[0].id
	level_brush_selection_set(original_id)

	replaced, produced, failed := level_brush_hollow_selected(0.5)
	testing.expect_value(t, replaced, 1)
	testing.expect_value(t, produced, 6)
	testing.expect_value(t, failed, 0)
	testing.expect_value(t, len(surface.brushes), 6)
	for brush in surface.brushes do testing.expect(t, brush.id != original_id, "outer replaced")
	testing.expect_value(t, len(TEST_UNDO_STACK), 1)
	if len(TEST_UNDO_STACK) != 1 do return

	command := TEST_UNDO_STACK[0]
	testing.expect(t, command.revert(command.user), "revert hollow")
	testing.expect_value(t, len(surface.brushes), 1)
	if len(surface.brushes) == 1 do testing.expect_value(t, surface.brushes[0].id, original_id)
	testing.expect(t, command.apply(command.user), "redo hollow")
	testing.expect_value(t, len(surface.brushes), 6)
}

@(test)
test_level_undo_brush_face_extrude_restores_kind :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)

	surface := &LEVEL_DOC_VALUE.surface
	_ = level_brush_add_primitive(
		surface, .Box, {0, 0, 0}, quaternion(w = 1, x = 0, y = 0, z = 0), {2, 2, 2}, 0,
		context.allocator,
	)
	brush := &surface.brushes[0]
	face_index := brush_test_find_world_face(brush, {1, 0, 0}, 1)
	if face_index < 0 do return
	face_id := brush.faces[face_index].id
	before := level_brush_state_capture(brush, context.allocator)
	err, ok := level_brush_face_push(brush, face_id, 1, context.allocator)
	testing.expect(t, ok, "extrude succeeds")
	testing.expect_value(t, err, LEVEL_BRUSH_EDIT_ERROR.None)
	if !ok {
		level_brush_state_free(&before, context.allocator)
		return
	}
	after := level_brush_state_capture(brush, context.allocator)
	before_slice := make([]LEVEL_BRUSH_STATE, 1, context.allocator)
	after_slice := make([]LEVEL_BRUSH_STATE, 1, context.allocator)
	before_slice[0] = before
	after_slice[0] = after
	testing.expect(t, level_undo_push_brush_group(before_slice, after_slice, "Extrude brush face"))
	if len(TEST_UNDO_STACK) != 1 do return

	command := TEST_UNDO_STACK[0]
	testing.expect(t, command.revert(command.user), "revert extrude")
	restored := &LEVEL_DOC_VALUE.surface.brushes[0]
	testing.expect_value(t, restored.kind, LEVEL_BRUSH_KIND.Box)
	testing.expect_value(t, len(restored.planes), 0)
	testing.expect(t, command.apply(command.user), "redo extrude")
	redone := &LEVEL_DOC_VALUE.surface.brushes[0]
	testing.expect_value(t, redone.kind, LEVEL_BRUSH_KIND.Convex)
	testing.expect(t, abs(redone.planes[0].distance) > 1, "extruded plane restored")
}

@(private)
TEST_ENTITY_PARENT_CALLS: int
@(private)
TEST_ENTITY_PARENT_ENTITY: u32
@(private)
TEST_ENTITY_PARENT_PARENT: u32
@(private)
TEST_ENTITY_PARENT_HAS: bool

@(private)
test_entity_parent_hook :: proc(
	entity: u32,
	parent: u32,
	has_parent: bool,
) -> Core.Map_DB_Service_Result {
	TEST_ENTITY_PARENT_CALLS += 1
	TEST_ENTITY_PARENT_ENTITY = entity
	TEST_ENTITY_PARENT_PARENT = parent
	TEST_ENTITY_PARENT_HAS = has_parent
	return {}
}

@(test)
test_level_undo_entity_parent :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)
	old_hook := LEVEL_ENTITY_PARENT_HOOK_VALUE
	defer LEVEL_ENTITY_PARENT_HOOK_VALUE = old_hook
	LEVEL_ENTITY_PARENT_HOOK_VALUE = test_entity_parent_hook
	TEST_ENTITY_PARENT_CALLS = 0

	testing.expect(t, level_undo_push_entity_parent(7, 1, true, 3, true))
	testing.expect_value(t, len(TEST_UNDO_STACK), 1)
	if len(TEST_UNDO_STACK) != 1 do return
	command := TEST_UNDO_STACK[0]
	testing.expect(t, command.revert(command.user), "revert reparent")
	testing.expect_value(t, TEST_ENTITY_PARENT_CALLS, 1)
	testing.expect_value(t, TEST_ENTITY_PARENT_ENTITY, u32(7))
	testing.expect_value(t, TEST_ENTITY_PARENT_PARENT, u32(1))
	testing.expect(t, TEST_ENTITY_PARENT_HAS)
	testing.expect(t, command.apply(command.user), "redo reparent")
	testing.expect_value(t, TEST_ENTITY_PARENT_CALLS, 2)
	testing.expect_value(t, TEST_ENTITY_PARENT_PARENT, u32(3))
}

@(test)
test_level_undo_drop_all :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)

	terrain := &LEVEL_DOC_VALUE.terrain
	testing.expect(t, level_terrain_reserve(terrain, 4, 1.0, 8.0, {0, 0, 0}))
	level_undo_begin_terrain_stroke()
	testing.expect(t, level_terrain_set(terrain, 0, 0, 5))
	level_undo_end_terrain_stroke()
	testing.expect_value(t, len(TEST_UNDO_STACK), 1)

	level_undo_drop_all()
	testing.expect_value(t, len(TEST_UNDO_STACK), 0)
}
