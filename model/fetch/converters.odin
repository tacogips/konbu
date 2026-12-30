package model_fetch

import "konbu:model/gpt2"

@(private = "file")
DEFAULT_CONVERTERS := [1]Converter_Entry{
	{adapter = gpt2.ADAPTER_NAME, convert = convert_gpt2, inspect = inspect_gpt2},
}

default_converters :: proc() -> []Converter_Entry {
	return DEFAULT_CONVERTERS[:]
}
