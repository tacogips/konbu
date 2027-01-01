#!/bin/sh
# Builds the test windows into bin/typing-window (ignored by Git).
set -eu
here=$(cd "$(dirname "$0")" && pwd)
out=${TYPING_WINDOW_BIN:-$here/../../bin/typing-window}
mkdir -p "$out"
clang -fobjc-arc -Wall -Wno-deprecated-declarations -framework AppKit -framework Carbon -framework IOKit "$here/window.m" -o "$out/window"
clang -fobjc-arc -Wall -Wno-deprecated-declarations -framework AppKit -framework Carbon -framework WebKit "$here/web.m" -o "$out/web"
swiftc "$here/source.swift" -o "$out/source"
swiftc "$here/ghostty/keys.swift" -o "$out/keys"
swiftc "$here/ghostty/idle.swift" -o "$out/idle"
echo "$out"
