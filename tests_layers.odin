package BF_Editor_Level

import "core:os"
import "core:path/filepath"
import "core:sync"
import "core:testing"
import Core "../../Core"
import CoreEditor "../../Core/Editor"

@(private)
LAYER_TEST_ENTITY :: struct {
	present: [8]bool,
	names:   [8]string,
	flags:   [8]Core.Map_DB_Entity_Flags,
	revision: u64,
}

@(private)
LAYER_TEST_ENTITIES: LAYER_TEST_ENTITY

@(private)
layer_test_get_entity :: proc(
	entity_index: u32,
	out: ^Core.Map_DB_Entity_Info,
) -> Core.Map_DB_Service_Result {
	if entity_index >= 8 || !LAYER_TEST_ENTITIES.present[entity_index] {
		return Core.Map_DB_Service_Result{error = .Invalid_Argument}
	}
	name := LAYER_TEST_ENTITIES.names[entity_index]
	out^ = Core.Map_DB_Entity_Info {
		entity_index = entity_index,
		name         = raw_data(name),
		name_length  = u32(len(name)),
		flags        = LAYER_TEST_ENTITIES.flags[entity_index],
	}
	return Core.Map_DB_Service_Result{}
}

@(private)
layer_test_has_map :: proc() -> bool {
	return true
}

@(private)
layer_test_revision :: proc() -> u64 {
	return LAYER_TEST_ENTITIES.revision
}

@(private)
layer_test_set_entity_flags :: proc(
	entity_index: u32,
	flags: Core.Map_DB_Entity_Flags,
) -> Core.Map_DB_Service_Result {
	if entity_index >= 8 || !LAYER_TEST_ENTITIES.present[entity_index] {
		return Core.Map_DB_Service_Result{error = .Invalid_Argument}
	}
	LAYER_TEST_ENTITIES.flags[entity_index] = flags
	LAYER_TEST_ENTITIES.revision += 1
	return Core.Map_DB_Service_Result{}
}

@(private)
layer_test_mapdb :: proc() -> Core.Map_DB_Service_ABI {
	return Core.Map_DB_Service_ABI {
		has_map          = layer_test_has_map,
		revision         = layer_test_revision,
		get_entity       = layer_test_get_entity,
		set_entity_flags = layer_test_set_entity_flags,
	}
}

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

@(test)
test_layer_entity_membership_visibility_and_lock :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_allocator := EXT.allocator
	old_mapdb := EXT.mapdb
	EXT.allocator = context.allocator
	LEVEL_DOC_VALUE = {}
	LEVEL_DOC_VALUE.open = true
	LAYER_TEST_ENTITIES = {}
	LAYER_TEST_ENTITIES.present[5] = true
	LAYER_TEST_ENTITIES.names[5] = "Crate"
	LAYER_TEST_ENTITIES.flags[5] = {.Visible, .Enabled}
	svc := layer_test_mapdb()
	EXT.mapdb = &svc
	LEVEL_LAYER_ENTITY_SYNC = {}
	defer {
		LEVEL_LAYER_ENTITY_SYNC = {}
		level_doc_reset_layers()
		LEVEL_DOC_VALUE = {}
		EXT.allocator = old_allocator
		EXT.mapdb = old_mapdb
		LAYER_TEST_ENTITIES = {}
		LEVEL_AUTHORING_REVISION = 0
		LEVEL_NEXT_OBJECT_ID = 0
	}

	layer_index := level_layer_add_default("World", context.allocator)
	testing.expect(t, layer_index == 0)
	testing.expect(t, level_layer_entity_assign(5, layer_index))
	testing.expect_value(t, level_layer_entity_of_entity(5), 0)
	testing.expect_value(t, LEVEL_DOC_VALUE.layers[0].entity_members[0].name, "Crate")

	LEVEL_DOC_VALUE.layers[0].visible = false
	level_layer_entity_sync_step()
	testing.expect(t, !(.Visible in LAYER_TEST_ENTITIES.flags[5]), "hidden layer clears Visible")
	testing.expect(t, .Enabled in LAYER_TEST_ENTITIES.flags[5], "other flags stay intact")
	testing.expect(t, !level_layer_entity_visible(5))
	testing.expect(t, !level_layer_entity_selectable(5))

	LEVEL_DOC_VALUE.layers[0].visible = true
	level_layer_entity_sync_step()
	testing.expect(t, .Visible in LAYER_TEST_ENTITIES.flags[5], "visible layer restores Visible")
	testing.expect(t, level_layer_entity_selectable(5))

	LEVEL_DOC_VALUE.layers[0].locked = true
	testing.expect(t, !level_layer_entity_selectable(5))
	testing.expect(t, !level_layer_entity_editable(5))
	LEVEL_DOC_VALUE.layers[0].locked = false
	testing.expect(t, level_layer_entity_editable(5))

	// Clearing membership while the layer hid the entity restores visibility.
	LEVEL_DOC_VALUE.layers[0].visible = false
	level_layer_entity_sync_step()
	testing.expect(t, !(.Visible in LAYER_TEST_ENTITIES.flags[5]))
	testing.expect(t, level_layer_entity_remove(5))
	testing.expect(t, .Visible in LAYER_TEST_ENTITIES.flags[5], "unassign restores layer-hidden visibility")
	testing.expect_value(t, level_layer_entity_of_entity(5), -1)
}

@(test)
test_layer_entity_persistence_and_validation :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_allocator := EXT.allocator
	old_settings := EXT.settings
	old_mapdb := EXT.mapdb
	EXT.allocator = context.allocator
	EXT.settings = nil
	LEVEL_DOC_VALUE = {}
	LEVEL_DOC_VALUE.open = true
	LAYER_TEST_ENTITIES = {}
	LAYER_TEST_ENTITIES.present[3] = true
	LAYER_TEST_ENTITIES.names[3] = "Rock"
	LAYER_TEST_ENTITIES.flags[3] = {.Visible}
	svc := layer_test_mapdb()
	EXT.mapdb = &svc
	LEVEL_LAYER_ENTITY_SYNC = {}
	defer {
		LEVEL_LAYER_ENTITY_SYNC = {}
		level_doc_free_path()
		level_doc_reset_layers()
		LEVEL_DOC_VALUE = {}
		EXT.allocator = old_allocator
		EXT.settings = old_settings
		EXT.mapdb = old_mapdb
		LAYER_TEST_ENTITIES = {}
		LEVEL_AUTHORING_REVISION = 0
		LEVEL_NEXT_OBJECT_ID = 0
	}

	layer_index := level_layer_add_default("Props", context.allocator)
	testing.expect(t, level_layer_entity_assign(3, layer_index))

	dir, dir_err := os.temp_directory(context.allocator)
	if dir_err != nil do testing.fail_now(t, "no temp directory")
	defer delete(dir, context.allocator)
	path, join_err := filepath.join({dir, "bf_editor_level_layer_entities_test.blevel"}, context.allocator)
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
		testing.expect_value(t, len(loaded.entity_members), 1)
		if len(loaded.entity_members) == 1 {
			testing.expect_value(t, loaded.entity_members[0].entity_index, u32(3))
			testing.expect_value(t, loaded.entity_members[0].name, "Rock")
			testing.expect(t, level_layer_entity_member_valid(loaded.entity_members[0]))
		}
		// A recycled index with a different name is stale.
		LAYER_TEST_ENTITIES.names[3] = "Other"
		result := level_validate_document(context.allocator)
		defer level_validation_result_free(&result, context.allocator)
		testing.expect(t, level_validation_has_code(&result, "layer_entity_missing"))
	}
}
