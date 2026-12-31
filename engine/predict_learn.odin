package engine

import "base:runtime"
import "core:encoding/endian"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sys/posix"
import "core:time"
import "core:unicode/utf8"

// Count-only own learning store for word prediction.
// Stores counts of chosen Japanese (reading, surface) pairs and chosen English words.
// Indexed by open-addressed hash table (O(1) exact lookup) and first-kana / first-letter
// intrusive prefix buckets so lookups never scan the full store per dictionary entry.
// Writes no typed text, sentences, or context to logs or files; optional persistence
// stores only chosen word counts in a compact binary file with owner-only permissions (0600).

PREDICT_LEARN_MAX_WORDS   :: 4096
PREDICT_LEARN_MAX_ENGLISH :: 1024
PREDICT_LEARN_HASH_CAP    :: 8192 // power of two >= 2 * PREDICT_LEARN_MAX_WORDS
PREDICT_LEARN_FILE_MAGIC  :: u32(0x314C424B) // "KBL1" little-endian
PREDICT_LEARN_FILE_VER    :: u32(1)
PREDICT_LEARN_MAX_FILE    :: 2 * 1024 * 1024 // 2 MiB hard upper bound on load

Learned_Word :: struct {
	reading:        string, // owned
	surface:        string, // owned
	count:          u32,
	last_seq:       u64,
	next_in_bucket: i32, // intrusive prefix-bucket chain (-1 = end)
}

Learned_English :: struct {
	lower:          string, // owned ASCII lowercase lookup key
	surface:        string, // owned surface preserving user's chosen case
	count:          u32,
	last_seq:       u64,
	next_in_bucket: i32, // intrusive first-letter bucket chain (-1 = end)
}

Learned_Hit :: struct {
	reading:  string, // borrows from `Predict_Learning` until next mutation
	surface:  string, // borrows from `Predict_Learning` until next mutation
	count:    u32,
	last_seq: u64,
}

Predict_Learning :: struct {
	allocator:    runtime.Allocator,
	words:        [dynamic]Learned_Word,
	english:      [dynamic]Learned_English,
	// Open-addressed hash table for O(1) (reading, surface) lookup in `words`.
	// Slot values: 0 = empty, >0 = 1-based index into `words`. Lazily allocated on first word.
	word_hash:    []i32,
	// Intrusive prefix buckets: 0 = non-hiragana, 1..87 = first encoded hiragana byte of reading.
	word_buckets: [PREDICT_KANA_ALPHABET + 1]i32,
	// Intrusive first-letter buckets for English: 0..25 = 'a'..'z', 26 = other.
	eng_buckets:  [27]i32,
	seq:          u64,
	dirty:        bool,
}

@(private = "file")
word_pair_hash :: proc "contextless" (reading: string, surface: string) -> u64 {
	h := u64(14695981039346656037)
	for i in 0 ..< len(reading) {
		h ~= u64(reading[i])
		h *= 1099511628211
	}
	h ~= 0xFF
	h *= 1099511628211
	for i in 0 ..< len(surface) {
		h ~= u64(surface[i])
		h *= 1099511628211
	}
	return h
}

@(private = "file")
reading_bucket_idx :: proc "contextless" (reading: string) -> int {
	if len(reading) == 0 {
		return 0
	}
	r, w := utf8.decode_rune_in_string(reading)
	if w <= 0 {
		return 0
	}
	if r >= 0x3041 && r <= 0x3096 {
		return int(r - 0x3041 + 1)
	}
	if r == 0x30FC {
		return 87
	}
	return 0
}

@(private = "file")
eng_bucket_idx :: proc "contextless" (lower: string) -> int {
	if len(lower) == 0 {
		return 26
	}
	b := lower[0]
	if b >= 'a' && b <= 'z' {
		return int(b - 'a')
	}
	return 26
}

@(private = "file")
reset_word_buckets :: proc(l: ^Predict_Learning) {
	for i in 0 ..< len(l.word_buckets) {
		l.word_buckets[i] = -1
	}
}

@(private = "file")
reset_eng_buckets :: proc(l: ^Predict_Learning) {
	for i in 0 ..< len(l.eng_buckets) {
		l.eng_buckets[i] = -1
	}
}

@(private = "file")
ensure_word_hash :: proc(l: ^Predict_Learning) -> bool {
	if len(l.word_hash) == PREDICT_LEARN_HASH_CAP {
		return true
	}
	tbl, err := make([]i32, PREDICT_LEARN_HASH_CAP, l.allocator)
	if err != .None {
		return false
	}
	l.word_hash = tbl
	return true
}

@(private = "file")
word_hash_insert :: proc(l: ^Predict_Learning, idx: int) {
	if len(l.word_hash) != PREDICT_LEARN_HASH_CAP || idx < 0 || idx >= len(l.words) {
		return
	}
	mask := u64(PREDICT_LEARN_HASH_CAP - 1)
	slot := word_pair_hash(l.words[idx].reading, l.words[idx].surface) & mask
	for _ in 0 ..< PREDICT_LEARN_HASH_CAP {
		if l.word_hash[slot] == 0 {
			l.word_hash[slot] = i32(idx + 1)
			return
		}
		slot = (slot + 1) & mask
	}
}

@(private = "file")
word_hash_find :: proc(l: ^Predict_Learning, reading: string, surface: string) -> int {
	if l == nil || len(l.word_hash) != PREDICT_LEARN_HASH_CAP || len(l.words) == 0 {
		return -1
	}
	mask := u64(PREDICT_LEARN_HASH_CAP - 1)
	slot := word_pair_hash(reading, surface) & mask
	for _ in 0 ..< PREDICT_LEARN_HASH_CAP {
		v := l.word_hash[slot]
		if v == 0 {
			return -1
		}
		idx := int(v - 1)
		if idx >= 0 && idx < len(l.words) {
			w := l.words[idx]
			if w.reading == reading && w.surface == surface {
				return idx
			}
		}
		slot = (slot + 1) & mask
	}
	return -1
}

@(private = "file")
rebuild_word_indices :: proc(l: ^Predict_Learning) {
	reset_word_buckets(l)
	if len(l.word_hash) == PREDICT_LEARN_HASH_CAP {
		for i in 0 ..< len(l.word_hash) {
			l.word_hash[i] = 0
		}
	}
	for &w, i in l.words {
		b := reading_bucket_idx(w.reading)
		w.next_in_bucket = l.word_buckets[b]
		l.word_buckets[b] = i32(i)
		word_hash_insert(l, i)
	}
}

@(private = "file")
rebuild_eng_indices :: proc(l: ^Predict_Learning) {
	reset_eng_buckets(l)
	for &e, i in l.english {
		b := eng_bucket_idx(e.lower)
		e.next_in_bucket = l.eng_buckets[b]
		l.eng_buckets[b] = i32(i)
	}
}

predict_learning_init :: proc(allocator := context.allocator) -> Predict_Learning {
	l := Predict_Learning{
		allocator = allocator,
		words     = make([dynamic]Learned_Word, 0, 64, allocator),
		english   = make([dynamic]Learned_English, 0, 32, allocator),
	}
	reset_word_buckets(&l)
	reset_eng_buckets(&l)
	return l
}

predict_learning_clear :: proc(l: ^Predict_Learning) {
	if l == nil {
		return
	}
	for &w in l.words {
		if w.reading != "" do delete(w.reading, l.allocator)
		if w.surface != "" do delete(w.surface, l.allocator)
	}
	clear(&l.words)
	if len(l.word_hash) > 0 {
		for i in 0 ..< len(l.word_hash) {
			l.word_hash[i] = 0
		}
	}
	reset_word_buckets(l)
	for &e in l.english {
		if e.lower != "" do delete(e.lower, l.allocator)
		if e.surface != "" do delete(e.surface, l.allocator)
	}
	clear(&l.english)
	reset_eng_buckets(l)
	l.seq = 0
	l.dirty = false
}

predict_learning_destroy :: proc(l: ^Predict_Learning) {
	if l == nil {
		return
	}
	predict_learning_clear(l)
	if l.word_hash != nil {
		delete(l.word_hash, l.allocator)
	}
	delete(l.words)
	delete(l.english)
	l^ = Predict_Learning{}
}

// Record a chosen Japanese (reading, surface) word by incrementing its count.
predict_learning_record_word :: proc(l: ^Predict_Learning, reading: string, surface: string) -> bool {
	if l == nil || len(reading) == 0 || len(surface) == 0 ||
	   len(reading) > 255 || len(surface) > 255 ||
	   !utf8.valid_string(reading) || !utf8.valid_string(surface) {
		return false
	}
	if !ensure_word_hash(l) {
		return false
	}
	l.seq += 1
	if existing := word_hash_find(l, reading, surface); existing >= 0 {
		w := &l.words[existing]
		if w.count < max(u32) {
			w.count += 1
		}
		w.last_seq = l.seq
		l.dirty = true
		return true
	}
	if len(l.words) >= PREDICT_LEARN_MAX_WORDS {
		// Evict entry with smallest (count, last_seq).
		evict := 0
		for i in 1 ..< len(l.words) {
			if l.words[i].count < l.words[evict].count ||
			   (l.words[i].count == l.words[evict].count && l.words[i].last_seq < l.words[evict].last_seq) {
				evict = i
			}
		}
		rd_new, rerr := strings.clone(reading, l.allocator)
		if rerr != .None { return false }
		sf_new, serr := strings.clone(surface, l.allocator)
		if serr != .None {
			delete(rd_new, l.allocator)
			return false
		}
		delete(l.words[evict].reading, l.allocator)
		delete(l.words[evict].surface, l.allocator)
		l.words[evict] = Learned_Word{
			reading        = rd_new,
			surface        = sf_new,
			count          = 1,
			last_seq       = l.seq,
			next_in_bucket = -1,
		}
		rebuild_word_indices(l)
		l.dirty = true
		return true
	}

	if rerr := reserve(&l.words, len(l.words) + 1); rerr != .None {
		return false
	}
	rd_new, rerr := strings.clone(reading, l.allocator)
	if rerr != .None { return false }
	sf_new, serr := strings.clone(surface, l.allocator)
	if serr != .None {
		delete(rd_new, l.allocator)
		return false
	}
	idx := len(l.words)
	b := reading_bucket_idx(rd_new)
	_, aerr := append(&l.words, Learned_Word{
		reading        = rd_new,
		surface        = sf_new,
		count          = 1,
		last_seq       = l.seq,
		next_in_bucket = l.word_buckets[b],
	})
	if aerr != .None {
		delete(rd_new, l.allocator)
		delete(sf_new, l.allocator)
		return false
	}
	l.word_buckets[b] = i32(idx)
	word_hash_insert(l, idx)
	l.dirty = true
	return true
}

@(private = "file")
is_learnable_english_word :: proc(word: string) -> bool {
	if len(word) < 2 || len(word) > 64 {
		return false
	}
	letters := 0
	for i in 0 ..< len(word) {
		b := word[i]
		if (b >= 'A' && b <= 'Z') || (b >= 'a' && b <= 'z') {
			letters += 1
		} else if (b >= '0' && b <= '9') || b == '-' || b == '_' || b == '\'' || b == '.' {
			// Allowed inside technical/English words.
		} else {
			return false
		}
	}
	return letters >= 2
}

@(private = "file")
ascii_lower_into :: proc(s: string, buf: []u8) -> (string, bool) {
	if len(s) > len(buf) {
		return "", false
	}
	for i in 0 ..< len(s) {
		b := s[i]
		if b >= 'A' && b <= 'Z' {
			b += 'a' - 'A'
		}
		buf[i] = b
	}
	return string(buf[:len(s)]), true
}

// Record a chosen English word (from user's own learning only).
predict_learning_record_english :: proc(l: ^Predict_Learning, word: string) -> bool {
	if l == nil || !is_learnable_english_word(word) {
		return false
	}
	low_buf: [64]u8
	low_str, lok := ascii_lower_into(word, low_buf[:])
	if !lok {
		return false
	}
	l.seq += 1
	b := eng_bucket_idx(low_str)
	for cur := l.eng_buckets[b]; cur >= 0; cur = l.english[cur].next_in_bucket {
		e := &l.english[cur]
		if e.surface == word {
			if e.count < max(u32) {
				e.count += 1
			}
			e.last_seq = l.seq
			l.dirty = true
			return true
		}
	}
	if len(l.english) >= PREDICT_LEARN_MAX_ENGLISH {
		evict := 0
		for i in 1 ..< len(l.english) {
			if l.english[i].count < l.english[evict].count ||
			   (l.english[i].count == l.english[evict].count && l.english[i].last_seq < l.english[evict].last_seq) {
				evict = i
			}
		}
		lo_new, lerr := strings.clone(low_str, l.allocator)
		if lerr != .None { return false }
		sf_new, serr := strings.clone(word, l.allocator)
		if serr != .None {
			delete(lo_new, l.allocator)
			return false
		}
		delete(l.english[evict].lower, l.allocator)
		delete(l.english[evict].surface, l.allocator)
		l.english[evict] = Learned_English{
			lower          = lo_new,
			surface        = sf_new,
			count          = 1,
			last_seq       = l.seq,
			next_in_bucket = -1,
		}
		rebuild_eng_indices(l)
		l.dirty = true
		return true
	}

	if rerr := reserve(&l.english, len(l.english) + 1); rerr != .None {
		return false
	}
	lo_new, lerr := strings.clone(low_str, l.allocator)
	if lerr != .None { return false }
	sf_new, serr := strings.clone(word, l.allocator)
	if serr != .None {
		delete(lo_new, l.allocator)
		return false
	}
	idx := len(l.english)
	_, aerr := append(&l.english, Learned_English{
		lower          = lo_new,
		surface        = sf_new,
		count          = 1,
		last_seq       = l.seq,
		next_in_bucket = l.eng_buckets[b],
	})
	if aerr != .None {
		delete(lo_new, l.allocator)
		delete(sf_new, l.allocator)
		return false
	}
	l.eng_buckets[b] = i32(idx)
	l.dirty = true
	return true
}

@(private = "file")
insert_learned_hit :: proc(out: []Learned_Hit, count: ^int, hit: Learned_Hit) {
	n := count^
	cap := len(out)
	// Deduplicate by surface, keeping max count / recency.
	for i in 0 ..< n {
		if out[i].surface == hit.surface {
			if hit.count > out[i].count || (hit.count == out[i].count && hit.last_seq > out[i].last_seq) {
				out[i] = hit
				for j := i; j > 0 && (out[j].count > out[j - 1].count ||
				    (out[j].count == out[j - 1].count && out[j].last_seq > out[j - 1].last_seq)); j -= 1 {
					out[j], out[j - 1] = out[j - 1], out[j]
				}
			}
			return
		}
	}
	if n >= cap {
		last := out[cap - 1]
		if hit.count < last.count || (hit.count == last.count && hit.last_seq <= last.last_seq) {
			return
		}
	}
	pos := n
	if pos >= cap {
		pos = cap - 1
	} else {
		count^ = n + 1
	}
	for pos > 0 && (hit.count > out[pos - 1].count ||
	    (hit.count == out[pos - 1].count && hit.last_seq > out[pos - 1].last_seq)) {
		out[pos] = out[pos - 1]
		pos -= 1
	}
	out[pos] = hit
}

// O(1) exact learned count lookup for a (reading, surface) pair (0 if unseen).
predict_learning_word_count :: proc(l: ^Predict_Learning, reading: string, surface: string) -> u32 {
	if l == nil || len(reading) == 0 || len(surface) == 0 {
		return 0
	}
	idx := word_hash_find(l, reading, surface)
	if idx < 0 {
		return 0
	}
	return l.words[idx].count
}

// Query learned Japanese words whose reading strictly begins with `reading_prefix`
// (and whose next kana matches `pending_mask` when `has_pending`).
// Scans only the matching first-kana prefix bucket.
predict_learning_query_reading :: proc(
	l: ^Predict_Learning,
	reading_prefix: string,
	pending_mask: ^[PREDICT_KANA_ALPHABET + 1]bool,
	has_pending: bool,
	out: []Learned_Hit,
) -> int {
	if l == nil || len(reading_prefix) == 0 || len(out) == 0 || len(l.words) == 0 {
		return 0
	}
	b := reading_bucket_idx(reading_prefix)
	count := 0
	for cur := l.word_buckets[b]; cur >= 0; cur = l.words[cur].next_in_bucket {
		w := l.words[cur]
		if len(w.reading) <= len(reading_prefix) || !strings.has_prefix(w.reading, reading_prefix) {
			continue
		}
		if has_pending {
			next_r, rw := utf8.decode_rune_in_string(w.reading[len(reading_prefix):])
			if rw <= 0 {
				continue
			}
			enc_b: u8 = 0
			if next_r >= 0x3041 && next_r <= 0x3096 {
				enc_b = u8(next_r - 0x3041 + 1)
			} else if next_r == 0x30FC {
				enc_b = 87
			}
			if enc_b < 1 || enc_b > PREDICT_KANA_ALPHABET || !pending_mask[enc_b] {
				continue
			}
		}
		insert_learned_hit(out, &count, Learned_Hit{
			reading  = w.reading,
			surface  = w.surface,
			count    = w.count,
			last_seq = w.last_seq,
		})
	}
	return count
}

// Query learned English words whose letters strictly begin with `typed_letters` (case-insensitive).
// Only returns words from own learning (never an English dictionary).
predict_learning_query_english :: proc(
	l: ^Predict_Learning,
	typed_letters: string,
	out: []Learned_Hit,
) -> int {
	if l == nil || len(typed_letters) == 0 || len(typed_letters) > 64 || len(out) == 0 || len(l.english) == 0 {
		return 0
	}
	low_buf: [64]u8
	low_pref, lok := ascii_lower_into(typed_letters, low_buf[:])
	if !lok {
		return 0
	}
	// Require all characters of `typed_letters` to be ASCII word characters and contain >= 1 letter.
	has_letter := false
	for i in 0 ..< len(low_pref) {
		b := low_pref[i]
		if b >= 'a' && b <= 'z' {
			has_letter = true
		} else if (b >= '0' && b <= '9') || b == '-' || b == '_' || b == '\'' || b == '.' {
			// ok
		} else {
			return 0
		}
	}
	if !has_letter {
		return 0
	}
	b := eng_bucket_idx(low_pref)
	count := 0
	for cur := l.eng_buckets[b]; cur >= 0; cur = l.english[cur].next_in_bucket {
		e := l.english[cur]
		if len(e.lower) <= len(low_pref) || !strings.has_prefix(e.lower, low_pref) {
			continue
		}
		insert_learned_hit(out, &count, Learned_Hit{
			reading  = e.lower,
			surface  = e.surface,
			count    = e.count,
			last_seq = e.last_seq,
		})
	}
	return count
}

// ---- Privacy-safe persistent count-only storage (TASK point 7) -------------------------

@(private = "file")
append_u16_le :: proc(buf: ^[dynamic]u8, v: u16) -> bool {
	b: [2]u8
	endian.unchecked_put_u16le(b[:], v)
	_, err := append(buf, ..b[:])
	return err == .None
}

@(private = "file")
append_u32_le :: proc(buf: ^[dynamic]u8, v: u32) -> bool {
	b: [4]u8
	endian.unchecked_put_u32le(b[:], v)
	_, err := append(buf, ..b[:])
	return err == .None
}

@(private = "file")
append_u64_le :: proc(buf: ^[dynamic]u8, v: u64) -> bool {
	b: [8]u8
	endian.unchecked_put_u64le(b[:], v)
	_, err := append(buf, ..b[:])
	return err == .None
}

@(private = "file")
write_all_fd :: proc(fd: posix.FD, bytes: []u8) -> bool {
	off := 0
	for off < len(bytes) {
		rem := len(bytes) - off
		n := posix.write(fd, raw_data(bytes[off:]), uint(rem))
		if n < 0 {
			if posix.errno() == .EINTR {
				continue
			}
			return false
		}
		if n == 0 {
			return false
		}
		off += int(n)
	}
	return true
}

// Atomically persist count-only chosen-word learning to `path` with owner-only (0600) permissions.
// Refuses paths containing NUL or pointing to symlinks. Stores ONLY chosen word counts.
predict_learning_save :: proc(l: ^Predict_Learning, path: string) -> bool {
	if l == nil || len(path) == 0 || strings.index_byte(path, 0) >= 0 {
		return false
	}
	alloc := l.allocator
	if alloc.procedure == nil {
		alloc = context.allocator
	}

	cpath, cerr := strings.clone_to_cstring(path, alloc)
	if cerr != .None {
		return false
	}
	defer delete(cpath, alloc)

	// Refuse symlink target.
	lst: posix.stat_t
	if posix.lstat(cpath, &lst) == .OK && posix.S_ISLNK(lst.st_mode) {
		return false
	}

	dir := filepath.dir(path)
	if len(dir) > 0 && dir != "." {
		merr := os.make_directory_all(dir)
		if merr != nil && merr != os.General_Error.Exist {
			return false
		}
	}

	// Serialize header + word entries + English entries.
	buf, berr := make([dynamic]u8, 0, 24 + len(l.words) * 32 + len(l.english) * 24, alloc)
	if berr != .None {
		return false
	}
	defer delete(buf)

	if !append_u32_le(&buf, PREDICT_LEARN_FILE_MAGIC) ||
	   !append_u32_le(&buf, PREDICT_LEARN_FILE_VER) ||
	   !append_u64_le(&buf, l.seq) ||
	   !append_u32_le(&buf, u32(len(l.words))) ||
	   !append_u32_le(&buf, u32(len(l.english))) {
		return false
	}
	for w in l.words {
		if len(w.reading) > 255 || len(w.surface) > 255 {
			continue
		}
		if !append_u16_le(&buf, u16(len(w.reading))) ||
		   !append_u16_le(&buf, u16(len(w.surface))) ||
		   !append_u32_le(&buf, w.count) ||
		   !append_u64_le(&buf, w.last_seq) {
			return false
		}
		if _, aerr := append(&buf, ..transmute([]u8)w.reading); aerr != .None { return false }
		if _, aerr := append(&buf, ..transmute([]u8)w.surface); aerr != .None { return false }
	}
	for e in l.english {
		if len(e.surface) > 64 {
			continue
		}
		if !append_u16_le(&buf, u16(len(e.surface))) ||
		   !append_u32_le(&buf, e.count) ||
		   !append_u64_le(&buf, e.last_seq) {
			return false
		}
		if _, aerr := append(&buf, ..transmute([]u8)e.surface); aerr != .None { return false }
	}

	pid := posix.getpid()
	tick := time.tick_now()._nsec
	for attempt in 0 ..< 16 {
		tmp_name := fmt.aprintf(".predict_learning.tmp.%d.%d.%d", pid, tick, attempt, allocator = alloc)
		defer delete(tmp_name, alloc)
		tmp_path, jerr := filepath.join({dir, tmp_name}, alloc)
		if jerr != nil {
			return false
		}
		defer delete(tmp_path, alloc)
		ctmp, tcerr := strings.clone_to_cstring(tmp_path, alloc)
		if tcerr != .None {
			return false
		}
		defer delete(ctmp, alloc)

		fd := posix.open(ctmp, {.WRONLY, .CREAT, .EXCL}, {.IRUSR, .IWUSR})
		if fd < 0 {
			if posix.errno() == .EEXIST {
				continue
			}
			return false
		}
		w_ok := write_all_fd(fd, buf[:])
		s_ok := w_ok && (posix.fsync(fd) == .OK)
		c_ok := posix.close(fd) == .OK
		if !w_ok || !s_ok || !c_ok {
			_ = posix.unlink(ctmp)
			return false
		}
		if posix.rename(ctmp, cpath) != 0 {
			_ = posix.unlink(ctmp)
			return false
		}
		l.dirty = false
		return true
	}
	return false
}

// Load persisted count-only chosen-word learning from `path`.
// Refuses symlinks, directories, oversized or malformed files, and leaves `l` cleanly unchanged on failure.
predict_learning_load :: proc(l: ^Predict_Learning, path: string) -> bool {
	if l == nil || len(path) == 0 || strings.index_byte(path, 0) >= 0 {
		return false
	}
	alloc := l.allocator
	if alloc.procedure == nil {
		alloc = context.allocator
	}
	cpath, cerr := strings.clone_to_cstring(path, alloc)
	if cerr != .None {
		return false
	}
	defer delete(cpath, alloc)

	lst: posix.stat_t
	if posix.lstat(cpath, &lst) != .OK || !posix.S_ISREG(lst.st_mode) {
		return false
	}
	if lst.st_size < 24 || lst.st_size > PREDICT_LEARN_MAX_FILE {
		return false
	}

	fd: posix.FD = -1
	for {
		fd = posix.open(cpath, {.NOFOLLOW})
		if fd < 0 && posix.errno() == .EINTR {
			continue
		}
		break
	}
	if fd < 0 {
		return false
	}
	defer _ = posix.close(fd)

	st: posix.stat_t
	if posix.fstat(fd, &st) != .OK || !posix.S_ISREG(st.st_mode) || st.st_size < 24 || st.st_size > PREDICT_LEARN_MAX_FILE {
		return false
	}

	data, derr := make([]u8, int(st.st_size), alloc)
	if derr != .None {
		return false
	}
	defer delete(data, alloc)

	got := 0
	for got < len(data) {
		rem := len(data) - got
		n := posix.read(fd, raw_data(data[got:]), uint(rem))
		if n < 0 {
			if posix.errno() == .EINTR {
				continue
			}
			return false
		}
		if n == 0 {
			break
		}
		got += int(n)
	}
	if got != len(data) {
		return false
	}

	magic := endian.unchecked_get_u32le(data[0:4])
	ver := endian.unchecked_get_u32le(data[4:8])
	if magic != PREDICT_LEARN_FILE_MAGIC || ver != PREDICT_LEARN_FILE_VER {
		return false
	}
	file_seq := endian.unchecked_get_u64le(data[8:16])
	n_words := endian.unchecked_get_u32le(data[16:20])
	n_eng := endian.unchecked_get_u32le(data[20:24])
	if n_words > PREDICT_LEARN_MAX_WORDS || n_eng > PREDICT_LEARN_MAX_ENGLISH {
		return false
	}

	// Parse into a fresh temporary store so any corrupt payload leaves `l` untouched.
	tmp := predict_learning_init(alloc)
	published := false
	defer if !published {
		predict_learning_destroy(&tmp)
	}
	if n_words > 0 && !ensure_word_hash(&tmp) {
		return false
	}
	if reserve(&tmp.words, int(n_words)) != .None {
		return false
	}
	if reserve(&tmp.english, int(n_eng)) != .None {
		return false
	}

	pos := 24
	max_seq := file_seq
	for _ in u32(0) ..< n_words {
		if pos + 16 > len(data) { return false }
		rlen := int(endian.unchecked_get_u16le(data[pos : pos + 2]))
		slen := int(endian.unchecked_get_u16le(data[pos + 2 : pos + 4]))
		cnt := endian.unchecked_get_u32le(data[pos + 4 : pos + 8])
		lseq := endian.unchecked_get_u64le(data[pos + 8 : pos + 16])
		pos += 16
		if rlen == 0 || slen == 0 || rlen > 255 || slen > 255 || pos + rlen + slen > len(data) {
			return false
		}
		rd := string(data[pos : pos + rlen])
		pos += rlen
		sf := string(data[pos : pos + slen])
		pos += slen
		if !utf8.valid_string(rd) || !utf8.valid_string(sf) || cnt == 0 {
			return false
		}
		if word_hash_find(&tmp, rd, sf) >= 0 {
			continue
		}
		rd_c, rerr := strings.clone(rd, alloc)
		if rerr != .None { return false }
		sf_c, serr := strings.clone(sf, alloc)
		if serr != .None {
			delete(rd_c, alloc)
			return false
		}
		idx := len(tmp.words)
		b := reading_bucket_idx(rd_c)
		_, aerr := append(&tmp.words, Learned_Word{
			reading        = rd_c,
			surface        = sf_c,
			count          = cnt,
			last_seq       = lseq,
			next_in_bucket = tmp.word_buckets[b],
		})
		if aerr != .None {
			delete(rd_c, alloc)
			delete(sf_c, alloc)
			return false
		}
		tmp.word_buckets[b] = i32(idx)
		word_hash_insert(&tmp, idx)
		if lseq > max_seq { max_seq = lseq }
	}

	low_buf: [64]u8
	for _ in u32(0) ..< n_eng {
		if pos + 14 > len(data) { return false }
		slen := int(endian.unchecked_get_u16le(data[pos : pos + 2]))
		cnt := endian.unchecked_get_u32le(data[pos + 2 : pos + 6])
		lseq := endian.unchecked_get_u64le(data[pos + 6 : pos + 14])
		pos += 14
		if slen < 2 || slen > 64 || pos + slen > len(data) {
			return false
		}
		sf := string(data[pos : pos + slen])
		pos += slen
		if !is_learnable_english_word(sf) || cnt == 0 {
			return false
		}
		low_str, lok := ascii_lower_into(sf, low_buf[:])
		if !lok { return false }
		b := eng_bucket_idx(low_str)
		dup := false
		for cur := tmp.eng_buckets[b]; cur >= 0; cur = tmp.english[cur].next_in_bucket {
			if tmp.english[cur].surface == sf {
				dup = true
				break
			}
		}
		if dup {
			continue
		}
		lo_c, lerr := strings.clone(low_str, alloc)
		if lerr != .None { return false }
		sf_c, serr := strings.clone(sf, alloc)
		if serr != .None {
			delete(lo_c, alloc)
			return false
		}
		idx := len(tmp.english)
		_, aerr := append(&tmp.english, Learned_English{
			lower          = lo_c,
			surface        = sf_c,
			count          = cnt,
			last_seq       = lseq,
			next_in_bucket = tmp.eng_buckets[b],
		})
		if aerr != .None {
			delete(lo_c, alloc)
			delete(sf_c, alloc)
			return false
		}
		tmp.eng_buckets[b] = i32(idx)
		if lseq > max_seq { max_seq = lseq }
	}
	if pos != len(data) {
		return false
	}
	tmp.seq = max_seq
	tmp.dirty = false

	predict_learning_destroy(l)
	l^ = tmp
	published = true
	return true
}
