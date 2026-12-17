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

@(test)
test_spline_branch_kernel_and_network :: proc(t: ^testing.T) {
	LEVEL_NEXT_OBJECT_ID = 0
	defer LEVEL_NEXT_OBJECT_ID = 0
	a := LEVEL_SPLINE {
		id = 201,
		space = .World,
		rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
		points = make([dynamic]LEVEL_SPLINE_POINT, 0, 3, context.allocator),
	}
	defer level_spline_free(&a, context.allocator)
	b := LEVEL_SPLINE {
		id = 202,
		space = .Local,
		position = {20, 0, 0},
		rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
		points = make([dynamic]LEVEL_SPLINE_POINT, 0, 3, context.allocator),
	}
	defer level_spline_free(&b, context.allocator)
	c := LEVEL_SPLINE {
		id = 203,
		space = .World,
		rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
		points = make([dynamic]LEVEL_SPLINE_POINT, 0, 2, context.allocator),
	}
	defer level_spline_free(&c, context.allocator)
	append(&a.points,
		spline_test_point({0, 0, 0}, {}, {}),
		spline_test_point({5, 0, 0}, {}, {}),
		spline_test_point({10, 0, 0}, {}, {}),
	)
	append(&b.points,
		spline_test_point({0, 0, 0}, {}, {}),
		spline_test_point({0, 5, 0}, {}, {}),
		spline_test_point({0, 10, 0}, {}, {}),
	)
	append(&c.points,
		spline_test_point({30, 0, 0}, {}, {}),
		spline_test_point({35, 0, 0}, {}, {}),
	)
	splines := [3]LEVEL_SPLINE{a, b, c}
	branches: [dynamic]LEVEL_SPLINE_BRANCH
	defer delete(branches)

	_, ok := level_spline_branch_add(&branches, splines[:], a.id, 2, b.id, 0, context.allocator)
	testing.expect(t, ok, "add branch")
	testing.expect(t, len(branches) == 1 && branches[0].id != CoreEditor.LEVEL_OBJECT_ID_INVALID)
	welded := level_spline_point_world(&splines[1], splines[1].points[0])
	testing.expect(t, abs(welded.x - 10) < 1e-4 && abs(welded.y) < 1e-4, "branch welds points in world space")

	_, duplicate := level_spline_branch_add(&branches, splines[:], b.id, 0, a.id, 2, context.allocator)
	testing.expect(t, !duplicate, "reversed duplicate rejected")
	_, self := level_spline_branch_add(&branches, splines[:], a.id, 1, a.id, 1, context.allocator)
	testing.expect(t, !self, "self branch rejected")
	_, missing := level_spline_branch_add(&branches, splines[:], 999, 0, c.id, 0, context.allocator)
	testing.expect(t, !missing, "missing spline rejected")
	_, range_bad := level_spline_branch_add(&branches, splines[:], a.id, 99, c.id, 0, context.allocator)
	testing.expect(t, !range_bad, "out of range point rejected")

	_, second_ok := level_spline_branch_add(&branches, splines[:], b.id, 2, c.id, 0, context.allocator)
	testing.expect(t, second_ok, "add second branch")
	welded_c := level_spline_point_world(&splines[2], splines[2].points[0])
	testing.expect(t, abs(welded_c.x - 20) < 1e-4 && abs(welded_c.y - 10) < 1e-4, "second branch welds")

	network := level_spline_branch_collect_network(splines[:], branches[:], a.id, 2, context.allocator)
	defer delete(network)
	testing.expect_value(t, len(network), len(a.points) + len(b.points) + len(c.points))
	contains_c := false
	for anchor in network {
		if anchor.spline_id == c.id && anchor.point == 1 do contains_c = true
	}
	testing.expect(t, contains_c, "network walk crosses splines")

	splines[0].points[2].position = {15, 0, 0}
	updated := level_spline_branch_propagate(splines[:], branches[:], a.id, 2, nil, false)
	testing.expect_value(t, updated, 1)
	moved_b := level_spline_point_world(&splines[1], splines[1].points[0])
	testing.expect(t, abs(moved_b.x - 15) < 1e-4, "propagate moves welded local-space point")
	untouched_b2 := level_spline_point_world(&splines[1], splines[1].points[2])
	testing.expect(t, abs(untouched_b2.x - 20) < 1e-4 && abs(untouched_b2.y - 10) < 1e-4, "other points stay")

	splines[1].points[2].position = {0, 20, 0}
	updated = level_spline_branch_propagate(splines[:], branches[:], b.id, 2, nil, false)
	testing.expect_value(t, updated, 1)
	moved_c := level_spline_point_world(&splines[2], splines[2].points[0])
	testing.expect(t, abs(moved_c.x - 20) < 1e-4 && abs(moved_c.y - 20) < 1e-4, "propagate follows second branch")

	testing.expect_value(t, level_spline_branch_remove_incident(&branches, a.id, 2), 1)
	testing.expect_value(t, len(branches), 1)
	testing.expect_value(t, level_spline_branch_remove_for_spline(&branches, c.id), 1)
	testing.expect_value(t, len(branches), 0)
}

@(test)
test_spline_branch_authoring_and_undo :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)

	testing.expect(t, level_spline_add_default_entry() >= 0, "add first spline")
	testing.expect(t, level_spline_add_default_entry() >= 0, "add second spline")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.splines), 2)
	a_id := LEVEL_DOC_VALUE.splines[0].id
	b_id := LEVEL_DOC_VALUE.splines[1].id
	a_anchor := LEVEL_DOC_VALUE.splines[0].points[2].position
	LEVEL_DOC_VALUE.splines[1].points[0].position = a_anchor + {0.5, 0, 0}
	original_b_position := LEVEL_DOC_VALUE.splines[1].points[0].position

	testing.expect(t, level_spline_selection_set(b_id, 0), "select B point 0")
	testing.expect(t, level_spline_branch_connect_selected(), "connect nearest point")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.spline_branches), 1)
	testing.expect_value(t, len(TEST_UNDO_STACK), 3)
	branch := LEVEL_DOC_VALUE.spline_branches[0]
	testing.expect_value(t, branch.from_spline, b_id)
	testing.expect_value(t, branch.from_point, 0)
	testing.expect_value(t, branch.to_spline, a_id)
	testing.expect_value(t, branch.to_point, 2)
	welded := LEVEL_DOC_VALUE.splines[1].points[0].position
	testing.expect_value(t, welded, a_anchor)

	connect_cmd := TEST_UNDO_STACK[2]
	testing.expect(t, connect_cmd.revert(connect_cmd.user), "revert connect")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.spline_branches), 0)
	testing.expect_value(t, LEVEL_DOC_VALUE.splines[1].points[0].position, original_b_position)
	testing.expect(t, connect_cmd.apply(connect_cmd.user), "redo connect")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.spline_branches), 1)
	testing.expect_value(t, LEVEL_DOC_VALUE.splines[1].points[0].position, a_anchor)

	testing.expect(t, level_spline_selection_set(b_id, 0))
	testing.expect(t, level_spline_branch_disconnect_selected(), "disconnect")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.spline_branches), 0)
	testing.expect_value(t, len(TEST_UNDO_STACK), 4)
	disconnect_cmd := TEST_UNDO_STACK[3]
	testing.expect(t, disconnect_cmd.revert(disconnect_cmd.user), "revert disconnect")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.spline_branches), 1)
	testing.expect(t, disconnect_cmd.apply(disconnect_cmd.user), "redo disconnect")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.spline_branches), 0)

	testing.expect(t, level_spline_selection_set(a_id, 2))
	new_index, branched := level_spline_branch_selected()
	testing.expect(t, branched, "branch spline")
	testing.expect(t, new_index >= 0)
	testing.expect_value(t, len(LEVEL_DOC_VALUE.splines), 3)
	testing.expect_value(t, len(LEVEL_DOC_VALUE.spline_branches), 1)
	if branched {
		new_id := LEVEL_DOC_VALUE.splines[new_index].id
		new_branch := LEVEL_DOC_VALUE.spline_branches[0]
		testing.expect_value(t, new_branch.from_spline, a_id)
		testing.expect_value(t, new_branch.from_point, 2)
		testing.expect_value(t, new_branch.to_spline, new_id)
		testing.expect_value(t, new_branch.to_point, 0)
		new_start := level_spline_point_world(
			&LEVEL_DOC_VALUE.splines[new_index], LEVEL_DOC_VALUE.splines[new_index].points[0],
		)
		testing.expect(t, abs(new_start.x - a_anchor.x) < 1e-4 && abs(new_start.y - a_anchor.y) < 1e-4,
			"branch spline starts at anchor")
	}
	testing.expect_value(t, len(TEST_UNDO_STACK), 5)
	branch_cmd := TEST_UNDO_STACK[4]
	testing.expect(t, branch_cmd.revert(branch_cmd.user), "revert branch spline")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.splines), 2)
	testing.expect_value(t, len(LEVEL_DOC_VALUE.spline_branches), 0)
	testing.expect(t, branch_cmd.apply(branch_cmd.user), "redo branch spline")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.splines), 3)
	testing.expect_value(t, len(LEVEL_DOC_VALUE.spline_branches), 1)
}

@(test)
test_spline_branch_remap_join_split_delete_undo :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_ep, old_alloc := test_undo_setup()
	defer test_undo_teardown(old_ep, old_alloc)

	_ = level_spline_add_default(&LEVEL_DOC_VALUE.splines, {0, 0, 0}, EXT.allocator)
	_ = level_spline_add_default(&LEVEL_DOC_VALUE.splines, {0, 0, 20}, EXT.allocator)
	a_id := LEVEL_DOC_VALUE.splines[0].id
	b_id := LEVEL_DOC_VALUE.splines[1].id
	testing.expect(t, level_spline_selection_set(a_id, 1), "select A point 1")
	_, baseline_added := level_spline_branch_add(
		&LEVEL_DOC_VALUE.spline_branches,
		LEVEL_DOC_VALUE.splines[:],
		a_id, 2, b_id, 2, EXT.allocator,
	)
	testing.expect(t, baseline_added, "add baseline branch")

	// Reverse reorders a spline's points and remaps branch indices.
	_ = level_spline_selection_set(a_id, -1)
	testing.expect(t, level_spline_reverse_selected(), "reverse with branch")
	testing.expect_value(t, LEVEL_DOC_VALUE.spline_branches[0].from_point, 0)
	reverse_cmd := TEST_UNDO_STACK[len(TEST_UNDO_STACK) - 1]
	testing.expect(t, reverse_cmd.revert(reverse_cmd.user))
	testing.expect_value(t, LEVEL_DOC_VALUE.spline_branches[0].from_point, 2)
	testing.expect(t, reverse_cmd.apply(reverse_cmd.user))
	testing.expect(t, reverse_cmd.revert(reverse_cmd.user))

	// Split retargets branch points after the split index to the new spline.
	_ = level_spline_selection_set(a_id, 1)
	testing.expect(t, level_spline_split_selected(), "split with branch")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.splines), 3)
	new_id := LEVEL_DOC_VALUE.splines[2].id
	testing.expect_value(t, LEVEL_DOC_VALUE.spline_branches[0].from_spline, new_id)
	testing.expect_value(t, LEVEL_DOC_VALUE.spline_branches[0].from_point, 1)
	split_cmd := TEST_UNDO_STACK[len(TEST_UNDO_STACK) - 1]
	testing.expect(t, split_cmd.revert(split_cmd.user))
	testing.expect_value(t, LEVEL_DOC_VALUE.spline_branches[0].from_spline, a_id)
	testing.expect_value(t, LEVEL_DOC_VALUE.spline_branches[0].from_point, 2)
	testing.expect(t, split_cmd.apply(split_cmd.user))
	testing.expect_value(t, LEVEL_DOC_VALUE.spline_branches[0].from_spline, new_id)
	testing.expect(t, split_cmd.revert(split_cmd.user))

	// Join retargets the removed spline's branches onto the target spline.
	_ = level_spline_selection_set(a_id, -1)
	testing.expect(t, level_spline_join_selected(), "join with branch")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.splines), 1)
	testing.expect_value(t, LEVEL_DOC_VALUE.spline_branches[0].to_spline, a_id)
	testing.expect_value(t, LEVEL_DOC_VALUE.spline_branches[0].to_point, 2)
	join_cmd := TEST_UNDO_STACK[len(TEST_UNDO_STACK) - 1]
	testing.expect(t, join_cmd.revert(join_cmd.user))
	testing.expect_value(t, LEVEL_DOC_VALUE.spline_branches[0].to_spline, b_id)
	testing.expect_value(t, LEVEL_DOC_VALUE.spline_branches[0].to_point, 2)
	testing.expect(t, join_cmd.apply(join_cmd.user))
	testing.expect(t, join_cmd.revert(join_cmd.user))

	// Deleting a point prunes incident branches; deleting a spline prunes links.
	_ = level_spline_selection_set(b_id, 2)
	testing.expect(t, level_spline_delete_selected_point(), "delete branch point")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.spline_branches), 0)
	point_cmd := TEST_UNDO_STACK[len(TEST_UNDO_STACK) - 1]
	testing.expect(t, point_cmd.revert(point_cmd.user))
	testing.expect_value(t, len(LEVEL_DOC_VALUE.spline_branches), 1)
	testing.expect_value(t, len(LEVEL_DOC_VALUE.splines[1].points), 3)
	testing.expect(t, point_cmd.apply(point_cmd.user))
	testing.expect(t, point_cmd.revert(point_cmd.user))

	_ = level_spline_selection_set(a_id, -1)
	testing.expect(t, level_spline_delete_selected(), "delete branched spline")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.spline_branches), 0)
	delete_cmd := TEST_UNDO_STACK[len(TEST_UNDO_STACK) - 1]
	testing.expect(t, delete_cmd.revert(delete_cmd.user))
	testing.expect_value(t, len(LEVEL_DOC_VALUE.splines), 2)
	testing.expect_value(t, len(LEVEL_DOC_VALUE.spline_branches), 1)
	testing.expect(t, delete_cmd.apply(delete_cmd.user))
}

@(test)
test_spline_branch_blevel_roundtrip :: proc(t: ^testing.T) {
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

	_ = level_spline_add_default(&LEVEL_DOC_VALUE.splines, {0, 0, 0}, context.allocator)
	_ = level_spline_add_default(&LEVEL_DOC_VALUE.splines, {0, 0, 10}, context.allocator)
	first_id := LEVEL_DOC_VALUE.splines[0].id
	second_id := LEVEL_DOC_VALUE.splines[1].id
	_, added := level_spline_branch_add(
		&LEVEL_DOC_VALUE.spline_branches,
		LEVEL_DOC_VALUE.splines[:],
		first_id, 2, second_id, 0, context.allocator,
	)
	testing.expect(t, added, "add branch for save")
	branch_id := LEVEL_DOC_VALUE.spline_branches[0].id

	dir, dir_err := os.temp_directory(context.allocator)
	if dir_err != nil do testing.fail_now(t, "no temp directory")
	defer delete(dir, context.allocator)
	path, join_err := filepath.join({dir, "bf_editor_level_spline_branch_test.blevel"}, context.allocator)
	if join_err != nil do testing.fail_now(t, "could not build a temp path")
	defer {
		delete(path, context.allocator)
		_ = os.remove(path)
	}

	testing.expect(t, level_file_save(path), "save branch")
	level_doc_reset_layers()
	LEVEL_DOC_VALUE.open = true
	testing.expect(t, level_file_load(path), "load branch")
	testing.expect_value(t, len(LEVEL_DOC_VALUE.splines), 2)
	testing.expect_value(t, len(LEVEL_DOC_VALUE.spline_branches), 1)
	if len(LEVEL_DOC_VALUE.spline_branches) == 1 {
		branch := LEVEL_DOC_VALUE.spline_branches[0]
		testing.expect_value(t, branch.id, branch_id)
		testing.expect_value(t, branch.from_spline, first_id)
		testing.expect_value(t, branch.from_point, 2)
		testing.expect_value(t, branch.to_spline, second_id)
		testing.expect_value(t, branch.to_point, 0)
	}
}
