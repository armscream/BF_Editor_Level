// Terrain micro-decal authoring persistence, undo and track grouping tests.
package BF_Editor_Level

import "core:os"
import "core:path/filepath"
import "core:sync"
import "core:testing"

@(test)
test_decal_records_persist_roundtrip :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_allocator := EXT.allocator
	EXT.allocator = context.allocator
	LEVEL_DOC_VALUE = {}
	LEVEL_DOC_VALUE.open = true
	defer {
		level_doc_reset_layers()
		LEVEL_DOC_VALUE = {}
		EXT.allocator = old_allocator
		LEVEL_AUTHORING_REVISION = 0
		LEVEL_NEXT_OBJECT_ID = 0
	}

	terrain := &LEVEL_DOC_VALUE.terrain
	testing.expect(t, level_terrain_reserve(terrain, 4, 2.0, 8.0, {10, 3, 20}))
	LEVEL_DOC_VALUE.terrain.region_id = 42
	testing.expect(t, level_decal_record_add(Terrain_Decal_Desc {
		position = {12, 3, 22},
		radius   = 0.75,
		normal   = {0.6, -0.8},
		depth    = 0.4,
		strength = 0.9,
		shoulder = 0.65,
		rotation = 0.5,
		region_id = 42,
		texture  = "textures/marks/print.btex",
	}))
	testing.expect_value(t, len(LEVEL_DOC_VALUE.decals), 1)

	dir, dir_err := os.temp_directory(context.allocator)
	if dir_err != nil do testing.fail_now(t, "no temp directory")
	defer delete(dir, context.allocator)
	path, join_err := filepath.join({dir, "bf_editor_level_decal_test.blevel"}, context.allocator)
	if join_err != nil do testing.fail_now(t, "could not build a temp path")
	defer {
		delete(path, context.allocator)
		_ = os.remove(path)
	}

	testing.expect(t, level_file_save(path), "save")
	level_doc_reset_layers()
	LEVEL_DOC_VALUE.open = true
	testing.expect(t, level_file_load(path), "load")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.decals), 1)
	if len(LEVEL_DOC_VALUE.decals) == 1 {
		desc := LEVEL_DOC_VALUE.decals[0]
		testing.expect_value(t, desc.position, [3]f32{12, 3, 22})
		testing.expect(t, abs(desc.radius - 0.75) < 1e-5)
		testing.expect_value(t, desc.normal, [2]f32{0.6, -0.8})
		testing.expect(t, abs(desc.depth - 0.4) < 1e-5)
		testing.expect(t, abs(desc.strength - 0.9) < 1e-5)
		testing.expect(t, abs(desc.shoulder - 0.65) < 1e-5)
		testing.expect(t, abs(desc.rotation - 0.5) < 1e-5)
		testing.expect_value(t, desc.region_id, u64(42))
		testing.expect_value(t, desc.texture, "textures/marks/print.btex")
	}
}

@(test)
test_decal_stamp_and_clear_undo :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)

	testing.expect(t, level_decal_record_add_undo(Terrain_Decal_Desc {
		position = {1, 0, 2},
		radius   = 0.5,
		normal   = {1, 0},
		depth    = 0.25,
		strength = 1,
		shoulder = 0.5,
	}))
	testing.expect_value(t, len(LEVEL_DOC_VALUE.decals), 1)
	testing.expect_value(t, len(TEST_UNDO_STACK), 1)
	if len(TEST_UNDO_STACK) != 1 do return

	command := TEST_UNDO_STACK[0]
	testing.expect(t, command.revert(command.user), "revert stamp")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.decals), 0)
	testing.expect(t, command.apply(command.user), "redo stamp")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.decals), 1)
	testing.expect(t, command.revert(command.user), "revert stamp with texture path")
	testing.expect(t, command.apply(command.user), "redo stamp with texture path")

	testing.expect(t, level_decals_clear_undo(), "clear decals")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.decals), 0)
	testing.expect_value(t, len(TEST_UNDO_STACK), 2)
	if len(TEST_UNDO_STACK) != 2 do return
	clear_command := TEST_UNDO_STACK[1]
	testing.expect(t, clear_command.revert(clear_command.user), "revert clear")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.decals), 1)
}

@(test)
test_decal_track_groups_one_undo_command :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)

	testing.expect(t, level_decal_track_begin())
	_ = level_decal_track_add_point({0, 0, 0}, {0, 1, 0}, 0.5, 0.25, 1, 0)
	_ = level_decal_track_add_point({3, 0, 0}, {0, 1, 0}, 0.5, 0.25, 1, 0)
	level_decal_track_finish()
	testing.expect(t, len(LEVEL_DOC_VALUE.decals) > 1, "the drag stamps a run of marks")
	testing.expect_value(t, len(TEST_UNDO_STACK), 1)
	if len(TEST_UNDO_STACK) != 1 do return

	command := TEST_UNDO_STACK[0]
	testing.expect(t, command.revert(command.user), "revert the whole track")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.decals), 0)
	testing.expect(t, command.apply(command.user), "redo the whole track")
	testing.expect(t, len(LEVEL_DOC_VALUE.decals) > 1)
}
