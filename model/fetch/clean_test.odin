#+test
package model_fetch

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "core:time"

import "konbu:model"
import "konbu:model/gpt2"

@(private = "file")
write_two_model_manifest :: proc(path: string, r: Tiny_Gpt2_Repo) -> bool {
	manifest := fmt.aprintf(
		`{{"models":[` +
		`{{"name":"genmai-90M","adapter":"gpt2","repository":"test/g90","revision":"rev1","licence":"CC BY-SA 4.0","files":[{{"name":"model.safetensors","size":%d,"sha256":"%s"}},{{"name":"config.json","size":%d,"sha256":"%s"}},{{"name":"tokenizer.json","size":%d,"sha256":"%s"}}]}},` +
		`{{"name":"genmai-310M","adapter":"gpt2","repository":"test/g310","revision":"rev1","licence":"CC BY-SA 4.0","files":[{{"name":"model.safetensors","size":%d,"sha256":"%s"}},{{"name":"config.json","size":%d,"sha256":"%s"}},{{"name":"tokenizer.json","size":%d,"sha256":"%s"}}]}}` +
		`]}}`,
		r.sf_size, r.sf_sha, len(TINY_GPT2_CFG_JSON), r.cfg_sha, len(TINY_GPT2_TOK_JSON), r.tok_sha,
		r.sf_size, r.sf_sha, len(TINY_GPT2_CFG_JSON), r.cfg_sha, len(TINY_GPT2_TOK_JSON), r.tok_sha,
	)
	defer delete(manifest)
	return os.write_entire_file(path, transmute([]u8)manifest) == nil
}

@(private = "file")
plan_has_rel :: proc(plan: ^Clean_Plan, rel: string) -> (Clean_Item, bool) {
	for it in plan.items {
		if it.rel_path == rel {
			return it, true
		}
	}
	return {}, false
}

@(private = "file")
score_tiny_model :: proc(t: ^testing.T, ad: model.Adapter, model_dir: string) -> [2]f32 {
	h, err := ad.open(model_dir, context.allocator)
	testing.expect_value(t, err, model.Error.None)
	if err != .None {
		return {}
	}
	defer ad.close(h)

	cands := [2]string{"x", "y"}
	out: [2]model.Score
	cancel: u32 = 0
	req := model.Request{
		left       = "x",
		right      = "",
		reading    = "xy",
		candidates = cands[:],
		deadline   = time.tick_add(time.tick_now(), 10 * time.Second),
	}
	st := ad.score(h, req, &cancel, out[:])
	testing.expect_value(t, st, model.Status.Done)
	return {out[0].log_prob, out[1].log_prob}
}

@(test)
test_clean_verified_sources_scores_unchanged_and_redownload :: proc(t: ^testing.T) {
	tmp, terr := os.make_directory_temp("", "konbu-clean-ok-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp)
		delete(tmp)
	}

	repo_dir, _ := filepath.join({tmp, "repo"}, context.allocator)
	models_dir, _ := filepath.join({tmp, "models"}, context.allocator)
	manifest_path, _ := filepath.join({tmp, "manifest.json"}, context.allocator)
	defer { delete(repo_dir); delete(models_dir); delete(manifest_path) }
	testing.expect(t, os.make_directory(repo_dir) == nil, "mkdir repo")
	testing.expect(t, os.make_directory(models_dir) == nil, "mkdir models")

	repo := setup_tiny_gpt2_repo(t, repo_dir)
	defer destroy_tiny_gpt2_repo(&repo)
	testing.expect(t, write_two_model_manifest(manifest_path, repo), "write manifest")

	enc_repo, enc_repo_owned := strings.replace_all(repo_dir, " ", "%20", context.allocator)
	defer if enc_repo_owned {delete(enc_repo)}
	base_url := fmt.aprintf("file://%s", enc_repo)
	defer delete(base_url)

	for nm in ([2]string{"genmai-90M", "genmai-310M"}) {
		res := fetch_model(Fetch_Options{
			model_name    = nm,
			out_dir       = models_dir,
			manifest_path = manifest_path,
			base_url      = base_url,
		})
		defer delete(res.err_msg)
		testing.expect(t, res.ok, res.err_msg)
	}

	dir90, _ := filepath.join({models_dir, "genmai-90M"}, context.allocator)
	dir310, _ := filepath.join({models_dir, "genmai-310M"}, context.allocator)
	defer { delete(dir90); delete(dir310) }

	// Capture CPU (Accelerate & Plain fallback) scores before cleanup.
	acc_before_90 := score_tiny_model(t, gpt2.accelerate_adapter(), dir90)
	pln_before_90 := score_tiny_model(t, gpt2.plain_adapter(), dir90)
	acc_before_310 := score_tiny_model(t, gpt2.accelerate_adapter(), dir310)

	// 1. Dry-run plan lists verified source files of both models, never their weights.
	plan := plan_clean(Clean_Options{
		models_dir    = models_dir,
		manifest_path = manifest_path,
		chosen_model  = "genmai-90M",
	})
	defer destroy_clean_plan(&plan)
	testing.expect(t, plan.ok, plan.err_msg)
	testing.expect_value(t, len(plan.items), 6)

	for nm in ([2]string{"genmai-90M", "genmai-310M"}) {
		w_rel := fmt.tprintf("%s/konbu.weights", nm)
		_, has_w := plan_has_rel(&plan, w_rel)
		testing.expect(t, !has_w, "general clean never lists installed manifest weights")
		for fn in ([3]string{"model.safetensors", "config.json", "tokenizer.json"}) {
			rel := fmt.tprintf("%s/source/%s", nm, fn)
			it, ok := plan_has_rel(&plan, rel)
			testing.expect(t, ok, rel)
			testing.expect_value(t, it.reason, Clean_Reason.Verified_Model_Source)
			testing.expect(t, it.size > 0, "positive file size")
		}
	}

	// Dry run must delete nothing.
	sf90, _ := filepath.join({dir90, "source", "model.safetensors"}, context.allocator)
	defer delete(sf90)
	testing.expect(t, os.exists(sf90), "dry run keeps source file")

	// 2. Execute deletes exact planned list.
	dres := execute_clean(&plan)
	defer destroy_clean_delete_result(&dres)
	testing.expect(t, dres.ok, "execute_clean succeeded")
	testing.expect_value(t, dres.deleted_count, 6)
	testing.expect_value(t, dres.deleted_bytes, plan.total_bytes)
	testing.expect(t, !os.exists(sf90), "verified source file deleted")

	// 3. Both models still open and produce identical scores on Accelerate & Plain CPU fallback.
	acc_after_90 := score_tiny_model(t, gpt2.accelerate_adapter(), dir90)
	pln_after_90 := score_tiny_model(t, gpt2.plain_adapter(), dir90)
	acc_after_310 := score_tiny_model(t, gpt2.accelerate_adapter(), dir310)
	testing.expect_value(t, acc_after_90, acc_before_90)
	testing.expect_value(t, pln_after_90, pln_before_90)
	testing.expect_value(t, acc_after_310, acc_before_310)

	// 4. Subsequent plan is empty.
	plan2 := plan_clean(Clean_Options{
		models_dir    = models_dir,
		manifest_path = manifest_path,
		chosen_model  = "genmai-90M",
	})
	defer destroy_clean_plan(&plan2)
	testing.expect(t, plan2.ok && len(plan2.items) == 0, "nothing left to clean")

	// 5. Re-downloading after cleaning works cleanly.
	re_res := fetch_model(Fetch_Options{
		model_name    = "genmai-90M",
		out_dir       = models_dir,
		manifest_path = manifest_path,
		base_url      = base_url,
	})
	defer delete(re_res.err_msg)
	testing.expect(t, re_res.ok, re_res.err_msg)
	testing.expect(t, os.exists(sf90), "re-download restores source file")
	testing.expect(t, model_installed(models_dir, "genmai-90M", gpt2.ADAPTER_NAME), "model installed after re-download")
}

@(test)
test_clean_damaged_weights_keeps_sources :: proc(t: ^testing.T) {
	tmp, terr := os.make_directory_temp("", "konbu-clean-dmg-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp)
		delete(tmp)
	}

	repo_dir, _ := filepath.join({tmp, "repo"}, context.allocator)
	models_dir, _ := filepath.join({tmp, "models"}, context.allocator)
	manifest_path, _ := filepath.join({tmp, "manifest.json"}, context.allocator)
	defer { delete(repo_dir); delete(models_dir); delete(manifest_path) }
	testing.expect(t, os.make_directory(repo_dir) == nil, "mkdir repo")
	testing.expect(t, os.make_directory(models_dir) == nil, "mkdir models")

	repo := setup_tiny_gpt2_repo(t, repo_dir)
	defer destroy_tiny_gpt2_repo(&repo)
	testing.expect(t, write_tiny_gpt2_manifest(manifest_path, "genmai-90M", repo), "write manifest")

	enc_repo, enc_repo_owned := strings.replace_all(repo_dir, " ", "%20", context.allocator)
	defer if enc_repo_owned {delete(enc_repo)}
	base_url := fmt.aprintf("file://%s", enc_repo)
	defer delete(base_url)

	res := fetch_model(Fetch_Options{
		model_name    = "genmai-90M",
		out_dir       = models_dir,
		manifest_path = manifest_path,
		base_url      = base_url,
	})
	defer delete(res.err_msg)
	testing.expect(t, res.ok, res.err_msg)

	wpath, _ := filepath.join({models_dir, "genmai-90M", "konbu.weights"}, context.allocator)
	sfpath, _ := filepath.join({models_dir, "genmai-90M", "source", "model.safetensors"}, context.allocator)
	defer { delete(wpath); delete(sfpath) }

	orig_weights, rerr := os.read_entire_file_from_path(wpath, context.allocator)
	testing.expect(t, rerr == nil, "read original weights")
	defer delete(orig_weights)

	// Case 1: Truncated konbu.weights -> sources stay.
	testing.expect(t, os.write_entire_file(wpath, orig_weights[:1024]) == nil, "truncate weights")
	{
		p := plan_clean(Clean_Options{models_dir = models_dir, manifest_path = manifest_path, chosen_model = "genmai-90M"})
		defer destroy_clean_plan(&p)
		testing.expect(t, p.ok && len(p.items) == 0, "truncated weights keeps sources")
		testing.expect(t, len(p.skips) == 1, "skip reason recorded")
	}

	// Case 2: Corrupted magic -> sources stay.
	bad_magic := make([]u8, len(orig_weights))
	defer delete(bad_magic)
	copy(bad_magic, orig_weights)
	bad_magic[0] = 'X'
	testing.expect(t, os.write_entire_file(wpath, bad_magic) == nil, "corrupt magic")
	{
		p := plan_clean(Clean_Options{models_dir = models_dir, manifest_path = manifest_path, chosen_model = "genmai-90M"})
		defer destroy_clean_plan(&p)
		testing.expect(t, p.ok && len(p.items) == 0, "bad magic keeps sources")
	}

	// Case 3: Mismatched source_sha256 in header -> sources stay.
	bad_sha := make([]u8, len(orig_weights))
	defer delete(bad_sha)
	copy(bad_sha, orig_weights)
	bad_sha[112] ~= 0xFF
	testing.expect(t, os.write_entire_file(wpath, bad_sha) == nil, "corrupt source_sha256")
	{
		p := plan_clean(Clean_Options{models_dir = models_dir, manifest_path = manifest_path, chosen_model = "genmai-90M"})
		defer destroy_clean_plan(&p)
		testing.expect(t, p.ok && len(p.items) == 0, "mismatched source_sha256 keeps sources")
	}

	// Case 4: Missing konbu.weights -> sources stay, while stale staging is still cleaned.
	testing.expect(t, os.remove(wpath) == nil, "remove weights")
	stale_dir, _ := filepath.join({models_dir, "genmai-90M", ".staging-dead-1"}, context.allocator)
	stale_file, _ := filepath.join({stale_dir, "partial.bin"}, context.allocator)
	defer { delete(stale_dir); delete(stale_file) }
	testing.expect(t, mkdir_p(stale_dir), "mkdir stale")
	testing.expect(t, os.write_entire_file(stale_file, transmute([]u8)string("partial")) == nil, "write stale")
	{
		p := plan_clean(Clean_Options{models_dir = models_dir, manifest_path = manifest_path, chosen_model = "genmai-90M"})
		defer destroy_clean_plan(&p)
		testing.expect(t, p.ok, p.err_msg)
		testing.expect_value(t, len(p.items), 1)
		_, has_sf := plan_has_rel(&p, "genmai-90M/source/model.safetensors")
		_, has_st := plan_has_rel(&p, "genmai-90M/.staging-dead-1/partial.bin")
		testing.expect(t, !has_sf && has_st, "only stale leftover listed when weights missing")
		d := execute_clean(&p)
		defer destroy_clean_delete_result(&d)
		testing.expect(t, d.ok && os.exists(sfpath) && !os.exists(stale_file), "source preserved, stale deleted")
	}
}

@(test)
test_clean_retired_protected_and_non_konbu_files :: proc(t: ^testing.T) {
	tmp, terr := os.make_directory_temp("", "konbu-clean-ret-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp)
		delete(tmp)
	}

	models_dir, _ := filepath.join({tmp, "models"}, context.allocator)
	defer delete(models_dir)
	testing.expect(t, mkdir_p(models_dir), "mkdir models")

	write_f :: proc(t: ^testing.T, base, rel, body: string) -> string {
		full, _ := filepath.join({base, rel}, context.allocator)
		testing.expect(t, mkdir_p(filepath.dir(full)), rel)
		testing.expect(t, os.write_entire_file(full, transmute([]u8)body) == nil, rel)
		return full
	}

	// Retired models: konbu-created files (should be listed) + licence/user files (must NEVER be listed).
	zenz_w := write_f(t, models_dir, "zenz-v3.5-xsmall/konbu.weights", "old-zenz-weights")
	zenz_sf := write_f(t, models_dir, "zenz-v3.5-xsmall/source/model.safetensors", "old-zenz-sf")
	zenz_voc := write_f(t, models_dir, "zenz-v3.5-xsmall/source/vocab.json", "{}")
	zenz_mrg := write_f(t, models_dir, "zenz-v3.5-xsmall/source/merges.txt", "a b\n")
	zenz_user := write_f(t, models_dir, "zenz-v3.5-xsmall/user-notes.txt", "keep me")
	naga_w := write_f(t, models_dir, "nagamochi-v1-stage2/konbu.weights", "old-naga-weights")
	naga_sf := write_f(t, models_dir, "nagamochi-v1-stage2/source/model.safetensors", "old-naga-sf")
	naga_py := write_f(t, models_dir, "nagamochi-v1-stage2/source/modeling_rwkv7.py", "# py")
	naga_lic := write_f(t, models_dir, "nagamochi-v1-stage2/source/LICENSE", "Apache 2.0")
	naga_notice := write_f(t, models_dir, "nagamochi-v1-stage2/NOTICE.txt", "Notice text")

	// Protected non-konbu / settings / licence files in models_dir.
	settings_copy := write_f(t, models_dir, "settings.json", `{"model":"genmai-90M"}`)
	top_lic := write_f(t, models_dir, "CC-BY-SA-4.0.txt", "licence text")
	other_dir_file := write_f(t, models_dir, "third-party-gguf/model.gguf", "do not touch")
	defer {
		delete(zenz_w); delete(zenz_sf); delete(zenz_voc); delete(zenz_mrg); delete(zenz_user)
		delete(naga_w); delete(naga_sf); delete(naga_py); delete(naga_lic); delete(naga_notice)
		delete(settings_copy); delete(top_lic); delete(other_dir_file)
	}

	plan := plan_clean(Clean_Options{
		models_dir    = models_dir,
		manifest_path = "models/models.json",
		chosen_model  = "genmai-90M",
	})
	defer destroy_clean_plan(&plan)
	testing.expect(t, plan.ok, plan.err_msg)
	testing.expect_value(t, len(plan.items), 7)

	for expected in ([7]string{
		"nagamochi-v1-stage2/konbu.weights",
		"nagamochi-v1-stage2/source/model.safetensors",
		"nagamochi-v1-stage2/source/modeling_rwkv7.py",
		"zenz-v3.5-xsmall/konbu.weights",
		"zenz-v3.5-xsmall/source/merges.txt",
		"zenz-v3.5-xsmall/source/model.safetensors",
		"zenz-v3.5-xsmall/source/vocab.json",
	}) {
		it, ok := plan_has_rel(&plan, expected)
		testing.expect(t, ok, expected)
		testing.expect_value(t, it.reason, Clean_Reason.Retired_Model_File)
	}

	// Execute and verify ONLY those 7 retired konbu files were deleted; licences, settings, user files survive.
	dres := execute_clean(&plan)
	defer destroy_clean_delete_result(&dres)
	testing.expect(t, dres.ok && dres.deleted_count == 7, "deleted exact 7 retired konbu files")
	testing.expect(t, !os.exists(zenz_w) && !os.exists(zenz_sf) && !os.exists(naga_w) && !os.exists(naga_sf), "retired files gone")
	testing.expect(t, os.exists(zenz_user), "user file in retired dir preserved")
	testing.expect(t, os.exists(naga_lic), "LICENSE in retired dir preserved")
	testing.expect(t, os.exists(naga_notice), "NOTICE in retired dir preserved")
	testing.expect(t, os.exists(settings_copy), "settings.json preserved")
	testing.expect(t, os.exists(top_lic), "CC-BY-SA-4.0.txt preserved")
	testing.expect(t, os.exists(other_dir_file), "non-konbu directory preserved")
}

@(test)
test_clean_named_unused_model_and_guards :: proc(t: ^testing.T) {
	tmp, terr := os.make_directory_temp("", "konbu-clean-named-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp)
		delete(tmp)
	}

	repo_dir, _ := filepath.join({tmp, "repo"}, context.allocator)
	models_dir, _ := filepath.join({tmp, "models"}, context.allocator)
	manifest_path, _ := filepath.join({tmp, "manifest.json"}, context.allocator)
	defer { delete(repo_dir); delete(models_dir); delete(manifest_path) }
	testing.expect(t, mkdir_p(repo_dir) && mkdir_p(models_dir), "mkdirs")

	repo := setup_tiny_gpt2_repo(t, repo_dir)
	defer destroy_tiny_gpt2_repo(&repo)
	testing.expect(t, write_two_model_manifest(manifest_path, repo), "write manifest")

	enc_repo, enc_repo_owned := strings.replace_all(repo_dir, " ", "%20", context.allocator)
	defer if enc_repo_owned {delete(enc_repo)}
	base_url := fmt.aprintf("file://%s", enc_repo)
	defer delete(base_url)

	for nm in ([2]string{"genmai-90M", "genmai-310M"}) {
		r := fetch_model(Fetch_Options{model_name = nm, out_dir = models_dir, manifest_path = manifest_path, base_url = base_url})
		defer delete(r.err_msg)
		testing.expect(t, r.ok, r.err_msg)
	}

	// 1. Named deletion refuses chosen model.
	p_chosen := plan_clean(Clean_Options{
		models_dir    = models_dir,
		manifest_path = manifest_path,
		chosen_model  = "genmai-90M",
		named_model   = "genmai-90M",
	})
	defer destroy_clean_plan(&p_chosen)
	testing.expect(t, !p_chosen.ok && strings.contains(p_chosen.err_msg, "chosen"), "refuses chosen model")

	// 2. Named deletion refuses path traversal and unknown names.
	for bad in ([3]string{"../settings.json", "/etc/passwd", "not-a-konbu-model"}) {
		pb := plan_clean(Clean_Options{
			models_dir    = models_dir,
			manifest_path = manifest_path,
			chosen_model  = "genmai-90M",
			named_model   = bad,
		})
		testing.expect(t, !pb.ok, bad)
		destroy_clean_plan(&pb)
	}

	// 3. Named deletion of non-chosen model works ONLY when not open.
	dir310, _ := filepath.join({models_dir, "genmai-310M"}, context.allocator)
	defer delete(dir310)
	w310, werr := gpt2.open_weights(dir310, context.allocator)
	testing.expect_value(t, werr, model.Error.None)

	p_open := plan_clean(Clean_Options{
		models_dir    = models_dir,
		manifest_path = manifest_path,
		chosen_model  = "genmai-90M",
		named_model   = "genmai-310M",
	})
	testing.expect(t, p_open.ok && len(p_open.items) == 0 && len(p_open.skips) == 1, "open model skipped during plan")
	destroy_clean_plan(&p_open)

	// Close the model -> now plan lists genmai-310M weights + sources. The second descriptor stands for
	// a process forked while the model was open: it must not keep the weights locked.
	shared := posix.dup(w310.lock_fd)
	testing.expect(t, shared >= 0)
	defer posix.close(shared)
	gpt2.close_weights(&w310)
	p_named := plan_clean(Clean_Options{
		models_dir    = models_dir,
		manifest_path = manifest_path,
		chosen_model  = "genmai-90M",
		named_model   = "genmai-310M",
	})
	defer destroy_clean_plan(&p_named)
	testing.expect(t, p_named.ok, p_named.err_msg)
	testing.expect_value(t, len(p_named.items), 4)
	w_it, has_w := plan_has_rel(&p_named, "genmai-310M/konbu.weights")
	testing.expect(t, has_w && w_it.is_weights && w_it.reason == .Named_Unused_Model_File, "named model weights listed")

	// TOCTOU: re-open weights AFTER plan_clean and BEFORE execute_clean -> NOTHING deleted (neither sources nor weights)!
	w310_2, werr2 := gpt2.open_weights(dir310, context.allocator)
	testing.expect_value(t, werr2, model.Error.None)
	dres_open := execute_clean(&p_named)
	testing.expect(t, !dres_open.ok && len(dres_open.failures) == 4, "TOCTOU open model refuses all planned files")
	testing.expect_value(t, dres_open.deleted_count, 0)
	w310_path, _ := filepath.join({dir310, "konbu.weights"}, context.allocator)
	sf310_path, _ := filepath.join({dir310, "source", "model.safetensors"}, context.allocator)
	defer { delete(w310_path); delete(sf310_path) }
	testing.expect(t, os.exists(w310_path), "open weights preserved on TOCTOU")
	testing.expect(t, os.exists(sf310_path), "source files preserved on TOCTOU when model opened")
	destroy_clean_delete_result(&dres_open)
	gpt2.close_weights(&w310_2)

	// Now re-plan and delete genmai-310M cleanly; genmai-90M stays untouched.
	p_named2 := plan_clean(Clean_Options{
		models_dir    = models_dir,
		manifest_path = manifest_path,
		chosen_model  = "genmai-90M",
		named_model   = "genmai-310M",
	})
	defer destroy_clean_plan(&p_named2)
	dres2 := execute_clean(&p_named2)
	defer destroy_clean_delete_result(&dres2)
	testing.expect(t, dres2.ok && !os.exists(w310_path), "named unused model deleted after close")
	testing.expect(t, model_installed(models_dir, "genmai-90M", gpt2.ADAPTER_NAME), "chosen model still installed")
}

@(test)
test_clean_active_download_left_alone_and_stale_cleaned :: proc(t: ^testing.T) {
	tmp, terr := os.make_directory_temp("", "konbu-clean-dl-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp)
		delete(tmp)
	}

	repo_dir, _ := filepath.join({tmp, "repo"}, context.allocator)
	models_dir, _ := filepath.join({tmp, "models"}, context.allocator)
	manifest_path, _ := filepath.join({tmp, "manifest.json"}, context.allocator)
	defer { delete(repo_dir); delete(models_dir); delete(manifest_path) }
	testing.expect(t, mkdir_p(repo_dir) && mkdir_p(models_dir), "mkdirs")

	repo := setup_tiny_gpt2_repo(t, repo_dir)
	defer destroy_tiny_gpt2_repo(&repo)
	testing.expect(t, write_tiny_gpt2_manifest(manifest_path, "genmai-90M", repo), "write manifest")

	enc_repo, enc_repo_owned := strings.replace_all(repo_dir, " ", "%20", context.allocator)
	defer if enc_repo_owned {delete(enc_repo)}
	base_url := fmt.aprintf("file://%s", enc_repo)
	defer delete(base_url)

	r := fetch_model(Fetch_Options{model_name = "genmai-90M", out_dir = models_dir, manifest_path = manifest_path, base_url = base_url})
	defer delete(r.err_msg)
	testing.expect(t, r.ok, r.err_msg)

	dir90, _ := filepath.join({models_dir, "genmai-90M"}, context.allocator)
	defer delete(dir90)

	// Acquire an active locked staging handle simulating a live download.
	st, stok := create_locked_staging(dir90, context.allocator)
	testing.expect(t, stok, "create locked staging")
	staged_f, _ := filepath.join({st.dir, "in_progress.tmp"}, context.allocator)
	defer delete(staged_f)
	testing.expect(t, os.write_entire_file(staged_f, transmute([]u8)string("live")) == nil, "write active staged file")

	p_live := plan_clean(Clean_Options{models_dir = models_dir, manifest_path = manifest_path, chosen_model = "genmai-90M"})
	testing.expect(t, p_live.ok && len(p_live.items) == 0 && len(p_live.skips) == 1, "active download skips entire model dir")
	destroy_clean_plan(&p_live)
	testing.expect(t, os.exists(staged_f), "active staged file untouched")

	// Release the active lock (simulating crash/leftover by leaving an empty staging dir + unlocked lock).
	destroy_locked_staging(&st)
	empty_st, _ := filepath.join({dir90, ".staging-crashed-empty"}, context.allocator)
	stale_lock, _ := filepath.join({dir90, ".staging-crashed-empty.lock"}, context.allocator)
	defer { delete(empty_st); delete(stale_lock) }
	testing.expect(t, mkdir_p(empty_st), "mkdir empty stale")
	testing.expect(t, os.write_entire_file(stale_lock, transmute([]u8)string("")) == nil, "write stale lock")

	p_stale := plan_clean(Clean_Options{models_dir = models_dir, manifest_path = manifest_path, chosen_model = "genmai-90M"})
	defer destroy_clean_plan(&p_stale)
	testing.expect(t, p_stale.ok, p_stale.err_msg)
	it_dir, has_dir := plan_has_rel(&p_stale, "genmai-90M/.staging-crashed-empty")
	it_lock, has_lock := plan_has_rel(&p_stale, "genmai-90M/.staging-crashed-empty.lock")
	testing.expect(t, has_dir && it_dir.is_dir && it_dir.reason == .Stale_Download_Leftover, "empty stale dir listed")
	testing.expect(t, has_lock && !it_lock.is_dir && it_lock.reason == .Stale_Download_Leftover, "stale lock listed")

	dres := execute_clean(&p_stale)
	defer destroy_clean_delete_result(&dres)
	testing.expect(t, dres.ok, "cleaned stale leftovers + verified sources")
	testing.expect(t, !os.exists(empty_st) && !os.exists(stale_lock), "stale dir and lock removed")
}

@(test)
test_clean_symlinks_never_followed_and_outside_untouched :: proc(t: ^testing.T) {
	tmp, terr := os.make_directory_temp("", "konbu-clean-sym-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp)
		delete(tmp)
	}

	outside_dir, _ := filepath.join({tmp, "outside"}, context.allocator)
	models_dir, _ := filepath.join({tmp, "models"}, context.allocator)
	defer { delete(outside_dir); delete(models_dir) }
	testing.expect(t, mkdir_p(outside_dir) && mkdir_p(models_dir), "mkdirs")

	secret_w, _ := filepath.join({outside_dir, "konbu.weights"}, context.allocator)
	secret_sf, _ := filepath.join({outside_dir, "model.safetensors"}, context.allocator)
	defer { delete(secret_w); delete(secret_sf) }
	testing.expect(t, os.write_entire_file(secret_w, transmute([]u8)string("SECRET-W")) == nil, "write secret_w")
	testing.expect(t, os.write_entire_file(secret_sf, transmute([]u8)string("SECRET-SF")) == nil, "write secret_sf")

	make_symlink :: proc(target, link_path: string) -> bool {
		ct, _ := strings.clone_to_cstring(target)
		cl, _ := strings.clone_to_cstring(link_path)
		defer { delete(ct); delete(cl) }
		return posix.symlink(ct, cl) == .OK
	}

	// 1. Symlinked retired model directory -> must NOT follow or delete.
	sym_ret, _ := filepath.join({models_dir, "zenz-v3.5-xsmall"}, context.allocator)
	defer delete(sym_ret)
	testing.expect(t, make_symlink(outside_dir, sym_ret), "symlink retired model dir")

	// 2. Real retired model dir containing symlinked source dir and symlinked konbu.weights.
	naga_dir, _ := filepath.join({models_dir, "nagamochi-v1-stage2"}, context.allocator)
	naga_src_link, _ := filepath.join({naga_dir, "source"}, context.allocator)
	naga_w_link, _ := filepath.join({naga_dir, "konbu.weights"}, context.allocator)
	naga_st_link, _ := filepath.join({naga_dir, ".staging-sym"}, context.allocator)
	defer { delete(naga_dir); delete(naga_src_link); delete(naga_w_link); delete(naga_st_link) }
	testing.expect(t, mkdir_p(naga_dir), "mkdir naga")
	testing.expect(t, make_symlink(outside_dir, naga_src_link), "symlink source")
	testing.expect(t, make_symlink(secret_w, naga_w_link), "symlink weights")
	testing.expect(t, make_symlink(outside_dir, naga_st_link), "symlink staging")

	plan := plan_clean(Clean_Options{
		models_dir    = models_dir,
		manifest_path = "models/models.json",
		chosen_model  = "genmai-90M",
	})
	defer destroy_clean_plan(&plan)
	testing.expect(t, plan.ok && len(plan.items) == 0, "zero symlinked files listed")
	testing.expect(t, os.exists(secret_w) && os.exists(secret_sf), "outside targets completely untouched")

	// 3. Symlinked models_dir itself is refused outright.
	sym_models, _ := filepath.join({tmp, "models_link"}, context.allocator)
	defer delete(sym_models)
	testing.expect(t, make_symlink(outside_dir, sym_models), "symlink models_dir")
	p_sym_md := plan_clean(Clean_Options{
		models_dir    = sym_models,
		manifest_path = "models/models.json",
		chosen_model  = "genmai-90M",
	})
	defer destroy_clean_plan(&p_sym_md)
	testing.expect(t, !p_sym_md.ok && strings.contains(p_sym_md.err_msg, "symlink"), "refuses symlinked models_dir")
	testing.expect(t, os.exists(secret_w) && os.exists(secret_sf), "outside targets still untouched")
}

@(test)
test_clean_partial_failure_leaves_installed_model_usable :: proc(t: ^testing.T) {
	tmp, terr := os.make_directory_temp("", "konbu-clean-fail-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp)
		delete(tmp)
	}

	repo_dir, _ := filepath.join({tmp, "repo"}, context.allocator)
	models_dir, _ := filepath.join({tmp, "models"}, context.allocator)
	manifest_path, _ := filepath.join({tmp, "manifest.json"}, context.allocator)
	defer { delete(repo_dir); delete(models_dir); delete(manifest_path) }
	testing.expect(t, mkdir_p(repo_dir) && mkdir_p(models_dir), "mkdirs")

	repo := setup_tiny_gpt2_repo(t, repo_dir)
	defer destroy_tiny_gpt2_repo(&repo)
	testing.expect(t, write_tiny_gpt2_manifest(manifest_path, "genmai-90M", repo), "write manifest")

	enc_repo, enc_repo_owned := strings.replace_all(repo_dir, " ", "%20", context.allocator)
	defer if enc_repo_owned {delete(enc_repo)}
	base_url := fmt.aprintf("file://%s", enc_repo)
	defer delete(base_url)

	r := fetch_model(Fetch_Options{model_name = "genmai-90M", out_dir = models_dir, manifest_path = manifest_path, base_url = base_url})
	defer delete(r.err_msg)
	testing.expect(t, r.ok, r.err_msg)

	// Also plant a retired file that CAN be deleted so we test partial failure in the middle.
	zenz_dir, _ := filepath.join({models_dir, "zenz-v3.5-xsmall"}, context.allocator)
	zenz_w, _ := filepath.join({zenz_dir, "konbu.weights"}, context.allocator)
	defer { delete(zenz_dir); delete(zenz_w) }
	testing.expect(t, mkdir_p(zenz_dir), "mkdir zenz")
	testing.expect(t, os.write_entire_file(zenz_w, transmute([]u8)string("retired")) == nil, "write zenz")

	dir90, _ := filepath.join({models_dir, "genmai-90M"}, context.allocator)
	src90, _ := filepath.join({dir90, "source"}, context.allocator)
	defer { delete(dir90); delete(src90) }

	before := score_tiny_model(t, gpt2.accelerate_adapter(), dir90)

	plan := plan_clean(Clean_Options{
		models_dir    = models_dir,
		manifest_path = manifest_path,
		chosen_model  = "genmai-90M",
	})
	defer destroy_clean_plan(&plan)
	testing.expect(t, plan.ok && len(plan.items) == 4, "3 sources + 1 retired")

	// Make genmai-90M/source read-only so unlinking its files fails mid-run.
	csrc, _ := strings.clone_to_cstring(src90)
	defer {
		_ = posix.chmod(csrc, {.IRUSR, .IWUSR, .IXUSR})
		delete(csrc)
	}
	testing.expect(t, posix.chmod(csrc, {.IRUSR, .IXUSR}) == .OK, "chmod 0500 source")

	dres := execute_clean(&plan)
	defer destroy_clean_delete_result(&dres)
	testing.expect(t, !dres.ok, "partial failure reports !ok")
	testing.expect(t, len(dres.failures) == 3, "all 3 read-only source unlinks reported")
	testing.expect(t, dres.deleted_count == 1 && !os.exists(zenz_w), "retired file still deleted cleanly")

	// Installed model remains 100% usable with identical scores!
	after := score_tiny_model(t, gpt2.accelerate_adapter(), dir90)
	testing.expect_value(t, after, before)
}

@(test)
test_read_chosen_model_from_settings :: proc(t: ^testing.T) {
	tmp, terr := os.make_directory_temp("", "konbu-clean-set-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp)
		delete(tmp)
	}
	sp, _ := filepath.join({tmp, "settings.json"}, context.allocator)
	defer delete(sp)

	// Missing -> genmai-90M
	m0 := read_chosen_model_from_settings(sp)
	testing.expect_value(t, m0, "genmai-90M")
	delete(m0)

	// Explicit genmai-310M
	testing.expect(t, os.write_entire_file(sp, transmute([]u8)string(`{"model":"genmai-310M"}`)) == nil, "write 310M")
	m1 := read_chosen_model_from_settings(sp)
	testing.expect_value(t, m1, "genmai-310M")
	delete(m1)

	// Explicit none
	testing.expect(t, os.write_entire_file(sp, transmute([]u8)string(`{"model":"none"}`)) == nil, "write none")
	m2 := read_chosen_model_from_settings(sp)
	testing.expect_value(t, m2, "none")
	delete(m2)

	// Retired zenz -> migrates to genmai-90M
	testing.expect(t, os.write_entire_file(sp, transmute([]u8)string(`{"model":"zenz-v3.5-xsmall"}`)) == nil, "write retired")
	m3 := read_chosen_model_from_settings(sp)
	testing.expect_value(t, m3, "genmai-90M")
	delete(m3)

	// Broken JSON -> safe default genmai-90M
	testing.expect(t, os.write_entire_file(sp, transmute([]u8)string(`{broken`)) == nil, "write broken")
	m4 := read_chosen_model_from_settings(sp)
	testing.expect_value(t, m4, "genmai-90M")
	delete(m4)
}

@(test)
test_clean_toctou_symlink_intermediate_folders_and_open_model :: proc(t: ^testing.T) {
	tmp, terr := os.make_directory_temp("", "konbu-clean-toctou-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp)
		delete(tmp)
	}

	make_symlink :: proc(target, link_path: string) -> bool {
		ct, _ := strings.clone_to_cstring(target)
		cl, _ := strings.clone_to_cstring(link_path)
		defer { delete(ct); delete(cl) }
		return posix.symlink(ct, cl) == .OK
	}

	repo_dir, _ := filepath.join({tmp, "repo"}, context.allocator)
	models_dir, _ := filepath.join({tmp, "models"}, context.allocator)
	outside_dir, _ := filepath.join({tmp, "outside"}, context.allocator)
	manifest_path, _ := filepath.join({tmp, "manifest.json"}, context.allocator)
	defer { delete(repo_dir); delete(models_dir); delete(outside_dir); delete(manifest_path) }
	testing.expect(t, mkdir_p(repo_dir) && mkdir_p(models_dir) && mkdir_p(outside_dir), "mkdirs")

	repo := setup_tiny_gpt2_repo(t, repo_dir)
	defer destroy_tiny_gpt2_repo(&repo)
	testing.expect(t, write_two_model_manifest(manifest_path, repo), "write manifest")

	enc_repo, enc_repo_owned := strings.replace_all(repo_dir, " ", "%20", context.allocator)
	defer if enc_repo_owned {delete(enc_repo)}
	base_url := fmt.aprintf("file://%s", enc_repo)
	defer delete(base_url)

	for nm in ([2]string{"genmai-90M", "genmai-310M"}) {
		r := fetch_model(Fetch_Options{model_name = nm, out_dir = models_dir, manifest_path = manifest_path, base_url = base_url})
		defer delete(r.err_msg)
		testing.expect(t, r.ok, r.err_msg)
	}

	// Plant decoy files in outside_dir matching filenames inside source/ and .staging-*/sub/.
	out_sf, _ := filepath.join({outside_dir, "model.safetensors"}, context.allocator)
	out_cfg, _ := filepath.join({outside_dir, "config.json"}, context.allocator)
	out_tok, _ := filepath.join({outside_dir, "tokenizer.json"}, context.allocator)
	out_part, _ := filepath.join({outside_dir, "part.bin"}, context.allocator)
	defer { delete(out_sf); delete(out_cfg); delete(out_tok); delete(out_part) }
	testing.expect(t, os.write_entire_file(out_sf, transmute([]u8)string("OUTSIDE-SF")) == nil, "write out_sf")
	testing.expect(t, os.write_entire_file(out_cfg, transmute([]u8)string("OUTSIDE-CFG")) == nil, "write out_cfg")
	testing.expect(t, os.write_entire_file(out_tok, transmute([]u8)string("OUTSIDE-TOK")) == nil, "write out_tok")
	testing.expect(t, os.write_entire_file(out_part, transmute([]u8)string("OUTSIDE-PART")) == nil, "write out_part")

	// Case 1 (S14 low 1): Replace intermediate `source/` and nested `.staging-dead/sub/` folders
	// with symlinks to outside_dir AFTER plan_clean and BEFORE execute_clean.
	dir90, _ := filepath.join({models_dir, "genmai-90M"}, context.allocator)
	src90, _ := filepath.join({dir90, "source"}, context.allocator)
	st_sub, _ := filepath.join({dir90, ".staging-dead", "sub"}, context.allocator)
	st_part, _ := filepath.join({st_sub, "part.bin"}, context.allocator)
	defer { delete(dir90); delete(src90); delete(st_sub); delete(st_part) }
	testing.expect(t, mkdir_p(st_sub), "mkdir nested staging sub")
	testing.expect(t, os.write_entire_file(st_part, transmute([]u8)string("stale-part")) == nil, "write st_part")

	p_sym := plan_clean(Clean_Options{
		models_dir    = models_dir,
		manifest_path = manifest_path,
		chosen_model  = "genmai-90M",
	})
	defer destroy_clean_plan(&p_sym)
	testing.expect(t, p_sym.ok, p_sym.err_msg)

	// Swap real `genmai-90M/source` and `genmai-90M/.staging-dead/sub` for symlinks to outside_dir.
	testing.expect(t, os.remove_all(src90) == nil, "remove real source dir")
	testing.expect(t, make_symlink(outside_dir, src90), "replace source with symlink")
	testing.expect(t, os.remove_all(st_sub) == nil, "remove real nested staging sub")
	testing.expect(t, make_symlink(outside_dir, st_sub), "replace nested staging sub with symlink")

	dres_sym := execute_clean(&p_sym)
	defer destroy_clean_delete_result(&dres_sym)
	testing.expect(t, !dres_sym.ok, "symlinked intermediate folders must fail execute_clean")
	// All 4 items under genmai-90M (3 in source/ + 1 in .staging-dead/sub/) must fail with symlink error,
	// while outside_dir files remain completely untouched!
	sym_fail_count := 0
	for f in dres_sym.failures {
		if strings.has_prefix(f.rel_path, "genmai-90M/") && strings.contains(f.err_msg, "symlink") {
			sym_fail_count += 1
		}
	}
	testing.expect_value(t, sym_fail_count, 4)
	testing.expect(t, os.exists(out_sf) && os.exists(out_cfg) && os.exists(out_tok) && os.exists(out_part), "outside files untouched")

	// Case 2 (S14 low 2): Open a model (holding LOCK_SH on konbu.weights) AFTER plan_clean and BEFORE
	// execute_clean for a named model that has source files, stale staging, and konbu.weights.
	// Every single file of that model must remain untouched (deleted_count == 0).
	dir310, _ := filepath.join({models_dir, "genmai-310M"}, context.allocator)
	src310, _ := filepath.join({dir310, "source"}, context.allocator)
	sf310, _ := filepath.join({src310, "model.safetensors"}, context.allocator)
	cfg310, _ := filepath.join({src310, "config.json"}, context.allocator)
	tok310, _ := filepath.join({src310, "tokenizer.json"}, context.allocator)
	w310_p, _ := filepath.join({dir310, "konbu.weights"}, context.allocator)
	st310_dir, _ := filepath.join({dir310, ".staging-old"}, context.allocator)
	st310_f, _ := filepath.join({st310_dir, "leftover.bin"}, context.allocator)
	defer {
		delete(dir310); delete(src310); delete(sf310); delete(cfg310)
		delete(tok310); delete(w310_p); delete(st310_dir); delete(st310_f)
	}
	// Restore genmai-310M sources if Case 1 deleted them (Case 1 ran general clean which deleted genmai-310M sources).
	r310 := fetch_model(Fetch_Options{model_name = "genmai-310M", out_dir = models_dir, manifest_path = manifest_path, base_url = base_url})
	defer delete(r310.err_msg)
	testing.expect(t, r310.ok, r310.err_msg)
	testing.expect(t, mkdir_p(st310_dir), "mkdir stale310")
	testing.expect(t, os.write_entire_file(st310_f, transmute([]u8)string("stale310")) == nil, "write stale310")

	p_310 := plan_clean(Clean_Options{
		models_dir    = models_dir,
		manifest_path = manifest_path,
		chosen_model  = "genmai-90M",
		named_model   = "genmai-310M",
	})
	defer destroy_clean_plan(&p_310)
	testing.expect(t, p_310.ok && len(p_310.items) == 5, "3 sources + 1 stale + 1 weights")

	// Open genmai-310M AFTER plan_clean and BEFORE execute_clean.
	w310, werr := gpt2.open_weights(dir310, context.allocator)
	testing.expect_value(t, werr, model.Error.None)
	dres_open := execute_clean(&p_310)
	gpt2.close_weights(&w310)
	defer destroy_clean_delete_result(&dres_open)

	testing.expect(t, !dres_open.ok, "opening model before execute_clean fails cleanly")
	testing.expect_value(t, dres_open.deleted_count, 0)
	testing.expect_value(t, len(dres_open.failures), 5)
	testing.expect(t, os.exists(sf310) && os.exists(cfg310) && os.exists(tok310), "all 3 sources untouched")
	testing.expect(t, os.exists(st310_f), "stale file untouched while model open")
	testing.expect(t, os.exists(w310_p), "weights untouched while model open")

	// Case 3 (S14 low 1): Replace models_dir itself with a symlink between plan_clean and execute_clean.
	models_alt, _ := filepath.join({tmp, "models_alt"}, context.allocator)
	models_bak, _ := filepath.join({tmp, "models_alt_bak"}, context.allocator)
	defer { delete(models_alt); delete(models_bak) }
	testing.expect(t, mkdir_p(models_alt), "mkdir models_alt")
	zenz_alt, _ := filepath.join({models_alt, "zenz-v3.5-xsmall"}, context.allocator)
	zenz_w_alt, _ := filepath.join({zenz_alt, "konbu.weights"}, context.allocator)
	defer { delete(zenz_alt); delete(zenz_w_alt) }
	testing.expect(t, mkdir_p(zenz_alt), "mkdir zenz_alt")
	testing.expect(t, os.write_entire_file(zenz_w_alt, transmute([]u8)string("retired")) == nil, "write zenz_w_alt")

	p_md := plan_clean(Clean_Options{
		models_dir    = models_alt,
		manifest_path = manifest_path,
		chosen_model  = "genmai-90M",
	})
	defer destroy_clean_plan(&p_md)
	testing.expect(t, p_md.ok && len(p_md.items) == 1, "planned retired weights")

	// Move models_alt aside and replace it with a symlink to a directory containing a matching outside file.
	out_zenz, _ := filepath.join({outside_dir, "zenz-v3.5-xsmall"}, context.allocator)
	out_zenz_w, _ := filepath.join({out_zenz, "konbu.weights"}, context.allocator)
	defer { delete(out_zenz); delete(out_zenz_w) }
	testing.expect(t, mkdir_p(out_zenz), "mkdir out_zenz")
	testing.expect(t, os.write_entire_file(out_zenz_w, transmute([]u8)string("OUTSIDE-ZENZ")) == nil, "write out_zenz_w")
	testing.expect(t, os.rename(models_alt, models_bak) == nil, "rename models_alt")
	testing.expect(t, make_symlink(outside_dir, models_alt), "replace models_alt with symlink")

	dres_md := execute_clean(&p_md)
	defer destroy_clean_delete_result(&dres_md)
	testing.expect(t, !dres_md.ok && dres_md.deleted_count == 0, "symlinked models_dir refuses deletion")
	testing.expect(t, os.exists(out_zenz_w), "outside target untouched when models_dir swapped for symlink")
}
