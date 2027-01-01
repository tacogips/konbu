#+build darwin
package konbu_app

import "core:sys/posix"
import "konbu:setup"

// Read CFBundleShortVersionString from the resolved bundle (falling back to KONBU_VERSION).
resolved_version_string :: proc(allocator := context.allocator) -> string {
	return setup.resolved_info_string("CFBundleShortVersionString", KONBU_VERSION, allocator)
}

// Read InputMethodConnectionName from the resolved bundle (falling back to CONNECTION_NAME).
resolved_connection_name :: proc(allocator := context.allocator) -> string {
	return setup.resolved_info_string("InputMethodConnectionName", CONNECTION_NAME, allocator)
}

detect_cli_env :: proc() -> CLI_Env {
	is_tty := bool(posix.isatty(posix.STDIN_FILENO)) ||
		bool(posix.isatty(posix.STDOUT_FILENO)) ||
		bool(posix.isatty(posix.STDERR_FILENO))
	parent_is_launchd := (posix.getppid() == 1)
	return CLI_Env{
		is_tty            = is_tty,
		parent_is_launchd = parent_is_launchd,
	}
}
