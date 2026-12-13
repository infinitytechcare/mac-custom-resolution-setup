#!/bin/bash
# Build the vdisplay CLI and the VDisplay menu bar app into build/.
#
#   ./build.sh           build both
#   ./build.sh install   build, then copy VDisplay.app to /Applications and open it
set -euo pipefail
cd "$(dirname "$0")"

OUT=build
APP="$OUT/VDisplay.app"
FLAGS=(-O -import-objc-header Shared/CGVirtualDisplay.h -target "$(uname -m)-apple-macos13.0")

mkdir -p "$OUT"

swiftc "${FLAGS[@]}" Shared/VirtualScreen.swift CLI/main.swift \
  -framework AppKit -o "$OUT/vdisplay"
echo "Built $OUT/vdisplay"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
swiftc "${FLAGS[@]}" Shared/VirtualScreen.swift App/main.swift \
  -framework AppKit -framework ServiceManagement -o "$APP/Contents/MacOS/VDisplay"
cp App/Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP" >/dev/null
# Keep the build copy out of Launchpad/Spotlight app lists, so only the installed
# /Applications copy shows up there.
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister \
  -u "$APP" 2>/dev/null || true
echo "Built $APP"

if [[ "${1:-}" == "install" ]]; then
  pkill -x VDisplay 2>/dev/null && sleep 1 || true
  rm -rf /Applications/VDisplay.app
  cp -R "$APP" /Applications/
  open /Applications/VDisplay.app
  echo "Installed /Applications/VDisplay.app"
fi
