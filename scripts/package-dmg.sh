#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VENDOR_BIN="$PROJECT_DIR/vendor/bin"
DIST_DIR="$PROJECT_DIR/dist"
STAGE_DIR="$DIST_DIR/dmg-stage"
APP_NAME="ableton recorder.app"
APP_BUNDLE="$STAGE_DIR/$APP_NAME"
DMG_PATH="$DIST_DIR/ableton-recorder-v1.0-apple-silicon.dmg"

cd "$PROJECT_DIR"

mkdir -p "$VENDOR_BIN" "$DIST_DIR"

fetch_static_bin() {
    local name="$1"
    if [[ -x "$VENDOR_BIN/$name" ]]; then
        echo "==> usando $name estático en caché ($VENDOR_BIN/$name)"
        return
    fi
    echo "==> descargando $name estático arm64 (martin-riedl.de release)..."
    local tmp_zip="$VENDOR_BIN/${name}.zip"
    curl -fL "https://ffmpeg.martin-riedl.de/redirect/latest/macos/arm64/release/${name}.zip" -o "$tmp_zip"
    unzip -oq "$tmp_zip" -d "$VENDOR_BIN"
    rm -f "$tmp_zip"
    chmod +x "$VENDOR_BIN/$name"
    xattr -dr com.apple.quarantine "$VENDOR_BIN/$name" 2>/dev/null || true
}

fetch_static_bin "ffmpeg"
fetch_static_bin "ffprobe"

echo "==> verificando que ffmpeg/ffprobe no dependan de /opt/homebrew..."
for bin in ffmpeg ffprobe; do
    if otool -L "$VENDOR_BIN/$bin" | grep -q "/opt/homebrew\|/usr/local"; then
        echo "error: $bin depende de librerías locales no portables" >&2
        otool -L "$VENDOR_BIN/$bin" >&2
        exit 1
    fi
done

echo "==> compilando RecAbletonBar (release arm64)..."
swift build -c release --product RecAbletonBar

rm -rf "$STAGE_DIR" "$DMG_PATH"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources/bin"

cp "$PROJECT_DIR/.build/release/RecAbletonBar" "$APP_BUNDLE/Contents/MacOS/ableton-recorder"
cp "$VENDOR_BIN/ffmpeg" "$APP_BUNDLE/Contents/Resources/bin/ffmpeg"
cp "$VENDOR_BIN/ffprobe" "$APP_BUNDLE/Contents/Resources/bin/ffprobe"
if [[ -f "$PROJECT_DIR/Resources/link-setup-guide.png" ]]; then
    cp "$PROJECT_DIR/Resources/link-setup-guide.png" "$APP_BUNDLE/Contents/Resources/link-setup-guide.png"
    cp "$PROJECT_DIR/Resources/link-setup-guide.png" "$STAGE_DIR/link-setup-guide.png"
fi
if [[ -f "$PROJECT_DIR/Resources/AppIcon.icns" ]]; then
    cp "$PROJECT_DIR/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi
if [[ -f "$PROJECT_DIR/LICENSE.txt" ]]; then
    cp "$PROJECT_DIR/LICENSE.txt" "$STAGE_DIR/LICENSE.txt"
fi
chmod +x "$APP_BUNDLE/Contents/MacOS/ableton-recorder" \
         "$APP_BUNDLE/Contents/Resources/bin/ffmpeg" \
         "$APP_BUNDLE/Contents/Resources/bin/ffprobe"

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

echo "==> firmando bundle (ad-hoc)..."
codesign --force --deep --sign - "$APP_BUNDLE"

ln -s /Applications "$STAGE_DIR/Applications"

cat > "$STAGE_DIR/read_me.txt" <<'TXT'
ableton recorder (v1.0 beta — macos 15+ apple silicon)
independent open-source tool (gpl), not affiliated with ableton ag.

how to install & open (first time only):
1. drag "ableton recorder.app" into Applications.
2. open it once. since this free beta is not apple-notarized yet, macos may show an unverified developer alert:
   - click Done, then go to System Settings -> Privacy & Security -> scroll down -> click "Open Anyway".
3. when you click "record loop" for the first time, grant "Screen & System Audio Recording" permission to ableton recorder in System Settings -> Privacy & Security, then reopen the app.

2-step ableton link setup (see link-setup-guide.png):
1. in ableton live: Settings -> Link, Tempo & MIDI -> turn ON "Show Link Toggle" and "Start Stop Sync".
2. click the "Link" button at the top-left of ableton live and keep transport paused where you want to start.
3. click "record loop" — bpm syncs via link and stops after the configured bars (note: live menu-bar link beat-1 sync is still experimental; manual free mode and cli --bpm/--bars are verified on ableton live 12.4.2).

where videos are saved:
~/Movies/rec-ableton/

notes:
- captures ableton live's window and isolated internal audio natively (no obs, no virtual audio drivers).
- supports exact bpm + bars + custom time signature auto-stop, or manual free mode.
- bundled ffmpeg/ffprobe static binaries live inside the app bundle — no homebrew or terminal required.

source code & contact:
- repo: https://github.com/OchiSimone/ableton-recorder
- instagram: https://instagram.com/lisadiscos
- bandcamp: https://lisadiscos.bandcamp.com
- soundcloud: https://soundcloud.com/xx_ochi_xx
- email: ochiisimone@gmail.com
TXT

echo "==> creando imagen .dmg..."
hdiutil create -volname "ableton recorder" -srcfolder "$STAGE_DIR" -ov -format UDZO "$DMG_PATH"

echo "==> dmg listo: $DMG_PATH"
ls -lh "$DMG_PATH"
