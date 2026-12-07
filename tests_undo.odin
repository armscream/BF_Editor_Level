// Undo/redo for authoring edits. The extension publishes commands through the
// editor's external-command bridge; these tests install a fake bridge so apply,
// revert and drop run without the BF_Editor module.
package BF_Editor_Level

import "base:runtime"
import "core:mem"
import "core:sync"
import "core:testing"

import Core "../../Core"

@(private)
TEST_UNDO_STACK: [dynamic]Core.Editor_External_Command

@(private)
test_undo_push :: proc "c" (instance: rawptr, command: ^Core.Editor_External_Command) -> bool {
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
	kept: [dynamic]Core.Editor_External_Command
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
TEST_UNDO_EP := Core.Editor_Extension_Point {
	api_version            = 11,
	push_external_command  = test_undo_push,
	drop_external_commands = test_undo_drop,
}

@(private)
test_undo_setup :: proc() -> (old_ep: ^Core.Editor_Extension_Point, old_alloc: mem.Allocator) {
	old_ep = EXT.ep
	old_alloc = EXT.allocator
	EXT.allocator = context.allocator
	EXT.ep = &TEST_UNDO_EP
	LEVEL_DOC_VALUE = {}
	LEVEL_DOC_VALUE.open = true
	return
}

@(private)
test_undo_teardown :: proc(old_ep: ^Core.Editor_Extension_Point, old_alloc: mem.Allocator) {
	level_undo_drop_all()
	for command in TEST_UNDO_STACK {
		if command.drop != nil do command.drop(command.user)
	}
	delete(TEST_UNDO_STACK)
	TEST_UNDO_STACK = nil
	LEVEL.sculpt_undo_before = nil
	LEVEL.splat_undo_before = nil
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
	testing.expect_value(t, terrain.splat.texels[0], u8(255))
	testing.expect_value(t, terrain.splat.texels[2], u8(0))
	testing.expect(t, command.apply(command.user), "redo the paint stroke")
	testing.expect_value(t, terrain.splat.texels[2], u8(255))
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
