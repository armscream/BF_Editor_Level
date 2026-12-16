// Terrain micro-decal authoring API.
//
// Footprints, tyre tracks and drag marks are normal-depth decals: they shade the
// terrain surface but never write the height field, topology or collision
// heightfield. Gameplay (footstep/track emitters) and editor tools connect
// through this API; the renderer owns the actual layer. Authored marks are
// recorded in the level document and replayed after a load or terrain rebuild.
package BF_Editor_Level

import "core:math"
import Core "../../Core"

LEVEL_DECAL_MAX :: 65536

// Terrain_Decal_Desc describes one world-space normal-depth mark. Decals are
// circular with a smooth falloff; a track is a run of overlapping marks.
Terrain_Decal_Desc :: struct {
	position: [3]f32, // world position; Y is ignored
	radius:   f32, // metres
	normal:   [2]f32, // shading-normal perturbation in world XZ (e.g. tread push)
	depth:    f32, // 0..1 visual depth/occlusion
	strength: f32, // 0..1 coverage
	shoulder: f32, // 0 soft smooth falloff, 1 flat core with a tight edge
}

@(private)
LEVEL_DECAL_STATE :: struct {
	revision:         u64,
	applied_revision: u64,
	applied_doc:      u64,
	applied_valid:    bool,
	track_active:     bool,
	track_before:     []Terrain_Decal_Desc,
	track_last:       [3]f32,
	track_have:       bool,
}

@(private)
LEVEL_DECALS: LEVEL_DECAL_STATE

// level_terrain_decal_configure sizes the decal layer to the authored terrain
// footprint. Publishing a terrain mesh already does this; the helper is exposed
// so a runtime that does not go through the editor can configure the layer.
level_terrain_decal_configure :: proc(terrain: ^LEVEL_TERRAIN) -> bool {
	if terrain == nil || terrain.cells == 0 do return false
	span := f32(terrain.cells) * terrain.cell_size
	res := u32(clamp(int(terrain.cells) * 2, 16, 512))
	return Core.engine_terrain_decals_configure(terrain.origin.x, terrain.origin.z, span, res)
}

// level_terrain_decal stamps one mark into the layer. It returns false when the
// renderer/terrain is not available or the mark is degenerate.
level_terrain_decal :: proc(desc: Terrain_Decal_Desc) -> bool {
	if !(desc.radius > 0) || !(desc.strength > 0) do return false
	return Core.engine_terrain_decal_stamp_shaped(
		desc.position.x, desc.position.z, desc.radius,
		desc.normal.x, desc.normal.y, desc.depth, desc.strength, desc.shoulder,
	)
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
	return level_terrain_decal(Terrain_Decal_Desc {
		position = position,
		radius   = radius,
		normal   = normal,
		depth    = depth,
		strength = strength,
		shoulder = shoulder,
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

// level_terrain_decal_clear removes every mark from the layer and keeps the
// layer sized for the active terrain so the next stamp works immediately.
level_terrain_decal_clear :: proc() {
	Core.engine_terrain_decals_clear()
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
	delete(LEVEL_DOC_VALUE.decals)
	LEVEL_DOC_VALUE.decals = nil
	if LEVEL_DECALS.track_before != nil {
		delete(LEVEL_DECALS.track_before, EXT.allocator)
		LEVEL_DECALS.track_before = nil
	}
	LEVEL_DECALS.track_active = false
	LEVEL_DECALS.track_have = false
	Core.engine_terrain_decals_clear()
	level_decals_touch()
}

// level_decals_snapshot returns an owned copy of the authored decal records.
@(private)
level_decals_snapshot :: proc(allocator := context.allocator) -> []Terrain_Decal_Desc {
	src := LEVEL_DOC_VALUE.decals[:]
	if len(src) == 0 do return nil
	out := make([]Terrain_Decal_Desc, len(src), allocator)
	copy(out, src)
	return out
}

@(private)
level_decals_equal :: proc(a: []Terrain_Decal_Desc, b: []Terrain_Decal_Desc) -> bool {
	if len(a) != len(b) do return false
	for i in 0 ..< len(a) {
		if a[i] != b[i] do return false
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
		copy(next[:], records)
	}
	delete(LEVEL_DOC_VALUE.decals)
	LEVEL_DOC_VALUE.decals = next
	level_decals_touch()
	level_touch_authoring()
}

// level_decals_apply_all re-stamps every authored decal into the renderer layer.
// Returns false when the renderer is not ready yet so the caller can retry.
@(private)
level_decals_apply_all :: proc() -> bool {
	terrain := &LEVEL_DOC_VALUE.terrain
	if terrain.cells == 0 || terrain.heights == nil {
		Core.engine_terrain_decals_clear()
		return len(LEVEL_DOC_VALUE.decals) == 0
	}
	Core.engine_terrain_decals_clear()
	if !level_terrain_decal_configure(terrain) {
		return len(LEVEL_DOC_VALUE.decals) == 0
	}
	for desc in LEVEL_DOC_VALUE.decals {
		if !level_terrain_decal(desc) do return false
	}
	return true
}

// level_decals_sync replays authored decals after a load, undo or terrain
// rebuild. Runs every frame until the layer accepts the full list.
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
	append(&LEVEL_DOC_VALUE.decals, desc)
	_ = level_terrain_decal(desc)
	level_decals_touch()
	level_touch_authoring()
	return true
}

// level_decal_record_add_undo records one footprint as an undoable command.
@(private)
level_decal_record_add_undo :: proc(desc: Terrain_Decal_Desc, label := "Stamp decal") -> bool {
	before := level_decals_snapshot(EXT.allocator)
	if !level_decal_record_add(desc) {
		if before != nil do delete(before, EXT.allocator)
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
		}
		return level_decal_record_add(desc) ? 1 : 0
	}
	dx := point.x - LEVEL_DECALS.track_last.x
	dz := point.z - LEVEL_DECALS.track_last.z
	spacing := max(radius * 0.5, 0.05)
	if dx * dx + dz * dz < spacing * spacing do return 0
	added := level_decal_records_add_track(
		LEVEL_DECALS.track_last, point, radius, spacing, depth, strength, shoulder,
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
		if before != nil do delete(before, EXT.allocator)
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
	if before != nil do delete(before, EXT.allocator)
}

