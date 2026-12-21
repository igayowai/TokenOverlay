#!/usr/bin/env bash
# Builds the release app, signs it into a staging bundle, replaces ~/Applications/TokenOverlay.app, and starts it.
# A running copy is quit only after the staged bundle is signed. Usage: script/install.sh [--no-open]
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="0.11.0"
BUNDLE_ID="com.igayowai.TokenOverlay"
APP="$HOME/Applications/TokenOverlay.app"

swift build -c release --product CodexTokenOverlayMac
BIN="$(swift build -c release --show-bin-path)/CodexTokenOverlayMac"

STAGE_ROOT="$(mktemp -d)"
trap 'rm -rf "$STAGE_ROOT"' EXIT
STAGE="$STAGE_ROOT/TokenOverlay.app"
mkdir -p "$STAGE/Contents/MacOS" "$STAGE/Contents/Resources"
cp "$BIN" "$STAGE/Contents/MacOS/TokenOverlay"
# The partner Claude Code plugin (src/claude-mod), copied to <data>/claude-mod when switched on (ClaudeModSetup).
rsync -a --exclude 'types/' --exclude '*.test.ts' --exclude '.DS_Store' ../src/claude-mod/ "$STAGE/Contents/Resources/claude-mod/"
cat > "$STAGE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>TokenOverlay</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleName</key><string>TokenOverlay</string>
  <key>CFBundleDisplayName</key><string>TokenOverlay</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
# A stable signature keeps the Accessibility permission across rebuilds (script/make-signing-identity.sh).
IDENTITY="TokenOverlay Local Signing"
if security find-certificate -c "$IDENTITY" >/dev/null 2>&1; then
  codesign --force --sign "$IDENTITY" --identifier "$BUNDLE_ID" "$STAGE"
else
  echo "note: no '$IDENTITY' identity, signing ad-hoc (permissions reset on each build)"
  codesign --force --sign - --identifier "$BUNDLE_ID" "$STAGE"
fi

osascript -e 'tell application id "'"$BUNDLE_ID"'" to quit' >/dev/null 2>&1 || true
for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -f "$APP/Contents/MacOS/TokenOverlay" >/dev/null || break; sleep 0.5; done
pkill -f "$APP/Contents/MacOS/TokenOverlay" 2>/dev/null || true

mkdir -p "$HOME/Applications"
rm -rf "$APP"
mv "$STAGE" "$APP"
echo "installed: $APP"
if [[ "${1:-}" != "--no-open" ]]; then open "$APP"; fi
