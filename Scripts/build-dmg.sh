#!/bin/sh
set -eu

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Antigravity Usage Monitor"
APP_BUNDLE="$ROOT_DIR/build/${APP_NAME}.app"
VERSION="${APP_VERSION:-0.1.0}"
BUILD_ARCH="${BUILD_ARCH:-arm64}"
OUT_DIR="${OUT_DIR:-$ROOT_DIR/dist}"
DMG_NAME="AntigravityUsageMonitor-${VERSION}-macOS-${BUILD_ARCH}.dmg"
DMG_PATH="$OUT_DIR/$DMG_NAME"

NEED_BUILD=0
if [ ! -d "$APP_BUNDLE" ]; then
    NEED_BUILD=1
else
    EXISTING_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_BUNDLE/Contents/Info.plist" 2>/dev/null || true)"
    if [ "$EXISTING_VERSION" != "$VERSION" ]; then
        echo "==> Rebuilding .app (existing version '${EXISTING_VERSION:-none}' != '${VERSION}')..."
        NEED_BUILD=1
    fi
fi

if [ "$NEED_BUILD" -eq 1 ]; then
    APP_VERSION="$VERSION" BUILD_ARCH="$BUILD_ARCH" "$ROOT_DIR/Scripts/build-app.sh"
fi

mkdir -p "$OUT_DIR"
STAGING="$(mktemp -d)"
trap 'rm -rf "$STAGING"' EXIT

cp -R "$APP_BUNDLE" "$STAGING/"
ln -s /Applications "$STAGING/Applications"

rm -f "$DMG_PATH"
echo "==> Creating DMG: $DMG_PATH"
hdiutil create \
    -volname "$APP_NAME" \
    -srcfolder "$STAGING" \
    -ov \
    -format UDZO \
    "$DMG_PATH"

echo "==> Done: $DMG_PATH"
