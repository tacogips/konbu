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

mise run bundle
mise run bundle:check
out="$(bin/raven home --create)/release-v$version"
work="$out/work"
mkdir -p "$out"
rm -rf "${work:?}"
mkdir "$work"
app="$work/Konbu.app"
cp -R bin/Konbu.app "$app"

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
python3 -B scripts/bundle.py check --app "$app" --typing eval/typing.tsv

dmg="$out/konbu-$version-darwin-arm64.dmg"
rm -f "$dmg" "$dmg.sha256"
hdiutil create -quiet -fs HFS+ -format UDZO -volname Konbu -srcfolder "$work" "$dmg"
codesign --force --timestamp --sign "$APPLE_SIGNING_IDENTITY" "$dmg"
notary "$dmg"
"$xcode/stapler" staple -q "$dmg"
spctl --assess --type open --context context:primary-signature "$dmg"
(cd "$out" && shasum -a 256 "$(basename "$dmg")" | tee "$(basename "$dmg").sha256")
