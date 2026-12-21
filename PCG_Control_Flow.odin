// PCG control flow: Branch, Switch and bounded For Loop nodes. Conditions and
// selectors are node config constants; only the selected branch input is
// evaluated so untaken branches cannot emit diagnostics or spend the point
// budget. The loop node evaluates a referenced subgraph asset a bounded number
// of times with a per-iteration seed and implicit "Iteration"/"Loop Count"
// parameters, merging each interface output deterministically.
package BF_Editor_Level

import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:time"
import CoreEditor "../../Core/Editor"
import NG "../../Modules/BF_UI/facade"
import formats "../../Shared/Asset_Formats"

LEVEL_PCG_BRANCH_TYPE :: "Branch"
LEVEL_PCG_SWITCH_TYPE :: "Switch"
LEVEL_PCG_FOR_LOOP_TYPE :: "For Loop"
LEVEL_PCG_BRANCH_TRUE_PORT :: "True"
LEVEL_PCG_BRANCH_FALSE_PORT :: "False"
LEVEL_PCG_SWITCH_DEFAULT_PORT :: "Default"
LEVEL_PCG_SWITCH_CASE_COUNT :: 4
LEVEL_PCG_LOOP_ITERATIONS_KEY :: "Iterations"
LEVEL_PCG_LOOP_MAX_ITERATIONS :: 32
LEVEL_PCG_LOOP_ITERATION_BUDGET :: 256
LEVEL_PCG_LOOP_ITERATION_PARAM :: "Iteration"
LEVEL_PCG_LOOP_COUNT_PARAM :: "Loop Count"

@(private)
level_pcg_control_flow_port :: proc(
	name, type_name: string,
	direction: NG.Graph_Port_Direction,
	capacity: i32,
) -> NG.Graph_Port_Desc {
	desc := NG.Graph_Port_Desc {
		name      = name,
		direction = direction,
		port_kind = .Data,
		type      = type_name,
		colour    = LEVEL_PCG_COLOUR_POINTS,
		capacity  = capacity,
		visible   = true,
	}
	if direction == .Input do desc.default_value = NG.Graph_Value(f32(0))
	return desc
}

@(private)
level_pcg_switch_port_index :: proc(name: string) -> (index: int, is_default: bool, ok: bool) {
	if strings.equal_fold(name, LEVEL_PCG_SWITCH_DEFAULT_PORT) do return -1, true, true
	if len(name) > 5 && strings.equal_fold(name[:5], "Case ") {
		rest := strings.trim_space(name[5:])
		if value, parsed := strconv.parse_int(rest); parsed {
			if value >= 0 && value < LEVEL_PCG_SWITCH_CASE_COUNT do return value, false, true
		}
	}
	return 0, false, false
}

@(private)
level_pcg_control_flow_port_name :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	port: NG.Graph_Port_ID,
) -> string {
	if pin := NG.Node_Graph_Port_Of(env.graph, node.id, port); pin != nil do return pin.name
	return ""
}

@(private)
level_pcg_control_flow_record_stat :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	start: time.Tick,
	count: int,
	out_index: int,
) {
	elapsed := f32(time.duration_seconds(time.tick_diff(start, time.tick_now())) * 1000.0)
	for &stat in env.result.node_stats {
		if stat.node_index == node.id.index && stat.type_name == node.type_name {
			stat.output_count += count
			stat.elapsed_ms += elapsed
			return
		}
	}
	attribute_text: string
	if out_index >= 0 && out_index < len(env.sets) {
		attribute_text = level_pcg_attribute_store_summary(
			&env.attribute_store, env.sets[out_index].points[:], env.allocator,
		)
	}
	append(&env.result.node_stats, LEVEL_PCG_NODE_STAT {
		node_index     = node.id.index,
		type_name      = strings.clone(node.type_name, env.allocator),
		output_count   = count,
		elapsed_ms     = elapsed,
		attribute_text = attribute_text,
	})
}

// level_pcg_loop_point_id keeps looped outputs distinct by folding the source
// point identity with the loop node and iteration index.
@(private)
level_pcg_loop_point_id :: proc(
	id: CoreEditor.Level_Object_ID,
	node_index: u32,
	iteration: int,
) -> CoreEditor.Level_Object_ID {
	low := u64(id)
	high := u64(id >> 64)
	salt := level_pcg_hash_combine(
		u64(node_index) ~ 0x4C4F_4F50_4954_4552, u64(iteration),
	)
	low = level_pcg_hash_combine(low, salt)
	high = level_pcg_hash_combine(high, salt ~ 0x9E37_79B9_7F4A_7C15)
	mixed := CoreEditor.Level_Object_ID((u128(high) << 64) | u128(low))
	if mixed == CoreEditor.LEVEL_OBJECT_ID_INVALID do return CoreEditor.Level_Object_ID(1)
	return mixed
}

@(private)
level_pcg_eval_branch_output :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	port_name: string,
	depth: int,
) -> int {
	condition := level_pcg_config_bool(env.graph, node, "Condition", true)
	is_true := strings.equal_fold(port_name, LEVEL_PCG_BRANCH_TRUE_PORT)
	is_false := strings.equal_fold(port_name, LEVEL_PCG_BRANCH_FALSE_PORT)
	if !is_true && !is_false {
		level_pcg_eval_diag(env, node, "%s output '%s' is not True or False", node.type_name, port_name)
		return -1
	}
	selected := is_true ? condition : !condition
	if !selected {
		return level_pcg_env_new_set(env)
	}
	input_name := is_true ? LEVEL_PCG_BRANCH_TRUE_PORT : LEVEL_PCG_BRANCH_FALSE_PORT
	return level_pcg_eval_input_set(env, node, input_name, depth)
}

@(private)
level_pcg_eval_switch_output :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	port_name: string,
	depth: int,
) -> int {
	selector := level_pcg_config_int(env.graph, node, "Index", 0)
	out_of_range := selector < 0 || selector >= LEVEL_PCG_SWITCH_CASE_COUNT
	if out_of_range {
		level_pcg_eval_diag(
			env, node, "%s index %d is outside 0..%d; using %s",
			node.type_name, selector, LEVEL_PCG_SWITCH_CASE_COUNT - 1, LEVEL_PCG_SWITCH_DEFAULT_PORT,
		)
	}
	index, is_default, ok := level_pcg_switch_port_index(port_name)
	if !ok {
		level_pcg_eval_diag(env, node, "%s output '%s' is not a case or Default", node.type_name, port_name)
		return -1
	}
	selected := is_default ? out_of_range : selector == index
	if !selected do return level_pcg_env_new_set(env)
	input_name := is_default ? LEVEL_PCG_SWITCH_DEFAULT_PORT : port_name
	return level_pcg_eval_input_set(env, node, input_name, depth)
}

@(private)
level_pcg_eval_for_loop_node :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	port: NG.Graph_Port_ID,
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

	iterations := level_pcg_config_int(env.graph, node, LEVEL_PCG_LOOP_ITERATIONS_KEY, 2)
	if iterations < 0 {
		level_pcg_eval_diag(env, node, "%s iterations %d is negative; using 0", node.type_name, iterations)
		iterations = 0
	}
	if iterations > LEVEL_PCG_LOOP_MAX_ITERATIONS {
		level_pcg_eval_diag(
			env, node, "%s iterations %d clamped to %d",
			node.type_name, iterations, LEVEL_PCG_LOOP_MAX_ITERATIONS,
		)
		iterations = LEVEL_PCG_LOOP_MAX_ITERATIONS
	}

	accumulators := make([dynamic]int, 0, len(meta.outputs), env.allocator)
	defer delete(accumulators)
	requested := -1
	for &out_port in meta.outputs {
		pin := level_pcg_subgraph_port_of(node, .Output, out_port.name)
		if pin == nil {
			level_pcg_eval_diag(env, node, "Subgraph '%s' has no pin for output '%s'", ref, out_port.name)
			return -1
		}
		append(&accumulators, level_pcg_env_new_set(env))
		if pin.id == port do requested = len(accumulators) - 1
	}
	if requested < 0 {
		level_pcg_eval_diag(env, node, "%s output is not part of subgraph '%s'", node.type_name, ref)
		return -1
	}

	bindings, bindings_ok := level_pcg_subgraph_eval_inputs(env, node, ref, &meta, depth)
	defer delete(bindings)
	if !bindings_ok do return -1

	entry := env.input.subgraphs[entry_index]
	identity := level_pcg_subgraph_identity(entry)
	base_seed := env.input.seed
	total := 0
	for iteration in 0 ..< iterations {
		if env.loop_iterations_remaining <= 0 {
			level_pcg_eval_diag(env, node, "%s exceeded the bounded loop iteration budget", node.type_name)
			return -1
		}
		env.loop_iterations_remaining -= 1

		nested: NG.Node_Graph
		NG.Graph_Defaults(&nested)
		nested.policy.type_compatible = level_pcg_type_compatible
		level_pcg_register_catalog(&nested)
		// Graph_Load_Into's scratch graph leaks its cycle scratch buffers when cycle
		// checking is active; evaluation's active-node guard still rejects cycles.
		nested.policy.allow_cycles = true
		loaded := NG.Graph_Load_Into(&nested, entry.text, false)
		nested.policy.allow_cycles = false
		if !loaded {
			NG.Graph_Free_Storage(&nested)
			level_pcg_eval_diag(env, node, "Subgraph '%s' could not be parsed", ref)
			return -1
		}
		extras := []LEVEL_PCG_PARAMETER_VALUE{
			{name = LEVEL_PCG_LOOP_ITERATION_PARAM, value = f32(iteration)},
			{name = LEVEL_PCG_LOOP_COUNT_PARAM, value = f32(iterations)},
		}
		if !level_pcg_subgraph_bind_parameters(&nested, meta.parameters[:], env, extras) {
			NG.Graph_Free_Storage(&nested)
			return -1
		}
		iteration_seed := level_pcg_hash_combine(
			base_seed,
			level_pcg_hash_combine(u64(node.id.index), u64(iteration)),
		)
		saved := level_pcg_env_push_nested(
			env, cast(^NG.Node_Graph)rawptr(&nested), entry.path,
			len(entry.source) > 0 ? entry.source : entry.path,
			bindings[:], iteration_seed,
		)
		append(&env.subgraph_stack, identity)
		iteration_ok := true
		for &out_port, out_index in meta.outputs {
			out_node := level_pcg_subgraph_find_io_node(&nested, LEVEL_PCG_SUBGRAPH_OUTPUT_TYPE, out_port.name)
			if out_node == nil {
				level_pcg_eval_diag(env, node, "Subgraph '%s' has no output node named '%s'", ref, out_port.name)
				iteration_ok = false
				break
			}
			set_index := level_pcg_eval_node(env, out_node, depth + 1)
			if set_index < 0 || set_index >= len(env.sets) {
				iteration_ok = false
				break
			}
			target := &env.sets[accumulators[out_index]].points
			for point in env.sets[set_index].points {
				copy := point
				copy.id = level_pcg_loop_point_id(copy.id, node.id.index, iteration)
				append(target, copy)
				total += 1
			}
		}
		resize(&env.subgraph_stack, len(env.subgraph_stack) - 1)
		level_pcg_env_pop_nested(env, &saved)
		NG.Graph_Free_Storage(&nested)
		if !iteration_ok do return -1
	}

	for &out_port, out_index in meta.outputs {
		pin := level_pcg_subgraph_port_of(node, .Output, out_port.name)
		if pin == nil do continue
		env.output_memo[LEVEL_PCG_OUTPUT_KEY{node = node.id, port = pin.id}] = accumulators[out_index]
	}
	env.stat_counts[node.id] = total
	return accumulators[requested]
}

@(private)
level_pcg_eval_control_flow_output :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	port: NG.Graph_Port_ID,
	depth: int,
) -> (handled: bool, out: int) {
	if env == nil || node == nil do return false, -1
	if node.type_name != LEVEL_PCG_BRANCH_TYPE &&
	   node.type_name != LEVEL_PCG_IF_TYPE &&
	   node.type_name != LEVEL_PCG_SWITCH_TYPE &&
	   node.type_name != LEVEL_PCG_FOR_LOOP_TYPE {
		return false, -1
	}
	if env.active[node.id] {
		level_pcg_eval_diag(env, node, "PCG graph cycle at node #%d", node.id.index)
		return true, -1
	}
	env.calls += 1
	if env.calls > 2_000_000 {
		level_pcg_eval_diag(env, node, "PCG graph evaluation limit exceeded")
		return true, -1
	}
	env.active[node.id] = true
	defer delete_key(&env.active, node.id)
	start := time.tick_now()

	out = -1
	port_name := level_pcg_control_flow_port_name(env, node, port)
	switch node.type_name {
	case LEVEL_PCG_BRANCH_TYPE, LEVEL_PCG_IF_TYPE:
		out = level_pcg_eval_branch_output(env, node, port_name, depth)
	case LEVEL_PCG_SWITCH_TYPE:
		out = level_pcg_eval_switch_output(env, node, port_name, depth)
	case LEVEL_PCG_FOR_LOOP_TYPE:
		out = level_pcg_eval_for_loop_node(env, node, port, depth)
	}
	env.output_memo[LEVEL_PCG_OUTPUT_KEY{node = node.id, port = port}] = out
	count := 0
	if stat_count, has_override := env.stat_counts[node.id]; has_override {
		count = stat_count
	} else if out >= 0 && out < len(env.sets) {
		count = len(env.sets[out].points)
	}
	level_pcg_control_flow_record_stat(env, node, start, count, out)
	return true, out
}

@(private)
level_pcg_register_control_flow_nodes :: proc(model: ^NG.Node_Graph) {
	if model == nil do return
	branch_type := lg_type(LEVEL_PCG_BRANCH_TYPE, "Control Flow",
		"Passes True or False input points through the matching output based on Condition",
		[]NG.Graph_Port_Desc{
			level_pcg_control_flow_port(LEVEL_PCG_BRANCH_TRUE_PORT, LEVEL_PCG_TYPE_POINTS, .Input, 1),
			level_pcg_control_flow_port(LEVEL_PCG_BRANCH_FALSE_PORT, LEVEL_PCG_TYPE_POINTS, .Input, 1),
		},
		[]NG.Graph_Port_Desc{
			level_pcg_control_flow_port(LEVEL_PCG_BRANCH_TRUE_PORT, LEVEL_PCG_TYPE_POINTS, .Output, -1),
			level_pcg_control_flow_port(LEVEL_PCG_BRANCH_FALSE_PORT, LEVEL_PCG_TYPE_POINTS, .Output, -1),
		},
		[]NG.Graph_Config_Entry{
			{key = "Condition", value = NG.Graph_Value(true)},
		},
	)
	NG.Graph_Register_Type(model, branch_type)

	switch_inputs := make([dynamic]NG.Graph_Port_Desc, 0, LEVEL_PCG_SWITCH_CASE_COUNT + 1, context.temp_allocator)
	switch_outputs := make([dynamic]NG.Graph_Port_Desc, 0, LEVEL_PCG_SWITCH_CASE_COUNT + 1, context.temp_allocator)
	for i in 0 ..< LEVEL_PCG_SWITCH_CASE_COUNT {
		name := fmt.tprintf("Case %d", i)
		append(&switch_inputs, level_pcg_control_flow_port(name, LEVEL_PCG_TYPE_POINTS, .Input, 1))
		append(&switch_outputs, level_pcg_control_flow_port(name, LEVEL_PCG_TYPE_POINTS, .Output, -1))
	}
	append(&switch_inputs, level_pcg_control_flow_port(LEVEL_PCG_SWITCH_DEFAULT_PORT, LEVEL_PCG_TYPE_POINTS, .Input, 1))
	append(&switch_outputs, level_pcg_control_flow_port(LEVEL_PCG_SWITCH_DEFAULT_PORT, LEVEL_PCG_TYPE_POINTS, .Output, -1))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_SWITCH_TYPE, "Control Flow",
		"Passes the selected case input (or Default when Index is out of range) through the matching output",
		switch_inputs[:], switch_outputs[:],
		[]NG.Graph_Config_Entry{
			{key = "Index", value = NG.Graph_Value(i32(0))},
		},
	))

	loop_type := lg_type(LEVEL_PCG_FOR_LOOP_TYPE, "Control Flow",
		"Evaluates a referenced subgraph up to Iterations times with a varied seed and Iteration/Loop Count parameters, merging its outputs",
		nil, nil,
		[]NG.Graph_Config_Entry{
			{key = LEVEL_PCG_SUBGRAPH_KEY, value = NG.Graph_Value(""), hidden_in_body = true},
			{key = LEVEL_PCG_LOOP_ITERATIONS_KEY, value = NG.Graph_Value(i32(2))},
		},
	)
	loop_type.configure = level_pcg_subgraph_configure
	NG.Graph_Register_Type(model, loop_type)
}
