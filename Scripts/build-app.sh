#!/bin/sh
set -eu

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Antigravity Usage Monitor"
EXEC_NAME="AntigravityUsageMonitor"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/${APP_NAME}.app"
BUILD_ARCH="${BUILD_ARCH:-arm64}"
CODESIGN_IDENTITY="${CODESIGN_IDENTITY:--}"

cd "$ROOT_DIR"

echo "==> Building release binary (${BUILD_ARCH})..."
swift build -c release --arch "$BUILD_ARCH"

BIN_DIR="$(swift build -c release --arch "$BUILD_ARCH" --show-bin-path)"
BIN_PATH="$BIN_DIR/$EXEC_NAME"

if [ ! -f "$BIN_PATH" ]; then
    echo "Error: compiled binary not found at $BIN_PATH" >&2
    exit 1
fi

echo "==> Assembling ${APP_NAME}.app..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/$EXEC_NAME"
chmod +x "$APP_BUNDLE/Contents/MacOS/$EXEC_NAME"
cp "$ROOT_DIR/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
if [ -n "${APP_VERSION:-}" ]; then
    APP_BUILD_VERSION="${APP_BUILD_VERSION:-$APP_VERSION}"
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $APP_VERSION" "$APP_BUNDLE/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $APP_BUILD_VERSION" "$APP_BUNDLE/Contents/Info.plist"
fi
if [ -f "$ROOT_DIR/Resources/AppIcon.icns" ]; then
    cp "$ROOT_DIR/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi

echo "==> Signing with identity: ${CODESIGN_IDENTITY}"
codesign --force --sign "$CODESIGN_IDENTITY" "$APP_BUNDLE"

echo "==> Verifying signature..."
codesign --verify --strict --verbose=2 "$APP_BUNDLE"

echo "==> Done: $APP_BUNDLE"
