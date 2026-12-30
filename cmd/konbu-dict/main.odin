package konbu_dict

import "core:fmt"
import "core:os"

usage :: proc() {
	fmt.eprintln("usage:")
	fmt.eprintln("  konbu-dict build SRC OUT")
	fmt.eprintln("  konbu-dict verify FILE")
	fmt.eprintln("  konbu-dict check-source SRC FILE")
}

main :: proc() {
	args := os.args[1:]
	if len(args) < 1 {
		usage()
		os.exit(2)
	}

	switch args[0] {
	case "build":
		if len(args) != 3 {
			usage()
			os.exit(2)
		}
		stats, ok := build_dictionary(args[1], args[2])
		if !ok {
			os.exit(1)
		}
		fmt.printf(
			"konbu-dict build ok: %s (%d bytes, %.2f MB) pos=%d keys=%d values=%d tokens=%d symbols=%d/%d kanji=%d/%d romaji=%d\n",
			args[2],
			stats.file_size,
			f64(stats.file_size) / 1_000_000.0,
			stats.pos_count,
			stats.key_count,
			stats.value_count,
			stats.token_count,
			stats.symbol_keys,
			stats.symbol_items,
			stats.kanji_keys,
			stats.kanji_items,
			stats.romaji_rules,
		)
	case "verify":
		if len(args) != 2 {
			usage()
			os.exit(2)
		}
		if !verify_dictionary(args[1]) {
			os.exit(1)
		}
		fmt.printf("konbu-dict verify ok: %s\n", args[1])
	case "check-source":
		if len(args) != 3 {
			usage()
			os.exit(2)
		}
		if !check_against_source(args[1], args[2]) {
			os.exit(1)
		}
	case:
		usage()
		os.exit(2)
	}
}
