// Terrain micro-decal authoring API.
//
// Footprints, tyre tracks and drag marks are normal-depth decals: they shade the
// terrain surface but never write the height field, topology or collision
// heightfield. Gameplay (footstep/track emitters) and editor tools connect
// through this API; the renderer owns the actual layer.
package BF_Editor_Level

import "core:math"
import Core "../../Core"

// Terrain_Decal_Desc describes one world-space normal-depth mark. Decals are
// circular with a smooth falloff; a track is a run of overlapping marks.
Terrain_Decal_Desc :: struct {
	position: [3]f32, // world position; Y is ignored
	radius:   f32, // metres
	normal:   [2]f32, // shading-normal perturbation in world XZ (e.g. tread push)
	depth:    f32, // 0..1 visual depth/occlusion
	strength: f32, // 0..1 coverage
}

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
	return Core.engine_terrain_decal_stamp(
		desc.position.x, desc.position.z, desc.radius,
		desc.normal.x, desc.normal.y, desc.depth, desc.strength,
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
		if Core.engine_terrain_decal_stamp(x, z, radius, normal.x, normal.y, depth, strength) {
			stamped += 1
		}
	}
	return stamped
}

// level_terrain_decal_clear removes every mark from the layer.
level_terrain_decal_clear :: proc() {
	Core.engine_terrain_decals_clear()
}
