#+build darwin
package konbu_eval

import "core:c"
import "core:mem"

foreign import libc "system:c"

RUSAGE_INFO_V4 :: c.int(4)

@(default_calling_convention = "c")
foreign libc {
	getpid :: proc() -> c.int ---
	proc_pid_rusage :: proc(pid: c.int, flavor: c.int, buffer: rawptr) -> c.int ---
	getloadavg :: proc(loadavg: [^]f64, nelem: c.int) -> c.int ---
}

Process_Metrics :: struct {
	phys_footprint_bytes: u64,
	rss_bytes:            u64,
	load_1m:              f64,
	load_5m:              f64,
	load_15m:             f64,
	ok:                   bool,
}

read_process_metrics :: proc() -> Process_Metrics {
	out := Process_Metrics{}
	// struct rusage_info_v4 on macOS: size = 296 bytes,
	// ri_resident_size at offset 64, ri_phys_footprint at offset 72.
	buf: [512]u8
	rc := proc_pid_rusage(getpid(), RUSAGE_INFO_V4, raw_data(buf[:]))
	if rc == 0 {
		rss: u64
		phys: u64
		mem.copy(&rss, &buf[64], size_of(u64))
		mem.copy(&phys, &buf[72], size_of(u64))
		out.rss_bytes = rss
		out.phys_footprint_bytes = phys
		out.ok = true
	}
	loads: [3]f64
	if getloadavg(raw_data(loads[:]), 3) == 3 {
		out.load_1m = loads[0]
		out.load_5m = loads[1]
		out.load_15m = loads[2]
	}
	return out
}
