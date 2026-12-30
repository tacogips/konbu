package model_fetch

import "base:runtime"
import "core:fmt"
import "core:os"

import "konbu:model"
import "konbu:model/bpe"
import "konbu:model/zenz"

inspect_zenz :: proc(model_dir: string, allocator: runtime.Allocator) -> model.Error {
	return zenz.inspect_weights(model_dir, true, allocator)
}

convert_zenz :: proc(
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
	vocab_path, has_vocab := find_staged_file(input.entry, input.staged_paths, "vocab.json")
	merges_path, has_merges := find_staged_file(input.entry, input.staged_paths, "merges.txt")
	if !has_vocab || !has_merges {
		return {}, fmt.aprintf("manifest missing required vocab.json or merges.txt", allocator = allocator), false
	}

	cfg := zenz.default_zenz_config()
	if input.config_override != nil {
		cfg = (^zenz.Model_Config)(input.config_override)^
	}

	vocab_bytes, verr := os.read_entire_file_from_path(vocab_path, allocator)
	if verr != nil {
		return {}, fmt.aprintf("cannot read vocab.json: %v", verr, allocator = allocator), false
	}
	defer delete(vocab_bytes, allocator)

	merges_bytes, merr := os.read_entire_file_from_path(merges_path, allocator)
	if merr != nil {
		return {}, fmt.aprintf("cannot read merges.txt: %v", merr, allocator = allocator), false
	}
	defer delete(merges_bytes, allocator)

	tok_blob, tok_ok := bpe.parse_gpt2_files(vocab_bytes, merges_bytes, int(cfg.vocab_size), allocator)
	if !tok_ok {
		return {}, fmt.aprintf("failed to compile tokenizer from vocab.json and merges.txt", allocator = allocator), false
	}
	defer delete(tok_blob, allocator)

	zstats, cmsg, cok := zenz.convert_safetensors(
		sf_path,
		tok_blob,
		cfg,
		input.entry.name,
		input.source_sha256,
		input.out_weights_path,
		true,
		allocator,
	)
	if !cok {
		return {}, cmsg, false
	}
	delete(cmsg, allocator)

	w_check, werr := zenz.open_weights(input.staging_dir, allocator)
	if werr != .None {
		return {}, fmt.aprintf("converted weights failed CPU verification open: %v", werr, allocator = allocator), false
	}
	zenz.close_weights(&w_check)

	wf16_check, wf16_err := zenz.open_f16_weights(input.staging_dir, allocator)
	if wf16_err != .None {
		return {}, fmt.aprintf("converted weights failed f16/Metal verification open: %v", wf16_err, allocator = allocator), false
	}
	zenz.close_f16_weights(&wf16_check)

	return Convert_Stats{
		rounded_values   = zstats.rounded_engram + zstats.rounded_matrices,
		rounded_engram   = zstats.rounded_engram,
		rounded_matrices = zstats.rounded_matrices,
		total_tensors    = zstats.total_tensors,
		file_bytes       = zstats.file_bytes,
	}, "", true
}
