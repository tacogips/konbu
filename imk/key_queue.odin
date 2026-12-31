package imk

import "core:unicode/utf8"
import "konbu:core/kana"
import kq "konbu:core/keyqueue"
import "konbu:engine"
import "konbu:settings"

// macOS virtual key codes (HIToolbox/Events.h).
KEYCODE_A             :: u16(0x00)
KEYCODE_Z             :: u16(0x06)
KEYCODE_RIGHT_BRACKET :: u16(0x1E)
KEYCODE_LEFT_BRACKET  :: u16(0x21)
KEYCODE_QUOTE         :: u16(0x27)
KEYCODE_BACKSLASH     :: u16(0x2A)
KEYCODE_SLASH         :: u16(0x2C)
KEYCODE_JIS_YEN       :: u16(0x5D)
KEYCODE_JIS_UNDER     :: u16(0x5E)
KEYCODE_R             :: u16(0x0F)
KEYCODE_H             :: u16(0x04)
KEYCODE_F             :: u16(0x03)
KEYCODE_G             :: u16(0x05)
KEYCODE_B             :: u16(0x0B)
KEYCODE_P             :: u16(0x23)
KEYCODE_N             :: u16(0x2D)
KEYCODE_J             :: u16(0x26)
KEYCODE_K             :: u16(0x28)
KEYCODE_RETURN        :: u16(0x24)
KEYCODE_TAB           :: u16(0x30)
KEYCODE_SPACE         :: u16(0x31)
KEYCODE_DELETE        :: u16(0x33)
KEYCODE_ESCAPE        :: u16(0x35)
KEYCODE_ENTER_PAD     :: u16(0x4C)
KEYCODE_JIS_EISU      :: u16(0x66)
KEYCODE_JIS_KANA      :: u16(0x68)
KEYCODE_PAGE_UP       :: u16(0x74)
KEYCODE_PAGE_DOWN     :: u16(0x79)
KEYCODE_LEFT          :: u16(0x7B)
KEYCODE_RIGHT         :: u16(0x7C)
KEYCODE_DOWN          :: u16(0x7D)
KEYCODE_UP            :: u16(0x7E)

// Bounded per-session FIFO queue capacity for keys arriving during an open client call.
// Extra slots beyond KEY_QUEUE_CAP keep lifecycle callbacks (commit, deactivate, activate,
// mode switch, secure check) queueable even when the key queue is full.
KEY_QUEUE_CAP          :: int(kq.DEFAULT_KEY_CAP)
DEFERRED_EVENT_CAP     :: int(kq.DEFAULT_TOTAL_CAP)
MAX_DEFERRED_DRAIN_OPS :: int(kq.DEFAULT_DRAIN_LIMIT)

// Pure value copy of an AppKit NSEvent keyDown (no retained NSEvent, zero heap allocations).
// Captured once on arrival so translation uses the exact session state valid when dequeued.
Raw_Key_Event :: struct {
	keycode:      u16,
	mods:         engine.Key_Mods,
	chars_buf:    [64]u8,
	chars_len:    u8,
	chars_ok:     bool,
	// Populated at capture time when `chars` held multiple scalars that canonically
	// composed (NFC) into one valid Unicode scalar (e.g. NFD "か\u3099" -> 'が').
	nfc_rune:     rune,
	has_nfc_rune: bool,
	// Direct engine.Key payload for internal/test callers bypassing NSEvent.
	is_direct:    bool,
	direct_key:   engine.Key,
}

Deferred_Event_Kind :: enum u8 {
	Key,
	Commit,
	Activate,
	Deactivate,
	Set_Mode,
	Toggle_Live,
	Secure_Check,
	Start_Check,
}

Deferred_Event :: struct {
	kind:               Deferred_Event_Kind,
	raw_key:            Raw_Key_Event,
	mode:               Input_Mode,
	mode_notify_client: bool,
}

// Fixed-capacity FIFO ring buffer owned by Session_Entry (zero heap allocation).
Deferred_Queue :: struct {
	items:     [DEFERRED_EVENT_CAP]Deferred_Event,
	head:      int,
	len:       int,
	key_count: int,
}

@(private = "package")
deferred_event_kq_kind :: proc(kind: Deferred_Event_Kind) -> kq.Event_Kind {
	switch kind {
	case .Key:          return .Key
	case .Commit:       return .Commit
	case .Activate:     return .Activate
	case .Deactivate:   return .Deactivate
	case .Set_Mode:     return .Mode
	case .Toggle_Live:  return .Mode
	case .Secure_Check: return .Secure_Check
	case .Start_Check:  return .Start_Check
	}
	return .Commit
}

@(private = "package")
deferred_queue_peek_kind :: proc(q: ^Deferred_Queue) -> (kq.Event_Kind, bool) {
	if q == nil || q.len <= 0 {
		return .Commit, false
	}
	return deferred_event_kq_kind(q.items[q.head].kind), true
}

// Ring-buffer storage primitives synchronized with decisions made by `konbu:core/keyqueue`.
@(private = "package")
deferred_queue_store_push :: proc(q: ^Deferred_Queue, ev: Deferred_Event) {
	if q == nil || q.len >= DEFERRED_EVENT_CAP {
		return
	}
	tail := (q.head + q.len) % DEFERRED_EVENT_CAP
	q.items[tail] = ev
	q.len += 1
	if ev.kind == .Key {
		q.key_count += 1
	}
}

@(private = "package")
deferred_queue_store_pop :: proc(q: ^Deferred_Queue) -> (ev: Deferred_Event, ok: bool) {
	if q == nil || q.len <= 0 {
		return {}, false
	}
	ev = q.items[q.head]
	q.items[q.head] = {}
	q.head = (q.head + 1) % DEFERRED_EVENT_CAP
	q.len -= 1
	if ev.kind == .Key && q.key_count > 0 {
		q.key_count -= 1
	}
	if q.len == 0 {
		q.head = 0
		q.key_count = 0
	}
	return ev, true
}

@(private = "package")
deferred_queue_store_clear :: proc(q: ^Deferred_Queue) {
	if q == nil {
		return
	}
	q.head = 0
	q.len = 0
	q.key_count = 0
}

// Remove all queued `.Key` events from the ring buffer while preserving queued lifecycle events
// in FIFO order (called when `core/keyqueue` wipes queued keys for secure input).
@(private = "package")
deferred_queue_store_drop_keys :: proc(q: ^Deferred_Queue) -> (dropped_keys: int) {
	if q == nil || q.len == 0 || q.key_count == 0 {
		return 0
	}
	kept: [DEFERRED_EVENT_CAP]Deferred_Event
	kept_n := 0
	for i in 0 ..< q.len {
		idx := (q.head + i) % DEFERRED_EVENT_CAP
		ev := q.items[idx]
		if ev.kind == .Key {
			dropped_keys += 1
		} else {
			kept[kept_n] = ev
			kept_n += 1
		}
	}
	q.head = 0
	q.len = kept_n
	q.key_count = 0
	for i in 0 ..< kept_n {
		q.items[i] = kept[i]
	}
	return dropped_keys
}

@(private = "package")
deferred_queue_clear :: proc(q: ^Deferred_Queue) -> (dropped_keys: int) {
	if q == nil {
		return 0
	}
	s := kq.State{
		key_cap     = kq.DEFAULT_KEY_CAP,
		total_cap   = kq.DEFAULT_TOTAL_CAP,
		drain_limit = kq.DEFAULT_DRAIN_LIMIT,
		len         = u16(q.len),
		key_count   = u16(q.key_count),
	}
	dropped := kq.clear_for_close(&s, false)
	deferred_queue_store_clear(q)
	return int(dropped)
}

// True iff a deferred stop (commit, deactivate, or secure check) sits ahead of any
// queued key, reactivation, or check start. Stops queued behind intervening keys belong
// to later compositions and must not suppress client updates for earlier keys.
@(private = "package")
deferred_queue_has_stop :: proc(q: ^Deferred_Queue) -> bool {
	if q == nil || q.len == 0 {
		return false
	}
	for i in 0 ..< q.len {
		idx := (q.head + i) % DEFERRED_EVENT_CAP
		switch q.items[idx].kind {
		case .Commit, .Deactivate, .Secure_Check:
			return true
		case .Key, .Activate, .Start_Check:
			return false
		case .Set_Mode, .Toggle_Live:
		}
	}
	return false
}

// Return the active state that will hold after all currently queued `.Activate` and
// `.Deactivate` events drain in FIFO order.
@(private = "package")
deferred_queue_final_active :: proc(q: ^Deferred_Queue, current_active: bool) -> bool {
	res := current_active
	if q == nil || q.len == 0 {
		return res
	}
	for i in 0 ..< q.len {
		idx := (q.head + i) % DEFERRED_EVENT_CAP
		switch q.items[idx].kind {
		case .Activate:
			res = true
		case .Deactivate:
			res = false
		case .Key, .Commit, .Set_Mode, .Toggle_Live, .Secure_Check, .Start_Check:
		}
	}
	return res
}

// True iff a deferred commit, deactivate, mode switch, or secure stop sits ahead of any
// queued key (used by fix_host).
@(private = "package")
deferred_queue_has_fix_abort :: proc(q: ^Deferred_Queue) -> bool {
	if q == nil || q.len == 0 {
		return false
	}
	for i in 0 ..< q.len {
		idx := (q.head + i) % DEFERRED_EVENT_CAP
		switch q.items[idx].kind {
		case .Deactivate, .Commit, .Secure_Check, .Set_Mode:
			return true
		case .Key:
			return false
		case .Activate, .Toggle_Live, .Start_Check:
		}
	}
	return false
}

// Map a macOS virtual key code and Shift state to its US ANSI keyboard printable ASCII character,
// including Karabiner JIS-presented chords in Kana mode (`0x5E` -> '`', `0x5D` -> '_',
// `Shift+0x2A` -> '+' when event char is not '|', `Shift+0x27` -> '~' when event char is not '"').
us_key_ascii :: proc "contextless" (kc: u16, shifted: bool, event_r: rune = 0) -> u8 {
	switch kc {
	case 0x00: return 'A' if shifted else 'a'
	case 0x01: return 'S' if shifted else 's'
	case 0x02: return 'D' if shifted else 'd'
	case 0x03: return 'F' if shifted else 'f'
	case 0x04: return 'H' if shifted else 'h'
	case 0x05: return 'G' if shifted else 'g'
	case 0x06: return 'Z' if shifted else 'z'
	case 0x07: return 'X' if shifted else 'x'
	case 0x08: return 'C' if shifted else 'c'
	case 0x09: return 'V' if shifted else 'v'
	case 0x0B: return 'B' if shifted else 'b'
	case 0x0C: return 'Q' if shifted else 'q'
	case 0x0D: return 'W' if shifted else 'w'
	case 0x0E: return 'E' if shifted else 'e'
	case 0x0F: return 'R' if shifted else 'r'
	case 0x10: return 'Y' if shifted else 'y'
	case 0x11: return 'T' if shifted else 't'
	case 0x12: return '!' if shifted else '1'
	case 0x13: return '@' if shifted else '2'
	case 0x14: return '#' if shifted else '3'
	case 0x15: return '$' if shifted else '4'
	case 0x16: return '^' if shifted else '6'
	case 0x17: return '%' if shifted else '5'
	case 0x18: return '+' if shifted else '='
	case 0x19: return '(' if shifted else '9'
	case 0x1A: return '&' if shifted else '7'
	case 0x1B: return '_' if shifted else '-'
	case 0x1C: return '*' if shifted else '8'
	case 0x1D: return ')' if shifted else '0'
	case 0x1E: return '}' if shifted else ']'
	case 0x1F: return 'O' if shifted else 'o'
	case 0x20: return 'U' if shifted else 'u'
	case 0x21: return '{' if shifted else '['
	case 0x22: return 'I' if shifted else 'i'
	case 0x23: return 'P' if shifted else 'p'
	case 0x25: return 'L' if shifted else 'l'
	case 0x26: return 'J' if shifted else 'j'
	case 0x27:
		if shifted {
			// Plain US sends '"' for Shift+0x27; Karabiner maps Shift+grave ('~') to Shift+0x27 ('ヶ', JIS '*').
			return '"' if event_r == '"' else '~'
		}
		return '\''
	case 0x28: return 'K' if shifted else 'k'
	case 0x29: return ':' if shifted else ';'
	case 0x2A:
		if shifted {
			// Plain US sends '|' for Shift+0x2A; Karabiner maps Shift+equal ('+') to Shift+0x2A ('」', JIS '}').
			return '|' if event_r == '|' else '+'
		}
		return '\\'
	case 0x2B: return '<' if shifted else ','
	case 0x2C: return '?' if shifted else '/'
	case 0x2D: return 'N' if shifted else 'n'
	case 0x2E: return 'M' if shifted else 'm'
	case 0x2F: return '>' if shifted else '.'
	case 0x32: return '~' if shifted else '`'
	case KEYCODE_JIS_YEN:
		// Karabiner maps US Shift+hyphen ('_') to JIS Yen (0x5D, 'ー').
		return '_'
	case KEYCODE_JIS_UNDER:
		// Karabiner maps US grave ('`') to JIS Underscore (0x5E, 'ろ').
		return '~' if shifted else '`'
	}
	return 0
}

// Translate a captured Raw_Key_Event into an engine.Key using the single configurable action table
// and the session state valid at the moment of translation.
translate_raw_key_event :: proc(
	raw: ^Raw_Key_Event,
	kana_mode := false,
	choose_digits := false,
	fix_showing := false,
	us_latin_keys := false,
	keys: ^settings.Key_Map = nil,
	composing := true,
	list_open := true,
	prediction_visible := false,
) -> (key: engine.Key, ok: bool) {
	if raw == nil {
		return engine.Key{}, false
	}
	if raw.is_direct {
		return raw.direct_key, true
	}

	mods := raw.mods
	smods: settings.Key_Mods
	if .Shift in mods {
		smods += {.Shift}
	}
	if .Control in mods {
		smods += {.Control}
	}
	if .Option in mods {
		smods += {.Option}
	}
	if .Command in mods {
		smods += {.Command}
	}

	kc := raw.keycode

	// JIS mode-switch keys are handled by the system.
	if kc == KEYCODE_JIS_EISU || kc == KEYCODE_JIS_KANA {
		return engine.Key{}, false
	}

	km := keys^ if keys != nil else settings.default_keys()
	norm_kc := settings.VK_RETURN if kc == KEYCODE_ENTER_PAD else kc
	chord := settings.Key_Chord{keycode = norm_kc, mods = smods}

	// Global / idle-capable actions from the configurable table (Undo, Range_Check).
	if settings.action_has_chord(km[.Undo], chord) {
		return engine.Key{kind = .Undo, mods = mods}, true
	}
	if settings.action_has_chord(km[.Range_Check], chord) {
		return CHECK_SHORTCUT_KEY, true
	}

	// With nothing composed (and findings panel not open), every chord bound to a
	// composition-only action passes straight through to the application (TASK.md A.4).
	if !composing && !fix_showing {
		for act in settings.Key_Action {
			if act == .Undo || act == .Range_Check {
				continue
			}
			if settings.action_has_chord(km[act], chord) {
				return engine.Key{}, false
			}
		}
	}

	// Composition actions from the configurable table (only while composing).
	if composing {
		if list_open {
			if settings.action_has_chord(km[.Next_Candidate], chord) {
				return engine.Key{kind = .Down}, true
			}
			if settings.action_has_chord(km[.Prev_Candidate], chord) {
				return engine.Key{kind = .Up}, true
			}
			if settings.action_has_chord(km[.Open_Candidates], chord) {
				return engine.Key{kind = .Space}, true
			}
		} else {
			if settings.action_has_chord(km[.Open_Candidates], chord) {
				return engine.Key{kind = .Space}, true
			}
		}
		if settings.action_has_chord(km[.Word_Left], chord) {
			return engine.Key{kind = .Left}, true
		}
		if settings.action_has_chord(km[.Word_Right], chord) {
			return engine.Key{kind = .Right}, true
		}
		if settings.action_has_chord(km[.Shrink_Word], chord) {
			return engine.Key{kind = .Left, mods = {.Shift}}, true
		}
		if settings.action_has_chord(km[.Extend_Word], chord) {
			return engine.Key{kind = .Right, mods = {.Shift}}, true
		}
		if settings.action_has_chord(km[.Erase], chord) {
			return engine.Key{kind = .Backspace}, true
		}
		if settings.action_has_chord(km[.Cancel], chord) {
			return engine.Key{kind = .Escape}, true
		}
		if settings.action_has_chord(km[.Take_Prediction], chord) {
			// Tab (or configured chord, never Shift+Tab) takes the top visible
			// prediction; in every other state Tab passes through unchanged.
			if prediction_visible && chord != (settings.Key_Chord{keycode = settings.VK_TAB, mods = {.Shift}}) {
				return engine.Key{kind = .Take_Prediction, mods = mods}, true
			}
			return engine.Key{}, false
		}
	}

	// Unbound Command or Control combinations commit active composition and pass through.
	if .Command in mods || .Control in mods {
		if kc == KEYCODE_RETURN || kc == KEYCODE_ENTER_PAD {
			return engine.Key{kind = .Pass_Mod, r = '\n', mods = mods}, true
		}
		return engine.Key{kind = .Pass_Mod, mods = mods}, true
	}

	// Basic keys always keep their basic function so nobody can lock themselves out.
	switch kc {
	case KEYCODE_RETURN, KEYCODE_ENTER_PAD:
		return engine.Key{kind = .Enter, mods = mods}, true
	case KEYCODE_DELETE:
		return engine.Key{kind = .Backspace, mods = mods}, true
	case KEYCODE_ESCAPE:
		return engine.Key{kind = .Escape, mods = mods}, true
	case KEYCODE_SPACE:
		return engine.Key{kind = .Space, mods = mods}, true
	case KEYCODE_LEFT:
		if .Shift in mods {
			return engine.Key{}, false
		}
		return engine.Key{kind = .Left, mods = mods}, true
	case KEYCODE_RIGHT:
		if .Shift in mods {
			return engine.Key{}, false
		}
		return engine.Key{kind = .Right, mods = mods}, true
	case KEYCODE_UP:
		if mods != {} {
			return engine.Key{}, false
		}
		return engine.Key{kind = .Up, mods = mods}, true
	case KEYCODE_DOWN:
		if mods != {} {
			return engine.Key{}, false
		}
		return engine.Key{kind = .Down, mods = mods}, true
	case KEYCODE_PAGE_UP:
		return engine.Key{kind = .Page_Up, mods = mods}, true
	case KEYCODE_PAGE_DOWN:
		return engine.Key{kind = .Page_Down, mods = mods}, true
	case KEYCODE_TAB:
		return engine.Key{}, false
	}

	s := string(raw.chars_buf[:int(raw.chars_len)]) if raw.chars_ok else ""
	// Karabiner disambiguates US Shift+\ ('|') from Shift+[ ('{') by sending Option+Shift+0x21
	// for Konbu kana: treat this chord as '「' with typed character '|' even if the layout treats
	// Option+Shift+0x21 as a dead key with empty characters.
	if kana_mode && kc == KEYCODE_LEFT_BRACKET && .Option in mods && .Shift in mods {
		if !raw.chars_ok || len(s) == 0 {
			return engine.Key{kind = .Char, r = '「', mods = mods - {.Option}, jis_kana = true, latin = '|'}, true
		}
		dr, dw := utf8.decode_rune_in_string(s)
		if dw > 0 && dw == len(s) && dr >= 0x20 && dr != 0x7F && !(dr >= 0xF700 && dr <= 0xF8FF) {
			return engine.Key{kind = .Char, r = '「', mods = mods - {.Option}, jis_kana = true, latin = '|'}, true
		}
		return engine.Key{}, false
	}
	if !raw.chars_ok || len(s) == 0 {
		return engine.Key{}, false
	}

	r, w := utf8.decode_rune_in_string(s)
	if w <= 0 || (r == utf8.RUNE_ERROR && w == 1) {
		return engine.Key{}, false
	}
	if w != len(s) {
		// Multi-scalar string: use canonical NFC scalar captured on arrival if it composed to one.
		if !raw.has_nfc_rune {
			return engine.Key{}, false
		}
		r = raw.nfc_rune
	}
	// Reject control characters and AppKit Private Use Function Key scalars (F1..F35, Home, End, etc.).
	if r < 0x20 || r == 0x7F || (r >= 0xF700 && r <= 0xF8FF) {
		return engine.Key{}, false
	}
	if r == ' ' {
		return engine.Key{kind = .Space, mods = mods}, true
	}
	latin: u8
	if .Option not_in mods {
		if kana_mode && us_latin_keys {
			latin = us_key_ascii(kc, .Shift in mods, r)
		} else if r >= 0x21 && r <= 0x7E {
			latin = u8(r)
		} else if kana_mode && r == '¥' {
			latin = '\\'
		}
	}
	// Option+Shift+/ produces half-width '?' (never full-width '？'; '？' stays in the list after '?').
	if kana_mode && kc == KEYCODE_SLASH && .Option in mods && .Shift in mods &&
	   (r == '¿' || r == '?' || r == '？') {
		return engine.Key{kind = .Char, r = '?', mods = mods - {.Option}, jis_kana = true, latin = '?'}, true
	}
	// On a US keyboard Shift+0x27 (right of ';') produces '"'; keep '"' as typed
	// instead of JIS 'ヶ' while leaving JIS keyboards (which give '*') on 'ヶ'.
	if kana_mode && kc == KEYCODE_QUOTE && .Option not_in mods && .Shift in mods && r == '"' {
		return engine.Key{kind = .Char, r = '"', mods = mods, latin = '"'}, true
	}
	// A US keyboard that Karabiner presents as JIS sends '*' for Shift+0x27, the key of 'ヶ'.
	// Option+Shift on the same key (otherwise 'Æ') stands for '"' there, as Option+Shift+/ does
	// for '?'.
	if kana_mode && kc == KEYCODE_QUOTE && .Option in mods && .Shift in mods && (r == 'Æ' || r == '"') {
		return engine.Key{kind = .Char, r = '"', mods = mods - {.Option}, latin = '"'}, true
	}
	if kana_mode && .Option not_in mods && (r < 0x7F || r == '¥') {
		if choose_digits && .Shift not_in mods {
			if d := kana.jis_number_key(kc); d != 0 {
				return engine.Key{kind = .Char, r = rune('0' + d), mods = mods}, true
			}
			if r >= '1' && r <= '9' {
				return engine.Key{kind = .Char, r = r, mods = mods}, true
			}
		}
		if fix_showing && .Shift not_in mods {
			if kc == KEYCODE_A {
				return engine.Key{kind = .Char, r = 'a', mods = mods}, true
			}
			if kc == KEYCODE_Z {
				return engine.Key{kind = .Char, r = 'z', mods = mods}, true
			}
		}
		if cp := kana.jis_kana_lookup(kc, .Shift in mods); cp != 0 {
			return engine.Key{kind = .Char, r = rune(cp), mods = mods, jis_kana = true, latin = latin}, true
		}
	}
	return engine.Key{kind = .Char, r = r, mods = mods, latin = latin}, true
}

// True iff `raw` is a key that Konbu will NOT consume when nothing is composed and no panel is open.
// Used ONLY when nothing is composed, the queue is empty, and the outer call cannot start a
// composition (so idle non-composing keys can pass directly to the client with native fidelity).
@(private = "package")
raw_key_is_idle_passthrough :: proc(
	raw: ^Raw_Key_Event,
	input_mode: Input_Mode,
	us_latin_keys: bool,
	keys: ^settings.Key_Map,
) -> bool {
	if raw == nil {
		return true
	}
	if input_mode == .Roman {
		return true
	}
	if raw.is_direct {
		k := raw.direct_key
		if k.kind == .Undo || (k.kind == .Backspace && .Control in k.mods && !(.Command in k.mods)) {
			return false
		}
		if is_check_shortcut(k) {
			return false
		}
		if k.kind == .Char && !(.Command in k.mods) && !(.Control in k.mods) {
			return false
		}
		return true
	}
	use_kana := input_mode == .Kana
	k, ok := translate_raw_key_event(
		raw,
		kana_mode = use_kana,
		choose_digits = false,
		fix_showing = false,
		us_latin_keys = us_latin_keys,
		keys = keys,
		composing = false,
		list_open = false,
		prediction_visible = false,
	)
	if !ok {
		return true
	}
	if k.kind == .Undo || is_check_shortcut(k) {
		return false
	}
	if k.kind == .Char && !(.Command in k.mods) && !(.Control in k.mods) {
		return false
	}
	return true
}

@(private = "file")
is_printable_text_utf8 :: proc(s: string) -> bool {
	if len(s) == 0 {
		return false
	}
	pos := 0
	for pos < len(s) {
		r, w := utf8.decode_rune_in_string(s[pos:])
		if w <= 0 || (r == utf8.RUNE_ERROR && w == 1) {
			return false
		}
		if r < 0x20 || r == 0x7F || (r >= 0xF700 && r <= 0xF8FF) {
			return false
		}
		pos += w
	}
	return true
}

// Text to deliver via `insertText:` when a queued key is not consumed by Konbu in the end:
// - Return (without Command/Control) -> "\n"
// - Plain unmodified Tab -> "\t"
// - Space (without Command/Control) -> " "
// - Printable typed text without Command/Control (e.g. after switching to Roman mode, or
//   multi-scalar text) -> exact UTF-8 characters so typed characters are never lost silently
// - Arrows, Shift+Tab, Delete/Escape/Function keys, Command/Control chords -> "", false (counted).
@(private = "package")
queued_unconsumed_text :: proc(raw: ^Raw_Key_Event, buf: []u8) -> (text: string, ok: bool) {
	if raw == nil || len(buf) == 0 {
		return "", false
	}
	if raw.is_direct {
		k := raw.direct_key
		if .Command in k.mods || .Control in k.mods {
			return "", false
		}
		switch k.kind {
		case .Enter:
			return "\n", true
		case .Space:
			return " ", true
		case .Take_Prediction:
			if k.mods == {} {
				return "\t", true
			}
			return "", false
		case .Char:
			if k.r >= 0x20 && k.r != 0x7F && !(k.r >= 0xF700 && k.r <= 0xF8FF) {
				enc, n := utf8.encode_rune(k.r)
				if n > 0 && n <= len(buf) {
					copy(buf[:n], enc[:n])
					return string(buf[:n]), true
				}
			}
			return "", false
		case .Backspace, .Escape, .Left, .Right, .Up, .Down, .Page_Up, .Page_Down, .Commit, .Undo, .Pass_Mod:
			return "", false
		}
		return "", false
	}

	if .Command in raw.mods || .Control in raw.mods {
		return "", false
	}
	switch raw.keycode {
	case KEYCODE_RETURN, KEYCODE_ENTER_PAD:
		return "\n", true
	case KEYCODE_TAB:
		if raw.mods == {} {
			return "\t", true
		}
		return "", false
	case KEYCODE_SPACE:
		return " ", true
	case KEYCODE_DELETE, KEYCODE_ESCAPE, KEYCODE_LEFT, KEYCODE_RIGHT, KEYCODE_UP, KEYCODE_DOWN,
	     KEYCODE_PAGE_UP, KEYCODE_PAGE_DOWN, KEYCODE_JIS_EISU, KEYCODE_JIS_KANA:
		return "", false
	}

	if raw.chars_ok && raw.chars_len > 0 {
		s := string(raw.chars_buf[:int(raw.chars_len)])
		if is_printable_text_utf8(s) && len(s) <= len(buf) {
			copy(buf[:len(s)], transmute([]u8)s)
			return string(buf[:len(s)]), true
		}
	}
	return "", false
}
