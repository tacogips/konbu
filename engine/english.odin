package engine

// Only the current, uninterrupted Latin word can be previewed. Keep the
// engine's Japanese reading, segmentation and pending romaji intact.
English_Word :: struct {
	letters: [48]u8,
	reading: [48]u16,
	pending: [48]u8,
	count:   int,
	visible: bool,
}

@(private = "package")
english_after_edit :: proc(s: ^Session, key: Key, fresh: bool, out: ^Step_Output) {
	w := &s.english
	if s.english_lookup == nil || !s.comp.live || s.comp.secure || s.comp.escaped ||
	   (s.comp.mode != .Edit && s.comp.mode != .Empty) || out.pass || s.comp.pending_insert > 0 ||
	   len(out.marked) == 0 || out.prefix_committed {
		w^ = {}
		return
	}
	if fresh || out.started_new_composition {
		w^ = {}
	} else if w.count == 0 {
		// Never replace a Japanese prefix with only the letters at the end.
		return
	}
	if key.kind == .Backspace {
		// One Japanese deletion may remove more than one romaji keystroke.
		for w.count > 0 {
			w.count -= 1
			w.letters[w.count] = 0
			if w.count == 0 {
				w^ = {}
				return
			}
			i := w.count - 1
			if w.reading[i] == s.comp.reading && w.pending[i] == s.kana_state.pending_len do break
		}
	} else {
		c := key.latin
		if w.count >= len(w.letters) || !((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')) {
			w^ = {}
			return
		}
		w.letters[w.count] = c
		w.reading[w.count] = s.comp.reading
		w.pending[w.count] = s.kana_state.pending_len
		w.count += 1
	}
	word := string(w.letters[:w.count])
	w.visible = w.count >= 3 && s.english_lookup(word)
	if w.visible do out.marked = word
}
