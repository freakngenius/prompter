#!/bin/bash
# Builds "Prompter Remote.app" (mac/) into build/mac.noindex/ and installs it in ~/Applications.
# Run it again after the remote's code (remote/) changes: the app carries its own copy.
#   --no-install   build and sign only; leave ~/Applications alone
# PROMPTER_APP_DIR overrides the install folder.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"

install=1
for arg in "$@"; do
  case "$arg" in
    --no-install) install=0 ;;
    *) echo "Usage: Scripts/build-mac.sh [--no-install]" >&2; exit 2 ;;
  esac
done

# .noindex keeps Spotlight from listing the build copy as a second "Prompter Remote" beside the
# installed one.
out="$ROOT/build/mac.noindex"
lsregister=/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework/Versions/A/Support/lsregister
app="$out/Prompter Remote.app"
dest="${PROMPTER_APP_DIR:-$HOME/Applications}"
target="$dest/Prompter Remote.app"

# Replacing an app that is open leaves the running copy without its files. ps prints each program's
# path alone here, so the check cannot match its own grep, and the list is read into a variable
# first: under pipefail, grep -q closing the pipe early can fail the pipeline and hide a match.
refuse_if_open() {
  local running
  running="$(ps -axo comm=)"
  if grep -Fxq "$target/Contents/MacOS/Prompter Remote" <<<"$running"; then
    echo "Prompter Remote is open. Quit it, then run this again."
    exit 1
  fi
}
# Asked before the build, so the answer does not take a compile to arrive.
if [ "$install" -eq 1 ]; then refuse_if_open; fi
work="$out/.work"
rm -rf "$work"
mkdir -p "$work"
trap 'rm -rf "$work"' EXIT

echo "Compiling the app"
swift build -c release --package-path mac --product PrompterRemote > "$work/swift-build.txt" 2>&1 || { cat "$work/swift-build.txt"; exit 1; }
bin="$(swift build -c release --package-path mac --show-bin-path)/PrompterRemote"

echo "Drawing the icon"
swiftc -O mac/make-icon.swift -o "$work/make-icon" > "$work/icon-build.txt" 2>&1 || { cat "$work/icon-build.txt"; exit 1; }
"$work/make-icon" Prompter/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png "$work/icon.png"
mkdir "$work/AppIcon.iconset"
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" "$work/icon.png" --out "$work/AppIcon.iconset/icon_${size}x${size}.png" >/dev/null
  sips -z $((size * 2)) $((size * 2)) "$work/icon.png" --out "$work/AppIcon.iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$work/AppIcon.iconset" -o "$work/AppIcon.icns"

echo "Assembling $app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/remote"
cp "$bin" "$app/Contents/MacOS/Prompter Remote"
cp mac/Info.plist "$app/Contents/Info.plist"
plutil -replace CFBundleVersion -string "$(date +%Y%m%d%H%M)" "$app/Contents/Info.plist"
cp "$work/AppIcon.icns" "$app/Contents/Resources/AppIcon.icns"
cp remote/server.mjs "$app/Contents/Resources/remote/server.mjs"
cp -R remote/public "$app/Contents/Resources/remote/public"

# An app opened from the Dock gets a bare PATH, so record where node is now. The path is kept as found
# (not symlink-resolved) so a Homebrew upgrade that moves the real binary does not break it.
config="$app/Contents/Resources/config.json"
json_string() { printf '"%s"' "$(printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | tr -d '\000-\037')"; }
if node_path="$(command -v node)" && [ -n "$node_path" ]; then
  printf '{"node": %s, "path": %s}\n' "$(json_string "$node_path")" "$(json_string "$PATH")" > "$config"
else
  echo "Note: node is not on this PATH; the app will look in the usual places when it starts."
  printf '{"path": %s}\n' "$(json_string "$PATH")" > "$config"
fi

# A stable signature lets macOS remember the Local Network permission across rebuilds; ad hoc changes each time.
identity="$(security find-identity -v -p codesigning 2>/dev/null | awk '/"Apple Development/ && !seen++ { print $2 }' || true)"
if [ -n "$identity" ]; then
  echo "Signing with this Mac's Apple Development certificate"
  codesign --force --sign "$identity" --timestamp=none "$app" > "$work/codesign.txt" 2>&1 || { cat "$work/codesign.txt"; exit 1; }
else
  echo "Note: no Apple Development certificate found, so signing ad hoc. macOS may ask again for Local Network access after each rebuild."
  codesign --force --sign - "$app" > "$work/codesign.txt" 2>&1 || { cat "$work/codesign.txt"; exit 1; }
fi
codesign --verify --strict "$app"
# Launch Services may know the build copy from an earlier build or from Finder showing the folder;
# quick launch must open the installed one.
"$lsregister" -u "$app" >/dev/null 2>&1 || true

if [ "$install" -eq 0 ]; then
  echo "Built $app"
  exit 0
fi

# Again, in case it was opened while this was building.
refuse_if_open

mkdir -p "$dest"
# Copy beside the target, then swap, so the install folder never holds a half-copied app.
staging="$dest/.Prompter Remote.app.installing"
old="$dest/.Prompter Remote.app.old"
rm -rf "$staging" "$old"
ditto "$app" "$staging"
if [ -e "$target" ]; then mv "$target" "$old"; fi
mv "$staging" "$target"
rm -rf "$old"
"$lsregister" -f "$target" || true
echo "$target"
