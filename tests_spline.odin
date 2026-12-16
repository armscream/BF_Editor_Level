// Spline kernel, persistence and undo tests. Sampling and authoring helpers are
// pure data code; the persistence and undo cases use the same temp-file and
// fake-bridge patterns as the brush tests.
package BF_Editor_Level

import "core:math"
import "core:os"
import "core:path/filepath"
import "core:sync"
import "core:testing"
import Core "../../Core"
import CoreEditor "../../Core/Editor"

@(private)
spline_test_finite :: proc(v: [3]f32) -> bool {
	return v.x == v.x && v.y == v.y && v.z == v.z &&
		abs(v.x) < 1e20 && abs(v.y) < 1e20 && abs(v.z) < 1e20
}

@(private)
spline_test_point :: proc(position, in_tangent, out_tangent: [3]f32) -> LEVEL_SPLINE_POINT {
	return LEVEL_SPLINE_POINT {
		position = position,
		in_tangent = in_tangent,
		out_tangent = out_tangent,
		tangent_mode = .Free,
		width = 1,
	}
}

@(test)
test_spline_sample_open_bezier :: proc(t: ^testing.T) {
	spline := LEVEL_SPLINE {
		id = 1,
		space = .World,
		rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
		points = make([dynamic]LEVEL_SPLINE_POINT, 0, 2, context.allocator),
	}
	defer delete(spline.points)
	first := spline_test_point({0, 0, 0}, {}, {1, 0, 0})
	first.width = 2
	first.roll = 0
	second := spline_test_point({2, 1, 0}, {-1, 0, 0}, {})
	second.width = 4
	second.roll = 1
	append(&spline.points, first, second)

	testing.expect_value(t, level_spline_span_count(&spline), 1)
	mid := level_spline_sample_at(&spline, 0.5)
	testing.expect(t, abs(mid.position.x - 1) < 1e-3, "mid x")
	testing.expect(t, abs(mid.position.y - 0.5) < 1e-3, "mid y")
	testing.expect(t, abs(mid.position.z) < 1e-5, "mid z")
	testing.expect(t, abs(mid.width - 3) < 1e-3, "width interpolates")
	testing.expect(t, abs(mid.roll - 0.5) < 1e-3, "roll interpolates")
	testing.expect(t, abs(mid.t - 0.5) < 1e-5)
	testing.expect(t, mid.distance > 0, "distance advances")
	testing.expect(t, mid.distance < level_spline_length(&spline) + 1e-3)

	start := level_spline_sample_at(&spline, 0)
	end := level_spline_sample_at(&spline, 1)
	testing.expect(t, abs(start.position.x) < 1e-5 && abs(start.position.y) < 1e-5, "start position")
	testing.expect(t, abs(end.position.x - 2) < 1e-4 && abs(end.position.y - 1) < 1e-4, "end position")
	testing.expect(t, abs(start.tangent.x - 1) < 1e-3, "start tangent follows out handle")
	testing.expect(t, abs(end.tangent.x - 1) < 1e-3, "end tangent follows in handle")
	testing.expect(t, abs(math.sqrt(start.tangent.x * start.tangent.x +
		start.tangent.y * start.tangent.y + start.tangent.z * start.tangent.z) - 1) < 1e-3)
	testing.expect(t, spline_test_finite(start.normal) && spline_test_finite(start.binormal))
}

@(test)
test_spline_sample_closed_and_open :: proc(t: ^testing.T) {
	open := LEVEL_SPLINE {
		id = 2,
		space = .World,
		rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
		points = make([dynamic]LEVEL_SPLINE_POINT, 0, 3, context.allocator),
	}
	defer delete(open.points)
	append(&open.points,
		spline_test_point({0, 0, 0}, {}, {}),
		spline_test_point({2, 0, 0}, {}, {}),
		spline_test_point({2, 0, 2}, {}, {}),
	)
	closed := open
	closed.points = make([dynamic]LEVEL_SPLINE_POINT, 0, 3, context.allocator)
	defer delete(closed.points)
	for point in open.points do append(&closed.points, point)
	closed.closed = true

	testing.expect_value(t, level_spline_span_count(&open), 2)
	testing.expect_value(t, level_spline_span_count(&closed), 3)
	testing.expect(t, level_spline_length(&closed) > level_spline_length(&open), "closing adds a segment")

	loop_start := level_spline_sample_at(&closed, 0)
	loop_end := level_spline_sample_at(&closed, 1)
	testing.expect(t, abs(loop_end.position.x - loop_start.position.x) < 1e-3)
	testing.expect(t, abs(loop_end.position.z - loop_start.position.z) < 1e-3)
	testing.expect(t, loop_end.distance > loop_start.distance, "closed distance increases")
}

@(test)
test_spline_sample_degenerate_cases :: proc(t: ^testing.T) {
	empty := LEVEL_SPLINE {
		id = 3,
		space = .World,
		rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
	}
	empty_sample := level_spline_sample_at(&empty, 0.5)
	testing.expect_value(t, level_spline_span_count(&empty), 0)
	testing.expect(t, spline_test_finite(empty_sample.position))
	testing.expect(t, spline_test_finite(empty_sample.tangent))
	samples := level_spline_build_samples(&empty, 4, context.allocator)
	testing.expect(t, samples == nil)

	single := LEVEL_SPLINE {
		id = 4,
		space = .World,
		rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
		points = make([dynamic]LEVEL_SPLINE_POINT, 0, 1, context.allocator),
	}
	defer delete(single.points)
	append(&single.points, spline_test_point({4, 5, 6}, {}, {}))
	single_sample := level_spline_sample_at(&single, 0.25)
	testing.expect_value(t, level_spline_span_count(&single), 0)
	testing.expect(t, abs(single_sample.position.x - 4) < 1e-5)
	testing.expect(t, abs(single_sample.position.y - 5) < 1e-5)
	testing.expect(t, abs(single_sample.position.z - 6) < 1e-5)
	testing.expect(t, spline_test_finite(single_sample.tangent))

	coincident := LEVEL_SPLINE {
		id = 5,
		space = .World,
		rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
		points = make([dynamic]LEVEL_SPLINE_POINT, 0, 2, context.allocator),
	}
	defer delete(coincident.points)
	append(&coincident.points,
		spline_test_point({1, 1, 1}, {}, {}),
		spline_test_point({1, 1, 1}, {}, {}),
	)
	degenerate_sample := level_spline_sample_at(&coincident, 0.5)
	testing.expect(t, spline_test_finite(degenerate_sample.position))
	testing.expect(t, spline_test_finite(degenerate_sample.tangent))
	length := math.sqrt(degenerate_sample.tangent.x * degenerate_sample.tangent.x +
		degenerate_sample.tangent.y * degenerate_sample.tangent.y +
		degenerate_sample.tangent.z * degenerate_sample.tangent.z)
	testing.expect(t, abs(length - 1) < 1e-3, "degenerate tangent stays normalized")
	built := level_spline_build_samples(&coincident, 4, context.allocator)
	defer delete(built)
	testing.expect_value(t, len(built), 5)
	for sample in built do testing.expect(t, spline_test_finite(sample.position))
}

@(test)
test_spline_authoring_kernel :: proc(t: ^testing.T) {
	spline := LEVEL_SPLINE {
		id = 6,
		space = .World,
		rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
		points = make([dynamic]LEVEL_SPLINE_POINT, 0, 4, context.allocator),
	}
	defer delete(spline.points)
	append(&spline.points, spline_test_point({0, 0, 0}, {-1, 0, 0}, {1, 0, 0}))
	testing.expect_value(t, level_spline_add_point(&spline, {2, 0, 0}, context.allocator), 1)
	testing.expect_value(t, len(spline.points), 2)

	point := &spline.points[0]
	point.tangent_mode = .Mirrored
	level_spline_point_set_out_tangent(point, {3, 0, 0})
	testing.expect_value(t, point.in_tangent, [3]f32{-3, 0, 0})
	point.tangent_mode = .Aligned
	point.in_tangent = {0, 0, 2}
	level_spline_point_set_out_tangent(point, {0, 4, 0})
	testing.expect(t, abs(point.in_tangent.y + 2) < 1e-4, "aligned keeps incoming length")

	level_spline_reverse(&spline)
	testing.expect(t, abs(spline.points[0].position.x - 2) < 1e-5, "reverse swaps ends")
	testing.expect(t, abs(spline.points[1].out_tangent.y + 2) < 1e-4, "reverse swaps tangents")
	level_spline_offset(&spline, {1, 2, 3})
	testing.expect(t, abs(spline.points[0].position.x - 3) < 1e-5)
	testing.expect(t, abs(spline.points[1].position.z - 3) < 1e-5)
	testing.expect(t, level_spline_remove_point(&spline, 0))
	testing.expect_value(t, len(spline.points), 1)
	local_splines: [dynamic]LEVEL_SPLINE
	defer level_spline_clear(&local_splines, context.allocator)
	testing.expect(t, level_spline_add_default(&local_splines, {0, 0, 0}, context.allocator) >= 0)
	testing.expect(t, local_splines[0].id != CoreEditor.LEVEL_OBJECT_ID_INVALID)
	testing.expect_value(t, len(local_splines[0].points), 3)
}

@(test)
test_spline_local_space_and_transform_apply :: proc(t: ^testing.T) {
	spline := LEVEL_SPLINE {
		id = 7,
		space = .Local,
		position = {10, 0, 0},
		rotation = quaternion(w = 0.7071068, x = 0, y = 0.7071068, z = 0),
		points = make([dynamic]LEVEL_SPLINE_POINT, 0, 2, context.allocator),
	}
	defer delete(spline.points)
	append(&spline.points,
		spline_test_point({1, 0, 0}, {}, {}),
		spline_test_point({2, 0, 0}, {}, {}),
	)
	sample := level_spline_sample_at(&spline, 0)
	testing.expect(t, abs(sample.position.x - 10) < 1e-3, "local origin applies")
	testing.expect(t, abs(abs(sample.position.z) - 1) < 1e-3, "local rotation applies")

	start := level_spline_clone(&spline, context.allocator)
	defer level_spline_free(&start, context.allocator)
	pivot := level_spline_point_world(&spline, spline.points[0])
	level_spline_transform_apply(
		&spline, start, pivot, {5, 0, 0},
		quaternion(w = 1, x = 0, y = 0, z = 0), {1, 1, 1}, -1,
	)
	world0 := level_spline_point_world(&spline, spline.points[0])
	world1 := level_spline_point_world(&spline, spline.points[1])
	testing.expect(t, abs(world0.x - 15) < 1e-3, "whole spline translate")
	testing.expect(t, abs(world1.x - 15) < 1e-3, "whole spline translate")

	start2 := level_spline_clone(&spline, context.allocator)
	defer level_spline_free(&start2, context.allocator)
	pivot = level_spline_point_world(&spline, spline.points[0])
	level_spline_transform_apply(
		&spline, start2, pivot, {0, 3, 0},
		quaternion(w = 1, x = 0, y = 0, z = 0), {1, 1, 1}, 0,
	)
	moved0 := level_spline_point_world(&spline, spline.points[0])
	moved1 := level_spline_point_world(&spline, spline.points[1])
	testing.expect(t, abs(moved0.y - 3) < 1e-3, "single point translate")
	testing.expect(t, abs(moved1.y) < 1e-5, "other point stays")
}

@(test)
test_spline_multipoint_transform_apply :: proc(t: ^testing.T) {
spline := LEVEL_SPLINE {
	id = 8,
	space = .World,
	rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
	points = make([dynamic]LEVEL_SPLINE_POINT, 0, 3, context.allocator),
}
defer delete(spline.points)
append(&spline.points,
	spline_test_point({0, 0, 0}, {}, {}),
	spline_test_point({5, 0, 0}, {}, {}),
	spline_test_point({10, 0, 0}, {}, {}),
)
start := level_spline_clone(&spline, context.allocator)
defer level_spline_free(&start, context.allocator)
selected := [2]int{0, 2}
level_spline_transform_apply(
	&spline, start, {5, 0, 0}, {0, 2, 0},
	quaternion(w = 1, x = 0, y = 0, z = 0), {1, 1, 1}, -1, selected[:],
)
testing.expect(t, abs(spline.points[0].position.y - 2) < 1e-4, "first selected point moves")
testing.expect(t, abs(spline.points[1].position.y) < 1e-5, "unselected point stays")
testing.expect(t, abs(spline.points[2].position.y - 2) < 1e-4, "last selected point moves")
}

@(test)
test_spline_split_join_kernel :: proc(t: ^testing.T) {
spline := LEVEL_SPLINE {
	id = 9,
	label = "",
	tags = "",
	space = .World,
	rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
	points = make([dynamic]LEVEL_SPLINE_POINT, 0, 4, context.allocator),
}
defer level_spline_free(&spline, context.allocator)
append(&spline.points,
	spline_test_point({0, 0, 0}, {}, {1, 0, 0}),
	spline_test_point({1, 0, 0}, {-1, 0, 0}, {1, 0, 0}),
	spline_test_point({2, 1, 0}, {-1, 0, 0}, {1, 0, 0}),
	spline_test_point({3, 1, 0}, {-1, 0, 0}, {}),
)
_, bad_ok := level_spline_split_at(&spline, 0, 100, context.allocator)
testing.expect(t, !bad_ok, "endpoint split rejected")
second, ok := level_spline_split_at(&spline, 2, 101, context.allocator)
defer level_spline_free(&second, context.allocator)
testing.expect(t, ok, "split succeeds")
if !ok do return
testing.expect_value(t, spline.id, CoreEditor.Level_Object_ID(9))
testing.expect_value(t, second.id, CoreEditor.Level_Object_ID(101))
testing.expect_value(t, len(spline.points), 3)
testing.expect_value(t, len(second.points), 2)
testing.expect(t, abs(second.points[0].position.x - 2) < 1e-4, "second starts at split point")
testing.expect(t, !spline.closed && !second.closed, "split pieces stay open")

testing.expect(t, level_spline_join(&spline, &second, false, context.allocator), "join succeeds")
testing.expect_value(t, len(spline.points), 4)
testing.expect(t, abs(spline.points[3].position.x - 3) < 1e-4, "joined tail keeps position")
testing.expect(t, abs(spline.points[3].position.y - 1) < 1e-4)

closed := spline
closed.closed = true
_, closed_ok := level_spline_split_at(&closed, 1, 102, context.allocator)
testing.expect(t, !closed_ok, "closed split rejected")
}

@(test)
test_spline_multipoint_selection_and_split_undo :: proc(t: ^testing.T) {
sync.mutex_lock(&TEST_SERVICE_MUTEX)
defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

old_ep, old_alloc := test_undo_setup()
defer test_undo_teardown(old_ep, old_alloc)

testing.expect(t, level_spline_add_default_entry() >= 0, "add spline")
spline_id := LEVEL_DOC_VALUE.splines[0].id
_ = level_spline_selection_set(spline_id, 0)
testing.expect(t, level_spline_selection_add_point(spline_id, 2), "add second point")
testing.expect_value(t, level_spline_point_selection_count(), 2)
testing.expect(t, level_spline_point_selected(0) && level_spline_point_selected(2))
testing.expect(t, level_spline_selection_toggle_point(spline_id, 0), "toggle first point off")
testing.expect_value(t, level_spline_point_selection_count(), 1)
testing.expect(t, level_spline_point_selected(2))
testing.expect(t, !level_spline_selection_toggle_point(spline_id, 2), "toggle last point clears")
testing.expect(t, LEVEL.selected_spline_id == CoreEditor.LEVEL_OBJECT_ID_INVALID)

_ = level_spline_selection_set(spline_id, 1)
testing.expect(t, level_spline_split_selected(), "split selected spline")
testing.expect_value(t, len(LEVEL_DOC_VALUE.splines), 2)
testing.expect_value(t, len(TEST_UNDO_STACK), 2)
split_command := TEST_UNDO_STACK[1]
testing.expect(t, split_command.revert(split_command.user), "revert split")
testing.expect_value(t, len(LEVEL_DOC_VALUE.splines), 1)
testing.expect_value(t, len(LEVEL_DOC_VALUE.splines[0].points), 3)
testing.expect(t, split_command.apply(split_command.user), "redo split")
testing.expect_value(t, len(LEVEL_DOC_VALUE.splines), 2)

_ = level_spline_selection_set(spline_id, -1)
testing.expect(t, level_spline_join_selected(), "join nearest spline")
testing.expect_value(t, len(LEVEL_DOC_VALUE.splines), 1)
testing.expect_value(t, len(TEST_UNDO_STACK), 3)
join_command := TEST_UNDO_STACK[2]
testing.expect(t, join_command.revert(join_command.user), "revert join")
testing.expect_value(t, len(LEVEL_DOC_VALUE.splines), 2)
	testing.expect(t, join_command.apply(join_command.user), "redo join")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.splines), 1)
	testing.expect_value(t, len(LEVEL_DOC_VALUE.splines[0].points), 3)
}

@(test)
test_spline_multipoint_delete_undo :: proc(t: ^testing.T) {
sync.mutex_lock(&TEST_SERVICE_MUTEX)
defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

old_ep, old_alloc := test_undo_setup()
defer test_undo_teardown(old_ep, old_alloc)

testing.expect(t, level_spline_add_default_entry() >= 0, "add spline")
spline_id := LEVEL_DOC_VALUE.splines[0].id
_ = level_spline_selection_set(spline_id, 0)
testing.expect(t, level_spline_selection_add_point(spline_id, 2))
testing.expect(t, level_spline_delete_selected_point(), "delete selected points")
testing.expect_value(t, len(LEVEL_DOC_VALUE.splines[0].points), 1)
testing.expect_value(t, len(TEST_UNDO_STACK), 2)
command := TEST_UNDO_STACK[1]
testing.expect(t, command.revert(command.user), "revert point delete")
testing.expect_value(t, len(LEVEL_DOC_VALUE.splines[0].points), 3)
testing.expect(t, command.apply(command.user), "redo point delete")
testing.expect_value(t, len(LEVEL_DOC_VALUE.splines[0].points), 1)
}

@(test)
test_spline_blevel_roundtrip :: proc(t: ^testing.T) {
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

	index := level_spline_add_default(&LEVEL_DOC_VALUE.splines, {1, 2, 3}, context.allocator)
	testing.expect(t, index >= 0)
	spline := &LEVEL_DOC_VALUE.splines[index]
	spline_id := spline.id
	level_string_own(&spline.label, "Ridge Road", context.allocator)
	level_string_own(&spline.tags, "road,ridge", context.allocator)
	spline.closed = true
	spline.space = .Local
	spline.position = {10, 20, 30}
	spline.rotation = quaternion(w = 0.7071068, x = 0, y = 0.7071068, z = 0)
	spline.parent = 123
	spline.points[1].tangent_mode = .Mirrored
	spline.points[1].width = 2.5
	spline.points[1].roll = 0.75
	spline.points[1].out_tangent = {1.5, 2.5, 3.5}

	dir, dir_err := os.temp_directory(context.allocator)
	if dir_err != nil do testing.fail_now(t, "no temp directory")
	defer delete(dir, context.allocator)
	path, join_err := filepath.join({dir, "bf_editor_level_spline_test.blevel"}, context.allocator)
	if join_err != nil do testing.fail_now(t, "could not build a temp path")
	defer {
		delete(path, context.allocator)
		_ = os.remove(path)
	}

	testing.expect(t, level_file_save(path), "save spline")
	level_doc_reset_layers()
	LEVEL_DOC_VALUE.open = true
	testing.expect(t, level_file_load(path), "load spline")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.splines), 1)
	if len(LEVEL_DOC_VALUE.splines) != 1 do return
	loaded := &LEVEL_DOC_VALUE.splines[0]
	testing.expect_value(t, loaded.id, spline_id)
	testing.expect_value(t, loaded.label, "Ridge Road")
	testing.expect_value(t, loaded.tags, "road,ridge")
	testing.expect(t, loaded.closed)
	testing.expect_value(t, loaded.space, LEVEL_SPLINE_SPACE.Local)
	testing.expect_value(t, loaded.position, [3]f32{10, 20, 30})
	testing.expect_value(t, loaded.parent, CoreEditor.Level_Object_ID(123))
	testing.expect_value(t, len(loaded.points), 3)
	point := loaded.points[1]
	testing.expect_value(t, point.tangent_mode, LEVEL_SPLINE_TANGENT_MODE.Mirrored)
	testing.expect(t, abs(point.width - 2.5) < 1e-4)
	testing.expect(t, abs(point.roll - 0.75) < 1e-4)
	testing.expect(t, abs(point.out_tangent.y - 2.5) < 1e-4)
}

@(test)
test_spline_undo_add_edit_delete :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)

	testing.expect(t, level_spline_add_default_entry() >= 0, "add spline")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.splines), 1)
	testing.expect_value(t, len(TEST_UNDO_STACK), 1)
	spline_id := LEVEL_DOC_VALUE.splines[0].id
	command := TEST_UNDO_STACK[0]
	testing.expect(t, command.revert(command.user), "revert add")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.splines), 0)
	testing.expect(t, command.apply(command.user), "redo add")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.splines), 1)
	if len(LEVEL_DOC_VALUE.splines) == 1 {
		testing.expect_value(t, LEVEL_DOC_VALUE.splines[0].id, spline_id)
	}

	_ = level_spline_selection_set(spline_id, -1)
	testing.expect(t, level_spline_extend_selected() >= 0, "extend spline")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.splines[0].points), 4)
	testing.expect_value(t, len(TEST_UNDO_STACK), 2)
	edit := TEST_UNDO_STACK[1]
	testing.expect(t, edit.revert(edit.user), "revert point add")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.splines[0].points), 3)
	testing.expect(t, edit.apply(edit.user), "redo point add")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.splines[0].points), 4)

	testing.expect(t, level_spline_toggle_closed(), "toggle closed")
	testing.expect(t, LEVEL_DOC_VALUE.splines[0].closed)
	testing.expect_value(t, len(TEST_UNDO_STACK), 3)
	closed := TEST_UNDO_STACK[2]
	testing.expect(t, closed.revert(closed.user), "revert close")
	testing.expect(t, !LEVEL_DOC_VALUE.splines[0].closed)
	testing.expect(t, closed.apply(closed.user), "redo close")
	testing.expect(t, LEVEL_DOC_VALUE.splines[0].closed)

	testing.expect(t, level_spline_delete_selected(), "delete spline")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.splines), 0)
	testing.expect_value(t, len(TEST_UNDO_STACK), 4)
	removed := TEST_UNDO_STACK[3]
	testing.expect(t, removed.revert(removed.user), "revert delete")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.splines), 1)
	if len(LEVEL_DOC_VALUE.splines) == 1 {
		testing.expect_value(t, LEVEL_DOC_VALUE.splines[0].id, spline_id)
	}
	testing.expect(t, removed.apply(removed.user), "redo delete")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.splines), 0)
}
