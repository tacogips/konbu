#+test
package konbu_cli

import "base:runtime"
import "core:strings"
import "core:testing"
import "konbu:correct"
import "konbu:engine"
import "konbu:model"

@(test)
test_parse_key_name :: proc(t: ^testing.T) {
	k, ok := parse_key_name("a")
	testing.expect(t, ok && k.kind == .Char && k.r == 'a', "single ascii char")

	k, ok = parse_key_name("あ")
	testing.expect(t, ok && k.kind == .Char && k.r == 'あ', "single kana rune")

	k, ok = parse_key_name("Space")
	testing.expect(t, ok && k.kind == .Space, "Space")

	k, ok = parse_key_name("Enter")
	testing.expect(t, ok && k.kind == .Enter, "Enter")

	k, ok = parse_key_name("Backspace")
	testing.expect(t, ok && k.kind == .Backspace, "Backspace")

	k, ok = parse_key_name("Escape")
	testing.expect(t, ok && k.kind == .Escape, "Escape")

	k, ok = parse_key_name("Shift+Left")
	testing.expect(t, ok && k.kind == .Left && .Shift in k.mods, "Shift+Left")

	k, ok = parse_key_name("Shift+Right")
	testing.expect(t, ok && k.kind == .Right && .Shift in k.mods, "Shift+Right")

	k, ok = parse_key_name("Ctrl+Backspace")
	testing.expect(t, ok && k.kind == .Undo, "Ctrl+Backspace")

	k, ok = parse_key_name("Cmd+c")
	testing.expect(t, ok && k.kind == .Pass_Mod, "Cmd+c")

	_, ok = parse_key_name("NotAKeyName")
	testing.expect(t, !ok, "unknown multi-char token rejected")

	_ = engine.Key_Kind.Char
}

@(test)
test_parse_check_args_and_format :: proc(t: ^testing.T) {
	cfg, ok := parse_check_args([]string{"--no-model", "--left", "前文", "--context-range", "80", "機械を逃す。"})
	testing.expect(t, ok, "valid check args")
	testing.expect_value(t, cfg.no_model, true)
	testing.expect_value(t, cfg.left_ctx, "前文")
	want80, ok80 := model.context_range_chars(80)
	testing.expect(t, ok80, "context_range_chars(80)")
	testing.expect_value(t, cfg.context_range, want80)
	testing.expect_value(t, cfg.has_text, true)
	testing.expect_value(t, cfg.text, "機械を逃す。")

	cfg_line, ok_line := parse_check_args([]string{"--context-range", "line", "機械を逃す。"})
	testing.expect(t, ok_line, "valid --context-range line")
	testing.expect_value(t, cfg_line.context_range, model.context_range_line())

	_, ok = parse_check_args([]string{"--context-range", "0"})
	testing.expect(t, !ok, "out-of-range context-range 0 rejected")
	_, ok = parse_check_args([]string{"--context-range", "201"})
	testing.expect(t, !ok, "out-of-range context-range 201 rejected")
	_, ok = parse_check_args([]string{"--context-range", "bogus"})
	testing.expect(t, !ok, "invalid context-range string rejected")

	_, ok = parse_check_args([]string{"--model-dir"})
	testing.expect(t, !ok, "missing flag value rejected")

	alts := []correct.Finding_Alt{
		{surface = "機会", gain = 26000, dict_cost_delta = 100, eligible = true},
		{surface = "奇怪", gain = 5000, dict_cost_delta = 1200, eligible = false},
	}
	f := correct.Finding{
		byte_start      = 0,
		byte_end        = 6,
		utf16_start     = 0,
		utf16_len       = 2,
		original        = "機械",
		reading         = "きかい",
		proposal        = "機会",
		gain            = 26000,
		dict_cost_delta = 100,
		eligible        = true,
		alternatives    = alts,
	}
	line, fok := format_finding_line(0, f, 10)
	testing.expect(t, fok, "format finding line")
	defer delete(line)
	testing.expect(t, strings.contains(line, "機械 -> 機会"), "contains original and proposal")
	testing.expect(t, strings.contains(line, "5.20 nats"), "contains gain in nats")
	testing.expect(t, strings.contains(line, "auto=yes"), "contains auto eligibility")
	testing.expect(t, strings.contains(line, "奇怪(+1.00)"), "contains alternatives")
}

// LT4: CLI undo must not erase an earlier commit or overwrite active composition / pending romaji
// when refused, and must only truncate the document after a confirmed restoration.
@(test)
test_l1_lt4_cli_undo_leaves_doc_composition_and_pending_intact :: proc(t: ^testing.T) {
	eng, eerr := engine.init({})
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)

	run_keys :: proc(t: ^testing.T, sess: ^engine.Session, doc: ^strings.Builder, keys: []string) -> engine.Step_Output {
		last: engine.Step_Output
		for tok in keys {
			k, ok := parse_key_name(tok)
			testing.expectf(t, ok, "unknown key token: %s", tok)
			st, err := apply_cli_key(sess, doc, k)
			testing.expect_value(t, err, engine.Error.None)
			last = st
		}
		return last
	}

	// 1. Valid undo once, then duplicate undo is a no-op.
	{
		sess, serr := engine.session_init(&eng, live = true, model_off = true)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer engine.session_destroy(&sess)
		doc: strings.Builder
		strings.builder_init(&doc)
		defer strings.builder_destroy(&doc)

		st := run_keys(t, &sess, &doc, []string{"ね", "こ", "Enter"})
		testing.expect_value(t, strings.to_string(doc), "ねこ")

		st = run_keys(t, &sess, &doc, []string{"Undo"})
		testing.expect_value(t, strings.to_string(doc), "")
		testing.expect_value(t, st.marked, "ねこ")
		testing.expect_value(t, st.restored_kana, u16(2))

		// Second Undo while composing must be refused and leave composition/doc untouched.
		st = run_keys(t, &sess, &doc, []string{"Undo"})
		testing.expect_value(t, strings.to_string(doc), "")
		testing.expect_value(t, st.marked, "ねこ")
		testing.expect_value(t, st.restored_kana, u16(0))
	}

	// 2. Intervening composition: ね こ Enter い ぬ Undo Enter -> final "ねこいぬ".
	{
		sess, serr := engine.session_init(&eng, live = true, model_off = true)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer engine.session_destroy(&sess)
		doc: strings.Builder
		strings.builder_init(&doc)
		defer strings.builder_destroy(&doc)

		st := run_keys(t, &sess, &doc, []string{"ね", "こ", "Enter", "い", "ぬ", "Undo"})
		testing.expect_value(t, strings.to_string(doc), "ねこ")
		testing.expect_value(t, st.marked, "いぬ")
		testing.expect_value(t, st.restored_kana, u16(0))

		st = run_keys(t, &sess, &doc, []string{"Enter"})
		testing.expect_value(t, strings.to_string(doc), "ねこいぬ")
	}

	// 3. Pending-only edit: a Enter k Undo -> doc stays "あ", pending stays "k".
	{
		sess, serr := engine.session_init(&eng, live = true, model_off = true)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer engine.session_destroy(&sess)
		doc: strings.Builder
		strings.builder_init(&doc)
		defer strings.builder_destroy(&doc)

		st := run_keys(t, &sess, &doc, []string{"a", "Enter", "k", "Undo"})
		testing.expect_value(t, strings.to_string(doc), "あ")
		testing.expect_value(t, st.marked, "k")
		testing.expect_value(t, st.pending, "k")
		testing.expect_value(t, st.restored_kana, u16(0))
	}

	// 4. Rejected document replacement (document modified after commit): doc stays intact, composition empty.
	{
		sess, serr := engine.session_init(&eng, live = true, model_off = true)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer engine.session_destroy(&sess)
		doc: strings.Builder
		strings.builder_init(&doc)
		defer strings.builder_destroy(&doc)

		_ = run_keys(t, &sess, &doc, []string{"a", "Enter"})
		testing.expect_value(t, strings.to_string(doc), "あ")
		strings.write_string(&doc, "X")

		st := run_keys(t, &sess, &doc, []string{"Undo"})
		testing.expect_value(t, strings.to_string(doc), "あX")
		testing.expect_value(t, st.marked, "")
		testing.expect_value(t, st.restored_kana, u16(0))
	}
}
