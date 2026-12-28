#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_BUNDLE="/Applications/ableton recorder.app"
LEGACY_BUNDLE="$PROJECT_DIR/RecAbletonBar.app"
BIN_DIR="$HOME/.local/bin"

cd "$PROJECT_DIR"

echo "==> cerrando instancias previas..."
pkill -x "RecAbletonBar" 2>/dev/null || true
pkill -x "ableton-recorder" 2>/dev/null || true
rm -rf "$LEGACY_BUNDLE"

echo "==> compilando rec-ableton y RecAbletonBar (release)..."
swift build -c release

RELEASE_DIR="$PROJECT_DIR/.build/release"
mkdir -p "$BIN_DIR"
ln -sfn "$RELEASE_DIR/rec-ableton" "$BIN_DIR/rec-ableton"

echo "==> instalando $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"

cp "$RELEASE_DIR/RecAbletonBar" "$APP_BUNDLE/Contents/MacOS/ableton-recorder"
if [[ -f "$PROJECT_DIR/Resources/link-setup-guide.png" ]]; then
    cp "$PROJECT_DIR/Resources/link-setup-guide.png" "$APP_BUNDLE/Contents/Resources/link-setup-guide.png"
fi
if [[ -f "$PROJECT_DIR/Resources/AppIcon.icns" ]]; then
    cp "$PROJECT_DIR/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi

cat > "$APP_BUNDLE/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>ableton recorder</string>
    <key>CFBundleDisplayName</key>
    <string>ableton recorder</string>
    <key>CFBundleIdentifier</key>
    <string>cl.simon.ableton-recorder</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleExecutable</key>
    <string>ableton-recorder</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSScreenCaptureUsageDescription</key>
    <string>ableton recorder needs permission to capture ableton live's window and internal audio into 9:16 video.</string>
    <key>NSLocalNetworkUsageDescription</key>
    <string>ableton recorder uses local network multicast to connect to ableton live via ableton link (bpm and start/stop sync).</string>
</dict>
</plist>
PLIST

echo "==> firmando $APP_BUNDLE (ad-hoc)..."
codesign --force --deep --sign - "$APP_BUNDLE"

echo "==> listo:"
echo "  cli: $BIN_DIR/rec-ableton -> $(readlink "$BIN_DIR/rec-ableton")"
echo "  app: $APP_BUNDLE"
