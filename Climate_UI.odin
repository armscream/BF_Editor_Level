// Engine/src/Extensions/BF_Editor_Level/Climate_UI.odin
//
// Per-map Climate & Weather section: the authored geography and season that
// condition the procedural weather seed, the resolved normals and today's
// sample preview, plus transient live-preview controls (forced day, forced
// surface cover and a sub-day clock scrub) pushed to the renderer service.
package BF_Editor_Level

import "base:runtime"
import "core:fmt"
import "core:strconv"
import "core:strings"
import Core "../../Core"
import CoreUI "../../Core/UI"

@(private)
CLIMATE_BIOME_NAMES := [Core.CLIMATE_BIOME_COUNT]string{
	"Temperate",
	"Boreal",
	"Tundra",
	"Hot Desert",
	"Cold Desert",
	"Steppe",
	"Mediterranean",
	"Tropical",
	"Savanna",
	"Coastal",
	"Alpine",
	"Wetland",
}
@(private)
CLIMATE_SEASON_NAMES := [Core.CLIMATE_SEASON_COUNT]string{
	"Spring",
	"Summer",
	"Autumn",
	"Winter",
}
@(private)
CLIMATE_PRECIP_NAMES := [6]string{"None", "Rain", "Snow", "Sleet", "Dust", "Hail"}

@(private)
level_build_climate :: proc(parent: u64) {
	body := level_section(parent, .Climate_Weather, false)
	LEVEL.clim_enabled = level_check(
		body, "level.clim.enabled", "Enable weather simulation", &LEVEL_CHECK_STYLE,
		LEVEL.live_climate.weather_enabled,
	)

	level_label_tip(
		body, "level.clim.biome.label", "Biome", &LEVEL_LABEL_STYLE,
		"Base climate profile. Latitude, season and elevation adjust it; the seed only picks a day inside the resulting envelope.",
	)
	biome_items: [Core.CLIMATE_BIOME_COUNT]CoreUI.UI_Widget_String
	level_combo_items(CLIMATE_BIOME_NAMES[:], biome_items[:])
	LEVEL.clim_biome = level_combo(
		body, "level.clim.biome", &LEVEL_CONTROL_STYLE, biome_items[:],
		i32(LEVEL.live_climate.biome),
	)

	level_label_tip(
		body, "level.clim.season.label", "Season", &LEVEL_LABEL_STYLE,
		"Local season; drives the temperature swing and the snow line.",
	)
	season_items: [Core.CLIMATE_SEASON_COUNT]CoreUI.UI_Widget_String
	level_combo_items(CLIMATE_SEASON_NAMES[:], season_items[:])
	LEVEL.clim_season = level_combo(
		body, "level.clim.season", &LEVEL_CONTROL_STYLE, season_items[:],
		i32(LEVEL.live_climate.season),
	)

	LEVEL.clim_season_phase = level_slider_row(
		body, "clim.season_phase", "Season phase",
		CoreUI.UI_Slider_Opts{min = 0, max = 1, value = clamp(LEVEL.live_climate.season_phase, 0, 1), step = 0.01},
	)
	LEVEL.clim_latitude = level_slider_row(
		body, "clim.latitude", "Latitude (deg)",
		CoreUI.UI_Slider_Opts{min = -90, max = 90, value = clamp(LEVEL.live_climate.latitude_deg, -90, 90), step = 1},
	)
	LEVEL.clim_elevation = level_slider_row(
		body, "clim.elevation", "Elevation (m)",
		CoreUI.UI_Slider_Opts{min = 0, max = 8000, value = clamp(LEVEL.live_climate.elevation_m, 0, 8000), step = 10},
	)
	LEVEL.clim_temp_offset = level_slider_row(
		body, "clim.temp_offset", "Temperature offset (C)",
		CoreUI.UI_Slider_Opts{min = -30, max = 30, value = clamp(LEVEL.live_climate.temp_offset_c, -30, 30), step = 0.5},
	)
	LEVEL.clim_precip_bias = level_slider_row(
		body, "clim.precip_bias", "Precipitation bias",
		CoreUI.UI_Slider_Opts{min = -1, max = 1, value = clamp(LEVEL.live_climate.precip_bias, -1, 1), step = 0.01},
	)
	LEVEL.clim_humidity_bias = level_slider_row(
		body, "clim.humidity_bias", "Humidity bias",
		CoreUI.UI_Slider_Opts{min = -1, max = 1, value = clamp(LEVEL.live_climate.humidity_bias, -1, 1), step = 0.01},
	)
	LEVEL.clim_wind_bias = level_slider_row(
		body, "clim.wind_bias", "Wind bias",
		CoreUI.UI_Slider_Opts{min = -1, max = 1, value = clamp(LEVEL.live_climate.wind_bias, -1, 1), step = 0.01},
	)
	LEVEL.clim_dust_bias = level_slider_row(
		body, "clim.dust_bias", "Dust bias",
		CoreUI.UI_Slider_Opts{min = -1, max = 1, value = clamp(LEVEL.live_climate.dust_bias, -1, 1), step = 0.01},
	)
	LEVEL.clim_snow_line = level_slider_row(
		body, "clim.snow_line", "Snow line override (m)",
		CoreUI.UI_Slider_Opts{min = 0, max = 6000, value = clamp(LEVEL.live_climate.snow_line_m, 0, 6000), step = 10},
	)
	LEVEL.clim_world_seed = level_labeled_field(
		body, "clim.world_seed", "World seed", "0",
		"Stable climate stream mixed with the atmosphere day seed so each map gets its own sequence.",
		20,
	)
	LEVEL.clim_reset = level_button_tip(
		body, "level.clim.reset", "Reset climate", &LEVEL_BUTTON_STYLE,
		level_climate_reset_pressed, nil,
		"Clears this map's climate override and returns to engine defaults.",
	)
	LEVEL.clim_status = level_label(body, "level.clim.status", "", &LEVEL_NOTE_STYLE)
	LEVEL.clim_readout = level_label(body, "level.clim.readout", "", &LEVEL_NOTE_STYLE)
	LEVEL.clim_sample = level_label(body, "level.clim.sample", "", &LEVEL_NOTE_STYLE)
	LEVEL.clim_next_day = level_button_tip(
		body, "level.clim.next_day", "Next day", &LEVEL_BUTTON_STYLE,
		level_climate_next_day_pressed, nil,
		"Advances the atmosphere day seed and re-rolls today's weather inside this climate.",
	)

	level_label(body, "level.clim.preview.label", "Live preview (not saved)", &LEVEL_LABEL_STYLE)
	LEVEL.clim_preview_day = level_check_tip(
		body, "level.clim.preview.day", "Force preview day", &LEVEL_CHECK_STYLE,
		LEVEL.live_preview.day_override,
		"Overrides the seeded day drivers below and pushes them to the live viewport.",
	)
	level_label_tip(
		body, "level.clim.preview.precip_type.label", "Forced precipitation", &LEVEL_LABEL_STYLE,
		"Precipitation phase used while the preview day override is on.",
	)
	precip_items: [len(CLIMATE_PRECIP_NAMES)]CoreUI.UI_Widget_String
	level_combo_items(CLIMATE_PRECIP_NAMES[:], precip_items[:])
	LEVEL.clim_preview_precip_type = level_combo(
		body, "level.clim.preview.precip_type", &LEVEL_CONTROL_STYLE, precip_items[:],
		i32(LEVEL.live_preview.precip_type),
	)
	LEVEL.clim_preview_precip = level_slider_row(
		body, "clim.preview.precip", "Forced precip intensity",
		CoreUI.UI_Slider_Opts{min = 0, max = 1, value = LEVEL.live_preview.precip_intensity, step = 0.01},
	)
	LEVEL.clim_preview_overcast = level_slider_row(
		body, "clim.preview.overcast", "Forced overcast",
		CoreUI.UI_Slider_Opts{min = 0, max = 1, value = LEVEL.live_preview.overcast, step = 0.01},
	)
	LEVEL.clim_preview_storm = level_slider_row(
		body, "clim.preview.storm", "Forced storm",
		CoreUI.UI_Slider_Opts{min = 0, max = 1, value = LEVEL.live_preview.storm, step = 0.01},
	)
	LEVEL.clim_preview_wind = level_slider_row(
		body, "clim.preview.wind", "Forced wind (m/s)",
		CoreUI.UI_Slider_Opts{min = 0, max = 60, value = LEVEL.live_preview.wind_speed, step = 0.5},
	)
	LEVEL.clim_preview_wind_dir = level_slider_row(
		body, "clim.preview.wind_dir", "Forced wind direction (rad)",
		CoreUI.UI_Slider_Opts{min = -6.2832, max = 6.2832, value = LEVEL.live_preview.wind_direction, step = 0.01},
	)
	LEVEL.clim_preview_humidity = level_slider_row(
		body, "clim.preview.humidity", "Forced humidity",
		CoreUI.UI_Slider_Opts{min = 0, max = 1, value = LEVEL.live_preview.humidity, step = 0.01},
	)
	LEVEL.clim_preview_dust = level_slider_row(
		body, "clim.preview.dust", "Forced dust",
		CoreUI.UI_Slider_Opts{min = 0, max = 1, value = LEVEL.live_preview.dust, step = 0.01},
	)
	LEVEL.clim_preview_lightning = level_slider_row(
		body, "clim.preview.lightning", "Forced lightning flash",
		CoreUI.UI_Slider_Opts{min = 0, max = 1, value = LEVEL.live_preview.lightning, step = 0.01},
	)

	LEVEL.clim_preview_cover = level_check_tip(
		body, "level.clim.preview.cover", "Force surface cover", &LEVEL_CHECK_STYLE,
		LEVEL.live_preview.cover_override,
		"Overrides the accumulated wetness/snow/dust/puddles on the live viewport instead of waiting for them to build up.",
	)
	LEVEL.clim_preview_wetness = level_slider_row(
		body, "clim.preview.wetness", "Preview wetness",
		CoreUI.UI_Slider_Opts{min = 0, max = Core.WEATHER_WETNESS_MAX, value = LEVEL.live_preview.wetness, step = 0.01},
	)
	LEVEL.clim_preview_snow = level_slider_row(
		body, "clim.preview.snow", "Preview snow cover",
		CoreUI.UI_Slider_Opts{min = 0, max = Core.WEATHER_SNOW_COVER_MAX, value = LEVEL.live_preview.snow_cover, step = 0.01},
	)
	LEVEL.clim_preview_dust_cover = level_slider_row(
		body, "clim.preview.dust_cover", "Preview dust cover",
		CoreUI.UI_Slider_Opts{min = 0, max = Core.WEATHER_DUST_COVER_MAX, value = LEVEL.live_preview.dust_cover, step = 0.01},
	)
	LEVEL.clim_preview_puddles = level_slider_row(
		body, "clim.preview.puddles", "Preview puddles",
		CoreUI.UI_Slider_Opts{min = 0, max = Core.WEATHER_PUDDLE_MAX, value = LEVEL.live_preview.puddles, step = 0.01},
	)

	LEVEL.clim_preview_time = level_check_tip(
		body, "level.clim.preview.time", "Scrub weather clock", &LEVEL_CHECK_STYLE,
		LEVEL.live_preview.time_override,
		"Replaces the live wall-clock weather time so fronts, storm cells and gusts can be scrubbed.",
	)
	LEVEL.clim_preview_time_s = level_slider_row(
		body, "clim.preview.time_s", "Weather time (s)",
		CoreUI.UI_Slider_Opts{min = 0, max = 600, value = LEVEL.live_preview.weather_time_s, step = 1},
	)
	LEVEL.clim_preview_reset = level_button_tip(
		body, "level.clim.preview.reset", "Reset preview", &LEVEL_BUTTON_STYLE,
		level_climate_preview_reset_pressed, nil,
		"Clears the forced preview drivers, surface cover and clock scrub.",
	)
	LEVEL.clim_preview_readout = level_label(body, "level.clim.preview.readout", "", &LEVEL_NOTE_STYLE)

	level_tip(LEVEL.clim_enabled, "Weather simulation off keeps the authored atmosphere exact; climate temperature and snow line still resolve.")
	level_tip(LEVEL.clim_season_phase.slider, "Progress through the season (0 = start, 1 = next season).")
	level_tip(LEVEL.clim_latitude.slider, "Map latitude; lower latitudes warm the mean and narrow the seasonal swing.")
	level_tip(LEVEL.clim_elevation.slider, "Base map elevation; temperature lapses 6.5 C per km.")
	level_tip(LEVEL.clim_temp_offset.slider, "Artistic temperature offset added to the climate mean.")
	level_tip(LEVEL.clim_precip_bias.slider, "Adds to the biome's daily precipitation probability.")
	level_tip(LEVEL.clim_humidity_bias.slider, "Adds to the biome's humidity mean.")
	level_tip(LEVEL.clim_wind_bias.slider, "Adds to the biome's wind factor.")
	level_tip(LEVEL.clim_dust_bias.slider, "Adds to the biome's daily dust/sandstorm probability.")
	level_tip(LEVEL.clim_snow_line.slider, "Absolute snow line in metres; 0 derives it from the climate temperature.")
	level_tip(LEVEL.clim_readout, "Climate normals: mean temperature, snow line, daily precipitation/storm/dust probability and wind factor.")
	level_tip(LEVEL.clim_sample, "Today's seeded sample for the atmosphere day seed with this climate, including any preview override.")
	level_tip(LEVEL.clim_preview_precip.slider, "Precipitation intensity 0..1 while the preview day override is on.")
	level_tip(LEVEL.clim_preview_overcast.slider, "Overcast driver 0..1 while the preview day override is on.")
	level_tip(LEVEL.clim_preview_storm.slider, "Storm driver 0..1 while the preview day override is on.")
	level_tip(LEVEL.clim_preview_wind.slider, "Wind speed in m/s while the preview day override is on.")
	level_tip(LEVEL.clim_preview_wind_dir.slider, "Wind direction in radians; steers fronts, storm cells, drift and precipitation slant.")
	level_tip(LEVEL.clim_preview_humidity.slider, "Humidity driver 0..1 while the preview day override is on.")
	level_tip(LEVEL.clim_preview_dust.slider, "Dust driver 0..1; combined with the forced precipitation phase.")
	level_tip(LEVEL.clim_preview_lightning.slider, "Forces a lightning flash with the preview seed; 0 lets the seeded storm schedule drive it.")
	level_tip(LEVEL.clim_preview_wetness.slider, "Forced live wetness 0..0.92.")
	level_tip(LEVEL.clim_preview_snow.slider, "Forced live snow cover 0..0.85.")
	level_tip(LEVEL.clim_preview_dust_cover.slider, "Forced live dust coat 0..0.55.")
	level_tip(LEVEL.clim_preview_puddles.slider, "Forced live standing water 0..0.70.")
	level_tip(LEVEL.clim_preview_time_s.slider, "Scrubbed weather clock in seconds; drives rain fall, drift, fronts, storms and gusts.")
	level_tip(LEVEL.clim_preview_readout, "Sub-day front/storm-cell modulation at the active camera and the effective forced cover.")
}

@(private)
level_load_climate :: proc() {
	settings := Core.climate_settings_default()
	if LEVEL_DOC_VALUE.has_climate {
		settings = LEVEL_DOC_VALUE.climate
	} else if Core.engine_mapdb_climate_settings(&settings) {
		LEVEL_DOC_VALUE.climate = settings
		LEVEL_DOC_VALUE.has_climate = true
	}
	doc_version := level_doc_version()
	doc_changed := !LEVEL.clim_loaded || LEVEL.clim_doc_version != doc_version
	if doc_changed do LEVEL.clim_readout_valid = false
	LEVEL.live_climate = settings
	LEVEL.clim_loaded = true
	LEVEL.clim_doc_version = doc_version
	level_push_climate(&settings)
	if doc_changed {
		preview := Core.weather_preview_default()
		LEVEL.live_preview = preview
		level_push_climate_preview(&preview)
		level_apply_climate_preview_to_renderer(&preview)
	}
}

@(private)
level_apply_climate_preview_to_renderer :: proc(preview: ^Core.Weather_Preview_Settings) {
	renderer := EXT.renderer
	if renderer == nil || renderer.set_weather_preview_settings == nil do return
	renderer.set_weather_preview_settings(preview)
}

@(private)
level_push_climate :: proc(settings: ^Core.Climate_Settings) {
	level_set_checked(LEVEL.clim_enabled, settings.weather_enabled)
	if idx := i32(settings.biome); idx >= 0 && idx < i32(len(CLIMATE_BIOME_NAMES)) {
		level_set_selected(LEVEL.clim_biome, idx)
	}
	if idx := i32(settings.season); idx >= 0 && idx < i32(len(CLIMATE_SEASON_NAMES)) {
		level_set_selected(LEVEL.clim_season, idx)
	}
	level_set_slider(LEVEL.clim_season_phase.slider, settings.season_phase)
	level_set_slider(LEVEL.clim_latitude.slider, settings.latitude_deg)
	level_set_slider(LEVEL.clim_elevation.slider, settings.elevation_m)
	level_set_slider(LEVEL.clim_temp_offset.slider, settings.temp_offset_c)
	level_set_slider(LEVEL.clim_precip_bias.slider, settings.precip_bias)
	level_set_slider(LEVEL.clim_humidity_bias.slider, settings.humidity_bias)
	level_set_slider(LEVEL.clim_wind_bias.slider, settings.wind_bias)
	level_set_slider(LEVEL.clim_dust_bias.slider, settings.dust_bias)
	level_set_slider(LEVEL.clim_snow_line.slider, settings.snow_line_m)
	level_set_text(LEVEL.clim_world_seed, fmt.tprintf("%v", settings.world_seed))
	level_write_climate_readouts()
	level_sync_climate_status()
}

@(private)
level_push_climate_preview :: proc(preview: ^Core.Weather_Preview_Settings) {
	level_set_checked(LEVEL.clim_preview_day, preview.day_override)
	if idx := i32(preview.precip_type); idx >= 0 && idx < i32(len(CLIMATE_PRECIP_NAMES)) {
		level_set_selected(LEVEL.clim_preview_precip_type, idx)
	}
	level_set_slider(LEVEL.clim_preview_precip.slider, preview.precip_intensity)
	level_set_slider(LEVEL.clim_preview_overcast.slider, preview.overcast)
	level_set_slider(LEVEL.clim_preview_storm.slider, preview.storm)
	level_set_slider(LEVEL.clim_preview_wind.slider, preview.wind_speed)
	level_set_slider(LEVEL.clim_preview_wind_dir.slider, preview.wind_direction)
	level_set_slider(LEVEL.clim_preview_humidity.slider, preview.humidity)
	level_set_slider(LEVEL.clim_preview_dust.slider, preview.dust)
	level_set_slider(LEVEL.clim_preview_lightning.slider, preview.lightning)
	level_set_checked(LEVEL.clim_preview_cover, preview.cover_override)
	level_set_slider(LEVEL.clim_preview_wetness.slider, preview.wetness)
	level_set_slider(LEVEL.clim_preview_snow.slider, preview.snow_cover)
	level_set_slider(LEVEL.clim_preview_dust_cover.slider, preview.dust_cover)
	level_set_slider(LEVEL.clim_preview_puddles.slider, preview.puddles)
	level_set_checked(LEVEL.clim_preview_time, preview.time_override)
	level_set_slider(LEVEL.clim_preview_time_s.slider, preview.weather_time_s)
	level_sync_climate_preview_enabled(preview)
	level_write_climate_preview_slider_readouts(preview)
}

@(private)
level_write_climate_preview_slider_readouts :: proc(preview: ^Core.Weather_Preview_Settings) {
	level_set_text(LEVEL.clim_preview_precip.readout, fmt.tprintf("%.2f", preview.precip_intensity))
	level_set_text(LEVEL.clim_preview_overcast.readout, fmt.tprintf("%.2f", preview.overcast))
	level_set_text(LEVEL.clim_preview_storm.readout, fmt.tprintf("%.2f", preview.storm))
	level_set_text(LEVEL.clim_preview_wind.readout, fmt.tprintf("%.1f m/s", preview.wind_speed))
	level_set_text(LEVEL.clim_preview_wind_dir.readout, fmt.tprintf("%.2f rad", preview.wind_direction))
	level_set_text(LEVEL.clim_preview_humidity.readout, fmt.tprintf("%.2f", preview.humidity))
	level_set_text(LEVEL.clim_preview_dust.readout, fmt.tprintf("%.2f", preview.dust))
	level_set_text(LEVEL.clim_preview_lightning.readout, fmt.tprintf("%.2f", preview.lightning))
	level_set_text(LEVEL.clim_preview_wetness.readout, fmt.tprintf("%.2f", preview.wetness))
	level_set_text(LEVEL.clim_preview_snow.readout, fmt.tprintf("%.2f", preview.snow_cover))
	level_set_text(LEVEL.clim_preview_dust_cover.readout, fmt.tprintf("%.2f", preview.dust_cover))
	level_set_text(LEVEL.clim_preview_puddles.readout, fmt.tprintf("%.2f", preview.puddles))
	level_set_text(LEVEL.clim_preview_time_s.readout, fmt.tprintf("%.1f s", preview.weather_time_s))
}

@(private)
level_sync_climate_preview_enabled :: proc(preview: ^Core.Weather_Preview_Settings) {
	day_on := preview.day_override
	level_set_enabled(LEVEL.clim_preview_precip_type, day_on)
	level_set_enabled(LEVEL.clim_preview_precip.slider, day_on)
	level_set_enabled(LEVEL.clim_preview_overcast.slider, day_on)
	level_set_enabled(LEVEL.clim_preview_storm.slider, day_on)
	level_set_enabled(LEVEL.clim_preview_wind.slider, day_on)
	level_set_enabled(LEVEL.clim_preview_wind_dir.slider, day_on)
	level_set_enabled(LEVEL.clim_preview_humidity.slider, day_on)
	level_set_enabled(LEVEL.clim_preview_dust.slider, day_on)
	level_set_enabled(LEVEL.clim_preview_lightning.slider, day_on)
	cover_on := preview.cover_override
	level_set_enabled(LEVEL.clim_preview_wetness.slider, cover_on)
	level_set_enabled(LEVEL.clim_preview_snow.slider, cover_on)
	level_set_enabled(LEVEL.clim_preview_dust_cover.slider, cover_on)
	level_set_enabled(LEVEL.clim_preview_puddles.slider, cover_on)
	level_set_enabled(LEVEL.clim_preview_time_s.slider, preview.time_override)
}

@(private)
level_write_climate_readouts :: proc(force := false) {
	climate := &LEVEL.live_climate
	preview := &LEVEL.live_preview
	// Skip the day sample and formatted readouts on steady frames; the sub-day
	// status tracks camera movement, so keep refreshing while scrubbing it.
	if !force && !preview.time_override && LEVEL.clim_readout_valid &&
	   LEVEL.clim_readout_climate == climate^ &&
	   LEVEL.clim_readout_preview == preview^ &&
	   LEVEL.clim_readout_atmo == LEVEL.live_atmosphere {
		return
	}
	LEVEL.clim_readout_atmo = LEVEL.live_atmosphere
	LEVEL.clim_readout_climate = climate^
	LEVEL.clim_readout_preview = preview^
	LEVEL.clim_readout_valid = true
	level_set_text(LEVEL.clim_season_phase.readout, fmt.tprintf("%.2f", climate.season_phase))
	level_set_text(LEVEL.clim_latitude.readout, fmt.tprintf("%.1f deg", climate.latitude_deg))
	level_set_text(LEVEL.clim_elevation.readout, fmt.tprintf("%.0f m", climate.elevation_m))
	level_set_text(LEVEL.clim_temp_offset.readout, fmt.tprintf("%+.1f C", climate.temp_offset_c))
	level_set_text(LEVEL.clim_precip_bias.readout, fmt.tprintf("%+.2f", climate.precip_bias))
	level_set_text(LEVEL.clim_humidity_bias.readout, fmt.tprintf("%+.2f", climate.humidity_bias))
	level_set_text(LEVEL.clim_wind_bias.readout, fmt.tprintf("%+.2f", climate.wind_bias))
	level_set_text(LEVEL.clim_dust_bias.readout, fmt.tprintf("%+.2f", climate.dust_bias))
	level_set_text(LEVEL.clim_snow_line.readout, fmt.tprintf("%.0f m", climate.snow_line_m))
	level_write_climate_preview_slider_readouts(preview)

	normals := Core.climate_normals(climate^)
	level_set_text(
		LEVEL.clim_readout,
		fmt.tprintf(
			"Mean %.1f C | Diurnal %.1f C | Snow line %.0f m | Precip %.0f%% | Storm %.0f%% | Dust %.0f%% | Wind x%.2f",
			normals.temp_mean_c, normals.diurnal_range_c, normals.snow_line_m,
			normals.precip_prob * 100.0, normals.storm_prob * 100.0,
			normals.dust_prob * 100.0, normals.wind_scale,
		),
	)
	seeded := Core.weather_day_sample(LEVEL.live_atmosphere, climate^)
	weather := Core.weather_preview_apply(climate^, seeded, preview^)
	precip_name := "None"
	if idx := int(weather.precip_type); idx >= 0 && idx < len(CLIMATE_PRECIP_NAMES) {
		precip_name = CLIMATE_PRECIP_NAMES[idx]
	}
	sample_label := preview.day_override ? "Preview day" : "Day"
	level_set_text(
		LEVEL.clim_sample,
		fmt.tprintf(
			"%s: %.1f C | Dew %.1f | Wind air %.1f C | Wind chill %.1f C | %s %.2f | Storm %.2f | Overcast %.2f | Cloud %.0f m | Vis %.2f | Wind %.1f m/s",
			sample_label,
			weather.ambient_temp_c, weather.dew_point_c, weather.wind_temp_c, weather.wind_chill_c,
			precip_name, weather.precip_intensity, weather.storm_intensity, weather.overcast,
			weather.cloud_base_m, weather.visibility, weather.wind_speed,
		),
	)
	level_write_climate_preview_status(weather, preview^)
}

@(private)
level_write_climate_preview_status :: proc(
	weather: Core.Day_Weather,
	preview: Core.Weather_Preview_Settings,
) {
	status: string
	if preview.time_override {
		cam_pos := [3]f32{}
		view_proj: [16]f32
		_ = Core.engine_renderer_view_projection(&view_proj, &cam_pos)
		time := Core.weather_preview_time(preview, 0.0)
		front := Core.weather_front_at(weather, cam_pos, time)
		cell := Core.weather_storm_cell_at(weather, cam_pos, time)
		mod := Core.weather_precip_modulation(weather, cam_pos, time)
		status = fmt.tprintf(
			"Sub-day t=%.1f s | Front %.2f | Storm cell %.2f | Precip x%.2f",
			time, front, cell, mod,
		)
	} else {
		status = "Live weather clock (enable scrub to preview fronts/storms)"
	}
	if preview.cover_override {
		status = fmt.tprintf(
			"%s | Cover wet %.2f, snow %.2f, dust %.2f, puddles %.2f",
			status, preview.wetness, preview.snow_cover, preview.dust_cover, preview.puddles,
		)
	}
	level_set_text(LEVEL.clim_preview_readout, status)
}

@(private)
level_sync_climate_status :: proc() {
	if LEVEL_DOC_VALUE.has_climate {
		level_set_text(LEVEL.clim_status, "Per-map climate (saved with the map)")
	} else {
		level_set_text(LEVEL.clim_status, "Using engine defaults")
	}
}

@(private)
level_sync_climate :: proc() {
	if !LEVEL.clim_loaded {
		level_load_climate()
		return
	}
	next := LEVEL.live_climate
	next.weather_enabled = level_get_checked(LEVEL.clim_enabled)
	if idx := level_get_selected(LEVEL.clim_biome); idx >= 0 && idx < i32(len(CLIMATE_BIOME_NAMES)) {
		next.biome = Core.Climate_Biome(idx)
	}
	if idx := level_get_selected(LEVEL.clim_season); idx >= 0 && idx < i32(len(CLIMATE_SEASON_NAMES)) {
		next.season = Core.Climate_Season(idx)
	}
	next.season_phase = level_get_slider(LEVEL.clim_season_phase.slider)
	next.latitude_deg = level_get_slider(LEVEL.clim_latitude.slider)
	next.elevation_m = level_get_slider(LEVEL.clim_elevation.slider)
	next.temp_offset_c = level_get_slider(LEVEL.clim_temp_offset.slider)
	next.precip_bias = level_get_slider(LEVEL.clim_precip_bias.slider)
	next.humidity_bias = level_get_slider(LEVEL.clim_humidity_bias.slider)
	next.wind_bias = level_get_slider(LEVEL.clim_wind_bias.slider)
	next.dust_bias = level_get_slider(LEVEL.clim_dust_bias.slider)
	next.snow_line_m = level_get_slider(LEVEL.clim_snow_line.slider)
	if LEVEL.clim_world_seed != 0 {
		seed_buf: [32]u8
		focused := level_focused()
		seed_text := strings.trim_space(level_get_text(LEVEL.clim_world_seed, seed_buf[:]))
		if len(seed_text) == 0 {
			next.world_seed = 0
			if focused != LEVEL.clim_world_seed do level_set_text(LEVEL.clim_world_seed, "0")
		} else if parsed, ok := strconv.parse_u64(seed_text, 10); ok {
			next.world_seed = parsed
		} else if focused != LEVEL.clim_world_seed {
			level_set_text(LEVEL.clim_world_seed, fmt.tprintf("%v", LEVEL.live_climate.world_seed))
		}
	}
	if next != LEVEL.live_climate {
		LEVEL.live_climate = next
		if level_doc_open() {
			_ = Core.engine_mapdb_set_climate_settings(&next)
			LEVEL_DOC_VALUE.climate = next
			LEVEL_DOC_VALUE.has_climate = true
		}
		level_sync_climate_status()
	}

	// Transient preview controls; a fresh toggle seeds the override sliders
	// from the current day so the preview starts matching the authored look.
	preview := LEVEL.live_preview
	day_on := level_get_checked(LEVEL.clim_preview_day)
	if day_on && !preview.day_override {
		seeded := Core.weather_day_sample(LEVEL.live_atmosphere, LEVEL.live_climate)
		preview.overcast = seeded.overcast
		preview.storm = seeded.storm_intensity
		preview.wind_speed = seeded.wind_speed
		preview.wind_direction = seeded.wind_direction
		preview.humidity = seeded.humidity
		preview.dust = seeded.dust_intensity
		preview.precip_type = seeded.precip_type
		preview.precip_intensity = seeded.precip_intensity
		preview.day_override = true
		level_push_climate_preview(&preview)
	} else {
		preview.day_override = day_on
		if idx := level_get_selected(LEVEL.clim_preview_precip_type); idx >= 0 && idx < i32(len(CLIMATE_PRECIP_NAMES)) {
			preview.precip_type = Core.Precip_Type(idx)
		}
		preview.precip_intensity = level_get_slider(LEVEL.clim_preview_precip.slider)
		preview.overcast = level_get_slider(LEVEL.clim_preview_overcast.slider)
		preview.storm = level_get_slider(LEVEL.clim_preview_storm.slider)
		preview.wind_speed = level_get_slider(LEVEL.clim_preview_wind.slider)
		preview.wind_direction = level_get_slider(LEVEL.clim_preview_wind_dir.slider)
		preview.humidity = level_get_slider(LEVEL.clim_preview_humidity.slider)
		preview.dust = level_get_slider(LEVEL.clim_preview_dust.slider)
		preview.lightning = level_get_slider(LEVEL.clim_preview_lightning.slider)
	}
	preview.time_override = level_get_checked(LEVEL.clim_preview_time)
	preview.weather_time_s = level_get_slider(LEVEL.clim_preview_time_s.slider)

	cover_on := level_get_checked(LEVEL.clim_preview_cover)
	if cover_on && !preview.cover_override {
		seeded := Core.weather_day_sample(LEVEL.live_atmosphere, LEVEL.live_climate)
		effective := Core.weather_preview_apply(LEVEL.live_climate, seeded, preview)
		preview.wetness = clamp(effective.precip_accum_rate, 0.0, Core.WEATHER_WETNESS_MAX)
		preview.puddles = clamp(
			effective.rain_intensity * Core.WEATHER_PUDDLE_MAX, 0.0, Core.WEATHER_PUDDLE_MAX)
		preview.snow_cover = clamp(
			effective.snow_cover_equilibrium, 0.0, Core.WEATHER_SNOW_COVER_MAX)
		preview.dust_cover = clamp(
			effective.dust_intensity, 0.0, Core.WEATHER_DUST_COVER_MAX)
		preview.cover_override = true
		level_push_climate_preview(&preview)
	} else {
		preview.cover_override = cover_on
		preview.wetness = level_get_slider(LEVEL.clim_preview_wetness.slider)
		preview.snow_cover = level_get_slider(LEVEL.clim_preview_snow.slider)
		preview.dust_cover = level_get_slider(LEVEL.clim_preview_dust_cover.slider)
		preview.puddles = level_get_slider(LEVEL.clim_preview_puddles.slider)
	}
	if preview != LEVEL.live_preview {
		LEVEL.live_preview = preview
		level_apply_climate_preview_to_renderer(&preview)
	}
	level_sync_climate_preview_enabled(&LEVEL.live_preview)
	// Rewriting the preview every frame keeps it in step with day-seed edits in
	// the Atmosphere section as well as climate edits.
	level_write_climate_readouts()
}

@(private)
level_climate_reset_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	settings := Core.climate_settings_default()
	LEVEL.live_climate = settings
	LEVEL_DOC_VALUE.climate = {}
	LEVEL_DOC_VALUE.has_climate = false
	_ = Core.engine_mapdb_set_climate_settings(nil)
	level_push_climate(&settings)
}

@(private)
level_climate_next_day_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	next := LEVEL.live_atmosphere
	next.day_seed = Core.weather_next_day_seed(next.day_seed)
	LEVEL.live_atmosphere = next
	if level_doc_open() {
		_ = Core.engine_mapdb_set_atmosphere_settings(&next)
		LEVEL_DOC_VALUE.atmosphere = next
		LEVEL_DOC_VALUE.has_atmosphere = true
	}
	if renderer := EXT.renderer; renderer != nil && renderer.set_atmosphere_settings != nil {
		renderer.set_atmosphere_settings(&next)
	}
	if LEVEL.atmo_day_seed != 0 {
		level_set_text(LEVEL.atmo_day_seed, fmt.tprintf("%v", next.day_seed))
	}
	level_write_atmosphere_readouts(&next)
	level_write_climate_readouts()
}

@(private)
level_climate_preview_reset_pressed :: proc "c" (user: rawptr, widget: u64) {
	context = runtime.default_context()
	_ = user
	_ = widget
	preview := Core.weather_preview_default()
	LEVEL.live_preview = preview
	level_push_climate_preview(&preview)
	level_apply_climate_preview_to_renderer(&preview)
	level_write_climate_readouts()
}

@(private)
level_climate_preview_on_deactivate :: proc() {
	preview := Core.weather_preview_default()
	LEVEL.live_preview = preview
	level_apply_climate_preview_to_renderer(&preview)
}
