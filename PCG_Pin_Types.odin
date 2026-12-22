// UE5-style PCG pin types and pin properties. EPCGDataType is a bitmask, so a
// single pin can accept several data kinds at once; composite aliases such as
// Spatial or PointOrParam describe the common multi-type pin sets. NodeGraph
// pins carry a string type label, so labels map to and from the bitmask here
// and compound labels can be written as `point|spline`.
package BF_Editor_Level

import "core:strings"
import CGUI "../../Modules/BF_UI/facade"

LEVEL_PCG_DATA_TYPE :: u32

// Flag values mirror EPCGDataType.
LEVEL_PCG_DATA_POINT :: LEVEL_PCG_DATA_TYPE(1 << 1)
LEVEL_PCG_DATA_SPLINE :: LEVEL_PCG_DATA_TYPE(1 << 2)
LEVEL_PCG_DATA_LANDSCAPE_SPLINE :: LEVEL_PCG_DATA_TYPE(1 << 3)
LEVEL_PCG_DATA_LANDSCAPE :: LEVEL_PCG_DATA_TYPE(1 << 4)
LEVEL_PCG_DATA_TEXTURE :: LEVEL_PCG_DATA_TYPE(1 << 5)
LEVEL_PCG_DATA_RENDER_TARGET :: LEVEL_PCG_DATA_TYPE(1 << 6)
LEVEL_PCG_DATA_VOLUME :: LEVEL_PCG_DATA_TYPE(1 << 7)
LEVEL_PCG_DATA_COMPOSITE :: LEVEL_PCG_DATA_TYPE(1 << 9)
LEVEL_PCG_DATA_DYNAMIC_MESH :: LEVEL_PCG_DATA_TYPE(1 << 10)
LEVEL_PCG_DATA_STATIC_MESH_RESOURCE :: LEVEL_PCG_DATA_TYPE(1 << 11)
LEVEL_PCG_DATA_VIRTUAL_TEXTURE :: LEVEL_PCG_DATA_TYPE(1 << 12)
LEVEL_PCG_DATA_POLYGON_2D :: LEVEL_PCG_DATA_TYPE(1 << 13)
LEVEL_PCG_DATA_PROXY_FOR_GPU :: LEVEL_PCG_DATA_TYPE(1 << 26)
LEVEL_PCG_DATA_PARAM :: LEVEL_PCG_DATA_TYPE(1 << 27)
// Engine extension for this project's Asset Type input pipeline.
LEVEL_PCG_DATA_ASSET_TYPE :: LEVEL_PCG_DATA_TYPE(1 << 28)

// Composite aliases.
LEVEL_PCG_DATA_POLYLINE :: LEVEL_PCG_DATA_SPLINE |
	LEVEL_PCG_DATA_LANDSCAPE_SPLINE |
	LEVEL_PCG_DATA_POLYGON_2D
LEVEL_PCG_DATA_BASE_TEXTURE :: LEVEL_PCG_DATA_TEXTURE | LEVEL_PCG_DATA_RENDER_TARGET
LEVEL_PCG_DATA_SURFACE :: LEVEL_PCG_DATA_LANDSCAPE |
	LEVEL_PCG_DATA_BASE_TEXTURE |
	LEVEL_PCG_DATA_VIRTUAL_TEXTURE
LEVEL_PCG_DATA_CONCRETE :: LEVEL_PCG_DATA_POINT |
	LEVEL_PCG_DATA_POLYLINE |
	LEVEL_PCG_DATA_SURFACE |
	LEVEL_PCG_DATA_VOLUME |
	LEVEL_PCG_DATA_DYNAMIC_MESH
LEVEL_PCG_DATA_SPATIAL :: LEVEL_PCG_DATA_COMPOSITE | LEVEL_PCG_DATA_CONCRETE
LEVEL_PCG_DATA_POINT_OR_PARAM :: LEVEL_PCG_DATA_POINT | LEVEL_PCG_DATA_PARAM
LEVEL_PCG_DATA_RESOURCE :: LEVEL_PCG_DATA_STATIC_MESH_RESOURCE

LEVEL_PCG_DATA_TYPE_NONE :: LEVEL_PCG_DATA_TYPE(0)

// Pin type labels used by newly registered UE5-style nodes.
LEVEL_PCG_PIN_TYPE_POINT :: "point"
LEVEL_PCG_PIN_TYPE_SPLINE :: "spline"
LEVEL_PCG_PIN_TYPE_LANDSCAPE_SPLINE :: "landscape_spline"
LEVEL_PCG_PIN_TYPE_LANDSCAPE :: "landscape"
LEVEL_PCG_PIN_TYPE_TEXTURE :: "texture"
LEVEL_PCG_PIN_TYPE_RENDER_TARGET :: "render_target"
LEVEL_PCG_PIN_TYPE_VOLUME :: "volume"
LEVEL_PCG_PIN_TYPE_COMPOSITE :: "composite"
LEVEL_PCG_PIN_TYPE_DYNAMIC_MESH :: "dynamic_mesh"
LEVEL_PCG_PIN_TYPE_STATIC_MESH_RESOURCE :: "static_mesh_resource"
LEVEL_PCG_PIN_TYPE_VIRTUAL_TEXTURE :: "virtual_texture"
LEVEL_PCG_PIN_TYPE_POLYGON_2D :: "polygon_2d"
LEVEL_PCG_PIN_TYPE_PROXY_FOR_GPU :: "proxy_for_gpu"
LEVEL_PCG_PIN_TYPE_PARAM :: "param"
LEVEL_PCG_PIN_TYPE_POLYLINE :: "polyline"
LEVEL_PCG_PIN_TYPE_BASE_TEXTURE :: "base_texture"
LEVEL_PCG_PIN_TYPE_SURFACE :: "surface"
LEVEL_PCG_PIN_TYPE_CONCRETE :: "concrete"
LEVEL_PCG_PIN_TYPE_SPATIAL :: "spatial"
LEVEL_PCG_PIN_TYPE_POINT_OR_PARAM :: "point_or_param"
LEVEL_PCG_PIN_TYPE_RESOURCE :: "resource"

LEVEL_PCG_COLOUR_SPLINE :: CGUI.Colour{0.42, 0.68, 0.95, 1}
LEVEL_PCG_COLOUR_SURFACE :: CGUI.Colour{0.72, 0.62, 0.36, 1}
LEVEL_PCG_COLOUR_PARAM :: CGUI.Colour{0.92, 0.78, 0.32, 1}
LEVEL_PCG_COLOUR_SPATIAL :: CGUI.Colour{0.68, 0.76, 0.84, 1}

@(private)
LEVEL_PCG_TYPE_ALIAS :: struct {
	name: string,
	mask: LEVEL_PCG_DATA_TYPE,
}

// New and legacy type labels, including UE5 display names.
@(private)
LEVEL_PCG_TYPE_ALIASES := [?]LEVEL_PCG_TYPE_ALIAS {
	{"point", LEVEL_PCG_DATA_POINT},
	{"point_set", LEVEL_PCG_DATA_POINT},
	{"points", LEVEL_PCG_DATA_POINT},
	{"object_pipeline", LEVEL_PCG_DATA_POINT},
	{"spline", LEVEL_PCG_DATA_SPLINE},
	{"landscape_spline", LEVEL_PCG_DATA_LANDSCAPE_SPLINE},
	{"landscape spline", LEVEL_PCG_DATA_LANDSCAPE_SPLINE},
	{"landscapespline", LEVEL_PCG_DATA_LANDSCAPE_SPLINE},
	{"landscape", LEVEL_PCG_DATA_LANDSCAPE},
	{"texture", LEVEL_PCG_DATA_TEXTURE},
	{"render_target", LEVEL_PCG_DATA_RENDER_TARGET},
	{"render target", LEVEL_PCG_DATA_RENDER_TARGET},
	{"rendertarget", LEVEL_PCG_DATA_RENDER_TARGET},
	{"volume", LEVEL_PCG_DATA_VOLUME},
	{"composite", LEVEL_PCG_DATA_COMPOSITE},
	{"dynamic_mesh", LEVEL_PCG_DATA_DYNAMIC_MESH},
	{"dynamic mesh", LEVEL_PCG_DATA_DYNAMIC_MESH},
	{"dynamicmesh", LEVEL_PCG_DATA_DYNAMIC_MESH},
	{"static_mesh_resource", LEVEL_PCG_DATA_STATIC_MESH_RESOURCE},
	{"static mesh resource", LEVEL_PCG_DATA_STATIC_MESH_RESOURCE},
	{"staticmeshresource", LEVEL_PCG_DATA_STATIC_MESH_RESOURCE},
	{"virtual_texture", LEVEL_PCG_DATA_VIRTUAL_TEXTURE},
	{"virtual texture", LEVEL_PCG_DATA_VIRTUAL_TEXTURE},
	{"virtualtexture", LEVEL_PCG_DATA_VIRTUAL_TEXTURE},
	{"polygon_2d", LEVEL_PCG_DATA_POLYGON_2D},
	{"polygon 2d", LEVEL_PCG_DATA_POLYGON_2D},
	{"polygon2d", LEVEL_PCG_DATA_POLYGON_2D},
	{"proxy_for_gpu", LEVEL_PCG_DATA_PROXY_FOR_GPU},
	{"proxy for gpu", LEVEL_PCG_DATA_PROXY_FOR_GPU},
	{"proxyforgpu", LEVEL_PCG_DATA_PROXY_FOR_GPU},
	{"param", LEVEL_PCG_DATA_PARAM},
	{"params", LEVEL_PCG_DATA_PARAM},
	{"attribute_set", LEVEL_PCG_DATA_PARAM},
	{"attribute set", LEVEL_PCG_DATA_PARAM},
	{"attributeset", LEVEL_PCG_DATA_PARAM},
	{"asset_type", LEVEL_PCG_DATA_ASSET_TYPE},
	{"asset type", LEVEL_PCG_DATA_ASSET_TYPE},
	{"polyline", LEVEL_PCG_DATA_POLYLINE},
	{"poly_line", LEVEL_PCG_DATA_POLYLINE},
	{"poly line", LEVEL_PCG_DATA_POLYLINE},
	{"curve", LEVEL_PCG_DATA_POLYLINE},
	{"base_texture", LEVEL_PCG_DATA_BASE_TEXTURE},
	{"base texture", LEVEL_PCG_DATA_BASE_TEXTURE},
	{"basetexture", LEVEL_PCG_DATA_BASE_TEXTURE},
	{"surface", LEVEL_PCG_DATA_SURFACE},
	{"concrete", LEVEL_PCG_DATA_CONCRETE},
	{"spatial", LEVEL_PCG_DATA_SPATIAL},
	{"point_or_param", LEVEL_PCG_DATA_POINT_OR_PARAM},
	{"point or param", LEVEL_PCG_DATA_POINT_OR_PARAM},
	{"pointorparam", LEVEL_PCG_DATA_POINT_OR_PARAM},
	{"resource", LEVEL_PCG_DATA_RESOURCE},
}

@(private)
LEVEL_PCG_TYPE_CANONICAL := [?]LEVEL_PCG_TYPE_ALIAS {
	{LEVEL_PCG_PIN_TYPE_POINT, LEVEL_PCG_DATA_POINT},
	{LEVEL_PCG_PIN_TYPE_SPLINE, LEVEL_PCG_DATA_SPLINE},
	{LEVEL_PCG_PIN_TYPE_LANDSCAPE_SPLINE, LEVEL_PCG_DATA_LANDSCAPE_SPLINE},
	{LEVEL_PCG_PIN_TYPE_LANDSCAPE, LEVEL_PCG_DATA_LANDSCAPE},
	{LEVEL_PCG_PIN_TYPE_TEXTURE, LEVEL_PCG_DATA_TEXTURE},
	{LEVEL_PCG_PIN_TYPE_RENDER_TARGET, LEVEL_PCG_DATA_RENDER_TARGET},
	{LEVEL_PCG_PIN_TYPE_VOLUME, LEVEL_PCG_DATA_VOLUME},
	{LEVEL_PCG_PIN_TYPE_COMPOSITE, LEVEL_PCG_DATA_COMPOSITE},
	{LEVEL_PCG_PIN_TYPE_DYNAMIC_MESH, LEVEL_PCG_DATA_DYNAMIC_MESH},
	{LEVEL_PCG_PIN_TYPE_STATIC_MESH_RESOURCE, LEVEL_PCG_DATA_STATIC_MESH_RESOURCE},
	{LEVEL_PCG_PIN_TYPE_VIRTUAL_TEXTURE, LEVEL_PCG_DATA_VIRTUAL_TEXTURE},
	{LEVEL_PCG_PIN_TYPE_POLYGON_2D, LEVEL_PCG_DATA_POLYGON_2D},
	{LEVEL_PCG_PIN_TYPE_PROXY_FOR_GPU, LEVEL_PCG_DATA_PROXY_FOR_GPU},
	{LEVEL_PCG_PIN_TYPE_PARAM, LEVEL_PCG_DATA_PARAM},
	{"asset_type", LEVEL_PCG_DATA_ASSET_TYPE},
	{LEVEL_PCG_PIN_TYPE_POLYLINE, LEVEL_PCG_DATA_POLYLINE},
	{LEVEL_PCG_PIN_TYPE_BASE_TEXTURE, LEVEL_PCG_DATA_BASE_TEXTURE},
	{LEVEL_PCG_PIN_TYPE_SURFACE, LEVEL_PCG_DATA_SURFACE},
	{LEVEL_PCG_PIN_TYPE_CONCRETE, LEVEL_PCG_DATA_CONCRETE},
	{LEVEL_PCG_PIN_TYPE_SPATIAL, LEVEL_PCG_DATA_SPATIAL},
	{LEVEL_PCG_PIN_TYPE_POINT_OR_PARAM, LEVEL_PCG_DATA_POINT_OR_PARAM},
	{LEVEL_PCG_PIN_TYPE_RESOURCE, LEVEL_PCG_DATA_RESOURCE},
}

@(private)
level_pcg_data_type_from_simple_label :: proc(label: string) -> (mask: LEVEL_PCG_DATA_TYPE, ok: bool) {
	for entry in LEVEL_PCG_TYPE_ALIASES {
		if strings.equal_fold(label, entry.name) do return entry.mask, true
	}
	return 0, false
}

// level_pcg_data_type_from_label accepts single names, alias names and
// `a|b` compound labels.
level_pcg_data_type_from_label :: proc(label: string) -> (mask: LEVEL_PCG_DATA_TYPE, ok: bool) {
	clean := strings.trim_space(label)
	if len(clean) == 0 do return 0, false
	if simple, found := level_pcg_data_type_from_simple_label(clean); found {
		return simple, true
	}
	if !strings.contains_rune(clean, '|') do return 0, false
	start := 0
	for i := 0; i <= len(clean); i += 1 {
		if i < len(clean) && clean[i] != '|' do continue
		part := strings.trim_space(clean[start:i])
		if len(part) == 0 do return 0, false
		part_mask, part_ok := level_pcg_data_type_from_simple_label(part)
		if !part_ok do return 0, false
		mask |= part_mask
		start = i + 1
	}
	return mask, mask != 0
}

// level_pcg_data_type_label returns the canonical label for standard masks.
level_pcg_data_type_label :: proc(mask: LEVEL_PCG_DATA_TYPE) -> (label: string, ok: bool) {
	for entry in LEVEL_PCG_TYPE_CANONICAL {
		if entry.mask == mask do return entry.name, true
	}
	return "", false
}

level_pcg_data_type_colour_for_mask :: proc(mask: LEVEL_PCG_DATA_TYPE) -> CGUI.Colour {
	if mask == 0 do return LEVEL_PCG_COLOUR_SPATIAL
	if mask == LEVEL_PCG_DATA_ASSET_TYPE do return LEVEL_PCG_COLOUR_ASSET_TYPE
	if mask & LEVEL_PCG_DATA_PARAM != 0 do return LEVEL_PCG_COLOUR_PARAM
	if mask == LEVEL_PCG_DATA_POINT do return LEVEL_PCG_COLOUR_POINTS
	if mask == LEVEL_PCG_DATA_COMPOSITE ||
	   mask == LEVEL_PCG_DATA_CONCRETE ||
	   mask == LEVEL_PCG_DATA_SPATIAL {
		return LEVEL_PCG_COLOUR_SPATIAL
	}
	if mask & (LEVEL_PCG_DATA_SPLINE | LEVEL_PCG_DATA_LANDSCAPE_SPLINE | LEVEL_PCG_DATA_POLYGON_2D) != 0 &&
	   mask & (LEVEL_PCG_DATA_POINT | LEVEL_PCG_DATA_SURFACE | LEVEL_PCG_DATA_VOLUME) == 0 {
		return LEVEL_PCG_COLOUR_SPLINE
	}
	if mask & (LEVEL_PCG_DATA_LANDSCAPE | LEVEL_PCG_DATA_TEXTURE | LEVEL_PCG_DATA_RENDER_TARGET | LEVEL_PCG_DATA_VIRTUAL_TEXTURE) != 0 {
		return LEVEL_PCG_COLOUR_SURFACE
	}
	return LEVEL_PCG_COLOUR_SPATIAL
}

level_pcg_pin_colour :: proc(type_label: string) -> CGUI.Colour {
	mask, ok := level_pcg_data_type_from_label(type_label)
	if !ok do return LEVEL_PCG_COLOUR_SPATIAL
	return level_pcg_data_type_colour_for_mask(mask)
}

LEVEL_PCG_PIN_USAGE :: enum u8 {
	Normal,
	Optional,
	Required,
}

LEVEL_PCG_PIN_PROPERTIES :: struct {
	label:             string, // borrowed
	usage:             LEVEL_PCG_PIN_USAGE,
	allowed_types:     LEVEL_PCG_DATA_TYPE,
	allow_multiple_data: bool,
}

level_pcg_pin_properties_make :: proc(
	label: string,
	allowed_types: LEVEL_PCG_DATA_TYPE,
	usage := LEVEL_PCG_PIN_USAGE.Normal,
	allow_multiple_data := false,
) -> LEVEL_PCG_PIN_PROPERTIES {
	return LEVEL_PCG_PIN_PROPERTIES {
		label = label,
		usage = usage,
		allowed_types = allowed_types,
		allow_multiple_data = allow_multiple_data,
	}
}

level_pcg_pin_properties_allows :: proc(
	props: LEVEL_PCG_PIN_PROPERTIES,
	mask: LEVEL_PCG_DATA_TYPE,
) -> bool {
	return (props.allowed_types & mask) != 0
}

// level_pcg_pin_desc builds a NodeGraph port descriptor for a PCG pin. Usage is
// kept in LEVEL_PCG_PIN_PROPERTIES; the NodeGraph port is string-typed.
level_pcg_pin_desc :: proc(
	name, type_label: string,
	direction: CGUI.Graph_Port_Direction,
	usage := LEVEL_PCG_PIN_USAGE.Normal,
	allow_multiple := false,
) -> CGUI.Graph_Port_Desc {
	_ = usage
	desc := CGUI.Graph_Port_Desc {
		name      = name,
		direction = direction,
		port_kind = .Data,
		type      = type_label,
		colour    = level_pcg_pin_colour(type_label),
		capacity  = 1,
		visible   = true,
	}
	if direction == .Input {
		desc.default_value = CGUI.Graph_Value(f32(0))
		desc.capacity = allow_multiple ? -1 : 1
	} else {
		desc.capacity = -1
	}
	return desc
}

// level_pcg_pin_usage_for exposes FPCGPinProperties usage for the UE5-style
// nodes; existing nodes keep their historical validation behavior.
level_pcg_pin_usage_for :: proc(
	node_type: string,
	port_name: string,
	direction: CGUI.Graph_Port_Direction,
) -> LEVEL_PCG_PIN_USAGE {
	if direction != .Input && direction != .Both do return .Normal
	switch node_type {
	case LEVEL_PCG_GENERATE_POINTS_TYPE, LEVEL_PCG_CREATE_POINTS_TYPE:
		return .Normal
	case LEVEL_PCG_MERGE_TYPE:
		if strings.equal_fold(port_name, "In") do return .Required
	case LEVEL_PCG_UNION_TYPE:
		if strings.equal_fold(port_name, "Source") || strings.equal_fold(port_name, "Union") {
			return .Required
		}
	case LEVEL_PCG_INTERSECTION_TYPE:
		if strings.equal_fold(port_name, "Source") ||
		   strings.equal_fold(port_name, "Intersection") {
			return .Required
		}
	case LEVEL_PCG_COPY_POINTS_TYPE,
	     LEVEL_PCG_SELF_PRUNING_TYPE,
	     LEVEL_PCG_BOUNDS_MODIFIER_TYPE,
	     LEVEL_PCG_PROJECT_POINTS_TYPE,
	     LEVEL_PCG_NORMAL_TO_DENSITY_TYPE,
	     LEVEL_PCG_POINT_FILTER_RANGE_TYPE,
	     LEVEL_PCG_GET_POINT_COUNT_TYPE:
		if strings.equal_fold(port_name, "Points") do return .Required
	case LEVEL_PCG_DISTRIBUTE_POINTS_TYPE:
		if strings.equal_fold(port_name, "Points") do return .Required
		if strings.equal_fold(port_name, "Target") do return .Optional
	case LEVEL_PCG_POINT_FILTER_TYPE:
		if strings.equal_fold(port_name, "Points") do return .Required
		if strings.equal_fold(port_name, "Filter") do return .Required
	case LEVEL_PCG_SELECT_TYPE:
		if strings.equal_fold(port_name, "Points") do return .Required
		if strings.equal_fold(port_name, "Selection") do return .Optional
	case LEVEL_PCG_DEBUG_DRAW_TYPE, LEVEL_PCG_LOG_TYPE:
		if strings.equal_fold(port_name, "In") do return .Required
	case LEVEL_PCG_ENTITY_SPAWNER_TYPE, LEVEL_PCG_SPAWN_ENTITY_TYPE,
	     LEVEL_PCG_STATIC_MESH_SPAWNER_TYPE, LEVEL_PCG_DATA_LAYER_FILTER_TYPE:
		if strings.equal_fold(port_name, "Points") do return .Required
	case LEVEL_PCG_IF_TYPE:
		return .Normal
	}
	return .Normal
}

level_pcg_pin_properties_for_port :: proc(
	node_type: string,
	port: ^CGUI.Graph_Port,
) -> (props: LEVEL_PCG_PIN_PROPERTIES, known: bool) {
	if port == nil do return {}, false
	mask, mask_ok := level_pcg_data_type_from_label(port.type)
	props = LEVEL_PCG_PIN_PROPERTIES {
		label = port.name,
		usage = level_pcg_pin_usage_for(node_type, port.name, port.direction),
		allowed_types = mask,
		allow_multiple_data = port.capacity < 0 || port.capacity > 1,
	}
	return props, mask_ok
}
