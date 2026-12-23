// Level validation checks for the authoring document. The checks stay
// GUI-free and report issues as owned records so the panel and tests can use
// the same list. There is no build pipeline yet: validation is the first step.
package BF_Editor_Level

import "core:fmt"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"
import Core "../../Core"
import CoreEditor "../../Core/Editor"
import mth "../../Core/BF_Math"

LEVEL_VALIDATION_MAX_ISSUES :: 256

LEVEL_VALIDATION_SEVERITY :: enum u8 {
	Info,
	Warning,
	Error,
}

LEVEL_VALIDATION_ISSUE :: struct {
	severity: LEVEL_VALIDATION_SEVERITY,
	code:     string, // owned
	message:  string, // owned
}

LEVEL_VALIDATION_RESULT :: struct {
	issues:        [dynamic]LEVEL_VALIDATION_ISSUE,
	error_count:   int,
	warning_count: int,
	info_count:    int,
}

level_validation_result_free :: proc(
	result: ^LEVEL_VALIDATION_RESULT,
	allocator := context.allocator,
) {
	if result == nil do return
	for &issue in result.issues {
		if len(issue.code) > 0 do delete(issue.code, allocator)
		if len(issue.message) > 0 do delete(issue.message, allocator)
	}
	delete(result.issues)
	result^ = {}
}

@(private)
level_validation_push :: proc(
	result: ^LEVEL_VALIDATION_RESULT,
	severity: LEVEL_VALIDATION_SEVERITY,
	code: string,
	message: string,
	allocator: mem.Allocator,
) {
	if result == nil || len(result.issues) >= LEVEL_VALIDATION_MAX_ISSUES do return
	append(&result.issues, LEVEL_VALIDATION_ISSUE {
		severity = severity,
		code     = strings.clone(code, allocator),
		message  = strings.clone(message, allocator),
	})
	switch severity {
	case .Error:   result.error_count += 1
	case .Warning: result.warning_count += 1
	case .Info:    result.info_count += 1
	}
}

level_validation_has_code :: proc(
	result: ^LEVEL_VALIDATION_RESULT,
	code: string,
) -> bool {
	if result == nil do return false
	for issue in result.issues {
		if issue.code == code do return true
	}
	return false
}

level_validation_summary :: proc(
	result: ^LEVEL_VALIDATION_RESULT,
	allocator := context.temp_allocator,
) -> string {
	if result == nil do return "Validation: not run"
	if len(result.issues) == 0 do return "Validation: OK (no issues)"
	return fmt.aprintf(
		"Validation: %d error(s), %d warning(s), %d info",
		result.error_count, result.warning_count, result.info_count,
		allocator = allocator,
	)
}

@(private)
level_validation_f32_finite :: proc(v: f32) -> bool {
	return v == v && abs(v) <= 1e30
}

@(private)
level_validation_entity_exists :: proc(entity_index: u32) -> bool {
	svc := EXT.mapdb
	if svc == nil || svc.get_entity == nil do return true
	if svc.has_map != nil && !svc.has_map() do return true
	info: Core.Map_DB_Entity_Info
	return svc.get_entity(entity_index, &info).error == .None
}

@(private)
level_validation_asset_path_exists :: proc(source: string) -> bool {
	if len(source) == 0 do return false
	if filepath.is_abs(source) do return os.exists(source)
	ps := EXT.settings
	if ps == nil || len(ps.asset_root_absolute) == 0 do return true
	joined, err := filepath.join({ps.asset_root_absolute, source}, context.temp_allocator)
	if err != nil do return true
	return os.exists(joined)
}

@(private)
level_validation_graph_exists :: proc(
	graph_path: string,
	allocator: mem.Allocator,
) -> (exists: bool, resolved: string) {
	if len(graph_path) == 0 do return false, ""
	resolved = level_pcg_resolve_graph_path(graph_path, allocator)
	if len(resolved) == 0 do return false, ""
	return os.exists(resolved), resolved
}

@(private)
level_validation_check_terrain :: proc(
	result: ^LEVEL_VALIDATION_RESULT,
	allocator: mem.Allocator,
) {
	for region_index in 0 ..< level_terrain_region_count() {
		region := level_terrain_region_at(region_index)
		if region == nil do continue
		label := level_terrain_region_display_name(region)
		if region.cells == 0 {
			if region.source_tiled || len(region.source) > 0 || len(region.material) > 0 ||
			   len(region.material_graph) > 0 {
				level_validation_push(
					result, .Warning, "terrain_empty",
					fmt.tprintf("terrain %s has settings but no cells", label),
					allocator,
				)
			}
			continue
		}
		if !(region.cell_size > 0) || region.cell_size != region.cell_size {
			level_validation_push(
				result, .Error, "terrain_cell_size",
				fmt.tprintf("terrain %s has invalid cell size %v", label, region.cell_size),
				allocator,
			)
		}
		expected := u64(region.cells + 1) * u64(region.cells + 1)
		if !region.source_tiled {
			if len(region.heights) != int(expected) ||
			   len(region.base) != int(expected) ||
			   len(region.deltas) != int(expected) {
				level_validation_push(
					result, .Error, "terrain_dimensions",
					fmt.tprintf(
						"terrain %s sample layers do not match %d cells (heights %d, base %d, deltas %d)",
						label, region.cells, len(region.heights), len(region.base), len(region.deltas),
					),
					allocator,
				)
			}
			bad_sample := -1
			for height, i in region.heights {
				if height != height || abs(height) > 1e30 {
					bad_sample = i
					break
				}
			}
			if bad_sample >= 0 {
				level_validation_push(
					result, .Error, "terrain_heights",
					fmt.tprintf(
						"terrain %s sample %d is not a finite height", label, bad_sample,
					),
					allocator,
				)
			}
		}
		if len(region.material_graph) > 0 {
			exists, _ := level_validation_graph_exists(
				region.material_graph, context.temp_allocator,
			)
			if !exists {
				level_validation_push(
					result, .Warning, "terrain_graph_missing",
					fmt.tprintf(
						"terrain %s material graph is missing: %s",
						label, region.material_graph,
					),
					allocator,
				)
			}
		}
		if len(region.splat_layer_asset) > 0 {
			resolved := level_slayer_resolve_path(region.splat_layer_asset, allocator)
			missing := !os.exists(resolved)
			delete(resolved, allocator)
			if missing {
				level_validation_push(
					result, .Warning, "terrain_slayer_missing",
					fmt.tprintf(
						"terrain %s splat layer asset is missing: %s",
						label, region.splat_layer_asset,
					),
					allocator,
				)
			}
		}
	}
}

@(private)
level_validation_check_splines :: proc(
	result: ^LEVEL_VALIDATION_RESULT,
	allocator: mem.Allocator,
) {
	for &spline in LEVEL_DOC_VALUE.splines {
		label := spline.label
		if len(label) == 0 {
			label = fmt.tprintf("Spline #%v", u64(spline.id))
		}
		count := len(spline.points)
		if count < 2 || (spline.closed && count < 3) {
			level_validation_push(
				result, .Error, "spline_too_few_points",
				fmt.tprintf("spline %s has %d point(s)", label, count),
				allocator,
			)
			if count < 2 do continue
		}
		spans := level_spline_span_count(&spline)
		for span in 0 ..< spans {
			p0, c0, c1, p1, a, b, ok := level_spline_span_controls(&spline, span)
			if !ok do continue
			eps := f32(1e-5)
			degenerate :=
				mth.vec3_len(p1 - p0) <= eps &&
				mth.vec3_len(c0 - p0) <= eps &&
				mth.vec3_len(c1 - p1) <= eps
			if !degenerate do continue
			level_validation_push(
				result, .Warning, "spline_degenerate_segment",
				fmt.tprintf(
					"spline %s segment %d (points %d-%d) is degenerate",
					label, span, a, b,
				),
				allocator,
			)
		}
	}
}

@(private)
level_validation_check_spline_branches :: proc(
	result: ^LEVEL_VALIDATION_RESULT,
	allocator: mem.Allocator,
) {
	branches := LEVEL_DOC_VALUE.spline_branches[:]
	splines := LEVEL_DOC_VALUE.splines[:]
	for branch, index in branches {
		if level_spline_branch_duplicate_id(branches, branch.id, index) ||
		   branch.id == CoreEditor.LEVEL_OBJECT_ID_INVALID {
			level_validation_push(
				result, .Error, "spline_branch_invalid_id",
				fmt.tprintf("spline branch %d has an invalid or duplicate ID", index),
				allocator,
			)
		}
		from_index := level_spline_list_index_by_id(splines, branch.from_spline)
		to_index := level_spline_list_index_by_id(splines, branch.to_spline)
		if from_index < 0 {
			level_validation_push(
				result, .Error, "spline_branch_missing_spline",
				fmt.tprintf(
					"spline branch #%v from spline #%v does not exist",
					u64(branch.id), u64(branch.from_spline),
				),
				allocator,
			)
		}
		if to_index < 0 {
			level_validation_push(
				result, .Error, "spline_branch_missing_spline",
				fmt.tprintf(
					"spline branch #%v to spline #%v does not exist",
					u64(branch.id), u64(branch.to_spline),
				),
				allocator,
			)
		}
		from_valid := from_index >= 0 && branch.from_point >= 0 &&
		              branch.from_point < len(splines[from_index].points)
		to_valid := to_index >= 0 && branch.to_point >= 0 &&
		            branch.to_point < len(splines[to_index].points)
		if from_index >= 0 && !from_valid {
			level_validation_push(
				result, .Error, "spline_branch_point_out_of_range",
				fmt.tprintf(
					"spline branch #%v from point %d is out of range on spline #%v",
					u64(branch.id), branch.from_point, u64(branch.from_spline),
				),
				allocator,
			)
		}
		if to_index >= 0 && !to_valid {
			level_validation_push(
				result, .Error, "spline_branch_point_out_of_range",
				fmt.tprintf(
					"spline branch #%v to point %d is out of range on spline #%v",
					u64(branch.id), branch.to_point, u64(branch.to_spline),
				),
				allocator,
			)
		}
		if from_valid && to_valid {
			if branch.from_spline == branch.to_spline && branch.from_point == branch.to_point {
				level_validation_push(
					result, .Error, "spline_branch_self",
					fmt.tprintf("spline branch #%v links point %d to itself", u64(branch.id), branch.from_point),
					allocator,
				)
				continue
			}
			for previous, previous_index in branches {
				if previous_index >= index do break
				same := previous.from_spline == branch.from_spline &&
				        previous.from_point == branch.from_point &&
				        previous.to_spline == branch.to_spline &&
				        previous.to_point == branch.to_point
				reverse := previous.from_spline == branch.to_spline &&
				           previous.from_point == branch.to_point &&
				           previous.to_spline == branch.from_spline &&
				           previous.to_point == branch.from_point
				if same || reverse {
					level_validation_push(
						result, .Warning, "spline_branch_duplicate",
						fmt.tprintf(
							"spline branch #%v duplicates branch #%v",
							u64(branch.id), u64(previous.id),
						),
						allocator,
					)
					break
				}
			}
			from_world := level_spline_point_world(
				&splines[from_index], splines[from_index].points[branch.from_point],
			)
			to_world := level_spline_point_world(
				&splines[to_index], splines[to_index].points[branch.to_point],
			)
			if mth.vec3_len(from_world - to_world) > 1e-3 {
				level_validation_push(
					result, .Warning, "spline_branch_endpoint_gap",
					fmt.tprintf(
						"spline branch #%v endpoints are not welded (gap %.3f m)",
						u64(branch.id), mth.vec3_len(from_world - to_world),
					),
					allocator,
				)
			}
		}
	}
}

@(private)
level_validation_check_generator_assets :: proc(
	result: ^LEVEL_VALIDATION_RESULT,
	generator: ^LEVEL_PCG_GENERATOR,
	label: string,
	allocator: mem.Allocator,
) {
	db := Core.engine_asset_db()
	db_valid := Core.asset_db_is_valid(db)
	for asset in generator.assets {
		if len(asset.source) == 0 {
			level_validation_push(
				result, .Error, "pcg_asset_source_empty",
				fmt.tprintf("generator %s has a model asset with no source", label),
				allocator,
			)
		} else {
			if !level_validation_asset_path_exists(asset.source) {
				level_validation_push(
					result, .Warning, "pcg_asset_source_missing",
					fmt.tprintf(
						"generator %s asset source is missing: %s", label, asset.source,
					),
					allocator,
				)
			}
			if !(asset.weight > 0) || asset.weight != asset.weight {
				level_validation_push(
					result, .Warning, "pcg_asset_weight",
					fmt.tprintf(
						"generator %s asset %s has invalid weight %v",
						label, asset.source, asset.weight,
					),
					allocator,
				)
			}
		}
		if asset.asset_id != Core.ASSET_INVALID && db_valid {
			record := Core.asset_get(db, asset.asset_id)
			if record == nil {
				level_validation_push(
					result, .Warning, "pcg_asset_id_stale",
					fmt.tprintf(
						"generator %s asset %s points at stale Asset_ID %v",
						label, asset.source, u32(asset.asset_id),
					),
					allocator,
				)
			} else if record.state == .Failed {
				level_validation_push(
					result, .Error, "pcg_asset_failed",
					fmt.tprintf(
						"generator %s asset %s failed to load: %s",
						label, asset.source, record.error,
					),
					allocator,
				)
			}
		}
	}
}

@(private)
level_validation_check_generators :: proc(
	result: ^LEVEL_VALIDATION_RESULT,
	allocator: mem.Allocator,
) {
	for &generator in LEVEL_DOC_VALUE.generators {
		label := level_pcg_generator_label(&generator, context.temp_allocator)
		exists, resolved := level_validation_graph_exists(
			generator.graph_path, context.temp_allocator,
		)
		if len(generator.graph_path) == 0 {
			level_validation_push(
				result, .Error, "pcg_graph_path_empty",
				fmt.tprintf("generator %s has no graph path", label),
				allocator,
			)
		} else if !exists {
			level_validation_push(
				result, .Error, "pcg_graph_missing",
				fmt.tprintf(
					"generator %s graph file is missing: %s (%s)",
					label, generator.graph_path,
					len(resolved) > 0 ? resolved : "unresolved",
				),
				allocator,
			)
		}
		if generator.graph_version == 0 || generator.graph_version > 1 {
			level_validation_push(
				result, .Warning, "pcg_graph_version",
				fmt.tprintf(
					"generator %s uses unsupported graph version %d",
					label, generator.graph_version,
				),
				allocator,
			)
		}
		for ref in generator.input_refs {
			if ref.kind != .Spline do continue
			if level_spline_index_by_id(ref.object_id) < 0 {
				level_validation_push(
					result, .Error, "pcg_spline_input_missing",
					fmt.tprintf(
						"generator %s references missing spline #%v", label, u64(ref.object_id),
					),
					allocator,
				)
			}
		}
		if generator.output_policy == .Bake_Assets && len(generator.assets) == 0 {
			level_validation_push(
				result, .Warning, "pcg_bake_no_assets",
				fmt.tprintf(
					"generator %s uses Bake_Assets but has no model assets to bake",
					label,
				),
				allocator,
			)
		}
		for committed in generator.committed {
			if committed.stable_id == CoreEditor.LEVEL_OBJECT_ID_INVALID {
				level_validation_push(
					result, .Error, "pcg_committed_id_invalid",
					fmt.tprintf("generator %s has a committed entity with no stable ID", label),
					allocator,
				)
			}
			if !level_validation_entity_exists(committed.entity_index) {
				level_validation_push(
					result, .Error, "pcg_committed_entity_stale",
					fmt.tprintf(
						"generator %s committed mapping points at missing/recycled entity %d",
						label, committed.entity_index,
					),
					allocator,
				)
			}
		}
		for override in generator.overrides {
			matched := false
			for committed in generator.committed {
				if committed.stable_id == override.stable_id {
					matched = true
					break
				}
			}
			if !matched {
				level_validation_push(
					result, .Warning, "pcg_override_orphan",
					fmt.tprintf(
						"generator %s has a manual override for uncommitted point #%v",
						label, u64(override.stable_id),
					),
					allocator,
				)
			}
		}
		level_validation_check_generator_assets(result, &generator, label, allocator)
	}
}

@(private)
level_validation_check_prefabs :: proc(
	result: ^LEVEL_VALIDATION_RESULT,
	allocator: mem.Allocator,
) {
	for &instance in LEVEL_DOC_VALUE.prefabs {
		label := level_prefab_instance_label(&instance, context.temp_allocator)
		if len(instance.source) == 0 {
			level_validation_push(
				result, .Error, "prefab_source_empty",
				fmt.tprintf("prefab instance %s has no source path", label),
				allocator,
			)
		} else {
			resolved := level_prefab_source_resolve(
				instance.source, context.temp_allocator,
			)
			if len(resolved) == 0 || !os.exists(resolved) {
				level_validation_push(
					result, .Error, "prefab_source_missing",
					fmt.tprintf(
						"prefab instance %s source file is missing: %s",
						label, instance.source,
					),
					allocator,
				)
			}
		}
		for axis in 0 ..< 3 {
			scale := instance.transform.scale[axis]
			if !(abs(scale) > 1e-5) || scale != scale {
				level_validation_push(
					result, .Warning, "prefab_scale_zero",
					fmt.tprintf(
						"prefab instance %s has a zero/invalid scale component", label,
					),
					allocator,
				)
				break
			}
		}
		for override, override_index in instance.overrides {
			if override.node_id == 0 {
				level_validation_push(
					result, .Error, "prefab_override_id_invalid",
					fmt.tprintf("prefab instance %s has an override with an invalid node id", label),
					allocator,
				)
			}
			for earlier in 0 ..< override_index {
				other := instance.overrides[earlier]
				if other.node_id == override.node_id && other.kind == override.kind {
					level_validation_push(
						result, .Error, "prefab_override_duplicate",
						fmt.tprintf(
							"prefab instance %s has duplicate %v overrides for node #%v",
							label, override.kind, u64(override.node_id),
						),
						allocator,
					)
					break
				}
			}
			if override.kind == .Bounds && override.has_bounds {
				valid := true
				for axis in 0 ..< 3 {
					lo := override.bounds.min[axis]
					hi := override.bounds.max[axis]
					if !level_validation_f32_finite(lo) || !level_validation_f32_finite(hi) || lo > hi {
						valid = false
					}
				}
				if !valid {
					level_validation_push(
						result, .Error, "prefab_override_bounds_invalid",
						fmt.tprintf(
							"prefab instance %s Bounds override for node #%v is non-finite or min > max",
							label, u64(override.node_id),
						),
						allocator,
					)
				}
			}
			if override.kind == .Light && override.has_light {
				light := override.light
				valid := level_validation_f32_finite(light.intensity) &&
					level_validation_f32_finite(light.range) &&
					level_validation_f32_finite(light.inner_cone) &&
					level_validation_f32_finite(light.outer_cone) &&
					light.intensity >= 0 && light.range >= 0 &&
					light.inner_cone >= 0 && light.outer_cone >= 0
				for axis in 0 ..< 3 {
					if !level_validation_f32_finite(light.color[axis]) do valid = false
				}
				if !valid {
					level_validation_push(
						result, .Error, "prefab_override_light_invalid",
						fmt.tprintf(
							"prefab instance %s Light override for node #%v has non-finite or negative values",
							label, u64(override.node_id),
						),
						allocator,
					)
				}
			}
		}
		if len(instance.overrides) > 0 && len(instance.source) > 0 {
			resolved := level_prefab_source_resolve(instance.source, context.temp_allocator)
			if len(resolved) > 0 && os.exists(resolved) {
				prefab, loaded := prefab_load(resolved, allocator)
				if loaded {
					defer prefab_destroy(&prefab)
					for override in instance.overrides {
						found := false
						for node in prefab.nodes {
							if node.id == override.node_id {
								found = true
								break
							}
						}
						if !found {
							level_validation_push(
								result, .Error, "prefab_override_node_missing",
								fmt.tprintf(
									"prefab instance %s override references missing node #%v",
									label, u64(override.node_id),
								),
								allocator,
							)
						}
					}
				}
			}
		}
		for entry in instance.entities {
			if entry.stable_id == CoreEditor.LEVEL_OBJECT_ID_INVALID {
				level_validation_push(
					result, .Error, "prefab_entity_id_invalid",
					fmt.tprintf("prefab instance %s has a mapping with no stable ID", label),
					allocator,
				)
			}
			if !level_validation_entity_exists(entry.entity_index) {
				level_validation_push(
					result, .Error, "prefab_entity_stale",
					fmt.tprintf(
						"prefab instance %s mapping points at missing/recycled entity %d",
						label, entry.entity_index,
					),
					allocator,
				)
			}
		}
	}
}

@(private)
level_validation_check_sockets :: proc(
	result: ^LEVEL_VALIDATION_RESULT,
	allocator: mem.Allocator,
) {
	for &socket, index in LEVEL_DOC_VALUE.sockets {
		label := level_socket_label(&socket, context.temp_allocator)
		if socket.id == CoreEditor.LEVEL_OBJECT_ID_INVALID {
			level_validation_push(
				result, .Error, "socket_id_invalid",
				fmt.tprintf("socket %s has an invalid id", label),
				allocator,
			)
		}
		for earlier in 0 ..< index {
			if LEVEL_DOC_VALUE.sockets[earlier].id == socket.id {
				level_validation_push(
					result, .Error, "socket_id_duplicate",
					fmt.tprintf("socket %s duplicates id #%v", label, u64(socket.id)),
					allocator,
				)
				break
			}
		}
		if !level_socket_owner_exists(socket.owner) {
			level_validation_push(
				result, .Warning, "socket_owner_missing",
				fmt.tprintf(
					"socket %s owner #%v is not a primitive, spline, generator or prefab instance",
					label, u64(socket.owner),
				),
				allocator,
			)
		}
		if !level_socket_self_valid(&socket) {
			level_validation_push(
				result, .Warning, "socket_scale_invalid",
				fmt.tprintf("socket %s has invalid scale or scale limits", label),
				allocator,
			)
		}
		if socket.angle_limit_deg != socket.angle_limit_deg || socket.angle_limit_deg < 0 {
			level_validation_push(
				result, .Error, "socket_angle_invalid",
				fmt.tprintf(
					"socket %s has invalid angle limit %v", label, socket.angle_limit_deg,
				),
				allocator,
			)
		}
		if socket.scale_min > 0 && socket.scale_max > 0 && socket.scale_min > socket.scale_max {
			level_validation_push(
				result, .Error, "socket_scale_bounds_invalid",
				fmt.tprintf(
					"socket %s scale min %v exceeds max %v",
					label, socket.scale_min, socket.scale_max,
				),
				allocator,
			)
		}
		conflict :: proc(a, b: string) -> bool {
			if len(a) == 0 || len(b) == 0 do return false
			ctx := LEVEL_SOCKET_RULE_CHECK{rule = b}
			_ = level_socket_tokens_foreach(a, &ctx, level_socket_rule_check_token)
			return ctx.match
		}
		if conflict(socket.accept_tags, socket.reject_tags) {
			level_validation_push(
				result, .Warning, "socket_rules_conflict",
				fmt.tprintf("socket %s accepts and rejects the same category/tag", label),
				allocator,
			)
		}
	}
}

@(private)
level_validation_check_layers :: proc(
	result: ^LEVEL_VALIDATION_RESULT,
	allocator: mem.Allocator,
) {
	for &layer, index in LEVEL_DOC_VALUE.layers {
		label := level_layer_label(&layer, context.temp_allocator)
		if layer.id == CoreEditor.LEVEL_OBJECT_ID_INVALID {
			level_validation_push(
				result, .Error, "layer_id_invalid",
				fmt.tprintf("layer %s has an invalid id", label),
				allocator,
			)
		}
		for earlier in 0 ..< index {
			if LEVEL_DOC_VALUE.layers[earlier].id == layer.id {
				level_validation_push(
					result, .Error, "layer_id_duplicate",
					fmt.tprintf("layer %s duplicates id #%v", label, u64(layer.id)),
					allocator,
				)
				break
			}
		}
		for member, member_index in layer.members {
			if !level_layer_object_exists(member) {
				level_validation_push(
					result, .Warning, "layer_member_missing",
					fmt.tprintf(
						"layer %s references missing authoring object #%v", label, u64(member),
					),
					allocator,
				)
			}
			for earlier in 0 ..< member_index {
				if layer.members[earlier] == member {
					level_validation_push(
						result, .Warning, "layer_member_duplicate",
						fmt.tprintf(
							"layer %s lists authoring object #%v more than once", label, u64(member),
						),
						allocator,
					)
					break
				}
			}
			for other_layer, other_index in LEVEL_DOC_VALUE.layers {
				if other_index <= index do continue
				for other_member in other_layer.members {
					if other_member == member {
						level_validation_push(
							result, .Warning, "layer_member_multiple",
							fmt.tprintf(
								"authoring object #%v is assigned to multiple layers",
								u64(member),
							),
							allocator,
						)
						break
					}
				}
			}
		}
		for member, member_index in layer.entity_members {
			if level_layer_mapdb_has_map() && !level_layer_entity_member_valid(member) {
				level_validation_push(
					result, .Warning, "layer_entity_missing",
					fmt.tprintf(
						"layer %s references missing or recycled entity #%d (%s)",
						label, member.entity_index, member.name,
					),
					allocator,
				)
			}
			for earlier in 0 ..< member_index {
				if layer.entity_members[earlier].entity_index == member.entity_index {
					level_validation_push(
						result, .Warning, "layer_entity_duplicate",
						fmt.tprintf(
							"layer %s lists entity #%d more than once",
							label, member.entity_index,
						),
						allocator,
					)
					break
				}
			}
			for other_layer, other_index in LEVEL_DOC_VALUE.layers {
				if other_index <= index do continue
				for other_member in other_layer.entity_members {
					if other_member.entity_index == member.entity_index {
						level_validation_push(
							result, .Warning, "layer_entity_multiple",
							fmt.tprintf(
								"entity #%d is assigned to multiple layers",
								member.entity_index,
							),
							allocator,
						)
						break
					}
				}
			}
		}
	}
}

@(private)
level_validation_check_mapdb :: proc(
	result: ^LEVEL_VALIDATION_RESULT,
	allocator: mem.Allocator,
) {
	svc := EXT.mapdb
	if svc == nil || svc.roots == nil || svc.children == nil || svc.get_entity == nil do return
	if svc.has_map != nil && !svc.has_map() do return

	root_count := svc.roots(nil, 0)
	if root_count == 0 do return
	roots := make([]u32, root_count, context.temp_allocator)
	defer delete(roots, context.temp_allocator)
	filled := svc.roots(raw_data(roots), u32(len(roots)))
	if filled < u32(len(roots)) do roots = roots[:filled]

	db := Core.engine_asset_db()
	db_valid := Core.asset_db_is_valid(db)

	stack := make([dynamic]u32, 0, 64, context.temp_allocator)
	defer delete(stack)
	visited := 0
	append(&stack, ..roots)
	for len(stack) > 0 && visited < 8192 {
		entity := pop(&stack)
		visited += 1
		info: Core.Map_DB_Entity_Info
		if svc.get_entity(entity, &info).error != .None do continue

		name := "entity"
		if info.name_length > 0 && info.name != nil {
			name = string(info.name[:info.name_length])
		}
		source := ""
		if info.asset_source_length > 0 && info.asset_source != nil {
			source = string(info.asset_source[:info.asset_source_length])
		}
		if len(source) == 0 && info.has_render_model && info.model_length > 0 {
			level_validation_push(
				result, .Warning, "mapdb_asset_source_missing",
				fmt.tprintf(
					"entity %s (%d) has a render model but no persistent asset source",
					name, entity,
				),
				allocator,
			)
		}
		if db_valid {
			if len(source) > 0 && info.asset_id == Core.ASSET_INVALID {
				level_validation_push(
					result, .Warning, "mapdb_asset_id_missing",
					fmt.tprintf(
						"entity %s (%d) asset source %s has no Asset_ID",
						name, entity, source,
					),
					allocator,
				)
			}
			if info.asset_id != Core.ASSET_INVALID {
				record := Core.asset_get(db, info.asset_id)
				if record == nil {
					level_validation_push(
						result, .Warning, "mapdb_asset_id_stale",
						fmt.tprintf(
							"entity %s (%d) references stale Asset_ID %v",
							name, entity, u32(info.asset_id),
						),
						allocator,
					)
				} else if record.state == .Failed {
					level_validation_push(
						result, .Error, "mapdb_asset_failed",
						fmt.tprintf(
							"entity %s (%d) asset %s failed to load: %s",
							name, entity, record.source, record.error,
						),
						allocator,
					)
				}
			}
		}
		if len(source) > 0 && !level_validation_asset_path_exists(source) {
			level_validation_push(
				result, .Warning, "mapdb_asset_source_file_missing",
				fmt.tprintf(
					"entity %s (%d) asset source file is missing: %s",
					name, entity, source,
				),
				allocator,
			)
		}

		child_count := svc.children(entity, nil, 0)
		if child_count == 0 do continue
		children := make([]u32, min(child_count, u32(1024)), context.temp_allocator)
		filled_children := svc.children(entity, raw_data(children), u32(len(children)))
		if filled_children < u32(len(children)) do children = children[:filled_children]
		append(&stack, ..children)
	}
}

// level_validate_document checks the open authoring document and MapDB
// references. Assets, graph files and prefab sources are verified on disk when
// their roots are known, and committed mappings are checked against MapDB.
level_validate_document :: proc(
	allocator := context.allocator,
) -> LEVEL_VALIDATION_RESULT {
	result := LEVEL_VALIDATION_RESULT {
		issues = make([dynamic]LEVEL_VALIDATION_ISSUE, 0, 8, allocator),
	}
	level_validation_check_terrain(&result, allocator)
	level_validation_check_splines(&result, allocator)
	level_validation_check_spline_branches(&result, allocator)
	level_validation_check_generators(&result, allocator)
	level_validation_check_prefabs(&result, allocator)
	level_validation_check_sockets(&result, allocator)
	level_validation_check_layers(&result, allocator)
	level_validation_check_mapdb(&result, allocator)
	return result
}

// level_validation_report formats every issue one per line for the terminal.
level_validation_report :: proc(
	result: ^LEVEL_VALIDATION_RESULT,
	allocator := context.temp_allocator,
) -> string {
	builder: strings.Builder
	strings.builder_init(&builder, 0, max(len(result.issues), 1) * 64, allocator)
	if len(result.issues) == 0 {
		strings.write_string(&builder, "validation: OK (no issues)\n")
		return strings.to_string(builder)
	}
	fmt.sbprintfln(
		&builder, "validation: %d error(s), %d warning(s), %d info",
		result.error_count, result.warning_count, result.info_count,
	)
	for issue in result.issues {
		prefix := "INFO"
		switch issue.severity {
		case .Error:   prefix = "ERROR"
		case .Warning: prefix = "WARN"
		case .Info:    prefix = "INFO"
		}
		fmt.sbprintfln(&builder, "  [%s] %s: %s", prefix, issue.code, issue.message)
	}
	return strings.to_string(builder)
}
