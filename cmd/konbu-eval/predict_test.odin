#+test
package konbu_eval

import "core:testing"
import "konbu:core/kana"
import "konbu:engine"

@(test)
test_kana_to_romaji_with_map_roundtrip :: proc(t: ^testing.T) {
	rules, pool, ferr := engine.compile_fallback_kana_rules()
	testing.expect_value(t, ferr, nil)
	defer {
		delete(rules)
		delete(pool)
	}

	words := [?]string{
		"しんかんせん",
		"きょう",
		"がっこう",
		"かいぎしつ",
		"こーひー",
		"きって",
		"こんや",
		"まっちゃ",
	}
	for w in words {
		ends: [65]u16
		rom, nr := kana_to_romaji_with_map(w, ends[:])
		defer delete(rom)
		testing.expect(t, nr > 0)
		testing.expect_value(t, int(ends[nr]), len(rom))
		for k in 1 ..< nr {
			testing.expect(t, ends[k] <= ends[k + 1])
		}

		// Feeding `rom` through the real romaji automaton must reproduce `w` exactly!
		ks := kana.State{}
		out: [128]u8
		pos := 0
		buf: [engine.MAX_KANA_EMIT_BYTES]u8
		for bi in 0 ..< len(rom) {
			n, _, ok := engine.kana_feed_byte(rules, pool, &ks, rom[bi], buf[:])
			testing.expect(t, ok)
			copy(out[pos : pos + n], buf[:n])
			pos += n
		}
		if ks.pending_len > 0 {
			fn, _, fok := engine.kana_flush_state(rules, pool, &ks, buf[:])
			testing.expect(t, fok)
			copy(out[pos : pos + fn], buf[:fn])
			pos += fn
		}
		testing.expect_value(t, string(out[:pos]), w)
	}
}

@(test)
test_predict_eval_continuation_helpers :: proc(t: ^testing.T) {
	testing.expect_value(t, leading_common_runes("に乗ります。", "に乗る"), 2)
	testing.expect_value(t, leading_common_runes("から", "まで"), 0)
	testing.expect_value(t, leading_common_runes("会議室", "会議室"), 3)
	testing.expect_value(t, clause_prefix("会議室の予約をする。続き"), "会議室の予約をする")
	testing.expect_value(t, clause_prefix("まず確認して、次へ"), "まず確認して")
}
