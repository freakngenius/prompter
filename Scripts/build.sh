#!/bin/bash
# Builds Prompter with xcodebuild.
#   Scripts/build.sh sim       Simulator build, signed to run locally (no team needed), so it
#                              carries an application-identifier and the Keychain works there
#   Scripts/build.sh device    iPhone build, signed with your Xcode account (TEAM=XXXXXXXXXX to pick a team)
# Products go to ~/Library/Developer/Xcode/DerivedData/Prompter-CLI, outside any synced folder.
set -euo pipefail
cd "$(dirname "$0")/.."
TARGET="${1:-sim}"
DERIVED="$HOME/Library/Developer/Xcode/DerivedData/Prompter-CLI"
LOG="/tmp/prompter-build-$TARGET.txt"

team_id() {
  if [ -n "${TEAM:-}" ]; then echo "$TEAM"; return; fi
  # The team picked in Xcode (target › Signing & Capabilities) is saved in the project.
  local picked
  picked="$(grep -m1 -oE 'DEVELOPMENT_TEAM = [A-Z0-9]{10}' Prompter.xcodeproj/project.pbxproj | awk '{print $3}')"
  if [ -n "$picked" ]; then echo "$picked"; return; fi
  # Otherwise the first team Xcode knows about (Settings › Accounts).
  defaults read com.apple.dt.Xcode IDEProvisioningTeamByIdentifier 2>/dev/null \
    | sed -n 's/.*teamID = \([A-Z0-9]\{10\}\);.*/\1/p' | head -1
}

case "$TARGET" in
  sim)
    xcodebuild -project Prompter.xcodeproj -scheme Prompter -configuration Debug \
      -destination 'generic/platform=iOS Simulator' -derivedDataPath "$DERIVED" \
      CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= build > "$LOG" 2>&1 || { grep -E "error:" "$LOG" | sort -u | head -40; echo "build failed, full log: $LOG"; exit 1; }
    echo "$DERIVED/Build/Products/Debug-iphonesimulator/Prompter.app"
    ;;
  device)
    TEAM_ID="$(team_id)"
    if [ -z "$TEAM_ID" ]; then
      echo "No development team found. Open Xcode › Settings › Accounts, add your Apple ID, then rerun (or pass TEAM=XXXXXXXXXX)." >&2
      exit 2
    fi
    # A free (personal) team can only sign for registered devices, so build for the attached
    # iPhone when we know it: Xcode registers it and makes the profile.
    DEST='generic/platform=iOS'
    [ -n "${DEVICE_UDID:-}" ] && DEST="id=$DEVICE_UDID"
    xcodebuild -project Prompter.xcodeproj -scheme Prompter -configuration Release \
      -destination "$DEST" -derivedDataPath "$DERIVED" \
      -allowProvisioningUpdates -allowProvisioningDeviceRegistration \
      DEVELOPMENT_TEAM="$TEAM_ID" build > "$LOG" 2>&1 || { grep -E "error:" "$LOG" | sort -u | head -40; echo "build failed, full log: $LOG"; exit 1; }
    echo "$DERIVED/Build/Products/Release-iphoneos/Prompter.app"
    ;;
  *)
    echo "usage: Scripts/build.sh sim|device" >&2
    exit 64
    ;;
esac
