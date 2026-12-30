#+build !darwin
package konbu_eval

Process_Metrics :: struct {
	phys_footprint_bytes: u64,
	rss_bytes:            u64,
	load_1m:              f64,
	load_5m:              f64,
	load_15m:             f64,
	ok:                   bool,
}

read_process_metrics :: proc() -> Process_Metrics {
	return Process_Metrics{}
}
