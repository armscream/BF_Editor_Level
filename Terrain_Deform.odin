// Deterministic terrain deformation.
//
// Editor sculpting and runtime deformation share this brush kernel. A dab never
// rebuilds topology: it writes a deformation delta into `terrain.deltas` and
// keeps `terrain.heights = terrain.base + terrain.deltas` in sync. Effective
// strength is `brush strength * falloff * surface softness * seeded noise`, so a
// hard surface is untouched, a soft surface takes the full edit, and every client
// replays the same dab from the same command.
package BF_Editor_Level

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:os"
import "core:path/filepath"
import mth "../../Core/BF_Math"

// Brush centres travel quantized so the editor and the network agree bit-for-bit.
// 1/1024 m (~1 mm) is far below the cell size and keeps the delta deterministic.
TERRAIN_BRUSH_POSITION_SCALE :: f32(1024)
// A sample is only written when its delta moves more than this. This is what
// makes "a dab over only hard surfaces" a true no-op (no revision bump).
TERRAIN_BRUSH_EPSILON :: f32(1e-5)
// Delta checkpoints are stored in i16 pages. A page is 64 cells, matching the LOD
// tile, and each page carries its own offset/scale so quantization error stays
// bounded independently of world height.
TERRAIN_DELTA_PAGE_CELLS :: u32(64)
TERRAIN_DELTA_MAGIC :: [4]u8{'B', 'D', 'L', 'T'}
TERRAIN_DELTA_VERSION :: u32(1)

// Terrain_Surface_Rule is the per-material deformation gate. `softness = 0` is
// rigid (the brush leaves the height untouched); `softness = 1` applies the full
// brush strength. `max_depth` (metres, 0 = unbounded) bounds repeated digs.
Terrain_Surface_Rule :: struct {
	softness:  f32,
	max_depth: f32,
}

TERRAIN_SURFACE_RULE_DEFAULT :: Terrain_Surface_Rule{softness = 1, max_depth = 0}

// LEVEL_TERRAIN_SURFACE_RULES_DEFAULT is the per-channel default used by a fresh
// terrain and by a sidecar with no authored rules.
LEVEL_TERRAIN_SURFACE_RULES_DEFAULT := [LEVEL_SPLAT_CHANNELS]Terrain_Surface_Rule {
	{softness = 1, max_depth = 0},
	{softness = 1, max_depth = 0},
	{softness = 1, max_depth = 0},
	{softness = 1, max_depth = 0},
}

// Terrain_Brush_Command is the single deterministic dab description. `center_x` /
// `center_z` are world XZ scaled by TERRAIN_BRUSH_POSITION_SCALE. `strength` is
// metres for displacement tools and a 0..1 blend for Smooth/Flatten. `sequence`
// makes replayed commands idempotent.
Terrain_Brush_Command :: struct {
	tool:            LEVEL_SCULPT_TOOL,
	center_x:        i32,
	center_z:        i32,
	radius:          f32,
	strength:        f32,
	falloff:         f32,
	sequence:        u64,
	region:          u32,
	seed:            u32,
	profile_id:      u32,
	noise_amplitude: f32,
	noise_frequency: f32,
	noise_octaves:   u32,
	rim_offset:      f32,
	rim_width:       f32,
	rim_gain:        f32,
	max_depth:       f32,
}

// Terrain_Brush_Result reports the samples a dab wrote and the inclusive sample
// rect it touched. `dirty` is false when nothing changed, which is when the
// caller must not bump the revision or mark any page dirty.
Terrain_Brush_Result :: struct {
	changed: int,
	dirty:   bool,
	min_x:   i32,
	min_z:   i32,
	max_x:   i32,
	max_z:   i32,
}

// Terrain_Sculpt_Settings carries the optional sculpt controls the panel exposes
// beyond radius/strength/falloff: seeded noise, squash rim shaping and depth cap.
Terrain_Sculpt_Settings :: struct {
	noise_amplitude: f32,
	noise_frequency: f32,
	noise_octaves:   u32,
	seed:            u32,
	rim_offset:      f32,
	rim_width:       f32,
	rim_gain:        f32,
	max_depth:       f32,
}

TERRAIN_SCULPT_SETTINGS_DEFAULT := Terrain_Sculpt_Settings {
	noise_frequency = 0.25,
	noise_octaves   = 1,
	rim_offset      = 0.7,
	rim_width       = 0.2,
	rim_gain        = 1,
}

// level_terrain_sculpt applies one circular dab centred at a world XZ point. It is
// the editor's entry point and is a thin wrapper over terrain_brush_apply so the
// editor and runtime never fork the deformation math.
@(private)
level_terrain_sculpt :: proc(
	terrain: ^LEVEL_TERRAIN,
	center: [3]f32,
	radius: f32,
	strength: f32,
	falloff: f32,
	tool: LEVEL_SCULPT_TOOL,
) -> int {
	return level_terrain_sculpt_settings(
		terrain, center, radius, strength, falloff, tool, Terrain_Sculpt_Settings{},
	)
}

@(private)
level_terrain_sculpt_settings :: proc(
	terrain: ^LEVEL_TERRAIN,
	center: [3]f32,
	radius: f32,
	strength: f32,
	falloff: f32,
	tool: LEVEL_SCULPT_TOOL,
	settings: Terrain_Sculpt_Settings,
) -> int {
	command := Terrain_Brush_Command {
		tool            = tool,
		center_x        = terrain_brush_quantize(center.x),
		center_z        = terrain_brush_quantize(center.z),
		radius          = radius,
		strength        = strength,
		falloff         = falloff,
		sequence        = terrain.brush_sequence + 1,
		seed            = settings.seed,
		noise_amplitude = settings.noise_amplitude,
		noise_frequency = settings.noise_frequency,
		noise_octaves   = settings.noise_octaves,
		rim_offset      = settings.rim_offset,
		rim_width       = settings.rim_width,
		rim_gain        = settings.rim_gain,
		max_depth       = settings.max_depth,
	}
	return terrain_brush_apply(terrain, command).changed
}

// level_terrain_clear_deformation resets the delta layer so heights match the
// undeformed base. Returns true when any sample changed.
@(private)
level_terrain_clear_deformation :: proc(terrain: ^LEVEL_TERRAIN) -> bool {
	if terrain == nil do return false
	if terrain.heights == nil || terrain.base == nil || terrain.deltas == nil do return false
	if len(terrain.heights) != len(terrain.base) || len(terrain.base) != len(terrain.deltas) {
		return false
	}
	changed := false
	for i in 0 ..< len(terrain.deltas) {
		if terrain.deltas[i] != 0 do changed = true
		terrain.deltas[i] = 0
		terrain.heights[i] = terrain.base[i]
	}
	if changed {
		terrain.revision += 1
		level_touch_authoring()
	}
	return changed
}

terrain_brush_quantize :: proc(value: f32) -> i32 {
	return i32(math.floor(value * TERRAIN_BRUSH_POSITION_SCALE + 0.5))
}

// terrain_brush_apply writes one deterministic dab into the delta layer. Heights
// are updated from `base + deltas`; no topology, index or chunk data is touched.
terrain_brush_apply :: proc(
	terrain: ^LEVEL_TERRAIN,
	command: Terrain_Brush_Command,
) -> Terrain_Brush_Result {
	if terrain.cells == 0 || terrain.heights == nil do return {}
	if terrain.base == nil || terrain.deltas == nil do return {}
	if !(command.radius > 0) || !(command.strength > 0) do return {}
	if command.sequence != 0 && command.sequence <= terrain.brush_sequence do return {}

	center_x := f32(command.center_x) / TERRAIN_BRUSH_POSITION_SCALE
	center_z := f32(command.center_z) / TERRAIN_BRUSH_POSITION_SCALE
	radius := command.radius

	limit := f32(terrain.cells)
	fx0 := (center_x - radius - terrain.origin.x) / terrain.cell_size
	fx1 := (center_x + radius - terrain.origin.x) / terrain.cell_size
	fz0 := (center_z - radius - terrain.origin.z) / terrain.cell_size
	fz1 := (center_z + radius - terrain.origin.z) / terrain.cell_size
	if fx1 < 0 || fz1 < 0 || fx0 > limit || fz0 > limit do return {}

	x0 := int(clamp(math.floor(fx0), 0, limit))
	x1 := int(clamp(math.ceil(fx1), 0, limit))
	z0 := int(clamp(math.floor(fz0), 0, limit))
	z1 := int(clamp(math.ceil(fz1), 0, limit))

	target: f32
	if command.tool == .Flatten || command.tool == .Pinch {
		t, ok := level_terrain_height_at(terrain, center_x, center_z)
		if !ok do return {}
		target = t
	}

	inv_radius := 1 / radius
	edge := clamp(command.falloff, 0, 1)
	blend := clamp(command.strength, 0, 1)
	stride := int(terrain.cells + 1)

	result := Terrain_Brush_Result {
		min_x = i32(x1),
		min_z = i32(z1),
		max_x = i32(x0) - 1,
		max_z = i32(z0) - 1,
	}

	for z in z0 ..= z1 {
		wz := terrain.origin.z + f32(z) * terrain.cell_size
		for x in x0 ..= x1 {
			wx := terrain.origin.x + f32(x) * terrain.cell_size
			dx := wx - center_x
			dz := wz - center_z
			d := math.sqrt(dx * dx + dz * dz) * inv_radius
			if d >= 1 do continue

			weight := terrain_brush_falloff(d, edge)
			if weight <= 0 do continue
			softness := terrain_brush_softness(terrain, wx, wz)
			if softness <= 0 do continue

			index := z * stride + x
			old_delta := terrain.deltas[index]
			new_delta := old_delta

			switch command.tool {
			case .Raise, .Lower:
				noise := terrain_brush_noise_mul(command, wx, wz)
				sign := f32(1)
				if command.tool == .Lower do sign = -1
				new_delta += sign * command.strength * weight * softness * noise
			case .DrawSharp:
				noise := terrain_brush_noise_mul(command, wx, wz)
				sharp := weight * weight * weight
				new_delta += command.strength * sharp * softness * noise
			case .Clay:
				noise := terrain_brush_noise_mul(command, wx, wz)
				shape := clamp(weight * 2.2, 0, 1)
				new_delta += command.strength * shape * softness * noise
			case .ClayStrips:
				noise := terrain_brush_noise_mul(command, wx, wz)
				period := max(radius * 0.5, 1e-4)
				stripe := 0.55 + 0.45 * math.sin((wx - wz) * 6.2831853 / period)
				shape := clamp(weight * 2.2, 0, 1) * stripe
				new_delta += command.strength * shape * softness * noise
			case .Layer:
				noise := terrain_brush_noise_mul(command, wx, wz)
				edge := clamp((weight - 0.25) / 0.5, 0, 1)
				shape := edge * edge * (3 - 2 * edge)
				new_delta += command.strength * shape * softness * noise
			case .Inflate:
				noise := terrain_brush_noise_mul(command, wx, wz)
				shape := weight * (0.5 + 0.5 * weight)
				new_delta += command.strength * shape * softness * noise
			case .Stamp:
				noise := terrain_brush_noise_mul(command, wx, wz)
				shape := weight * weight
				new_delta += command.strength * shape * softness * noise
			case .Squash:
				noise := terrain_brush_noise_mul(command, wx, wz)
				ring := terrain_brush_rim(d, command.rim_offset, command.rim_width) * command.rim_gain
				new_delta += command.strength * softness * (-weight + ring) * noise
			case .Smooth:
				avg := level_terrain_neighbour_average(terrain, x, z)
				t := blend * weight * softness
				new_delta = mth.lerp(terrain.heights[index], avg, t) - terrain.base[index]
			case .Crease:
				avg := level_terrain_neighbour_average(terrain, x, z)
				t := blend * weight * weight * weight * softness
				new_delta = mth.lerp(terrain.heights[index], avg, t) - terrain.base[index]
			case .Flatten:
				t := blend * weight * softness
				new_delta = mth.lerp(terrain.heights[index], target, t) - terrain.base[index]
			case .Pinch:
				t := blend * weight * weight * softness
				new_delta = mth.lerp(terrain.heights[index], target, t) - terrain.base[index]
			case .Scrape:
				avg := level_terrain_neighbour_average(terrain, x, z)
				if terrain.heights[index] > avg {
					t := blend * weight * softness
					new_delta = mth.lerp(terrain.heights[index], avg, t) - terrain.base[index]
				}
			case .Fill:
				avg := level_terrain_neighbour_average(terrain, x, z)
				if terrain.heights[index] < avg {
					t := blend * weight * softness
					new_delta = mth.lerp(terrain.heights[index], avg, t) - terrain.base[index]
				}
			}

			if terrain_brush_is_displacement(command.tool) {
				depth := terrain_brush_depth_limit(terrain, command, wx, wz)
				if depth > 0 do new_delta = clamp(new_delta, -depth, depth)
			}

			if abs(new_delta - old_delta) <= TERRAIN_BRUSH_EPSILON do continue
			terrain.deltas[index] = new_delta
			terrain.heights[index] = terrain.base[index] + new_delta

			result.changed += 1
			result.dirty = true
			result.min_x = min(result.min_x, i32(x))
			result.min_z = min(result.min_z, i32(z))
			result.max_x = max(result.max_x, i32(x))
			result.max_z = max(result.max_z, i32(z))
		}
	}

	if result.changed > 0 {
		terrain.revision += 1
		terrain.brush_sequence = command.sequence
		level_touch_authoring()
	}
	return result
}

terrain_brush_is_displacement :: proc(tool: LEVEL_SCULPT_TOOL) -> bool {
	switch tool {
	case .Raise, .Lower, .DrawSharp, .Clay, .ClayStrips, .Layer, .Inflate, .Stamp, .Squash:
		return true
	case .Crease, .Smooth, .Flatten, .Pinch, .Scrape, .Fill:
		return false
	}
	return false
}

// terrain_brush_falloff is 1 at the centre and 0 at the radius. `edge` pulls the
// profile toward a smoothstep (1 = hard core).
terrain_brush_falloff :: proc(d, edge: f32) -> f32 {
	w := 1 - d
	return mth.lerp(w, w * w * (3 - 2 * w), edge)
}

// terrain_brush_rim is a smooth ring bump centred at normalized radius
// `offset`, `width` wide. It places the mud pushed up around a footprint.
terrain_brush_rim :: proc(d, offset, width: f32) -> f32 {
	if width <= 0 do return 0
	t := 1 - abs(d - offset) / width
	if t <= 0 do return 0
	return t * t * (3 - 2 * t)
}

// terrain_brush_softness picks the per-layer rule for the splat layer under the
// brush, so a dab on a hard layer stays rigid and a soft layer takes the full edit.
terrain_brush_softness :: proc(terrain: ^LEVEL_TERRAIN, wx, wz: f32) -> f32 {
	if terrain.splat.texels == nil do return terrain.surface_rules[0].softness
	span := f32(terrain.cells) * terrain.cell_size
	if span <= 0 do return terrain.surface_rules[0].softness
	u := (wx - terrain.origin.x) / span
	v := (wz - terrain.origin.z) / span
	layer := int(level_splat_layer_at(&terrain.splat, u, v))
	layer = clamp(layer, 0, LEVEL_SPLAT_CHANNELS - 1)
	return terrain.surface_rules[layer].softness
}

// terrain_brush_depth_limit is the blended per-layer depth cap, falling back to
// the command's cap when no painted layer sets one.
terrain_brush_depth_limit :: proc(
	terrain: ^LEVEL_TERRAIN,
	command: Terrain_Brush_Command,
	wx, wz: f32,
) -> f32 {
	if terrain.splat.texels == nil {
		if terrain.surface_rules[0].max_depth > 0 do return terrain.surface_rules[0].max_depth
		return command.max_depth
	}
	span := f32(terrain.cells) * terrain.cell_size
	if span <= 0 do return command.max_depth
	layer := int(level_splat_layer_at(
		&terrain.splat,
		(wx - terrain.origin.x) / span,
		(wz - terrain.origin.z) / span,
	))
	layer = clamp(layer, 0, LEVEL_SPLAT_CHANNELS - 1)
	if terrain.surface_rules[layer].max_depth > 0 do return terrain.surface_rules[layer].max_depth
	return command.max_depth
}

// terrain_brush_noise_mul returns `1 + amplitude * noise`, so a zero amplitude is
// a no-op and the same seed always produces the same multiplier.
terrain_brush_noise_mul :: proc(command: Terrain_Brush_Command, wx, wz: f32) -> f32 {
	if command.noise_amplitude == 0 do return 1
	n := terrain_brush_noise(wx, wz, command.seed, command.noise_frequency, command.noise_octaves)
	return 1 + command.noise_amplitude * n
}

// terrain_brush_noise is seeded, deterministic value noise in [-1, 1]. It is
// sampled on absolute world XZ, so a dab does not depend on iteration order.
terrain_brush_noise :: proc(
	x, z: f32,
	seed: u32,
	frequency: f32,
	octaves: u32,
) -> f32 {
	freq := frequency > 0 ? frequency : f32(1)
	oct := octaves == 0 ? u32(1) : octaves
	sum, norm: f32
	amp := f32(1)
	for o in 0 ..< oct {
		octave_seed := u32((u64(seed) + u64(o) * 1013) & 0xFFFFFFFF)
		sum += terrain_brush_value_noise(x * freq, z * freq, octave_seed) * amp
		norm += amp
		amp *= 0.5
		freq *= 2
	}
	if norm <= 0 do return 0
	return sum / norm
}

terrain_brush_value_noise :: proc(x, z: f32, seed: u32) -> f32 {
	x0 := i32(math.floor(x))
	z0 := i32(math.floor(z))
	fx := x - f32(x0)
	fz := z - f32(z0)
	sx := fx * fx * (3 - 2 * fx)
	sz := fz * fz * (3 - 2 * fz)

	n00 := terrain_brush_hash(x0, z0, seed)
	n10 := terrain_brush_hash(x0 + 1, z0, seed)
	n01 := terrain_brush_hash(x0, z0 + 1, seed)
	n11 := terrain_brush_hash(x0 + 1, z0 + 1, seed)
	a := mth.lerp(n00, n10, sx)
	b := mth.lerp(n01, n11, sx)
	return mth.lerp(a, b, sz)
}

terrain_brush_hash :: proc(ix, iz: i32, seed: u32) -> f32 {
	h := (u64(u32(ix)) * 374761393 + u64(u32(iz)) * 668265263 + u64(seed) * 2246822519) & 0xFFFFFFFF
	h = ((h ~ (h >> 13)) * 1274126177) & 0xFFFFFFFF
	h = (h ~ (h >> 16)) & 0xFFFFFFFF
	return f32(h & 0xFFFFFF) / f32(0xFFFFFF) * 2 - 1
}

// level_terrain_neighbour_average averages the eight neighbours of a sample. It
// reads `heights` (base + delta), so smoothing sees the deformed surface.
@(private)
level_terrain_neighbour_average :: proc(terrain: ^LEVEL_TERRAIN, x, z: int) -> f32 {
	stride := int(terrain.cells + 1)
	limit := int(terrain.cells)
	sum: f32 = 0
	n := 0
	for dz in -1 ..= 1 {
		for dx in -1 ..= 1 {
			if dx == 0 && dz == 0 do continue
			nx := x + dx
			nz := z + dz
			if nx < 0 || nz < 0 || nx > limit || nz > limit do continue
			sum += terrain.heights[nz * stride + nx]
			n += 1
		}
	}
	if n == 0 do return terrain.heights[z * stride + x]
	return sum / f32(n)
}

// level_terrain_rebuild_heights restores `heights` from `base + deltas` after a
// bulk write to either layer (load, undo).
@(private)
level_terrain_rebuild_heights :: proc(terrain: ^LEVEL_TERRAIN) {
	if terrain.heights == nil || terrain.base == nil || terrain.deltas == nil do return
	for i in 0 ..< len(terrain.heights) {
		terrain.heights[i] = terrain.base[i] + terrain.deltas[i]
	}
}

// level_terrain_deltas_from_heights recomputes the delta layer after `heights` is
// restored wholesale (undo/redo), keeping the base+delta invariant.
@(private)
level_terrain_deltas_from_heights :: proc(terrain: ^LEVEL_TERRAIN) {
	if terrain.heights == nil || terrain.base == nil || terrain.deltas == nil do return
	for i in 0 ..< len(terrain.deltas) {
		terrain.deltas[i] = terrain.heights[i] - terrain.base[i]
	}
}

@(private)
level_terrain_set_surface_rule :: proc(
	terrain: ^LEVEL_TERRAIN,
	layer: int,
	rule: Terrain_Surface_Rule,
) -> bool {
	if layer < 0 || layer >= LEVEL_SPLAT_CHANNELS do return false
	terrain.surface_rules[layer] = rule
	level_touch_authoring()
	return true
}

// === Delta checkpoint persistence ===

TERRAIN_DELTA_HEADER :: struct {
	magic:        [4]u8,
	version:      u32,
	cells:        u32,
	page_cells:   u32,
	page_count_x: u32,
	page_count_z: u32,
	sequence:     u64,
}

TERRAIN_DELTA_PAGE_HEAD :: struct {
	width:  u32,
	height: u32,
	offset: f32,
	scale:  f32,
}

terrain_delta_page_counts :: proc(cells: u32) -> (count_x, count_z: u32) {
	count := (cells + TERRAIN_DELTA_PAGE_CELLS) / TERRAIN_DELTA_PAGE_CELLS
	if count == 0 do count = 1
	return count, count
}

terrain_delta_page_extent :: proc(cells, page_index: u32) -> int {
	start := page_index * TERRAIN_DELTA_PAGE_CELLS
	if start > cells do return 0
	return int(min(TERRAIN_DELTA_PAGE_CELLS, cells + 1 - start))
}

// level_terrain_delta_save writes the deformation layer as quantized i16 pages
// plus the base sequence. It is a no-op for a terrain with no deformation.
@(private)
level_terrain_delta_save :: proc(terrain: ^LEVEL_TERRAIN, path: string) -> bool {
	if terrain.deltas == nil || len(path) == 0 do return false

	pcx, pcz := terrain_delta_page_counts(terrain.cells)
	header := TERRAIN_DELTA_HEADER {
		magic        = TERRAIN_DELTA_MAGIC,
		version      = TERRAIN_DELTA_VERSION,
		cells        = terrain.cells,
		page_cells   = TERRAIN_DELTA_PAGE_CELLS,
		page_count_x = pcx,
		page_count_z = pcz,
		sequence     = terrain.brush_sequence,
	}

	total := size_of(TERRAIN_DELTA_HEADER)
	for pz in 0 ..< pcz {
		for px in 0 ..< pcx {
			w := terrain_delta_page_extent(terrain.cells, px)
			h := terrain_delta_page_extent(terrain.cells, pz)
			total += size_of(TERRAIN_DELTA_PAGE_HEAD) + w * h * size_of(i16)
		}
	}

	buf := make([]u8, total, context.temp_allocator)
	runtime.mem_copy(raw_data(buf), &header, size_of(header))
	cursor := size_of(header)

	quantized: [int(TERRAIN_DELTA_PAGE_CELLS * TERRAIN_DELTA_PAGE_CELLS)]i16
	stride := int(terrain.cells + 1)
	for pz in 0 ..< pcz {
		for px in 0 ..< pcx {
			x0 := int(px * TERRAIN_DELTA_PAGE_CELLS)
			z0 := int(pz * TERRAIN_DELTA_PAGE_CELLS)
			w := terrain_delta_page_extent(terrain.cells, px)
			h := terrain_delta_page_extent(terrain.cells, pz)

			min_d, max_d := f32(0), f32(0)
			for z in 0 ..< h {
				for x in 0 ..< w {
					d := terrain.deltas[(z0 + z) * stride + x0 + x]
					if z == 0 && x == 0 {
						min_d, max_d = d, d
					} else {
						min_d = min(min_d, d)
						max_d = max(max_d, d)
					}
				}
			}
			offset := (min_d + max_d) * 0.5
			scale := (max_d - min_d) / (2 * 32767)
			if scale < 1e-8 do scale = 0

			for z in 0 ..< h {
				for x in 0 ..< w {
					d := terrain.deltas[(z0 + z) * stride + x0 + x]
					q: i32
					if scale > 0 do q = i32(math.floor((d - offset) / scale + 0.5))
					quantized[z * w + x] = i16(clamp(q, -32768, 32767))
				}
			}

			page := TERRAIN_DELTA_PAGE_HEAD {
				width  = u32(w),
				height = u32(h),
				offset = offset,
				scale  = scale,
			}
			runtime.mem_copy(raw_data(buf[cursor:]), &page, size_of(page))
			cursor += size_of(page)
			runtime.mem_copy(raw_data(buf[cursor:]), &quantized[0], w * h * size_of(i16))
			cursor += w * h * size_of(i16)
		}
	}

	return os.write_entire_file(path, buf) == nil
}

// level_terrain_delta_load restores the deformation layer. The caller must have a
// reserved grid of the same cell count; heights are rebuilt from base + deltas.
@(private)
level_terrain_delta_load :: proc(
	terrain: ^LEVEL_TERRAIN,
	path: string,
	allocator := context.allocator,
) -> bool {
	if terrain.deltas == nil do return false
	data, err := os.read_entire_file(path, allocator)
	if err != nil do return false
	defer delete(data, allocator)

	header_size := size_of(TERRAIN_DELTA_HEADER)
	if len(data) < header_size do return false
	header: TERRAIN_DELTA_HEADER
	runtime.mem_copy(&header, raw_data(data), header_size)
	if header.magic != TERRAIN_DELTA_MAGIC || header.version != TERRAIN_DELTA_VERSION do return false
	if header.cells != terrain.cells || header.page_cells != TERRAIN_DELTA_PAGE_CELLS do return false

	pcx, pcz := terrain_delta_page_counts(terrain.cells)
	if header.page_count_x != pcx || header.page_count_z != pcz do return false

	// A checkpoint is the full delta layer; start from zero so stale deltas from a
	// previous load do not leak into samples the file does not overwrite.
	for &d in terrain.deltas do d = 0

	cursor := header_size
	stride := int(terrain.cells + 1)
	quantized: [int(TERRAIN_DELTA_PAGE_CELLS * TERRAIN_DELTA_PAGE_CELLS)]i16
	for pz in 0 ..< pcz {
		for px in 0 ..< pcx {
			if cursor + size_of(TERRAIN_DELTA_PAGE_HEAD) > len(data) do return false
			page: TERRAIN_DELTA_PAGE_HEAD
			runtime.mem_copy(&page, raw_data(data[cursor:]), size_of(page))
			cursor += size_of(page)

			w, h := int(page.width), int(page.height)
			if w <= 0 || h <= 0 || w > int(TERRAIN_DELTA_PAGE_CELLS) || h > int(TERRAIN_DELTA_PAGE_CELLS) do return false
			n := w * h
			if cursor + n * size_of(i16) > len(data) do return false
			runtime.mem_copy(&quantized[0], raw_data(data[cursor:]), n * size_of(i16))
			cursor += n * size_of(i16)

			x0 := int(px * TERRAIN_DELTA_PAGE_CELLS)
			z0 := int(pz * TERRAIN_DELTA_PAGE_CELLS)
			for z in 0 ..< h {
				for x in 0 ..< w {
					sx := x0 + x
					sz := z0 + z
					if sx > int(terrain.cells) || sz > int(terrain.cells) do continue
					terrain.deltas[sz * stride + sx] = page.offset + f32(quantized[z * w + x]) * page.scale
				}
			}
		}
	}

	terrain.brush_sequence = header.sequence
	level_terrain_rebuild_heights(terrain)
	terrain.revision += 1
	level_touch_authoring()
	return true
}

// terrain_delta_sidecar_path puts the delta checkpoint beside the terrain source:
// `demo_heightmap.png` -> `demo_heightmap.delta`.
@(private)
terrain_delta_sidecar_path :: proc(
	source: string,
	allocator := context.allocator,
) -> (path: string, ok: bool) {
	if len(source) == 0 do return "", false
	stem := filepath.stem(source)
	if len(stem) == 0 do return "", false
	name := fmt.tprintf("%s.delta", stem)
	joined, err := filepath.join({filepath.dir(source), name}, allocator)
	if err != nil do return "", false
	return joined, true
}

@(private)
level_terrain_save_delta_sidecar :: proc(terrain: ^LEVEL_TERRAIN, allocator := context.allocator) -> bool {
	path, ok := terrain_delta_sidecar_path(terrain.source, allocator)
	if !ok do return false
	defer delete(path, allocator)
	return level_terrain_delta_save(terrain, path)
}

@(private)
level_terrain_load_delta_sidecar :: proc(terrain: ^LEVEL_TERRAIN, allocator := context.allocator) -> bool {
	path, ok := terrain_delta_sidecar_path(terrain.source, allocator)
	if !ok do return false
	defer delete(path, allocator)
	if !os.exists(path) do return false
	return level_terrain_delta_load(terrain, path, allocator)
}
