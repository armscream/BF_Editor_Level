// PCG asset pipelines: Asset Type inputs, object-pipeline placement, variation
// rules and the cooked-model/socket handoff used for named anchoring.
package BF_Editor_Level

import "core:fmt"
import "core:math"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"
import CoreEditor "../../Core/Editor"
import mth "../../Core/BF_Math"
import CGUI "../../Modules/BF_UI/facade"
import formats "../../Shared/Asset_Formats"

LEVEL_PCG_ASSET_TYPE_NODE :: "Asset Type"
LEVEL_PCG_PLACE_NODE :: "Place on Terrain"
LEVEL_PCG_PLACE_METHOD_SCATTER :: "Scatter"
LEVEL_PCG_PLACE_METHOD_GRID :: "Grid"
LEVEL_PCG_PLACE_METHOD_SOCKETS :: "Sockets"
LEVEL_PCG_PLACE_METHOD_SPLINE :: "Spline"
LEVEL_PCG_PLACE_METHOD_CLUSTERS :: "Clusters"
LEVEL_PCG_VARIANT_PICK_WEIGHTED :: "Weighted"
LEVEL_PCG_VARIANT_PICK_ROUND_ROBIN :: "Round Robin"
LEVEL_PCG_VARIANT_PICK_STABLE_CELL :: "Stable Cell"
LEVEL_PCG_PLACE_METHODS := [5]string {
	LEVEL_PCG_PLACE_METHOD_SCATTER,
	LEVEL_PCG_PLACE_METHOD_GRID,
	LEVEL_PCG_PLACE_METHOD_SOCKETS,
	LEVEL_PCG_PLACE_METHOD_SPLINE,
	LEVEL_PCG_PLACE_METHOD_CLUSTERS,
}

level_pcg_place_method_valid :: proc(text: string) -> bool {
	clean := strings.trim_space(text)
	for method in LEVEL_PCG_PLACE_METHODS {
		if strings.equal_fold(clean, method) do return true
	}
	return false
}
LEVEL_PCG_PICK_MODES := [3]string {
	LEVEL_PCG_VARIANT_PICK_WEIGHTED,
	LEVEL_PCG_VARIANT_PICK_ROUND_ROBIN,
	LEVEL_PCG_VARIANT_PICK_STABLE_CELL,
}

LEVEL_PCG_VARIATION_PICK :: enum u8 {
	Weighted,
	Round_Robin,
	Stable_Cell,
}

LEVEL_PCG_SOCKET_RULE :: struct {
	anchor: string, // borrowed from graph config during evaluation
}

LEVEL_PCG_VARIATION_RULES :: struct {
	seed_stream:                u64,
	pick:                       LEVEL_PCG_VARIATION_PICK,
	scale_min:                  [3]f32,
	scale_max:                  [3]f32,
	uniform_scale:              bool,
	yaw_range:                  f32,
	pitch_range:                f32,
	roll_range:                 f32,
	align_to_surface:           bool,
	max_tilt_degrees:           f32,
	sink_offset:                f32,
	density_scale:              f32,
	base_scale:                 f32,
	variation_amount:           f32,
	use_foliage_seed_semantics: bool,
}

LEVEL_PCG_ASSET_TYPE_VALUE :: struct {
	input_node_id: CGUI.Graph_Node_ID,
	variants:      [dynamic]int, // indices into LEVEL_PCG_EVAL_INPUT.assets
	filter:        string, // borrowed from graph config
	rules:         LEVEL_PCG_VARIATION_RULES,
	socket_rule:   LEVEL_PCG_SOCKET_RULE,
	enforce_socket_rules: bool,
}

LEVEL_PCG_ASSET_SOCKET :: struct {
	name:     string, // owned
	position: [3]f32,
	rotation: quaternion128,
	scale:    [3]f32,
}

// LEVEL_PCG_ASSET_META is the cooked-model handoff: named socket nodes and
// provenance read from the baked .bmodel, never from a species preset.
LEVEL_PCG_ASSET_META :: struct {
	loaded:            bool,
	has_provenance:    bool,
	provenance_part:   string, // owned
	provenance_tool:   string, // owned
	source_species_lo: u64,
	source_species_hi: u64,
	sockets:           [dynamic]LEVEL_PCG_ASSET_SOCKET,
}

LEVEL_PCG_SOCKET_SNAPSHOT :: struct {
	id:               CoreEditor.Level_Object_ID,
	name:             string, // owned
	category:         string, // owned
	tags:             string, // owned
	accept_tags:      string, // owned
	reject_tags:      string, // owned
	position:         [3]f32,
	rotation:         quaternion128,
	scale:            [3]f32,
	max_connections:  u32,
	angle_limit_deg:  f32,
	scale_min:        f32,
	scale_max:        f32,
}

LEVEL_PCG_SOCKET_RULE_RESULT :: enum u8 {
	Ok,
	Scale_Limit,
	Rule_Rejected,
	Rule_Not_Accepted,
	Orientation_Limit,
	Connection_Limit,
}

level_pcg_socket_rule_result_text :: proc(result: LEVEL_PCG_SOCKET_RULE_RESULT) -> string {
	switch result {
	case .Ok:                return "compatible"
	case .Scale_Limit:       return "socket scale is outside the allowed range"
	case .Rule_Rejected:     return "rejected by socket connection rules"
	case .Rule_Not_Accepted: return "category/tags not accepted by socket rules"
	case .Orientation_Limit: return "forward axes exceed the socket angle limit"
	case .Connection_Limit:  return "connection limit reached"
	}
	return "incompatible"
}

@(private)
level_pcg_config_bool :: proc(
	graph: ^CGUI.Node_Graph,
	node: ^CGUI.Graph_Node,
	key: string,
	fallback: bool,
) -> bool {
	if value, found := CGUI.Graph_Get_Config_Value(graph, node.id, key); found {
		if flag, ok := value.(bool); ok do return flag
		if scalar, ok := level_graph_scalar_of(value); ok do return scalar != 0
	}
	return fallback
}

@(private)
level_pcg_contains_fold :: proc(haystack, needle: string, allocator: mem.Allocator) -> bool {
	if len(needle) == 0 do return true
	h := strings.to_lower(haystack, allocator)
	defer delete(h, allocator)
	n := strings.to_lower(needle, allocator)
	defer delete(n, allocator)
	return strings.contains(h, n)
}

@(private)
level_pcg_variation_rules_from_node :: proc(
	graph: ^CGUI.Node_Graph,
	node: ^CGUI.Graph_Node,
) -> LEVEL_PCG_VARIATION_RULES {
	rules := LEVEL_PCG_VARIATION_RULES {
		seed_stream    = u64(u32(level_pcg_config_int(graph, node, "Seed Stream", 0))),
		pick           = .Weighted,
		scale_min      = {1, 1, 1},
		scale_max      = {1, 1, 1},
		uniform_scale  = level_pcg_config_bool(graph, node, "Uniform Scale", true),
		yaw_range      = clamp(level_pcg_config_f32(graph, node, "Yaw Range", 0), -360, 360),
		pitch_range    = clamp(level_pcg_config_f32(graph, node, "Pitch Range", 0), -360, 360),
		roll_range     = clamp(level_pcg_config_f32(graph, node, "Roll Range", 0), -360, 360),
		align_to_surface = level_pcg_config_bool(graph, node, "Align to Surface", false),
		max_tilt_degrees = clamp(level_pcg_config_f32(graph, node, "Max Tilt Degrees", 45), 0, 180),
		sink_offset    = level_pcg_config_f32(graph, node, "Sink Offset", 0),
		density_scale  = max(level_pcg_config_f32(graph, node, "Density Scale", 1), 0),
		base_scale     = 1,
		variation_amount = 1,
		use_foliage_seed_semantics = level_pcg_config_bool(
			graph, node, "Use Foliage Seed Semantics", false,
		),
	}
	if text, ok := level_pcg_config_text(graph, node, "Pick Mode"); ok {
		switch {
		case strings.equal_fold(text, LEVEL_PCG_VARIANT_PICK_ROUND_ROBIN):
			rules.pick = .Round_Robin
		case strings.equal_fold(text, LEVEL_PCG_VARIANT_PICK_STABLE_CELL):
			rules.pick = .Stable_Cell
		case:
			rules.pick = .Weighted
		}
	}
	axis_keys := [3][2]string{
		{"Scale X Min", "Scale X Max"},
		{"Scale Y Min", "Scale Y Max"},
		{"Scale Z Min", "Scale Z Max"},
	}
	for axis in 0 ..< 3 {
		lo := max(level_pcg_config_f32(graph, node, axis_keys[axis][0], 1), 0.001)
		hi := max(level_pcg_config_f32(graph, node, axis_keys[axis][1], 1), 0.001)
		if hi < lo do lo, hi = hi, lo
		rules.scale_min[axis] = lo
		rules.scale_max[axis] = hi
	}
	return rules
}

@(private)
level_pcg_asset_type_value_from_node :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^CGUI.Graph_Node,
) -> (value: LEVEL_PCG_ASSET_TYPE_VALUE, ok: bool) {
	value.input_node_id = node.id
	value.rules = level_pcg_variation_rules_from_node(env.graph, node)
	value.rules.base_scale = max(
		level_pcg_parameter_value(env.input.parameters, LEVEL_PCG_BUILTIN_PARAM_SCALE, 1), 0.001,
	)
	value.rules.variation_amount = clamp(
		level_pcg_parameter_value(env.input.parameters, LEVEL_PCG_BUILTIN_PARAM_VARIATION, 1), 0, 2,
	)
	value.enforce_socket_rules = level_pcg_config_bool(env.graph, node, "Enforce Socket Rules", true)
	if text, found := level_pcg_config_text(env.graph, node, "Anchor Socket"); found {
		value.socket_rule.anchor = strings.trim_space(text)
	}
	if text, found := level_pcg_config_text(env.graph, node, "Variant Filter"); found {
		value.filter = strings.trim_space(text)
	}
	return value, true
}

@(private)
level_pcg_eval_asset_type_input :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^CGUI.Graph_Node,
	depth: int,
) -> int {
	_ = depth
	if len(env.input.assets) == 0 {
		level_pcg_eval_diag(env, node, "%s needs at least one generator model asset", node.type_name)
		return -1
	}
	value, _ := level_pcg_asset_type_value_from_node(env, node)
	value.variants = make([dynamic]int, 0, min(len(env.input.assets), 16), env.allocator)
	for asset, index in env.input.assets {
		if len(value.filter) > 0 &&
		   !level_pcg_contains_fold(asset.source, value.filter, env.allocator) &&
		   !level_pcg_contains_fold(asset.tags, value.filter, env.allocator) {
			continue
		}
		append(&value.variants, index)
	}
	if len(value.variants) == 0 {
		level_pcg_eval_diag(
			env, node, "%s variant filter '%s' matches no generator asset",
			node.type_name, value.filter,
		)
		delete(value.variants)
		return -1
	}
	append(&env.asset_types, value)
	handle := len(env.asset_types) - 1
	env.stat_counts[node.id] = len(value.variants)
	return handle
}

// Cooked asset metadata ------------------------------------------------------------

@(private)
level_pcg_asset_meta_free :: proc(meta: ^LEVEL_PCG_ASSET_META, allocator := context.allocator) {
	if meta == nil do return
	if len(meta.provenance_part) > 0 do delete(meta.provenance_part, allocator)
	if len(meta.provenance_tool) > 0 do delete(meta.provenance_tool, allocator)
	for &socket in meta.sockets {
		if len(socket.name) > 0 do delete(socket.name, allocator)
	}
	if meta.sockets != nil do delete(meta.sockets)
	meta^ = {}
}

@(private)
level_pcg_asset_metas_free :: proc(metas: []LEVEL_PCG_ASSET_META, allocator := context.allocator) {
	for &meta in metas do level_pcg_asset_meta_free(&meta, allocator)
	if metas != nil do delete(metas, allocator)
}

@(private)
level_pcg_asset_meta_path :: proc(
	source: string,
	allocator: mem.Allocator,
) -> (path: string, ok: bool) {
	if len(source) == 0 do return "", false
	if filepath.is_abs(source) do return strings.clone(source, allocator), true
	if root, root_ok := level_pcg_bake_root(allocator); root_ok {
		defer delete(root, allocator)
		if joined, err := filepath.join({root, source}, allocator); err == nil {
			return joined, true
		}
	}
	return "", false
}

// level_pcg_asset_meta_probe reads one cooked .bmodel for named socket nodes and
// provenance. Non-model sources are ignored: PCG never opens species presets.
@(private)
level_pcg_asset_meta_probe :: proc(
	source: string,
	allocator: mem.Allocator,
) -> LEVEL_PCG_ASSET_META {
	meta: LEVEL_PCG_ASSET_META
	if !strings.equal_fold(filepath.ext(source), ".bmodel") do return meta
	path, path_ok := level_pcg_asset_meta_path(source, allocator)
	if !path_ok do return meta
	defer delete(path, allocator)
	data, read_err := os.read_entire_file(path, allocator)
	if read_err != nil || len(data) == 0 {
		if data != nil do delete(data, allocator)
		return meta
	}
	defer delete(data, allocator)
	view, parsed := formats.bmodel_view_parse(data, allocator)
	if !parsed do return meta
	defer formats.bmodel_view_destroy(&view)
	meta.loaded = true
	if view.has_provenance {
		meta.has_provenance = true
		part := formats.bmodel_provenance_part(&view)
		tool := formats.bmodel_provenance_tool(&view)
		if len(part) > 0 do meta.provenance_part = strings.clone(part, allocator)
		if len(tool) > 0 do meta.provenance_tool = strings.clone(tool, allocator)
		meta.source_species_lo = view.provenance.source_id_lo
		meta.source_species_hi = view.provenance.source_id_hi
	}
	for node, index in view.nodes {
		name := formats.bmodel_node_name(&view, index)
		if len(name) == 0 do continue
		if meta.sockets == nil {
			meta.sockets = make([dynamic]LEVEL_PCG_ASSET_SOCKET, 0, len(view.nodes), allocator)
		}
		append(&meta.sockets, LEVEL_PCG_ASSET_SOCKET {
			name     = strings.clone(name, allocator),
			position = node.position,
			rotation = quaternion(
				x = node.rotation[0], y = node.rotation[1], z = node.rotation[2], w = node.rotation[3],
			),
			scale    = node.scale,
		})
	}
	return meta
}

@(private)
level_pcg_asset_metas_build :: proc(
	assets: []LEVEL_PCG_ASSET,
	allocator: mem.Allocator,
) -> []LEVEL_PCG_ASSET_META {
	if len(assets) == 0 do return nil
	metas := make([]LEVEL_PCG_ASSET_META, len(assets), allocator)
	for asset, index in assets {
		metas[index] = level_pcg_asset_meta_probe(asset.source, allocator)
	}
	return metas
}

@(private)
level_pcg_asset_socket_find :: proc(
	metas: []LEVEL_PCG_ASSET_META,
	variant: int,
	name: string,
) -> (socket: LEVEL_PCG_ASSET_SOCKET, ok: bool) {
	if len(name) == 0 || variant < 0 || variant >= len(metas) do return {}, false
	meta := metas[variant]
	if !meta.loaded do return {}, false
	for &entry in meta.sockets {
		if strings.equal_fold(entry.name, name) do return entry, true
	}
	return {}, false
}

@(private)
level_pcg_asset_meta_has_socket :: proc(
	metas: []LEVEL_PCG_ASSET_META,
	variant: int,
	name: string,
) -> bool {
	_, ok := level_pcg_asset_socket_find(metas, variant, name)
	return ok
}

// Level socket snapshots -----------------------------------------------------------

@(private)
level_pcg_socket_snapshot_free :: proc(
	snapshot: ^LEVEL_PCG_SOCKET_SNAPSHOT,
	allocator := context.allocator,
) {
	if snapshot == nil do return
	if len(snapshot.name) > 0 do delete(snapshot.name, allocator)
	if len(snapshot.category) > 0 do delete(snapshot.category, allocator)
	if len(snapshot.tags) > 0 do delete(snapshot.tags, allocator)
	if len(snapshot.accept_tags) > 0 do delete(snapshot.accept_tags, allocator)
	if len(snapshot.reject_tags) > 0 do delete(snapshot.reject_tags, allocator)
	snapshot^ = {}
}

@(private)
level_pcg_socket_snapshots_free :: proc(
	snapshots: []LEVEL_PCG_SOCKET_SNAPSHOT,
	allocator := context.allocator,
) {
	for &snapshot in snapshots do level_pcg_socket_snapshot_free(&snapshot, allocator)
	if snapshots != nil do delete(snapshots, allocator)
}

@(private)
level_pcg_socket_snapshots_build :: proc(
	allocator: mem.Allocator,
) -> []LEVEL_PCG_SOCKET_SNAPSHOT {
	if len(LEVEL_DOC_VALUE.sockets) == 0 do return nil
	snapshots := make([dynamic]LEVEL_PCG_SOCKET_SNAPSHOT, 0, len(LEVEL_DOC_VALUE.sockets), allocator)
	for &socket in LEVEL_DOC_VALUE.sockets {
		world, ok := level_socket_world_transform(&socket)
		if !ok do continue
		position, rotation, scale := mth.mat4_decompose_trs(world)
		entry := LEVEL_PCG_SOCKET_SNAPSHOT {
			id              = socket.id,
			position        = position,
			rotation        = rotation,
			scale           = scale,
			max_connections = socket.max_connections,
			angle_limit_deg = socket.angle_limit_deg,
			scale_min       = socket.scale_min,
			scale_max       = socket.scale_max,
		}
		if len(socket.name) > 0 do entry.name = strings.clone(socket.name, allocator)
		if len(socket.category) > 0 do entry.category = strings.clone(socket.category, allocator)
		if len(socket.tags) > 0 do entry.tags = strings.clone(socket.tags, allocator)
		if len(socket.accept_tags) > 0 do entry.accept_tags = strings.clone(socket.accept_tags, allocator)
		if len(socket.reject_tags) > 0 do entry.reject_tags = strings.clone(socket.reject_tags, allocator)
		append(&snapshots, entry)
	}
	if len(snapshots) == 0 {
		delete(snapshots)
		return nil
	}
	return snapshots[:]
}

// Socket rule helpers ---------------------------------------------------------------

@(private)
level_pcg_socket_snapshot_find :: proc(
	snapshots: []LEVEL_PCG_SOCKET_SNAPSHOT,
	id: CoreEditor.Level_Object_ID,
) -> ^LEVEL_PCG_SOCKET_SNAPSHOT {
	if id == CoreEditor.LEVEL_OBJECT_ID_INVALID do return nil
	for &snapshot in snapshots {
		if snapshot.id == id do return &snapshot
	}
	return nil
}

@(private)
level_pcg_socket_rule_token_matches :: proc(rule: string, value: string) -> bool {
	if len(rule) == 0 || len(value) == 0 do return false
	start := -1
	for i := 0; i <= len(rule); i += 1 {
		delimiter := i == len(rule)
		if !delimiter {
			c := rule[i]
			delimiter = c == ',' || c == ';' || c == ' ' || c == '\t' || c == '\r' || c == '\n'
		}
		if delimiter {
			if start >= 0 {
				token := strings.trim_space(rule[start:i])
				if len(token) > 0 && strings.equal_fold(token, value) do return true
				start = -1
			}
		} else if start < 0 {
			start = i
		}
	}
	return false
}

// level_pcg_socket_rule_check mirrors the editor socket connection rules using
// the worker-owned level socket snapshot and the chosen asset socket frame.
level_pcg_socket_rule_check :: proc(
	target: ^LEVEL_PCG_SOCKET_SNAPSHOT,
	asset_socket: ^LEVEL_PCG_ASSET_SOCKET,
	placed_rotation: quaternion128,
	target_connections: u32,
) -> LEVEL_PCG_SOCKET_RULE_RESULT {
	if target == nil do return .Rule_Not_Accepted
	if target.max_connections > 0 && target_connections >= target.max_connections {
		return .Connection_Limit
	}
	socket_name := asset_socket != nil ? asset_socket.name : ""
	if len(socket_name) > 0 {
		if level_pcg_socket_rule_token_matches(target.reject_tags, socket_name) do return .Rule_Rejected
		if len(target.accept_tags) > 0 &&
		   !level_pcg_socket_rule_token_matches(target.accept_tags, socket_name) {
			return .Rule_Not_Accepted
		}
	}
	if asset_socket != nil {
		for axis in 0 ..< 3 {
			s := asset_socket.scale[axis]
			if target.scale_min > 0 && s < target.scale_min do return .Scale_Limit
			if target.scale_max > 0 && s > target.scale_max do return .Scale_Limit
		}
	}
	if target.angle_limit_deg > 0 {
		target_forward := level_pcg_ghost_rotate(
			level_pcg_brush_quat_normalize(target.rotation), {0, 0, 1},
		)
		placed_forward := level_pcg_ghost_rotate(
			level_pcg_brush_quat_normalize(placed_rotation), {0, 0, 1},
		)
		dot := clamp(
			target_forward[0] * placed_forward[0] +
			target_forward[1] * placed_forward[1] +
			target_forward[2] * placed_forward[2], -1, 1,
		)
		angle := f32(math.acos(f64(dot))) * 180 / f32(math.PI)
		if angle > target.angle_limit_deg do return .Orientation_Limit
	}
	return .Ok
}

// Placement and variation evaluation -------------------------------------------------

@(private)
level_pcg_eval_optional_input_set :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^CGUI.Graph_Node,
	name: string,
	depth: int,
) -> (set_index: int, wired: bool) {
	port := level_pcg_input_port(node, name)
	if port == nil do return -1, false
	for &wire in env.graph.wires {
		if !wire.alive do continue
		if wire.to_node != node.id || wire.to_port != port.id do continue
		source := CGUI.Node_Graph_Node_Of(env.graph, wire.from_node)
		if source == nil {
			level_pcg_eval_diag(env, node, "'%s' is wired from a missing node", name)
			return -1, true
		}
		return level_pcg_eval_node_output(env, source, wire.from_port, depth + 1), true
	}
	return -1, false
}

@(private)
level_pcg_quat_from_axis_angle :: proc(axis: [3]f32, angle: f32) -> quaternion128 {
	if abs(angle) <= 1e-6 do return quaternion(w = 1, x = 0, y = 0, z = 0)
	n := mth.vec3_norm(axis)
	half := angle * 0.5
	s := f32(math.sin(f64(half)))
	return quaternion(
		w = f32(math.cos(f64(half))),
		x = n[0] * s,
		y = n[1] * s,
		z = n[2] * s,
	)
}

@(private)
level_pcg_variation_align_quat :: proc(normal: [3]f32, max_tilt_degrees: f32) -> quaternion128 {
	n := normal
	if mth.vec3_len(n) <= 1e-5 do n = {0, 1, 0}
	n = mth.vec3_norm(n)
	angle := f32(math.acos(clamp(f64(n.y), -1, 1)))
	max_tilt := clamp(max_tilt_degrees, 0, 180) * f32(math.PI) / 180
	if angle > max_tilt && angle > 1e-5 {
		t := (angle - max_tilt) / angle
		n = mth.vec3_norm(n * (1 - t) + [3]f32{0, 1, 0} * t)
		angle = max_tilt
	}
	if angle <= 1e-5 do return quaternion(w = 1, x = 0, y = 0, z = 0)
	axis := mth.vec3_cross({0, 1, 0}, n)
	if mth.vec3_len(axis) <= 1e-5 do axis = {1, 0, 0}
	return level_pcg_quat_from_axis_angle(axis, angle)
}

@(private)
level_pcg_variation_mix_seed :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	value: ^LEVEL_PCG_ASSET_TYPE_VALUE,
	point: LEVEL_PCG_POINT,
) -> u64 {
	seed := level_pcg_hash_combine(env.input.seed, level_pcg_hash_combine(point.seed, value.rules.seed_stream))
	seed = level_pcg_hash_combine(seed, u64(value.input_node_id.index))
	if value.rules.use_foliage_seed_semantics {
		// Same hash-combine stream contract as BF_Foliage's Rng.odin.
		seed = level_pcg_hash_combine(seed, 0x666F_6C69_6167_6531)
		seed = level_pcg_hash_combine(seed, u64(env.input.generator_id))
	}
	return seed ~ 0xA5A5_5A5A_C3C3_3C3C
}

@(private)
level_pcg_variation_pick_variant :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	value: ^LEVEL_PCG_ASSET_TYPE_VALUE,
	usable: []int,
	point: LEVEL_PCG_POINT,
	rng: ^u64,
	sample_index: u64,
) -> int {
	if len(usable) == 0 do return -1
	if value.rules.variation_amount <= 1e-4 do return usable[0]
	switch value.rules.pick {
	case .Round_Robin:
		return usable[int(sample_index % u64(len(usable)))]
	case .Stable_Cell:
		cx := u64(u32(i32(math.floor(point.position.x))))
		cz := u64(u32(i32(math.floor(point.position.z))))
		pick_rng := level_pcg_hash_combine(level_pcg_hash64(cx << 32 | cz), rng^)
		return usable[int(level_pcg_rng_next(&pick_rng) % u64(len(usable)))]
	case .Weighted:
		total := f32(0)
		for variant in usable {
			if variant >= 0 && variant < len(env.input.assets) {
				total += max(env.input.assets[variant].weight, 0)
			}
		}
		if total <= 0 {
			return usable[int(level_pcg_rng_unit(rng) * f32(len(usable))) % len(usable)]
		}
		roll := level_pcg_rng_unit(rng) * total
		accumulated := f32(0)
		for variant in usable {
			weight := max(env.input.assets[variant].weight, 0)
			if weight <= 0 do continue
			accumulated += weight
			if roll < accumulated do return variant
		}
		return usable[len(usable) - 1]
	}
	return usable[0]
}

@(private)
level_pcg_variation_apply :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	value: ^LEVEL_PCG_ASSET_TYPE_VALUE,
	usable: []int,
	point: LEVEL_PCG_POINT,
	sample_index: u64,
) -> (out: LEVEL_PCG_POINT, variant: int, ok: bool) {
	out = point
	out.variant_id = 0
	out.variation_hash = 0
	out.variation_flags = {}
	seed_mix := level_pcg_variation_mix_seed(env, value, point)
	rng := seed_mix
	chosen := level_pcg_variation_pick_variant(env, value, usable, point, &rng, sample_index)
	if chosen < 0 || chosen >= len(env.input.assets) do return point, -1, false
	out.asset_slot = u32(chosen)
	out.variant_id = u32(chosen)
	out.variation_hash = level_pcg_hash_combine(seed_mix, u64(chosen))
	out.variation_flags = {.Verified, .Deterministic}
	if value.rules.use_foliage_seed_semantics do out.variation_flags += {.Seed_Semantics}
	if value.rules.align_to_surface do out.variation_flags += {.Aligned}
	out.seed = level_pcg_hash_combine(
		point.seed,
		level_pcg_hash_combine(u64(value.input_node_id.index), value.rules.seed_stream ~ u64(chosen)),
	)

	scale := [3]f32{1, 1, 1}
	variation := value.rules.variation_amount
	base_scale := value.rules.base_scale
	if value.rules.uniform_scale {
		s := level_pcg_variation_scale_axis(
			&rng, value.rules.scale_min[0], value.rules.scale_max[0], variation, base_scale,
		)
		scale = {s, s, s}
	} else {
		for axis in 0 ..< 3 {
			scale[axis] = level_pcg_variation_scale_axis(
				&rng, value.rules.scale_min[axis], value.rules.scale_max[axis], variation, base_scale,
			)
		}
	}
	out.scale *= scale

	deg_to_rad := f32(math.PI) / 180
	yaw := level_pcg_rng_signed(&rng) * (value.rules.yaw_range * 0.5 * deg_to_rad) * variation
	pitch := level_pcg_rng_signed(&rng) * (value.rules.pitch_range * 0.5 * deg_to_rad) * variation
	roll := level_pcg_rng_signed(&rng) * (value.rules.roll_range * 0.5 * deg_to_rad) * variation
	q_yaw := level_pcg_quat_from_axis_angle({0, 1, 0}, yaw)
	q_pitch := level_pcg_quat_from_axis_angle({1, 0, 0}, pitch)
	q_roll := level_pcg_quat_from_axis_angle({0, 0, 1}, roll)
	local_random := mth.quat_mul(mth.quat_mul(q_yaw, q_pitch), q_roll)
	base_rotation := point.rotation
	if value.rules.align_to_surface {
		align := level_pcg_variation_align_quat(point.normal, value.rules.max_tilt_degrees)
		base_rotation = mth.quat_mul(align, base_rotation)
	}
	out.rotation = level_pcg_brush_quat_normalize(mth.quat_mul(base_rotation, local_random))
	out.position.y -= value.rules.sink_offset
	out.density *= value.rules.density_scale

	if len(value.socket_rule.anchor) > 0 {
		socket, found := level_pcg_asset_socket_find(env.input.asset_metas, chosen, value.socket_rule.anchor)
		if !found do return point, chosen, false
		out.variation_flags += {.Socket_Anchored}
		socket_rotation := level_pcg_brush_quat_normalize(socket.rotation)
		anchor_position := out.position
		anchor_rotation := out.rotation
		out.rotation = level_pcg_brush_quat_normalize(
			mth.quat_mul(anchor_rotation, mth.quat_conjugate(socket_rotation)),
		)
		scaled_socket := [3]f32 {
			socket.position.x * out.scale.x,
			socket.position.y * out.scale.y,
			socket.position.z * out.scale.z,
		}
		offset := level_pcg_ghost_rotate(out.rotation, scaled_socket)
		out.position = anchor_position - offset
	}
	return out, chosen, true
}

@(private)
level_pcg_brush_quat_normalize :: proc(q: quaternion128) -> quaternion128 {
	length := f32(math.sqrt(f64(q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w)))
	if length <= 1e-6 do return quaternion(w = 1, x = 0, y = 0, z = 0)
	return quaternion(x = q.x / length, y = q.y / length, z = q.z / length, w = q.w / length)
}

@(private)
level_pcg_variation_scale_axis :: proc(
	rng: ^u64,
	lo_in, hi_in, variation, base_scale: f32,
) -> f32 {
	lo := lo_in
	hi := hi_in
	if hi < lo do lo, hi = hi, lo
	mid := (lo + hi) * 0.5
	half := (hi - lo) * 0.5
	spread := max(half * variation, abs(mid) * max(variation - 1, 0) * 0.5)
	signed := level_pcg_rng_signed(rng)
	return max((mid + signed * spread) * base_scale, f32(0.001))
}

@(private)
level_pcg_rng_signed :: proc(rng: ^u64) -> f32 {
	return level_pcg_rng_unit(rng) * 2 - 1
}

@(private)
level_pcg_point_in_aabb :: proc(position: [3]f32, bounds: mth.AABB) -> bool {
	return position.x >= bounds.min.x && position.x <= bounds.max.x &&
	       position.y >= bounds.min.y && position.y <= bounds.max.y &&
	       position.z >= bounds.min.z && position.z <= bounds.max.z
}

@(private)
level_pcg_place_candidate_terrain :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	position: [3]f32,
	default_y: f32,
) -> (out: [3]f32, normal: [3]f32, ok: bool) {
	out = {position.x, default_y, position.z}
	normal = {0, 1, 0}
	if env.input.terrain == nil || !env.input.terrain.valid || !env.input.terrain.has_heights {
		return out, normal, true
	}
	height, height_ok := level_pcg_snapshot_height_at(env.input.terrain, position.x, position.z)
	if !height_ok do return out, normal, false
	out.y = height
	normal = level_pcg_snapshot_normal_at(env.input.terrain, position.x, position.z)
	return out, normal, true
}

@(private)
level_pcg_place_gather_candidates :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^CGUI.Graph_Node,
	depth: int,
	candidates: ^[dynamic]LEVEL_PCG_POINT,
) -> (ok: bool) {
	set_index, wired := level_pcg_eval_optional_input_set(env, node, "Points", depth)
	if wired {
		if set_index < 0 || set_index >= len(env.sets) do return false
		for point in env.sets[set_index].points {
			if len(candidates^) >= LEVEL_PCG_MAX_POINTS {
				level_pcg_eval_diag(env, node, "%s exceeds the %d placement budget", node.type_name, LEVEL_PCG_MAX_POINTS)
				break
			}
			append(candidates, point)
		}
		return true
	}

	method := LEVEL_PCG_PLACE_METHOD_SCATTER
	if text, found := level_pcg_config_text(env.graph, node, "Method"); found {
		switch {
		case strings.equal_fold(text, LEVEL_PCG_PLACE_METHOD_GRID):
			method = LEVEL_PCG_PLACE_METHOD_GRID
		case strings.equal_fold(text, LEVEL_PCG_PLACE_METHOD_SOCKETS):
			method = LEVEL_PCG_PLACE_METHOD_SOCKETS
		case strings.equal_fold(text, LEVEL_PCG_PLACE_METHOD_SPLINE):
			method = LEVEL_PCG_PLACE_METHOD_SPLINE
		case strings.equal_fold(text, LEVEL_PCG_PLACE_METHOD_CLUSTERS):
			method = LEVEL_PCG_PLACE_METHOD_CLUSTERS
		case:
			method = LEVEL_PCG_PLACE_METHOD_SCATTER
		}
	}
	if method == LEVEL_PCG_PLACE_METHOD_SPLINE {
		spline := env.input.spline
		if spline == nil || len(spline.points) < 2 {
			level_pcg_eval_diag(env, node, "%s Spline method needs a spline input", node.type_name)
			return false
		}
		mode_count := false
		if mode, has_mode := level_pcg_config_text(env.graph, node, "Mode"); has_mode {
			if strings.equal_fold(strings.trim_space(mode), LEVEL_PCG_SPLINE_MODE_COUNT) do mode_count = true
		}
		spacing := max(level_pcg_config_f32(env.graph, node, "Spacing", 2), 0.01)
		width := max(level_pcg_config_f32(env.graph, node, "Width", 0), 0)
		config_seed := u64(u32(level_pcg_config_int(env.graph, node, "Seed", 0)))
		base_seed := env.input.seed ~ config_seed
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
		level_pcg_eval_add_sampler(env, node, LEVEL_PCG_SAMPLER_HINT {
			kind      = .Spline,
			spacing   = spacing,
			count     = count,
			id_stable = true,
		})
		for i in 0 ..< count {
			if len(candidates^) >= LEVEL_PCG_MAX_POINTS do break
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
			position := sample.position
			if width > 0 {
				rng := level_pcg_hash_combine(
					base_seed,
					level_pcg_hash_combine(u64(node.id.index), sample_index ~ 0x5350_4C49_4E45),
				)
				side := mth.vec3_cross({0, 1, 0}, sample.tangent)
				if mth.vec3_len(side) <= 1e-5 do side = sample.binormal
				if mth.vec3_len(side) > 1e-5 {
					side = mth.vec3_norm(side)
					position += side * ((level_pcg_rng_unit(&rng) * 2 - 1) * width)
				}
			}
			sample_seed := level_pcg_hash_combine(
				base_seed,
				level_pcg_hash_combine(u64(node.id.index), sample_index),
			)
			append(candidates, LEVEL_PCG_POINT {
				position = position,
				rotation = rotation,
				scale    = {1, 1, 1},
				normal   = sample.normal,
				density  = 1,
				seed     = sample_seed,
				source   = spline.id,
			})
		}
		if len(candidates^) == 0 {
			level_pcg_eval_diag(env, node, "%s Spline method produced no candidates", node.type_name)
			return false
		}
		return true
	}
	if method == LEVEL_PCG_PLACE_METHOD_SOCKETS {
		target := ""
		if text, found := level_pcg_config_text(env.graph, node, "Target Socket"); found {
			target = strings.trim_space(text)
		}
		if len(env.input.sockets) == 0 {
			level_pcg_eval_diag(env, node, "%s found no level sockets to anchor to", node.type_name)
			return false
		}
		for &socket in env.input.sockets {
			if len(target) > 0 && !strings.equal_fold(socket.name, target) do continue
			if len(candidates^) >= LEVEL_PCG_MAX_POINTS do break
			normal := brush_quat_rotate(level_pcg_brush_quat_normalize(socket.rotation), {0, 1, 0})
			seed := level_pcg_hash_combine(
				env.input.seed,
				level_pcg_hash_combine(u64(node.id.index), u64(len(candidates^))),
			)
			append(candidates, LEVEL_PCG_POINT {
				position = socket.position,
				rotation = socket.rotation,
				scale    = socket.scale,
				normal   = normal,
				density  = 1,
				seed     = seed,
				source   = socket.id,
			})
		}
		if len(candidates^) == 0 {
			if len(target) > 0 {
				level_pcg_eval_diag(env, node, "%s found no socket named '%s'", node.type_name, target)
			} else {
				level_pcg_eval_diag(env, node, "%s found no usable level sockets", node.type_name)
			}
			return false
		}
		return true
	}

	bounds := env.input.bounds
	have_bounds := env.input.have_bounds && level_pcg_bounds_valid(bounds)
	if !have_bounds && env.input.terrain != nil {
		bounds, have_bounds = level_pcg_snapshot_terrain_bounds(env.input.terrain)
	}
	if !have_bounds {
		level_pcg_eval_diag(env, node, "%s needs generator bounds or a terrain region", node.type_name)
		return false
	}
	config_seed := u64(u32(level_pcg_config_int(env.graph, node, "Seed", 0)))
	base_seed := env.input.seed ~ config_seed

	if method == LEVEL_PCG_PLACE_METHOD_CLUSTERS {
		clusters := clamp(level_pcg_config_int(env.graph, node, "Clusters", 4), 1, 4096)
		per_cluster := clamp(level_pcg_config_int(env.graph, node, "Points Per Cluster", 4), 1, LEVEL_PCG_MAX_POINTS)
		radius := max(level_pcg_config_f32(env.graph, node, "Cluster Radius", 4), 0.01)
		min_spacing := max(level_pcg_config_f32(env.graph, node, "Min Spacing", 0), 0)
		requested := i64(clusters) * i64(per_cluster)
		if requested > i64(LEVEL_PCG_MAX_POINTS) {
			level_pcg_eval_diag(
				env, node, "%s exceeds the %d placement budget; truncated",
				node.type_name, LEVEL_PCG_MAX_POINTS,
			)
		}
		level_pcg_eval_add_sampler(env, node, LEVEL_PCG_SAMPLER_HINT {
			kind        = .Scatter,
			spacing     = min_spacing,
			count       = int(min(requested, i64(LEVEL_PCG_MAX_POINTS))),
			have_bounds = true,
			bounds      = bounds,
			id_stable   = true,
		})
		extent_x := bounds.max.x - bounds.min.x
		extent_z := bounds.max.z - bounds.min.z
		if !(extent_x > 0) || !(extent_z > 0) {
			level_pcg_eval_diag(env, node, "%s bounds have no area", node.type_name)
			return false
		}
		positions := make([dynamic][3]f32, 0, min(int(requested), LEVEL_PCG_MAX_POINTS), env.allocator)
		defer delete(positions)
		head: map[LEVEL_PCG_CELL]int
		next := make([dynamic]int, 0, min(int(requested), LEVEL_PCG_MAX_POINTS), env.allocator)
		defer {
			delete(next)
			if head != nil do delete(head)
		}
		for cluster in 0 ..< clusters {
			if len(candidates^) >= LEVEL_PCG_MAX_POINTS do break
			cluster_rng := level_pcg_hash_combine(
				base_seed,
				level_pcg_hash_combine(u64(node.id.index), u64(cluster) + 1),
			)
			center_x := bounds.min.x + level_pcg_rng_unit(&cluster_rng) * extent_x
			center_z := bounds.min.z + level_pcg_rng_unit(&cluster_rng) * extent_z
			for point_in_cluster in 0 ..< per_cluster {
				if len(candidates^) >= LEVEL_PCG_MAX_POINTS do break
				for _ in 0 ..< 16 {
					angle := level_pcg_rng_unit(&cluster_rng) * 2 * f32(math.PI)
					r := radius * f32(math.sqrt(f64(level_pcg_rng_unit(&cluster_rng))))
					x := center_x + f32(math.cos(f64(angle))) * r
					z := center_z + f32(math.sin(f64(angle))) * r
					if x < bounds.min.x || x > bounds.max.x || z < bounds.min.z || z > bounds.max.z {
						continue
					}
					position, normal, terrain_ok := level_pcg_place_candidate_terrain(
						env, {x, bounds.min.y, z}, bounds.min.y,
					)
					if !terrain_ok do continue
					if min_spacing > 0 &&
					   !level_pcg_spacing_accepts(positions[:], head, next[:], position, min_spacing) {
						continue
					}
					sample_index := u64(cluster * per_cluster + point_in_cluster)
					seed := level_pcg_hash_combine(
						base_seed,
						level_pcg_hash_combine(u64(node.id.index), sample_index),
					)
					append(&positions, position)
					if min_spacing > 0 {
						level_pcg_spacing_insert(&head, &next, position, min_spacing, len(positions) - 1)
					}
					append(candidates, LEVEL_PCG_POINT {
						position = position,
						rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
						scale    = {1, 1, 1},
						normal   = normal,
						density  = 1,
						seed     = seed,
						source   = env.input.generator_id,
					})
					break
				}
			}
		}
		return true
	}

	if method == LEVEL_PCG_PLACE_METHOD_GRID {
		spacing := max(level_pcg_config_f32(env.graph, node, "Spacing", 4), 0.01)
		extent_x := bounds.max.x - bounds.min.x
		extent_z := bounds.max.z - bounds.min.z
		nx := max(int(math.floor(extent_x / spacing)) + 1, 1)
		nz := max(int(math.floor(extent_z / spacing)) + 1, 1)
		if i64(nx) * i64(nz) > LEVEL_PCG_MAX_POINTS {
			scale := f32(math.ceil(math.sqrt(f64(i64(nx) * i64(nz)) / f64(LEVEL_PCG_MAX_POINTS))))
			spacing *= max(scale, 1)
			nx = max(int(math.floor(extent_x / spacing)) + 1, 1)
			nz = max(int(math.floor(extent_z / spacing)) + 1, 1)
		}
		if i64(nx) * i64(nz) > LEVEL_PCG_MAX_POINTS {
			level_pcg_eval_diag(env, node, "%s exceeds the %d placement budget", node.type_name, LEVEL_PCG_MAX_POINTS)
			return false
		}
		level_pcg_eval_add_sampler(env, node, LEVEL_PCG_SAMPLER_HINT {
			kind        = .Grid,
			spacing     = spacing,
			count       = nx * nz,
			have_bounds = true,
			bounds      = bounds,
			id_stable   = true,
		})
		for iz in 0 ..< nz {
			for ix in 0 ..< nx {
				sample_index := u64(iz * nx + ix)
				x := bounds.min.x + f32(ix) * spacing
				z := bounds.min.z + f32(iz) * spacing
				position, normal, terrain_ok := level_pcg_place_candidate_terrain(env, {x, bounds.min.y, z}, bounds.min.y)
				if !terrain_ok do continue
				seed := level_pcg_hash_combine(
					base_seed,
					level_pcg_hash_combine(u64(node.id.index), sample_index),
				)
				append(candidates, LEVEL_PCG_POINT {
					position = position,
					rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
					scale    = {1, 1, 1},
					normal   = normal,
					density  = 1,
					seed     = seed,
					source   = env.input.generator_id,
				})
			}
		}
		return true
	}

	count := clamp(level_pcg_config_int(env.graph, node, "Count", 64), 1, LEVEL_PCG_MAX_POINTS)
	min_spacing := max(level_pcg_config_f32(env.graph, node, "Min Spacing", 1), 0)
	extent_x := bounds.max.x - bounds.min.x
	extent_z := bounds.max.z - bounds.min.z
	if !(extent_x > 0) || !(extent_z > 0) {
		level_pcg_eval_diag(env, node, "%s bounds have no area", node.type_name)
		return false
	}
	rng := level_pcg_hash_combine(base_seed, u64(node.id.index))
	level_pcg_eval_add_sampler(env, node, LEVEL_PCG_SAMPLER_HINT {
		kind        = .Scatter,
		spacing     = min_spacing,
		count       = count,
		have_bounds = true,
		bounds      = bounds,
		id_stable   = true,
	})
	positions := make([dynamic][3]f32, 0, count, env.allocator)
	defer delete(positions)
	head: map[LEVEL_PCG_CELL]int
	next := make([dynamic]int, 0, count, env.allocator)
	defer {
		delete(next)
		if head != nil do delete(head)
	}
	for attempt in 0 ..< count * 32 {
		if len(candidates^) >= count do break
		x := bounds.min.x + level_pcg_rng_unit(&rng) * extent_x
		z := bounds.min.z + level_pcg_rng_unit(&rng) * extent_z
		position, normal, terrain_ok := level_pcg_place_candidate_terrain(env, {x, bounds.min.y, z}, bounds.min.y)
		if !terrain_ok do continue
		if min_spacing > 0 && !level_pcg_spacing_accepts(positions[:], head, next[:], position, min_spacing) {
			continue
		}
		sample_index := u64(attempt)
		seed := level_pcg_hash_combine(base_seed, level_pcg_hash_combine(u64(node.id.index), sample_index))
		append(&positions, position)
		if min_spacing > 0 do level_pcg_spacing_insert(&head, &next, position, min_spacing, len(positions) - 1)
		append(candidates, LEVEL_PCG_POINT {
			position = position,
			rotation = quaternion(w = 1, x = 0, y = 0, z = 0),
			scale    = {1, 1, 1},
			normal   = normal,
			density  = 1,
			seed     = seed,
			source   = env.input.generator_id,
		})
	}
	return true
}

@(private)
level_pcg_eval_place :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^CGUI.Graph_Node,
	depth: int,
) -> int {
	type_handle := level_pcg_eval_input_set(env, node, "Asset Type", depth)
	if type_handle < 0 do return -1
	if type_handle >= len(env.asset_types) {
		level_pcg_eval_diag(env, node, "%s Asset Type input is not an Asset Type node", node.type_name)
		return -1
	}
	value := &env.asset_types[type_handle]
	anchor := value.socket_rule.anchor
	usable := make([dynamic]int, 0, len(value.variants), env.allocator)
	defer delete(usable)
	for variant in value.variants {
		if len(anchor) > 0 && !level_pcg_asset_meta_has_socket(env.input.asset_metas, variant, anchor) {
			source := variant >= 0 && variant < len(env.input.assets) ? env.input.assets[variant].source : ""
			if len(source) > 0 {
				level_pcg_eval_diag(
					env, node, "asset '%s' has no named socket '%s'", source, anchor,
				)
			} else {
				level_pcg_eval_diag(env, node, "asset variant %d has no named socket '%s'", variant, anchor)
			}
			continue
		}
		append(&usable, variant)
	}
	out := level_pcg_env_new_set(env)
	if out < 0 do return -1
	if len(usable) == 0 {
		level_pcg_eval_diag(env, node, "%s has no usable asset variants", node.type_name)
		env.stat_counts[node.id] = 0
		return out
	}

	candidates := make([dynamic]LEVEL_PCG_POINT, 0, 64, env.allocator)
	defer delete(candidates)
	if !level_pcg_place_gather_candidates(env, node, depth, &candidates) {
		env.stat_counts[node.id] = 0
		return out
	}

	bounds := env.input.bounds
	have_bounds := env.input.have_bounds && level_pcg_bounds_valid(bounds)
	max_slope_deg := clamp(level_pcg_config_f32(env.graph, node, "Max Slope Degrees", 90), 0, 90)
	cos_limit := f32(math.cos(f64(max_slope_deg) * math.PI / 180.0))
	project_terrain := level_pcg_config_bool(env.graph, node, "Project To Terrain", false)
	pipeline := u16((int(value.input_node_id.index) & 0x7FFE) + 1)
	socket_counts := make(map[CoreEditor.Level_Object_ID]u32, 16)
	defer delete(socket_counts)

	points := &env.sets[out].points
	for candidate, candidate_index in candidates {
		sample_index := u64(candidate_index)
		point := candidate
		if point.source == CoreEditor.LEVEL_OBJECT_ID_INVALID do point.source = env.input.generator_id
		if point.seed == 0 {
			point.seed = level_pcg_hash_combine(
				env.input.seed,
				level_pcg_hash_combine(u64(node.id.index), sample_index),
			)
		}
		point.pipeline = pipeline
		if have_bounds && !level_pcg_point_in_aabb(point.position, bounds) {
			level_pcg_eval_record_rejected(env, point, .Bounds)
			continue
		}
		if project_terrain && env.input.terrain != nil &&
		   env.input.terrain.valid && env.input.terrain.has_heights {
			height, height_ok := level_pcg_snapshot_height_at(
				env.input.terrain, point.position.x, point.position.z,
			)
			if !height_ok {
				level_pcg_eval_record_rejected(env, point, .Constraint)
				continue
			}
			point.position.y = height
			point.normal = level_pcg_snapshot_normal_at(
				env.input.terrain, point.position.x, point.position.z,
			)
		}
		normal := point.normal
		if mth.vec3_len(normal) <= 1e-5 do normal = {0, 1, 0}
		normal = mth.vec3_norm(normal)
		if max_slope_deg < 90 && clamp(normal.y, -1, 1) < cos_limit {
			level_pcg_eval_record_rejected(env, point, .Slope)
			continue
		}
		transformed, variant, ok := level_pcg_variation_apply(env, value, usable[:], point, sample_index)
		if !ok {
			level_pcg_eval_record_rejected(env, point, .Socket)
			continue
		}
		if len(anchor) > 0 {
			if target := level_pcg_socket_snapshot_find(env.input.sockets, point.source);
			   target != nil && value.enforce_socket_rules {
				asset_socket: LEVEL_PCG_ASSET_SOCKET
				has_asset_socket := false
				if socket, found := level_pcg_asset_socket_find(env.input.asset_metas, variant, anchor); found {
					asset_socket = socket
					has_asset_socket = true
				}
				connections := socket_counts[target.id]
				result := level_pcg_socket_rule_check(
					target, has_asset_socket ? &asset_socket : nil, transformed.rotation, connections,
				)
				if result != .Ok {
					level_pcg_eval_diag(
						env, node, "%s target socket '%s' rejected: %s",
						node.type_name, target.name, level_pcg_socket_rule_result_text(result),
					)
					level_pcg_eval_record_rejected(env, transformed, .Socket)
					continue
				}
				socket_counts[target.id] = connections + 1
			}
		}
		point_identity := point.seed != 0 ? point.seed : sample_index
		transformed.id = level_pcg_make_point_id(
			env.input.generator_id, node.id.index, point.source, point_identity,
		)
		transformed.asset_slot = u32(variant)
		transformed.pipeline = pipeline
		append(points, transformed)
	}
	env.stat_counts[node.id] = len(points)
	return out
}

// Node catalog ---------------------------------------------------------------------

@(private)
level_pcg_asset_pipeline_port :: proc(
	name, port_type: string,
	direction: CGUI.Graph_Port_Direction,
	colour: CGUI.Colour,
	capacity: i32,
) -> CGUI.Graph_Port_Desc {
	desc := CGUI.Graph_Port_Desc {
		name          = name,
		direction     = direction,
		port_kind     = .Data,
		type          = port_type,
		colour        = colour,
		capacity      = capacity,
		default_value = CGUI.Graph_Value(f32(0)),
		visible       = true,
	}
	return desc
}

@(private)
level_pcg_register_asset_pipeline_nodes :: proc(model: ^CGUI.Node_Graph) {
	if model == nil do return
	CGUI.Graph_Register_Type(model, lg_type(LEVEL_PCG_ASSET_TYPE_NODE, "Input",
		"Selects generator model assets and exposes deterministic variation rules for an object pipeline",
		nil,
		[]CGUI.Graph_Port_Desc{level_pcg_asset_pipeline_port(
			"Asset Type", LEVEL_PCG_TYPE_ASSET_TYPE, .Output, LEVEL_PCG_COLOUR_ASSET_TYPE, -1,
		)},
		[]CGUI.Graph_Config_Entry{
			{key = "Variant Filter", value = CGUI.Graph_Value("")},
			{
				key = "Pick Mode", value = CGUI.Graph_Value(LEVEL_PCG_VARIANT_PICK_WEIGHTED),
				options = LEVEL_PCG_PICK_MODES[:],
			},
			{key = "Seed Stream", value = CGUI.Graph_Value(i32(0))},
			{key = "Scale X Min", value = CGUI.Graph_Value(f32(1))},
			{key = "Scale X Max", value = CGUI.Graph_Value(f32(1))},
			{key = "Scale Y Min", value = CGUI.Graph_Value(f32(1))},
			{key = "Scale Y Max", value = CGUI.Graph_Value(f32(1))},
			{key = "Scale Z Min", value = CGUI.Graph_Value(f32(1))},
			{key = "Scale Z Max", value = CGUI.Graph_Value(f32(1))},
			{key = "Uniform Scale", value = CGUI.Graph_Value(true)},
			{key = "Yaw Range", value = CGUI.Graph_Value(f32(0))},
			{key = "Pitch Range", value = CGUI.Graph_Value(f32(0))},
			{key = "Roll Range", value = CGUI.Graph_Value(f32(0))},
			{key = "Align to Surface", value = CGUI.Graph_Value(false)},
			{key = "Max Tilt Degrees", value = CGUI.Graph_Value(f32(45))},
			{key = "Sink Offset", value = CGUI.Graph_Value(f32(0))},
			{key = "Density Scale", value = CGUI.Graph_Value(f32(1))},
			{key = "Use Foliage Seed Semantics", value = CGUI.Graph_Value(false)},
			{key = "Anchor Socket", value = CGUI.Graph_Value("")},
			{key = "Enforce Socket Rules", value = CGUI.Graph_Value(true)},
		},
	))
	CGUI.Graph_Register_Type(model, lg_type(LEVEL_PCG_PLACE_NODE, "Object Pipeline",
		"Places an Asset Type on terrain/bounds, input points or named level sockets with variation",
		[]CGUI.Graph_Port_Desc{
			level_pcg_asset_pipeline_port(
				"Asset Type", LEVEL_PCG_TYPE_ASSET_TYPE, .Input, LEVEL_PCG_COLOUR_ASSET_TYPE, 1,
			),
			level_pcg_asset_pipeline_port(
				"Points", LEVEL_PCG_TYPE_POINTS, .Input, LEVEL_PCG_COLOUR_POINTS, 1,
			),
		},
		[]CGUI.Graph_Port_Desc{
			level_pcg_asset_pipeline_port(
				"Placements", LEVEL_PCG_TYPE_OBJECT_PIPELINE, .Output, LEVEL_PCG_COLOUR_POINTS, -1,
			),
		},
		[]CGUI.Graph_Config_Entry{
			{
				key = "Method", value = CGUI.Graph_Value(LEVEL_PCG_PLACE_METHOD_SCATTER),
				options = LEVEL_PCG_PLACE_METHODS[:],
			},
			{key = "Count", value = CGUI.Graph_Value(i32(64))},
			{key = "Spacing", value = CGUI.Graph_Value(f32(4))},
			{key = "Mode", value = CGUI.Graph_Value(LEVEL_PCG_SPLINE_MODE_DISTANCE), options = LEVEL_PCG_SPLINE_MODES[:]},
			{key = "Width", value = CGUI.Graph_Value(f32(0))},
			{key = "Clusters", value = CGUI.Graph_Value(i32(4))},
			{key = "Points Per Cluster", value = CGUI.Graph_Value(i32(4))},
			{key = "Cluster Radius", value = CGUI.Graph_Value(f32(4))},
			{key = "Min Spacing", value = CGUI.Graph_Value(f32(1))},
			{key = "Seed", value = CGUI.Graph_Value(i32(0))},
			{key = "Max Slope Degrees", value = CGUI.Graph_Value(f32(90))},
			{key = "Project To Terrain", value = CGUI.Graph_Value(false)},
			{key = "Target Socket", value = CGUI.Graph_Value("")},
		},
	))
}
