#!/bin/bash
# Typechecks the app sources without a full build. Uses the real iOS SDK when Xcode is
# installed; otherwise compiles for Mac Catalyst (the macOS SDK ships UIKit/SwiftUI for it),
# which misses iOS-only APIs such as the iOS 26 camera aspect ratio.
set -euo pipefail
cd "$(dirname "$0")/.."
FILES=()
while IFS= read -r f; do FILES+=("$f"); done < <(find Prompter Core/Sources/PrompterCore -name '*.swift' | sort)
if IOS_SDK="$(xcrun --sdk iphoneos --show-sdk-path 2>/dev/null)" && [ -d "$IOS_SDK" ]; then
  swiftc -typecheck -swift-version 5 -target arm64-apple-ios17.0 -sdk "$IOS_SDK" -module-name Prompter "${FILES[@]}"
  echo "typecheck ok, iOS SDK (${#FILES[@]} files)"
else
  export DEVELOPER_DIR="${DEVELOPER_DIR:-/Library/Developer/CommandLineTools}"
  SDK="$(xcrun --sdk macosx --show-sdk-path)"
  swiftc -typecheck -swift-version 5 \
    -target arm64-apple-ios17.0-macabi -sdk "$SDK" \
    -Fsystem "$SDK/System/iOSSupport/System/Library/Frameworks" \
    -I "$SDK/System/iOSSupport/usr/lib/swift" \
    -module-name Prompter \
    "${FILES[@]}"
  echo "typecheck ok, Mac Catalyst fallback (${#FILES[@]} files)"
fi
