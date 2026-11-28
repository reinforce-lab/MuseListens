#!/bin/zsh
# MuseListens.app を組み立てる。
#   scripts/build-app.sh            → build/MuseListens.app（このMacのアーキテクチャ）
#   scripts/build-app.sh --install  → ~/Applications/MuseListens.app にも置く
#   scripts/build-app.sh --release  → Apple silicon + Intel のユニバーサル、ad-hoc 署名、
#                                     build/MuseListens-<版>-macos.zip と .sha256 を作る（配布用）
# 署名: SIGN_IDENTITY を指定しなければ、最初の Apple Development 証明書（無ければ ad-hoc）。
#       配布用（--release）は常に ad-hoc。個人の証明書名を配布物に残さないため。
set -euo pipefail
cd "$(dirname "$0")/.."

MODE="${1:-}"
APP=build/MuseListens.app

if [[ "$MODE" == "--release" ]]; then
  # アーキテクチャごとにビルドして lipo で束ねる（--arch を2つ並べる方式は SwiftPM の版によって失敗するため）
  # 版によっては出力先が共通になるので、作業フォルダもアーキテクチャごとに分ける
  for A in arm64 x86_64; do swift build -c release --arch "$A" --scratch-path ".build/release-$A"; done
  mkdir -p build
  BIN=build/MuseListens-universal
  lipo -create -output "$BIN" \
    "$(swift build -c release --arch arm64 --scratch-path .build/release-arm64 --show-bin-path)/MuseListens" \
    "$(swift build -c release --arch x86_64 --scratch-path .build/release-x86_64 --show-bin-path)/MuseListens"
  IDENTITY="-"
else
  swift build -c release
  BIN="$(swift build -c release --show-bin-path)/MuseListens"
  IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/{print $2; exit}')}"
  IDENTITY="${IDENTITY:--}"
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/MuseListens"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"   # 作り直しは scripts/make-icon.swift

codesign --force --sign "$IDENTITY" "$APP"
codesign --verify --verbose=1 "$APP"
echo "built: $APP (signed by: $IDENTITY)"

if [[ "$MODE" == "--install" ]]; then
  mkdir -p ~/Applications
  pkill -x MuseListens || true
  rm -rf ~/Applications/MuseListens.app
  cp -R "$APP" ~/Applications/MuseListens.app
  echo "installed: ~/Applications/MuseListens.app"
fi

if [[ "$MODE" == "--release" ]]; then
  VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)
  ZIP="build/MuseListens-${VERSION}-macos.zip"
  rm -f "$ZIP" "$ZIP.sha256"
  ditto -c -k --keepParent "$APP" "$ZIP"
  (cd build && shasum -a 256 "$(basename "$ZIP")" > "$(basename "$ZIP").sha256")
  echo "release: $ZIP"
  cat "$ZIP.sha256"
fi
