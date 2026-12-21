// PCG subgraph assets: typed interfaces declared in `.bgraph` metadata,
// dynamic PCG Subgraph pins, subgraph Input/Output interface nodes, deterministic
// nested evaluation with runtime cycle rejection and worker request collection.
// Interface metadata format:
//   meta key="interface:input:Points" value="point_set"
//   meta key="interface:output:Points" value="point_set"
package BF_Editor_Level

import "core:fmt"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"
import CGUI "../../Modules/BF_UI/facade"
import formats "../../Shared/Asset_Formats"

LEVEL_PCG_SUBGRAPH_TYPE :: "PCG Subgraph"
LEVEL_PCG_BLUEPRINT_TYPE :: "Blueprint"
LEVEL_PCG_BLUEPRINT_ALIAS_TYPE :: "PCG Blueprint"
LEVEL_PCG_SUBGRAPH_INPUT_TYPE :: "Subgraph Input"
LEVEL_PCG_SUBGRAPH_OUTPUT_TYPE :: "Subgraph Output"
LEVEL_PCG_SUBGRAPH_KEY :: "Graph"
LEVEL_PCG_SUBGRAPH_NAME_KEY :: "Name"
LEVEL_PCG_SUBGRAPH_VALUE_PORT :: "Value"
LEVEL_PCG_SUBGRAPH_NESTING_LIMIT :: 16
LEVEL_PCG_SUBGRAPH_COLLECT_LIMIT :: 128

LEVEL_PCG_SUBGRAPH_TEXT :: struct {
	path:   string, // owned resolved graph path
	source: string, // owned project-relative source
	ref:    string, // owned authored reference found during collection
	text:   string, // owned graph source text
}

LEVEL_PCG_SUBGRAPH_BINDING :: struct {
	name:   string, // borrowed from the active subgraph metadata
	handle: int, // point set or asset type handle in the shared registry
}

@(private)
level_pcg_subgraph_text_free :: proc(entry: ^LEVEL_PCG_SUBGRAPH_TEXT, allocator: mem.Allocator) {
	if entry == nil do return
	if len(entry.path) > 0 do delete(entry.path, allocator)
	if len(entry.source) > 0 do delete(entry.source, allocator)
	if len(entry.ref) > 0 do delete(entry.ref, allocator)
	if len(entry.text) > 0 do delete(entry.text, allocator)
	entry^ = {}
}

@(private)
level_pcg_subgraph_texts_free :: proc(list: []LEVEL_PCG_SUBGRAPH_TEXT, allocator: mem.Allocator) {
	for &entry in list do level_pcg_subgraph_text_free(&entry, allocator)
	if list != nil do delete(list, allocator)
}

// level_pcg_node_is_subgraph_like reports whether a node type evaluates a
// referenced .bgraph through its dynamic interface (Subgraph or Blueprint).
@(private)
level_pcg_node_is_subgraph_like :: proc(type_name: string) -> bool {
	return strings.equal_fold(type_name, LEVEL_PCG_SUBGRAPH_TYPE) ||
	       strings.equal_fold(type_name, LEVEL_PCG_BLUEPRINT_TYPE) ||
	       strings.equal_fold(type_name, LEVEL_PCG_BLUEPRINT_ALIAS_TYPE)
}

@(private)
level_pcg_subgraph_type_valid :: proc(type_name: string) -> bool {
	_, ok := level_pcg_data_type_from_label(type_name)
	return ok
}

@(private)
level_pcg_subgraph_type_colour :: proc(type_name: string) -> CGUI.Colour {
	return level_pcg_pin_colour(type_name)
}

@(private)
level_pcg_subgraph_port_desc :: proc(
	name, type_name: string,
	direction: CGUI.Graph_Port_Direction,
) -> CGUI.Graph_Port_Desc {
	desc := CGUI.Graph_Port_Desc {
		name      = name,
		direction = direction,
		port_kind = .Data,
		type      = len(type_name) > 0 ? type_name : LEVEL_PCG_TYPE_POINTS,
		colour    = level_pcg_subgraph_type_colour(type_name),
		capacity  = direction == .Input ? 1 : -1,
		visible   = true,
	}
	if direction == .Input do desc.default_value = CGUI.Graph_Value(f32(0))
	return desc
}

@(private)
level_pcg_subgraph_apply_ports :: proc(
	model: ^CGUI.Node_Graph,
	node_id: CGUI.Graph_Node_ID,
	inputs, outputs: []formats.PCG_Graph_Port,
) {
	if model == nil do return
	descs := make([dynamic]CGUI.Graph_Port_Desc, 0, len(inputs) + len(outputs), context.temp_allocator)
	for port in inputs {
		append(&descs, level_pcg_subgraph_port_desc(port.name, port.type, .Input))
	}
	for port in outputs {
		append(&descs, level_pcg_subgraph_port_desc(port.name, port.type, .Output))
	}
	CGUI.Graph_Set_Ports(model, node_id, descs[:])
}

@(private)
level_pcg_subgraph_config_ref :: proc(
	graph: ^CGUI.Node_Graph,
	node: ^CGUI.Graph_Node,
) -> (ref: string, ok: bool) {
	if graph == nil || node == nil do return "", false
	for key in ([]string{LEVEL_PCG_SUBGRAPH_KEY, "Subgraph", "Subgraph Asset", "Graph Asset"}) {
		if value, found := CGUI.Graph_Get_Config_Value(graph, node.id, key); found {
			if text, is_text := value.(string); is_text {
				cleaned := strings.trim_space(text)
				if len(cleaned) > 0 do return cleaned, true
			}
		}
	}
	return "", false
}

// level_pcg_subgraph_sync_node_ports reads a referenced subgraph asset and
// rewrites the PCG Subgraph node pins from its declared interface.
@(private)
level_pcg_subgraph_sync_node_ports :: proc(
	model: ^CGUI.Node_Graph,
	node_id: CGUI.Graph_Node_ID,
	base_path: string,
) -> bool {
	if model == nil do return false
	node := CGUI.Node_Graph_Node_Of(model, node_id)
	if node == nil do return false
	ref, have_ref := level_pcg_subgraph_config_ref(model, node)
	if !have_ref {
		level_pcg_subgraph_apply_ports(model, node_id, nil, nil)
		return true
	}
	path := level_pcg_graph_resolve_ref(base_path, ref, context.temp_allocator)
	if len(path) == 0 {
		level_pcg_subgraph_apply_ports(model, node_id, nil, nil)
		return false
	}
	data, read_err := os.read_entire_file(path, context.temp_allocator)
	if read_err != nil || len(data) == 0 {
		level_pcg_subgraph_apply_ports(model, node_id, nil, nil)
		return false
	}
	meta := formats.pcg_graph_metadata_parse(string(data), context.temp_allocator)
	defer formats.pcg_graph_metadata_destroy(&meta, context.temp_allocator)
	if !meta.is_pcg {
		level_pcg_subgraph_apply_ports(model, node_id, nil, nil)
		return false
	}
	level_pcg_subgraph_apply_ports(model, node_id, meta.inputs[:], meta.outputs[:])
	return true
}

@(private)
level_pcg_subgraph_configure :: proc(
	g: ^CGUI.GUI,
	graph: CGUI.Widget_ID,
	node: CGUI.Graph_Node_ID,
) {
	model := CGUI.node_graph_model(g, graph)
	if model == nil do return
	_ = level_pcg_subgraph_sync_node_ports(model, node, LEVEL_PCG_GRAPH.path)
}

@(private)
level_pcg_subgraph_node_refs_hash :: proc(model: ^CGUI.Node_Graph) -> u64 {
	if model == nil do return 0
	h := level_pcg_hash64(0x5355_4247_5241_5048)
	for &node in model.nodes {
		if !node.alive do continue
		if level_pcg_node_is_subgraph_like(node.type_name) || node.type_name == LEVEL_PCG_FOR_LOOP_TYPE {
			ref, _ := level_pcg_subgraph_config_ref(model, &node)
			for i in 0 ..< len(ref) {
				h = level_pcg_hash_combine(h, u64(ref[i]))
			}
			h = level_pcg_hash_combine(h, 0xFF)
		} else if node.type_name == LEVEL_PCG_SUBGRAPH_INPUT_TYPE ||
		          node.type_name == LEVEL_PCG_SUBGRAPH_OUTPUT_TYPE {
			name, _ := level_pcg_config_text(model, &node, LEVEL_PCG_SUBGRAPH_NAME_KEY)
			for i in 0 ..< len(name) {
				h = level_pcg_hash_combine(h, u64(name[i]))
			}
			h = level_pcg_hash_combine(h, 0xFE)
		}
	}
	return h
}

@(private)
level_pcg_subgraph_set_value_port :: proc(
	model: ^CGUI.Node_Graph,
	node_id: CGUI.Graph_Node_ID,
	direction: CGUI.Graph_Port_Direction,
	type_name: string,
) {
	if model == nil do return
	node := CGUI.Node_Graph_Node_Of(model, node_id)
	if node == nil do return
	port_type := len(type_name) > 0 ? type_name : LEVEL_PCG_TYPE_POINTS
	port := level_pcg_subgraph_port_of(node, direction, LEVEL_PCG_SUBGRAPH_VALUE_PORT)
	if port != nil && port.type == port_type do return
	desc := level_pcg_subgraph_port_desc(LEVEL_PCG_SUBGRAPH_VALUE_PORT, port_type, direction)
	CGUI.Graph_Set_Ports(model, node_id, []CGUI.Graph_Port_Desc{desc})
}

// level_pcg_subgraph_sync_panel updates dynamic PCG Subgraph pins from the
// referenced assets and types the current graph's Subgraph Input/Output nodes
// from its own interface metadata.
@(private)
level_pcg_subgraph_sync_panel :: proc(model: ^CGUI.Node_Graph, graph_path: string) -> bool {
	if model == nil do return false
	all_ok := true
	for &node in model.nodes {
		if !node.alive do continue
		if !level_pcg_node_is_subgraph_like(node.type_name) && node.type_name != LEVEL_PCG_FOR_LOOP_TYPE do continue
		if !level_pcg_subgraph_sync_node_ports(model, node.id, graph_path) {
			all_ok = false
		}
	}
	if len(graph_path) == 0 || !os.exists(graph_path) do return all_ok
	data, read_err := os.read_entire_file(graph_path, context.temp_allocator)
	if read_err != nil || len(data) == 0 do return all_ok
	meta := formats.pcg_graph_metadata_parse(string(data), context.temp_allocator)
	defer formats.pcg_graph_metadata_destroy(&meta, context.temp_allocator)
	if !meta.is_pcg do return all_ok
	for &node in model.nodes {
		if !node.alive do continue
		if node.type_name == LEVEL_PCG_SUBGRAPH_INPUT_TYPE {
			name, _ := level_pcg_config_text(model, &node, LEVEL_PCG_SUBGRAPH_NAME_KEY)
			for &port in meta.inputs {
				if strings.equal_fold(port.name, name) {
					level_pcg_subgraph_set_value_port(
						model, node.id, .Output, port.type,
					)
					break
				}
			}
		} else if node.type_name == LEVEL_PCG_SUBGRAPH_OUTPUT_TYPE {
			name, _ := level_pcg_config_text(model, &node, LEVEL_PCG_SUBGRAPH_NAME_KEY)
			for &port in meta.outputs {
				if strings.equal_fold(port.name, name) {
					level_pcg_subgraph_set_value_port(
						model, node.id, .Input, port.type,
					)
					break
				}
			}
		}
	}
	return all_ok
}

@(private)
level_pcg_subgraph_norm :: proc(path: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	i := 0
	for strings.has_prefix(path[i:], "./") do i += 2
	for ; i < len(path); i += 1 {
		c := path[i]
		if c == '\\' do c = '/'
		if c >= 'A' && c <= 'Z' do c += 'a' - 'A'
		strings.write_byte(&b, c)
	}
	return strings.to_string(b)
}

@(private)
level_pcg_subgraph_basename :: proc(path: string) -> string {
	for i := len(path) - 1; i >= 0; i -= 1 {
		if path[i] == '/' || path[i] == '\\' do return path[i + 1:]
	}
	return path
}

@(private)
level_pcg_subgraph_dirname :: proc(path: string) -> string {
	for i := len(path) - 1; i >= 0; i -= 1 {
		if path[i] == '/' || path[i] == '\\' do return path[:i]
	}
	return ""
}

@(private)
level_pcg_subgraph_find_entry :: proc(env: ^LEVEL_PCG_EVAL_ENV, ref: string) -> (int, bool) {
	if env == nil || len(ref) == 0 do return -1, false
	norm_ref := level_pcg_subgraph_norm(ref)
	base_dirs: [2]string
	base_count := 0
	for base in ([]string{env.graph_source, env.graph_path}) {
		if len(base) == 0 do continue
		dir := level_pcg_subgraph_dirname(level_pcg_subgraph_norm(base))
		if len(dir) > 0 {
			base_dirs[base_count] = dir
			base_count += 1
			if base_count >= len(base_dirs) do break
		}
	}
	has_dir := false
	for i in 0 ..< len(norm_ref) {
		if norm_ref[i] == '/' do has_dir = true
	}
	for &entry, index in env.input.subgraphs {
		norm_path := level_pcg_subgraph_norm(entry.path)
		norm_source := level_pcg_subgraph_norm(entry.source)
		norm_entry_ref := level_pcg_subgraph_norm(entry.ref)
		if norm_ref == norm_path || norm_ref == norm_source ||
		   (len(norm_entry_ref) > 0 && norm_ref == norm_entry_ref) {
			return index, true
		}
		for dir_i in 0 ..< base_count {
			candidate := strings.concatenate(
				{base_dirs[dir_i], "/", norm_ref}, context.temp_allocator,
			)
			if candidate == norm_path || candidate == norm_source {
				return index, true
			}
		}
		if !has_dir {
			if level_pcg_subgraph_basename(norm_path) == norm_ref ||
			   level_pcg_subgraph_basename(norm_source) == norm_ref {
				return index, true
			}
		}
	}
	return -1, false
}

@(private)
level_pcg_subgraph_same_path :: proc(a, b: string) -> bool {
	if len(a) == 0 || len(b) == 0 do return false
	return level_pcg_subgraph_norm(a) == level_pcg_subgraph_norm(b)
}

@(private)
level_pcg_subgraph_identity :: proc(entry: LEVEL_PCG_SUBGRAPH_TEXT) -> string {
	if len(entry.path) > 0 do return entry.path
	if len(entry.source) > 0 do return entry.source
	return entry.ref
}

@(private)
level_pcg_subgraph_port_of :: proc(
	node: ^CGUI.Graph_Node,
	direction: CGUI.Graph_Port_Direction,
	name: string,
) -> ^CGUI.Graph_Port {
	if node == nil do return nil
	for &port in node.ports {
		if !port.alive || !strings.equal_fold(port.name, name) do continue
		if direction == .Input && port.direction != .Input && port.direction != .Both do continue
		if direction == .Output && port.direction != .Output && port.direction != .Both do continue
		return &port
	}
	return nil
}

@(private)
level_pcg_subgraph_bind_parameters :: proc(
	graph: ^CGUI.Node_Graph,
	defs: []formats.PCG_Graph_Parameter,
	env: ^LEVEL_PCG_EVAL_ENV,
	extras: []LEVEL_PCG_PARAMETER_VALUE = nil,
) -> bool {
	if graph == nil do return false
	if len(defs) == 0 && len(extras) == 0 do return true
	values := make([dynamic]LEVEL_PCG_PARAMETER_VALUE, 0, len(defs) + len(extras), env.allocator)
	defer delete(values)
	for def in defs {
		lo, hi := level_pcg_parameters_range(
			def.have_min, def.have_max, def.min_value, def.max_value,
		)
		value := def.default_value
		if def.have_min && value < lo do value = lo
		if def.have_max && value > hi do value = hi
		for parameter in env.input.parameters {
			if !strings.equal_fold(parameter.name, def.name) do continue
			if !level_pcg_parameter_finite(parameter.value) do continue
			value = parameter.value
			if def.have_min && value < lo do value = lo
			if def.have_max && value > hi do value = hi
		}
		append(&values, LEVEL_PCG_PARAMETER_VALUE{name = def.name, value = value})
	}
	for extra in extras {
		replaced := false
		for &value in values {
			if strings.equal_fold(value.name, extra.name) {
				value.value = extra.value
				replaced = true
				break
			}
		}
		if !replaced do append(&values, extra)
	}
	return level_pcg_parameters_bind_graph(graph, values[:], env.result, env.allocator)
}

// level_pcg_subgraph_interface_resolve resolves a subgraph reference against
// the worker snapshot, rejects cycles/nesting and parses + validates its
// declared interface. The returned metadata is owned by the caller.
@(private)
level_pcg_subgraph_interface_resolve :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^CGUI.Graph_Node,
	ref: string,
) -> (entry_index: int, meta: formats.PCG_Graph_Metadata, ok: bool) {
	entry_index = -1
	index, found := level_pcg_subgraph_find_entry(env, ref)
	if !found {
		level_pcg_eval_diag(env, node, "Subgraph '%s' is missing", ref)
		return -1, meta, false
	}
	entry := env.input.subgraphs[index]
	identity := level_pcg_subgraph_identity(entry)
	if len(env.subgraph_stack) >= LEVEL_PCG_SUBGRAPH_NESTING_LIMIT {
		level_pcg_eval_diag(env, node, "PCG subgraph nesting limit exceeded")
		return -1, meta, false
	}
	if level_pcg_subgraph_same_path(identity, env.graph_path) {
		level_pcg_eval_diag(env, node, "Subgraph cycle detected at '%s'", ref)
		return -1, meta, false
	}
	for active in env.subgraph_stack {
		if level_pcg_subgraph_same_path(identity, active) {
			level_pcg_eval_diag(env, node, "Subgraph cycle detected at '%s'", ref)
			return -1, meta, false
		}
	}

	meta = formats.pcg_graph_metadata_parse(entry.text, env.allocator)
	if !meta.is_pcg {
		level_pcg_eval_diag(env, node, "Subgraph '%s' is not a PCG graph asset", ref)
		return -1, meta, false
	}
	for port in meta.inputs {
		if !level_pcg_subgraph_type_valid(port.type) {
			level_pcg_eval_diag(
				env, node, "Subgraph '%s' input '%s' has unknown type '%s'",
				ref, port.name, port.type,
			)
			return -1, meta, false
		}
	}
	for port in meta.outputs {
		if !level_pcg_subgraph_type_valid(port.type) {
			level_pcg_eval_diag(
				env, node, "Subgraph '%s' output '%s' has unknown type '%s'",
				ref, port.name, port.type,
			)
			return -1, meta, false
		}
	}
	if len(meta.outputs) == 0 {
		level_pcg_eval_diag(env, node, "Subgraph '%s' has no interface outputs", ref)
		return -1, meta, false
	}
	return index, meta, true
}

// level_pcg_subgraph_eval_inputs evaluates every wired interface input of a
// subgraph-like node in the parent environment. Binding names borrow from meta.
@(private)
level_pcg_subgraph_eval_inputs :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^CGUI.Graph_Node,
	ref: string,
	meta: ^formats.PCG_Graph_Metadata,
	depth: int,
) -> (bindings: [dynamic]LEVEL_PCG_SUBGRAPH_BINDING, ok: bool) {
	bindings = make([dynamic]LEVEL_PCG_SUBGRAPH_BINDING, 0, len(meta.inputs), env.allocator)
	for &port in meta.inputs {
		parent_port := level_pcg_subgraph_port_of(node, .Input, port.name)
		if parent_port == nil {
			level_pcg_eval_diag(
				env, node, "Subgraph '%s' has no pin for input '%s'", ref, port.name,
			)
			return bindings, false
		}
		handle := -1
		wired := false
		for &wire in env.graph.wires {
			if !wire.alive || wire.to_node != node.id || wire.to_port != parent_port.id do continue
			source := CGUI.Node_Graph_Node_Of(env.graph, wire.from_node)
			if source == nil {
				level_pcg_eval_diag(env, node, "'%s' is wired from a missing node", port.name)
				return bindings, false
			}
			handle = level_pcg_eval_node_output(env, source, wire.from_port, depth + 1)
			wired = true
			break
		}
		if !wired {
			level_pcg_eval_diag(
				env, node, "Subgraph '%s' input '%s' is not connected", ref, port.name,
			)
			return bindings, false
		}
		append(&bindings, LEVEL_PCG_SUBGRAPH_BINDING{name = port.name, handle = handle})
	}
	return bindings, true
}

@(private)
LEVEL_PCG_NESTED_ENV_SAVE :: struct {
	graph:           ^CGUI.Node_Graph,
	graph_path:      string,
	graph_source:    string,
	memo:            map[CGUI.Graph_Node_ID]int,
	output_memo:     map[LEVEL_PCG_OUTPUT_KEY]int,
	stat_counts:     map[CGUI.Graph_Node_ID]int,
	active:          map[CGUI.Graph_Node_ID]bool,
	subgraph_inputs: []LEVEL_PCG_SUBGRAPH_BINDING,
	seed:            u64,
}

// level_pcg_env_push_nested swaps the evaluator onto a subgraph/loop body graph
// with fresh memo maps, bound interface inputs and the given seed.
@(private)
level_pcg_env_push_nested :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	graph: ^CGUI.Node_Graph,
	path, source: string,
	bindings: []LEVEL_PCG_SUBGRAPH_BINDING,
	seed: u64,
) -> LEVEL_PCG_NESTED_ENV_SAVE {
	saved := LEVEL_PCG_NESTED_ENV_SAVE {
		graph           = env.graph,
		graph_path      = env.graph_path,
		graph_source    = env.graph_source,
		memo            = env.memo,
		output_memo     = env.output_memo,
		stat_counts     = env.stat_counts,
		active          = env.active,
		subgraph_inputs = env.subgraph_inputs,
		seed            = env.input.seed,
	}
	env.graph = graph
	env.graph_path = path
	env.graph_source = source
	env.memo = make(map[CGUI.Graph_Node_ID]int, env.allocator)
	env.output_memo = make(map[LEVEL_PCG_OUTPUT_KEY]int, env.allocator)
	env.stat_counts = make(map[CGUI.Graph_Node_ID]int, env.allocator)
	env.active = make(map[CGUI.Graph_Node_ID]bool, env.allocator)
	env.subgraph_inputs = bindings
	env.input.seed = seed
	return saved
}

@(private)
level_pcg_env_pop_nested :: proc(env: ^LEVEL_PCG_EVAL_ENV, saved: ^LEVEL_PCG_NESTED_ENV_SAVE) {
	delete(env.memo)
	delete(env.output_memo)
	delete(env.stat_counts)
	delete(env.active)
	env.graph = saved.graph
	env.graph_path = saved.graph_path
	env.graph_source = saved.graph_source
	env.memo = saved.memo
	env.output_memo = saved.output_memo
	env.stat_counts = saved.stat_counts
	env.active = saved.active
	env.subgraph_inputs = saved.subgraph_inputs
	env.input.seed = saved.seed
	saved^ = {}
}

@(private)
level_pcg_subgraph_node_name :: proc(
	graph: ^CGUI.Node_Graph,
	node: ^CGUI.Graph_Node,
) -> (string, bool) {
	if text, found := level_pcg_config_text(graph, node, LEVEL_PCG_SUBGRAPH_NAME_KEY); found {
		cleaned := strings.trim_space(text)
		if len(cleaned) > 0 do return cleaned, true
	}
	return "", false
}

@(private)
level_pcg_subgraph_find_io_node :: proc(
	graph: ^CGUI.Node_Graph,
	type_name, name: string,
) -> ^CGUI.Graph_Node {
	if graph == nil || len(name) == 0 do return nil
	for &node in graph.nodes {
		if !node.alive || node.type_name != type_name do continue
		config_name, found := level_pcg_subgraph_node_name(graph, &node)
		if found && strings.equal_fold(config_name, name) do return &node
	}
	return nil
}

@(private)
level_pcg_eval_subgraph_input_node :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^CGUI.Graph_Node,
) -> int {
	name, found := level_pcg_subgraph_node_name(env.graph, node)
	if !found {
		level_pcg_eval_diag(env, node, "%s is missing its interface name", node.type_name)
		return -1
	}
	for binding in env.subgraph_inputs {
		if strings.equal_fold(binding.name, name) do return binding.handle
	}
	level_pcg_eval_diag(env, node, "%s '%s' is not bound", node.type_name, name)
	return -1
}

@(private)
level_pcg_eval_subgraph_output_node :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^CGUI.Graph_Node,
	depth: int,
) -> int {
	return level_pcg_eval_input_set(env, node, LEVEL_PCG_SUBGRAPH_VALUE_PORT, depth)
}

@(private)
level_pcg_eval_subgraph_node :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^CGUI.Graph_Node,
	depth: int,
) -> int {
	ref, have_ref := level_pcg_subgraph_config_ref(env.graph, node)
	if !have_ref {
		level_pcg_eval_diag(env, node, "%s needs a Graph asset reference", node.type_name)
		return -1
	}
	entry_index, meta, resolved := level_pcg_subgraph_interface_resolve(env, node, ref)
	defer formats.pcg_graph_metadata_destroy(&meta, env.allocator)
	if !resolved do return -1
	entry := env.input.subgraphs[entry_index]
	identity := level_pcg_subgraph_identity(entry)

	bindings, bindings_ok := level_pcg_subgraph_eval_inputs(env, node, ref, &meta, depth)
	defer delete(bindings)
	if !bindings_ok do return -1

	nested: CGUI.Node_Graph
	CGUI.Graph_Defaults(&nested)
	nested.policy.type_compatible = level_pcg_type_compatible
	level_pcg_register_catalog(&nested)
	// Graph_Load_Into's scratch graph leaks its cycle scratch buffers when cycle
	// checking is active; evaluation's active-node guard still rejects cycles.
	nested.policy.allow_cycles = true
	loaded := CGUI.Graph_Load_Into(&nested, entry.text, false)
	nested.policy.allow_cycles = false
	if !loaded {
		CGUI.Graph_Free_Storage(&nested)
		level_pcg_eval_diag(env, node, "Subgraph '%s' could not be parsed", ref)
		return -1
	}
	defer CGUI.Graph_Free_Storage(&nested)
	if !level_pcg_subgraph_bind_parameters(&nested, meta.parameters[:], env) do return -1

	saved := level_pcg_env_push_nested(
		env, cast(^CGUI.Node_Graph)rawptr(&nested), entry.path,
		len(entry.source) > 0 ? entry.source : entry.path,
		bindings[:], env.input.seed,
	)
	popped := false
	defer if !popped do level_pcg_env_pop_nested(env, &saved)
	append(&env.subgraph_stack, identity)
	defer resize(&env.subgraph_stack, len(env.subgraph_stack) - 1)

	Output_Mapping :: struct {
		port: CGUI.Graph_Port_ID,
		set:  int,
	}
	mappings := make([dynamic]Output_Mapping, 0, len(meta.outputs), env.allocator)
	defer delete(mappings)

	first_set := -1
	for &port in meta.outputs {
		parent_port := level_pcg_subgraph_port_of(node, .Output, port.name)
		if parent_port == nil {
			level_pcg_eval_diag(
				env, node, "Subgraph '%s' has no pin for output '%s'", ref, port.name,
			)
			return -1
		}
		out_node := level_pcg_subgraph_find_io_node(&nested, LEVEL_PCG_SUBGRAPH_OUTPUT_TYPE, port.name)
		if out_node == nil {
			level_pcg_eval_diag(
				env, node, "Subgraph '%s' has no output node named '%s'", ref, port.name,
			)
			return -1
		}
		set_index := level_pcg_eval_node(env, out_node, depth + 1)
		if set_index < 0 do return -1
		append(&mappings, Output_Mapping{port = parent_port.id, set = set_index})
		if first_set < 0 do first_set = set_index
	}
	level_pcg_env_pop_nested(env, &saved)
	popped = true
	for mapping in mappings {
		env.output_memo[LEVEL_PCG_OUTPUT_KEY{node = node.id, port = mapping.port}] = mapping.set
	}
	return first_set
}

@(private)
level_pcg_register_subgraph_nodes :: proc(model: ^CGUI.Node_Graph) {
	if model == nil do return
	subgraph_type := lg_type(LEVEL_PCG_SUBGRAPH_TYPE, "Subgraph",
		"Evaluates a referenced .bgraph asset through its typed interface",
		nil, nil,
		[]CGUI.Graph_Config_Entry{
			{key = LEVEL_PCG_SUBGRAPH_KEY, value = CGUI.Graph_Value("")},
		},
	)
	subgraph_type.configure = level_pcg_subgraph_configure
	CGUI.Graph_Register_Type(model, subgraph_type)
	for blueprint_name in ([?]string{LEVEL_PCG_BLUEPRINT_TYPE, LEVEL_PCG_BLUEPRINT_ALIAS_TYPE}) {
		blueprint_type := lg_type(blueprint_name, "Subgraph",
			"Evaluates a referenced .bgraph through its dynamic interface (PCG Blueprint element)",
			nil, nil,
			[]CGUI.Graph_Config_Entry{
				{key = LEVEL_PCG_SUBGRAPH_KEY, value = CGUI.Graph_Value("")},
			},
		)
		blueprint_type.configure = level_pcg_subgraph_configure
		CGUI.Graph_Register_Type(model, blueprint_type)
	}
	CGUI.Graph_Register_Type(model, lg_type(LEVEL_PCG_SUBGRAPH_INPUT_TYPE, "Subgraph",
		"Binds one typed subgraph interface input to a point set or asset type",
		nil,
		[]CGUI.Graph_Port_Desc{
			level_pcg_subgraph_port_desc(LEVEL_PCG_SUBGRAPH_VALUE_PORT, LEVEL_PCG_TYPE_POINTS, .Output),
		},
		[]CGUI.Graph_Config_Entry{
			{key = LEVEL_PCG_SUBGRAPH_NAME_KEY, value = CGUI.Graph_Value("Input")},
		},
	))
	CGUI.Graph_Register_Type(model, lg_type(LEVEL_PCG_SUBGRAPH_OUTPUT_TYPE, "Subgraph",
		"Sends one typed subgraph interface output back to the calling node",
		[]CGUI.Graph_Port_Desc{
			level_pcg_subgraph_port_desc(LEVEL_PCG_SUBGRAPH_VALUE_PORT, LEVEL_PCG_TYPE_POINTS, .Input),
		},
		nil,
		[]CGUI.Graph_Config_Entry{
			{key = LEVEL_PCG_SUBGRAPH_NAME_KEY, value = CGUI.Graph_Value("Output")},
		},
	))
}

@(private)
LEVEL_PCG_SUBGRAPH_COLLECT_STATE :: struct {
	out:     ^[dynamic]LEVEL_PCG_SUBGRAPH_TEXT,
	visited: ^map[string]bool,
}

@(private)
level_pcg_subgraph_collect_one :: proc(
	path: string,
	depth: int,
	allocator: mem.Allocator,
	state: ^LEVEL_PCG_SUBGRAPH_COLLECT_STATE,
) {
	if depth > LEVEL_PCG_SUBGRAPH_NESTING_LIMIT do return
	if len(state.out^) >= LEVEL_PCG_SUBGRAPH_COLLECT_LIMIT do return
	data, read_err := os.read_entire_file(path, allocator)
	if read_err != nil || len(data) == 0 {
		if data != nil do delete(data, allocator)
		return
	}
	defer delete(data, allocator)
	meta := formats.pcg_graph_metadata_parse(string(data), allocator)
	defer formats.pcg_graph_metadata_destroy(&meta, allocator)
	for ref in meta.subgraphs {
		if len(state.out^) >= LEVEL_PCG_SUBGRAPH_COLLECT_LIMIT do break
		child_path := level_pcg_graph_resolve_ref(path, ref, allocator)
		if len(child_path) == 0 do continue
		key := strings.to_lower(level_pcg_subgraph_norm(child_path), allocator)
		if state.visited^[key] {
			delete(key, allocator)
			delete(child_path, allocator)
			continue
		}
		state.visited^[key] = true
		child_data, child_err := os.read_entire_file(child_path, allocator)
		if child_err != nil || len(child_data) == 0 {
			if child_data != nil do delete(child_data, allocator)
			delete(child_path, allocator)
			continue
		}
		source := level_pcg_graph_asset_source(child_path, allocator)
		append(state.out, LEVEL_PCG_SUBGRAPH_TEXT {
			path   = child_path,
			source = source,
			ref    = strings.clone(ref, allocator),
			text   = strings.clone(string(child_data), allocator),
		})
		delete(child_data, allocator)
		level_pcg_subgraph_collect_one(child_path, depth + 1, allocator, state)
	}
}

// level_pcg_subgraphs_collect recursively reads every `.bgraph` referenced by
// the main graph (and its subgraphs) so evaluation workers stay filesystem-free.
@(private)
level_pcg_subgraphs_collect :: proc(
	main_path: string,
	allocator: mem.Allocator,
) -> []LEVEL_PCG_SUBGRAPH_TEXT {
	if len(main_path) == 0 do return nil
	out := make([dynamic]LEVEL_PCG_SUBGRAPH_TEXT, 0, 4, allocator)
	visited := make(map[string]bool)
	defer {
		for key in visited do delete(key, allocator)
		delete(visited)
	}
	main_key := strings.to_lower(level_pcg_subgraph_norm(main_path), allocator)
	visited[main_key] = true
	state := LEVEL_PCG_SUBGRAPH_COLLECT_STATE{out = &out, visited = &visited}
	level_pcg_subgraph_collect_one(main_path, 0, allocator, &state)
	if len(out) == 0 {
		delete(out)
		return nil
	}
	return out[:]
}

@(private)
level_pcg_subgraph_write_port_list :: proc(
	b: ^strings.Builder,
	label: string,
	ports: []formats.PCG_Graph_Port,
) {
	if len(ports) == 0 do return
	if strings.builder_len(b^) > 0 do strings.write_string(b, "; ")
	fmt.sbprintf(b, "%s:", label)
	for port, i in ports {
		if i > 0 do strings.write_string(b, ", ")
		fmt.sbprintf(b, "%s (%s)", port.name, port.type)
	}
}

// level_pcg_subgraph_interface_summary formats the declared interface for the
// graph panel status line.
@(private)
level_pcg_subgraph_interface_summary :: proc(
	meta: ^formats.PCG_Graph_Metadata,
	allocator := context.temp_allocator,
) -> string {
	if meta == nil do return ""
	b := strings.builder_make(allocator)
	level_pcg_subgraph_write_port_list(&b, "inputs", meta.inputs[:])
	level_pcg_subgraph_write_port_list(&b, "outputs", meta.outputs[:])
	return strings.to_string(b)
}

@(private)
level_pcg_subgraph_interface_from_text :: proc(
	text: string,
	allocator := context.temp_allocator,
) -> string {
	meta := formats.pcg_graph_metadata_parse(text, allocator)
	defer formats.pcg_graph_metadata_destroy(&meta, allocator)
	return level_pcg_subgraph_interface_summary(&meta, allocator)
}

// level_pcg_subgraph_inline_node expands a PCG Subgraph node into the parent
// graph. The node is replaced by the subgraph's internal nodes and wires, with
// interface wires spliced in directly, nested graph references rebased and
// child parameter declarations carried over when the parent does not already
// declare them. Any failure restores the parent graph from a snapshot.
LEVEL_PCG_SUBGRAPH_INLINE_RESULT :: struct {
	ok:                bool,
	message:           string, // owned
	nodes_added:       int,
	inputs_connected:  int,
	outputs_connected: int,
	parameters_added:  int,
}

@(private)
LEVEL_PCG_INLINE_PORT_KEY :: struct {
	node: CGUI.Graph_Node_ID,
	port: CGUI.Graph_Port_ID,
}

@(private)
LEVEL_PCG_INLINE_END :: struct {
	node:   CGUI.Graph_Node_ID,
	port:   CGUI.Graph_Port_ID,
	colour: CGUI.Colour,
}

@(private)
LEVEL_PCG_INLINE_ROUTE :: struct {
	name:         string, // borrowed from the parsed interface metadata
	parent_port:  CGUI.Graph_Port_ID,
	ext:          [dynamic]LEVEL_PCG_INLINE_END,
	child_source: LEVEL_PCG_INLINE_END,
	have_source:  bool,
}

@(private)
level_pcg_subgraph_inline_result_free :: proc(
	result: ^LEVEL_PCG_SUBGRAPH_INLINE_RESULT,
	allocator := context.allocator,
) {
	if result == nil do return
	if len(result.message) > 0 do delete(result.message, allocator)
	result^ = {}
}

@(private)
level_pcg_inline_error :: proc(
	model: ^CGUI.Node_Graph,
	before: string,
	allocator: mem.Allocator,
	format: string,
	args: ..any,
) -> LEVEL_PCG_SUBGRAPH_INLINE_RESULT {
	if model != nil && len(before) > 0 {
		old_allow_cycles := model.policy.allow_cycles
		model.policy.allow_cycles = true
		_ = CGUI.Graph_Load_Into(model, before, false)
		model.policy.allow_cycles = old_allow_cycles
	}
	return LEVEL_PCG_SUBGRAPH_INLINE_RESULT {
		ok      = false,
		message = fmt.aprintf(format, ..args, allocator = allocator),
	}
}

@(private)
level_pcg_inline_skip_node :: proc(node: ^CGUI.Graph_Node) -> bool {
	if node == nil do return true
	return node.type_name == LEVEL_PCG_SUBGRAPH_INPUT_TYPE ||
		node.type_name == LEVEL_PCG_SUBGRAPH_OUTPUT_TYPE
}

@(private)
level_pcg_inline_is_graph_ref_key :: proc(key: string) -> bool {
	return strings.equal_fold(key, LEVEL_PCG_SUBGRAPH_KEY) ||
		strings.equal_fold(key, "Subgraph") ||
		strings.equal_fold(key, "Subgraph Asset") ||
		strings.equal_fold(key, "Graph Asset")
}

@(private)
level_pcg_inline_metadata_parameter_declared :: proc(
	metadata: map[string]string,
	name: string,
) -> bool {
	if len(name) == 0 do return false
	for key in metadata {
		rest, is_param := level_pcg_validation_param_prefix(key)
		if !is_param do continue
		clean := strings.trim_space(rest)
		if head, ok := level_pcg_validation_strip_suffix_fold(clean, ".description"); ok {
			clean = head
		} else if head, ok := level_pcg_validation_strip_suffix_fold(clean, ".min"); ok {
			clean = head
		} else if head, ok := level_pcg_validation_strip_suffix_fold(clean, ".max"); ok {
			clean = head
		}
		if strings.equal_fold(strings.trim_space(clean), name) do return true
	}
	return false
}

@(private)
level_pcg_inline_rebase_graph_ref :: proc(
	value, child_path, parent_path: string,
) -> (rebased: string, owned: bool) {
	if len(parent_path) == 0 || len(child_path) == 0 do return "", false
	cleaned := strings.trim_space(value)
	if len(cleaned) < 7 || !strings.equal_fold(cleaned[len(cleaned) - 7:], ".bgraph") {
		return "", false
	}
	resolved := level_pcg_graph_resolve_ref(child_path, cleaned, context.temp_allocator)
	if len(resolved) == 0 do return "", false
	parent_dir := filepath.dir(parent_path)
	if len(parent_dir) == 0 do return "", false
	rel, rel_err := filepath.rel(parent_dir, resolved, context.allocator)
	if rel_err != nil || len(rel) == 0 {
		if len(rel) > 0 do delete(rel, context.allocator)
		return "", false
	}
	return rel, true
}

@(private)
level_pcg_inline_connect :: proc(
	model: ^CGUI.Node_Graph,
	from_node: CGUI.Graph_Node_ID,
	from_port: CGUI.Graph_Port_ID,
	to_node: CGUI.Graph_Node_ID,
	to_port: CGUI.Graph_Port_ID,
	colour: CGUI.Colour,
) -> bool {
	if CGUI.Graph_Wire_Find(model, from_node, from_port, to_node, to_port).index != 0 do return true
	if !CGUI.Graph_Connect_Valid(model, from_node, from_port, to_node, to_port) do return false
	return CGUI.Graph_Connect(model, from_node, from_port, to_node, to_port, colour).index != 0
}

@(private)
level_pcg_inline_clone_node :: proc(
	parent: ^CGUI.Node_Graph,
	src: ^CGUI.Graph_Node,
	offset: CGUI.Vec2,
	child_path, parent_path: string,
	node_map: ^map[CGUI.Graph_Node_ID]CGUI.Graph_Node_ID,
	port_map: ^map[LEVEL_PCG_INLINE_PORT_KEY]CGUI.Graph_Port_ID,
) -> CGUI.Graph_Node_ID {
	dst := CGUI.Graph_Node_Slot(parent)
	dst.kind = src.kind
	if len(src.type_name) > 0 do dst.type_name = strings.clone(src.type_name)
	if len(src.title) > 0 do dst.title = strings.clone(src.title)
	if len(src.short_title) > 0 do dst.short_title = strings.clone(src.short_title)
	dst.pos = CGUI.Vec2{src.pos.x + offset.x, src.pos.y + offset.y}
	dst.size = src.size
	dst.min_size = src.min_size
	dst.max_size = src.max_size
	dst.colour = src.colour
	dst.selected = false
	dst.collapsed = src.collapsed
	dst.collapsible = src.collapsible
	dst.resizable = src.resizable
	if len(src.reroute_input_type) > 0 do dst.reroute_input_type = strings.clone(src.reroute_input_type)
	if len(src.reroute_output_type) > 0 do dst.reroute_output_type = strings.clone(src.reroute_output_type)
	for entry in src.config {
		value := CGUI.Graph_Value_Clone(entry.value)
		if text, is_text := entry.value.(string); is_text {
			if level_pcg_inline_is_graph_ref_key(entry.key) ||
			   (len(text) >= 7 && strings.equal_fold(text[len(text) - 7:], ".bgraph")) {
				if rebased, owned := level_pcg_inline_rebase_graph_ref(text, child_path, parent_path); owned {
					CGUI.Graph_Value_Free(value)
					value = CGUI.Graph_Value(rebased)
				}
			}
		}
		append(&dst.config, CGUI.Graph_Config_Entry{
			key            = strings.clone(entry.key),
			value          = value,
			read_only      = entry.read_only,
			hidden_in_body = entry.hidden_in_body,
			options        = entry.options,
		})
	}
	for &port in src.ports {
		if !port.alive do continue
		desc := CGUI.Graph_Port_Desc{
			name                = port.name,
			direction           = port.direction,
			port_kind           = port.port_kind,
			type                = port.type,
			colour              = port.colour,
			capacity            = port.capacity,
			default_value       = port.default_value,
			tooltip             = port.tooltip,
			visible             = port.visible,
			components_expanded = port.components_expanded,
		}
		new_id := CGUI.Graph_Add_Port(dst, desc)
		port_map^[LEVEL_PCG_INLINE_PORT_KEY{node = src.id, port = port.id}] = new_id
	}
	for &port in src.ports {
		if !port.alive || port.component_of.index == 0 do continue
		new_id, found := port_map^[LEVEL_PCG_INLINE_PORT_KEY{node = src.id, port = port.id}]
		if !found do continue
		parent_id, parent_found := port_map^[LEVEL_PCG_INLINE_PORT_KEY{node = src.id, port = port.component_of}]
		if !parent_found do continue
		if new_port := CGUI.Node_Graph_Port_Of(parent, dst.id, new_id); new_port != nil {
			new_port.component_of = parent_id
			new_port.component = port.component
		}
	}
	node_map^[src.id] = dst.id
	return dst.id
}

@(private)
level_pcg_subgraph_inline_node :: proc(
	model: ^CGUI.Node_Graph,
	node_id: CGUI.Graph_Node_ID,
	base_path: string,
	allocator := context.allocator,
) -> LEVEL_PCG_SUBGRAPH_INLINE_RESULT {
	if model == nil {
		return level_pcg_inline_error(nil, "", allocator, "PCG graph is missing")
	}
	node := CGUI.Node_Graph_Node_Of(model, node_id)
	if node == nil || !node.alive {
		return level_pcg_inline_error(nil, "", allocator, "PCG Subgraph node is missing")
	}
	if node.type_name == LEVEL_PCG_FOR_LOOP_TYPE {
		return level_pcg_inline_error(
			nil, "", allocator, "For Loop nodes cannot be inlined; open the subgraph instead",
		)
	}
	if !level_pcg_node_is_subgraph_like(node.type_name) {
		return level_pcg_inline_error(nil, "", allocator, "Select a PCG Subgraph node to inline")
	}
	ref, have_ref := level_pcg_subgraph_config_ref(model, node)
	if !have_ref {
		return level_pcg_inline_error(
			nil, "", allocator, "PCG Subgraph node needs a Graph asset reference",
		)
	}
	ref = strings.clone(ref, context.temp_allocator)
	path := level_pcg_graph_resolve_ref(base_path, ref, context.temp_allocator)
	if len(path) == 0 {
		return level_pcg_inline_error(nil, "", allocator, "Subgraph '%s' is missing", ref)
	}
	data, read_err := os.read_entire_file(path, context.temp_allocator)
	if read_err != nil || len(data) == 0 {
		return level_pcg_inline_error(nil, "", allocator, "Subgraph '%s' could not be read", ref)
	}
	meta := formats.pcg_graph_metadata_parse(string(data), context.temp_allocator)
	defer formats.pcg_graph_metadata_destroy(&meta, context.temp_allocator)
	if !meta.is_pcg {
		return level_pcg_inline_error(
			nil, "", allocator, "Subgraph '%s' is not a PCG graph asset", ref,
		)
	}
	if len(meta.outputs) == 0 {
		return level_pcg_inline_error(nil, "", allocator, "Subgraph '%s' has no interface outputs", ref)
	}
	for port in meta.inputs {
		if !level_pcg_subgraph_type_valid(port.type) {
			return level_pcg_inline_error(
				nil, "", allocator, "Subgraph '%s' input '%s' has unknown type '%s'",
				ref, port.name, port.type,
			)
		}
	}
	for port in meta.outputs {
		if !level_pcg_subgraph_type_valid(port.type) {
			return level_pcg_inline_error(
				nil, "", allocator, "Subgraph '%s' output '%s' has unknown type '%s'",
				ref, port.name, port.type,
			)
		}
	}
	child: CGUI.Node_Graph
	CGUI.Graph_Defaults(&child)
	child.policy.type_compatible = level_pcg_type_compatible
	level_pcg_register_catalog(&child)
	// Load with cycle checking disabled so Graph_Load_Into's scratch graph does
	// not retain its cycle scratch buffers; parent connects still reject cycles.
	child.policy.allow_cycles = true
	loaded := CGUI.Graph_Load_Into(&child, string(data), false)
	child.policy.allow_cycles = false
	if !loaded {
		CGUI.Graph_Free_Storage(&child)
		return level_pcg_inline_error(nil, "", allocator, "Subgraph '%s' could not be parsed", ref)
	}
	defer CGUI.Graph_Free_Storage(&child)

	parent_pos := node.pos
	parent_size := node.size
	input_routes := make([dynamic]LEVEL_PCG_INLINE_ROUTE, 0, len(meta.inputs))
	defer {
		for &route in input_routes {
			if route.ext != nil do delete(route.ext)
		}
		delete(input_routes)
	}
	output_routes := make([dynamic]LEVEL_PCG_INLINE_ROUTE, 0, len(meta.outputs))
	defer {
		for &route in output_routes {
			if route.ext != nil do delete(route.ext)
		}
		delete(output_routes)
	}
	for port in meta.inputs {
		parent_port := level_pcg_subgraph_port_of(node, .Input, port.name)
		if parent_port == nil {
			return level_pcg_inline_error(
				nil, "", allocator, "PCG Subgraph node is missing pin '%s'", port.name,
			)
		}
		route := LEVEL_PCG_INLINE_ROUTE{name = port.name, parent_port = parent_port.id}
		for &wire in model.wires {
			if !wire.alive || wire.to_node != node_id || wire.to_port != parent_port.id do continue
			append(&route.ext, LEVEL_PCG_INLINE_END{
				node = wire.from_node, port = wire.from_port, colour = wire.colour,
			})
		}
		append(&input_routes, route)
	}
	for port in meta.outputs {
		parent_port := level_pcg_subgraph_port_of(node, .Output, port.name)
		if parent_port == nil {
			return level_pcg_inline_error(
				nil, "", allocator, "PCG Subgraph node is missing pin '%s'", port.name,
			)
		}
		out_node := level_pcg_subgraph_find_io_node(&child, LEVEL_PCG_SUBGRAPH_OUTPUT_TYPE, port.name)
		if out_node == nil {
			return level_pcg_inline_error(
				nil, "", allocator, "Subgraph '%s' has no output node named '%s'", ref, port.name,
			)
		}
		out_port := level_pcg_subgraph_port_of(out_node, .Input, LEVEL_PCG_SUBGRAPH_VALUE_PORT)
		if out_port == nil {
			return level_pcg_inline_error(
				nil, "", allocator, "Subgraph output node '%s' is missing its %s input",
				port.name, LEVEL_PCG_SUBGRAPH_VALUE_PORT,
			)
		}
		found_source := false
		route := LEVEL_PCG_INLINE_ROUTE{name = port.name, parent_port = parent_port.id}
		for &wire in child.wires {
			if !wire.alive || wire.to_node != out_node.id || wire.to_port != out_port.id do continue
			route.child_source = LEVEL_PCG_INLINE_END{
				node = wire.from_node, port = wire.from_port, colour = wire.colour,
			}
			route.have_source = true
			found_source = true
			break
		}
		if !found_source {
			return level_pcg_inline_error(
				nil, "", allocator, "Subgraph output '%s' is not connected", port.name,
			)
		}
		for &wire in model.wires {
			if !wire.alive || wire.from_node != node_id || wire.from_port != parent_port.id do continue
			append(&route.ext, LEVEL_PCG_INLINE_END{
				node = wire.to_node, port = wire.to_port, colour = wire.colour,
			})
		}
		append(&output_routes, route)
	}

	before := CGUI.Graph_Save(model, false)
	defer delete(before, context.allocator)

	min_x, min_y := f32(1e30), f32(1e30)
	clone_count := 0
	for &src in child.nodes {
		if !src.alive || level_pcg_inline_skip_node(&src) do continue
		if clone_count == 0 || src.pos.x < min_x do min_x = src.pos.x
		if clone_count == 0 || src.pos.y < min_y do min_y = src.pos.y
		clone_count += 1
	}
	offset := CGUI.Vec2{0, 0}
	if clone_count > 0 {
		width := parent_size.x > 0 ? parent_size.x : f32(220)
		offset = CGUI.Vec2{parent_pos.x + width + 60 - min_x, parent_pos.y - min_y}
	}
	node_map := make(map[CGUI.Graph_Node_ID]CGUI.Graph_Node_ID)
	defer delete(node_map)
	port_map := make(map[LEVEL_PCG_INLINE_PORT_KEY]CGUI.Graph_Port_ID)
	defer delete(port_map)
	result: LEVEL_PCG_SUBGRAPH_INLINE_RESULT
	for &src in child.nodes {
		if !src.alive || level_pcg_inline_skip_node(&src) do continue
		_ = level_pcg_inline_clone_node(model, &src, offset, path, base_path, &node_map, &port_map)
		result.nodes_added += 1
	}
	for &wire in child.wires {
		if !wire.alive do continue
		from_node, from_ok := node_map[wire.from_node]
		to_node, to_ok := node_map[wire.to_node]
		if !from_ok || !to_ok do continue
		from_port, from_port_ok := port_map[LEVEL_PCG_INLINE_PORT_KEY{
			node = wire.from_node, port = wire.from_port,
		}]
		to_port, to_port_ok := port_map[LEVEL_PCG_INLINE_PORT_KEY{
			node = wire.to_node, port = wire.to_port,
		}]
		if !from_port_ok || !to_port_ok do continue
		if !level_pcg_inline_connect(model, from_node, from_port, to_node, to_port, wire.colour) {
			return level_pcg_inline_error(
				model, before, allocator, "Could not inline wire inside subgraph '%s'", ref,
			)
		}
	}
	parent_index := int(node_id.index) - 1
	if parent_index < 0 || parent_index >= len(model.nodes) ||
	   !model.nodes[parent_index].alive || model.nodes[parent_index].id != node_id {
		return level_pcg_inline_error(model, before, allocator, "PCG Subgraph node is missing")
	}
	CGUI.Graph_Node_Release(model, parent_index)

	for &route in input_routes {
		connected := false
		for &child_node in child.nodes {
			if !child_node.alive || child_node.type_name != LEVEL_PCG_SUBGRAPH_INPUT_TYPE do continue
			child_name, found := level_pcg_subgraph_node_name(&child, &child_node)
			if !found || !strings.equal_fold(child_name, route.name) do continue
			in_port := level_pcg_subgraph_port_of(&child_node, .Output, LEVEL_PCG_SUBGRAPH_VALUE_PORT)
			if in_port == nil do continue
			for &wire in child.wires {
				if !wire.alive || wire.from_node != child_node.id || wire.from_port != in_port.id do continue
				target_node, target_ok := node_map[wire.to_node]
				if !target_ok do continue
				target_port, target_port_ok := port_map[LEVEL_PCG_INLINE_PORT_KEY{
					node = wire.to_node, port = wire.to_port,
				}]
				if !target_port_ok do continue
				for source in route.ext {
					if !level_pcg_inline_connect(model, source.node, source.port, target_node, target_port, source.colour) {
						return level_pcg_inline_error(
							model, before, allocator,
							"Could not connect input '%s' of subgraph '%s'", route.name, ref,
						)
					}
					connected = true
				}
			}
		}
		if connected do result.inputs_connected += 1
	}
	for &route in output_routes {
		source_node := CGUI.Node_Graph_Node_Of(&child, route.child_source.node)
		if source_node == nil {
			return level_pcg_inline_error(
				model, before, allocator, "Subgraph output '%s' is not connected", route.name,
			)
		}
		connected := false
		if mapped_node, mapped := node_map[route.child_source.node]; mapped {
			mapped_port, mapped_port_ok := port_map[LEVEL_PCG_INLINE_PORT_KEY{
				node = route.child_source.node, port = route.child_source.port,
			}]
			if !mapped_port_ok {
				return level_pcg_inline_error(
					model, before, allocator, "Subgraph output '%s' is not connected", route.name,
				)
			}
			for target in route.ext {
				if !level_pcg_inline_connect(model, mapped_node, mapped_port, target.node, target.port, target.colour) {
					return level_pcg_inline_error(
						model, before, allocator,
						"Could not connect output '%s' of subgraph '%s'", route.name, ref,
					)
				}
				connected = true
			}
		} else if source_node.type_name == LEVEL_PCG_SUBGRAPH_INPUT_TYPE {
			source_name, has_name := level_pcg_subgraph_node_name(&child, source_node)
			if !has_name {
				return level_pcg_inline_error(
					model, before, allocator, "Subgraph input node is missing its interface name",
				)
			}
			matched_route := -1
			for &in_route, i in input_routes {
				if strings.equal_fold(in_route.name, source_name) {
					matched_route = i
					break
				}
			}
			if matched_route < 0 {
				return level_pcg_inline_error(
					model, before, allocator,
					"Subgraph output '%s' uses undeclared input '%s'", route.name, source_name,
				)
			}
			for source in input_routes[matched_route].ext {
				for target in route.ext {
					if !level_pcg_inline_connect(model, source.node, source.port, target.node, target.port, target.colour) {
						return level_pcg_inline_error(
							model, before, allocator,
							"Could not connect output '%s' of subgraph '%s'", route.name, ref,
						)
					}
					connected = true
				}
			}
		} else {
			return level_pcg_inline_error(
				model, before, allocator, "Subgraph output '%s' is not connected", route.name,
			)
		}
		if connected do result.outputs_connected += 1
	}
	for def in meta.parameters {
		if len(def.name) == 0 do continue
		if level_pcg_inline_metadata_parameter_declared(model.metadata, def.name) do continue
		CGUI.Graph_Metadata_Set(
			model, fmt.tprintf("parameter:%s", def.name), fmt.tprintf("%v", def.default_value),
		)
		if def.have_min {
			CGUI.Graph_Metadata_Set(
				model, fmt.tprintf("parameter:%s.min", def.name), fmt.tprintf("%v", def.min_value),
			)
		}
		if def.have_max {
			CGUI.Graph_Metadata_Set(
				model, fmt.tprintf("parameter:%s.max", def.name), fmt.tprintf("%v", def.max_value),
			)
		}
		if len(def.description) > 0 {
			CGUI.Graph_Metadata_Set(
				model, fmt.tprintf("parameter:%s.description", def.name), def.description,
			)
		}
		result.parameters_added += 1
	}
	CGUI.Graph_Geometry_Invalidate(model)
	result.ok = true
	if result.parameters_added > 0 {
		result.message = fmt.aprintf(
			"Inlined %d node(s), connected %d input(s) and %d output(s), added %d parameter(s).",
			result.nodes_added, result.inputs_connected, result.outputs_connected,
			result.parameters_added, allocator = allocator,
		)
	} else {
		result.message = fmt.aprintf(
			"Inlined %d node(s), connected %d input(s) and %d output(s).",
			result.nodes_added, result.inputs_connected, result.outputs_connected,
			allocator = allocator,
		)
	}
	return result
}
