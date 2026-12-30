// PCG foliage variation-set manifest expansion and tagged model asset helpers.
// A `.bvar` manifest is expanded into ordinary model asset entries at add/load
// time so evaluation, preview, commit and bake keep using flat asset slots.
package BF_Editor_Level

import "core:fmt"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"

import Core "../../Core"
import formats "../../Shared/Asset_Formats"

@(private)
level_pcg_generator_append_asset :: proc(
	generator: ^LEVEL_PCG_GENERATOR,
	asset_id: Core.Asset_ID,
	source: string,
	weight: f32,
	tags: string,
	allocator: mem.Allocator,
) -> int {
	if generator == nil || len(source) == 0 do return -1
	for i in 0 ..< len(generator.assets) {
		if !strings.equal_fold(generator.assets[i].source, source) do continue
		asset := &generator.assets[i]
		if asset_id != Core.ASSET_INVALID do asset.asset_id = asset_id
		if weight > 0 do asset.weight = weight
		if len(tags) > 0 {
			if len(asset.tags) > 0 do delete(asset.tags, allocator)
			asset.tags = strings.clone(tags, allocator)
		}
		level_touch_authoring()
		return i
	}
	if generator.assets == nil {
		generator.assets = make([dynamic]LEVEL_PCG_ASSET, 0, 4, allocator)
	}
	append(&generator.assets, LEVEL_PCG_ASSET {
		asset_id = asset_id,
		source   = strings.clone(source, allocator),
		weight   = weight > 0 ? weight : f32(1),
		tags     = len(tags) > 0 ? strings.clone(tags, allocator) : "",
	})
	level_touch_authoring()
	return len(generator.assets) - 1
}

// level_pcg_variation_manifest_expand resolves a `.bvar` source and appends
// every variant's model(s). Combined variants become one asset; split variants
// add both trunk and branch assets tagged with `part:trunk` / `part:branch`.
@(private)
level_pcg_variation_manifest_expand :: proc(
	generator: ^LEVEL_PCG_GENERATOR,
	source: string,
	weight: f32,
	allocator: mem.Allocator,
) -> (added: int, ok: bool) {
	if generator == nil || len(source) == 0 do return 0, false
	if !strings.equal_fold(filepath.ext(source), formats.FOLIAGE_VARIANTS_EXTENSION) do return 0, false
	path, path_ok := level_pcg_asset_meta_path(source, allocator)
	if !path_ok do return 0, false
	defer delete(path, allocator)
	data, read_err := os.read_entire_file(path, allocator)
	if read_err != nil || len(data) == 0 {
		if data != nil do delete(data, allocator)
		return 0, false
	}
	defer delete(data, allocator)
	set, parsed := formats.foliage_variants_parse(string(data), allocator)
	if !parsed do return 0, false
	defer formats.foliage_variants_destroy(&set, allocator)

	base_weight := weight > 0 ? weight : f32(1)
	for &variant in set.variants {
		entry_weight := variant.weight > 0 ? base_weight * variant.weight : base_weight
		socket_tag := len(variant.sockets) > 0 ? fmt.tprintf(",sockets:%s", variant.sockets) : ""
		if len(variant.combined_source) > 0 {
			tags := variant.tags
			if len(tags) == 0 do tags = fmt.tprintf("variant:%v", variant.id)
			if len(socket_tag) > 0 do tags = fmt.tprintf("%s%s", tags, socket_tag)
			before := len(generator.assets)
			if level_pcg_generator_append_asset(
				generator, Core.ASSET_INVALID, variant.combined_source, entry_weight, tags, allocator,
			) >= 0 && len(generator.assets) > before {
				added += 1
			}
			continue
		}
		prefix := len(variant.tags) > 0 ? fmt.tprintf("%s,", variant.tags) : ""
		trunk_tags := fmt.aprintf("%ssplit,part:trunk,variant:%v%s", prefix, variant.id, socket_tag, allocator = allocator)
		branch_tags := fmt.aprintf("%ssplit,part:branch,variant:%v%s", prefix, variant.id, socket_tag, allocator = allocator)
		before := len(generator.assets)
		if level_pcg_generator_append_asset(
			generator, Core.ASSET_INVALID, variant.trunk_source, entry_weight, trunk_tags, allocator,
		) >= 0 && len(generator.assets) > before {
			added += 1
		}
		before = len(generator.assets)
		if level_pcg_generator_append_asset(
			generator, Core.ASSET_INVALID, variant.branch_source, entry_weight, branch_tags, allocator,
		) >= 0 && len(generator.assets) > before {
			added += 1
		}
		delete(trunk_tags, allocator)
		delete(branch_tags, allocator)
	}
	return added, added > 0
}

// level_pcg_variation_point_verified validates the per-point variation metadata
// written by variation apply against the generator asset list.
level_pcg_variation_point_verified :: proc(
	point: LEVEL_PCG_POINT,
	assets: []LEVEL_PCG_ASSET,
) -> bool {
	if !(.Verified in point.variation_flags) do return false
	if !(.Deterministic in point.variation_flags) do return false
	if point.variation_hash == 0 do return false
	if point.variant_id != point.asset_slot do return false
	if int(point.variant_id) >= len(assets) do return false
	return true
}

// level_pcg_variation_verify_points counts points whose variation metadata is
// present but fails verification. Points without variation metadata are unvaried
// and not counted as unverified.
level_pcg_variation_verify_points :: proc(
	points: []LEVEL_PCG_POINT,
	assets: []LEVEL_PCG_ASSET,
) -> (varied: int, verified: int, unverified: int) {
	for point in points {
		has_metadata := .Verified in point.variation_flags ||
			point.variation_hash != 0 || point.variant_id != 0
		if !has_metadata do continue
		varied += 1
		if level_pcg_variation_point_verified(point, assets) {
			verified += 1
		} else {
			unverified += 1
		}
	}
	return
}
