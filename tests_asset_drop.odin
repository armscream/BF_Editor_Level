// Asset Browser `.bprefab` drop routing tests: the host calls the extension
// with an asset-root-relative path and a world position; the source must become
// a project-relative prefab instance source and unpack through the hooks.
package BF_Editor_Level

import "core:os"
import "core:path/filepath"
import "core:sync"
import "core:testing"
import Core "../../Core"
import CoreEditor "../../Core/Editor"

@(test)
test_asset_drop_source_is_project_relative :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_settings := EXT.settings
	old_allocator := EXT.allocator
	defer {
		EXT.settings = old_settings
		EXT.allocator = old_allocator
	}
	EXT.allocator = context.allocator
	settings := Core.Project_Settings{asset_root = "import"}
	EXT.settings = &settings

	relative := level_asset_drop_project_source("prefabs/crate.bprefab", context.allocator)
	defer delete(relative, context.allocator)
	expected_relative, rel_err := filepath.join(
		{"import", "prefabs/crate.bprefab"}, context.temp_allocator,
	)
	if rel_err != nil do testing.fail_now(t, "could not build the expected relative path")
	testing.expect_value(t, relative, expected_relative)

	absolute := level_asset_drop_project_source("/tmp/crate.bprefab", context.allocator)
	defer delete(absolute, context.allocator)
	testing.expect_value(t, absolute, "/tmp/crate.bprefab")

	room := level_asset_drop_project_source("crate.bprefab", context.allocator)
	defer delete(room, context.allocator)
	expected_room, room_err := filepath.join(
		{"import", "crate.bprefab"}, context.temp_allocator,
	)
	if room_err != nil do testing.fail_now(t, "could not build the expected prefab path")
	testing.expect_value(t, room, expected_room)
}

@(test)
test_asset_drop_rejects_non_prefab_and_closed_level :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_open := LEVEL_DOC_VALUE.open
	defer LEVEL_DOC_VALUE.open = old_open

	LEVEL_DOC_VALUE.open = true
	model_path := "models/a.bmodel"
	model := CoreEditor.Editor_String{data = raw_data(model_path), len = u32(len(model_path))}
	testing.expect(t, !level_asset_drop(nil, model, {1, 2, 3}), "non-prefab is ignored")

	prefab_path := "prefabs/a.bprefab"
	prefab := CoreEditor.Editor_String{data = raw_data(prefab_path), len = u32(len(prefab_path))}
	LEVEL_DOC_VALUE.open = false
	testing.expect(t, !level_asset_drop(nil, prefab, {1, 2, 3}), "closed level refuses the drop")
}

@(test)
test_asset_drop_places_prefab_with_hooks :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_allocator := EXT.allocator
	old_settings := EXT.settings
	old_ep := EXT.ep
	EXT.allocator = context.allocator
	EXT.settings = nil
	EXT.ep = nil
	LEVEL_DOC_VALUE = {}
	LEVEL_DOC_VALUE.open = true
	LEVEL_NEXT_OBJECT_ID = 0
	defer {
		level_doc_reset_layers()
		LEVEL_DOC_VALUE = {}
		EXT.allocator = old_allocator
		EXT.settings = old_settings
		EXT.ep = old_ep
		LEVEL_NEXT_OBJECT_ID = 0
		LEVEL_AUTHORING_REVISION = 0
	}

	path := prefab_test_instance_file(t)
	defer delete(path, context.allocator)
	defer { _ = os.remove(path) }
	prefab := prefab_test_build("Drop")
	defer prefab_destroy(&prefab)
	testing.expect(t, prefab_save(&prefab, path), "prefab saves")

	world := PREFAB_TEST_WORLD{}
	defer prefab_test_world_free(&world)
	hooks := prefab_test_world_hooks(&world)

	testing.expect(t, level_asset_drop_prefab(path, {7, 1, -3}, &hooks), "absolute prefab source places")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.prefabs), 1)
	if len(LEVEL_DOC_VALUE.prefabs) == 1 {
		instance := &LEVEL_DOC_VALUE.prefabs[0]
		testing.expect_value(t, instance.source, path)
		testing.expect(t, abs(instance.transform.position.x - 7) < 1e-4)
		testing.expect(t, abs(instance.transform.position.y - 1) < 1e-4)
		testing.expect(t, abs(instance.transform.position.z + 3) < 1e-4)
		testing.expect(t, LEVEL.selected_prefab_id == instance.id)
	}
	testing.expect_value(t, len(world.entities), 3)
}

