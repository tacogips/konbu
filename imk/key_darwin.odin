#+build darwin
package imk

import "base:intrinsics"
import "core:unicode/utf8"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import "konbu:core/kana"
import "konbu:engine"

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
KEYCODE_A         :: u16(0x00)
KEYCODE_Z         :: u16(0x06)
KEYCODE_QUOTE     :: u16(0x27)
KEYCODE_SLASH     :: u16(0x2C)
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

// Translate an AppKit NSEvent into an engine.Key.
// Returns `ok = false` for non-keyDown events or system/function keys that should pass through untouched.
translate_nsevent :: proc(
	event: rawptr,
	kana_mode := false,
	choose_digits := false,
	fix_showing := false,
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
	if (flags & NSEVENT_MOD_SHIFT) != 0 {
		mods += {.Shift}
	}
	if (flags & NSEVENT_MOD_CONTROL) != 0 {
		mods += {.Control}
	}
	if (flags & NSEVENT_MOD_OPTION) != 0 {
		mods += {.Option}
	}
	if (flags & NSEVENT_MOD_COMMAND) != 0 {
		mods += {.Command}
	}

	kc := intrinsics.objc_send(u16, ev, "keyCode")

	// JIS mode-switch keys are handled by the system.
	if kc == KEYCODE_JIS_EISU || kc == KEYCODE_JIS_KANA {
		return engine.Key{}, false
	}

	// Command or Control combinations: Control + Backspace is Undo (design 7.3);
	// Control + Shift + R is range correction (design 10, S10). Control alone with H, N, P and G
	// means Backspace, Down, Up and Escape; J / K go to the word on the left / right and B / F shrink /
	// extend the chosen word; with nothing composed the event itself passes to the application.
	if .Command in mods || .Control in mods {
		if kc == KEYCODE_DELETE && .Control in mods && !(.Command in mods) {
			return engine.Key{kind = .Undo, mods = mods}, true
		}
		if mods == {.Control} {
			switch kc {
			case KEYCODE_H: return engine.Key{kind = .Backspace}, true
			case KEYCODE_N: return engine.Key{kind = .Down}, true
			case KEYCODE_P: return engine.Key{kind = .Up}, true
			case KEYCODE_J: return engine.Key{kind = .Left}, true
			case KEYCODE_K: return engine.Key{kind = .Right}, true
			case KEYCODE_B: return engine.Key{kind = .Left, mods = {.Shift}}, true
			case KEYCODE_F: return engine.Key{kind = .Right, mods = {.Shift}}, true
			case KEYCODE_G: return engine.Key{kind = .Escape}, true
			}
		}
		if kc == KEYCODE_R && .Control in mods && .Shift in mods && !(.Command in mods) && !(.Option in mods) {
			return engine.Key{kind = .Pass_Mod, r = 'r', mods = mods}, true
		}
		return engine.Key{kind = .Pass_Mod, mods = mods}, true
	}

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
		return engine.Key{kind = .Left, mods = mods}, true
	case KEYCODE_RIGHT:
		return engine.Key{kind = .Right, mods = mods}, true
	case KEYCODE_UP:
		return engine.Key{kind = .Up, mods = mods}, true
	case KEYCODE_DOWN:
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
	if .Option not_in mods && ((r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z')) {
		latin = u8(r)
	}
	// Validate the complete event before looking up a physical key. A client
	// may already supply composed kana or a multi-scalar text event.
	// Apple Kana uses Option+Shift+/ for a full-width question mark.
	// ABC supplies the inverted question mark for that same chord.
	if kana_mode && kc == KEYCODE_SLASH && .Option in mods && .Shift in mods &&
	   (r == '¿' || r == '?' || r == '？') {
		return engine.Key{kind = .Char, r = '？', mods = mods, jis_kana = true}, true
	}
	// On a US keyboard Shift+0x27 (right of ';') produces '"'; keep '"' as typed
	// instead of JIS 'ヶ' while leaving JIS keyboards (which give '*') on 'ヶ'.
	if kana_mode && kc == KEYCODE_QUOTE && .Option not_in mods && .Shift in mods && r == '"' {
		return engine.Key{kind = .Char, r = '"', mods = mods}, true
	}
	// A US keyboard that Karabiner presents as JIS sends '*' for Shift+0x27, the key of 'ヶ'.
	// Option+Shift on the same key (otherwise 'Æ') stands for '"' there, as Option+Shift+/ does
	// for '？'. From here on it is an ordinary Shift key. Option+Shift+digit is no choice:
	// window managers bind it.
	if kana_mode && kc == KEYCODE_QUOTE && .Option in mods && .Shift in mods && (r == 'Æ' || r == '"') {
		return engine.Key{kind = .Char, r = '"', mods = mods - {.Option}}, true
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
