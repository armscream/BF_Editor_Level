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

// LEVEL_SPLINE_TERRAIN_MODE selects how a spline corridor edits the surface:
// Flatten blends both ways, Raise only raises toward the spline, Carve only
// lowers toward it, Smooth averages the corridor toward its neighbours and
// Restore removes deformation deltas toward the undeformed base.
@(private)
LEVEL_SPLINE_TERRAIN_MODE :: enum u8 {
	Flatten,
	Raise,
	Carve,
	Smooth,
	Restore,
}

// level_spline_apply_terrain blends the active heightfield toward the spline's
// world-space height along a corridor. `width_scale` scales each sample's width
// (full width in metres), `strength` scales the blend (0..1) and `height_offset`
// shifts the target profile vertically.
@(private)
level_spline_apply_terrain :: proc(
	terrain: ^LEVEL_TERRAIN,
	spline: ^LEVEL_SPLINE,
	mode := LEVEL_SPLINE_TERRAIN_MODE.Flatten,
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
	src_x0, src_z0, src_w, src_h: int
	source: []f32
	if mode == .Smooth {
		src_x0 = max(x0 - 1, 0)
		src_z0 = max(z0 - 1, 0)
		src_x1 := min(x1 + 1, int(terrain.cells))
		src_z1 := min(z1 + 1, int(terrain.cells))
		src_w = src_x1 - src_x0 + 1
		src_h = src_z1 - src_z0 + 1
		source = make([]f32, src_w * src_h, allocator)
		defer delete(source, allocator)
		for sz in src_z0 ..= src_z1 {
			for sx in src_x0 ..= src_x1 {
				source[(sz - src_z0) * src_w + (sx - src_x0)] = terrain.heights[sz * stride + sx]
			}
		}
	}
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
			target := targets[local]
			#partial switch mode {
			case .Raise:
				if target <= current do continue
			case .Carve:
				if target >= current do continue
			case .Restore:
				target = terrain.base[index]
			case .Smooth:
				sum: f32
				count := 0
				for oz in -1 ..= 1 {
					nz := z + oz
					if nz < 0 || nz > int(terrain.cells) do continue
					for ox in -1 ..= 1 {
						nx := x + ox
						if nx < 0 || nx > int(terrain.cells) do continue
						sum += source[(nz - src_z0) * src_w + (nx - src_x0)]
						count += 1
					}
				}
				if count > 0 do target = sum / f32(count)
			}
			next := mth.lerp(current, target, blend)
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

// level_spline_flatten_terrain is the flatten-only convenience wrapper kept for
// callers that predate the terrain modes.
@(private)
level_spline_flatten_terrain :: proc(
	terrain: ^LEVEL_TERRAIN,
	spline: ^LEVEL_SPLINE,
	width_scale := f32(1),
	strength := f32(1),
	height_offset := f32(0),
	allocator := context.allocator,
) -> (changed: int, ok: bool) {
	return level_spline_apply_terrain(
		terrain, spline, .Flatten, width_scale, strength, height_offset, allocator,
	)
}

// level_spline_paint_splat paints one splat layer along the spline corridor with
// the same smoothstep width falloff used by terrain flattening. Coverage is
// dithered into the layer-id map deterministically, like the splat brush.
@(private)
level_spline_splat_corridor :: proc(
	terrain: ^LEVEL_TERRAIN,
	spline: ^LEVEL_SPLINE,
	layer: u8,
	width_scale := f32(1),
	strength := f32(1),
	clear := false,
	allocator := context.allocator,
) -> (changed: int, ok: bool) {
	if terrain == nil || spline == nil do return 0, false
	if layer == LEVEL_SPLAT_BASE_LAYER do return 0, false
	splat := &terrain.splat
	if terrain.cells == 0 || terrain.source_tiled do return 0, false
	if splat.texels == nil || splat.width == 0 || splat.height == 0 do return 0, false
	if !(width_scale > 0) || !(strength > 0) do return 0, false
	if level_spline_span_count(spline) <= 0 do return 0, false

	samples := level_spline_build_samples(spline, LEVEL_SPLINE_SAMPLE_SEGMENTS, allocator)
	defer delete(samples, allocator)
	if len(samples) == 0 do return 0, false

	min_x, min_z, max_x, max_z := level_spline_terrain_bounds(samples, width_scale)
	span := f32(terrain.cells) * terrain.cell_size
	if !(span > 0) do return 0, false
	w := int(splat.width)
	h := int(splat.height)
	inv_texel_x := f32(w) / span
	inv_texel_z := f32(h) / span
	min_tx := int(math.floor((min_x - terrain.origin.x) * inv_texel_x))
	max_tx := int(math.ceil((max_x - terrain.origin.x) * inv_texel_x))
	min_ty := int(math.floor((min_z - terrain.origin.z) * inv_texel_z))
	max_ty := int(math.ceil((max_z - terrain.origin.z) * inv_texel_z))
	x0 := clamp(min_tx, 0, w)
	x1 := clamp(max_tx, 0, w - 1)
	y0 := clamp(min_ty, 0, h)
	y1 := clamp(max_ty, 0, h - 1)
	if x1 < x0 || y1 < y0 do return 0, true

	span_x := x1 - x0 + 1
	span_y := y1 - y0 + 1
	weights := make([]f32, span_x * span_y, allocator)
	defer delete(weights, allocator)

	for sample in samples {
		radius := max(sample.width, f32(0.01)) * 0.5 * width_scale
		if !(radius > 0) do continue
		radius_sq := radius * radius
		sx0 := int(clamp(
			math.floor((sample.position.x - radius - terrain.origin.x) * inv_texel_x),
			f32(x0), f32(x1),
		))
		sx1 := int(clamp(
			math.ceil((sample.position.x + radius - terrain.origin.x) * inv_texel_x),
			f32(x0), f32(x1),
		))
		sy0 := int(clamp(
			math.floor((sample.position.z - radius - terrain.origin.z) * inv_texel_z),
			f32(y0), f32(y1),
		))
		sy1 := int(clamp(
			math.ceil((sample.position.z + radius - terrain.origin.z) * inv_texel_z),
			f32(y0), f32(y1),
		))
		for ty in sy0 ..= sy1 {
			wz := terrain.origin.z + (f32(ty) + 0.5) / inv_texel_z
			for tx in sx0 ..= sx1 {
				wx := terrain.origin.x + (f32(tx) + 0.5) / inv_texel_x
				dx := wx - sample.position.x
				dz := wz - sample.position.z
				dist_sq := dx * dx + dz * dz
				if dist_sq >= radius_sq do continue
				d := math.sqrt(dist_sq) / radius
				falloff := 1 - d
				falloff = falloff * falloff * (3 - 2 * falloff)
				local := (ty - y0) * span_x + (tx - x0)
				if falloff <= weights[local] do continue
				weights[local] = falloff
			}
		}
	}

	strength_clamped := clamp(strength, 0, 1)
	for ty in y0 ..= y1 {
		for tx in x0 ..= x1 {
			local := (ty - y0) * span_x + (tx - x0)
			weight := weights[local]
			if weight <= 1e-6 do continue
			coverage := clamp(strength_clamped * weight, 0, 1)
			if coverage <= LEVEL_SPLAT_BAYER4[(ty & 3) * 4 + (tx & 3)] do continue
			index := ty * w + tx
			if clear {
				if splat.texels[index] != layer do continue
				splat.texels[index] = LEVEL_SPLAT_BASE_LAYER
				changed += 1
				continue
			}
			if splat.texels[index] == layer do continue
			splat.texels[index] = layer
			changed += 1
		}
	}

	if changed > 0 {
		if !clear do level_splat_ensure_layer(splat, layer)
		level_splat_touch(splat)
	}
	return changed, true
}

// level_spline_paint_splat paints one splat layer along the spline corridor.
@(private)
level_spline_paint_splat :: proc(
	terrain: ^LEVEL_TERRAIN,
	spline: ^LEVEL_SPLINE,
	layer: u8,
	width_scale := f32(1),
	strength := f32(1),
	allocator := context.allocator,
) -> (changed: int, ok: bool) {
	return level_spline_splat_corridor(
		terrain, spline, layer, width_scale, strength, false, allocator,
	)
}

// level_spline_clear_splat erases one splat layer back to the base along the
// spline corridor with the same width falloff and dithering as painting.
@(private)
level_spline_clear_splat :: proc(
	terrain: ^LEVEL_TERRAIN,
	spline: ^LEVEL_SPLINE,
	layer: u8,
	width_scale := f32(1),
	strength := f32(1),
	allocator := context.allocator,
) -> (changed: int, ok: bool) {
	return level_spline_splat_corridor(
		terrain, spline, layer, width_scale, strength, true, allocator,
	)
}
