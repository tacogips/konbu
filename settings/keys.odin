package settings

// Single table of rebindable Konbu key actions, macOS virtual key codes, chord parsing
// and formatting, validation (plain typing, reserved basic keys, Konbu duplicates),
// and read-only parser for macOS com.apple.symbolichotkeys (60 / 61) JSON.

import "base:runtime"
import "core:encoding/json"
import "core:strings"

// macOS virtual key codes (HIToolbox/Events.h; matches imk/key_darwin.odin and gekko/window/keys.odin).
VK_A              :: u16(0x00)
VK_S              :: u16(0x01)
VK_D              :: u16(0x02)
VK_F              :: u16(0x03)
VK_H              :: u16(0x04)
VK_G              :: u16(0x05)
VK_Z              :: u16(0x06)
VK_X              :: u16(0x07)
VK_C              :: u16(0x08)
VK_V              :: u16(0x09)
VK_B              :: u16(0x0B)
VK_Q              :: u16(0x0C)
VK_W              :: u16(0x0D)
VK_E              :: u16(0x0E)
VK_R              :: u16(0x0F)
VK_Y              :: u16(0x10)
VK_T              :: u16(0x11)
VK_1              :: u16(0x12)
VK_2              :: u16(0x13)
VK_3              :: u16(0x14)
VK_4              :: u16(0x15)
VK_6              :: u16(0x16)
VK_5              :: u16(0x17)
VK_EQUAL          :: u16(0x18)
VK_9              :: u16(0x19)
VK_7              :: u16(0x1A)
VK_MINUS          :: u16(0x1B)
VK_8              :: u16(0x1C)
VK_0              :: u16(0x1D)
VK_RIGHT_BRACKET  :: u16(0x1E)
VK_O              :: u16(0x1F)
VK_U              :: u16(0x20)
VK_LEFT_BRACKET   :: u16(0x21)
VK_I              :: u16(0x22)
VK_P              :: u16(0x23)
VK_RETURN         :: u16(0x24)
VK_L              :: u16(0x25)
VK_J              :: u16(0x26)
VK_QUOTE          :: u16(0x27)
VK_K              :: u16(0x28)
VK_SEMICOLON      :: u16(0x29)
VK_BACKSLASH      :: u16(0x2A)
VK_COMMA          :: u16(0x2B)
VK_SLASH          :: u16(0x2C)
VK_N              :: u16(0x2D)
VK_M              :: u16(0x2E)
VK_PERIOD         :: u16(0x2F)
VK_TAB            :: u16(0x30)
VK_SPACE          :: u16(0x31)
VK_GRAVE          :: u16(0x32)
VK_BACKSPACE      :: u16(0x33)
VK_ESCAPE         :: u16(0x35)
VK_RIGHT_COMMAND  :: u16(0x36)
VK_COMMAND        :: u16(0x37)
VK_SHIFT          :: u16(0x38)
VK_CAPS_LOCK      :: u16(0x39)
VK_OPTION         :: u16(0x3A)
VK_CONTROL        :: u16(0x3B)
VK_RIGHT_SHIFT    :: u16(0x3C)
VK_RIGHT_OPTION   :: u16(0x3D)
VK_RIGHT_CONTROL  :: u16(0x3E)
VK_FUNCTION       :: u16(0x3F)
VK_F17            :: u16(0x40)
VK_ENTER_PAD      :: u16(0x4C)
VK_F18            :: u16(0x4F)
VK_F19            :: u16(0x50)
VK_F20            :: u16(0x5A)
VK_F5             :: u16(0x60)
VK_F6             :: u16(0x61)
VK_F7             :: u16(0x62)
VK_F3             :: u16(0x63)
VK_F8             :: u16(0x64)
VK_F9             :: u16(0x65)
VK_F11            :: u16(0x67)
VK_F13            :: u16(0x69)
VK_F16            :: u16(0x6A)
VK_F14            :: u16(0x6B)
VK_F10            :: u16(0x6D)
VK_F12            :: u16(0x6F)
VK_F15            :: u16(0x71)
VK_HOME           :: u16(0x73)
VK_PAGE_UP        :: u16(0x74)
VK_FORWARD_DELETE :: u16(0x75)
VK_F4             :: u16(0x76)
VK_END            :: u16(0x77)
VK_F2             :: u16(0x78)
VK_PAGE_DOWN      :: u16(0x79)
VK_F1             :: u16(0x7A)
VK_LEFT           :: u16(0x7B)
VK_RIGHT          :: u16(0x7C)
VK_DOWN           :: u16(0x7D)
VK_UP             :: u16(0x7E)

Key_Mod :: enum u8 {
	Control,
	Option,
	Shift,
	Command,
}

Key_Mods :: bit_set[Key_Mod; u8]

Key_Chord :: struct {
	keycode: u16,
	mods:    Key_Mods,
}

MAX_CHORDS_PER_ACTION :: 8

Key_Binding :: struct {
	chords: [MAX_CHORDS_PER_ACTION]Key_Chord,
	count:  u8,
}

Key_Action :: enum u8 {
	Next_Candidate,
	Prev_Candidate,
	Open_Candidates,
	Word_Left,
	Word_Right,
	Shrink_Word,
	Extend_Word,
	Erase,
	Cancel,
	Take_Prediction,
	Range_Check,
	Undo,
}

KEY_ACTION_COUNT :: len(Key_Action)

Key_Map :: [Key_Action]Key_Binding

Chord_Error :: enum u8 {
	None,
	Unreadable,
	Plain_Typing,
	Reserved_Basic,
	Duplicate_In_Action,
	Duplicate_In_Konbu,
}

System_Hotkey :: struct {
	id:      int, // 60 (previous input source) or 61 (next input source)
	enabled: bool,
	chord:   Key_Chord,
}

@(private = "file")
Key_Name_Entry :: struct {
	keycode: u16,
	name:    string,
	display: string,
	typing:  bool, // letter, digit, or symbol (requires Control, Option, or Command)
}

@(private = "file")
KEY_NAME_TABLE := [?]Key_Name_Entry{
	// Letters
	{VK_A, "a", "A", true},
	{VK_B, "b", "B", true},
	{VK_C, "c", "C", true},
	{VK_D, "d", "D", true},
	{VK_E, "e", "E", true},
	{VK_F, "f", "F", true},
	{VK_G, "g", "G", true},
	{VK_H, "h", "H", true},
	{VK_I, "i", "I", true},
	{VK_J, "j", "J", true},
	{VK_K, "k", "K", true},
	{VK_L, "l", "L", true},
	{VK_M, "m", "M", true},
	{VK_N, "n", "N", true},
	{VK_O, "o", "O", true},
	{VK_P, "p", "P", true},
	{VK_Q, "q", "Q", true},
	{VK_R, "r", "R", true},
	{VK_S, "s", "S", true},
	{VK_T, "t", "T", true},
	{VK_U, "u", "U", true},
	{VK_V, "v", "V", true},
	{VK_W, "w", "W", true},
	{VK_X, "x", "X", true},
	{VK_Y, "y", "Y", true},
	{VK_Z, "z", "Z", true},
	// Digits
	{VK_0, "0", "0", true},
	{VK_1, "1", "1", true},
	{VK_2, "2", "2", true},
	{VK_3, "3", "3", true},
	{VK_4, "4", "4", true},
	{VK_5, "5", "5", true},
	{VK_6, "6", "6", true},
	{VK_7, "7", "7", true},
	{VK_8, "8", "8", true},
	{VK_9, "9", "9", true},
	// Symbols
	{VK_MINUS, "-", "-", true},
	{VK_EQUAL, "=", "=", true},
	{VK_LEFT_BRACKET, "[", "[", true},
	{VK_RIGHT_BRACKET, "]", "]", true},
	{VK_BACKSLASH, "\\", "\\", true},
	{VK_SEMICOLON, ";", ";", true},
	{VK_QUOTE, "'", "'", true},
	{VK_COMMA, ",", ",", true},
	{VK_PERIOD, ".", ".", true},
	{VK_SLASH, "/", "/", true},
	{VK_GRAVE, "`", "`", true},
	// Named / non-typing keys
	{VK_SPACE, "space", "Space", false},
	{VK_RETURN, "return", "Return", false},
	{VK_TAB, "tab", "Tab", false},
	{VK_BACKSPACE, "backspace", "Backspace", false},
	{VK_FORWARD_DELETE, "forward_delete", "ForwardDelete", false},
	{VK_ESCAPE, "escape", "Escape", false},
	{VK_LEFT, "left", "Left", false},
	{VK_RIGHT, "right", "Right", false},
	{VK_UP, "up", "Up", false},
	{VK_DOWN, "down", "Down", false},
	{VK_HOME, "home", "Home", false},
	{VK_END, "end", "End", false},
	{VK_PAGE_UP, "page_up", "PageUp", false},
	{VK_PAGE_DOWN, "page_down", "PageDown", false},
	{VK_F1, "f1", "F1", false},
	{VK_F2, "f2", "F2", false},
	{VK_F3, "f3", "F3", false},
	{VK_F4, "f4", "F4", false},
	{VK_F5, "f5", "F5", false},
	{VK_F6, "f6", "F6", false},
	{VK_F7, "f7", "F7", false},
	{VK_F8, "f8", "F8", false},
	{VK_F9, "f9", "F9", false},
	{VK_F10, "f10", "F10", false},
	{VK_F11, "f11", "F11", false},
	{VK_F12, "f12", "F12", false},
	{VK_F13, "f13", "F13", false},
	{VK_F14, "f14", "F14", false},
	{VK_F15, "f15", "F15", false},
	{VK_F16, "f16", "F16", false},
	{VK_F17, "f17", "F17", false},
	{VK_F18, "f18", "F18", false},
	{VK_F19, "f19", "F19", false},
	{VK_F20, "f20", "F20", false},
}

// Single canonical table of default key chords for every Konbu action.
default_keys :: proc "contextless" () -> Key_Map {
	km: Key_Map
	km[.Next_Candidate] = Key_Binding{
		chords = {
			0 = {keycode = VK_DOWN},
			1 = {keycode = VK_N, mods = {.Control}},
		},
		count = 2,
	}
	km[.Prev_Candidate] = Key_Binding{
		chords = {
			0 = {keycode = VK_UP},
			1 = {keycode = VK_P, mods = {.Control}},
		},
		count = 2,
	}
	km[.Open_Candidates] = Key_Binding{
		chords = {
			0 = {keycode = VK_SPACE},
			1 = {keycode = VK_DOWN},
			2 = {keycode = VK_N, mods = {.Control}},
		},
		count = 3,
	}
	km[.Word_Left] = Key_Binding{
		chords = {
			0 = {keycode = VK_LEFT},
			1 = {keycode = VK_J, mods = {.Control}},
		},
		count = 2,
	}
	km[.Word_Right] = Key_Binding{
		chords = {
			0 = {keycode = VK_RIGHT},
			1 = {keycode = VK_K, mods = {.Control}},
		},
		count = 2,
	}
	km[.Shrink_Word] = Key_Binding{
		chords = {
			0 = {keycode = VK_LEFT, mods = {.Shift}},
			1 = {keycode = VK_B, mods = {.Control}},
		},
		count = 2,
	}
	km[.Extend_Word] = Key_Binding{
		chords = {
			0 = {keycode = VK_RIGHT, mods = {.Shift}},
			1 = {keycode = VK_F, mods = {.Control}},
		},
		count = 2,
	}
	km[.Erase] = Key_Binding{
		chords = {
			0 = {keycode = VK_BACKSPACE},
			1 = {keycode = VK_H, mods = {.Control}},
		},
		count = 2,
	}
	km[.Cancel] = Key_Binding{
		chords = {
			0 = {keycode = VK_ESCAPE},
			1 = {keycode = VK_G, mods = {.Control}},
		},
		count = 2,
	}
	km[.Take_Prediction] = Key_Binding{
		chords = {
			0 = {keycode = VK_TAB},
		},
		count = 1,
	}
	km[.Range_Check] = Key_Binding{
		chords = {
			0 = {keycode = VK_R, mods = {.Control, .Shift}},
		},
		count = 1,
	}
	km[.Undo] = Key_Binding{
		chords = {
			0 = {keycode = VK_BACKSPACE, mods = {.Control}},
		},
		count = 1,
	}
	return km
}

key_action_name :: proc "contextless" (a: Key_Action) -> string {
	switch a {
	case .Next_Candidate:  return "next_candidate"
	case .Prev_Candidate:  return "prev_candidate"
	case .Open_Candidates: return "open_candidates"
	case .Word_Left:       return "word_left"
	case .Word_Right:      return "word_right"
	case .Shrink_Word:     return "shrink_word"
	case .Extend_Word:     return "extend_word"
	case .Erase:           return "erase"
	case .Cancel:          return "cancel"
	case .Take_Prediction: return "take_prediction"
	case .Range_Check:     return "range_check"
	case .Undo:            return "undo"
	}
	return ""
}

parse_key_action :: proc "contextless" (s: string) -> (Key_Action, bool) {
	switch s {
	case "next_candidate":  return .Next_Candidate, true
	case "prev_candidate":  return .Prev_Candidate, true
	case "open_candidates": return .Open_Candidates, true
	case "word_left":       return .Word_Left, true
	case "word_right":      return .Word_Right, true
	case "shrink_word":     return .Shrink_Word, true
	case "extend_word":     return .Extend_Word, true
	case "erase":           return .Erase, true
	case "cancel":          return .Cancel, true
	case "take_prediction": return .Take_Prediction, true
	case "range_check":     return .Range_Check, true
	case "undo":            return .Undo, true
	}
	return .Next_Candidate, false
}

key_binding_equal :: proc "contextless" (a, b: Key_Binding) -> bool {
	if a.count != b.count || a.count > MAX_CHORDS_PER_ACTION {
		return false
	}
	for i in 0 ..< int(a.count) {
		if a.chords[i] != b.chords[i] {
			return false
		}
	}
	return true
}

key_map_equal :: proc "contextless" (a, b: Key_Map) -> bool {
	for act in Key_Action {
		if !key_binding_equal(a[act], b[act]) {
			return false
		}
	}
	return true
}

action_has_chord :: proc "contextless" (b: Key_Binding, c: Key_Chord) -> bool {
	n := min(int(b.count), MAX_CHORDS_PER_ACTION)
	for i in 0 ..< n {
		if b.chords[i] == c {
			return true
		}
	}
	return false
}

is_modifier_keycode :: proc "contextless" (kc: u16) -> bool {
	switch kc {
	case VK_COMMAND, VK_RIGHT_COMMAND, VK_SHIFT, VK_RIGHT_SHIFT,
	     VK_CAPS_LOCK, VK_OPTION, VK_RIGHT_OPTION, VK_CONTROL, VK_RIGHT_CONTROL, VK_FUNCTION:
		return true
	}
	return false
}

@(private = "file")
lookup_key_name_entry :: proc "contextless" (kc: u16) -> (Key_Name_Entry, bool) {
	norm_kc := VK_RETURN if kc == VK_ENTER_PAD else kc
	for ent in KEY_NAME_TABLE {
		if ent.keycode == norm_kc {
			return ent, true
		}
	}
	return {}, false
}

is_known_keycode :: proc "contextless" (kc: u16) -> bool {
	_, ok := lookup_key_name_entry(kc)
	return ok
}

is_typing_keycode :: proc "contextless" (kc: u16) -> bool {
	ent, ok := lookup_key_name_entry(kc)
	return ok && ent.typing
}

// Open_Candidates acts only while the list is closed, and Next_Candidate only while open;
// their defaults deliberately share Down and Control+N. All other action pairs must be disjoint.
actions_may_share_chord :: proc "contextless" (a, b: Key_Action) -> bool {
	return (a == .Open_Candidates && b == .Next_Candidate) ||
		(a == .Next_Candidate && b == .Open_Candidates)
}

// Basic unmodified keys (Return, Space, Escape, Backspace, arrows) always keep their basic
// function so nobody can lock themselves out, and may not be reassigned to another action.
is_reserved_basic_chord_allowed :: proc "contextless" (c: Key_Chord, act: Key_Action) -> (is_reserved: bool, allowed: bool) {
	if c.mods != {} {
		return false, true
	}
	kc := VK_RETURN if c.keycode == VK_ENTER_PAD else c.keycode
	switch kc {
	case VK_RETURN:
		return true, false
	case VK_SPACE:
		return true, act == .Open_Candidates
	case VK_ESCAPE:
		return true, act == .Cancel
	case VK_BACKSPACE:
		return true, act == .Erase
	case VK_LEFT:
		return true, act == .Word_Left
	case VK_RIGHT:
		return true, act == .Word_Right
	case VK_UP:
		return true, act == .Prev_Candidate
	case VK_DOWN:
		return true, act == .Next_Candidate || act == .Open_Candidates
	}
	return false, true
}

@(private = "file")
ascii_lower_eq :: proc "contextless" (a, b: string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		ca := a[i]
		if ca >= 'A' && ca <= 'Z' {
			ca += 'a' - 'A'
		}
		if ca != b[i] {
			return false
		}
	}
	return true
}

@(private = "file")
parse_key_token :: proc "contextless" (tok: string) -> (u16, bool) {
	if len(tok) == 0 {
		return 0, false
	}
	for ent in KEY_NAME_TABLE {
		if ascii_lower_eq(tok, ent.name) {
			return ent.keycode, true
		}
	}
	if ascii_lower_eq(tok, "enter")    { return VK_RETURN, true }
	if ascii_lower_eq(tok, "delete")   { return VK_BACKSPACE, true }
	if ascii_lower_eq(tok, "del")      { return VK_FORWARD_DELETE, true }
	if ascii_lower_eq(tok, "esc")      { return VK_ESCAPE, true }
	if ascii_lower_eq(tok, "pageup")   { return VK_PAGE_UP, true }
	if ascii_lower_eq(tok, "pagedown") { return VK_PAGE_DOWN, true }
	return 0, false
}

// Parse a chord string such as "ctrl+n", "shift+right", "ctrl+shift+r", "ctrl+backspace".
// Rejects empty tokens, unknown modifiers/keys, duplicate modifiers, or trailing '+'.
parse_chord :: proc "contextless" (raw: string) -> (Key_Chord, bool) {
	if len(raw) == 0 {
		return {}, false
	}
	// Reject leading/trailing whitespace or control characters.
	for i in 0 ..< len(raw) {
		if raw[i] <= 0x20 || raw[i] >= 0x7F {
			return {}, false
		}
	}
	mods: Key_Mods
	pos := 0
	for {
		plus := -1
		for i := pos; i < len(raw); i += 1 {
			if raw[i] == '+' {
				plus = i
				break
			}
		}
		if plus < 0 {
			tok := raw[pos:]
			kc, ok := parse_key_token(tok)
			if !ok {
				return {}, false
			}
			return Key_Chord{keycode = kc, mods = mods}, true
		}
		tok := raw[pos:plus]
		if len(tok) == 0 {
			return {}, false
		}
		mod: Key_Mod
		if ascii_lower_eq(tok, "ctrl") || ascii_lower_eq(tok, "control") {
			mod = .Control
		} else if ascii_lower_eq(tok, "opt") || ascii_lower_eq(tok, "option") || ascii_lower_eq(tok, "alt") {
			mod = .Option
		} else if ascii_lower_eq(tok, "shift") {
			mod = .Shift
		} else if ascii_lower_eq(tok, "cmd") || ascii_lower_eq(tok, "command") || ascii_lower_eq(tok, "meta") {
			mod = .Command
		} else {
			return {}, false
		}
		if mod in mods {
			return {}, false
		}
		mods += {mod}
		pos = plus + 1
		if pos >= len(raw) {
			return {}, false
		}
	}
}

@(private = "file")
append_str_buf :: proc "contextless" (buf: []u8, pos: ^int, s: string) -> bool {
	if pos^ + len(s) > len(buf) {
		return false
	}
	for i in 0 ..< len(s) {
		buf[pos^ + i] = s[i]
	}
	pos^ += len(s)
	return true
}

// Format a chord in canonical JSON text form ("ctrl+n", "shift+right", "ctrl+backspace").
format_chord :: proc "contextless" (c: Key_Chord, buf: []u8) -> (string, bool) {
	ent, ok := lookup_key_name_entry(c.keycode)
	if !ok {
		return "", false
	}
	pos := 0
	if .Control in c.mods { if !append_str_buf(buf, &pos, "ctrl+")  { return "", false } }
	if .Option  in c.mods { if !append_str_buf(buf, &pos, "opt+")   { return "", false } }
	if .Shift   in c.mods { if !append_str_buf(buf, &pos, "shift+") { return "", false } }
	if .Command in c.mods { if !append_str_buf(buf, &pos, "cmd+")   { return "", false } }
	if !append_str_buf(buf, &pos, ent.name) {
		return "", false
	}
	return string(buf[:pos]), true
}

// Format a chord for display in the settings UI ("Control+N", "Shift+Right", "Backspace").
format_chord_display :: proc "contextless" (c: Key_Chord, buf: []u8) -> (string, bool) {
	ent, ok := lookup_key_name_entry(c.keycode)
	if !ok {
		return "", false
	}
	pos := 0
	if .Control in c.mods { if !append_str_buf(buf, &pos, "Control+") { return "", false } }
	if .Option  in c.mods { if !append_str_buf(buf, &pos, "Option+")  { return "", false } }
	if .Shift   in c.mods { if !append_str_buf(buf, &pos, "Shift+")   { return "", false } }
	if .Command in c.mods { if !append_str_buf(buf, &pos, "Command+") { return "", false } }
	if !append_str_buf(buf, &pos, ent.display) {
		return "", false
	}
	return string(buf[:pos]), true
}

// Validate a single chord before placing it into `km[action]` (replacing `replace_idx` if >= 0,
// or appending if `replace_idx < 0`).
validate_chord_for_action :: proc "contextless" (
	km: Key_Map,
	action: Key_Action,
	replace_idx: int,
	raw_chord: Key_Chord,
) -> (err: Chord_Error, conflict_action: Key_Action) {
	c := raw_chord
	if c.keycode == VK_ENTER_PAD {
		c.keycode = VK_RETURN
	}
	if is_modifier_keycode(c.keycode) {
		return .Unreadable, action
	}
	ent, ok := lookup_key_name_entry(c.keycode)
	if !ok {
		return .Unreadable, action
	}
	if ent.typing && (c.mods & {.Control, .Option, .Command}) == {} {
		return .Plain_Typing, action
	}
	if is_res, allowed := is_reserved_basic_chord_allowed(c, action); is_res && !allowed {
		return .Reserved_Basic, action
	}
	b := km[action]
	n := min(int(b.count), MAX_CHORDS_PER_ACTION)
	for i in 0 ..< n {
		if i == replace_idx {
			continue
		}
		if b.chords[i] == c {
			return .Duplicate_In_Action, action
		}
	}
	for other in Key_Action {
		if other == action || actions_may_share_chord(action, other) {
			continue
		}
		if action_has_chord(km[other], c) {
			return .Duplicate_In_Konbu, other
		}
	}
	return .None, action
}

// Validate a complete Key_Map (every chord readable, no plain typing, no reserved basic
// hijack, no intra-action duplicates, and no cross-action duplicates outside Open/Next).
key_map_valid :: proc "contextless" (km: Key_Map) -> bool {
	for act in Key_Action {
		b := km[act]
		if b.count > MAX_CHORDS_PER_ACTION {
			return false
		}
		for i in 0 ..< int(b.count) {
			err, _ := validate_chord_for_action(km, act, i, b.chords[i])
			if err != .None {
				return false
			}
		}
	}
	return true
}

// Parse a JSON string array like `["ctrl+n", "down"]` into a Key_Binding for `action`.
@(private = "file")
parse_action_chords_raw :: proc(raw: string, action: Key_Action, allocator: runtime.Allocator) -> (Key_Binding, bool) {
	data := transmute([]u8)raw
	p := skip_ws(data, 0)
	if p >= len(data) || data[p] != '[' {
		return {}, false
	}
	p = skip_ws(data, p + 1)
	if p >= len(data) {
		return {}, false
	}
	out: Key_Binding
	if data[p] == ']' {
		p = skip_ws(data, p + 1)
		return out, p == len(data)
	}
	for {
		p = skip_ws(data, p)
		s_start := p
		s_end, sok := scan_json_string(data, s_start)
		if !sok {
			return {}, false
		}
		s_val, dok := decode_json_string(data[s_start:s_end], allocator)
		if !dok {
			return {}, false
		}
		chord, cok := parse_chord(s_val)
		delete(s_val, allocator)
		if !cok {
			return {}, false
		}
		if chord.keycode == VK_ENTER_PAD {
			chord.keycode = VK_RETURN
		}
		ent, k_ok := lookup_key_name_entry(chord.keycode)
		if !k_ok || is_modifier_keycode(chord.keycode) {
			return {}, false
		}
		if ent.typing && (chord.mods & {.Control, .Option, .Command}) == {} {
			return {}, false
		}
		if is_res, allowed := is_reserved_basic_chord_allowed(chord, action); is_res && !allowed {
			return {}, false
		}
		if int(out.count) >= MAX_CHORDS_PER_ACTION {
			return {}, false
		}
		for i in 0 ..< int(out.count) {
			if out.chords[i] == chord {
				return {}, false
			}
		}
		out.chords[out.count] = chord
		out.count += 1

		p = skip_ws(data, s_end)
		if p >= len(data) {
			return {}, false
		}
		if data[p] == ']' {
			p = skip_ws(data, p + 1)
			return out, p == len(data)
		}
		if data[p] != ',' {
			return {}, false
		}
		p += 1
	}
}

// Parse the top-level `"keys"` JSON object.
// Refuses unknown actions, unreadable chords, plain-typing chords, reserved basic key hijacks,
// and chords used twice across incompatible actions, keeping the default of each refused
// action and reporting `had_invalid = true` without marking settings.json broken.
@(private)
parse_keys_raw :: proc(raw: string, allocator: runtime.Allocator) -> (km: Key_Map, had_invalid: bool) {
	defs := default_keys()
	km = defs
	members, mok := parse_top_level_object(transmute([]u8)raw, allocator)
	if !mok {
		return defs, true
	}
	defer destroy_raw_members(&members, allocator)

	customized: [Key_Action]bool
	// Pass 1: parse each action's own array and validate per-action syntax / safety.
	for m in members {
		act, aok := parse_key_action(m.key)
		if !aok {
			had_invalid = true
			continue
		}
		b, bok := parse_action_chords_raw(m.raw_value, act, allocator)
		if !bok {
			had_invalid = true
			km[act] = defs[act]
			customized[act] = false
			continue
		}
		km[act] = b
		customized[act] = true
	}

	// Pass 2: resolve cross-action duplicate chords. Reverting offending custom actions
	// converges in at most KEY_ACTION_COUNT iterations because `defs` is conflict-free.
	for _ in 0 ..< KEY_ACTION_COUNT {
		conflict_found := false
		to_revert: [Key_Action]bool
		for a in Key_Action {
			ba := km[a]
			for b in Key_Action {
				if u8(b) <= u8(a) || actions_may_share_chord(a, b) {
					continue
				}
				bb := km[b]
				shared := false
				for i in 0 ..< int(ba.count) {
					if action_has_chord(bb, ba.chords[i]) {
						shared = true
						break
					}
				}
				if shared {
					conflict_found = true
					had_invalid = true
					if customized[a] && !customized[b] {
						to_revert[a] = true
					} else if !customized[a] && customized[b] {
						to_revert[b] = true
					} else {
						to_revert[a] = true
						to_revert[b] = true
					}
				}
			}
		}
		if !conflict_found {
			break
		}
		for act in Key_Action {
			if to_revert[act] {
				km[act] = defs[act]
				customized[act] = false
			}
		}
	}
	return km, had_invalid
}

// Serialize only actions whose chords differ from `default_keys()` into a JSON object.
// Returns `has_diff = false` when all actions match defaults (so `"keys"` can be omitted).
@(private)
format_keys_diff_json :: proc(km: Key_Map, allocator: runtime.Allocator) -> (json_str: string, has_diff: bool, ok: bool) {
	defs := default_keys()
	diff_count := 0
	for act in Key_Action {
		if !key_binding_equal(km[act], defs[act]) {
			diff_count += 1
		}
	}
	if diff_count == 0 {
		return "", false, true
	}

	sb, berr := strings.builder_make(0, 128, allocator)
	if berr != nil {
		return "", false, false
	}
	defer strings.builder_destroy(&sb)

	if _, werr := strings.write_string(&sb, "{\n"); werr != nil {
		return "", false, false
	}
	written := 0
	for act in Key_Action {
		if key_binding_equal(km[act], defs[act]) {
			continue
		}
		if _, werr := strings.write_string(&sb, "    "); werr != nil { return "", false, false }
		if !write_json_string(&sb, key_action_name(act)) { return "", false, false }
		if _, werr := strings.write_string(&sb, ": ["); werr != nil { return "", false, false }
		b := km[act]
		cbuf: [64]u8
		for i in 0 ..< int(b.count) {
			if i > 0 {
				if _, werr := strings.write_string(&sb, ", "); werr != nil { return "", false, false }
			}
			cs, cok := format_chord(b.chords[i], cbuf[:])
			if !cok {
				return "", false, false
			}
			if !write_json_string(&sb, cs) { return "", false, false }
		}
		if _, werr := strings.write_byte(&sb, ']'); werr != nil { return "", false, false }
		written += 1
		if written < diff_count {
			if _, werr := strings.write_string(&sb, ",\n"); werr != nil { return "", false, false }
		} else {
			if _, werr := strings.write_byte(&sb, '\n'); werr != nil { return "", false, false }
		}
	}
	if _, werr := strings.write_string(&sb, "  }"); werr != nil {
		return "", false, false
	}
	cloned, cerr := strings.clone(strings.to_string(sb), allocator)
	if cerr != nil {
		return "", false, false
	}
	return cloned, true, true
}

// Parse JSON converted from `com.apple.symbolichotkeys.plist` (via `plutil -convert json`)
// and extract enabled macOS input-source switch shortcuts 60 and 61. Read-only, portable.
parse_symbolic_hotkeys_json :: proc(data: []u8, allocator := context.allocator) -> (hotkeys: [2]System_Hotkey, count: int) {
	if len(data) == 0 {
		return {}, 0
	}
	val, jerr := json.parse(data, .JSON, true, allocator)
	if jerr != .None {
		return {}, 0
	}
	defer json.destroy_value(val, allocator)

	root, root_ok := val.(json.Object)
	if !root_ok {
		return {}, 0
	}
	ash_val, ash_exists := root["AppleSymbolicHotKeys"]
	if !ash_exists {
		return {}, 0
	}
	ash, ash_ok := ash_val.(json.Object)
	if !ash_ok {
		return {}, 0
	}

	json_to_int :: proc(v: json.Value) -> (i64, bool) {
		#partial switch x in v {
		case json.Integer:
			return x, true
		case json.Float:
			return i64(x), true
		}
		return 0, false
	}

	targets := [2]struct {
		key: string,
		id:  int,
	}{
		{"60", 60},
		{"61", 61},
	}

	for tgt in targets {
		ent_val, ok := ash[tgt.key]
		if !ok {
			continue
		}
		ent, eok := ent_val.(json.Object)
		if !eok {
			continue
		}
		enabled := false
		if en_val, has_en := ent["enabled"]; has_en {
			#partial switch b in en_val {
			case json.Boolean:
				enabled = b
			case json.Integer:
				enabled = b != 0
			}
		}
		if !enabled {
			continue
		}
		v_val, has_v := ent["value"]
		if !has_v {
			continue
		}
		v_obj, vok := v_val.(json.Object)
		if !vok {
			continue
		}
		p_val, has_p := v_obj["parameters"]
		if !has_p {
			continue
		}
		params, pok := p_val.(json.Array)
		if !pok || len(params) < 3 {
			continue
		}
		kc_i, kc_ok := json_to_int(params[1])
		flags_i, fl_ok := json_to_int(params[2])
		if !kc_ok || !fl_ok || kc_i < 0 || kc_i > 0xFFFF || flags_i < 0 {
			continue
		}
		kc := u16(kc_i)
		if kc == VK_ENTER_PAD {
			kc = VK_RETURN
		}
		if !is_known_keycode(kc) {
			continue
		}
		flags := u64(flags_i)
		mods: Key_Mods
		if (flags & (u64(1) << 17)) != 0 { mods += {.Shift} }
		if (flags & (u64(1) << 18)) != 0 { mods += {.Control} }
		if (flags & (u64(1) << 19)) != 0 { mods += {.Option} }
		if (flags & (u64(1) << 20)) != 0 { mods += {.Command} }

		hotkeys[count] = System_Hotkey{
			id      = tgt.id,
			enabled = true,
			chord   = Key_Chord{keycode = kc, mods = mods},
		}
		count += 1
	}
	return hotkeys, count
}

// Return the matching macOS input source shortcut ID (60 or 61) if `chord` conflicts with one.
find_system_hotkey_conflict :: proc "contextless" (hotkeys: []System_Hotkey, chord: Key_Chord) -> (int, bool) {
	c := chord
	if c.keycode == VK_ENTER_PAD {
		c.keycode = VK_RETURN
	}
	for hk in hotkeys {
		if hk.enabled && hk.chord == c {
			return hk.id, true
		}
	}
	return 0, false
}
