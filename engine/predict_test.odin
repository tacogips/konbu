#+test
package engine

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "core:time"
import "konbu:core/dict"
import "konbu:dictfile"
import "konbu:model"

// Helper to construct a flat mock dictionary view with given (reading, surface, cost, lid) entries.
@(private = "file")
Mock_Entry :: struct {
	reading: string,
	surface: string,
	cost:    u16,
	lid:     u16,
}

@(private = "file")
Mock_Dict_Backing :: struct {
	key_bytes:         [dynamic]u8,
	key_offsets:       [dynamic]u32,
	key_slots:         []u32,
	key_tokens:        [dynamic]u32,
	tokens:            [dynamic]u64,
	val_bytes:         [dynamic]u8,
	val_offsets:       [dynamic]u32,
	val_slots:         []u32,
	val_tok_offsets:   []u32,
	val_tok_indices:   []u32,
	connections:       []i16,
	penalties:         []u16,
	pos_classes:       []u64,
	pos_rule_entries:  [2]dictfile.Pos_Rule_Entry,
	pos_rule_names:    string,
	view:              dictfile.View,
}

@(private = "file")
build_predict_mock_dict :: proc(b: ^Mock_Dict_Backing, entries: []Mock_Entry) {
	b^ = Mock_Dict_Backing{}
	pos_count :: u32(4) // 0=BOS, 1=normal, 2=SuggestOnlyWord, 3=IsolatedWord

	b.key_bytes = make([dynamic]u8)
	b.key_offsets = make([dynamic]u32)
	b.key_tokens = make([dynamic]u32)
	b.tokens = make([dynamic]u64)
	b.val_bytes = make([dynamic]u8)
	b.val_offsets = make([dynamic]u32)

	append(&b.key_offsets, 0)
	append(&b.key_tokens, 0)
	append(&b.val_offsets, 0)

	// One key + value + token per entry for deterministic tests (distinct readings or grouped).
	for ent, idx in entries {
		enc, _ := dictfile.encode_key_alloc(ent.reading)
		defer delete(enc)
		append(&b.key_bytes, ..enc)
		append(&b.key_offsets, u32(len(b.key_bytes)))

		append(&b.val_bytes, ..transmute([]u8)ent.surface)
		append(&b.val_offsets, u32(len(b.val_bytes)))

		tok := dict.Token{
			lid       = ent.lid,
			rid       = ent.lid,
			cost      = ent.cost,
			value_idx = u32(idx),
		}
		append(&b.tokens, dict.pack_token(tok))
		append(&b.key_tokens, u32(len(b.tokens)))
	}

	b.key_slots = make([]u32, 64)
	b.val_slots = make([]u32, 64)
	// Insert keys into the open-addressed hash table (1-based indices, 0 = empty).
	mask := u32(len(b.key_slots) - 1)
	for i in 0 ..< len(entries) {
		ks := b.key_offsets[i]
		ke := b.key_offsets[i + 1]
		h := dict.key_hash(b.key_bytes[ks:ke]) & mask
		for b.key_slots[h] != 0 {
			h = (h + 1) & mask
		}
		b.key_slots[h] = u32(i + 1)
	}
	b.val_tok_offsets = make([]u32, len(entries) + 1)
	b.val_tok_indices = make([]u32, len(entries))
	for i in 0 ..< len(entries) {
		b.val_tok_offsets[i] = u32(i)
		b.val_tok_indices[i] = u32(i)
	}
	b.val_tok_offsets[len(entries)] = u32(len(entries))

	b.connections = make([]i16, int(pos_count * pos_count))
	b.penalties = make([]u16, int(pos_count * 2))
	b.pos_classes = make([]u64, int(pos_count))
	b.pos_classes[2] = u64(1) << 0 // SuggestOnlyWord
	b.pos_classes[3] = u64(1) << 1 // IsolatedWord

	b.pos_rule_names = "SuggestOnlyWordIsolatedWord"
	b.pos_rule_entries[0] = dictfile.Pos_Rule_Entry{name_off = 0, name_len = 15, first_id = 2}
	b.pos_rule_entries[1] = dictfile.Pos_Rule_Entry{name_off = 15, name_len = 12, first_id = 3}

	b.view = dictfile.View{
		pos_count         = pos_count,
		compact           = false,
		key_bytes         = b.key_bytes[:],
		key_offsets       = b.key_offsets[:],
		key_slots         = b.key_slots,
		key_tokens        = b.key_tokens[:],
		tokens            = b.tokens[:],
		value_bytes       = b.val_bytes[:],
		value_offsets     = b.val_offsets[:],
		value_slots       = b.val_slots,
		value_tok_offsets = b.val_tok_offsets,
		value_tok_indices = b.val_tok_indices,
		connections       = b.connections,
		penalties         = b.penalties,
		pos_classes       = b.pos_classes,
		pos_rules         = dictfile.Pos_Rules_View{
			entries    = b.pos_rule_entries[:],
			name_bytes = transmute([]u8)b.pos_rule_names,
		},
	}
}

@(private = "file")
destroy_predict_mock_dict :: proc(b: ^Mock_Dict_Backing) {
	delete(b.key_bytes)
	delete(b.key_offsets)
	delete(b.key_slots)
	delete(b.key_tokens)
	delete(b.tokens)
	delete(b.val_bytes)
	delete(b.val_offsets)
	delete(b.val_slots)
	delete(b.val_tok_offsets)
	delete(b.val_tok_indices)
	delete(b.connections)
	delete(b.penalties)
	delete(b.pos_classes)
}

// Deterministic mock model state for prediction tests.
@(private = "file")
Mock_Predict_Model :: struct {
	last_cand_count:    int,
	prefer_surface:     string,
	prefer_right_surf:  string,
	ending_tokens:      [4]struct { piece: string, lp: f32 },
	ending_token_count: int,
}

@(private = "file")
mock_score_lm :: proc(h: model.Handle, r: model.LM_Request, cancel: ^u32, out: []model.LM_Score) -> model.Status {
	_ = cancel
	st := (^Mock_Predict_Model)(h)
	st.last_cand_count = len(r.candidates)
	for cand, i in r.candidates {
		clp := f32(-5.0)
		rlp := f32(0.0)
		if cand == st.prefer_surface {
			clp = -0.3
		}
		if len(r.right) > 0 {
			rlp = -0.2 if cand == st.prefer_right_surf else -4.0
		}
		out[i] = model.LM_Score{
			cand_log_prob  = clp,
			right_log_prob = rlp,
			token_count    = 2,
			right_tokens   = 2 if len(r.right) > 0 else 0,
		}
	}
	return .Done
}

@(private = "file")
mock_continue_lm :: proc(
	h: model.Handle,
	r: model.Continue_Request,
	cancel: ^u32,
	out: ^model.Continue_Result,
	allocator: runtime.Allocator,
) -> model.Status {
	_ = cancel
	st := (^Mock_Predict_Model)(h)
	out^ = model.Continue_Result{}
	lim := min(st.ending_token_count, r.max_tokens)
	b := strings.builder_make(0, 32, allocator)
	defer strings.builder_destroy(&b)
	for i in 0 ..< lim {
		tok := st.ending_tokens[i]
		ct := model.Continue_Token{log_prob = tok.lp}
		n := min(len(tok.piece), len(ct.piece))
		copy(ct.piece[:n], transmute([]u8)tok.piece[:n])
		ct.len = u8(n)
		out.tokens[i] = ct
		out.token_count += 1
		out.total_lp += tok.lp
		strings.write_string(&b, tok.piece)
	}
	if strings.builder_len(b) > 0 {
		cl, err := strings.clone(strings.to_string(b), allocator)
		if err != .None { return .Failed }
		out.text = cl
	}
	return .Done
}

@(test)
test_predict_index_strict_prefix_and_pos_filter :: proc(t: ^testing.T) {
	entries := [?]Mock_Entry{
		{"か", "蚊", 1000, 1},            // exact 1-kana match -> excluded for prefix "か"
		{"かく", "書く", 3000, 1},          // valid 1-kana completion
		{"かいぎ", "会議", 2000, 1},        // lowest-cost 1-kana & 2-kana completion
		{"かいしゃ", "会社", 2500, 1},      // 2-kana & 3-kana completion
		{"かいぎしつ", "会議室", 2800, 1},  // 3-kana & 4-kana completion
		{"かおもじ", "(^_^)", 500, 2},     // SuggestOnlyWord -> skipped!
		{"かこ", "孤立", 500, 3},           // IsolatedWord -> skipped!
		{"しんかんせん", "新幹線", 2200, 1},
		{"しごと", "仕事", 2400, 1},
	}
	md: Mock_Dict_Backing
	build_predict_mock_dict(&md, entries[:])
	defer destroy_predict_mock_dict(&md)

	idx, ierr := predict_index_init(md.view)
	testing.expect_value(t, ierr, runtime.Allocator_Error.None)
	defer predict_index_destroy(&idx)

	params := default_predict_params()
	params.mode = .Dict_Only

	// 1-kana "か": excludes exact "か" and SuggestOnly/Isolated; lowest cost "会議" is first.
	res1, err1 := predict_words(&idx, nil, {}, nil, Predict_Request{reading_prefix = "か"}, params)
	testing.expect_value(t, err1, Error.None)
	defer free_predict_result(&res1)
	testing.expect_value(t, len(res1.candidates), 4)
	testing.expect_value(t, res1.candidates[0].base_surface, "会議")
	testing.expect_value(t, res1.candidates[1].base_surface, "会社")
	testing.expect_value(t, res1.candidates[2].base_surface, "会議室")
	testing.expect_value(t, res1.candidates[3].base_surface, "書く")

	// 2-kana "かい": excludes "か", "かく"; keeps "会議", "会社", "会議室".
	res2, err2 := predict_words(&idx, nil, {}, nil, Predict_Request{reading_prefix = "かい"}, params)
	testing.expect_value(t, err2, Error.None)
	defer free_predict_result(&res2)
	testing.expect_value(t, len(res2.candidates), 3)
	testing.expect_value(t, res2.candidates[0].base_surface, "会議")

	// 3-kana "かいぎ": excludes exact "かいぎ", yields "会議室" only!
	res3, err3 := predict_words(&idx, nil, {}, nil, Predict_Request{reading_prefix = "かいぎ"}, params)
	testing.expect_value(t, err3, Error.None)
	defer free_predict_result(&res3)
	testing.expect_value(t, len(res3.candidates), 1)
	testing.expect_value(t, res3.candidates[0].base_surface, "会議室")

	// Pending romaji filter: reading "し" + pending "n" -> matches "しんかんせん", skips "しごと"!
	res_p, err_p := predict_words(&idx, nil, {}, nil, Predict_Request{reading_prefix = "し", pending_romaji = "n"}, params)
	testing.expect_value(t, err_p, Error.None)
	defer free_predict_result(&res_p)
	testing.expect_value(t, len(res_p.candidates), 1)
	testing.expect_value(t, res_p.candidates[0].base_surface, "新幹線")
}

@(test)
test_predict_learning_japanese_and_english_only :: proc(t: ^testing.T) {
	entries := [?]Mock_Entry{
		{"かいぎ", "会議", 2000, 1},
		{"かいしゃ", "会社", 3500, 1},
	}
	md: Mock_Dict_Backing
	build_predict_mock_dict(&md, entries[:])
	defer destroy_predict_mock_dict(&md)

	idx, ierr := predict_index_init(md.view)
	testing.expect_value(t, ierr, runtime.Allocator_Error.None)
	defer predict_index_destroy(&idx)

	learn := predict_learning_init()
	defer predict_learning_destroy(&learn)

	params := default_predict_params()
	params.mode = .Dict_And_Learning

	// Without English learning, typing ASCII letters "co" must yield NO English words.
	res_no_en, err0 := predict_words(&idx, &learn, {}, nil, Predict_Request{typed_letters = "co"}, params)
	testing.expect_value(t, err0, Error.None)
	defer free_predict_result(&res_no_en)
	testing.expect_value(t, len(res_no_en.candidates), 0)

	// Record English words in own learning (preserving chosen case) and repeated Japanese word.
	testing.expect(t, predict_learning_record_english(&learn, "Config"))
	testing.expect(t, predict_learning_record_english(&learn, "Config"))
	testing.expect(t, predict_learning_record_english(&learn, "commit"))
	for _ in 0 ..< 5 {
		testing.expect(t, predict_learning_record_word(&learn, "かいしゃ", "会社"))
	}

	// English predictions come from own learning only, case-insensitively matched, highest count first.
	res_en, err1 := predict_words(&idx, &learn, {}, nil, Predict_Request{typed_letters = "co"}, params)
	testing.expect_value(t, err1, Error.None)
	defer free_predict_result(&res_en)
	testing.expect_value(t, len(res_en.candidates), 2)
	testing.expect_value(t, res_en.candidates[0].base_surface, "Config")
	testing.expect_value(t, res_en.candidates[0].source, Predict_Source.Learned_English)
	testing.expect_value(t, res_en.candidates[1].base_surface, "commit")

	// Learned Japanese word "会社" (count=5) overtakes unlearned "会議" under Dict_And_Learning,
	// while Dict_Only ignores learning completely.
	res_dl, err2 := predict_words(&idx, &learn, {}, nil, Predict_Request{reading_prefix = "かい"}, params)
	testing.expect_value(t, err2, Error.None)
	defer free_predict_result(&res_dl)
	testing.expect_value(t, res_dl.candidates[0].base_surface, "会社")
	testing.expect_value(t, res_dl.candidates[0].learn_count, u32(5))

	params_dict := params
	params_dict.mode = .Dict_Only
	res_do, err3 := predict_words(&idx, &learn, {}, nil, Predict_Request{reading_prefix = "かい"}, params_dict)
	testing.expect_value(t, err3, Error.None)
	defer free_predict_result(&res_do)
	testing.expect_value(t, res_do.candidates[0].base_surface, "会議")
}

@(test)
test_predict_cap_24_model_context_certainty_and_ending :: proc(t: ^testing.T) {
	// Build 32 dictionary completions starting with "あい" (2 complete kana) to test the hard
	// 24-candidate cap and Round 2 k >= 2 complete-kana display gate.
	entries := make([dynamic]Mock_Entry, 0, 32)
	defer {
		for e in entries {
			delete(e.reading)
			delete(e.surface)
		}
		delete(entries)
	}
	for i in 0 ..< 32 {
		rd := fmt.aprintf("あい%c%c", rune(0x3042 + (i % 10)), rune(0x3042 + (i / 10)))
		sf := fmt.aprintf("語%02d", i)
		append(&entries, Mock_Entry{reading = rd, surface = sf, cost = u16(2000 + i * 50), lid = 1})
	}
	md: Mock_Dict_Backing
	build_predict_mock_dict(&md, entries[:])
	defer destroy_predict_mock_dict(&md)

	idx, ierr := predict_index_init(md.view)
	testing.expect_value(t, ierr, runtime.Allocator_Error.None)
	defer predict_index_destroy(&idx)

	mst := Mock_Predict_Model{
		prefer_surface    = "語10",
		prefer_right_surf = "語05",
		ending_token_count = 3,
	}
	mst.ending_tokens[0] = {"を", -0.10} // prob ~0.90 >= 0.70 -> attached
	mst.ending_tokens[1] = {"見", -0.05} // kanji, NOT hiragana -> stops before kanji!
	mst.ending_tokens[2] = {"る", -0.05}

	adp := model.Adapter{
		name        = "mock",
		score_lm    = mock_score_lm,
		continue_lm = mock_continue_lm,
	}

	params := default_predict_params()
	params.mode = .Model_In_Context
	params.certainty_threshold = 0.60
	params.allow_ending = true
	params.ending_min_prob = 0.70

	// 0. Round 2 k >= 2 gate: 1 complete kana ("あ") and 1 complete kana + pending romaji ("あ" + "i")
	//    NEVER show top-1 even when certainty is well above 0.60!
	res_k1, err_k1 := predict_words(
		&idx, nil, adp, model.Handle(&mst),
		Predict_Request{reading_prefix = "あ", left_context = "テスト"},
		params,
	)
	testing.expect_value(t, err_k1, Error.None)
	defer free_predict_result(&res_k1)
	testing.expect(t, res_k1.top1_certainty >= 0.60)
	testing.expect(t, !res_k1.show_top1)
	testing.expect_value(t, res_k1.candidates[0].suffix, "")

	res_k1_rom, err_k1_rom := predict_words(
		&idx, nil, adp, model.Handle(&mst),
		Predict_Request{reading_prefix = "あ", pending_romaji = "i", left_context = "テスト"},
		params,
	)
	testing.expect_value(t, err_k1_rom, Error.None)
	defer free_predict_result(&res_k1_rom)
	testing.expect(t, res_k1_rom.top1_certainty >= 0.60)
	testing.expect(t, !res_k1_rom.show_top1)

	// 1. Left context only at k = 2 complete kana ("あい"): model receives at most 24 candidates,
	//    chooses "語10" with high certainty, and attaches high-certainty hiragana particle "を"
	//    (stopping before kanji "見").
	res_l, err_l := predict_words(
		&idx, nil, adp, model.Handle(&mst),
		Predict_Request{reading_prefix = "あい", left_context = "テスト"},
		params,
	)
	testing.expect_value(t, err_l, Error.None)
	defer free_predict_result(&res_l)
	testing.expect_value(t, mst.last_cand_count, MAX_PREDICT_CANDIDATES)
	testing.expect_value(t, len(res_l.candidates), MAX_PREDICT_CANDIDATES)
	testing.expect(t, res_l.used_model)
	testing.expect(t, res_l.show_top1)
	testing.expect_value(t, res_l.candidates[0].base_surface, "語10")
	testing.expect_value(t, res_l.candidates[0].suffix, "を")
	testing.expect_value(t, res_l.candidates[0].surface, "語10を")

	// 2. Right context present: right-context preference shifts winner and suppresses particle attachment.
	mst.prefer_surface = "" // neutral left so right decides
	res_r, err_r := predict_words(
		&idx, nil, adp, model.Handle(&mst),
		Predict_Request{reading_prefix = "あい", left_context = "テスト", right_context = "が続く"},
		params,
	)
	testing.expect_value(t, err_r, Error.None)
	defer free_predict_result(&res_r)
	testing.expect(t, res_r.show_top1)
	testing.expect_value(t, res_r.candidates[0].base_surface, "語05")
	testing.expect_value(t, res_r.candidates[0].suffix, "")

	// 3. Low certainty (no preferred candidate) stays below threshold -> show_top1 == false, no ending.
	mst.prefer_right_surf = ""
	res_low, err_low := predict_words(
		&idx, nil, adp, model.Handle(&mst),
		Predict_Request{reading_prefix = "あい", left_context = "テスト"},
		params,
	)
	testing.expect_value(t, err_low, Error.None)
	defer free_predict_result(&res_low)
	testing.expect(t, !res_low.show_top1)
	testing.expect_value(t, res_low.candidates[0].suffix, "")
}

@(test)
test_predict_tie_break_by_reading :: proc(t: ^testing.T) {
	// Equal score and equal dict_cost must deterministically break ties by reading ascending.
	drafts := [2]Predict_Draft{
		{source = .Dict, dict_cost = 2000},
		{source = .Dict, dict_cost = 2000},
	}
	drafts[0].surface_len = copy(drafts[0].surface[:], transmute([]u8)string("会社"))
	drafts[0].reading_len = copy(drafts[0].reading[:], transmute([]u8)string("かいしゃ"))
	drafts[1].surface_len = copy(drafts[1].surface[:], transmute([]u8)string("会議"))
	drafts[1].reading_len = copy(drafts[1].reading[:], transmute([]u8)string("かいぎ"))

	params := default_predict_params()
	params.mode = .Dict_Only
	res, err := predict_finalize_drafts(drafts[:], 2, 0, params)
	testing.expect_value(t, err, Error.None)
	defer free_predict_result(&res)
	testing.expect_value(t, len(res.candidates), 2)
	// "かいぎ" < "かいしゃ" in UTF-8.
	testing.expect_value(t, res.candidates[0].reading, "かいぎ")
	testing.expect_value(t, res.candidates[1].reading, "かいしゃ")
}

@(test)
test_predict_learning_hash_index_persistence_and_privacy :: proc(t: ^testing.T) {
	learn := predict_learning_init()
	defer predict_learning_destroy(&learn)

	// Record chosen words across multiple buckets and verify O(1) exact lookup and prefix queries.
	for _ in 0 ..< 4 {
		testing.expect(t, predict_learning_record_word(&learn, "かいしゃ", "会社"))
	}
	testing.expect(t, predict_learning_record_word(&learn, "かいぎ", "会議"))
	testing.expect(t, predict_learning_record_word(&learn, "にほんご", "日本語"))
	testing.expect(t, predict_learning_record_english(&learn, "Konbu"))
	testing.expect(t, predict_learning_record_english(&learn, "Konbu"))
	testing.expect(t, predict_learning_record_english(&learn, "config"))
	testing.expect(t, learn.dirty)

	testing.expect_value(t, predict_learning_word_count(&learn, "かいしゃ", "会社"), u32(4))
	testing.expect_value(t, predict_learning_word_count(&learn, "かいぎ", "会議"), u32(1))
	testing.expect_value(t, predict_learning_word_count(&learn, "かいしゃ", "会議"), u32(0))

	hits: [4]Learned_Hit
	nh := predict_learning_query_reading(&learn, "かい", nil, false, hits[:])
	testing.expect_value(t, nh, 2)
	testing.expect_value(t, hits[0].surface, "会社")
	testing.expect_value(t, hits[1].surface, "会議")

	ehits: [4]Learned_Hit
	ne := predict_learning_query_english(&learn, "ko", ehits[:])
	testing.expect_value(t, ne, 1)
	testing.expect_value(t, ehits[0].surface, "Konbu")
	testing.expect_value(t, ehits[0].count, u32(2))

	// Atomic persistence round-trip in a private temp dir (never touches ~/Library).
	tmp_dir := fmt.aprintf("/tmp/konbu_predict_learn_test_%d_%d", posix.getpid(), time.tick_now()._nsec)
	defer delete(tmp_dir)
	defer _ = os.remove_all(tmp_dir)
	testing.expect(t, os.make_directory_all(tmp_dir) == nil)

	save_path, _ := filepath.join({tmp_dir, "predict_learning.bin"})
	defer delete(save_path)

	testing.expect(t, predict_learning_save(&learn, save_path))
	testing.expect(t, !learn.dirty)

	// Verify file permissions are owner-only (0600) and file contains NO unchosen/typed text.
	csave, _ := strings.clone_to_cstring(save_path)
	defer delete(csave)
	st: posix.stat_t
	testing.expect(t, posix.lstat(csave, &st) == .OK)
	testing.expect(t, .IRUSR in st.st_mode && .IWUSR in st.st_mode)
	testing.expect(t, .IRGRP not_in st.st_mode && .IWGRP not_in st.st_mode && .IROTH not_in st.st_mode && .IWOTH not_in st.st_mode)

	raw_bytes, rerr := os.read_entire_file(save_path, context.allocator)
	testing.expect(t, rerr == nil)
	defer delete(raw_bytes)
	raw_str := string(raw_bytes)
	testing.expect(t, !strings.contains(raw_str, "secret_untyped_sentence"))
	testing.expect(t, strings.contains(raw_str, "会社"))
	testing.expect(t, strings.contains(raw_str, "Konbu"))

	// Load into a fresh store and verify exact counts, hash lookup, and prefix buckets.
	loaded := predict_learning_init()
	defer predict_learning_destroy(&loaded)
	testing.expect(t, predict_learning_load(&loaded, save_path))
	testing.expect(t, !loaded.dirty)
	testing.expect_value(t, predict_learning_word_count(&loaded, "かいしゃ", "会社"), u32(4))
	testing.expect_value(t, predict_learning_word_count(&loaded, "にほんご", "日本語"), u32(1))
	nh2 := predict_learning_query_reading(&loaded, "かい", nil, false, hits[:])
	testing.expect_value(t, nh2, 2)
	testing.expect_value(t, hits[0].surface, "会社")
	ne2 := predict_learning_query_english(&loaded, "ko", ehits[:])
	testing.expect_value(t, ne2, 1)
	testing.expect_value(t, ehits[0].surface, "Konbu")

	// Corrupt file must fail cleanly without disturbing existing store.
	bad_path, _ := filepath.join({tmp_dir, "corrupt.bin"})
	defer delete(bad_path)
	testing.expect(t, os.write_entire_file(bad_path, transmute([]u8)string("NOT_VALID_KBL")) == nil)
	testing.expect(t, !predict_learning_load(&loaded, bad_path))
	testing.expect_value(t, predict_learning_word_count(&loaded, "かいしゃ", "会社"), u32(4))
}
