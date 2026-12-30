#+build !darwin
package konbu_model

Resource_Sample :: struct {
	cpu_energy_nj:        u64,
	task_gpu_util_ns:     u64,
	phys_footprint_bytes: u64,
	resident_size_bytes:  u64,
	rusage_ok:            bool,
	task_power_ok:        bool,
}

sample_resources :: proc() -> Resource_Sample {
	return Resource_Sample{}
}
