// PCG graph validation: pure in-memory checks shared by the graph panel's
// Validate action/tests. It reports unknown node types, unconnected required
// inputs, pin type mismatches, parameter references missing from metadata,
// duplicate/missing outputs, cycles and nodes that do not reach an output.
package BF_Editor_Level

import "core:fmt"
import "core:mem"
import "core:strings"
import NG "../../Modules/BF_UI/facade"

LEVEL_PCG_VALIDATION_SEVERITY :: enum u8 {
	Error,
	Warning,
}

LEVEL_PCG_VALIDATION_ISSUE :: struct {
	severity:   LEVEL_PCG_VALIDATION_SEVERITY,
	node_index: u32,
	message:    string, // owned
}

LEVEL_PCG_VALIDATION_REPORT :: struct {
	issues:        [dynamic]LEVEL_PCG_VALIDATION_ISSUE,
	error_count:   int,
	warning_count: int,
}

@(private)
level_pcg_validation_add :: proc(
	report: ^LEVEL_PCG_VALIDATION_REPORT,
	allocator: mem.Allocator,
	severity: LEVEL_PCG_VALIDATION_SEVERITY,
	node_index: u32,
	format: string,
	args: ..any,
) {
	message := fmt.aprintf(format, ..args, allocator = allocator)
	append(&report.issues, LEVEL_PCG_VALIDATION_ISSUE {
		severity   = severity,
		node_index = node_index,
		message    = message,
	})
	if severity == .Error {
		report.error_count += 1
	} else {
		report.warning_count += 1
	}
}

level_pcg_graph_validation_free :: proc(
	report: ^LEVEL_PCG_VALIDATION_REPORT,
	allocator := context.allocator,
) {
	if report == nil do return
	for &issue in report.issues {
		if len(issue.message) > 0 do delete(issue.message, allocator)
	}
	if report.issues != nil do delete(report.issues)
	report^ = {}
}

@(private)
level_pcg_validation_param_prefix :: proc(key: string) -> (rest: string, ok: bool) {
	if len(key) >= 10 && strings.equal_fold(key[:10], "parameter:") do return key[10:], true
	if len(key) >= 6 && strings.equal_fold(key[:6], "param:") do return key[6:], true
	return key, false
}

@(private)
level_pcg_validation_strip_suffix_fold :: proc(value, suffix: string) -> (head: string, ok: bool) {
	if len(value) < len(suffix) do return value, false
	tail := value[len(value) - len(suffix):]
	if !strings.equal_fold(tail, suffix) do return value, false
	return value[:len(value) - len(suffix)], true
}

@(private)
level_pcg_validation_collect_parameters :: proc(
	graph: ^NG.Node_Graph,
	allocator: mem.Allocator,
) -> [dynamic]string {
	names := make([dynamic]string, 0, 4, allocator)
	if graph == nil || graph.metadata == nil do return names
	for key in graph.metadata {
		rest, is_param := level_pcg_validation_param_prefix(key)
		if !is_param do continue
		name := strings.trim_space(rest)
		if len(name) == 0 do continue
		if head, suffix := level_pcg_validation_strip_suffix_fold(name, ".description"); suffix {
			name = head
		} else if head, suffix := level_pcg_validation_strip_suffix_fold(name, ".min"); suffix {
			name = head
		} else if head, suffix := level_pcg_validation_strip_suffix_fold(name, ".max"); suffix {
			name = head
		}
		name = strings.trim_space(name)
		if len(name) == 0 do continue
		found := false
		for existing in names {
			if strings.equal_fold(existing, name) {
				found = true
				break
			}
		}
		if !found do append(&names, strings.clone(name, allocator))
	}
	return names
}

@(private)
level_pcg_validation_parameter_declared :: proc(names: []string, name: string) -> bool {
	for existing in names {
		if strings.equal_fold(existing, name) do return true
	}
	for builtin in LEVEL_PCG_BUILTIN_PARAMETERS {
		if strings.equal_fold(builtin.name, name) do return true
	}
	return false
}

@(private)
level_pcg_validation_parameter_ref :: proc(text: string) -> (name: string, ok: bool) {
	trimmed := strings.trim_space(text)
	if len(trimmed) == 0 || trimmed[0] != '$' do return "", false
	name = strings.trim_space(trimmed[1:])
	if len(name) >= 2 && name[0] == '{' && name[len(name) - 1] == '}' {
		name = strings.trim_space(name[1:len(name) - 1])
	}
	if len(name) == 0 do return "", false
	return name, true
}

@(private)
LEVEL_PCG_VALIDATION_WIRE_TARGET :: struct {
	node: NG.Graph_Node_ID,
	port: NG.Graph_Port_ID,
}

@(private)
level_pcg_validation_visit_cycle :: proc(
	graph: ^NG.Node_Graph,
	node_id: NG.Graph_Node_ID,
	state: ^map[NG.Graph_Node_ID]u8,
	report: ^LEVEL_PCG_VALIDATION_REPORT,
	allocator: mem.Allocator,
) {
	if graph == nil || node_id.index == 0 do return
	switch state^[node_id] {
	case 1:
		level_pcg_validation_add(
			report, allocator, .Error, node_id.index,
			"PCG graph cycle at node #%v", u64(node_id.index),
		)
		return
	case 2:
		return
	}
	state^[node_id] = 1
	for &wire in graph.wires {
		if !wire.alive || wire.from_node != node_id do continue
		level_pcg_validation_visit_cycle(graph, wire.to_node, state, report, allocator)
	}
	state^[node_id] = 2
}

// level_pcg_graph_validate checks an in-memory PCG graph and returns a report
// whose messages are owned by the report.
level_pcg_graph_validate :: proc(
	graph: ^NG.Node_Graph,
	allocator := context.allocator,
) -> LEVEL_PCG_VALIDATION_REPORT {
	report := LEVEL_PCG_VALIDATION_REPORT {
		issues = make([dynamic]LEVEL_PCG_VALIDATION_ISSUE, 0, 8, allocator),
	}
	if graph == nil {
		level_pcg_validation_add(&report, allocator, .Error, 0, "PCG graph is missing")
		return report
	}
	param_names := level_pcg_validation_collect_parameters(graph, allocator)
	defer {
		for name in param_names do delete(name, allocator)
		if param_names != nil do delete(param_names)
	}
	param_defs := level_pcg_graph_parameters_read(graph, allocator)
	defer level_pcg_parameter_defs_free(&param_defs, allocator)
	if graph.metadata != nil {
		for key in graph.metadata {
			if _, is_param := level_pcg_validation_param_prefix(key); !is_param do continue
			if _, _, ok := level_pcg_graph_parameter_meta_split(key); !ok {
				level_pcg_validation_add(
					&report, allocator, .Error, 0,
					"Graph parameter metadata key '%s' has an empty name", key,
				)
			}
		}
	}
	for def in param_defs {
		if !level_pcg_graph_parameter_name_valid(def.name) {
			level_pcg_validation_add(
				&report, allocator, .Error, 0,
				"Graph parameter '%s' has an invalid name", def.name,
			)
		}
		if !level_pcg_parameter_finite(def.default_value) ||
		   (def.have_min && !level_pcg_parameter_finite(def.min_value)) ||
		   (def.have_max && !level_pcg_parameter_finite(def.max_value)) {
			level_pcg_validation_add(
				&report, allocator, .Error, 0,
				"Graph parameter '%s' has a non-finite value", def.name,
			)
		} else if def.have_min && def.have_max && def.max_value < def.min_value {
			level_pcg_validation_add(
				&report, allocator, .Error, 0,
				"Graph parameter '%s' has Max below Min", def.name,
			)
		}
	}

	pcg_outputs := 0
	first_pcg_output: NG.Graph_Node_ID = NG.INVALID_GRAPH_NODE_ID
	subgraph_outputs := 0
	for &node in graph.nodes {
		if !node.alive do continue
		if node.kind == .Normal && len(node.type_name) > 0 &&
		   NG.Graph_Find_Type(graph, node.type_name) < 0 {
			level_pcg_validation_add(
				&report, allocator, .Error, node.id.index,
				"Unknown node type '%s'", node.type_name,
			)
		}
		if level_pcg_node_is_output(node.type_name) {
			pcg_outputs += 1
			if first_pcg_output.index == 0 do first_pcg_output = node.id
		}
		if node.type_name == LEVEL_PCG_SUBGRAPH_OUTPUT_TYPE do subgraph_outputs += 1
		for &entry in node.config {
			text, is_text := entry.value.(string)
			if !is_text do continue
			name, is_ref := level_pcg_validation_parameter_ref(text)
			if !is_ref do continue
			if !level_pcg_validation_parameter_declared(param_names[:], name) {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"Unknown graph parameter: %s", name,
				)
			}
		}
	}
	is_subgraph := subgraph_outputs > 0
	if !is_subgraph {
		if pcg_outputs == 0 {
			level_pcg_validation_add(
				&report, allocator, .Error, 0, "PCG graph has no PCG Output node",
			)
		} else if pcg_outputs > 1 {
			level_pcg_validation_add(
				&report, allocator, .Warning, first_pcg_output.index,
				"PCG graph has %d PCG Output nodes; only the first is evaluated", pcg_outputs,
			)
		}
	}

	incoming: map[LEVEL_PCG_VALIDATION_WIRE_TARGET]bool
	defer delete(incoming)
	for &wire in graph.wires {
		if !wire.alive do continue
		from_node := NG.Node_Graph_Node_Of(graph, wire.from_node)
		to_node := NG.Node_Graph_Node_Of(graph, wire.to_node)
		if from_node == nil || to_node == nil {
			level_pcg_validation_add(
				&report, allocator, .Error, wire.to_node.index,
				"Wire references a missing node",
			)
			continue
		}
		from_port := NG.Node_Graph_Port_Of(graph, wire.from_node, wire.from_port)
		to_port := NG.Node_Graph_Port_Of(graph, wire.to_node, wire.to_port)
		if from_port == nil || to_port == nil {
			level_pcg_validation_add(
				&report, allocator, .Error, to_node.id.index,
				"Wire references a missing port",
			)
			continue
		}
		incoming[LEVEL_PCG_VALIDATION_WIRE_TARGET{node = wire.to_node, port = wire.to_port}] = true
		if from_port.direction == .Input || to_port.direction == .Output {
			level_pcg_validation_add(
				&report, allocator, .Error, to_node.id.index,
				"Wire has an invalid direction: %s.%s -> %s.%s",
				from_node.title, from_port.name, to_node.title, to_port.name,
			)
		}
		from_type := NG.Graph_Effective_Port_Type(graph, wire.from_node, wire.from_port)
		to_type := NG.Graph_Effective_Port_Type(graph, wire.to_node, wire.to_port)
		if len(from_type) > 0 && len(to_type) > 0 &&
		   !level_pcg_type_compatible(nil, from_type, to_type) {
			level_pcg_validation_add(
				&report, allocator, .Error, to_node.id.index,
				"Type mismatch: %s.%s (%s) -> %s.%s (%s)",
				from_node.title, from_port.name, from_type,
				to_node.title, to_port.name, to_type,
			)
		}
	}

	cycle_state := make(map[NG.Graph_Node_ID]u8)
	defer delete(cycle_state)
	for &node in graph.nodes {
		if !node.alive do continue
		level_pcg_validation_visit_cycle(graph, node.id, &cycle_state, &report, allocator)
	}

	for &node in graph.nodes {
		if !node.alive || node.kind != .Normal do continue
		for &port in node.ports {
			if !port.alive || !port.visible || port.port_kind != .Data do continue
			if port.direction != .Input && port.direction != .Both do continue
			if incoming[LEVEL_PCG_VALIDATION_WIRE_TARGET{node = node.id, port = port.id}] do continue
			if node.type_name == LEVEL_PCG_PLACE_NODE && port.name == "Points" do continue
			if node.type_name == LEVEL_PCG_BRANCH_TYPE ||
			   node.type_name == LEVEL_PCG_IF_TYPE ||
			   node.type_name == LEVEL_PCG_SWITCH_TYPE {
				continue
			}
			if (node.type_name == LEVEL_PCG_OUTPUT_TYPE ||
			    node.type_name == LEVEL_PCG_COMMIT_OUTPUT_TYPE ||
			    node.type_name == LEVEL_PCG_BAKE_OUTPUT_TYPE) && port.name == "Points" {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"%s input 'Points' is not connected", node.type_name,
				)
				continue
			}
			if node.type_name == LEVEL_PCG_PLACEMENT_OUTPUT_TYPE && port.name == "Placements" {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"Placement Output input 'Placements' is not connected",
				)
				continue
			}
			if node.type_name == LEVEL_PCG_SUBGRAPH_OUTPUT_TYPE && port.name == LEVEL_PCG_SUBGRAPH_VALUE_PORT {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"Subgraph Output input '%s' is not connected", LEVEL_PCG_SUBGRAPH_VALUE_PORT,
				)
				continue
			}
			props, _ := level_pcg_pin_properties_for_port(node.type_name, &port)
			if props.usage == .Optional do continue
			if props.usage == .Required {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"%s input '%s' is not connected", node.type_name, port.name,
				)
				continue
			}
			level_pcg_validation_add(
				&report, allocator, .Warning, node.id.index,
				"%s input '%s' is not connected", node.type_name, port.name,
			)
		}
	}

	for &node in graph.nodes {
		if !node.alive || node.kind != .Normal do continue
		switch node.type_name {
		case LEVEL_PCG_BRANCH_TYPE, LEVEL_PCG_IF_TYPE:
			connected := false
			for &port in node.ports {
				if !port.alive || !port.visible || port.port_kind != .Data do continue
				if port.direction != .Input && port.direction != .Both do continue
				if incoming[LEVEL_PCG_VALIDATION_WIRE_TARGET{node = node.id, port = port.id}] {
					connected = true
					break
				}
			}
			if !connected {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"%s has no connected inputs", node.type_name,
				)
			}
		case LEVEL_PCG_SWITCH_TYPE:
			connected := false
			for &port in node.ports {
				if !port.alive || !port.visible || port.port_kind != .Data do continue
				if port.direction != .Input && port.direction != .Both do continue
				if incoming[LEVEL_PCG_VALIDATION_WIRE_TARGET{node = node.id, port = port.id}] {
					connected = true
					break
				}
			}
			if !connected {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"Switch has no connected inputs",
				)
			}
		case LEVEL_PCG_SET_ATTRIBUTE_TYPE, LEVEL_PCG_ATTRIBUTE_FILTER_TYPE:
			name_text, has_name := level_pcg_config_text(graph, &node, "Name")
			if !has_name || len(strings.trim_space(name_text)) == 0 {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"%s needs an attribute Name", node.type_name,
				)
			}
			type_text := LEVEL_PCG_ATTRIBUTE_TYPE_FLOAT
			if text, has_type := level_pcg_config_text(graph, &node, "Type"); has_type {
				type_text = text
			}
			if _, type_ok := level_pcg_attribute_type_parse(type_text); !type_ok {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"%s has unknown attribute type '%s'", node.type_name, type_text,
				)
			}
			if node.type_name == LEVEL_PCG_ATTRIBUTE_FILTER_TYPE {
				comparison_text := LEVEL_PCG_ATTRIBUTE_COMPARE_GREATER_EQUAL
				if text, has_comparison := level_pcg_config_text(graph, &node, "Comparison"); has_comparison {
					comparison_text = text
				}
				if _, comparison_ok := level_pcg_attribute_compare_parse(comparison_text); !comparison_ok {
					level_pcg_validation_add(
						&report, allocator, .Error, node.id.index,
						"%s has unknown comparison '%s'", node.type_name, comparison_text,
					)
				}
			}
		case "Spline Points":
			mode := LEVEL_PCG_SPLINE_MODE_DISTANCE
			if text, has_mode := level_pcg_config_text(graph, &node, "Mode"); has_mode {
				trimmed := strings.trim_space(text)
				if len(trimmed) > 0 do mode = trimmed
			}
			if !strings.equal_fold(mode, LEVEL_PCG_SPLINE_MODE_DISTANCE) &&
			   !strings.equal_fold(mode, LEVEL_PCG_SPLINE_MODE_COUNT) {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"Spline Points has unknown mode '%s'", mode,
				)
			} else if strings.equal_fold(mode, LEVEL_PCG_SPLINE_MODE_COUNT) {
				count := level_pcg_config_int(graph, &node, "Count", 16)
				if count < 1 {
					level_pcg_validation_add(
						&report, allocator, .Error, node.id.index,
						"Spline Points Count must be positive",
					)
				}
			}
		case LEVEL_PCG_CLUSTER_SCATTER_TYPE:
			clusters := level_pcg_config_int(graph, &node, "Clusters", 8)
			if clusters < 1 {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"Cluster Scatter Clusters must be positive",
				)
			}
			per_cluster := level_pcg_config_int(graph, &node, "Points Per Cluster", 6)
			if per_cluster < 1 {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"Cluster Scatter Points Per Cluster must be positive",
				)
			}
			radius := level_pcg_config_f32(graph, &node, "Cluster Radius", 4)
			if !(radius > 0) {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"Cluster Scatter Cluster Radius must be positive",
				)
			}
		case LEVEL_PCG_DISTANCE_FILTER_TYPE:
			min_dist := level_pcg_config_f32(graph, &node, "Min Distance", 0)
			max_dist := level_pcg_config_f32(graph, &node, "Max Distance", 1e30)
			if min_dist < 0 {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"Distance Filter Min Distance must not be negative",
				)
			}
			if max_dist < min_dist {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"Distance Filter Max Distance is below Min Distance",
				)
			}
		case LEVEL_PCG_SPACING_GUIDE_TYPE:
			spacing := level_pcg_config_f32(graph, &node, "Spacing", 1)
			if !(spacing > 0) {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"Spacing Guide Spacing must be positive",
				)
			}
		case LEVEL_PCG_LAYER_MASK_TYPE:
			mode := LEVEL_PCG_SPLAT_MODE_SELECTED
			if text, has_mode := level_pcg_config_text(graph, &node, LEVEL_PCG_SPLAT_MODE_KEY); has_mode {
				trimmed := strings.trim_space(text)
				if len(trimmed) > 0 do mode = trimmed
			}
			if !strings.equal_fold(mode, LEVEL_PCG_SPLAT_MODE_ANY) &&
			   !strings.equal_fold(mode, LEVEL_PCG_SPLAT_MODE_SELECTED) &&
			   !strings.equal_fold(mode, LEVEL_PCG_SPLAT_MODE_EXCLUDE) {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"Layer Mask has unknown mode '%s'", mode,
				)
			}
			inside := level_pcg_config_f32(graph, &node, "Inside Density", 1)
			outside := level_pcg_config_f32(graph, &node, "Outside Density", 1)
			if inside < 0 || outside < 0 {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"Layer Mask densities must not be negative",
				)
			}
		case LEVEL_PCG_TEXTURE_MASK_TYPE:
			texture_text, has_texture := level_pcg_config_text(graph, &node, "Texture")
			if !has_texture || len(strings.trim_space(texture_text)) == 0 {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"Texture Mask needs a Texture source",
				)
			}
			channel := LEVEL_PCG_TEXTURE_CHANNEL_LUMINANCE
			if text, has_channel := level_pcg_config_text(graph, &node, "Channel"); has_channel {
				trimmed := strings.trim_space(text)
				if len(trimmed) > 0 do channel = trimmed
			}
			if !level_pcg_texture_channel_valid(channel) {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"Texture Mask has unknown channel '%s'", channel,
				)
			}
			if level_pcg_config_f32(graph, &node, "Density Scale", 1) < 0 {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"Texture Mask Density Scale must not be negative",
				)
			}
		case LEVEL_PCG_PLACE_NODE:
			method := LEVEL_PCG_PLACE_METHOD_SCATTER
			if text, has_method := level_pcg_config_text(graph, &node, "Method"); has_method {
				trimmed := strings.trim_space(text)
				if len(trimmed) > 0 do method = trimmed
			}
			if !level_pcg_place_method_valid(method) {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"Place on Terrain has unknown method '%s'", method,
				)
			}
			if strings.equal_fold(method, LEVEL_PCG_PLACE_METHOD_SPLINE) {
				if !(level_pcg_config_f32(graph, &node, "Spacing", 2) > 0) {
					level_pcg_validation_add(
						&report, allocator, .Error, node.id.index,
						"Place on Terrain Spline Spacing must be positive",
					)
				}
			}
			if strings.equal_fold(method, LEVEL_PCG_PLACE_METHOD_CLUSTERS) {
				if level_pcg_config_int(graph, &node, "Clusters", 4) < 1 {
					level_pcg_validation_add(
						&report, allocator, .Error, node.id.index,
						"Place on Terrain Clusters must be positive",
					)
				}
				if level_pcg_config_int(graph, &node, "Points Per Cluster", 4) < 1 {
					level_pcg_validation_add(
						&report, allocator, .Error, node.id.index,
						"Place on Terrain Points Per Cluster must be positive",
					)
				}
				if !(level_pcg_config_f32(graph, &node, "Cluster Radius", 4) > 0) {
					level_pcg_validation_add(
						&report, allocator, .Error, node.id.index,
						"Place on Terrain Cluster Radius must be positive",
					)
				}
			}
		case LEVEL_PCG_COMMIT_OUTPUT_TYPE:
			if level_pcg_config_int(graph, &node, "Max Entities", 0) < 0 {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"Commit Output Max Entities must not be negative",
				)
			}
		case LEVEL_PCG_BAKE_OUTPUT_TYPE:
			if level_pcg_config_int(graph, &node, "Max Points", 0) < 0 {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"Bake Output Max Points must not be negative",
				)
			}
		case LEVEL_PCG_SURFACE_SAMPLER_TYPE:
			asset_text, has_asset := level_pcg_config_text(graph, &node, "Asset")
			if !has_asset || len(strings.trim_space(asset_text)) == 0 {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"Surface Sampler needs an Asset source",
				)
			}
			mode := LEVEL_PCG_SURFACE_MODE_COUNT
			if text, has_mode := level_pcg_config_text(graph, &node, "Mode"); has_mode {
				trimmed := strings.trim_space(text)
				if len(trimmed) > 0 do mode = trimmed
			}
			if !strings.equal_fold(mode, LEVEL_PCG_SURFACE_MODE_COUNT) &&
			   !strings.equal_fold(mode, LEVEL_PCG_SURFACE_MODE_SPACING) {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"Surface Sampler has unknown mode '%s'", mode,
				)
			}
			count := level_pcg_config_int(graph, &node, "Count", 64)
			if count < 1 {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"Surface Sampler Count must be positive",
				)
			}
			spacing := level_pcg_config_f32(graph, &node, "Spacing", 1)
			if !(spacing > 0) {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"Surface Sampler Spacing must be positive",
				)
			}
		case LEVEL_PCG_MESH_TO_POINTS_TYPE:
			asset_text, has_asset := level_pcg_config_text(graph, &node, "Asset")
			if !has_asset || len(strings.trim_space(asset_text)) == 0 {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"Mesh to Points needs an Asset source",
				)
			}
		case LEVEL_PCG_GENERATE_POINTS_TYPE, LEVEL_PCG_CREATE_POINTS_TYPE:
			if level_pcg_config_int(graph, &node, "Count", 32) < 1 {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"%s Count must be positive", node.type_name,
				)
			}
		case LEVEL_PCG_ENTITY_SPAWNER_TYPE, LEVEL_PCG_SPAWN_ENTITY_TYPE:
			archetype_text, has_archetype := level_pcg_config_text(graph, &node, "Archetype")
			if !has_archetype do archetype_text, has_archetype = level_pcg_config_text(graph, &node, "Entity Archetype")
			trimmed := strings.trim_space(archetype_text)
			if !has_archetype || len(trimmed) == 0 {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"%s needs an Archetype", node.type_name,
				)
			} else if len(trimmed) > LEVEL_PCG_POINT_ARCHETYPE_CAP {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"%s Archetype exceeds %d characters", node.type_name, LEVEL_PCG_POINT_ARCHETYPE_CAP,
				)
			}
		case LEVEL_PCG_NAV_MESH_SAMPLER_TYPE:
			if level_pcg_config_f32(graph, &node, "Spacing", 0) < 0 {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"%s Spacing must not be negative", node.type_name,
				)
			}
			if level_pcg_config_f32(graph, &node, "Jitter", 0) < 0 {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"%s Jitter must not be negative", node.type_name,
				)
			}
		case LEVEL_PCG_COPY_POINTS_TYPE:
			if level_pcg_config_int(graph, &node, "Copies", 2) < 1 {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"Copy Points Copies must be positive",
				)
			}
			if level_pcg_config_f32(graph, &node, "Radius", 0) < 0 {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"Copy Points Radius must not be negative",
				)
			}
		case LEVEL_PCG_SELF_PRUNING_TYPE:
			if level_pcg_config_f32(graph, &node, "Distance", 0.5) < 0 {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"Self Pruning Distance must not be negative",
				)
			}
		case LEVEL_PCG_DISTRIBUTE_POINTS_TYPE:
			if level_pcg_config_int(graph, &node, "Count", 4) < 1 {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"Distribute Points Count must be positive",
				)
			}
			if level_pcg_config_f32(graph, &node, "Radius", 2) < 0 {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"Distribute Points Radius must not be negative",
				)
			}
		case LEVEL_PCG_POINT_FILTER_TYPE:
			min_dist := level_pcg_config_f32(graph, &node, "Min Distance", 0)
			max_dist := level_pcg_config_f32(graph, &node, "Max Distance", 1e30)
			if min_dist < 0 {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"Point Filter Min Distance must not be negative",
				)
			}
			if max_dist < min_dist {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"Point Filter Max Distance is below Min Distance",
				)
			}
		case LEVEL_PCG_POINT_FILTER_RANGE_TYPE:
			start := level_pcg_config_int(graph, &node, "Start", 0)
			finish := level_pcg_config_int(graph, &node, "End", -1)
			if start < 0 {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"Point Filter Range Start must not be negative",
				)
			}
			if finish >= 0 && finish < start {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"Point Filter Range End is below Start",
				)
			}
			if level_pcg_config_int(graph, &node, "Step", 1) < 1 {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"Point Filter Range Step must be positive",
				)
			}
		case LEVEL_PCG_GET_GRAPH_PARAMETER_TYPE:
			name_text, has_name := level_pcg_config_text(graph, &node, "Name")
			name := strings.trim_space(name_text)
			if !has_name || len(name) == 0 {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"Get Graph Parameter needs a parameter Name",
				)
			} else if !level_pcg_validation_parameter_declared(param_names[:], name) {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"Unknown graph parameter: %s", name,
				)
			}
		case LEVEL_PCG_FOR_LOOP_TYPE:
			_, have_ref := level_pcg_subgraph_config_ref(graph, &node)
			if !have_ref {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"For Loop needs a Graph asset reference",
				)
			}
			iterations := level_pcg_config_int(graph, &node, LEVEL_PCG_LOOP_ITERATIONS_KEY, 2)
			if iterations < 0 {
				level_pcg_validation_add(
					&report, allocator, .Error, node.id.index,
					"For Loop iterations %d is negative", iterations,
				)
			} else if iterations > LEVEL_PCG_LOOP_MAX_ITERATIONS {
				level_pcg_validation_add(
					&report, allocator, .Warning, node.id.index,
					"For Loop iterations %d clamp to %d", iterations, LEVEL_PCG_LOOP_MAX_ITERATIONS,
				)
			}
		}
	}

	// Nodes not feeding an output are reported so dead branches are visible.
	reachable := make(map[NG.Graph_Node_ID]bool)
	defer delete(reachable)
	roots := make([dynamic]NG.Graph_Node_ID, 0, 2, allocator)
	defer delete(roots)
	if is_subgraph {
		for &node in graph.nodes {
			if node.alive && node.type_name == LEVEL_PCG_SUBGRAPH_OUTPUT_TYPE do append(&roots, node.id)
		}
	} else if first_pcg_output.index != 0 {
		append(&roots, first_pcg_output)
	}
	for len(roots) > 0 {
		id := roots[len(roots) - 1]
		resize(&roots, len(roots) - 1)
		if reachable[id] do continue
		reachable[id] = true
		for &wire in graph.wires {
			if !wire.alive || wire.to_node != id do continue
			if !reachable[wire.from_node] do append(&roots, wire.from_node)
		}
	}
	for &node in graph.nodes {
		if !node.alive || node.kind != .Normal do continue
		if level_pcg_node_is_output(node.type_name) ||
		   node.type_name == LEVEL_PCG_SUBGRAPH_OUTPUT_TYPE {
			continue
		}
		if reachable[node.id] do continue
		level_pcg_validation_add(
			&report, allocator, .Warning, node.id.index,
			"Node '%s' (#%v) is not connected to the output", node.title, u64(node.id.index),
		)
	}
	return report
}

// level_pcg_validation_issue_label formats one issue with its severity, the
// node title when the issue names a live node, and its position in the report
// for the graph panel's validation browser.
level_pcg_validation_issue_label :: proc(
	graph: ^NG.Node_Graph,
	report: ^LEVEL_PCG_VALIDATION_REPORT,
	index: int,
	allocator := context.temp_allocator,
) -> string {
	if report == nil || index < 0 || index >= len(report.issues) do return ""
	issue := report.issues[index]
	severity := issue.severity == .Error ? "Error" : "Warning"
	builder := strings.builder_make(allocator)
	if issue.node_index != 0 {
		title := ""
		if graph != nil {
			for &node in graph.nodes {
				if !node.alive || node.id.index != issue.node_index do continue
				title = len(node.title) > 0 ? node.title : node.type_name
				break
			}
		}
		if len(title) > 0 {
			fmt.sbprintf(
				&builder, "%s %s (#%v): %s (%d/%d)",
				severity, title, u64(issue.node_index), issue.message,
				index + 1, len(report.issues),
			)
		} else {
			fmt.sbprintf(
				&builder, "%s node #%v: %s (%d/%d)",
				severity, u64(issue.node_index), issue.message,
				index + 1, len(report.issues),
			)
		}
	} else {
		fmt.sbprintf(
			&builder, "%s: %s (%d/%d)",
			severity, issue.message, index + 1, len(report.issues),
		)
	}
	return strings.to_string(builder)
}

level_pcg_graph_validation_summary :: proc(
	report: ^LEVEL_PCG_VALIDATION_REPORT,
	allocator := context.temp_allocator,
) -> string {
	if report == nil do return "Validation: unavailable"
	if report.error_count == 0 && report.warning_count == 0 do return "Validation: ok"
	builder := strings.builder_make(allocator)
	defer strings.builder_destroy(&builder)
	strings.write_string(&builder, "Validation: ")
	if report.error_count > 0 {
		fmt.sbprintf(&builder, "%d error(s)", report.error_count)
	}
	if report.warning_count > 0 {
		if report.error_count > 0 do strings.write_string(&builder, ", ")
		fmt.sbprintf(&builder, "%d warning(s)", report.warning_count)
	}
	if len(report.issues) > 0 {
		strings.write_string(&builder, " - ")
		strings.write_string(&builder, report.issues[0].message)
		if len(report.issues) > 1 {
			fmt.sbprintf(&builder, " (+%d more)", len(report.issues) - 1)
		}
	}
	return strings.clone(strings.to_string(builder), allocator)
}
