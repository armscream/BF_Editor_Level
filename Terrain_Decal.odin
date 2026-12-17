// Terrain micro-decal authoring API.
//
// Footprints, tyre tracks and drag marks are normal-depth decals: they shade the
// terrain surface but never write the height field, topology or collision
// heightfield. Gameplay (footstep/track emitters) and editor tools connect
// through this API; the renderer owns the actual layers (one per terrain
// region). Authored marks are recorded in the level document and replayed after
// a load or terrain rebuild. A mark may reference a texture source, which the
// renderer samples as a textured decal.
package BF_Editor_Level

import "core:math"
import "core:strings"
import Core "../../Core"

LEVEL_DECAL_MAX :: 65536

// Terrain_Decal_Desc describes one world-space normal-depth mark. Decals are
// circular with a smooth falloff; a track is a run of overlapping marks.
Terrain_Decal_Desc :: struct {
	position:  [3]f32, // world position; Y is ignored
	radius:    f32, // metres
	normal:    [2]f32, // shading-normal perturbation in world XZ (e.g. tread push)
	depth:     f32, // 0..1 visual depth/occlusion
	strength:  f32, // 0..1 coverage
	shoulder:  f32, // 0 soft smooth falloff, 1 flat core with a tight edge
	rotation:  f32, // textured albedo U-axis orientation in radians
	region_id: u64, // owning terrain region ID; 0 means the active region
	texture:   string, // owned asset-source path; empty is a normal-depth mark
}

@(private)
LEVEL_DECAL_STATE :: struct {
	revision:          u64,
	applied_revision:  u64,
	applied_doc:       u64,
	applied_valid:     bool,
	track_active:      bool,
	track_before:      []Terrain_Decal_Desc,
	track_last:        [3]f32,
	track_have:        bool,
}

@(private)
LEVEL_DECALS: LEVEL_DECAL_STATE

@(private)
level_decal_free :: proc(desc: ^Terrain_Decal_Desc, allocator := context.allocator) {
	if len(desc.texture) > 0 do delete(desc.texture, allocator)
	desc.texture = ""
}

@(private)
level_decal_clone :: proc(desc: Terrain_Decal_Desc, allocator := context.allocator) -> Terrain_Decal_Desc {
	out := desc
	out.texture = len(desc.texture) > 0 ? strings.clone(desc.texture, allocator) : ""
	return out
}

@(private)
level_decals_free_list :: proc(records: []Terrain_Decal_Desc, allocator := context.allocator) {
	for &desc in records do level_decal_free(&desc, allocator)
	if records != nil do delete(records, allocator)
}

// level_terrain_decal_configure_at sizes the decal layer for terrain instance
// `index` to the authored region footprint.
level_terrain_decal_configure_at :: proc(index: int, terrain: ^LEVEL_TERRAIN) -> bool {
	if terrain == nil || terrain.cells == 0 do return false
	span := f32(terrain.cells) * terrain.cell_size
	res := u32(clamp(int(terrain.cells) * 2, 16, 512))
	return Core.engine_terrain_decals_configure_at(
		u32(index), terrain.origin.x, terrain.origin.z, span, res,
	)
}

// level_terrain_decal_configure sizes the active region's decal layer.
level_terrain_decal_configure :: proc(terrain: ^LEVEL_TERRAIN) -> bool {
	return level_terrain_decal_configure_at(0, terrain)
}

@(private)
level_decal_region_index :: proc(region_id: u64) -> int {
	if region_id == 0 do return 0
	if LEVEL_DOC_VALUE.terrain.region_id == region_id do return 0
	for &region, i in LEVEL_DOC_VALUE.other_terrains {
		if region.region_id == region_id do return i + 1
	}
	return -1
}

@(private)
level_decal_texture_bindless :: proc(texture: string) -> (u32, bool) {
	if len(texture) == 0 do return 0, false
	renderer := EXT.renderer
	if renderer == nil || renderer.texture_bindless_index == nil do return 0, false
	index: u32
	if !renderer.texture_bindless_index(raw_data(texture), u32(len(texture)), &index) {
		return 0, false
	}
	return index, true
}

@(private)
level_terrain_decal_stamp_at :: proc(desc: Terrain_Decal_Desc, index: int) -> bool {
	if index < 0 || index >= Core.TERRAIN_MAX_INSTANCES do return false
	if len(desc.texture) > 0 {
		texture_index, ok := level_decal_texture_bindless(desc.texture)
		if !ok do return false
		return Core.engine_terrain_decal_stamp_textured_at(
			u32(index), desc.position.x, desc.position.z, desc.radius, desc.rotation,
			desc.normal.x, desc.normal.y, desc.depth, desc.strength, desc.shoulder,
			texture_index,
		)
	}
	return Core.engine_terrain_decal_stamp_shaped_at(
		u32(index), desc.position.x, desc.position.z, desc.radius,
		desc.normal.x, desc.normal.y, desc.depth, desc.strength, desc.shoulder,
	)
}

// level_terrain_decal stamps one mark into its region's layer. It returns false
// when the renderer/terrain is not available or the mark is degenerate.
level_terrain_decal :: proc(desc: Terrain_Decal_Desc) -> bool {
	if !(desc.radius > 0) || !(desc.strength > 0) do return false
	index := level_decal_region_index(desc.region_id)
	if index < 0 do return false
	return level_terrain_decal_stamp_at(desc, index)
}

// level_terrain_decal_footprint stamps a footprint at `position`, oriented by the
// walk direction `forward` (its XZ component becomes the normal perturbation).
// `radius` is the foot half-length in metres.
level_terrain_decal_footprint :: proc(
	position: [3]f32,
	forward: [3]f32,
	radius: f32,
	depth := f32(0.25),
	strength := f32(1),
	shoulder := f32(0),
) -> bool {
	normal := [2]f32{forward.x, forward.z}
	length := math.sqrt(normal.x * normal.x + normal.y * normal.y)
	if length > 1e-6 {
		normal /= length
	} else {
		normal = {}
	}
	rot := math.atan2(forward.z, forward.x)
	return level_terrain_decal(Terrain_Decal_Desc {
		position = position,
		radius   = radius,
		normal   = normal,
		depth    = depth,
		strength = strength,
		shoulder = shoulder,
		rotation = rot,
	})
}

// level_terrain_decal_track stamps a run of overlapping marks from `from` to
// `to` (a tyre track or a drag/skid mark). `spacing` is the centre distance
// between marks (0 uses the radius). Returns how many marks the layer accepted.
level_terrain_decal_track :: proc(
	from, to: [3]f32,
	radius, spacing: f32,
	depth := f32(0.3),
	strength := f32(0.9),
	shoulder := f32(0),
) -> int {
	if !(radius > 0) do return 0
	dx := to.x - from.x
	dz := to.z - from.z
	length := math.sqrt(dx * dx + dz * dz)
	if !(length > 0) do return 0

	step := spacing > 0 ? spacing : radius
	if !(step > 0) do return 0
	count := int(math.ceil(length / step)) + 1
	if count < 2 do count = 2
	normal := [2]f32{dx / length, dz / length}

	stamped := 0
	for i in 0 ..< count {
		t := f32(i) / f32(count - 1)
		x := from.x + dx * t
		z := from.z + dz * t
		if Core.engine_terrain_decal_stamp_shaped(
			x, z, radius, normal.x, normal.y, depth, strength, shoulder,
		) {
			stamped += 1
		}
	}
	return stamped
}

// level_terrain_decal_clear removes every mark from every region layer and keeps
// the active layer sized for the active terrain so the next stamp works.
level_terrain_decal_clear :: proc() {
	for index in 0 ..< Core.TERRAIN_MAX_INSTANCES {
		Core.engine_terrain_decals_clear_at(u32(index))
	}
	if LEVEL_DOC_VALUE.terrain.cells > 0 {
		_ = level_terrain_decal_configure(&LEVEL_DOC_VALUE.terrain)
	}
}

// level_decals_touch marks the authored decal list as changed so the renderer
// replay runs on the next step.
@(private)
level_decals_touch :: proc() {
	LEVEL_DECALS.revision += 1
	LEVEL_DECALS.applied_valid = false
}

// level_decals_invalidate forces a replay without changing the authoring list.
@(private)
level_decals_invalidate :: proc() {
	LEVEL_DECALS.applied_valid = false
}

// level_decals_free clears the authored list and any in-progress stroke state.
@(private)
level_decals_free :: proc() {
	if LEVEL_DOC_VALUE.decals != nil {
		for &desc in LEVEL_DOC_VALUE.decals do level_decal_free(&desc, EXT.allocator)
		delete(LEVEL_DOC_VALUE.decals)
	}
	LEVEL_DOC_VALUE.decals = nil
	if LEVEL_DECALS.track_before != nil {
		level_decals_free_list(LEVEL_DECALS.track_before, EXT.allocator)
		LEVEL_DECALS.track_before = nil
	}
	LEVEL_DECALS.track_active = false
	LEVEL_DECALS.track_have = false
	for index in 0 ..< Core.TERRAIN_MAX_INSTANCES {
		Core.engine_terrain_decals_clear_at(u32(index))
	}
	level_decals_touch()
}

// level_decals_snapshot returns an owned copy of the authored decal records.
@(private)
level_decals_snapshot :: proc(allocator := context.allocator) -> []Terrain_Decal_Desc {
	src := LEVEL_DOC_VALUE.decals[:]
	if len(src) == 0 do return nil
	out := make([]Terrain_Decal_Desc, len(src), allocator)
	for desc, index in src do out[index] = level_decal_clone(desc, allocator)
	return out
}

@(private)
level_decals_equal :: proc(a: []Terrain_Decal_Desc, b: []Terrain_Decal_Desc) -> bool {
	if len(a) != len(b) do return false
	for i in 0 ..< len(a) {
		if a[i].position != b[i].position ||
		   a[i].radius != b[i].radius ||
		   a[i].normal != b[i].normal ||
		   a[i].depth != b[i].depth ||
		   a[i].strength != b[i].strength ||
		   a[i].shoulder != b[i].shoulder ||
		   a[i].rotation != b[i].rotation ||
		   a[i].region_id != b[i].region_id ||
		   a[i].texture != b[i].texture {
			return false
		}
	}
	return true
}

// level_decals_replace swaps the authored list for a copy of `records`. The
// renderer layer is refreshed on the next sync.
@(private)
level_decals_replace :: proc(records: []Terrain_Decal_Desc) {
	next: [dynamic]Terrain_Decal_Desc
	if len(records) > 0 {
		next = make([dynamic]Terrain_Decal_Desc, len(records), len(records), EXT.allocator)
		for desc, index in records do next[index] = level_decal_clone(desc, EXT.allocator)
	}
	if LEVEL_DOC_VALUE.decals != nil {
		for &desc in LEVEL_DOC_VALUE.decals do level_decal_free(&desc, EXT.allocator)
		delete(LEVEL_DOC_VALUE.decals)
	}
	LEVEL_DOC_VALUE.decals = next
	level_decals_touch()
	level_touch_authoring()
}

// level_decals_apply_all re-stamps every authored decal into its region layer.
// Returns false when the renderer is not ready yet so the caller can retry.
@(private)
level_decals_apply_all :: proc() -> bool {
	for index in 0 ..< Core.TERRAIN_MAX_INSTANCES {
		Core.engine_terrain_decals_clear_at(u32(index))
	}
	count := level_terrain_region_count()
	published := 0
	for index in 0 ..< min(count, Core.TERRAIN_MAX_INSTANCES) {
		region := level_terrain_region_at(index)
		if region == nil || region.cells == 0 || region.heights == nil do continue
		if level_terrain_decal_configure_at(index, region) do published += 1
	}
	if published == 0 do return len(LEVEL_DOC_VALUE.decals) == 0
	for desc in LEVEL_DOC_VALUE.decals {
		index := level_decal_region_index(desc.region_id)
		if index < 0 || index >= Core.TERRAIN_MAX_INSTANCES do continue
		if !level_terrain_decal_stamp_at(desc, index) do return false
	}
	return true
}

// level_decals_sync replays authored decals after a load, undo or terrain
// rebuild. Runs every frame until the layers accept the full list.
@(private)
level_decals_sync :: proc() {
	if !level_doc_open() do return
	doc := level_doc_version()
	if LEVEL_DECALS.applied_valid &&
	   LEVEL_DECALS.applied_revision == LEVEL_DECALS.revision &&
	   LEVEL_DECALS.applied_doc == doc {
		return
	}
	if !level_decals_apply_all() do return
	LEVEL_DECALS.applied_revision = LEVEL_DECALS.revision
	LEVEL_DECALS.applied_doc = doc
	LEVEL_DECALS.applied_valid = true
}

// level_decal_record_add appends one authored mark and stamps it immediately.
// The persistent record is what gets saved and replayed.
@(private)
level_decal_record_add :: proc(desc: Terrain_Decal_Desc) -> bool {
	if !(desc.radius > 0) || !(desc.strength > 0) do return false
	if len(LEVEL_DOC_VALUE.decals) >= LEVEL_DECAL_MAX do return false
	stored := level_decal_clone(desc, EXT.allocator)
	if stored.region_id == 0 && LEVEL_DOC_VALUE.terrain.region_id != 0 {
		stored.region_id = LEVEL_DOC_VALUE.terrain.region_id
	}
	append(&LEVEL_DOC_VALUE.decals, stored)
	_ = level_terrain_decal(stored)
	level_decals_touch()
	level_touch_authoring()
	return true
}

// level_decal_record_add_undo records one footprint as an undoable command.
@(private)
level_decal_record_add_undo :: proc(desc: Terrain_Decal_Desc, label := "Stamp decal") -> bool {
	before := level_decals_snapshot(EXT.allocator)
	if !level_decal_record_add(desc) {
		level_decals_free_list(before, EXT.allocator)
		return false
	}
	after := level_decals_snapshot(EXT.allocator)
	_ = level_undo_push_decals(before, after, label)
	return true
}

// level_decals_clear_undo clears every authored decal under one undo command.
@(private)
level_decals_clear_undo :: proc() -> bool {
	if len(LEVEL_DOC_VALUE.decals) == 0 do return false
	before := level_decals_snapshot(EXT.allocator)
	level_decals_replace(nil)
	level_terrain_decal_clear()
	_ = level_undo_push_decals(before, nil, "Clear decals")
	return true
}

// level_decal_records_add_track records a run of marks between two terrain
// points, oriented along the travel direction.
@(private)
level_decal_records_add_track :: proc(
	from, to: [3]f32,
	radius, spacing, depth, strength, shoulder: f32,
	rotation: f32,
	texture: string = "",
) -> int {
	if !(radius > 0) do return 0
	dx := to.x - from.x
	dz := to.z - from.z
	length := math.sqrt(dx * dx + dz * dz)
	if !(length > 0) do return 0
	step := spacing > 0 ? spacing : max(radius * 0.5, 0.05)
	if !(step > 0) do return 0
	count := int(math.ceil(length / step)) + 1
	if count < 2 do count = 2
	normal := [2]f32{dx / length, dz / length}
	added := 0
	for i in 0 ..< count {
		t := f32(i) / f32(count - 1)
		desc := Terrain_Decal_Desc {
			position = {
				from.x + dx * t,
				from.y + (to.y - from.y) * t,
				from.z + dz * t,
			},
			radius   = radius,
			normal   = normal,
			depth    = depth,
			strength = strength,
			shoulder = shoulder,
			rotation = rotation,
			texture  = texture,
		}
		if level_decal_record_add(desc) do added += 1
	}
	return added
}

// level_decal_track_begin starts a grouped decal stroke. The current list is
// snapshotted so the whole drag becomes one undo command.
@(private)
level_decal_track_begin :: proc() -> bool {
	if LEVEL_DECALS.track_active do return false
	LEVEL_DECALS.track_before = level_decals_snapshot(EXT.allocator)
	LEVEL_DECALS.track_active = true
	LEVEL_DECALS.track_have = false
	return true
}

// level_decal_track_add_point extends the active stroke to `point`.
@(private)
level_decal_track_add_point :: proc(
	point, normal: [3]f32,
	radius, depth, strength, shoulder: f32,
	texture: string = "",
) -> int {
	if !LEVEL_DECALS.track_active do return 0
	if !LEVEL_DECALS.track_have {
		LEVEL_DECALS.track_last = point
		LEVEL_DECALS.track_have = true
		desc := Terrain_Decal_Desc {
			position = point,
			radius   = radius,
			normal   = {normal.x, normal.z},
			depth    = depth,
			strength = strength,
			shoulder = shoulder,
			rotation = 0,
			texture  = texture,
		}
		return level_decal_record_add(desc) ? 1 : 0
	}
	dx := point.x - LEVEL_DECALS.track_last.x
	dz := point.z - LEVEL_DECALS.track_last.z
	spacing := max(radius * 0.5, 0.05)
	if dx * dx + dz * dz < spacing * spacing do return 0
	rotation := math.atan2(dz, dx)
	added := level_decal_records_add_track(
		LEVEL_DECALS.track_last, point, radius, spacing, depth, strength, shoulder,
		rotation, texture,
	)
	LEVEL_DECALS.track_last = point
	return added
}

// level_decal_track_finish closes the active stroke and pushes one undo
// command when the list changed.
@(private)
level_decal_track_finish :: proc() {
	if !LEVEL_DECALS.track_active do return
	before := LEVEL_DECALS.track_before
	LEVEL_DECALS.track_before = nil
	LEVEL_DECALS.track_active = false
	LEVEL_DECALS.track_have = false
	if level_decals_equal(before, LEVEL_DOC_VALUE.decals[:]) {
		level_decals_free_list(before, EXT.allocator)
		return
	}
	after := level_decals_snapshot(EXT.allocator)
	_ = level_undo_push_decals(before, after, "Stamp decal track")
}

// level_decal_track_cancel discards an in-progress stroke and restores the
// pre-stroke record list.
@(private)
level_decal_track_cancel :: proc() {
	if !LEVEL_DECALS.track_active do return
	before := LEVEL_DECALS.track_before
	LEVEL_DECALS.track_before = nil
	LEVEL_DECALS.track_active = false
	LEVEL_DECALS.track_have = false
	level_decals_replace(before)
	level_decals_free_list(before, EXT.allocator)
}
