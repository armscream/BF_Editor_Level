// Engine/src/Extensions/BF_Editor_Level/Material_Nodes.odin
//
// The UE-style extension of the material node catalog and its graph -> IR
// lowering. The base catalog and lowering live in Material_Graph.odin and
// Material_Lowering.odin; this file adds the constants, parameters, math,
// coordinate, utility and material-attribute nodes on top of them.
package BF_Editor_Level

import "core:strings"
import CGUI "../../Modules/BF_UI/facade"
import shader_graph "../../Shared/Shader_Graph"

// ---------------------------------------------------------------------------
// Material Attributes

@(private)
level_material_attribute_port :: proc(
	direction: CGUI.Graph_Port_Direction,
	name, type: string,
	default: CGUI.Graph_Value,
	colour: CGUI.Colour = {},
) -> CGUI.Graph_Port_Desc {
	if direction == .Input do return lg_input(name, type, default, colour)
	return lg_output(name, type, colour)
}

// level_material_attribute_descs builds the shared surface attribute pin list in
// the order the PBR output uses, so Make/Break and the output agree.
@(private)
level_material_attribute_descs :: proc(
	direction: CGUI.Graph_Port_Direction,
	allocator := context.temp_allocator,
) -> []CGUI.Graph_Port_Desc {
	descs := make([dynamic]CGUI.Graph_Port_Desc, 0, 16, allocator)
	append(&descs, level_material_attribute_port(direction, "Base Colour", LEVEL_MATERIAL_VEC3, CGUI.Graph_Value(CGUI.Vec3{0.8, 0.8, 0.8})))
	append(&descs, level_material_attribute_port(direction, "Metallic", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(0))))
	append(&descs, level_material_attribute_port(direction, "AO", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(1))))
	append(&descs, level_material_attribute_port(direction, "Normal Tangent", LEVEL_MATERIAL_VEC3, CGUI.Graph_Value(CGUI.Vec3{0, 0, 1}), LEVEL_MATERIAL_NORMAL_COLOUR))
	append(&descs, level_material_attribute_port(direction, "Specular", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(0.5)), LEVEL_MATERIAL_SPECULAR_COLOUR))
	append(&descs, level_material_attribute_port(direction, "Roughness", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(0.8)), LEVEL_MATERIAL_ROUGHNESS_COLOUR))
	append(&descs, level_material_attribute_port(direction, "Porosity", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(0))))
	append(&descs, level_material_attribute_port(direction, "Anisotropy", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(0))))
	append(&descs, level_material_attribute_port(direction, "POM/SPOM", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(0))))
	append(&descs, level_material_attribute_port(direction, "Emissive Colour", LEVEL_MATERIAL_VEC3, CGUI.Graph_Value(CGUI.Vec3{})))
	append(&descs, level_material_attribute_port(direction, "Opacity", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(1))))
	append(&descs, level_material_attribute_port(direction, "Opacity Mask", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(1))))
	append(&descs, level_material_attribute_port(direction, "Temperature", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(0.34))))
	append(&descs, level_material_attribute_port(direction, "Subsurface Colour", LEVEL_MATERIAL_VEC3, CGUI.Graph_Value(CGUI.Vec3{})))
	return descs[:]
}

// ---------------------------------------------------------------------------
// Catalog

@(private)
level_material_register_extended_catalog :: proc(model: ^CGUI.Node_Graph) {
	if model == nil do return

	// Constants and parameters.
	CGUI.Graph_Register_Type(model, lg_type("Constant2Vector", "Constants", "A constant two-channel vector",
		nil,
		[]CGUI.Graph_Port_Desc{
			lg_output("RG", LEVEL_MATERIAL_VEC2),
			lg_output("R", LEVEL_MATERIAL_FLOAT, LEVEL_MATERIAL_CHANNEL_COLOURS[0]),
			lg_output("G", LEVEL_MATERIAL_FLOAT, LEVEL_MATERIAL_CHANNEL_COLOURS[1]),
		},
		[]CGUI.Graph_Config_Entry{{key = "value", value = CGUI.Graph_Value(CGUI.RGBA(1, 1, 1, 1))}},
	))
	CGUI.Graph_Register_Type(model, lg_type("Constant3Vector", "Constants", "A constant three-channel vector",
		nil,
		[]CGUI.Graph_Port_Desc{
			lg_output("RGB", LEVEL_MATERIAL_VEC3),
			lg_output("R", LEVEL_MATERIAL_FLOAT, LEVEL_MATERIAL_CHANNEL_COLOURS[0]),
			lg_output("G", LEVEL_MATERIAL_FLOAT, LEVEL_MATERIAL_CHANNEL_COLOURS[1]),
			lg_output("B", LEVEL_MATERIAL_FLOAT, LEVEL_MATERIAL_CHANNEL_COLOURS[2]),
		},
		[]CGUI.Graph_Config_Entry{{key = "value", value = CGUI.Graph_Value(CGUI.RGBA(1, 1, 1, 1))}},
	))
	CGUI.Graph_Register_Type(model, lg_type("Constant4Vector", "Constants", "A constant four-channel vector",
		nil,
		[]CGUI.Graph_Port_Desc{
			lg_output("RGBA", LEVEL_MATERIAL_VEC4),
			lg_output("R", LEVEL_MATERIAL_FLOAT, LEVEL_MATERIAL_CHANNEL_COLOURS[0]),
			lg_output("G", LEVEL_MATERIAL_FLOAT, LEVEL_MATERIAL_CHANNEL_COLOURS[1]),
			lg_output("B", LEVEL_MATERIAL_FLOAT, LEVEL_MATERIAL_CHANNEL_COLOURS[2]),
			lg_output("A", LEVEL_MATERIAL_FLOAT, LEVEL_MATERIAL_CHANNEL_COLOURS[3]),
		},
		[]CGUI.Graph_Config_Entry{{key = "value", value = CGUI.Graph_Value(CGUI.RGBA(1, 1, 1, 1))}},
	))
	CGUI.Graph_Register_Type(model, lg_type("Time", "Constants", "Seconds since startup",
		nil,
		[]CGUI.Graph_Port_Desc{lg_output("R", LEVEL_MATERIAL_FLOAT)},
	))
	CGUI.Graph_Register_Type(model, lg_type("World Wind", "Constants", "Map macro wind vector at this world position (m/s)",
		nil,
		[]CGUI.Graph_Port_Desc{
			lg_output("XYZ", LEVEL_MATERIAL_VEC3),
			lg_output("X", LEVEL_MATERIAL_FLOAT, LEVEL_MATERIAL_CHANNEL_COLOURS[0]),
			lg_output("Y", LEVEL_MATERIAL_FLOAT, LEVEL_MATERIAL_CHANNEL_COLOURS[1]),
			lg_output("Z", LEVEL_MATERIAL_FLOAT, LEVEL_MATERIAL_CHANNEL_COLOURS[2]),
		},
	))
	CGUI.Graph_Register_Type(model, lg_type("Two Sided Sign", "Constants", "+1 on front faces, -1 on back faces",
		nil,
		[]CGUI.Graph_Port_Desc{lg_output("R", LEVEL_MATERIAL_FLOAT)},
	))
	CGUI.Graph_Register_Type(model, lg_type("Scalar Parameter", "Parameters", "A named scalar parameter (baked on apply)",
		nil,
		[]CGUI.Graph_Port_Desc{lg_output("R", LEVEL_MATERIAL_FLOAT)},
		[]CGUI.Graph_Config_Entry{
			{key = "Name", value = CGUI.Graph_Value("Param")},
			{key = "Value", value = CGUI.Graph_Value(f32(0.5))},
		},
	))
	CGUI.Graph_Register_Type(model, lg_type("Vector Parameter", "Parameters", "A named vector parameter (baked on apply)",
		nil,
		[]CGUI.Graph_Port_Desc{
			lg_output("RGBA", LEVEL_MATERIAL_VEC4),
			lg_output("R", LEVEL_MATERIAL_FLOAT, LEVEL_MATERIAL_CHANNEL_COLOURS[0]),
			lg_output("G", LEVEL_MATERIAL_FLOAT, LEVEL_MATERIAL_CHANNEL_COLOURS[1]),
			lg_output("B", LEVEL_MATERIAL_FLOAT, LEVEL_MATERIAL_CHANNEL_COLOURS[2]),
			lg_output("A", LEVEL_MATERIAL_FLOAT, LEVEL_MATERIAL_CHANNEL_COLOURS[3]),
		},
		[]CGUI.Graph_Config_Entry{
			{key = "Name", value = CGUI.Graph_Value("Param")},
			{key = "Value", value = CGUI.Graph_Value(CGUI.RGBA(1, 1, 1, 1))},
		},
	))
	CGUI.Graph_Register_Type(model, lg_type("Static Bool", "Parameters", "A compile-time boolean (0 or 1)",
		nil,
		[]CGUI.Graph_Port_Desc{lg_output("Value", LEVEL_MATERIAL_FLOAT)},
		[]CGUI.Graph_Config_Entry{{key = "Value", value = CGUI.Graph_Value(true)}},
	))
	CGUI.Graph_Register_Type(model, lg_type("Static Bool Parameter", "Parameters", "A named compile-time boolean (0 or 1)",
		nil,
		[]CGUI.Graph_Port_Desc{lg_output("Value", LEVEL_MATERIAL_FLOAT)},
		[]CGUI.Graph_Config_Entry{
			{key = "Name", value = CGUI.Graph_Value("Bool")},
			{key = "Value", value = CGUI.Graph_Value(true)},
		},
	))
	static_switch_outputs := []CGUI.Graph_Port_Desc{lg_output("Out", "")}
	static_switch_inputs := []CGUI.Graph_Port_Desc{
		lg_input("A", "", CGUI.Graph_Value(f32(0))),
		lg_input("B", "", CGUI.Graph_Value(f32(0))),
	}
	CGUI.Graph_Register_Type(model, lg_type("Static Switch", "Parameters", "Selects A or B at compile time",
		static_switch_inputs,
		static_switch_outputs,
		[]CGUI.Graph_Config_Entry{{key = "Value", value = CGUI.Graph_Value(true)}},
	))
	CGUI.Graph_Register_Type(model, lg_type("Static Switch Parameter", "Parameters", "A named compile-time switch",
		static_switch_inputs,
		static_switch_outputs,
		[]CGUI.Graph_Config_Entry{
			{key = "Name", value = CGUI.Graph_Value("Switch")},
			{key = "Value", value = CGUI.Graph_Value(true)},
		},
	))
	for switch_name in ([?]string{"Feature Level Switch", "Quality Switch", "Previous Frame Switch", "Lightmass Replace"}) {
		CGUI.Graph_Register_Type(model, lg_type(switch_name, "Utility", "Selects A or B for the active compile-time profile",
			static_switch_inputs,
			static_switch_outputs,
			[]CGUI.Graph_Config_Entry{{key = "Value", value = CGUI.Graph_Value(true)}},
		))
	}

	// Math.
	CGUI.Graph_Register_Type(model, lg_type("Sine", "Math", "sin(A)",
		[]CGUI.Graph_Port_Desc{lg_input("A", "", CGUI.Graph_Value(f32(0)))},
		[]CGUI.Graph_Port_Desc{lg_output("Result", "")},
	))
	CGUI.Graph_Register_Type(model, lg_type("Cosine", "Math", "cos(A)",
		[]CGUI.Graph_Port_Desc{lg_input("A", "", CGUI.Graph_Value(f32(0)))},
		[]CGUI.Graph_Port_Desc{lg_output("Result", "")},
	))
	CGUI.Graph_Register_Type(model, lg_type("Square Root", "Math", "sqrt(A)",
		[]CGUI.Graph_Port_Desc{lg_input("A", "", CGUI.Graph_Value(f32(0)))},
		[]CGUI.Graph_Port_Desc{lg_output("Result", "")},
	))
	CGUI.Graph_Register_Type(model, lg_type("Ceil", "Math", "Round up to the nearest integer",
		[]CGUI.Graph_Port_Desc{lg_input("A", "", CGUI.Graph_Value(f32(0)))},
		[]CGUI.Graph_Port_Desc{lg_output("Result", "")},
	))
	CGUI.Graph_Register_Type(model, lg_type("Floor", "Math", "Round down to the nearest integer",
		[]CGUI.Graph_Port_Desc{lg_input("A", "", CGUI.Graph_Value(f32(0)))},
		[]CGUI.Graph_Port_Desc{lg_output("Result", "")},
	))
	CGUI.Graph_Register_Type(model, lg_type("Fmod", "Math", "Floating-point remainder of A / B",
		[]CGUI.Graph_Port_Desc{
			lg_input("A", "", CGUI.Graph_Value(f32(0))),
			lg_input("B", "", CGUI.Graph_Value(f32(1))),
		},
		[]CGUI.Graph_Port_Desc{lg_output("Result", "")},
	))
	CGUI.Graph_Register_Type(model, lg_type("If", "Math", "Returns A when Condition >= 0.5, otherwise B",
		[]CGUI.Graph_Port_Desc{
			lg_input("Condition", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(0))),
			lg_input("A", "", CGUI.Graph_Value(f32(1))),
			lg_input("B", "", CGUI.Graph_Value(f32(0))),
		},
		[]CGUI.Graph_Port_Desc{lg_output("Out", "")},
	))
	CGUI.Graph_Register_Type(model, lg_type("Append Vector", "Math", "Concatenates the channels of A and B",
		[]CGUI.Graph_Port_Desc{
			lg_input("A", "", CGUI.Graph_Value(f32(0))),
			lg_input("B", "", CGUI.Graph_Value(f32(0))),
		},
		[]CGUI.Graph_Port_Desc{lg_output("Out", "")},
	))
	component_mask_outputs := []CGUI.Graph_Port_Desc{
		lg_output("Out", ""),
		lg_output("R", LEVEL_MATERIAL_FLOAT, LEVEL_MATERIAL_CHANNEL_COLOURS[0]),
		lg_output("G", LEVEL_MATERIAL_FLOAT, LEVEL_MATERIAL_CHANNEL_COLOURS[1]),
		lg_output("B", LEVEL_MATERIAL_FLOAT, LEVEL_MATERIAL_CHANNEL_COLOURS[2]),
		lg_output("A", LEVEL_MATERIAL_FLOAT, LEVEL_MATERIAL_CHANNEL_COLOURS[3]),
	}
	component_mask_config := []CGUI.Graph_Config_Entry{
		{key = "R", value = CGUI.Graph_Value(true)},
		{key = "G", value = CGUI.Graph_Value(true)},
		{key = "B", value = CGUI.Graph_Value(true)},
		{key = "A", value = CGUI.Graph_Value(true)},
	}
	CGUI.Graph_Register_Type(model, lg_type("Component Mask", "Math", "Selects channels R/G/B/A of the input",
		[]CGUI.Graph_Port_Desc{lg_input("Input", "", CGUI.Graph_Value(CGUI.RGBA(1, 1, 1, 1)))},
		component_mask_outputs,
		component_mask_config,
	))
	CGUI.Graph_Register_Type(model, lg_type("Static Component Mask Parameter", "Parameters", "A named compile-time channel mask",
		[]CGUI.Graph_Port_Desc{lg_input("Input", "", CGUI.Graph_Value(CGUI.RGBA(1, 1, 1, 1)))},
		component_mask_outputs,
		[]CGUI.Graph_Config_Entry{
			{key = "Name", value = CGUI.Graph_Value("Mask")},
			{key = "R", value = CGUI.Graph_Value(true)},
			{key = "G", value = CGUI.Graph_Value(true)},
			{key = "B", value = CGUI.Graph_Value(true)},
			{key = "A", value = CGUI.Graph_Value(true)},
		},
	))
	CGUI.Graph_Register_Type(model, lg_type("Dot Product", "Math", "Dot product of A and B",
		[]CGUI.Graph_Port_Desc{
			lg_input("A", "", CGUI.Graph_Value(CGUI.Vec3{1, 0, 0})),
			lg_input("B", "", CGUI.Graph_Value(CGUI.Vec3{1, 0, 0})),
		},
		[]CGUI.Graph_Port_Desc{lg_output("Out", LEVEL_MATERIAL_FLOAT)},
	))
	CGUI.Graph_Register_Type(model, lg_type("Cross Product", "Math", "Cross product of A and B",
		[]CGUI.Graph_Port_Desc{
			lg_input("A", LEVEL_MATERIAL_VEC3, CGUI.Graph_Value(CGUI.Vec3{1, 0, 0})),
			lg_input("B", LEVEL_MATERIAL_VEC3, CGUI.Graph_Value(CGUI.Vec3{0, 1, 0})),
		},
		[]CGUI.Graph_Port_Desc{lg_output("Out", LEVEL_MATERIAL_VEC3)},
	))
	CGUI.Graph_Register_Type(model, lg_type("Normalize", "Math", "Normalizes a vector",
		[]CGUI.Graph_Port_Desc{lg_input("A", "", CGUI.Graph_Value(CGUI.Vec3{1, 0, 0}))},
		[]CGUI.Graph_Port_Desc{lg_output("Out", "")},
	))
	CGUI.Graph_Register_Type(model, lg_type("Linear Interpolate", "Math", "Blends A and B by Alpha",
		[]CGUI.Graph_Port_Desc{
			lg_input("A", "", CGUI.Graph_Value(f32(0))),
			lg_input("B", "", CGUI.Graph_Value(f32(1))),
			lg_input("Alpha", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(0.5))),
		},
		[]CGUI.Graph_Port_Desc{lg_output("Out", "")},
	))

	// Coordinates.
	CGUI.Graph_Register_Type(model, lg_type("Panner", "Coordinates", "Scrolls UV by Speed * Time",
		[]CGUI.Graph_Port_Desc{
			lg_input("UV", LEVEL_MATERIAL_VEC2, CGUI.Graph_Value(CGUI.Vec2{0, 0})),
			lg_input("Speed", LEVEL_MATERIAL_VEC2, CGUI.Graph_Value(CGUI.Vec2{0.1, 0.1})),
		},
		[]CGUI.Graph_Port_Desc{lg_output("Out", LEVEL_MATERIAL_VEC2)},
	))
	CGUI.Graph_Register_Type(model, lg_type("Rotator", "Coordinates", "Rotates UV around the center by Speed * Time",
		[]CGUI.Graph_Port_Desc{
			lg_input("UV", LEVEL_MATERIAL_VEC2, CGUI.Graph_Value(CGUI.Vec2{0, 0})),
			lg_input("Speed", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(0.1))),
		},
		[]CGUI.Graph_Port_Desc{lg_output("Out", LEVEL_MATERIAL_VEC2)},
		[]CGUI.Graph_Config_Entry{
			{key = "Center X", value = CGUI.Graph_Value(f32(0.5))},
			{key = "Center Y", value = CGUI.Graph_Value(f32(0.5))},
		},
	))
	CGUI.Graph_Register_Type(model, lg_type("Camera Position WS", "Coordinates", "World-space camera position",
		nil,
		[]CGUI.Graph_Port_Desc{lg_output("Out", LEVEL_MATERIAL_VEC3)},
	))
	CGUI.Graph_Register_Type(model, lg_type("Camera Vector WS", "Coordinates", "World-space vector from pixel to camera",
		nil,
		[]CGUI.Graph_Port_Desc{lg_output("Out", LEVEL_MATERIAL_VEC3)},
	))
	CGUI.Graph_Register_Type(model, lg_type("Pixel Normal WS", "Coordinates", "World-space shading normal",
		nil,
		[]CGUI.Graph_Port_Desc{lg_output("Out", LEVEL_MATERIAL_VEC3)},
	))
	CGUI.Graph_Register_Type(model, lg_type("Vertex Normal WS", "Coordinates", "World-space vertex normal",
		nil,
		[]CGUI.Graph_Port_Desc{lg_output("Out", LEVEL_MATERIAL_VEC3)},
	))

	// Texture objects and parameters.
	tex_object := lg_type("Texture Object", "Texture", "An unsampled texture reference for a Texture Sampler",
		nil,
		[]CGUI.Graph_Port_Desc{lg_output("Texture", LEVEL_MATERIAL_TEXTURE2D)},
		[]CGUI.Graph_Config_Entry{
			{key = LEVEL_MATERIAL_TEXTURE_KEY, value = CGUI.Graph_Value(LEVEL_MATERIAL_TEXTURE_NONE), hidden_in_body = true},
		},
	)
	tex_object.preview = level_material_texture_preview
	tex_object.preview_size = CGUI.Vec2{LEVEL_MATERIAL_PREVIEW_HEIGHT, LEVEL_MATERIAL_PREVIEW_HEIGHT}
	CGUI.Graph_Register_Type(model, tex_object)

	tex_object_param := lg_type("Texture Object Parameter", "Parameters", "A named unsampled texture reference",
		nil,
		[]CGUI.Graph_Port_Desc{lg_output("Texture", LEVEL_MATERIAL_TEXTURE2D)},
		[]CGUI.Graph_Config_Entry{
			{key = "Name", value = CGUI.Graph_Value("Texture")},
			{key = LEVEL_MATERIAL_TEXTURE_KEY, value = CGUI.Graph_Value(LEVEL_MATERIAL_TEXTURE_NONE), hidden_in_body = true},
		},
	)
	tex_object_param.preview = level_material_texture_preview
	tex_object_param.preview_size = CGUI.Vec2{LEVEL_MATERIAL_PREVIEW_HEIGHT, LEVEL_MATERIAL_PREVIEW_HEIGHT}
	CGUI.Graph_Register_Type(model, tex_object_param)

	tex_param := lg_type("Texture Sample Parameter 2D", "Parameters", "Samples a named texture parameter (baked on apply)",
		[]CGUI.Graph_Port_Desc{
			lg_input("Tex", LEVEL_MATERIAL_TEXTURE2D, CGUI.Graph_Value("")),
			lg_input("UV", LEVEL_MATERIAL_VEC2, CGUI.Graph_Value(CGUI.Vec2{})),
			lg_input("Scale", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(1))),
		},
		[]CGUI.Graph_Port_Desc{
			lg_output("RGBA", LEVEL_MATERIAL_VEC4),
			lg_output("RGB", LEVEL_MATERIAL_VEC3),
			lg_output("A", LEVEL_MATERIAL_FLOAT, LEVEL_MATERIAL_CHANNEL_COLOURS[3]),
		},
		[]CGUI.Graph_Config_Entry{
			{key = "Name", value = CGUI.Graph_Value("Texture")},
			{key = LEVEL_MATERIAL_TEXTURE_KEY, value = CGUI.Graph_Value(LEVEL_MATERIAL_TEXTURE_NONE), hidden_in_body = true},
			{key = "virtual", value = CGUI.Graph_Value(false)},
		},
	)
	tex_param.preview = level_material_texture_preview
	tex_param.preview_size = CGUI.Vec2{LEVEL_MATERIAL_PREVIEW_HEIGHT, LEVEL_MATERIAL_PREVIEW_HEIGHT}
	CGUI.Graph_Register_Type(model, tex_param)

	// Utility.
	CGUI.Graph_Register_Type(model, lg_type("Fresnel", "Utility", "Schlick-style Fresnel term from the view angle",
		[]CGUI.Graph_Port_Desc{
			lg_input("Exponent", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(5))),
			lg_input("Ior", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(1.5))),
		},
		[]CGUI.Graph_Port_Desc{lg_output("Out", LEVEL_MATERIAL_FLOAT)},
	))
	CGUI.Graph_Register_Type(model, lg_type("Distance", "Utility", "Distance between A and B",
		[]CGUI.Graph_Port_Desc{
			lg_input("A", LEVEL_MATERIAL_VEC3, CGUI.Graph_Value(CGUI.Vec3{0, 0, 0})),
			lg_input("B", LEVEL_MATERIAL_VEC3, CGUI.Graph_Value(CGUI.Vec3{0, 0, 1})),
		},
		[]CGUI.Graph_Port_Desc{lg_output("Out", LEVEL_MATERIAL_FLOAT)},
	))
	CGUI.Graph_Register_Type(model, lg_type("DDX", "Utility", "Screen-space derivative along X",
		[]CGUI.Graph_Port_Desc{lg_input("A", "", CGUI.Graph_Value(f32(0)))},
		[]CGUI.Graph_Port_Desc{lg_output("Out", "")},
	))
	CGUI.Graph_Register_Type(model, lg_type("DDY", "Utility", "Screen-space derivative along Y",
		[]CGUI.Graph_Port_Desc{lg_input("A", "", CGUI.Graph_Value(f32(0)))},
		[]CGUI.Graph_Port_Desc{lg_output("Out", "")},
	))
	CGUI.Graph_Register_Type(model, lg_type("Bump Offset", "Utility", "Offsets the UV by a height and the view angle",
		[]CGUI.Graph_Port_Desc{
			lg_input("Height", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(1))),
			lg_input("UV", LEVEL_MATERIAL_VEC2, CGUI.Graph_Value(CGUI.Vec2{0, 0})),
		},
		[]CGUI.Graph_Port_Desc{lg_output("Out", LEVEL_MATERIAL_VEC2)},
		[]CGUI.Graph_Config_Entry{
			{key = "Height Ratio", value = CGUI.Graph_Value(f32(0.05))},
			{key = "Reference Plane", value = CGUI.Graph_Value(f32(0.5))},
		},
	))
	CGUI.Graph_Register_Type(model, lg_type("Vector Noise", "Utility", "Three-channel fractal value noise",
		[]CGUI.Graph_Port_Desc{
			lg_input("Input", LEVEL_MATERIAL_VEC2, CGUI.Graph_Value(CGUI.Vec2{})),
		},
		[]CGUI.Graph_Port_Desc{lg_output("Out", LEVEL_MATERIAL_VEC3)},
		[]CGUI.Graph_Config_Entry{
			{key = "frequency", value = CGUI.Graph_Value(f32(0.05))},
			{key = "octaves", value = CGUI.Graph_Value(i32(1))},
			{key = "seed", value = CGUI.Graph_Value(f32(0))},
		},
	))
	CGUI.Graph_Register_Type(model, lg_type("Black Body", "Utility", "Black-body emission colour from a temperature in Kelvin",
		[]CGUI.Graph_Port_Desc{
			lg_input("Temperature", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(6500))),
		},
		[]CGUI.Graph_Port_Desc{lg_output("Out", LEVEL_MATERIAL_VEC3)},
	))
	CGUI.Graph_Register_Type(model, lg_type("Desaturation", "Utility", "Blends a colour toward its luminance",
		[]CGUI.Graph_Port_Desc{
			lg_input("Input", LEVEL_MATERIAL_VEC3, CGUI.Graph_Value(CGUI.Vec3{0.5, 0.5, 0.5})),
			lg_input("Amount", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(0.5))),
		},
		[]CGUI.Graph_Port_Desc{lg_output("Out", LEVEL_MATERIAL_VEC3)},
	))
	CGUI.Graph_Register_Type(model, lg_type("Constant Bias Scale", "Utility", "(Input + Bias) * Scale",
		[]CGUI.Graph_Port_Desc{
			lg_input("Input", "", CGUI.Graph_Value(f32(0))),
			lg_input("Bias", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(0))),
			lg_input("Scale", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(1))),
		},
		[]CGUI.Graph_Port_Desc{lg_output("Out", "")},
	))
	CGUI.Graph_Register_Type(model, lg_type("Sphere Mask", "Utility", "Soft spherical mask between two points",
		[]CGUI.Graph_Port_Desc{
			lg_input("A", LEVEL_MATERIAL_VEC3, CGUI.Graph_Value(CGUI.Vec3{0, 0, 0})),
			lg_input("B", LEVEL_MATERIAL_VEC3, CGUI.Graph_Value(CGUI.Vec3{0, 0, 0})),
			lg_input("Radius", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(1))),
			lg_input("Hardness", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(0))),
		},
		[]CGUI.Graph_Port_Desc{lg_output("Out", LEVEL_MATERIAL_FLOAT)},
	))
	CGUI.Graph_Register_Type(model, lg_type("Derive Normal Z", "Utility", "Reconstructs a unit tangent normal from a two-channel normal map's R and G (0..1)",
		[]CGUI.Graph_Port_Desc{
			lg_input("R", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(0.5)), LEVEL_MATERIAL_CHANNEL_COLOURS[0]),
			lg_input("G", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(0.5)), LEVEL_MATERIAL_CHANNEL_COLOURS[1]),
		},
		[]CGUI.Graph_Port_Desc{
			lg_output("Normal", LEVEL_MATERIAL_VEC3, LEVEL_MATERIAL_NORMAL_COLOUR),
		},
	))
	CGUI.Graph_Register_Type(model, lg_type("Separate AO & Specular", "Utility", "Splits a packed AO/Specular channel around 0.5 using Contrast",
		[]CGUI.Graph_Port_Desc{
			lg_input("Value", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(0.5))),
		},
		[]CGUI.Graph_Port_Desc{
			lg_output("AO", LEVEL_MATERIAL_FLOAT, LEVEL_MATERIAL_ROUGHNESS_COLOUR),
			lg_output("Specular", LEVEL_MATERIAL_FLOAT, LEVEL_MATERIAL_SPECULAR_COLOUR),
		},
		[]CGUI.Graph_Config_Entry{
			{key = "Contrast", value = CGUI.Graph_Value(f32(1))},
		},
	))
	CGUI.Graph_Register_Type(model, lg_type("Derive Porosity", "Utility", "Derives porosity from metallic (1 - Metallic)",
		[]CGUI.Graph_Port_Desc{
			lg_input("Metallic", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(0))),
		},
		[]CGUI.Graph_Port_Desc{
			lg_output("Porosity", LEVEL_MATERIAL_FLOAT),
		},
	))
	CGUI.Graph_Register_Type(model, lg_type("Rotate About Axis", "Utility", "Rodrigues rotation of a vector about an axis",
		[]CGUI.Graph_Port_Desc{
			lg_input("Input", LEVEL_MATERIAL_VEC3, CGUI.Graph_Value(CGUI.Vec3{1, 0, 0})),
			lg_input("Angle", LEVEL_MATERIAL_FLOAT, CGUI.Graph_Value(f32(0))),
			lg_input("Axis", LEVEL_MATERIAL_VEC3, CGUI.Graph_Value(CGUI.Vec3{0, 1, 0})),
		},
		[]CGUI.Graph_Port_Desc{lg_output("Out", LEVEL_MATERIAL_VEC3)},
	))
	CGUI.Graph_Register_Type(model, lg_type("Custom", "Custom", "A verbatim GLSL expression",
		nil,
		[]CGUI.Graph_Port_Desc{lg_output("Out", "")},
		[]CGUI.Graph_Config_Entry{
			{key = "Code", value = CGUI.Graph_Value("0.0")},
			{
				key = "Output Type",
				value = CGUI.Graph_Value("float"),
				options = []string{"float", "vec2", "vec3", "vec4"},
			},
		},
	))

	// Material attributes bundle.
	CGUI.Graph_Register_Type(model, lg_type("Make Material Attributes", "Material Attributes", "Bundles the surface attributes into one pin",
		level_material_attribute_descs(.Input),
		[]CGUI.Graph_Port_Desc{lg_output("Material Attributes", LEVEL_MATERIAL_MATERIALATTRS)},
	))
	CGUI.Graph_Register_Type(model, lg_type("Break Material Attributes", "Material Attributes", "Unpacks a Material Attributes pin into its channels",
		[]CGUI.Graph_Port_Desc{lg_input("Material Attributes", LEVEL_MATERIAL_MATERIALATTRS, CGUI.Graph_Value(""))},
		level_material_attribute_descs(.Output),
	))
}

// ---------------------------------------------------------------------------
// Lowering

@(private = "file")
lm_colour_config :: proc(ctx: ^Level_IR_Ctx, node: ^CGUI.Graph_Node, key: string) -> CGUI.Colour {
	if value, has := CGUI.Graph_Get_Config_Value(ctx.model, node.id, key); has {
		#partial switch c in value {
		case CGUI.Colour: return c
		case CGUI.Vec3:   return CGUI.Colour{c.x, c.y, c.z, 1}
		case CGUI.Vec2:   return CGUI.Colour{c.x, c.y, 0, 1}
		case f32:         return CGUI.Colour{c, c, c, 1}
		}
	}
	return CGUI.Colour{1, 1, 1, 1}
}

@(private = "file")
lm_constant_vector :: proc(
	ctx: ^Level_IR_Ctx,
	node: ^CGUI.Graph_Node,
	port: ^CGUI.Graph_Port,
	count: int,
	key: string,
) -> ^shader_graph.Expr {
	b := ctx.b
	c := lm_colour_config(ctx, node, key)
	if port != nil {
		switch port.name {
		case "R": return shader_graph.f32_expr(b, c.r)
		case "G": return shader_graph.f32_expr(b, c.g)
		case "B": return shader_graph.f32_expr(b, c.b)
		case "A": return shader_graph.f32_expr(b, c.a)
		}
	}
	switch count {
	case 2: return shader_graph.val(b, .Vec2, {c.r, c.g, 0, 0})
	case 3: return shader_graph.vec3_expr(b, c.r, c.g, c.b)
	case 4: return shader_graph.val(b, .Vec4, {c.r, c.g, c.b, c.a})
	}
	return shader_graph.f32_expr(b, c.r)
}

@(private = "file")
lm_zero_expr :: proc(ctx: ^Level_IR_Ctx, type: string) -> ^shader_graph.Expr {
	b := ctx.b
	switch type {
	case LEVEL_MATERIAL_VEC2: return shader_graph.val(b, .Vec2, {0, 0, 0, 0})
	case LEVEL_MATERIAL_VEC3: return shader_graph.vec3_expr(b, 0, 0, 0)
	case LEVEL_MATERIAL_VEC4: return shader_graph.val(b, .Vec4, {0, 0, 0, 0})
	}
	return shader_graph.f32_expr(b, 0)
}

@(private = "file")
lm_material_attributes :: proc(
	ctx: ^Level_IR_Ctx,
	node: ^CGUI.Graph_Node,
	port: ^CGUI.Graph_Port,
) -> (^shader_graph.Expr, bool) {
	b := ctx.b
	switch node.type_name {
	case "Make Material Attributes":
		// The bundle has no scalar representation; a tree referencing every input
		// keeps the value observable (preview/test) while the output sink and a
		// Break node read the pins directly.
		names := [?]string{
			"Base Colour", "Metallic", "AO", "Normal Tangent", "Specular", "Roughness",
			"Porosity", "Anisotropy", "POM/SPOM", "Emissive Colour", "Opacity", "Opacity Mask",
			"Temperature", "Subsurface Colour",
		}
		acc := level_material_ir_input(ctx, node, names[0])
		for name in names[1:] {
			next := level_material_ir_input(ctx, node, name)
			acc = shader_graph.if_expr(b, shader_graph.f32_expr(b, 0), acc, next)
		}
		return acc, true

	case "Break Material Attributes":
		in_port := level_graph_port_id(ctx.model, node.id, "Material Attributes", .Input)
		if in_port.index != 0 {
			wire_id := CGUI.Graph_Wire_Into(ctx.model, node.id, in_port)
			if wire_id.index != 0 {
				wire := CGUI.Node_Graph_Wire_Of(ctx.model, wire_id)
				if wire != nil {
					src := CGUI.Node_Graph_Node_Of(ctx.model, wire.from_node)
					if src != nil && src.type_name == "Make Material Attributes" && port != nil {
						return level_material_ir_input(ctx, src, port.name), true
					}
				}
			}
		}
		if port != nil do return lm_zero_expr(ctx, port.type), true
		return shader_graph.f32_expr(b, 0), true
	}
	return nil, false
}

// level_material_ir_extended handles the nodes registered in
// level_material_register_extended_catalog. The returned flag tells the caller
// whether the node was recognised.
@(private)
level_material_ir_extended :: proc(
	ctx: ^Level_IR_Ctx,
	node: ^CGUI.Graph_Node,
	port: ^CGUI.Graph_Port,
) -> (^shader_graph.Expr, bool) {
	b := ctx.b
	if expr, ok := lm_material_attributes(ctx, node, port); ok {
		return expr, true
	}
	switch node.type_name {
	case "Constant2Vector", "Constant3Vector", "Constant4Vector":
		count := 2
		if node.type_name == "Constant3Vector" do count = 3
		if node.type_name == "Constant4Vector" do count = 4
		return lm_constant_vector(ctx, node, port, count, "value"), true

	case "Time":
		return shader_graph.input(b, .Time), true

	case "World Wind":
		wind := shader_graph.input(b, .Wind)
		if port != nil {
			switch port.name {
			case "X": return shader_graph.split(b, wind, 0), true
			case "Y": return shader_graph.split(b, wind, 1), true
			case "Z": return shader_graph.split(b, wind, 2), true
			}
		}
		return wind, true

	case "Two Sided Sign":
		return shader_graph.input(b, .Two_Sided_Sign), true

	case "Scalar Parameter":
		return shader_graph.f32_expr(b, level_material_config_f32(ctx, node, "Value", 0.5)), true

	case "Vector Parameter":
		return lm_constant_vector(ctx, node, port, 4, "Value"), true

	case "Static Bool", "Static Bool Parameter":
		value := level_material_config_bool(ctx, node, "Value", true)
		return shader_graph.f32_expr(b, value ? 1 : 0), true

	case "Static Switch", "Static Switch Parameter", "Feature Level Switch", "Quality Switch",
	     "Previous Frame Switch", "Lightmass Replace":
		use_a := level_material_config_bool(ctx, node, "Value", true)
		return shader_graph.if_expr(
			b,
			shader_graph.f32_expr(b, use_a ? 1 : 0),
			level_material_ir_input(ctx, node, "A"),
			level_material_ir_input(ctx, node, "B"),
		), true

	case "Sine":
		return shader_graph.unary(b, .Sin, level_material_ir_input(ctx, node, "A")), true
	case "Cosine":
		return shader_graph.unary(b, .Cos, level_material_ir_input(ctx, node, "A")), true
	case "Square Root":
		return shader_graph.unary(b, .Sqrt, level_material_ir_input(ctx, node, "A")), true
	case "Ceil":
		return shader_graph.unary(b, .Ceil, level_material_ir_input(ctx, node, "A")), true
	case "Floor":
		return shader_graph.unary(b, .Floor, level_material_ir_input(ctx, node, "A")), true
	case "Fmod":
		return shader_graph.binary(
			b, .Mod,
			level_material_ir_input(ctx, node, "A"),
			level_material_ir_input(ctx, node, "B"),
		), true

	case "If":
		return shader_graph.if_expr(
			b,
			level_material_ir_input(ctx, node, "Condition"),
			level_material_ir_input(ctx, node, "A"),
			level_material_ir_input(ctx, node, "B"),
		), true

	case "Append Vector":
		return shader_graph.append_expr(
			b,
			level_material_ir_input(ctx, node, "A"),
			level_material_ir_input(ctx, node, "B"),
		), true

	case "Component Mask", "Static Component Mask Parameter":
		return lm_component_mask(ctx, node, port), true

	case "Dot Product":
		return shader_graph.binary(
			b, .Dot,
			level_material_ir_input(ctx, node, "A"),
			level_material_ir_input(ctx, node, "B"),
		), true

	case "Cross Product":
		return shader_graph.binary(
			b, .Cross,
			level_material_ir_input(ctx, node, "A"),
			level_material_ir_input(ctx, node, "B"),
		), true

	case "Normalize":
		return shader_graph.unary(b, .Normalize, level_material_ir_input(ctx, node, "A")), true

	case "Linear Interpolate":
		return shader_graph.ternary(
			b, .Lerp,
			level_material_ir_input(ctx, node, "A"),
			level_material_ir_input(ctx, node, "B"),
			level_material_ir_input(ctx, node, "Alpha"),
		), true

	case "Panner":
		uv: ^shader_graph.Expr
		if level_material_port_connected(ctx, node, "UV") {
			uv = level_material_ir_input(ctx, node, "UV")
		} else {
			uv = shader_graph.input(b, .UV)
		}
		speed := level_material_ir_input(ctx, node, "Speed")
		offset := shader_graph.binary(b, .Mul, speed, shader_graph.input(b, .Time))
		return shader_graph.binary(b, .Add, uv, offset), true

	case "Rotator":
		uv: ^shader_graph.Expr
		if level_material_port_connected(ctx, node, "UV") {
			uv = level_material_ir_input(ctx, node, "UV")
		} else {
			uv = shader_graph.input(b, .UV)
		}
		speed := level_material_ir_input(ctx, node, "Speed")
		angle := shader_graph.binary(b, .Mul, speed, shader_graph.input(b, .Time))
		center := shader_graph.compose(
			b,
			shader_graph.f32_expr(b, level_material_config_f32(ctx, node, "Center X", 0.5)),
			shader_graph.f32_expr(b, level_material_config_f32(ctx, node, "Center Y", 0.5)),
			nil,
		)
		p := shader_graph.binary(b, .Sub, uv, center)
		px := shader_graph.split(b, p, 0)
		py := shader_graph.split(b, p, 1)
		c := shader_graph.unary(b, .Cos, angle)
		s := shader_graph.unary(b, .Sin, angle)
		rx := shader_graph.binary(b, .Sub, shader_graph.binary(b, .Mul, px, c), shader_graph.binary(b, .Mul, py, s))
		ry := shader_graph.binary(b, .Add, shader_graph.binary(b, .Mul, px, s), shader_graph.binary(b, .Mul, py, c))
		rotated := shader_graph.compose(b, rx, ry, nil)
		return shader_graph.binary(b, .Add, rotated, center), true

	case "Camera Position WS":
		return shader_graph.camera_pos(b), true
	case "Camera Vector WS":
		to_camera := shader_graph.binary(b, .Sub, shader_graph.camera_pos(b), shader_graph.input(b, .World_Pos))
		return shader_graph.unary(b, .Normalize, to_camera), true
	case "Pixel Normal WS", "Vertex Normal WS":
		return shader_graph.input(b, .Normal), true

	case "Texture Object", "Texture Object Parameter":
		return shader_graph.f32_expr(b, 0), true

	case "Fresnel":
		return shader_graph.fresnel(
			b,
			level_material_ir_input(ctx, node, "Exponent"),
			level_material_ir_input(ctx, node, "Ior"),
		), true

	case "Distance":
		return shader_graph.binary(
			b, .Distance,
			level_material_ir_input(ctx, node, "A"),
			level_material_ir_input(ctx, node, "B"),
		), true

	case "DDX":
		return shader_graph.unary(b, .DDX, level_material_ir_input(ctx, node, "A")), true
	case "DDY":
		return shader_graph.unary(b, .DDY, level_material_ir_input(ctx, node, "A")), true

	case "Bump Offset":
		height := level_material_ir_input(ctx, node, "Height")
		uv: ^shader_graph.Expr
		if level_material_port_connected(ctx, node, "UV") {
			uv = level_material_ir_input(ctx, node, "UV")
		} else {
			uv = shader_graph.input(b, .UV)
		}
		return shader_graph.bump_offset(
			b, uv, height,
			level_material_config_f32(ctx, node, "Height Ratio", 0.05),
			level_material_config_f32(ctx, node, "Reference Plane", 0.5),
		), true

	case "Vector Noise":
		position := level_material_ir_input(ctx, node, "Input")
		octaves := clamp(level_material_config_int(ctx, node, "octaves", 1), 1, 8)
		return shader_graph.vector_noise_2d(
			b, position,
			level_material_config_f32(ctx, node, "frequency", 0.05),
			level_material_config_f32(ctx, node, "seed", 0),
			u8(octaves),
		), true

	case "Black Body":
		return shader_graph.unary(b, .Black_Body, level_material_ir_input(ctx, node, "Temperature")), true

	case "Desaturation":
		input := level_material_ir_input(ctx, node, "Input")
		amount := level_material_ir_input(ctx, node, "Amount")
		luma := shader_graph.binary(
			b, .Dot, input, shader_graph.vec3_expr(b, 0.299, 0.587, 0.114),
		)
		gray := shader_graph.compose(b, luma, luma, luma)
		return shader_graph.ternary(b, .Lerp, gray, input, amount), true

	case "Constant Bias Scale":
		input := level_material_ir_input(ctx, node, "Input")
		bias := level_material_ir_input(ctx, node, "Bias")
		scale := level_material_ir_input(ctx, node, "Scale")
		added := shader_graph.binary(b, .Add, input, bias)
		return shader_graph.binary(b, .Mul, added, scale), true

	case "Sphere Mask":
		a := level_material_ir_input(ctx, node, "A")
		bb := level_material_ir_input(ctx, node, "B")
		radius := level_material_ir_input(ctx, node, "Radius")
		hardness := level_material_ir_input(ctx, node, "Hardness")
		dist := shader_graph.binary(b, .Distance, a, bb)
		one := shader_graph.f32_expr(b, 1)
		denom := shader_graph.binary(b, .Mul, radius, shader_graph.binary(b, .Sub, one, hardness))
		denom = shader_graph.binary(b, .Max, denom, shader_graph.f32_expr(b, 1e-4))
		value := shader_graph.binary(b, .Div, shader_graph.binary(b, .Sub, radius, dist), denom)
		return shader_graph.ternary(b, .Clamp, value, shader_graph.f32_expr(b, 0), shader_graph.f32_expr(b, 1)), true

	case "Derive Normal Z":
		r := level_material_ir_input(ctx, node, "R")
		g := level_material_ir_input(ctx, node, "G")
		two := shader_graph.f32_expr(b, 2)
		one := shader_graph.f32_expr(b, 1)
		x := shader_graph.binary(b, .Sub, shader_graph.binary(b, .Mul, r, two), one)
		y := shader_graph.binary(b, .Sub, shader_graph.binary(b, .Mul, g, two), one)
		x2 := shader_graph.binary(b, .Mul, x, x)
		y2 := shader_graph.binary(b, .Mul, y, y)
		z2 := shader_graph.binary(b, .Sub, one, shader_graph.binary(b, .Add, x2, y2))
		z := shader_graph.unary(b, .Sqrt, shader_graph.binary(b, .Max, z2, shader_graph.f32_expr(b, 0)))
		return shader_graph.unary(b, .Normalize, shader_graph.compose(b, x, y, z)), true

	case "Separate AO & Specular":
		value := level_material_ir_input(ctx, node, "Value")
		contrast := level_material_config_f32(ctx, node, "Contrast", 1)
		half := shader_graph.f32_expr(b, 0.5)
		centred := shader_graph.binary(b, .Sub, value, half)
		scaled := shader_graph.binary(
			b, .Add,
			shader_graph.binary(b, .Mul, centred, shader_graph.f32_expr(b, contrast)),
			half,
		)
		specular := shader_graph.ternary(
			b, .Clamp, scaled, shader_graph.f32_expr(b, 0), shader_graph.f32_expr(b, 1),
		)
		if port != nil && port.name == "AO" {
			return shader_graph.unary(b, .One_Minus, specular), true
		}
		return specular, true

	case "Derive Porosity":
		metallic := level_material_ir_input(ctx, node, "Metallic")
		inverse := shader_graph.unary(b, .One_Minus, metallic)
		return shader_graph.ternary(
			b, .Clamp, inverse, shader_graph.f32_expr(b, 0), shader_graph.f32_expr(b, 1),
		), true

	case "Rotate About Axis":
		input := level_material_ir_input(ctx, node, "Input")
		angle := level_material_ir_input(ctx, node, "Angle")
		axis := level_material_ir_input(ctx, node, "Axis")
		return shader_graph.ternary(b, .Rotate_Axis, input, axis, angle), true

	case "Custom":
		code := level_material_config_string(ctx, node, "Code")
		if len(code) == 0 do code = "0.0"
		output_type := shader_graph.Value_Type.F32
		switch level_material_config_string(ctx, node, "Output Type") {
		case "vec2": output_type = .Vec2
		case "vec3": output_type = .Vec3
		case "vec4": output_type = .Vec4
		}
		return shader_graph.custom(b, code, output_type), true
	}
	return nil, false
}

@(private = "file")
lm_component_mask :: proc(
	ctx: ^Level_IR_Ctx,
	node: ^CGUI.Graph_Node,
	port: ^CGUI.Graph_Port,
) -> ^shader_graph.Expr {
	b := ctx.b
	input := level_material_ir_input(ctx, node, "Input")
	components := shader_graph.value_components(input != nil ? input.type : .F32)
	if port != nil && port.name != "Out" {
		index := -1
		switch port.name {
		case "R": index = 0
		case "G": index = 1
		case "B": index = 2
		case "A": index = 3
		}
		if index >= 0 && index < components {
			return shader_graph.split(b, input, u8(index))
		}
		return shader_graph.f32_expr(b, 0)
	}
	keys := [4]string{"R", "G", "B", "A"}
	selected: [4]u8
	count := 0
	for i in 0 ..< 4 {
		if i >= components do break
		if !level_material_config_bool(ctx, node, keys[i], true) do continue
		selected[count] = u8(i)
		count += 1
	}
	if count == 0 do return shader_graph.f32_expr(b, 0)
	if count == 1 do return shader_graph.split(b, input, selected[0])
	sb := strings.builder_make(context.temp_allocator)
	for i in 0 ..< count do strings.write_byte(&sb, shader_graph.component_char(int(selected[i])))
	return shader_graph.swizzle(b, input, strings.to_string(sb))
}
