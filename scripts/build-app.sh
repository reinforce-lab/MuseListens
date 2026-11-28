#!/bin/zsh
# MuseListens.app を組み立てる。
#   scripts/build-app.sh            → build/MuseListens.app
#   scripts/build-app.sh --install  → ~/Applications/MuseListens.app にも置く
# 署名: SIGN_IDENTITY を指定しなければ、最初の Apple Development 証明書（無ければ ad-hoc）。
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release
APP=build/MuseListens.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/MuseListens "$APP/Contents/MacOS/MuseListens"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"   # 作り直しは scripts/make-icon.swift
cp Resources/Info.plist "$APP/Contents/Info.plist"

IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/{print $2; exit}')}"
IDENTITY="${IDENTITY:--}"
codesign --force --sign "$IDENTITY" "$APP"
codesign --verify --verbose=1 "$APP"
echo "built: $APP (signed by: $IDENTITY)"

if [[ "${1:-}" == "--install" ]]; then
  mkdir -p ~/Applications
  pkill -x MuseListens || true
  rm -rf ~/Applications/MuseListens.app
  cp -R "$APP" ~/Applications/MuseListens.app
  echo "installed: ~/Applications/MuseListens.app"
fi
