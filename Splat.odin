// The terrain splat map: an RGBA8 mask texture over the terrain footprint, one
// channel per material layer. The channels are normalised to sum to 1 at every
// texel, so a layer mask is directly usable as a blend weight. The map travels
// as a `.splat` sidecar next to the heightmap or graph it was generated from.
// Painting moves coverage toward the selected layer and renormalises, so painting
// one layer takes it from the others instead of adding a fifth mask.
package BF_Editor_Level

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:os"
import "core:path/filepath"
import mth "../../Core/BF_Math"

LEVEL_SPLAT_CHANNELS :: 4
LEVEL_SPLAT_MIN_RES :: u32(16)
LEVEL_SPLAT_MAX_RES :: u32(512)

LEVEL_SPLAT_MAGIC :: [4]u8{'B', 'S', 'P', 'L'}
LEVEL_SPLAT_VERSION :: u32(1)

LEVEL_SPLAT :: struct {
	width:  u32,
	height: u32,
	// texels is width * height * LEVEL_SPLAT_CHANNELS bytes, row-major, owned.
	texels: []u8,
}

LEVEL_SPLAT_HEADER :: struct {
	magic:    [4]u8,
	version:  u32,
	width:    u32,
	height:   u32,
	channels: u32,
}

// level_splat_reserve replaces the map with a fresh one whose layer 0 covers the
// whole terrain. The caller clamps the resolution; loading validates the header.
@(private)
level_splat_reserve :: proc(
	splat: ^LEVEL_SPLAT,
	width, height: u32,
	allocator := context.allocator,
) -> bool {
	level_splat_clear(splat, allocator)
	if width == 0 || height == 0 do return false
	if width > LEVEL_SPLAT_MAX_RES || height > LEVEL_SPLAT_MAX_RES do return false
	splat.texels = make([]u8, int(width) * int(height) * LEVEL_SPLAT_CHANNELS, allocator)
	splat.width = width
	splat.height = height
	return level_splat_fill(splat, 0)
}

@(private)
level_splat_clear :: proc(splat: ^LEVEL_SPLAT, allocator := context.allocator) {
	if splat.texels != nil do delete(splat.texels, allocator)
	splat^ = {}
}

// level_splat_fill makes one layer cover every texel.
@(private)
level_splat_fill :: proc(splat: ^LEVEL_SPLAT, layer: u8) -> bool {
	if splat.texels == nil do return false
	if int(layer) >= LEVEL_SPLAT_CHANNELS do return false
	for i := 0; i < len(splat.texels); i += LEVEL_SPLAT_CHANNELS {
		for k in 0 ..< LEVEL_SPLAT_CHANNELS {
			splat.texels[i + k] = k == int(layer) ? 255 : 0
		}
	}
	level_touch_authoring()
	return true
}

// level_splat_sample returns the four normalised layer weights at (u, v) with
// bilinear filtering. Out-of-range coordinates clamp to the edge.
@(private)
level_splat_sample :: proc(splat: ^LEVEL_SPLAT, u, v: f32) -> [LEVEL_SPLAT_CHANNELS]f32 {
	if splat.texels == nil || splat.width == 0 || splat.height == 0 do return {}

	w := int(splat.width)
	h := int(splat.height)
	x := clamp(u, 0, 1) * f32(w) - 0.5
	y := clamp(v, 0, 1) * f32(h) - 0.5
	x0 := int(math.floor(x))
	y0 := int(math.floor(y))
	fx := x - f32(x0)
	fy := y - f32(y0)
	x1 := clamp(x0 + 1, 0, w - 1)
	y1 := clamp(y0 + 1, 0, h - 1)
	x0 = clamp(x0, 0, w - 1)
	y0 = clamp(y0, 0, h - 1)

	out: [LEVEL_SPLAT_CHANNELS]f32
	for k in 0 ..< LEVEL_SPLAT_CHANNELS {
		a := f32(splat.texels[(y0 * w + x0) * LEVEL_SPLAT_CHANNELS + k]) / 255
		b := f32(splat.texels[(y0 * w + x1) * LEVEL_SPLAT_CHANNELS + k]) / 255
		c := f32(splat.texels[(y1 * w + x0) * LEVEL_SPLAT_CHANNELS + k]) / 255
		d := f32(splat.texels[(y1 * w + x1) * LEVEL_SPLAT_CHANNELS + k]) / 255
		out[k] = mth.bilinear(a, b, c, d, fx, fy)
	}
	return out
}

// level_splat_falloff turns normalised distance into a brush weight. `falloff`
// pulls the weight toward the centre (0 = soft, 1 = hard core).
@(private)
level_splat_falloff :: proc(d, falloff: f32) -> f32 {
	if d >= 1 do return 0
	w := 1 - d
	w = w * w * (3 - 2 * w)
	return f32(math.pow(f64(w), f64(1 + clamp(falloff, 0, 1) * 3)))
}

// level_splat_paint applies one brush dab to `layer` at UV (u, v). `radius_uv`
// is the brush radius as a fraction of the terrain span; `amount` is 0..1.
@(private)
level_splat_paint :: proc(
	splat: ^LEVEL_SPLAT,
	u, v, radius_uv, amount, falloff: f32,
	layer: u8,
) -> bool {
	if splat.texels == nil || splat.width == 0 || splat.height == 0 do return false
	if int(layer) >= LEVEL_SPLAT_CHANNELS || !(radius_uv > 0) || amount == 0 do return false

	w := int(splat.width)
	h := int(splat.height)
	cx := clamp(u, 0, 1) * f32(w)
	cy := clamp(v, 0, 1) * f32(h)
	rx := max(radius_uv * f32(w), 0.5)
	ry := max(radius_uv * f32(h), 0.5)

	x0 := max(int(math.floor(cx - rx)), 0)
	x1 := min(int(math.ceil(cx + rx)), w - 1)
	y0 := max(int(math.floor(cy - ry)), 0)
	y1 := min(int(math.ceil(cy + ry)), h - 1)
	if x0 > x1 || y0 > y1 do return false

	li := int(layer)
	changed := false
	for y in y0 ..= y1 {
		for x in x0 ..= x1 {
			dx := (f32(x) + 0.5 - cx) / rx
			dy := (f32(y) + 0.5 - cy) / ry
			d := math.sqrt(dx * dx + dy * dy)
			if d >= 1 do continue
			weight := level_splat_falloff(d, falloff)
			if weight <= 0 do continue

			base := (y * w + x) * LEVEL_SPLAT_CHANNELS
			c: [LEVEL_SPLAT_CHANNELS]f32
			for k in 0 ..< LEVEL_SPLAT_CHANNELS do c[k] = f32(splat.texels[base + k])
			c[li] = clamp(c[li] + weight * amount * 255, 0, 255)

			sum := c[0] + c[1] + c[2] + c[3]
			if sum <= 0 {
				c[li] = 255
				sum = 255
			}
			scale := 255 / sum
			for k in 0 ..< LEVEL_SPLAT_CHANNELS {
				splat.texels[base + k] = u8(clamp(c[k] * scale, 0, 255))
			}
			changed = true
		}
	}
	if changed do level_touch_authoring()
	return changed
}

// level_splat_sidecar_path puts the map beside the terrain source:
// `demo_heightmap.png` -> `demo_heightmap.splat`, `terrain.bgraph` ->
// `terrain.splat`.
@(private)
level_splat_sidecar_path :: proc(
	source: string,
	allocator := context.allocator,
) -> (path: string, ok: bool) {
	if len(source) == 0 do return "", false
	stem := filepath.stem(source)
	if len(stem) == 0 do return "", false
	name := fmt.tprintf("%s.splat", stem)
	joined, err := filepath.join({filepath.dir(source), name}, allocator)
	if err != nil do return "", false
	return joined, true
}

@(private)
level_splat_save :: proc(splat: ^LEVEL_SPLAT, path: string) -> bool {
	if splat.texels == nil || len(path) == 0 do return false

	header := LEVEL_SPLAT_HEADER {
		magic    = LEVEL_SPLAT_MAGIC,
		version  = LEVEL_SPLAT_VERSION,
		width    = splat.width,
		height   = splat.height,
		channels = LEVEL_SPLAT_CHANNELS,
	}
	header_size := size_of(LEVEL_SPLAT_HEADER)
	buf := make([]u8, header_size + len(splat.texels), context.temp_allocator)
	defer delete(buf, context.temp_allocator)
	runtime.mem_copy(raw_data(buf), &header, header_size)
	runtime.mem_copy(raw_data(buf[header_size:]), raw_data(splat.texels), len(splat.texels))
	if err := os.write_entire_file(path, buf); err != nil do return false
	return true
}

@(private)
level_splat_load :: proc(
	splat: ^LEVEL_SPLAT,
	path: string,
	allocator := context.allocator,
) -> bool {
	data, err := os.read_entire_file(path, allocator)
	if err != nil do return false
	defer delete(data, allocator)

	header_size := size_of(LEVEL_SPLAT_HEADER)
	if len(data) < header_size do return false
	header: LEVEL_SPLAT_HEADER
	runtime.mem_copy(&header, raw_data(data), header_size)
	if header.magic != LEVEL_SPLAT_MAGIC || header.version != LEVEL_SPLAT_VERSION ||
	   header.channels != LEVEL_SPLAT_CHANNELS {
		return false
	}
	if header.width == 0 || header.height == 0 ||
	   header.width > LEVEL_SPLAT_MAX_RES || header.height > LEVEL_SPLAT_MAX_RES {
		return false
	}

	need := int(header.width) * int(header.height) * LEVEL_SPLAT_CHANNELS
	if len(data) < header_size + need do return false
	if !level_splat_reserve(splat, header.width, header.height, allocator) do return false
	runtime.mem_copy(raw_data(splat.texels), raw_data(data[header_size:]), need)
	return true
}

// level_splat_load_sidecar replaces the terrain's map with the sidecar beside
// its source, if one exists.
@(private)
level_splat_load_sidecar :: proc(terrain: ^LEVEL_TERRAIN, allocator := context.allocator) -> bool {
	path, ok := level_splat_sidecar_path(terrain.source, allocator)
	if !ok do return false
	defer delete(path, allocator)
	if !os.exists(path) do return false
	return level_splat_load(&terrain.splat, path, allocator)
}

// level_splat_save_sidecar writes the map beside the terrain source. It is a
// no-op for a terrain with no source (a hand-built or unsourced layer).
@(private)
level_splat_save_sidecar :: proc(terrain: ^LEVEL_TERRAIN, allocator := context.allocator) -> bool {
	path, ok := level_splat_sidecar_path(terrain.source, allocator)
	if !ok do return false
	defer delete(path, allocator)
	return level_splat_save(&terrain.splat, path)
}
