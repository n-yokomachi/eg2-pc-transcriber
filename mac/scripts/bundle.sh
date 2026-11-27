#!/bin/bash
# swift build -c release の結果から "G2 Captions.app" を作って署名する。
# --install を付けると /Applications に置き換えてコピーする。
set -euo pipefail

cd "$(dirname "$0")/.."
SIGN="G2 Captions Dev"
APP="build/G2 Captions.app"

swift build -c release
BIN="$(swift build -c release --show-bin-path)/G2Captions"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/G2Captions"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp Resources/MenuBarIcon.png Resources/MenuBarIcon@2x.png "$APP/Contents/Resources/"

codesign --force --options runtime \
  --entitlements Resources/G2Captions.entitlements \
  --sign "$SIGN" "$APP"
codesign --verify --strict "$APP"
echo "作成: $APP"

if [ "${1:-}" = "--install" ]; then
  if pgrep -x G2Captions >/dev/null; then
    osascript -e 'quit app "G2 Captions"' || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x G2Captions >/dev/null || break; sleep 0.5; done
  fi
  rm -rf "/Applications/G2 Captions.app"
  cp -R "$APP" "/Applications/G2 Captions.app"
  echo "インストール: /Applications/G2 Captions.app"
fi
