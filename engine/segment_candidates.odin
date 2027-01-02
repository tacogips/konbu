// Builds the alternatives for the focused segment and provides the reading-alignment and resize
// operations used by the candidate list.
package engine

import "base:runtime"
import "core:strings"
import "konbu:core/lattice"
import "konbu:core/segs"
import "konbu:dictfile"

Seg_Candidate_Kind :: enum u8 {
	Homophone,
	Hiragana,
	Fullwidth_Katakana,
	Halfwidth_Katakana,
	Fullwidth_Ascii,
	Halfwidth_Ascii,
	Kanji_Digits,
	Kanji_Numeral,
	Symbol,
	Single_Kanji,
	User_Dict,
}

Typed_Slot :: enum u8 {
	None,
	First_Whole,  // whole-composition typed letters at index 0 (Kana mode unless Japanese nearly certain)
	First_Seg,    // single-segment typed letters at index 0 (Kana mode unless Japanese nearly certain)
	Second_Whole, // whole-composition typed letters at index 1
	Second_Seg,   // segment's own typed letters at index 1 (or 2 after whole-comp slot)
	Page1_Last,   // Romaji unmatched typed letters at last place on page 1
}

Seg_Candidate :: struct {
	surface:         string,
	kind:            Seg_Candidate_Kind,
	first_lid:       u16,
	last_rid:        u16,
	has_proper_noun: bool,
	cost:            i32,
	has_cost:        bool,
	whole_comp:      bool,
	typed_slot:      Typed_Slot,
	case_form:       bool, // a typed word in other letter cases (`GITHUB`), see english_case.odin
	bracket_reading: bool, // an appended mixed bracket reading can yield to a later existing list entry
	pair_form:       u8, // 0 = non-pair; k >= 1 = enclosing-mark candidate with form_idx = int(k - 1)
	span_start:      u16, // span_end > span_start: replaces reading [span_start, span_end)
	span_end:        u16,
	span_split:      u16, // span_start < span_split < span_end: [start, split) typed + [split, end) jp
}

// Build the candidate list for a single focused segment reading:
// homophones, transliterations (hiragana, full/half-width katakana, full/half-width ASCII/digits,
// kanji digits & numerals), symbols, and single kanji (design 5.5, S03 #6).
segment_candidates :: proc(
	e: ^Engine,
	seg_reading: string,
	allocator := context.allocator,
	word_order := false,
) -> ([]Seg_Candidate, Error) {
	if len(seg_reading) == 0 {
		return nil, .None
	}
	if !dict_loaded(e.dict) {
		fb, serr := make([]Seg_Candidate, 1, allocator)
		if serr != .None {
			return nil, .Out_Of_Memory
		}
		sc, cerr := strings.clone(seg_reading, allocator)
		if cerr != .None {
			delete(fb, allocator)
			return nil, .Out_Of_Memory
		}
		fb[0] = Seg_Candidate{surface = sc, kind = .Hiragana}
		return fb, .None
	}
	out, oerr := make([dynamic]Seg_Candidate, 0, 32, allocator)
	if oerr != .None {
		return nil, .Out_Of_Memory
	}
	ok := false
	defer if !ok {
		for &c in out {
			if c.surface != "" do delete(c.surface, allocator)
		}
		delete(out)
	}

	v := e.dict
	enc_buf: [lattice.MAX_READING * 5]u8
	enc_len, enc_ok := dictfile.encode_key(seg_reading, enc_buf[:])

	// 1. Direct dictionary homophones (sorted cheapest-first in konbu.dict).
	if enc_ok {
		enc := enc_buf[:enc_len]
		_, sp, found := dictfile.find_key_span(v, enc)
		tok_total := dictfile.token_count(v)
		if found && sp.start <= tok_total && sp.count <= tok_total - sp.start {
			val_buf: [dictfile.MAX_COMPACT_STR_BYTES]u8
			added: u32 = 0
			for ti := sp.start; ti < sp.start + sp.count && added < MAX_TOKENS_PER_KEY; ti += 1 {
				tok, tok_ok := dictfile.token_at(v, ti)
				if !tok_ok {
					if ti >= tok_total do break
					continue
				}
				if u32(tok.lid) >= v.pos_count || u32(tok.rid) >= v.pos_count {
					continue
				}
				if int(tok.lid) < len(v.pos_classes) && (v.pos_classes[tok.lid] & e.suggest_only_mask) != 0 {
					continue
				}
				val_str, val_ok := dictfile.read_value(v, tok.value_idx, val_buf[:])
				if !val_ok || len(val_str) == 0 {
					continue
				}
				is_pn := int(tok.lid) < len(v.pos_classes) && (v.pos_classes[tok.lid] & e.proper_noun_mask) != 0
				if err := append_unique_seg_cand(&out, val_str, .Homophone, false, allocator, tok.lid, tok.rid, is_pn); err != .None {
					return nil, .Out_Of_Memory
				}
				added += 1
			}
		}
	}

	// 2. Multi-morpheme conversions for the segment reading (when direct lookup had few/no entries).
	if conv_res, cerr := convert(e, seg_reading, nil, 0, 8, false, allocator); cerr == .None {
		defer free_convert_result(&conv_res, allocator)
		for c in conv_res.candidates {
			flid := c.segs[0].first_lid if len(c.segs) > 0 else e.unknown_pos
			lrid := c.segs[len(c.segs) - 1].last_rid if len(c.segs) > 0 else e.unknown_pos
			existing_idx := -1
			for item, ii in out {
				if item.surface == c.surface {
					existing_idx = ii
					break
				}
			}
			if existing_idx >= 0 {
				if !out[existing_idx].has_cost || c.cost < out[existing_idx].cost {
					out[existing_idx].cost = c.cost
					out[existing_idx].has_cost = true
				}
			} else {
				if err := append_unique_seg_cand(&out, c.surface, .Homophone, false, allocator, flid, lrid, c.has_proper_noun); err != .None {
					return nil, .Out_Of_Memory
				}
				if len(out) > 0 && out[len(out) - 1].surface == c.surface {
					out[len(out) - 1].cost = c.cost
					out[len(out) - 1].has_cost = true
				}
			}
		}
		// In a word column, prefer complete dictionary words by path cost
		// over inflected fragments sorted only by their token cost.
		if word_order {
			for i := len(conv_res.candidates)-1; i >= 0; i -= 1 {
				cand := conv_res.candidates[i]
				if cand.path_len != 1 do continue
				for item,j in out {
					if item.surface == cand.surface {
						promote_word(out[:], j)
						break
					}
				}
			}
		}
	} else if cerr == .Out_Of_Memory {
		return nil, .Out_Of_Memory
	}

	// 3. Transliterations: hiragana, full-width katakana, half-width katakana,
	//    full-width ASCII, half-width ASCII, kanji digits & traditional numerals.
	if hira, err := to_hiragana(seg_reading, allocator); err == .None {
		p := translit_pos_id(e, hira, .Hiragana)
		if aerr := append_unique_seg_cand(&out, hira, .Hiragana, true, allocator, p, p, false); aerr != .None {
			return nil, .Out_Of_Memory
		}
	} else {
		return nil, .Out_Of_Memory
	}
	if kata, err := to_fullwidth_katakana(seg_reading, allocator); err == .None {
		p := translit_pos_id(e, kata, .Fullwidth_Katakana)
		if aerr := append_unique_seg_cand(&out, kata, .Fullwidth_Katakana, true, allocator, p, p, false); aerr != .None {
			return nil, .Out_Of_Memory
		}
	} else {
		return nil, .Out_Of_Memory
	}
	if hkata, err := to_halfwidth_katakana(seg_reading, allocator); err == .None {
		p := translit_pos_id(e, hkata, .Halfwidth_Katakana)
		if aerr := append_unique_seg_cand(&out, hkata, .Halfwidth_Katakana, true, allocator, p, p, false); aerr != .None {
			return nil, .Out_Of_Memory
		}
	} else {
		return nil, .Out_Of_Memory
	}
	if hw, err := to_halfwidth_ascii(seg_reading, allocator); err == .None {
		p := translit_pos_id(e, hw, .Halfwidth_Ascii)
		if aerr := append_unique_seg_cand(&out, hw, .Halfwidth_Ascii, true, allocator, p, p, false); aerr != .None {
			return nil, .Out_Of_Memory
		}
	} else {
		return nil, .Out_Of_Memory
	}
	if fw, err := to_fullwidth_ascii(seg_reading, allocator); err == .None {
		p := translit_pos_id(e, fw, .Fullwidth_Ascii)
		if aerr := append_unique_seg_cand(&out, fw, .Fullwidth_Ascii, true, allocator, p, p, false); aerr != .None {
			return nil, .Out_Of_Memory
		}
	} else {
		return nil, .Out_Of_Memory
	}
	if kpos, is_dig, err := digits_to_kanji_positional(seg_reading, allocator); err != .None {
		return nil, .Out_Of_Memory
	} else if is_dig {
		p := translit_pos_id(e, kpos, .Kanji_Digits)
		if aerr := append_unique_seg_cand(&out, kpos, .Kanji_Digits, true, allocator, p, p, false); aerr != .None {
			return nil, .Out_Of_Memory
		}
	}
	if knum, is_dig2, err := digits_to_kanji_numeral(seg_reading, allocator); err != .None {
		return nil, .Out_Of_Memory
	} else if is_dig2 {
		p := translit_pos_id(e, knum, .Kanji_Numeral)
		if aerr := append_unique_seg_cand(&out, knum, .Kanji_Numeral, true, allocator, p, p, false); aerr != .None {
			return nil, .Out_Of_Memory
		}
	}

	// 4. Symbols and single kanji extras from konbu.dict (design 5.5).
	if enc_ok {
		enc := enc_buf[:enc_len]
		if start, cnt, found := dictfile.lookup_extras(v.symbols, enc); found {
			for idx := start; idx < start + cnt; idx += 1 {
				item, iok := dictfile.extra_item(v.symbols, idx)
				if !iok do continue
				p := translit_pos_id(e, item, .Symbol)
				if aerr := append_unique_seg_cand(&out, item, .Symbol, false, allocator, p, p, false); aerr != .None {
					return nil, .Out_Of_Memory
				}
			}
		}
		if start, cnt, found := dictfile.lookup_extras(v.single_kanji, enc); found {
			for idx := start; idx < start + cnt; idx += 1 {
				item, iok := dictfile.extra_item(v.single_kanji, idx)
				if !iok do continue
				p := translit_pos_id(e, item, .Single_Kanji)
				if aerr := append_unique_seg_cand(&out, item, .Single_Kanji, false, allocator, p, p, false); aerr != .None {
					return nil, .Out_Of_Memory
				}
			}
		}
	}

	if len(out) == 0 {
		delete(out)
		ok = true
		return nil, .None
	}
	if herr := ensure_halfwidth_before_fullwidth_dynamic(&out, seg_reading, allocator); herr != .None {
		return nil, herr
	}
	out_slice, serr := make([]Seg_Candidate, len(out), allocator)
	if serr != .None {
		return nil, .Out_Of_Memory
	}
	copy(out_slice, out[:])
	delete(out)
	ok = true
	return out_slice, .None
}

free_seg_candidates :: proc(cands: []Seg_Candidate, allocator := context.allocator) {
	for &c in cands {
		if c.surface != "" do delete(c.surface, allocator)
	}
	if cands != nil do delete(cands, allocator)
}

// Helper to verify that segment readings concatenate back to `reading` identically.
segments_match_reading :: proc(reading: string, seg_list: []Segment_Output) -> bool {
	pos := 0
	for sg in seg_list {
		if pos + len(sg.reading) > len(reading) {
			return false
		}
		if reading[pos:pos + len(sg.reading)] != sg.reading {
			return false
		}
		pos += len(sg.reading)
	}
	return pos == len(reading)
}

// Resize helper delegating to the verified `core/segs.resize`.
resize_segment :: proc(seg_list: []Segment_Output, seg_idx: u32, delta: i16, reading_len: u16) -> segs.Resize_Result {
	if len(seg_list) > int(segs.MAX_SEGMENTS) {
		return segs.Resize_Result{}
	}
	buf: [segs.MAX_SEGMENTS]segs.Segment
	for i in 0 ..< len(seg_list) {
		buf[i] = segs.Segment{start = seg_list[i].start, end = seg_list[i].end}
	}
	return segs.resize(buf[:len(seg_list)], u32(len(seg_list)), seg_idx, delta, reading_len)
}

@(private = "package")
is_all_digits_surface :: proc(s: string) -> bool {
	if len(s) == 0 {
		return false
	}
	for r in s {
		if !((r >= '0' && r <= '9') || (r >= 0xFF10 && r <= 0xFF19)) {
			return false
		}
	}
	return true
}

@(private = "package")
translit_pos_id :: proc(e: ^Engine, surface: string, kind: Seg_Candidate_Kind) -> u16 {
	if !dict_loaded(e.dict) {
		return 0
	}
	switch kind {
	case .Kanji_Digits, .Kanji_Numeral:
		if e.kanji_number_pos != 0 && u32(e.kanji_number_pos) < e.dict.pos_count {
			return e.kanji_number_pos
		}
		return e.number_pos
	case .Fullwidth_Ascii, .Halfwidth_Ascii:
		if is_all_digits_surface(surface) {
			return e.number_pos
		}
		return e.unknown_pos
	case .Homophone, .Hiragana, .Fullwidth_Katakana, .Halfwidth_Katakana, .Symbol, .Single_Kanji, .User_Dict:
		return e.unknown_pos
	}
	return e.unknown_pos
}

@(private = "file")
append_unique_seg_cand :: proc(
	list: ^[dynamic]Seg_Candidate,
	surface: string,
	kind: Seg_Candidate_Kind,
	take_ownership: bool,
	allocator: runtime.Allocator,
	first_lid: u16 = 0,
	last_rid: u16 = 0,
	has_proper_noun: bool = false,
) -> runtime.Allocator_Error {
	if len(surface) == 0 {
		if take_ownership && surface != "" {
			delete(surface, allocator)
		}
		return .None
	}
	for existing in list^ {
		if existing.surface == surface {
			if take_ownership {
				delete(surface, allocator)
			}
			return .None
		}
	}
	s := surface
	if !take_ownership {
		cloned, cerr := strings.clone(surface, allocator)
		if cerr != .None {
			return cerr
		}
		s = cloned
	}
	if _, aerr := append(list, Seg_Candidate{
		surface         = s,
		kind            = kind,
		first_lid       = first_lid,
		last_rid        = last_rid,
		has_proper_noun = has_proper_noun,
	}); aerr != .None {
		delete(s, allocator)
		return aerr
	}
	return .None
}
