#!/usr/bin/env bash
# TossPortfolio.app 번들을 만든다.
#   ./build-app.sh            → ./dist/TossPortfolio.app
#   ./build-app.sh --install  → 만든 뒤 /Applications 로 복사
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="TossPortfolio"
APP="dist/$APP_NAME.app"
REPO_ROOT="$(cd ../.. && pwd)"

swift build -c release
BIN="$(swift build -c release --show-bin-path)/$APP_NAME"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/$APP_NAME"

# 아이콘: PWA 아이콘(512px)에서 icns 생성
ICON_SRC="$REPO_ROOT/public/pwa-512.png"
if [ -f "$ICON_SRC" ]; then
  SET="$(mktemp -d)/AppIcon.iconset"; mkdir -p "$SET"
  for s in 16 32 128 256 512; do
    sips -z $s $s "$ICON_SRC" --out "$SET/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) "$ICON_SRC" --out "$SET/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$SET" -o "$APP/Contents/Resources/AppIcon.icns"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Toss 포트폴리오</string>
  <key>CFBundleDisplayName</key><string>Toss 포트폴리오</string>
  <key>CFBundleIdentifier</key><string>local.toss-trading.portfolio</string>
  <key>CFBundleExecutable</key><string>$APP_NAME</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>TossEnvFile</key><string>$REPO_ROOT/.env</string>
</dict>
</plist>
PLIST

# 로컬 실행용 ad-hoc 서명
codesign --force --deep --sign - "$APP"
echo "built: $(pwd)/$APP"

if [ "${1:-}" = "--install" ]; then
  rm -rf "/Applications/$APP_NAME.app"
  cp -R "$APP" "/Applications/$APP_NAME.app"
  echo "installed: /Applications/$APP_NAME.app"
fi
