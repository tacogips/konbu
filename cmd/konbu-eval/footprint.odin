package konbu_eval

// Decimal megabyte as defined by design.md ("MB is 10^6 bytes").
DECIMAL_MB_BYTES :: u64(1_000_000)

// Design 16 footprint gates and targets in exact decimal bytes.
DICT_FOOTPRINT_GATE_BYTES    :: u64(60) * DECIMAL_MB_BYTES
DICT_FOOTPRINT_TARGET_BYTES  :: u64(40) * DECIMAL_MB_BYTES
MODEL_FOOTPRINT_GATE_BYTES   :: u64(160) * DECIMAL_MB_BYTES
MODEL_FOOTPRINT_TARGET_BYTES :: u64(110) * DECIMAL_MB_BYTES

// Footprint_Eval holds exact-byte gate/target verdicts and decimal-MB display values.
Footprint_Eval :: struct {
	available:            bool,
	phys_footprint_bytes: u64,
	rss_bytes:            u64,
	phys_footprint_mb:    f64,
	rss_mb:               f64,
	gate_limit_bytes:     u64,
	target_limit_bytes:   u64,
	gate_passed:          bool,
	target_met:           bool,
}

@(private)
bytes_to_decimal_mb :: proc(bytes: u64) -> f64 {
	return f64(bytes) / f64(DECIMAL_MB_BYTES)
}

// evaluate_footprint compares integer footprint bytes directly against the exact
// decimal limits of design 16. A missing measurement (`!metrics.ok`) is reported
// as unavailable and never satisfies the gate or target.
@(private)
evaluate_footprint :: proc(
	metrics: Process_Metrics,
	gate_limit_bytes: u64,
	target_limit_bytes: u64,
) -> Footprint_Eval {
	ev := Footprint_Eval{
		available            = metrics.ok,
		phys_footprint_bytes = metrics.phys_footprint_bytes,
		rss_bytes            = metrics.rss_bytes,
		gate_limit_bytes     = gate_limit_bytes,
		target_limit_bytes   = target_limit_bytes,
	}
	if !metrics.ok {
		return ev
	}
	ev.phys_footprint_mb = bytes_to_decimal_mb(metrics.phys_footprint_bytes)
	ev.rss_mb = bytes_to_decimal_mb(metrics.rss_bytes)
	ev.gate_passed = metrics.phys_footprint_bytes <= gate_limit_bytes
	ev.target_met = metrics.phys_footprint_bytes <= target_limit_bytes
	return ev
}

@(private)
evaluate_dict_footprint :: proc(metrics: Process_Metrics) -> Footprint_Eval {
	return evaluate_footprint(metrics, DICT_FOOTPRINT_GATE_BYTES, DICT_FOOTPRINT_TARGET_BYTES)
}

@(private)
evaluate_model_footprint :: proc(metrics: Process_Metrics) -> Footprint_Eval {
	return evaluate_footprint(metrics, MODEL_FOOTPRINT_GATE_BYTES, MODEL_FOOTPRINT_TARGET_BYTES)
}

@(private)
footprint_gate_label :: proc(ev: Footprint_Eval) -> string {
	if !ev.available {
		return "UNAVAILABLE"
	}
	return "PASS" if ev.gate_passed else "FAIL"
}

@(private)
footprint_target_label :: proc(ev: Footprint_Eval) -> string {
	if !ev.available {
		return "unavailable"
	}
	return "met" if ev.target_met else "missed"
}
