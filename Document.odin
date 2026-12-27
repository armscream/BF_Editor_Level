// The level document: the extension's cached view of the BF_MapDB document plus
// the terrain heightfield and brush layer the tool sections author. The document
// owns both layers through EXT.allocator and drops them when the identity changes.
package BF_Editor_Level

import "core:fmt"
import "core:math"
import "core:mem"
import "core:os"
import "core:strings"
import Core "../../Core"
import CoreEditor "../../Core/Editor"
import mth "../../Core/BF_Math"

@(private)
LEVEL_DOC :: struct {
	open:    bool,
	path:    string, // owned copy of the MapDB document path
	version: u64,    // bumped whenever the document opens, closes or moves

	// terrain is the active region; other_terrains holds the rest. Region 0 is
	// always the active one, so existing single-region code paths are unchanged.
	terrain:        LEVEL_TERRAIN,
	other_terrains: [dynamic]LEVEL_TERRAIN,
	surface:         LEVEL_SURFACE,
	splines:         [dynamic]LEVEL_SPLINE,
	spline_branches: [dynamic]LEVEL_SPLINE_BRANCH,
	generators:      [dynamic]LEVEL_PCG_GENERATOR,
	prefabs:        [dynamic]LEVEL_PREFAB_INSTANCE,
	sockets:        [dynamic]LEVEL_SOCKET,
	layers:         [dynamic]LEVEL_LAYER,
	decals:         [dynamic]Terrain_Decal_Desc,
	// post is the level's per-level post-processing/effects override, mirroring
	// the .bmap POST section. has_post is false when the level uses project
	// defaults.
	post:           Core.Level_Post_Settings,
	has_post:       bool,
	// atmosphere / volumetric_fog / climate mirror the .bmap ATMOSPHERE,
	// VOLUMETRIC_FOG and CLIMATE sections. has_* is false when the map uses
	// engine defaults.
	atmosphere:          Core.Atmosphere_Settings,
	has_atmosphere:      bool,
	volumetric_fog:      Core.Volumetric_Fog_Settings,
	has_volumetric_fog:  bool,
	climate:             Core.Climate_Settings,
	has_climate:         bool,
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
level_id_next :: proc() -> CoreEditor.Level_Object_ID {
	LEVEL_NEXT_OBJECT_ID += 1
	return CoreEditor.Level_Object_ID(LEVEL_NEXT_OBJECT_ID)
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

	// Any document can arrive without an explicit Open (the boot map, a play
	// child, an API load). Restore the sidecar here so terrain is never a
	// side-effect of one specific menu action.
	if open && len(path) > 0 {
		if !level_file_load_for_bmap(path, EXT.allocator) {
			level_log("authoring: could not load the terrain sidecar\n")
		}
	}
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
	// A background tiled build belongs to the old document; discard it before the
	// layers it would install into are gone.
	level_terrain_generation_discard()
	level_undo_drop_all()
	if LEVEL.sculpt_undo_before != nil {
		delete(LEVEL.sculpt_undo_before, EXT.allocator)
		LEVEL.sculpt_undo_before = nil
	}
	LEVEL.sculpt_undo_region_id = 0
	LEVEL.sculpt_stroking = false
	if LEVEL.splat_undo_before != nil {
		delete(LEVEL.splat_undo_before, EXT.allocator)
		LEVEL.splat_undo_before = nil
	}
	LEVEL.splat_undo_region_id = 0
	LEVEL.splat_stroking = false
	level_brush_handle_release()
	level_brush_edit_release()
	level_layer_edit_release()
	// The document identity changed: the old terrain node went with the old map,
	// so only free the layer (never remove an index from the new document).
	level_terrain_free(&LEVEL_DOC_VALUE.terrain, EXT.allocator)
	for &region in LEVEL_DOC_VALUE.other_terrains {
		level_terrain_free(&region, EXT.allocator)
	}
	delete(LEVEL_DOC_VALUE.other_terrains)
	LEVEL_DOC_VALUE.other_terrains = nil
	// Deleted layers belong to the old document's undo history.
	level_terrain_tombstone_clear()
	level_surface_clear(&LEVEL_DOC_VALUE.surface, EXT.allocator)
	level_brush_selection_clear()
	level_brush_viewport_release()
	level_brush_gizmo_release()
	level_spline_selection_clear()
	level_spline_gizmo_release()
	level_spline_edit_release()
	level_spline_clear(&LEVEL_DOC_VALUE.splines, EXT.allocator)
	level_spline_branches_clear(&LEVEL_DOC_VALUE.spline_branches)
	level_pcg_state_reset_document()
	level_pcg_generators_clear(&LEVEL_DOC_VALUE.generators, EXT.allocator)
	level_prefab_edit_release()
	level_prefab_gizmo_release()
	level_prefab_selection_clear()
	level_prefab_instances_clear(&LEVEL_DOC_VALUE.prefabs, EXT.allocator)
	level_socket_selection_clear()
	level_socket_gizmo_release()
	level_socket_preview_clear()
	level_socket_clear(&LEVEL_DOC_VALUE.sockets, EXT.allocator)
	level_layer_selection_clear()
	level_layers_clear(&LEVEL_DOC_VALUE.layers, EXT.allocator)
	level_decals_free()
	LEVEL_NEXT_OBJECT_ID = 0
	LEVEL_DOC_VALUE.post = {}
	LEVEL_DOC_VALUE.has_post = false
	LEVEL_DOC_VALUE.atmosphere = {}
	LEVEL_DOC_VALUE.has_atmosphere = false
	LEVEL_DOC_VALUE.volumetric_fog = {}
	LEVEL_DOC_VALUE.has_volumetric_fog = false
	LEVEL_DOC_VALUE.climate = {}
	LEVEL_DOC_VALUE.has_climate = false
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
	// heights is the rendered/collided surface, always `base + deltas`. Existing
	// readers (mesh build, raycast, camera) index it directly, so it is kept in
	// sync by every write to `base` or `deltas`.
	heights:      []f32,
	// source_tiled marks a region whose height source is the .bmap's paged
	// TERRAIN_TILES section: cells/cell_size/origin describe the world but
	// `heights` is nil. The renderer pages the source; authoring tools that need
	// a full field (sculpt/raycast/collider) are disabled for this region.
	source_tiled: bool,
	// base is the undeformed height baked from the source heightmap/graph.
	// deltas is the deterministic brush deformation layer. Deformation never
	// rewrites topology, only these samples, so `heights = base + deltas`.
	base:         []f32,
	deltas:       []f32,
	// surface_rules gate how much a brush may deform each splat layer. Layer k
	// uses `softness = 0` for rigid rock and `softness = 1` for loose soil.
	surface_rules: [LEVEL_SPLAT_CHANNELS]Terrain_Surface_Rule,
	// brush_sequence is the last sequence number applied, so a replayed brush
	// command is idempotent. It only advances when a dab actually changed data.
	brush_sequence: u64,
	// source is the heightmap or graph the grid came from, owned.
	source:       string,
	// tiles_tmp is the owned scratch file backing a generated tiled region's
	// packed payload. Empty for materialized regions and for tiled regions loaded
	// from a .bmap (MapDB streams those from the map file itself).
	tiles_tmp:    string,
	// material is the .bmat override, owned; empty means the prototype look.
	material:     string,
	// material_graph is the assigned terrain material-graph asset (the .bgraph the
	// material panel saves). Owned; empty means no graph is bound and the
	// prototype surface is used. A future drag-and-drop slot reassigns it.
	material_graph: string,
	base_color:   [4]f32,
	// auto_lod and lod_distance are the mesh-build settings for the CDLOD grid.
	auto_lod:     bool,
	lod_distance: f32,
	// height_curve is how a heightmap sample maps to the 0..1 height range.
	height_curve: LEVEL_TERRAIN_HEIGHT_CURVE,
	// revision bumps on any surface or look change so the viewport mesh and
	// wireframe rebuild only when the heightfield actually moved.
	revision:     u64,
	// region_id is a stable identity across active-region swaps (the active
	// region is always slot 0, so indices reorder). 0 for a legacy single region.
	region_id:    u64,
	// name is the authored display name for this region, owned. Empty falls back
	// to "Region <id>".
	name:         string,
	// splat holds the greyscale layer-id map. It travels in the `.blevel`
	// authoring sidecar and is what the material graph's Splat Map node reads.
	splat:        LEVEL_SPLAT,
	// splat_layer_asset is the owned `.slayer` asset that names this map's layer
	// slots. Empty until the level is saved or the asset is bound explicitly.
	splat_layer_asset: string,
	// entity is the MapDB node that carries this terrain's world transform, so
	// the shared gizmo, undo and Inspector drive it exactly like any other
	// object. `has_entity` is false until a map is open (the layer still renders
	// and can be moved through the fallback path).
	entity:       u32,
	has_entity:   bool,
	// deleted is set when the backing node disappeared through the editor's
	// generic entity delete path. The layer is dropped on this step instead of
	// having level_terrain_entity_ensure recreate the node and resurrect it.
	deleted:      bool,
	// entity_offset is `origin - entity_position` at the last sync. The node's
	// transform is the grid *centre* (a natural gizmo pivot); the offset lets a
	// move be converted back into the grid origin incrementally, which stays
	// exact even after sculpting changes the centre height.
	entity_offset:   [3]f32,
	entity_position: [3]f32,
	// Physics height-field collider. `collider_handle` is invalid until the first
	// publish; `collider_revision` is the terrain revision it was built from, so a
	// dab rebuilds it once rather than every frame. The layout fields let a move or
	// resize force a recreate instead of an in-place rebuild.
	collider_handle:    Core.Physics_Heightfield_Handle,
	collider_revision:  u64,
	collider_cells:     u32,
	collider_cell_size: f32,
	collider_origin:    [3]f32,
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
	previous_revision := terrain.revision
	level_terrain_clear(terrain, allocator)
	if cells == 0 || !(cell_size > 0) do return false

	samples := int(cells + 1) * int(cells + 1)
	terrain.heights = make([]f32, samples, allocator)
	terrain.base = make([]f32, samples, allocator)
	terrain.deltas = make([]f32, samples, allocator)
	for &h in terrain.heights do h = origin.y
	for &h in terrain.base do h = origin.y
	for &d in terrain.deltas do d = 0
	terrain.cells = cells
	terrain.cell_size = cell_size
	terrain.height_scale = height_scale
	terrain.origin = origin
	terrain.base_color = LEVEL_TERRAIN_PROTOTYPE_BASE
	terrain.auto_lod = true
	terrain.lod_distance = 16
	terrain.height_curve = .Linear
	terrain.brush_sequence = 0
	for &rule in terrain.surface_rules do rule = TERRAIN_SURFACE_RULE_DEFAULT
	terrain.revision = previous_revision + 1
	level_touch_authoring()

	// A fresh terrain starts on the reserved base layer (no splat).
	splat_res := level_splat_target_res(cells, cell_size)
	_ = level_splat_reserve(&terrain.splat, splat_res, splat_res, allocator)
	if level_splat_layers_ensure_default_path(terrain, allocator) {
		level_splat_apply_slayer_path(terrain, "", allocator)
	}
	level_terrain_entity_ensure(terrain)
	return true
}

// level_terrain_entity_ensure creates (or adopts) the backing MapDB node when a
// map is open. The node is a plain `.Node` with a transform: it carries the
// terrain's world position so the shared gizmo/undo/Inspector can drive it like
// any other object. A loaded `.bmap` already has that node, so it is adopted by
// name rather than duplicated.
@(private)
level_terrain_entity_ensure :: proc(terrain: ^LEVEL_TERRAIN) {
	if terrain.has_entity || terrain.deleted do return
	// A tiled source has no `heights` but is still a selectable world object.
	if terrain.heights == nil && !terrain.source_tiled do return
	if !Core.engine_mapdb_has_map() do return
	if index, found := level_terrain_entity_find_unclaimed(); found {
		terrain.entity = index
		terrain.has_entity = true
		_ = level_terrain_entity_bind(terrain)
		return
	}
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
		_ = level_terrain_entity_bind(terrain)
	}
}

// level_terrain_entity_find_unclaimed returns an existing map "Terrain" node
// that no authored region owns. A sidecar-less .bmap still carries the node, so
// adopting it avoids a duplicate row and lets the Inspector move the loaded
// heightfield.
@(private)
level_terrain_entity_find_unclaimed :: proc() -> (u32, bool) {
	count := Core.engine_mapdb_roots(nil, 0)
	if count == 0 do return 0, false
	roots := make([]u32, int(count), context.temp_allocator)
	n := Core.engine_mapdb_roots(raw_data(roots), u32(len(roots)))
	if n > u32(len(roots)) do n = u32(len(roots))
	for root in roots[:n] {
		info: Core.Map_DB_Entity_Info
		if Core.engine_mapdb_get_entity(root, &info).error != .None do continue
		if info.has_render_model do continue
		if info.name_length != 7 || string(info.name[:info.name_length]) != "Terrain" do continue
		if level_terrain_entity_claimed(root) do continue
		return root, true
	}
	return 0, false
}

// level_terrain_entity_visible reports the backing MapDB node's Visible flag.
// Terrain renders through its own renderer path, so it must be checked here
// instead of relying on scene extraction to skip hidden entities. A region with
// no backing node (no map open) is always visible.
@(private)
level_terrain_entity_visible :: proc(terrain: ^LEVEL_TERRAIN) -> bool {
	if terrain == nil || !terrain.has_entity do return true
	info: Core.Map_DB_Entity_Info
	if !level_layer_mapdb_get_entity(terrain.entity, &info) do return true
	return .Visible in info.flags
}

@(private)
level_terrain_entity_claimed :: proc(entity: u32) -> bool {
	if LEVEL_DOC_VALUE.terrain.has_entity && LEVEL_DOC_VALUE.terrain.entity == entity do return true
	for &region in LEVEL_DOC_VALUE.other_terrains {
		if region.has_entity && region.entity == entity do return true
	}
	return false
}

// level_terrain_entity_bind initialises the incremental move bookkeeping from
// the node and the authored grid origin. The grid origin is authoritative after
// a sidecar load (the node's transform is only its gizmo handle), so the node is
// re-placed at the grid centre. This is why a reload never teleports the terrain:
// the first gizmo move is applied as a delta against the saved origin.
@(private)
level_terrain_entity_bind :: proc(terrain: ^LEVEL_TERRAIN) -> bool {
	if !terrain.has_entity do return false
	info: Core.Map_DB_Entity_Info
	if Core.engine_mapdb_get_entity(terrain.entity, &info).error != .None {
		terrain.entity = 0
		terrain.has_entity = false
		return false
	}
	centre := level_terrain_center(terrain)
	position := info.has_world ? info.world_position : info.transform.position
	if position != centre {
		_ = Core.engine_mapdb_set_entity_transform(terrain.entity, Core.Map_DB_Transform {
			position = centre,
			rotation = quaternion(x = 0, y = 0, z = 0, w = 1),
			scale    = {1, 1, 1},
		})
	}
	terrain.entity_position = centre
	terrain.entity_offset = terrain.origin - centre
	return true
}

// level_terrain_entity_sync copies the backing node's world position onto the
// heightfield, so a move made through the ordinary entity gizmo, undo or the
// Inspector is reflected by the surface.
@(private)
level_terrain_entity_sync :: proc(terrain: ^LEVEL_TERRAIN) {
	if !terrain.has_entity do return
	info: Core.Map_DB_Entity_Info
	if Core.engine_mapdb_get_entity(terrain.entity, &info).error != .None {
		// The backing node was removed through the editor's generic delete path
		// (Delete key or hierarchy context menu). Keep the entity index and mark
		// the layer so level_terrain_apply_deletions moves it to a tombstone; the
		// editor's undo re-adds the node with the same index, which restores it.
		terrain.has_entity = false
		terrain.deleted = true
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

// LEVEL_TERRAIN_TOMBSTONE keeps a deleted layer alive so the editor's undo,
// which re-adds the backing MapDB node with the same entity index, can restore
// the heightfield. `entity` is the key; the terrain owns its slices until the
// tombstone is restored, dropped or evicted.
@(private)
LEVEL_TERRAIN_TOMBSTONE :: struct {
	entity:  u32,
	terrain: LEVEL_TERRAIN,
}

// Cap retained tombstones so a long editing session cannot hold unbounded
// heightfield memory. The oldest is evicted first; a single oversized layer is
// still kept so the most recent delete stays undoable.
@(private)
LEVEL_TOMBSTONE_BUDGET_BYTES :: 256 * 1024 * 1024

@(private)
LEVEL_TERRAIN_TOMBSTONES: [dynamic]LEVEL_TERRAIN_TOMBSTONE

@(private)
level_terrain_tombstone_bytes :: proc(terrain: ^LEVEL_TERRAIN) -> int {
	return (len(terrain.heights) + len(terrain.base) + len(terrain.deltas)) * size_of(f32) +
		len(terrain.splat.texels)
}

// level_terrain_tombstone_clear frees every retained layer. It runs when the
// document identity changes, because the old map's undo history is gone too.
@(private)
level_terrain_tombstone_clear :: proc() {
	for &tombstone in LEVEL_TERRAIN_TOMBSTONES {
		level_terrain_free(&tombstone.terrain, EXT.allocator)
	}
	delete(LEVEL_TERRAIN_TOMBSTONES)
	LEVEL_TERRAIN_TOMBSTONES = nil
}

// level_terrain_tombstone_take moves a region's layer out of the document and
// into the tombstone list, leaving the source empty. The physics collider is
// destroyed: a restored region rebuilds it from its revision.
@(private)
level_terrain_tombstone_take :: proc(terrain: ^LEVEL_TERRAIN) {
	entity := terrain.entity
	if terrain.collider_handle != Core.PHYSICS_HEIGHTFIELD_HANDLE_INVALID {
		_ = Core.engine_physics_heightfield_destroy(terrain.collider_handle)
		terrain.collider_handle = Core.PHYSICS_HEIGHTFIELD_HANDLE_INVALID
	}
	terrain.collider_revision = 0
	terrain.has_entity = false
	terrain.deleted = false
	terrain.entity = entity

	if LEVEL_TERRAIN_TOMBSTONES == nil {
		LEVEL_TERRAIN_TOMBSTONES = make([dynamic]LEVEL_TERRAIN_TOMBSTONE, 0, 4, EXT.allocator)
	}
	append(&LEVEL_TERRAIN_TOMBSTONES, LEVEL_TERRAIN_TOMBSTONE{entity = entity, terrain = terrain^})
	terrain^ = {}

	total: int
	for &tombstone in LEVEL_TERRAIN_TOMBSTONES {
		total += level_terrain_tombstone_bytes(&tombstone.terrain)
	}
	for len(LEVEL_TERRAIN_TOMBSTONES) > 1 && total > LEVEL_TOMBSTONE_BUDGET_BYTES {
		total -= level_terrain_tombstone_bytes(&LEVEL_TERRAIN_TOMBSTONES[0].terrain)
		level_terrain_free(&LEVEL_TERRAIN_TOMBSTONES[0].terrain, EXT.allocator)
		ordered_remove(&LEVEL_TERRAIN_TOMBSTONES, 0)
	}
}

// level_terrain_tombstone_restore puts a layer back when its node reappears. The
// editor's undo restores the captured node with the same entity index, so this
// is the single Ctrl+Z path for "delete terrain". A tombstone whose index was
// reused by a non-terrain node is dropped (its undo record is gone).
@(private)
level_terrain_tombstone_restore :: proc() {
	for i := len(LEVEL_TERRAIN_TOMBSTONES) - 1; i >= 0; i -= 1 {
		tombstone := &LEVEL_TERRAIN_TOMBSTONES[i]
		info: Core.Map_DB_Entity_Info
		if Core.engine_mapdb_get_entity(tombstone.entity, &info).error != .None do continue

		is_terrain := info.name_length == 7 &&
			string(info.name[:info.name_length]) == "Terrain" &&
			!info.has_render_model
		if !is_terrain {
			level_terrain_free(&tombstone.terrain, EXT.allocator)
			ordered_remove(&LEVEL_TERRAIN_TOMBSTONES, i)
			continue
		}
		if level_terrain_entity_claimed(tombstone.entity) do continue

		entity := tombstone.entity
		terrain := tombstone.terrain
		ordered_remove(&LEVEL_TERRAIN_TOMBSTONES, i)
		terrain.entity = entity
		terrain.has_entity = true
		terrain.deleted = false

		active := &LEVEL_DOC_VALUE.terrain
		if active.cells == 0 && active.heights == nil && !active.source_tiled && !active.has_entity {
			active^ = terrain
			_ = level_terrain_entity_bind(active)
		} else {
			if LEVEL_DOC_VALUE.other_terrains == nil {
				LEVEL_DOC_VALUE.other_terrains = make([dynamic]LEVEL_TERRAIN, 0, 4, EXT.allocator)
			}
			append(&LEVEL_DOC_VALUE.other_terrains, terrain)
			_ = level_terrain_entity_bind(&LEVEL_DOC_VALUE.other_terrains[len(LEVEL_DOC_VALUE.other_terrains) - 1])
		}
		LEVEL_DOC_VALUE.version += 1
		level_touch_authoring()
	}
}

// level_terrain_apply_deletions tombstones regions whose backing nodes were
// deleted, promotes a surviving region when the active one goes, and clears the
// .bmap TERRAIN section when no active field remains (so a save after the delete
// does not carry it). The layers stay mated with their entity index so undo can
// restore them.
@(private)
level_terrain_apply_deletions :: proc() {
	deleted_any := false
	// Drop inactive deletions first so a promoted region is never itself marked
	// deleted (a multi-selection delete can remove every backing node in one
	// frame).
	for i := len(LEVEL_DOC_VALUE.other_terrains) - 1; i >= 0; i -= 1 {
		region := &LEVEL_DOC_VALUE.other_terrains[i]
		if !region.deleted do continue
		level_terrain_tombstone_take(region)
		ordered_remove(&LEVEL_DOC_VALUE.other_terrains, i)
		LEVEL_DOC_VALUE.version += 1
		level_touch_authoring()
		deleted_any = true
	}
	if LEVEL_DOC_VALUE.terrain.deleted {
		level_terrain_tombstone_take(&LEVEL_DOC_VALUE.terrain)
		if len(LEVEL_DOC_VALUE.other_terrains) > 0 {
			LEVEL_DOC_VALUE.terrain = LEVEL_DOC_VALUE.other_terrains[0]
			ordered_remove(&LEVEL_DOC_VALUE.other_terrains, 0)
		}
		LEVEL_DOC_VALUE.version += 1
		level_touch_authoring()
		deleted_any = true
	}
	// With no active field left, also clear the .bmap TERRAIN section. Otherwise a
	// reload without the sidecar would pull the deleted terrain back.
	if deleted_any && LEVEL_DOC_VALUE.terrain.cells == 0 && Core.engine_mapdb_has_map() {
		_ = Core.engine_mapdb_set_terrain(0, 0, 0, {}, nil)
	}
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
		// The deformation layer is relative, so only the base moves with the grid.
		for &h in terrain.base do h += dy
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
	if terrain.collider_handle != Core.PHYSICS_HEIGHTFIELD_HANDLE_INVALID {
		_ = Core.engine_physics_heightfield_destroy(terrain.collider_handle)
	}
	if terrain.heights != nil do delete(terrain.heights, allocator)
	if terrain.base != nil do delete(terrain.base, allocator)
	if terrain.deltas != nil do delete(terrain.deltas, allocator)
	if len(terrain.source) > 0 do delete(terrain.source, allocator)
	if len(terrain.tiles_tmp) > 0 {
		os.remove(terrain.tiles_tmp)
		delete(terrain.tiles_tmp, allocator)
	}
	if len(terrain.material) > 0 do delete(terrain.material, allocator)
	if len(terrain.material_graph) > 0 do delete(terrain.material_graph, allocator)
	if len(terrain.name) > 0 do delete(terrain.name, allocator)
	if len(terrain.splat_layer_asset) > 0 do delete(terrain.splat_layer_asset, allocator)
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

// level_terrain_region_display_name returns a region's authored name, falling back
// to its stable id. The result may be a temporary string.
@(private)
level_terrain_region_display_name :: proc(terrain: ^LEVEL_TERRAIN) -> string {
	if terrain == nil do return "Region"
	if len(terrain.name) > 0 do return terrain.name
	return fmt.tprintf("Region %d", terrain.region_id)
}

// level_terrain_region_rename sets the authored name of region `index`.
@(private)
level_terrain_region_rename :: proc(
	index: int,
	name: string,
	allocator := context.allocator,
) -> bool {
	region := level_terrain_region_at(index)
	if region == nil do return false
	level_string_own(&region.name, name, allocator)
	level_touch_authoring()
	return true
}

// level_terrain_copy deep-copies a materialized region's heightfield, splat and
// look settings without touching the MapDB entity or physics collider. It does
// not accept tiled source regions, whose heights are streamed from the map.
@(private)
level_terrain_copy :: proc(
	src: ^LEVEL_TERRAIN,
	allocator := context.allocator,
) -> (dst: LEVEL_TERRAIN, ok: bool) {
	if src == nil || src.source_tiled do return {}, false
	if src.cells == 0 {
		if src.heights != nil || src.base != nil || src.deltas != nil do return {}, false
	} else {
		if src.heights == nil || src.base == nil || src.deltas == nil do return {}, false
		if len(src.heights) != len(src.base) || len(src.base) != len(src.deltas) {
			return {}, false
		}
	}

	dst = src^
	dst.heights = nil
	dst.base = nil
	dst.deltas = nil
	dst.splat = {}
	dst.source = ""
	dst.tiles_tmp = ""
	dst.material = ""
	dst.material_graph = ""
	dst.name = ""
	dst.splat_layer_asset = ""
	if len(src.heights) > 0 {
		dst.heights = make([]f32, len(src.heights), allocator)
		copy(dst.heights, src.heights)
	}
	if len(src.base) > 0 {
		dst.base = make([]f32, len(src.base), allocator)
		copy(dst.base, src.base)
	}
	if len(src.deltas) > 0 {
		dst.deltas = make([]f32, len(src.deltas), allocator)
		copy(dst.deltas, src.deltas)
	}
	dst.splat = level_splat_copy(&src.splat, allocator)
	if len(src.splat_layer_asset) > 0 do dst.splat_layer_asset = strings.clone(src.splat_layer_asset, allocator)
	if len(src.source) > 0 do dst.source = strings.clone(src.source, allocator)
	if len(src.material) > 0 do dst.material = strings.clone(src.material, allocator)
	if len(src.material_graph) > 0 do dst.material_graph = strings.clone(src.material_graph, allocator)
	if len(src.name) > 0 do dst.name = strings.clone(src.name, allocator)
	dst.entity = 0
	dst.has_entity = false
	dst.deleted = false
	dst.entity_offset = {}
	dst.entity_position = {}
	dst.collider_handle = Core.PHYSICS_HEIGHTFIELD_HANDLE_INVALID
	dst.collider_revision = 0
	dst.collider_cells = 0
	dst.collider_cell_size = 0
	dst.collider_origin = {}
	dst.revision += 1
	return dst, true
}

// level_terrain_clone copies a materialized region's heightfield, splat and look
// settings into a new grid at `origin`. The clone gets no backing entity until
// level_terrain_entity_ensure runs.
@(private)
level_terrain_clone :: proc(
	src: ^LEVEL_TERRAIN,
	origin: [3]f32,
	allocator := context.allocator,
) -> (dst: LEVEL_TERRAIN, ok: bool) {
	if src == nil || src.source_tiled || src.cells == 0 do return {}, false
	dst, ok = level_terrain_copy(src, allocator)
	if !ok do return {}, false
	dst.origin = origin
	level_terrain_entity_ensure(&dst)
	return dst, true
}

// LEVEL_TERRAIN_UNDO_STATE_MAX_BYTES bounds the memory retained by one terrain
// lifecycle undo snapshot (each command keeps before and after snapshots).
@(private)
LEVEL_TERRAIN_UNDO_STATE_MAX_BYTES :: 64 * 1024 * 1024

// LEVEL_TERRAIN_DOC_SNAPSHOT stores every authored region, active first, as a
// deep copy. It backs undo for region lifecycle, resize and blank-terrain edits.
@(private)
LEVEL_TERRAIN_DOC_SNAPSHOT :: struct {
	regions: []LEVEL_TERRAIN,
}

@(private)
level_terrain_doc_snapshot_capture :: proc(
	allocator := context.allocator,
) -> (snapshot: LEVEL_TERRAIN_DOC_SNAPSHOT, ok: bool) {
	count := level_terrain_region_count()
	total_bytes := 0
	for i in 0 ..< count {
		src := level_terrain_region_at(i)
		if src == nil || src.source_tiled do return {}, false
		total_bytes += level_terrain_tombstone_bytes(src)
		if total_bytes > LEVEL_TERRAIN_UNDO_STATE_MAX_BYTES do return {}, false
	}
	regions := make([]LEVEL_TERRAIN, count, allocator)
	for i in 0 ..< count {
		src := level_terrain_region_at(i)
		dst, copied := level_terrain_copy(src, allocator)
		if !copied {
			for j in 0 ..< i do level_terrain_free(&regions[j], allocator)
			delete(regions, allocator)
			return {}, false
		}
		regions[i] = dst
	}
	return LEVEL_TERRAIN_DOC_SNAPSHOT{regions = regions}, true
}

@(private)
level_terrain_doc_snapshot_free :: proc(
	snapshot: ^LEVEL_TERRAIN_DOC_SNAPSHOT,
	allocator := context.allocator,
) {
	if snapshot == nil do return
	for &region in snapshot.regions do level_terrain_free(&region, allocator)
	if snapshot.regions != nil do delete(snapshot.regions, allocator)
	snapshot^ = {}
}

// level_terrain_doc_snapshot_apply replaces the authored regions with clones of
// `snapshot`. Backing MapDB nodes are reused when a region id matches, released
// when a region disappears, and created for restored regions that had none.
@(private)
level_terrain_doc_snapshot_apply :: proc(
	snapshot: LEVEL_TERRAIN_DOC_SNAPSHOT,
	allocator := context.allocator,
) -> bool {
	count := len(snapshot.regions)
	next := make([]LEVEL_TERRAIN, count, allocator)
	for &src, i in snapshot.regions {
		dst, copied := level_terrain_copy(&src, allocator)
		if !copied {
			for j in 0 ..< i do level_terrain_free(&next[j], allocator)
			delete(next, allocator)
			return false
		}
		old := level_terrain_region_by_id(src.region_id)
		if old != nil && old.has_entity {
			dst.entity = old.entity
			dst.has_entity = true
			dst.entity_offset = old.entity_offset
			dst.entity_position = old.entity_position
		}
		next[i] = dst
	}

	current_count := level_terrain_region_count()
	for i in 0 ..< current_count {
		old := level_terrain_region_at(i)
		if old == nil || !old.has_entity do continue
		kept := false
		for &dst in next {
			if dst.has_entity && dst.entity == old.entity {
				kept = true
				break
			}
		}
		if !kept do level_terrain_entity_release(old)
	}

	level_terrain_free(&LEVEL_DOC_VALUE.terrain, allocator)
	for &region in LEVEL_DOC_VALUE.other_terrains do level_terrain_free(&region, allocator)
	delete(LEVEL_DOC_VALUE.other_terrains)
	LEVEL_DOC_VALUE.other_terrains = nil
	if count > 0 {
		LEVEL_DOC_VALUE.terrain = next[0]
		if count > 1 {
			LEVEL_DOC_VALUE.other_terrains = make([dynamic]LEVEL_TERRAIN, 0, count - 1, allocator)
			for i in 1 ..< count do append(&LEVEL_DOC_VALUE.other_terrains, next[i])
		}
	}
	delete(next, allocator)

	new_count := level_terrain_region_count()
	for i in 0 ..< new_count {
		region := level_terrain_region_at(i)
		if region == nil do continue
		if region.has_entity && level_terrain_entity_bind(region) do continue
		level_terrain_entity_ensure(region)
		if region.has_entity do _ = level_terrain_entity_bind(region)
	}
	LEVEL_DOC_VALUE.version += 1
	level_touch_authoring()
	return true
}

// level_terrain_region_duplicate copies region `index` beside it along +X with a
// fresh stable id and makes the copy active. Returns the new region id or 0.
@(private)
level_terrain_region_duplicate :: proc(index: int, allocator := context.allocator) -> u64 {
	src := level_terrain_region_at(index)
	if src == nil || src.source_tiled || src.cells == 0 do return 0
	if level_terrain_region_count() >= int(LEVEL_FILE_MAX_REGIONS) do return 0

	span := f32(src.cells) * src.cell_size
	origin := [3]f32 {
		src.origin.x + span + src.cell_size,
		src.origin.y,
		src.origin.z,
	}
	dst, ok := level_terrain_clone(src, origin, allocator)
	if !ok do return 0
	dst.region_id = u64(level_id_next())
	if len(dst.name) > 0 {
		copy_name := fmt.aprintf("%s Copy", src.name, allocator = allocator)
		level_string_own(&dst.name, copy_name, allocator)
		delete(copy_name, allocator)
	}

	if LEVEL_DOC_VALUE.other_terrains == nil {
		LEVEL_DOC_VALUE.other_terrains = make([dynamic]LEVEL_TERRAIN, 0, 4, allocator)
	}
	append(&LEVEL_DOC_VALUE.other_terrains, dst)
	_ = level_terrain_region_set_active(len(LEVEL_DOC_VALUE.other_terrains))
	LEVEL_DOC_VALUE.version += 1
	level_touch_authoring()
	return dst.region_id
}

// level_terrain_region_resize rebuilds region `index` at a new resolution, cell
// size and height scale, keeping its world centre. Base and delta layers are
// bilinearly resampled and the splat map is resampled to the new footprint.
@(private)
level_terrain_region_resize :: proc(
	index: int,
	cells: u32,
	cell_size, height_scale: f32,
	allocator := context.allocator,
) -> bool {
	terrain := level_terrain_region_at(index)
	if terrain == nil || terrain.source_tiled do return false
	if terrain.cells == 0 || terrain.heights == nil || terrain.base == nil || terrain.deltas == nil {
		return false
	}
	if cells == 0 || cells > TERRAIN_EDITOR_MATERIALIZE_MAX_CELLS do return false
	if !(cell_size > 0) || !(height_scale > 0) do return false

	old_cells := int(terrain.cells)
	old_cell := terrain.cell_size
	old_stride := old_cells + 1
	old_span := f32(terrain.cells) * terrain.cell_size
	old_center := [2]f32 {
		terrain.origin.x + old_span * 0.5,
		terrain.origin.z + old_span * 0.5,
	}
	new_span := f32(cells) * cell_size
	new_origin := [3]f32 {
		old_center.x - new_span * 0.5,
		terrain.origin.y,
		old_center.y - new_span * 0.5,
	}
	new_stride := int(cells) + 1
	samples := new_stride * new_stride
	new_base := make([]f32, samples, allocator)
	new_deltas := make([]f32, samples, allocator)
	new_heights := make([]f32, samples, allocator)

	for nz in 0 ..< new_stride {
		wz := new_origin.z + f32(nz) * cell_size
		oz := (wz - terrain.origin.z) / old_cell
		z0 := int(clamp(math.floor(oz), 0, f32(old_cells)))
		z1 := min(z0 + 1, old_cells)
		tz := clamp(oz - f32(z0), 0, 1)
		for nx in 0 ..< new_stride {
			wx := new_origin.x + f32(nx) * cell_size
			ox := (wx - terrain.origin.x) / old_cell
			x0 := int(clamp(math.floor(ox), 0, f32(old_cells)))
			x1 := min(x0 + 1, old_cells)
			tx := clamp(ox - f32(x0), 0, 1)
			b00 := terrain.base[z0 * old_stride + x0]
			b10 := terrain.base[z0 * old_stride + x1]
			b01 := terrain.base[z1 * old_stride + x0]
			b11 := terrain.base[z1 * old_stride + x1]
			d00 := terrain.deltas[z0 * old_stride + x0]
			d10 := terrain.deltas[z0 * old_stride + x1]
			d01 := terrain.deltas[z1 * old_stride + x0]
			d11 := terrain.deltas[z1 * old_stride + x1]
			base_value := mth.lerp(mth.lerp(b00, b10, tx), mth.lerp(b01, b11, tx), tz)
			delta_value := mth.lerp(mth.lerp(d00, d10, tx), mth.lerp(d01, d11, tx), tz)
			index_new := nz * new_stride + nx
			new_base[index_new] = base_value
			new_deltas[index_new] = delta_value
			new_heights[index_new] = base_value + delta_value
		}
	}

	delete(terrain.heights, allocator)
	delete(terrain.base, allocator)
	delete(terrain.deltas, allocator)
	terrain.heights = new_heights
	terrain.base = new_base
	terrain.deltas = new_deltas
	terrain.cells = cells
	terrain.cell_size = cell_size
	terrain.height_scale = height_scale
	terrain.origin = new_origin
	terrain.revision += 1
	terrain.collider_revision = 0
	if terrain.splat.texels != nil {
		res := level_splat_target_res(cells, cell_size)
		_ = level_splat_resample(&terrain.splat, res, res, allocator)
	}
	LEVEL_DOC_VALUE.version += 1
	level_touch_authoring()
	return true
}

// level_terrain_delete_active removes the active region, promoting another when
// present. Deleting the last region clears its data and backing node.
@(private)
level_terrain_delete_active :: proc(allocator := context.allocator) -> bool {
	if level_terrain_region_count() > 1 do return level_terrain_region_remove(0, allocator)
	if LEVEL_DOC_VALUE.terrain.cells == 0 && LEVEL_DOC_VALUE.terrain.heights == nil {
		return false
	}
	level_terrain_clear(&LEVEL_DOC_VALUE.terrain, allocator)
	LEVEL_DOC_VALUE.version += 1
	level_touch_authoring()
	return true
}

// level_terrain_region_count is the number of authored regions. The active
// region is always present (it may be an empty zero grid), so the count starts
// at one.
@(private)
level_terrain_region_count :: proc() -> int {
	return 1 + len(LEVEL_DOC_VALUE.other_terrains)
}

// level_terrain_region_at returns region `index`: 0 is the active region, the
// rest are the inactive list.
@(private)
level_terrain_region_at :: proc(index: int) -> ^LEVEL_TERRAIN {
	if index == 0 do return &LEVEL_DOC_VALUE.terrain
	i := index - 1
	if i < 0 || i >= len(LEVEL_DOC_VALUE.other_terrains) do return nil
	return &LEVEL_DOC_VALUE.other_terrains[i]
}

@(private)
level_terrain_region_by_id :: proc(region_id: u64) -> ^LEVEL_TERRAIN {
	if LEVEL_DOC_VALUE.terrain.region_id == region_id do return &LEVEL_DOC_VALUE.terrain
	for &region in LEVEL_DOC_VALUE.other_terrains {
		if region.region_id == region_id do return &region
	}
	return nil
}

// level_terrain_active returns the region the editor tools edit.
@(private)
level_terrain_active :: #force_inline proc() -> ^LEVEL_TERRAIN {
	return &LEVEL_DOC_VALUE.terrain
}

@(private)
level_terrain_region_set_active :: proc(index: int) -> bool {
	if index == 0 do return true
	i := index - 1
	if i < 0 || i >= len(LEVEL_DOC_VALUE.other_terrains) do return false
	tmp := LEVEL_DOC_VALUE.terrain
	LEVEL_DOC_VALUE.terrain = LEVEL_DOC_VALUE.other_terrains[i]
	LEVEL_DOC_VALUE.other_terrains[i] = tmp
	LEVEL_DOC_VALUE.version += 1
	level_touch_authoring()
	return true
}

// level_terrain_region_add creates an adjacent region (same cell size, one cell
// gap past the active span) and makes it active. Returns the new region id, or 0.
@(private)
level_terrain_region_add :: proc(allocator := context.allocator) -> u64 {
	source := &LEVEL_DOC_VALUE.terrain
	cells: u32 = 64
	cell_size: f32 = 1
	height_scale: f32 = 16
	origin: [3]f32 = {0, 0, 0}
	if source.cells > 0 {
		// A new region is always materialized, so clamp to the field cap even next
		// to a huge tiled region (whose span still positions the origin).
		cells = min(source.cells, TERRAIN_EDITOR_MATERIALIZE_MAX_CELLS)
		cell_size = source.cell_size
		height_scale = source.height_scale
		span := f32(source.cells) * source.cell_size
		origin = {source.origin.x + span + source.cell_size, source.origin.y, source.origin.z}
	}

	region: LEVEL_TERRAIN
	if !level_terrain_reserve(&region, cells, cell_size, height_scale, origin, allocator) {
		return 0
	}
	if source.cells > 0 {
		region.auto_lod = source.auto_lod
		region.lod_distance = source.lod_distance
		region.height_curve = source.height_curve
		region.base_color = source.base_color
		if source.splat.texels != nil {
			if len(source.splat_layer_asset) > 0 {
				level_string_own(&region.splat_layer_asset, source.splat_layer_asset, allocator)
			}
			region.splat.layer_count = source.splat.layer_count
			region.splat.names = source.splat.names
		}
	}
	region.region_id = u64(level_id_next())

	if LEVEL_DOC_VALUE.other_terrains == nil {
		LEVEL_DOC_VALUE.other_terrains = make([dynamic]LEVEL_TERRAIN, 0, 4, allocator)
	}
	append(&LEVEL_DOC_VALUE.other_terrains, region)
	_ = level_terrain_region_set_active(len(LEVEL_DOC_VALUE.other_terrains))
	LEVEL_DOC_VALUE.version += 1
	level_touch_authoring()
	return region.region_id
}

// level_terrain_region_remove frees region `index`. Removing the active region
// promotes the first inactive one; the last region cannot be removed.
@(private)
level_terrain_region_remove :: proc(index: int, allocator := context.allocator) -> bool {
	count := level_terrain_region_count()
	if count <= 1 || index < 0 || index >= count do return false

	if index == 0 {
		level_terrain_clear(&LEVEL_DOC_VALUE.terrain, allocator)
		if len(LEVEL_DOC_VALUE.other_terrains) > 0 {
			LEVEL_DOC_VALUE.terrain = LEVEL_DOC_VALUE.other_terrains[0]
			ordered_remove(&LEVEL_DOC_VALUE.other_terrains, 0)
		}
	} else {
		i := index - 1
		level_terrain_clear(&LEVEL_DOC_VALUE.other_terrains[i], allocator)
		ordered_remove(&LEVEL_DOC_VALUE.other_terrains, i)
	}
	LEVEL_DOC_VALUE.version += 1
	level_touch_authoring()
	return true
}

// level_terrain_region_next cycles the active region by ascending region id,
// wrapping at the end.
@(private)
level_terrain_region_next :: proc() -> bool {
	count := level_terrain_region_count()
	if count <= 1 do return false
	active_id := LEVEL_DOC_VALUE.terrain.region_id
	best_index := -1
	best_id := ~u64(0)
	for i in 0 ..< count {
		region := level_terrain_region_at(i)
		if region == nil || region.region_id == active_id do continue
		if region.region_id > active_id && region.region_id < best_id {
			best_id = region.region_id
			best_index = i
		}
	}
	if best_index < 0 {
		for i in 0 ..< count {
			region := level_terrain_region_at(i)
			if region == nil do continue
			if region.region_id < best_id {
				best_id = region.region_id
				best_index = i
			}
		}
	}
	return best_index >= 0 && level_terrain_region_set_active(best_index)
}

// level_hash_mix folds one value into an FNV-1a hash.
@(private)
level_hash_mix :: #force_inline proc(h: ^u64, v: u64) {
	h^ ~= v
	h^ *= 0x100000001b3
}

// level_terrain_regions_signature hashes the layout and revision of every
// authored region so the editor republishes the renderer instances only when a
// region actually changed.
@(private)
level_terrain_regions_signature :: proc() -> u64 {
	h: u64 = 14695981039346656037
	count := level_terrain_region_count()
	level_hash_mix(&h, u64(count))
	for i in 0 ..< count {
		region := level_terrain_region_at(i)
		if region == nil do continue
		level_hash_mix(&h, u64(region.cells))
		level_hash_mix(&h, u64(transmute(u32)region.cell_size))
		level_hash_mix(&h, u64(transmute(u32)region.origin.x))
		level_hash_mix(&h, u64(transmute(u32)region.origin.y))
		level_hash_mix(&h, u64(transmute(u32)region.origin.z))
		level_hash_mix(&h, region.revision)
		level_hash_mix(&h, level_terrain_entity_visible(region) ? u64(1) : u64(0))
	}
	return h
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
level_terrain_set_build :: proc(
	terrain: ^LEVEL_TERRAIN,
	auto_lod: bool,
	lod_distance: f32,
) {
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
level_terrain_set :: proc(terrain: ^LEVEL_TERRAIN, x, z: u32, height: f32) -> bool {
	if terrain.cells == 0 || terrain.heights == nil do return false
	if x > terrain.cells || z > terrain.cells do return false
	stride := terrain.cells + 1
	i := int(z) * int(stride) + int(x)
	terrain.heights[i] = height
	// A heightmap bake defines the undeformed base; any previous deformation at
	// this sample is discarded so `heights = base + deltas` stays exact.
	if terrain.base != nil do terrain.base[i] = height
	if terrain.deltas != nil do terrain.deltas[i] = 0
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

// LEVEL_SCULPT_TOOL is the brush operation one dab applies. Displacement
// tools add to the delta layer; blend tools move heights toward a computed
// target. The set mirrors the heightfield-friendly Blender sculpt brushes.
@(private)
LEVEL_SCULPT_TOOL :: enum u8 {
	Raise,
	Lower,
	DrawSharp,
	Clay,
	ClayStrips,
	Layer,
	Inflate,
	Crease,
	Smooth,
	Flatten,
	Scrape,
	Fill,
	Pinch,
	Stamp,
	Squash,
}

LEVEL_SCULPT_TOOL_COUNT :: 15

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

// level_terrain_ray_xz_exit bounds a world-space ray by the heightfield's XZ
// footprint. Picking uses it instead of a fixed distance so a camera framed far
// from a large terrain still hits it, without marching an unbounded ray. The
// returned distance is in metres (the direction is normalized first).
@(private)
level_terrain_ray_xz_exit :: proc(
	terrain: ^LEVEL_TERRAIN,
	origin, direction: [3]f32,
) -> (t_max: f32, ok: bool) {
	if terrain.cells == 0 || !(terrain.cell_size > 0) do return 0, false
	length := math.sqrt(
		direction.x * direction.x + direction.y * direction.y + direction.z * direction.z,
	)
	if !(length > 1e-6) do return 0, false
	dir := [3]f32{direction.x / length, direction.y / length, direction.z / length}

	span := f32(terrain.cells) * terrain.cell_size
	lo := [2]f32{terrain.origin.x, terrain.origin.z}
	hi := [2]f32{terrain.origin.x + span, terrain.origin.z + span}
	t_near := f32(0)
	t_far := f32(3.4e38)
	for axis in 0 ..< 2 {
		origin_axis := axis == 0 ? origin.x : origin.z
		dir_axis := axis == 0 ? dir.x : dir.z
		if abs(dir_axis) < 1e-6 {
			if origin_axis < lo[axis] || origin_axis > hi[axis] do return 0, false
			continue
		}
		a := (lo[axis] - origin_axis) / dir_axis
		b := (hi[axis] - origin_axis) / dir_axis
		if a > b do a, b = b, a
		t_near = max(t_near, a)
		t_far = min(t_far, b)
		if t_near > t_far do return 0, false
	}
	if t_far < 0 do return 0, false
	return max(t_far, 0), true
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
	Plane,
	Sphere,
	Capsule,
	Cone,
	Wedge,
	Quad,
	Torus,
	Arch,
	Pipe,
	Rounded_Box,
	Chamfer_Box,
	Half_Cylinder,
	Custom_Mesh,
	Mesh,
}

// LEVEL_BRUSH_CLIP_KEEP selects which half of a clip survives.
@(private)
LEVEL_BRUSH_CLIP_KEEP :: enum u8 {
	Back,  // dot(normal, p) <= distance
	Front, // dot(normal, p) >= distance
	Both,
}

// LEVEL_BRUSH_FACE is the authoring face record derived from a brush plane and
// its local-space vertex loop. Material and planar UV fields survive geometry
// edits by matching the face plane.
@(private)
LEVEL_BRUSH_FACE :: struct {
	id:          u32,
	first:       u32,
	count:       u32,
	material:    string, // owned; empty falls back to LEVEL_BRUSH.texture
	uv_u:        [3]f32,
	uv_v:        [3]f32,
	uv_scale:    [2]f32,
	uv_offset:   [2]f32,
	uv_rotation: f32,
	flags:       u32,
}

// LEVEL_BRUSH is a convex level-prototyping volume. `size` is the box extent,
// cylinder radius/height, or stair run/rise; `param` is the cylinder sides or
// stair step count. Convex brushes own `planes` and an optional material key.
// `faces` and `face_vertices` are the persisted local-space face/vertex records
// derived from the plane set.
@(private)
LEVEL_BRUSH :: struct {
	id:            CoreEditor.Level_Object_ID,
	kind:          LEVEL_BRUSH_KIND,
	position:      [3]f32,
	rotation:      quaternion128,
	size:          [3]f32,
	param:         u32,
	hidden:        bool,                  // editor-only preview visibility
	texture:       string,                // owned; empty means the default material
	source:        string,                // owned; Custom_Mesh .bmodel/.bmesh path
	planes:        []LEVEL_PLANE,         // owned; Convex only
	faces:         []LEVEL_BRUSH_FACE,    // owned; local-space loops
	face_vertices: [][3]f32,              // owned; concatenated loops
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
level_brush_faces_free :: proc(brush: ^LEVEL_BRUSH, allocator := context.allocator) {
	if brush == nil do return
	for &face in brush.faces {
		if len(face.material) > 0 do delete(face.material, allocator)
	}
	if brush.faces != nil do delete(brush.faces, allocator)
	if brush.face_vertices != nil do delete(brush.face_vertices, allocator)
	brush.faces = nil
	brush.face_vertices = nil
}

@(private)
level_brush_free :: proc(brush: ^LEVEL_BRUSH, allocator := context.allocator) {
	if brush == nil do return
	if brush.planes != nil do delete(brush.planes, allocator)
	if len(brush.texture) > 0 do delete(brush.texture, allocator)
	if len(brush.source) > 0 do delete(brush.source, allocator)
	level_brush_faces_free(brush, allocator)
}

// LEVEL_BRUSH_STATE captures the mutable transform, material and face data of a
// brush for group drags and undo commands.
@(private)
LEVEL_BRUSH_STATE :: struct {
	id:            CoreEditor.Level_Object_ID,
	kind:          LEVEL_BRUSH_KIND,
	position:      [3]f32,
	rotation:      quaternion128,
	size:          [3]f32,
	param:         u32,
	hidden:        bool,
	texture:       string, // owned
	source:        string, // owned
	planes:        []LEVEL_PLANE,
	faces:         []LEVEL_BRUSH_FACE,
	face_vertices: [][3]f32,
}

@(private)
level_brush_face_clone :: proc(
	face: LEVEL_BRUSH_FACE,
	allocator := context.allocator,
) -> LEVEL_BRUSH_FACE {
	out := face
	if len(face.material) > 0 do out.material = strings.clone(face.material, allocator)
	return out
}

@(private)
level_brush_faces_clone :: proc(
	src: ^LEVEL_BRUSH,
	allocator := context.allocator,
) -> (faces: []LEVEL_BRUSH_FACE, vertices: [][3]f32) {
	if src == nil do return nil, nil
	if len(src.faces) > 0 {
		faces = make([]LEVEL_BRUSH_FACE, len(src.faces), allocator)
		for face, i in src.faces do faces[i] = level_brush_face_clone(face, allocator)
	}
	if len(src.face_vertices) > 0 {
		vertices = make([][3]f32, len(src.face_vertices), allocator)
		copy(vertices, src.face_vertices)
	}
	return faces, vertices
}

@(private)
level_brush_faces_equal :: proc(a, b: ^LEVEL_BRUSH) -> bool {
	eps := f32(1e-5)
	if len(a.faces) != len(b.faces) do return false
	if len(a.face_vertices) != len(b.face_vertices) do return false
	for vertex, i in a.face_vertices {
		other := b.face_vertices[i]
		for axis in 0 ..< 3 {
			if abs(vertex[axis] - other[axis]) > eps do return false
		}
	}
	for face, i in a.faces {
		other := b.faces[i]
		if face.id != other.id || face.first != other.first || face.count != other.count do return false
		if face.material != other.material || face.flags != other.flags do return false
		if abs(face.uv_rotation - other.uv_rotation) > eps do return false
		for axis in 0 ..< 3 {
			if abs(face.uv_u[axis] - other.uv_u[axis]) > eps do return false
			if abs(face.uv_v[axis] - other.uv_v[axis]) > eps do return false
		}
		for axis in 0 ..< 2 {
			if abs(face.uv_scale[axis] - other.uv_scale[axis]) > eps do return false
			if abs(face.uv_offset[axis] - other.uv_offset[axis]) > eps do return false
		}
	}
	return true
}

@(private)
level_brush_state_capture :: proc(
	brush: ^LEVEL_BRUSH,
	allocator := context.allocator,
) -> LEVEL_BRUSH_STATE {
	out := LEVEL_BRUSH_STATE {
		id       = brush.id,
		kind     = brush.kind,
		position = brush.position,
		rotation = brush.rotation,
		size     = brush.size,
		param    = brush.param,
		hidden   = brush.hidden,
	}
	if len(brush.texture) > 0 do out.texture = strings.clone(brush.texture, allocator)
	if len(brush.source) > 0 do out.source = strings.clone(brush.source, allocator)
	if len(brush.planes) > 0 {
		out.planes = make([]LEVEL_PLANE, len(brush.planes), allocator)
		copy(out.planes, brush.planes)
	}
	out.faces, out.face_vertices = level_brush_faces_clone(brush, allocator)
	return out
}

@(private)
level_brush_state_free :: proc(state: ^LEVEL_BRUSH_STATE, allocator := context.allocator) {
	if state == nil do return
	if state.planes != nil do delete(state.planes, allocator)
	state.planes = nil
	if len(state.texture) > 0 do delete(state.texture, allocator)
	state.texture = ""
	if len(state.source) > 0 do delete(state.source, allocator)
	state.source = ""
	for &face in state.faces {
		if len(face.material) > 0 do delete(face.material, allocator)
	}
	if state.faces != nil do delete(state.faces, allocator)
	if state.face_vertices != nil do delete(state.face_vertices, allocator)
	state.faces = nil
	state.face_vertices = nil
}

@(private)
level_brush_state_apply :: proc(
	brush: ^LEVEL_BRUSH,
	state: LEVEL_BRUSH_STATE,
	allocator := context.allocator,
) {
	brush.kind = state.kind
	brush.position = state.position
	brush.rotation = state.rotation
	brush.size = state.size
	brush.param = state.param
	brush.hidden = state.hidden
	next_texture := ""
	if len(state.texture) > 0 do next_texture = strings.clone(state.texture, allocator)
	if len(brush.texture) > 0 do delete(brush.texture, allocator)
	brush.texture = next_texture
	next_source := ""
	if len(state.source) > 0 do next_source = strings.clone(state.source, allocator)
	if len(brush.source) > 0 do delete(brush.source, allocator)
	brush.source = next_source
	if len(brush.planes) > 0 do delete(brush.planes, allocator)
	brush.planes = nil
	if len(state.planes) > 0 {
		brush.planes = make([]LEVEL_PLANE, len(state.planes), allocator)
		copy(brush.planes, state.planes)
	}
	level_brush_faces_free(brush, allocator)
	if len(state.faces) > 0 {
		brush.faces = make([]LEVEL_BRUSH_FACE, len(state.faces), allocator)
		for face, i in state.faces do brush.faces[i] = level_brush_face_clone(face, allocator)
	}
	if len(state.face_vertices) > 0 {
		brush.face_vertices = make([][3]f32, len(state.face_vertices), allocator)
		copy(brush.face_vertices, state.face_vertices)
	}
}

@(private)
level_brush_quat_normalize :: proc(q: quaternion128) -> quaternion128 {
	length := math.sqrt(q.w * q.w + q.x * q.x + q.y * q.y + q.z * q.z)
	if length <= 1e-8 do return quaternion(w = 1, x = 0, y = 0, z = 0)
	inv := 1.0 / length
	return quaternion(w = q.w * inv, x = q.x * inv, y = q.y * inv, z = q.z * inv)
}

// level_brush_transform_apply stages a shared pivot transform onto a brush.
// `start` is the pointer-down snapshot, `rotation` is the additional world
// rotation about the pivot and `scale` is a per-axis local factor.
@(private)
level_brush_transform_apply :: proc(
	brush: ^LEVEL_BRUSH,
	start: LEVEL_BRUSH_STATE,
	pivot, delta: [3]f32,
	rotation: quaternion128,
	scale: [3]f32,
	allocator := context.allocator,
) {
	factor := [3]f32 {
		max(scale[0], 1e-4),
		max(scale[1], 1e-4),
		max(scale[2], 1e-4),
	}
	offset := [3]f32{
		(start.position[0] - pivot[0]) * factor[0],
		(start.position[1] - pivot[1]) * factor[1],
		(start.position[2] - pivot[2]) * factor[2],
	}
	rotated := brush_quat_rotate(rotation, offset)
	brush.position = {
		pivot[0] + rotated[0] + delta[0],
		pivot[1] + rotated[1] + delta[1],
		pivot[2] + rotated[2] + delta[2],
	}
	brush.kind = start.kind
	brush.rotation = level_brush_quat_normalize(mth.quat_mul(rotation, start.rotation))
	brush.size = {
		start.size[0] * factor[0],
		start.size[1] * factor[1],
		start.size[2] * factor[2],
	}

	if start.kind == .Mesh {
		if brush.planes != nil do delete(brush.planes, allocator)
		brush.planes = nil
		level_brush_faces_free(brush, allocator)
		if len(start.faces) > 0 {
			brush.faces = make([]LEVEL_BRUSH_FACE, len(start.faces), allocator)
			for face, i in start.faces {
				brush.faces[i] = level_brush_face_clone(face, allocator)
			}
		}
		if len(start.face_vertices) > 0 {
			brush.face_vertices = make([][3]f32, len(start.face_vertices), allocator)
			for vertex, i in start.face_vertices {
				brush.face_vertices[i] = {
					vertex[0] * factor[0],
					vertex[1] * factor[1],
					vertex[2] * factor[2],
				}
			}
		}
		return
	}

	if len(start.planes) > 0 {
		if len(brush.planes) != len(start.planes) {
			if brush.planes != nil do delete(brush.planes, allocator)
			brush.planes = make([]LEVEL_PLANE, len(start.planes), allocator)
		}
		scaled_planes := abs(factor[0] - 1) > 1e-6 ||
			abs(factor[1] - 1) > 1e-6 || abs(factor[2] - 1) > 1e-6
		for plane, i in start.planes {
			if !scaled_planes {
				brush.planes[i] = plane
				continue
			}
			scaled := [3]f32 {
				plane.normal[0] / factor[0],
				plane.normal[1] / factor[1],
				plane.normal[2] / factor[2],
			}
			length := mth.vec3_len(scaled)
			if length > 1e-6 {
				scaled = {scaled[0] / length, scaled[1] / length, scaled[2] / length}
				brush.planes[i] = {normal = scaled, distance = plane.distance / length}
			} else {
				brush.planes[i] = plane
			}
		}
	} else if brush.planes != nil {
		delete(brush.planes, allocator)
		brush.planes = nil
	}
	level_brush_sync_faces(brush, allocator)
}

// level_brush_state_translate applies a pure translation to a brush from a
// pointer-down snapshot. Translation does not touch local planes or faces, so
// viewport drags avoid rebuilding topology every frame.
@(private)
level_brush_state_translate :: proc(
	brush: ^LEVEL_BRUSH,
	start: LEVEL_BRUSH_STATE,
	delta: [3]f32,
) {
	if brush == nil do return
	brush.position = {
		start.position[0] + delta[0],
		start.position[1] + delta[1],
		start.position[2] + delta[2],
	}
}

@(private)
level_brush_state_equal :: proc(a, b: LEVEL_BRUSH_STATE) -> bool {
	eps := f32(1e-5)
	for i in 0 ..< 3 {
		if abs(a.position[i] - b.position[i]) > eps do return false
		if abs(a.size[i] - b.size[i]) > eps do return false
	}
	if a.kind != b.kind do return false
	if abs(a.rotation.w - b.rotation.w) > eps ||
	   abs(a.rotation.x - b.rotation.x) > eps ||
	   abs(a.rotation.y - b.rotation.y) > eps ||
	   abs(a.rotation.z - b.rotation.z) > eps {
		return false
	}
	if len(a.planes) != len(b.planes) do return false
	for plane, i in a.planes {
		other := b.planes[i]
		for k in 0 ..< 3 {
			if abs(plane.normal[k] - other.normal[k]) > eps do return false
		}
		if abs(plane.distance - other.distance) > eps do return false
	}
	if a.param != b.param do return false
	if a.hidden != b.hidden do return false
	if a.texture != b.texture do return false
	if a.source != b.source do return false
	if len(a.faces) != len(b.faces) || len(a.face_vertices) != len(b.face_vertices) do return false
	for vertex, i in a.face_vertices {
		other := b.face_vertices[i]
		for axis in 0 ..< 3 {
			if abs(vertex[axis] - other[axis]) > eps do return false
		}
	}
	for face, i in a.faces {
		other := b.faces[i]
		if face.id != other.id || face.first != other.first || face.count != other.count do return false
		if face.material != other.material || face.flags != other.flags do return false
		if abs(face.uv_rotation - other.uv_rotation) > eps do return false
		for axis in 0 ..< 3 {
			if abs(face.uv_u[axis] - other.uv_u[axis]) > eps do return false
			if abs(face.uv_v[axis] - other.uv_v[axis]) > eps do return false
		}
		for axis in 0 ..< 2 {
			if abs(face.uv_scale[axis] - other.uv_scale[axis]) > eps do return false
			if abs(face.uv_offset[axis] - other.uv_offset[axis]) > eps do return false
		}
	}
	return true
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
	level_brush_sync_faces(&surface.brushes[len(surface.brushes) - 1], allocator)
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
	level_brush_sync_faces(&surface.brushes[len(surface.brushes) - 1], allocator)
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

@(private)
level_surface_sync_faces :: proc(surface: ^LEVEL_SURFACE, allocator := context.allocator) {
	if surface == nil do return
	for &brush in surface.brushes do level_brush_sync_faces(&brush, allocator)
}

// LEVEL_BRUSH_TYPE is one entry of the geometry type menu. Add-brush actions
// select a type by index.
@(private)
LEVEL_BRUSH_TYPE :: struct {
	label: string,
	kind:  LEVEL_BRUSH_KIND,
	size:  [3]f32,
	param: u32,
}

@(private)
LEVEL_BRUSH_TYPE_COUNT :: 17

@(private)
LEVEL_BRUSH_TYPES := [LEVEL_BRUSH_TYPE_COUNT]LEVEL_BRUSH_TYPE {
	{label = "Box", kind = .Box, size = {2, 2, 2}},
	{label = "Cylinder", kind = .Cylinder, size = {1, 2, 1}, param = 16},
	{label = "Stairs", kind = .Stairs, size = {2, 1, 2}, param = 8},
	{label = "Convex", kind = .Convex, size = {2, 2, 2}},
	{label = "Plane", kind = .Plane, size = {4, 0.05, 4}},
	{label = "Sphere", kind = .Sphere, size = {2, 2, 2}, param = 8},
	{label = "Capsule", kind = .Capsule, size = {1.2, 2.8, 1.2}, param = 8},
	{label = "Cone", kind = .Cone, size = {2, 2, 2}, param = 8},
	{label = "Wedge", kind = .Wedge, size = {2, 2, 2}},
	{label = "Quad", kind = .Quad, size = {4, 4, 0.05}},
	{label = "Torus", kind = .Torus, size = {2, 0.5, 2}, param = 16},
	{label = "Arch", kind = .Arch, size = {2, 2, 0.5}, param = 16},
	{label = "Pipe", kind = .Pipe, size = {1, 2, 1}, param = 16},
	{label = "Rounded Box", kind = .Rounded_Box, size = {2, 2, 2}, param = 3},
	{label = "Chamfer Box", kind = .Chamfer_Box, size = {2, 2, 2}},
	{label = "Half-Cylinder", kind = .Half_Cylinder, size = {2, 2, 2}, param = 16},
	{label = "Custom Mesh", kind = .Custom_Mesh, size = {2, 2, 2}},
}
