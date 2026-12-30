package main

// AST scanner, coverage instrumentor, and mutant site finder for konbu.
// Parses Odin packages using core:odin/parser (design 15.1).
//
// Usage:
//   odin_scan procs <pkg_dir>
//   odin_scan mutants <pkg_dir>
//   odin_scan instrument <src_dir> <dst_dir> <manifest_json>
//   odin_scan stats <repo_root>

import "core:encoding/json"
import "core:fmt"
import "core:odin/ast"
import "core:odin/parser"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strconv"
import "core:strings"

Proc_Info :: struct {
	name:               string `json:"name"`,
	file:               string `json:"file"`,
	line:               int    `json:"line"`,
	lines:              int    `json:"lines"`,
	private:            bool   `json:"private"`,
	body_insert_offset: int    `json:"body_insert_offset"`,
}

Procs_Output :: struct {
	package_name: string      `json:"package"`,
	procs:        []Proc_Info `json:"procs"`,
	errors:       []string    `json:"errors"`,
}

Mutant_Site :: struct {
	proc_name:   string `json:"proc"`,
	file:        string `json:"file"`,
	line:        int    `json:"line"`,
	op:          string `json:"op"`,
	start:       int    `json:"start"`,
	end:         int    `json:"end"`,
	replacement: string `json:"replacement"`,
	desc:        string `json:"desc"`,
}

Mutants_Output :: struct {
	sites: []Mutant_Site `json:"sites"`,
}

Cov_Point :: struct {
	id:        int    `json:"id"`,
	kind:      string `json:"kind"`,
	proc_name: string `json:"proc"`,
	file:      string `json:"file"`,
	line:      int    `json:"line"`,
}

Cov_Manifest :: struct {
	total_counters: int         `json:"total_counters"`,
	points:         []Cov_Point `json:"points"`,
}

Large_Proc :: struct {
	pkg:   string `json:"package"`,
	name:  string `json:"name"`,
	file:  string `json:"file"`,
	line:  int    `json:"line"`,
	lines: int    `json:"lines"`,
}

Stats_Output :: struct {
	core_lines:        int          `json:"core_lines"`,
	product_lines:     int          `json:"product_lines"`,
	core_share_pct:    f64          `json:"core_share_pct"`,
	core_files:        []string     `json:"core_files"`,
	largest_non_core:  []Large_Proc `json:"largest_non_core"`,
}

is_test_file :: proc(path, src: string) -> bool {
	if strings.has_suffix(path, "_test.odin") {
		return true
	}
	// Check build-tag header before `package `.
	pkg_idx := strings.index(src, "package ")
	header := src[:pkg_idx] if pkg_idx >= 0 else src
	for line in strings.split_lines(header, context.temp_allocator) {
		trimmed := strings.trim_space(line)
		if trimmed == "#+test" || strings.has_prefix(trimmed, "#+test ") {
			return true
		}
	}
	return false
}

is_private_decl :: proc(d: ^ast.Value_Decl) -> bool {
	for attr in d.attributes {
		for elem in attr.elems {
			#partial switch e in elem.derived {
			case ^ast.Ident:
				if e.name == "private" {
					return true
				}
			case ^ast.Field_Value:
				if id, ok := e.field.derived.(^ast.Ident); ok && id.name == "private" {
					return true
				}
			}
		}
	}
	return false
}

Nested_Check :: struct {
	file:      string,
	proc_name: string,
	errors:    ^[dynamic]string,
}

nested_visit :: proc(v: ^ast.Visitor, n: ^ast.Node) -> ^ast.Visitor {
	if n == nil {
		return nil
	}
	ctx := cast(^Nested_Check)v.data
	#partial switch d in n.derived {
	case ^ast.Proc_Lit:
		append(ctx.errors, fmt.aprintf("%s:%d: nested procedure forbidden inside %s", ctx.file, d.pos.line, ctx.proc_name))
		return nil
	}
	return v
}

parse_pkg :: proc(dir: string) -> (^ast.Package, bool) {
	p := parser.default_parser()
	pkg, ok := parser.parse_package_from_path(dir, &p)
	if !ok || pkg == nil {
		return nil, false
	}
	return pkg, true
}

sorted_file_keys :: proc(files: map[string]^ast.File) -> []string {
	keys := make([dynamic]string)
	for k in files {
		append(&keys, k)
	}
	slice.sort(keys[:])
	return keys[:]
}

cmd_procs :: proc(dir: string) -> int {
	pkg, ok := parse_pkg(dir)
	if !ok {
		fmt.eprintfln("odin_scan: failed to parse package %s", dir)
		return 1
	}

	procs := make([dynamic]Proc_Info)
	errors := make([dynamic]string)
	keys := sorted_file_keys(pkg.files)

	for path in keys {
		f := pkg.files[path]
		if is_test_file(path, f.src) {
			continue
		}
		for decl in f.decls {
			#partial switch d in decl.derived {
			case ^ast.When_Stmt:
				append(&errors, fmt.aprintf("%s:%d: file-scope when statement forbidden in core package", path, d.pos.line))
			case ^ast.Value_Decl:
				priv := is_private_decl(d)
				for val, i in d.values {
					pl, is_proc := val.derived.(^ast.Proc_Lit)
					if !is_proc {
						continue
					}
					if i >= len(d.names) {
						continue
					}
					id, is_id := d.names[i].derived.(^ast.Ident)
					if !is_id {
						continue
					}
					insert_off := -1
					if pl.body != nil {
						if blk, is_blk := pl.body.derived.(^ast.Block_Stmt); is_blk {
							insert_off = blk.open.offset + 1
						}
						nc := Nested_Check{file = path, proc_name = id.name, errors = &errors}
						vis := ast.Visitor{visit = nested_visit, data = &nc}
						ast.walk(&vis, pl.body)
					}
					line_count := d.end.line - d.pos.line + 1
					if line_count < 1 {
						line_count = 1
					}
					append(&procs, Proc_Info{
						name               = id.name,
						file               = path,
						line               = d.pos.line,
						lines              = line_count,
						private            = priv,
						body_insert_offset = insert_off,
					})
				}
			}
		}
	}

	out := Procs_Output{
		package_name = pkg.name,
		procs        = procs[:],
		errors       = errors[:],
	}
	data, err := json.marshal(out, {pretty = true})
	if err != nil {
		fmt.eprintfln("odin_scan: json marshal failed: %v", err)
		return 1
	}
	fmt.println(string(data))
	return 1 if len(errors) > 0 else 0
}

// ============================================================================
// Mutant site discovery
// ============================================================================

Enum_Info :: struct {
	variants: [dynamic]string,
}

Mutant_Collector :: struct {
	file:         string,
	src:          string,
	proc_name:    string,
	sites:        ^[dynamic]Mutant_Site,
	variant_alt:  ^map[string]string, // variant name -> alternative variant in same enum
}

is_spec_call :: proc(ce: ^ast.Call_Expr) -> bool {
	if sel, ok := ce.expr.derived.(^ast.Selector_Expr); ok {
		if id, ok2 := sel.expr.derived.(^ast.Ident); ok2 && id.name == "spec" {
			return true
		}
	}
	return false
}

is_field_lhs :: proc(expr: ^ast.Expr) -> bool {
	_, ok := expr.derived.(^ast.Selector_Expr)
	return ok
}

mutant_visit :: proc(v: ^ast.Visitor, n: ^ast.Node) -> ^ast.Visitor {
	if n == nil {
		return nil
	}
	ctx := cast(^Mutant_Collector)v.data
	#partial switch d in n.derived {
	case ^ast.Call_Expr:
		if is_spec_call(d) {
			return nil // never mutate spec.decreases / spec.bound / spec.invariant
		}
	case ^ast.Binary_Expr:
		op_start := d.op.pos.offset
		op_end := op_start + len(d.op.text)
		repl := ""
		tag := ""
		#partial switch d.op.kind {
		case .Lt:    repl = "<="; tag = "rel_lt_le"
		case .Lt_Eq: repl = "<";  tag = "rel_le_lt"
		case .Gt:    repl = ">="; tag = "rel_gt_ge"
		case .Gt_Eq: repl = ">";  tag = "rel_ge_gt"
		case .Cmp_Eq: repl = "!="; tag = "eq_ne"
		case .Not_Eq: repl = "=="; tag = "ne_eq"
		case .Add:   repl = "-";  tag = "add_sub"
		case .Sub:   repl = "+";  tag = "sub_add"
		case .Cmp_And: repl = "||"; tag = "and_or"
		case .Cmp_Or:  repl = "&&"; tag = "or_and"
		}
		if repl != "" && op_start >= 0 && op_end <= len(ctx.src) {
			append(ctx.sites, Mutant_Site{
				proc_name   = ctx.proc_name,
				file        = ctx.file,
				line        = d.op.pos.line,
				op          = tag,
				start       = op_start,
				end         = op_end,
				replacement = repl,
				desc        = fmt.aprintf("%s -> %s", d.op.text, repl),
			})
		}
	case ^ast.Assign_Stmt:
		op_start := d.op.pos.offset
		op_end := op_start + len(d.op.text)
		#partial switch d.op.kind {
		case .Add_Eq:
			append(ctx.sites, Mutant_Site{
				proc_name   = ctx.proc_name,
				file        = ctx.file,
				line        = d.op.pos.line,
				op          = "addeq_subeq",
				start       = op_start,
				end         = op_end,
				replacement = "-=",
				desc        = "+= -> -=",
			})
		case .Sub_Eq:
			append(ctx.sites, Mutant_Site{
				proc_name   = ctx.proc_name,
				file        = ctx.file,
				line        = d.op.pos.line,
				op          = "subeq_addeq",
				start       = op_start,
				end         = op_end,
				replacement = "+=",
				desc        = "-= -> +=",
			})
		case .Eq:
			if len(d.lhs) == 1 && is_field_lhs(d.lhs[0]) {
				st := d.pos.offset
				en := d.end.offset
				if st >= 0 && en > st && en <= len(ctx.src) {
					append(ctx.sites, Mutant_Site{
						proc_name   = ctx.proc_name,
						file        = ctx.file,
						line        = d.pos.line,
						op          = "drop_assign",
						start       = st,
						end         = en,
						replacement = "/* mutant: dropped assignment */",
						desc        = fmt.aprintf("drop %s", strings.trim_space(ctx.src[st:en])),
					})
				}
			}
		}
	case ^ast.If_Stmt:
		if d.cond != nil {
			st := d.cond.pos.offset
			en := d.cond.end.offset
			if st >= 0 && en > st && en <= len(ctx.src) {
				cond_text := ctx.src[st:en]
				append(ctx.sites, Mutant_Site{
					proc_name   = ctx.proc_name,
					file        = ctx.file,
					line        = d.cond.pos.line,
					op          = "negate_if",
					start       = st,
					end         = en,
					replacement = fmt.aprintf("!(%s)", cond_text),
					desc        = fmt.aprintf("negate (%s)", cond_text),
				})
			}
		}
	case ^ast.Basic_Lit:
		if d.tok.kind == .Integer {
			val, ok := strconv.parse_u64(d.tok.text)
			if ok {
				st := d.tok.pos.offset
				en := st + len(d.tok.text)
				if st >= 0 && en <= len(ctx.src) {
					if val < max(u64) {
						next := fmt.aprintf("%d", val + 1)
						append(ctx.sites, Mutant_Site{
							proc_name   = ctx.proc_name,
							file        = ctx.file,
							line        = d.tok.pos.line,
							op          = "const_inc",
							start       = st,
							end         = en,
							replacement = next,
							desc        = fmt.aprintf("%s -> %s", d.tok.text, next),
						})
					}
					if val > 0 {
						prev := fmt.aprintf("%d", val - 1)
						append(ctx.sites, Mutant_Site{
							proc_name   = ctx.proc_name,
							file        = ctx.file,
							line        = d.tok.pos.line,
							op          = "const_dec",
							start       = st,
							end         = en,
							replacement = prev,
							desc        = fmt.aprintf("%s -> %s", d.tok.text, prev),
						})
					}
				}
			}
		}
	case ^ast.Implicit_Selector_Expr:
		if d.field != nil {
			if alt, found := ctx.variant_alt^[d.field.name]; found {
				st := d.pos.offset
				en := d.end.offset
				if st >= 0 && en > st && en <= len(ctx.src) {
					repl := fmt.aprintf(".%s", alt)
					append(ctx.sites, Mutant_Site{
						proc_name   = ctx.proc_name,
						file        = ctx.file,
						line        = d.pos.line,
						op          = "enum_alt",
						start       = st,
						end         = en,
						replacement = repl,
						desc        = fmt.aprintf(".%s -> .%s", d.field.name, alt),
					})
				}
			}
		}
	}
	return v
}

collect_enum_alts :: proc(pkg: ^ast.Package) -> map[string]string {
	// Map each variant name (if unique across enums in package) to the next variant of its enum.
	counts := make(map[string]int)
	alts := make(map[string]string)
	for path, f in pkg.files {
		if is_test_file(path, f.src) {
			continue
		}
		for decl in f.decls {
			vd, is_vd := decl.derived.(^ast.Value_Decl)
			if !is_vd {
				continue
			}
			for val in vd.values {
				et, is_enum := val.derived.(^ast.Enum_Type)
				if !is_enum || len(et.fields) < 2 {
					continue
				}
				names := make([dynamic]string)
				for fld in et.fields {
					#partial switch fe in fld.derived {
					case ^ast.Ident:
						append(&names, fe.name)
					case ^ast.Field_Value:
						if id, ok := fe.field.derived.(^ast.Ident); ok {
							append(&names, id.name)
						}
					}
				}
				for name, idx in names {
					counts[name] = counts[name] + 1
					alts[name] = names[(idx + 1) % len(names)]
				}
			}
		}
	}
	// Remove ambiguous variant names appearing in multiple enums.
	res := make(map[string]string)
	for name, alt in alts {
		if counts[name] == 1 {
			res[name] = alt
		}
	}
	return res
}

cmd_mutants :: proc(dir: string) -> int {
	pkg, ok := parse_pkg(dir)
	if !ok {
		fmt.eprintfln("odin_scan: failed to parse package %s", dir)
		return 1
	}

	variant_alt := collect_enum_alts(pkg)
	sites := make([dynamic]Mutant_Site)
	keys := sorted_file_keys(pkg.files)

	for path in keys {
		f := pkg.files[path]
		if is_test_file(path, f.src) {
			continue
		}
		for decl in f.decls {
			vd, is_vd := decl.derived.(^ast.Value_Decl)
			if !is_vd {
				continue
			}
			for val, i in vd.values {
				pl, is_proc := val.derived.(^ast.Proc_Lit)
				if !is_proc || i >= len(vd.names) || pl.body == nil {
					continue
				}
				id, is_id := vd.names[i].derived.(^ast.Ident)
				if !is_id {
					continue
				}
				mc := Mutant_Collector{
					file        = path,
					src         = f.src,
					proc_name   = id.name,
					sites       = &sites,
					variant_alt = &variant_alt,
				}
				vis := ast.Visitor{visit = mutant_visit, data = &mc}
				ast.walk(&vis, pl.body)
			}
		}
	}

	out := Mutants_Output{sites = sites[:]}
	data, err := json.marshal(out, {pretty = true})
	if err != nil {
		fmt.eprintfln("odin_scan: json marshal failed: %v", err)
		return 1
	}
	fmt.println(string(data))
	return 0
}

// ============================================================================
// Branch/proc/case instrumentation (writes instrumented copy to dst_dir)
// ============================================================================

Text_Insert :: struct {
	offset: int,
	order:  int, // higher runs first when sorting descending at same offset
	text:   string,
}

Inst_Ctx :: struct {
	file_rel:  string,
	proc_name: string,
	next_id:   ^int,
	points:    ^[dynamic]Cov_Point,
	inserts:   ^[dynamic]Text_Insert,
}

inst_visit :: proc(v: ^ast.Visitor, n: ^ast.Node) -> ^ast.Visitor {
	if n == nil {
		return nil
	}
	ctx := cast(^Inst_Ctx)v.data
	#partial switch d in n.derived {
	case ^ast.If_Stmt:
		if d.cond != nil {
			id := ctx.next_id^
			ctx.next_id^ += 2
			append(ctx.points, Cov_Point{id = id, kind = "if_true", proc_name = ctx.proc_name, file = ctx.file_rel, line = d.cond.pos.line})
			append(ctx.points, Cov_Point{id = id + 1, kind = "if_false", proc_name = ctx.proc_name, file = ctx.file_rel, line = d.cond.pos.line})
			append(ctx.inserts, Text_Insert{offset = d.cond.pos.offset, order = 2, text = fmt.aprintf("__cov.cond(%d, ", id)})
			append(ctx.inserts, Text_Insert{offset = d.cond.end.offset, order = 1, text = ")"})
		}
	case ^ast.For_Stmt:
		if d.cond != nil {
			id := ctx.next_id^
			ctx.next_id^ += 2
			append(ctx.points, Cov_Point{id = id, kind = "for_true", proc_name = ctx.proc_name, file = ctx.file_rel, line = d.cond.pos.line})
			append(ctx.points, Cov_Point{id = id + 1, kind = "for_false", proc_name = ctx.proc_name, file = ctx.file_rel, line = d.cond.pos.line})
			append(ctx.inserts, Text_Insert{offset = d.cond.pos.offset, order = 2, text = fmt.aprintf("__cov.cond(%d, ", id)})
			append(ctx.inserts, Text_Insert{offset = d.cond.end.offset, order = 1, text = ")"})
		}
	case ^ast.Case_Clause:
		id := ctx.next_id^
		ctx.next_id^ += 1
		append(ctx.points, Cov_Point{id = id, kind = "case", proc_name = ctx.proc_name, file = ctx.file_rel, line = d.pos.line})
		off := d.terminator.pos.offset + len(d.terminator.text)
		append(ctx.inserts, Text_Insert{offset = off, order = 0, text = fmt.aprintf(" __cov.hit(%d);", id)})
	}
	return v
}

apply_inserts :: proc(src: string, inserts: []Text_Insert) -> string {
	sorted := slice.clone(inserts)
	defer delete(sorted)
	slice.sort_by(sorted, proc(a, b: Text_Insert) -> bool {
		if a.offset != b.offset {
			return a.offset > b.offset
		}
		return a.order > b.order
	})
	// Build result by walking sorted inserts in ascending order.
	slice.reverse(sorted)
	b := strings.builder_make()
	cursor := 0
	for ins in sorted {
		if ins.offset > cursor {
			strings.write_string(&b, src[cursor:ins.offset])
			cursor = ins.offset
		}
		strings.write_string(&b, ins.text)
	}
	if cursor < len(src) {
		strings.write_string(&b, src[cursor:])
	}
	return strings.to_string(b)
}

cmd_instrument :: proc(src_dir, dst_dir, manifest_path: string) -> int {
	pkg, ok := parse_pkg(src_dir)
	if !ok {
		fmt.eprintfln("odin_scan: failed to parse package %s", src_dir)
		return 1
	}
	if err := os.make_directory_all(dst_dir); err != nil {
		fmt.eprintfln("odin_scan: cannot create %s: %v", dst_dir, err)
		return 1
	}

	next_id := 0
	points := make([dynamic]Cov_Point)
	keys := sorted_file_keys(pkg.files)

	for path in keys {
		f := pkg.files[path]
		if is_test_file(path, f.src) {
			continue
		}
		rel := filepath.base(path)
		inserts := make([dynamic]Text_Insert)
		has_inst := false

		for decl in f.decls {
			vd, is_vd := decl.derived.(^ast.Value_Decl)
			if !is_vd {
				continue
			}
			for val, i in vd.values {
				pl, is_proc := val.derived.(^ast.Proc_Lit)
				if !is_proc || i >= len(vd.names) || pl.body == nil {
					continue
				}
				id_node, is_id := vd.names[i].derived.(^ast.Ident)
				if !is_id {
					continue
				}
				has_inst = true
				if blk, is_blk := pl.body.derived.(^ast.Block_Stmt); is_blk {
					cid := next_id
					next_id += 1
					append(&points, Cov_Point{id = cid, kind = "proc", proc_name = id_node.name, file = rel, line = d_line(vd)})
					append(&inserts, Text_Insert{offset = blk.open.offset + 1, order = 0, text = fmt.aprintf(" __cov.hit(%d);", cid)})
				}
				ic := Inst_Ctx{
					file_rel  = rel,
					proc_name = id_node.name,
					next_id   = &next_id,
					points    = &points,
					inserts   = &inserts,
				}
				vis := ast.Visitor{visit = inst_visit, data = &ic}
				ast.walk(&vis, pl.body)
			}
		}

		if has_inst {
			// Insert `import __cov "konbu:__cov"` right after the package declaration line.
			pkg_line_end := f.pkg_token.pos.offset
			for pkg_line_end < len(f.src) && f.src[pkg_line_end] != '\n' {
				pkg_line_end += 1
			}
			if pkg_line_end < len(f.src) {
				pkg_line_end += 1
			}
			append(&inserts, Text_Insert{offset = pkg_line_end, order = 3, text = "import __cov \"konbu:__cov\"\n"})
		}

		rewritten := apply_inserts(f.src, inserts[:])
		dst_file, join_err := filepath.join({dst_dir, rel}, context.allocator)
		if join_err != nil {
			fmt.eprintfln("odin_scan: cannot join path: %v", join_err)
			return 1
		}
		if err := os.write_entire_file(dst_file, transmute([]byte)rewritten); err != nil {
			fmt.eprintfln("odin_scan: cannot write %s: %v", dst_file, err)
			return 1
		}
	}

	manifest := Cov_Manifest{
		total_counters = next_id,
		points         = points[:],
	}
	data, err := json.marshal(manifest, {pretty = true})
	if err != nil {
		fmt.eprintfln("odin_scan: json marshal failed: %v", err)
		return 1
	}
	if werr := os.write_entire_file(manifest_path, data); werr != nil {
		fmt.eprintfln("odin_scan: cannot write %s: %v", manifest_path, werr)
		return 1
	}
	return 0
}

d_line :: proc(d: ^ast.Value_Decl) -> int {
	return d.pos.line
}

// ============================================================================
// Product line counts and 10 largest non-core procedures (design 15.2)
// ============================================================================

count_code_lines :: proc(src: string) -> int {
	n := 0
	for line in strings.split_lines(src, context.temp_allocator) {
		t := strings.trim_space(line)
		if len(t) == 0 || strings.has_prefix(t, "//") {
			continue
		}
		n += 1
	}
	return n
}

walk_product_dirs :: proc(root, cur: string, out: ^[dynamic]string) {
	entries, err := os.read_all_directory_by_path(cur, context.allocator)
	if err != nil {
		return
	}
	has_odin := false
	for info in entries {
		name := info.name
		if strings.has_prefix(name, ".") {
			continue
		}
		if cur == root {
			if name == "vendor" || name == "ir" || name == "quint-odin" || name == "lean-odin" ||
			   name == "tests" || name == "tools" || name == "replay" || name == "bin" || name == "_apalache-out" {
				continue
			}
		}
		full, join_err := filepath.join({cur, name}, context.allocator)
		if join_err != nil {
			continue
		}
		if info.type == .Directory {
			walk_product_dirs(root, full, out)
		} else if info.type == .Regular && strings.has_suffix(name, ".odin") && !strings.has_suffix(name, "_test.odin") {
			has_odin = true
		}
	}
	if has_odin {
		append(out, cur)
	}
}

cmd_stats :: proc(root: string) -> int {
	dirs := make([dynamic]string)
	walk_product_dirs(root, root, &dirs)
	slice.sort(dirs[:])

	core_prefix, cp_err := filepath.join({root, "core"}, context.allocator)
	if cp_err != nil {
		fmt.eprintfln("odin_scan: cannot join core path: %v", cp_err)
		return 1
	}
	core_lines := 0
	product_lines := 0
	core_files := make([dynamic]string)
	non_core_procs := make([dynamic]Large_Proc)

	for dir in dirs {
		pkg, ok := parse_pkg(dir)
		if !ok {
			continue
		}
		is_core := dir == core_prefix || strings.has_prefix(dir, strings.concatenate({core_prefix, "/"}))
		rel_pkg := strings.trim_prefix(dir, strings.concatenate({root, "/"}))
		for path, f in pkg.files {
			if is_test_file(path, f.src) {
				continue
			}
			lc := count_code_lines(f.src)
			product_lines += lc
			rel_file := strings.trim_prefix(path, strings.concatenate({root, "/"}))
			if is_core {
				core_lines += lc
				append(&core_files, rel_file)
				continue
			}
			for decl in f.decls {
				vd, is_vd := decl.derived.(^ast.Value_Decl)
				if !is_vd {
					continue
				}
				for val, i in vd.values {
					if _, is_proc := val.derived.(^ast.Proc_Lit); !is_proc || i >= len(vd.names) {
						continue
					}
					id, is_id := vd.names[i].derived.(^ast.Ident)
					if !is_id {
						continue
					}
					plen := vd.end.line - vd.pos.line + 1
					if plen < 1 {
						plen = 1
					}
					append(&non_core_procs, Large_Proc{
						pkg   = rel_pkg,
						name  = id.name,
						file  = rel_file,
						line  = vd.pos.line,
						lines = plen,
					})
				}
			}
		}
	}

	slice.sort_by(non_core_procs[:], proc(a, b: Large_Proc) -> bool {
		if a.lines != b.lines {
			return a.lines > b.lines
		}
		if a.pkg != b.pkg {
			return a.pkg < b.pkg
		}
		return a.name < b.name
	})
	top_n := len(non_core_procs)
	if top_n > 10 {
		top_n = 10
	}
	share := f64(100.0) * f64(core_lines) / f64(product_lines) if product_lines > 0 else 0.0

	slice.sort(core_files[:])
	out := Stats_Output{
		core_lines       = core_lines,
		product_lines    = product_lines,
		core_share_pct   = share,
		core_files       = core_files[:],
		largest_non_core = non_core_procs[:top_n],
	}
	data, err := json.marshal(out, {pretty = true})
	if err != nil {
		fmt.eprintfln("odin_scan: json marshal failed: %v", err)
		return 1
	}
	fmt.println(string(data))
	return 0
}

main :: proc() {
	if len(os.args) < 3 {
		fmt.eprintln("usage: odin_scan procs|mutants|stats <dir> | instrument <src> <dst> <manifest>")
		os.exit(2)
	}
	cmd := os.args[1]
	code := 0
	switch cmd {
	case "procs":
		code = cmd_procs(os.args[2])
	case "mutants":
		code = cmd_mutants(os.args[2])
	case "stats":
		code = cmd_stats(os.args[2])
	case "instrument":
		if len(os.args) != 5 {
			fmt.eprintln("usage: odin_scan instrument <src_dir> <dst_dir> <manifest_json>")
			os.exit(2)
		}
		code = cmd_instrument(os.args[2], os.args[3], os.args[4])
	case:
		fmt.eprintfln("odin_scan: unknown command %s", cmd)
		code = 2
	}
	os.exit(code)
}
