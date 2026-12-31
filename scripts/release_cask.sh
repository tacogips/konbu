#!/usr/bin/env bash
# Build, sign with a Developer ID, notarize and package Konbu.app as a DMG for the Homebrew cask.
#
#   kinko exec --env APPLE_SIGNING_IDENTITY,APPLE_ID,APPLE_PASSWORD,APPLE_TEAM_ID -- scripts/release_cask.sh
#
# The result is $(bin/raven home)/release-v<version>/konbu-<version>-darwin-arm64.dmg and its .sha256.
# Publishes nothing.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

for key in APPLE_SIGNING_IDENTITY APPLE_ID APPLE_PASSWORD APPLE_TEAM_ID; do
  [[ -n "${!key:-}" ]] || { echo "error: missing environment variable $key" >&2; exit 1; }
done
[[ -z "$(git status --porcelain)" ]] || { echo "error: the working tree is not clean" >&2; exit 1; }

version=$(plutil -extract CFBundleShortVersionString raw app/bundle/Info.plist)
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "error: bad version $version" >&2; exit 1; }
xcode=/Applications/Xcode.app/Contents/Developer/usr/bin
notary() {
  "$xcode/notarytool" submit "$1" --apple-id "$APPLE_ID" --password "$APPLE_PASSWORD" --team-id "$APPLE_TEAM_ID" \
    --wait --output-format json | python3 -c 'import json,sys; d=json.load(sys.stdin); print("notary:", d["status"], d["id"]); sys.exit(d["status"] != "Accepted")'
}
sign() { codesign --force --options runtime --timestamp --sign "$APPLE_SIGNING_IDENTITY" "$@"; }

mise run bundle:release
mise run bundle:check-release
out="$(bin/raven home --create)/release-v$version"
work="$out/work"
mkdir -p "$out"
rm -rf "${work:?}"
mkdir "$work"
app="$work/Konbu.app"
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
cleanup_build_copies() {
  if [[ -x "$lsregister" ]]; then
    [[ -d "$app" ]] && "$lsregister" -u "$app" >/dev/null 2>&1 || true
    [[ -d bin/Konbu.app ]] && "$lsregister" -u "$(pwd)/bin/Konbu.app" >/dev/null 2>&1 || true
  fi
  # Only the DMG keeps the released identity.
  rm -rf "${work:?}" bin/Konbu.app
}
trap cleanup_build_copies EXIT

cp -R bin/Konbu.app "$app"

# Verify the packaged bundle carries the released bundle id, mode ids and connection name (never .dev).
python3 -B - "$app" <<'PY'
import plistlib, sys
from pathlib import Path

app = Path(sys.argv[1])
pl = plistlib.loads((app / "Contents" / "Info.plist").read_bytes())
want_id = "dev.tacogips.inputmethod.konbu"
want_conn = f"{want_id}_Connection"
want_modes = [f"{want_id}.Japanese", f"{want_id}.Kana", f"{want_id}.Roman"]

assert pl.get("CFBundleIdentifier") == want_id, f"bad CFBundleIdentifier: {pl.get('CFBundleIdentifier')!r}"
assert pl.get("InputMethodConnectionName") == want_conn, f"bad InputMethodConnectionName: {pl.get('InputMethodConnectionName')!r}"
comp = pl.get("ComponentInputModeDict", {})
modes = comp.get("tsInputModeListKey", {})
ordered = comp.get("tsVisibleInputModeOrderedArrayKey", [])
assert sorted(modes.keys()) == sorted(want_modes), f"bad mode keys: {sorted(modes.keys())!r}"
assert ordered == want_modes, f"bad ordered modes: {ordered!r}"
for m in want_modes:
    assert modes[m].get("TISInputSourceID") == m, f"bad TISInputSourceID for {m}"
plist_text = (app / "Contents" / "Info.plist").read_text(encoding="utf-8")
assert ".dev" not in plist_text, "found .dev identity inside release Info.plist"
for lang in ("en", "ja"):
    s = (app / "Contents" / "Resources" / f"{lang}.lproj" / "InfoPlist.strings").read_text(encoding="utf-8")
    assert ".dev" not in s, f"found .dev identity inside {lang}.lproj/InfoPlist.strings"
PY

for exe in konbu konbu-ui konbu-model; do
  bin="$app/Contents/MacOS/$exe"
  strip -x "$bin"
  [[ "$(lipo -archs "$bin")" == arm64 ]]
  if strings "$bin" | grep -q '/Users/\|/Volumes/'; then echo "error: $exe carries a local path" >&2; exit 1; fi
  sign --identifier "dev.tacogips.inputmethod.konbu$([[ $exe == konbu ]] || echo ".${exe#konbu-}")" "$bin"
done
sign "$app"
codesign --verify --deep --strict "$app"

zip="$out/notary.zip"
ditto -c -k --keepParent "$app" "$zip"
notary "$zip"
rm "$zip"
"$xcode/stapler" staple -q "$app"
spctl --assess --type execute "$app"
python3 -B scripts/bundle.py check --release --app "$app" --typing eval/typing.tsv

dmg="$out/konbu-$version-darwin-arm64.dmg"
rm -f "$dmg" "$dmg.sha256"
hdiutil create -quiet -fs HFS+ -format UDZO -volname Konbu -srcfolder "$work" "$dmg"
codesign --force --timestamp --sign "$APPLE_SIGNING_IDENTITY" "$dmg"
notary "$dmg"
"$xcode/stapler" staple -q "$dmg"
spctl --assess --type open --context context:primary-signature "$dmg"
(cd "$out" && shasum -a 256 "$(basename "$dmg")" | tee "$(basename "$dmg").sha256")
