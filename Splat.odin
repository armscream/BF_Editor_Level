// The terrain splat map: a greyscale layer-id texture over the terrain
// footprint. Each texel stores one layer id (0..255). Layer 0 is reserved as the
// base (no splat); material layers start at 1 and are created by Add Layer. The
// map is editor-only authoring data and travels in the `.blevel` sidecar, never
// in the runtime `.bmap`.
package BF_Editor_Level

import "core:fmt"
import "core:math"
import mth "../../Core/BF_Math"

// LEVEL_SPLAT_CHANNELS is the legacy surface-rule / service weight count; the
// layer-id map itself uses LEVEL_SPLAT_MAX_LAYERS distinct ids.
LEVEL_SPLAT_CHANNELS :: 4
LEVEL_SPLAT_MAX_LAYERS :: 256
LEVEL_SPLAT_BASE_LAYER :: u8(0)
LEVEL_SPLAT_NAME_CAP :: 48
LEVEL_SPLAT_MIN_RES :: u32(16)
LEVEL_SPLAT_MAX_RES :: u32(4096)

LEVEL_SPLAT_Layer_Name :: struct {
	buf: [LEVEL_SPLAT_NAME_CAP]u8,
	len: u8,
}

LEVEL_SPLAT :: struct {
	width:       u32,
	height:      u32,
	// layer_count is the number of slots, including the reserved base layer 0.
	// Paintable layer ids are 1..layer_count-1.
	layer_count: u32,
	// texels is width * height greyscale layer ids, row-major, owned.
	texels:      []u8,
	// names holds one editable display name per layer slot, indexed by layer id.
	names:       [LEVEL_SPLAT_MAX_LAYERS]LEVEL_SPLAT_Layer_Name,
	// revision bumps whenever the layer ids or layer count change so the renderer
	// upload and undo paths can invalidate cached copies.
	revision:    u64,
}

// level_splat_target_res returns the splat resolution for a terrain: four texels
// per terrain cell across the span, clamped to the map limits.
@(private)
level_splat_target_res :: proc(cells: u32, cell_size: f32) -> u32 {
	if cells == 0 || !(cell_size > 0) do return LEVEL_SPLAT_MIN_RES
	span := f32(cells) * cell_size
	texel_size := cell_size * 0.25
	res := u32(math.round(span / texel_size))
	if res < LEVEL_SPLAT_MIN_RES do res = LEVEL_SPLAT_MIN_RES
	if res > LEVEL_SPLAT_MAX_RES do res = LEVEL_SPLAT_MAX_RES
	return res
}

// level_splat_resample changes the map resolution with nearest-neighbour copying
// so existing layer placement and ids survive a resolution upgrade.
@(private)
level_splat_resample :: proc(
	splat: ^LEVEL_SPLAT,
	width, height: u32,
	allocator := context.allocator,
) -> bool {
	if splat == nil || splat.texels == nil || splat.width == 0 || splat.height == 0 do return false
	if width == 0 || height == 0 do return false
	if width > LEVEL_SPLAT_MAX_RES || height > LEVEL_SPLAT_MAX_RES do return false
	if splat.width == width && splat.height == height do return true

	old_w := int(splat.width)
	old_h := int(splat.height)
	new_w := int(width)
	new_h := int(height)
	texels := make([]u8, new_w * new_h, allocator)
	for y in 0 ..< new_h {
		sy := min(int(u64(y) * u64(old_h) / u64(new_h)), old_h - 1)
		for x in 0 ..< new_w {
			sx := min(int(u64(x) * u64(old_w) / u64(new_w)), old_w - 1)
			texels[y * new_w + x] = splat.texels[sy * old_w + sx]
		}
	}
	delete(splat.texels, allocator)
	splat.texels = texels
	splat.width = width
	splat.height = height
	level_splat_touch(splat)
	return true
}

// level_splat_reserve replaces the map with a fresh base-covered map. Layer 0 is
// reserved as the base (no splat), so no material layer covers anything until it
// is painted. The caller clamps the resolution; loading validates it.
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
	level_splat_set_default_name(splat, 0)
	return level_splat_fill(splat, LEVEL_SPLAT_BASE_LAYER)
}

// level_splat_copy deep-copies a splat map, including texels and layer names.
@(private)
level_splat_copy :: proc(splat: ^LEVEL_SPLAT, allocator := context.allocator) -> LEVEL_SPLAT {
	if splat == nil do return {}
	dst := splat^
	dst.texels = nil
	if len(splat.texels) > 0 {
		dst.texels = make([]u8, len(splat.texels), allocator)
		copy(dst.texels, splat.texels)
	}
	return dst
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
level_splat_set_default_name :: proc(splat: ^LEVEL_SPLAT, layer: u32) {
	if splat == nil || layer >= LEVEL_SPLAT_MAX_LAYERS do return
	name := &splat.names[layer]
	if layer == 0 {
		text := "Base"
		for i in 0 ..< len(text) do name.buf[i] = text[i]
		name.len = u8(len(text))
		return
	}
	text := fmt.bprintf(name.buf[:], "Layer %d", layer)
	name.len = u8(len(text))
}

@(private)
level_splat_init_default_names :: proc(splat: ^LEVEL_SPLAT, from, to: u32) {
	start := from
	if start >= LEVEL_SPLAT_MAX_LAYERS do return
	limit := to
	if limit > LEVEL_SPLAT_MAX_LAYERS do limit = LEVEL_SPLAT_MAX_LAYERS
	for i in start ..< limit do level_splat_set_default_name(splat, i)
}

@(private)
level_splat_layer_name :: proc(splat: ^LEVEL_SPLAT, layer: u32) -> string {
	if splat == nil || layer >= LEVEL_SPLAT_MAX_LAYERS do return ""
	entry := &splat.names[layer]
	n := int(entry.len)
	if n > LEVEL_SPLAT_NAME_CAP do n = LEVEL_SPLAT_NAME_CAP
	return string(entry.buf[:n])
}

@(private)
level_splat_set_layer_name :: proc(splat: ^LEVEL_SPLAT, layer: u32, name: string) -> bool {
	if splat == nil || layer >= LEVEL_SPLAT_MAX_LAYERS do return false
	entry := &splat.names[layer]
	n := min(len(name), LEVEL_SPLAT_NAME_CAP)
	for i in 0 ..< n do entry.buf[i] = name[i]
	entry.len = u8(n)
	level_splat_touch(splat)
	return true
}

@(private)
level_splat_layer_pin_name :: proc(splat: ^LEVEL_SPLAT, layer: u32) -> string {
	name := level_splat_layer_name(splat, layer)
	if len(name) > 0 do return name
	return fmt.tprintf("Layer %d", layer)
}

// level_splat_pin_labels returns one unique graph output label per material
// layer (1..count). Duplicate layer names get a numeric suffix so each layer
// keeps its own pin.
@(private)
level_splat_pin_labels :: proc(splat: ^LEVEL_SPLAT, count: int) -> []string {
	if count <= 0 do return nil
	labels := make([]string, count, context.temp_allocator)
	for i in 0 ..< count {
		base := level_splat_layer_pin_name(splat, u32(i + 1))
		label := base
		suffix := 2
		for {
			collision := false
			for j in 0 ..< i {
				if labels[j] == label {
					collision = true
					break
				}
			}
			if !collision do break
			label = fmt.tprintf("%s (%d)", base, suffix)
			suffix += 1
		}
		labels[i] = label
	}
	return labels
}

@(private)
level_splat_ensure_layer :: proc(splat: ^LEVEL_SPLAT, layer: u8) {
	if layer == LEVEL_SPLAT_BASE_LAYER do return
	needed := u32(layer) + 1
	if needed > LEVEL_SPLAT_MAX_LAYERS do needed = LEVEL_SPLAT_MAX_LAYERS
	if splat.layer_count < needed {
		old := splat.layer_count
		splat.layer_count = needed
		level_splat_init_default_names(splat, old, needed)
	}
}

// level_splat_add_layer assigns the next free material layer value and returns
// its id. Value 0 stays reserved for the base (no splat).
@(private)
level_splat_add_layer :: proc(splat: ^LEVEL_SPLAT) -> (layer: u8, ok: bool) {
	if splat.texels == nil do return 0, false
	if splat.layer_count >= LEVEL_SPLAT_MAX_LAYERS do return 0, false
	layer = u8(splat.layer_count)
	splat.layer_count += 1
	level_splat_set_default_name(splat, u32(layer))
	level_splat_touch(splat)
	return layer, true
}

// level_splat_delete_layer removes a material layer, clearing its painted texels
// back to the base and renumbering later layers down to keep ids contiguous.
@(private)
level_splat_delete_layer :: proc(splat: ^LEVEL_SPLAT, layer: u8) -> bool {
	if splat == nil || splat.texels == nil do return false
	if layer == LEVEL_SPLAT_BASE_LAYER || u32(layer) >= splat.layer_count do return false
	for &texel in splat.texels {
		if texel == layer do texel = LEVEL_SPLAT_BASE_LAYER
		else if texel > layer do texel -= 1
	}
	for i in u32(layer) ..< splat.layer_count - 1 {
		splat.names[i] = splat.names[i + 1]
	}
	splat.layer_count -= 1
	splat.names[splat.layer_count] = {}
	level_splat_touch(splat)
	return true
}

// level_splat_clear_layer resets one material layer's coverage to the base layer.
@(private)
level_splat_clear_layer :: proc(splat: ^LEVEL_SPLAT, layer: u8) -> bool {
	if splat == nil || splat.texels == nil do return false
	if layer == LEVEL_SPLAT_BASE_LAYER || u32(layer) >= splat.layer_count do return false
	changed := false
	for &texel in splat.texels {
		if texel == layer {
			texel = LEVEL_SPLAT_BASE_LAYER
			changed = true
		}
	}
	if changed do level_splat_touch(splat)
	return changed
}

// level_splat_fill makes one layer cover every texel. Filling the base layer
// clears all splat coverage.
@(private)
level_splat_fill :: proc(splat: ^LEVEL_SPLAT, layer: u8) -> bool {
	if splat.texels == nil do return false
	for &texel in splat.texels do texel = layer
	level_splat_ensure_layer(splat, layer)
	level_splat_touch(splat)
	return true
}

// level_splat_set_resolution changes the map resolution, reserving a fresh base
// layer when no map exists and resampling otherwise.
@(private)
level_splat_set_resolution :: proc(
	splat: ^LEVEL_SPLAT,
	width, height: u32,
	allocator := context.allocator,
) -> bool {
	if width == 0 || height == 0 do return false
	if width > LEVEL_SPLAT_MAX_RES || height > LEVEL_SPLAT_MAX_RES do return false
	if splat.texels == nil {
		return level_splat_reserve(splat, width, height, allocator)
	}
	return level_splat_resample(splat, width, height, allocator)
}

// level_splat_invert_layer swaps the selected layer with the reserved base
// layer, leaving other material layers untouched.
@(private)
level_splat_invert_layer :: proc(splat: ^LEVEL_SPLAT, layer: u8) -> bool {
	if splat == nil || splat.texels == nil do return false
	if layer == LEVEL_SPLAT_BASE_LAYER || u32(layer) >= splat.layer_count do return false
	changed := false
	for &texel in splat.texels {
		if texel == layer {
			texel = LEVEL_SPLAT_BASE_LAYER
			changed = true
		} else if texel == LEVEL_SPLAT_BASE_LAYER {
			texel = layer
			changed = true
		}
	}
	if changed do level_splat_touch(splat)
	return changed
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

// level_splat_falloff turns normalized distance into a brush weight. Falloff 0
// fades smoothly from the centre; falloff 1 keeps a full-strength core over 85%
// of the radius and drops over the last 15%. Falls to zero at d = 1.
@(private)
level_splat_falloff :: proc(d, falloff: f32) -> f32 {
	if d >= 1 do return 0
	core := clamp(falloff, 0, 1) * 0.85
	if d <= core do return 1
	t := (d - core) / max(1 - core, 1e-4)
	w := t * t * (3 - 2 * t)
	return 1 - w
}

// 4x4 ordered dither, used to turn continuous brush weight into soft coverage
// in the single-value layer-id map. Each value is in (0, 1).
@(private)
LEVEL_SPLAT_BAYER4 := [16]f32 {
	0.03125, 0.53125, 0.15625, 0.65625,
	0.78125, 0.28125, 0.90625, 0.40625,
	0.21875, 0.71875, 0.09375, 0.59375,
	0.96875, 0.46875, 0.84375, 0.34375,
}

// level_splat_paint applies one brush dab to `layer` at UV (u, v). `radius_uv`
// is the brush radius as a fraction of the terrain span; `amount` is 0..1 and
// scales coverage across the falloff footprint.
@(private)
level_splat_paint :: proc(
	splat: ^LEVEL_SPLAT,
	u, v, radius_uv, amount, falloff: f32,
	layer: u8,
) -> bool {
	if splat.texels == nil || splat.width == 0 || splat.height == 0 do return false
	if !(radius_uv > 0) || !(amount > 0) do return false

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

	strength := clamp(amount, 0, 1)
	changed := false
	for y in y0 ..= y1 {
		for x in x0 ..= x1 {
			dx := (f32(x) + 0.5 - cx) / rx
			dy := (f32(y) + 0.5 - cy) / ry
			d := math.sqrt(dx * dx + dy * dy)
			if d >= 1 do continue
			coverage := level_splat_falloff(d, falloff) * strength
			if coverage <= LEVEL_SPLAT_BAYER4[(y & 3) * 4 + (x & 3)] do continue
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
