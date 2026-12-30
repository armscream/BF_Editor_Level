// Engine/src/Extensions/BF_Editor_Level/Material_Lowering.odin
//
// Lowers the authored terrain material graph into the shared shader_graph IR.
// The editor's node catalog is a UI surface over the same closed Op set the
// emitter and importer share: every node here maps to one `shader_graph.Expr`,
// with constants and samplers carried as values (no shader-variant growth).
//
// This is the graph -> IR half of the bridge. `shader_graph.emit_terrain_fragment`
// turns the result into GLSL for the Terrain bucket pipeline.

package BF_Editor_Level

import "core:strconv"
import "core:strings"
import CGUI "../../Modules/BF_UI/facade"
import shader_graph "../../Shared/Shader_Graph"

LEVEL_MATERIAL_IR_DEPTH_MAX :: 64

// Level_IR_Key identifies one node output. Memoising the lowered Expr per key
// makes several wires from the same pin share one tree, so the emitter can
// materialise the sample once (see Emit_Ctx in Shader_Graph/emit.odin).
@(private)
Level_IR_Key :: struct {
	node: CGUI.Graph_Node_ID,
	port: CGUI.Graph_Port_ID,
}

@(private)
Level_IR_Ctx :: struct {
	b:          ^shader_graph.Builder,
	model:      ^CGUI.Node_Graph,
	samplers:   ^[dynamic]shader_graph.Sampler,
	features:   shader_graph.Features,
	triplanar:  bool,
	depth:      int,
	failed:     bool,
	memo:       map[Level_IR_Key]^shader_graph.Expr,
	attributes: ^CGUI.Graph_Node,
}

// level_material_graph_to_ir lowers the graph's output sinks. It prefers the
// terrain sink, falling back to the regular PBR sink. `ok` is false when the
// graph has no output or a node has no IR mapping (the material is still
// returned so the caller can report which part is unsupported).
@(private)
level_material_graph_to_ir :: proc(
	model: ^CGUI.Node_Graph,
	b: ^shader_graph.Builder,
) -> (mat: ^shader_graph.Material, ok: bool) {
	if model == nil || b == nil do return nil, false
	out := level_material_find_output(model)
	if out == nil do return nil, false

	samplers := make([dynamic]shader_graph.Sampler, 0, 4, b.alloc)
	ctx := Level_IR_Ctx {
		b        = b,
		model    = model,
		samplers = &samplers,
		memo     = make(map[Level_IR_Key]^shader_graph.Expr, 32, b.alloc),
	}
	// The output's triplanar switch projects unconnected texture samplers along
	// the world axes, so cliffs do not stretch the material.
	ctx.triplanar = level_material_config_bool(&ctx, out, LEVEL_MATERIAL_TRIPLANAR_KEY)
	ctx.attributes = level_material_attribute_source(&ctx, out)

	mat = new(shader_graph.Material, b.alloc)
	pbr_sink := out.type_name == LEVEL_MATERIAL_PBR_OUTPUT
	transparent := pbr_sink && level_material_config_bool(&ctx, out, LEVEL_MATERIAL_TRANSPARENT_KEY)
	double_sided := pbr_sink && level_material_config_bool(&ctx, out, LEVEL_MATERIAL_DOUBLE_SIDED_KEY)
	mat.bucket = shader_graph.Bucket {
		domain         = pbr_sink ? .Geometry : .Terrain,
		material_class = transparent ? .Transparent : .Opaque,
		cull           = pbr_sink && !double_sided ? .Back : .None,
	}
	mat.surface = shader_graph.Surface {
		base_colour    = level_material_ir_output_channel(&ctx, out, "Base Colour"),
		metallic       = level_material_ir_output_channel(&ctx, out, "Metallic"),
		ao             = level_material_ir_output_channel(&ctx, out, "AO"),
		normal_tangent = level_material_ir_output_channel(&ctx, out, "Normal Tangent"),
		specular       = level_material_ir_output_channel(&ctx, out, "Specular"),
		roughness      = level_material_ir_output_channel(&ctx, out, "Roughness"),
		porosity       = level_material_ir_output_channel(&ctx, out, "Porosity"),
		anisotropy     = level_material_ir_output_channel(&ctx, out, "Anisotropy"),
		pom            = level_material_ir_pom(&ctx, out),
		emissive       = level_material_ir_output_channel(&ctx, out, "Emissive Colour"),
		opacity        = level_material_ir_output_channel(&ctx, out, "Opacity"),
		opacity_mask   = level_material_ir_output_channel(&ctx, out, "Opacity Mask"),
		temperature    = level_material_ir_output_channel(&ctx, out, "Temperature"),
		subsurface     = pbr_sink ? level_material_ir_output_channel(&ctx, out, "Subsurface Colour") : nil,
	}
	// The parallax depth is baked into the shader, so it is a scalar config on
	// the output node rather than a graph expression.
	mat.pom_depth = level_material_config_f32(
		&ctx, out, LEVEL_MATERIAL_POM_DEPTH_KEY, LEVEL_MATERIAL_POM_DEPTH_DEFAULT,
	)
	mat.alpha_cutoff = level_material_config_f32(
		&ctx, out, LEVEL_MATERIAL_ALPHA_CUTOFF_KEY, LEVEL_MATERIAL_ALPHA_CUTOFF_DEFAULT,
	)
	mat.features = level_material_derive_features(&ctx, out)
	if strings.equal_fold(
		level_material_config_string(&ctx, out, LEVEL_MATERIAL_SHADING_MODEL_KEY), "Unlit",
	) {
		mat.features |= {.Unlit}
	}
	// A triplanar normal is already world-space; key it so the emitter skips the
	// tangent TBN instead of re-rotating it on slopes.
	if level_material_expr_has(mat.surface.normal_tangent, .Triplanar_Normal) {
		mat.features |= {.Normal_World}
	}
	mat.samplers = samplers[:]
	return mat, !ctx.failed
}

// level_material_derive_features is the feature half of the variant key. Only
// connected inputs that change shader topology set a bit; constants, sampler
// paths and sampler indices stay values, so materials with the same features
// share one compiled pipeline.
@(private)
level_material_derive_features :: proc(
	ctx: ^Level_IR_Ctx,
	out: ^CGUI.Graph_Node,
) -> shader_graph.Features {
	features := ctx.features
	if ctx.triplanar do features |= {.Triplanar}
	if level_material_output_connected(ctx, out, "Normal Tangent") do features |= {.Normal_Map}
	if level_material_output_connected(ctx, out, "Emissive Colour") do features |= {.Emissive}
	if level_material_output_connected(ctx, out, "POM/SPOM") do features |= {.POM}
	if level_material_output_connected(ctx, out, "Opacity Mask") do features |= {.Alpha_Test}
	if out.type_name == LEVEL_MATERIAL_PBR_OUTPUT &&
	   level_material_output_connected(ctx, out, "Subsurface Colour") {
		features |= {.Subsurface}
	}
	if out.type_name == LEVEL_MATERIAL_PBR_OUTPUT &&
	   (level_material_config_bool(ctx, out, LEVEL_MATERIAL_TRANSPARENT_KEY) ||
	    level_material_output_connected(ctx, out, "Opacity")) {
		features |= {.Alpha_Blend}
	}
	// A splat sampler changes how layer masks are resolved even though it lowers
	// to a neutral value today; the editor places with it, so key it.
	for &node in ctx.model.nodes {
		if node.alive && node.type_name == "Splat Map" {
			features |= {.Splat}
			break
		}
	}
	return features
}

@(private)
level_material_port_connected :: proc(
	ctx: ^Level_IR_Ctx,
	node: ^CGUI.Graph_Node,
	name: string,
) -> bool {
	port := level_graph_port_id(ctx.model, node.id, name, .Input)
	if port.index == 0 do return false
	return CGUI.Graph_Wire_Into(ctx.model, node.id, port).index != 0
}

// level_material_attribute_source resolves the Make Material Attributes node
// feeding the output's Material Attributes pin, if any. The Make node's inputs
// then act as fallback channels for the output's individual pins.
@(private)
level_material_attribute_source :: proc(
	ctx: ^Level_IR_Ctx,
	out: ^CGUI.Graph_Node,
) -> ^CGUI.Graph_Node {
	port := level_graph_port_id(ctx.model, out.id, "Material Attributes", .Input)
	if port.index == 0 do return nil
	wire_id := CGUI.Graph_Wire_Into(ctx.model, out.id, port)
	if wire_id.index == 0 do return nil
	wire := CGUI.Node_Graph_Wire_Of(ctx.model, wire_id)
	if wire == nil do return nil
	src := CGUI.Node_Graph_Node_Of(ctx.model, wire.from_node)
	if src != nil && src.type_name == "Make Material Attributes" do return src
	return nil
}

@(private)
level_material_output_connected :: proc(
	ctx: ^Level_IR_Ctx,
	out: ^CGUI.Graph_Node,
	name: string,
) -> bool {
	if level_material_port_connected(ctx, out, name) do return true
	if ctx.attributes != nil && level_material_port_connected(ctx, ctx.attributes, name) do return true
	return false
}

@(private)
level_material_ir_output_channel :: proc(
	ctx: ^Level_IR_Ctx,
	out: ^CGUI.Graph_Node,
	name: string,
) -> ^shader_graph.Expr {
	if level_material_port_connected(ctx, out, name) {
		return level_material_ir_input(ctx, out, name)
	}
	if ctx.attributes != nil {
		return level_material_ir_input(ctx, ctx.attributes, name)
	}
	return level_material_ir_input(ctx, out, name)
}

@(private)
level_material_find_output :: proc(model: ^CGUI.Node_Graph) -> ^CGUI.Graph_Node {
	if model == nil do return nil
	for &node in model.nodes {
		if node.alive && node.type_name == LEVEL_MATERIAL_GRAPH_OUTPUT do return &node
	}
	for &node in model.nodes {
		if node.alive && node.type_name == LEVEL_MATERIAL_PBR_OUTPUT do return &node
	}
	return nil
}

// level_material_ir_input lowers the wire feeding `name`, or the port's default
// value when it is unconnected. A vec3 input whose X/Y/Z sub-ports each carry a
// wire (the graph editor's split-channel idiom) is composed from them.
@(private)
level_material_ir_input :: proc(
	ctx: ^Level_IR_Ctx,
	node: ^CGUI.Graph_Node,
	name: string,
) -> ^shader_graph.Expr {
	port := level_graph_port_id(ctx.model, node.id, name, .Input)
	if port.index == 0 do return level_material_ir_default(ctx, node, CGUI.INVALID_GRAPH_PORT_ID)

	wire_id := CGUI.Graph_Wire_Into(ctx.model, node.id, port)
	if wire_id.index != 0 {
		wire := CGUI.Node_Graph_Wire_Of(ctx.model, wire_id)
		if wire != nil {
			expr := level_material_ir_output(ctx, wire.from_node, wire.from_port)
			// Implicit pin conversion: scalar replicates, wider vectors truncate.
			if desc := CGUI.Node_Graph_Port_Of(ctx.model, node.id, port); desc != nil {
				switch desc.type {
				case LEVEL_MATERIAL_FLOAT, LEVEL_MATERIAL_VEC2, LEVEL_MATERIAL_VEC3, LEVEL_MATERIAL_VEC4:
					expr = level_material_ir_coerce(ctx, expr, desc.type)
				}
			}
			return expr
		}
	}

	if expr, composed := level_material_ir_components(ctx, node, port); composed {
		return expr
	}
	return level_material_ir_default(ctx, node, port)
}

// level_material_ir_components composes a vec3 input from wires into its X/Y/Z
// sub-ports. Components without a wire keep the parent port's default.
@(private)
level_material_ir_components :: proc(
	ctx: ^Level_IR_Ctx,
	node: ^CGUI.Graph_Node,
	port_id: CGUI.Graph_Port_ID,
) -> (^shader_graph.Expr, bool) {
	parent := CGUI.Node_Graph_Port_Of(ctx.model, node.id, port_id)
	if parent == nil || parent.type != "vec3" do return nil, false

	defaults: [3]f32
	#partial switch value in parent.default_value {
	case CGUI.Vec3:   defaults = {value.x, value.y, value.z}
	case CGUI.Colour: defaults = {value.r, value.g, value.b}
	}

	components: [3]^shader_graph.Expr
	wired := false
	for i in 0 ..< 3 {
		components[i] = shader_graph.f32_expr(ctx.b, defaults[i])
		component_port: ^CGUI.Graph_Port = nil
		for &candidate in node.ports {
			if !candidate.alive || candidate.direction != .Input do continue
			if candidate.component_of != port_id || candidate.component != i32(i) do continue
			component_port = &candidate
			break
		}
		if component_port == nil do continue

		wire_id := CGUI.Graph_Wire_Into(ctx.model, node.id, component_port.id)
		if wire_id.index == 0 do continue
		wire := CGUI.Node_Graph_Wire_Of(ctx.model, wire_id)
		if wire == nil do continue

		// The source pin may itself be a split channel (a texture RGB's X/Y/Z).
		// Lower the parent vector, then take the requested channel. Split RGBA
		// already selects its channel by port name, so it is left alone.
		src_node := CGUI.Node_Graph_Node_Of(ctx.model, wire.from_node)
		src_port := CGUI.Node_Graph_Port_Of(ctx.model, wire.from_node, wire.from_port)
		if src_port != nil && src_port.component >= 0 && src_node != nil &&
		   src_node.type_name != "Split RGBA" {
			vector := level_material_ir_output(ctx, wire.from_node, src_port.component_of)
			components[i] = shader_graph.split(ctx.b, vector, u8(src_port.component))
		} else {
			components[i] = level_material_ir_output(ctx, wire.from_node, wire.from_port)
		}
		wired = true
	}
	if !wired do return nil, false
	return shader_graph.compose(ctx.b, components[0], components[1], components[2]), true
}

// level_material_ir_pom lowers POM only when the output actually feeds it. The
// unconnected port's default is 0, but a non-nil expression would still emit
// the full height march and its extra texture work.
@(private)
level_material_ir_pom :: proc(ctx: ^Level_IR_Ctx, node: ^CGUI.Graph_Node) -> ^shader_graph.Expr {
	if !level_material_output_connected(ctx, node, "POM/SPOM") do return nil
	return level_material_ir_output_channel(ctx, node, "POM/SPOM")
}

@(private)
level_material_ir_output :: proc(
	ctx: ^Level_IR_Ctx,
	node_id: CGUI.Graph_Node_ID,
	port_id: CGUI.Graph_Port_ID,
) -> ^shader_graph.Expr {
	key := Level_IR_Key{node = node_id, port = port_id}
	if cached, ok := ctx.memo[key]; ok do return cached
	e := level_material_ir_output_uncached(ctx, node_id, port_id)
	ctx.memo[key] = e
	return e
}

// level_material_ir_texture_channel lowers the explicit RGB and A outputs of a
// texture node that keeps an RGBA output. Both reuse that output, so one sample
// feeds every channel pin.
@(private)
level_material_ir_texture_channel :: proc(
	ctx: ^Level_IR_Ctx,
	node: ^CGUI.Graph_Node,
	port: ^CGUI.Graph_Port,
) -> (^shader_graph.Expr, bool) {
	if node == nil || port == nil {return nil, false}
	if port.name != "RGB" && port.name != "A" {return nil, false}
	rgba_port := level_graph_port_id(ctx.model, node.id, "RGBA", .Output)
	if rgba_port.index == 0 {return nil, false}
	rgba := level_material_ir_output(ctx, node.id, rgba_port)
	if port.name == "A" {
		return shader_graph.split(ctx.b, rgba, 3), true
	}
	return shader_graph.swizzle(ctx.b, rgba, "xyz"), true
}

// level_material_ir_sampler_sample lowers a Texture Sampler to its full RGBA
// sample once per node, so its RGB and A outputs share one texture fetch.
// level_material_sampler_path resolves the texture source for a sampler: the
// Tex pin's Texture Object when wired, otherwise the node's own config.
@(private)
level_material_sampler_path :: proc(ctx: ^Level_IR_Ctx, node: ^CGUI.Graph_Node) -> string {
	path := level_material_config_string(ctx, node, LEVEL_MATERIAL_TEXTURE_KEY)
	tex_port := level_graph_port_id(ctx.model, node.id, "Tex", .Input)
	if tex_port.index != 0 {
		wire_id := CGUI.Graph_Wire_Into(ctx.model, node.id, tex_port)
		if wire_id.index != 0 {
			wire := CGUI.Node_Graph_Wire_Of(ctx.model, wire_id)
			if wire != nil {
				src := CGUI.Node_Graph_Node_Of(ctx.model, wire.from_node)
				if src != nil && (src.type_name == "Texture Object" || src.type_name == "Texture Object Parameter") {
					other := level_material_config_string(ctx, src, LEVEL_MATERIAL_TEXTURE_KEY)
					if len(other) > 0 && other != LEVEL_MATERIAL_TEXTURE_NONE do path = other
				}
			}
		}
	}
	return path
}

@(private)
level_material_ir_sampler_sample :: proc(
	ctx: ^Level_IR_Ctx,
	node: ^CGUI.Graph_Node,
) -> ^shader_graph.Expr {
	key := Level_IR_Key{node = node.id, port = CGUI.INVALID_GRAPH_PORT_ID}
	if cached, ok := ctx.memo[key]; ok do return cached
	b := ctx.b
	sample: ^shader_graph.Expr
	path := level_material_sampler_path(ctx, node)
	if len(path) == 0 || path == LEVEL_MATERIAL_TEXTURE_NONE {
		// An unconfigured sampler is a neutral placeholder so a default graph
		// still compiles; only a real texture needs descriptor binding.
		sample = shader_graph.val(b, .Vec4, {0.8, 0.8, 0.8, 1})
	} else {
		index := level_material_register_sampler(ctx, path)
		scale := level_material_ir_input(ctx, node, "Scale")
		connected_uv := level_material_port_connected(ctx, node, "UV")
		if ctx.triplanar && !connected_uv {
			// The output's triplanar switch projects unconnected samplers along the
			// world axes; an explicit UV wire opts this sampler out.
			sample = shader_graph.triplanar_sample(
				b, index,
				shader_graph.input(b, .World_Pos),
				shader_graph.input(b, .Normal),
				scale,
			)
		} else {
			//* An unconnected UV falls back to the terrain UV, not the port's (0,0)
			//* default; otherwise Scale multiplies zero and the texture is one texel.
			uv: ^shader_graph.Expr
			if connected_uv {
				uv = level_material_ir_input(ctx, node, "UV")
			} else {
				uv = shader_graph.input(b, .UV)
			}
			uv = shader_graph.binary(b, .Mul, uv, scale)
			sample = shader_graph.texture_sample(b, index, uv)
		}
	}
	ctx.memo[key] = sample
	return sample
}

// level_material_ir_reroute forwards a reroute's input. A reroute dot has one
// both-way port; a conversion reroute has input(s) and one output. A single
// input is coerced to the output type (so vecN can feed a float pin or vice
// versa); several scalar inputs combine into a vector.
@(private)
level_material_ir_reroute :: proc(
	ctx: ^Level_IR_Ctx,
	node: ^CGUI.Graph_Node,
	port: ^CGUI.Graph_Port,
) -> ^shader_graph.Expr {
	inputs: [8]^shader_graph.Expr
	count := 0
	for &candidate in node.ports {
		if !candidate.alive || candidate.direction == .Output do continue
		wire_id := CGUI.Graph_Wire_Into(ctx.model, node.id, candidate.id)
		if wire_id.index == 0 do continue
		wire := CGUI.Node_Graph_Wire_Of(ctx.model, wire_id)
		if wire == nil do continue
		if count < len(inputs) do inputs[count] = level_material_ir_output(ctx, wire.from_node, wire.from_port)
		count += 1
	}
	if count == 0 || inputs[0] == nil {
		return level_material_ir_default(ctx, node, port != nil ? port.id : CGUI.INVALID_GRAPH_PORT_ID)
	}
	if node.kind != .Reroute_Convert do return inputs[0]

	target := node.reroute_output_type
	if port != nil && len(port.type) > 0 do target = port.type
	if count == 1 do return level_material_ir_coerce(ctx, inputs[0], target)
	return level_material_ir_combine(ctx, inputs[:min(count, len(inputs))], target)
}

// level_material_ir_coerce narrows or widens `source` to `target` for an
// explicit conversion reroute.
@(private)
level_material_ir_coerce :: proc(
	ctx: ^Level_IR_Ctx,
	source: ^shader_graph.Expr,
	target: string,
) -> ^shader_graph.Expr {
	b := ctx.b
	if source == nil do return shader_graph.f32_expr(b, 0)
	switch target {
	case "float":
		if source.type == .F32 do return source
		return shader_graph.split(b, source, 0)
	case "vec2":
		#partial switch source.type {
		case .F32: return shader_graph.compose(b, source, source, nil)
		case .Vec3, .Vec4: return shader_graph.swizzle(b, source, "xy")
		}
		return source
	case "vec3":
		#partial switch source.type {
		case .F32:
			return shader_graph.compose(b, source, source, source)
		case .Vec2:
			x := shader_graph.split(b, source, 0)
			y := shader_graph.split(b, source, 1)
			return shader_graph.compose(b, x, y, shader_graph.f32_expr(b, 0))
		case .Vec4:
			return shader_graph.swizzle(b, source, "xyz")
		}
		return source
	case "vec4":
		#partial switch source.type {
		case .F32:
			return shader_graph.splat(b, source, .Vec4)
		case .Vec3:
			return shader_graph.append_expr(b, source, shader_graph.f32_expr(b, 1))
		case .Vec2:
			zeros := shader_graph.val(b, .Vec2, {0, 0, 0, 0})
			return shader_graph.append_expr(b, source, zeros)
		}
		return source
	}
	return source
}

// level_material_ir_combine assembles several scalar inputs into a vec2/vec3 for
// a conversion reroute that combines pins.
@(private)
level_material_ir_combine :: proc(
	ctx: ^Level_IR_Ctx,
	inputs: []^shader_graph.Expr,
	target: string,
) -> ^shader_graph.Expr {
	b := ctx.b
	scalars := true
	for source in inputs do if source == nil || source.type != .F32 do scalars = false
	if scalars {
		switch target {
		case "vec2":
			if len(inputs) >= 2 do return shader_graph.compose(b, inputs[0], inputs[1], nil)
		case "vec3":
			if len(inputs) >= 3 do return shader_graph.compose(b, inputs[0], inputs[1], inputs[2])
		}
	}
	return level_material_ir_coerce(ctx, inputs[0], target)
}

@(private)
level_material_ir_output_uncached :: proc(
	ctx: ^Level_IR_Ctx,
	node_id: CGUI.Graph_Node_ID,
	port_id: CGUI.Graph_Port_ID,
) -> ^shader_graph.Expr {
	b := ctx.b
	node := CGUI.Node_Graph_Node_Of(ctx.model, node_id)
	if node == nil do return shader_graph.f32_expr(b, 0)
	port := CGUI.Node_Graph_Port_Of(ctx.model, node_id, port_id)

	ctx.depth += 1
	defer ctx.depth -= 1
	if ctx.depth > LEVEL_MATERIAL_IR_DEPTH_MAX {
		ctx.failed = true
		return shader_graph.f32_expr(b, 0)
	}

	//* A channel pin of a vector output lowers to that channel of the parent, so
	//* a wire can take RGB.R (or RGBA.G) straight to a scalar input.
	if port != nil && port.component_of.index != 0 {
		parent := level_material_ir_output(ctx, node_id, port.component_of)
		return shader_graph.split(b, parent, u8(port.component))
	}

	//* A reroute forwards the wire feeding it, so it is transparent to the
	//* material; a conversion reroute's output type is already enforced by the
	//* graph's connection policy, so the forwarded value is the right type.
	if node.kind != .Normal {
		return level_material_ir_reroute(ctx, node, port)
	}

	switch node.type_name {
	case "Constant":
		return shader_graph.f32_expr(b, level_material_config_f32(ctx, node, "value", 0.5))

	case "Colour":
		if value, has := CGUI.Graph_Get_Config_Value(ctx.model, node.id, "value"); has {
			#partial switch c in value {
			case CGUI.Colour:
				return shader_graph.vec3_expr(b, c.r, c.g, c.b)
			case CGUI.Vec3:
				return shader_graph.vec3_expr(b, c.x, c.y, c.z)
			}
		}
		return shader_graph.vec3_expr(b, 0.8, 0.8, 0.8)

	case "Texture Coordinates":
		uv := shader_graph.input(b, .UV)
		scale := level_material_config_f32(ctx, node, "uv_scale", 1)
		if scale != 1 {
			return shader_graph.binary(b, .Mul, uv, shader_graph.f32_expr(b, scale))
		}
		return uv

	case "World Position":
		return shader_graph.input(b, .World_Pos)

	case "Terrain Height":
		return shader_graph.input(b, .Terrain_Height)

	case "Terrain Slope":
		return shader_graph.input(b, .Terrain_Slope)

	case "Texture Sampler", "Texture Sample Parameter 2D":
		// RGBA returns the full sample; RGB and A share the same fetch.
		sample := level_material_ir_sampler_sample(ctx, node)
		if port != nil {
			switch port.name {
			case "RGB": return shader_graph.swizzle(b, sample, "xyz")
			case "A":   return shader_graph.split(b, sample, 3)
			}
		}
		return sample

	case LEVEL_MATERIAL_VARIATION_TYPE:
		if expr, ok := level_material_ir_texture_channel(ctx, node, port); ok do return expr
		// The upstream Texture Sampler owns the sampler; this node re-samples it
		// with the variation algorithm, so it is an inline modifier rather than a
		// second texture binding. Its RGB input is a swizzle of the RGBA sample,
		// so unwrap it to reach the sampler and the UV.
		sample := level_material_ir_input(ctx, node, "Texture")
		is_normal := port != nil && port.name == "Normal"
		source := sample
		if source != nil && source.op == .Swizzle && source.a != nil do source = source.a
		sampler := u16(0)
		have_sampler := false
		if source != nil {
			#partial switch source.op {
			case .Texture_Sample, .Variation_Sample, .Variation_Normal:
				sampler = source.sampler
				have_sampler = true
			}
		}
		if !have_sampler {
			if is_normal do return shader_graph.vec3_expr(b, 0, 0, 1)
			// Pass a direct RGBA sample through unchanged; anything else (an
			// unconnected color default, a non-sampler expression) becomes neutral
			// so the vec4 output port keeps its type.
			if sample != nil && sample.type == .Vec4 do return sample
			return shader_graph.val(b, .Vec4, {0.8, 0.8, 0.8, 1})
		}
		// A connected UV replaces the upstream's; otherwise reuse the UV the
		// sampler was lowered with so the variation matches its scale.
		uv: ^shader_graph.Expr
		if level_material_port_connected(ctx, node, "UV") {
			uv = level_material_ir_input(ctx, node, "UV")
		} else if source != nil && source.a != nil {
			uv = source.a
		} else {
			uv = shader_graph.input(b, .UV)
		}
		scale := level_material_ir_input(ctx, node, "Scale")
		uv = shader_graph.binary(b, .Mul, uv, scale)
		mode := level_material_variation_mode(
			level_material_config_string(ctx, node, LEVEL_MATERIAL_VARIATION_KEY),
		)
		grid := level_material_variation_grid(
			level_material_config_string(ctx, node, LEVEL_MATERIAL_VARIATION_GRID_KEY),
		)
		cells := level_material_config_f32(ctx, node, "Cells", 8)
		strength := level_material_config_f32(ctx, node, "Strength", 0.5)
		seed := level_material_config_f32(ctx, node, "Seed", 0)
		if is_normal {
			return shader_graph.variation_normal(b, sampler, uv, mode, cells, strength, seed, grid)
		}
		return shader_graph.variation_sample(b, sampler, uv, mode, cells, strength, seed, grid)

	case "Split RGBA":
		rgba := level_material_ir_input(ctx, node, "RGBA")
		component: u8 = 0
		if port != nil {
			switch port.name {
			case "G": component = 1
			case "B": component = 2
			case "A": component = 3
			}
		}
		return shader_graph.split(b, rgba, component)

	case "Splat Map":
		layer := level_material_splat_layer_for_pin(port)
		// The splat map is terrain-aligned placement data: sample it in world XZ, not
		// through a material's scaled UV or the POM-marched UV.
		world_xz := shader_graph.swizzle(b, shader_graph.input(b, .World_Pos), "xz")
		return shader_graph.splat_layer(b, world_xz, layer)

	case "Add":
		return shader_graph.binary(
			b, .Add,
			level_material_ir_input(ctx, node, "A"),
			level_material_ir_input(ctx, node, "B"),
		)

	case "Multiply":
		return shader_graph.binary(
			b, .Mul,
			level_material_ir_input(ctx, node, "A"),
			level_material_ir_input(ctx, node, "B"),
		)

	case "Multiply Colour":
		return shader_graph.binary(
			b, .Mul,
			level_material_ir_input(ctx, node, "A"),
			level_material_ir_input(ctx, node, "B"),
		)

	case "Lerp":
		return shader_graph.ternary(
			b, .Lerp,
			level_material_ir_input(ctx, node, "A"),
			level_material_ir_input(ctx, node, "B"),
			level_material_ir_input(ctx, node, "T"),
		)

	case "Clamp":
		return shader_graph.ternary(
			b, .Clamp,
			level_material_ir_input(ctx, node, "Value"),
			level_material_ir_input(ctx, node, "Min"),
			level_material_ir_input(ctx, node, "Max"),
		)

	case "One Minus":
		return shader_graph.unary(
			b, .One_Minus, level_material_ir_input(ctx, node, "Value"),
		)

	case "Smoothstep":
		return shader_graph.ternary(
			b, .Smoothstep,
			level_material_ir_input(ctx, node, "Edge0"),
			level_material_ir_input(ctx, node, "Edge1"),
			level_material_ir_input(ctx, node, "X"),
		)

	case "Blend":
		return shader_graph.ternary(
			b, .Lerp,
			level_material_ir_input(ctx, node, "A"),
			level_material_ir_input(ctx, node, "B"),
			level_material_ir_input(ctx, node, "T"),
		)

	case "Subtract":
		return shader_graph.binary(
			b, .Sub,
			level_material_ir_input(ctx, node, "A"),
			level_material_ir_input(ctx, node, "B"),
		)

	case "Divide":
		return shader_graph.binary(
			b, .Div,
			level_material_ir_input(ctx, node, "A"),
			level_material_ir_input(ctx, node, "B"),
		)

	case "Power":
		return shader_graph.binary(
			b, .Pow,
			level_material_ir_input(ctx, node, "A"),
			level_material_ir_input(ctx, node, "B"),
		)

	case "Min":
		return shader_graph.binary(
			b, .Min,
			level_material_ir_input(ctx, node, "A"),
			level_material_ir_input(ctx, node, "B"),
		)

	case "Max":
		return shader_graph.binary(
			b, .Max,
			level_material_ir_input(ctx, node, "A"),
			level_material_ir_input(ctx, node, "B"),
		)

	case "Abs":
		return shader_graph.unary(b, .Abs, level_material_ir_input(ctx, node, "Value"))

	case "Fract":
		return shader_graph.unary(b, .Fract, level_material_ir_input(ctx, node, "Value"))

	case "Normal Map":
		// Decode rgba*2-1 and normalise to a tangent-space normal.
		rgba := level_material_ir_input(ctx, node, "RGBA")
		two := shader_graph.f32_expr(b, 2)
		one := shader_graph.f32_expr(b, 1)
		x := shader_graph.binary(
			b, .Sub, shader_graph.binary(b, .Mul, shader_graph.split(b, rgba, 0), two), one,
		)
		y := shader_graph.binary(
			b, .Sub, shader_graph.binary(b, .Mul, shader_graph.split(b, rgba, 1), two), one,
		)
		z := shader_graph.binary(
			b, .Sub, shader_graph.binary(b, .Mul, shader_graph.split(b, rgba, 2), two), one,
		)
		return shader_graph.unary(b, .Normalize, shader_graph.compose(b, x, y, z))

	case "Height Blend":
		colour_a := level_material_ir_input(ctx, node, "Colour A")
		colour_b := level_material_ir_input(ctx, node, "Colour B")
		mask := level_material_ir_input(ctx, node, "Mask")
		height_a := level_material_ir_input(ctx, node, "Height A")
		height_b := level_material_ir_input(ctx, node, "Height B")
		contrast := level_material_config_f32(ctx, node, "Contrast", 1)
		// weight = clamp(Mask + (HeightA - HeightB) * Contrast, 0, 1)
		diff := shader_graph.binary(b, .Sub, height_a, height_b)
		weighted := shader_graph.binary(
			b, .Add, mask,
			shader_graph.binary(b, .Mul, diff, shader_graph.f32_expr(b, contrast)),
		)
		weight := shader_graph.ternary(
			b, .Clamp, weighted, shader_graph.f32_expr(b, 0), shader_graph.f32_expr(b, 1),
		)
		if port != nil && port.name == "Weight" do return weight
		return shader_graph.ternary(b, .Lerp, colour_a, colour_b, weight)

	case "Triplanar Texture":
		if expr, ok := level_material_ir_texture_channel(ctx, node, port); ok do return expr
		path := level_material_config_string(ctx, node, LEVEL_MATERIAL_TEXTURE_KEY)
		is_normal := port != nil && port.name == "Normal"
		if len(path) == 0 || path == LEVEL_MATERIAL_TEXTURE_NONE {
			if is_normal do return shader_graph.vec3_expr(b, 0, 0, 1)
			return shader_graph.val(b, .Vec4, {0.8, 0.8, 0.8, 1})
		}
		world := level_material_port_connected(ctx, node, "World Position") ? level_material_ir_input(ctx, node, "World Position") : shader_graph.input(b, .World_Pos)
		normal := level_material_port_connected(ctx, node, "Normal") ? level_material_ir_input(ctx, node, "Normal") : shader_graph.input(b, .Normal)
		scale := level_material_config_f32(ctx, node, "Scale", 1)
		index := level_material_register_sampler(ctx, path)
		if is_normal {
			return shader_graph.triplanar_normal(
				b, index, world, normal, shader_graph.f32_expr(b, scale),
			)
		}
		return shader_graph.triplanar_sample(
			b, index, world, normal, shader_graph.f32_expr(b, scale),
		)

	case "Distance Fade":
		near := level_material_ir_input(ctx, node, "Near")
		far := level_material_ir_input(ctx, node, "Far")
		distance := shader_graph.view_distance(b, shader_graph.input(b, .World_Pos))
		return shader_graph.ternary(b, .Smoothstep, near, far, distance)

	case "Curvature":
		normal := level_material_port_connected(ctx, node, "Normal") ? level_material_ir_input(ctx, node, "Normal") : shader_graph.input(b, .Normal)
		scale := level_material_ir_input(ctx, node, "Scale")
		raw := shader_graph.curvature(b, normal)
		scaled := shader_graph.binary(b, .Mul, raw, scale)
		return shader_graph.ternary(
			b, .Clamp, scaled, shader_graph.f32_expr(b, 0), shader_graph.f32_expr(b, 1),
		)

	case "Noise":
		position := level_material_ir_input(ctx, node, "Position")
		frequency := level_material_config_f32(ctx, node, "frequency", 0.05)
		seed := level_material_config_f32(ctx, node, "seed", 0)
		octaves := clamp(level_material_config_int(ctx, node, "octaves", 1), 1, 8)
		return shader_graph.noise_2d(b, position, frequency, seed, u8(octaves))

	case LEVEL_MATERIAL_GRAPH_OUTPUT, LEVEL_MATERIAL_PBR_OUTPUT:
		// Feeding an output into another node is not meaningful; treat the
		// named port as a pass-through default.
		if port != nil do return level_material_ir_input(ctx, node, port.name)
		return shader_graph.f32_expr(b, 0)

	case:
		if expr, handled := level_material_ir_extended(ctx, node, port); handled do return expr
		ctx.failed = true
		return shader_graph.f32_expr(b, 0)
	}
}

// level_material_splat_layer_for_pin resolves a Splat Map output pin to its
// material layer id. Live pins use the layer's display name; legacy saved
// graphs with "Layer N" labels still resolve by number.
@(private)
level_material_splat_layer_for_pin :: proc(port: ^CGUI.Graph_Port) -> u8 {
	if port == nil do return 1
	splat := &LEVEL_DOC_VALUE.terrain.splat
	labels := level_splat_pin_labels(splat, level_material_splat_layer_count())
	for label, i in labels {
		if label == port.name do return u8(i + 1)
	}
	if strings.has_prefix(port.name, "Layer ") {
		value, parsed := strconv.parse_int(strings.trim_space(port.name[len("Layer "):]))
		if parsed && value > 0 && value < LEVEL_SPLAT_MAX_LAYERS do return u8(value)
	}
	return 1
}

@(private)
level_material_ir_default :: proc(
	ctx: ^Level_IR_Ctx,
	node: ^CGUI.Graph_Node,
	port_id: CGUI.Graph_Port_ID,
) -> ^shader_graph.Expr {
	b := ctx.b
	if port_id.index == 0 do return shader_graph.f32_expr(b, 0)
	port := CGUI.Node_Graph_Port_Of(ctx.model, node.id, port_id)
	if port == nil do return shader_graph.f32_expr(b, 0)

	#partial switch value in port.default_value {
	case f32:
		return shader_graph.f32_expr(b, value)
	case i32:
		return shader_graph.f32_expr(b, f32(value))
	case bool:
		return shader_graph.f32_expr(b, value ? 1 : 0)
	case CGUI.Vec2:
		return shader_graph.val(b, .Vec2, {value.x, value.y, 0, 0})
	case CGUI.Vec3:
		return shader_graph.vec3_expr(b, value.x, value.y, value.z)
	case CGUI.Colour:
		// A vec4 pin stores its default as a Colour; keep its alpha so a channel
		// split can still take `.w`.
		if port.type == LEVEL_MATERIAL_VEC4 {
			return shader_graph.val(b, .Vec4, {value.r, value.g, value.b, value.a})
		}
		return shader_graph.vec3_expr(b, value.r, value.g, value.b)
	case:
		return shader_graph.f32_expr(b, 0)
	}
	return shader_graph.f32_expr(b, 0)
}

@(private)
level_material_config_f32 :: proc(
	ctx: ^Level_IR_Ctx,
	node: ^CGUI.Graph_Node,
	key: string,
	fallback: f32,
) -> f32 {
	if value, has := CGUI.Graph_Get_Config_Value(ctx.model, node.id, key); has {
		if v, ok := value.(f32); ok do return v
		if v, ok := value.(i32); ok do return f32(v)
	}
	return fallback
}

@(private)
level_material_config_string :: proc(
	ctx: ^Level_IR_Ctx,
	node: ^CGUI.Graph_Node,
	key: string,
) -> string {
	if value, has := CGUI.Graph_Get_Config_Value(ctx.model, node.id, key); has {
		if v, ok := value.(string); ok do return v
	}
	return ""
}

@(private)
level_material_config_int :: proc(
	ctx: ^Level_IR_Ctx,
	node: ^CGUI.Graph_Node,
	key: string,
	fallback: int,
) -> int {
	if value, has := CGUI.Graph_Get_Config_Value(ctx.model, node.id, key); has {
		if v, ok := value.(i32); ok do return int(v)
		if v, ok := value.(f32); ok do return int(v)
	}
	return fallback
}

@(private)
level_material_config_bool :: proc(
	ctx: ^Level_IR_Ctx,
	node: ^CGUI.Graph_Node,
	key: string,
	fallback := false,
) -> bool {
	if value, has := CGUI.Graph_Get_Config_Value(ctx.model, node.id, key); has {
		if v, ok := value.(bool); ok do return v
	}
	return fallback
}

@(private)
level_material_expr_has :: proc(
	e: ^shader_graph.Expr,
	op: shader_graph.Op,
) -> bool {
	if e == nil do return false
	if e.op == op do return true
	return level_material_expr_has(e.a, op) ||
		level_material_expr_has(e.b, op) ||
		level_material_expr_has(e.c, op)
}

// level_material_register_sampler interns a path once so two outputs of one node
// (Texture Variation's RGBA and Normal) share a bindless slot.
@(private)
level_material_register_sampler :: proc(ctx: ^Level_IR_Ctx, path: string) -> u16 {
	for s, i in ctx.samplers^ {
		if s.path == path do return u16(i)
	}
	index := u16(len(ctx.samplers^))
	append(ctx.samplers, shader_graph.Sampler {
		path   = shader_graph.builder_own(ctx.b, path),
		linear = true,
		repeat = true,
	})
	return index
}

// level_material_variation_mode maps the drop-down label to the emitter's mode
// id (0 off, 1 cells, 2 stochastic, 3 domain warp).
@(private)
level_material_variation_mode :: proc(name: string) -> u8 {
	for option, i in LEVEL_MATERIAL_VARIATION_ALGORITHMS {
		if option == name do return u8(i)
	}
	// Older graphs stored the domain-warp option as "Macro".
	if name == "Macro" do return 3
	return 1
}

// level_material_variation_grid maps the drop-down label to the lattice id
// (0 square bilinear, 1 triangular/hex barycentric).
@(private)
level_material_variation_grid :: proc(name: string) -> u8 {
	for option, i in LEVEL_MATERIAL_VARIATION_GRIDS {
		if option == name do return u8(i)
	}
	return 0
}
