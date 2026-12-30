package konbu_dict

import "core:strings"

// Simple deterministic regex matcher for Mozc rule files:
//   segmenter.def, boundary.def, pos_matcher_rule.def
//
// Supported syntax (exact match to Mozc's gen_segmenter_code.py / gen_boundary_data.py / pos_util.py):
//   - Anchored at start of string (like Python `re.match`)
//   - `^` matches position 0
//   - `$` matches end of string
//   - `*` expands to `[^,]+` (one or more non-comma bytes)
//   - `(...)` grouping and `|` alternation
//   - Optional `require_field_boundary`: if true, match must end at `,` or end of string (`(?:,|$)`)

Node_Kind :: enum u8 {
	Literal,
	Wildcard,   // * -> [^,]+
	Anchor_Bol, // ^
	Anchor_Eol, // $
	Seq,
	Alt,
}

Node :: struct {
	kind:     Node_Kind,
	lit:      string, // borrowed slice into pattern string
	children: []int,  // indices into Pattern.nodes
}

Pattern :: struct {
	nodes:                  [dynamic]Node,
	root:                   int,
	require_field_boundary: bool,
}

pattern_destroy :: proc(p: ^Pattern) {
	if p == nil {
		return
	}
	for n in p.nodes {
		delete(n.children)
	}
	delete(p.nodes)
	p^ = Pattern{}
}

@(private = "file")
Parser :: struct {
	src: string,
	pos: int,
	out: ^Pattern,
	err: bool,
}

pattern_compile :: proc(src: string, require_field_boundary := false) -> (Pattern, bool) {
	p := Pattern{
		nodes                  = make([dynamic]Node),
		root                   = -1,
		require_field_boundary = require_field_boundary,
	}
	ok := false
	defer if !ok {
		pattern_destroy(&p)
	}
	parser := Parser{
		src = src,
		pos = 0,
		out = &p,
	}
	root := parse_alt(&parser)
	if parser.err || parser.pos != len(src) {
		return Pattern{}, false
	}
	p.root = root
	ok = true
	return p, true
}

@(private = "file")
add_node :: proc(p: ^Parser, n: Node) -> int {
	idx := len(p.out.nodes)
	_, err := append(&p.out.nodes, n)
	if err != nil {
		p.err = true
		return 0
	}
	return idx
}

@(private = "file")
parse_alt :: proc(p: ^Parser) -> int {
	branches := make([dynamic]int)
	defer delete(branches)

	first := parse_seq(p)
	if p.err do return 0
	_, err := append(&branches, first)
	if err != nil {
		p.err = true
		return 0
	}

	for !p.err && p.pos < len(p.src) && p.src[p.pos] == '|' {
		p.pos += 1
		next := parse_seq(p)
		if p.err do return 0
		_, err = append(&branches, next)
		if err != nil {
			p.err = true
			return 0
		}
	}

	if len(branches) == 1 {
		return branches[0]
	}
	ch := make([]int, len(branches))
	copy(ch, branches[:])
	return add_node(p, Node{kind = .Alt, children = ch})
}

@(private = "file")
parse_seq :: proc(p: ^Parser) -> int {
	items := make([dynamic]int)
	defer delete(items)

	for !p.err && p.pos < len(p.src) {
		b := p.src[p.pos]
		if b == ')' || b == '|' {
			break
		}
		if b == '(' {
			p.pos += 1
			inner := parse_alt(p)
			if p.err || p.pos >= len(p.src) || p.src[p.pos] != ')' {
				p.err = true
				return 0
			}
			p.pos += 1
			_, err := append(&items, inner)
			if err != nil {
				p.err = true
				return 0
			}
		} else if b == '*' {
			p.pos += 1
			_, err := append(&items, add_node(p, Node{kind = .Wildcard}))
			if err != nil {
				p.err = true
				return 0
			}
		} else if b == '^' {
			p.pos += 1
			_, err := append(&items, add_node(p, Node{kind = .Anchor_Bol}))
			if err != nil {
				p.err = true
				return 0
			}
		} else if b == '$' {
			p.pos += 1
			_, err := append(&items, add_node(p, Node{kind = .Anchor_Eol}))
			if err != nil {
				p.err = true
				return 0
			}
		} else {
			start := p.pos
			for p.pos < len(p.src) {
				c := p.src[p.pos]
				if c == '(' || c == ')' || c == '|' || c == '*' || c == '^' || c == '$' {
					break
				}
				p.pos += 1
			}
			_, err := append(&items, add_node(p, Node{kind = .Literal, lit = p.src[start:p.pos]}))
			if err != nil {
				p.err = true
				return 0
			}
		}
	}

	if len(items) == 1 {
		return items[0]
	}
	ch := make([]int, len(items))
	copy(ch, items[:])
	return add_node(p, Node{kind = .Seq, children = ch})
}

// Match `p` anchored at index 0 of `text` (equivalent to Python `re.match`).
pattern_match :: proc(p: ^Pattern, text: string) -> bool {
	if p == nil || p.root < 0 {
		return false
	}
	cont := [?]int{}
	return match_node(p, p.root, text, 0, cont[:])
}

@(private = "file")
match_seq :: proc(p: ^Pattern, seq: []int, text: string, pos: int, cont: []int) -> bool {
	if len(seq) == 0 {
		return match_cont(p, text, pos, cont)
	}
	// Flatten single-step continuation without heap allocation by passing remaining seq.
	// Since nesting depth in Mozc rules is <= 3, stack-allocated continuation buffer suffices.
	rest := seq[1:]
	if len(rest) == 0 {
		return match_node(p, seq[0], text, pos, cont)
	}
	buf: [64]int
	total := len(rest) + len(cont)
	if total <= len(buf) {
		copy(buf[:len(rest)], rest)
		copy(buf[len(rest):total], cont)
		return match_node(p, seq[0], text, pos, buf[:total])
	}
	dyn := make([]int, total)
	defer delete(dyn)
	copy(dyn[:len(rest)], rest)
	copy(dyn[len(rest):total], cont)
	return match_node(p, seq[0], text, pos, dyn)
}

@(private = "file")
match_cont :: proc(p: ^Pattern, text: string, pos: int, cont: []int) -> bool {
	if len(cont) == 0 {
		if p.require_field_boundary {
			return pos == len(text) || text[pos] == ','
		}
		return true
	}
	return match_node(p, cont[0], text, pos, cont[1:])
}

@(private = "file")
match_node :: proc(p: ^Pattern, node_idx: int, text: string, pos: int, cont: []int) -> bool {
	n := p.nodes[node_idx]
	switch n.kind {
	case .Literal:
		if pos + len(n.lit) > len(text) {
			return false
		}
		if !strings.has_prefix(text[pos:], n.lit) {
			return false
		}
		return match_cont(p, text, pos + len(n.lit), cont)
	case .Anchor_Bol:
		if pos != 0 {
			return false
		}
		return match_cont(p, text, pos, cont)
	case .Anchor_Eol:
		if pos != len(text) {
			return false
		}
		return match_cont(p, text, pos, cont)
	case .Wildcard:
		// [^,]+ : greedy match up to next ',' or end of string, backtracking down to 1 byte.
		end := pos
		for end < len(text) && text[end] != ',' {
			end += 1
		}
		if end == pos {
			return false
		}
		for cur := end; cur > pos; cur -= 1 {
			if match_cont(p, text, cur, cont) {
				return true
			}
		}
		return false
	case .Seq:
		return match_seq(p, n.children, text, pos, cont)
	case .Alt:
		for ch in n.children {
			if match_node(p, ch, text, pos, cont) {
				return true
			}
		}
		return false
	}
	return false
}
