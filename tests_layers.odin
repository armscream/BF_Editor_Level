package BF_Editor_Level

import "core:os"
import "core:path/filepath"
import "core:sync"
import "core:testing"
import CoreEditor "../../Core/Editor"

@(test)
test_layers_assign_visibility_and_lock :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_allocator := EXT.allocator
	EXT.allocator = context.allocator
	LEVEL_DOC_VALUE = {}
	LEVEL_DOC_VALUE.open = true
	defer {
		level_doc_reset_layers()
		delete(LEVEL.selected_brush_ids)
		LEVEL.selected_brush_ids = nil
		LEVEL_DOC_VALUE = {}
		EXT.allocator = old_allocator
		LEVEL_AUTHORING_REVISION = 0
		LEVEL_NEXT_OBJECT_ID = 0
	}

	layer_index := level_layer_add_default("Props", context.allocator)
	testing.expect(t, layer_index >= 0)
	brush_index := level_brush_add_primitive(
		&LEVEL_DOC_VALUE.surface, .Box, {1, 2, 3},
		quaternion(w = 1, x = 0, y = 0, z = 0), {2, 2, 2}, 0, context.allocator,
	)
	testing.expect(t, brush_index >= 0)
	brush_id := LEVEL_DOC_VALUE.surface.brushes[brush_index].id

	testing.expect_value(t, level_layer_of_object(brush_id), -1)
	testing.expect(t, level_layer_object_visible(brush_id))
	testing.expect(t, !level_layer_object_locked(brush_id))
	testing.expect(t, level_layer_assign_object(brush_id, layer_index))
	testing.expect_value(t, level_layer_of_object(brush_id), layer_index)
	testing.expect_value(t, len(LEVEL_DOC_VALUE.layers[layer_index].members), 1)

	LEVEL_DOC_VALUE.layers[layer_index].visible = false
	testing.expect(t, !level_layer_object_visible(brush_id))
	testing.expect(t, !level_layer_object_selectable(brush_id))
	LEVEL_DOC_VALUE.layers[layer_index].visible = true
	testing.expect(t, level_layer_object_selectable(brush_id))

	LEVEL_DOC_VALUE.layers[layer_index].locked = true
	testing.expect(t, !level_layer_object_selectable(brush_id))
	level_brush_selection_set(brush_id)
	testing.expect_value(t, len(LEVEL.selected_brush_ids), 0)
	LEVEL_DOC_VALUE.layers[layer_index].locked = false
	level_brush_selection_set(brush_id)
	testing.expect_value(t, len(LEVEL.selected_brush_ids), 1)
	testing.expect_value(t, LEVEL.selected_brush_id, brush_id)

	// Reassigning clears membership from the previous layer.
	second := level_layer_add_default("Gameplay", context.allocator)
	testing.expect(t, second >= 0)
	testing.expect(t, level_layer_assign_object(brush_id, second))
	testing.expect_value(t, level_layer_of_object(brush_id), second)
	testing.expect_value(t, len(LEVEL_DOC_VALUE.layers[layer_index].members), 0)
	testing.expect(t, level_layer_remove_object(brush_id))
	testing.expect_value(t, level_layer_of_object(brush_id), -1)
}

@(test)
test_layers_blevel_roundtrip :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_allocator := EXT.allocator
	old_settings := EXT.settings
	EXT.allocator = context.allocator
	EXT.settings = nil
	LEVEL_DOC_VALUE = {}
	LEVEL_DOC_VALUE.open = true
	defer {
		level_doc_free_path()
		level_doc_reset_layers()
		LEVEL_DOC_VALUE = {}
		EXT.allocator = old_allocator
		EXT.settings = old_settings
		LEVEL_AUTHORING_REVISION = 0
		LEVEL_NEXT_OBJECT_ID = 0
	}

	layer_index := level_layer_add_default("Collision", context.allocator)
	testing.expect(t, layer_index >= 0)
	layer := &LEVEL_DOC_VALUE.layers[layer_index]
	layer.visible = false
	layer.locked = true
	brush_index := level_brush_add_primitive(
		&LEVEL_DOC_VALUE.surface, .Box, {},
		quaternion(w = 1, x = 0, y = 0, z = 0), {1, 1, 1}, 0, context.allocator,
	)
	testing.expect(t, brush_index >= 0)
	socket_index := level_socket_add_default(CoreEditor.LEVEL_OBJECT_ID_INVALID, "Socket", {}, context.allocator)
	testing.expect(t, socket_index >= 0)
	brush_id := LEVEL_DOC_VALUE.surface.brushes[brush_index].id
	socket_id := LEVEL_DOC_VALUE.sockets[socket_index].id
	testing.expect(t, level_layer_assign_object(brush_id, layer_index))
	testing.expect(t, level_layer_assign_object(socket_id, layer_index))
	layer_id := LEVEL_DOC_VALUE.layers[layer_index].id

	dir, dir_err := os.temp_directory(context.allocator)
	if dir_err != nil do testing.fail_now(t, "no temp directory")
	defer delete(dir, context.allocator)
	path, join_err := filepath.join({dir, "bf_editor_level_layers_test.blevel"}, context.allocator)
	if join_err != nil do testing.fail_now(t, "could not build a temp path")
	defer {
		delete(path, context.allocator)
		_ = os.remove(path)
	}

	testing.expect(t, level_file_save(path), "save")
	level_layer_edit_release()
	level_doc_reset_layers()
	LEVEL_DOC_VALUE.open = true
	testing.expect(t, level_file_load(path), "load")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.layers), 1)
	if len(LEVEL_DOC_VALUE.layers) == 1 {
		loaded := &LEVEL_DOC_VALUE.layers[0]
		testing.expect_value(t, loaded.id, layer_id)
		testing.expect_value(t, loaded.name, "Collision")
		testing.expect(t, !loaded.visible)
		testing.expect(t, loaded.locked)
		testing.expect_value(t, len(loaded.members), 2)
		testing.expect_value(t, level_layer_of_object(brush_id), 0)
		testing.expect_value(t, level_layer_of_object(socket_id), 0)
	}
}

@(test)
test_layer_validation_reports_duplicate_and_missing_member :: proc(t: ^testing.T) {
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

	first := level_layer_add_default("A", context.allocator)
	second := level_layer_add_default("B", context.allocator)
	testing.expect(t, first >= 0 && second >= 0)
	LEVEL_DOC_VALUE.layers[second].id = LEVEL_DOC_VALUE.layers[first].id
	append(&LEVEL_DOC_VALUE.layers[first].members, CoreEditor.Level_Object_ID(999))

	result := level_validate_document(context.allocator)
	defer level_validation_result_free(&result, context.allocator)
	testing.expect(t, level_validation_has_code(&result, "layer_id_duplicate"))
	testing.expect(t, level_validation_has_code(&result, "layer_member_missing"))
}
