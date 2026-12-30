package model_fetch

import "base:runtime"
import "core:fmt"
import "core:os"

import "konbu:model"
import "konbu:model/bpe"
import "konbu:model/rwkv"

inspect_rwkv :: proc(model_dir: string, allocator: runtime.Allocator) -> model.Error {
	return rwkv.inspect_weights(model_dir, allocator)
}

convert_rwkv :: proc(
	input: Convert_Input,
	allocator: runtime.Allocator,
) -> (
	stats: Convert_Stats,
	err_msg: string,
	ok: bool,
) {
	sf_path, has_sf := find_staged_file(input.entry, input.staged_paths, "model.safetensors")
	if !has_sf {
		return {}, fmt.aprintf("manifest missing required model.safetensors", allocator = allocator), false
	}
	tok_json_path, has_tok := find_staged_file(input.entry, input.staged_paths, "tokenizer.json")
	if !has_tok {
		return {}, fmt.aprintf("manifest missing required tokenizer.json for rwkv7", allocator = allocator), false
	}

	cfg := rwkv.default_nagamochi_config()
	if input.config_override != nil {
		cfg = (^rwkv.Model_Config)(input.config_override)^
	}

	tok_json_bytes, terr := os.read_entire_file_from_path(tok_json_path, allocator)
	if terr != nil {
		return {}, fmt.aprintf("cannot read tokenizer.json: %v", terr, allocator = allocator), false
	}
	defer delete(tok_json_bytes, allocator)

	tok_blob, tok_ok := bpe.parse_tokenizer_json(tok_json_bytes, int(cfg.vocab_size), allocator)
	if !tok_ok {
		return {}, fmt.aprintf("failed to compile tokenizer from tokenizer.json", allocator = allocator), false
	}
	defer delete(tok_blob, allocator)

	rstats, cmsg, cok := rwkv.convert_safetensors(
		sf_path,
		tok_blob,
		cfg,
		input.entry.name,
		input.source_sha256,
		input.out_weights_path,
		allocator,
	)
	if !cok {
		return {}, cmsg, false
	}
	delete(cmsg, allocator)

	w_check, werr := rwkv.open_weights(input.staging_dir, allocator)
	if werr != .None {
		return {}, fmt.aprintf("converted rwkv weights failed verification open: %v", werr, allocator = allocator), false
	}
	rwkv.close_weights(&w_check)

	return Convert_Stats{
		rounded_values   = rstats.rounded_matrices,
		rounded_engram   = 0,
		rounded_matrices = rstats.rounded_matrices,
		total_tensors    = rstats.total_tensors,
		file_bytes       = rstats.file_bytes,
	}, "", true
}
