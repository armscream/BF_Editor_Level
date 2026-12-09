// The level document: the extension's cached view of the BF_MapDB document plus
// the terrain heightfield and brush layer the tool sections author. The document
// owns both layers through EXT.allocator and drops them when the identity changes.
package BF_Editor_Level

import "core:math"
import "core:mem"
import "core:strings"
import Core "../../Core"
import mth "../../Core/BF_Math"

@(private)
LEVEL_DOC :: struct {
	open:    bool,
	path:    string, // owned copy of the MapDB document path
	version: u64,    // bumped whenever the document opens, closes or moves

	terrain: LEVEL_TERRAIN,
	surface: LEVEL_SURFACE,
}

@(private)
LEVEL_DOC_VALUE: LEVEL_DOC

// LEVEL_AUTHORING_REVISION is the service-visible authoring revision. It moves
// on document identity changes and on the authoring mutations consumers sample.
@(private)
LEVEL_AUTHORING_REVISION: u64

// LEVEL_NEXT_OBJECT_ID is the persisted counter behind Level_Object_ID. It
// survives a .blevel round-trip so recreated objects do not reuse an id.
@(private)
LEVEL_NEXT_OBJECT_ID: u64

@(private)
level_touch_authoring :: proc() {
	LEVEL_AUTHORING_REVISION += 1
}

@(private)
level_id_next :: proc() -> Core.Level_Object_ID {
	LEVEL_NEXT_OBJECT_ID += 1
	return Core.Level_Object_ID(LEVEL_NEXT_OBJECT_ID)
}

// level_string_own replaces an owned string, cloning a non-empty value.
@(private)
level_string_own :: proc(target: ^string, value: string, allocator := context.allocator) {
	if len(target^) > 0 do delete(target^, allocator)
	target^ = ""
	if len(value) > 0 do target^ = strings.clone(value, allocator)
}

// level_doc_refresh reconciles the cache with the MapDB service. Only an
// open/close or a path change bumps the version and drops the authoring layers,
// which belonged to the previous document. Returns true when the identity changed.
@(private)
level_doc_refresh :: proc() -> bool {
	svc := EXT.mapdb
	open := svc != nil && svc.has_map != nil && svc.has_map()
	path := ""
	if open && svc.current_bmap_path != nil do path = svc.current_bmap_path()

	if open == LEVEL_DOC_VALUE.open && path == LEVEL_DOC_VALUE.path do return false

	level_doc_free_path()
	level_doc_reset_layers()
	LEVEL_DOC_VALUE.open = open
	level_string_own(&LEVEL_DOC_VALUE.path, path, EXT.allocator)
	LEVEL_DOC_VALUE.version += 1
	level_touch_authoring()
	return true
}

@(private)
level_doc_open :: proc() -> bool {
	return LEVEL_DOC_VALUE.open
}

@(private)
level_doc_version :: proc() -> u64 {
	return LEVEL_DOC_VALUE.version
}

@(private)
level_doc_free_path :: proc() {
	level_string_own(&LEVEL_DOC_VALUE.path, "", EXT.allocator)
}

@(private)
level_doc_reset_layers :: proc() {
	// The document identity changed: the old terrain node went with the old map,
	// so only free the layer (never remove an index from the new document).
	level_terrain_free(&LEVEL_DOC_VALUE.terrain, EXT.allocator)
	level_surface_clear(&LEVEL_DOC_VALUE.surface, EXT.allocator)
	LEVEL_NEXT_OBJECT_ID = 0
	// A generated material belongs to the old document's surface; the new one
	// starts on the prototype until the user applies a graph again.
	LEVEL_MATERIAL.applied = false
}

@(private)
level_doc_free :: proc() {
	level_doc_free_path()
	level_doc_reset_layers()
	LEVEL_DOC_VALUE = {}
}

// LEVEL_TERRAIN_PROTOTYPE_BASE is the look every fresh terrain gets before a
// .bmat overrides it: a light yellow with a 2 m world grid. The dedicated terrain
// surface pipeline shades both from these values.
LEVEL_TERRAIN_PROTOTYPE_BASE :: [4]f32{0.94, 0.90, 0.62, 1}
LEVEL_TERRAIN_PROTOTYPE_GRID_M :: f32(2.0)

// LEVEL_TERRAIN_METHOD names how the mesh is built from the heightfield. A method
// is offered in the panel only while `implemented` is true.
LEVEL_TERRAIN_METHOD :: enum u8 {
	Default,
	RTIN,
	Voxel,
}
LEVEL_TERRAIN_METHOD_COUNT :: 3

LEVEL_TERRAIN_METHOD_DESC :: struct {
	label:       string,
	method:      LEVEL_TERRAIN_METHOD,
	implemented: bool,
	description: string,
}

LEVEL_TERRAIN_METHODS := [LEVEL_TERRAIN_METHOD_COUNT]LEVEL_TERRAIN_METHOD_DESC {
	{
		label       = "Default (grid)",
		method      = .Default,
		implemented = true,
		description = "Regular vertices from the heightfield, auto-LOD at distance.",
	},
	{
		label       = "RTIN",
		method      = .RTIN,
		description = "Right-triangulated irregular network (planned).",
	},
	{
		label       = "Voxel",
		method      = .Voxel,
		description = "Voxel terrain (planned).",
	},
}

// LEVEL_TERRAIN_HEIGHT_CURVE selects how a heightmap sample is filtered and
// mapped into the 0..1 height range before `height_scale` is applied.
LEVEL_TERRAIN_HEIGHT_CURVE :: enum u8 {
	Linear, // bilinear texels, linear value
	Smooth, // bilinear texels, smoothstep value (softer plains)
	Cubic,  // bicubic (Catmull-Rom) texels, linear value
}

// LEVEL_TERRAIN is a square heightfield over [origin, origin + cells*cell_size]
// on XZ. `heights` holds (cells+1)^2 row-major samples of absolute world Y. A
// zero grid means no terrain.
@(private)
LEVEL_TERRAIN :: struct {
	cells:        u32,
	cell_size:    f32,
	// height_scale is the vertical range in metres that a heightmap value of 1.0
	// maps to, so white becomes height_scale metres above origin.y.
	height_scale: f32,
	origin:       [3]f32,
	heights:      []f32,
	// source is the heightmap or graph the grid came from, owned.
	source:       string,
	// material is the .bmat override, owned; empty means the prototype look.
	material:     string,
	// material_graph is the assigned terrain material-graph asset (the .bgraph the
	// material panel saves). Owned; empty means no graph is bound and the
	// prototype surface is used. A future drag-and-drop slot reassigns it.
	material_graph: string,
	base_color:   [4]f32,
	// method, auto_lod and lod_distance are the mesh-build settings; the default
	// method is a regular grid.
	method:       LEVEL_TERRAIN_METHOD,
	auto_lod:     bool,
	lod_distance: f32,
	// height_curve is how a heightmap sample maps to the 0..1 height range.
	height_curve: LEVEL_TERRAIN_HEIGHT_CURVE,
	// revision bumps on any surface or look change so the viewport mesh and
	// wireframe rebuild only when the heightfield actually moved.
	revision:     u64,
	// splat holds the four layer masks. It travels as a `.splat` sidecar beside
	// the heightmap/graph and is what the material graph's Splat Map node reads.
	splat:        LEVEL_SPLAT,
	// entity is the MapDB node that carries this terrain's world transform, so
	// the shared gizmo, undo and Inspector drive it exactly like any other
	// object. `has_entity` is false until a map is open (the layer still renders
	// and can be moved through the fallback path).
	entity:       u32,
	has_entity:   bool,
	// entity_offset is `origin - entity_position` at the last sync. The node's
	// transform is the grid *centre* (a natural gizmo pivot); the offset lets a
	// move be converted back into the grid origin incrementally, which stays
	// exact even after sculpting changes the centre height.
	entity_offset:   [3]f32,
	entity_position: [3]f32,
}

// level_terrain_reserve replaces the grid. Samples start flat at origin.y.
// Returns false for an empty grid.
@(private)
level_terrain_reserve :: proc(
	terrain: ^LEVEL_TERRAIN,
	cells: u32,
	cell_size: f32,
	height_scale: f32,
	origin: [3]f32,
	allocator := context.allocator,
) -> bool {
	level_terrain_clear(terrain, allocator)
	if cells == 0 || !(cell_size > 0) do return false

	samples := int(cells + 1) * int(cells + 1)
	terrain.heights = make([]f32, samples, allocator)
	for &h in terrain.heights do h = origin.y
	terrain.cells = cells
	terrain.cell_size = cell_size
	terrain.height_scale = height_scale
	terrain.origin = origin
	terrain.base_color = LEVEL_TERRAIN_PROTOTYPE_BASE
	terrain.method = .Default
	terrain.auto_lod = true
	terrain.lod_distance = 16
	terrain.height_curve = .Linear
	terrain.revision += 1
	level_touch_authoring()

	// A fresh terrain starts with layer 0 covering everything.
	splat_res := cells
	if splat_res < LEVEL_SPLAT_MIN_RES do splat_res = LEVEL_SPLAT_MIN_RES
	if splat_res > LEVEL_SPLAT_MAX_RES do splat_res = LEVEL_SPLAT_MAX_RES
	_ = level_splat_reserve(&terrain.splat, splat_res, splat_res, allocator)
	level_terrain_entity_ensure(terrain)
	return true
}

// level_terrain_entity_ensure creates the backing MapDB node when a map is open.
// The node is a plain `.Node` with a transform: it carries the terrain's world
// position so the shared gizmo/undo/Inspector can drive it like any other
// object. The heightfield mirrors the node's position (see entity_sync).
@(private)
level_terrain_entity_ensure :: proc(terrain: ^LEVEL_TERRAIN) {
	if terrain.has_entity || terrain.heights == nil do return
	if !Core.engine_mapdb_has_map() do return
	centre := level_terrain_center(terrain)
	res, index := Core.engine_mapdb_add_entity(Core.Map_DB_Entity_Desc {
		name          = "Terrain",
		has_transform = true,
		transform     = Core.Map_DB_Transform {
			position = centre,
			rotation = quaternion(x = 0, y = 0, z = 0, w = 1),
			scale    = {1, 1, 1},
		},
	})
	if res.error == .None {
		terrain.entity = index
		terrain.has_entity = true
		terrain.entity_position = centre
		terrain.entity_offset = terrain.origin - centre
	}
}

// level_terrain_entity_sync copies the backing node's world position onto the
// heightfield, so a move made through the ordinary entity gizmo, undo or the
// Inspector is reflected by the surface.
@(private)
level_terrain_entity_sync :: proc(terrain: ^LEVEL_TERRAIN) {
	if !terrain.has_entity do return
	info: Core.Map_DB_Entity_Info
	if Core.engine_mapdb_get_entity(terrain.entity, &info).error != .None {
		terrain.entity = 0
		terrain.has_entity = false
		return
	}
	position := info.has_world ? info.world_position : info.transform.position
	// A heightfield is a translation-only object. If a gizmo or the Inspector
	// left a rotation/scale on the node, clear it so the transform shown and the
	// surface rendered cannot disagree.
	if info.has_world {
		q := info.world_rotation
		s := info.world_scale
		rot_identity := abs(q.x) < 1e-4 && abs(q.y) < 1e-4 && abs(q.z) < 1e-4 && abs(q.w - 1) < 1e-4
		scale_unit := abs(s.x - 1) < 1e-4 && abs(s.y - 1) < 1e-4 && abs(s.z - 1) < 1e-4
		if !rot_identity || !scale_unit {
			_ = Core.engine_mapdb_set_entity_transform(terrain.entity, Core.Map_DB_Transform {
				position = position,
				rotation = quaternion(x = 0, y = 0, z = 0, w = 1),
				scale    = {1, 1, 1},
			})
		}
	}
	if position == terrain.entity_position do return
	// The node moved (gizmo, Inspector or undo): translate the grid by the same
	// delta, then refresh the origin/centre offset for the next move.
	target_origin := position + terrain.entity_offset
	level_terrain_translate_to(terrain, target_origin)
	terrain.entity_position = position
	terrain.entity_offset = terrain.origin - position
}

// level_terrain_translate_to moves the heightfield so its origin sits at
// `position`. Heights hold absolute world Y, so a vertical move shifts every
// sample; X/Z move through `origin`. A heightfield has no useful rotation or
// scale, so those components are ignored.
@(private)
level_terrain_translate_to :: proc(terrain: ^LEVEL_TERRAIN, position: [3]f32) {
	if terrain.heights == nil do return
	dy := position.y - terrain.origin.y
	moved := dy != 0 || position.x != terrain.origin.x || position.z != terrain.origin.z
	if !moved do return
	if dy != 0 {
		for &h in terrain.heights do h += dy
	}
	terrain.origin = position
	terrain.revision += 1
	level_touch_authoring()
}

// level_terrain_entity_release removes the backing MapDB node, if any. It runs
// before the grid is freed so the document never keeps a dangling "Terrain"
// entity. Tests (and the no-map path) leave `has_entity` false, so this never
// reaches the service.
@(private)
level_terrain_entity_release :: proc(terrain: ^LEVEL_TERRAIN) {
	if terrain.has_entity {
		_ = Core.engine_mapdb_remove_entity(terrain.entity)
	}
	terrain.entity = 0
	terrain.has_entity = false
}

// level_terrain_free drops the layer's owned memory without touching the
// document. It is the document-identity reset path: the old map is gone, so
// removing its node by index could hit an unrelated entity in the new map.
@(private)
level_terrain_free :: proc(terrain: ^LEVEL_TERRAIN, allocator := context.allocator) {
	if terrain.heights != nil do delete(terrain.heights, allocator)
	if len(terrain.source) > 0 do delete(terrain.source, allocator)
	if len(terrain.material) > 0 do delete(terrain.material, allocator)
	if len(terrain.material_graph) > 0 do delete(terrain.material_graph, allocator)
	level_splat_clear(&terrain.splat, allocator)
	terrain^ = {}
}

// level_terrain_clear drops the layer and removes its backing node from the
// current document. Use it when regenerating a terrain inside the same map.
@(private)
level_terrain_clear :: proc(terrain: ^LEVEL_TERRAIN, allocator := context.allocator) {
	level_terrain_entity_release(terrain)
	level_terrain_free(terrain, allocator)
	level_touch_authoring()
}

// level_terrain_set_source records the heightmap or graph the grid came from.
@(private)
level_terrain_set_source :: proc(
	terrain: ^LEVEL_TERRAIN,
	path: string,
	allocator := context.allocator,
) {
	level_string_own(&terrain.source, path, allocator)
	level_touch_authoring()
}

// level_terrain_set_material_graph binds the terrain to a material-graph asset.
// Saving that graph then re-applies it automatically; an empty path unbinds it.
@(private)
level_terrain_set_material_graph :: proc(
	terrain: ^LEVEL_TERRAIN,
	path: string,
	allocator := context.allocator,
) {
	level_string_own(&terrain.material_graph, path, allocator)
	level_touch_authoring()
}

// level_terrain_set_material records a .bmat override; its base colour becomes
// the surface colour. An empty path restores the prototype yellow.
@(private)
level_terrain_set_material :: proc(
	terrain: ^LEVEL_TERRAIN,
	path: string,
	base_color: [4]f32,
	allocator := context.allocator,
) {
	level_string_own(&terrain.material, path, allocator)
	terrain.base_color = LEVEL_TERRAIN_PROTOTYPE_BASE
	if len(path) > 0 do terrain.base_color = base_color
	terrain.revision += 1
	level_touch_authoring()
}

@(private)
level_terrain_set_method :: proc(
	terrain: ^LEVEL_TERRAIN,
	method: LEVEL_TERRAIN_METHOD,
	auto_lod: bool,
	lod_distance: f32,
) {
	terrain.method = method
	terrain.auto_lod = auto_lod
	terrain.lod_distance = max(lod_distance, 0)
	level_touch_authoring()
}

@(private)
level_terrain_set_height_curve :: proc(
	terrain: ^LEVEL_TERRAIN,
	curve: LEVEL_TERRAIN_HEIGHT_CURVE,
) {
	terrain.height_curve = curve
	terrain.revision += 1
	level_touch_authoring()
}

@(private)
level_terrain_method_implemented :: proc(method: LEVEL_TERRAIN_METHOD) -> bool {
	for desc in LEVEL_TERRAIN_METHODS {
		if desc.method == method do return desc.implemented
	}
	return false
}

@(private)
level_terrain_set :: proc(terrain: ^LEVEL_TERRAIN, x, z: u32, height: f32) -> bool {
	if terrain.cells == 0 || terrain.heights == nil do return false
	if x > terrain.cells || z > terrain.cells do return false
	stride := terrain.cells + 1
	terrain.heights[int(z) * int(stride) + int(x)] = height
	terrain.revision += 1
	level_touch_authoring()
	return true
}

// level_terrain_height_at bilinearly samples the surface at world XZ. `ok` is
// false outside the grid or when no terrain exists.
@(private)
level_terrain_height_at :: proc(
	terrain: ^LEVEL_TERRAIN,
	x, z: f32,
) -> (height: f32, ok: bool) {
	if terrain.cells == 0 || terrain.heights == nil do return 0, false

	fx := (x - terrain.origin.x) / terrain.cell_size
	fz := (z - terrain.origin.z) / terrain.cell_size
	limit := f32(terrain.cells)
	if fx < 0 || fz < 0 || fx > limit || fz > limit do return 0, false

	x0 := u32(fx)
	z0 := u32(fz)
	x1 := min(x0 + 1, terrain.cells)
	z1 := min(z0 + 1, terrain.cells)
	tx := fx - f32(x0)
	tz := fz - f32(z0)

	stride := int(terrain.cells + 1)
	base := int(z0) * stride
	top := int(z1) * stride
	h00 := terrain.heights[base + int(x0)]
	h10 := terrain.heights[base + int(x1)]
	h01 := terrain.heights[top + int(x0)]
	h11 := terrain.heights[top + int(x1)]

	return mth.bilinear(h00, h10, h01, h11, tx, tz), true
}

// level_terrain_fill resamples row-major `pixels` (`channels` samples per pixel
// at `depth` bits) into the already-reserved grid. It reads the first channel, so
// grey and RGB(A) images both work. Returns false for an unsupported image shape.
@(private)
level_terrain_fill :: proc(
	terrain: ^LEVEL_TERRAIN,
	pixels: []u8,
	width, height_px, channels, depth: int,
	curve: LEVEL_TERRAIN_HEIGHT_CURVE = .Linear,
) -> bool {
	if terrain.cells == 0 || terrain.heights == nil do return false
	if width <= 0 || height_px <= 0 || channels < 1 do return false
	if depth != 8 && depth != 16 do return false

	bytes_per := depth / 8
	pixel_stride := channels * bytes_per
	sides := int(terrain.cells)
	for z in 0 ..= sides {
		vz := f32(z) / f32(sides)
		for x in 0 ..= sides {
			vx := f32(x) / f32(sides)
			value := level_image_sample(
				pixels, width, height_px, pixel_stride, bytes_per, vx, vz, curve,
			)
			value = level_height_curve_value(curve, value)
			level_terrain_set(
				terrain, u32(x), u32(z), terrain.origin.y + value * terrain.height_scale,
			)
		}
	}
	return true
}

// level_height_curve_value remaps a normalized heightmap sample. Linear and
// Cubic keep the value; Smooth biases it toward the middle (softer plains) with
// a smoothstep.
@(private)
level_height_curve_value :: proc(
	curve: LEVEL_TERRAIN_HEIGHT_CURVE,
	value: f32,
) -> f32 {
	v := clamp(value, 0, 1)
	#partial switch curve {
	case .Smooth:
		return v * v * (3 - 2 * v)
	}
	return v
}

@(private)
level_image_sample :: proc(
	pixels: []u8,
	width, height: int,
	pixel_stride, bytes_per: int,
	vx, vz: f32,
	curve: LEVEL_TERRAIN_HEIGHT_CURVE,
) -> f32 {
	fx := clamp(vx, 0, 1) * f32(width - 1)
	fz := clamp(vz, 0, 1) * f32(height - 1)
	if curve == .Cubic {
		return level_image_sample_cubic(
			pixels, width, height, pixel_stride, bytes_per, fx, fz,
		)
	}
	return level_image_sample_bilinear(
		pixels, width, height, pixel_stride, bytes_per, fx, fz,
	)
}

@(private)
level_image_sample_bilinear :: proc(
	pixels: []u8,
	width, height: int,
	pixel_stride, bytes_per: int,
	fx, fz: f32,
) -> f32 {
	x0 := clamp(int(math.floor(fx)), 0, width - 1)
	z0 := clamp(int(math.floor(fz)), 0, height - 1)
	x1 := min(x0 + 1, width - 1)
	z1 := min(z0 + 1, height - 1)
	tx := clamp(fx - f32(x0), 0, 1)
	tz := clamp(fz - f32(z0), 0, 1)

	v00 := level_image_value(pixels, (z0 * width + x0) * pixel_stride, bytes_per)
	v10 := level_image_value(pixels, (z0 * width + x1) * pixel_stride, bytes_per)
	v01 := level_image_value(pixels, (z1 * width + x0) * pixel_stride, bytes_per)
	v11 := level_image_value(pixels, (z1 * width + x1) * pixel_stride, bytes_per)

	a := v00 + (v10 - v00) * tx
	b := v01 + (v11 - v01) * tx
	return a + (b - a) * tz
}

// level_cubic_weight returns the four Catmull-Rom weights for a fraction in
// [0,1), with samples at -1, 0, 1, 2 around the base tap.
@(private)
level_cubic_weight :: proc(t: f32) -> [4]f32 {
	t2 := t * t
	t3 := t2 * t
	return [4]f32{
		-0.5 * t3 + t2 - 0.5 * t,
		1.5 * t3 - 2.5 * t2 + 1.0,
		-1.5 * t3 + 2.0 * t2 + 0.5 * t,
		0.5 * t3 - 0.5 * t2,
	}
}

@(private)
level_image_sample_cubic :: proc(
	pixels: []u8,
	width, height: int,
	pixel_stride, bytes_per: int,
	fx, fz: f32,
) -> f32 {
	x0 := int(math.floor(fx))
	z0 := int(math.floor(fz))
	wx := level_cubic_weight(fx - f32(x0))
	wz := level_cubic_weight(fz - f32(z0))

	sum: f32
	for j in 0 ..< 4 {
		zj := clamp(z0 + j - 1, 0, height - 1)
		row: f32
		for i in 0 ..< 4 {
			xi := clamp(x0 + i - 1, 0, width - 1)
			v := level_image_value(pixels, (zj * width + xi) * pixel_stride, bytes_per)
			row += v * wx[i]
		}
		sum += row * wz[j]
	}
	return clamp(sum, 0, 1)
}

// level_image_value reads the first channel of one sample as 0..1. 16-bit samples
// are little-endian in the decoded buffer (the engine is Windows-only).
@(private)
level_image_value :: proc(pixels: []u8, index, bytes_per: int) -> f32 {
	if bytes_per == 2 {
		if index + 1 >= len(pixels) do return 0
		sample := u16(pixels[index]) | u16(pixels[index + 1]) << 8
		return f32(sample) / 65535.0
	}
	if index >= len(pixels) do return 0
	return f32(pixels[index]) / 255.0
}

// LEVEL_SCULPT_TOOL is the brush operation one dab applies.
@(private)
LEVEL_SCULPT_TOOL :: enum u8 {
	Raise,
	Lower,
	Smooth,
	Flatten,
}

LEVEL_SCULPT_TOOL_COUNT :: 4

// level_terrain_sculpt applies one circular dab centred at a world XZ point.
// `radius` is metres; `falloff` blends the edge between linear (0) and smooth (1).
// Raise/Lower treat `strength` as a height delta in metres, Smooth/Flatten as a
// 0..1 blend toward the neighbourhood average / the centre height. Returns the
// number of samples it changed.
@(private)
level_terrain_sculpt :: proc(
	terrain: ^LEVEL_TERRAIN,
	center: [3]f32,
	radius: f32,
	strength: f32,
	falloff: f32,
	tool: LEVEL_SCULPT_TOOL,
) -> int {
	if terrain.cells == 0 || terrain.heights == nil do return 0
	if !(radius > 0) || !(strength > 0) do return 0

	limit := f32(terrain.cells)
	fx0 := (center.x - radius - terrain.origin.x) / terrain.cell_size
	fx1 := (center.x + radius - terrain.origin.x) / terrain.cell_size
	fz0 := (center.z - radius - terrain.origin.z) / terrain.cell_size
	fz1 := (center.z + radius - terrain.origin.z) / terrain.cell_size
	if fx1 < 0 || fz1 < 0 || fx0 > limit || fz0 > limit do return 0

	x0 := int(clamp(math.floor(fx0), 0, limit))
	x1 := int(clamp(math.ceil(fx1), 0, limit))
	z0 := int(clamp(math.floor(fz0), 0, limit))
	z1 := int(clamp(math.ceil(fz1), 0, limit))

	target: f32
	if tool == .Flatten {
		t, ok := level_terrain_height_at(terrain, center.x, center.z)
		if !ok do return 0
		target = t
	}

	inv_radius := 1 / radius
	edge := clamp(falloff, 0, 1)
	blend := clamp(strength, 0, 1)
	stride := int(terrain.cells + 1)
	changed := 0
	for z in z0 ..= z1 {
		wz := terrain.origin.z + f32(z) * terrain.cell_size
		for x in x0 ..= x1 {
			wx := terrain.origin.x + f32(x) * terrain.cell_size
			dx := wx - center.x
			dz := wz - center.z
			d := math.sqrt(dx * dx + dz * dz) * inv_radius
			if d >= 1 do continue

			w := 1 - d
			w = mth.lerp(w, w * w * (3 - 2 * w), edge)
			index := z * stride + x
			switch tool {
			case .Raise:
				terrain.heights[index] += strength * w
			case .Lower:
				terrain.heights[index] -= strength * w
			case .Smooth:
				avg := level_terrain_neighbour_average(terrain, x, z)
				terrain.heights[index] = mth.lerp(terrain.heights[index], avg, blend * w)
			case .Flatten:
				terrain.heights[index] = mth.lerp(terrain.heights[index], target, blend * w)
			}
			changed += 1
		}
	}
	if changed > 0 do terrain.revision += 1
	if changed > 0 do level_touch_authoring()
	return changed
}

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

// level_terrain_raycast steps a world-space ray along the heightfield and
// bisects the first crossing. The direction need not be normalized.
@(private)
level_terrain_raycast :: proc(
	terrain: ^LEVEL_TERRAIN,
	origin, direction: [3]f32,
	max_distance: f32,
	out_point: ^[3]f32,
) -> bool {
	if terrain.cells == 0 || terrain.heights == nil do return false

	length := math.sqrt(direction.x * direction.x + direction.y * direction.y + direction.z * direction.z)
	if !(length > 1e-6) do return false
	dir := [3]f32{direction.x / length, direction.y / length, direction.z / length}
	step := max(terrain.cell_size * 0.5, 0.25)

	have_prev := false
	prev_t: f32 = 0
	prev_diff: f32 = 0
	t: f32 = 0
	for t <= max_distance {
		p := origin + dir * t
		h, ok := level_terrain_height_at(terrain, p.x, p.z)
		if ok {
			diff := p.y - h
			if have_prev && prev_diff > 0 && diff <= 0 {
				a := prev_t
				b := t
				for _ in 0 ..< 12 {
					mid := (a + b) * 0.5
					mp := origin + dir * mid
					mh, mok := level_terrain_height_at(terrain, mp.x, mp.z)
					if !mok do break
					if mp.y - mh > 0 {
						a = mid
					} else {
						b = mid
					}
				}
				out_point^ = origin + dir * ((a + b) * 0.5)
				return true
			}
			prev_diff = diff
		}
		have_prev = ok
		prev_t = t
		t += step
	}
	return false
}

// LEVEL_PLANE is one half-space of a convex brush: dot(normal, p) <= distance
// is inside.
@(private)
LEVEL_PLANE :: struct {
	normal:   [3]f32,
	distance: f32,
}

// LEVEL_BRUSH_KIND picks how the brush is built. Primitives derive their
// half-spaces from size/param; Convex carries its own clipped plane set.
@(private)
LEVEL_BRUSH_KIND :: enum u8 {
	Box,
	Cylinder,
	Stairs,
	Convex,
}

// LEVEL_BRUSH is a convex level-prototyping volume. `size` is the box extent,
// cylinder radius/height, or stair run/rise; `param` is the cylinder sides or
// stair step count. Convex brushes own `planes` and an optional material key.
@(private)
LEVEL_BRUSH :: struct {
	id:       Core.Level_Object_ID,
	kind:     LEVEL_BRUSH_KIND,
	position: [3]f32,
	rotation: quaternion128,
	size:     [3]f32,
	param:    u32,
	texture:  string,        // owned; empty means the default material
	planes:   []LEVEL_PLANE, // owned; Convex only
}

@(private)
LEVEL_SURFACE :: struct {
	brushes: [dynamic]LEVEL_BRUSH,
}

@(private)
level_surface_init :: proc(surface: ^LEVEL_SURFACE, allocator: mem.Allocator) {
	if surface.brushes == nil {
		surface.brushes = make([dynamic]LEVEL_BRUSH, allocator)
	}
}

@(private)
level_brush_free :: proc(brush: ^LEVEL_BRUSH, allocator := context.allocator) {
	if brush.planes != nil do delete(brush.planes, allocator)
	if len(brush.texture) > 0 do delete(brush.texture, allocator)
}

@(private)
level_brush_add_primitive :: proc(
	surface: ^LEVEL_SURFACE,
	kind: LEVEL_BRUSH_KIND,
	position: [3]f32,
	rotation: quaternion128,
	size: [3]f32,
	param: u32,
	allocator := context.allocator,
) -> int {
	level_surface_init(surface, allocator)
	append(&surface.brushes, LEVEL_BRUSH {
		id = level_id_next(),
		kind = kind,
		position = position,
		rotation = rotation,
		size = size,
		param = param,
	})
	level_touch_authoring()
	return len(surface.brushes) - 1
}

// level_brush_add_convex appends a convex brush, cloning `planes` and `texture`.
@(private)
level_brush_add_convex :: proc(
	surface: ^LEVEL_SURFACE,
	position: [3]f32,
	rotation: quaternion128,
	planes: []LEVEL_PLANE,
	texture: string,
	allocator := context.allocator,
) -> int {
	level_surface_init(surface, allocator)

	own_planes: []LEVEL_PLANE
	if len(planes) > 0 {
		own_planes = make([]LEVEL_PLANE, len(planes), allocator)
		copy(own_planes, planes)
	}
	own_texture := ""
	if len(texture) > 0 do own_texture = strings.clone(texture, allocator)

	append(&surface.brushes, LEVEL_BRUSH {
		id = level_id_next(),
		kind = .Convex,
		position = position,
		rotation = rotation,
		texture = own_texture,
		planes = own_planes,
	})
	level_touch_authoring()
	return len(surface.brushes) - 1
}

@(private)
level_brush_remove :: proc(
	surface: ^LEVEL_SURFACE,
	index: int,
	allocator := context.allocator,
) -> bool {
	if index < 0 || index >= len(surface.brushes) do return false
	level_brush_free(&surface.brushes[index], allocator)
	ordered_remove(&surface.brushes, index)
	level_touch_authoring()
	return true
}

@(private)
level_surface_clear :: proc(surface: ^LEVEL_SURFACE, allocator := context.allocator) {
	for &brush in surface.brushes do level_brush_free(&brush, allocator)
	if surface.brushes != nil do delete(surface.brushes)
	surface.brushes = nil
	level_touch_authoring()
}

// LEVEL_BRUSH_TYPE is one entry of the geometry type menu. The Geometry section
// builds its combo from this list and adds by index.
@(private)
LEVEL_BRUSH_TYPE :: struct {
	label: string,
	kind:  LEVEL_BRUSH_KIND,
	size:  [3]f32,
	param: u32,
}

@(private)
LEVEL_BRUSH_TYPE_COUNT :: 3

@(private)
LEVEL_BRUSH_TYPES := [LEVEL_BRUSH_TYPE_COUNT]LEVEL_BRUSH_TYPE {
	{label = "Box", kind = .Box, size = {2, 2, 2}},
	{label = "Cylinder", kind = .Cylinder, size = {1, 2, 1}, param = 16},
	{label = "Stairs", kind = .Stairs, size = {2, 1, 2}, param = 8},
}
