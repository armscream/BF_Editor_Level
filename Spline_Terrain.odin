// Spline-driven terrain authoring. A spline carves a corridor over the active
// terrain: samples are blended toward the spline profile with a smoothstep
// falloff based on each sample's width, writing deterministic deltas.
package BF_Editor_Level

import "core:math"
import CoreEditor "../../Core/Editor"
import mth "../../Core/BF_Math"

@(private)
level_spline_terrain_bounds :: proc(
	samples: []CoreEditor.Level_Spline_Sample,
	width_scale: f32,
) -> (min_x, min_z, max_x, max_z: f32) {
	if len(samples) == 0 do return 0, 0, 0, 0
	min_x = samples[0].position.x
	max_x = min_x
	min_z = samples[0].position.z
	max_z = min_z
	for sample in samples {
		radius := max(sample.width, f32(0.01)) * 0.5 * width_scale
		if sample.position.x - radius < min_x do min_x = sample.position.x - radius
		if sample.position.x + radius > max_x do max_x = sample.position.x + radius
		if sample.position.z - radius < min_z do min_z = sample.position.z - radius
		if sample.position.z + radius > max_z do max_z = sample.position.z + radius
	}
	return
}

// level_spline_flatten_terrain blends the active heightfield toward the spline's
// world-space height along a corridor. `width_scale` scales each sample's width
// (full width in metres), `strength` scales the blend (0..1) and `height_offset`
// shifts the target profile vertically.
@(private)
level_spline_flatten_terrain :: proc(
	terrain: ^LEVEL_TERRAIN,
	spline: ^LEVEL_SPLINE,
	width_scale := f32(1),
	strength := f32(1),
	height_offset := f32(0),
	allocator := context.allocator,
) -> (changed: int, ok: bool) {
	if terrain == nil || spline == nil do return 0, false
	if terrain.cells == 0 || terrain.heights == nil || terrain.base == nil ||
	   terrain.deltas == nil || terrain.source_tiled {
		return 0, false
	}
	if len(terrain.heights) != len(terrain.base) ||
	   len(terrain.base) != len(terrain.deltas) {
		return 0, false
	}
	if !(width_scale > 0) || !(strength > 0) do return 0, false
	if level_spline_span_count(spline) <= 0 do return 0, false

	samples := level_spline_build_samples(spline, LEVEL_SPLINE_SAMPLE_SEGMENTS, allocator)
	defer delete(samples, allocator)
	if len(samples) == 0 do return 0, false

	min_x, min_z, max_x, max_z := level_spline_terrain_bounds(samples, width_scale)
	limit := f32(terrain.cells)
	x0 := int(clamp(math.floor((min_x - terrain.origin.x) / terrain.cell_size), 0, limit))
	x1 := int(clamp(math.ceil((max_x - terrain.origin.x) / terrain.cell_size), 0, limit))
	z0 := int(clamp(math.floor((min_z - terrain.origin.z) / terrain.cell_size), 0, limit))
	z1 := int(clamp(math.ceil((max_z - terrain.origin.z) / terrain.cell_size), 0, limit))
	if x1 < x0 || z1 < z0 do return 0, true

	span_x := x1 - x0 + 1
	span_z := z1 - z0 + 1
	weights := make([]f32, span_x * span_z, allocator)
	targets := make([]f32, span_x * span_z, allocator)
	defer delete(weights, allocator)
	defer delete(targets, allocator)

	for sample in samples {
		radius := max(sample.width, f32(0.01)) * 0.5 * width_scale
		if !(radius > 0) do continue
		radius_sq := radius * radius
		sx0 := int(clamp(
			math.floor((sample.position.x - radius - terrain.origin.x) / terrain.cell_size),
			f32(x0), f32(x1),
		))
		sx1 := int(clamp(
			math.ceil((sample.position.x + radius - terrain.origin.x) / terrain.cell_size),
			f32(x0), f32(x1),
		))
		sz0 := int(clamp(
			math.floor((sample.position.z - radius - terrain.origin.z) / terrain.cell_size),
			f32(z0), f32(z1),
		))
		sz1 := int(clamp(
			math.ceil((sample.position.z + radius - terrain.origin.z) / terrain.cell_size),
			f32(z0), f32(z1),
		))
		target := sample.position.y + height_offset
		for z in sz0 ..= sz1 {
			wz := terrain.origin.z + f32(z) * terrain.cell_size
			for x in sx0 ..= sx1 {
				wx := terrain.origin.x + f32(x) * terrain.cell_size
				dx := wx - sample.position.x
				dz := wz - sample.position.z
				dist_sq := dx * dx + dz * dz
				if dist_sq >= radius_sq do continue
				t := 1 - math.sqrt(dist_sq) / radius
				falloff := t * t * (3 - 2 * t)
				local := (z - z0) * span_x + (x - x0)
				if falloff <= weights[local] do continue
				weights[local] = falloff
				targets[local] = target
			}
		}
	}

	stride := int(terrain.cells + 1)
	for z in z0 ..= z1 {
		wz := terrain.origin.z + f32(z) * terrain.cell_size
		for x in x0 ..= x1 {
			local := (z - z0) * span_x + (x - x0)
			weight := weights[local]
			if weight <= 1e-6 do continue
			wx := terrain.origin.x + f32(x) * terrain.cell_size
			softness := terrain_brush_softness(terrain, wx, wz)
			if softness <= 0 do continue
			blend := clamp(strength * weight * softness, 0, 1)
			if blend <= TERRAIN_BRUSH_EPSILON do continue
			index := z * stride + x
			current := terrain.heights[index]
			next := mth.lerp(current, targets[local], blend)
			delta := next - current
			if abs(delta) <= TERRAIN_BRUSH_EPSILON do continue
			terrain.deltas[index] += delta
			terrain.heights[index] = terrain.base[index] + terrain.deltas[index]
			changed += 1
		}
	}

	if changed > 0 {
		terrain.revision += 1
		level_touch_authoring()
	}
	return changed, true
}
