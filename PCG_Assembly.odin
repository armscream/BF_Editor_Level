// PCG socket catalog, constraint descriptors and bounded greedy modular
// assembly. Catalog entries enrich named sockets with connection rules; the
// assembler attaches socket-bearing assets deterministically and reports partial
// failures instead of searching unboundedly.
package BF_Editor_Level

import "core:fmt"
import "core:math"
import "core:mem"
import "core:strings"
import CoreEditor "../../Core/Editor"
import mth "../../Core/BF_Math"

LEVEL_PCG_ASSEMBLY_DEFAULT_MAX_PIECES :: 8
LEVEL_PCG_ASSEMBLY_DEFAULT_MAX_DEPTH :: 4
LEVEL_PCG_ASSEMBLY_DEFAULT_MAX_CANDIDATES :: 32
LEVEL_PCG_ASSEMBLY_DEFAULT_MAX_TESTS :: 512

LEVEL_PCG_SOCKET_CATALOG_ENTRY :: struct {
	name:            string, // owned unless temporary
	category:        string, // owned unless temporary
	tags:            string, // owned unless temporary
	accept_tags:     string, // owned unless temporary
	reject_tags:     string, // owned unless temporary
	max_connections: u32,
	angle_limit_deg: f32,
	scale_min:       f32,
	scale_max:       f32,
}

LEVEL_PCG_SOCKET_CATALOG :: struct {
	entries: [dynamic]LEVEL_PCG_SOCKET_CATALOG_ENTRY,
}


level_pcg_socket_catalog_entry_free :: proc(
	entry: ^LEVEL_PCG_SOCKET_CATALOG_ENTRY,
	allocator := context.allocator,
) {
	if entry == nil do return
	if len(entry.name) > 0 do delete(entry.name, allocator)
	if len(entry.category) > 0 do delete(entry.category, allocator)
	if len(entry.tags) > 0 do delete(entry.tags, allocator)
	if len(entry.accept_tags) > 0 do delete(entry.accept_tags, allocator)
	if len(entry.reject_tags) > 0 do delete(entry.reject_tags, allocator)
	entry^ = {}
}

level_pcg_socket_catalog_free :: proc(catalog: ^LEVEL_PCG_SOCKET_CATALOG, allocator := context.allocator) {
	if catalog == nil do return
	for &entry in catalog.entries do level_pcg_socket_catalog_entry_free(&entry, allocator)
	if catalog.entries != nil do delete(catalog.entries)
	catalog^ = {}
}

level_pcg_socket_catalog_entry_add :: proc(
	catalog: ^LEVEL_PCG_SOCKET_CATALOG,
	entry: LEVEL_PCG_SOCKET_CATALOG_ENTRY,
	allocator := context.allocator,
) -> int {
	if catalog == nil || len(entry.name) == 0 do return -1
	if catalog.entries == nil {
		catalog.entries = make([dynamic]LEVEL_PCG_SOCKET_CATALOG_ENTRY, 0, 4, allocator)
	}
	copy := entry
	copy.name = strings.clone(entry.name, allocator)
	copy.category = len(entry.category) > 0 ? strings.clone(entry.category, allocator) : ""
	copy.tags = len(entry.tags) > 0 ? strings.clone(entry.tags, allocator) : ""
	copy.accept_tags = len(entry.accept_tags) > 0 ? strings.clone(entry.accept_tags, allocator) : ""
	copy.reject_tags = len(entry.reject_tags) > 0 ? strings.clone(entry.reject_tags, allocator) : ""
	if copy.scale_min <= 0 do copy.scale_min = 0.01
	if copy.scale_max <= 0 do copy.scale_max = 1000
	append(&catalog.entries, copy)
	return len(catalog.entries) - 1
}

level_pcg_socket_catalog_find :: proc(
	catalog: ^LEVEL_PCG_SOCKET_CATALOG,
	name: string,
) -> (entry: ^LEVEL_PCG_SOCKET_CATALOG_ENTRY, index: int) {
	if catalog == nil || len(name) == 0 do return nil, -1
	for &candidate, i in catalog.entries {
		if strings.equal_fold(candidate.name, name) do return &candidate, i
	}
	return nil, -1
}

level_pcg_socket_catalog_from_snapshots :: proc(
	snapshots: []LEVEL_PCG_SOCKET_SNAPSHOT,
	allocator := context.allocator,
) -> (catalog: LEVEL_PCG_SOCKET_CATALOG) {
	for snapshot in snapshots {
		_ = level_pcg_socket_catalog_entry_add(&catalog, LEVEL_PCG_SOCKET_CATALOG_ENTRY {
			name            = snapshot.name,
			category        = snapshot.category,
			tags            = snapshot.tags,
			accept_tags     = snapshot.accept_tags,
			reject_tags     = snapshot.reject_tags,
			max_connections = snapshot.max_connections,
			angle_limit_deg = snapshot.angle_limit_deg,
			scale_min       = snapshot.scale_min > 0 ? snapshot.scale_min : 0.01,
			scale_max       = snapshot.scale_max > 0 ? snapshot.scale_max : 1000,
		}, allocator)
	}
	return
}

level_pcg_socket_catalog_from_level :: proc(allocator := context.allocator) -> (catalog: LEVEL_PCG_SOCKET_CATALOG) {
	for &socket in LEVEL_DOC_VALUE.sockets {
		_ = level_pcg_socket_catalog_entry_add(&catalog, LEVEL_PCG_SOCKET_CATALOG_ENTRY {
			name            = socket.name,
			category        = socket.category,
			tags            = socket.tags,
			accept_tags     = socket.accept_tags,
			reject_tags     = socket.reject_tags,
			max_connections = socket.max_connections,
			angle_limit_deg = socket.angle_limit_deg,
			scale_min       = socket.scale_min > 0 ? socket.scale_min : 0.01,
			scale_max       = socket.scale_max > 0 ? socket.scale_max : 1000,
		}, allocator)
	}
	return
}

@(private)
level_pcg_socket_entry_temp :: proc(socket: ^LEVEL_PCG_ASSET_SOCKET) -> LEVEL_PCG_SOCKET_CATALOG_ENTRY {
	if socket == nil do return {}
	return LEVEL_PCG_SOCKET_CATALOG_ENTRY {
		name = socket.name,
		scale_min = 0.01,
		scale_max = 1000,
	}
}

@(private)
level_pcg_socket_catalog_level_socket :: proc(
	entry: ^LEVEL_PCG_SOCKET_CATALOG_ENTRY,
	id: u128,
	owner: CoreEditor.Level_Object_ID,
	position: [3]f32,
	rotation: quaternion128,
	scale: [3]f32,
) -> LEVEL_SOCKET {
	socket := LEVEL_SOCKET {
		id               = CoreEditor.Level_Object_ID(id),
		owner            = owner,
		name             = entry.name,
		category         = entry.category,
		tags             = entry.tags,
		accept_tags      = entry.accept_tags,
		reject_tags      = entry.reject_tags,
		max_connections  = entry.max_connections,
		angle_limit_deg  = entry.angle_limit_deg,
		scale_min        = entry.scale_min,
		scale_max        = entry.scale_max,
		position         = position,
		rotation         = rotation,
		scale            = scale,
	}
	return socket
}

// level_pcg_socket_catalog_check_names evaluates two catalog sockets by name,
// including world orientations and current connection counts.
level_pcg_socket_catalog_check_names :: proc(
	catalog: ^LEVEL_PCG_SOCKET_CATALOG,
	name_a, name_b: string,
	rotation_a, rotation_b: quaternion128,
	count_a, count_b: u32,
) -> LEVEL_SOCKET_CONNECTION {
	entry_a, _ := level_pcg_socket_catalog_find(catalog, name_a)
	entry_b, _ := level_pcg_socket_catalog_find(catalog, name_b)
	fallback_a := LEVEL_PCG_SOCKET_CATALOG_ENTRY{name = name_a, scale_min = 0.01, scale_max = 1000}
	fallback_b := LEVEL_PCG_SOCKET_CATALOG_ENTRY{name = name_b, scale_min = 0.01, scale_max = 1000}
	a := level_pcg_socket_catalog_level_socket(
		entry_a != nil ? entry_a : &fallback_a, 1, CoreEditor.Level_Object_ID(1), {}, rotation_a, {1, 1, 1},
	)
	b := level_pcg_socket_catalog_level_socket(
		entry_b != nil ? entry_b : &fallback_b, 2, CoreEditor.Level_Object_ID(2), {}, rotation_b, {1, 1, 1},
	)
	return level_socket_connection_check(&a, &b, count_a, count_b)
}

// Constraint descriptors -----------------------------------------------------------

LEVEL_PCG_CONSTRAINT_KIND :: enum u8 {
	Bounds,
	Height,
	Slope,
	Distance,
	Overlap,
	Socket,
	Tag,
}

LEVEL_PCG_CONSTRAINT_DESC :: struct {
	kind:      LEVEL_PCG_CONSTRAINT_KIND,
	value:     f32,
	value_max: f32,
	text:      string, // owned tag/socket name
}

LEVEL_PCG_CONSTRAINT_SET :: struct {
	items: [dynamic]LEVEL_PCG_CONSTRAINT_DESC,
}

LEVEL_PCG_CONSTRAINT_VIOLATION :: enum u8 {
	None,
	Bounds,
	Height,
	Slope,
	Distance,
	Overlap,
	Socket,
	Tag,
}

level_pcg_constraint_violation_text :: proc(violation: LEVEL_PCG_CONSTRAINT_VIOLATION) -> string {
	switch violation {
	case .None:     return "ok"
	case .Bounds:   return "outside bounds"
	case .Height:   return "outside height range"
	case .Slope:    return "slope exceeds limit"
	case .Distance: return "too close to an existing placement"
	case .Overlap:  return "overlaps an existing placement"
	case .Socket:   return "missing required socket"
	case .Tag:      return "missing required asset tag"
	}
	return "constraint failed"
}

level_pcg_constraint_set_free :: proc(set: ^LEVEL_PCG_CONSTRAINT_SET, allocator := context.allocator) {
	if set == nil do return
	for &desc in set.items {
		if len(desc.text) > 0 do delete(desc.text, allocator)
	}
	if set.items != nil do delete(set.items)
	set^ = {}
}

level_pcg_constraint_set_add :: proc(
	set: ^LEVEL_PCG_CONSTRAINT_SET,
	kind: LEVEL_PCG_CONSTRAINT_KIND,
	value := f32(0),
	value_max := f32(0),
	text := "",
	allocator := context.allocator,
) -> int {
	if set == nil do return -1
	if set.items == nil {
		set.items = make([dynamic]LEVEL_PCG_CONSTRAINT_DESC, 0, 4, allocator)
	}
	append(&set.items, LEVEL_PCG_CONSTRAINT_DESC {
		kind      = kind,
		value     = value,
		value_max = value_max,
		text      = len(text) > 0 ? strings.clone(text, allocator) : "",
	})
	return len(set.items) - 1
}

LEVEL_PCG_CONSTRAINT_CONTEXT :: struct {
	bounds:           mth.AABB,
	have_bounds:      bool,
	asset_tags:       string,
	asset_meta:       ^LEVEL_PCG_ASSET_META,
	placed_positions: [][3]f32,
}

@(private)
level_pcg_constraint_meta_has_socket :: proc(meta: ^LEVEL_PCG_ASSET_META, name: string) -> bool {
	if meta == nil || len(name) == 0 do return false
	for &socket in meta.sockets {
		if strings.equal_fold(socket.name, name) do return true
	}
	return false
}

level_pcg_constraint_check :: proc(
	constraints: []LEVEL_PCG_CONSTRAINT_DESC,
	point: LEVEL_PCG_POINT,
	ctx: LEVEL_PCG_CONSTRAINT_CONTEXT,
) -> LEVEL_PCG_CONSTRAINT_VIOLATION {
	for desc in constraints {
		switch desc.kind {
		case .Bounds:
			if !ctx.have_bounds do continue
			if point.position.x < ctx.bounds.min.x || point.position.x > ctx.bounds.max.x ||
			   point.position.y < ctx.bounds.min.y || point.position.y > ctx.bounds.max.y ||
			   point.position.z < ctx.bounds.min.z || point.position.z > ctx.bounds.max.z {
				return .Bounds
			}
		case .Height:
			if desc.value_max > desc.value {
				if point.position.y < desc.value || point.position.y > desc.value_max do return .Height
			} else if point.position.y < desc.value {
				return .Height
			}
		case .Slope:
			normal := point.normal
			if mth.vec3_len(normal) <= 1e-5 do normal = {0, 1, 0}
			normal = mth.vec3_norm(normal)
			limit := f32(math.cos(f64(clamp(desc.value, 0, 90)) * math.PI / 180))
			if clamp(normal.y, -1, 1) < limit do return .Slope
		case .Distance:
			if !(desc.value > 0) do continue
			limit := desc.value * desc.value
			for placed in ctx.placed_positions {
				delta := placed - point.position
				if delta.x * delta.x + delta.y * delta.y + delta.z * delta.z < limit do return .Distance
			}
		case .Overlap:
			if !(desc.value > 0) do continue
			limit := desc.value * desc.value
			for placed in ctx.placed_positions {
				delta := placed - point.position
				if delta.x * delta.x + delta.y * delta.y + delta.z * delta.z < limit do return .Overlap
			}
		case .Socket:
			if len(desc.text) > 0 && !level_pcg_constraint_meta_has_socket(ctx.asset_meta, desc.text) {
				return .Socket
			}
		case .Tag:
			if len(desc.text) > 0 && !level_pcg_contains_fold(ctx.asset_tags, desc.text, context.temp_allocator) {
				return .Tag
			}
		}
	}
	return .None
}

// Modular assembly -----------------------------------------------------------------

LEVEL_PCG_ASSEMBLY_RULES :: struct {
	max_pieces:     int,
	max_depth:      int,
	max_candidates: int,
	max_tests:      int,
	constraints:    []LEVEL_PCG_CONSTRAINT_DESC,
}

LEVEL_PCG_ASSEMBLY_PIECE :: struct {
	asset_index:        int,
	asset_socket_index: int,
	parent_piece:       int,
	parent_socket_index: int,
	position:           [3]f32,
	rotation:           quaternion128,
	scale:              [3]f32,
	depth:              int,
}

LEVEL_PCG_ASSEMBLY_RESULT :: struct {
	ok:       bool,
	partial:  bool,
	pieces:   [dynamic]LEVEL_PCG_ASSEMBLY_PIECE,
	rejected: int,
	tests:    int,
	message:  string, // owned
}

LEVEL_PCG_ASSEMBLY_OPEN_SOCKET :: struct {
	piece_index:  int,
	socket_index: int,
	position:     [3]f32,
	rotation:     quaternion128,
	scale:        [3]f32,
	depth:        int,
}

level_pcg_assembly_result_free :: proc(result: ^LEVEL_PCG_ASSEMBLY_RESULT, allocator := context.allocator) {
	if result == nil do return
	if len(result.message) > 0 do delete(result.message, allocator)
	if result.pieces != nil do delete(result.pieces)
	result^ = {}
}

@(private)
level_pcg_assembly_asset_meta :: proc(asset_metas: []LEVEL_PCG_ASSET_META, asset_index: int) -> ^LEVEL_PCG_ASSET_META {
	if asset_index < 0 || asset_index >= len(asset_metas) do return nil
	return &asset_metas[asset_index]
}

@(private)
level_pcg_assembly_socket_world :: proc(
	position: [3]f32,
	rotation: quaternion128,
	scale: [3]f32,
	socket: LEVEL_PCG_ASSET_SOCKET,
) -> (world_position: [3]f32, world_rotation: quaternion128) {
	local_scaled := [3]f32 {
		socket.position.x * scale.x,
		socket.position.y * scale.y,
		socket.position.z * scale.z,
	}
	world_position = position + level_pcg_ghost_rotate(rotation, local_scaled)
	world_rotation = level_pcg_brush_quat_normalize(mth.quat_mul(rotation, socket.rotation))
	return
}

@(private)
level_pcg_assembly_catalog_entry_for :: proc(
	catalog: ^LEVEL_PCG_SOCKET_CATALOG,
	socket: ^LEVEL_PCG_ASSET_SOCKET,
) -> LEVEL_PCG_SOCKET_CATALOG_ENTRY {
	if catalog != nil {
		if entry, _ := level_pcg_socket_catalog_find(catalog, socket.name); entry != nil {
			return entry^
		}
	}
	return level_pcg_socket_entry_temp(socket)
}


@(private)
level_pcg_assembly_add_piece :: proc(
	result: ^LEVEL_PCG_ASSEMBLY_RESULT,
	frontier: ^[dynamic]LEVEL_PCG_ASSEMBLY_OPEN_SOCKET,
	assets: []LEVEL_PCG_ASSET,
	asset_metas: []LEVEL_PCG_ASSET_META,
	asset_index: int,
	socket_index: int,
	parent_piece: int,
	parent_socket_index: int,
	position: [3]f32,
	rotation: quaternion128,
	scale: [3]f32,
	depth: int,
	max_depth: int,
	allocator: mem.Allocator,
) -> int {
	piece_index := len(result.pieces)
	append(&result.pieces, LEVEL_PCG_ASSEMBLY_PIECE {
		asset_index        = asset_index,
		asset_socket_index = socket_index,
		parent_piece       = parent_piece,
		parent_socket_index = parent_socket_index,
		position           = position,
		rotation           = rotation,
		scale              = scale,
		depth              = depth,
	})
	if depth >= max_depth do return piece_index
	meta := level_pcg_assembly_asset_meta(asset_metas, asset_index)
	if meta == nil do return piece_index
	for &socket, i in meta.sockets {
		if i == socket_index && parent_piece >= 0 do continue
		world_position, world_rotation := level_pcg_assembly_socket_world(
			position, rotation, scale, socket,
		)
		append(frontier, LEVEL_PCG_ASSEMBLY_OPEN_SOCKET {
			piece_index  = piece_index,
			socket_index = i,
			position     = world_position,
			rotation     = world_rotation,
			scale        = socket.scale,
			depth        = depth,
		})
	}
	_ = assets
	_ = allocator
	return piece_index
}

// level_pcg_modular_assemble greedily attaches socket-bearing assets to open
// sockets from a root asset. Candidate search is deterministic and bounded by
// the rules; unfilled sockets and rejected candidates are reported as partial.
level_pcg_modular_assemble :: proc(
	root_asset: int,
	root_position: [3]f32,
	root_rotation: quaternion128,
	assets: []LEVEL_PCG_ASSET,
	asset_metas: []LEVEL_PCG_ASSET_META,
	catalog: ^LEVEL_PCG_SOCKET_CATALOG,
	rules: LEVEL_PCG_ASSEMBLY_RULES,
	allocator := context.allocator,
) -> (result: LEVEL_PCG_ASSEMBLY_RESULT) {
	max_pieces := rules.max_pieces > 0 ? rules.max_pieces : LEVEL_PCG_ASSEMBLY_DEFAULT_MAX_PIECES
	max_depth := rules.max_depth > 0 ? rules.max_depth : LEVEL_PCG_ASSEMBLY_DEFAULT_MAX_DEPTH
	max_candidates := rules.max_candidates > 0 ? rules.max_candidates : LEVEL_PCG_ASSEMBLY_DEFAULT_MAX_CANDIDATES
	max_tests := rules.max_tests > 0 ? rules.max_tests : LEVEL_PCG_ASSEMBLY_DEFAULT_MAX_TESTS
	if root_asset < 0 || root_asset >= len(assets) {
		result.message = strings.clone("modular assembly needs a valid root asset", allocator)
		return
	}
	result.pieces = make([dynamic]LEVEL_PCG_ASSEMBLY_PIECE, 0, min(max_pieces, 16), allocator)
	frontier := make([dynamic]LEVEL_PCG_ASSEMBLY_OPEN_SOCKET, 0, 16, allocator)
	defer delete(frontier)
	placed_positions := make([dynamic][3]f32, 0, min(max_pieces, 16), allocator)
	defer delete(placed_positions)
	_ = level_pcg_assembly_add_piece(
		&result, &frontier, assets, asset_metas, root_asset, -1, -1, -1,
		root_position, level_pcg_brush_quat_normalize(root_rotation), {1, 1, 1}, 0,
		max_depth, allocator,
	)
	append(&placed_positions, root_position)

	cursor := 0
	unfilled_sockets := 0
	for cursor < len(frontier) && len(result.pieces) < max_pieces {
		target := frontier[cursor]
		cursor += 1
		target_meta := level_pcg_assembly_asset_meta(asset_metas, result.pieces[target.piece_index].asset_index)
		if target_meta == nil || target.socket_index < 0 || target.socket_index >= len(target_meta.sockets) {
			continue
		}
		target_socket := &target_meta.sockets[target.socket_index]
		target_entry := level_pcg_assembly_catalog_entry_for(catalog, target_socket)
		target_level := level_pcg_socket_catalog_level_socket(
			&target_entry,
			u128(target.piece_index + 1) * 1000 + u128(target.socket_index + 1),
			CoreEditor.Level_Object_ID(target.piece_index + 1),
			target.position,
			target.rotation,
			target.scale,
		)
		target_level.rotation = target.rotation
		accepted := false
		candidates_tested := 0
		for asset_index in 0 ..< len(assets) {
			if accepted || candidates_tested >= max_candidates || result.tests >= max_tests do break
			if asset_index == result.pieces[target.piece_index].asset_index {
				// Allow reusing an asset only when another piece can attach; self-owner
				// sockets are rejected by the connection check.
			}
			meta := level_pcg_assembly_asset_meta(asset_metas, asset_index)
			if meta == nil || len(meta.sockets) == 0 do continue
			for &candidate_socket, candidate_socket_index in meta.sockets {
				if candidates_tested >= max_candidates || result.tests >= max_tests do break
				candidates_tested += 1
				result.tests += 1
				candidate_entry := level_pcg_assembly_catalog_entry_for(catalog, &candidate_socket)
				flip := level_pcg_quat_from_axis_angle({0, 1, 0}, f32(math.PI))
				desired_socket_rotation := level_pcg_brush_quat_normalize(
					mth.quat_mul(target.rotation, flip),
				)
				piece_rotation := level_pcg_brush_quat_normalize(
					mth.quat_mul(desired_socket_rotation, mth.quat_conjugate(candidate_socket.rotation)),
				)
				socket_offset := level_pcg_ghost_rotate(piece_rotation, candidate_socket.position)
				piece_position := target.position - socket_offset
				candidate_world_rotation := level_pcg_brush_quat_normalize(
					mth.quat_mul(piece_rotation, candidate_socket.rotation),
				)
				candidate_level := level_pcg_socket_catalog_level_socket(
					&candidate_entry,
					u128(result.pieces[target.piece_index].asset_index + 101) * 1000 +
						u128(candidate_socket_index + 1),
					CoreEditor.Level_Object_ID(result.pieces[target.piece_index].asset_index + 101),
					piece_position,
					candidate_world_rotation,
					{1, 1, 1},
				)
				connection := level_socket_connection_check(&target_level, &candidate_level, 0, 0)
				if connection != .Ok {
					result.rejected += 1
					continue
				}
				check_point := LEVEL_PCG_POINT {
					position = piece_position,
					rotation = piece_rotation,
					scale    = {1, 1, 1},
					normal   = {0, 1, 0},
					density  = 1,
				}
				violation := level_pcg_constraint_check(
					rules.constraints,
					check_point,
					LEVEL_PCG_CONSTRAINT_CONTEXT {
						have_bounds      = false,
						asset_tags       = assets[asset_index].tags,
						asset_meta       = meta,
						placed_positions = placed_positions[:],
					},
				)
				if violation != .None {
					result.rejected += 1
					continue
				}
				depth := target.depth + 1
				if depth > max_depth {
					result.rejected += 1
					continue
				}
				_ = level_pcg_assembly_add_piece(
					&result, &frontier, assets, asset_metas, asset_index, candidate_socket_index,
					target.piece_index, target.socket_index, piece_position, piece_rotation,
					{1, 1, 1}, depth, max_depth, allocator,
				)
				append(&placed_positions, piece_position)
				accepted = true
				break
			}
		}
		if !accepted {
			unfilled_sockets += 1
			result.rejected += 1
		}
	}
	open_sockets := 0
	if max_depth > 0 {
		open_sockets = max(len(frontier) - cursor, 0)
	}
	result.partial = unfilled_sockets > 0 || open_sockets > 0
	result.ok = len(result.pieces) > 0
	result.message = strings.clone(
		fmt.tprintf(
			"Assembled %d piece(s), %d rejected, %d open socket(s)",
			len(result.pieces), result.rejected, open_sockets,
		),
		allocator,
	)
	return
}
