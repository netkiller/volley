#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${VERSION:-1.0}"
BUILD_DIR="${BUILD_DIR:-/tmp/volley-pkg-build}"
STAGE_DIR="$BUILD_DIR/stage"
PAYLOAD_DIR="$STAGE_DIR/payload"
SCRIPTS_DIR="$STAGE_DIR/scripts"
DIST_DIR="$ROOT_DIR/dist"

APP_SIGN_IDENTITY="${APP_SIGN_IDENTITY:--}"
INSTALLER_SIGN_IDENTITY="${INSTALLER_SIGN_IDENTITY:-}"

echo "==> Cleaning staging directory..."
rm -rf "$STAGE_DIR"
mkdir -p "$PAYLOAD_DIR" "$SCRIPTS_DIR" "$DIST_DIR"

echo "==> Building Volley 速录 (Release)..."
xcodebuild \
  -project "$ROOT_DIR/volley.xcodeproj" \
  -scheme volley \
  -configuration Release \
  -derivedDataPath "$BUILD_DIR/derived" \
  CODE_SIGN_IDENTITY="$APP_SIGN_IDENTITY" \
  CODE_SIGNING_REQUIRED=NO \
  build

BUILT_APP="$BUILD_DIR/derived/Build/Products/Release/volley.app"
if [ ! -d "$BUILT_APP" ]; then
  echo "Error: Built app not found at $BUILT_APP" >&2
  exit 1
fi

echo "==> Preparing payload and installer scripts..."
cp -R "$BUILT_APP" "$PAYLOAD_DIR/volley.app"
cp "$ROOT_DIR/scripts/pkg/postinstall" "$SCRIPTS_DIR/postinstall"
chmod 755 "$SCRIPTS_DIR/postinstall"

# Compile register_ime helper into a standalone binary so target Macs need no Xcode/Swift tools
swiftc -module-cache-path /tmp/swift_modcache -O \
  "$ROOT_DIR/scripts/register_ime.swift" \
  -o "$SCRIPTS_DIR/register_ime"
chmod 755 "$SCRIPTS_DIR/register_ime"

COMPONENT_PKG="$STAGE_DIR/volley-component.pkg"
echo "==> Building component package ($COMPONENT_PKG)..."
pkgbuild \
  --root "$PAYLOAD_DIR" \
  --identifier "cn.netkiller.inputmethod.volley.pkg" \
  --version "$VERSION" \
  --install-location "/Library/Input Methods" \
  --scripts "$SCRIPTS_DIR" \
  "$COMPONENT_PKG"

# Render Distribution.xml with version
DIST_XML="$STAGE_DIR/Distribution.xml"
sed "s/__VERSION__/$VERSION/g" "$ROOT_DIR/scripts/pkg/Distribution.xml" > "$DIST_XML"

FINAL_PKG="$DIST_DIR/Volley-${VERSION}.pkg"
rm -f "$FINAL_PKG"

echo "==> Building final installer package ($FINAL_PKG)..."
PRODUCTBUILD_ARGS=(
  --distribution "$DIST_XML"
  --resources "$ROOT_DIR/scripts/pkg"
  --package-path "$STAGE_DIR"
)
if [ -n "$INSTALLER_SIGN_IDENTITY" ]; then
  PRODUCTBUILD_ARGS+=(--sign "$INSTALLER_SIGN_IDENTITY")
fi
productbuild "${PRODUCTBUILD_ARGS[@]}" "$FINAL_PKG"

echo "==> Done! Package created at:"
ls -lh "$FINAL_PKG"
