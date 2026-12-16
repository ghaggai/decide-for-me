#!/bin/bash
# Builds "Decide For Me.app" on your Mac and puts it in Applications.
set -euo pipefail
cd "$(dirname "$0")"

if ! xcode-select -p >/dev/null 2>&1; then
  echo "Apple's command line tools are needed. A window will open: click Install."
  echo "When it finishes, run this script again."
  xcode-select --install
  exit 1
fi

APP="build/Decide For Me.app"
rm -rf build
mkdir -p "$APP/Contents/MacOS"
swiftc -O -parse-as-library -o "$APP/Contents/MacOS/DecideForMe" Sources/*.swift

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Decide For Me</string>
  <key>CFBundleIdentifier</key><string>com.ghaggai.decideforme</string>
  <key>CFBundleExecutable</key><string>DecideForMe</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP"

if [ "${1:-}" = "--build-only" ]; then exit 0; fi

DEST="/Applications"
[ -w "$DEST" ] || { DEST="$HOME/Applications"; mkdir -p "$DEST"; }
# Close the old version if it is running, so it can be replaced.
osascript -e 'tell application "Decide For Me" to quit' >/dev/null 2>&1 || true
pkill -x DecideForMe >/dev/null 2>&1 || true
sleep 1
rm -rf "$DEST/Decide For Me.app"
cp -R "$APP" "$DEST/"
echo "Installed in $DEST"
open "$DEST/Decide For Me.app"
