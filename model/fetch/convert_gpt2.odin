package model_fetch

import "base:runtime"
import "core:fmt"
import "core:os"

import "konbu:model"
import "konbu:model/bpe"
import "konbu:model/gpt2"

inspect_gpt2 :: proc(model_dir: string, allocator: runtime.Allocator) -> model.Error {
	return gpt2.inspect_weights(model_dir, allocator)
}

convert_gpt2 :: proc(
	input: Convert_Input,
	allocator: runtime.Allocator,
) -> (
	stats: Convert_Stats,
	err_msg: string,
	ok: bool,
) {
	sf_path, has_q8_sf := find_staged_file(input.entry, input.staged_paths, "model-8bit.safetensors")
	has_sf := has_q8_sf
	if !has_sf {
		sf_path, has_sf = find_staged_file(input.entry, input.staged_paths, "model.safetensors")
	}
	if !has_sf {
		return {}, fmt.aprintf("manifest missing required model.safetensors or model-8bit.safetensors for gpt2", allocator = allocator), false
	}
	tok_json_path, has_tok := find_staged_file(input.entry, input.staged_paths, "tokenizer.json")
	if !has_tok {
		return {}, fmt.aprintf("manifest missing required tokenizer.json for gpt2", allocator = allocator), false
	}

	cfg: gpt2.Model_Config
	if input.config_override != nil {
		cfg = (^gpt2.Model_Config)(input.config_override)^
	} else {
		cfg_path, has_cfg := find_staged_file(input.entry, input.staged_paths, "config.json")
		if !has_cfg {
			return {}, fmt.aprintf("manifest missing required config.json for gpt2", allocator = allocator), false
		}
		cfg_bytes, cerr := os.read_entire_file_from_path(cfg_path, allocator)
		if cerr != nil {
			return {}, fmt.aprintf("cannot read config.json: %v", cerr, allocator = allocator), false
		}
		defer delete(cfg_bytes, allocator)
		parsed, pok := gpt2.parse_config_json(cfg_bytes, allocator)
		if !pok {
			return {}, fmt.aprintf("invalid gpt2 config.json", allocator = allocator), false
		}
		cfg = parsed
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

	// Float safetensors (genmai-90M) are quantized locally to 6-bit Q6_G64 layers + 8-bit Q8_G64
	// embeddings (72.53 MiB on disk); native genmai-quantized-out-in 8-bit safetensors
	// (genmai-310M) are preserved directly as Q8_G64.
	qmode := gpt2.Quant_Mode.Q8_G64 if has_q8_sf else gpt2.Quant_Mode.Q6_G64
	qwte := !has_q8_sf
	gstats, cmsg, cok := gpt2.convert_safetensors(
		sf_path,
		tok_blob,
		cfg,
		input.entry.name,
		input.source_sha256,
		input.out_weights_path,
		allocator,
		quant_mode = qmode,
		quantize_wte_q8 = qwte,
	)
	if !cok {
		return {}, cmsg, false
	}
	delete(cmsg, allocator)

	if ierr := gpt2.inspect_weights(input.staging_dir, allocator); ierr != .None {
		return {}, fmt.aprintf("converted gpt2 weights failed metadata inspection: %v", ierr, allocator = allocator), false
	}
	w_check, werr := gpt2.open_weights(input.staging_dir, allocator)
	if werr != .None {
		return {}, fmt.aprintf("converted gpt2 weights failed verification open: %v", werr, allocator = allocator), false
	}
	gpt2.close_weights(&w_check)

	return Convert_Stats{
		rounded_values   = gstats.rounded_matrices,
		rounded_matrices = gstats.rounded_matrices,
		total_tensors    = gstats.total_tensors,
		file_bytes       = gstats.file_bytes,
	}, "", true
}
