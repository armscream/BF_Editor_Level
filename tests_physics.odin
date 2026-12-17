// BF_Editor_Level/tests_physics.odin
//
// Stage 3 preservation tests: `.blevel` physics authoring round-trip, prefab
// physics save/load/unpack, and PCG commit snapshot cloning.
package BF_Editor_Level

import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:sync"
import "core:testing"
import Core "../../Core"
import CoreEditor "../../Core/Editor"

@(private)
LEVEL_PHYSICS_TEST_STATE :: struct {
	has_map:         bool,
	entity_index:    u32,
	info:            Core.Map_DB_Entity_Info,
	applied_called:  int,
	applied_entity:  u32,
	applied_physics: Core.Map_DB_Physics,
	applied_shapes:  [dynamic]Core.Map_DB_Physics_Shape,
	applied_points:  [dynamic][3]f32,
}

@(private)
LEVEL_PHYSICS_TEST_STATE_VALUE: LEVEL_PHYSICS_TEST_STATE

@(private)
level_physics_test_has_map :: proc() -> bool {
	return LEVEL_PHYSICS_TEST_STATE_VALUE.has_map
}

@(private)
level_physics_test_get_entity :: proc(
	entity_index: u32,
	out: ^Core.Map_DB_Entity_Info,
) -> Core.Map_DB_Service_Result {
	state := &LEVEL_PHYSICS_TEST_STATE_VALUE
	if entity_index != state.entity_index do return {error = .Not_Found}
	out^ = state.info
	out.entity_index = entity_index
	return {}
}

@(private)
level_physics_test_roots :: proc(out: [^]u32, capacity: u32) -> u32 {
	state := &LEVEL_PHYSICS_TEST_STATE_VALUE
	if out != nil && capacity > 0 do out[0] = state.entity_index
	return 1
}

@(private)
level_physics_test_children :: proc(entity_index: u32, out: [^]u32, capacity: u32) -> u32 {
	_ = entity_index
	_ = out
	_ = capacity
	return 0
}

@(private)
level_physics_test_set_physics :: proc(
	entity_index: u32,
	physics: Core.Map_DB_Physics,
	shapes: [^]Core.Map_DB_Physics_Shape,
	shape_count: u32,
	points: [^][3]f32,
	point_count: u32,
) -> Core.Map_DB_Service_Result {
	state := &LEVEL_PHYSICS_TEST_STATE_VALUE
	state.applied_called += 1
	state.applied_entity = entity_index
	state.applied_physics = physics
	clear(&state.applied_shapes)
	clear(&state.applied_points)
	for i in 0 ..< int(shape_count) do append(&state.applied_shapes, shapes[i])
	for i in 0 ..< int(point_count) do append(&state.applied_points, points[i])
	return {}
}

@(private)
level_physics_test_make_mapdb :: proc() -> Core.Map_DB_Service_ABI {
	return Core.Map_DB_Service_ABI {
		has_map            = level_physics_test_has_map,
		get_entity         = level_physics_test_get_entity,
		roots              = level_physics_test_roots,
		children           = level_physics_test_children,
		set_entity_physics = level_physics_test_set_physics,
	}
}

@(private)
PREFAB_PHYSICS_TEST_CAPTURE :: struct {
	called:      int,
	has_physics: bool,
	physics:     Core.Map_DB_Physics,
	shapes:      [dynamic]Core.Map_DB_Physics_Shape,
	points:      [dynamic][3]f32,
}

@(private)
prefab_physics_test_spawn :: proc(
	user: rawptr,
	desc: Core.Map_DB_Entity_Desc,
) -> (Core.Map_DB_Service_Result, u32) {
	capture := cast(^PREFAB_PHYSICS_TEST_CAPTURE)user
	capture.called += 1
	capture.has_physics = desc.has_physics
	capture.physics = desc.physics
	if desc.physics_shapes != nil && desc.physics_shape_count > 0 {
		for i in 0 ..< int(desc.physics_shape_count) do append(&capture.shapes, desc.physics_shapes[i])
	}
	if desc.physics_points != nil && desc.physics_point_count > 0 {
		for i in 0 ..< int(desc.physics_point_count) do append(&capture.points, desc.physics_points[i])
	}
	return {}, u32(100 + capture.called - 1)
}

@(private)
level_physics_test_points :: proc() -> [][3]f32 {
	pts := make([][3]f32, 4, context.allocator)
	pts[0] = {0, 0, 0}
	pts[1] = {1, 0, 0}
	pts[2] = {0, 1, 0}
	pts[3] = {0, 0, 1}
	return pts
}

@(private)
level_physics_test_shapes :: proc() -> []Core.Map_DB_Physics_Shape {
	shapes := make([]Core.Map_DB_Physics_Shape, 2, context.allocator)
	shapes[0] = Core.Map_DB_Physics_Shape {
		type           = u8(Core.Physics_Shape_Type.Box),
		local_position = {1, 2, 3},
		local_rotation = {0, 0, 0, 1},
		local_scale    = {1, 1, 1},
		params         = {0.5, 1.0, 1.5, 0, 0, 0, 0, 0},
		surface        = {0.8, 0.1, 0.02, 2.0},
		filter         = {1, 2, 3},
	}
	shapes[1] = Core.Map_DB_Physics_Shape {
		type           = u8(Core.Physics_Shape_Type.Convex),
		local_rotation = {0, 0, 0, 1},
		local_scale    = {1, 1, 1},
		surface        = {0.6, 0.2, 0, 1.0},
		filter         = {1, 1, 0},
		point_count    = 4,
	}
	return shapes
}

@(test)
test_blevel_physics_authoring_round_trip :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_allocator := EXT.allocator
	old_settings := EXT.settings
	old_mapdb := EXT.mapdb
	EXT.allocator = context.allocator
	EXT.settings = nil
	EXT.mapdb = nil
	LEVEL_DOC_VALUE = {}
	LEVEL_DOC_VALUE.open = true
	LEVEL_NEXT_OBJECT_ID = 0
	LEVEL_AUTHORING_REVISION = 0
	defer {
		level_doc_reset_layers()
		LEVEL_DOC_VALUE = {}
		EXT.allocator = old_allocator
		EXT.settings = old_settings
		EXT.mapdb = old_mapdb
		LEVEL_NEXT_OBJECT_ID = 0
		LEVEL_AUTHORING_REVISION = 0
		delete(LEVEL_PHYSICS_TEST_STATE_VALUE.applied_shapes)
		delete(LEVEL_PHYSICS_TEST_STATE_VALUE.applied_points)
		LEVEL_PHYSICS_TEST_STATE_VALUE = {}
	}

	points := level_physics_test_points()
	defer delete(points, context.allocator)
	shapes := level_physics_test_shapes()
	defer delete(shapes, context.allocator)
	LEVEL_PHYSICS_TEST_STATE_VALUE = {
		has_map      = true,
		entity_index = 17,
		info = Core.Map_DB_Entity_Info{
			entity_index         = 17,
			has_physics          = true,
			physics              = Core.Map_DB_Physics{
				body_type       = 2,
				flags           = 1,
				shape_count     = 2,
				gravity_scale   = 0.5,
				linear_damping  = 0.1,
				angular_damping = 0.2,
				mass            = 5,
				profile         = 3,
			},
			physics_shapes       = raw_data(shapes),
			physics_shape_count  = 2,
			physics_points       = raw_data(points),
			physics_point_count  = 4,
		},
	}
	svc := level_physics_test_make_mapdb()
	EXT.mapdb = &svc

	dir, dir_err := os.temp_directory(context.allocator)
	if dir_err != nil do testing.fail_now(t, "no temp directory")
	defer delete(dir, context.allocator)
	path, join_err := filepath.join({dir, "bf_editor_level_physics_test.blevel"}, context.allocator)
	if join_err != nil do testing.fail_now(t, "could not build temp path")
	defer {
		delete(path, context.allocator)
		_ = os.remove(path)
	}

	testing.expect(t, level_file_save(path), "save sidecar")
	LEVEL_PHYSICS_TEST_STATE_VALUE.applied_called = 0
	LEVEL_DOC_VALUE = {}
	LEVEL_DOC_VALUE.open = true
	testing.expect(t, level_file_load(path), "load sidecar")

	state := &LEVEL_PHYSICS_TEST_STATE_VALUE
	testing.expect_value(t, state.applied_called, 1)
	testing.expect_value(t, state.applied_entity, u32(17))
	testing.expect_value(t, state.applied_physics.body_type, u8(2))
	testing.expect_value(t, state.applied_physics.mass, f32(5))
	testing.expect_value(t, state.applied_physics.profile, u32(3))
	testing.expect_value(t, state.applied_physics.shape_count, u16(2))
	testing.expect_value(t, len(state.applied_shapes), 2)
	testing.expect_value(t, len(state.applied_points), 4)
	if len(state.applied_shapes) == 2 {
		testing.expect_value(t, state.applied_shapes[0].type, u8(Core.Physics_Shape_Type.Box))
		testing.expect_value(t, state.applied_shapes[0].params[0], f32(0.5))
		testing.expect_value(t, state.applied_shapes[1].type, u8(Core.Physics_Shape_Type.Convex))
		testing.expect_value(t, state.applied_shapes[1].point_count, u32(4))
	}
	if len(state.applied_points) == 4 do testing.expect_value(t, state.applied_points[3], [3]f32{0, 0, 1})
}

@(test)
test_prefab_physics_save_load_and_unpack :: proc(t: ^testing.T) {
	points := level_physics_test_points()
	defer delete(points, context.allocator)
	shapes := level_physics_test_shapes()
	defer delete(shapes, context.allocator)

	prefab := prefab_create("physics_prefab", context.allocator)
	defer prefab_destroy(&prefab)
	node_index, ok := prefab_add_node(&prefab, .Node, "Crate", PREFAB_NODE_ROOT)
	if !ok do testing.fail_now(t, "prefab node")
	testing.expect(
		t,
		prefab_node_set_physics(&prefab, node_index, Core.Map_DB_Physics{
			body_type = 2,
			mass      = 7,
			profile   = 5,
		}, shapes, points),
		"set node physics",
	)

	dir, dir_err := os.temp_directory(context.allocator)
	if dir_err != nil do testing.fail_now(t, "no temp directory")
	defer delete(dir, context.allocator)
	path, join_err := filepath.join({dir, "bf_editor_level_physics_test.bprefab"}, context.allocator)
	if join_err != nil do testing.fail_now(t, "could not build temp path")
	defer {
		delete(path, context.allocator)
		_ = os.remove(path)
	}
	testing.expect(t, prefab_save(&prefab, path), "prefab save")

	loaded, loaded_ok := prefab_load(path, context.allocator)
	if !loaded_ok do testing.fail_now(t, "prefab load")
	defer prefab_destroy(&loaded)
	testing.expect_value(t, len(loaded.nodes), 1)
	if len(loaded.nodes) == 1 {
		testing.expect(t, loaded.nodes[0].has_physics)
		testing.expect_value(t, loaded.nodes[0].physics.mass, f32(7))
		testing.expect_value(t, loaded.nodes[0].physics.profile, u32(5))
	}
	testing.expect_value(t, len(loaded.physics_shapes), 2)
	testing.expect_value(t, len(loaded.physics_points), 4)

	capture: PREFAB_PHYSICS_TEST_CAPTURE
	defer {
		delete(capture.shapes)
		delete(capture.points)
	}
	entities, _, unpack_error := prefab_unpack(
		&loaded, path, 0, false, prefab_physics_test_spawn, &capture, context.allocator,
	)
	defer if entities != nil do delete(entities, context.allocator)
	testing.expect_value(t, unpack_error, PREFAB_ERROR.None)
	testing.expect_value(t, capture.called, 1)
	testing.expect(t, capture.has_physics)
	testing.expect_value(t, capture.physics.mass, f32(7))
	testing.expect_value(t, len(capture.shapes), 2)
	testing.expect_value(t, len(capture.points), 4)
	if len(capture.shapes) == 2 {
		testing.expect_value(t, capture.shapes[0].type, u8(Core.Physics_Shape_Type.Box))
		testing.expect_value(t, capture.shapes[1].type, u8(Core.Physics_Shape_Type.Convex))
		testing.expect_value(t, capture.shapes[1].point_count, u32(4))
	}
}

@(test)
test_pcg_snapshot_clones_physics_for_commit_undo :: proc(t: ^testing.T) {
	points := level_physics_test_points()
	defer delete(points, context.allocator)
	shapes := level_physics_test_shapes()
	defer delete(shapes, context.allocator)
	shapes[1].point_offset = 0
	shapes[1].point_count = 4

	info := Core.Map_DB_Entity_Info {
		entity_index        = 9,
		has_physics         = true,
		physics             = Core.Map_DB_Physics{body_type = 2, mass = 3, profile = 2, shape_count = 2},
		physics_shapes      = raw_data(shapes),
		physics_shape_count = 2,
		physics_points      = raw_data(points),
		physics_point_count = 4,
	}
	snapshot := level_pcg_entity_snapshot_from_info(
		CoreEditor.Level_Object_ID(1), 9, &info, context.allocator,
	)
	defer level_pcg_entity_snapshot_free(&snapshot, context.allocator)
	testing.expect(t, snapshot.has_physics)
	testing.expect_value(t, snapshot.physics.mass, f32(3))
	testing.expect_value(t, len(snapshot.physics_shapes), 2)
	testing.expect_value(t, len(snapshot.physics_points), 4)

	desc := level_pcg_entity_snapshot_desc(&snapshot)
	testing.expect(t, desc.has_physics)
	testing.expect_value(t, desc.physics_shape_count, u32(2))
	testing.expect_value(t, desc.physics_point_count, u32(4))
	if desc.physics_shapes != nil && desc.physics_points != nil {
		testing.expect_value(t, desc.physics_shapes[1].point_count, u32(4))
		testing.expect_value(t, desc.physics_points[3], [3]f32{0, 0, 1})
	}

	// Desc-based snapshots (newly created PCG entities) clone their physics too.
	desc2 := Core.Map_DB_Entity_Desc {
		name                = "pcg",
		has_physics         = true,
		physics             = Core.Map_DB_Physics{body_type = 2, mass = 4, shape_count = 2},
		physics_shapes      = raw_data(shapes),
		physics_shape_count = 2,
		physics_points      = raw_data(points),
		physics_point_count = 4,
	}
	snapshot2 := level_pcg_entity_snapshot_from_desc(
		CoreEditor.Level_Object_ID(2), 10, desc2, context.allocator,
	)
	defer level_pcg_entity_snapshot_free(&snapshot2, context.allocator)
	testing.expect(t, snapshot2.has_physics)
	testing.expect_value(t, len(snapshot2.physics_shapes), 2)
	testing.expect_value(t, len(snapshot2.physics_points), 4)
}

_ :: mem.Allocator
