// PCG point attributes: a columnar attribute store shared by the evaluator and
// two pipeline nodes (Set Attribute, Attribute Filter). Points carry only a row
// index in `attributes`; columns are stored once per evaluation so point copies
// through filters/transforms/subgraphs keep their values and memory stays bounded.
package BF_Editor_Level

import "core:fmt"
import "core:math"
import "core:mem"
import "core:strings"
import mth "../../Core/BF_Math"
import NG "../../Modules/BF_UI/CalcUI/src/GUI/NodeGraph"

LEVEL_PCG_SET_ATTRIBUTE_TYPE :: "Set Attribute"
LEVEL_PCG_ATTRIBUTE_FILTER_TYPE :: "Attribute Filter"

LEVEL_PCG_ATTRIBUTE_TYPE_BOOL :: "Bool"
LEVEL_PCG_ATTRIBUTE_TYPE_INT :: "Int"
LEVEL_PCG_ATTRIBUTE_TYPE_FLOAT :: "Float"
LEVEL_PCG_ATTRIBUTE_TYPE_VEC3 :: "Vec3"
LEVEL_PCG_ATTRIBUTE_TYPES := [4]string {
	LEVEL_PCG_ATTRIBUTE_TYPE_BOOL,
	LEVEL_PCG_ATTRIBUTE_TYPE_INT,
	LEVEL_PCG_ATTRIBUTE_TYPE_FLOAT,
	LEVEL_PCG_ATTRIBUTE_TYPE_VEC3,
}

LEVEL_PCG_ATTRIBUTE_COMPARE_GREATER :: "Greater"
LEVEL_PCG_ATTRIBUTE_COMPARE_GREATER_EQUAL :: "Greater or Equal"
LEVEL_PCG_ATTRIBUTE_COMPARE_LESS :: "Less"
LEVEL_PCG_ATTRIBUTE_COMPARE_LESS_EQUAL :: "Less or Equal"
LEVEL_PCG_ATTRIBUTE_COMPARE_EQUAL :: "Equal"
LEVEL_PCG_ATTRIBUTE_COMPARE_NOT_EQUAL :: "Not Equal"
LEVEL_PCG_ATTRIBUTE_COMPARISONS := [6]string {
	LEVEL_PCG_ATTRIBUTE_COMPARE_GREATER,
	LEVEL_PCG_ATTRIBUTE_COMPARE_GREATER_EQUAL,
	LEVEL_PCG_ATTRIBUTE_COMPARE_LESS,
	LEVEL_PCG_ATTRIBUTE_COMPARE_LESS_EQUAL,
	LEVEL_PCG_ATTRIBUTE_COMPARE_EQUAL,
	LEVEL_PCG_ATTRIBUTE_COMPARE_NOT_EQUAL,
}

LEVEL_PCG_ATTRIBUTE_TYPE :: enum u8 {
	Bool,
	Int,
	Float,
	Vec3,
}

LEVEL_PCG_ATTRIBUTE_VALUE :: union {
	bool,
	i64,
	f32,
	[3]f32,
}

LEVEL_PCG_ATTRIBUTE_COMPARE :: enum u8 {
	Greater,
	Greater_Equal,
	Less,
	Less_Equal,
	Equal,
	Not_Equal,
}

LEVEL_PCG_ATTRIBUTE_DEF :: struct {
	name: string, // owned by the store
	type: LEVEL_PCG_ATTRIBUTE_TYPE,
}

LEVEL_PCG_ATTRIBUTE_COLUMN :: struct {
	values: [dynamic]LEVEL_PCG_ATTRIBUTE_VALUE,
}

LEVEL_PCG_ATTRIBUTE_STORE :: struct {
	defs:    [dynamic]LEVEL_PCG_ATTRIBUTE_DEF,
	columns: [dynamic]LEVEL_PCG_ATTRIBUTE_COLUMN,
	rows:    u32,
}

@(private)
level_pcg_attribute_type_name :: proc(typ: LEVEL_PCG_ATTRIBUTE_TYPE) -> string {
	switch typ {
	case .Bool:  return LEVEL_PCG_ATTRIBUTE_TYPE_BOOL
	case .Int:   return LEVEL_PCG_ATTRIBUTE_TYPE_INT
	case .Float: return LEVEL_PCG_ATTRIBUTE_TYPE_FLOAT
	case .Vec3:  return LEVEL_PCG_ATTRIBUTE_TYPE_VEC3
	}
	return LEVEL_PCG_ATTRIBUTE_TYPE_FLOAT
}

@(private)
level_pcg_attribute_type_parse :: proc(text: string) -> (LEVEL_PCG_ATTRIBUTE_TYPE, bool) {
	clean := strings.trim_space(text)
	switch {
	case strings.equal_fold(clean, LEVEL_PCG_ATTRIBUTE_TYPE_BOOL):  return .Bool, true
	case strings.equal_fold(clean, LEVEL_PCG_ATTRIBUTE_TYPE_INT):   return .Int, true
	case strings.equal_fold(clean, LEVEL_PCG_ATTRIBUTE_TYPE_FLOAT): return .Float, true
	case strings.equal_fold(clean, LEVEL_PCG_ATTRIBUTE_TYPE_VEC3):  return .Vec3, true
	}
	return .Float, false
}

@(private)
level_pcg_attribute_compare_parse :: proc(text: string) -> (LEVEL_PCG_ATTRIBUTE_COMPARE, bool) {
	clean := strings.trim_space(text)
	switch {
	case strings.equal_fold(clean, LEVEL_PCG_ATTRIBUTE_COMPARE_GREATER):
		return .Greater, true
	case strings.equal_fold(clean, LEVEL_PCG_ATTRIBUTE_COMPARE_GREATER_EQUAL):
		return .Greater_Equal, true
	case strings.equal_fold(clean, LEVEL_PCG_ATTRIBUTE_COMPARE_LESS):
		return .Less, true
	case strings.equal_fold(clean, LEVEL_PCG_ATTRIBUTE_COMPARE_LESS_EQUAL):
		return .Less_Equal, true
	case strings.equal_fold(clean, LEVEL_PCG_ATTRIBUTE_COMPARE_EQUAL):
		return .Equal, true
	case strings.equal_fold(clean, LEVEL_PCG_ATTRIBUTE_COMPARE_NOT_EQUAL):
		return .Not_Equal, true
	}
	return .Greater_Equal, false
}

@(private)
level_pcg_attribute_default_value :: proc(typ: LEVEL_PCG_ATTRIBUTE_TYPE) -> LEVEL_PCG_ATTRIBUTE_VALUE {
	switch typ {
	case .Bool:  return false
	case .Int:   return i64(0)
	case .Float: return f32(0)
	case .Vec3:  return [3]f32{0, 0, 0}
	}
	return f32(0)
}

@(private)
level_pcg_attribute_store_init :: proc(store: ^LEVEL_PCG_ATTRIBUTE_STORE, allocator: mem.Allocator) {
	if store == nil do return
	store^ = LEVEL_PCG_ATTRIBUTE_STORE {
		defs    = make([dynamic]LEVEL_PCG_ATTRIBUTE_DEF, 0, 4, allocator),
		columns = make([dynamic]LEVEL_PCG_ATTRIBUTE_COLUMN, 0, 4, allocator),
		rows    = 1, // row 0 is the shared default row for points without attributes
	}
}

@(private)
level_pcg_attribute_store_free :: proc(
	store: ^LEVEL_PCG_ATTRIBUTE_STORE,
	allocator := context.allocator,
) {
	if store == nil do return
	for &def in store.defs {
		if len(def.name) > 0 do delete(def.name, allocator)
	}
	if store.defs != nil do delete(store.defs)
	for &column in store.columns {
		if column.values != nil do delete(column.values)
	}
	if store.columns != nil do delete(store.columns)
	store^ = {}
}

@(private)
level_pcg_attribute_store_find :: proc(store: ^LEVEL_PCG_ATTRIBUTE_STORE, name: string) -> int {
	if store == nil do return -1
	clean := strings.trim_space(name)
	if len(clean) == 0 do return -1
	for def, i in store.defs {
		if strings.equal_fold(def.name, clean) do return i
	}
	return -1
}

@(private)
level_pcg_attribute_store_ensure_column :: proc(
	store: ^LEVEL_PCG_ATTRIBUTE_STORE,
	name: string,
	typ: LEVEL_PCG_ATTRIBUTE_TYPE,
	allocator: mem.Allocator,
) -> (index: int, ok: bool) {
	if store == nil do return -1, false
	clean := strings.trim_space(name)
	if len(clean) == 0 do return -1, false
	if existing := level_pcg_attribute_store_find(store, clean); existing >= 0 {
		if store.defs[existing].type != typ do return existing, false
		return existing, true
	}
	index = len(store.defs)
	append(&store.defs, LEVEL_PCG_ATTRIBUTE_DEF {
		name = strings.clone(clean, allocator),
		type = typ,
	})
	column := LEVEL_PCG_ATTRIBUTE_COLUMN {
		values = make([dynamic]LEVEL_PCG_ATTRIBUTE_VALUE, 0, max(store.rows, 4), allocator),
	}
	default_value := level_pcg_attribute_default_value(typ)
	for _ in 0 ..< store.rows do append(&column.values, default_value)
	append(&store.columns, column)
	return index, true
}

@(private)
level_pcg_attribute_store_row_new :: proc(
	store: ^LEVEL_PCG_ATTRIBUTE_STORE,
	from_row: u32,
	allocator: mem.Allocator,
) -> u32 {
	if store == nil do return 0
	row := store.rows
	store.rows += 1
	source := int(from_row)
	for &column, i in store.columns {
		value := level_pcg_attribute_default_value(store.defs[i].type)
		if source >= 0 && source < len(column.values) do value = column.values[source]
		append(&column.values, value)
	}
	return row
}

@(private)
level_pcg_attribute_store_value :: proc(
	store: ^LEVEL_PCG_ATTRIBUTE_STORE,
	row: u32,
	def_index: int,
) -> (LEVEL_PCG_ATTRIBUTE_VALUE, bool) {
	if store == nil || def_index < 0 || def_index >= len(store.columns) do return f32(0), false
	values := store.columns[def_index].values
	index := int(row)
	if index < 0 || index >= len(values) do return f32(0), false
	return values[index], true
}

@(private)
level_pcg_attribute_store_set :: proc(
	store: ^LEVEL_PCG_ATTRIBUTE_STORE,
	row: u32,
	def_index: int,
	value: LEVEL_PCG_ATTRIBUTE_VALUE,
) -> bool {
	if store == nil || def_index < 0 || def_index >= len(store.columns) do return false
	values := &store.columns[def_index].values
	index := int(row)
	if index < 0 || index >= len(values) do return false
	values[index] = value
	return true
}

@(private)
level_pcg_attribute_value_scalar :: proc(value: LEVEL_PCG_ATTRIBUTE_VALUE) -> f32 {
	#partial switch v in value {
	case bool:   return v ? 1 : 0
	case i64:    return f32(v)
	case f32:    return v
	case [3]f32: return mth.vec3_len(v)
	}
	return 0
}


@(private)
level_pcg_attribute_compare :: proc(
	comparison: LEVEL_PCG_ATTRIBUTE_COMPARE,
	a, b: f32,
) -> bool {
	switch comparison {
	case .Greater:       return a > b
	case .Greater_Equal: return a >= b
	case .Less:          return a < b
	case .Less_Equal:    return a <= b
	case .Equal:         return abs(a - b) <= 1e-6
	case .Not_Equal:     return abs(a - b) > 1e-6
	}
	return false
}

level_pcg_attribute_store_clone :: proc(
	src: ^LEVEL_PCG_ATTRIBUTE_STORE,
	allocator := context.allocator,
) -> LEVEL_PCG_ATTRIBUTE_STORE {
	store: LEVEL_PCG_ATTRIBUTE_STORE
	if src == nil || len(src.defs) == 0 do return store
	store.defs = make([dynamic]LEVEL_PCG_ATTRIBUTE_DEF, 0, len(src.defs), allocator)
	store.columns = make([dynamic]LEVEL_PCG_ATTRIBUTE_COLUMN, 0, len(src.columns), allocator)
	store.rows = src.rows
	for def in src.defs {
		append(&store.defs, LEVEL_PCG_ATTRIBUTE_DEF {
			name = strings.clone(def.name, allocator),
			type = def.type,
		})
	}
	for column in src.columns {
		values := make([dynamic]LEVEL_PCG_ATTRIBUTE_VALUE, 0, len(column.values), allocator)
		for value in column.values do append(&values, value)
		append(&store.columns, LEVEL_PCG_ATTRIBUTE_COLUMN{values = values})
	}
	return store
}

LEVEL_PCG_ATTRIBUTE_STATS :: struct {
	count: int,
	min:   f32,
	max:   f32,
	avg:   f32,
}

@(private)
level_pcg_attribute_value_text :: proc(
	builder: ^strings.Builder,
	value: LEVEL_PCG_ATTRIBUTE_VALUE,
) {
	#partial switch v in value {
	case bool:   strings.write_string(builder, v ? "true" : "false")
	case i64:    fmt.sbprintf(builder, "%d", v)
	case f32:    fmt.sbprintf(builder, "%.3f", f64(v))
	case [3]f32: fmt.sbprintf(builder, "(%.2f, %.2f, %.2f)", f64(v.x), f64(v.y), f64(v.z))
	}
}

@(private)
level_pcg_attribute_column_stats :: proc(
	store: ^LEVEL_PCG_ATTRIBUTE_STORE,
	points: []LEVEL_PCG_POINT,
	def_index: int,
) -> LEVEL_PCG_ATTRIBUTE_STATS {
	stats := LEVEL_PCG_ATTRIBUTE_STATS{min = 1e30, max = -1e30}
	if store == nil || def_index < 0 || def_index >= len(store.columns) do return stats
	for point in points {
		value, has := level_pcg_attribute_store_value(store, point.attributes, def_index)
		if !has do continue
		scalar := level_pcg_attribute_value_scalar(value)
		stats.count += 1
		stats.min = min(stats.min, scalar)
		stats.max = max(stats.max, scalar)
		stats.avg += scalar
	}
	if stats.count > 0 {
		stats.avg /= f32(stats.count)
	} else {
		stats.min = 0
		stats.max = 0
	}
	return stats
}

// level_pcg_attribute_store_inspector_text renders per-attribute statistics and
// a sample value for the bounds Inspector. A negative def_index lists every
// attribute; otherwise only the selected column is described.
level_pcg_attribute_store_inspector_text :: proc(
	store: ^LEVEL_PCG_ATTRIBUTE_STORE,
	points: []LEVEL_PCG_POINT,
	def_index: int,
	allocator := context.temp_allocator,
) -> string {
	if store == nil || len(store.defs) == 0 do return "Attributes: none"
	if def_index >= len(store.defs) do return "Attributes: none"
	builder := strings.builder_make(allocator)
	defer strings.builder_destroy(&builder)
	selected_only := def_index >= 0
	first := selected_only ? def_index : 0
	last := selected_only ? def_index : len(store.defs) - 1
	if selected_only {
		fmt.sbprintf(&builder, "Attribute ")
	} else {
		fmt.sbprintf(&builder, "Attributes (%d): ", len(store.defs))
	}
	limit_last := min(last, first + (selected_only ? 0 : 5))
	for index in first ..= limit_last {
		if index > first do strings.write_string(&builder, " | ")
		def := store.defs[index]
		stats := level_pcg_attribute_column_stats(store, points, index)
		fmt.sbprintf(
			&builder, "%s:%s n=%d min=%.3f avg=%.3f max=%.3f",
			def.name, level_pcg_attribute_type_name(def.type), stats.count,
			f64(stats.min), f64(stats.avg), f64(stats.max),
		)
		if len(points) > 0 {
			if value, has := level_pcg_attribute_store_value(store, points[0].attributes, index); has {
				strings.write_string(&builder, " sample=")
				level_pcg_attribute_value_text(&builder, value)
			}
		}
	}
	if !selected_only && last > limit_last {
		fmt.sbprintf(&builder, " | +%d", last - limit_last)
	}
	return strings.clone(strings.to_string(builder), allocator)
}

// level_pcg_attribute_store_summary renders the attribute schema plus the first
// point's values for the bounds/node debug views. Empty when no attributes exist.
@(private)
level_pcg_attribute_store_summary :: proc(
	store: ^LEVEL_PCG_ATTRIBUTE_STORE,
	points: []LEVEL_PCG_POINT,
	allocator := context.temp_allocator,
) -> string {
	if store == nil || len(store.defs) == 0 do return ""
	builder := strings.builder_make(allocator)
	defer strings.builder_destroy(&builder)
	fmt.sbprintf(&builder, "Attributes (%d): ", len(store.defs))
	limit := min(len(store.defs), 4)
	for i in 0 ..< limit {
		if i > 0 do strings.write_string(&builder, ", ")
		def := store.defs[i]
		strings.write_string(&builder, def.name)
		strings.write_byte(&builder, ':')
		strings.write_string(&builder, level_pcg_attribute_type_name(def.type))
		if len(points) > 0 {
			if value, has := level_pcg_attribute_store_value(store, points[0].attributes, i); has {
				strings.write_byte(&builder, '=')
				#partial switch v in value {
				case bool:   strings.write_string(&builder, v ? "true" : "false")
				case i64:    fmt.sbprintf(&builder, "%d", v)
				case f32:    fmt.sbprintf(&builder, "%.3f", f64(v))
				case [3]f32: fmt.sbprintf(&builder, "(%.2f, %.2f, %.2f)", f64(v.x), f64(v.y), f64(v.z))
				}
			}
		}
	}
	if len(store.defs) > limit do fmt.sbprintf(&builder, ", +%d", len(store.defs) - limit)
	return strings.clone(strings.to_string(builder), allocator)
}

@(private)
level_pcg_attribute_node_spec :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
) -> (name: string, typ: LEVEL_PCG_ATTRIBUTE_TYPE, ok: bool) {
	text, found := level_pcg_config_text(env.graph, node, "Name")
	name = found ? strings.trim_space(text) : ""
	if len(name) == 0 {
		level_pcg_eval_diag(env, node, "%s needs an attribute Name", node.type_name)
		return "", .Float, false
	}
	type_text := LEVEL_PCG_ATTRIBUTE_TYPE_FLOAT
	if text, has_type := level_pcg_config_text(env.graph, node, "Type"); has_type {
		type_text = text
	}
	parsed, parsed_ok := level_pcg_attribute_type_parse(type_text)
	if !parsed_ok {
		level_pcg_eval_diag(env, node, "%s has unknown attribute type '%s'", node.type_name, type_text)
		return "", .Float, false
	}
	return name, parsed, true
}

@(private)
level_pcg_attribute_constant_value :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	typ: LEVEL_PCG_ATTRIBUTE_TYPE,
) -> LEVEL_PCG_ATTRIBUTE_VALUE {
	switch typ {
	case .Bool:
		return level_pcg_config_bool(env.graph, node, "Bool Value", false)
	case .Int:
		return i64(level_pcg_config_int(env.graph, node, "Int Value", 0))
	case .Float:
		return level_pcg_config_f32(env.graph, node, "Float Value", 0)
	case .Vec3:
		return [3]f32{
			level_pcg_config_f32(env.graph, node, "Vec3 X", 0),
			level_pcg_config_f32(env.graph, node, "Vec3 Y", 0),
			level_pcg_config_f32(env.graph, node, "Vec3 Z", 0),
		}
	}
	return f32(0)
}

@(private)
level_pcg_attribute_random_value :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	typ: LEVEL_PCG_ATTRIBUTE_TYPE,
	rng: ^u64,
) -> LEVEL_PCG_ATTRIBUTE_VALUE {
	lo := level_pcg_config_f32(env.graph, node, "Min", 0)
	hi := level_pcg_config_f32(env.graph, node, "Max", 1)
	if hi < lo do lo, hi = hi, lo
	span := hi - lo
	switch typ {
	case .Bool:
		return level_pcg_rng_unit(rng) < clamp(hi, 0, 1)
	case .Int:
		value := f32(lo) + span * level_pcg_rng_unit(rng)
		return i64(math.floor(f64(value) + 0.5))
	case .Float:
		return lo + span * level_pcg_rng_unit(rng)
	case .Vec3:
		return [3]f32{
			lo + span * level_pcg_rng_unit(rng),
			lo + span * level_pcg_rng_unit(rng),
			lo + span * level_pcg_rng_unit(rng),
		}
	}
	return f32(0)
}

@(private)
level_pcg_eval_set_attribute :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> int {
	source := level_pcg_eval_input_set(env, node, "Points", depth)
	if source < 0 do return -1
	name, typ, spec_ok := level_pcg_attribute_node_spec(env, node)
	if !spec_ok do return -1
	column, column_ok := level_pcg_attribute_store_ensure_column(
		&env.attribute_store, name, typ, env.allocator,
	)
	if !column_ok {
		existing := level_pcg_attribute_store_find(&env.attribute_store, name)
		existing_type := existing >= 0 ? level_pcg_attribute_type_name(env.attribute_store.defs[existing].type) : "?"
		level_pcg_eval_diag(
			env, node, "Attribute '%s' already has type %s (found %s)",
			name, existing_type, level_pcg_attribute_type_name(typ),
		)
		return -1
	}
	randomize := level_pcg_config_bool(env.graph, node, "Randomize", false)
	constant := level_pcg_attribute_constant_value(env, node, typ)
	out := level_pcg_env_new_set(env)
	if out < 0 do return -1
	points := &env.sets[out].points
	forked: map[u32]u32
	if !randomize do forked = make(map[u32]u32)
	defer if forked != nil do delete(forked)
	for point in env.sets[source].points {
		copy := point
		row: u32
		value := constant
		if randomize {
			rng := level_pcg_hash_combine(
				point.seed,
				level_pcg_hash_combine(env.input.seed, u64(node.id.index)),
			)
			value = level_pcg_attribute_random_value(env, node, typ, &rng)
			row = level_pcg_attribute_store_row_new(&env.attribute_store, point.attributes, env.allocator)
		} else if cached, found := forked[point.attributes]; found {
			row = cached
		} else {
			row = level_pcg_attribute_store_row_new(&env.attribute_store, point.attributes, env.allocator)
			forked[point.attributes] = row
		}
		_ = level_pcg_attribute_store_set(&env.attribute_store, row, column, value)
		copy.attributes = row
		append(points, copy)
	}
	return out
}

@(private)
LEVEL_PCG_ATTRIBUTE_FILTER :: struct {
	store:      ^LEVEL_PCG_ATTRIBUTE_STORE,
	def_index:  int,
	comparison: LEVEL_PCG_ATTRIBUTE_COMPARE,
	threshold:  f32,
}

@(private)
level_pcg_eval_attribute_filter :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> int {
	source := level_pcg_eval_input_set(env, node, "Points", depth)
	if source < 0 do return -1
	name, typ, spec_ok := level_pcg_attribute_node_spec(env, node)
	if !spec_ok do return -1
	def_index := level_pcg_attribute_store_find(&env.attribute_store, name)
	if def_index < 0 {
		level_pcg_eval_diag(env, node, "%s needs attribute '%s' to be set upstream", node.type_name, name)
		return -1
	}
	def := env.attribute_store.defs[def_index]
	if def.type != typ {
		level_pcg_eval_diag(
			env, node, "Attribute '%s' is %s but %s expected %s",
			def.name, level_pcg_attribute_type_name(def.type), node.type_name,
			level_pcg_attribute_type_name(typ),
		)
		return -1
	}
	comparison_text := LEVEL_PCG_ATTRIBUTE_COMPARE_GREATER_EQUAL
	if text, found := level_pcg_config_text(env.graph, node, "Comparison"); found {
		comparison_text = text
	}
	comparison, comparison_ok := level_pcg_attribute_compare_parse(comparison_text)
	if !comparison_ok {
		level_pcg_eval_diag(
			env, node, "%s has unknown comparison '%s'", node.type_name, comparison_text,
		)
		return -1
	}
	filter := LEVEL_PCG_ATTRIBUTE_FILTER {
		store      = &env.attribute_store,
		def_index  = def_index,
		comparison = comparison,
		threshold  = level_pcg_config_f32(env.graph, node, "Value", 0),
	}
	keep :: proc(point: ^LEVEL_PCG_POINT, user: rawptr) -> bool {
		f := cast(^LEVEL_PCG_ATTRIBUTE_FILTER)user
		value, has := level_pcg_attribute_store_value(f.store, point.attributes, f.def_index)
		if !has do return false
		scalar := level_pcg_attribute_value_scalar(value)
		return level_pcg_attribute_compare(f.comparison, scalar, f.threshold)
	}
	return level_pcg_eval_copy_filtered(env, source, keep, &filter, .Attribute)
}

@(private)
level_pcg_eval_attribute_node :: proc(
	env: ^LEVEL_PCG_EVAL_ENV,
	node: ^NG.Graph_Node,
	depth: int,
) -> (handled: bool, out: int) {
	if node == nil do return false, -1
	switch node.type_name {
	case LEVEL_PCG_SET_ATTRIBUTE_TYPE:
		return true, level_pcg_eval_set_attribute(env, node, depth)
	case LEVEL_PCG_ATTRIBUTE_FILTER_TYPE:
		return true, level_pcg_eval_attribute_filter(env, node, depth)
	}
	return false, -1
}

@(private)
level_pcg_register_attribute_nodes :: proc(model: ^NG.Node_Graph) {
	if model == nil do return
	point_in := NG.Graph_Port_Desc {
		name          = "Points",
		direction     = .Input,
		port_kind     = .Data,
		type          = LEVEL_PCG_TYPE_POINTS,
		colour        = LEVEL_PCG_COLOUR_POINTS,
		capacity      = 1,
		default_value = NG.Graph_Value(f32(0)),
		visible       = true,
	}
	point_out := NG.Graph_Port_Desc {
		name      = "Points",
		direction = .Output,
		port_kind = .Data,
		type      = LEVEL_PCG_TYPE_POINTS,
		colour    = LEVEL_PCG_COLOUR_POINTS,
		capacity  = -1,
		visible   = true,
	}
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_SET_ATTRIBUTE_TYPE, "Attribute",
		"Adds or updates a typed point attribute from a constant or deterministic per-point random range",
		[]NG.Graph_Port_Desc{point_in},
		[]NG.Graph_Port_Desc{point_out},
		[]NG.Graph_Config_Entry{
			{key = "Name", value = NG.Graph_Value("attribute")},
			{key = "Type", value = NG.Graph_Value(LEVEL_PCG_ATTRIBUTE_TYPE_FLOAT), options = LEVEL_PCG_ATTRIBUTE_TYPES[:]},
			{key = "Bool Value", value = NG.Graph_Value(false)},
			{key = "Int Value", value = NG.Graph_Value(i32(0))},
			{key = "Float Value", value = NG.Graph_Value(f32(0))},
			{key = "Vec3 X", value = NG.Graph_Value(f32(0))},
			{key = "Vec3 Y", value = NG.Graph_Value(f32(0))},
			{key = "Vec3 Z", value = NG.Graph_Value(f32(0))},
			{key = "Randomize", value = NG.Graph_Value(false)},
			{key = "Min", value = NG.Graph_Value(f32(0))},
			{key = "Max", value = NG.Graph_Value(f32(1))},
		},
	))
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_ATTRIBUTE_FILTER_TYPE, "Filter",
		"Keeps points whose typed attribute matches the comparison; Vec3 compares magnitude and Bool compares Value != 0",
		[]NG.Graph_Port_Desc{point_in},
		[]NG.Graph_Port_Desc{point_out},
		[]NG.Graph_Config_Entry{
			{key = "Name", value = NG.Graph_Value("attribute")},
			{key = "Type", value = NG.Graph_Value(LEVEL_PCG_ATTRIBUTE_TYPE_FLOAT), options = LEVEL_PCG_ATTRIBUTE_TYPES[:]},
			{key = "Comparison", value = NG.Graph_Value(LEVEL_PCG_ATTRIBUTE_COMPARE_GREATER_EQUAL), options = LEVEL_PCG_ATTRIBUTE_COMPARISONS[:]},
			{key = "Value", value = NG.Graph_Value(f32(0))},
		},
	))
}
