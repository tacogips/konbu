#+build darwin
package imk

import "base:intrinsics"
import "core:unicode/utf8"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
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

// Copy everything Konbu needs from an AppKit NSEvent keyDown into a self-contained value
// (`Raw_Key_Event`) with zero retained Objective-C references and zero heap allocations.
// Returns `is_key_down = false` for nil or non-keyDown events.
capture_nsevent :: proc(event: rawptr) -> (raw: Raw_Key_Event, is_key_down: bool) {
	if event == nil {
		return Raw_Key_Event{}, false
	}
	ev := Id(event)
	if intrinsics.objc_send(NS.UInteger, ev, "type") != NSEVENT_TYPE_KEY_DOWN {
		return Raw_Key_Event{}, false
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

	raw.keycode = intrinsics.objc_send(u16, ev, "keyCode")
	raw.mods = mods

	chars_obj := intrinsics.objc_send(rawptr, ev, "characters")
	if s, s_ok := copy_nsstring_utf8(chars_obj, raw.chars_buf[:]); s_ok {
		raw.chars_ok = true
		raw.chars_len = u8(len(s))
		if len(s) > 0 {
			r, w := utf8.decode_rune_in_string(s)
			if w > 0 && !(r == utf8.RUNE_ERROR && w == 1) && w != len(s) {
				// Multi-scalar string (e.g. NFD decomposed kana "か\u3099" -> NFC "が"):
				// capture canonical single-scalar NFC form while `chars_obj` is live.
				nfc_obj := intrinsics.objc_send(rawptr, Id(chars_obj), "precomposedStringWithCanonicalMapping")
				nfc_buf: [64]u8
				if nfc_s, nfc_ok := copy_nsstring_utf8(nfc_obj, nfc_buf[:]); nfc_ok && len(nfc_s) > 0 {
					nr, nw := utf8.decode_rune_in_string(nfc_s)
					if nw > 0 && !(nr == utf8.RUNE_ERROR && nw == 1) && nw == len(nfc_s) {
						raw.nfc_rune = nr
						raw.has_nfc_rune = true
					}
				}
			}
		}
	}
	return raw, true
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
	raw, is_kd := capture_nsevent(event)
	if !is_kd {
		return engine.Key{}, false
	}
	return translate_raw_key_event(
		&raw,
		kana_mode = kana_mode,
		choose_digits = choose_digits,
		fix_showing = fix_showing,
		us_latin_keys = us_latin_keys,
		keys = keys,
		composing = composing,
		list_open = list_open,
		prediction_visible = prediction_visible,
	)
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
