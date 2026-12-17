#!/bin/bash
# Synthesises a script with `say`, runs it through on-device speech recognition and the
# Aligner, and checks the cursor reaches the end without regressing more than 3 tokens.
# The check tool is wrapped in a tiny .app and launched with `open` so macOS attributes the
# Speech Recognition permission prompt to it (the first run may ask). Adapted from Notch Reader.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Library/Developer/CommandLineTools}"
SCRIPT="${1:-QA/sample-script.txt}"
AUDIO="${2:-/tmp/prompter_qa.aiff}"
echo "==> synthesising $SCRIPT -> $AUDIO"
say -v Samantha -o "$AUDIO" -f "$SCRIPT" 2>/dev/null || say -o "$AUDIO" -f "$SCRIPT"
echo "==> building prompter-align-check"
(cd Core && swift build --product prompter-align-check > /tmp/prompter-align-build.txt 2>&1) || { cat /tmp/prompter-align-build.txt; exit 1; }
BIN="$(cd Core && swift build --product prompter-align-check --show-bin-path)/prompter-align-check"
APP="Core/.build/prompter-align-check.app"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS"
cp "$BIN" "$APP/Contents/MacOS/prompter-align-check"
cp Core/Resources/AlignCheck-Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP" 2>/dev/null
OUT="$(mktemp -t prompter-align-out)"; RES="$(mktemp -t prompter-align-res)"
echo "==> running (a Speech Recognition permission prompt may appear the first time)"
open -W --stdout "$OUT" --stderr "$OUT" "$(pwd)/$APP" --args --script "$(pwd)/$SCRIPT" --audio "$AUDIO" --result "$RES" ${QA_TRACE:+--trace}
cat "$OUT"
grep -q "RESULT: PASS" "$RES" 2>/dev/null
