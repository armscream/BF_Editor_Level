// Engine/src/Extensions/BF_Editor_Level/Material_Bake.odin
//
// Rebakes a saved Material `.bgraph` into the shared `materials/materials.bmat`
// container and asks the renderer to refresh the material slots in place. The
// bake runs on a persistent Editor_Job; the editor step applies the result on
// the UI thread. This is the bridge between the editable graph and the flat
// material data the geometry shaders still consume.
package BF_Editor_Level

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:mem/virtual"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:time"

import EditorJob "../../Core/Editor_Job"
import formats "../../Shared/Asset_Formats"

LEVEL_MATERIAL_BAKE_SYSTEM_NAME :: "BF_Editor_Level.MaterialBakeStep"

@(private)
level_material_file_bake_roots :: proc(
	allocator := context.temp_allocator,
) -> (canonical, live: string, ok: bool) {
	ps := EXT.settings
	asset_root := "import"
	if ps != nil && len(ps.asset_root) > 0 do asset_root = ps.asset_root

	canonical = ""
	if filepath.is_abs(asset_root) {
		canonical = strings.clone(asset_root, allocator)
	} else if root, root_ok := level_project_root(allocator); root_ok {
		defer delete(root, allocator)
		if joined, join_err := filepath.join({root, asset_root}, allocator); join_err == nil {
			canonical = joined
		}
	}

	live = ""
	if ps != nil && len(ps.asset_root_absolute) > 0 {
		live = strings.clone(ps.asset_root_absolute, allocator)
	}
	if len(live) == 0 {
		if len(canonical) == 0 do return "", "", false
		live = strings.clone(canonical, allocator)
	}
	if len(canonical) == 0 || (!os.is_directory(canonical) && !level_material_same_path(canonical, live)) {
		if len(canonical) > 0 do delete(canonical, allocator)
		canonical = strings.clone(live, allocator)
	}
	return canonical, live, true
}

@(private)
level_material_file_bmat_path :: proc(
	asset_root: string,
	allocator := context.temp_allocator,
) -> string {
	path, err := filepath.join({asset_root, "materials", "materials.bmat"}, allocator)
	if err != nil do return ""
	return path
}

@(private)
LEVEL_MATERIAL_BAKE_RESULT :: struct {
	ok:            bool,
	cancelled:     bool,
	status:        string, // owned; emitted when the bake fails
	log:           string, // owned; emitted on apply
	bake_name:     string, // owned
	target_name:   string, // owned
	reload_source: string, // owned
	mirror_failed: bool,
}

@(private)
level_material_bake_result_destroy :: proc(result: ^LEVEL_MATERIAL_BAKE_RESULT, allocator: mem.Allocator) {
	if result == nil do return
	if len(result.status) > 0 do delete(result.status, allocator)
	if len(result.log) > 0 do delete(result.log, allocator)
	if len(result.bake_name) > 0 do delete(result.bake_name, allocator)
	if len(result.target_name) > 0 do delete(result.target_name, allocator)
	if len(result.reload_source) > 0 do delete(result.reload_source, allocator)
	result^ = {}
}

// level_material_bake_execute performs the whole bake against the filesystem
// and returns the outcome. It touches no UI or editor state, so it runs on the
// job worker (or inline as a fallback).
@(private)
level_material_bake_execute :: proc(
	graph_path, canonical, live: string,
	allocator: mem.Allocator,
	cancel: ^b32 = nil,
) -> (result: LEVEL_MATERIAL_BAKE_RESULT) {
	saved_context := context
	context = runtime.default_context()
	context.allocator = allocator
	scratch: virtual.Arena
	if virtual.arena_init_growing(&scratch) != nil {
		result.status = strings.clone(
			"Bake failed: the bake scratch allocator could not be created.", allocator,
		)
		context = saved_context
		return
	}
	context.temp_allocator = virtual.arena_allocator(&scratch)
	defer {
		virtual.arena_destroy(&scratch)
		context = saved_context
	}

	if len(graph_path) == 0 do return
	if cancel != nil && sync.atomic_load(cancel) != false {
		result.cancelled = true
		return
	}

	data, read_err := os.read_entire_file(graph_path, allocator)
	if read_err != nil {
		result.status = strings.clone("Bake failed: the saved graph could not be read.", allocator)
		result.log = fmt.aprintf(
			"material graph: could not read %s for baking\n", graph_path,
			allocator = allocator,
		)
		return
	}
	defer delete(data, allocator)

	meta := formats.material_graph_metadata_parse(string(data), allocator)
	defer formats.material_graph_metadata_destroy(&meta, allocator)
	container_rel := strings.trim_space(meta.container)

	if cancel != nil && sync.atomic_load(cancel) != false {
		result.cancelled = true
		return
	}
	fallback_name := strings.trim_space(filepath.stem(filepath.base(graph_path)))
	bake := formats.material_graph_bake_text(string(data), fallback_name, allocator)
	defer formats.material_graph_bake_destroy(&bake, allocator)
	if !bake.ok {
		result.status = fmt.aprintf("Bake failed: %s", bake.message, allocator = allocator)
		result.log = fmt.aprintf(
			"material graph: bake failed: %s\n", bake.message, allocator = allocator,
		)
		return
	}
	if cancel != nil && sync.atomic_load(cancel) != false {
		result.cancelled = true
		return
	}

	input := formats.bmat_material_input_from_graph_source(&bake.source)

	canonical_bmat: string
	live_bmat: string
	if len(container_rel) > 0 {
		if joined, join_err := filepath.join({canonical, container_rel}, context.temp_allocator);
		   join_err == nil {
			canonical_bmat = joined
		}
		if joined, join_err := filepath.join({live, container_rel}, context.temp_allocator);
		   join_err == nil {
			live_bmat = joined
		}
		result.reload_source = strings.clone(container_rel, allocator)
	} else {
		canonical_bmat = level_material_file_bmat_path(canonical, context.temp_allocator)
		live_bmat = level_material_file_bmat_path(live, context.temp_allocator)
		result.reload_source = strings.clone("materials/materials.bmat", allocator)
	}
	result.target_name = strings.clone(filepath.base(result.reload_source), allocator)
	result.bake_name = strings.clone(bake.source.name, allocator)

	if len(canonical_bmat) == 0 ||
	   !formats.bmat_file_upsert_material(canonical_bmat, input, allocator) {
		result.status = fmt.aprintf(
			"Bake: %s could not be written.", result.target_name, allocator = allocator,
		)
		result.log = fmt.aprintf(
			"material graph: could not update %s\n", canonical_bmat, allocator = allocator,
		)
		return
	}

	if !level_material_same_path(canonical, live) {
		if len(live_bmat) == 0 ||
		   !formats.bmat_file_upsert_material(live_bmat, input, allocator) {
			result.mirror_failed = true
			result.log = fmt.aprintf(
				"material graph: could not mirror %s into %s\n",
				result.target_name, live_bmat,
				allocator = allocator,
			)
		}
	}
	result.ok = true
	return
}

// level_material_bake_apply_result surfaces the bake outcome and queues the
// renderer material reload. Runs on the UI thread.
@(private)
level_material_bake_apply_result :: proc(result: ^LEVEL_MATERIAL_BAKE_RESULT) {
	if result == nil || result.cancelled do return
	if len(result.log) > 0 do level_log(result.log, reveal = true)
	if !result.ok {
		if len(result.status) > 0 do level_material_file_set_status(result.status)
		return
	}

	reloaded := false
	if EXT.renderer != nil && EXT.renderer.reload_material != nil {
		reloaded = EXT.renderer.reload_material(
			raw_data(result.reload_source), u32(len(result.reload_source)),
		)
	}
	if result.mirror_failed {
		level_material_file_set_status(
			"Baked the material, but the live asset copy could not be updated.",
		)
		return
	}
	if !reloaded {
		level_material_file_set_status(
			fmt.tprintf(
				"Applied %s to %s; the renderer did not queue a reload.",
				result.bake_name, result.target_name,
			),
		)
		level_log(
			fmt.tprintf(
				"material graph: rebaked %s; renderer material reload unavailable\n",
				result.bake_name,
			),
			reveal = true,
		)
		return
	}
	level_material_file_set_status(fmt.tprintf("Applied %s to %s.", result.bake_name, result.target_name))
	level_log(fmt.tprintf("material graph: rebaked %s into %s\n", result.bake_name, result.target_name))
}

@(private)
LEVEL_MATERIAL_BAKE_JOB :: struct {
	editor:            EditorJob.Editor_Job,
	scheduler_checked: bool,
	scheduler_ready:   bool,
	request_counter:   u64,

	active:           bool,
	active_id:        u64,
	active_path:      string,
	active_canonical: string,
	active_live:      string,

	pending:           bool,
	pending_id:        u64,
	pending_path:      string,
	pending_canonical: string,
	pending_live:      string,

	result:    LEVEL_MATERIAL_BAKE_RESULT,
	result_id: u64,
	ready:     bool,
}

@(private)
LEVEL_MATERIAL_BAKE := LEVEL_MATERIAL_BAKE_JOB{}

@(private)
level_material_bake_clear_inputs :: proc(
	path, canonical, live: ^string,
	allocator: mem.Allocator,
) {
	if path != nil && len(path^) > 0 do delete(path^, allocator)
	if canonical != nil && len(canonical^) > 0 do delete(canonical^, allocator)
	if live != nil && len(live^) > 0 do delete(live^, allocator)
	if path != nil do path^ = ""
	if canonical != nil do canonical^ = ""
	if live != nil do live^ = ""
}

@(private)
level_material_bake_ensure :: proc(job: ^LEVEL_MATERIAL_BAKE_JOB) -> bool {
	if job.scheduler_checked do return job.scheduler_ready
	job.scheduler_checked = true
	ok := false
	if EXT.services != nil {
		ok = EditorJob.editor_job_init_registry(
			&job.editor, EXT.services, LEVEL_MATERIAL_BAKE_SYSTEM_NAME,
		)
	}
	if !ok {
		ok = EditorJob.editor_job_init_global(&job.editor, LEVEL_MATERIAL_BAKE_SYSTEM_NAME)
	}
	job.scheduler_ready = ok
	return ok
}

@(private)
level_material_bake_execute_job :: proc(job: ^LEVEL_MATERIAL_BAKE_JOB) {
	heap := runtime.heap_allocator()
	path := job.active_path
	canonical := job.active_canonical
	live := job.active_live
	job.active_path, job.active_canonical, job.active_live = "", "", ""
	defer level_material_bake_clear_inputs(&path, &canonical, &live, heap)

	level_material_bake_result_destroy(&job.result, heap)
	job.result = level_material_bake_execute(path, canonical, live, heap, &job.editor.cancel)
	job.result_id = job.active_id
}

@(private)
level_material_bake_worker :: proc(user: rawptr, _: ^EditorJob.Editor_Job) {
	if user == nil do return
	level_material_bake_execute_job(cast(^LEVEL_MATERIAL_BAKE_JOB)user)
}

@(private)
level_material_bake_start :: proc(job: ^LEVEL_MATERIAL_BAKE_JOB) {
	if level_material_bake_ensure(job) &&
	   EditorJob.editor_job_start(&job.editor, level_material_bake_worker, rawptr(job)) {
		return
	}
	level_material_bake_execute_job(job)
	job.active = false
	job.ready = true
}

// level_material_file_bake_request queues an asynchronous bake of `graph_path`.
// A running bake is cancelled and the latest request takes its place.
@(private)
level_material_file_bake_request :: proc(graph_path: string) -> bool {
	if len(graph_path) == 0 do return false
	heap := runtime.heap_allocator()
	canonical, live, roots_ok := level_material_file_bake_roots(heap)
	if !roots_ok {
		level_material_file_set_status("Bake: the asset root is unavailable.")
		level_log("material graph: could not resolve the asset root\n", reveal = true)
		return false
	}

	path_copy := strings.clone(graph_path, heap)
	job := &LEVEL_MATERIAL_BAKE
	job.request_counter += 1
	id := job.request_counter

	if job.active {
		if job.pending {
			level_material_bake_clear_inputs(
				&job.pending_path, &job.pending_canonical, &job.pending_live, heap,
			)
		}
		job.pending = true
		job.pending_id = id
		job.pending_path = path_copy
		job.pending_canonical = canonical
		job.pending_live = live
		EditorJob.editor_job_cancel(&job.editor)
		return true
	}

	if job.ready {
		level_material_bake_result_destroy(&job.result, heap)
		job.result = {}
		job.ready = false
	}
	if job.pending {
		level_material_bake_clear_inputs(
			&job.pending_path, &job.pending_canonical, &job.pending_live, heap,
		)
		job.pending = false
	}
	job.active_path = path_copy
	job.active_canonical = canonical
	job.active_live = live
	job.active_id = id
	job.active = true
	level_material_bake_start(job)
	return true
}

@(private)
level_material_bake_consume :: proc(job: ^LEVEL_MATERIAL_BAKE_JOB) {
	if !job.active do return
	if EditorJob.editor_job_consume(&job.editor) {
		job.active = false
		job.ready = true
	}
}

// level_material_bake_step is the .Update consumer system. It is gated by the
// job's external node so the UI step only sees completed work.
@(private)
level_material_bake_step :: proc(_: rawptr) {
	level_material_bake_consume(&LEVEL_MATERIAL_BAKE)
}

// level_material_bake_apply_ready applies a finished bake and starts a queued
// request. Runs from the level editor step on the UI thread.
@(private)
level_material_bake_apply_ready :: proc() {
	job := &LEVEL_MATERIAL_BAKE
	heap := runtime.heap_allocator()
	if job.ready {
		job.ready = false
		if job.result_id == job.request_counter {
			level_material_bake_apply_result(&job.result)
		}
		level_material_bake_result_destroy(&job.result, heap)
		job.result = {}
	}
	if job.pending && !job.active {
		job.active_path = job.pending_path
		job.active_canonical = job.pending_canonical
		job.active_live = job.pending_live
		job.active_id = job.pending_id
		job.pending_path, job.pending_canonical, job.pending_live = "", "", ""
		job.pending = false
		job.active = true
		level_material_bake_start(job)
	}
}

@(private)
level_material_bake_cancel_work :: proc() {
	job := &LEVEL_MATERIAL_BAKE
	heap := runtime.heap_allocator()
	if job.active {
		EditorJob.editor_job_cancel(&job.editor)
		for !EditorJob.editor_job_done(&job.editor) {
			time.sleep(time.Millisecond)
		}
		_ = EditorJob.editor_job_consume(&job.editor)
		job.active = false
	}
	level_material_bake_clear_inputs(
		&job.active_path, &job.active_canonical, &job.active_live, heap,
	)
	if job.pending {
		level_material_bake_clear_inputs(
			&job.pending_path, &job.pending_canonical, &job.pending_live, heap,
		)
		job.pending = false
	}
	level_material_bake_result_destroy(&job.result, heap)
	job.result = {}
	job.ready = false
	job.request_counter += 1
}

@(private)
level_material_bake_shutdown :: proc() {
	level_material_bake_cancel_work()
	if LEVEL_MATERIAL_BAKE.editor.initialized {
		EditorJob.editor_job_destroy(&LEVEL_MATERIAL_BAKE.editor)
	}
	LEVEL_MATERIAL_BAKE = {}
}

// level_material_file_bake_apply is the synchronous bake helper used by tests
// and callers that need the container written before returning.
@(private)
level_material_file_bake_apply :: proc(graph_path: string) -> bool {
	if len(graph_path) == 0 do return false
	allocator := EXT.allocator
	if allocator.procedure == nil do allocator = context.allocator
	canonical, live, roots_ok := level_material_file_bake_roots(allocator)
	defer {
		if len(canonical) > 0 do delete(canonical, allocator)
		if len(live) > 0 do delete(live, allocator)
	}
	if !roots_ok {
		level_material_file_set_status("Bake: the asset root is unavailable.")
		level_log("material graph: could not resolve the asset root\n", reveal = true)
		return false
	}
	result := level_material_bake_execute(graph_path, canonical, live, allocator, nil)
	defer level_material_bake_result_destroy(&result, allocator)
	level_material_bake_apply_result(&result)
	return result.ok
}
