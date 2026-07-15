#!/bin/zsh
set -e
cd "$(dirname "$0")"

APP="$PWD/Prompt Pocket.app"
CONTENTS="$APP/Contents"
rm -rf "$APP"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources"
swiftc -swift-version 5 -O -framework AppKit Sources/main.swift -o "$CONTENTS/MacOS/PromptPocket"

cat > "$CONTENTS/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "https://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDisplayName</key><string>Prompt Pocket</string>
  <key>CFBundleExecutable</key><string>PromptPocket</string>
  <key>CFBundleIdentifier</key><string>local.promptpocket.app</string>
  <key>CFBundleName</key><string>Prompt Pocket</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP"
open "$APP"
