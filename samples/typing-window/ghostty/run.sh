#!/bin/sh
# Types into a new Ghostty window which runs only `cat`, and prints what arrived.
# Usage: run.sh SOURCE CODE|wSECONDS...     (36 = Return, 48 = Tab)
set -eu
[ $# -ge 2 ] || { echo "usage: run.sh SOURCE CODE|wSECONDS..." >&2; exit 2; }
here=$(cd "$(dirname "$0")/../../.." && pwd)
bin=${TYPING_WINDOW_BIN:-$here/bin/typing-window}
source=$1; shift
title=KONBUTEST$$
tmp=$(mktemp -d "${TMPDIR:-/tmp}/typing-window.XXXXXX")
id=
before=$("$bin/source" | sed "s/^current //")
cleanup() {
	[ -z "$id" ] || osascript -e "tell application \"Ghostty\" to close window (first window whose id is \"$id\")" >/dev/null 2>&1 || true
	"$bin/source" "$before" >/dev/null || true
	rm -rf "$tmp"
}
trap cleanup EXIT
cat > "$tmp/show.sh" <<EOF
printf '\033]0;$title\007'
exec cat > '$tmp/out.txt'
EOF
"$bin/idle" 60
"$bin/source" "$source" >/dev/null
id=$(osascript - "/bin/sh $tmp/show.sh" <<'EOF'
on run argv
	tell application "Ghostty"
		set c to new surface configuration
		set command of c to item 1 of argv
		set w to new window with configuration c
		activate window w
		return id of w
	end tell
end run
EOF
)
sleep 2
status=0
"$bin/keys" "$title" "$@" || status=$?
sleep 0.3
echo "arrived:"
cat "$tmp/out.txt"
exit $status
