package engine

import "base:runtime"
import "core:slice"
import "core:strings"
import "core:unicode/utf8"
import "konbu:core/kana"

// User dictionary (macOS 入力メニュー「ユーザ辞書を編集…」) storage and fast prefix/exact lookup.
// - Bounded in number of entries and input/phrase length; invalid entries are skipped.
// - Phrases containing line breaks are never predicted.
// - Kana inputs match the hiragana reading (katakana in inputs is normalized to hiragana).
// - Non-kana inputs match typed ASCII letters/characters.
// - Lookup uses O(log N) binary search over pre-sorted index arrays (< 0.01 ms for 2,000 entries).
// - Ranking among fitting entries: exact input first, then shortest remaining input, then
//   the original order of the dictionary.

USER_DICT_MAX_ENTRIES      :: 2048
USER_DICT_MAX_INPUT_BYTES  :: 128
USER_DICT_MAX_INPUT_RUNES  :: 64
USER_DICT_MAX_PHRASE_BYTES :: 512
USER_DICT_MAX_PHRASE_RUNES :: 256
USER_DICT_MIN_PREFIX_RUNES :: 2
USER_DICT_MAX_EXACT_HITS   :: 16

User_Dict_Source :: enum u8 {
	File,  // ~/.config/konbu/dictionary.toml (takes precedence for same input)
	MacOS, // NSSpellChecker.userReplacementsDictionary
}

User_Dict_Input_Entry :: struct {
	input:  string,
	phrase: string,
}

// Entry returned by an injected TOML reader for `dictionary.toml`.
// `input` and `phrase` are slices into the raw file `bytes` buffer (zero-copy).
User_Dict_File_Entry :: struct {
	input:  string,
	phrase: string,
	line:   int, // 1-based line number in dictionary.toml (0 if unknown)
}

// Error entry returned by an injected TOML reader for `dictionary.toml` (line number only, no file text).
User_Dict_File_Error :: struct {
	line: int, // 1-based line number in dictionary.toml (0 if unknown)
}

// Single plug-in boundary between Konbu and the external TOML library:
// raw UTF-8 file bytes in; zero-copy `(input, phrase, line)` entries and `(line)` errors out.
// No TOML types exist outside this procedure type.
// Caller frees the returned `entries` and `errors` slice headers using `allocator`;
// `entry.input` and `entry.phrase` must remain valid slices of `bytes`.
User_Dict_TOML_Reader :: proc(
	bytes: []u8,
	allocator: runtime.Allocator,
) -> (
	entries: []User_Dict_File_Entry,
	errors: []User_Dict_File_Error,
	unknown_ignored: bool,
	alloc_err: runtime.Allocator_Error,
)

User_Dict_Kind :: enum u8 {
	Kana,  // pure kana input (hiragana/katakana/'ー', stored normalized as hiragana)
	Other, // non-kana input (matches typed ASCII letters/characters)
}

User_Dict_Entry :: struct {
	input:          string, // normalized hiragana for .Kana; verbatim for .Other
	phrase:         string, // zero-copy slice into `file_buf` when `!phrase_owned`
	kind:           User_Dict_Kind,
	source:         User_Dict_Source,
	input_owned:    bool,   // true iff `input` must be freed individually on destroy
	phrase_owned:   bool,   // true iff `phrase` must be freed individually on destroy
	input_runes:    u16,
	dict_order:     u32,
	has_line_break: bool, // true if phrase contains \n, \r, U+2028, or U+2029 (never predicted)
}

User_Dict :: struct {
	allocator:         runtime.Allocator,
	file_buf:          []u8, // single owned buffer for `dictionary.toml`; freed only when replacing the whole set
	entries:           []User_Dict_Entry,
	kana_sorted:       []u32, // indices into `entries` with kind == .Kana, sorted by (input asc, dict_order asc)
	other_sorted:      []u32, // indices into `entries` with kind == .Other, sorted by (input asc, dict_order asc)
	file_entry_count:  int,   // valid entries contributed by dictionary.toml
	macos_entry_count: int,   // valid entries contributed by macOS user dictionary
	version:           u64,
}

User_Dict_Match :: struct {
	entry:             ^User_Dict_Entry,
	replace_start:     u16,
	complete_kana:     u16,
	typed_letters_len: u16,
	rem_runes:         u16,
	is_exact:          bool,
}

@(private = "file")
is_user_dict_kana_rune :: proc "contextless" (r: rune) -> bool {
	return (r >= 0x3041 && r <= 0x3096) || (r >= 0x30A1 && r <= 0x30F6) || r == 0x30FC
}

@(private = "file")
is_line_break_rune :: proc "contextless" (r: rune) -> bool {
	return r == '\n' || r == '\r' || r == 0x2028 || r == 0x2029
}

@(private = "file")
validate_and_classify_input :: proc(
	raw_input: string,
	norm_buf: []u8,
) -> (norm: string, kind: User_Dict_Kind, rune_cnt: int, ok: bool) {
	if len(raw_input) == 0 || len(raw_input) > USER_DICT_MAX_INPUT_BYTES || !utf8.valid_string(raw_input) {
		return "", .Other, 0, false
	}
	all_kana := true
	rc := 0
	pos := 0
	for pos < len(raw_input) {
		r, w := utf8.decode_rune_in_string(raw_input[pos:])
		if w <= 0 || (r == utf8.RUNE_ERROR && w == 1) {
			return "", .Other, 0, false
		}
		if r == 0 || r < 0x20 || r == 0x7F || is_line_break_rune(r) {
			return "", .Other, 0, false
		}
		if !is_user_dict_kana_rune(r) {
			all_kana = false
		}
		rc += 1
		if rc > USER_DICT_MAX_INPUT_RUNES {
			return "", .Other, 0, false
		}
		pos += w
	}
	if rc == 0 {
		return "", .Other, 0, false
	}
	if !all_kana {
		// Non-kana entries match typed ASCII characters; reject whitespace-only or non-printable inputs.
		has_non_space := false
		for i in 0 ..< len(raw_input) {
			if raw_input[i] != ' ' {
				has_non_space = true
				break
			}
		}
		if !has_non_space {
			return "", .Other, 0, false
		}
		if len(raw_input) > len(norm_buf) {
			return "", .Other, 0, false
		}
		copy(norm_buf[:len(raw_input)], transmute([]u8)raw_input)
		return string(norm_buf[:len(raw_input)]), .Other, rc, true
	}

	// Normalize katakana (ァ..ヶ) to hiragana (ぁ..ゖ).
	out_len := 0
	pos = 0
	for pos < len(raw_input) {
		r, w := utf8.decode_rune_in_string(raw_input[pos:])
		pos += w
		nr := r - 0x60 if (r >= 0x30A1 && r <= 0x30F6) else r
		enc, ew := utf8.encode_rune(nr)
		if ew <= 0 || out_len + ew > len(norm_buf) {
			return "", .Kana, 0, false
		}
		copy(norm_buf[out_len:out_len + ew], enc[:ew])
		out_len += ew
	}
	return string(norm_buf[:out_len]), .Kana, rc, true
}

@(private = "file")
validate_phrase :: proc(raw_phrase: string) -> (has_line_break: bool, ok: bool) {
	if len(raw_phrase) == 0 || len(raw_phrase) > USER_DICT_MAX_PHRASE_BYTES || !utf8.valid_string(raw_phrase) {
		return false, false
	}
	rc := 0
	pos := 0
	for pos < len(raw_phrase) {
		r, w := utf8.decode_rune_in_string(raw_phrase[pos:])
		if w <= 0 || (r == utf8.RUNE_ERROR && w == 1) {
			return false, false
		}
		if is_line_break_rune(r) {
			has_line_break = true
		} else if r == 0 || (r < 0x20 && r != '\t') || r == 0x7F {
			return false, false
		}
		rc += 1
		if rc > USER_DICT_MAX_PHRASE_RUNES {
			return false, false
		}
		pos += w
	}
	return has_line_break, rc > 0
}

@(private = "file")
slice_within_buffer :: proc "contextless" (s: string, buf: []u8) -> bool {
	if len(s) == 0 || len(buf) == 0 {
		return false
	}
	sp := uintptr(raw_data(s))
	bp := uintptr(raw_data(buf))
	return sp >= bp && sp + uintptr(len(s)) <= bp + uintptr(len(buf))
}

// Build an immutable, indexed `User_Dict` snapshot combining `dictionary.toml` entries (first,
// zero-copy slices into `file_buf`) and macOS user dictionary entries (second, without duplicates).
// On `.None` return, ownership of `file_buf` is transferred to the returned `User_Dict` (or freed
// immediately if zero file entries were kept); on allocation error, `file_buf` is NOT freed by this proc.
user_dict_build_combined :: proc(
	file_buf: []u8,
	file_entries: []User_Dict_File_Entry,
	macos_raw: []User_Dict_Input_Entry,
	version: u64 = 1,
	allocator := context.allocator,
) -> (User_Dict, int, int, runtime.Allocator_Error) {
	out := User_Dict{
		allocator = allocator,
		version   = version,
	}
	skipped_file_err_line := 0
	skipped_file_err_count := 0
	total_raw := len(file_entries) + len(macos_raw)
	if total_raw == 0 {
		if file_buf != nil {
			delete(file_buf, allocator)
		}
		return out, 0, 0, .None
	}

	cap_n := min(total_raw, USER_DICT_MAX_ENTRIES)
	built, berr := make([dynamic]User_Dict_Entry, 0, cap_n, allocator)
	if berr != .None {
		return User_Dict{}, 0, 0, berr
	}
	published := false
	defer if !published {
		for &e in built {
			if e.input_owned && e.input != "" do delete(e.input, allocator)
			if e.phrase_owned && e.phrase != "" do delete(e.phrase, allocator)
		}
		delete(built)
	}

	kana_cnt := 0
	other_cnt := 0
	order := u32(0)
	norm_buf: [USER_DICT_MAX_INPUT_BYTES]u8

	// 1. File entries first (preserve file order; zero-copy slices into `file_buf`).
	for item in file_entries {
		if len(built) >= USER_DICT_MAX_ENTRIES {
			break
		}
		norm_in, kind, in_runes, in_ok := validate_and_classify_input(item.input, norm_buf[:])
		has_lb, ph_ok := validate_phrase(item.phrase)
		if !in_ok || !ph_ok {
			skipped_file_err_count += 1
			if item.line > 0 && (skipped_file_err_line == 0 || item.line < skipped_file_err_line) {
				skipped_file_err_line = item.line
			}
			continue
		}

		in_str: string
		in_owned: bool
		if norm_in == item.input && slice_within_buffer(item.input, file_buf) {
			in_str = item.input
			in_owned = false
		} else {
			in_clone, e1 := strings.clone(norm_in, allocator)
			if e1 != .None {
				return User_Dict{}, 0, 0, e1
			}
			in_str = in_clone
			in_owned = true
		}

		ph_str: string
		ph_owned: bool
		if slice_within_buffer(item.phrase, file_buf) {
			ph_str = item.phrase
			ph_owned = false
		} else {
			ph_clone, e2 := strings.clone(item.phrase, allocator)
			if e2 != .None {
				if in_owned do delete(in_str, allocator)
				return User_Dict{}, 0, 0, e2
			}
			ph_str = ph_clone
			ph_owned = true
		}

		if _, aerr := append(&built, User_Dict_Entry{
			input          = in_str,
			phrase         = ph_str,
			kind           = kind,
			source         = .File,
			input_owned    = in_owned,
			phrase_owned   = ph_owned,
			input_runes    = u16(in_runes),
			dict_order     = order,
			has_line_break = has_lb,
		}); aerr != .None {
			if in_owned do delete(in_str, allocator)
			if ph_owned do delete(ph_str, allocator)
			return User_Dict{}, 0, 0, aerr
		}
		order += 1
		out.file_entry_count += 1
		if kind == .Kana {
			kana_cnt += 1
		} else {
			other_cnt += 1
		}
	}

	// 2. macOS user dictionary entries second (same input comes after file entries; duplicates dropped below).
	for item in macos_raw {
		if len(built) >= USER_DICT_MAX_ENTRIES {
			break
		}
		norm_in, kind, in_runes, in_ok := validate_and_classify_input(item.input, norm_buf[:])
		if !in_ok {
			continue
		}
		has_lb, ph_ok := validate_phrase(item.phrase)
		if !ph_ok {
			continue
		}
		in_clone, e1 := strings.clone(norm_in, allocator)
		if e1 != .None {
			return User_Dict{}, 0, 0, e1
		}
		ph_clone, e2 := strings.clone(item.phrase, allocator)
		if e2 != .None {
			delete(in_clone, allocator)
			return User_Dict{}, 0, 0, e2
		}
		if _, aerr := append(&built, User_Dict_Entry{
			input          = in_clone,
			phrase         = ph_clone,
			kind           = kind,
			source         = .MacOS,
			input_owned    = true,
			phrase_owned   = true,
			input_runes    = u16(in_runes),
			dict_order     = order,
			has_line_break = has_lb,
		}); aerr != .None {
			delete(in_clone, allocator)
			delete(ph_clone, allocator)
			return User_Dict{}, 0, 0, aerr
		}
		order += 1
		out.macos_entry_count += 1
		if kind == .Kana {
			kana_cnt += 1
		} else {
			other_cnt += 1
		}
	}

	if len(built) == 0 {
		published = true
		delete(built)
		if file_buf != nil {
			delete(file_buf, allocator)
		}
		return out, skipped_file_err_line, skipped_file_err_count, .None
	}

	entries, eerr := make([]User_Dict_Entry, len(built), allocator)
	if eerr != .None {
		return User_Dict{}, 0, 0, eerr
	}
	copy(entries, built[:])
	delete(built)
	published = true
	out.entries = entries

	finalize_ok := false
	defer if !finalize_ok {
		user_dict_destroy(&out)
	}

	if kana_cnt > 0 {
		ks, kerr := make([]u32, kana_cnt, allocator)
		if kerr != .None {
			return User_Dict{}, 0, 0, kerr
		}
		ki := 0
		for e, i in out.entries {
			if e.kind == .Kana {
				ks[ki] = u32(i)
				ki += 1
			}
		}
		out.kana_sorted = ks
	}
	if other_cnt > 0 {
		os_arr, oerr := make([]u32, other_cnt, allocator)
		if oerr != .None {
			return User_Dict{}, 0, 0, oerr
		}
		oi := 0
		for e, i in out.entries {
			if e.kind == .Other {
				os_arr[oi] = u32(i)
				oi += 1
			}
		}
		out.other_sorted = os_arr
	}

	// Sort each index array by (input asc, dict_order asc) so file entries precede macOS entries.
	sort_user_dict_indices(out.entries, out.kana_sorted)
	sort_user_dict_indices(out.entries, out.other_sorted)

	// Deduplicate exact (input, phrase) pairs in place (keeping earliest dict_order: file wins).
	out.kana_sorted = dedup_sorted_indices(out.entries, out.kana_sorted, allocator)
	out.other_sorted = dedup_sorted_indices(out.entries, out.other_sorted, allocator)

	// Recompute source counts after deduplication so duplicates shared with dictionary.toml
	// are never double-counted in macOS or file totals.
	file_dedup := 0
	macos_dedup := 0
	for idx in out.kana_sorted {
		if out.entries[idx].source == .File {
			file_dedup += 1
		} else {
			macos_dedup += 1
		}
	}
	for idx in out.other_sorted {
		if out.entries[idx].source == .File {
			file_dedup += 1
		} else {
			macos_dedup += 1
		}
	}
	out.file_entry_count = file_dedup
	out.macos_entry_count = macos_dedup

	// Transfer `file_buf` ownership only after all allocations succeeded (so on error caller still owns it).
	if out.file_entry_count > 0 {
		out.file_buf = file_buf
	} else if file_buf != nil {
		delete(file_buf, allocator)
	}

	finalize_ok = true
	return out, skipped_file_err_line, skipped_file_err_count, .None
}

// Build an immutable, indexed `User_Dict` snapshot from raw `(input, phrase)` pairs.
// Invalid, overlong, or excess entries (> USER_DICT_MAX_ENTRIES) are skipped safely.
user_dict_build :: proc(
	raw: []User_Dict_Input_Entry,
	version: u64 = 1,
	allocator := context.allocator,
) -> (User_Dict, runtime.Allocator_Error) {
	ud, _, _, err := user_dict_build_combined(nil, nil, raw, version, allocator)
	return ud, err
}

@(private = "file")
user_dict_idx_less :: proc "contextless" (entries: []User_Dict_Entry, a, b: u32) -> bool {
	ea := entries[a]
	eb := entries[b]
	if ea.input != eb.input {
		return ea.input < eb.input
	}
	return ea.dict_order < eb.dict_order
}

@(private = "file")
sort_user_dict_indices :: proc(entries: []User_Dict_Entry, idxs: []u32) {
	n := len(idxs)
	if n <= 1 {
		return
	}
	// Iterative heapsort: guaranteed O(N log N) worst-case, zero recursion, zero extra allocation.
	sift_down :: proc "contextless" (entries: []User_Dict_Entry, arr: []u32, start: int, end: int) {
		root := start
		for {
			child := 2 * root + 1
			if child >= end {
				break
			}
			swap := root
			if user_dict_idx_less(entries, arr[swap], arr[child]) {
				swap = child
			}
			if child + 1 < end && user_dict_idx_less(entries, arr[swap], arr[child + 1]) {
				swap = child + 1
			}
			if swap == root {
				break
			}
			arr[root], arr[swap] = arr[swap], arr[root]
			root = swap
		}
	}
	for start := (n - 2) / 2; start >= 0; start -= 1 {
		sift_down(entries, idxs, start, n)
	}
	for end := n - 1; end > 0; end -= 1 {
		idxs[end], idxs[0] = idxs[0], idxs[end]
		sift_down(entries, idxs, 0, end)
	}
}

@(private = "file")
dedup_sorted_indices :: proc(entries: []User_Dict_Entry, idxs: []u32, allocator: runtime.Allocator) -> []u32 {
	if len(idxs) <= 1 {
		return idxs
	}
	out_n := 0
	for i := 0; i < len(idxs); i += 1 {
		cur := entries[idxs[i]]
		dup := false
		for j := out_n - 1; j >= 0; j -= 1 {
			prev := entries[idxs[j]]
			if prev.input != cur.input {
				break
			}
			if prev.phrase == cur.phrase {
				dup = true
				break
			}
		}
		if !dup {
			idxs[out_n] = idxs[i]
			out_n += 1
		}
	}
	if out_n == len(idxs) {
		return idxs
	}
	shrunk, err := make([]u32, out_n, allocator)
	if err != .None {
		return idxs[:out_n]
	}
	copy(shrunk, idxs[:out_n])
	delete(idxs, allocator)
	return shrunk
}

user_dict_destroy :: proc(ud: ^User_Dict) {
	if ud == nil {
		return
	}
	alloc := ud.allocator
	for &e in ud.entries {
		if e.input_owned && e.input != "" do delete(e.input, alloc)
		if e.phrase_owned && e.phrase != "" do delete(e.phrase, alloc)
	}
	if ud.entries != nil do delete(ud.entries, alloc)
	if ud.kana_sorted != nil do delete(ud.kana_sorted, alloc)
	if ud.other_sorted != nil do delete(ud.other_sorted, alloc)
	if ud.file_buf != nil do delete(ud.file_buf, alloc)
	ud^ = User_Dict{}
}

// Lower-bound binary search: first index `i` in `idxs` with `entries[idxs[i]].input >= prefix`.
@(private = "file")
lower_bound_input :: proc "contextless" (entries: []User_Dict_Entry, idxs: []u32, prefix: string) -> int {
	lo := 0
	hi := len(idxs)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if entries[idxs[mid]].input < prefix {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo
}

// True iff pending romaji bytes `pend` can begin a romaji rule whose first emitted kana is `next_r`.
@(private = "package")
pending_romaji_matches_kana :: proc(
	kana_rules: []kana.Rule,
	kana_pool: []u8,
	pend: []u8,
	next_r: rune,
) -> bool {
	plen := len(pend)
	if plen == 0 || plen > int(kana.MAX_PENDING) {
		return true
	}
	pbuf: [kana.MAX_PENDING]u8
	for i in 0 ..< plen {
		b := pend[i]
		if b >= 'A' && b <= 'Z' {
			b += 'a' - 'A'
		}
		pbuf[i] = b
	}
	if plen == 1 && pbuf[0] == 'n' && next_r == 'ん' {
		return true
	}
	for r in kana_rules {
		if int(r.in_len) < plen {
			continue
		}
		match := true
		for i in 0 ..< plen {
			if r.input[i] != pbuf[i] {
				match = false
				break
			}
		}
		if !match {
			continue
		}
		if u64(r.out_off) + u64(r.out_len) > u64(len(kana_pool)) {
			continue
		}
		out_str := string(kana_pool[r.out_off : r.out_off + u32(r.out_len)])
		first_r, w := utf8.decode_rune_in_string(out_str)
		if w > 0 && first_r == next_r {
			return true
		}
	}
	return false
}

// Find the single best user-dictionary prediction for `(kind, prefix, pending_romaji)`.
// Rules:
// - Never returns entries whose phrase contains line breaks (`has_line_break`).
// - Exact input matches at any length (>= 1 rune) when `pending_romaji` is empty.
// - Prefix matches require `pref_runes >= 2` (and if `pending_romaji` is non-empty for `.Kana`,
//   the next kana after `prefix` must be producible from `pending_romaji`).
// - Ranking: exact input first (`rem_runes == 0`), then shortest remaining input (`rem_runes` asc),
//   then dictionary order (`dict_order` asc).
user_dict_find_best_prediction :: proc(
	ud: ^User_Dict,
	kind: User_Dict_Kind,
	prefix: string,
	pending_romaji: []u8 = nil,
	kana_rules: []kana.Rule = nil,
	kana_pool: []u8 = nil,
) -> (best: ^User_Dict_Entry, rem_runes: u16, is_exact: bool, ok: bool) {
	if ud == nil || len(prefix) == 0 {
		return nil, 0, false, false
	}
	idxs := ud.kana_sorted if kind == .Kana else ud.other_sorted
	if len(idxs) == 0 {
		return nil, 0, false, false
	}
	pref_runes := utf8.rune_count_in_string(prefix)
	if pref_runes <= 0 {
		return nil, 0, false, false
	}
	has_pend := kind == .Kana && len(pending_romaji) > 0
	if has_pend && pref_runes < USER_DICT_MIN_PREFIX_RUNES {
		return nil, 0, false, false
	}

	lo := lower_bound_input(ud.entries, idxs, prefix)
	for i := lo; i < len(idxs); i += 1 {
		e := &ud.entries[idxs[i]]
		if !strings.has_prefix(e.input, prefix) {
			break
		}
		if e.has_line_break {
			continue
		}
		exact := !has_pend && len(e.input) == len(prefix)
		if !exact {
			if pref_runes < USER_DICT_MIN_PREFIX_RUNES {
				continue
			}
			if len(e.input) <= len(prefix) {
				continue
			}
			if has_pend {
				rem_str := e.input[len(prefix):]
				next_r, nw := utf8.decode_rune_in_string(rem_str)
				if nw <= 0 || !pending_romaji_matches_kana(kana_rules, kana_pool, pending_romaji, next_r) {
					continue
				}
			}
		}
		rem := u16(max(int(e.input_runes) - pref_runes, 0))
		if !ok || rem < rem_runes || (rem == rem_runes && e.dict_order < best.dict_order) {
			best = e
			rem_runes = rem
			is_exact = exact
			ok = true
		}
	}
	return best, rem_runes, is_exact, ok
}

// Collect all exact-input user-dictionary entries for `(kind, exact_input)` in original
// dictionary order (`dict_order` ascending), up to `len(out)`.
user_dict_find_exact :: proc(
	ud: ^User_Dict,
	kind: User_Dict_Kind,
	exact_input: string,
	out: []^User_Dict_Entry,
) -> int {
	if ud == nil || len(exact_input) == 0 || len(out) == 0 {
		return 0
	}
	idxs := ud.kana_sorted if kind == .Kana else ud.other_sorted
	if len(idxs) == 0 {
		return 0
	}
	lo := lower_bound_input(ud.entries, idxs, exact_input)
	n := 0
	for i := lo; i < len(idxs) && n < len(out); i += 1 {
		e := &ud.entries[idxs[i]]
		if e.input != exact_input {
			break
		}
		out[n] = e
		n += 1
	}
	if n > 1 {
		slice.sort_by(out[:n], proc(a, b: ^User_Dict_Entry) -> bool {
			return a.dict_order < b.dict_order
		})
	}
	return n
}
