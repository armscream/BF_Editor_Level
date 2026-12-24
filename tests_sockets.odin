package BF_Editor_Level

import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:testing"
import Core "../../Core"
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

@(private)
SOCKET_PREVIEW_TEST_CAPTURE :: struct {
	mesh_set_calls: int,
	mesh_clear_calls: int,
	layer:          u32,
	count:          u32,
	first_position: [3]f32,
}

@(private)
SOCKET_PREVIEW_TEST_STATE: ^SOCKET_PREVIEW_TEST_CAPTURE

@(private)
socket_preview_test_set :: proc(
	layer: u32,
	vertices: [^]Core.Overlay_Line_Vertex,
	count: u32,
) -> bool {
	if SOCKET_PREVIEW_TEST_STATE != nil {
		SOCKET_PREVIEW_TEST_STATE.mesh_set_calls += 1
		SOCKET_PREVIEW_TEST_STATE.layer = layer
		SOCKET_PREVIEW_TEST_STATE.count = count
		if vertices != nil && count > 0 {
			SOCKET_PREVIEW_TEST_STATE.first_position = vertices[0].position
		}
	}
	return true
}

@(private)
socket_preview_test_clear :: proc(layer: u32) {
	_ = layer
	if SOCKET_PREVIEW_TEST_STATE != nil do SOCKET_PREVIEW_TEST_STATE.mesh_clear_calls += 1
}

@(test)
test_socket_add_attaches_to_owner_mesh_and_selects :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)
	old_built := EXT.built
	defer EXT.built = old_built
	old_settings := EXT.settings
	defer EXT.settings = old_settings

	files := pcg_bake_test_setup(t)
	defer pcg_bake_test_cleanup(&files)
	if !pcg_bake_test_write_source(t, &files) do return
	settings: Core.Project_Settings
	settings.asset_root = files.root
	settings.asset_root_absolute = files.root
	EXT.settings = &settings

	index := level_brush_add_primitive(
		&LEVEL_DOC_VALUE.surface, .Custom_Mesh, {10, 0, 0},
		quaternion(w = 1, x = 0, y = 0, z = 0), {2, 2, 2}, 0, context.allocator,
	)
	testing.expect(t, index >= 0)
	brush := &LEVEL_DOC_VALUE.surface.brushes[index]
	level_string_own(&brush.source, "source.bmodel", context.allocator)
	brush_id := brush.id

	position := level_socket_attach_position(brush_id)
	testing.expectf(t, abs(position[0] - 0.5) < 1e-4, "local mesh center x %v", position[0])
	testing.expectf(t, abs(position[1] - 0.5) < 1e-4, "local mesh center y %v", position[1])
	testing.expectf(t, abs(position[2]) < 1e-4, "local mesh center z %v", position[2])

	EXT.built = true
	level_brush_selection_set(brush_id)
	level_socket_add_pressed(nil, 0)
	testing.expect_value(t, len(LEVEL_DOC_VALUE.sockets), 1)
	if len(LEVEL_DOC_VALUE.sockets) != 1 do return
	socket := &LEVEL_DOC_VALUE.sockets[0]
	testing.expect_value(t, socket.owner, brush_id)
	testing.expect(t, LEVEL.selected_socket_id == socket.id, "new socket is selected")
	testing.expect_value(t, len(LEVEL.selected_brush_ids), 0)
	world, world_ok := level_socket_world_position(socket)
	testing.expect(t, world_ok)
	testing.expectf(t, abs(world[0] - 10.5) < 1e-4, "socket world x %v", world[0])
	testing.expectf(t, abs(world[1] - 0.5) < 1e-4, "socket world y %v", world[1])
}

@(test)
test_socket_preview_mesh_decodes_and_publishes :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)
	old_settings := EXT.settings
	defer EXT.settings = old_settings
	old_active := LEVEL_MODES.active
	defer LEVEL_MODES.active = old_active
	old_capture := SOCKET_PREVIEW_TEST_STATE
	defer SOCKET_PREVIEW_TEST_STATE = old_capture

	files := pcg_bake_test_setup(t)
	defer pcg_bake_test_cleanup(&files)
	if !pcg_bake_test_write_source(t, &files) do return
	settings: Core.Project_Settings
	settings.asset_root = files.root
	settings.asset_root_absolute = files.root
	EXT.settings = &settings

	level_socket_preview_clear()
	socket_index := level_socket_add_default(
		CoreEditor.LEVEL_OBJECT_ID_INVALID, "Mount", {1, 2, 3}, context.allocator,
	)
	testing.expect(t, socket_index >= 0)
	socket := &LEVEL_DOC_VALUE.sockets[socket_index]
	socket.preview_mesh = strings.clone("source.bmodel", EXT.allocator)
	LEVEL_MODES.active = .Socket

	capture: SOCKET_PREVIEW_TEST_CAPTURE
	SOCKET_PREVIEW_TEST_STATE = &capture
	renderer: Core.Renderer_Service_ABI
	renderer.overlay_layer_mesh_set = socket_preview_test_set
	renderer.overlay_layer_mesh_clear = socket_preview_test_clear
	level_socket_preview_sync(&renderer)
	SOCKET_PREVIEW_TEST_STATE = old_capture
	testing.expect_value(t, capture.mesh_set_calls, 1)
	testing.expect_value(t, capture.layer, u32(4))
	testing.expect_value(t, capture.count, u32(3))
	testing.expectf(t, abs(capture.first_position[0] - 1.0) < 1e-4, "preview x %v", capture.first_position[0])
	testing.expectf(t, abs(capture.first_position[1] - 2.0) < 1e-4, "preview y %v", capture.first_position[1])
	testing.expectf(t, abs(capture.first_position[2] - 3.0) < 1e-4, "preview z %v", capture.first_position[2])
}

@(private)
HIERARCHY_TREE_TEST_ROW :: struct {
	text:   string,
	parent: i32,
}

@(private)
HIERARCHY_TREE_TEST_STATE :: struct {
	rows: [dynamic]HIERARCHY_TREE_TEST_ROW,
}

@(private)
hierarchy_tree_test_clear :: proc(instance, ctx_raw: rawptr, widget: u64) {
	_ = ctx_raw
	_ = widget
	state := cast(^HIERARCHY_TREE_TEST_STATE)instance
	if state == nil do return
	for row in state.rows {
		if len(row.text) > 0 do delete(row.text, context.allocator)
	}
	clear(&state.rows)
}

@(private)
hierarchy_tree_test_add :: proc(
	instance, ctx_raw: rawptr,
	widget: u64,
	text: [^]u8,
	text_len: u32,
	parent: i32,
) -> i32 {
	_ = ctx_raw
	_ = widget
	state := cast(^HIERARCHY_TREE_TEST_STATE)instance
	if state == nil do return -1
	append(&state.rows, HIERARCHY_TREE_TEST_ROW {
		text   = strings.clone(string(text[:text_len]), context.allocator),
		parent = parent,
	})
	return i32(len(state.rows) - 1)
}

@(test)
test_hierarchy_nests_socket_under_owner_primitive :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)
	old_widgets := EXT.widgets
	defer EXT.widgets = old_widgets
	old_ui_ctx := EXT.ui_ctx
	defer EXT.ui_ctx = old_ui_ctx
	test_state: HIERARCHY_TREE_TEST_STATE
	service: CoreUI.UI_Widget_Service
	service.instance = &test_state
	service.tree_clear = hierarchy_tree_test_clear
	service.tree_add = hierarchy_tree_test_add
	EXT.widgets = &service
	EXT.ui_ctx = nil

	brush_index := level_brush_add_primitive(
		&LEVEL_DOC_VALUE.surface, .Box, {0, 0, 2},
		quaternion(w = 1, x = 0, y = 0, z = 0), {2, 2, 2}, 0, context.allocator,
	)
	testing.expect(t, brush_index >= 0)
	brush_id := LEVEL_DOC_VALUE.surface.brushes[brush_index].id
	socket_index := level_socket_add_default(
		brush_id, "Mount", {0, 0, 0}, context.allocator,
	)
	testing.expect(t, socket_index >= 0)
	socket_id := LEVEL_DOC_VALUE.sockets[socket_index].id

	LEVEL.hierarchy_tree = 1
	LEVEL.hierarchy_selected = -1
	level_hierarchy_rebuild()
	defer {
		level_hierarchy_clear_names()
		delete(LEVEL.hierarchy_names)
		delete(LEVEL.hierarchy_entities)
		delete(LEVEL.hierarchy_kinds)
		delete(LEVEL.hierarchy_object_ids)
		delete(LEVEL.hierarchy_point_indices)
		delete(LEVEL.hierarchy_keys)
		delete(LEVEL.hierarchy_instances)
		delete(LEVEL.hierarchy_has_children)
		LEVEL.hierarchy_names = nil
		LEVEL.hierarchy_entities = nil
		LEVEL.hierarchy_kinds = nil
		LEVEL.hierarchy_object_ids = nil
		LEVEL.hierarchy_point_indices = nil
		LEVEL.hierarchy_keys = nil
		LEVEL.hierarchy_instances = nil
		LEVEL.hierarchy_has_children = nil
		LEVEL.hierarchy_tree = 0
		LEVEL.hierarchy_selected = -1
		hierarchy_tree_test_clear(&test_state, nil, 0)
		delete(test_state.rows)
	}

	brush_row := -1
	socket_row := -1
	for row, i in test_state.rows {
		if row.text == "Mount" do socket_row = i
		if len(row.text) >= 3 && row.text[:3] == "Box" do brush_row = i
	}
	testing.expect(t, brush_row >= 0, "brush row exists")
	testing.expect(t, socket_row >= 0, "socket row exists")
	if brush_row < 0 || socket_row < 0 do return
	testing.expect_value(t, test_state.rows[socket_row].parent, i32(brush_row))
	testing.expect_value(t, LEVEL.hierarchy_kinds[socket_row], LEVEL_HIERARCHY_KIND.Socket)
	testing.expect_value(t, LEVEL.hierarchy_object_ids[socket_row], socket_id)
}
