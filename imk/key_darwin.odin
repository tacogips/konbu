#+build darwin
package imk

import "base:intrinsics"
import "core:unicode/utf8"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import "konbu:core/kana"
import "konbu:engine"
import "konbu:settings"

// AppKit NSEventType and NSEventModifierFlags constants.
NSEVENT_TYPE_KEY_DOWN :: NS.UInteger(10)
NSEVENT_MASK_KEY_DOWN :: NS.UInteger(1 << 10)

// Caps Lock (1 << 16) is intentionally excluded from `engine.Key_Mods`: in Kana mode
// JIS keycode lookup is unaffected by Caps Lock, matching macOS Japanese Kana input.
NSEVENT_MOD_CAPS_LOCK :: NS.UInteger(1 << 16)
NSEVENT_MOD_SHIFT     :: NS.UInteger(1 << 17)
NSEVENT_MOD_CONTROL   :: NS.UInteger(1 << 18)
NSEVENT_MOD_OPTION    :: NS.UInteger(1 << 19)
NSEVENT_MOD_COMMAND   :: NS.UInteger(1 << 20)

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
KEYCODE_R         :: u16(0x0F)
KEYCODE_H         :: u16(0x04)
KEYCODE_F         :: u16(0x03)
KEYCODE_G         :: u16(0x05)
KEYCODE_B         :: u16(0x0B)
KEYCODE_P         :: u16(0x23)
KEYCODE_N         :: u16(0x2D)
KEYCODE_J         :: u16(0x26)
KEYCODE_K         :: u16(0x28)
KEYCODE_RETURN    :: u16(0x24)
KEYCODE_TAB       :: u16(0x30)
KEYCODE_SPACE     :: u16(0x31)
KEYCODE_DELETE    :: u16(0x33)
KEYCODE_ESCAPE    :: u16(0x35)
KEYCODE_ENTER_PAD :: u16(0x4C)
KEYCODE_JIS_EISU  :: u16(0x66)
KEYCODE_JIS_KANA  :: u16(0x68)
KEYCODE_PAGE_UP   :: u16(0x74)
KEYCODE_PAGE_DOWN :: u16(0x79)
KEYCODE_LEFT      :: u16(0x7B)
KEYCODE_RIGHT     :: u16(0x7C)
KEYCODE_DOWN      :: u16(0x7D)
KEYCODE_UP        :: u16(0x7E)

@(private = "file")
Id :: ^NS.Object

@(private = "package")
copy_nsstring_utf8 :: proc(ns_str: rawptr, buf: []u8) -> (s: string, ok: bool) {
	if ns_str == nil || len(buf) == 0 {
		return "", false
	}
	obj := Id(ns_str)
	u16_len := intrinsics.objc_send(NS.UInteger, obj, "length")
	if u16_len == 0 {
		return "", true
	}
	used: NS.UInteger = 0
	remaining := NS.Range{location = 0, length = u16_len}
	// NSUTF8StringEncoding = 4
	copied := intrinsics.objc_send(
		bool,
		obj,
		"getBytes:maxLength:usedLength:encoding:options:range:remainingRange:",
		raw_data(buf),
		NS.UInteger(len(buf)),
		&used,
		NS.UInteger(4),
		NS.UInteger(0),
		NS.Range{location = 0, length = u16_len},
		&remaining,
	)
	if !copied || remaining.length != 0 || int(used) > len(buf) {
		return "", false
	}
	return string(buf[:int(used)]), true
}

@(private = "package")
nsstring_autoreleased :: proc(s: string) -> rawptr {
	cls := Id(ObjC.objc_lookUpClass("NSString"))
	if cls == nil {
		return nil
	}
	raw := intrinsics.objc_send(Id, cls, "alloc")
	if raw == nil {
		return nil
	}
	obj := intrinsics.objc_send(
		Id,
		raw,
		"initWithBytes:length:encoding:",
		raw_data(s),
		NS.UInteger(len(s)),
		NS.UInteger(4),
	)
	if obj == nil {
		return nil
	}
	return rawptr(intrinsics.objc_send(Id, obj, "autorelease"))
}

// True iff `event` is an AppKit NSEvent with type NSEventTypeKeyDown.
@(private = "package")
is_nsevent_key_down :: proc(event: rawptr) -> bool {
	if event == nil {
		return false
	}
	ev := Id(event)
	return intrinsics.objc_send(NS.UInteger, ev, "type") == NSEVENT_TYPE_KEY_DOWN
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

// Translate an AppKit NSEvent into an engine.Key using the single configurable action table.
// Returns `ok = false` for non-keyDown events or system/function keys that should pass through untouched.
translate_nsevent :: proc(
	event: rawptr,
	kana_mode := false,
	choose_digits := false,
	fix_showing := false,
	us_latin_keys := false,
	keys: ^settings.Key_Map = nil,
	composing := true,
	list_open := true,
	prediction_visible := false,
) -> (key: engine.Key, ok: bool) {
	if event == nil {
		return engine.Key{}, false
	}
	ev := Id(event)
	ev_type := intrinsics.objc_send(NS.UInteger, ev, "type")
	if ev_type != NSEVENT_TYPE_KEY_DOWN {
		return engine.Key{}, false
	}

	flags := intrinsics.objc_send(NS.UInteger, ev, "modifierFlags")
	mods: engine.Key_Mods
	smods: settings.Key_Mods
	if (flags & NSEVENT_MOD_SHIFT) != 0 {
		mods += {.Shift}
		smods += {.Shift}
	}
	if (flags & NSEVENT_MOD_CONTROL) != 0 {
		mods += {.Control}
		smods += {.Control}
	}
	if (flags & NSEVENT_MOD_OPTION) != 0 {
		mods += {.Option}
		smods += {.Option}
	}
	if (flags & NSEVENT_MOD_COMMAND) != 0 {
		mods += {.Command}
		smods += {.Command}
	}

	kc := intrinsics.objc_send(u16, ev, "keyCode")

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
			// TASK point 5: Tab (or configured chord, never Shift+Tab) takes the top visible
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

	chars_obj := intrinsics.objc_send(rawptr, ev, "characters")
	buf: [64]u8
	s, s_ok := copy_nsstring_utf8(chars_obj, buf[:])
	// Karabiner disambiguates US Shift+\ ('|') from Shift+[ ('{') by sending Option+Shift+0x21
	// for Konbu kana: treat this chord as '「' with typed character '|' even if the layout treats
	// Option+Shift+0x21 as a dead key with empty characters.
	if kana_mode && kc == KEYCODE_LEFT_BRACKET && .Option in mods && .Shift in mods {
		if !s_ok || len(s) == 0 {
			return engine.Key{kind = .Char, r = '「', mods = mods - {.Option}, jis_kana = true, latin = '|'}, true
		}
		dr, dw := utf8.decode_rune_in_string(s)
		if dw > 0 && dw == len(s) && dr >= 0x20 && dr != 0x7F && !(dr >= 0xF700 && dr <= 0xF8FF) {
			return engine.Key{kind = .Char, r = '「', mods = mods - {.Option}, jis_kana = true, latin = '|'}, true
		}
		return engine.Key{}, false
	}
	if !s_ok || len(s) == 0 {
		return engine.Key{}, false
	}

	r, w := utf8.decode_rune_in_string(s)
	if w <= 0 || (r == utf8.RUNE_ERROR && w == 1) {
		return engine.Key{}, false
	}
	if w != len(s) {
		// Multi-scalar string (e.g. NFD decomposed kana "か\u3099" -> NFC "が", or "abc", or emoji ZWJ).
		// Normalize canonically: consume only if the complete string composes to one valid scalar;
		// otherwise pass the intact event through so no suffix is ever silently discarded (LP9).
		nfc_obj := intrinsics.objc_send(rawptr, Id(chars_obj), "precomposedStringWithCanonicalMapping")
		nfc_buf: [64]u8
		nfc_s, nfc_ok := copy_nsstring_utf8(nfc_obj, nfc_buf[:])
		if !nfc_ok || len(nfc_s) == 0 {
			return engine.Key{}, false
		}
		nr, nw := utf8.decode_rune_in_string(nfc_s)
		if nw <= 0 || (nr == utf8.RUNE_ERROR && nw == 1) || nw != len(nfc_s) {
			return engine.Key{}, false
		}
		r = nr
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
	// Validate the complete event before looking up a physical key. A client
	// may already supply composed kana or a multi-scalar text event.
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
	// for '?'. From here on it is an ordinary Shift key. Option+Shift+digit is no choice:
	// window managers bind it.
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

// Construct an autoreleased AppKit NSEvent for a given engine.Key (used by --self-test and tests).
make_key_event :: proc(key: engine.Key) -> rawptr {
	flags: NS.UInteger = 0
	if .Shift in key.mods {
		flags |= NSEVENT_MOD_SHIFT
	}
	if .Control in key.mods {
		flags |= NSEVENT_MOD_CONTROL
	}
	if .Option in key.mods {
		flags |= NSEVENT_MOD_OPTION
	}
	if .Command in key.mods {
		flags |= NSEVENT_MOD_COMMAND
	}

	kc: u16 = 0
	chars_buf: [8]u8
	chars_str := ""

	switch key.kind {
	case .Char:
		enc, n := utf8.encode_rune(key.r)
		if n > 0 {
			copy(chars_buf[:n], enc[:n])
			chars_str = string(chars_buf[:n])
		}
	case .Enter:
		kc = KEYCODE_RETURN
		chars_str = "\r"
	case .Backspace:
		kc = KEYCODE_DELETE
		chars_str = "\x7f"
	case .Escape:
		kc = KEYCODE_ESCAPE
		chars_str = "\x1b"
	case .Space:
		kc = KEYCODE_SPACE
		chars_str = " "
	case .Left:
		kc = KEYCODE_LEFT
	case .Right:
		kc = KEYCODE_RIGHT
	case .Up:
		kc = KEYCODE_UP
	case .Down:
		kc = KEYCODE_DOWN
	case .Page_Up:
		kc = KEYCODE_PAGE_UP
	case .Page_Down:
		kc = KEYCODE_PAGE_DOWN
	case .Undo:
		kc = KEYCODE_DELETE
		flags |= NSEVENT_MOD_CONTROL
		chars_str = "\x7f"
	case .Pass_Mod:
		if (flags & (NSEVENT_MOD_COMMAND | NSEVENT_MOD_CONTROL)) == 0 {
			flags |= NSEVENT_MOD_COMMAND
		}
		if key.r == 'r' || key.r == 'R' {
			kc = KEYCODE_R
			chars_str = "R"
		} else {
			chars_str = "c"
		}
	case .Commit:
		return nil
	case .Take_Prediction:
		kc = KEYCODE_TAB
		chars_str = "\t"
	}

	cls := Id(ObjC.objc_lookUpClass("NSEvent"))
	if cls == nil {
		return nil
	}
	ns_chars := Id(nsstring_autoreleased(chars_str))
	ev := intrinsics.objc_send(
		Id,
		cls,
		"keyEventWithType:location:modifierFlags:timestamp:windowNumber:context:characters:charactersIgnoringModifiers:isARepeat:keyCode:",
		NSEVENT_TYPE_KEY_DOWN,
		NS.Point{x = 0, y = 0},
		flags,
		f64(0),
		NS.Integer(0),
		Id(nil),
		ns_chars,
		ns_chars,
		bool(false),
		kc,
	)
	return rawptr(ev)
}
