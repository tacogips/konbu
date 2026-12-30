#+test
package konbu_model

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"
import "core:time"

import "konbu:model"
import model_fetch "konbu:model/fetch"
import "konbu:model/gpt2"
import gpt2_metal "konbu:model/gpt2/metal"

@(test)
test_s14_cli_clean_dry_run_delete_and_metal_scores_unchanged :: proc(t: ^testing.T) {
	tmp, terr := os.make_directory_temp("", "konbu-cli-clean-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp)
		delete(tmp)
	}

	model_dir := create_tiny_gpt2_model_dir(t, tmp, "genmai-90M")
	defer delete(model_dir)
	manifest_path, _ := filepath.join({tmp, "gpt2_manifest.json"}, context.allocator)
	defer delete(manifest_path)

	// Plant a retired model and a licence file inside it.
	zenz_dir, _ := filepath.join({tmp, "zenz-v3.5-xsmall"}, context.allocator)
	zenz_w, _ := filepath.join({zenz_dir, "konbu.weights"}, context.allocator)
	zenz_lic, _ := filepath.join({zenz_dir, "LICENSE"}, context.allocator)
	defer { delete(zenz_dir); delete(zenz_w); delete(zenz_lic) }
	testing.expect(t, mkdir_p(zenz_dir), "mkdir zenz")
	testing.expect(t, os.write_entire_file(zenz_w, transmute([]u8)string("retired-weights")) == nil, "write zenz weights")
	testing.expect(t, os.write_entire_file(zenz_lic, transmute([]u8)string("licence")) == nil, "write zenz licence")

	// Score on both CPU Accelerate and Metal before cleanup.
	score_with :: proc(t: ^testing.T, ad: model.Adapter, dir: string) -> [2]f32 {
		h, err := ad.open(dir, context.allocator)
		testing.expect_value(t, err, model.Error.None)
		if err != .None {
			return {}
		}
		defer ad.close(h)
		cands := [2]string{"a", "b"}
		out: [2]model.Score
		cancel: u32 = 0
		req := model.Request{
			left       = "a",
			right      = "",
			reading    = "ab",
			candidates = cands[:],
			deadline   = time.tick_add(time.tick_now(), 10 * time.Second),
		}
		testing.expect_value(t, ad.score(h, req, &cancel, out[:]), model.Status.Done)
		return {out[0].log_prob, out[1].log_prob}
	}

	acc_before := score_with(t, gpt2.accelerate_adapter(), model_dir)
	mtl_before := score_with(t, gpt2_metal.adapter(), model_dir)

	sf_path, _ := filepath.join({model_dir, "source", "model.safetensors"}, context.allocator)
	w_path, _ := filepath.join({model_dir, "konbu.weights"}, context.allocator)
	defer { delete(sf_path); delete(w_path) }

	// 1. Dry-run returns 0 and deletes nothing.
	rc_dry := run_clean(model_fetch.Clean_Options{
		models_dir    = tmp,
		manifest_path = manifest_path,
		chosen_model  = "genmai-90M",
	}, do_delete = false)
	testing.expect_value(t, rc_dry, 0)
	testing.expect(t, os.exists(sf_path) && os.exists(zenz_w) && os.exists(zenz_lic), "dry run deletes nothing")

	// 2. Named chosen model returns non-zero and deletes nothing.
	rc_chosen := run_clean(model_fetch.Clean_Options{
		models_dir    = tmp,
		manifest_path = manifest_path,
		chosen_model  = "genmai-90M",
		named_model   = "genmai-90M",
	}, do_delete = true)
	testing.expect(t, rc_chosen != 0, "named chosen model refused")
	testing.expect(t, os.exists(w_path), "chosen weights untouched")

	// 3. --delete removes verified sources + retired weights, keeps chosen weights & licence.
	rc_del := run_clean(model_fetch.Clean_Options{
		models_dir    = tmp,
		manifest_path = manifest_path,
		chosen_model  = "genmai-90M",
	}, do_delete = true)
	testing.expect_value(t, rc_del, 0)
	testing.expect(t, !os.exists(sf_path) && !os.exists(zenz_w), "listed files deleted")
	testing.expect(t, os.exists(w_path) && os.exists(zenz_lic), "weights and licence preserved")

	// 4. Both CPU Accelerate and Metal still open and produce exact same scores.
	acc_after := score_with(t, gpt2.accelerate_adapter(), model_dir)
	mtl_after := score_with(t, gpt2_metal.adapter(), model_dir)
	testing.expect_value(t, acc_after, acc_before)
	testing.expect_value(t, mtl_after, mtl_before)

	// 5. Verify resolve_clean_defaults respects KONBU_HOME when --dir is omitted.
	prev_kh, had_kh := os.lookup_env("KONBU_HOME", context.allocator)
	defer {
		if had_kh {
			_ = os.set_env("KONBU_HOME", prev_kh)
			delete(prev_kh)
		} else {
			_ = os.unset_env("KONBU_HOME")
		}
	}
	_ = os.set_env("KONBU_HOME", tmp)
	md, mp, sp := resolve_clean_defaults("", manifest_path, "")
	defer { delete(md); delete(mp); delete(sp) }
	testing.expect(t, strings.has_prefix(md, tmp) && strings.has_suffix(md, "/models"), fmt.tprintf("unexpected models_dir %s", md))
	testing.expect(t, strings.has_prefix(sp, tmp) && strings.has_suffix(sp, "/settings.json"), fmt.tprintf("unexpected settings_path %s", sp))
}
