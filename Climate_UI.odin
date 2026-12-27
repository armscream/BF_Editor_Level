// Engine/src/Extensions/BF_Editor_Level/Climate_UI.odin
//
// Per-map Climate & Weather section: the authored geography and season that
// condition the procedural weather seed, plus the resolved normals and today's
// sample preview.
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
CLIMATE_PRECIP_NAMES := [5]string{"None", "Rain", "Snow", "Sleet", "Dust"}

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
	level_tip(LEVEL.clim_sample, "Today's seeded sample for the atmosphere day seed with this climate.")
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
	LEVEL.live_climate = settings
	LEVEL.clim_loaded = true
	LEVEL.clim_doc_version = level_doc_version()
	level_push_climate(&settings)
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
level_write_climate_readouts :: proc() {
	climate := &LEVEL.live_climate
	level_set_text(LEVEL.clim_season_phase.readout, fmt.tprintf("%.2f", climate.season_phase))
	level_set_text(LEVEL.clim_latitude.readout, fmt.tprintf("%.1f deg", climate.latitude_deg))
	level_set_text(LEVEL.clim_elevation.readout, fmt.tprintf("%.0f m", climate.elevation_m))
	level_set_text(LEVEL.clim_temp_offset.readout, fmt.tprintf("%+.1f C", climate.temp_offset_c))
	level_set_text(LEVEL.clim_precip_bias.readout, fmt.tprintf("%+.2f", climate.precip_bias))
	level_set_text(LEVEL.clim_humidity_bias.readout, fmt.tprintf("%+.2f", climate.humidity_bias))
	level_set_text(LEVEL.clim_wind_bias.readout, fmt.tprintf("%+.2f", climate.wind_bias))
	level_set_text(LEVEL.clim_dust_bias.readout, fmt.tprintf("%+.2f", climate.dust_bias))
	level_set_text(LEVEL.clim_snow_line.readout, fmt.tprintf("%.0f m", climate.snow_line_m))

	normals := Core.climate_normals(climate^)
	level_set_text(
		LEVEL.clim_readout,
		fmt.tprintf(
			"Mean %.1f C | Snow line %.0f m | Precip %.0f%% | Storm %.0f%% | Dust %.0f%% | Wind x%.2f",
			normals.temp_mean_c, normals.snow_line_m,
			normals.precip_prob * 100.0, normals.storm_prob * 100.0,
			normals.dust_prob * 100.0, normals.wind_scale,
		),
	)
	weather := Core.weather_day_sample(LEVEL.live_atmosphere, climate^)
	precip_name := "None"
	if idx := int(weather.precip_type); idx >= 0 && idx < len(CLIMATE_PRECIP_NAMES) {
		precip_name = CLIMATE_PRECIP_NAMES[idx]
	}
	level_set_text(
		LEVEL.clim_sample,
		fmt.tprintf(
			"Day: %.1f C | Wind air %.1f C | Wind chill %.1f C | %s %.2f | Storm %.2f | Overcast %.2f",
			weather.ambient_temp_c, weather.wind_temp_c, weather.wind_chill_c,
			precip_name, weather.precip_intensity, weather.storm_intensity, weather.overcast,
		),
	)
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
