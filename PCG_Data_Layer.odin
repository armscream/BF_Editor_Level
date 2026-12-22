// UE5 Data Layer nodes. Bifrost has no streaming Data Layer system; the level
// splat layer table is the only spatial layer data carried into PCG worker
// snapshots. Data Layer Filter therefore aliases the splat layer mask filter
// and describes that mapping explicitly instead of faking a streaming layer
// data model. Get Data Layer Data stays unimplemented until such a model exists.
package BF_Editor_Level

import NG "../../Modules/BF_UI/facade"

LEVEL_PCG_DATA_LAYER_FILTER_TYPE :: "Data Layer Filter"

@(private)
level_pcg_register_data_layer_nodes :: proc(model: ^NG.Node_Graph) {
	if model == nil do return
	NG.Graph_Register_Type(model, lg_type(LEVEL_PCG_DATA_LAYER_FILTER_TYPE, "Filter",
		"Keeps points in selected terrain splat layers (Bifrost's analogue of UE5 Data Layers)",
		[]NG.Graph_Port_Desc{
			level_pcg_pin_desc("Points", LEVEL_PCG_PIN_TYPE_POINT, .Input, .Required),
		},
		[]NG.Graph_Port_Desc{
			level_pcg_pin_desc("Out", LEVEL_PCG_PIN_TYPE_POINT, .Output),
		},
		[]NG.Graph_Config_Entry{
			{
				key     = LEVEL_PCG_SPLAT_MODE_KEY,
				value   = NG.Graph_Value(LEVEL_PCG_SPLAT_MODE_SELECTED),
				options = LEVEL_PCG_SPLAT_MODE_OPTIONS[:],
			},
			{key = LEVEL_PCG_SPLAT_LAYERS_KEY, value = NG.Graph_Value("Layer 1")},
		},
	))
}
