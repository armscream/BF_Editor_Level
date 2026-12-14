// The terrain splat map: a greyscale layer-id texture over the terrain
// footprint. Each texel stores one layer id (0..255), and a layer is created by
// assigning the next free value. The map is editor-only authoring data and
// travels in the `.blevel` sidecar, never in the runtime `.bmap`.
package BF_Editor_Level

import "core:math"
import mth "../../Core/BF_Math"

// LEVEL_SPLAT_CHANNELS is the legacy surface-rule / service weight count; the
// layer-id map itself uses LEVEL_SPLAT_MAX_LAYERS distinct ids.
LEVEL_SPLAT_CHANNELS :: 4
LEVEL_SPLAT_MAX_LAYERS :: 256
LEVEL_SPLAT_MIN_RES :: u32(16)
LEVEL_SPLAT_MAX_RES :: u32(512)

LEVEL_SPLAT :: struct {
	width:       u32,
	height:      u32,
	// layer_count is the number of assigned layers. Layer ids are 0..layer_count-1.
	layer_count: u32,
	// texels is width * height greyscale layer ids, row-major, owned.
	texels:      []u8,
	// revision bumps whenever the layer ids or layer count change so the renderer
	// upload and undo paths can invalidate cached copies.
	revision:    u64,
}

// level_splat_reserve replaces the map with a fresh one whose layer 0 covers the
// whole terrain. The caller clamps the resolution; loading validates it.
@(private)
level_splat_reserve :: proc(
	splat: ^LEVEL_SPLAT,
	width, height: u32,
	allocator := context.allocator,
) -> bool {
	level_splat_clear(splat, allocator)
	if width == 0 || height == 0 do return false
	if width > LEVEL_SPLAT_MAX_RES || height > LEVEL_SPLAT_MAX_RES do return false
	splat.texels = make([]u8, int(width) * int(height), allocator)
	splat.width = width
	splat.height = height
	splat.layer_count = 1
	return level_splat_fill(splat, 0)
}

@(private)
level_splat_clear :: proc(splat: ^LEVEL_SPLAT, allocator := context.allocator) {
	if splat.texels != nil do delete(splat.texels, allocator)
	splat^ = {}
}

@(private)
level_splat_touch :: proc(splat: ^LEVEL_SPLAT) {
	splat.revision += 1
	level_touch_authoring()
}

@(private)
level_splat_ensure_layer :: proc(splat: ^LEVEL_SPLAT, layer: u8) {
	needed := u32(layer) + 1
	if splat.layer_count < needed do splat.layer_count = needed
	if splat.layer_count > LEVEL_SPLAT_MAX_LAYERS do splat.layer_count = LEVEL_SPLAT_MAX_LAYERS
}

// level_splat_add_layer assigns the next free layer value and returns its id.
@(private)
level_splat_add_layer :: proc(splat: ^LEVEL_SPLAT) -> (layer: u8, ok: bool) {
	if splat.texels == nil do return 0, false
	if splat.layer_count >= LEVEL_SPLAT_MAX_LAYERS do return 0, false
	layer = u8(splat.layer_count)
	splat.layer_count += 1
	level_splat_touch(splat)
	return layer, true
}

// level_splat_fill makes one layer cover every texel.
@(private)
level_splat_fill :: proc(splat: ^LEVEL_SPLAT, layer: u8) -> bool {
	if splat.texels == nil do return false
	for &texel in splat.texels do texel = layer
	level_splat_ensure_layer(splat, layer)
	level_splat_touch(splat)
	return true
}

// level_splat_layer_at returns the layer id at (u, v) using nearest filtering.
// Out-of-range coordinates clamp to the edge.
@(private)
level_splat_layer_at :: proc(splat: ^LEVEL_SPLAT, u, v: f32) -> u8 {
	if splat.texels == nil || splat.width == 0 || splat.height == 0 do return 0
	w := int(splat.width)
	h := int(splat.height)
	x := clamp(int(math.floor(clamp(u, 0, 1) * f32(w))), 0, w - 1)
	y := clamp(int(math.floor(clamp(v, 0, 1) * f32(h))), 0, h - 1)
	return splat.texels[y * w + x]
}

// level_splat_sample returns the normalized weights for layers 0..3 at (u, v),
// kept for the level service ABI. The map stores one layer id per texel, so a
// texel contributes full weight to its own layer id and zero to the others.
@(private)
level_splat_sample :: proc(splat: ^LEVEL_SPLAT, u, v: f32) -> [LEVEL_SPLAT_CHANNELS]f32 {
	out: [LEVEL_SPLAT_CHANNELS]f32
	id := level_splat_layer_at(splat, u, v)
	for k in 0 ..< LEVEL_SPLAT_CHANNELS {
		if u32(id) == u32(k) do out[k] = 1
	}
	return out
}

@(private)
level_splat_sample_layer :: proc(splat: ^LEVEL_SPLAT, u, v: f32, layer: u8) -> f32 {
	return level_splat_layer_at(splat, u, v) == layer ? 1 : 0
}

// level_splat_falloff turns normalized distance into a brush weight. `falloff`
// pulls the weight toward the centre (0 = soft, 1 = hard core).
@(private)
level_splat_falloff :: proc(d, falloff: f32) -> f32 {
	if d >= 1 do return 0
	w := 1 - d
	w = w * w * (3 - 2 * w)
	return f32(math.pow(f64(w), f64(1 + clamp(falloff, 0, 1) * 3)))
}

// level_splat_paint applies one brush dab to `layer` at UV (u, v). `radius_uv`
// is the brush radius as a fraction of the terrain span; `amount` is 0..1 and
// controls how much of the falloff footprint reaches the threshold.
@(private)
level_splat_paint :: proc(
	splat: ^LEVEL_SPLAT,
	u, v, radius_uv, amount, falloff: f32,
	layer: u8,
) -> bool {
	if splat.texels == nil || splat.width == 0 || splat.height == 0 do return false
	if !(radius_uv > 0) || amount == 0 do return false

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

	threshold := 1 - clamp(amount, 0, 1)
	changed := false
	for y in y0 ..= y1 {
		for x in x0 ..= x1 {
			dx := (f32(x) + 0.5 - cx) / rx
			dy := (f32(y) + 0.5 - cy) / ry
			d := math.sqrt(dx * dx + dy * dy)
			if d >= 1 do continue
			weight := level_splat_falloff(d, falloff)
			if weight <= threshold do continue
			if splat.texels[y * w + x] == layer do continue
			splat.texels[y * w + x] = layer
			changed = true
		}
	}
	if changed {
		level_splat_ensure_layer(splat, layer)
		level_splat_touch(splat)
	}
	return changed
}
