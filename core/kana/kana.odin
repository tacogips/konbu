package kana

import "raven:spec"

// Romaji-to-kana automaton over a rule table (design 5.1, 5.4).
// Consumes one ASCII byte at a time with up to 4 pending bytes.
// Longest matching rule wins; doubled consonants emit `っ`; `n` before a
// non-vowel other than `y` emits `ん`; `flush` turns a final `n` into `ん`
// and leaves other pending bytes as typed.

MAX_PENDING :: u8(4)
MAX_RULES   :: u32(4096)
NO_RULE     :: u32(0xFFFF_FFFF)

// ASCII lowercase byte constants (raven-ir does not support rune literals).
BYTE_A :: u8(97)
BYTE_B :: u8(98)
BYTE_E :: u8(101)
BYTE_I :: u8(105)
BYTE_N :: u8(110)
BYTE_O :: u8(111)
BYTE_U :: u8(117)
BYTE_Y :: u8(121)
BYTE_Z :: u8(122)

Rule :: struct {
	input:     [4]u8,
	in_len:    u8,   // 1..=4
	out_off:   u32,  // offset into rule output pool (used by caller)
	out_len:   u8,   // byte length in rule output pool
	carry:     [4]u8,
	carry_len: u8,   // 0..=4
}

State :: struct {
	pending:     [4]u8,
	pending_len: u8, // 0..=4
}

Match_Result :: struct {
	rule:       u32,  // index of longest matching rule prefix of buf, or NO_RULE
	matched:    u8,   // input length of matching rule (0 if NO_RULE)
	has_longer: bool, // true iff some rule has buf as a strict prefix
}

Emit_Kind :: enum u8 {
	None,
	Rule,
	Small_Tsu,
	Syllabic_N,
	Raw,
}

Emit :: struct {
	kind:    Emit_Kind,
	rule:    u32,
	raw:     [8]u8,
	raw_len: u8,
}

Step_Result :: struct {
	next:   State,
	first:  Emit,
	second: Emit,
	third:  Emit,
}

Erase_Result :: struct {
	next:   State,
	erased: bool,
}

Single_Result :: struct {
	next: State,
	emit: Emit,
}

// Find the longest rule whose input is a prefix of `buf[0..<buf_len]`,
// and report whether any rule has `buf[0..<buf_len]` as a strict prefix.
@(raven_checked)
match :: proc(buf: [5]u8, buf_len: u8, rules: []Rule) -> Match_Result {
	if buf_len == 0 {
		return Match_Result{rule = NO_RULE, matched = 0, has_longer = false}
	}
	n := u32(len(rules))
	best_rule := NO_RULE
	best_len: u8 = 0
	has_longer := false
	i: u32 = 0
	for i < n {
		spec.decreases(n - i)
		r := rules[i]
		if r.in_len > 0 && r.in_len <= MAX_PENDING {
			cmp_len := r.in_len
			if buf_len < cmp_len {
				cmp_len = buf_len
			}
			eq := true
			if cmp_len >= 1 && r.input[0] != buf[0] {
				eq = false
			}
			if cmp_len >= 2 && r.input[1] != buf[1] {
				eq = false
			}
			if cmp_len >= 3 && r.input[2] != buf[2] {
				eq = false
			}
			if cmp_len >= 4 && r.input[3] != buf[3] {
				eq = false
			}
			if eq {
				if r.in_len <= buf_len {
					if r.in_len > best_len {
						best_rule = i
						best_len = r.in_len
					}
				} else {
					has_longer = true
				}
			}
		}
		i += 1
	}
	return Match_Result{rule = best_rule, matched = best_len, has_longer = has_longer}
}

// Process a single byte starting from an empty pending state.
@(private)
@(raven_checked)
step_single :: proc(b: u8, rules: []Rule) -> Single_Result {
	one := [5]u8{b, 0, 0, 0, 0}
	m := match(one, 1, rules)
	if m.has_longer {
		return Single_Result{
			next = State{pending = [4]u8{b, 0, 0, 0}, pending_len = 1},
			emit = Emit{kind = .None},
		}
	}
	if m.matched == 1 {
		r := rules[m.rule]
		return Single_Result{
			next = State{pending = r.carry, pending_len = r.carry_len},
			emit = Emit{kind = .Rule, rule = m.rule},
		}
	}
	return Single_Result{
		next = State{},
		emit = Emit{kind = .Raw, raw = [8]u8{b, 0, 0, 0, 0, 0, 0, 0}, raw_len = 1},
	}
}

// Consume one ASCII byte `b` from pending state `s`.
@(raven_checked)
step :: proc(s: State, b: u8, rules: []Rule) -> Step_Result {
	buf := [5]u8{0, 0, 0, 0, 0}
	if s.pending_len >= 1 {
		buf[0] = s.pending[0]
	}
	if s.pending_len >= 2 {
		buf[1] = s.pending[1]
	}
	if s.pending_len >= 3 {
		buf[2] = s.pending[2]
	}
	if s.pending_len >= 4 {
		buf[3] = s.pending[3]
	}
	buf[s.pending_len] = b
	buf_len := s.pending_len + 1

	m := match(buf, buf_len, rules)

	// Wait if a longer rule starts with `buf` (necessarily buf_len <= 3 since rules have in_len <= 4).
	if m.has_longer && buf_len <= MAX_PENDING {
		next := State{pending_len = buf_len}
		next.pending[0] = buf[0]
		next.pending[1] = buf[1]
		next.pending[2] = buf[2]
		next.pending[3] = buf[3]
		return Step_Result{
			next   = next,
			first  = Emit{kind = .None},
			second = Emit{kind = .None},
			third  = Emit{kind = .None},
		}
	}

	// Longest matching rule wins.
	if m.matched > 0 {
		r := rules[m.rule]
		first := Emit{kind = .Rule, rule = m.rule}
		if m.matched == buf_len {
			return Step_Result{
				next   = State{pending = r.carry, pending_len = r.carry_len},
				first  = first,
				second = Emit{kind = .None},
				third  = Emit{kind = .None},
			}
		}
		rem_prefix := buf_len - m.matched - 1
		if r.carry_len == 0 && rem_prefix == 0 {
			sr := step_single(b, rules)
			return Step_Result{
				next   = sr.next,
				first  = first,
				second = sr.emit,
				third  = Emit{kind = .None},
			}
		}
		// Collect rule carry followed by any unconsumed suffix bytes before `b`.
		raw := [8]u8{0, 0, 0, 0, 0, 0, 0, 0}
		out_len: u8 = 0
		if r.carry_len >= 1 {
			raw[out_len] = r.carry[0]
			out_len += 1
		}
		if r.carry_len >= 2 {
			raw[out_len] = r.carry[1]
			out_len += 1
		}
		if r.carry_len >= 3 {
			raw[out_len] = r.carry[2]
			out_len += 1
		}
		if r.carry_len >= 4 {
			raw[out_len] = r.carry[3]
			out_len += 1
		}
		j: u8 = 0
		for j < rem_prefix {
			spec.decreases(rem_prefix - j)
			raw[out_len] = buf[m.matched + j]
			out_len += 1
			j += 1
		}
		// Continue romaji matching on `raw[0..<out_len] ++ [b]` when it fits in the 5-byte lookup buffer.
		if out_len <= MAX_PENDING {
			tbuf := [5]u8{0, 0, 0, 0, 0}
			tbuf[0] = raw[0]
			tbuf[1] = raw[1]
			tbuf[2] = raw[2]
			tbuf[3] = raw[3]
			tbuf[out_len] = b
			tlen := out_len + 1
			tm := match(tbuf, tlen, rules)
			if tm.has_longer && tlen <= MAX_PENDING {
				next := State{pending_len = tlen}
				next.pending[0] = tbuf[0]
				next.pending[1] = tbuf[1]
				next.pending[2] = tbuf[2]
				next.pending[3] = tbuf[3]
				return Step_Result{
					next   = next,
					first  = first,
					second = Emit{kind = .None},
					third  = Emit{kind = .None},
				}
			}
			if tm.matched == tlen {
				r2 := rules[tm.rule]
				return Step_Result{
					next   = State{pending = r2.carry, pending_len = r2.carry_len},
					first  = first,
					second = Emit{kind = .Rule, rule = tm.rule},
					third  = Emit{kind = .None},
				}
			}
		}
		sr := step_single(b, rules)
		return Step_Result{
			next   = sr.next,
			first  = first,
			second = Emit{kind = .Raw, raw = raw, raw_len = out_len},
			third  = sr.emit,
		}
	}

	// Built-in doubled consonant and syllabic 'n' rules when not overridden by the table.
	if buf_len == 2 {
		c0 := buf[0]
		c1 := buf[1]
		if c0 == BYTE_N && c1 == BYTE_N {
			return Step_Result{
				next   = State{},
				first  = Emit{kind = .Syllabic_N},
				second = Emit{kind = .None},
				third  = Emit{kind = .None},
			}
		}
		if c0 == c1 && c0 >= BYTE_B && c0 <= BYTE_Z && c0 != BYTE_E && c0 != BYTE_I && c0 != BYTE_O && c0 != BYTE_U && c0 != BYTE_N {
			return Step_Result{
				next   = State{pending = [4]u8{c1, 0, 0, 0}, pending_len = 1},
				first  = Emit{kind = .Small_Tsu},
				second = Emit{kind = .None},
				third  = Emit{kind = .None},
			}
		}
		if c0 == BYTE_N && c1 != BYTE_A && c1 != BYTE_I && c1 != BYTE_U && c1 != BYTE_E && c1 != BYTE_O && c1 != BYTE_Y {
			sr := step_single(c1, rules)
			return Step_Result{
				next   = sr.next,
				first  = Emit{kind = .Syllabic_N},
				second = sr.emit,
				third  = Emit{kind = .None},
			}
		}
	}

	// No rule matched and no prefix matched: emit any prior pending bytes raw, then process `b`.
	if s.pending_len == 0 {
		return Step_Result{
			next   = State{},
			first  = Emit{kind = .Raw, raw = [8]u8{b, 0, 0, 0, 0, 0, 0, 0}, raw_len = 1},
			second = Emit{kind = .None},
			third  = Emit{kind = .None},
		}
	}

	pending_raw := [8]u8{0, 0, 0, 0, 0, 0, 0, 0}
	if s.pending_len >= 1 {
		pending_raw[0] = s.pending[0]
	}
	if s.pending_len >= 2 {
		pending_raw[1] = s.pending[1]
	}
	if s.pending_len >= 3 {
		pending_raw[2] = s.pending[2]
	}
	if s.pending_len >= 4 {
		pending_raw[3] = s.pending[3]
	}
	sr := step_single(b, rules)
	return Step_Result{
		next   = sr.next,
		first  = Emit{kind = .Raw, raw = pending_raw, raw_len = s.pending_len},
		second = sr.emit,
		third  = Emit{kind = .None},
	}
}

// Flush pending bytes at commit/boundary: an exact pending rule fires, a final 'n'
// becomes `ん`, and any other pending bytes are emitted as typed. Nothing remains pending.
@(raven_checked)
flush :: proc(s: State, rules: []Rule) -> Step_Result {
	if s.pending_len == 0 {
		return Step_Result{
			next   = State{},
			first  = Emit{kind = .None},
			second = Emit{kind = .None},
			third  = Emit{kind = .None},
		}
	}
	buf := [5]u8{0, 0, 0, 0, 0}
	if s.pending_len >= 1 {
		buf[0] = s.pending[0]
	}
	if s.pending_len >= 2 {
		buf[1] = s.pending[1]
	}
	if s.pending_len >= 3 {
		buf[2] = s.pending[2]
	}
	if s.pending_len >= 4 {
		buf[3] = s.pending[3]
	}
	m := match(buf, s.pending_len, rules)
	if m.matched == s.pending_len && m.matched > 0 {
		r := rules[m.rule]
		second := Emit{kind = .None}
		if r.carry_len == 1 && r.carry[0] == BYTE_N {
			second = Emit{kind = .Syllabic_N}
		} else if r.carry_len > 0 {
			raw := [8]u8{0, 0, 0, 0, 0, 0, 0, 0}
			if r.carry_len >= 1 {
				raw[0] = r.carry[0]
			}
			if r.carry_len >= 2 {
				raw[1] = r.carry[1]
			}
			if r.carry_len >= 3 {
				raw[2] = r.carry[2]
			}
			if r.carry_len >= 4 {
				raw[3] = r.carry[3]
			}
			second = Emit{kind = .Raw, raw = raw, raw_len = r.carry_len}
		}
		return Step_Result{
			next   = State{},
			first  = Emit{kind = .Rule, rule = m.rule},
			second = second,
			third  = Emit{kind = .None},
		}
	}
	if s.pending_len == 1 && s.pending[0] == BYTE_N {
		return Step_Result{
			next   = State{},
			first  = Emit{kind = .Syllabic_N},
			second = Emit{kind = .None},
			third  = Emit{kind = .None},
		}
	}
	raw := [8]u8{0, 0, 0, 0, 0, 0, 0, 0}
	if s.pending_len >= 1 {
		raw[0] = s.pending[0]
	}
	if s.pending_len >= 2 {
		raw[1] = s.pending[1]
	}
	if s.pending_len >= 3 {
		raw[2] = s.pending[2]
	}
	if s.pending_len >= 4 {
		raw[3] = s.pending[3]
	}
	return Step_Result{
		next   = State{},
		first  = Emit{kind = .Raw, raw = raw, raw_len = s.pending_len},
		second = Emit{kind = .None},
		third  = Emit{kind = .None},
	}
}

// Remove the last pending byte, if any. Returns `erased = false` when nothing is pending.
@(raven_checked)
erase :: proc(s: State) -> Erase_Result {
	if s.pending_len == 0 {
		return Erase_Result{next = s, erased = false}
	}
	next := s
	next.pending_len -= 1
	next.pending[next.pending_len] = 0
	return Erase_Result{next = next, erased = true}
}
