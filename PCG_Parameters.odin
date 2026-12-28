// PCG graph parameter definitions, per-bounds override resolution, graph
// config binding and the per-generator graph metadata/parameter cache.
// Definitions are declared in `.bgraph` metadata (`parameter:Name`); node
// config strings like "$Name" bind to the resolved value during evaluation.
package BF_Editor_Level

import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strconv"
import "core:strings"
import CoreEditor "../../Core/Editor"
import EG "../../Shared/Editor_Graph"
import formats "../../Shared/Asset_Formats"
import NG "../../Modules/BF_UI/facade"

LEVEL_PCG_PARAMETER_NAME_MAX_LEN :: 64

LEVEL_PCG_PARAMETER_EDIT_ERROR :: enum u8 {
	Ok,
	No_Graph,
	Empty_Name,
	Invalid_Name,
	Invalid_Value,
	Invalid_Range,
	Name_Conflict,
	Not_Found,
	Missing_Node,
	Missing_Config,
	Read_Only_Config,
	Unsupported_Config,
	Config_Bound,
}

LEVEL_PCG_PARAMETER_VALIDATION :: enum u8 {
	Ok,
	Clamped,
	Unknown,
	Invalid_Value,
}

LEVEL_PCG_BUILTIN_PARAM_SCALE :: "Scale"
LEVEL_PCG_BUILTIN_PARAM_VARIATION :: "Variation"

// Built-in per-volume parameters are always available as bounds overrides even
// when the graph does not declare them. Asset Type variation rules read them as
// scale and variation multipliers so one species can drive a uniform young
// stand (Scale 0.4, Variation 0.25) or a varied old-growth grove (Scale 1.8,
// Variation 1.4) purely through per-bounds overrides.
@(private)
LEVEL_PCG_BUILTIN_PARAMETERS := [2]formats.PCG_Graph_Parameter{
	{
		name          = LEVEL_PCG_BUILTIN_PARAM_SCALE,
		description   = "Per-volume base scale multiplier for placed assets (young vs old growth)",
		default_value = 1,
		min_value     = 0.05,
		max_value     = 10,
		have_min      = true,
		have_max      = true,
	},
	{
		name          = LEVEL_PCG_BUILTIN_PARAM_VARIATION,
		description   = "Per-volume variation amount (0 = uniform, 1 = authored ranges, up to 2 = exaggerated)",
		default_value = 1,
		min_value     = 0,
		max_value     = 2,
		have_min      = true,
		have_max      = true,
	},
}

LEVEL_PCG_PARAMETER_ENTRY :: struct {
	name:          string, // borrowed from the parameter definitions
	description:   string, // borrowed from the parameter definitions
	value:         f32,
	default_value: f32,
	min_value:     f32,
	max_value:     f32,
	have_min:      bool,
	have_max:      bool,
	overridden:    bool,
}

LEVEL_PCG_PARAMETERS_RESOLVED :: struct {
	entries:          [dynamic]LEVEL_PCG_PARAMETER_ENTRY,
	invalid:          [dynamic]string, // owned override names
	overridden_count: int,
	clamped_count:    int,
}

LEVEL_PCG_GRAPH_CACHE :: struct {
	generator_id:     CoreEditor.Level_Object_ID,
	graph_hash:       u64,
	ok:               bool,
	display_name:     string, // owned
	description:      string, // owned
	node_count:       int,
	dependency_count: int,
	parameters:       [dynamic]formats.PCG_Graph_Parameter, // owned
}

@(private)
level_pcg_parameter_def_clone :: proc(
	def: formats.PCG_Graph_Parameter,
	allocator: mem.Allocator,
) -> formats.PCG_Graph_Parameter {
	out := def
	out.name = len(def.name) > 0 ? strings.clone(def.name, allocator) : ""
	out.description = len(def.description) > 0 ? strings.clone(def.description, allocator) : ""
	return out
}

@(private)
level_pcg_parameter_defs_clone :: proc(
	defs: []formats.PCG_Graph_Parameter,
	allocator: mem.Allocator,
) -> [dynamic]formats.PCG_Graph_Parameter {
	out: [dynamic]formats.PCG_Graph_Parameter
	if len(defs) == 0 do return out
	out = make([dynamic]formats.PCG_Graph_Parameter, 0, len(defs), allocator)
	for def in defs do append(&out, level_pcg_parameter_def_clone(def, allocator))
	return out
}

@(private)
level_pcg_parameter_defs_free :: proc(
	defs: ^[dynamic]formats.PCG_Graph_Parameter,
	allocator := context.allocator,
) {
	if defs == nil do return
	for &def in defs^ {
		if len(def.name) > 0 do delete(def.name, allocator)
		if len(def.description) > 0 do delete(def.description, allocator)
	}
	if defs^ != nil do delete(defs^)
	defs^ = nil
}

@(private)
level_pcg_parameter_defs_effective :: proc(
	defs: []formats.PCG_Graph_Parameter,
	allocator: mem.Allocator,
) -> [dynamic]formats.PCG_Graph_Parameter {
	out := make(
		[dynamic]formats.PCG_Graph_Parameter, 0,
		len(defs) + len(LEVEL_PCG_BUILTIN_PARAMETERS), allocator,
	)
	for def in defs do append(&out, level_pcg_parameter_def_clone(def, allocator))
	for builtin in LEVEL_PCG_BUILTIN_PARAMETERS {
		declared := false
		for def in defs {
			if strings.equal_fold(def.name, builtin.name) {
				declared = true
				break
			}
		}
		if !declared do append(&out, level_pcg_parameter_def_clone(builtin, allocator))
	}
	return out
}

@(private)
level_pcg_parameter_value :: proc(
	parameters: []LEVEL_PCG_PARAMETER_VALUE,
	name: string,
	fallback: f32,
) -> f32 {
	for parameter in parameters {
		if strings.equal_fold(parameter.name, name) do return parameter.value
	}
	return fallback
}

@(private)
level_pcg_parameter_finite :: proc(value: f32) -> bool {
	return value == value && abs(value) <= 1e30
}

level_pcg_graph_parameter_meta_split :: proc(
	key: string,
) -> (name: string, field: EG.Graph_Parameter_Field, ok: bool) {
	return EG.graph_parameter_meta_split(key)
}

level_pcg_graph_parameter_name_valid :: proc(name: string) -> bool {
	return EG.graph_parameter_name_valid(name, LEVEL_PCG_PARAMETER_NAME_MAX_LEN)
}

// level_pcg_graph_parameters_read parses the parameter definitions carried by
// graph metadata. Keys are visited in sorted order so the definitions are
// deterministic regardless of the metadata map's iteration order.
level_pcg_graph_parameters_read :: proc(
	graph: ^NG.Node_Graph,
	allocator := context.allocator,
) -> [dynamic]formats.PCG_Graph_Parameter {
	out: [dynamic]formats.PCG_Graph_Parameter
	if graph == nil || graph.metadata == nil do return out
	keys := make([dynamic]string, 0, len(graph.metadata), context.temp_allocator)
	for key in graph.metadata {
		if _, _, ok := level_pcg_graph_parameter_meta_split(key); ok do append(&keys, key)
	}
	slice.sort(keys[:])
	for key in keys {
		name, field, ok := level_pcg_graph_parameter_meta_split(key)
		if !ok do continue
		value := graph.metadata[key]
		index := -1
		for &def, i in out {
			if strings.equal_fold(def.name, name) {
				index = i
				break
			}
		}
		if index < 0 {
			if out == nil do out = make([dynamic]formats.PCG_Graph_Parameter, 0, 4, allocator)
			append(&out, formats.PCG_Graph_Parameter{name = strings.clone(name, allocator)})
			index = len(out) - 1
		}
		def := &out[index]
		switch field {
		case .Value:
			if parsed, parsed_ok := strconv.parse_f32(strings.trim_space(value)); parsed_ok {
				def.default_value = parsed
			}
		case .Min:
			if parsed, parsed_ok := strconv.parse_f32(strings.trim_space(value)); parsed_ok {
				def.min_value = parsed
				def.have_min = true
			}
		case .Max:
			if parsed, parsed_ok := strconv.parse_f32(strings.trim_space(value)); parsed_ok {
				def.max_value = parsed
				def.have_max = true
			}
		case .Description:
			if len(def.description) > 0 do delete(def.description, allocator)
			def.description = strings.clone(value, allocator)
		case .Type:
			// PCG parameters only parse float definitions; type is ignored.
		}
	}
	return out
}

@(private)
level_pcg_graph_parameter_exists :: proc(graph: ^NG.Node_Graph, name: string) -> bool {
	return EG.graph_parameter_exists(graph, name)
}

@(private)
level_pcg_graph_parameter_meta_delete_named :: proc(graph: ^NG.Node_Graph, name: string) -> bool {
	return EG.graph_parameter_meta_delete_named(graph, name)
}

@(private)
level_pcg_graph_parameter_ref_name :: proc(text: string) -> (name: string, ok: bool) {
	return EG.graph_parameter_ref_name(text)
}

@(private)
level_pcg_graph_parameter_ref_text :: proc(name: string) -> string {
	return EG.graph_parameter_ref_text(name)
}

@(private)
level_pcg_graph_parameter_rewrite_refs :: proc(
	graph: ^NG.Node_Graph,
	old_name, new_name: string,
) -> int {
	return EG.graph_parameter_rewrite_refs(graph, old_name, new_name)
}

// level_pcg_graph_parameter_replace creates or updates a parameter definition
// in graph metadata. `previous_name` is the existing declared name when
// editing (or empty for a new parameter); renaming rewrites `$Name` config
// references to the new canonical name.
level_pcg_graph_parameter_replace :: proc(
	graph: ^NG.Node_Graph,
	previous_name: string,
	def: formats.PCG_Graph_Parameter,
) -> LEVEL_PCG_PARAMETER_EDIT_ERROR {
	if graph == nil do return .No_Graph
	name := strings.trim_space(def.name)
	if len(name) == 0 do return .Empty_Name
	if !level_pcg_graph_parameter_name_valid(name) do return .Invalid_Name
	if !level_pcg_parameter_finite(def.default_value) do return .Invalid_Value
	if def.have_min && !level_pcg_parameter_finite(def.min_value) do return .Invalid_Value
	if def.have_max && !level_pcg_parameter_finite(def.max_value) do return .Invalid_Value
	if def.have_min && def.have_max && def.max_value < def.min_value do return .Invalid_Range
	prev := strings.trim_space(previous_name)
	if len(prev) > 0 && !level_pcg_graph_parameter_exists(graph, prev) do return .Not_Found
	if graph.metadata != nil {
		for key in graph.metadata {
			existing, _, ok := level_pcg_graph_parameter_meta_split(key)
			if !ok || !strings.equal_fold(existing, name) do continue
			if len(prev) > 0 && strings.equal_fold(prev, name) do continue
			if len(prev) == 0 || !strings.equal_fold(prev, existing) do return .Name_Conflict
		}
	}
	if len(prev) > 0 {
		_ = level_pcg_graph_parameter_meta_delete_named(graph, prev)
	} else {
		_ = level_pcg_graph_parameter_meta_delete_named(graph, name)
	}
	NG.Graph_Metadata_Set(
		graph, fmt.tprintf("parameter:%s", name), fmt.tprintf("%v", def.default_value),
	)
	if def.have_min {
		NG.Graph_Metadata_Set(
			graph, fmt.tprintf("parameter:%s.min", name), fmt.tprintf("%v", def.min_value),
		)
	}
	if def.have_max {
		NG.Graph_Metadata_Set(
			graph, fmt.tprintf("parameter:%s.max", name), fmt.tprintf("%v", def.max_value),
		)
	}
	if len(def.description) > 0 {
		NG.Graph_Metadata_Set(
			graph, fmt.tprintf("parameter:%s.description", name), def.description,
		)
	}
	if len(prev) > 0 && prev != name {
		_ = level_pcg_graph_parameter_rewrite_refs(graph, prev, name)
	}
	return .Ok
}

level_pcg_graph_parameter_remove :: proc(graph: ^NG.Node_Graph, name: string) -> bool {
	if graph == nil do return false
	clean := strings.trim_space(name)
	if len(clean) == 0 do return false
	return level_pcg_graph_parameter_meta_delete_named(graph, clean)
}

// level_pcg_graph_config_scalar reads a node config constant that can be
// exposed as a float graph parameter. String configs already bound to `$Name`
// are rejected rather than rebound twice.
level_pcg_graph_config_scalar :: proc(
	graph: ^NG.Node_Graph,
	node_id: NG.Graph_Node_ID,
	key: string,
) -> (value: f32, err: LEVEL_PCG_PARAMETER_EDIT_ERROR) {
	if graph == nil do return 0, .No_Graph
	node := NG.Node_Graph_Node_Of(graph, node_id)
	if node == nil || !node.alive do return 0, .Missing_Node
	if len(key) == 0 do return 0, .Missing_Config
	for &entry in node.config {
		if entry.key != key do continue
		if entry.read_only do return 0, .Read_Only_Config
		#partial switch v in entry.value {
		case bool:
			return v ? 1 : 0, .Ok
		case i32:
			return f32(v), .Ok
		case f32:
			if !level_pcg_parameter_finite(v) do return 0, .Invalid_Value
			return v, .Ok
		case string:
			trimmed := strings.trim_space(v)
			if len(trimmed) > 0 && trimmed[0] == '$' do return 0, .Config_Bound
			return 0, .Unsupported_Config
		}
		return 0, .Unsupported_Config
	}
	return 0, .Missing_Config
}

// level_pcg_graph_parameter_expose declares a new graph parameter from a node
// config constant and binds that config to `$Name` in one operation.
level_pcg_graph_parameter_expose :: proc(
	graph: ^NG.Node_Graph,
	node_id: NG.Graph_Node_ID,
	key: string,
	def: formats.PCG_Graph_Parameter,
) -> LEVEL_PCG_PARAMETER_EDIT_ERROR {
	if graph == nil do return .No_Graph
	node := NG.Node_Graph_Node_Of(graph, node_id)
	if node == nil || !node.alive do return .Missing_Node
	if _, scalar_err := level_pcg_graph_config_scalar(graph, node_id, key); scalar_err != .Ok {
		return scalar_err
	}
	if err := level_pcg_graph_parameter_replace(graph, "", def); err != .Ok do return err
	name := strings.trim_space(def.name)
	NG.Graph_Set_Config_Value(graph, node_id, key, NG.Graph_Value(level_pcg_graph_parameter_ref_text(name)))
	return .Ok
}

level_pcg_graph_parameter_unique_name :: proc(
	graph: ^NG.Node_Graph,
	preferred: string,
	allocator := context.allocator,
) -> string {
	return EG.graph_parameter_unique_name(
		graph, preferred, LEVEL_PCG_PARAMETER_NAME_MAX_LEN, allocator,
	)
}

level_pcg_graph_parameter_edit_error_text :: proc(
	err: LEVEL_PCG_PARAMETER_EDIT_ERROR,
	name := "",
) -> string {
	switch err {
	case .Ok:                  return "ok"
	case .No_Graph:            return "no PCG graph is open"
	case .Empty_Name:          return "Parameter name is required"
	case .Invalid_Name:        return "Parameter names cannot contain . $ { } = quotes or backslashes"
	case .Invalid_Value:       return fmt.tprintf("Parameter '%s' has a non-finite value", name)
	case .Invalid_Range:       return fmt.tprintf("Parameter '%s' has Max below Min", name)
	case .Name_Conflict:       return fmt.tprintf("Parameter '%s' is already declared", name)
	case .Not_Found:           return fmt.tprintf("Parameter '%s' was not found", name)
	case .Missing_Node:        return "Select a node to expose a config constant"
	case .Missing_Config:      return "The selected node has no matching config constant"
	case .Read_Only_Config:    return "Read-only config constants cannot be exposed"
	case .Unsupported_Config:  return "Only bool, int and float config constants can be exposed"
	case .Config_Bound:        return "That config constant is already bound to a graph parameter"
	}
	return "unknown parameter edit error"
}

level_pcg_graph_parameters_summary :: proc(
	defs: []formats.PCG_Graph_Parameter,
	allocator := context.temp_allocator,
) -> string {
	builder := strings.builder_make(allocator)
	defer strings.builder_destroy(&builder)
	if len(defs) == 0 {
		strings.write_string(&builder, "Parameters: none")
		return strings.to_string(builder)
	}
	fmt.sbprintf(&builder, "Parameters (%d): ", len(defs))
	shown := min(len(defs), 4)
	for i in 0 ..< shown {
		def := defs[i]
		if i > 0 do strings.write_string(&builder, ", ")
		fmt.sbprintf(&builder, "%s=%v", def.name, def.default_value)
	}
	if len(defs) > shown do strings.write_string(&builder, ", ...")
	return strings.to_string(builder)
}

@(private)
level_pcg_parameters_def_index :: proc(
	defs: []formats.PCG_Graph_Parameter,
	name: string,
) -> int {
	clean := strings.trim_space(name)
	if len(clean) == 0 do return -1
	for def, i in defs {
		if strings.equal_fold(def.name, clean) do return i
	}
	return -1
}

@(private)
level_pcg_parameters_range :: proc(
	have_min, have_max: bool,
	min_value, max_value: f32,
) -> (lo, hi: f32) {
	lo = min_value
	hi = max_value
	if have_min && have_max && hi < lo do lo, hi = hi, lo
	return lo, hi
}

@(private)
level_pcg_parameters_resolve :: proc(
	defs: []formats.PCG_Graph_Parameter,
	overrides: []LEVEL_PCG_PARAMETER_VALUE,
	allocator: mem.Allocator,
) -> LEVEL_PCG_PARAMETERS_RESOLVED {
	resolved: LEVEL_PCG_PARAMETERS_RESOLVED
	if len(defs) > 0 {
		resolved.entries = make([dynamic]LEVEL_PCG_PARAMETER_ENTRY, 0, len(defs), allocator)
		for def in defs {
			lo, hi := level_pcg_parameters_range(
				def.have_min, def.have_max, def.min_value, def.max_value,
			)
			value := def.default_value
			if def.have_min && value < lo do value = lo
			if def.have_max && value > hi do value = hi
			append(&resolved.entries, LEVEL_PCG_PARAMETER_ENTRY {
				name          = def.name,
				description   = def.description,
				value         = value,
				default_value = def.default_value,
				min_value     = lo,
				max_value     = hi,
				have_min      = def.have_min,
				have_max      = def.have_max,
			})
		}
	}
	for override in overrides {
		index := level_pcg_parameters_def_index(defs, override.name)
		if index < 0 || index >= len(resolved.entries) {
			append(&resolved.invalid, strings.clone(override.name, allocator))
			continue
		}
		if !level_pcg_parameter_finite(override.value) {
			append(&resolved.invalid, strings.clone(override.name, allocator))
			continue
		}
		entry := &resolved.entries[index]
		value := override.value
		if entry.have_min && value < entry.min_value do value = entry.min_value
		if entry.have_max && value > entry.max_value do value = entry.max_value
		if value != override.value do resolved.clamped_count += 1
		if !entry.overridden {
			entry.overridden = true
			resolved.overridden_count += 1
		}
		entry.value = value
	}
	return resolved
}

@(private)
level_pcg_parameters_resolved_free :: proc(
	resolved: ^LEVEL_PCG_PARAMETERS_RESOLVED,
	allocator: mem.Allocator,
) {
	if resolved == nil do return
	for name in resolved.invalid {
		if len(name) > 0 do delete(name, allocator)
	}
	if resolved.invalid != nil do delete(resolved.invalid)
	if resolved.entries != nil do delete(resolved.entries)
	resolved^ = {}
}

// level_pcg_parameters_validate checks an override against the graph's declared
// parameters and clamps it to the declared range. `index` is the canonical
// definition index (-1 when unknown).
@(private)
level_pcg_parameters_validate :: proc(
	defs: []formats.PCG_Graph_Parameter,
	name: string,
	value: f32,
) -> (index: int, clamped: f32, status: LEVEL_PCG_PARAMETER_VALIDATION) {
	index = level_pcg_parameters_def_index(defs, name)
	if index < 0 do return -1, value, .Unknown
	if !level_pcg_parameter_finite(value) do return index, value, .Invalid_Value
	def := defs[index]
	lo, hi := level_pcg_parameters_range(def.have_min, def.have_max, def.min_value, def.max_value)
	clamped = value
	if def.have_min && clamped < lo do clamped = lo
	if def.have_max && clamped > hi do clamped = hi
	if clamped != value do return index, clamped, .Clamped
	return index, clamped, .Ok
}

@(private)
level_pcg_bounds_parameter_clear :: proc(
	record: ^LEVEL_PCG_GENERATOR,
	name: string,
	allocator := context.allocator,
) -> bool {
	if record == nil || len(name) == 0 do return false
	for &parameter, i in record.parameters {
		if !strings.equal_fold(parameter.name, name) do continue
		if len(parameter.name) > 0 do delete(parameter.name, allocator)
		ordered_remove(&record.parameters, i)
		level_touch_authoring()
		return true
	}
	return false
}

@(private)
level_pcg_bounds_parameters_reset :: proc(
	record: ^LEVEL_PCG_GENERATOR,
	allocator := context.allocator,
) -> int {
	if record == nil || len(record.parameters) == 0 do return 0
	removed := len(record.parameters)
	for &parameter in record.parameters {
		if len(parameter.name) > 0 do delete(parameter.name, allocator)
	}
	clear(&record.parameters)
	level_touch_authoring()
	return removed
}

// level_pcg_parameters_bind_graph substitutes "$Name" config strings with the
// resolved parameter values. Unknown references are diagnostics and fail the
// evaluation instead of silently using a stale constant.
@(private)
level_pcg_parameters_bind_graph :: proc(
	graph: ^NG.Node_Graph,
	parameters: []LEVEL_PCG_PARAMETER_VALUE,
	result: ^LEVEL_PCG_EVAL_RESULT,
	allocator: mem.Allocator,
) -> bool {
	if graph == nil do return false
	ok := true
	for &node in graph.nodes {
		if !node.alive do continue
		for &entry in node.config {
			text, is_text := entry.value.(string)
			if !is_text do continue
			trimmed := strings.trim_space(text)
			if len(trimmed) == 0 || trimmed[0] != '$' do continue
			name := strings.trim_space(trimmed[1:])
			if len(name) >= 2 && name[0] == '{' && name[len(name) - 1] == '}' {
				name = strings.trim_space(name[1:len(name) - 1])
			}
			if len(name) == 0 do continue
			found := false
			value := f32(0)
			for parameter in parameters {
				if strings.equal_fold(parameter.name, name) {
					value = parameter.value
					found = true
					break
				}
			}
			if !found {
				message := strings.clone(
					fmt.tprintf("Unknown graph parameter: %s", name), allocator,
				)
				append(&result.diagnostics, LEVEL_PCG_DIAGNOSTIC {
					node_index = node.id.index,
					message    = message,
				})
				ok = false
				continue
			}
			NG.Graph_Set_Config_Value(graph, node.id, entry.key, NG.Graph_Value(value))
		}
	}
	return ok
}

@(private)
level_pcg_graph_cache_entry_free :: proc(entry: ^LEVEL_PCG_GRAPH_CACHE) {
	if entry == nil do return
	if len(entry.display_name) > 0 do delete(entry.display_name, EXT.allocator)
	if len(entry.description) > 0 do delete(entry.description, EXT.allocator)
	level_pcg_parameter_defs_free(&entry.parameters, EXT.allocator)
	entry^ = {}
}

@(private)
level_pcg_graph_cache_find :: proc(id: CoreEditor.Level_Object_ID) -> int {
	if id == CoreEditor.LEVEL_OBJECT_ID_INVALID do return -1
	for entry, i in LEVEL_PCG_STATE_VALUE.graph_cache {
		if entry.generator_id == id do return i
	}
	return -1
}

@(private)
level_pcg_graph_cache_slot :: proc(id: CoreEditor.Level_Object_ID) -> int {
	level_pcg_state_ensure()
	if index := level_pcg_graph_cache_find(id); index >= 0 do return index
	if LEVEL_PCG_STATE_VALUE.graph_cache == nil {
		LEVEL_PCG_STATE_VALUE.graph_cache = make([dynamic]LEVEL_PCG_GRAPH_CACHE, 0, 4, EXT.allocator)
	}
	append(&LEVEL_PCG_STATE_VALUE.graph_cache, LEVEL_PCG_GRAPH_CACHE{generator_id = id})
	return len(LEVEL_PCG_STATE_VALUE.graph_cache) - 1
}

@(private)
level_pcg_graph_cache_clear :: proc(id: CoreEditor.Level_Object_ID) {
	if !LEVEL_PCG_STATE_VALUE.initialized do return
	if index := level_pcg_graph_cache_find(id); index >= 0 {
		level_pcg_graph_cache_entry_free(&LEVEL_PCG_STATE_VALUE.graph_cache[index])
		ordered_remove(&LEVEL_PCG_STATE_VALUE.graph_cache, index)
	}
}

@(private)
level_pcg_graph_cache_clear_all :: proc() {
	if LEVEL_PCG_STATE_VALUE.graph_cache == nil do return
	for &entry in LEVEL_PCG_STATE_VALUE.graph_cache {
		level_pcg_graph_cache_entry_free(&entry)
	}
	delete(LEVEL_PCG_STATE_VALUE.graph_cache)
	LEVEL_PCG_STATE_VALUE.graph_cache = nil
}

@(private)
level_pcg_graph_cache_store :: proc(
	record: ^LEVEL_PCG_GENERATOR,
	info: ^LEVEL_PCG_GRAPH_ASSET_INFO,
) -> int {
	if record == nil do return -1
	level_pcg_state_ensure()
	slot := level_pcg_graph_cache_slot(record.id)
	entry := &LEVEL_PCG_STATE_VALUE.graph_cache[slot]
	level_pcg_graph_cache_entry_free(entry)
	entry.generator_id = record.id
	entry.ok = info != nil && info.ok && info.is_pcg
	if info != nil {
		entry.graph_hash = info.source_hash
		entry.node_count = info.node_count
		entry.dependency_count = len(info.dependencies)
		if len(info.display_name) > 0 {
			entry.display_name = strings.clone(info.display_name, EXT.allocator)
		}
		if len(info.description) > 0 {
			entry.description = strings.clone(info.description, EXT.allocator)
		}
		entry.parameters = level_pcg_parameter_defs_clone(info.parameters[:], EXT.allocator)
	} else {
		entry.graph_hash = record.last_graph_hash
	}
	return slot
}

@(private)
level_pcg_graph_cache_store_failure :: proc(record: ^LEVEL_PCG_GENERATOR) -> int {
	if record == nil do return -1
	level_pcg_state_ensure()
	slot := level_pcg_graph_cache_slot(record.id)
	entry := &LEVEL_PCG_STATE_VALUE.graph_cache[slot]
	level_pcg_graph_cache_entry_free(entry)
	entry.generator_id = record.id
	entry.graph_hash = record.last_graph_hash
	entry.ok = false
	return slot
}

// level_pcg_graph_cache_refresh returns the cached graph metadata/parameter
// definitions for a generator, resolving the graph file when the graph hash
// moved or the cache entry is missing.
@(private)
level_pcg_graph_cache_refresh :: proc(record: ^LEVEL_PCG_GENERATOR) -> int {
	if record == nil || record.id == CoreEditor.LEVEL_OBJECT_ID_INVALID do return -1
	level_pcg_state_ensure()
	if existing := level_pcg_graph_cache_find(record.id); existing >= 0 {
		if record.last_graph_hash == 0 ||
		   LEVEL_PCG_STATE_VALUE.graph_cache[existing].graph_hash == record.last_graph_hash {
			return existing
		}
	}
	info := level_pcg_graph_asset_info_resolve(record.graph_path, EXT.allocator)
	defer level_pcg_graph_asset_info_free(&info, EXT.allocator)
	if info.ok && info.is_pcg do return level_pcg_graph_cache_store(record, &info)
	return level_pcg_graph_cache_store_failure(record)
}

@(private)
level_pcg_parameters_status_text :: proc(
	defs: []formats.PCG_Graph_Parameter,
	overrides: []LEVEL_PCG_PARAMETER_VALUE,
	allocator := context.temp_allocator,
) -> string {
	effective := level_pcg_parameter_defs_effective(defs, allocator)
	defer level_pcg_parameter_defs_free(&effective, allocator)
	resolved := level_pcg_parameters_resolve(effective[:], overrides, allocator)
	defer level_pcg_parameters_resolved_free(&resolved, allocator)
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	if len(resolved.entries) == 0 {
		strings.write_string(&b, "Parameters: none")
	} else {
		fmt.sbprintf(&b, "Parameters (%d): ", len(resolved.entries))
		shown := min(len(resolved.entries), 4)
		for i in 0 ..< shown {
			entry := resolved.entries[i]
			if i > 0 do strings.write_string(&b, ", ")
			fmt.sbprintf(&b, "%s=%v", entry.name, entry.value)
			if entry.overridden do strings.write_string(&b, "*")
		}
		if len(resolved.entries) > shown do strings.write_string(&b, ", ...")
	}
	if resolved.overridden_count > 0 {
		fmt.sbprintf(&b, " | %d override(s)", resolved.overridden_count)
	}
	if resolved.clamped_count > 0 {
		fmt.sbprintf(&b, " | %d clamped", resolved.clamped_count)
	}
	if len(resolved.invalid) > 0 {
		strings.write_string(&b, " | invalid: ")
		for name, i in resolved.invalid {
			if i > 0 do strings.write_string(&b, ", ")
			strings.write_string(&b, len(name) > 0 ? name : "(empty)")
		}
	}
	return strings.to_string(b)
}
