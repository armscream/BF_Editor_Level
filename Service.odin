// The editor-only Level Authoring Service. BF_Editor_Level registers this vtable
// once; other editor extensions resolve it through the service registry to query
// terrain data without importing the extension package.
package BF_Editor_Level

import "core:math"
import Core "../../Core"

import CoreEditor "../../Core/Editor"
@(private)
LEVEL_SERVICE_STATE :: struct {
	active: bool,
}

@(private)
LEVEL_SERVICE_STATE_VALUE: LEVEL_SERVICE_STATE

@(private)
LEVEL_SERVICE: CoreEditor.Level_Service_ABI

@(private)
level_service_register :: proc(
	ctx: ^Core.Lib_Context,
	api: ^Core.Component_Registration_API,
) -> bool {
	if ctx == nil || api == nil do return false

	LEVEL_SERVICE_STATE_VALUE.active = true
	LEVEL_SERVICE = CoreEditor.Level_Service_ABI {
		instance    = rawptr(&LEVEL_SERVICE_STATE_VALUE),
		api_version = CoreEditor.LEVEL_AUTHORING_SERVICE_VERSION,
		revision    = level_service_revision,
		terrain_height_at = level_service_terrain_height_at,
		terrain_normal_at = level_service_terrain_normal_at,
		terrain_splat_at  = level_service_terrain_splat_at,
		shared_session_host = shared_session_request_host,
		shared_session_join = shared_session_request_join,
		shared_session_stop = shared_session_request_stop,
		shared_session_sync_now = shared_session_request_sync,
		shared_session_status = shared_session_status_query,
		terrain_surface_at  = level_service_terrain_surface_at,
	}
	if !api.add_service(ctx, Core.Service_Registration {
		name     = CoreEditor.LEVEL_AUTHORING_SERVICE_NAME,
		instance = rawptr(&LEVEL_SERVICE),
		destroy  = level_service_destroy,
	}) {
		LEVEL_SERVICE_STATE_VALUE = {}
		LEVEL_SERVICE = {}
		return false
	}
	return true
}

// level_service_destroy is called by the service registry on unload. Clearing
// `active` makes a stale vtable harmless if a caller races teardown.
@(private)
level_service_destroy :: proc(instance: rawptr) {
	_ = instance
	LEVEL_SERVICE_STATE_VALUE.active = false
}

@(private)
level_service_state :: proc(instance: rawptr) -> ^LEVEL_SERVICE_STATE {
	if instance == nil do return nil
	return cast(^LEVEL_SERVICE_STATE)instance
}

@(private)
level_service_revision :: proc(instance: rawptr) -> u64 {
	st := level_service_state(instance)
	if st == nil || !st.active do return 0
	return LEVEL_AUTHORING_REVISION
}

@(private)
level_service_terrain_height_at :: proc(
	instance: rawptr,
	x, z: f32,
	out_height: ^f32,
) -> bool {
	st := level_service_state(instance)
	if st == nil || !st.active || out_height == nil do return false
	if !LEVEL_DOC_VALUE.open do return false

	// Regions never overlap by construction, but if they do the active one wins.
	if height, ok := level_terrain_height_at(&LEVEL_DOC_VALUE.terrain, x, z); ok {
		out_height^ = height
		return true
	}
	for &region in LEVEL_DOC_VALUE.other_terrains {
		if height, ok := level_terrain_height_at(&region, x, z); ok {
			out_height^ = height
			return true
		}
	}
	return false
}

@(private)
level_service_region_normal :: proc(
	terrain: ^LEVEL_TERRAIN,
	x, z: f32,
) -> (normal: [3]f32, ok: bool) {
	if terrain.heights == nil || terrain.cells == 0 || terrain.cell_size <= 0 do return {}, false
	// level_terrain_normal samples a grid corner, so map the world position onto
	// the nearest corner and reject anything outside the heightfield.
	i := int(math.round((x - terrain.origin[0]) / terrain.cell_size))
	j := int(math.round((z - terrain.origin[2]) / terrain.cell_size))
	cells := int(terrain.cells)
	if i < 0 || i > cells || j < 0 || j > cells do return {}, false
	return level_terrain_normal(terrain, i, j), true
}

@(private)
level_service_terrain_normal_at :: proc(
	instance: rawptr,
	x, z: f32,
	out_normal: ^[3]f32,
) -> bool {
	st := level_service_state(instance)
	if st == nil || !st.active || out_normal == nil do return false
	if !LEVEL_DOC_VALUE.open do return false

	if normal, ok := level_service_region_normal(&LEVEL_DOC_VALUE.terrain, x, z); ok {
		out_normal^ = normal
		return true
	}
	for &region in LEVEL_DOC_VALUE.other_terrains {
		if normal, ok := level_service_region_normal(&region, x, z); ok {
			out_normal^ = normal
			return true
		}
	}
	return false
}

@(private)
level_service_terrain_splat_at :: proc(
	instance: rawptr,
	u, v: f32,
	out_weights: ^[4]f32,
) -> bool {
	st := level_service_state(instance)
	if st == nil || !st.active || out_weights == nil do return false
	if !LEVEL_DOC_VALUE.open || LEVEL_DOC_VALUE.terrain.splat.texels == nil do return false

	out_weights^ = level_splat_sample(&LEVEL_DOC_VALUE.terrain.splat, u, v)
	return true
}

@(private)
level_service_region_surface :: proc(
	terrain: ^LEVEL_TERRAIN,
	x, z: f32,
	out: ^Core.Physics_Surface_Sample,
) -> bool {
	if terrain == nil || out == nil do return false
	span := f32(terrain.cells) * terrain.cell_size
	if span <= 0 do return false
	u := (x - terrain.origin[0]) / span
	v := (z - terrain.origin[2]) / span
	if u < 0 || u > 1 || v < 0 || v > 1 do return false
	layer := 0
	if terrain.splat.texels != nil {
		layer = clamp(int(level_splat_layer_at(&terrain.splat, u, v)), 0, LEVEL_SPLAT_CHANNELS - 1)
	}
	softness := clamp(terrain.surface_rules[layer].softness, 0, 1)
	out^ = Core.Physics_Surface_Sample {
		friction_scale     = 1.0,
		rolling_resistance = softness * 0.08,
		sinkage            = softness,
		drag               = softness * 0.02,
		softness           = softness,
		material_id        = u32(layer + 1),
	}
	return true
}

@(private)
level_service_terrain_surface_at :: proc(
	instance: rawptr,
	x, z: f32,
	out: ^Core.Physics_Surface_Sample,
) -> bool {
	st := level_service_state(instance)
	if st == nil || !st.active || out == nil do return false
	if !LEVEL_DOC_VALUE.open do return false
	if level_service_region_surface(&LEVEL_DOC_VALUE.terrain, x, z, out) do return true
	for &region in LEVEL_DOC_VALUE.other_terrains {
		if level_service_region_surface(&region, x, z, out) do return true
	}
	return false
}
