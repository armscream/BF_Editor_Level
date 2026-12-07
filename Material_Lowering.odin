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

import CGUI "../../Modules/BF_UI/facade"
import NG "../../Modules/BF_UI/CalcUI/src/GUI/NodeGraph"
import shader_graph "../../Shared/Shader_Graph"

LEVEL_MATERIAL_IR_DEPTH_MAX :: 64

@(private)
Level_IR_Ctx :: struct {
	b:        ^shader_graph.Builder,
	model:    ^NG.Node_Graph,
	samplers: ^[dynamic]shader_graph.Sampler,
	features: shader_graph.Features,
	depth:    int,
	failed:   bool,
}

// level_material_graph_to_ir lowers the graph's output sinks. It prefers the
// terrain sink, falling back to the regular PBR sink. `ok` is false when the
// graph has no output or a node has no IR mapping (the material is still
// returned so the caller can report which part is unsupported).
@(private)
level_material_graph_to_ir :: proc(
	model: ^NG.Node_Graph,
	b: ^shader_graph.Builder,
) -> (mat: ^shader_graph.Material, ok: bool) {
	if model == nil || b == nil do return nil, false
	out := level_material_find_output(model)
	if out == nil do return nil, false

	samplers := make([dynamic]shader_graph.Sampler, 0, 4, b.alloc)
	ctx := Level_IR_Ctx{b = b, model = model, samplers = &samplers}

	mat = new(shader_graph.Material, b.alloc)
	mat.bucket = shader_graph.Bucket {
		domain         = .Terrain,
		material_class = .Opaque,
		cull           = .None,
	}
	mat.surface = shader_graph.Surface {
		base_colour    = level_material_ir_input(&ctx, out, "Base Colour"),
		metallic       = level_material_ir_input(&ctx, out, "Metallic"),
		ao             = level_material_ir_input(&ctx, out, "AO"),
		normal_tangent = level_material_ir_input(&ctx, out, "Normal Tangent"),
		specular       = level_material_ir_input(&ctx, out, "Specular"),
		roughness      = level_material_ir_input(&ctx, out, "Roughness"),
		anisotropy     = level_material_ir_input(&ctx, out, "Anisotropy"),
		pom            = level_material_ir_input(&ctx, out, "POM/SPOM"),
		emissive       = level_material_ir_input(&ctx, out, "Emissive Colour"),
		opacity        = level_material_ir_input(&ctx, out, "Opacity"),
		opacity_mask   = level_material_ir_input(&ctx, out, "Opacity Mask"),
	}
	mat.features = ctx.features
	mat.samplers = samplers[:]
	return mat, !ctx.failed
}

@(private)
level_material_find_output :: proc(model: ^NG.Node_Graph) -> ^NG.Graph_Node {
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
// value when it is unconnected.
@(private)
level_material_ir_input :: proc(
	ctx: ^Level_IR_Ctx,
	node: ^NG.Graph_Node,
	name: string,
) -> ^shader_graph.Expr {
	port := level_graph_port_id(ctx.model, node.id, name, .Input)
	if port.index == 0 do return level_material_ir_default(ctx, node, NG.INVALID_GRAPH_PORT_ID)

	wire_id := NG.Graph_Wire_Into(ctx.model, node.id, port)
	if wire_id.index == 0 do return level_material_ir_default(ctx, node, port)
	wire := NG.Node_Graph_Wire_Of(ctx.model, wire_id)
	if wire == nil do return level_material_ir_default(ctx, node, port)
	return level_material_ir_output(ctx, wire.from_node, wire.from_port)
}

@(private)
level_material_ir_output :: proc(
	ctx: ^Level_IR_Ctx,
	node_id: NG.Graph_Node_ID,
	port_id: NG.Graph_Port_ID,
) -> ^shader_graph.Expr {
	b := ctx.b
	node := NG.Node_Graph_Node_Of(ctx.model, node_id)
	if node == nil do return shader_graph.f32_expr(b, 0)
	port := NG.Node_Graph_Port_Of(ctx.model, node_id, port_id)

	ctx.depth += 1
	defer ctx.depth -= 1
	if ctx.depth > LEVEL_MATERIAL_IR_DEPTH_MAX {
		ctx.failed = true
		return shader_graph.f32_expr(b, 0)
	}

	switch node.type_name {
	case "Constant":
		return shader_graph.f32_expr(b, level_material_config_f32(ctx, node, "value", 0.5))

	case "Colour":
		if value, has := NG.Graph_Get_Config_Value(ctx.model, node.id, "value"); has {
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

	case "Texture Sampler":
		path := level_material_config_string(ctx, node, LEVEL_MATERIAL_TEXTURE_KEY)
		// An unconfigured sampler is a neutral placeholder so a default graph
		// still compiles; only a real texture needs descriptor binding.
		if len(path) == 0 || path == LEVEL_MATERIAL_TEXTURE_NONE {
			return shader_graph.val(b, .Vec4, {0.8, 0.8, 0.8, 1})
		}
		uv := level_material_ir_input(ctx, node, "UV")
		scale := level_material_ir_input(ctx, node, "Scale")
		uv = shader_graph.binary(b, .Mul, uv, scale)
		index := u16(len(ctx.samplers^))
		append(ctx.samplers, shader_graph.Sampler {
			path   = shader_graph.builder_own(b, path),
			linear = true,
			repeat = true,
		})
		return shader_graph.texture_sample(b, index, uv)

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
		// Splat maps are editor-time placement data (which material/object goes
		// where), not a renderer input. Lower to a neutral value so a graph that
		// contains one still compiles without affecting the surface.
		return shader_graph.val(b, .Vec4, {1, 1, 1, 1})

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

	case LEVEL_MATERIAL_GRAPH_OUTPUT, LEVEL_MATERIAL_PBR_OUTPUT:
		// Feeding an output into another node is not meaningful; treat the
		// named port as a pass-through default.
		if port != nil do return level_material_ir_input(ctx, node, port.name)
		return shader_graph.f32_expr(b, 0)

	case:
		ctx.failed = true
		return shader_graph.f32_expr(b, 0)
	}
}

@(private)
level_material_ir_default :: proc(
	ctx: ^Level_IR_Ctx,
	node: ^NG.Graph_Node,
	port_id: NG.Graph_Port_ID,
) -> ^shader_graph.Expr {
	b := ctx.b
	if port_id.index == 0 do return shader_graph.f32_expr(b, 0)
	port := NG.Node_Graph_Port_Of(ctx.model, node.id, port_id)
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
		return shader_graph.vec3_expr(b, value.r, value.g, value.b)
	case:
		return shader_graph.f32_expr(b, 0)
	}
	return shader_graph.f32_expr(b, 0)
}

@(private)
level_material_config_f32 :: proc(
	ctx: ^Level_IR_Ctx,
	node: ^NG.Graph_Node,
	key: string,
	fallback: f32,
) -> f32 {
	if value, has := NG.Graph_Get_Config_Value(ctx.model, node.id, key); has {
		if v, ok := value.(f32); ok do return v
		if v, ok := value.(i32); ok do return f32(v)
	}
	return fallback
}

@(private)
level_material_config_string :: proc(
	ctx: ^Level_IR_Ctx,
	node: ^NG.Graph_Node,
	key: string,
) -> string {
	if value, has := NG.Graph_Get_Config_Value(ctx.model, node.id, key); has {
		if v, ok := value.(string); ok do return v
	}
	return ""
}
