package model

import "core:fmt"
import "core:math"
import "core:strings"
import "core:sync"
import "core:time"

Conformance_Config :: struct {
	valid_dir:     string,
	missing_dir:   string,
	truncated_dir: string,
	wrong_dir:     string,
}

@(private = "file")
future_deadline :: proc() -> time.Tick {
	// 180 seconds in the future so even slow plain-CPU reference backends on
	// 310M-parameter models under heavy machine load do not falsely expire.
	now := time.tick_now()
	return time.Tick{_nsec = now._nsec + i64(180 * time.Second)}
}

@(private = "file")
scores_close :: proc(a, b: Score, tol: f32) -> bool {
	if math.abs(a.log_prob - b.log_prob) > tol {
		return false
	}
	if a.diverge_at != b.diverge_at || a.wanted_len != b.wanted_len {
		return false
	}
	for i in 0 ..< int(a.wanted_len) {
		if a.wanted[i] != b.wanted[i] {
			return false
		}
	}
	return true
}

@(private = "file")
check_scores_valid :: proc(scores: []Score) -> bool {
	for s in scores {
		_, ok := quantize(s.log_prob)
		if !ok {
			return false
		}
		if s.wanted_len > 8 {
			return false
		}
	}
	return true
}

// run_conformance executes the model adapter conformance suite (design 8.2).
// Returns (true, "") on success, or (false, owned error message) on failure.
run_conformance :: proc(
	adapter: Adapter,
	cfg: Conformance_Config,
	allocator := context.allocator,
) -> (ok: bool, msg: string) {
	// 1. Missing, truncated and wrong-model directories must return errors.
	if h, err := adapter.open(cfg.missing_dir, allocator); err == .None || h != nil {
		if h != nil {
			adapter.close(h)
		}
		return false, fmt.aprintf("missing_dir open succeeded unexpectedly (err=%v)", err, allocator = allocator)
	}
	if h, err := adapter.open(cfg.truncated_dir, allocator); err == .None || h != nil {
		if h != nil {
			adapter.close(h)
		}
		return false, fmt.aprintf("truncated_dir open succeeded unexpectedly (err=%v)", err, allocator = allocator)
	}
	if h, err := adapter.open(cfg.wrong_dir, allocator); err == .None || h != nil {
		if h != nil {
			adapter.close(h)
		}
		return false, fmt.aprintf("wrong_dir open succeeded unexpectedly (err=%v)", err, allocator = allocator)
	}

	// 2. Open valid model and check Info.
	h, open_err := adapter.open(cfg.valid_dir, allocator)
	if open_err != .None || h == nil {
		return false, fmt.aprintf("valid_dir open failed: %v", open_err, allocator = allocator)
	}
	defer adapter.close(h)

	info := adapter.info(h)
	if len(info.name) == 0 || info.max_tokens <= 0 || info.weights_bytes <= 0 || len(info.backend) == 0 || info.rank_deadline_ms == 0 {
		return false, fmt.aprintf("invalid adapter Info: %#v", info, allocator = allocator)
	}
	if adapter.rank_deadline_ms == 0 || adapter.rank_deadline_ms != info.rank_deadline_ms {
		return false, fmt.aprintf(
			"adapter %s static rank_deadline_ms (%d) mismatches info.rank_deadline_ms (%d)",
			adapter.name, adapter.rank_deadline_ms, info.rank_deadline_ms,
			allocator = allocator,
		)
	}
	if adapter.fits == nil {
		return false, fmt.aprintf("adapter %s missing fits procedure", adapter.name, allocator = allocator)
	}

	cancel: u32 = 0
	cands_a := []string{"京都で働く", "今日とで働く", "教徒で働く", "きょうとではたらく"}

	// 3. Repeated calls agree.
	req_a := Request{
		left       = "来月から",
		right      = "ことになりました。",
		reading    = "きょうとではたらく",
		candidates = cands_a,
		deadline   = future_deadline(),
	}
	out_a1: [MAX_CANDIDATES]Score
	out_a2: [MAX_CANDIDATES]Score
	st := adapter.score(h, req_a, &cancel, out_a1[:len(cands_a)])
	if st != .Done {
		return false, fmt.aprintf("repeated call 1 failed: %v", st, allocator = allocator)
	}
	if !check_scores_valid(out_a1[:len(cands_a)]) {
		return false, fmt.aprintf("invalid scores from repeated call 1", allocator = allocator)
	}
	req_a.deadline = future_deadline()
	st = adapter.score(h, req_a, &cancel, out_a2[:len(cands_a)])
	if st != .Done {
		return false, fmt.aprintf("repeated call 2 failed: %v", st, allocator = allocator)
	}
	for i in 0 ..< len(cands_a) {
		if !scores_close(out_a1[i], out_a2[i], 1e-4) {
			return false, fmt.aprintf("repeated call mismatch at %d: %v vs %v", i, out_a1[i], out_a2[i], allocator = allocator)
		}
	}

	// 4. Candidate order does not matter.
	cands_perm := []string{cands_a[3], cands_a[1], cands_a[0], cands_a[2]}
	perm_map := [4]int{3, 1, 0, 2}
	req_perm := Request{
		left       = req_a.left,
		right      = req_a.right,
		reading    = req_a.reading,
		candidates = cands_perm,
		deadline   = future_deadline(),
	}
	out_perm: [MAX_CANDIDATES]Score
	st = adapter.score(h, req_perm, &cancel, out_perm[:len(cands_perm)])
	if st != .Done {
		return false, fmt.aprintf("permuted call failed: %v", st, allocator = allocator)
	}
	for i in 0 ..< len(cands_perm) {
		orig := perm_map[i]
		if !scores_close(out_perm[i], out_a1[orig], 1e-4) {
			return false, fmt.aprintf("order sensitivity at %d (orig %d): %v vs %v", i, orig, out_perm[i], out_a1[orig], allocator = allocator)
		}
	}

	// 5. Reused state agrees with a fresh handle (extending prefix, changing prefix, shrinking prefix).
	cands_b := []string{"京都で働く予定", "今日とで働く予定", "きょうとではたらくよてい"}
	req_b := Request{
		left       = "来月から",
		right      = "ことになりました。",
		reading    = "きょうとではたらくよてい",
		candidates = cands_b,
		deadline   = future_deadline(),
	}
	out_b_reused: [MAX_CANDIDATES]Score
	st = adapter.score(h, req_b, &cancel, out_b_reused[:len(cands_b)])
	if st != .Done {
		return false, fmt.aprintf("prefix-extended reused call failed: %v", st, allocator = allocator)
	}

	// Also test shrinking back to req_a on reused handle.
	out_a_shrunk: [MAX_CANDIDATES]Score
	req_a.deadline = future_deadline()
	st = adapter.score(h, req_a, &cancel, out_a_shrunk[:len(cands_a)])
	if st != .Done {
		return false, fmt.aprintf("prefix-shrunk reused call failed: %v", st, allocator = allocator)
	}
	for i in 0 ..< len(cands_a) {
		if !scores_close(out_a_shrunk[i], out_a1[i], 1e-4) {
			return false, fmt.aprintf("prefix-shrunk mismatch at %d: %v vs %v", i, out_a_shrunk[i], out_a1[i], allocator = allocator)
		}
	}

	h_fresh, fresh_err := adapter.open(cfg.valid_dir, allocator)
	if fresh_err != .None || h_fresh == nil {
		return false, fmt.aprintf("fresh handle open failed: %v", fresh_err, allocator = allocator)
	}
	defer adapter.close(h_fresh)

	out_b_fresh: [MAX_CANDIDATES]Score
	req_b.deadline = future_deadline()
	st = adapter.score(h_fresh, req_b, &cancel, out_b_fresh[:len(cands_b)])
	if st != .Done {
		return false, fmt.aprintf("fresh handle call failed: %v", st, allocator = allocator)
	}
	for i in 0 ..< len(cands_b) {
		if !scores_close(out_b_reused[i], out_b_fresh[i], 1e-4) {
			return false, fmt.aprintf("reused vs fresh mismatch at %d: %v vs %v", i, out_b_reused[i], out_b_fresh[i], allocator = allocator)
		}
	}

	// 6. Set cancel flag gives Cancelled and leaves the handle usable.
	sync.atomic_store_explicit(&cancel, 1, .Release)
	out_cancel: [MAX_CANDIDATES]Score
	req_a.deadline = future_deadline()
	st = adapter.score(h, req_a, &cancel, out_cancel[:len(cands_a)])
	if st != .Cancelled {
		return false, fmt.aprintf("expected Cancelled with cancel=1, got %v", st, allocator = allocator)
	}
	sync.atomic_store_explicit(&cancel, 0, .Release)
	out_after_cancel: [MAX_CANDIDATES]Score
	req_a.deadline = future_deadline()
	st = adapter.score(h, req_a, &cancel, out_after_cancel[:len(cands_a)])
	if st != .Done {
		return false, fmt.aprintf("handle unusable after Cancelled: %v", st, allocator = allocator)
	}
	for i in 0 ..< len(cands_a) {
		if !scores_close(out_after_cancel[i], out_a1[i], 1e-4) {
			return false, fmt.aprintf("score changed after Cancelled at %d: %v vs %v", i, out_after_cancel[i], out_a1[i], allocator = allocator)
		}
	}

	// 7. Passed deadline gives Deadline and leaves the handle usable.
	past := time.tick_now()
	time.sleep(2 * time.Millisecond)
	req_past := Request{
		left       = req_a.left,
		right      = req_a.right,
		reading    = req_a.reading,
		candidates = cands_a,
		deadline   = past,
	}
	st = adapter.score(h, req_past, &cancel, out_cancel[:len(cands_a)])
	if st != .Deadline {
		return false, fmt.aprintf("expected Deadline for past deadline, got %v", st, allocator = allocator)
	}
	out_after_dl: [MAX_CANDIDATES]Score
	req_a.deadline = future_deadline()
	st = adapter.score(h, req_a, &cancel, out_after_dl[:len(cands_a)])
	if st != .Done {
		return false, fmt.aprintf("handle unusable after Deadline: %v", st, allocator = allocator)
	}

	// 8. Empty context works.
	req_empty := Request{
		left       = "",
		right      = "",
		reading    = "にほんご",
		candidates = []string{"日本語", "にほんご"},
		deadline   = future_deadline(),
	}
	out_empty: [MAX_CANDIDATES]Score
	st = adapter.score(h, req_empty, &cancel, out_empty[:2])
	if st != .Done || !check_scores_valid(out_empty[:2]) {
		return false, fmt.aprintf("empty context failed: %v", st, allocator = allocator)
	}

	// 9. 16 candidates work.
	cands_16 := [MAX_CANDIDATES]string{
		"橋を渡る", "端を渡る", "箸を渡る", "はしを渡る",
		"橋をわたる", "端をわたる", "箸をわたる", "はしをわたる",
		"橋を渡", "端を渡", "箸を渡", "はしを渡",
		"橋渡る", "端渡る", "箸渡る", "ハシヲワタル",
	}
	req_16 := Request{
		left       = "川の",
		right      = "前に確認した。",
		reading    = "はしをわたる",
		candidates = cands_16[:],
		deadline   = future_deadline(),
	}
	out_16: [MAX_CANDIDATES]Score
	st = adapter.score(h, req_16, &cancel, out_16[:])
	if st != .Done || !check_scores_valid(out_16[:]) {
		return false, fmt.aprintf("16 candidates failed: %v", st, allocator = allocator)
	}

	// 10. Over-long context works (truncated cleanly without failing).
	long_left := strings.repeat("あいうえおかきくけこ", 40, allocator)
	defer delete(long_left, allocator)
	long_right := strings.repeat("さしすせそたちつてと", 40, allocator)
	defer delete(long_right, allocator)
	req_long := Request{
		left       = long_left,
		right      = long_right,
		reading    = "かんじ",
		candidates = []string{"漢字", "感じ", "幹事"},
		deadline   = future_deadline(),
	}
	out_long: [MAX_CANDIDATES]Score
	st = adapter.score(h, req_long, &cancel, out_long[:3])
	if st != .Done || !check_scores_valid(out_long[:3]) {
		return false, fmt.aprintf("over-long context failed: %v", st, allocator = allocator)
	}

	// 11. Reading alone exceeding max_tokens fails cleanly and fits() reports false.
	huge_reading := strings.repeat("あ", 300, allocator)
	defer delete(huge_reading, allocator)
	req_huge := Request{
		left       = "",
		right      = "",
		reading    = huge_reading,
		candidates = []string{"あ"},
		deadline   = future_deadline(),
	}
	if !adapter.fits(h, req_a) || !adapter.fits(h, req_empty) || !adapter.fits(h, req_16) || !adapter.fits(h, req_long) {
		return false, fmt.aprintf("adapter.fits rejected a valid request", allocator = allocator)
	}
	if adapter.fits(h, req_huge) {
		return false, fmt.aprintf("adapter.fits accepted huge reading", allocator = allocator)
	}
	st = adapter.score(h, req_huge, &cancel, out_long[:1])
	if st != .Failed {
		return false, fmt.aprintf("expected Failed for huge reading, got %v", st, allocator = allocator)
	}

	return true, ""
}
