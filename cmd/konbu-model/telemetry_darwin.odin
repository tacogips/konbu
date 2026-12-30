#+build darwin
package konbu_model

import "core:c"
import "core:sys/posix"

foreign import sys_lib "system:System"

@(private = "file")
RUSAGE_INFO_V6 :: c.int(6)
@(private = "file")
TASK_POWER_INFO_V2 :: c.int(26)

@(private = "file")
rusage_info_v6 :: struct {
	ri_uuid:                          [16]u8,
	ri_user_time:                     u64,
	ri_system_time:                   u64,
	ri_pkg_idle_wkups:                u64,
	ri_interrupt_wkups:               u64,
	ri_pageins:                       u64,
	ri_wired_size:                    u64,
	ri_resident_size:                 u64,
	ri_phys_footprint:                u64,
	ri_proc_start_abstime:            u64,
	ri_proc_exit_abstime:             u64,
	ri_child_user_time:               u64,
	ri_child_system_time:             u64,
	ri_child_pkg_idle_wkups:          u64,
	ri_child_interrupt_wkups:         u64,
	ri_child_pageins:                 u64,
	ri_child_elapsed_abstime:         u64,
	ri_diskio_bytesread:              u64,
	ri_diskio_byteswritten:           u64,
	ri_cpu_time_qos_default:          u64,
	ri_cpu_time_qos_maintenance:      u64,
	ri_cpu_time_qos_background:       u64,
	ri_cpu_time_qos_utility:          u64,
	ri_cpu_time_qos_legacy:           u64,
	ri_cpu_time_qos_user_initiated:   u64,
	ri_cpu_time_qos_user_interactive: u64,
	ri_billed_system_time:            u64,
	ri_serviced_system_time:          u64,
	ri_logical_writes:                u64,
	ri_lifetime_max_phys_footprint:   u64,
	ri_instructions:                  u64,
	ri_cycles:                        u64,
	ri_billed_energy:                 u64,
	ri_serviced_energy:               u64,
	ri_interval_max_phys_footprint:   u64,
	ri_runnable_time:                 u64,
	ri_flags:                         u64,
	ri_user_ptime:                    u64,
	ri_system_ptime:                  u64,
	ri_pinstructions:                 u64,
	ri_pcycles:                       u64,
	ri_energy_nj:                     u64,
	ri_penergy_nj:                    u64,
	ri_secure_time_in_system:         u64,
	ri_secure_ptime_in_system:        u64,
	ri_neural_footprint:              u64,
	ri_lifetime_max_neural_footprint: u64,
	ri_interval_max_neural_footprint: u64,
	ri_conclave_footprint:            u64,
	ri_page_wait_time_mach:           u64,
	ri_page_cache_hits:               u64,
	ri_reserved:                      [6]u64,
}

@(private = "file")
task_power_info_v2 :: struct {
	total_user:                 u64,
	total_system:               u64,
	task_interrupt_wakeups:     u64,
	task_platform_idle_wakeups: u64,
	task_timer_wakeups_bin_1:   u64,
	task_timer_wakeups_bin_2:   u64,
	task_gpu_utilisation:       u64,
	task_gpu_stat_reserved0:    u64,
	task_gpu_stat_reserved1:    u64,
	task_gpu_stat_reserved2:    u64,
	task_energy:                u64,
	task_ptime:                 u64,
	task_pset_switches:         u64,
}

@(default_calling_convention = "c")
foreign sys_lib {
	proc_pid_rusage :: proc(pid: c.int, flavor: c.int, buffer: rawptr) -> c.int ---
	mach_task_self :: proc() -> u32 ---
	task_info :: proc(target_task: u32, flavor: c.int, info_out: rawptr, info_cnt: ^u32) -> c.int ---
}

Resource_Sample :: struct {
	cpu_energy_nj:        u64,
	task_gpu_util_ns:     u64,
	phys_footprint_bytes: u64,
	resident_size_bytes:  u64,
	rusage_ok:            bool,
	task_power_ok:        bool,
}

sample_resources :: proc() -> Resource_Sample {
	res: Resource_Sample
	ru: rusage_info_v6
	if proc_pid_rusage(c.int(posix.getpid()), RUSAGE_INFO_V6, &ru) == 0 {
		res.rusage_ok = true
		res.cpu_energy_nj = ru.ri_energy_nj
		res.phys_footprint_bytes = ru.ri_phys_footprint
		res.resident_size_bytes = ru.ri_resident_size
	}
	tp: task_power_info_v2
	cnt := u32(size_of(task_power_info_v2) / 4)
	if task_info(mach_task_self(), TASK_POWER_INFO_V2, &tp, &cnt) == 0 {
		res.task_power_ok = true
		res.task_gpu_util_ns = tp.task_gpu_utilisation
	}
	return res
}
