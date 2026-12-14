#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
INSTALL_DIR="$HOME/Library/Input Methods"
TARGET_APP="$INSTALL_DIR/volley.app"

echo "==> Building Volley (Release)..."
xcodebuild \
  -project "$ROOT_DIR/volley.xcodeproj" \
  -scheme volley \
  -configuration Release \
  -derivedDataPath "$BUILD_DIR" \
  CODE_SIGN_IDENTITY="-" \
  CODE_SIGNING_REQUIRED=NO \
  build

BUILT_APP="$BUILD_DIR/Build/Products/Release/volley.app"
if [ ! -d "$BUILT_APP" ]; then
  echo "Error: Built app not found at $BUILT_APP" >&2
  exit 1
fi

echo "==> Installing to $TARGET_APP..."
mkdir -p "$INSTALL_DIR"
killall volley 2>/dev/null || true
rm -rf "$TARGET_APP"
cp -R "$BUILT_APP" "$TARGET_APP"

echo "==> Registering and enabling Volley Input Method..."
swift "$ROOT_DIR/scripts/register_ime.swift" "$TARGET_APP"

echo "==> Refreshing macOS Input Menu icon cache..."
killall TextInputMenuAgent 2>/dev/null || true

echo "==> Done! You can now switch to 'Volley 速录' from the macOS Input Menu."
