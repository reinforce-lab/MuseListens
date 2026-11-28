#!/bin/zsh
# SoundScope.app を組み立てる。
#   scripts/build-app.sh            → build/SoundScope.app
#   scripts/build-app.sh --install  → ~/Applications/SoundScope.app にも置く
# 署名: SIGN_IDENTITY を指定しなければ、最初の Apple Development 証明書（無ければ ad-hoc）。
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release
APP=build/SoundScope.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/SoundScope "$APP/Contents/MacOS/SoundScope"
cp Resources/Info.plist "$APP/Contents/Info.plist"

IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/{print $2; exit}')}"
IDENTITY="${IDENTITY:--}"
codesign --force --sign "$IDENTITY" "$APP"
codesign --verify --verbose=1 "$APP"
echo "built: $APP (signed by: $IDENTITY)"

if [[ "${1:-}" == "--install" ]]; then
  mkdir -p ~/Applications
  pkill -x SoundScope || true
  rm -rf ~/Applications/SoundScope.app
  cp -R "$APP" ~/Applications/SoundScope.app
  echo "installed: ~/Applications/SoundScope.app"
fi
