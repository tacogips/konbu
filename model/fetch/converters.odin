package model_fetch

import "konbu:model/gpt2"
import "konbu:model/rwkv"
import "konbu:model/zenz"

@(private = "file")
DEFAULT_CONVERTERS := [3]Converter_Entry{
	{adapter = zenz.ADAPTER_NAME, convert = convert_zenz, inspect = inspect_zenz},
	{adapter = rwkv.ADAPTER_NAME, convert = convert_rwkv, inspect = inspect_rwkv},
	{adapter = gpt2.ADAPTER_NAME, convert = convert_gpt2, inspect = inspect_gpt2},
}

default_converters :: proc() -> []Converter_Entry {
	return DEFAULT_CONVERTERS[:]
}
