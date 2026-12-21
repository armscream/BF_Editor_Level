// PCG splat layer routing: multi-layer masks, layer-name resolution against the
// level splat layer table and the Splat Layer Route fan-out node. Layer ids are
// resolved at evaluation start from the worker-owned terrain snapshot so renames
// never silently change a graph.
package BF_Editor_Level

import "core:strings"
import CGUI "../../Modules/BF_UI/facade"

LEVEL_PCG_SPLAT_FILTER_TYPE :: "Splat Filter"
LEVEL_PCG_SPLAT_ROUTE_TYPE :: "Splat Layer Route"
LEVEL_PCG_SPLAT_MODE_KEY :: "Mode"
LEVEL_PCG_SPLAT_LAYERS_KEY :: "Layers"
LEVEL_PCG_SPLAT_MODE_ANY :: "Any / Base"
LEVEL_PCG_SPLAT_MODE_SELECTED :: "Selected Layers"
LEVEL_PCG_SPLAT_MODE_EXCLUDE :: "Exclude Selected Layers"
LEVEL_PCG_SPLAT_MODE_OPTIONS := [3]string {
	LEVEL_PCG_SPLAT_MODE_ANY,
	LEVEL_PCG_SPLAT_MODE_SELECTED,
	LEVEL_PCG_SPLAT_MODE_EXCLUDE,
}

LEVEL_PCG_SPLAT_LAYER_MASK :: struct {
	// 256-bit layer-id membership set; id 0 is the reserved base layer.
	layers:     [4]u64,
	base_layer: bool, // id 0 included: wildcard "any" behavior
	invert:     bool,
}

@(private)
level_pcg_splat_mask_set_layer :: proc(mask: ^LEVEL_PCG_SPLAT_LAYER_MASK, layer: u8) {
	word := int(layer) >> 6
	if word < 0 || word >= len(mask.layers) do return
	mask.layers[word] |= u64(1) << uint(layer & 63)
}

@(private)
level_pcg_splat_mask_has_layer :: proc(mask: LEVEL_PCG_SPLAT_LAYER_MASK, layer: u8) -> bool {
	word := int(layer) >> 6
	if word < 0 || word >= len(mask.layers) do return false
	return (mask.layers[word] & (u64(1) << uint(layer & 63))) != 0
}

@(private)
level_pcg_splat_mask_empty :: proc(mask: LEVEL_PCG_SPLAT_LAYER_MASK) -> bool {
	for word in mask.layers do if word != 0 do return false
	return true
}

// Non-terrain samples only match a base/any mask; an inverted mask passes them
// because they are outside the selected layers.
@(private)
level_pcg_splat_mask_matches :: proc(
	mask: LEVEL_PCG_SPLAT_LAYER_MASK,
	layer: u8,
	has_terrain: bool,
) -> bool {
	in_mask := mask.base_layer
	if !in_mask && has_terrain do in_mask = level_pcg_splat_mask_has_layer(mask, layer)
	return mask.invert ? !in_mask : in_mask
}

@(private)
level_pcg_splat_snapshot_layer_name :: proc(
	snapshot: ^LEVEL_PCG_TERRAIN_SNAPSHOT,
	layer: u32,
) -> string {
	if snapshot == nil || layer >= snapshot.splat_layer_count ||
	   layer >= LEVEL_SPLAT_MAX_LAYERS {
		return ""
	}
	entry := &snapshot.splat_names[layer]
	n := min(int(entry.len), LEVEL_SPLAT_NAME_CAP)
	return string(entry.buf[:n])
}

@(private)
level_pcg_splat_snapshot_find_layer :: proc(
	snapshot: ^LEVEL_PCG_TERRAIN_SNAPSHOT,
	name: string,
) -> (layer: u8, ok: bool) {
	if snapshot == nil || len(name) == 0 do return 0, false
	count := min(snapshot.splat_layer_count, u32(LEVEL_SPLAT_MAX_LAYERS))
	for i in 0 ..< count {
		existing := level_pcg_splat_snapshot_layer_name(snapshot, i)
		if len(existing) > 0 && strings.equal_fold(existing, name) do return u8(i), true
	}
	return 0, false
}

@(private)
level_pcg_splat_snapshot_has_texels :: proc(snapshot: ^LEVEL_PCG_TERRAIN_SNAPSHOT) -> bool {
	return snapshot != nil && snapshot.valid && snapshot.splat_texels != nil &&
		snapshot.splat_width > 0 && snapshot.splat_height > 0
}

@(private)
level_pcg_splat_parse_layer_list :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^CGUI.Graph_Node,
	text: string,
	mask: ^LEVEL_PCG_SPLAT_LAYER_MASK,
) {
	start := 0
	for i := 0; i <= len(text); i += 1 {
		if i != len(text) && text[i] != ',' && text[i] != ';' do continue
		name := strings.trim_space(text[start:i])
		start = i + 1
		if len(name) == 0 do continue
		if strings.equal_fold(name, "Base") || strings.equal_fold(name, "Any") {
			mask.base_layer = true
			continue
		}
		if id, found := level_pcg_splat_snapshot_find_layer(env.input.terrain, name); found {
			level_pcg_splat_mask_set_layer(mask, id)
		} else {
			level_pcg_eval_diag(
				env, node, "%s layer '%s' is not in the level splat layer table",
				node.type_name, name,
			)
		}
	}
}

@(private)
level_pcg_splat_mask_from_node :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^CGUI.Graph_Node,
	mask: ^LEVEL_PCG_SPLAT_LAYER_MASK,
) -> bool {
	// Legacy single-layer graphs keep working until they are re-authored with
	// Mode/Layers. Nodes carry default Mode/Layers config entries, so only treat
	// the canonical pair as authored when it differs from those defaults.
	has_canonical := false
	if text, found := level_pcg_config_text(env.graph, node, LEVEL_PCG_SPLAT_MODE_KEY); found &&
	   !strings.equal_fold(strings.trim_space(text), LEVEL_PCG_SPLAT_MODE_SELECTED) {
		has_canonical = true
	}
	if text, found := level_pcg_config_text(env.graph, node, LEVEL_PCG_SPLAT_LAYERS_KEY); found &&
	   strings.trim_space(text) != "Layer 1" {
		has_canonical = true
	}
	if raw, found := CGUI.Graph_Get_Config_Value(env.graph, node.id, "Layer"); found && !has_canonical {
		#partial switch value in raw {
		case string:
			name := strings.trim_space(value)
			if len(name) == 0 || name == LEVEL_PCG_SPLAT_LAYER_NONE ||
			   strings.equal_fold(name, "Base") || strings.equal_fold(name, "Any") {
				mask.base_layer = true
				return true
			}
			if source, ok := level_pcg_config_text(env.graph, node, LEVEL_PCG_SPLAT_LAYER_KEY); ok &&
			   len(source) > 0 && source != LEVEL_PCG_SPLAT_LAYER_NONE {
				resolved := level_slayer_resolve_path(source, env.allocator)
				defer delete(resolved, env.allocator)
				layers, loaded := level_slayer_load(resolved, env.allocator)
				if !loaded {
					level_pcg_eval_diag(
						env, node, "%s could not load splat layer asset '%s'",
						node.type_name, source,
					)
					return false
				}
				slot, layer_found := level_slayer_find_layer(&layers, name)
				if !layer_found {
					level_pcg_eval_diag(
						env, node, "%s layer '%s' is missing from %s",
						node.type_name, name, source,
					)
					return false
				}
				level_pcg_splat_mask_set_layer(mask, slot)
				return true
			}
			if slot, layer_found := level_pcg_splat_snapshot_find_layer(env.input.terrain, name); layer_found {
				level_pcg_splat_mask_set_layer(mask, slot)
				return true
			}
			level_pcg_eval_diag(
				env, node, "%s layer '%s' is not in the level splat layer table",
				node.type_name, name,
			)
			return true
		case i32:
			id := u8(clamp(int(value), 0, 255))
			if id == 0 {
				mask.base_layer = true
			} else {
				level_pcg_splat_mask_set_layer(mask, id)
			}
			return true
		case f32:
			id := u8(clamp(int(value), 0, 255))
			if id == 0 {
				mask.base_layer = true
			} else {
				level_pcg_splat_mask_set_layer(mask, id)
			}
			return true
		case:
			level_pcg_eval_diag(env, node, "%s Layer value is not a name or id", node.type_name)
			return false
		}
	}

	mode := LEVEL_PCG_SPLAT_MODE_SELECTED
	if text, ok := level_pcg_config_text(env.graph, node, LEVEL_PCG_SPLAT_MODE_KEY); ok {
		switch {
		case strings.equal_fold(text, LEVEL_PCG_SPLAT_MODE_ANY):
			mode = LEVEL_PCG_SPLAT_MODE_ANY
		case strings.equal_fold(text, LEVEL_PCG_SPLAT_MODE_SELECTED) || len(text) == 0:
			mode = LEVEL_PCG_SPLAT_MODE_SELECTED
		case strings.equal_fold(text, LEVEL_PCG_SPLAT_MODE_EXCLUDE):
			mode = LEVEL_PCG_SPLAT_MODE_EXCLUDE
		case:
			level_pcg_eval_diag(env, node, "%s has unknown mode '%s'", node.type_name, text)
			return false
		}
	}
	if mode == LEVEL_PCG_SPLAT_MODE_ANY {
		mask.base_layer = true
		return true
	}
	if text, ok := level_pcg_config_text(env.graph, node, LEVEL_PCG_SPLAT_LAYERS_KEY); ok {
		level_pcg_splat_parse_layer_list(env, node, text, mask)
	}
	mask.invert = mode == LEVEL_PCG_SPLAT_MODE_EXCLUDE
	if level_pcg_splat_mask_empty(mask^) && !mask.base_layer {
		level_pcg_eval_diag(env, node, "%s has no layers selected", node.type_name)
	}
	return true
}

@(private)
level_pcg_eval_splat_filter :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^CGUI.Graph_Node,
	depth: int,
) -> int {
	source := level_pcg_eval_input_set(env, node, "Points", depth)
	if source < 0 do return -1
	mask: LEVEL_PCG_SPLAT_LAYER_MASK
	if !level_pcg_splat_mask_from_node(env, node, &mask) do return -1
	snapshot := env.input.terrain
	if !level_pcg_splat_snapshot_has_texels(snapshot) {
		level_pcg_eval_diag(
			env, node, "%s needs terrain splat data; non-terrain samples only match a base/any mask",
			node.type_name,
		)
	}
	Filter :: struct {
		snapshot: ^LEVEL_PCG_TERRAIN_SNAPSHOT,
		mask:     LEVEL_PCG_SPLAT_LAYER_MASK,
	}
	filter := Filter{snapshot, mask}
	keep :: proc(point: ^LEVEL_PCG_POINT, user: rawptr) -> bool {
		f := cast(^Filter)user
		layer, has_terrain := level_pcg_snapshot_splat_layer(
			f.snapshot, point.position.x, point.position.z,
		)
		return level_pcg_splat_mask_matches(f.mask, layer, has_terrain)
	}
	return level_pcg_eval_copy_filtered(env, source, keep, &filter, .Splat)
}

@(private)
LEVEL_PCG_ROUTE_OUTPUT :: struct {
	port_id:    CGUI.Graph_Port_ID,
	layer:      u8,
	pipeline:   u16,
	set_index:  int,
}

@(private)
level_pcg_eval_splat_route :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^CGUI.Graph_Node,
	depth: int,
) -> int {
	source := level_pcg_eval_input_set(env, node, "Points", depth)
	if source < 0 do return -1
	snapshot := env.input.terrain
	if !level_pcg_splat_snapshot_has_texels(snapshot) {
		level_pcg_eval_diag(
			env, node, "%s needs terrain splat data; non-terrain samples only reach Base",
			node.type_name,
		)
	}
	outputs := make([dynamic]LEVEL_PCG_ROUTE_OUTPUT, 0, 4, env.allocator)
	defer delete(outputs)
	for &port in node.ports {
		if !port.alive || (port.direction != .Output && port.direction != .Both) do continue
		layer: u8
		if strings.equal_fold(port.name, "Base") || strings.equal_fold(port.name, "Any") {
			layer = 0
		} else if id, found := level_pcg_splat_snapshot_find_layer(snapshot, port.name); found {
			layer = id
		} else {
			level_pcg_eval_diag(
				env, node, "%s output '%s' is not in the level splat layer table",
				node.type_name, port.name,
			)
			continue
		}
		set_index := level_pcg_env_new_set(env)
		if set_index < 0 do continue
		pipeline := u16(len(outputs) + 1)
		append(&outputs, LEVEL_PCG_ROUTE_OUTPUT {
			port_id   = port.id,
			layer     = layer,
			pipeline  = pipeline,
			set_index = set_index,
		})
		env.output_memo[LEVEL_PCG_OUTPUT_KEY{node = node.id, port = port.id}] = set_index
	}
	if len(outputs) == 0 {
		level_pcg_eval_diag(env, node, "%s has no matching layer outputs", node.type_name)
		return -1
	}
	points := env.sets[source].points
	claimed := make([]bool, len(points), env.allocator)
	defer delete(claimed)
	emitted := 0
	for output in outputs {
		target := &env.sets[output.set_index].points
		for point, i in points {
			if claimed[i] do continue
			layer, has_terrain := level_pcg_snapshot_splat_layer(
				snapshot, point.position.x, point.position.z,
			)
			matched := false
			if output.layer == 0 {
				matched = !has_terrain || layer == 0
			} else {
				matched = has_terrain && layer == output.layer
			}
			if !matched do continue
			routed := point
			routed.pipeline = output.pipeline
			routed.layer = output.layer
			append(target, routed)
			claimed[i] = true
			emitted += 1
		}
	}
	env.stat_counts[node.id] = emitted
	return outputs[0].set_index
}

@(private)
level_pcg_splat_input_desc :: proc(name: string) -> CGUI.Graph_Port_Desc {
	return CGUI.Graph_Port_Desc {
		name          = name,
		direction     = .Input,
		port_kind     = .Data,
		type          = LEVEL_PCG_TYPE_POINTS,
		colour        = LEVEL_PCG_COLOUR_POINTS,
		capacity      = 1,
		default_value = CGUI.Graph_Value(f32(0)),
		visible       = true,
	}
}

@(private)
level_pcg_splat_port_desc :: proc(name: string) -> CGUI.Graph_Port_Desc {
	return CGUI.Graph_Port_Desc {
		name      = name,
		direction = .Output,
		port_kind = .Data,
		type      = LEVEL_PCG_TYPE_POINTS,
		colour    = LEVEL_PCG_COLOUR_POINTS,
		capacity  = -1,
		visible   = true,
	}
}

@(private)
level_pcg_splat_route_set_ports :: proc(model: ^CGUI.Node_Graph, node_id: CGUI.Graph_Node_ID) {
	if model == nil do return
	descs := make([dynamic]CGUI.Graph_Port_Desc, 0, 8, context.temp_allocator)
	append(&descs, level_pcg_splat_input_desc("Points"))
	append(&descs, level_pcg_splat_port_desc("Base"))
	count := int(LEVEL_DOC_VALUE.terrain.splat.layer_count) - 1
	if count < 1 do count = 1
	if count > LEVEL_SPLAT_MAX_LAYERS - 1 do count = LEVEL_SPLAT_MAX_LAYERS - 1
	labels := level_splat_pin_labels(&LEVEL_DOC_VALUE.terrain.splat, count)
	for i in 0 ..< count {
		label := i < len(labels) ? labels[i] : "Layer 1"
		append(&descs, level_pcg_splat_port_desc(label))
	}
	// When the pin structure is unchanged (for example a layer rename), update
	// names in place so connected wires survive. Graph_Set_Ports releases any
	// port whose name no longer matches.
	node := CGUI.Node_Graph_Node_Of(model, node_id)
	if node != nil {
		alive_count := 0
		for &port in node.ports do if port.alive do alive_count += 1
		if alive_count == len(descs) {
			matches := true
			port_index := 0
			for &port in node.ports {
				if !port.alive do continue
				desc := descs[port_index]
				if port.direction != desc.direction || port.port_kind != desc.port_kind {
					matches = false
					break
				}
				port_index += 1
			}
			if matches {
				port_index = 0
				for &port in node.ports {
					if !port.alive do continue
					desc := descs[port_index]
					if port.name != desc.name {
						_ = CGUI.Graph_Set_Port_Properties(model, node_id, port.id, desc.name, desc.type)
					}
					port_index += 1
				}
				CGUI.Graph_Geometry_Invalidate(model)
				return
			}
		}
	}
	CGUI.Graph_Set_Ports(model, node_id, descs[:])
}

@(private)
level_pcg_splat_route_configure :: proc(
	g: ^CGUI.GUI,
	graph: CGUI.Widget_ID,
	node: CGUI.Graph_Node_ID,
) {
	model := CGUI.node_graph_model(g, graph)
	if model == nil do return
	level_pcg_splat_route_set_ports(model, node)
}

@(private)
level_pcg_graph_text_uses_splat_routing :: proc(text: string) -> bool {
	i := 0
	for i < len(text) {
		j := i
		for j < len(text) && text[j] != '\n' do j += 1
		line := strings.trim_space(text[i:j])
		i = j + 1
		if !strings.has_prefix(line, "node ") do continue
		if strings.contains(line, "type=\"Splat Filter\"") ||
		   strings.contains(line, "type=\"Splat Layer Route\"") ||
		   strings.contains(line, "type=\"Layer Mask\"") {
			return true
		}
	}
	return false
}

// level_pcg_splat_ports_hash tracks the level layer names that drive route node
// output pins in the graph panel.
@(private)
level_pcg_splat_ports_hash :: proc() -> u64 {
	splat := &LEVEL_DOC_VALUE.terrain.splat
	count := clamp(splat.layer_count, 1, u32(LEVEL_SPLAT_MAX_LAYERS))
	h := level_pcg_hash64(u64(count))
	for i in 0 ..< count {
		entry := &splat.names[i]
		n := min(int(entry.len), LEVEL_SPLAT_NAME_CAP)
		for k in 0 ..< n {
			h = level_pcg_hash_combine(h, u64(entry.buf[k]))
		}
		h = level_pcg_hash_combine(h, 0xFF)
	}
	return h
}

@(private)
level_pcg_splat_sync_route_ports :: proc(gui: ^CGUI.GUI, model: ^CGUI.Node_Graph) {
	if gui == nil || model == nil do return
	for &node in model.nodes {
		if !node.alive || node.type_name != LEVEL_PCG_SPLAT_ROUTE_TYPE do continue
		level_pcg_splat_route_set_ports(model, node.id)
	}
}
