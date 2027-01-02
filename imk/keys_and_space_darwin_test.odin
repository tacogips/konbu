#+test
#+build darwin
package imk

import "base:intrinsics"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import NS "core:sys/darwin/Foundation"
import "konbu:core/compose"
import "konbu:engine"
import "konbu:model"
import "konbu:settings"
import "konbu:worker"

@(private = "file")
g_ks_test_clock_ns: i64

@(private = "file")
ks_test_clock :: proc() -> i64 {
	return g_ks_test_clock_ns
}

@(private = "file")
ks_ascii_keycode :: proc(ch: u8) -> u16 {
	switch ch {
	case 'a', 'A': return settings.VK_A
	case 'b', 'B': return settings.VK_B
	case 'c', 'C': return settings.VK_C
	case 'd', 'D': return settings.VK_D
	case 'e', 'E': return settings.VK_E
	case 'f', 'F': return settings.VK_F
	case 'g', 'G': return settings.VK_G
	case 'h', 'H': return settings.VK_H
	case 'i', 'I': return settings.VK_I
	case 'j', 'J': return settings.VK_J
	case 'k', 'K': return settings.VK_K
	case 'l', 'L': return settings.VK_L
	case 'm', 'M': return settings.VK_M
	case 'n', 'N': return settings.VK_N
	case 'o', 'O': return settings.VK_O
	case 'p', 'P': return settings.VK_P
	case 'q', 'Q': return settings.VK_Q
	case 'r', 'R': return settings.VK_R
	case 's', 'S': return settings.VK_S
	case 't', 'T': return settings.VK_T
	case 'u', 'U': return settings.VK_U
	case 'v', 'V': return settings.VK_V
	case 'w', 'W': return settings.VK_W
	case 'x', 'X': return settings.VK_X
	case 'y', 'Y': return settings.VK_Y
	case 'z', 'Z': return settings.VK_Z
	case '0', ')': return settings.VK_0
	case '1', '!': return settings.VK_1
	case '2', '@': return settings.VK_2
	case '3', '#': return settings.VK_3
	case '4', '$': return settings.VK_4
	case '5', '%': return settings.VK_5
	case '6', '^': return settings.VK_6
	case '7', '&': return settings.VK_7
	case '8', '*': return settings.VK_8
	case '9', '(': return settings.VK_9
	case '-', '_': return settings.VK_MINUS
	case '=', '+': return settings.VK_EQUAL
	case '/', '?': return settings.VK_SLASH
	case '.', '>': return settings.VK_PERIOD
	case ',', '<': return settings.VK_COMMA
	case ';', ':': return settings.VK_SEMICOLON
	case '[', '{': return settings.VK_LEFT_BRACKET
	case ']', '}': return settings.VK_RIGHT_BRACKET
	}
	return 0
}

@(private = "file")
ks_read_menu_item_title :: proc(ctrl: rawptr, tag: Menu_Tag, buf: []u8) -> (string, bool) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	menu_obj := controller_menu(ctrl)
	if menu_obj == nil {
		return "", false
	}
	item := intrinsics.objc_send(rawptr, (^NS.Object)(menu_obj), "itemWithTag:", NS.Integer(tag))
	if item == nil {
		return "", false
	}
	title_obj := intrinsics.objc_send(rawptr, (^NS.Object)(item), "title")
	return copy_nsstring_utf8(title_obj, buf)
}

@(private = "file")
reset_fake_client_doc :: proc(fc: ^Fake_Client, text_str: string) {
	cfg := fc.config
	fake_client_destroy(fc)
	_ = fake_client_init(fc, text_str, cfg)
}

@(private = "file")
with_bracket_test_client :: proc(
	t: ^testing.T,
	run: proc(t: ^testing.T, st: ^Session_Table, entry: ^Session_Entry, fc: ^Fake_Client, client: ^Client, ctl: rawptr, choose_commit: bool),
	choose_commit := false,
	dict_entries: []Test_Dict_Entry = nil,
) {
	md := build_test_mock_dict(dict_entries, nil)
	defer test_mock_dict_destroy(&md)
	eng, alloc_err := new(engine.Engine)
	if !testing.expect(t, alloc_err == .None) do return
	defer free(eng)
	value, err := engine.init(md.view)
	if !testing.expect(t, err == .None) do return
	eng^ = value
	defer engine.destroy(eng)
	if !testing.expect(t, runtime_init(eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true)) do return
	defer runtime_destroy()
	st := runtime_table()
	fc: Fake_Client
	if !testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"})) do return
	defer fake_client_destroy(&fc)
	client := fake_client_table(&fc)
	ctl := create_controller_for_test()
	if !testing.expect(t, ctl != nil) do return
	defer release_controller(ctl)
	id := controller_session_id(ctl)
	if !testing.expect(t, session_set_client_override(st, id, &client)) do return
	controller_activate(ctl)
	entry, found := session_table_lookup(st, id)
	if !testing.expect(t, found) do return
	entry.input_mode = .Kana
	entry.sess.kana_mode = true
	run(t, st, entry, &fc, &client, ctl, choose_commit)
}

@(test)
test_bracket_scores_arrive_after_space :: proc(t: ^testing.T) {
	with_bracket_test_client(t, check_bracket_scores_after_space)
}

@(private = "file")
check_bracket_scores_after_space :: proc(t: ^testing.T, st: ^Session_Table, entry: ^Session_Entry, fc: ^Fake_Client, client: ^Client, ctl: rawptr, _: bool) {
	word := "(VPN)"
	for i in 0 ..< len(word) {
		key := word[i:i + 1]
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event(key, ks_ascii_keycode(key[0]), NSEVENT_MOD_SHIFT)))
	}
	entry.sess.model_off = false
	cands := [?]string{"ょゐせみを", "(VPN)", "(ゐセミ)"}
	job := worker.Job{candidates = cands[:]}
	gen := entry.sess.comp.gen
	entry.active_ticket = 1
	entry.active_round = ENGLISH_ROUND
	entry.english_req_has_ascii = true
	entry.mixed_pending_set.bracket_count = 1
	entry.has_mixed_pending = true
	if !testing.expect(t, send_key(ctl, engine.Key{kind = .Space})) do return
	if !testing.expect_value(t, entry.sess.comp.mode, compose.Mode.Choose) do return
	// The Choose transition releases the renderable candidates while the
	// worker retains their score inputs. Deliver that job to the open list.
	clear_entry_mixed_pending(entry)
	res := worker.Result{ticket = 1, delivery = .Scores, status = .Scores, job = &job, score_count = len(cands)}
	res.meta = {gen = gen, round = ENGLISH_ROUND}
	res.scores[0] = model.Score{log_prob = -10, has_kkc_log_prob = true}
	res.scores[1] = model.Score{log_prob = -1, has_kkc_log_prob = true}
	res.scores[2] = model.Score{log_prob = -8, has_kkc_log_prob = true}
	apply_english_rank_result(st, entry, client, &res)
	testing.expect(t, entry.sess.kana_list_decided)
	testing.expect_value(t, host_marked_text(fc), "(VPN)")
	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
	testing.expect_value(t, fake_client_text(fc), "(VPN)")
}

@(test)
test_bracket_pause_keeps_first_typed_word :: proc(t: ^testing.T) {
	with_bracket_test_client(t, proc(t: ^testing.T, st: ^Session_Table, entry: ^Session_Entry, fc: ^Fake_Client, client: ^Client, ctl: rawptr, _: bool) {
		pause :: proc(t: ^testing.T, st: ^Session_Table, entry: ^Session_Entry, client: ^Client, want: string) {
			session_fire_pause_now(st, entry.id)
			entry.sess.model_off = false
			set, err := engine.build_mixed_candidates(&entry.sess, regular = false)
			if !testing.expect_value(t, err, engine.Error.None) do return
			entry.mixed_pending_set = set
			entry.has_mixed_pending = true
			entry.active_ticket = 1
			entry.active_round = ENGLISH_ROUND
			cands: [1 + engine.MAX_BRACKET_CANDS]string
			cands[0] = engine.session_reading(&entry.sess)
			match := false
			job := worker.Job{candidates = cands[:1 + set.bracket_count]}
			res := worker.Result{ticket = 1, delivery = .Scores, status = .Scores, job = &job, score_count = len(job.candidates)}
			res.meta = {gen = entry.sess.comp.gen, round = ENGLISH_ROUND}
			res.scores[0] = model.Score{log_prob = -10, has_kkc_log_prob = true}
			for &cand, i in set.brackets[:set.bracket_count] {
				cands[i + 1] = cand.surface
				match = match || cand.surface == want
				res.scores[i + 1] = model.Score{log_prob = -1 if cand.surface == want else -20, has_kkc_log_prob = true}
			}
			testing.expect(t, match, want)
			apply_english_rank_result(st, entry, client, &res)
		}
		first := "}HTTP+"
		for r, i in "「くかかせ」" {
			testing.expect(t, session_handle_key(st, entry.id, client, {kind = .Char, r = r, latin = first[i / 3], jis_kana = true}))
			if r != '」' do session_fire_pause_now(st, entry.id)
		}
		pause(t, st, entry, client, "「HTTP」")
		testing.expect_value(t, host_marked_text(fc), "「HTTP」")
		testing.expect_value(t, entry.sess.decided_mixed_count, 1)
		second := "s}TV+"
		for r, i in "と「かゐ」" {
			testing.expect(t, session_handle_key(st, entry.id, client, {kind = .Char, r = r, latin = second[i / 3], jis_kana = true}))
			if r != '」' do session_fire_pause_now(st, entry.id)
			testing.expect(t, strings.has_prefix(host_marked_text(fc), "「HTTP」"), host_marked_text(fc))
		}
		pause(t, st, entry, client, "「HTTP」と「TV」")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(fc), "「HTTP」と「TV」")
	})
}

@(test)
test_bracket_scores_keep_decided_word_in_each_round :: proc(t: ^testing.T) {
	with_bracket_test_client(t, proc(t: ^testing.T, st: ^Session_Table, entry: ^Session_Entry, fc: ^Fake_Client, client: ^Client, ctl: rawptr, _: bool) {
		KEPT :: "(Figmaとお"
		EXTENDED :: "(Figmas6"
		// The model prefers `want` by `lead`. Key evidence favors the extension.
		pause :: proc(t: ^testing.T, st: ^Session_Table, entry: ^Session_Entry, client: ^Client, round: u8, want: string, lead: f32) -> bool {
			session_fire_pause_now(st, entry.id)
			entry.sess.model_off = false
			mixed := round == MIXED_ROUND
			set, err := engine.build_mixed_candidates(&entry.sess, regular = mixed)
			if !testing.expect_value(t, err, engine.Error.None) do return false
			cands: [model.MAX_CANDIDATES]string
			res := worker.Result{ticket = 1, delivery = .Scores, status = .Scores}
			base_count := set.count + 1 if mixed else 1
			cands[0] = engine.session_reading(&entry.sess)
			for &score in res.scores do score = {log_prob = -40, has_kkc_log_prob = true}
			for &cand, i in set.cands[:set.count] do cands[i + 1] = cand.surface
			found := 0
			for &cand, i in set.brackets[:set.bracket_count] {
				cands[base_count + i] = cand.surface
				switch cand.surface {
				case want:
					res.scores[base_count + i].log_prob = -20
					found += 1
				case KEPT, EXTENDED:
					res.scores[base_count + i].log_prob = -20 - lead
					found += 1
				}
				if cand.surface == KEPT do cand.cheap_score = -0.25
				if cand.surface == EXTENDED do cand.cheap_score = 0
			}
			entry.mixed_pending_set = set
			entry.has_mixed_pending = true
			entry.english_req_has_ascii, entry.english_req_has_pair = false, false
			gen := entry.sess.comp.gen
			entry.active_ticket = 1
			entry.active_round = round
			entry.mixed_attempt_gen = gen
			res.meta = {gen = gen, round = round}
			res.score_count = base_count + set.bracket_count
			job := worker.Job{candidates = cands[:res.score_count]}
			res.job = &job
			if !testing.expect_value(t, found, 1 if lead == 0 else 2) do return false
			if mixed {
				apply_mixed_rank_result(st, entry, client, &res)
			} else {
				apply_english_rank_result(st, entry, client, &res)
			}
			return true
		}
		type_keys :: proc(t: ^testing.T, st: ^Session_Table, entry: ^Session_Entry, client: ^Client, kana, latin: string) {
			for r, i in kana {
				testing.expect(t, session_handle_key(st, entry.id, client, {kind = .Char, r = r, latin = latin[i / 3], jis_kana = true}))
			}
		}
		for round in ([?]u8{ENGLISH_ROUND, MIXED_ROUND}) {
			// Inside the margin the decided word stays. Beyond it the extension wins.
			for tc in ([?]struct {want: string, prefer: string, lead: f32}{{KEPT, KEPT, 0.04}, {KEPT, EXTENDED, 0.4}, {EXTENDED, EXTENDED, 0.7}}) {
				type_keys(t, st, entry, client, "ょはにきもち", "(Figma")
				if !pause(t, st, entry, client, round, "(Figma", 0) do return
				testing.expect_value(t, host_marked_text(fc), "(Figma")
				testing.expect_value(t, entry.sess.decided_mixed_count, 1)
				type_keys(t, st, entry, client, "とお", "s6")
				if !pause(t, st, entry, client, round, tc.prefer, tc.lead) do return
				testing.expect_value(t, host_marked_text(fc), tc.want)
				testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
				reset_fake_client_doc(fc, "")
			}
		}
	})
}

@(test)
test_bracket_scores_respect_ordinary_winner_in_each_round :: proc(t: ^testing.T) {
	entries := [?]Test_Dict_Entry{{"かい", "会", 3, 3, 800}}
	with_bracket_test_client(t, proc(t: ^testing.T, st: ^Session_Table, entry: ^Session_Entry, fc: ^Fake_Client, client: ^Client, ctl: rawptr, _: bool) {
		for kind in 0 ..< 3 {
			// An open composition uses the mixed round. Closed pairs exercise both
			// legacy English-round winners, with the same small bracket score lead.
			paired, closed := kind == 2, kind > 0
			latin := "(test)" if closed else "(test"
			kana := "ょかいとかを" if closed else "ょかいとか"
			for r, i in kana {
				if !testing.expect(t, session_handle_key(st, entry.id, client, {kind = .Char, r = r, latin = latin[i / 3], jis_kana = true})) do return
			}
			session_fire_pause_now(st, entry.id)
			entry.sess.model_off = false
			set, err := engine.build_mixed_candidates(&entry.sess, regular = !closed)
			if !testing.expect_value(t, err, engine.Error.None) do return
			entry.mixed_pending_set = set
			entry.has_mixed_pending = true

			cands: [model.MAX_CANDIDATES]string
			res := worker.Result{ticket = 1, delivery = .Scores, status = .Scores}
			cands[0] = engine.session_reading(&entry.sess)
			res.scores[0] = {log_prob = -20, has_kkc_log_prob = true}
			best := ""
			base_count := set.count + 1
			round := MIXED_ROUND
			if closed {
				round = ENGLISH_ROUND
				base_count = 2
				best = latin
				entry.english_req_has_pair = paired
				entry.english_req_has_ascii = !paired
				if paired {
					pair, ok := engine.session_paired_candidate(&entry.sess, entry.english_req_pair_buf[:])
					if !testing.expect(t, ok && len(pair) > 0) do return
					entry.english_req_pair_len = u16(len(pair))
					best = pair
				}
				cands[1] = best
				res.scores[1] = {log_prob = -10, has_kkc_log_prob = true}
			} else {
				if !testing.expect(t, set.count > 0) do return
				best = set.cands[0].surface
				for &cand, i in set.cands[:set.count] {
					cands[i + 1] = cand.surface
					res.scores[i + 1] = {log_prob = -10 if i == 0 else -30, has_kkc_log_prob = true}
				}
			}
			challenger := ""
			for &cand, i in set.brackets[:set.bracket_count] {
				cands[base_count + i] = cand.surface
				pick := challenger == "" && cand.surface != best && cand.cheap_score > -8
				res.scores[base_count + i] = {log_prob = -9.75 if pick else -30, has_kkc_log_prob = true}
				if pick do challenger = cand.surface
			}
			if !testing.expect(t, challenger != "") do return
			best_buf: [256]u8
			want := string(best_buf[:copy(best_buf[:], best)])
			gen := entry.sess.comp.gen
			entry.active_ticket = 1
			entry.active_round = round
			entry.mixed_attempt_gen = gen
			res.meta = {gen = gen, round = round}
			res.score_count = base_count + set.bracket_count
			job := worker.Job{candidates = cands[:res.score_count]}
			res.job = &job
			if closed {
				apply_english_rank_result(st, entry, client, &res)
			} else {
				apply_mixed_rank_result(st, entry, client, &res)
			}
			testing.expect_value(t, host_marked_text(fc), want)
			testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
			reset_fake_client_doc(fc, "")
		}
	}, dict_entries = entries[:])
}

@(test)
test_bracket_space_after_body_pause :: proc(t: ^testing.T) {
	entries := [?]Test_Dict_Entry{
		{"かい", "会", 3, 3, 800}, {"てがみ", "手紙", 3, 3, 800}, {"なまえ", "名前", 3, 3, 800},
	}
	for jis in ([?]bool{false, true}) {
		with_bracket_test_client(t, proc(t: ^testing.T, st: ^Session_Table, entry: ^Session_Entry, fc: ^Fake_Client, client: ^Client, ctl: rawptr, jis: bool) {
			// lifetime: this test owns the mock until the model worker is joined.
			mock := Host_Mock_Ctrl{rank_deadline_ms = 500}
			dir, slot := host_mock_register(&mock)
			defer host_mock_unregister(slot)
			adapter := host_mock_adapter(500)
			adapter.score = proc(_: model.Handle, req: model.Request, _: ^u32, scores: []model.Score) -> model.Status {
				for cand, i in req.candidates {
					want := cand == "(会" || cand == "(会)" || cand == "(API" || cand == "(API)" ||
					        cand == "(手紙" || cand == "(手紙)" || cand == "(名前" || cand == "(名前)"
					// A previously rendered opening would make the unclosed noun with を win.
					want = want || cand == "(手紙を" || cand == "(名前を"
					scores[i] = {log_prob = -1 if want else -20, has_kkc_log_prob = true, diverge_at = -1}
				}
				return .Done
			}
			cfg := Model_Host_Config{
				enabled = true, initial_model = {adapter = adapter, dir = dir}, initial_model_name = "bracket-space-test",
				use_context = true,
			}
			if !testing.expect(t, session_table_configure_model(st, cfg)) do return
			defer _ = session_table_configure_model(st, {})
			model_host_on_activate(st)
			snap, ready := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
			if !testing.expect(t, ready && snap.model_state == .Ready, "mock model ready") do return
			sync_model_status_from_worker(st)
			entry.sess.word_navigation = true
			settle :: proc(entry: ^Session_Entry) -> bool {
				deadline := time.tick_add(time.tick_now(), 2 * time.Second)
				for time.tick_diff(time.tick_now(), deadline) > 0 {
					if entry.active_ticket == 0 && !entry.sess.comp.held do return true
					pump_main_runloop(0.001)
				}
				return false
			}

			cases := [?]struct {body, latin, open, closed, left: string}{
				{"かい", "te", "(会", "(会)", ""},
				{"ちせに", "API", "(API", "(API)", ""},
				{"てか゛み", "wt[n", "(手紙", "(手紙)", ""},
				{"なまえ", "uj5", "(名前", "(名前)", "これは"},
			}
			for tc in cases {
				reset_fake_client_doc(fc, tc.left)
				fake_client_set_cursor_byte(fc, u32(len(tc.left)))
				opener, closer := 'ょ', 'を'
				if jis do opener, closer = 'ゅ', 'ょ'
				testing.expect(t, session_handle_key(st, entry.id, client, {kind = .Char, r = opener, latin = '(', jis_kana = true, mods = {.Shift}}))
				for r, i in tc.body {
					latin := tc.latin[i / 3]
					if r == '゛' && jis do latin = '@'
					mods: engine.Key_Mods = {.Shift} if latin >= 'A' && latin <= 'Z' else {}
					testing.expect(t, session_handle_key(st, entry.id, client, {kind = .Char, r = r, latin = latin, jis_kana = true, mods = mods}))
				}
				if !testing.expect(t, settle(entry)) do return
				session_fire_pause_now(st, entry.id)
				if !testing.expect(t, settle(entry)) do return
				if host_marked_text(fc) != tc.open {
					// Select the bracket reading explicitly if the mock gave the
					// same lead to a whole-ASCII reading. Space uses real routing below.
					set, err := engine.build_mixed_candidates(&entry.sess, regular = false)
					if !testing.expect_value(t, err, engine.Error.None) do return
					defer engine.free_mixed_candidate_set(&set)
					for &cand in set.brackets[:set.bracket_count] {
						if cand.surface != tc.open do continue
						changed, apply_err := engine.session_apply_mixed_sentence(&entry.sess, &cand)
						if !testing.expect(t, changed && apply_err == .None) do return
						apply_bracket_preview(st, entry, client, entry.sess.comp.gen)
						break
					}
				}
				testing.expect_value(t, host_marked_text(fc), tc.open)
				testing.expect(t, len(entry.sess.constraints) == 0)
				if testing.expect(t, len(entry.sess.display_segs) > 1) {
					testing.expect(t, entry.sess.display_segs[0].fixed)
				}
				testing.expect(t, session_handle_key(st, entry.id, client, {kind = .Char, r = closer, latin = ')', jis_kana = true, mods = {.Shift}}))
				testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
				if !testing.expect(t, settle(entry)) do return
				testing.expect(t, entry.sess.kana_list_decided)
				testing.expect_value(t, host_marked_text(fc), tc.closed)
				testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
				committed := fake_client_text(fc)
				if testing.expect(t, strings.has_prefix(committed, tc.left)) {
					testing.expect_value(t, committed[len(tc.left):], tc.closed)
				}
			}
		}, jis, entries[:])
	}
}

@(test)
test_space_baseline_keeps_user_chosen_mark :: proc(t: ^testing.T) {
	entries := [?]Test_Dict_Entry{{"かい", "会", 3, 3, 800}}
	with_bracket_test_client(t, proc(t: ^testing.T, st: ^Session_Table, entry: ^Session_Entry, fc: ^Fake_Client, client: ^Client, ctl: rawptr, _: bool) {
		s := &entry.sess
		latin := "(te"
		for r, i in "ょかい" {
			if !testing.expect(t, session_handle_key(st, entry.id, client, {kind = .Char, r = r, latin = latin[i / 3], jis_kana = true})) do return
		}
		s.model_off = false
		set, err := engine.build_mixed_candidates(s, regular = false)
		if !testing.expect_value(t, err, engine.Error.None) do return
		defer engine.free_mixed_candidate_set(&set)
		if !testing.expect(t, set.bracket_count > 0) do return
		if !testing.expect_value(t, set.brackets[0].surface, "(会") do return
		changed, apply_err := engine.session_apply_mixed_sentence(s, &set.brackets[0])
		if !testing.expect(t, changed && apply_err == .None) do return
		apply_bracket_preview(st, entry, client, s.comp.gen)
		s.word_navigation = true
		s.focused_seg = 0
		if !testing.expect(t, send_key(ctl, engine.Key{kind = .Space, mods = {.Option}})) do return
		if !testing.expect_value(t, s.focused_seg, 0) do return
		mark := -1
		for cand, i in s.seg_cands {
			if cand.surface == "(" && !cand.whole_comp && cand.span_start == cand.span_end {
				mark = i
				break
			}
		}
		if !testing.expect(t, mark >= 0) do return
		buf: [32]u8
		before, before_ok := capture_real_marked(entry, buf[:], space_baseline = true)
		testing.expect(t, before_ok && before == "ょ会", before)
		_, choice_err := engine.session_choose(s, mark)
		if !testing.expect_value(t, choice_err, engine.Error.None) do return
		if !testing.expect(t, s.display_segs[0].search_mark && len(s.constraints) == 1) do return
		after, after_ok := capture_real_marked(entry, buf[:], space_baseline = true)
		testing.expect(t, after_ok && after == "(会", after)
	}, dict_entries = entries[:])
}

@(test)
test_bracket_backspace_keeps_japanese_in_direct_quotes :: proc(t: ^testing.T) {
	entries := [?]Test_Dict_Entry{
		{"かみ", "神", 3, 3, 800},
		{"みる", "見る", 3, 3, 800},
	}
	with_bracket_test_client(t, proc(t: ^testing.T, st: ^Session_Table, entry: ^Session_Entry, fc: ^Fake_Client, client: ^Client, ctl: rawptr, _: bool) {
		keys := "}tn+)n."
		for r, i in "「かみ」をみる" {
			testing.expect(t, session_handle_key(st, entry.id, client, {kind = .Char, r = r, latin = keys[i / 3], jis_kana = true}))
			session_fire_pause_now(st, entry.id)
		}
		testing.expect_value(t, host_marked_text(fc), "「神」を見る")
		for _ in 0 ..< 2 do testing.expect(t, send_key(ctl, engine.Key{kind = .Backspace}))
		session_fire_pause_now(st, entry.id)
		testing.expect_value(t, host_marked_text(fc), "「神」を")
		entry.sess.model_off = false
		set, err := engine.build_mixed_candidates(&entry.sess, regular = false)
		if !testing.expect_value(t, err, engine.Error.None) do return
		defer engine.free_mixed_candidate_set(&set)
		testing.expect(t, set.bracket_count > 0)
		for &cand in set.brackets[:set.bracket_count] do testing.expect(t, cand.span_count > 0, cand.surface)
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(fc), "「神」を")
	}, dict_entries = entries[:])
}

@(test)
test_bracket_open_after_commit_respects_kana_continuation :: proc(t: ^testing.T) {
	commit_modes := [?]bool{false, true}
	for choose_commit in commit_modes {
		with_bracket_test_client(t, proc(t: ^testing.T, st: ^Session_Table, entry: ^Session_Entry, fc: ^Fake_Client, client: ^Client, ctl: rawptr, choose: bool) {
			// Space then Enter, and typing on from the Space list, both split しゅ.
			testing.expect(t, session_handle_key(st, entry.id, client, {kind = .Char, r = 'し', latin = 'd', jis_kana = true}))
			testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
			testing.expect_value(t, entry.sess.comp.mode, compose.Mode.Choose)
			if !choose do testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
			keys := "(20"
			for r, i in "ゅふを" {
				testing.expect(t, session_handle_key(st, entry.id, client, {kind = .Char, r = r, latin = keys[i / 3], jis_kana = true}))
			}
			entry.sess.model_off = false
			testing.expect(t, !engine.session_may_have_bracket_span(&entry.sess))
			testing.expect_value(t, host_marked_text(fc), "ゅふを")
			testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
			testing.expect(t, strings.has_suffix(fake_client_text(fc), "ゅふを"))

			// A real opening after a commit is eligible when its key cannot join that kana.
			testing.expect(t, session_handle_key(st, entry.id, client, {kind = .Char, r = 'は', latin = 'f', jis_kana = true}))
			testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
			opening := "(tf"
			for r, i in "ゅかふ" {
				testing.expect(t, session_handle_key(st, entry.id, client, {kind = .Char, r = r, latin = opening[i / 3], jis_kana = true}))
			}
			testing.expect(t, session_handle_key(st, entry.id, client, {kind = .Char, r = '゛', latin = '@', jis_kana = true}))
			entry.sess.model_off = false
			testing.expect(t, engine.session_may_have_bracket_span(&entry.sess))
		}, choose_commit)
	}
}

// ---------------------------------------------------------------------------
// Review Finding #1: Space pressed while ENGLISH_BASE_ROUND is running
// ---------------------------------------------------------------------------

@(test)
test_review_english_base_round_arriving_while_choose_untouched_vs_touched :: proc(t: ^testing.T) {
	extra_entries := [?]Test_Dict_Entry{
		{"まけ", "負け", 3, 3, 2000},
		{"まけ", "魔け", 3, 3, 3000},
	}
	extra_romaji := [?]Test_Romaji_Rule{
		{"ma", "ま", ""},
		{"ke", "け", ""},
	}
	md := build_test_mock_dict(extra_entries[:], extra_romaji[:])
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	if !testing.expect(t, eerr == .None) do return
	defer engine.destroy(&eng)

	defer pump_main_runloop(0.02)
	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	g_ks_test_clock_ns = 1_000_000_000
	st.now_mono_ns = ks_test_clock

	ctrl := Host_Mock_Ctrl{
		id               = 91,
		mode             = .English_Context,
		rank_deadline_ms = 500,
	}
	key, slot := host_mock_register(&ctrl)
	defer host_mock_unregister(slot)

	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = host_mock_adapter(500), dir = key},
		initial_model_name = "en-base-choose",
		use_context        = true,
	}))

	send_latin :: proc(c: rawptr, word: string) -> bool {
		for i in 0 ..< len(word) {
			kc := ks_ascii_keycode(word[i])
			if !controller_send_key_event(c, make_raw_char_event(word[i:i + 1], kc)) do return false
		}
		return true
	}

	wait_en_base_started :: proc(c: ^Host_Mock_Ctrl, before: int) -> bool {
		dl := time.tick_add(time.tick_now(), 2 * time.Second)
		for time.tick_diff(time.tick_now(), dl) > 0 {
			pump_main_runloop(0.005)
			sync.mutex_lock(&c.mu)
			started := c.english_base_score_calls > before
			sync.mutex_unlock(&c.mu)
			if started do return true
		}
		return false
	}

	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "ビルドするには", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	fake_client_set_cursor_byte(&fc, u32(len("ビルドするには")))
	c := fake_client_table(&fc)

	ctl := create_controller_for_test()
	testing.expect(t, ctl != nil)
	defer release_controller(ctl)
	id := controller_session_id(ctl)
	testing.expect(t, session_set_client_override(st, id, &c))
	controller_activate(ctl)
	_, rok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
	testing.expect(t, rok)
	entry, found := session_table_lookup(st, id)
	testing.expect(t, found)

	// Case 1: Space pressed while ENGLISH_BASE_ROUND is running -> untouched list reorders ONCE.
	sync.mutex_lock(&ctrl.mu)
	ctrl.score_gate = true
	ctrl.gate_english_base_only = true
	ctrl.score_released = false
	base_before := ctrl.english_base_score_calls
	sync.mutex_unlock(&ctrl.mu)

	testing.expect(t, send_latin(ctl, "make"))
	testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
	fire_calm_pause_for_test(st)
	testing.expect(t, wait_en_base_started(&ctrl, base_before))

	// Open candidate list while ENGLISH_BASE_ROUND is still in flight.
	testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
	testing.expect_value(t, entry.sess.comp.mode, compose.Mode.Choose)
	testing.expect(t, !entry.sess.choose_touched)
	testing.expect(t, entry.english_pending_valid)
	testing.expect_value(t, host_marked_text(&fc), "負け")

	// Release ENGLISH_BASE_ROUND -> untouched list gets the 95% leader decision ONCE.
	sync.mutex_lock(&ctrl.mu)
	ctrl.score_gate = false
	ctrl.gate_english_base_only = false
	ctrl.score_released = true
	sync.cond_broadcast(&ctrl.cond)
	sync.mutex_unlock(&ctrl.mu)
	testing.expect(t, pump_entry_idle(entry, 2 * time.Second))

	testing.expect_value(t, entry.sess.comp.mode, compose.Mode.Choose)
	testing.expect(t, entry.sess.kana_list_lead && entry.sess.kana_list_reordered)
	testing.expect_value(t, host_marked_text(&fc), "make")
	testing.expect_value(t, st.english_base_count, 1)

	// Commit from untouched Choose -> inserts "make " with automatic space.
	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
	testing.expect_value(t, fake_client_text(&fc), "ビルドするにはmake ")

	// Case 2: Reload model to clear baseline cache; press Space + Down (touched) while
	// ENGLISH_BASE_ROUND is running -> list must NOT reorder.
	testing.expect_value(t, session_table_reload_model(st, worker.Model_Config{adapter = host_mock_adapter(500), dir = key}, "en-base-choose-2"), worker.Error.None)
	testing.expect_value(t, st.english_base_count, 0)
	_, rok2 := worker.wait_for_have(session_table_worker(st), 2, 2 * time.Second)
	testing.expect(t, rok2)

	sync.mutex_lock(&ctrl.mu)
	ctrl.score_gate = true
	ctrl.gate_english_base_only = true
	ctrl.score_released = false
	base_before = ctrl.english_base_score_calls
	sync.mutex_unlock(&ctrl.mu)

	testing.expect(t, send_latin(ctl, "make"))
	testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
	fire_calm_pause_for_test(st)
	testing.expect(t, wait_en_base_started(&ctrl, base_before))

	// Open Choose, then move cursor (touches list).
	testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Down}))
	testing.expect(t, entry.sess.choose_touched)
	testing.expect(t, !entry.english_pending_valid)
	marked_after_down := strings.clone(host_marked_text(&fc), context.allocator)
	defer delete(marked_after_down)

	// Release ENGLISH_BASE_ROUND -> must NOT reorder or overwrite user's choice.
	sync.mutex_lock(&ctrl.mu)
	ctrl.score_gate = false
	ctrl.gate_english_base_only = false
	ctrl.score_released = true
	sync.cond_broadcast(&ctrl.cond)
	sync.mutex_unlock(&ctrl.mu)
	pump_main_runloop(0.05)

	testing.expect_value(t, host_marked_text(&fc), marked_after_down)
	testing.expect(t, !entry.sess.english.visible)

	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	controller_will_close(ctl)
}

// ---------------------------------------------------------------------------
// Part A: Key configuration table, hot-reload, basic key guarantees, invalid keys
// ---------------------------------------------------------------------------

@(test)
test_part_a_key_configuration_imk :: proc(t: ^testing.T) {
	md := build_test_mock_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	if !testing.expect(t, eerr == .None) do return
	defer engine.destroy(&eng)

	defer pump_main_runloop(0.02)
	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()

	tmp_dir, tmp_err := os.make_directory_temp("", "imk-keys-test-*", context.allocator)
	testing.expect_value(t, tmp_err, nil)
	defer delete(tmp_dir)
	set_path, _ := filepath.join({tmp_dir, "settings.json"}, context.allocator)
	defer {
		_ = os.remove(set_path)
		_ = os.remove(tmp_dir)
		delete(set_path)
	}

	// Custom key bindings replacing defaults for every action.
	custom_json := `{
		"live": true,
		"model": "none",
		"keys": {
			"open_candidates": ["ctrl+o"],
			"next_candidate": ["opt+n"],
			"prev_candidate": ["opt+p"],
			"word_left": ["opt+left"],
			"word_right": ["opt+right"],
			"shrink_word": ["opt+shift+left"],
			"extend_word": ["opt+shift+right"],
			"erase": ["ctrl+d"],
			"cancel": ["ctrl+c"],
			"take_prediction": ["ctrl+tab"],
			"range_check": ["ctrl+shift+k"],
			"undo": ["opt+backspace"]
		}
	}`
	testing.expect(t, os.write_entire_file(set_path, transmute([]u8)custom_json) == nil)

	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled       = true,
		settings_path = set_path,
		models_dir    = tmp_dir,
	}))
	testing.expect(t, !st.settings_invalid_keys)

	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	c := fake_client_table(&fc)

	ctl := create_controller_for_test()
	testing.expect(t, ctl != nil)
	defer release_controller(ctl)
	id := controller_session_id(ctl)
	testing.expect(t, session_set_client_override(st, id, &c))
	controller_activate(ctl)
	entry, found := session_table_lookup(st, id)
	testing.expect(t, found)

	// 1. When nothing is composed, custom chords pass through to the application
	//    except range_check and undo.
	testing.expect(t, !controller_send_key_event(ctl, make_raw_char_event("o", settings.VK_O, NSEVENT_MOD_CONTROL)))
	testing.expect(t, !controller_send_key_event(ctl, make_raw_char_event("n", settings.VK_N, NSEVENT_MOD_OPTION)))
	testing.expect(t, !controller_send_key_event(ctl, make_raw_char_event("d", settings.VK_D, NSEVENT_MOD_CONTROL)))
	testing.expect(t, !controller_send_key_event(ctl, make_raw_char_event("\t", settings.VK_TAB, NSEVENT_MOD_CONTROL)))
	// Old default undo (Ctrl+Backspace) passes through because undo was rebound to Opt+Backspace.
	testing.expect(t, !controller_send_key_event(ctl, make_raw_char_event("\x7f", settings.VK_BACKSPACE, NSEVENT_MOD_CONTROL)))

	// 2. Composing with custom keys:
	//    Unbound Ctrl+N passes through (committing composition via Pass_Mod) instead of opening Choose.
	testing.expect(t, send_ascii_string(ctl, "hashi"))
	testing.expect_value(t, host_marked_text(&fc), "はし")
	testing.expect(t, !controller_send_key_event(ctl, make_raw_char_event("n", settings.VK_N, NSEVENT_MOD_CONTROL)))
	testing.expect(t, entry.sess.comp.mode != .Choose)
	reset_fake_client_doc(&fc, "")

	//    Custom Ctrl+O opens candidates.
	testing.expect(t, send_ascii_string(ctl, "hashi"))
	testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("o", settings.VK_O, NSEVENT_MOD_CONTROL)))
	testing.expect_value(t, entry.sess.comp.mode, compose.Mode.Choose)
	first_cand := strings.clone(host_marked_text(&fc), context.allocator)
	defer delete(first_cand)

	// Opt+N moves next, Opt+P moves prev; basic Down arrow still moves next too!
	testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("n", settings.VK_N, NSEVENT_MOD_OPTION)))
	second_cand := strings.clone(host_marked_text(&fc), context.allocator)
	defer delete(second_cand)
	testing.expect(t, second_cand != first_cand)
	testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("p", settings.VK_P, NSEVENT_MOD_OPTION)))
	testing.expect_value(t, host_marked_text(&fc), first_cand)
	testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("", settings.VK_DOWN, 0)))
	testing.expect_value(t, host_marked_text(&fc), second_cand)

	// Custom Ctrl+C cancels candidate list (Choose -> Edit); plain Escape reverts & clears composition.
	testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("c", settings.VK_C, NSEVENT_MOD_CONTROL)))
	testing.expect_value(t, entry.sess.comp.mode, compose.Mode.Edit)
	testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("\x1b", settings.VK_ESCAPE, 0)))
	testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("\x1b", settings.VK_ESCAPE, 0)))
	testing.expect_value(t, host_marked_text(&fc), "")

	// 3. Custom erase (Ctrl+D) and basic Backspace both erase; old Ctrl+H passes through instead of erasing.
	testing.expect(t, send_ascii_string(ctl, "hashi"))
	testing.expect_value(t, host_marked_text(&fc), "はし")
	testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("d", settings.VK_D, NSEVENT_MOD_CONTROL)))
	testing.expect_value(t, host_marked_text(&fc), "は")
	// Basic unmodified Backspace still erases.
	testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("\x7f", settings.VK_BACKSPACE, 0)))
	testing.expect_value(t, host_marked_text(&fc), "")
	// Unbound Ctrl+H passes through (returns false).
	testing.expect(t, send_ascii_string(ctl, "hashi"))
	testing.expect(t, !controller_send_key_event(ctl, make_raw_char_event("h", settings.VK_H, NSEVENT_MOD_CONTROL)))
	reset_fake_client_doc(&fc, "")

	// 4. Word navigation & resize: removed Shift+Left passes through (committing composition instead of
	//    resizing); custom Opt+Shift+Left shrinks; basic Space still opens candidates and Return commits.
	testing.expect(t, send_ascii_string(ctl, "kyouhaii"))
	// Plain Space still opens candidates even though "space" was omitted from open_candidates.
	testing.expect(t, controller_send_key_event(ctl, make_raw_char_event(" ", settings.VK_SPACE, 0)))
	testing.expect_value(t, entry.sess.comp.mode, compose.Mode.Choose)
	testing.expect(t, len(entry.sess.display_segs) >= 2)
	// Old Shift+Left is unbound -> passes through (and commits open composition first).
	testing.expect(t, !controller_send_key_event(ctl, make_raw_char_event("", settings.VK_LEFT, NSEVENT_MOD_SHIFT)))
	testing.expect_value(t, entry.sess.comp.mode, compose.Mode.Empty)
	reset_fake_client_doc(&fc, "")

	testing.expect(t, send_ascii_string(ctl, "kyouhaii"))
	testing.expect(t, controller_send_key_event(ctl, make_raw_char_event(" ", settings.VK_SPACE, 0)))
	testing.expect_value(t, entry.sess.comp.mode, compose.Mode.Choose)
	testing.expect(t, len(entry.sess.display_segs) >= 2)
	seg0_len_before := len(entry.sess.display_segs[0].reading)
	// Custom Opt+Shift+Left shrinks segment 0.
	testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("", settings.VK_LEFT, NSEVENT_MOD_OPTION | NSEVENT_MOD_SHIFT)))
	testing.expect(t, len(entry.sess.display_segs[0].reading) < seg0_len_before)
	// Custom Opt+Shift+Right extends it back.
	testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("", settings.VK_RIGHT, NSEVENT_MOD_OPTION | NSEVENT_MOD_SHIFT)))
	testing.expect_value(t, len(entry.sess.display_segs[0].reading), seg0_len_before)
	// Custom Opt+Right moves focus to next segment, Opt+Left moves back.
	testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("", settings.VK_RIGHT, NSEVENT_MOD_OPTION)))
	testing.expect_value(t, entry.sess.focused_seg, 1)
	testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("", settings.VK_LEFT, NSEVENT_MOD_OPTION)))
	testing.expect_value(t, entry.sess.focused_seg, 0)
	// Plain Return commits.
	testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("\r", settings.VK_RETURN, 0)))
	committed := strings.clone(fake_client_text(&fc), context.allocator)
	defer delete(committed)
	testing.expect(t, len(committed) > 0)
	testing.expect_value(t, host_marked_text(&fc), "")
	// take_prediction (Ctrl+Tab) passes through when idle (no predictions exist).
	testing.expect(t, !controller_send_key_event(ctl, make_raw_char_event("\t", settings.VK_TAB, NSEVENT_MOD_CONTROL)))

	// 5. Custom Undo (Opt+Backspace) restores composition when nothing is composed.
	testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("\x7f", settings.VK_BACKSPACE, NSEVENT_MOD_OPTION)))
	testing.expect_value(t, host_marked_text(&fc), committed)
	testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("\x1b", settings.VK_ESCAPE, 0)))
	testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("\x1b", settings.VK_ESCAPE, 0)))
	testing.expect_value(t, fake_client_text(&fc), "")

	// 6. Mid-composition hot-reload takes effect at NEXT composition, not mid-composition.
	testing.expect(t, send_ascii_string(ctl, "hashi"))
	time.sleep(20 * time.Millisecond)
	reloaded_json := `{"live": true, "model": "none", "keys": {"open_candidates": ["ctrl+u"]}}`
	testing.expect(t, os.write_entire_file(set_path, transmute([]u8)reloaded_json) == nil)
	model_host_on_activate(st)
	// Still mid-composition: previous active_keys (ctrl+o) still open Choose!
	testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("o", settings.VK_O, NSEVENT_MOD_CONTROL)))
	testing.expect_value(t, entry.sess.comp.mode, compose.Mode.Choose)
	// Commit -> composition becomes empty -> next composition picks up ctrl+u!
	testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("\r", settings.VK_RETURN, 0)))
	testing.expect(t, send_ascii_string(ctl, "hashi"))
	testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("u", settings.VK_U, NSEVENT_MOD_CONTROL)))
	testing.expect_value(t, entry.sess.comp.mode, compose.Mode.Choose)
	testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("\x1b", settings.VK_ESCAPE, 0)))
	testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("\x1b", settings.VK_ESCAPE, 0)))
	testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("\x1b", settings.VK_ESCAPE, 0)))

	// 7. Invalid keys in settings.json: sets settings_invalid_keys, shows menu note,
	//    keeps defaults for refused actions, and never overwrites settings.json.
	time.sleep(20 * time.Millisecond)
	bad_json := `{"live": true, "model": "none", "keys": {"erase": ["a"], "unknown_act": ["ctrl+z"]}}`
	testing.expect(t, os.write_entire_file(set_path, transmute([]u8)bad_json) == nil)
	controller_deactivate(ctl)
	controller_activate(ctl)
	testing.expect(t, st.settings_invalid_keys)
	// File must be untouched (not overwritten).
	raw_after, rerr := os.read_entire_file_from_path(set_path, context.allocator)
	testing.expect_value(t, rerr, nil)
	defer delete(raw_after)
	testing.expect_value(t, string(raw_after), bad_json)
	// Menu must show the invalid-keys note.
	title_buf: [256]u8
	note, nok := ks_read_menu_item_title(ctl, .Settings_Broken, title_buf[:])
	testing.expect(t, nok)
	testing.expect(t, strings.contains(note, TEXT_MENU_SETTINGS_BAD_KEYS))

	controller_will_close(ctl)
}

// ---------------------------------------------------------------------------
// Part B: Space after English — all rules, closing punct, undo, context, clients
// ---------------------------------------------------------------------------

@(test)
test_part_b_space_after_english_imk_all_rules_and_clients :: proc(t: ^testing.T) {
	extra_entries := [?]Test_Dict_Entry{
		{"これは", "これは", 3, 3, 1500},
		{"こんぶ", "昆布", 3, 3, 2000},
		{"こんぶ", "こんぶ", 3, 3, 2500},
	}
	extra_romaji := [?]Test_Romaji_Rule{
		{"ko", "こ", ""},
		{"bu", "ぶ", ""},
		{"n", "ん", ""},
	}
	md := build_test_mock_dict(extra_entries[:], extra_romaji[:])
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	if !testing.expect(t, eerr == .None) do return
	defer engine.destroy(&eng)

	defer pump_main_runloop(0.02)
	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()

	send_word_as_english :: proc(t: ^testing.T, ctl: rawptr, word: string) {
		for i in 0 ..< len(word) {
			kc := ks_ascii_keycode(word[i])
			mods := NS.UInteger(0)
			ch := word[i]
			if ch >= 'A' && ch <= 'Z' {
				mods = NSEVENT_MOD_SHIFT
			} else if ch == '(' || ch == ')' || ch == '+' || ch == ':' || ch == '@' || ch == '#' || ch == '_' || ch == '!' {
				mods = NSEVENT_MOD_SHIFT
			}
			testing.expect(t, controller_send_key_event(ctl, make_raw_char_event(word[i:i + 1], kc, mods)))
		}
	}

	choose_and_commit :: proc(t: ^testing.T, ctl: rawptr, fc: ^Fake_Client, target: string) {
		testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
		for _ in 0 ..< 32 {
			if host_marked_text(fc) == target do break
			testing.expect(t, send_key(ctl, engine.Key{kind = .Down}))
		}
		testing.expect_value(t, host_marked_text(fc), target)
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
	}

	// 1. Standard client with document access: one insertion, closing punct removes space,
	//    plain Backspace removes only space, Undo removes word + space together, own_left knows space.
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctl := create_controller_for_test()
		testing.expect(t, ctl != nil)
		defer release_controller(ctl)
		id := controller_session_id(ctl)
		testing.expect(t, session_set_client_override(st, id, &c))
		controller_activate(ctl)
		entry, found := session_table_lookup(st, id)
		testing.expect(t, found)

		// B.1: "konbu" inserts "konbu " in ONE insert_text call.
		ins_before := fc.insert_text_calls
		send_word_as_english(t, ctl, "konbu")
		choose_and_commit(t, ctl, &fc, "konbu")
		testing.expect_value(t, fc.insert_text_calls, ins_before + 1)
		testing.expect_value(t, fake_client_text(&fc), "konbu ")
		testing.expect_value(t, entry.own_left, "konbu ")
		testing.expect_value(t, engine.strip_auto_space("konbu ", true), "konbu")

		// B.4: Undo (Ctrl+Backspace) removes "konbu " together and restores composition (no committed text left).
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("\x7f", settings.VK_BACKSPACE, NSEVENT_MOD_CONTROL)))
		testing.expect_value(t, entry.own_left, "")
		testing.expect(t, len(host_marked_text(&fc)) > 0)
		testing.expect_value(t, fake_client_text(&fc), host_marked_text(&fc))
		// Re-choose and commit "konbu "
		choose_and_commit(t, ctl, &fc, "konbu")
		testing.expect_value(t, fake_client_text(&fc), "konbu ")

		// B.3: Closing punctuation `,` directly after auto-space removes the space safely.
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event(",", settings.VK_COMMA, 0)))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "konbu、")

		// Test `mp3` + `)` -> "mp3)"
		reset_fake_client_doc(&fc, "")
		send_word_as_english(t, ctl, "mp3")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "mp3 ")
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event(")", settings.VK_0, NSEVENT_MOD_SHIFT)))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "mp3)")

		// Test `foo-bar` (chosen ASCII) + `.` (with ascii punctuation) -> "foo-bar."
		entry.sess.punctuation = .Ascii_Comma_Ascii_Period
		reset_fake_client_doc(&fc, "")
		send_word_as_english(t, ctl, "foo-bar")
		choose_and_commit(t, ctl, &fc, "foo-bar")
		testing.expect_value(t, fake_client_text(&fc), "foo-bar ")
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event(".", settings.VK_PERIOD, 0)))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "foo-bar.")
		entry.sess.punctuation = .Kuten_Touten

		// Test `konbu` + `]` and `」` -> "konbu]" and "konbu」"
		reset_fake_client_doc(&fc, "")
		send_word_as_english(t, ctl, "konbu")
		choose_and_commit(t, ctl, &fc, "konbu")
		testing.expect_value(t, fake_client_text(&fc), "konbu ")
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("]", settings.VK_RIGHT_BRACKET, 0)))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "konbu]")

		reset_fake_client_doc(&fc, "")
		send_word_as_english(t, ctl, "konbu")
		choose_and_commit(t, ctl, &fc, "konbu")
		testing.expect_value(t, fake_client_text(&fc), "konbu ")
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("」", settings.VK_RIGHT_BRACKET, 0)))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "konbu」")

		// Plain Backspace directly after commit passes through (removes space only in app).
		reset_fake_client_doc(&fc, "")
		send_word_as_english(t, ctl, "konbu")
		choose_and_commit(t, ctl, &fc, "konbu")
		testing.expect_value(t, fake_client_text(&fc), "konbu ")
		testing.expect(t, !controller_send_key_event(ctl, make_raw_char_event("\x7f", settings.VK_BACKSPACE, 0)))

		// B.2: No space for digits/symbols only (`80`, `()`, `+`) or URL/path/mail (`foo/bar`, `a@b.c`, `https://x.io`).
		direct_no_space := [?]string{"80", "()", "+"}
		for word in direct_no_space {
			reset_fake_client_doc(&fc, "")
			send_word_as_english(t, ctl, word)
			testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
			testing.expect_value(t, fake_client_text(&fc), word)
		}
		url_mail_cases := [?]string{"foo/bar", "a@b.c", "https://x.io"}
		for word in url_mail_cases {
			reset_fake_client_doc(&fc, "")
			send_word_as_english(t, ctl, word)
			choose_and_commit(t, ctl, &fc, word)
			testing.expect_value(t, fake_client_text(&fc), word)
		}
		// Even unconverted `a@b.c` must not get a trailing space.
		reset_fake_client_doc(&fc, "")
		send_word_as_english(t, ctl, "a@b.c")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect(t, !strings.has_suffix(fake_client_text(&fc), " "))

		// B.2 + 2026-12-31 18:10 owner rule: NO space after any trailing ASCII symbol
		// (`c++`, `foo-`, `C#`, `foo_`, `ok!`, `(ok)`).
		sym_end_cases := [?]string{"c++", "foo-", "C#", "foo_", "ok!", "(ok)"}
		for word in sym_end_cases {
			reset_fake_client_doc(&fc, "")
			send_word_as_english(t, ctl, word)
			choose_and_commit(t, ctl, &fc, word)
			testing.expect_value(t, fake_client_text(&fc), word)
		}

		// Japanese gets no space.
		reset_fake_client_doc(&fc, "")
		testing.expect(t, send_ascii_string(ctl, "kyou"))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "今日")

		// B.2: No space when next char after cursor is already a space or closing punctuation.
		reset_fake_client_doc(&fc, " world")
		fake_client_set_cursor_byte(&fc, 0)
		send_word_as_english(t, ctl, "konbu")
		choose_and_commit(t, ctl, &fc, "konbu")
		testing.expect_value(t, fake_client_text(&fc), "konbu world")

		reset_fake_client_doc(&fc, "。")
		fake_client_set_cursor_byte(&fc, 0)
		send_word_as_english(t, ctl, "konbu")
		choose_and_commit(t, ctl, &fc, "konbu")
		testing.expect_value(t, fake_client_text(&fc), "konbu。")

		// B.2: No space when a line break is inserted by the same key (Cmd+Return passes through after commit).
		reset_fake_client_doc(&fc, "")
		send_word_as_english(t, ctl, "konbu")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
		for _ in 0 ..< 12 {
			if host_marked_text(&fc) == "konbu" do break
			testing.expect(t, send_key(ctl, engine.Key{kind = .Down}))
		}
		_ = controller_send_key_event(ctl, make_raw_char_event("\r", settings.VK_RETURN, NSEVENT_MOD_COMMAND))
		testing.expect_value(t, fake_client_text(&fc), "konbu")

		// B.2: No space in secure field (keys pass through directly without Konbu adding space).
		reset_fake_client_doc(&fc, "")
		st.is_secure_input = proc() -> bool { return true }
		testing.expect(t, !controller_send_key_event(ctl, make_raw_char_event("a", settings.VK_A, 0)))
		testing.expect_value(t, fake_client_text(&fc), "")
		st.is_secure_input = nil

		// B.6: Kana mode also appends space after chosen English, and closing punct `、` removes it.
		reset_fake_client_doc(&fc, "")
		entry.input_mode = .Kana
		entry.sess.kana_mode = true
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("a", settings.VK_A, 0))) // ち
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("l", settings.VK_L, 0))) // り
		choose_and_commit(t, ctl, &fc, "al")
		testing.expect_value(t, fake_client_text(&fc), "al ")
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("<", settings.VK_COMMA, NSEVENT_MOD_SHIFT))) // 、
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "al、")
		entry.input_mode = .Romaji
		entry.sess.kana_mode = false

		controller_will_close(ctl)
	}

	// 2. Client with `imk_range_mode = true` (e.g. WebKit/Chrome): closing punct safely removes space.
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "前", Fake_Client_Config{bundle_id = "com.google.Chrome", imk_range_mode = true}))
		defer fake_client_destroy(&fc)
		fake_client_set_cursor_byte(&fc, u32(len("前")))
		c := fake_client_table(&fc)

		ctl := create_controller_for_test()
		testing.expect(t, ctl != nil)
		defer release_controller(ctl)
		id := controller_session_id(ctl)
		testing.expect(t, session_set_client_override(st, id, &c))
		controller_activate(ctl)

		send_word_as_english(t, ctl, "konbu")
		choose_and_commit(t, ctl, &fc, "konbu")
		testing.expect_value(t, fake_client_text(&fc), "前konbu ")
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event(",", settings.VK_COMMA, 0)))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "前konbu、")

		controller_will_close(ctl)
	}

	// 3. Clients WITHOUT safe replacement (no_document_access, ignore_replacement_range, Word):
	//    space stays cleanly on closing punctuation with no corruption or leftover mark.
	unsafe_cfgs := [?]Fake_Client_Config{
		{bundle_id = "com.apple.Terminal", no_document_access = true},
		{bundle_id = "com.example.IgnoreRange", ignore_replacement_range = true},
		{bundle_id = "com.microsoft.Word"},
	}
	for cfg in unsafe_cfgs {
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", cfg))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctl := create_controller_for_test()
		testing.expect(t, ctl != nil)
		defer release_controller(ctl)
		id := controller_session_id(ctl)
		testing.expect(t, session_set_client_override(st, id, &c))
		controller_activate(ctl)

		send_word_as_english(t, ctl, "konbu")
		choose_and_commit(t, ctl, &fc, "konbu")
		testing.expect_value(t, fake_client_text(&fc), "konbu ")
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event(",", settings.VK_COMMA, 0)))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "konbu 、")
		testing.expect_value(t, host_marked_text(&fc), "")

		controller_will_close(ctl)
	}

	// 4. Setting `space_after_english: false` via settings.json disables automatic space.
	{
		tmp_dir, tmp_err := os.make_directory_temp("", "imk-space-off-test-*", context.allocator)
		testing.expect_value(t, tmp_err, nil)
		defer delete(tmp_dir)
		set_path, _ := filepath.join({tmp_dir, "settings.json"}, context.allocator)
		defer {
			_ = os.remove(set_path)
			_ = os.remove(tmp_dir)
			delete(set_path)
		}
		off_json := `{"live": true, "model": "none", "space_after_english": false}`
		testing.expect(t, os.write_entire_file(set_path, transmute([]u8)off_json) == nil)
		testing.expect(t, session_table_configure_model(st, Model_Host_Config{
			enabled       = true,
			settings_path = set_path,
			models_dir    = tmp_dir,
		}))

		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctl := create_controller_for_test()
		testing.expect(t, ctl != nil)
		defer release_controller(ctl)
		id := controller_session_id(ctl)
		testing.expect(t, session_set_client_override(st, id, &c))
		controller_activate(ctl)

		send_word_as_english(t, ctl, "konbu")
		choose_and_commit(t, ctl, &fc, "konbu")
		testing.expect_value(t, fake_client_text(&fc), "konbu")

		controller_will_close(ctl)
	}
}

// Review fixes (Findings #2, #3, #5) and TASK.md Section D IMK end-to-end checks:
//   - Finding #2: Kana-mode closing punctuation under full-width `comma_period` (`，`/`．`) removes auto space
//   - Finding #3: `next_candidate`-only chord pressed while composing with list closed is NOT silently swallowed
//   - Finding #5: `imp_menu` displays both invalid-context-range and invalid-keys notes independently
//   - Section D IMK: document left context, right context already having closing mark (D.5, nothing skipped/deleted),
//     without document access (`own_left`), undo of committed opening bracket, Kana lone closing mark after Space
@(test)
test_review_findings_and_section_d_imk :: proc(t: ^testing.T) {
	extra_entries := [?]Test_Dict_Entry{
		{"はし", "橋", 3, 3, 1800},
		{"はし", "箸", 3, 3, 1900},
		{"こんぶ", "昆布", 3, 3, 1800},
		{"かり", "仮", 3, 3, 1800},
		{"ち", "ち", 5, 5, 900},
		{"り", "り", 5, 5, 900},
		{"を", "を", 5, 5, 900},
		{"「", "「", 5, 5, 900},
		{"」", "」", 5, 5, 900},
		{"、", "、", 5, 5, 900},
		{"。", "。", 5, 5, 900},
		{"とじ", "閉じ", 3, 3, 1200},
		{"かっこ", "括弧", 3, 3, 1200},
	}
	extra_romaji := [?]Test_Romaji_Rule{
		{"ha", "は", ""}, {"shi", "し", ""}, {"ka", "か", ""}, {"ri", "り", ""},
		{"to", "と", ""}, {"ji", "じ", ""}, {"ko", "こ", ""}, {"kk", "っ", "k"},
		{"[", "「", ""}, {"]", "」", ""}, {",", "、", ""}, {".", "。", ""},
	}
	md := build_test_mock_dict(extra_entries[:], extra_romaji[:])
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	if !testing.expect(t, eerr == .None) do return
	defer engine.destroy(&eng)

	defer pump_main_runloop(0.02)
	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()

	// 1. Finding #2: Kana-mode closing punctuation under `comma_period` (`，`/`．`) removes automatic English space.
	{
		st.punctuation_default = .Comma_Period
		defer { st.punctuation_default = .Kuten_Touten }

		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctl := create_controller_for_test()
		testing.expect(t, ctl != nil)
		defer release_controller(ctl)
		id := controller_session_id(ctl)
		testing.expect(t, session_set_client_override(st, id, &c))
		controller_activate(ctl)
		controller_set_mode(ctl, INPUT_MODE_KANA)

		// Type "al" in Kana mode via real NSEvents (`a` -> ち, `l` -> り), choose English "al", Enter -> "al ".
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("a", settings.VK_A, 0)))
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("l", settings.VK_L, 0)))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
		entry, _ := session_table_lookup(st, id)
		cands, _ := engine.session_seg_candidates(&entry.sess)
		al_idx := -1
		for cand, ci in cands {
			if cand.surface == "al" { al_idx = ci; break }
		}
		testing.expect(t, al_idx >= 0)
		for _ in 0 ..< al_idx {
			testing.expect(t, send_key(ctl, engine.Key{kind = .Down}))
		}
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "al ")

		// Type `Shift+<` (`、` -> `，` under comma_period) -> automatic space removed!
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("<", settings.VK_COMMA, NSEVENT_MOD_SHIFT)))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "al，")

		// Repeat with `Shift+>` (`。` -> `．` under comma_period).
		reset_fake_client_doc(&fc, "")
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("a", settings.VK_A, 0)))
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("l", settings.VK_L, 0)))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
		cands2, _ := engine.session_seg_candidates(&entry.sess)
		al_idx2 := -1
		for cand, ci in cands2 {
			if cand.surface == "al" { al_idx2 = ci; break }
		}
		testing.expect(t, al_idx2 >= 0)
		for _ in 0 ..< al_idx2 {
			testing.expect(t, send_key(ctl, engine.Key{kind = .Down}))
		}
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "al ")
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event(">", settings.VK_PERIOD, NSEVENT_MOD_SHIFT)))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "al．")

		controller_will_close(ctl)
	}

	// 2. Finding #3: `open_candidates` unbound from `ctrl+n` while `next_candidate` keeps `ctrl+n`:
	//    pressing `ctrl+n` while composing with candidate list CLOSED must NOT be silently swallowed
	//    (acts as unbound Control chord: commits & passes through); with list OPEN it advances candidate.
	{
		tmp_dir, tmp_err := os.make_directory_temp("", "imk-next-closed-test-*", context.allocator)
		testing.expect_value(t, tmp_err, nil)
		defer delete(tmp_dir)
		set_path, _ := filepath.join({tmp_dir, "settings.json"}, context.allocator)
		defer {
			_ = os.remove(set_path)
			_ = os.remove(tmp_dir)
			delete(set_path)
		}
		cfg_json := `{"live": true, "model": "none", "keys": {"open_candidates": ["space", "ctrl+o"]}}`
		testing.expect(t, os.write_entire_file(set_path, transmute([]u8)cfg_json) == nil)
		testing.expect(t, session_table_configure_model(st, Model_Host_Config{
			enabled       = true,
			settings_path = set_path,
			models_dir    = tmp_dir,
		}))

		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctl := create_controller_for_test()
		testing.expect(t, ctl != nil)
		defer release_controller(ctl)
		id := controller_session_id(ctl)
		testing.expect(t, session_set_client_override(st, id, &c))
		controller_activate(ctl)
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)
		entry, _ := session_table_lookup(st, id)

		// Composing with list closed: Ctrl+N commits & passes through (`handled == false`).
		testing.expect(t, send_ascii_string(ctl, "hashi"))
		testing.expect_value(t, entry.sess.comp.mode, compose.Mode.Edit)
		testing.expect(t, !controller_send_key_event(ctl, make_raw_char_event("n", settings.VK_N, NSEVENT_MOD_CONTROL)))
		testing.expect_value(t, entry.sess.comp.mode, compose.Mode.Empty)
		testing.expect_value(t, fake_client_text(&fc), "橋")

		// Composing with list open (opened via Ctrl+O): Ctrl+N advances candidate!
		reset_fake_client_doc(&fc, "")
		testing.expect(t, send_ascii_string(ctl, "hashi"))
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("o", settings.VK_O, NSEVENT_MOD_CONTROL)))
		testing.expect_value(t, entry.sess.comp.mode, compose.Mode.Choose)
		testing.expect_value(t, entry.sess.focused_cand, 0)
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("n", settings.VK_N, NSEVENT_MOD_CONTROL)))
		testing.expect_value(t, entry.sess.focused_cand, 1)

		controller_will_close(ctl)
	}

	// 3. Finding #5: `imp_menu` shows BOTH `settings_invalid_context_range` and `settings_invalid_keys` independently.
	{
		st.settings_broken = false
		st.settings_invalid_context_range = true
		st.settings_invalid_keys = true
		defer {
			st.settings_invalid_context_range = false
			st.settings_invalid_keys = false
		}
		ctl := create_controller_for_test()
		testing.expect(t, ctl != nil)
		defer release_controller(ctl)
		pool := NS.AutoreleasePool.alloc()->init()
		defer pool->drain()
		menu_ptr := controller_menu(ctl)
		testing.expect(t, menu_ptr != nil)
		if menu_ptr != nil {
			menu_id := (^NS.Object)(menu_ptr)
			cnt := intrinsics.objc_send(NS.Integer, menu_id, "numberOfItems")
			found_ctx := false
			found_keys := false
			for i := NS.Integer(0); i < cnt; i += 1 {
				item := intrinsics.objc_send(rawptr, menu_id, "itemAtIndex:", i)
				if item == nil do continue
				t_obj := intrinsics.objc_send(rawptr, (^NS.Object)(item), "title")
				buf: [256]u8
				ts, tok := copy_nsstring_utf8(t_obj, buf[:])
				if tok {
					if ts == TEXT_MENU_SETTINGS_BAD_CTX_RNG do found_ctx = true
					if ts == TEXT_MENU_SETTINGS_BAD_KEYS do found_keys = true
				}
			}
			testing.expect(t, found_ctx)
			testing.expect(t, found_keys)
		}
		controller_will_close(ctl)
	}

	// 4. Section D IMK end-to-end: D.5 right context already has matching closing mark (nothing skipped/deleted),
	//    without document access (`own_left`), undo of committed opening mark, and Kana lone `を` after Space.
	{
		// Reset keys to defaults.
		st.keys = settings.default_keys()
		st.settings_invalid_keys = false

		// 4a. D.5: Document has `（テスト|）` (cursor between ト and ）). Typing `)` inserts `）`
		//     without deleting or skipping the existing `）`, leaving `（テスト））`.
		fc_r: Fake_Client
		testing.expect(t, fake_client_init(&fc_r, "（テスト）", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc_r)
		// Place cursor right before `）`.
		fake_client_set_cursor_byte(&fc_r, u32(len("（テスト")))
		c_r := fake_client_table(&fc_r)

		ctl := create_controller_for_test()
		testing.expect(t, ctl != nil)
		defer release_controller(ctl)
		id := controller_session_id(ctl)
		testing.expect(t, session_set_client_override(st, id, &c_r))
		controller_activate(ctl)
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)
		entry, _ := session_table_lookup(st, id)

		testing.expect(t, send_key(ctl, engine.Key{kind = .Char, r = ')', latin = ')'}))
		testing.expect_value(t, host_marked_text(&fc_r), "）")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
		cands_r, _ := engine.session_seg_candidates(&entry.sess)
		testing.expect_value(t, cands_r[0].surface, "）")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc_r), "（テスト））")

		// 4b. Undo of committed opening mark (`「` -> commit -> Undo -> Escape -> `)` stays half-width `)`).
		fc_u: Fake_Client
		testing.expect(t, fake_client_init(&fc_u, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc_u)
		c_u := fake_client_table(&fc_u)
		testing.expect(t, session_set_client_override(st, id, &c_u))
		controller_activate(ctl)

		testing.expect(t, send_key(ctl, engine.Key{kind = .Char, r = '[', latin = '['}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc_u), "「")
		// Undo restores `「`, then Backspace deletes it; next `)` must NOT turn into `」`!
		testing.expect(t, send_key(ctl, engine.Key{kind = .Undo}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Backspace}))
		testing.expect_value(t, fake_client_text(&fc_u), "")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Char, r = ')', latin = ')'}))
		testing.expect_value(t, host_marked_text(&fc_u), ")")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc_u), ")")

		// 4c. Without document access (`no_context = true`): own committed text tracks `（`,
		//     then Kana lone `を` shows `を` and puts `）` FIRST after Space!
		fc_nc: Fake_Client
		testing.expect(t, fake_client_init(&fc_nc, "", Fake_Client_Config{
			bundle_id          = "com.apple.Terminal",
			no_document_access = true,
		}))
		defer fake_client_destroy(&fc_nc)
		c_nc := fake_client_table(&fc_nc)
		testing.expect(t, session_set_client_override(st, id, &c_nc))
		controller_activate(ctl)
		controller_set_mode(ctl, INPUT_MODE_KANA)

		// Commit `（` via `Shift+9` (`ょ` / `(`) + Space + choose `（` + Enter.
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("(", settings.VK_9, NSEVENT_MOD_SHIFT)))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
		cands_op, _ := engine.session_seg_candidates(&entry.sess)
		fp_idx := -1
		for cand, ci in cands_op {
			if cand.surface == "（" { fp_idx = ci; break }
		}
		testing.expect(t, fp_idx >= 0)
		for _ in 0 ..< fp_idx {
			testing.expect(t, send_key(ctl, engine.Key{kind = .Down}))
		}
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc_nc), "（")

		// Now type lone `Shift+0` (`を` / `)`) -> shown as `を`, Space puts `）` FIRST and previews `）`, Enter commits `）`!
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event(")", settings.VK_0, NSEVENT_MOD_SHIFT)))
		testing.expect_value(t, host_marked_text(&fc_nc), "を")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
		cands_cl, _ := engine.session_seg_candidates(&entry.sess)
		testing.expect_value(t, cands_cl[0].surface, "）")
		testing.expect_value(t, host_marked_text(&fc_nc), "）")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc_nc), "（）")

		// 4d. Multi-segment `とじかっこ` (split into `とじ` + `かっこ`, matching real konbu.dict):
		//     nothing open keeps dictionary word first and offers all 12 Japanese closing marks;
		//     with `【` open, Space previews `】` at index 0 and Enter replaces entire `とじかっこ`,
		//     in both Romaji and Kana modes.
		{
			// Nothing open (Romaji): `閉じ` at index 0, all 12 Japanese closing marks offered (`whole_comp = true`).
			fc_tj0: Fake_Client
			testing.expect(t, fake_client_init(&fc_tj0, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
			defer fake_client_destroy(&fc_tj0)
			c_tj0 := fake_client_table(&fc_tj0)
			testing.expect(t, session_set_client_override(st, id, &c_tj0))
			controller_activate(ctl)
			controller_set_mode(ctl, INPUT_MODE_JAPANESE)

			for ch in "tojikakko" {
				testing.expect(t, send_key(ctl, engine.Key{kind = .Char, r = ch, latin = u8(ch)}))
			}
			testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
			cands_tj0, _ := engine.session_seg_candidates(&entry.sess)
			testing.expect_value(t, cands_tj0[0].surface, "閉じ")
			found_sumi := -1
			for cand, ci in cands_tj0 {
				if cand.surface == "】" && cand.whole_comp { found_sumi = ci; break }
			}
			testing.expect(t, found_sumi > 0)
			for _ in 0 ..< found_sumi {
				testing.expect(t, send_key(ctl, engine.Key{kind = .Down}))
			}
			testing.expect_value(t, host_marked_text(&fc_tj0), "】")
			testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
			testing.expect_value(t, fake_client_text(&fc_tj0), "】")

			// Bracket `【` open (Romaji): Space previews `】` at index 0, Enter commits `】`.
			fc_tj: Fake_Client
			testing.expect(t, fake_client_init(&fc_tj, "前【中", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
			defer fake_client_destroy(&fc_tj)
			fake_client_set_cursor_byte(&fc_tj, u32(len("前【中")))
			c_tj := fake_client_table(&fc_tj)
			testing.expect(t, session_set_client_override(st, id, &c_tj))
			controller_activate(ctl)
			controller_set_mode(ctl, INPUT_MODE_JAPANESE)

			for ch in "tojikakko" {
				testing.expect(t, send_key(ctl, engine.Key{kind = .Char, r = ch, latin = u8(ch)}))
			}
			testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
			cands_tj, _ := engine.session_seg_candidates(&entry.sess)
			testing.expect_value(t, cands_tj[0].surface, "】")
			testing.expect_value(t, host_marked_text(&fc_tj), "】")
			testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
			testing.expect_value(t, fake_client_text(&fc_tj), "前【中】")

			// Bracket `【` open (Kana via real JIS NSEvents): Space previews `】` at index 0, Enter commits `】`.
			fc_tjk: Fake_Client
			testing.expect(t, fake_client_init(&fc_tjk, "前【中", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
			defer fake_client_destroy(&fc_tjk)
			fake_client_set_cursor_byte(&fc_tjk, u32(len("前【中")))
			c_tjk := fake_client_table(&fc_tjk)
			testing.expect(t, session_set_client_override(st, id, &c_tjk))
			controller_activate(ctl)
			controller_set_mode(ctl, INPUT_MODE_KANA)

			// `と` (S), `し` (D), `゛` (LeftBracket -> voices to `じ`), `か` (T), `っ` (Shift+Z), `こ` (B)
			testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("s", settings.VK_S, 0)))
			testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("d", settings.VK_D, 0)))
			testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("[", settings.VK_LEFT_BRACKET, 0)))
			testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("t", settings.VK_T, 0)))
			testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("Z", settings.VK_Z, NSEVENT_MOD_SHIFT)))
			testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("b", settings.VK_B, 0)))
			testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
			cands_tjk, _ := engine.session_seg_candidates(&entry.sess)
			testing.expect_value(t, cands_tjk[0].surface, "】")
			testing.expect_value(t, host_marked_text(&fc_tjk), "】")
			testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
			testing.expect_value(t, fake_client_text(&fc_tjk), "前【中】")
		}

		controller_will_close(ctl)
	}
}
