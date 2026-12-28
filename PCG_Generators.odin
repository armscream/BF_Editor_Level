// PCG generator records, per-generator jobs, preview state and the layered
// preview buffers. Records live in the level document and persist in `.blevel`;
// previews and jobs are transient runtime state owned by the extension.
package BF_Editor_Level

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"
import Core "../../Core"
import CoreEditor "../../Core/Editor"
import CoreUI "../../Core/UI"
import mth "../../Core/BF_Math"
import EditorJob "../../Core/Editor_Job"
import NG "../../Modules/BF_UI/facade"

LEVEL_PCG_OVERLAY_CAP :: 32768
LEVEL_PCG_MESH_CAP :: 32768
LEVEL_PCG_MESH_POINT_BUDGET :: 1024

LEVEL_PCG_PREVIEW :: struct {
	id:          CoreEditor.Level_Object_ID,
	points:      []LEVEL_PCG_POINT, // owned
	rejected:    []LEVEL_PCG_REJECTED_POINT, // owned
	samplers:    []LEVEL_PCG_SAMPLER_HINT, // owned
	node_stats:  []LEVEL_PCG_NODE_STAT, // owned strings
	diagnostics: []LEVEL_PCG_DIAGNOSTIC, // owned messages
	bounds:      mth.AABB,
	have_bounds: bool,
	status:         LEVEL_PCG_STATUS,
	message:        string, // owned
	attribute_text:  string, // owned
	attribute_store: LEVEL_PCG_ATTRIBUTE_STORE,
	spatial:         LEVEL_PCG_SPATIAL_INDEX,
	output_type:     string, // owned
	output_label:    string, // owned
	output_cap:      int,
	source_hash:     u64,
}

LEVEL_PCG_JOB_REQUEST :: struct {
	generator_id: CoreEditor.Level_Object_ID,
	seed:         u64,
	bounds:       mth.AABB,
	have_bounds:  bool,
	graph_text:   []u8,
	graph_path:   string, // owned resolved path of the main graph
	graph_source: string, // owned project-relative source of the main graph
	subgraphs:    []LEVEL_PCG_SUBGRAPH_TEXT,
	asset_root:   string, // owned asset root for node-referenced cooked assets
	terrain:      LEVEL_PCG_TERRAIN_SNAPSHOT,
	nav:          LEVEL_PCG_NAV_SNAPSHOT,
	have_spline:  bool,
	spline:       LEVEL_SPLINE,
	assets:       []LEVEL_PCG_ASSET,
	asset_metas:  []LEVEL_PCG_ASSET_META,
	sockets:      []LEVEL_PCG_SOCKET_SNAPSHOT,
	parameters:   []LEVEL_PCG_PARAMETER_VALUE, // resolved graph parameter values (owned names)
	source_hash:  u64,
	graph_hash:   u64,
}

LEVEL_PCG_JOB :: struct {
	generator_id: CoreEditor.Level_Object_ID,
	job:          EditorJob.Editor_Job,
	request:      LEVEL_PCG_JOB_REQUEST,
	result:       LEVEL_PCG_EVAL_RESULT,
	have_result:  bool,
}

LEVEL_PCG_CLIPBOARD :: struct {
	entries:     [dynamic]LEVEL_PCG_GENERATOR,
	valid:       bool,
	paste_count: int,
}

LEVEL_PCG_RUNTIME :: struct {
	initialized:    bool,
	show_preview:   bool,
	previews:       [dynamic]LEVEL_PCG_PREVIEW,
	ghosts:         [dynamic]LEVEL_PCG_GHOST,
	ghost_dirty:    [dynamic]LEVEL_PCG_GHOST_DIRTY,
	graph_cache:    [dynamic]LEVEL_PCG_GRAPH_CACHE,
	ghost_show_all: bool,
	jobs:           [dynamic]^LEVEL_PCG_JOB,
	overlay_active: bool,
	mesh_active:    bool,
	drag_active:    bool,
	drag_source:    string, // owned
	drag_position:  [3]f32,
	drag_bounds:    mth.AABB,
	splat_revision_seen:  u64,
	splat_revision_valid: bool,
	selected_override_id: CoreEditor.Level_Object_ID,
	clipboard:            LEVEL_PCG_CLIPBOARD,
}

LEVEL_PCG_STATE_VALUE: LEVEL_PCG_RUNTIME

@(private)
LEVEL_PCG_OVERLAY_VERTS: [LEVEL_PCG_OVERLAY_CAP]Core.Overlay_Line_Vertex
@(private)
LEVEL_PCG_MESH_VERTS: [LEVEL_PCG_MESH_CAP]Core.Overlay_Line_Vertex

@(private)
level_pcg_state_ensure :: proc() {
	if LEVEL_PCG_STATE_VALUE.initialized do return
	LEVEL_PCG_STATE_VALUE.initialized = true
	LEVEL_PCG_STATE_VALUE.show_preview = true
	LEVEL_PCG_STATE_VALUE.previews = make([dynamic]LEVEL_PCG_PREVIEW, 0, 4, EXT.allocator)
	LEVEL_PCG_STATE_VALUE.ghosts = make([dynamic]LEVEL_PCG_GHOST, 0, 4, EXT.allocator)
	LEVEL_PCG_STATE_VALUE.ghost_dirty = make([dynamic]LEVEL_PCG_GHOST_DIRTY, 0, 4, EXT.allocator)
	LEVEL_PCG_STATE_VALUE.jobs = make([dynamic]^LEVEL_PCG_JOB, 0, 2, EXT.allocator)
}

@(private)
level_pcg_generator_index_by_id :: proc(id: CoreEditor.Level_Object_ID) -> int {
	if id == CoreEditor.LEVEL_OBJECT_ID_INVALID do return -1
	for generator, i in LEVEL_DOC_VALUE.generators {
		if generator.id == id do return i
	}
	return -1
}

@(private)
level_pcg_generator_add_default :: proc(
	generators: ^[dynamic]LEVEL_PCG_GENERATOR,
	allocator := context.allocator,
) -> int {
	if len(generators^) >= LEVEL_PCG_MAX_GENERATORS do return -1
	if generators^ == nil {
		generators^ = make([dynamic]LEVEL_PCG_GENERATOR, 0, 4, allocator)
	}
	append(generators, LEVEL_PCG_GENERATOR {
		id            = level_id_next(),
		graph_path    = strings.clone(LEVEL_PCG_GRAPH_DEFAULT_PATH, allocator),
		graph_asset   = Core.Asset_Ref{type = .PCG_Graph},
		graph_version = 1,
		transform     = level_pcg_bounds_identity_transform(),
		seed          = 1337,
		output_policy = .Preview_Only,
		last_status   = .Idle,
	})
	level_touch_authoring()
	return len(generators^) - 1
}

@(private)
level_pcg_generator_insert_copy :: proc(
	generators: ^[dynamic]LEVEL_PCG_GENERATOR,
	index: int,
	src: ^LEVEL_PCG_GENERATOR,
	allocator := context.allocator,
) -> bool {
	if generators == nil || src == nil do return false
	if generators^ == nil {
		generators^ = make([dynamic]LEVEL_PCG_GENERATOR, 0, 4, allocator)
	}
	if index < 0 do return false
	insert_index := index
	if insert_index > len(generators^) do insert_index = len(generators^)
	append(generators, LEVEL_PCG_GENERATOR{})
	for i := len(generators^) - 1; i > insert_index; i -= 1 {
		generators^[i] = generators^[i - 1]
	}
	generators^[insert_index] = level_pcg_generator_clone(src, allocator)
	level_touch_authoring()
	return true
}

@(private)
level_pcg_generator_remove_at :: proc(
	generators: ^[dynamic]LEVEL_PCG_GENERATOR,
	index: int,
	allocator := context.allocator,
) -> bool {
	if generators == nil || index < 0 || index >= len(generators^) do return false
	level_pcg_generator_free(&generators^[index], allocator)
	ordered_remove(generators, index)
	level_touch_authoring()
	return true
}

@(private)
level_pcg_generator_replace_with_clone :: proc(
	id: CoreEditor.Level_Object_ID,
	source: ^LEVEL_PCG_GENERATOR,
) -> bool {
	index := level_pcg_generator_index_by_id(id)
	if index < 0 do return false
	generators := &LEVEL_DOC_VALUE.generators
	level_pcg_generator_free(&generators^[index], EXT.allocator)
	generators^[index] = level_pcg_generator_clone(source, EXT.allocator)
	level_touch_authoring()
	return true
}

@(private)
level_pcg_generator_input_spline_id :: proc(generator: ^LEVEL_PCG_GENERATOR) -> CoreEditor.Level_Object_ID {
	if generator == nil do return CoreEditor.LEVEL_OBJECT_ID_INVALID
	for ref in generator.input_refs {
		if ref.kind == .Spline do return ref.object_id
	}
	return CoreEditor.LEVEL_OBJECT_ID_INVALID
}

@(private)
level_pcg_generator_set_spline_input :: proc(
	generator: ^LEVEL_PCG_GENERATOR,
	spline_id: CoreEditor.Level_Object_ID,
	allocator := EXT.allocator,
) {
	if generator == nil do return
	if generator.input_refs != nil do clear(&generator.input_refs)
	if spline_id != CoreEditor.LEVEL_OBJECT_ID_INVALID {
		if generator.input_refs == nil {
			generator.input_refs = make([dynamic]LEVEL_PCG_INPUT_REF, 0, 2, allocator)
		}
		append(&generator.input_refs, LEVEL_PCG_INPUT_REF{kind = .Spline, object_id = spline_id})
	}
	level_touch_authoring()
}

level_pcg_generator_input_terrain_region_id :: proc(generator: ^LEVEL_PCG_GENERATOR) -> u64 {
	if generator == nil do return 0
	for ref in generator.input_refs {
		if ref.kind == .Terrain_Region do return u64(ref.object_id)
	}
	return 0
}

level_pcg_generator_set_terrain_region_input :: proc(
	generator: ^LEVEL_PCG_GENERATOR,
	region_id: u64,
	allocator := EXT.allocator,
) {
	if generator == nil do return
	if generator.input_refs == nil {
		generator.input_refs = make([dynamic]LEVEL_PCG_INPUT_REF, 0, 2, allocator)
	}
	for i := len(generator.input_refs) - 1; i >= 0; i -= 1 {
		if generator.input_refs[i].kind == .Terrain_Region {
			ordered_remove(&generator.input_refs, i)
		}
	}
	if region_id != 0 {
		append(&generator.input_refs, LEVEL_PCG_INPUT_REF {
			kind = .Terrain_Region,
			object_id = CoreEditor.Level_Object_ID(region_id),
		})
	}
	level_touch_authoring()
}

@(private)
level_pcg_generator_set_status :: proc(
	generator: ^LEVEL_PCG_GENERATOR,
	status: LEVEL_PCG_STATUS,
	message: string,
) {
	if generator == nil do return
	generator.last_status = status
	level_string_own(&generator.status_message, message, EXT.allocator)
}

@(private)
level_pcg_generator_signature :: proc() -> u64 {
	sig := u64(len(LEVEL_DOC_VALUE.generators))
	for generator in LEVEL_DOC_VALUE.generators {
		sig = sig * 0x100_0000_01B3 ~ u64(generator.id)
		sig = sig * 0x100_0000_01B3 ~ u64(generator.last_status)
		sig = sig * 0x100_0000_01B3 ~ u64(generator.shape)
		sig = sig * 0x100_0000_01B3 ~ u64(len(generator.name))
		sig = sig * 0x100_0000_01B3 ~ u64(len(generator.assets))
		sig = sig * 0x100_0000_01B3 ~ u64(len(generator.committed))
	}
	return sig
}

@(private)
level_pcg_selection_valid :: proc(id: CoreEditor.Level_Object_ID) -> bool {
	return level_pcg_generator_index_by_id(id) >= 0 && level_layer_object_selectable(id)
}

@(private)
level_pcg_selection_ensure :: proc() {
	CoreEditor.editor_selection_ensure(&LEVEL.selected_generator_ids, EXT.allocator)
}

@(private)
level_pcg_selection_clear :: proc() {
	CoreEditor.editor_selection_clear(&LEVEL.selected_generator_ids, &LEVEL.selected_generator_id)
}

@(private)
level_pcg_selection_find :: proc(id: CoreEditor.Level_Object_ID) -> int {
	return CoreEditor.editor_selection_find(LEVEL.selected_generator_ids[:], id)
}

@(private)
level_pcg_selection_has :: proc(id: CoreEditor.Level_Object_ID) -> bool {
	return CoreEditor.editor_selection_has(LEVEL.selected_generator_ids[:], id)
}

@(private)
level_pcg_selection_set :: proc(id: CoreEditor.Level_Object_ID) -> bool {
	return CoreEditor.editor_selection_set(
		&LEVEL.selected_generator_ids, &LEVEL.selected_generator_id, id,
		level_pcg_selection_valid, EXT.allocator,
	)
}

@(private)
level_pcg_selection_add :: proc(id: CoreEditor.Level_Object_ID) -> bool {
	return CoreEditor.editor_selection_add(
		&LEVEL.selected_generator_ids, &LEVEL.selected_generator_id, id,
		level_pcg_selection_valid, EXT.allocator,
	)
}

@(private)
level_pcg_selection_toggle :: proc(id: CoreEditor.Level_Object_ID) -> bool {
	return CoreEditor.editor_selection_toggle(
		&LEVEL.selected_generator_ids, &LEVEL.selected_generator_id, id,
		level_pcg_selection_valid, EXT.allocator,
	)
}

@(private)
level_pcg_selection_prune :: proc() {
	CoreEditor.editor_selection_prune(
		&LEVEL.selected_generator_ids, &LEVEL.selected_generator_id, level_pcg_selection_valid,
	)
}

@(private)
level_pcg_generator_bounds_transform :: proc(
	start: mth.AABB,
	pivot, delta: [3]f32,
	rotation: quaternion128,
	scale: [3]f32,
) -> mth.AABB {
	factor := [3]f32 {
		max(scale[0], 1e-4),
		max(scale[1], 1e-4),
		max(scale[2], 1e-4),
	}
	lo := [3]f32{1e30, 1e30, 1e30}
	hi := [3]f32{-1e30, -1e30, -1e30}
	for i in 0 ..< 8 {
		corner := [3]f32 {
			(i & 1) != 0 ? start.max.x : start.min.x,
			(i & 2) != 0 ? start.max.y : start.min.y,
			(i & 4) != 0 ? start.max.z : start.min.z,
		}
		offset := [3]f32 {
			(corner[0] - pivot[0]) * factor[0],
			(corner[1] - pivot[1]) * factor[1],
			(corner[2] - pivot[2]) * factor[2],
		}
		rotated := brush_quat_rotate(rotation, offset)
		world := [3]f32 {
			pivot[0] + rotated[0] + delta[0],
			pivot[1] + rotated[1] + delta[1],
			pivot[2] + rotated[2] + delta[2],
		}
		for axis in 0 ..< 3 {
			lo[axis] = min(lo[axis], world[axis])
			hi[axis] = max(hi[axis], world[axis])
		}
	}
	return mth.AABB{min = lo, max = hi}
}

@(private)
level_pcg_bounds_equal :: proc(a, b: mth.AABB) -> bool {
	eps := f32(1e-4)
	for axis in 0 ..< 3 {
		if abs(a.min[axis] - b.min[axis]) > eps do return false
		if abs(a.max[axis] - b.max[axis]) > eps do return false
	}
	return true
}

@(private)
level_pcg_preview_find :: proc(id: CoreEditor.Level_Object_ID) -> int {
	for preview, i in LEVEL_PCG_STATE_VALUE.previews {
		if preview.id == id do return i
	}
	return -1
}

@(private)
level_pcg_preview_free :: proc(preview: ^LEVEL_PCG_PREVIEW, allocator := EXT.allocator) {
	if preview == nil do return
	if preview.points != nil do delete(preview.points, allocator)
	if preview.rejected != nil do delete(preview.rejected, allocator)
	if preview.samplers != nil do delete(preview.samplers, allocator)
	for &stat in preview.node_stats {
		if len(stat.type_name) > 0 do delete(stat.type_name, allocator)
		if len(stat.attribute_text) > 0 do delete(stat.attribute_text, allocator)
	}
	if preview.node_stats != nil do delete(preview.node_stats, allocator)
	for &diag in preview.diagnostics {
		if len(diag.message) > 0 do delete(diag.message, allocator)
	}
	if preview.diagnostics != nil do delete(preview.diagnostics, allocator)
	if len(preview.message) > 0 do delete(preview.message, allocator)
	if len(preview.attribute_text) > 0 do delete(preview.attribute_text, allocator)
	if len(preview.output_type) > 0 do delete(preview.output_type, allocator)
	if len(preview.output_label) > 0 do delete(preview.output_label, allocator)
	level_pcg_attribute_store_free(&preview.attribute_store, allocator)
	level_pcg_spatial_index_free(&preview.spatial, allocator)
	preview^ = {}
}

@(private)
level_pcg_preview_set :: proc(
	id: CoreEditor.Level_Object_ID,
	points: []LEVEL_PCG_POINT,
	bounds: mth.AABB,
	have_bounds: bool,
	status: LEVEL_PCG_STATUS,
	message: string,
	source_hash: u64,
	rejected: []LEVEL_PCG_REJECTED_POINT = nil,
	samplers: []LEVEL_PCG_SAMPLER_HINT = nil,
	node_stats: []LEVEL_PCG_NODE_STAT = nil,
	diagnostics: []LEVEL_PCG_DIAGNOSTIC = nil,
	attribute_text: string = "",
	attribute_store: ^LEVEL_PCG_ATTRIBUTE_STORE = nil,
	output_type: string = "",
	output_label: string = "",
	output_cap: int = 0,
) {
	level_pcg_state_ensure()
	index := level_pcg_preview_find(id)
	if index < 0 {
		append(&LEVEL_PCG_STATE_VALUE.previews, LEVEL_PCG_PREVIEW{id = id})
		index = len(LEVEL_PCG_STATE_VALUE.previews) - 1
	}
	preview := &LEVEL_PCG_STATE_VALUE.previews[index]
	level_pcg_preview_free(preview)
	preview.id = id
	if len(points) > 0 {
		preview.points = make([]LEVEL_PCG_POINT, len(points), EXT.allocator)
		copy(preview.points, points)
	}
	if len(rejected) > 0 {
		preview.rejected = make([]LEVEL_PCG_REJECTED_POINT, len(rejected), EXT.allocator)
		copy(preview.rejected, rejected)
	}
	if len(samplers) > 0 {
		preview.samplers = make([]LEVEL_PCG_SAMPLER_HINT, len(samplers), EXT.allocator)
		copy(preview.samplers, samplers)
	}
	if len(node_stats) > 0 {
		preview.node_stats = make([]LEVEL_PCG_NODE_STAT, len(node_stats), EXT.allocator)
		for stat, i in node_stats {
			copy_stat := stat
			if len(stat.type_name) > 0 do copy_stat.type_name = strings.clone(stat.type_name, EXT.allocator)
			if len(stat.attribute_text) > 0 do copy_stat.attribute_text = strings.clone(stat.attribute_text, EXT.allocator)
			preview.node_stats[i] = copy_stat
		}
	}
	if len(diagnostics) > 0 {
		preview.diagnostics = make([]LEVEL_PCG_DIAGNOSTIC, len(diagnostics), EXT.allocator)
		for diag, i in diagnostics {
			copy_diag := diag
			if len(diag.message) > 0 do copy_diag.message = strings.clone(diag.message, EXT.allocator)
			preview.diagnostics[i] = copy_diag
		}
	}
	preview.bounds = bounds
	preview.have_bounds = have_bounds
	preview.status = status
	if len(message) > 0 do preview.message = strings.clone(message, EXT.allocator)
	if len(attribute_text) > 0 do preview.attribute_text = strings.clone(attribute_text, EXT.allocator)
	if attribute_store != nil {
		preview.attribute_store = level_pcg_attribute_store_clone(attribute_store, EXT.allocator)
	}
	if len(output_type) > 0 do preview.output_type = strings.clone(output_type, EXT.allocator)
	if len(output_label) > 0 do preview.output_label = strings.clone(output_label, EXT.allocator)
	preview.output_cap = output_cap
	preview.source_hash = source_hash
	if len(preview.points) > 0 {
		preview.spatial = level_pcg_spatial_index_build(
			preview.points, LEVEL_PCG_SPATIAL_TILE_SIZE, EXT.allocator,
		)
	}
}

level_pcg_preview_node_stat_find :: proc(
	stats: []LEVEL_PCG_NODE_STAT,
	node_index: u32,
) -> (LEVEL_PCG_NODE_STAT, bool) {
	for stat in stats {
		if stat.node_index == node_index do return stat, true
	}
	return {}, false
}

// level_pcg_preview_debug_text summarises per-node evaluation output counts and
// timings plus the first diagnostic for the bounds readout/debug action.
level_pcg_preview_debug_text :: proc(
	stats: []LEVEL_PCG_NODE_STAT,
	diagnostics: []LEVEL_PCG_DIAGNOSTIC,
	allocator := context.temp_allocator,
	attribute_text: string = "",
) -> string {
	if len(stats) == 0 && len(diagnostics) == 0 && len(attribute_text) == 0 do return "Nodes: none"
	builder := strings.builder_make(allocator)
	defer strings.builder_destroy(&builder)
	total_ms := f32(0)
	for stat in stats do total_ms += max(stat.elapsed_ms, 0)
	fmt.sbprintf(&builder, "Nodes: %d (%.2f ms)", len(stats), total_ms)
	if len(stats) > 0 {
		strings.write_string(&builder, " | ")
		limit := min(len(stats), 4)
		for stat, i in stats {
			if i >= limit do break
			if i > 0 do strings.write_string(&builder, ", ")
			fmt.sbprintf(
				&builder, "%s(#%v):%d",
				stat.type_name, u64(stat.node_index), stat.output_count,
			)
		}
		if len(stats) > limit do fmt.sbprintf(&builder, ", +%d", len(stats) - limit)
	}
	if len(diagnostics) > 0 {
		fmt.sbprintf(&builder, " | %d diagnostic(s): %s", len(diagnostics), diagnostics[0].message)
	}
	if len(attribute_text) > 0 {
		fmt.sbprintf(&builder, " | %s", attribute_text)
	}
	return strings.clone(strings.to_string(builder), allocator)
}

level_pcg_preview_debug_text_for :: proc(
	preview: ^LEVEL_PCG_PREVIEW,
	allocator := context.temp_allocator,
) -> string {
	if preview == nil do return "Nodes: none"
	return level_pcg_preview_debug_text(
		preview.node_stats[:], preview.diagnostics[:], allocator, preview.attribute_text,
	)
}

// level_pcg_preview_mark_pending keeps the last completed point set visible
// while a new job runs and marks the preview pending.
@(private)
level_pcg_preview_mark_pending :: proc(id: CoreEditor.Level_Object_ID, message: string) {
	level_pcg_state_ensure()
	index := level_pcg_preview_find(id)
	if index < 0 {
		append(&LEVEL_PCG_STATE_VALUE.previews, LEVEL_PCG_PREVIEW{id = id})
		index = len(LEVEL_PCG_STATE_VALUE.previews) - 1
	}
	preview := &LEVEL_PCG_STATE_VALUE.previews[index]
	preview.status = .Pending
	level_string_own(&preview.message, message, EXT.allocator)
}

@(private)
level_pcg_preview_remove :: proc(id: CoreEditor.Level_Object_ID) {
	if !LEVEL_PCG_STATE_VALUE.initialized do return
	if index := level_pcg_preview_find(id); index >= 0 {
		level_pcg_preview_free(&LEVEL_PCG_STATE_VALUE.previews[index])
		ordered_remove(&LEVEL_PCG_STATE_VALUE.previews, index)
	}
	level_pcg_ghost_remove(id)
}

@(private)
level_pcg_previews_clear :: proc() {
	if !LEVEL_PCG_STATE_VALUE.initialized do return
	for &preview in LEVEL_PCG_STATE_VALUE.previews {
		level_pcg_preview_free(&preview)
	}
	clear(&LEVEL_PCG_STATE_VALUE.previews)
	level_pcg_ghosts_clear()
}

@(private)
level_pcg_spline_snapshot_free :: proc(spline: ^LEVEL_SPLINE, allocator: mem.Allocator) {
	if spline == nil do return
	if spline.points != nil {
		saved := context.allocator
		context.allocator = allocator
		delete(spline.points)
		context.allocator = saved
	}
	spline^ = {}
}

@(private)
level_pcg_request_free :: proc(request: ^LEVEL_PCG_JOB_REQUEST) {
	if request == nil do return
	allocator := runtime.heap_allocator()
	if request.graph_text != nil do delete(request.graph_text, allocator)
	if len(request.graph_path) > 0 do delete(request.graph_path, allocator)
	if len(request.graph_source) > 0 do delete(request.graph_source, allocator)
	if len(request.asset_root) > 0 do delete(request.asset_root, allocator)
	level_pcg_subgraph_texts_free(request.subgraphs, allocator)
	level_pcg_terrain_snapshot_free(&request.terrain, allocator)
	level_pcg_nav_snapshot_free(&request.nav, allocator)
	if request.have_spline do level_pcg_spline_snapshot_free(&request.spline, allocator)
	for &asset in request.assets {
		if len(asset.source) > 0 do delete(asset.source, allocator)
		if len(asset.tags) > 0 do delete(asset.tags, allocator)
	}
	if request.assets != nil do delete(request.assets, allocator)
	level_pcg_asset_metas_free(request.asset_metas, allocator)
	level_pcg_socket_snapshots_free(request.sockets, allocator)
	for &parameter in request.parameters {
		if len(parameter.name) > 0 do delete(parameter.name, allocator)
	}
	if request.parameters != nil do delete(request.parameters, allocator)
	request^ = {}
}

@(private)
level_pcg_job_free :: proc(job: ^LEVEL_PCG_JOB) {
	if job == nil do return
	if job.job.initialized || job.job.thread != nil {
		EditorJob.editor_job_cancel(&job.job)
		EditorJob.editor_job_destroy(&job.job)
	}
	level_pcg_request_free(&job.request)
	if job.have_result do level_pcg_eval_result_free(&job.result, runtime.heap_allocator())
	free(job, EXT.allocator)
}

@(private)
level_pcg_job_find :: proc(id: CoreEditor.Level_Object_ID) -> ^LEVEL_PCG_JOB {
	for job in LEVEL_PCG_STATE_VALUE.jobs {
		if job != nil && job.generator_id == id do return job
	}
	return nil
}

@(private)
level_pcg_jobs_cancel_for :: proc(id: CoreEditor.Level_Object_ID) {
	if !LEVEL_PCG_STATE_VALUE.initialized do return
	for i := len(LEVEL_PCG_STATE_VALUE.jobs) - 1; i >= 0; i -= 1 {
		job := LEVEL_PCG_STATE_VALUE.jobs[i]
		if job == nil || job.generator_id != id do continue
		level_pcg_job_free(job)
		ordered_remove(&LEVEL_PCG_STATE_VALUE.jobs, i)
	}
}

// level_pcg_state_reset_document drops previews and jobs that belonged to the
// previous document; called from level_doc_reset_layers.
@(private)
level_pcg_clipboard_clear :: proc() {
	clipboard := &LEVEL_PCG_STATE_VALUE.clipboard
	for &generator in clipboard.entries do level_pcg_generator_free(&generator, EXT.allocator)
	if clipboard.entries != nil do delete(clipboard.entries)
	clipboard.entries = nil
	clipboard.valid = false
	clipboard.paste_count = 0
}

@(private)
level_pcg_state_reset_document :: proc() {
	level_pcg_selection_clear()
	if LEVEL.selected_generator_ids != nil {
		delete(LEVEL.selected_generator_ids)
		LEVEL.selected_generator_ids = nil
	}
	level_pcg_clipboard_clear()
	if !LEVEL_PCG_STATE_VALUE.initialized do return
	for job in LEVEL_PCG_STATE_VALUE.jobs do if job != nil do level_pcg_job_free(job)
	clear(&LEVEL_PCG_STATE_VALUE.jobs)
	level_pcg_previews_clear()
	level_pcg_graph_cache_clear_all()
	if LEVEL_PCG_STATE_VALUE.previews != nil do delete(LEVEL_PCG_STATE_VALUE.previews)
	if LEVEL_PCG_STATE_VALUE.ghosts != nil do delete(LEVEL_PCG_STATE_VALUE.ghosts)
	if LEVEL_PCG_STATE_VALUE.ghost_dirty != nil do delete(LEVEL_PCG_STATE_VALUE.ghost_dirty)
	if LEVEL_PCG_STATE_VALUE.jobs != nil do delete(LEVEL_PCG_STATE_VALUE.jobs)
	LEVEL_PCG_STATE_VALUE.previews = nil
	LEVEL_PCG_STATE_VALUE.ghosts = nil
	LEVEL_PCG_STATE_VALUE.ghost_dirty = nil
	LEVEL_PCG_STATE_VALUE.jobs = nil
	LEVEL_PCG_STATE_VALUE.ghost_show_all = false
	if len(LEVEL_PCG_STATE_VALUE.drag_source) > 0 {
		delete(LEVEL_PCG_STATE_VALUE.drag_source, EXT.allocator)
	}
	LEVEL_PCG_STATE_VALUE.drag_source = ""
	LEVEL_PCG_STATE_VALUE.drag_active = false
	LEVEL_PCG_STATE_VALUE.overlay_active = false
	LEVEL_PCG_STATE_VALUE.mesh_active = false
	LEVEL_PCG_STATE_VALUE.splat_revision_seen = 0
	LEVEL_PCG_STATE_VALUE.splat_revision_valid = false
	LEVEL_PCG_STATE_VALUE.initialized = false
	LEVEL_PCG_STATE_VALUE.show_preview = true
}

@(private)
level_pcg_state_free_all :: proc() {
	level_pcg_state_reset_document()
	LEVEL_PCG_STATE_VALUE = {}
}

@(private)
level_pcg_hash_bytes :: proc(seed: u64, data: []u8) -> u64 {
	h := level_pcg_hash64(seed ~ 0xCBF2_9CE4_8422_2325)
	for value in data {
		h = (h ~ u64(value)) * 0x0000_0100_0000_01B3
	}
	return level_pcg_hash64(h)
}

@(private)
level_pcg_generator_source_hash :: proc(
	seed: u64,
	bounds: mth.AABB,
	have_bounds: bool,
	graph_hash: u64,
	parameter_hash: u64,
	splat_revision: u64 = 0,
) -> u64 {
	h := level_pcg_hash_combine(seed ~ 0xCBF2_9CE4_8422_2325, graph_hash)
	h = level_pcg_hash_combine(h, parameter_hash)
	if splat_revision != 0 do h = level_pcg_hash_combine(h, splat_revision)
	if have_bounds {
		h = level_pcg_hash_combine(h, u64(transmute(u32)bounds.min.x))
		h = level_pcg_hash_combine(h, u64(transmute(u32)bounds.min.y))
		h = level_pcg_hash_combine(h, u64(transmute(u32)bounds.min.z))
		h = level_pcg_hash_combine(h, u64(transmute(u32)bounds.max.x))
		h = level_pcg_hash_combine(h, u64(transmute(u32)bounds.max.y))
		h = level_pcg_hash_combine(h, u64(transmute(u32)bounds.max.z))
	}
	return h
}

@(private)
level_pcg_resolve_graph_path :: proc(path: string, allocator: mem.Allocator) -> string {
	if len(path) == 0 do return ""
	if filepath.is_abs(path) do return strings.clone(path, allocator)
	root, ok := level_project_root(allocator)
	if !ok do return ""
	defer delete(root, allocator)
	joined, join_err := filepath.join({root, path}, allocator)
	if join_err != nil do return ""
	return joined
}

@(private)
level_pcg_job_compute_result :: proc(
	request: ^LEVEL_PCG_JOB_REQUEST,
	result: ^LEVEL_PCG_EVAL_RESULT,
) {
	allocator := runtime.heap_allocator()
	saved_context := context
	context = runtime.default_context()
	context.allocator = allocator
	defer context = saved_context

	if request == nil || len(request.graph_text) == 0 {
		append(&result.diagnostics, LEVEL_PCG_DIAGNOSTIC {
			message = strings.clone("PCG graph text is empty", allocator),
		})
		return
	}
	graph: NG.Node_Graph
	NG.Graph_Defaults(&graph)
	graph.policy.allow_cycles = false
	graph.policy.type_compatible = level_pcg_type_compatible
	level_pcg_register_catalog(&graph)
	if !NG.Graph_Load_Into(&graph, string(request.graph_text), false) {
		NG.Graph_Free_Storage(&graph)
		append(&result.diagnostics, LEVEL_PCG_DIAGNOSTIC {
			message = strings.clone("PCG graph file could not be parsed", allocator),
		})
		return
	}
	if !level_pcg_parameters_bind_graph(&graph, request.parameters, result, allocator) {
		NG.Graph_Free_Storage(&graph)
		return
	}
	input := LEVEL_PCG_EVAL_INPUT {
		generator_id = request.generator_id,
		seed         = request.seed,
		bounds       = request.bounds,
		have_bounds  = request.have_bounds,
		terrain      = &request.terrain,
		nav          = &request.nav,
		assets       = request.assets,
		asset_metas  = request.asset_metas,
		sockets      = request.sockets,
		parameters   = request.parameters,
		graph_path   = request.graph_path,
		graph_source = request.graph_source,
		subgraphs    = request.subgraphs,
		asset_root   = request.asset_root,
	}
	if request.have_spline do input.spline = &request.spline
	result^ = level_pcg_evaluate_graph(&graph, input, allocator)
	result.source_hash = request.source_hash
	result.graph_hash = request.graph_hash
	NG.Graph_Free_Storage(&graph)
}

@(private)
level_pcg_job_run :: proc(user: rawptr, job: ^EditorJob.Editor_Job) {
	_ = job
	pcg_job := cast(^LEVEL_PCG_JOB)user
	if pcg_job == nil do return
	if EditorJob.editor_job_cancelled(&pcg_job.job) do return
	level_pcg_job_compute_result(&pcg_job.request, &pcg_job.result)
	pcg_job.have_result = true
}

@(private)
level_pcg_install_result :: proc(id: CoreEditor.Level_Object_ID, result: ^LEVEL_PCG_EVAL_RESULT) {
	generator_index := level_pcg_generator_index_by_id(id)
	if generator_index < 0 do return
	generator := &LEVEL_DOC_VALUE.generators[generator_index]
	status := result.ok ? LEVEL_PCG_STATUS.Ok : LEVEL_PCG_STATUS.Error
	message: string
	if !result.ok {
		if len(result.diagnostics) > 0 {
			message = result.diagnostics[0].message
		} else {
			message = "PCG evaluation failed"
		}
	} else {
		matched, conflicts := level_pcg_apply_overrides(generator, result.points[:])
		if matched > 0 && len(result.points) > 0 {
			bounds := mth.AABB{min = result.points[0].position, max = result.points[0].position}
			for point in result.points {
				bounds.min.x = min(bounds.min.x, point.position.x)
				bounds.min.y = min(bounds.min.y, point.position.y)
				bounds.min.z = min(bounds.min.z, point.position.z)
				bounds.max.x = max(bounds.max.x, point.position.x)
				bounds.max.y = max(bounds.max.y, point.position.y)
				bounds.max.z = max(bounds.max.z, point.position.z)
			}
			result.bounds = bounds
			result.have_bounds = true
		}
		if matched > 0 && conflicts > 0 {
			message = fmt.tprintf(
				"Preview: %d point(s), %d override(s), %d conflict(s)",
				len(result.points), matched, conflicts,
			)
		} else if matched > 0 {
			message = fmt.tprintf("Preview: %d point(s), %d override(s)", len(result.points), matched)
		} else {
			message = fmt.tprintf("Preview: %d point(s)", len(result.points))
		}
	}
	generator.last_status = status
	level_string_own(&generator.status_message, message, EXT.allocator)
	generator.last_source_hash = result.source_hash
	if result.graph_hash != 0 do generator.last_graph_hash = result.graph_hash
	attribute_text := ""
	if result.ok {
		attribute_text = level_pcg_attribute_store_summary(
			&result.attribute_store, result.points[:], EXT.allocator,
		)
	}
	level_pcg_preview_set(
		id, result.points[:], result.bounds, result.have_bounds,
		status, message, result.source_hash, result.rejected[:], result.samplers[:],
		result.node_stats[:], result.diagnostics[:], attribute_text,
		&result.attribute_store, result.output_type, result.output_label, result.output_cap,
	)
	if len(attribute_text) > 0 do delete(attribute_text, EXT.allocator)
	level_pcg_ghost_rebuild(id)
	if status == .Ok && result.graph_hash != 0 {
		if level_pcg_bounds_uses_transform(generator) do level_pcg_generator_sync_bounds(generator)
		splat_revision := generator.uses_splat_routing ? LEVEL_DOC_VALUE.terrain.splat.revision : u64(0)
		current_graph_hash := result.graph_hash
		current_info := level_pcg_graph_asset_info_resolve(generator.graph_path, EXT.allocator)
		if current_info.ok && current_info.source_hash != 0 do current_graph_hash = current_info.source_hash
		level_pcg_graph_asset_info_free(&current_info, EXT.allocator)
		current_hash := level_pcg_generator_source_hash(
			generator.seed, generator.bounds, generator.have_bounds, current_graph_hash,
			level_pcg_bounds_parameter_hash(generator), splat_revision,
		)
		// A newer edit landed while the job ran: keep the last result visible as
		// stale and schedule a debounced re-evaluation.
		if current_hash != result.source_hash do level_pcg_ghost_mark_dirty(id)
	}
	level_touch_authoring()
}

// level_pcg_evaluate_generator builds a snapshot of the generator's graph and
// inputs and evaluates them on one Editor_Job. Without a scheduler it falls back
// to a synchronous evaluation so tests and headless hosts still work.
@(private)
level_pcg_evaluate_generator :: proc(id: CoreEditor.Level_Object_ID, allow_async := true) -> bool {
	if !level_doc_open() do return false
	level_pcg_state_ensure()
	index := level_pcg_generator_index_by_id(id)
	if index < 0 do return false
	if allow_async {
		if level_pcg_job_find(id) != nil do return false
	} else {
		level_pcg_jobs_cancel_for(id)
	}
	generator := &LEVEL_DOC_VALUE.generators[index]
	level_pcg_ghost_mark_stale(id)
	level_pcg_ghost_clear_dirty(id)
	if level_pcg_bounds_uses_transform(generator) do level_pcg_generator_sync_bounds(generator)
	resolved := level_pcg_resolve_graph_path(generator.graph_path, EXT.allocator)
	if len(resolved) == 0 {
		level_pcg_generator_set_status(generator, .Error, "Could not resolve the PCG graph path")
		return false
	}
	defer delete(resolved, EXT.allocator)
	_ = level_pcg_graph_sync_for_evaluation(resolved)

	allocator := runtime.heap_allocator()
	graph_info := level_pcg_graph_asset_info_resolve(generator.graph_path, allocator)
	if !graph_info.ok {
		message := len(graph_info.error) > 0 ? graph_info.error : "PCG graph asset could not be resolved"
		level_pcg_graph_asset_register(generator, &graph_info)
		level_pcg_graph_cache_store_failure(generator)
		level_pcg_generator_set_status(generator, .Error, message)
		level_pcg_graph_asset_info_free(&graph_info, allocator)
		level_pcg_preview_set(id, nil, {}, false, .Error, generator.status_message, 0)
		level_pcg_ghost_rebuild(id)
		return false
	}
	level_pcg_graph_asset_register(generator, &graph_info)
	graph_hash := graph_info.source_hash
	generator.uses_splat_routing = graph_info.uses_splat_routing
	level_pcg_graph_cache_store(generator, &graph_info)
	effective_defs := level_pcg_parameter_defs_effective(graph_info.parameters[:], allocator)
	defer level_pcg_parameter_defs_free(&effective_defs, allocator)
	resolved_parameters := level_pcg_parameters_resolve(
		effective_defs[:], generator.parameters[:], allocator,
	)
	defer level_pcg_parameters_resolved_free(&resolved_parameters, allocator)
	graph_source := len(graph_info.source) > 0 ? strings.clone(graph_info.source, allocator) : ""
	level_pcg_graph_asset_info_free(&graph_info, allocator)

	data, read_err := os.read_entire_file(resolved, allocator)
	if read_err != nil || len(data) == 0 {
		if data != nil do delete(data, allocator)
		if len(graph_source) > 0 do delete(graph_source, allocator)
		level_pcg_generator_set_status(generator, .Error, fmt.tprintf("Could not read %s", resolved))
		level_pcg_preview_set(id, nil, {}, false, .Error, generator.status_message, 0)
		level_pcg_ghost_rebuild(id)
		return false
	}

	request := LEVEL_PCG_JOB_REQUEST {
		generator_id = generator.id,
		seed         = generator.seed,
		bounds       = generator.bounds,
		have_bounds  = generator.have_bounds,
		graph_text   = data,
		graph_path   = strings.clone(resolved, allocator),
		graph_source = graph_source,
		subgraphs    = level_pcg_subgraphs_collect(resolved, allocator),
		graph_hash   = graph_hash,
	}
	if len(resolved_parameters.entries) > 0 {
		request.parameters = make([]LEVEL_PCG_PARAMETER_VALUE, len(resolved_parameters.entries), allocator)
		for entry, i in resolved_parameters.entries {
			request.parameters[i] = LEVEL_PCG_PARAMETER_VALUE {
				name  = strings.clone(entry.name, allocator),
				value = entry.value,
			}
		}
	}
	splat_revision := generator.uses_splat_routing ? LEVEL_DOC_VALUE.terrain.splat.revision : u64(0)
	request.source_hash = level_pcg_generator_source_hash(
		generator.seed, generator.bounds, generator.have_bounds, graph_hash,
		level_pcg_bounds_parameter_hash(generator), splat_revision,
	)
	if root, root_ok := level_pcg_bake_root(allocator); root_ok {
		request.asset_root = root
	}
	request.terrain = level_pcg_terrain_snapshot_init(&LEVEL_DOC_VALUE.terrain, allocator)
	uses_nav_sampler := strings.contains(string(request.graph_text), LEVEL_PCG_NAV_MESH_SAMPLER_TYPE)
	if !uses_nav_sampler {
		for entry in request.subgraphs {
			if strings.contains(entry.text, LEVEL_PCG_NAV_MESH_SAMPLER_TYPE) {
				uses_nav_sampler = true
				break
			}
		}
	}
	if uses_nav_sampler && (generator.have_bounds ||
	   generator.bounds.max.x > generator.bounds.min.x ||
	   generator.bounds.max.z > generator.bounds.min.z) {
		request.nav = level_pcg_nav_snapshot_build(generator.bounds, &request.terrain, allocator)
	}
	if len(generator.assets) > 0 {
		request.assets = make([]LEVEL_PCG_ASSET, len(generator.assets), allocator)
		for asset, i in generator.assets {
			copy_asset := asset
			if len(asset.source) > 0 do copy_asset.source = strings.clone(asset.source, allocator)
			if len(asset.tags) > 0 do copy_asset.tags = strings.clone(asset.tags, allocator)
			request.assets[i] = copy_asset
		}
		request.asset_metas = level_pcg_asset_metas_build(generator.assets[:], allocator)
	}
	request.sockets = level_pcg_socket_snapshots_build(allocator)
	if spline_id := level_pcg_generator_input_spline_id(generator); spline_id != CoreEditor.LEVEL_OBJECT_ID_INVALID {
		if spline_index := level_spline_index_by_id(spline_id); spline_index >= 0 {
			src := &LEVEL_DOC_VALUE.splines[spline_index]
			request.have_spline = true
			request.spline = src^
			request.spline.label = ""
			request.spline.tags = ""
			request.spline.points = make([dynamic]LEVEL_SPLINE_POINT, 0, len(src.points), allocator)
			for point in src.points do append(&request.spline.points, point)
		}
	}

	if allow_async {
		job := new(LEVEL_PCG_JOB, EXT.allocator)
		job.generator_id = id
		job.request = request
		initialized := EditorJob.editor_job_init_registry(
			&job.job, EXT.services, "BF_Editor_Level.PCGStep",
		)
		if !initialized {
			initialized = EditorJob.editor_job_init_global(
				&job.job, "BF_Editor_Level.PCGStep",
			)
		}
		if initialized {
			if EditorJob.editor_job_start(&job.job, level_pcg_job_run, rawptr(job)) {
				append(&LEVEL_PCG_STATE_VALUE.jobs, job)
				level_pcg_generator_set_status(generator, .Pending, "Evaluating...")
				level_pcg_preview_mark_pending(id, "Evaluating...")
				level_pcg_ghost_mark_stale(id)
				level_touch_authoring()
				return true
			}
			EditorJob.editor_job_destroy(&job.job)
		}
		free(job, EXT.allocator)
	}

	result: LEVEL_PCG_EVAL_RESULT
	level_pcg_job_compute_result(&request, &result)
	level_pcg_install_result(id, &result)
	ok := result.ok
	level_pcg_eval_result_free(&result, allocator)
	level_pcg_request_free(&request)
	return ok
}

// level_pcg_step is the .PostUpdate PCG system. It consumes finished generator
// jobs, cancels jobs whose generator vanished and prunes stale previews.
@(private)
level_pcg_step :: proc "c" (user: rawptr, dt: f32) {
	context = runtime.default_context()
	_ = user
	_ = dt
	if !LEVEL_PCG_STATE_VALUE.initialized do return
	if LEVEL_PCG_STATE_VALUE.jobs != nil {
		for i := len(LEVEL_PCG_STATE_VALUE.jobs) - 1; i >= 0; i -= 1 {
			job := LEVEL_PCG_STATE_VALUE.jobs[i]
			if job == nil {
				ordered_remove(&LEVEL_PCG_STATE_VALUE.jobs, i)
				continue
			}
			if level_pcg_generator_index_by_id(job.generator_id) < 0 {
				level_pcg_job_free(job)
				ordered_remove(&LEVEL_PCG_STATE_VALUE.jobs, i)
				continue
			}
			if EditorJob.editor_job_consume(&job.job) {
				id := job.generator_id
				if job.have_result {
					level_pcg_install_result(id, &job.result)
					level_pcg_eval_result_free(&job.result, runtime.heap_allocator())
					job.have_result = false
				}
				level_pcg_job_free(job)
				ordered_remove(&LEVEL_PCG_STATE_VALUE.jobs, i)
			}
		}
	}
	if LEVEL_PCG_STATE_VALUE.previews != nil {
		for i := len(LEVEL_PCG_STATE_VALUE.previews) - 1; i >= 0; i -= 1 {
			preview := &LEVEL_PCG_STATE_VALUE.previews[i]
			if level_pcg_generator_index_by_id(preview.id) < 0 {
				level_pcg_preview_free(preview)
				ordered_remove(&LEVEL_PCG_STATE_VALUE.previews, i)
			}
		}
	}
	level_pcg_ghosts_prune()
	level_pcg_graph_scan_step()
	_ = level_pcg_refresh_splat_changes(true)
	level_pcg_ghost_debounce_step()
}

// level_pcg_refresh_splat_changes re-evaluates bounds whose graph uses splat
// routing after the terrain splat revision moves (paint, layer add/delete/rename).
@(private)
level_pcg_refresh_splat_changes :: proc(allow_async := true) -> int {
	if !LEVEL_DOC_VALUE.open do return 0
	level_pcg_state_ensure()
	revision := LEVEL_DOC_VALUE.terrain.splat.revision
	if !LEVEL_PCG_STATE_VALUE.splat_revision_valid {
		LEVEL_PCG_STATE_VALUE.splat_revision_valid = true
		LEVEL_PCG_STATE_VALUE.splat_revision_seen = revision
		return 0
	}
	if revision == LEVEL_PCG_STATE_VALUE.splat_revision_seen do return 0
	LEVEL_PCG_STATE_VALUE.splat_revision_seen = revision
	refreshed := 0
	for i in 0 ..< len(LEVEL_DOC_VALUE.generators) {
		record := &LEVEL_DOC_VALUE.generators[i]
		if !record.uses_splat_routing do continue
		level_pcg_jobs_cancel_for(record.id)
		if level_pcg_evaluate_generator(record.id, allow_async) do refreshed += 1
	}
	return refreshed
}

@(private)
level_pcg_overlay_line :: proc(a, b: [3]f32, color: [4]f32, count: ^int) {
	if count^ + 2 > LEVEL_PCG_OVERLAY_CAP do return
	LEVEL_PCG_OVERLAY_VERTS[count^] = Core.Overlay_Line_Vertex{position = a, color = color}
	count^ += 1
	LEVEL_PCG_OVERLAY_VERTS[count^] = Core.Overlay_Line_Vertex{position = b, color = color}
	count^ += 1
}


@(private)
level_pcg_clear_overlay :: proc(renderer: ^Core.Renderer_Service_ABI) {
	if renderer == nil do return
	if LEVEL_PCG_STATE_VALUE.overlay_active && renderer.overlay_layer_lines_clear != nil {
		renderer.overlay_layer_lines_clear(2)
		LEVEL_PCG_STATE_VALUE.overlay_active = false
	}
	if LEVEL_PCG_STATE_VALUE.mesh_active && renderer.overlay_layer_mesh_clear != nil {
		renderer.overlay_layer_mesh_clear(2)
		LEVEL_PCG_STATE_VALUE.mesh_active = false
	}
}

// level_pcg_sync_overlay publishes ghost buffers on line layer 2 and mesh
// layer 2. Layers 0/1 stay owned by terrain, brushes and splines.
@(private)
level_pcg_sync_overlay :: proc(renderer: ^Core.Renderer_Service_ABI) {
	if renderer == nil do return
	if !LEVEL_PCG_STATE_VALUE.initialized ||
	   !LEVEL_PCG_STATE_VALUE.show_preview ||
	   (len(LEVEL_PCG_STATE_VALUE.ghosts) == 0 && !LEVEL_PCG_STATE_VALUE.drag_active) {
		if LEVEL_PCG_STATE_VALUE.initialized && !LEVEL_PCG_STATE_VALUE.show_preview {
			level_pcg_ghosts_clear()
		}
		level_pcg_clear_overlay(renderer)
		return
	}
	line_count := 0
	mesh_count := 0
	if LEVEL_PCG_STATE_VALUE.drag_active {
		lo := LEVEL_PCG_STATE_VALUE.drag_bounds.min
		hi := LEVEL_PCG_STATE_VALUE.drag_bounds.max
		ghost_color := [4]f32{0.55, 0.85, 1.2, 1}
		corners := [8][3]f32{
			{lo.x, lo.y, lo.z}, {hi.x, lo.y, lo.z}, {lo.x, lo.y, hi.z}, {hi.x, lo.y, hi.z},
			{lo.x, hi.y, lo.z}, {hi.x, hi.y, lo.z}, {lo.x, hi.y, hi.z}, {hi.x, hi.y, hi.z},
		}
		edges := [12][2]int{
			{0, 1}, {0, 2}, {1, 3}, {2, 3},
			{4, 5}, {4, 6}, {5, 7}, {6, 7},
			{0, 4}, {1, 5}, {2, 6}, {3, 7},
		}
		for edge in edges {
			level_pcg_overlay_line(corners[edge[0]], corners[edge[1]], ghost_color, &line_count)
		}
		grid_color := [4]f32{0.35, 0.55, 0.85, 1}
		grid_step := f32(4)
		lines_x := int((hi.x - lo.x) / grid_step)
		lines_z := int((hi.z - lo.z) / grid_step)
		for i in 0 ..< min(lines_x, 32) {
			x := lo.x + f32(i) * grid_step
			level_pcg_overlay_line({x, lo.y, lo.z}, {x, lo.y, hi.z}, grid_color, &line_count)
		}
		for i in 0 ..< min(lines_z, 32) {
			z := lo.z + f32(i) * grid_step
			level_pcg_overlay_line({lo.x, lo.y, z}, {hi.x, lo.y, z}, grid_color, &line_count)
		}
	}
	for &ghost in LEVEL_PCG_STATE_VALUE.ghosts {
		if !level_layer_object_visible(ghost.bounds_id) do continue
		selected := ghost.bounds_id == LEVEL.selected_generator_id ||
		            level_pcg_selection_has(ghost.bounds_id)
		include_full := selected || LEVEL_PCG_STATE_VALUE.ghost_show_all
		for vertex in ghost.bounds_lines {
			if line_count >= LEVEL_PCG_OVERLAY_CAP do break
			LEVEL_PCG_OVERLAY_VERTS[line_count] = vertex
			line_count += 1
		}
		if !include_full do continue
		for vertex in ghost.spacing_lines {
			if line_count >= LEVEL_PCG_OVERLAY_CAP do break
			LEVEL_PCG_OVERLAY_VERTS[line_count] = vertex
			line_count += 1
		}
		for vertex in ghost.density_lines {
			if line_count >= LEVEL_PCG_OVERLAY_CAP do break
			LEVEL_PCG_OVERLAY_VERTS[line_count] = vertex
			line_count += 1
		}
		for vertex in ghost.applied_lines {
			if line_count >= LEVEL_PCG_OVERLAY_CAP do break
			LEVEL_PCG_OVERLAY_VERTS[line_count] = vertex
			line_count += 1
		}
		for vertex in ghost.applied_mesh {
			if mesh_count >= LEVEL_PCG_MESH_CAP do break
			LEVEL_PCG_MESH_VERTS[mesh_count] = vertex
			mesh_count += 1
		}
	}
	if line_count > 0 && renderer.overlay_layer_lines_set != nil {
		if renderer.overlay_layer_lines_set(2, &LEVEL_PCG_OVERLAY_VERTS[0], u32(line_count)) {
			LEVEL_PCG_STATE_VALUE.overlay_active = true
		}
	} else if LEVEL_PCG_STATE_VALUE.overlay_active && renderer.overlay_layer_lines_clear != nil {
		renderer.overlay_layer_lines_clear(2)
		LEVEL_PCG_STATE_VALUE.overlay_active = false
	}
	if mesh_count > 0 && renderer.overlay_layer_mesh_set != nil {
		if renderer.overlay_layer_mesh_set(2, &LEVEL_PCG_MESH_VERTS[0], u32(mesh_count)) {
			LEVEL_PCG_STATE_VALUE.mesh_active = true
		}
	} else if LEVEL_PCG_STATE_VALUE.mesh_active && renderer.overlay_layer_mesh_clear != nil {
		renderer.overlay_layer_mesh_clear(2)
		LEVEL_PCG_STATE_VALUE.mesh_active = false
	}
}

@(private)
level_pcg_status_name :: proc(status: LEVEL_PCG_STATUS) -> string {
	switch status {
	case .Idle:    return "Idle"
	case .Pending: return "Evaluating"
	case .Ok:      return "Ready"
	case .Error:   return "Error"
	}
	return "Idle"
}

// Generator authoring helpers shared by the panel and undo commands.
@(private)
level_pcg_add_default_generator_entry :: proc() -> int {
	index := level_pcg_generator_add_default(&LEVEL_DOC_VALUE.generators, EXT.allocator)
	if index < 0 do return -1
	record := &LEVEL_DOC_VALUE.generators[index]
	distance := max(LEVEL_PCG_BOUNDS_DEFAULT_HALF_X * 2.5, LEVEL_VIEWPORT_PLACEMENT_DISTANCE)
	position := level_viewport_placement_position(distance)
	position.y -= LEVEL_PCG_BOUNDS_DEFAULT_HALF_Y
	level_pcg_bounds_apply_default_box(record, position)
	level_pcg_selection_set(record.id)
	_ = level_undo_push_pcg_add(index)
	return index
}

@(private)
level_pcg_generator_is_selected :: proc(id: CoreEditor.Level_Object_ID) -> bool {
	return level_pcg_selection_has(id) || id == LEVEL.selected_generator_id
}

@(private)
level_pcg_delete_selected_generator :: proc() -> bool {
	level_pcg_selection_prune()
	indices := make([dynamic]int, 0, 4, EXT.allocator)
	defer delete(indices)
	ids := make([dynamic]CoreEditor.Level_Object_ID, 0, 4, EXT.allocator)
	defer delete(ids)
	for generator, index in LEVEL_DOC_VALUE.generators {
		if !level_pcg_generator_is_selected(generator.id) do continue
		append(&indices, index)
		append(&ids, generator.id)
	}
	if len(indices) == 0 do return false
	entries := make([]LEVEL_UNDO_PCG_ENTRY, len(indices), EXT.allocator)
	removed_count := 0
	for k := len(ids) - 1; k >= 0; k -= 1 {
		id := ids[k]
		index := level_pcg_generator_index_by_id(id)
		if index < 0 do continue
		removed := level_pcg_generator_clone(&LEVEL_DOC_VALUE.generators[index], EXT.allocator)
		if !level_pcg_generator_remove_at(&LEVEL_DOC_VALUE.generators, index, EXT.allocator) {
			level_pcg_generator_free(&removed, EXT.allocator)
			continue
		}
		entries[removed_count] = LEVEL_UNDO_PCG_ENTRY{index = index, generator = removed}
		removed_count += 1
		level_pcg_jobs_cancel_for(id)
		level_pcg_graph_cache_clear(id)
		level_pcg_preview_remove(id)
	}
	level_pcg_selection_clear()
	if removed_count == 0 {
		delete(entries, EXT.allocator)
		return false
	}
	if removed_count != len(entries) do entries = entries[:removed_count]
	if removed_count == 1 {
		entry := entries[0]
		delete(entries, EXT.allocator)
		_ = level_undo_push_pcg_remove(entry.index, entry.generator)
		return true
	}
	_ = level_undo_push_pcg_remove_many(entries)
	return true
}
