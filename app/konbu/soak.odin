#+build darwin
package konbu_app

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:time"
import NS "core:sys/darwin/Foundation"
import "konbu:dictfile"
import "konbu:engine"
import "konbu:imk"
import gpt2_metal "konbu:model/gpt2/metal"
import "konbu:worker"

@(private = "file")
SOAK_CHECKPOINT_STEP :: 20_000

@(private = "file")
SOAK_MAX_FINAL_GROWTH_MB :: 8.0

@(private = "file")
SOAK_MAX_PEAK_GROWTH_MB :: 12.0

@(private = "file")
Soak_Checkpoint :: struct {
	keys:                 int,
	phys_footprint_bytes: u64,
	rss_bytes:            u64,
}

@(private = "file")
reset_fake_client_if_large :: proc(fc: ^imk.Fake_Client, limit: int = 4096) {
	cur := imk.fake_client_text(fc)
	if len(cur) > limit {
		_ = imk.fake_client_replace_external_bytes(fc, 0, u32(len(cur)), "")
		imk.fake_client_set_cursor_byte(fc, 0)
	}
}

// Run the 200,000-key soak test (S13 acceptance #3):
// Types >= target_keys (default 200,000) through real KonbuInputController + Fake_Client
// with the real default model (genmai-90M), exercising undo, range checks, and focus changes,
// verifying zero text loss and non-growing ri_phys_footprint after the first 20,000 keys.
run_soak_test :: proc(
	dict_path: string,
	typing_path: string,
	model_dir: string,
	out_path: string,
	target_keys: int = 200_000,
) -> bool {
	ensure_self_test_app()
	t_start := time.tick_now()

	rows, raw_typing, tok := load_typing_rows(typing_path)
	if !tok || len(rows) == 0 {
		fmt.eprintf("soak FAIL: could not load %s\n", typing_path)
		return false
	}
	defer delete(rows)
	defer delete(raw_typing)

	wpath, wjerr := filepath.join({model_dir, "konbu.weights"}, context.allocator)
	if wjerr != .None {
		fmt.eprintln("soak FAIL: failed to build weights path")
		return false
	}
	defer delete(wpath)
	if !os.exists(wpath) {
		fmt.eprintf("soak FAIL: model weights not found at %s\n", wpath)
		return false
	}

	df, derr := dictfile.open(dict_path)
	if derr != .None {
		fmt.eprintf("soak FAIL: failed to open dictionary %s (%v: %s)\n", dict_path, derr, dictfile.error_message(derr))
		return false
	}
	defer dictfile.close(&df)

	eng, alloc_err := new(engine.Engine)
	if alloc_err != .None || eng == nil {
		fmt.eprintln("soak FAIL: engine allocation failed")
		return false
	}
	defer free(eng)

	init_eng, eerr := engine.init(df.v)
	if eerr != .None {
		fmt.eprintf("soak FAIL: engine.init failed (%v)\n", eerr)
		return false
	}
	eng^ = init_eng
	defer engine.destroy(eng)

	if !imk.runtime_init(eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true) {
		fmt.eprintln("soak FAIL: imk.runtime_init failed")
		return false
	}
	defer imk.runtime_destroy()

	base_name := filepath.base(strings.trim_right(model_dir, "/"))
	if len(base_name) == 0 {
		base_name = "genmai-90M"
	}
	if !imk.session_table_configure_model(imk.runtime_table(), imk.Model_Host_Config{
		enabled = true,
		initial_model = worker.Model_Config{
			adapter = gpt2_metal.adapter(),
			dir     = model_dir,
		},
		initial_model_name = base_name,
		use_context        = true,
	}) {
		fmt.eprintln("soak FAIL: session_table_configure_model failed")
		return false
	}

	fc_a: imk.Fake_Client
	fc_b: imk.Fake_Client
	if !imk.fake_client_init(&fc_a, "", imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit"}) {
		fmt.eprintln("soak FAIL: fake_client_init A failed")
		return false
	}
	defer imk.fake_client_destroy(&fc_a)
	fc_a.first_rect = imk.Rect{200, 400, 10, 20}

	if !imk.fake_client_init(&fc_b, "", imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit"}) {
		fmt.eprintln("soak FAIL: fake_client_init B failed")
		return false
	}
	defer imk.fake_client_destroy(&fc_b)
	fc_b.first_rect = imk.Rect{240, 400, 10, 20}

	c_a := imk.fake_client_table(&fc_a)
	c_b := imk.fake_client_table(&fc_b)

	ctrl_a := imk.create_controller_for_test()
	ctrl_b := imk.create_controller_for_test()
	if ctrl_a == nil || ctrl_b == nil {
		if ctrl_a != nil do imk.release_controller(ctrl_a)
		if ctrl_b != nil do imk.release_controller(ctrl_b)
		fmt.eprintln("soak FAIL: create_controller_for_test failed")
		return false
	}
	defer {
		if ctrl_a != nil {
			imk.controller_will_close(ctrl_a)
			imk.release_controller(ctrl_a)
		}
		if ctrl_b != nil {
			imk.controller_will_close(ctrl_b)
			imk.release_controller(ctrl_b)
		}
	}

	st := imk.runtime_table()
	id_a := imk.controller_session_id(ctrl_a)
	id_b := imk.controller_session_id(ctrl_b)
	_ = imk.session_set_client_override(st, id_a, &c_a)
	_ = imk.session_set_client_override(st, id_b, &c_b)
	imk.controller_activate(ctrl_a)

	w := imk.session_table_worker(st)
	if w == nil {
		fmt.eprintln("soak FAIL: worker nil after activate")
		return false
	}
	snap, rok := worker.wait_for_have(w, 1, 20 * time.Second)
	if !rok || snap.model_state != .Ready {
		fmt.eprintln("soak FAIL: default model failed to become Ready")
		return false
	}

	checkpoints := make([dynamic]Soak_Checkpoint, 0, 16)
	defer delete(checkpoints)

	next_checkpoint := SOAK_CHECKPOINT_STEP
	keys_typed := 0
	sentences_typed := 0
	undos_performed := 0
	checks_performed := 0
	checks_with_findings := 0
	focus_changes := 0
	controller_recycles := 0
	lost_text_events := 0
	active_is_a := true

	for keys_typed < target_keys {
		pool := NS.AutoreleasePool.alloc()->init()

		active_ctrl := ctrl_a if active_is_a else ctrl_b
		active_fc := &fc_a if active_is_a else &fc_b
		active_id := id_a if active_is_a else id_b

		row := rows[sentences_typed % len(rows)]
		sentences_typed += 1

		before_len := len(imk.fake_client_text(active_fc))
		before_snap, berr := strings.clone(imk.fake_client_text(active_fc))
		if berr != .None {
			pool->drain()
			fmt.eprintln("soak FAIL: OOM cloning before_snap")
			return false
		}

		// Type all romaji keys of this sentence; periodically test mid-composition focus change.
		mid_focus := (sentences_typed % 23) == 0 && len(row.keys) >= 6
		mid_idx := len(row.keys) / 2
		for bi in 0 ..< len(row.keys) {
			_ = send_key_event(active_ctrl, engine.Key{kind = .Char, r = rune(row.keys[bi])})
			keys_typed += 1

			if mid_focus && bi == mid_idx {
				imk.controller_deactivate(active_ctrl)
				focus_changes += 1
				// Mid-composition focus loss must commit active text with zero loss.
				if active_fc.marked_len_u16 != 0 || len(imk.fake_client_text(active_fc)) <= before_len {
					lost_text_events += 1
				}
				imk.controller_activate(active_ctrl)
			}
		}

		// Periodically pump the run loop so real model scoring results arrive and apply.
		if (sentences_typed % 12) == 0 {
			imk.pump_main_runloop(0.005)
		}

		// Commit the sentence with Enter.
		_ = send_key_event(active_ctrl, engine.Key{kind = .Enter})
		keys_typed += 1

		after_text := imk.fake_client_text(active_fc)
		if active_fc.marked_len_u16 != 0 || len(after_text) <= before_len || !strings.has_prefix(after_text, before_snap) {
			lost_text_events += 1
		}

		// Periodically test one-shot Control+Backspace undo + re-commit on full-sentence commits.
		if !mid_focus && (sentences_typed % 19) == 0 {
			_ = send_key_event(active_ctrl, engine.Key{kind = .Backspace, mods = {.Control}})
			keys_typed += 1
			// After undo, marked text must be restored over the committed span with prefix intact.
			if active_fc.marked_len_u16 == 0 || !strings.has_prefix(imk.fake_client_text(active_fc), before_snap) {
				lost_text_events += 1
			} else {
				undos_performed += 1
			}
			_ = send_key_event(active_ctrl, engine.Key{kind = .Enter})
			keys_typed += 1
			after_recommit := imk.fake_client_text(active_fc)
			if active_fc.marked_len_u16 != 0 || len(after_recommit) <= before_len || !strings.has_prefix(after_recommit, before_snap) {
				lost_text_events += 1
			}
		}

		delete(before_snap)

		// Periodically exercise range correction (`Check_Selection` -> pump -> apply/revert/Escape)
		// on a known sentence with planted homophones, verifying exact document restoration.
		if (sentences_typed % 300) == 0 {
			check_sample := "白い防止をかぶって講演を歩いた。"
			saved_text, serr := strings.clone(imk.fake_client_text(active_fc))
			if serr == .None {
				_ = imk.fake_client_replace_external_bytes(active_fc, 0, u32(len(saved_text)), check_sample)
				imk.fake_client_set_selection_bytes(active_fc, 0, u32(len(check_sample)))
				if trigger_menu_tag(active_ctrl, .Check_Selection) {
					if entry, found := imk.session_table_lookup(st, active_id); found {
						dl := time.tick_add(time.tick_now(), 4 * time.Second)
						for entry.fix_state.sm.phase == .Checking && time.tick_diff(time.tick_now(), dl) > 0 {
							imk.pump_main_runloop(0.005)
						}
						checks_performed += 1
						if entry.fix_state.sm.phase == .Showing && entry.fix_state.sm.count > 0 {
							checks_with_findings += 1
							// Apply all eligible findings (`a`), then revert (`z`) and verify exact restoration.
							_ = send_key_event(active_ctrl, engine.Key{kind = .Char, r = 'a'})
							keys_typed += 1
							_ = send_key_event(active_ctrl, engine.Key{kind = .Char, r = 'z'})
							keys_typed += 1
							if imk.fake_client_text(active_fc) != check_sample {
								lost_text_events += 1
							}
						}
						_ = send_key_event(active_ctrl, engine.Key{kind = .Escape})
						keys_typed += 1
					}
				}
				// Restore clean buffer after check.
				cur_len := u32(len(imk.fake_client_text(active_fc)))
				_ = imk.fake_client_replace_external_bytes(active_fc, 0, cur_len, saved_text)
				imk.fake_client_set_cursor_byte(active_fc, u32(len(saved_text)))
				delete(saved_text)
			}
		}

		// Keep the fake client buffer bounded after verifying each sentence so test storage doesn't grow.
		reset_fake_client_if_large(active_fc, 4096)

		// Alternate focus between the two controllers every 11 sentences.
		if (sentences_typed % 11) == 0 {
			imk.controller_deactivate(active_ctrl)
			active_is_a = !active_is_a
			next_ctrl := ctrl_a if active_is_a else ctrl_b
			imk.controller_activate(next_ctrl)
			focus_changes += 1
		}

		pool->drain()

		// Sample footprint every 20,000 keys (and at final target).
		if keys_typed >= next_checkpoint || keys_typed >= target_keys {
			// Recycle inactive controller at each checkpoint to verify teardown leaks nothing.
			if active_is_a {
				imk.controller_will_close(ctrl_b)
				imk.release_controller(ctrl_b)
				ctrl_b = imk.create_controller_for_test()
				if ctrl_b == nil {
					fmt.eprintln("soak FAIL: controller recreate B failed")
					return false
				}
				id_b = imk.controller_session_id(ctrl_b)
				_ = imk.session_set_client_override(st, id_b, &c_b)
			} else {
				imk.controller_will_close(ctrl_a)
				imk.release_controller(ctrl_a)
				ctrl_a = imk.create_controller_for_test()
				if ctrl_a == nil {
					fmt.eprintln("soak FAIL: controller recreate A failed")
					return false
				}
				id_a = imk.controller_session_id(ctrl_a)
				_ = imk.session_set_client_override(st, id_a, &c_a)
			}
			controller_recycles += 1

			// Pump run loop briefly so in-flight worker results drain before sampling footprint.
			drain_pool := NS.AutoreleasePool.alloc()->init()
			imk.pump_main_runloop(0.025)
			drain_pool->drain()

			pm := read_proc_metrics()
			append(&checkpoints, Soak_Checkpoint{
				keys                 = keys_typed,
				phys_footprint_bytes = pm.phys_footprint_bytes,
				rss_bytes            = pm.rss_bytes,
			})
			fmt.printf(
				"soak checkpoint: keys=%d phys_footprint=%.2f MB rss=%.2f MB (undos=%d checks=%d focus=%d lost=%d)\n",
				keys_typed,
				f64(pm.phys_footprint_bytes) / 1e6,
				f64(pm.rss_bytes) / 1e6,
				undos_performed, checks_performed, focus_changes, lost_text_events,
			)
			for next_checkpoint <= keys_typed {
				next_checkpoint += SOAK_CHECKPOINT_STEP
			}
		}
	}

	elapsed_s := time.duration_seconds(time.tick_since(t_start))
	total_path_ok_fails := st.total_path_ok_failures
	final_metrics := read_proc_metrics()

	baseline_fp: u64 = 0
	final_fp: u64 = 0
	max_after_20k_fp: u64 = 0
	if len(checkpoints) > 0 {
		baseline_fp = checkpoints[0].phys_footprint_bytes
		final_fp = checkpoints[len(checkpoints) - 1].phys_footprint_bytes
		max_after_20k_fp = baseline_fp
		for ci in 1 ..< len(checkpoints) {
			if checkpoints[ci].phys_footprint_bytes > max_after_20k_fp {
				max_after_20k_fp = checkpoints[ci].phys_footprint_bytes
			}
		}
	}
	growth_final_mb := f64(i64(final_fp) - i64(baseline_fp)) / 1e6
	growth_peak_mb := f64(i64(max_after_20k_fp) - i64(baseline_fp)) / 1e6

	gate_keys := keys_typed >= target_keys
	gate_no_text_lost := lost_text_events == 0
	gate_zero_path_ok := total_path_ok_fails == 0
	gate_exercised := undos_performed > 0 && checks_performed > 0 && focus_changes > 0 && controller_recycles > 0
	gate_footprint_stable := len(checkpoints) >= 2 &&
		growth_final_mb <= SOAK_MAX_FINAL_GROWTH_MB &&
		growth_peak_mb <= SOAK_MAX_PEAK_GROWTH_MB &&
		final_fp <= u64(160_000_000)

	all_passed := gate_keys && gate_no_text_lost && gate_zero_path_ok && gate_exercised && gate_footprint_stable

	if len(out_path) > 0 {
		out_dir := filepath.dir(out_path)
		if out_dir != "" && out_dir != "." {
			_ = os.make_directory_all(out_dir)
		}
		jb: strings.Builder
		strings.builder_init(&jb)
		defer strings.builder_destroy(&jb)

		fmt.sbprintln(&jb, "{")
		fmt.sbprintf(&jb, "  \"target_keys\": %d,\n", target_keys)
		fmt.sbprintf(&jb, "  \"keys_typed\": %d,\n", keys_typed)
		fmt.sbprintf(&jb, "  \"sentences_typed\": %d,\n", sentences_typed)
		fmt.sbprintf(&jb, "  \"undos_performed\": %d,\n", undos_performed)
		fmt.sbprintf(&jb, "  \"checks_performed\": %d,\n", checks_performed)
		fmt.sbprintf(&jb, "  \"checks_with_findings\": %d,\n", checks_with_findings)
		fmt.sbprintf(&jb, "  \"focus_changes\": %d,\n", focus_changes)
		fmt.sbprintf(&jb, "  \"controller_recycles\": %d,\n", controller_recycles)
		fmt.sbprintf(&jb, "  \"lost_text_events\": %d,\n", lost_text_events)
		fmt.sbprintf(&jb, "  \"path_ok_failures\": %d,\n", total_path_ok_fails)
		fmt.sbprintf(&jb, "  \"elapsed_seconds\": %.2f,\n", elapsed_s)
		fmt.sbprintln(&jb, "  \"load\": {")
		fmt.sbprintf(&jb, "    \"load_avg_1m\": %.2f,\n", final_metrics.load_1m)
		fmt.sbprintf(&jb, "    \"load_avg_5m\": %.2f,\n", final_metrics.load_5m)
		fmt.sbprintf(&jb, "    \"load_avg_15m\": %.2f\n", final_metrics.load_15m)
		fmt.sbprintln(&jb, "  },")
		fmt.sbprintln(&jb, "  \"footprint\": {")
		fmt.sbprintf(&jb, "    \"baseline_20k_mb\": %.2f,\n", f64(baseline_fp) / 1e6)
		fmt.sbprintf(&jb, "    \"final_mb\": %.2f,\n", f64(final_fp) / 1e6)
		fmt.sbprintf(&jb, "    \"peak_after_20k_mb\": %.2f,\n", f64(max_after_20k_fp) / 1e6)
		fmt.sbprintf(&jb, "    \"growth_final_mb\": %.2f,\n", growth_final_mb)
		fmt.sbprintf(&jb, "    \"growth_peak_mb\": %.2f,\n", growth_peak_mb)
		fmt.sbprintf(&jb, "    \"final_rss_mb\": %.2f\n", f64(final_metrics.rss_bytes) / 1e6)
		fmt.sbprintln(&jb, "  },")
		fmt.sbprintln(&jb, "  \"checkpoints\": [")
		for cp, idx in checkpoints {
			comma := "," if idx + 1 < len(checkpoints) else ""
			fmt.sbprintf(&jb, "    {{\"keys\": %d, \"phys_footprint_bytes\": %d, \"phys_footprint_mb\": %.2f, \"rss_bytes\": %d, \"rss_mb\": %.2f}}%s\n",
				cp.keys, cp.phys_footprint_bytes, f64(cp.phys_footprint_bytes) / 1e6,
				cp.rss_bytes, f64(cp.rss_bytes) / 1e6, comma)
		}
		fmt.sbprintln(&jb, "  ],")
		fmt.sbprintln(&jb, "  \"gates\": {")
		fmt.sbprintf(&jb, "    \"keys_ge_target\": %v,\n", gate_keys)
		fmt.sbprintf(&jb, "    \"no_text_lost\": %v,\n", gate_no_text_lost)
		fmt.sbprintf(&jb, "    \"zero_path_ok_failures\": %v,\n", gate_zero_path_ok)
		fmt.sbprintf(&jb, "    \"all_features_exercised\": %v,\n", gate_exercised)
		fmt.sbprintf(&jb, "    \"footprint_stable_after_20k\": %v,\n", gate_footprint_stable)
		fmt.sbprintf(&jb, "    \"all_passed\": %v\n", all_passed)
		fmt.sbprintln(&jb, "  }")
		fmt.sbprintln(&jb, "}")

		json_str := strings.to_string(jb)
		if werr := os.write_entire_file(out_path, transmute([]u8)json_str); werr != nil {
			fmt.eprintf("soak FAIL: could not write %s (%v)\n", out_path, werr)
			return false
		}
	}

	fmt.printf(
		"soak %s: keys=%d/%d elapsed=%.2fs undos=%d checks=%d(findings=%d) focus=%d recycles=%d lost=%d path_ok_fail=%d footprint_20k=%.2fMB final=%.2fMB (delta=%+.2fMB peak=%+.2fMB) rss=%.2fMB load=%.2f/%.2f/%.2f\n",
		"PASS" if all_passed else "FAIL",
		keys_typed, target_keys, elapsed_s,
		undos_performed, checks_performed, checks_with_findings,
		focus_changes, controller_recycles,
		lost_text_events, total_path_ok_fails,
		f64(baseline_fp) / 1e6, f64(final_fp) / 1e6,
		growth_final_mb, growth_peak_mb,
		f64(final_metrics.rss_bytes) / 1e6,
		final_metrics.load_1m, final_metrics.load_5m, final_metrics.load_15m,
	)
	return all_passed
}
