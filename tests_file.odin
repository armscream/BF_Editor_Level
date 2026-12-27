// `.blevel` round-trip: path derivation, terrain/splat/brush persistence and
// stable-ID restoration. These mutate package-level document state, so they use
// the service-test mutex.
package BF_Editor_Level

import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:testing"
import Core "../../Core"

import CoreEditor "../../Core/Editor"
@(test)
test_blevel_path_derivation :: proc(t: ^testing.T) {
	path, ok := level_blevel_path("levels/demo.bmap", context.allocator)
	testing.expect(t, ok, "a .bmap path derives a sidecar")
	if ok {
		defer delete(path, context.allocator)
		testing.expect_value(t, filepath.ext(path), ".blevel")
		testing.expect_value(t, filepath.stem(path), "demo")
	}

	_, empty_ok := level_blevel_path("", context.allocator)
	testing.expect(t, !empty_ok, "an empty path has no sidecar")
}

@(test)
test_blevel_roundtrip_terrain_splat_brush :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_allocator := EXT.allocator
	EXT.allocator = context.allocator
	LEVEL_DOC_VALUE = {}
	LEVEL_DOC_VALUE.open = true
	defer {
		level_doc_reset_layers()
		LEVEL_DOC_VALUE = {}
		EXT.allocator = old_allocator
		LEVEL_AUTHORING_REVISION = 0
		LEVEL_NEXT_OBJECT_ID = 0
	}

	terrain := &LEVEL_DOC_VALUE.terrain
	testing.expect(t, level_terrain_reserve(terrain, 4, 2.0, 8.0, {10, 3, 20}))
	testing.expect(t, level_terrain_set(terrain, 0, 0, 9))
	testing.expect(t, level_splat_fill(&terrain.splat, 2))
	testing.expect(t, level_splat_set_layer_name(&terrain.splat, 2, "Rock"))

	// Authored look, region identity and the deformation layer are separate from
	// the rendered heights and must survive the round trip.
	level_terrain_set_material(terrain, "assets/materials/terrain.bmat", {0.2, 0.4, 0.6, 1}, context.allocator)
	level_terrain_set_material_graph(
		terrain, "assets/graphs/terrain/terrain.bgraph", context.allocator,
	)
	terrain.region_id = 42
	terrain.brush_sequence = 7
	terrain.surface_rules[1] = {softness = 0.25, max_depth = 3}
	terrain.heights[1] += 2
	terrain.deltas[1] = 2

	LEVEL_DOC_VALUE.post = Core.Level_Post_Settings {
		exposure_mode = .Manual,
		exposure_ev = 3.5,
		tonemap = .Reinhard,
		bloom = false,
		bloom_strength = 1.2,
		fog_density = 0.02,
		fog_color = {0.4, 0.5, 0.7},
		color_saturation = 1.3,
		color_contrast = 1.1,
		color_brightness = -0.05,
		color_gamma = 0.9,
		color_tint = {1.05, 0.95, 1.0},
		vignette_intensity = 0.3,
		vignette_radius = 0.65,
	}
	LEVEL_DOC_VALUE.has_post = true

	atmosphere := Core.Atmosphere_Settings {
		mode = .Procedural,
		rayleigh = 1.25,
		mie = 0.75,
		ozone = 1.1,
		haze = 0.2,
		sun_intensity = 2.5,
		time_of_day = 7.25,
		sun_azimuth = 0.9,
		ground_albedo = 0.18,
		cloud_time_offset = 125.0,
		wind_direction = 1.3,
		wind_speed = 22.0,
		day_seed = 0x0123456789ABCDEF,
		cloud_layers = {
			{coverage = 0.6, density = 0.8, altitude = 3200.0, speed = 0.4, scale = 1.2, kind = .Stratus},
			{coverage = 0.3, density = 0.4, altitude = 6000.0, speed = 1.1, scale = 0.9, kind = .Altocumulus},
			{coverage = 0.2, density = 0.2, altitude = 9000.0, speed = 1.7, scale = 0.7, kind = .Cirrus},
		},
	}
	LEVEL_DOC_VALUE.atmosphere = atmosphere
	LEVEL_DOC_VALUE.has_atmosphere = true

	volumetric_fog := Core.Volumetric_Fog_Settings {
		enabled = true,
		density_scale = 1.5,
		sun_scatter_scale = 2.0,
		filter_strength = 0.75,
		height_fog_blend = 0.25,
	}
	LEVEL_DOC_VALUE.volumetric_fog = volumetric_fog
	LEVEL_DOC_VALUE.has_volumetric_fog = true

	climate := Core.Climate_Settings {
		biome           = .Coastal,
		season          = .Autumn,
		season_phase    = 0.4,
		latitude_deg    = -33.5,
		elevation_m     = 420.0,
		world_seed      = 0x0123456789ABCDEF,
		temp_offset_c   = 1.5,
		precip_bias     = -0.2,
		humidity_bias   = 0.1,
		wind_bias       = 0.3,
		dust_bias       = 0.05,
		snow_line_m     = 1800.0,
		weather_enabled = false,
	}
	LEVEL_DOC_VALUE.climate = climate
	LEVEL_DOC_VALUE.has_climate = true

	brush_index := level_brush_add_primitive(
		&LEVEL_DOC_VALUE.surface, .Box, {1, 2, 3},
		quaternion(w = 1, x = 0, y = 0, z = 0), {2, 4, 6}, 7, context.allocator,
	)
	testing.expect(t, brush_index >= 0)
	brush_id := LEVEL_DOC_VALUE.surface.brushes[brush_index].id
	LEVEL_DOC_VALUE.surface.brushes[brush_index].hidden = true
	brush := &LEVEL_DOC_VALUE.surface.brushes[brush_index]
	brush.source = strings.clone("models/chair.bmodel", context.allocator)
	testing.expect_value(t, len(brush.faces), 6)
	if len(brush.faces) > 0 {
		brush.faces[0].material = strings.clone("brick", context.allocator)
		brush.faces[0].uv_scale = {2, 3}
		brush.faces[0].uv_offset = {0.25, 0.75}
		brush.faces[0].uv_rotation = 0.5
		brush.faces[0].flags = 2
	}
	testing.expect(t, brush_id != CoreEditor.LEVEL_OBJECT_ID_INVALID)

	dir, dir_err := os.temp_directory(context.allocator)
	if dir_err != nil do testing.fail_now(t, "no temp directory")
	defer delete(dir, context.allocator)
	path, join_err := filepath.join({dir, "bf_editor_level_blevel_test.blevel"}, context.allocator)
	if join_err != nil do testing.fail_now(t, "could not build a temp path")
	defer {
		delete(path, context.allocator)
		_ = os.remove(path)
	}

	testing.expect(t, level_file_save(path), "save")
	level_doc_reset_layers()
	LEVEL_DOC_VALUE.open = true
	testing.expect(t, level_file_load(path), "load")

	testing.expect_value(t, LEVEL_DOC_VALUE.terrain.cells, u32(4))
	testing.expect(t, abs(LEVEL_DOC_VALUE.terrain.cell_size - 2) < 1e-4)
	testing.expect(t, abs(LEVEL_DOC_VALUE.terrain.origin.y - 3) < 1e-4)
	loaded := &LEVEL_DOC_VALUE.terrain
	testing.expect_value(t, loaded.region_id, u64(42))
	testing.expect_value(t, loaded.brush_sequence, u64(7))
	testing.expect(t, abs(loaded.surface_rules[1].softness - 0.25) < 1e-4)
	testing.expect(t, abs(loaded.surface_rules[1].max_depth - 3) < 1e-4)
	testing.expect_value(t, loaded.material, "assets/materials/terrain.bmat")
	testing.expect_value(t, loaded.material_graph, "assets/graphs/terrain/terrain.bgraph")
	testing.expect(t, LEVEL_DOC_VALUE.has_post, "post section round-trips")
	testing.expect_value(t, LEVEL_DOC_VALUE.post.tonemap, Core.Tonemap_Mode.Reinhard)
	testing.expect(t, LEVEL_DOC_VALUE.has_atmosphere, "atmosphere section round-trips")
	testing.expect_value(t, LEVEL_DOC_VALUE.atmosphere, atmosphere)
	testing.expect(t, LEVEL_DOC_VALUE.has_volumetric_fog, "volumetric fog section round-trips")
	testing.expect_value(t, LEVEL_DOC_VALUE.volumetric_fog, volumetric_fog)
	testing.expect(t, LEVEL_DOC_VALUE.has_climate, "climate section round-trips")
	testing.expect_value(t, LEVEL_DOC_VALUE.climate, climate)
	testing.expect_value(t, LEVEL_DOC_VALUE.post.fog_color, [3]f32{0.4, 0.5, 0.7})
	testing.expect_value(t, LEVEL_DOC_VALUE.post.color_saturation, f32(1.3))
	testing.expect_value(t, LEVEL_DOC_VALUE.post.color_contrast, f32(1.1))
	testing.expect_value(t, LEVEL_DOC_VALUE.post.vignette_intensity, f32(0.3))
	testing.expect(t, abs(loaded.base_color[1] - 0.4) < 1e-4)
	if loaded.base != nil && loaded.deltas != nil {
		testing.expect(t, abs(loaded.base[1] - 3) < 1e-4, "the undeformed base round-trips")
		testing.expect(t, abs(loaded.deltas[1] - 2) < 1e-4, "the delta layer round-trips")
		testing.expect(t, abs(loaded.heights[1] - 5) < 1e-4, "heights stay base plus delta")
	} else {
		testing.fail_now(t, "base and delta layers should be restored")
	}
	if height, ok := level_terrain_height_at(&LEVEL_DOC_VALUE.terrain, 10, 20); ok {
		testing.expect(t, abs(height - 9) < 1e-4, "the raised corner round-trips")
	} else {
		testing.fail_now(t, "loaded terrain should sample its origin")
	}
	testing.expect_value(t, len(LEVEL_DOC_VALUE.surface.brushes), 1)
	if len(LEVEL_DOC_VALUE.surface.brushes) == 1 {
		loaded_brush := &LEVEL_DOC_VALUE.surface.brushes[0]
		testing.expect_value(t, loaded_brush.id, brush_id)
		testing.expect_value(t, loaded_brush.param, u32(7))
		testing.expect(t, loaded_brush.hidden, "hidden flag round-trips")
		testing.expect_value(t, loaded_brush.source, "models/chair.bmodel")
		testing.expect_value(t, len(loaded_brush.faces), 6)
		testing.expect_value(t, len(loaded_brush.face_vertices), 24)
		if len(loaded_brush.faces) == 6 {
			face := loaded_brush.faces[0]
			testing.expect_value(t, face.material, "brick")
			testing.expect_value(t, face.uv_scale, [2]f32{2, 3})
			testing.expect_value(t, face.uv_offset, [2]f32{0.25, 0.75})
			testing.expect(t, abs(face.uv_rotation - 0.5) < 1e-5)
			testing.expect_value(t, face.flags, u32(2))
		}
	}
	if LEVEL_DOC_VALUE.terrain.splat.texels != nil {
		weights := level_splat_sample(&LEVEL_DOC_VALUE.terrain.splat, 0.5, 0.5)
		testing.expect_value(t, weights, [4]f32{0, 0, 1, 0})
		testing.expect_value(t, level_splat_layer_name(&LEVEL_DOC_VALUE.terrain.splat, 2), "Rock")
	} else {
		testing.fail_now(t, "splat should round-trip")
	}

	// The persisted counter must not hand out an id that was already used.
	next := level_id_next()
	testing.expect(t, next > brush_id, "the next id follows the loaded counter")
}

@(test)
test_blevel_load_for_bmap_restores_sidecar :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_allocator := EXT.allocator
	old_settings := EXT.settings
	EXT.allocator = context.allocator
	EXT.settings = nil
	LEVEL_DOC_VALUE = {}
	LEVEL_DOC_VALUE.open = true
	defer {
		level_doc_free_path()
		level_doc_reset_layers()
		LEVEL_DOC_VALUE = {}
		EXT.allocator = old_allocator
		EXT.settings = old_settings
		LEVEL_AUTHORING_REVISION = 0
		LEVEL_NEXT_OBJECT_ID = 0
	}

	terrain := &LEVEL_DOC_VALUE.terrain
	testing.expect(t, level_terrain_reserve(terrain, 4, 2.0, 8.0, {10, 3, 20}))
	testing.expect(t, level_terrain_set(terrain, 0, 0, 9))

	dir, dir_err := os.temp_directory(context.allocator)
	if dir_err != nil do testing.fail_now(t, "no temp directory")
	defer delete(dir, context.allocator)
	bmap_path, join_err := filepath.join(
		{dir, "bf_editor_level_bmap_test.bmap"}, context.allocator,
	)
	if join_err != nil do testing.fail_now(t, "could not build a temp path")
	defer delete(bmap_path, context.allocator)
	sidecar, sidecar_ok := level_blevel_path(bmap_path, context.allocator)
	if !sidecar_ok do testing.fail_now(t, "could not derive the sidecar path")
	defer {
		delete(sidecar, context.allocator)
		_ = os.remove(sidecar)
	}

	testing.expect(t, level_file_save(sidecar), "save")
	level_doc_reset_layers()
	LEVEL_DOC_VALUE.open = true
	testing.expect(t, level_file_load_for_bmap(bmap_path, context.allocator), "load")
	testing.expect_value(t, LEVEL_DOC_VALUE.terrain.cells, u32(4))
	testing.expect_value(t, LEVEL_DOC_VALUE.terrain.origin.y, f32(3))
}

@(test)
test_blevel_save_tracks_document_path :: proc(t: ^testing.T) {
	sync.mutex_lock(&TEST_SERVICE_MUTEX)
	defer sync.mutex_unlock(&TEST_SERVICE_MUTEX)

	old_allocator := EXT.allocator
	old_settings := EXT.settings
	EXT.allocator = context.allocator
	EXT.settings = nil
	LEVEL_DOC_VALUE = {}
	LEVEL_DOC_VALUE.open = true
	defer {
		level_doc_free_path()
		level_doc_reset_layers()
		LEVEL_DOC_VALUE = {}
		EXT.allocator = old_allocator
		EXT.settings = old_settings
		LEVEL_AUTHORING_REVISION = 0
		LEVEL_NEXT_OBJECT_ID = 0
	}

	testing.expect(t, level_terrain_reserve(&LEVEL_DOC_VALUE.terrain, 4, 2.0, 8.0, {0, 0, 0}))

	dir, dir_err := os.temp_directory(context.allocator)
	if dir_err != nil do testing.fail_now(t, "no temp directory")
	defer delete(dir, context.allocator)
	bmap_path, join_err := filepath.join(
		{dir, "bf_editor_level_path_test.bmap"}, context.allocator,
	)
	if join_err != nil do testing.fail_now(t, "could not build a temp path")
	defer delete(bmap_path, context.allocator)
	sidecar, sidecar_ok := level_blevel_path(bmap_path, context.allocator)
	if !sidecar_ok do testing.fail_now(t, "could not derive the sidecar path")
	defer {
		delete(sidecar, context.allocator)
		_ = os.remove(sidecar)
	}

	testing.expect(t, level_io_save(nil, raw_data(bmap_path), u32(len(bmap_path))))
	testing.expect(t, strings.equal_fold(LEVEL_DOC_VALUE.path, bmap_path), "save follows the map path")
	testing.expect(t, os.exists(sidecar), "save wrote the sidecar")
}
