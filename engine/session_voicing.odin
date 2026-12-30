package engine

import "core:strings"
import "core:unicode/utf8"
import "konbu:core/compose"
import "konbu:core/kana"

@(private = "package")
encode_direct_char :: proc(key: Key, style: Punctuation) -> ([4]u8, int) {
	buf, n := utf8.encode_rune(key.r)
	if key.jis_kana && n > 0 {
		apply_punctuation_to_emit(style, buf[:n])
	}
	return buf, n
}

// Apply a JIS voicing key (`゛` or `゜`) to the last editable kana via `core/kana.apply_voicing`
// and `core/compose.replace_last`. An inapplicable mark (at the start, outside Edit, after a
// settled/constrained kana, or after a base without a precomposed voiced form) returns
// `applied = false` so it falls through to the ordinary character path and remains visible as
// standalone `゛` or `゜`, matching macOS Japanese Kana input.
@(private = "package")
apply_kana_voicing :: proc(s: ^Session, mark: rune) -> (compose.Effect, bool, Error) {
	if s.comp.mode != .Edit || s.comp.reading == 0 ||
		s.kana_state.pending_len > 0 || s.settled_end >= s.comp.reading {
		return {}, false, .None
	}
	for c in s.constraints {
		if c.end == s.comp.reading {
			return {}, false, .None
		}
	}

	off := int(s.rune_offs[s.comp.reading - 1])
	base, width := utf8.decode_rune_in_string(string(s.reading_buf[off:s.reading_bytes]))
	voiced_cp := kana.apply_voicing(u32(base), u32(mark))
	if voiced_cp == u32(base) {
		return {}, false, .None
	}

	// Proved by `Kana.apply_voicing_len_preserved`: base and voiced form always have equal UTF-8 length (3 bytes).
	buf, n := utf8.encode_rune(rune(voiced_cp))
	assert(n == width)

	next_comp := s.comp
	eff := compose.replace_last(&next_comp)
	if eff.pass || !eff.accepted {
		return {}, false, .None
	}

	if !eff.convert {
		reading: [int(compose.MAX_READING) * 4]u8
		copy(reading[:s.reading_bytes], s.reading_buf[:s.reading_bytes])
		copy(reading[off:off + n], buf[:n])
		seg, perr := prepare_raw_kana_seg(s, string(reading[:s.reading_bytes]), next_comp.reading)
		if perr != .None {
			return {}, true, .Out_Of_Memory
		}

		s.comp = next_comp
		copy(s.reading_buf[off:off + n], buf[:n])
		reset(s.eng)
		install_prepared_raw_seg(s, seg)
		clear_session_segs(&s.prev_segs, s.allocator)
		clear_last_cands(s)
		clear_pending_model(s)
		clear_scored_cands(s)
		s.scores_invalid_gen = 0
		s.raw_last_seg = false
		strings.builder_reset(&s.last_commit_reading)
		strings.builder_reset(&s.last_commit_surface)

		if eff.request && !s.comp.live {
			populate_classic_cands(s)
		}
		return eff, true, .None
	}

	// Live conversion path: save state so OOM during conversion leaves composition and display intact.
	old_comp := s.comp
	old_bytes: [4]u8
	copy(old_bytes[:n], s.reading_buf[off:off + n])
	old_raw_last := s.raw_last_seg
	old_invalid_gen := s.scores_invalid_gen

	s.comp = next_comp
	copy(s.reading_buf[off:off + n], buf[:n])
	reset(s.eng)

	if cerr := run_conversion(s, true); cerr != .None {
		s.comp = old_comp
		copy(s.reading_buf[off:off + n], old_bytes[:n])
		reset(s.eng)
		s.raw_last_seg = old_raw_last
		s.scores_invalid_gen = old_invalid_gen
		return {}, true, cerr
	}

	clear_pending_model(s)
	clear_scored_cands(s)
	s.scores_invalid_gen = 0
	s.raw_last_seg = false
	strings.builder_reset(&s.last_commit_reading)
	strings.builder_reset(&s.last_commit_surface)

	if try_settle(s) == .None {
		_ = sync_prev_segs_from_display(s)
	}
	return eff, true, .None
}
