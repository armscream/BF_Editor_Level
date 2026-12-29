// PCG authoring data and the deterministic node-graph evaluator. The kernel is
// UI-independent: point sets live in the PCG data registry, heavy values move
// through node handles, and every random decision derives from the generator,
// node, source and sample identity so worker order cannot change results.
package BF_Editor_Level

import "core:fmt"
import "core:math"
import "core:mem"
import "core:strings"
import "core:time"
import Core "../../Core"
import CoreEditor "../../Core/Editor"
import mth "../../Core/BF_Math"
import CGUI "../../Modules/BF_UI/facade"

LEVEL_PCG_GRAPH_TOOL_KEY :: "level_pcg_graph"
LEVEL_DIALOG_PCG_GRAPH :: "level/pcg_graph"
LEVEL_DIALOG_PCG_GRAPH_PATH :: "level/pcg_graph_path"
LEVEL_DIALOG_PCG_ASSET :: "level/pcg_asset"
LEVEL_PCG_GRAPH_KIND :: "PCG"
LEVEL_PCG_OUTPUT_TYPE :: "PCG Output"
LEVEL_PCG_PLACEMENT_OUTPUT_TYPE :: "Placement Output"
LEVEL_PCG_COMMIT_OUTPUT_TYPE :: "Commit Output"
LEVEL_PCG_BAKE_OUTPUT_TYPE :: "Bake Output"
LEVEL_PCG_SPLINE_MODE_DISTANCE :: "Distance"
LEVEL_PCG_SPLINE_MODE_COUNT :: "Count"
LEVEL_PCG_SPLINE_MODES := [2]string {
	LEVEL_PCG_SPLINE_MODE_DISTANCE,
	LEVEL_PCG_SPLINE_MODE_COUNT,
}
LEVEL_PCG_GRAPH_FILE :: "pcg.bgraph"
LEVEL_PCG_GRAPH_DEFAULT_PATH :: "assets/graphs/pcg/pcg.bgraph"
LEVEL_PCG_SPLAT_LAYER_KEY :: "Splat Layer"
LEVEL_PCG_SPLAT_LAYER_NONE :: "(none)"

LEVEL_PCG_TYPE_POINTS :: "point_set"
LEVEL_PCG_TYPE_OBJECT_PIPELINE :: "object_pipeline"
LEVEL_PCG_TYPE_ASSET_TYPE :: "asset_type"
LEVEL_PCG_COLOUR_POINTS :: CGUI.Colour{0.42, 0.82, 0.55, 1}
LEVEL_PCG_COLOUR_ASSET_TYPE :: CGUI.Colour{0.95, 0.72, 0.35, 1}

// Budgets scale with the authoring target: a stress map scatters several
// thousand instances per generator, so the preview/commit/rejection caps must
// not silently truncate a normal large-map generator.
LEVEL_PCG_MAX_POINTS :: 32768
LEVEL_PCG_POINT_SET_CAPACITY :: 64
LEVEL_PCG_COMMIT_CAP :: 16384
LEVEL_PCG_MAX_GENERATORS :: 256
LEVEL_PCG_MAX_CLIPBOARD :: 64

LEVEL_PCG_POINT_FLAG :: enum u8 {
	Pinned,
	Overridden,
}

LEVEL_PCG_VARIATION_FLAG :: enum u8 {
	Verified,
	Deterministic,
	Seed_Semantics,
	Socket_Anchored,
	Aligned,
}

LEVEL_PCG_ASSET :: struct {
	asset_id: Core.Asset_ID,
	source:   string, // owned; relative to the asset root or absolute
	weight:   f32,
	tags:     string, // owned; variant tags from a cooked `.bvar` manifest
}

LEVEL_PCG_COMMITTED_ENTITY :: struct {
	stable_id:    CoreEditor.Level_Object_ID,
	entity_index: u32, // live MapDB reference; validated against the entity on reconcile
}

// A manual transform override keyed by stable point ID. Overrides survive
// regeneration and are persisted in `.blevel` section 17.
LEVEL_PCG_OVERRIDE :: struct {
	stable_id:      CoreEditor.Level_Object_ID,
	position:       [3]f32,
	rotation:       quaternion128,
	scale:          [3]f32,
	has_transform:  bool,
	has_asset_slot: bool,
	asset_slot:     u32,
}

LEVEL_PCG_COMMIT_HOOKS :: struct {
	user:          rawptr,
	spawn:         proc(user: rawptr, desc: Core.Map_DB_Entity_Desc) -> (Core.Map_DB_Service_Result, u32),
	spawn_at:      proc(user: rawptr, entity_index: u32, desc: Core.Map_DB_Entity_Desc) -> Core.Map_DB_Service_Result,
	remove:        proc(user: rawptr, entity_index: u32) -> Core.Map_DB_Service_Result,
	get:           proc(user: rawptr, entity_index: u32, out: ^Core.Map_DB_Entity_Info) -> Core.Map_DB_Service_Result,
	set_transform: proc(user: rawptr, entity_index: u32, transform: Core.Map_DB_Transform) -> Core.Map_DB_Service_Result,
	// set_archetype is optional for legacy tests; commit requires it when a
	// spawned point carries an Entity Spawner archetype.
	set_archetype: proc(user: rawptr, entity_index: u32, archetype: string) -> Core.Map_DB_Service_Result,
}

LEVEL_PCG_POINT_ARCHETYPE_CAP :: 40

LEVEL_PCG_POINT :: struct {
	id:         CoreEditor.Level_Object_ID,
	position:   [3]f32,
	rotation:   quaternion128,
	scale:      [3]f32,
	normal:     [3]f32,
	density:    f32,
	seed:       u64,
	source:     CoreEditor.Level_Object_ID,
	asset_slot: u32,
	variant_id: u32,
	variation_hash: u64,
	variation_flags: bit_set[LEVEL_PCG_VARIATION_FLAG; u8],
	attributes: u32,
	pipeline:   u16,
	layer:      u8,
	flags:      bit_set[LEVEL_PCG_POINT_FLAG; u8],
	// Optional Entity Spawner archetype copied by value so points survive
	// previews, loops and worker results without per-point string ownership.
	spawn_archetype:     [LEVEL_PCG_POINT_ARCHETYPE_CAP]u8,
	spawn_archetype_len: u8,
}

LEVEL_PCG_VALUE_KIND :: enum u8 {
	Points,
	Param,
}

LEVEL_PCG_PARAM_KIND :: enum u8 {
	Int,
	Float,
	Bool,
	Vec3,
	String,
}

// LEVEL_PCG_PARAM_VALUE is the non-spatial Attribute Set / Param payload carried
// by Param pins. Strings stored in an eval set are owned by the env allocator.
LEVEL_PCG_PARAM_VALUE :: struct {
	kind:         LEVEL_PCG_PARAM_KIND,
	int_value:    i64,
	float_value:  f32,
	bool_value:   bool,
	vec3_value:   [3]f32,
	string_value: string,
}

LEVEL_PCG_POINT_SET :: struct {
	kind:   LEVEL_PCG_VALUE_KIND,
	points: [dynamic]LEVEL_PCG_POINT,
	param:  LEVEL_PCG_PARAM_VALUE,
}

LEVEL_PCG_OUTPUT_POLICY :: enum u8 {
	Preview_Only,
	Commit_Entities,
	Bake_Assets,
}

LEVEL_PCG_STATUS :: enum u8 {
	Idle,
	Pending,
	Ok,
	Error,
}

LEVEL_PCG_INPUT_KIND :: enum u8 {
	Spline,
	Terrain_Region,
}

LEVEL_PCG_INPUT_REF :: struct {
	kind:      LEVEL_PCG_INPUT_KIND,
	object_id: CoreEditor.Level_Object_ID,
}

LEVEL_PCG_BOUNDS_SHAPE :: enum u8 {
	Box,
	Sphere,
	Capsule,
	Spline,
	Terrain_Region,
}

LEVEL_PCG_PREVIEW_FLAG :: enum u8 {
	Bounds,
	Spacing,
	Applied,
	Excluded,
	Density,
	Splat_Mask,
}

LEVEL_PCG_PARAMETER_VALUE :: struct {
	name:  string, // owned
	value: f32,
}

LEVEL_PCG_GENERATOR :: struct {
	id:               CoreEditor.Level_Object_ID,
	name:             string, // owned; empty derives a label from the id
	graph_path:       string, // owned; relative to the project or absolute
	graph_asset:      Core.Asset_Ref, // persistent PCG_Graph asset reference
	graph_version:    u32,
	input_refs:       [dynamic]LEVEL_PCG_INPUT_REF,
	assets:           [dynamic]LEVEL_PCG_ASSET, // model references selected per point
	committed:        [dynamic]LEVEL_PCG_COMMITTED_ENTITY,
	overrides:        [dynamic]LEVEL_PCG_OVERRIDE,
	parameters:       [dynamic]LEVEL_PCG_PARAMETER_VALUE,
	seed:             u64,
	// Bounds are authored as a shape in local space plus a world transform;
	// `bounds`/`have_bounds` cache the transformed world AABB for evaluation and
	// older direct-AABB callers.
	shape:            LEVEL_PCG_BOUNDS_SHAPE,
	local_bounds:     mth.AABB,
	shape_params:     [3]f32, // sphere radius; capsule radius/height; spline width/height
	transform:        Core.Map_DB_Transform,
	bounds:           mth.AABB,
	have_bounds:      bool,
	preview_flags:    bit_set[LEVEL_PCG_PREVIEW_FLAG; u8],
	output_policy:    LEVEL_PCG_OUTPUT_POLICY,
	runtime_policy:   LEVEL_PCG_RUNTIME_POLICY,
	partition_cell_size: f32,
	last_source_hash: u64,
	last_graph_hash:  u64,
	last_status:      LEVEL_PCG_STATUS,
	status_message:   string, // owned
	uses_splat_routing: bool, // runtime only; not persisted
}

LEVEL_PCG_BOUNDS :: LEVEL_PCG_GENERATOR

LEVEL_PCG_TERRAIN_SNAPSHOT :: struct {
	valid:          bool,
	has_heights:    bool,
	cells:          u32,
	cell_size:      f32,
	origin:         [3]f32,
	heights:        []f32,
	splat_width:       u32,
	splat_height:      u32,
	splat_texels:      []u8,
	splat_layer_count: u32,
	splat_names:       [LEVEL_SPLAT_MAX_LAYERS]LEVEL_SPLAT_Layer_Name,
	splat_revision:    u64,
}

// LEVEL_PCG_NAV_SNAPSHOT is the bounded walkable grid sampled from the active
// nav mesh on the main thread before an evaluation job starts. Workers sample
// it without touching the live Core nav service.
LEVEL_PCG_NAV_SNAPSHOT :: struct {
	valid:     bool,
	origin:    [3]f32, // world position of sample (0, 0)
	cell_size: f32,    // sample spacing after any budget coarsening
	width:     int,
	height:    int,
	walkable:  []u8,   // owned; 1 = walkable cell
	heights:   []f32,  // owned; world Y per sample
}

LEVEL_PCG_DIAGNOSTIC :: struct {
	node_index: u32,
	message:    string, // owned
}

LEVEL_PCG_REJECT_KIND :: enum u8 {
	Height,
	Slope,
	Splat,
	Spacing,
	Probability,
	Bounds,
	Constraint,
	Socket,
	Density,
	Overlap,
	Attribute,
	Distance,
	Tag,
	Transform,
	Texture,
	Range,
	Selection,
}

LEVEL_PCG_REJECTED_POINT :: struct {
	point:  LEVEL_PCG_POINT,
	reason: LEVEL_PCG_REJECT_KIND,
}

LEVEL_PCG_SAMPLER_KIND :: enum u8 {
	Grid,
	Scatter,
	Spline,
	Discs,
}

// LEVEL_PCG_SAMPLER_HINT carries spacing hints and the stable-ID policy. Grid,
// spline, socket, mesh and attempt-indexed scatter/cluster samplers preserve
// point IDs when later filters or density change; samplers that renumber by
// accepted output order must set id_stable=false and are documented as
// density-dependent.
LEVEL_PCG_SAMPLER_HINT :: struct {
	kind:        LEVEL_PCG_SAMPLER_KIND,
	node_index:  u32,
	spacing:     f32,
	jitter:      f32,
	count:       int,
	have_bounds: bool,
	bounds:      mth.AABB,
	id_stable:   bool,
}

LEVEL_PCG_REJECTED_CAP :: 16384

LEVEL_PCG_NODE_STAT :: struct {
	node_index:     u32,
	type_name:      string, // owned
	output_count:   int,
	elapsed_ms:     f32,
	attribute_text: string, // owned; attribute schema/sample for the node output
}

LEVEL_PCG_EVAL_INPUT :: struct {
	generator_id: CoreEditor.Level_Object_ID,
	seed:         u64,
	bounds:       mth.AABB,
	have_bounds:  bool,
	terrain:      ^LEVEL_PCG_TERRAIN_SNAPSHOT,
	nav:          ^LEVEL_PCG_NAV_SNAPSHOT,
	spline:       ^LEVEL_SPLINE,
	assets:       []LEVEL_PCG_ASSET,
	asset_metas:  []LEVEL_PCG_ASSET_META,
	sockets:      []LEVEL_PCG_SOCKET_SNAPSHOT,
	parameters:   []LEVEL_PCG_PARAMETER_VALUE,
	graph_path:   string,
	graph_source: string,
	subgraphs:    []LEVEL_PCG_SUBGRAPH_TEXT,
	asset_root:   string,
}

LEVEL_PCG_EVAL_RESULT :: struct {
	points:          [dynamic]LEVEL_PCG_POINT,
	bounds:          mth.AABB,
	have_bounds:     bool,
	diagnostics:     [dynamic]LEVEL_PCG_DIAGNOSTIC,
	node_stats:      [dynamic]LEVEL_PCG_NODE_STAT,
	rejected:        [dynamic]LEVEL_PCG_REJECTED_POINT,
	samplers:        [dynamic]LEVEL_PCG_SAMPLER_HINT,
	attribute_store: LEVEL_PCG_ATTRIBUTE_STORE,
	output_type:     string, // owned; output sink node type
	output_label:    string, // owned; output sink name prefix / model name override
	output_cap:      int,    // 0 = policy default
	source_hash:     u64,
	graph_hash:      u64,
	ok:              bool,
}

LEVEL_PCG_OUTPUT_KEY :: struct {
	node: CGUI.Graph_Node_ID,
	port: CGUI.Graph_Port_ID,
}

LEVEL_PCG_EVAL_ENV :: struct {
	graph:           ^CGUI.Node_Graph,
	input:           LEVEL_PCG_EVAL_INPUT,
	allocator:       mem.Allocator,
	sets:            [dynamic]LEVEL_PCG_POINT_SET,
	attribute_store: LEVEL_PCG_ATTRIBUTE_STORE,
	asset_types:     [dynamic]LEVEL_PCG_ASSET_TYPE_VALUE,
	memo:            map[CGUI.Graph_Node_ID]int,
	output_memo:     map[LEVEL_PCG_OUTPUT_KEY]int,
	stat_counts:     map[CGUI.Graph_Node_ID]int,
	active:          map[CGUI.Graph_Node_ID]bool,
	result:          ^LEVEL_PCG_EVAL_RESULT,
	calls:           int,
	graph_path:      string,
	graph_source:    string,
	subgraph_inputs: []LEVEL_PCG_SUBGRAPH_BINDING,
	subgraph_stack:  [dynamic]string,
	loop_iterations_remaining: int,
}

@(private)
level_pcg_hash64 :: proc(value: u64) -> u64 {
	x := value
	x = (x ~ (x >> 30)) * 0xBF58_476D_1CE4_E5B9
	x = (x ~ (x >> 27)) * 0x94D0_49BB_1331_11EB
	return x ~ (x >> 31)
}

@(private)
level_pcg_hash_combine :: proc(a, b: u64) -> u64 {
	return level_pcg_hash64(a ~ (b + 0x9E37_79B9_7F4A_7C15 + (a << 6) + (a >> 2)))
}

@(private)
level_pcg_rng_next :: proc(state: ^u64) -> u64 {
	state^ = level_pcg_hash64(state^ + 0x9E37_79B9_7F4A_7C15)
	return state^
}

@(private)
level_pcg_rng_unit :: proc(state: ^u64) -> f32 {
	return f32(level_pcg_rng_next(state) >> 40) / 16_777_216.0
}

@(private)
level_pcg_make_point_id :: proc(
	generator_id: CoreEditor.Level_Object_ID,
	node_index: u32,
	source_id: CoreEditor.Level_Object_ID,
	sample_index: u64,
) -> CoreEditor.Level_Object_ID {
	gen_hash := level_pcg_hash_combine(u64(generator_id), u64(generator_id >> 64))
	source_hash := level_pcg_hash_combine(u64(source_id), u64(source_id >> 64))
	low := level_pcg_hash_combine(
		level_pcg_hash_combine(gen_hash, source_hash),
		level_pcg_hash_combine(u64(node_index), sample_index),
	)
	high := level_pcg_hash_combine(low ~ 0xA5A5_5A5A_C3C3_3C3C, level_pcg_hash_combine(u64(node_index), sample_index))
	id := CoreEditor.Level_Object_ID((u128(high) << 64) | u128(low))
	if id == CoreEditor.LEVEL_OBJECT_ID_INVALID do return CoreEditor.Level_Object_ID(1)
	return id
}

@(private)
level_pcg_generator_free :: proc(generator: ^LEVEL_PCG_GENERATOR, allocator := context.allocator) {
	if generator == nil do return
	if len(generator.name) > 0 do delete(generator.name, allocator)
	if len(generator.graph_path) > 0 do delete(generator.graph_path, allocator)
	if len(generator.status_message) > 0 do delete(generator.status_message, allocator)
	if generator.input_refs != nil do delete(generator.input_refs)
	for &asset in generator.assets {
		if len(asset.source) > 0 do delete(asset.source, allocator)
		if len(asset.tags) > 0 do delete(asset.tags, allocator)
	}
	if generator.assets != nil do delete(generator.assets)
	if generator.committed != nil do delete(generator.committed)
	if generator.overrides != nil do delete(generator.overrides)
	for &parameter in generator.parameters {
		if len(parameter.name) > 0 do delete(parameter.name, allocator)
	}
	if generator.parameters != nil do delete(generator.parameters)
	generator^ = {}
}

@(private)
level_pcg_generator_clone :: proc(
	src: ^LEVEL_PCG_GENERATOR,
	allocator := context.allocator,
) -> LEVEL_PCG_GENERATOR {
	out := src^
	out.name = ""
	out.graph_path = ""
	out.status_message = ""
	out.input_refs = nil
	out.assets = nil
	out.committed = nil
	out.overrides = nil
	out.parameters = nil
	if len(src.name) > 0 do out.name = strings.clone(src.name, allocator)
	if len(src.graph_path) > 0 do out.graph_path = strings.clone(src.graph_path, allocator)
	if len(src.status_message) > 0 do out.status_message = strings.clone(src.status_message, allocator)
	if len(src.input_refs) > 0 {
		out.input_refs = make([dynamic]LEVEL_PCG_INPUT_REF, 0, len(src.input_refs), allocator)
		for ref in src.input_refs do append(&out.input_refs, ref)
	}
	if len(src.assets) > 0 {
		out.assets = make([dynamic]LEVEL_PCG_ASSET, 0, len(src.assets), allocator)
		for asset in src.assets {
			copy_asset := asset
			if len(asset.source) > 0 do copy_asset.source = strings.clone(asset.source, allocator)
			if len(asset.tags) > 0 do copy_asset.tags = strings.clone(asset.tags, allocator)
			append(&out.assets, copy_asset)
		}
	}
	if len(src.committed) > 0 {
		out.committed = make([dynamic]LEVEL_PCG_COMMITTED_ENTITY, 0, len(src.committed), allocator)
		for entry in src.committed do append(&out.committed, entry)
	}
	if len(src.overrides) > 0 {
		out.overrides = make([dynamic]LEVEL_PCG_OVERRIDE, 0, len(src.overrides), allocator)
		for entry in src.overrides do append(&out.overrides, entry)
	}
	if len(src.parameters) > 0 {
		out.parameters = make([dynamic]LEVEL_PCG_PARAMETER_VALUE, 0, len(src.parameters), allocator)
		for parameter in src.parameters {
			copy := parameter
			if len(parameter.name) > 0 do copy.name = strings.clone(parameter.name, allocator)
			append(&out.parameters, copy)
		}
	}
	return out
}

@(private)
level_pcg_generators_clear :: proc(generators: ^[dynamic]LEVEL_PCG_GENERATOR, allocator := context.allocator) {
	if generators == nil do return
	for &generator in generators^ do level_pcg_generator_free(&generator, allocator)
	if generators^ != nil do delete(generators^)
	generators^ = nil
}

@(private)
level_pcg_terrain_snapshot_init :: proc(
	terrain: ^LEVEL_TERRAIN,
	allocator: mem.Allocator,
) -> LEVEL_PCG_TERRAIN_SNAPSHOT {
	snapshot: LEVEL_PCG_TERRAIN_SNAPSHOT
	if terrain == nil || terrain.cells == 0 || !(terrain.cell_size > 0) do return snapshot
	snapshot.valid = true
	snapshot.cells = terrain.cells
	snapshot.cell_size = terrain.cell_size
	snapshot.origin = terrain.origin
	if terrain.heights != nil {
		snapshot.has_heights = true
		snapshot.heights = make([]f32, len(terrain.heights), allocator)
		copy(snapshot.heights, terrain.heights)
	}
	if terrain.splat.texels != nil && terrain.splat.width > 0 && terrain.splat.height > 0 {
		snapshot.splat_width = terrain.splat.width
		snapshot.splat_height = terrain.splat.height
		snapshot.splat_texels = make([]u8, len(terrain.splat.texels), allocator)
		copy(snapshot.splat_texels, terrain.splat.texels)
	}
	snapshot.splat_layer_count = terrain.splat.layer_count
	snapshot.splat_names = terrain.splat.names
	snapshot.splat_revision = terrain.splat.revision
	return snapshot
}

@(private)
level_pcg_terrain_snapshot_free :: proc(
	snapshot: ^LEVEL_PCG_TERRAIN_SNAPSHOT,
	allocator: mem.Allocator,
) {
	if snapshot == nil do return
	if snapshot.heights != nil do delete(snapshot.heights, allocator)
	if snapshot.splat_texels != nil do delete(snapshot.splat_texels, allocator)
	snapshot^ = {}
}

@(private)
level_pcg_snapshot_height_at :: proc(
	snapshot: ^LEVEL_PCG_TERRAIN_SNAPSHOT,
	x, z: f32,
) -> (height: f32, ok: bool) {
	if snapshot == nil || !snapshot.valid || !snapshot.has_heights || snapshot.heights == nil {
		return 0, false
	}
	if snapshot.cells == 0 || !(snapshot.cell_size > 0) do return 0, false
	fx := (x - snapshot.origin.x) / snapshot.cell_size
	fz := (z - snapshot.origin.z) / snapshot.cell_size
	limit := f32(snapshot.cells)
	if fx < 0 || fz < 0 || fx > limit || fz > limit do return 0, false
	x0 := u32(fx)
	z0 := u32(fz)
	x1 := min(x0 + 1, snapshot.cells)
	z1 := min(z0 + 1, snapshot.cells)
	tx := fx - f32(x0)
	tz := fz - f32(z0)
	stride := int(snapshot.cells + 1)
	base := int(z0) * stride
	top := int(z1) * stride
	h00 := snapshot.heights[base + int(x0)]
	h10 := snapshot.heights[base + int(x1)]
	h01 := snapshot.heights[top + int(x0)]
	h11 := snapshot.heights[top + int(x1)]
	return mth.bilinear(h00, h10, h01, h11, tx, tz), true
}

@(private)
level_pcg_snapshot_normal_at :: proc(
	snapshot: ^LEVEL_PCG_TERRAIN_SNAPSHOT,
	x, z: f32,
) -> [3]f32 {
	if snapshot == nil || !snapshot.valid || !snapshot.has_heights do return {0, 1, 0}
	step := max(snapshot.cell_size, 0.001)
	span := f32(snapshot.cells) * snapshot.cell_size
	min_x := snapshot.origin.x
	max_x := snapshot.origin.x + span
	min_z := snapshot.origin.z
	max_z := snapshot.origin.z + span
	clamp_x := clamp(x, min_x, max_x)
	clamp_z := clamp(z, min_z, max_z)
	height_or :: proc(snap: ^LEVEL_PCG_TERRAIN_SNAPSHOT, px, pz, fallback: f32) -> f32 {
		if h, ok := level_pcg_snapshot_height_at(snap, px, pz); ok do return h
		return fallback
	}
	center, _ := level_pcg_snapshot_height_at(snapshot, clamp_x, clamp_z)
	hl := height_or(snapshot, clamp(clamp_x - step, min_x, max_x), clamp_z, center)
	hr := height_or(snapshot, clamp(clamp_x + step, min_x, max_x), clamp_z, center)
	hd := height_or(snapshot, clamp_x, clamp(clamp_z - step, min_z, max_z), center)
	hu := height_or(snapshot, clamp_x, clamp(clamp_z + step, min_z, max_z), center)
	normal := [3]f32{-(hr - hl) / (2 * step), 1, -(hu - hd) / (2 * step)}
	return mth.vec3_norm(normal)
}

@(private)
level_pcg_snapshot_terrain_bounds :: proc(
	snapshot: ^LEVEL_PCG_TERRAIN_SNAPSHOT,
) -> (bounds: mth.AABB, ok: bool) {
	if snapshot == nil || !snapshot.valid do return {}, false
	span := f32(snapshot.cells) * snapshot.cell_size
	bounds.min = {snapshot.origin.x, snapshot.origin.y, snapshot.origin.z}
	bounds.max = {snapshot.origin.x + span, snapshot.origin.y, snapshot.origin.z + span}
	if snapshot.has_heights && len(snapshot.heights) > 0 {
		lo := snapshot.heights[0]
		hi := snapshot.heights[0]
		for h in snapshot.heights {
			lo = min(lo, h)
			hi = max(hi, h)
		}
		bounds.min.y = lo
		bounds.max.y = hi
	}
	return bounds, true
}

@(private)
level_pcg_snapshot_splat_layer :: proc(
	snapshot: ^LEVEL_PCG_TERRAIN_SNAPSHOT,
	x, z: f32,
) -> (layer: u8, ok: bool) {
	if snapshot == nil || !snapshot.valid || snapshot.splat_texels == nil ||
	   snapshot.splat_width == 0 || snapshot.splat_height == 0 {
		return 0, false
	}
	span := f32(snapshot.cells) * snapshot.cell_size
	if !(span > 0) do return 0, false
	if x < snapshot.origin.x || x > snapshot.origin.x + span ||
	   z < snapshot.origin.z || z > snapshot.origin.z + span {
		return 0, false
	}
	u := clamp((x - snapshot.origin.x) / span, 0, 1)
	v := clamp((z - snapshot.origin.z) / span, 0, 1)
	w := int(snapshot.splat_width)
	h := int(snapshot.splat_height)
	tx := clamp(int(math.floor(u * f32(w))), 0, w - 1)
	tz := clamp(int(math.floor(v * f32(h))), 0, h - 1)
	return snapshot.splat_texels[tz * w + tx], true
}

@(private)
level_pcg_eval_diag :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^CGUI.Graph_Node,
	format: string,
	args: ..any,
) {
	message := fmt.aprintf(format, ..args, allocator = env.allocator)
	append(&env.result.diagnostics, LEVEL_PCG_DIAGNOSTIC {
		node_index = node != nil ? node.id.index : 0,
		message    = message,
	})
}

@(private)
level_pcg_eval_result_free :: proc(
	result: ^LEVEL_PCG_EVAL_RESULT,
	allocator := context.allocator,
) {
	if result == nil do return
	if result.points != nil do delete(result.points)
	for &diag in result.diagnostics {
		if len(diag.message) > 0 do delete(diag.message, allocator)
	}
	if result.diagnostics != nil do delete(result.diagnostics)
	for &stat in result.node_stats {
		if len(stat.type_name) > 0 do delete(stat.type_name, allocator)
		if len(stat.attribute_text) > 0 do delete(stat.attribute_text, allocator)
	}
	if result.node_stats != nil do delete(result.node_stats)
	if result.rejected != nil do delete(result.rejected)
	if result.samplers != nil do delete(result.samplers)
	if len(result.output_type) > 0 do delete(result.output_type, allocator)
	if len(result.output_label) > 0 do delete(result.output_label, allocator)
	level_pcg_attribute_store_free(&result.attribute_store, allocator)
	result^ = {}
}

@(private)
level_pcg_config_f32 :: proc(
	graph: ^CGUI.Node_Graph,
	node: ^CGUI.Graph_Node,
	key: string,
	fallback: f32,
) -> f32 {
	if value, found := CGUI.Graph_Get_Config_Value(graph, node.id, key); found {
		if scalar, ok := level_graph_scalar_of(value); ok do return scalar
	}
	return fallback
}

@(private)
level_pcg_config_int :: proc(
	graph: ^CGUI.Node_Graph,
	node: ^CGUI.Graph_Node,
	key: string,
	fallback: int,
) -> int {
	if value, found := CGUI.Graph_Get_Config_Value(graph, node.id, key); found {
		if scalar, ok := level_graph_scalar_of(value); ok do return int(scalar)
	}
	return fallback
}

@(private)
level_pcg_config_text :: proc(
	graph: ^CGUI.Node_Graph,
	node: ^CGUI.Graph_Node,
	key: string,
) -> (string, bool) {
	if value, found := CGUI.Graph_Get_Config_Value(graph, node.id, key); found {
		if text, ok := value.(string); ok do return text, true
	}
	return "", false
}

@(private)
level_pcg_input_port :: proc(node: ^CGUI.Graph_Node, name: string) -> ^CGUI.Graph_Port {
	for &port in node.ports {
		if !port.alive || port.name != name do continue
		if port.direction != .Input && port.direction != .Both do continue
		return &port
	}
	return nil
}

@(private)
level_pcg_env_new_set :: proc(env: ^LEVEL_PCG_EVAL_ENV) -> int {
	append(&env.sets, LEVEL_PCG_POINT_SET {
		points = make([dynamic]LEVEL_PCG_POINT, 0, 16, env.allocator),
	})
	return len(env.sets) - 1
}

@(private)
level_pcg_eval_input_set :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^CGUI.Graph_Node,
	name: string,
	depth: int,
) -> int {
	port := level_pcg_input_port(node, name)
	if port == nil {
		level_pcg_eval_diag(env, node, "%s is missing the '%s' input", node.type_name, name)
		return -1
	}
	for &wire in env.graph.wires {
		if !wire.alive do continue
		if wire.to_node != node.id || wire.to_port != port.id do continue
		source := CGUI.Node_Graph_Node_Of(env.graph, wire.from_node)
		if source == nil {
			level_pcg_eval_diag(env, node, "'%s' is wired from a missing node", name)
			return -1
		}
		return level_pcg_eval_node_output(env, source, wire.from_port, depth + 1)
	}
	level_pcg_eval_diag(env, node, "%s input '%s' is not connected", node.type_name, name)
	return -1
}

@(private)
level_pcg_eval_node_output :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^CGUI.Graph_Node,
	port: CGUI.Graph_Port_ID,
	depth: int,
) -> int {
	if mapped, found := env.output_memo[LEVEL_PCG_OUTPUT_KEY{node = node.id, port = port}]; found {
		return mapped
	}
	if handled, flow_out := level_pcg_eval_control_flow_output(env, node, port, depth); handled {
		return flow_out
	}
	out := level_pcg_eval_node(env, node, depth)
	if mapped, found := env.output_memo[LEVEL_PCG_OUTPUT_KEY{node = node.id, port = port}]; found {
		return mapped
	}
	return out
}

@(private)
level_pcg_bounds_valid :: proc(bounds: mth.AABB) -> bool {
	return bounds.max.x > bounds.min.x && bounds.max.z > bounds.min.z
}

@(private)
level_pcg_eval_node :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^CGUI.Graph_Node,
	depth: int,
) -> int {
	if node == nil || depth > 64 {
		level_pcg_eval_diag(env, node, "PCG graph nesting is too deep")
		return -1
	}
	if cached, found := env.memo[node.id]; found do return cached
	if active := env.active[node.id]; active {
		level_pcg_eval_diag(env, node, "PCG graph cycle at node #%d", node.id.index)
		return -1
	}
	env.calls += 1
	if env.calls > 2_000_000 {
		level_pcg_eval_diag(env, node, "PCG graph evaluation limit exceeded")
		return -1
	}
	env.active[node.id] = true
	defer delete_key(&env.active, node.id)
	start := time.tick_now()

	out := -1
	handled := false
	if library_handled, library_out := level_pcg_eval_library_node(env, node, depth); library_handled {
		out = library_out
		handled = true
	}
	if !handled {
		if attribute_handled, attribute_out := level_pcg_eval_attribute_node(env, node, depth); attribute_handled {
			out = attribute_out
			handled = true
		}
	}
	if !handled {
		if ue5_handled, ue5_out := level_pcg_eval_ue5_node(env, node, depth); ue5_handled {
			out = ue5_out
			handled = true
		}
	}
	if !handled {
		switch node.type_name {
		case "Terrain Grid":
			out = level_pcg_eval_terrain_grid(env, node, depth)
		case "Spline Points":
			out = level_pcg_eval_spline_points(env, node, depth)
		case "Height Filter":
			out = level_pcg_eval_height_filter(env, node, depth)
		case "Slope Filter":
			out = level_pcg_eval_slope_filter(env, node, depth)
		case LEVEL_PCG_SPLAT_FILTER_TYPE, LEVEL_PCG_DATA_LAYER_FILTER_TYPE:
			out = level_pcg_eval_splat_filter(env, node, depth)
		case LEVEL_PCG_SPLAT_ROUTE_TYPE:
			out = level_pcg_eval_splat_route(env, node, depth)
		case "Random Transform":
			out = level_pcg_eval_random_transform(env, node, depth)
		case "Scatter":
			out = level_pcg_eval_scatter(env, node, depth)
		case "Spacing Filter":
			out = level_pcg_eval_spacing_filter(env, node, depth)
		case "Probability Filter":
			out = level_pcg_eval_probability_filter(env, node, depth)
		case "Asset Selection":
			out = level_pcg_eval_asset_selection(env, node, depth)
		case LEVEL_PCG_ASSET_TYPE_NODE:
			out = level_pcg_eval_asset_type_input(env, node, depth)
		case LEVEL_PCG_PLACE_NODE:
			out = level_pcg_eval_place(env, node, depth)
		case LEVEL_PCG_SUBGRAPH_TYPE, LEVEL_PCG_BLUEPRINT_TYPE, LEVEL_PCG_BLUEPRINT_ALIAS_TYPE:
			out = level_pcg_eval_subgraph_node(env, node, depth)
		case LEVEL_PCG_SUBGRAPH_INPUT_TYPE:
			out = level_pcg_eval_subgraph_input_node(env, node)
		case LEVEL_PCG_SUBGRAPH_OUTPUT_TYPE:
			out = level_pcg_eval_subgraph_output_node(env, node, depth)
		case LEVEL_PCG_OUTPUT_TYPE:
			out = level_pcg_eval_input_set(env, node, "Points", depth)
		case LEVEL_PCG_PLACEMENT_OUTPUT_TYPE:
			out = level_pcg_eval_input_set(env, node, "Placements", depth)
		case LEVEL_PCG_COMMIT_OUTPUT_TYPE, LEVEL_PCG_BAKE_OUTPUT_TYPE:
			out = level_pcg_eval_input_set(env, node, "Points", depth)
		case:
			level_pcg_eval_diag(env, node, "Unknown PCG node type '%s'", node.type_name)
		}
	}

	elapsed := f32(time.duration_seconds(time.tick_diff(start, time.tick_now())) * 1000.0)
	count := 0
	if stat_count, has_override := env.stat_counts[node.id]; has_override {
		count = stat_count
	} else if out >= 0 && out < len(env.sets) {
		count = len(env.sets[out].points)
	}
	attribute_text: string
	if out >= 0 && out < len(env.sets) && env.sets[out].kind == .Points {
		attribute_text = level_pcg_attribute_store_summary(
			&env.attribute_store, env.sets[out].points[:], env.allocator,
		)
	}
	append(&env.result.node_stats, LEVEL_PCG_NODE_STAT {
		node_index     = node.id.index,
		type_name      = strings.clone(node.type_name, env.allocator),
		output_count   = count,
		elapsed_ms     = elapsed,
		attribute_text = attribute_text,
	})
	env.memo[node.id] = out
	return out
}

@(private)
level_pcg_eval_terrain_grid :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^CGUI.Graph_Node,
	depth: int,
) -> int {
	_ = depth
	bounds := env.input.bounds
	have_bounds := env.input.have_bounds && level_pcg_bounds_valid(bounds)
	if !have_bounds && env.input.terrain != nil {
		bounds, have_bounds = level_pcg_snapshot_terrain_bounds(env.input.terrain)
	}
	if !have_bounds {
		level_pcg_eval_diag(env, node, "Terrain Grid needs generator bounds or a terrain region")
		return -1
	}
	spacing := max(level_pcg_config_f32(env.graph, node, "Spacing", 4), 0.01)
	jitter := max(level_pcg_config_f32(env.graph, node, "Jitter", 0), 0)
	config_seed := u64(u32(level_pcg_config_int(env.graph, node, "Seed", 0)))
	extent_x := bounds.max.x - bounds.min.x
	extent_z := bounds.max.z - bounds.min.z
	nx := int(math.floor(extent_x / spacing)) + 1
	nz := int(math.floor(extent_z / spacing)) + 1
	if nx < 1 do nx = 1
	if nz < 1 do nz = 1
	if i64(nx) * i64(nz) > LEVEL_PCG_MAX_POINTS {
		scale := f32(math.ceil(math.sqrt(f64(i64(nx) * i64(nz)) / f64(LEVEL_PCG_MAX_POINTS))))
		spacing *= max(scale, 1)
		nx = int(math.floor(extent_x / spacing)) + 1
		nz = int(math.floor(extent_z / spacing)) + 1
		if nx < 1 do nx = 1
		if nz < 1 do nz = 1
	}
	if i64(nx) * i64(nz) > LEVEL_PCG_MAX_POINTS {
		level_pcg_eval_diag(env, node, "Terrain Grid exceeds the %d point preview budget", LEVEL_PCG_MAX_POINTS)
		return -1
	}
	out := level_pcg_env_new_set(env)
	if out < 0 do return -1
	level_pcg_eval_add_sampler(env, node, LEVEL_PCG_SAMPLER_HINT{
		kind        = .Grid,
		spacing     = spacing,
		jitter      = jitter,
		count       = nx * nz,
		have_bounds = true,
		bounds      = bounds,
		id_stable   = true,
	})
	points := &env.sets[out].points
	jitter = min(jitter, spacing * 0.49)
	base_seed := env.input.seed ~ config_seed
	for iz in 0 ..< nz {
		for ix in 0 ..< nx {
			sample_index := u64(iz * nx + ix)
			x := bounds.min.x + f32(ix) * spacing
			z := bounds.min.z + f32(iz) * spacing
			point_seed := level_pcg_hash_combine(base_seed, level_pcg_hash_combine(u64(node.id.index), sample_index))
			if jitter > 0 {
				rng := point_seed
				x += (level_pcg_rng_unit(&rng) * 2 - 1) * jitter
				z += (level_pcg_rng_unit(&rng) * 2 - 1) * jitter
			}
			height := bounds.min.y
			normal := [3]f32{0, 1, 0}
			if env.input.terrain != nil && env.input.terrain.valid && env.input.terrain.has_heights {
				h, ok := level_pcg_snapshot_height_at(env.input.terrain, x, z)
				if !ok do continue
				height = h
				normal = level_pcg_snapshot_normal_at(env.input.terrain, x, z)
			}
			append(points, LEVEL_PCG_POINT {
				id       = level_pcg_make_point_id(env.input.generator_id, node.id.index, env.input.generator_id, sample_index),
				position = {x, height, z},
				rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
				scale    = {1, 1, 1},
				normal   = normal,
				density  = 1,
				seed     = point_seed,
				source   = env.input.generator_id,
			})
		}
	}
	return out
}

@(private)
level_pcg_eval_spline_points :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^CGUI.Graph_Node,
	depth: int,
) -> int {
	_ = depth
	spline := env.input.spline
	if spline == nil || len(spline.points) < 2 {
		level_pcg_eval_diag(env, node, "Spline Points needs a spline input")
		return -1
	}
	mode_count := false
	if mode, found := level_pcg_config_text(env.graph, node, "Mode"); found {
		if strings.equal_fold(strings.trim_space(mode), LEVEL_PCG_SPLINE_MODE_COUNT) do mode_count = true
	}
	spacing := max(level_pcg_config_f32(env.graph, node, "Spacing", 2), 0.01)
	config_seed := u64(u32(level_pcg_config_int(env.graph, node, "Seed", 0)))
	length := level_spline_length(spline)
	count: int
	if mode_count {
		count = clamp(level_pcg_config_int(env.graph, node, "Count", 16), 1, LEVEL_PCG_MAX_POINTS)
		if count > 1 {
			divisor := spline.closed ? f32(count) : f32(count - 1)
			spacing = max(length / divisor, 0.01)
		} else {
			spacing = max(length, 0.01)
		}
	} else {
		count = int(math.floor(length / spacing)) + 1
		if spline.closed && count > 1 do count -= 1
		count = clamp(count, 1, LEVEL_PCG_MAX_POINTS)
	}
	out := level_pcg_env_new_set(env)
	if out < 0 do return -1
	level_pcg_eval_add_sampler(env, node, LEVEL_PCG_SAMPLER_HINT{
		kind      = .Spline,
		spacing   = spacing,
		count     = count,
		id_stable = true,
	})
	points := &env.sets[out].points
	base_seed := env.input.seed ~ config_seed
	for i in 0 ..< count {
		sample_index := u64(i)
		t := f32(0)
		if count > 1 {
			if spline.closed {
				t = f32(i) / f32(count)
			} else {
				t = f32(i) / f32(count - 1)
			}
		}
		sample := level_spline_sample_at(spline, t)
		rotation := mth.quat_from_basis(
			sample.binormal.x, sample.normal.x, sample.tangent.x,
			sample.binormal.y, sample.normal.y, sample.tangent.y,
			sample.binormal.z, sample.normal.z, sample.tangent.z,
		)
		width := max(sample.width, 0.001)
		point_seed := level_pcg_hash_combine(base_seed, level_pcg_hash_combine(u64(node.id.index), sample_index))
		append(points, LEVEL_PCG_POINT {
			id       = level_pcg_make_point_id(env.input.generator_id, node.id.index, spline.id, sample_index),
			position = sample.position,
			rotation = rotation,
			scale    = {width, width, width},
			normal   = sample.normal,
			density  = 1,
			seed     = point_seed,
			source   = spline.id,
		})
	}
	return out
}

@(private)
level_pcg_eval_record_rejected :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	point: LEVEL_PCG_POINT,
	reason: LEVEL_PCG_REJECT_KIND,
) {
	if len(env.result.rejected) >= LEVEL_PCG_REJECTED_CAP do return
	append(&env.result.rejected, LEVEL_PCG_REJECTED_POINT{point = point, reason = reason})
}

@(private)
level_pcg_eval_add_sampler :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^CGUI.Graph_Node,
	hint: LEVEL_PCG_SAMPLER_HINT,
) {
	entry := hint
	entry.node_index = node.id.index
	append(&env.result.samplers, entry)
}

@(private)
level_pcg_eval_copy_filtered :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	source: int,
	keep: proc(point: ^LEVEL_PCG_POINT, user: rawptr) -> bool,
	user: rawptr,
	reason := LEVEL_PCG_REJECT_KIND.Bounds,
) -> int {
	if source < 0 || source >= len(env.sets) do return -1
	out := level_pcg_env_new_set(env)
	if out < 0 do return -1
	for &point in env.sets[source].points {
		if keep(&point, user) {
			append(&env.sets[out].points, point)
		} else {
			level_pcg_eval_record_rejected(env, point, reason)
		}
	}
	return out
}

@(private)
level_pcg_eval_height_filter :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^CGUI.Graph_Node,
	depth: int,
) -> int {
	source := level_pcg_eval_input_set(env, node, "Points", depth)
	if source < 0 do return -1
	lo := level_pcg_config_f32(env.graph, node, "Min", -10000)
	hi := level_pcg_config_f32(env.graph, node, "Max", 10000)
	if hi < lo do lo, hi = hi, lo
	Filter :: struct { lo, hi: f32 }
	filter := Filter{lo, hi}
	keep :: proc(point: ^LEVEL_PCG_POINT, user: rawptr) -> bool {
		f := cast(^Filter)user
		return point.position.y >= f.lo && point.position.y <= f.hi
	}
	return level_pcg_eval_copy_filtered(env, source, keep, &filter, .Height)
}

@(private)
level_pcg_eval_slope_filter :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^CGUI.Graph_Node,
	depth: int,
) -> int {
	source := level_pcg_eval_input_set(env, node, "Points", depth)
	if source < 0 do return -1
	max_deg := clamp(level_pcg_config_f32(env.graph, node, "Max Degrees", 45), 0, 180)
	cos_limit := f32(math.cos(f64(max_deg) * math.PI / 180.0))
	cos_limit_ref := cos_limit
	keep :: proc(point: ^LEVEL_PCG_POINT, user: rawptr) -> bool {
		limit := (cast(^f32)user)^
		normal := point.normal
		if mth.vec3_len(normal) <= 1e-5 do normal = {0, 1, 0}
		up := clamp(mth.vec3_norm(normal).y, -1, 1)
		return up >= limit
	}
	return level_pcg_eval_copy_filtered(env, source, keep, &cos_limit_ref, .Slope)
}


@(private)
level_pcg_eval_random_transform :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^CGUI.Graph_Node,
	depth: int,
) -> int {
	source := level_pcg_eval_input_set(env, node, "Points", depth)
	if source < 0 do return -1
	out := level_pcg_env_new_set(env)
	if out < 0 do return -1
	jitter := [3]f32{
		max(level_pcg_config_f32(env.graph, node, "Jitter X", 0), 0),
		max(level_pcg_config_f32(env.graph, node, "Jitter Y", 0), 0),
		max(level_pcg_config_f32(env.graph, node, "Jitter Z", 0), 0),
	}
	yaw_range := clamp(level_pcg_config_f32(env.graph, node, "Yaw Range", 0), -360, 360)
	scale_min := max(level_pcg_config_f32(env.graph, node, "Scale Min", 1), 0.001)
	scale_max := max(level_pcg_config_f32(env.graph, node, "Scale Max", 1), 0.001)
	if scale_max < scale_min do scale_min, scale_max = scale_max, scale_min
	for point in env.sets[source].points {
		rng := level_pcg_hash_combine(point.seed, level_pcg_hash_combine(env.input.seed, u64(node.id.index)))
		offset := [3]f32{
			(level_pcg_rng_unit(&rng) * 2 - 1) * jitter.x,
			(level_pcg_rng_unit(&rng) * 2 - 1) * jitter.y,
			(level_pcg_rng_unit(&rng) * 2 - 1) * jitter.z,
		}
		yaw := (level_pcg_rng_unit(&rng) * 2 - 1) * (yaw_range * 0.5 * math.PI / 180.0)
		scale := scale_min + (scale_max - scale_min) * level_pcg_rng_unit(&rng)
		transformed := point
		transformed.position += offset
		yaw_quat := quaternion(w = f32(math.cos(f64(yaw) * 0.5)), x = 0, y = f32(math.sin(f64(yaw) * 0.5)), z = 0)
		transformed.rotation = mth.quat_mul(point.rotation, yaw_quat)
		transformed.scale *= scale
		transformed.seed = level_pcg_hash_combine(point.seed, u64(node.id.index))
		append(&env.sets[out].points, transformed)
	}
	return out
}

@(private)
LEVEL_PCG_CELL :: struct {
	x, y, z: i32,
}

@(private)
level_pcg_cell_of :: proc(position: [3]f32, cell_size: f32) -> LEVEL_PCG_CELL {
	return LEVEL_PCG_CELL {
		x = i32(math.floor(position.x / cell_size)),
		y = i32(math.floor(position.y / cell_size)),
		z = i32(math.floor(position.z / cell_size)),
	}
}

// level_pcg_spacing_accepts reports whether `position` is at least `spacing`
// away from every accepted point in the spatial hash.
@(private)
level_pcg_spacing_accepts :: proc(
	positions: [][3]f32,
	head: map[LEVEL_PCG_CELL]int,
	next: []int,
	position: [3]f32,
	spacing: f32,
) -> bool {
	cell := level_pcg_cell_of(position, spacing)
	limit := spacing * spacing
	for dz in i32(-1) ..= i32(1) {
		for dy in i32(-1) ..= i32(1) {
			for dx in i32(-1) ..= i32(1) {
				probe := LEVEL_PCG_CELL{cell.x + dx, cell.y + dy, cell.z + dz}
				node, found := head[probe]
				if !found do continue
				for node > 0 {
					index := node - 1
					if index >= 0 && index < len(positions) {
						delta := positions[index] - position
						if delta.x * delta.x + delta.y * delta.y + delta.z * delta.z < limit do return false
					}
					node = next[index]
				}
			}
		}
	}
	return true
}

@(private)
level_pcg_spacing_insert :: proc(
	head: ^map[LEVEL_PCG_CELL]int,
	next: ^[dynamic]int,
	position: [3]f32,
	spacing: f32,
	index: int,
) {
	cell := level_pcg_cell_of(position, spacing)
	previous, _ := head[cell]
	append(next, previous)
	head[cell] = index + 1
}

@(private)
level_pcg_eval_scatter :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^CGUI.Graph_Node,
	depth: int,
) -> int {
	_ = depth
	bounds := env.input.bounds
	have_bounds := env.input.have_bounds && level_pcg_bounds_valid(bounds)
	if !have_bounds && env.input.terrain != nil {
		bounds, have_bounds = level_pcg_snapshot_terrain_bounds(env.input.terrain)
	}
	if !have_bounds {
		level_pcg_eval_diag(env, node, "Scatter needs generator bounds or a terrain region")
		return -1
	}
	count := clamp(level_pcg_config_int(env.graph, node, "Count", 64), 1, LEVEL_PCG_MAX_POINTS)
	spacing := max(level_pcg_config_f32(env.graph, node, "Min Spacing", 0), 0)
	config_seed := u64(u32(level_pcg_config_int(env.graph, node, "Seed", 0)))
	extent_x := bounds.max.x - bounds.min.x
	extent_z := bounds.max.z - bounds.min.z
	if !(extent_x > 0) || !(extent_z > 0) {
		level_pcg_eval_diag(env, node, "Scatter bounds have no area")
		return -1
	}
	base_seed := env.input.seed ~ config_seed
	rng := level_pcg_hash_combine(base_seed, u64(node.id.index))
	out := level_pcg_env_new_set(env)
	if out < 0 do return -1
	level_pcg_eval_add_sampler(env, node, LEVEL_PCG_SAMPLER_HINT{
		kind        = .Scatter,
		spacing     = spacing,
		count       = count,
		have_bounds = true,
		bounds      = bounds,
		id_stable   = true,
	})
	points := &env.sets[out].points
	positions := make([dynamic][3]f32, 0, count, env.allocator)
	defer delete(positions)
	head: map[LEVEL_PCG_CELL]int
	next := make([dynamic]int, 0, count, env.allocator)
	defer {
		delete(next)
		if head != nil do delete(head)
	}
	max_attempts := count * 32
	for attempt in 0 ..< max_attempts {
		if len(points) >= count do break
		x := bounds.min.x + level_pcg_rng_unit(&rng) * extent_x
		z := bounds.min.z + level_pcg_rng_unit(&rng) * extent_z
		height := bounds.min.y
		normal := [3]f32{0, 1, 0}
		if env.input.terrain != nil && env.input.terrain.valid && env.input.terrain.has_heights {
			h, ok := level_pcg_snapshot_height_at(env.input.terrain, x, z)
			if !ok do continue
			height = h
			normal = level_pcg_snapshot_normal_at(env.input.terrain, x, z)
		}
		position := [3]f32{x, height, z}
		if spacing > 0 && !level_pcg_spacing_accepts(positions[:], head, next[:], position, spacing) {
			continue
		}
		sample_index := u64(attempt)
		point_seed := level_pcg_hash_combine(base_seed, level_pcg_hash_combine(u64(node.id.index), sample_index))
		append(&positions, position)
		if spacing > 0 do level_pcg_spacing_insert(&head, &next, position, spacing, len(positions) - 1)
		append(points, LEVEL_PCG_POINT {
			id       = level_pcg_make_point_id(env.input.generator_id, node.id.index, env.input.generator_id, sample_index),
			position = position,
			rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
			scale    = {1, 1, 1},
			normal   = normal,
			density  = 1,
			seed     = point_seed,
			source   = env.input.generator_id,
		})
	}
	return out
}

@(private)
level_pcg_eval_spacing_filter :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^CGUI.Graph_Node,
	depth: int,
) -> int {
	source := level_pcg_eval_input_set(env, node, "Points", depth)
	if source < 0 do return -1
	spacing := max(level_pcg_config_f32(env.graph, node, "Min Distance", 1), 0)
	level_pcg_eval_add_sampler(env, node, LEVEL_PCG_SAMPLER_HINT{
		kind      = .Discs,
		spacing   = spacing,
		id_stable = true,
	})
	out := level_pcg_env_new_set(env)
	if out < 0 do return -1
	points := &env.sets[out].points
	if spacing <= 0 {
		for point in env.sets[source].points do append(points, point)
		return out
	}
	positions := make([dynamic][3]f32, 0, len(env.sets[source].points), env.allocator)
	defer delete(positions)
	head: map[LEVEL_PCG_CELL]int
	next := make([dynamic]int, 0, len(env.sets[source].points), env.allocator)
	defer {
		delete(next)
		if head != nil do delete(head)
	}
	for point in env.sets[source].points {
		if !level_pcg_spacing_accepts(positions[:], head, next[:], point.position, spacing) {
			level_pcg_eval_record_rejected(env, point, .Spacing)
			continue
		}
		append(&positions, point.position)
		level_pcg_spacing_insert(&head, &next, point.position, spacing, len(positions) - 1)
		append(points, point)
	}
	return out
}

@(private)
level_pcg_eval_probability_filter :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^CGUI.Graph_Node,
	depth: int,
) -> int {
	source := level_pcg_eval_input_set(env, node, "Points", depth)
	if source < 0 do return -1
	chance := clamp(level_pcg_config_f32(env.graph, node, "Keep Probability", 1), 0, 1)
	Filter :: struct { chance: f32, node_index: u64 }
	filter := Filter{chance, u64(node.id.index)}
	keep :: proc(point: ^LEVEL_PCG_POINT, user: rawptr) -> bool {
		f := cast(^Filter)user
		if f.chance >= 1 do return true
		if f.chance <= 0 do return false
		rng := level_pcg_hash_combine(point.seed, f.node_index)
		return level_pcg_rng_unit(&rng) < f.chance
	}
	return level_pcg_eval_copy_filtered(env, source, keep, &filter, .Probability)
}

@(private)
level_pcg_eval_asset_selection :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^CGUI.Graph_Node,
	depth: int,
) -> int {
	source := level_pcg_eval_input_set(env, node, "Points", depth)
	if source < 0 do return -1
	if len(env.input.assets) == 0 {
		level_pcg_eval_diag(env, node, "Asset Selection needs at least one generator asset")
		return -1
	}
	total_weight := f32(0)
	for asset in env.input.assets {
		if asset.weight > 0 do total_weight += asset.weight
	}
	out := level_pcg_env_new_set(env)
	if out < 0 do return -1
	for point in env.sets[source].points {
		copy := point
		chosen := u32(0)
		if total_weight > 0 {
			rng := level_pcg_hash_combine(point.seed, level_pcg_hash_combine(env.input.seed, u64(node.id.index)))
			roll := level_pcg_rng_unit(&rng) * total_weight
			accumulated := f32(0)
			for asset, i in env.input.assets {
				weight := max(asset.weight, 0)
				if weight <= 0 do continue
				accumulated += weight
				if roll < accumulated {
					chosen = u32(i)
					break
				}
				chosen = u32(i)
			}
		} else {
			rng := level_pcg_hash_combine(point.seed, level_pcg_hash_combine(env.input.seed, u64(node.id.index)))
			chosen = u32(int(level_pcg_rng_unit(&rng) * f32(len(env.input.assets)))) % u32(len(env.input.assets))
		}
		copy.asset_slot = chosen
		append(&env.sets[out].points, copy)
	}
	return out
}

level_pcg_node_is_output :: proc(type_name: string) -> bool {
	return type_name == LEVEL_PCG_OUTPUT_TYPE ||
	       type_name == LEVEL_PCG_PLACEMENT_OUTPUT_TYPE ||
	       type_name == LEVEL_PCG_COMMIT_OUTPUT_TYPE ||
	       type_name == LEVEL_PCG_BAKE_OUTPUT_TYPE
}

@(private)
level_pcg_eval_output_node :: proc(graph: ^CGUI.Node_Graph) -> ^CGUI.Graph_Node {
	for &node in graph.nodes {
		if !node.alive do continue
		if level_pcg_node_is_output(node.type_name) do return &node
	}
	return nil
}

// level_pcg_eval_check_wire_types rejects wires whose pin types are not
// compatible before evaluation touches any node. Graph edits normally enforce
// this, but loaded or hand-built graphs may carry mismatched wires.
@(private)
level_pcg_eval_check_wire_types :: proc(env: ^LEVEL_PCG_EVAL_ENV) -> bool {
	if env == nil || env.graph == nil do return false
	ok := true
	for &wire in env.graph.wires {
		if !wire.alive do continue
		from_node := CGUI.Node_Graph_Node_Of(env.graph, wire.from_node)
		to_node := CGUI.Node_Graph_Node_Of(env.graph, wire.to_node)
		if from_node == nil || to_node == nil do continue
		from_type := CGUI.Graph_Effective_Port_Type(env.graph, wire.from_node, wire.from_port)
		to_type := CGUI.Graph_Effective_Port_Type(env.graph, wire.to_node, wire.to_port)
		if len(from_type) == 0 || len(to_type) == 0 do continue
		if level_pcg_type_compatible(nil, from_type, to_type) do continue
		from_port := CGUI.Node_Graph_Port_Of(env.graph, wire.from_node, wire.from_port)
		to_port := CGUI.Node_Graph_Port_Of(env.graph, wire.to_node, wire.to_port)
		from_port_name := from_port != nil ? from_port.name : "?"
		to_port_name := to_port != nil ? to_port.name : "?"
		append(&env.result.diagnostics, LEVEL_PCG_DIAGNOSTIC {
			node_index = to_node.id.index,
			message = fmt.aprintf(
				"Type mismatch: %s.%s (%s) -> %s.%s (%s)",
				from_node.title, from_port_name, from_type,
				to_node.title, to_port_name, to_type,
				allocator = env.allocator,
			),
		})
		ok = false
	}
	return ok
}

// level_pcg_evaluate_graph evaluates the graph into an owned point set.
@(private)
level_pcg_evaluate_graph :: proc(
	graph: ^CGUI.Node_Graph,
	input: LEVEL_PCG_EVAL_INPUT,
	allocator := context.allocator,
) -> LEVEL_PCG_EVAL_RESULT {
	result: LEVEL_PCG_EVAL_RESULT
	if graph == nil {
		append(&result.diagnostics, LEVEL_PCG_DIAGNOSTIC {
			message = strings.clone("PCG graph is missing", allocator),
		})
		return result
	}
	env := LEVEL_PCG_EVAL_ENV {
		graph           = graph,
		input           = input,
		allocator       = allocator,
		result          = &result,
		sets            = make([dynamic]LEVEL_PCG_POINT_SET, 0, 8, allocator),
		attribute_store = LEVEL_PCG_ATTRIBUTE_STORE{},
		memo            = make(map[CGUI.Graph_Node_ID]int, allocator),
		output_memo     = make(map[LEVEL_PCG_OUTPUT_KEY]int, allocator),
		stat_counts     = make(map[CGUI.Graph_Node_ID]int, allocator),
		active          = make(map[CGUI.Graph_Node_ID]bool, allocator),
		graph_path      = input.graph_path,
		graph_source    = input.graph_source,
		subgraph_stack  = make([dynamic]string, 0, 4, allocator),
		loop_iterations_remaining = LEVEL_PCG_LOOP_ITERATION_BUDGET,
	}
	defer {
		for &set in env.sets {
			if set.points != nil do delete(set.points)
			if set.kind == .Param && len(set.param.string_value) > 0 {
				delete(set.param.string_value, env.allocator)
			}
		}
		if env.sets != nil do delete(env.sets)
		for &value in env.asset_types {
			if value.variants != nil do delete(value.variants)
		}
		if env.asset_types != nil do delete(env.asset_types)
		delete(env.memo)
		delete(env.output_memo)
		delete(env.stat_counts)
		delete(env.active)
		delete(env.subgraph_stack)
		level_pcg_attribute_store_free(&env.attribute_store, allocator)
	}
	level_pcg_attribute_store_init(&env.attribute_store, allocator)
	output := level_pcg_eval_output_node(graph)
	if output == nil {
		append(&result.diagnostics, LEVEL_PCG_DIAGNOSTIC {
			message = strings.clone("PCG graph has no PCG Output node", allocator),
		})
		return result
	}
	result.output_type = strings.clone(output.type_name, allocator)
	if output.type_name == LEVEL_PCG_COMMIT_OUTPUT_TYPE {
		if text, found := level_pcg_config_text(graph, output, "Name Prefix"); found {
			clean := strings.trim_space(text)
			if len(clean) > 0 do result.output_label = strings.clone(clean, allocator)
		}
		result.output_cap = max(level_pcg_config_int(graph, output, "Max Entities", 0), 0)
	} else if output.type_name == LEVEL_PCG_BAKE_OUTPUT_TYPE {
		if text, found := level_pcg_config_text(graph, output, "Model Name"); found {
			clean := strings.trim_space(text)
			if len(clean) > 0 do result.output_label = strings.clone(clean, allocator)
		}
		result.output_cap = max(level_pcg_config_int(graph, output, "Max Points", 0), 0)
	}
	if !level_pcg_eval_check_wire_types(&env) {
		return result
	}
	out_set := level_pcg_eval_node(&env, output, 0)
	if out_set < 0 || out_set >= len(env.sets) {
		if len(result.diagnostics) == 0 {
			append(&result.diagnostics, LEVEL_PCG_DIAGNOSTIC {
				message = strings.clone("PCG graph evaluation failed", allocator),
			})
		}
		return result
	}
	if env.sets[out_set].kind != .Points {
		append(&result.diagnostics, LEVEL_PCG_DIAGNOSTIC {
			node_index = output.id.index,
			message = strings.clone("PCG Output node expects spatial point data, got Param", allocator),
		})
		return result
	}
	// Transfer the output point buffer to the result; the env guard must not free it.
	result.points = env.sets[out_set].points
	env.sets[out_set].points = nil
	result.attribute_store = env.attribute_store
	env.attribute_store = {}
	if input.terrain != nil && input.terrain.valid && input.terrain.splat_texels != nil {
		for &point in result.points {
			if layer, ok := level_pcg_snapshot_splat_layer(input.terrain, point.position.x, point.position.z); ok {
				point.layer = layer
			}
		}
		for &rejected in result.rejected {
			if layer, ok := level_pcg_snapshot_splat_layer(input.terrain, rejected.point.position.x, rejected.point.position.z); ok {
				rejected.point.layer = layer
			}
		}
	}
	if len(result.points) > 0 {
		bounds := mth.AABB{
			min = result.points[0].position,
			max = result.points[0].position,
		}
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
	result.ok = true
	return result
}

@(private)
level_pcg_register_catalog :: proc(model: ^CGUI.Node_Graph) {
	if model == nil do return
	point_type := LEVEL_PCG_TYPE_POINTS
	point_colour := LEVEL_PCG_COLOUR_POINTS
	pcg_input :: proc(name, type: string, colour: CGUI.Colour) -> CGUI.Graph_Port_Desc {
		return CGUI.Graph_Port_Desc {
			name          = name,
			direction     = .Input,
			port_kind     = .Data,
			type          = type,
			colour        = colour,
			capacity      = 1,
			default_value = CGUI.Graph_Value(f32(0)),
			visible       = true,
		}
	}
	pcg_output :: proc(name, type: string, colour: CGUI.Colour) -> CGUI.Graph_Port_Desc {
		return CGUI.Graph_Port_Desc {
			name      = name,
			direction = .Output,
			port_kind = .Data,
			type      = type,
			colour    = colour,
			capacity  = -1,
			visible   = true,
		}
	}
	CGUI.Graph_Register_Type(model, lg_type("Terrain Grid", "Sampling",
		"Deterministic grid over the generator bounds or terrain surface",
		nil,
		[]CGUI.Graph_Port_Desc{pcg_output("Points", point_type, point_colour)},
		[]CGUI.Graph_Config_Entry{
			{key = "Spacing", value = CGUI.Graph_Value(f32(4))},
			{key = "Jitter", value = CGUI.Graph_Value(f32(0))},
			{key = "Seed", value = CGUI.Graph_Value(i32(0))},
		},
	))
	CGUI.Graph_Register_Type(model, lg_type("Spline Points", "Sampling",
		"Evenly spaced points along the generator's spline input by distance or count",
		nil,
		[]CGUI.Graph_Port_Desc{pcg_output("Points", point_type, point_colour)},
		[]CGUI.Graph_Config_Entry{
			{
				key = "Mode", value = CGUI.Graph_Value(LEVEL_PCG_SPLINE_MODE_DISTANCE),
				options = LEVEL_PCG_SPLINE_MODES[:],
			},
			{key = "Spacing", value = CGUI.Graph_Value(f32(2))},
			{key = "Count", value = CGUI.Graph_Value(i32(16))},
			{key = "Seed", value = CGUI.Graph_Value(i32(0))},
		},
	))
	CGUI.Graph_Register_Type(model, lg_type("Height Filter", "Filter",
		"Keeps points inside a world-space Y range",
		[]CGUI.Graph_Port_Desc{pcg_input("Points", point_type, point_colour)},
		[]CGUI.Graph_Port_Desc{pcg_output("Points", point_type, point_colour)},
		[]CGUI.Graph_Config_Entry{
			{key = "Min", value = CGUI.Graph_Value(f32(-10000))},
			{key = "Max", value = CGUI.Graph_Value(f32(10000))},
		},
	))
	CGUI.Graph_Register_Type(model, lg_type("Slope Filter", "Filter",
		"Keeps points whose surface normal is steeper than the limit",
		[]CGUI.Graph_Port_Desc{pcg_input("Points", point_type, point_colour)},
		[]CGUI.Graph_Port_Desc{pcg_output("Points", point_type, point_colour)},
		[]CGUI.Graph_Config_Entry{
			{key = "Max Degrees", value = CGUI.Graph_Value(f32(45))},
		},
	))
	CGUI.Graph_Register_Type(model, lg_type(LEVEL_PCG_SPLAT_FILTER_TYPE, "Filter",
		"Keeps points whose terrain splat layer is in the mask; base means any/unpainted",
		[]CGUI.Graph_Port_Desc{pcg_input("Points", point_type, point_colour)},
		[]CGUI.Graph_Port_Desc{pcg_output("Points", point_type, point_colour)},
		[]CGUI.Graph_Config_Entry{
			{
				key = LEVEL_PCG_SPLAT_MODE_KEY,
				value = CGUI.Graph_Value(LEVEL_PCG_SPLAT_MODE_SELECTED),
				options = LEVEL_PCG_SPLAT_MODE_OPTIONS[:],
			},
			{key = LEVEL_PCG_SPLAT_LAYERS_KEY, value = CGUI.Graph_Value("Layer 1")},
		},
	))
	route_type := lg_type(LEVEL_PCG_SPLAT_ROUTE_TYPE, "Object Pipeline",
		"Splits placements by terrain splat layer into named outputs with pipeline/layer tags",
		[]CGUI.Graph_Port_Desc{pcg_input("Points", point_type, point_colour)},
		[]CGUI.Graph_Port_Desc{
			level_pcg_splat_port_desc("Base"),
			level_pcg_splat_port_desc("Layer 1"),
		},
		nil,
	)
	route_type.configure = level_pcg_splat_route_configure
	CGUI.Graph_Register_Type(model, route_type)
	CGUI.Graph_Register_Type(model, lg_type("Random Transform", "Transform",
		"Deterministic per-point jitter, yaw and uniform scale",
		[]CGUI.Graph_Port_Desc{pcg_input("Points", point_type, point_colour)},
		[]CGUI.Graph_Port_Desc{pcg_output("Points", point_type, point_colour)},
		[]CGUI.Graph_Config_Entry{
			{key = "Jitter X", value = CGUI.Graph_Value(f32(0))},
			{key = "Jitter Y", value = CGUI.Graph_Value(f32(0))},
			{key = "Jitter Z", value = CGUI.Graph_Value(f32(0))},
			{key = "Yaw Range", value = CGUI.Graph_Value(f32(0))},
			{key = "Scale Min", value = CGUI.Graph_Value(f32(1))},
			{key = "Scale Max", value = CGUI.Graph_Value(f32(1))},
		},
	))
	CGUI.Graph_Register_Type(model, lg_type("Scatter", "Sampling",
		"Deterministic dart-throwing scatter over bounds or terrain with a minimum spacing",
		nil,
		[]CGUI.Graph_Port_Desc{pcg_output("Points", point_type, point_colour)},
		[]CGUI.Graph_Config_Entry{
			{key = "Count", value = CGUI.Graph_Value(i32(64))},
			{key = "Min Spacing", value = CGUI.Graph_Value(f32(1))},
			{key = "Seed", value = CGUI.Graph_Value(i32(0))},
		},
	))
	CGUI.Graph_Register_Type(model, lg_type("Spacing Filter", "Filter",
		"Keeps points at least Min Distance apart, in deterministic input order",
		[]CGUI.Graph_Port_Desc{pcg_input("Points", point_type, point_colour)},
		[]CGUI.Graph_Port_Desc{pcg_output("Points", point_type, point_colour)},
		[]CGUI.Graph_Config_Entry{
			{key = "Min Distance", value = CGUI.Graph_Value(f32(1))},
		},
	))
	CGUI.Graph_Register_Type(model, lg_type("Probability Filter", "Filter",
		"Keeps each point with a deterministic per-point probability",
		[]CGUI.Graph_Port_Desc{pcg_input("Points", point_type, point_colour)},
		[]CGUI.Graph_Port_Desc{pcg_output("Points", point_type, point_colour)},
		[]CGUI.Graph_Config_Entry{
			{key = "Keep Probability", value = CGUI.Graph_Value(f32(1))},
		},
	))
	CGUI.Graph_Register_Type(model, lg_type("Asset Selection", "Distribution",
		"Assigns each point one of the generator's model assets by weight",
		[]CGUI.Graph_Port_Desc{pcg_input("Points", point_type, point_colour)},
		[]CGUI.Graph_Port_Desc{pcg_output("Points", point_type, point_colour)},
		nil,
	))
	level_pcg_register_asset_pipeline_nodes(model)
	level_pcg_register_library_nodes(model)
	level_pcg_register_mesh_sampling_nodes(model)
	level_pcg_register_attribute_nodes(model)
	level_pcg_register_subgraph_nodes(model)
	level_pcg_register_control_flow_nodes(model)
	level_pcg_register_ue5_nodes(model)
	level_pcg_register_data_layer_nodes(model)
	CGUI.Graph_Register_Type(model, lg_type(LEVEL_PCG_OUTPUT_TYPE, "Output",
		"The point set the generator previews or commits",
		[]CGUI.Graph_Port_Desc{pcg_input("Points", point_type, point_colour)},
		nil,
	))
	CGUI.Graph_Register_Type(model, lg_type(LEVEL_PCG_PLACEMENT_OUTPUT_TYPE, "Output",
		"Object-pipeline placement output the generator previews or commits",
		[]CGUI.Graph_Port_Desc{pcg_input("Placements", LEVEL_PCG_TYPE_OBJECT_PIPELINE, LEVEL_PCG_COLOUR_POINTS)},
		nil,
	))
	CGUI.Graph_Register_Type(model, lg_type(LEVEL_PCG_COMMIT_OUTPUT_TYPE, "Output",
		"Commits the connected point set as bounded MapDB entities when the bounds policy allows it",
		[]CGUI.Graph_Port_Desc{pcg_input("Points", point_type, point_colour)},
		nil,
		[]CGUI.Graph_Config_Entry{
			{key = "Name Prefix", value = CGUI.Graph_Value("")},
			{key = "Max Entities", value = CGUI.Graph_Value(i32(0))},
		},
	))
	CGUI.Graph_Register_Type(model, lg_type(LEVEL_PCG_BAKE_OUTPUT_TYPE, "Output",
		"Bakes the connected point set into a cooked asset when the bounds policy allows it",
		[]CGUI.Graph_Port_Desc{pcg_input("Points", point_type, point_colour)},
		nil,
		[]CGUI.Graph_Config_Entry{
			{key = "Model Name", value = CGUI.Graph_Value("")},
			{key = "Max Points", value = CGUI.Graph_Value(i32(0))},
		},
	))
	CGUI.Graph_Register_Kind(model, CGUI.Graph_Kind_Desc {
		name        = LEVEL_PCG_GRAPH_KIND,
		description = "Procedural content generation point graph",
		execution   = false,
	})
}

@(private)
// level_pcg_type_compatible checks that a source pin's data type mask intersects
// the target pin's allowed type mask, matching EPCGDataType bitmask semantics.
level_pcg_type_compatible :: proc(user_data: rawptr, from_type, to_type: string) -> bool {
	_ = user_data
	if from_type == to_type do return true
	if from_type == "" || to_type == "" do return true
	from_mask, from_ok := level_pcg_data_type_from_label(from_type)
	to_mask, to_ok := level_pcg_data_type_from_label(to_type)
	if !from_ok || !to_ok do return false
	return (from_mask & to_mask) != 0
}
