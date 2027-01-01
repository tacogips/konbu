#+build darwin
package konbu_app

// Pure CLI argument parsing and bundle path helpers (zero macOS/TIS calls; table-tested).

import "core:strconv"

KONBU_VERSION :: "0.1.5"

CLI_Mode :: enum u8 {
	Run_IMK_Server,
	Setup,
	Settings,
	Register,
	Dict_Add,
	Help,
	Version,
	Self_Test,
	Server_Check,
	Refuse_Terminal,
	Unknown_Arg,
}

CLI_Env :: struct {
	is_tty:            bool,
	parent_is_launchd: bool,
}

Setup_Options :: struct {
	enable_romaji:  bool,
	enable_kana:    bool,
	download_model: bool,
}

CLI_Parsed :: struct {
	mode:                   CLI_Mode,
	setup:                  Setup_Options,
	show_setup:             bool, // `konbu settings --setup`
	dict_input:             string,
	dict_phrase:            string,
	unknown_arg:            string,

	// Self-test / eval / bench / soak options
	bench_mode:             bool,
	soak_mode:              bool,
	eval_app_mode:          bool,
	eval_english_mode:      bool,
	eval_kana_letters_mode: bool,
	eval_kana_symbols_mode: bool,
	eval_mixed_mode:        bool,
	eval_calm_mode:         bool,
	eval_rows_arg:          string, // input file of run_rows_eval
	with_model:             bool,
	calm_pace_ms:           i64,
	calm_pause_ms:          i64,
	calm_full:              bool,
	soak_keys:              int,
	dict_arg:               string,
	typing_arg:             string,
	eval_dir_arg:           string,
	english_file_arg:       string,
	mixed_file_arg:         string,
	split_arg:              string,
	model_dir_arg:          string,
	context_range_arg:      string,
	out_arg:                string,
}

@(private = "file")
is_psn_only :: proc "contextless" (args: []string) -> bool {
	for a in args {
		if len(a) < 5 || a[:5] != "-psn_" {
			return false
		}
	}
	return true
}

// Pure CLI argument parser. Never starts a second IMK server from a terminal or on unknown args.
parse_cli :: proc(args: []string, env: CLI_Env) -> CLI_Parsed {
	res := CLI_Parsed{
		calm_pace_ms  = 90,
		calm_pause_ms = 200,
		soak_keys     = 200_000,
		typing_arg    = "eval/typing.tsv",
		eval_dir_arg  = "eval",
		split_arg     = "all",
		model_dir_arg = ".raven/models/genmai-90M",
		out_arg       = ".raven/eval/keys.json",
	}

	if len(args) == 0 || is_psn_only(args) {
		if !env.is_tty && env.parent_is_launchd {
			res.mode = .Run_IMK_Server
		} else {
			res.mode = .Refuse_Terminal
		}
		return res
	}

	first := args[0]
	if first == "--help" || first == "-h" {
		if len(args) == 1 {
			res.mode = .Help
		} else {
			res.mode = .Unknown_Arg
			res.unknown_arg = args[1]
		}
		return res
	}
	if first == "--version" || first == "-V" {
		if len(args) == 1 {
			res.mode = .Version
		} else {
			res.mode = .Unknown_Arg
			res.unknown_arg = args[1]
		}
		return res
	}
	if first == "--register" {
		if len(args) == 1 {
			res.mode = .Register
		} else {
			res.mode = .Unknown_Arg
			res.unknown_arg = args[1]
		}
		return res
	}
	if first == "--server-check" {
		if len(args) == 1 {
			res.mode = .Server_Check
		} else {
			res.mode = .Unknown_Arg
			res.unknown_arg = args[1]
		}
		return res
	}
	if first == "dict" {
		if len(args) == 2 && (args[1] == "--help" || args[1] == "-h") {
			res.mode = .Help
		} else if len(args) == 4 && args[1] == "add" {
			res.mode = .Dict_Add
			res.dict_input = args[2]
			res.dict_phrase = args[3]
		} else {
			res.mode = .Unknown_Arg
			res.unknown_arg = args[1] if len(args) > 1 && args[1] != "add" else "dict add needs READING and WORD"
			if len(args) > 4 && args[1] == "add" {
				res.unknown_arg = args[4]
			}
		}
		return res
	}
	if first == "setup" {
		want_romaji := false
		want_kana := false
		download_model := true
		for a in args[1:] {
			switch a {
			case "--romaji":
				want_romaji = true
			case "--kana":
				want_kana = true
			case "--no-model":
				download_model = false
			case "--help", "-h":
				res.mode = .Help
				return res
			case:
				res.mode = .Unknown_Arg
				res.unknown_arg = a
				return res
			}
		}
		if !want_romaji && !want_kana {
			want_romaji = true
			want_kana = true
		}
		res.mode = .Setup
		res.setup = Setup_Options{
			enable_romaji  = want_romaji,
			enable_kana    = want_kana,
			download_model = download_model,
		}
		return res
	}

	if first == "settings" {
		for a in args[1:] {
			switch a {
			case "--setup":
				res.show_setup = true
			case "--help", "-h":
				res.mode = .Help
				return res
			case:
				res.mode = .Unknown_Arg
				res.unknown_arg = a
				return res
			}
		}
		res.mode = .Settings
		return res
	}

	// Self-test / eval / bench / soak flags.
	self_test := false
	i := 0
	for i < len(args) {
		a := args[i]
		if a == "--self-test" {
			self_test = true
			i += 1
		} else if a == "--bench" {
			res.bench_mode = true
			i += 1
		} else if a == "--soak" {
			res.soak_mode = true
			i += 1
		} else if a == "--eval-app" {
			res.eval_app_mode = true
			i += 1
		} else if a == "--eval-english" {
			res.eval_english_mode = true
			i += 1
		} else if a == "--eval-kana-letters" {
			res.eval_kana_letters_mode = true
			i += 1
		} else if a == "--eval-kana-symbols" {
			res.eval_kana_symbols_mode = true
			i += 1
		} else if a == "--eval-mixed" {
			res.eval_mixed_mode = true
			i += 1
		} else if a == "--eval-rows" {
			if i + 1 >= len(args) { res.mode = .Unknown_Arg; res.unknown_arg = a; return res }
			res.eval_rows_arg = args[i + 1]
			i += 2
		} else if a == "--with-model" {
			res.with_model = true
			i += 1
		} else if a == "--mixed-file" {
			if i + 1 >= len(args) { res.mode = .Unknown_Arg; res.unknown_arg = a; return res }
			res.mixed_file_arg = args[i + 1]
			i += 2
		} else if a == "--split" {
			if i + 1 >= len(args) { res.mode = .Unknown_Arg; res.unknown_arg = a; return res }
			res.split_arg = args[i + 1]
			i += 2
		} else if a == "--eval-calm" {
			res.eval_calm_mode = true
			i += 1
		} else if a == "--pace-ms" {
			if i + 1 >= len(args) { res.mode = .Unknown_Arg; res.unknown_arg = a; return res }
			if v, ok := strconv.parse_i64(args[i + 1]); ok && v > 0 {
				res.calm_pace_ms = v
			}
			i += 2
		} else if a == "--pause-ms" {
			if i + 1 >= len(args) { res.mode = .Unknown_Arg; res.unknown_arg = a; return res }
			if v, ok := strconv.parse_i64(args[i + 1]); ok && v > 0 {
				res.calm_pause_ms = v
			}
			i += 2
		} else if a == "--calm-full" {
			res.calm_full = true
			i += 1
		} else if a == "--soak-keys" {
			if i + 1 >= len(args) { res.mode = .Unknown_Arg; res.unknown_arg = a; return res }
			if v, ok := strconv.parse_int(args[i + 1]); ok && v > 0 {
				res.soak_keys = v
			}
			i += 2
		} else if a == "--dict" {
			if i + 1 >= len(args) { res.mode = .Unknown_Arg; res.unknown_arg = a; return res }
			res.dict_arg = args[i + 1]
			i += 2
		} else if a == "--typing" {
			if i + 1 >= len(args) { res.mode = .Unknown_Arg; res.unknown_arg = a; return res }
			res.typing_arg = args[i + 1]
			i += 2
		} else if a == "--eval-dir" {
			if i + 1 >= len(args) { res.mode = .Unknown_Arg; res.unknown_arg = a; return res }
			res.eval_dir_arg = args[i + 1]
			i += 2
		} else if a == "--english-file" {
			if i + 1 >= len(args) { res.mode = .Unknown_Arg; res.unknown_arg = a; return res }
			res.english_file_arg = args[i + 1]
			i += 2
		} else if a == "--model-dir" {
			if i + 1 >= len(args) { res.mode = .Unknown_Arg; res.unknown_arg = a; return res }
			res.model_dir_arg = args[i + 1]
			i += 2
		} else if a == "--context-range" {
			if i + 1 >= len(args) { res.mode = .Unknown_Arg; res.unknown_arg = a; return res }
			res.context_range_arg = args[i + 1]
			i += 2
		} else if a == "--out" {
			if i + 1 >= len(args) { res.mode = .Unknown_Arg; res.unknown_arg = a; return res }
			res.out_arg = args[i + 1]
			i += 2
		} else {
			res.mode = .Unknown_Arg
			res.unknown_arg = a
			return res
		}
	}

	if self_test {
		res.mode = .Self_Test
		return res
	}
	res.mode = .Unknown_Arg
	res.unknown_arg = args[0]
	return res
}

KONBU_HELP_TEXT :: `Usage: konbu <command> [options]

Commands:
  setup [--romaji] [--kana] [--no-model]
      Check that Konbu.app is running (starting it with open if needed), warn if
      dev.tacogips.inputmethod.konbu resolves to another copy, register Konbu.app,
      request enabling Konbu romaji and Konbu kana (without selecting), download
      the chosen language model, and show System Settings steps.
      --romaji     Target only Konbu romaji
      --kana       Target only Konbu kana
      --no-model   Skip downloading the language model

  settings [--setup]
      Open the settings window, also when Konbu is not in the input menu yet. It
      starts on the setup page if something is missing. If the window is already
      open, bring it to the front.
      --setup      Start on the setup page

  dict add READING WORD
      Add WORD for READING to the user dictionary file (dictionary.toml). The
      running Konbu uses it at once. Quote a text with spaces.
      Example: konbu dict add よろ よろしくお願いいたします。

Options:
  --register       Register Konbu.app with macOS Text Input Sources
  --version, -V    Show version
  --help, -h       Show this help
`

KONBU_TERMINAL_HINT :: `konbu is an InputMethodKit input method started by macOS.
Run 'konbu setup' to set up Konbu, or 'konbu --help' for options.
`
