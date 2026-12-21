// PCG ghost preview tests: bounds/spacing/applied content, flags, clipping,
// rejected marks, pipeline/layer tints, budgets, staleness/cleanup and that
// ghosts never mutate committed output or preview points.
package BF_Editor_Level

import "core:fmt"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:sync"
import "core:testing"
import "core:time"

import Core "../../Core"
import CoreEditor "../../Core/Editor"
import EditorJob "../../Core/Editor_Job"
import mth "../../Core/BF_Math"
import NG "../../Modules/BF_UI/facade"

@(private)
pcg_ghost_test_write_graph :: proc(
	t: ^testing.T,
	suffix: string,
	graph: ^NG.Node_Graph,
) -> string {
	text := NG.Graph_Save(graph, true)
	defer delete(text)
	path := pcg_bounds_test_temp_path(t, suffix)
	testing.expect(t, os.write_entire_file(path, transmute([]byte)text) == nil, "write graph")
	return path
}

@(private)
pcg_ghost_test_setup :: proc() -> (old_alloc: mem.Allocator) {
	old_alloc = EXT.allocator
	EXT.allocator = context.allocator
	pcg_bounds_test_setup()
	return
}

@(private)
pcg_ghost_test_teardown :: proc(old_alloc: mem.Allocator) {
	pcg_bounds_test_teardown()
	EXT.allocator = old_alloc
}

pcg_ghost_test_vertex_x_max :: proc(vertices: []Core.Overlay_Line_Vertex) -> f32 {
	if len(vertices) == 0 do return -100000
	result := vertices[0].position.x
	for vertex in vertices do result = max(result, vertex.position.x)
	return result
}

@(test)
test_pcg_ghost_content_and_flags :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_alloc := pcg_ghost_test_setup()
	defer pcg_ghost_test_teardown(old_alloc)

	graph_path := pcg_bounds_test_temp_path(t, "ghost_content.bgraph")
	defer {
		delete(graph_path, context.allocator)
		_ = os.remove(graph_path)
	}
	testing.expect(t, pcg_bounds_test_write_graph(graph_path, 2), "write graph")

	index := level_pcg_generator_add_default(&LEVEL_DOC_VALUE.generators, context.allocator)
	testing.expect(t, index >= 0)
	if index < 0 do return
	record := &LEVEL_DOC_VALUE.generators[index]
	id := record.id
	level_pcg_generator_set_graph_source(record, graph_path, context.allocator)
	record.bounds = mth.AABB{min = {0, 0, 0}, max = {4, 4, 4}}
	record.have_bounds = true
	record.preview_flags = {.Bounds, .Spacing, .Applied, .Excluded, .Density, .Splat_Mask}

	testing.expect(t, level_pcg_evaluate_generator(id, false), "evaluate generator")
	testing.expect_value(t, record.last_status, LEVEL_PCG_STATUS.Ok)
	preview_index := level_pcg_preview_find(id)
	testing.expect(t, preview_index >= 0, "preview installed")
	if preview_index < 0 do return
	preview := &LEVEL_PCG_STATE_VALUE.previews[preview_index]
	testing.expect_value(t, len(preview.points), 9)
	testing.expect_value(t, len(preview.samplers), 1)

	ghost_index := level_pcg_ghost_find(id)
	testing.expect(t, ghost_index >= 0, "ghost assembled")
	if ghost_index < 0 do return
	ghost := &LEVEL_PCG_STATE_VALUE.ghosts[ghost_index]
	testing.expect_value(t, ghost.stats.points_total, 9)
	testing.expect_value(t, ghost.stats.points_shown, 9)
	testing.expect_value(t, ghost.stats.points_clipped, 0)
	testing.expect(t, ghost.stats.spacing_total > 0 && ghost.stats.spacing_shown > 0)
	testing.expect(t, len(ghost.bounds_lines) > 0, "bounds ghost lines")
	testing.expect(t, len(ghost.spacing_lines) > 0, "spacing ghost lines")
	testing.expect(t, len(ghost.applied_lines) > 0, "applied ghost lines")
	testing.expect(t, len(ghost.applied_mesh) > 0, "applied ghost mesh")
	testing.expect(t, !ghost.stale, "fresh ghost is not stale")
	testing.expect_value(t, ghost.source_hash, preview.source_hash)
	testing.expect_value(t, ghost.source_hash, record.last_source_hash)
	testing.expect(t, !ghost.stats.budget_truncated)
	counted := 0
	for entry in ghost.stats.counts do counted += entry.count
	testing.expect_value(t, counted, 9)
	if len(ghost.applied_lines) > 0 {
		testing.expect_value(t, ghost.applied_lines[0].color, level_pcg_ghost_colour(0, 0))
	}

	record.preview_flags = {.Bounds}
	level_pcg_ghost_rebuild(id)
	ghost_index = level_pcg_ghost_find(id)
	if ghost_index >= 0 {
		ghost = &LEVEL_PCG_STATE_VALUE.ghosts[ghost_index]
		testing.expect(t, len(ghost.bounds_lines) > 0)
		testing.expect_value(t, len(ghost.spacing_lines), 0)
		testing.expect_value(t, len(ghost.applied_lines), 0)
		testing.expect_value(t, len(ghost.applied_mesh), 0)
	}

	record.preview_flags = {.Spacing}
	level_pcg_ghost_rebuild(id)
	ghost_index = level_pcg_ghost_find(id)
	if ghost_index >= 0 {
		ghost = &LEVEL_PCG_STATE_VALUE.ghosts[ghost_index]
		testing.expect_value(t, len(ghost.bounds_lines), 0)
		testing.expect(t, len(ghost.spacing_lines) > 0)
		testing.expect_value(t, len(ghost.applied_lines), 0)
	}

	record.preview_flags = {.Applied}
	level_pcg_ghost_rebuild(id)
	ghost_index = level_pcg_ghost_find(id)
	if ghost_index >= 0 {
		ghost = &LEVEL_PCG_STATE_VALUE.ghosts[ghost_index]
		testing.expect_value(t, len(ghost.bounds_lines), 0)
		testing.expect_value(t, len(ghost.spacing_lines), 0)
		testing.expect(t, len(ghost.applied_lines) > 0)
	}

	level_pcg_preview_remove(id)
	testing.expect_value(t, level_pcg_ghost_find(id), -1)
}

@(test)
test_pcg_ghost_clips_and_marks_rejected :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_alloc := pcg_ghost_test_setup()
	defer pcg_ghost_test_teardown(old_alloc)

	graph_path := pcg_bounds_test_temp_path(t, "ghost_clip.bgraph")
	defer {
		delete(graph_path, context.allocator)
		_ = os.remove(graph_path)
	}
	testing.expect(t, pcg_bounds_test_write_graph(graph_path, 4), "write grid graph")

	index := level_pcg_generator_add_default(&LEVEL_DOC_VALUE.generators, context.allocator)
	testing.expect(t, index >= 0)
	if index < 0 do return
	record := &LEVEL_DOC_VALUE.generators[index]
	id := record.id
	level_pcg_generator_set_graph_source(record, graph_path, context.allocator)
	record.bounds = mth.AABB{min = {0, 0, 0}, max = {4, 4, 4}}
	record.have_bounds = true
	record.preview_flags = {.Applied, .Excluded}
	testing.expect(t, level_pcg_evaluate_generator(id, false), "evaluate grid")

	// Shrink the bounds without re-evaluating: the old points are now clipped.
	record.bounds = mth.AABB{min = {0, 0, 0}, max = {4, 2, 2}}
	level_pcg_ghost_rebuild(id)
	ghost_index := level_pcg_ghost_find(id)
	testing.expect(t, ghost_index >= 0)
	if ghost_index >= 0 {
		ghost := &LEVEL_PCG_STATE_VALUE.ghosts[ghost_index]
		testing.expect_value(t, ghost.stats.points_total, 4)
		testing.expect_value(t, ghost.stats.points_clipped, 2)
		testing.expect_value(t, ghost.stats.points_shown, 2)
		testing.expect_value(t, ghost.stats.points_excluded, 2)
		testing.expect(t, len(ghost.applied_lines) > 12, "clipped marks drawn")
	}

	// Without the Excluded toggle the clipped points are counted but not drawn.
	record.preview_flags = {.Applied}
	level_pcg_ghost_rebuild(id)
	ghost_index = level_pcg_ghost_find(id)
	if ghost_index >= 0 {
		ghost := &LEVEL_PCG_STATE_VALUE.ghosts[ghost_index]
		testing.expect_value(t, ghost.stats.points_clipped, 2)
		testing.expect_value(t, ghost.stats.points_excluded, 0)
		testing.expect_value(t, len(ghost.applied_lines), 12)
	}

	// Height-filter rejections are recorded by evaluation and marked by the ghost.
	graph := pcg_test_model()
	defer NG.Graph_Free_Storage(&graph)
	grid := NG.Graph_Add_Typed_Node(&graph, "Terrain Grid", {0, 0})
	filter := NG.Graph_Add_Typed_Node(&graph, "Height Filter", {220, 0})
	output := NG.Graph_Add_Typed_Node(&graph, LEVEL_PCG_OUTPUT_TYPE, {440, 0})
	NG.Graph_Set_Config_Value(&graph, grid, "Spacing", NG.Graph_Value(f32(1)))
	NG.Graph_Set_Config_Value(&graph, filter, "Min", NG.Graph_Value(f32(10)))
	testing.expect(t, pcg_test_wire(t, &graph, grid, "Points", filter, "Points").index != 0)
	testing.expect(t, pcg_test_wire(t, &graph, filter, "Points", output, "Points").index != 0)
	reject_path := pcg_ghost_test_write_graph(t, "ghost_reject.bgraph", &graph)
	defer {
		delete(reject_path, context.allocator)
		_ = os.remove(reject_path)
	}

	level_pcg_generator_set_graph_source(record, reject_path, context.allocator)
	record.bounds = mth.AABB{min = {0, 0, 0}, max = {2, 2, 2}}
	record.have_bounds = true
	record.preview_flags = {.Excluded}
	testing.expect(t, level_pcg_evaluate_generator(id, false), "evaluate rejected graph")
	preview_index := level_pcg_preview_find(id)
	testing.expect(t, preview_index >= 0)
	if preview_index >= 0 {
		preview := &LEVEL_PCG_STATE_VALUE.previews[preview_index]
		testing.expect_value(t, len(preview.points), 0)
		testing.expect_value(t, len(preview.rejected), 9)
	}
	ghost_index = level_pcg_ghost_find(id)
	if ghost_index >= 0 {
		ghost := &LEVEL_PCG_STATE_VALUE.ghosts[ghost_index]
		testing.expect_value(t, ghost.stats.rejected_total, 9)
		testing.expect_value(t, ghost.stats.rejected_shown, 9)
		testing.expect_value(t, len(ghost.applied_lines), 54)
	}
	record.preview_flags = {.Applied}
	level_pcg_ghost_rebuild(id)
	ghost_index = level_pcg_ghost_find(id)
	if ghost_index >= 0 {
		ghost := &LEVEL_PCG_STATE_VALUE.ghosts[ghost_index]
		testing.expect_value(t, ghost.stats.rejected_total, 9)
		testing.expect_value(t, ghost.stats.rejected_shown, 0)
		testing.expect_value(t, len(ghost.applied_lines), 0)
	}
}

@(test)
test_pcg_ghost_tints_budget_and_no_mutation :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_alloc := pcg_ghost_test_setup()
	defer pcg_ghost_test_teardown(old_alloc)

	testing.expect(t, level_pcg_ghost_colour(0, 0) != level_pcg_ghost_colour(1, 0))
	testing.expect(t, level_pcg_ghost_colour(0, 0) != level_pcg_ghost_colour(0, 1))

	graph_path := pcg_bounds_test_temp_path(t, "ghost_budget.bgraph")
	defer {
		delete(graph_path, context.allocator)
		_ = os.remove(graph_path)
	}
	testing.expect(t, pcg_bounds_test_write_graph(graph_path, 1), "write dense graph")

	index := level_pcg_generator_add_default(&LEVEL_DOC_VALUE.generators, context.allocator)
	testing.expect(t, index >= 0)
	if index < 0 do return
	record := &LEVEL_DOC_VALUE.generators[index]
	id := record.id
	level_pcg_generator_set_graph_source(record, graph_path, context.allocator)
	record.bounds = mth.AABB{min = {0, 0, 0}, max = {39, 4, 39}}
	record.have_bounds = true
	record.preview_flags = {.Applied, .Splat_Mask}
	append(&record.committed, LEVEL_PCG_COMMITTED_ENTITY{
		stable_id = CoreEditor.Level_Object_ID(0xCAFE),
		entity_index = 7,
	})
	testing.expect(t, level_pcg_evaluate_generator(id, false), "evaluate dense graph")

	preview_index := level_pcg_preview_find(id)
	testing.expect(t, preview_index >= 0)
	if preview_index < 0 do return
	preview := &LEVEL_PCG_STATE_VALUE.previews[preview_index]
	testing.expect_value(t, len(preview.points), 1600)
	saved_first_position := preview.points[0].position
	saved_last_id := preview.points[len(preview.points) - 1].id

	ghost_index := level_pcg_ghost_find(id)
	testing.expect(t, ghost_index >= 0)
	if ghost_index < 0 do return
	ghost := &LEVEL_PCG_STATE_VALUE.ghosts[ghost_index]
	testing.expect_value(t, ghost.stats.points_total, 1600)
	testing.expect(t, ghost.stats.points_shown > 0 &&
		ghost.stats.points_shown <= LEVEL_PCG_GHOST_APPLIED_POINT_BUDGET)
	testing.expect(t, ghost.stats.budget_truncated, "dense bounds report budget truncation")
	testing.expect(t, len(ghost.applied_lines) <= LEVEL_PCG_GHOST_LINE_CAP)
	testing.expect(t, len(ghost.applied_mesh) <= LEVEL_PCG_GHOST_MESH_CAP)

	// Give the preview two distinct pipeline/layer groups and check tints/stats.
	for &point, i in preview.points {
		if i < 800 {
			point.pipeline = 1
			point.layer = 2
		} else {
			point.pipeline = 2
			point.layer = 3
		}
	}
	level_pcg_ghost_rebuild(id)
	ghost_index = level_pcg_ghost_find(id)
	if ghost_index >= 0 {
		ghost = &LEVEL_PCG_STATE_VALUE.ghosts[ghost_index]
		testing.expect_value(t, len(ghost.stats.counts), 2)
		if len(ghost.stats.counts) == 2 {
			testing.expect_value(t, ghost.stats.counts[0].pipeline, u16(1))
			testing.expect_value(t, ghost.stats.counts[0].layer, u8(2))
			testing.expect_value(t, ghost.stats.counts[0].count, 800)
			testing.expect_value(t, ghost.stats.counts[1].pipeline, u16(2))
			testing.expect_value(t, ghost.stats.counts[1].layer, u8(3))
			testing.expect_value(t, ghost.stats.counts[1].count, 800)
		}
		seen_first := false
		seen_second := false
		first_color := level_pcg_ghost_colour(1, 2)
		second_color := level_pcg_ghost_colour(2, 3)
		for vertex in ghost.applied_lines {
			if vertex.color == first_color do seen_first = true
			if vertex.color == second_color do seen_second = true
		}
		testing.expect(t, seen_first && seen_second, "pipeline/layer tints applied")
		first_len := len(ghost.applied_lines)
		first_last_position := ghost.applied_lines[first_len - 1].position
		level_pcg_ghost_rebuild(id)
		ghost_index = level_pcg_ghost_find(id)
		if ghost_index >= 0 {
			ghost = &LEVEL_PCG_STATE_VALUE.ghosts[ghost_index]
			testing.expect_value(t, len(ghost.applied_lines), first_len)
			testing.expect_value(t, ghost.applied_lines[len(ghost.applied_lines) - 1].position, first_last_position)
		}
	}

	// Ghost assembly never touches committed mappings or preview point data.
	testing.expect_value(t, len(record.committed), 1)
	if len(record.committed) == 1 {
		testing.expect_value(t, record.committed[0].stable_id, CoreEditor.Level_Object_ID(0xCAFE))
		testing.expect_value(t, record.committed[0].entity_index, u32(7))
	}
	preview_index = level_pcg_preview_find(id)
	if preview_index >= 0 {
		preview = &LEVEL_PCG_STATE_VALUE.previews[preview_index]
		testing.expect_value(t, len(preview.points), 1600)
		testing.expect_value(t, preview.points[0].position, saved_first_position)
		testing.expect_value(t, preview.points[len(preview.points) - 1].id, saved_last_id)
	}
}

@(test)
test_pcg_ghost_drag_debounce_and_cleanup :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_alloc := pcg_ghost_test_setup()
	defer pcg_ghost_test_teardown(old_alloc)

	graph_path := pcg_bounds_test_temp_path(t, "ghost_drag.bgraph")
	defer {
		delete(graph_path, context.allocator)
		_ = os.remove(graph_path)
	}
	testing.expect(t, pcg_bounds_test_write_graph(graph_path, 4), "write graph")

	index := level_pcg_generator_add_default(&LEVEL_DOC_VALUE.generators, context.allocator)
	testing.expect(t, index >= 0)
	if index < 0 do return
	record := &LEVEL_DOC_VALUE.generators[index]
	id := record.id
	level_pcg_generator_set_graph_source(record, graph_path, context.allocator)
	record.bounds = mth.AABB{min = {0, 0, 0}, max = {4, 4, 4}}
	record.have_bounds = true
	record.preview_flags = {.Bounds, .Spacing, .Applied}
	testing.expect(t, level_pcg_selection_set(id))
	testing.expect(t, level_pcg_evaluate_generator(id, false), "evaluate initial")
	ghost_index := level_pcg_ghost_find(id)
	testing.expect(t, ghost_index >= 0)
	if ghost_index < 0 do return
	first_spacing := len(LEVEL_PCG_STATE_VALUE.ghosts[ghost_index].spacing_lines)

	// A live drag updates bounds/spacing geometry immediately and queues a job.
	record.bounds = mth.AABB{min = {0, 0, 0}, max = {8, 4, 4}}
	level_pcg_ghost_mark_dirty(id)
	ghost_index = level_pcg_ghost_find(id)
	testing.expect(t, ghost_index >= 0)
	if ghost_index >= 0 {
		ghost := &LEVEL_PCG_STATE_VALUE.ghosts[ghost_index]
		testing.expect(t, ghost.stale && ghost.dragging, "ghost marked stale while dragging")
		testing.expect(t, abs(pcg_ghost_test_vertex_x_max(ghost.bounds_lines[:]) - 8) < 1e-3)
		testing.expect(t, len(ghost.spacing_lines) > first_spacing, "spacing ghost follows drag")
	}
	testing.expect(t, len(LEVEL_PCG_STATE_VALUE.ghost_dirty) == 1)
	level_pcg_ghost_debounce_step()
	testing.expect(t, len(LEVEL_PCG_STATE_VALUE.ghost_dirty) == 1, "debounce holds the job")

	time.sleep(150 * time.Millisecond)
	level_pcg_ghost_debounce_step()
	for _ in 0 ..< 100 {
		level_pcg_step(nil, 0)
		ghost_index = level_pcg_ghost_find(id)
		if ghost_index >= 0 && !LEVEL_PCG_STATE_VALUE.ghosts[ghost_index].stale do break
		if job := level_pcg_job_find(id); job == nil || !EditorJob.editor_job_running(&job.job) do break
		time.sleep(10 * time.Millisecond)
	}
	ghost_index = level_pcg_ghost_find(id)
	testing.expect(t, ghost_index >= 0)
	if ghost_index >= 0 {
		ghost := &LEVEL_PCG_STATE_VALUE.ghosts[ghost_index]
		testing.expect(t, !ghost.stale, "debounced evaluation refreshes the ghost")
		testing.expect_value(t, ghost.stats.points_total, 6)
	}
	preview_index := level_pcg_preview_find(id)
	if preview_index >= 0 {
		testing.expect_value(t, len(LEVEL_PCG_STATE_VALUE.previews[preview_index].points), 6)
	}

	level_pcg_generator_remove_at(&LEVEL_DOC_VALUE.generators, index, context.allocator)
	level_pcg_step(nil, 0)
	testing.expect_value(t, level_pcg_ghost_find(id), -1)
	testing.expect_value(t, len(LEVEL_PCG_STATE_VALUE.ghosts), 0)
	level_pcg_ghosts_clear()
	testing.expect_value(t, len(LEVEL_PCG_STATE_VALUE.ghosts), 0)
}
