#!/bin/bash
# Builds a signed Release and installs it on a connected iPhone or iPad, then launches it.
#   Scripts/install-device.sh ipad       first reachable iPad
#   Scripts/install-device.sh iphone     first reachable iPhone
#   Scripts/install-device.sh            the one reachable device (refuses if both kinds are)
#   DEVICE="My iPad" Scripts/install-device.sh
# The device needs Developer Mode on (Settings › Privacy & Security) and, on a free Apple ID,
# the developer certificate trusted once (Settings › General › VPN & Device Management).
set -euo pipefail
cd "$(dirname "$0")/.."

KIND="${1:-any}"
case "$KIND" in
  ipad|iPad) KIND=iPad ;;
  iphone|iPhone) KIND=iPhone ;;
  any) ;;
  *) echo "usage: Scripts/install-device.sh [ipad|iphone]" >&2; exit 64 ;;
esac

# The device list keeps what it saw at its last connection, so right after Developer Mode is
# turned on it can still say "disabled". This asks the device itself; empty if it can't.
developer_mode() {
  local json
  json="$(mktemp -t prompter-device)"
  xcrun devicectl device info details --device "$1" --timeout 60 --json-output "$json" > /dev/null 2>&1 || true
  python3 - "$json" <<'PY'
import json, sys
try:
    print(json.load(open(sys.argv[1]))["result"]["deviceProperties"].get("developerModeStatus", ""))
except (OSError, ValueError, KeyError, TypeError, AttributeError):
    print("")
PY
  rm -f "$json"
}

if [ -z "${DEVICE:-}" ]; then
  JSON="$(mktemp -t prompter-devices)"
  xcrun devicectl list devices --json-output "$JSON" > /dev/null 2>&1 || true
  # Prints "udid<TAB>type<TAB>name<TAB>developer mode" for every reachable iPhone and iPad.
  FOUND="$(python3 - "$JSON" <<'PY'
import json, sys
try:
    data = json.load(open(sys.argv[1]))
except (OSError, ValueError):
    data = {}
for d in data.get("result", {}).get("devices", []):
    hw = d.get("hardwareProperties", {})
    conn = d.get("connectionProperties", {})
    kind = hw.get("deviceType")
    if hw.get("platform") == "iOS" and kind in ("iPhone", "iPad") and conn.get("tunnelState") != "unavailable":
        props = d.get("deviceProperties", {})
        name = props.get("name", kind)
        print(f'{hw.get("udid") or d.get("identifier")}\t{kind}\t{name}\t{props.get("developerModeStatus", "")}')
PY
)"
  rm -f "$JSON"
  if [ "$KIND" = any ]; then
    KINDS="$(printf '%s\n' "$FOUND" | awk -F'\t' 'NF {print $2}' | sort -u | wc -l | tr -d ' ')"
    if [ "$KINDS" -gt 1 ]; then
      echo "Both an iPhone and an iPad are connected. Run it again with ipad or iphone." >&2
      exit 1
    fi
    LINE="$(printf '%s\n' "$FOUND" | awk 'NF {print; exit}')"
  else
    LINE="$(printf '%s\n' "$FOUND" | awk -F'\t' -v k="$KIND" '$2 == k {print; exit}')"
  fi
  DEVICE="$(printf '%s' "$LINE" | cut -f1)"
  [ -n "$DEVICE" ] && echo "==> using $(printf '%s' "$LINE" | cut -f3) ($(printf '%s' "$LINE" | cut -f2))"
  # Without Developer Mode, Xcode waits for the device and then fails; say what to do instead.
  # Refuse only when the device itself confirms it; if it can't be asked, the build reports why.
  if [ -n "$DEVICE" ] && [ "$(printf '%s' "$LINE" | cut -f4)" = disabled ] && [ "$(developer_mode "$DEVICE")" = disabled ]; then
    echo "Developer Mode is off on $(printf '%s' "$LINE" | cut -f3). Turn it on in Settings › Privacy & Security › Developer Mode, let it restart, tap Turn On when it asks, then run this again." >&2
    exit 1
  fi
fi
if [ -z "$DEVICE" ]; then
  WHAT="iPhone or iPad"
  [ "$KIND" != any ] && WHAT="$KIND"
  echo "No reachable $WHAT. Plug it in by cable, unlock it, and tap Trust for this Mac." >&2
  exit 1
fi

# build.sh prints the app path last, or the build errors on failure; show those, never swallow them.
BUILD_OUT="$(mktemp -t prompter-build)"
if ! DEVICE_UDID="$DEVICE" Scripts/build.sh device > "$BUILD_OUT"; then
  cat "$BUILD_OUT" >&2
  rm -f "$BUILD_OUT"
  exit 1
fi
APP="$(tail -1 "$BUILD_OUT")"
rm -f "$BUILD_OUT"
[ -d "$APP" ] || { echo "no app at $APP" >&2; exit 1; }

echo "==> installing on $DEVICE"
xcrun devicectl device install app --device "$DEVICE" "$APP"
echo "==> launching"
# The identifier set in Xcode (target › Signing & Capabilities), so a changed one still launches.
BUNDLE_ID="$(grep -m1 -oE 'PRODUCT_BUNDLE_IDENTIFIER = [^;]+' Prompter.xcodeproj/project.pbxproj | awk '{print $3}' | tr -d '"' || true)"
xcrun devicectl device process launch --device "$DEVICE" "${BUNDLE_ID:-com.example.prompter}" || \
  echo "Installed. If launch was refused, trust the developer in Settings › General › VPN & Device Management, then open Prompter."
