package BF_Editor_Level

import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:testing"
import CoreEditor "../../Core/Editor"
import CoreUI "../../Core/UI"

@(test)
test_socket_connection_rules_and_limits :: proc(t: ^testing.T) {
	a := LEVEL_SOCKET {
		id = 1, category = "door",
		accept_tags = "door, wood", reject_tags = "metal",
		scale = {1, 1, 1}, scale_min = 0.5, scale_max = 2,
	}
	b := LEVEL_SOCKET {
		id = 2, category = "door", tags = "wood",
		scale = {1, 1, 1}, scale_min = 0.5, scale_max = 2,
	}
	testing.expect_value(t, level_socket_connection_check(&a, &b), LEVEL_SOCKET_CONNECTION.Ok)
	testing.expect_value(t, level_socket_connection_check(&a, &a), LEVEL_SOCKET_CONNECTION.Same_Socket)

	same_owner := b
	a.owner = 10
	same_owner.owner = 10
	testing.expect_value(t, level_socket_connection_check(&a, &same_owner), LEVEL_SOCKET_CONNECTION.Self_Owner)
	a.owner = CoreEditor.LEVEL_OBJECT_ID_INVALID

	rejected := b
	rejected.tags = "metal, wood"
	testing.expect_value(t, level_socket_connection_check(&a, &rejected), LEVEL_SOCKET_CONNECTION.Rule_Rejected)

	wrong_category := b
	wrong_category.category = "window"
	wrong_category.tags = ""
	testing.expect_value(t, level_socket_connection_check(&a, &wrong_category), LEVEL_SOCKET_CONNECTION.Rule_Not_Accepted)

	limited := a
	limited.max_connections = 2
	testing.expect_value(t, level_socket_connection_check(&limited, &b, 1, 0), LEVEL_SOCKET_CONNECTION.Ok)
	testing.expect_value(t, level_socket_connection_check(&limited, &b, 2, 0), LEVEL_SOCKET_CONNECTION.Connection_Limit)
	testing.expect_value(t, level_socket_connection_check(&a, &b, 0, 0), LEVEL_SOCKET_CONNECTION.Ok)

	overscaled := b
	overscaled.scale = {3, 1, 1}
	testing.expect_value(t, level_socket_connection_check(&a, &overscaled), LEVEL_SOCKET_CONNECTION.Scale_Limit)

	aligned := a
	aligned.angle_limit_deg = 15
	opposed := b
	opposed.rotation = quaternion(w = 0, x = 0, y = 1, z = 0)
	testing.expect_value(t, level_socket_connection_check(&aligned, &opposed), LEVEL_SOCKET_CONNECTION.Ok)
	testing.expect_value(t, level_socket_connection_check(&aligned, &b), LEVEL_SOCKET_CONNECTION.Orientation_Limit)
	testing.expect(t, len(level_socket_connection_reason(.Orientation_Limit)) > 0)
}

@(test)
test_socket_owner_world_transform :: proc(t: ^testing.T) {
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

	index := level_brush_add_primitive(
		&LEVEL_DOC_VALUE.surface, .Box, {10, 0, 0},
		quaternion(w = 1, x = 0, y = 0, z = 0), {2, 2, 2}, 0, context.allocator,
	)
	testing.expect(t, index >= 0)
	owner := LEVEL_DOC_VALUE.surface.brushes[index].id
	socket_index := level_socket_add_default(owner, "Mount", {1, 2, 3}, context.allocator)
	testing.expect(t, socket_index >= 0)
	socket := &LEVEL_DOC_VALUE.sockets[socket_index]
	position, ok := level_socket_world_position(socket)
	testing.expect(t, ok)
	testing.expect(t, abs(position[0] - 11) < 1e-4)
	testing.expect(t, abs(position[1] - 2) < 1e-4)
	testing.expect(t, abs(position[2] - 3) < 1e-4)

	world_socket := level_socket_default(99, CoreEditor.LEVEL_OBJECT_ID_INVALID, "World", {4, 5, 6}, context.allocator)
	defer level_socket_free(&world_socket, context.allocator)
	world_position, world_ok := level_socket_world_position(&world_socket)
	testing.expect(t, world_ok)
	testing.expect_value(t, world_position, [3]f32{4, 5, 6})
}

@(test)
test_sockets_blevel_roundtrip :: proc(t: ^testing.T) {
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

	index := level_socket_add_default(CoreEditor.Level_Object_ID(42), "Door Socket", {1, 2, 3}, context.allocator)
	testing.expect(t, index >= 0)
	socket := &LEVEL_DOC_VALUE.sockets[index]
	socket.id = CoreEditor.Level_Object_ID(level_id_next())
	socket.rotation = quaternion(w = 0, x = 0, y = 1, z = 0)
	socket.scale = {1.5, 1.5, 1.5}
	socket.preview_mesh = strings.clone("props/lever.bmodel", EXT.allocator)
	socket.category = strings.clone("door", EXT.allocator)
	socket.tags = strings.clone("wood, front", EXT.allocator)
	socket.accept_tags = strings.clone("door, handle", EXT.allocator)
	socket.reject_tags = strings.clone("metal", EXT.allocator)
	socket.max_connections = 3
	socket.angle_limit_deg = 30
	socket.scale_min = 0.25
	socket.scale_max = 4
	socket_id := socket.id

	dir, dir_err := os.temp_directory(context.allocator)
	if dir_err != nil do testing.fail_now(t, "no temp directory")
	defer delete(dir, context.allocator)
	path, join_err := filepath.join({dir, "bf_editor_level_sockets_test.blevel"}, context.allocator)
	if join_err != nil do testing.fail_now(t, "could not build a temp path")
	defer {
		delete(path, context.allocator)
		_ = os.remove(path)
	}

	testing.expect(t, level_file_save(path), "save")
	level_doc_reset_layers()
	LEVEL_DOC_VALUE.open = true
	testing.expect(t, level_file_load(path), "load")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.sockets), 1)
	if len(LEVEL_DOC_VALUE.sockets) == 1 {
		loaded := &LEVEL_DOC_VALUE.sockets[0]
		testing.expect_value(t, loaded.id, socket_id)
		testing.expect_value(t, loaded.owner, CoreEditor.Level_Object_ID(42))
		testing.expect_value(t, loaded.name, "Door Socket")
		testing.expect_value(t, loaded.preview_mesh, "props/lever.bmodel")
		testing.expect_value(t, loaded.category, "door")
		testing.expect_value(t, loaded.tags, "wood, front")
		testing.expect_value(t, loaded.accept_tags, "door, handle")
		testing.expect_value(t, loaded.reject_tags, "metal")
		testing.expect_value(t, loaded.max_connections, u32(3))
		testing.expect(t, abs(loaded.angle_limit_deg - 30) < 1e-4)
		testing.expect(t, abs(loaded.scale_min - 0.25) < 1e-4)
		testing.expect(t, abs(loaded.scale_max - 4) < 1e-4)
		testing.expect_value(t, loaded.position, [3]f32{1, 2, 3})
		testing.expect(t, abs(loaded.rotation.y - 1) < 1e-5)
		testing.expect_value(t, loaded.scale, [3]f32{1.5, 1.5, 1.5})
		testing.expect(t, level_socket_owner_exists(loaded.owner) == false, "owner id is not a live authoring object")
	}
	testing.expect(t, level_id_next() > socket_id, "next id follows loaded sockets")
}

@(test)
test_socket_validation_reports_missing_owner_and_bad_scale :: proc(t: ^testing.T) {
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

	index := level_socket_add_default(CoreEditor.Level_Object_ID(777), "Broken", {}, context.allocator)
	testing.expect(t, index >= 0)
	socket := &LEVEL_DOC_VALUE.sockets[index]
	socket.scale = {2, 1, 1}
	socket.scale_max = 1
	socket.accept_tags = strings.clone("door", EXT.allocator)
	socket.reject_tags = strings.clone("door", EXT.allocator)

	result := level_validate_document(context.allocator)
	defer level_validation_result_free(&result, context.allocator)
	testing.expect(t, level_validation_has_code(&result, "socket_owner_missing"))
	testing.expect(t, level_validation_has_code(&result, "socket_scale_invalid"))
	testing.expect(t, level_validation_has_code(&result, "socket_rules_conflict"))
}

@(test)
test_socket_viewport_pick_and_transform_gizmo :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)
	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)
	old_widgets := EXT.widgets
	defer EXT.widgets = old_widgets
	old_built := EXT.built
	defer EXT.built = old_built
	old_active := LEVEL_MODES.active
	defer LEVEL_MODES.active = old_active
	old_overlay := LEVEL.viewport_overlay_shown
	defer LEVEL.viewport_overlay_shown = old_overlay

	state := VIEWPORT_BRUSH_TEST_STATE {pointer = viewport_brush_test_default_pointer()}
	service: CoreUI.UI_Widget_Service
	ep: CoreEditor.Editor_Extension_Point
	viewport_brush_test_install(&state, &service, &ep)
	LEVEL_MODES.active = .Socket

	index := level_socket_add_default(
		CoreEditor.LEVEL_OBJECT_ID_INVALID, "Mount", {0, 0, 2}, context.allocator,
	)
	testing.expect(t, index >= 0)
	socket_id := LEVEL_DOC_VALUE.sockets[index].id

	testing.expect(t, level_geometry_viewport_press(nil, 400, 300, 0), "socket picked")
	testing.expect_value(t, LEVEL.selected_socket_id, socket_id)

	pivot, rotation, scale, pose_ok := level_socket_gizmo_pose()
	testing.expect(t, pose_ok, "socket gizmo pose")
	testing.expect(t, abs(pivot[2] - 2) < 1e-4, "pose at socket world position")
	LEVEL_SOCKET_VIEW.gizmo_pivot = pivot
	LEVEL_SOCKET_VIEW.gizmo_rotation = rotation
	LEVEL_SOCKET_VIEW.gizmo_scale = scale
	level_socket_gizmo_begin(nil)
	gizmo_state := CoreUI.UI_Gizmo3D_State {
		position = {1, 2, 2},
		rotation = rotation,
		scale    = scale,
	}
	level_socket_gizmo_update(nil, &gizmo_state)
	socket := &LEVEL_DOC_VALUE.sockets[index]
	testing.expect(t, abs(socket.position[0] - 1) < 1e-4, "gizmo moves socket x")
	testing.expect(t, abs(socket.position[1] - 2) < 1e-4, "gizmo moves socket y")
	testing.expect(t, abs(socket.position[2] - 2) < 1e-4, "gizmo keeps socket z")
	level_socket_gizmo_end(nil)
	testing.expect_value(t, len(TEST_UNDO_STACK), 1)
}
