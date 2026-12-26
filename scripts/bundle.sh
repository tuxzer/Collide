#!/usr/bin/env bash
# Build Collide.app (menu bar app) into ./build. macOS only.
#   scripts/bundle.sh            # release build
#   scripts/bundle.sh debug      # debug build
# COLLIDE_ARCH=arm64 builds for Apple silicon on an Intel Mac.
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-release}"
APP="build/Collide.app"

FLAGS=(-c "$CONFIG")
if [ -n "${COLLIDE_ARCH:-}" ]; then FLAGS+=(--arch "$COLLIDE_ARCH"); fi
swift build "${FLAGS[@]}"
BIN="$(swift build "${FLAGS[@]}" --show-bin-path)/Collide"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Collide"
cp Resources/Info.plist "$APP/Contents/Info.plist"
if [ -n "${COLLIDE_VERSION:-}" ]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $COLLIDE_VERSION" \
    -c "Set :CFBundleVersion ${COLLIDE_BUILD:-1}" "$APP/Contents/Info.plist"
fi

# App icon from the logo PNG.
if [ -f Design/logo-1024.png ]; then
  ICONSET="build/AppIcon.iconset"
  rm -rf "$ICONSET"; mkdir -p "$ICONSET"
  for s in 16 32 128 256 512; do
    sips -z $s $s Design/logo-1024.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) Design/logo-1024.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
fi

# Ad-hoc sign so macOS can remember the Accessibility grant. Set
# COLLIDE_SIGN_IDENTITY to a real "Apple Development" identity to keep the
# grant across rebuilds (ad-hoc signatures change on every build).
codesign --force --deep --sign "${COLLIDE_SIGN_IDENTITY:--}" "$APP"

echo "Built $APP"
