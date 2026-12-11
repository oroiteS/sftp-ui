#!/usr/bin/env bash
# Builds Go sftp-core and SwiftUI SFTPUI, assembles dist/SFTPUI.app (ad-hoc signed),
# and optionally creates a distributable DMG when --dmg is passed.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${VERSION:-0.1.0}"
BUNDLE_ID="com.sftpui.app"
APP_NAME="SFTPUI"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/$APP_NAME.app"
BUILD_DMG=0
BUILD_UNIVERSAL=0

for arg in "$@"; do
  case "$arg" in
    --dmg) BUILD_DMG=1 ;;
    --universal) BUILD_UNIVERSAL=1 ;;
    *)
      echo "Unknown option: $arg" >&2
      echo "Usage: $0 [--dmg] [--universal]" >&2
      exit 1
      ;;
  esac
done

mkdir -p "$DIST_DIR" "$ROOT_DIR/backend/bin"

echo "==> Building Go core engine (sftp-core v${VERSION})"
rm -f "$ROOT_DIR/backend/bin/sftp-core" "$ROOT_DIR/backend/bin/sftp-core-arm64" "$ROOT_DIR/backend/bin/sftp-core-amd64"
GO_LDFLAGS="-s -w -X sftp-ui/backend/internal/rpc.CoreVersion=${VERSION}"
if [[ "$BUILD_UNIVERSAL" == "1" ]]; then
  (cd "$ROOT_DIR/backend" && GOARCH=arm64 CGO_ENABLED=0 go build -trimpath -ldflags="$GO_LDFLAGS" -o "$ROOT_DIR/backend/bin/sftp-core-arm64" ./cmd/sftp-core)
  (cd "$ROOT_DIR/backend" && GOARCH=amd64 CGO_ENABLED=0 go build -trimpath -ldflags="$GO_LDFLAGS" -o "$ROOT_DIR/backend/bin/sftp-core-amd64" ./cmd/sftp-core)
  lipo -create \
    "$ROOT_DIR/backend/bin/sftp-core-arm64" \
    "$ROOT_DIR/backend/bin/sftp-core-amd64" \
    -output "$ROOT_DIR/backend/bin/sftp-core"
  rm -f "$ROOT_DIR/backend/bin/sftp-core-arm64" "$ROOT_DIR/backend/bin/sftp-core-amd64"
else
  (cd "$ROOT_DIR/backend" && CGO_ENABLED=0 go build -trimpath -ldflags="$GO_LDFLAGS" -o "$ROOT_DIR/backend/bin/sftp-core" ./cmd/sftp-core)
fi

echo "==> Building SwiftUI frontend ($APP_NAME Release)"
if [[ "$BUILD_UNIVERSAL" == "1" ]]; then
  (cd "$ROOT_DIR/frontend" && swift build -c release --arch arm64 --arch x86_64)
  SWIFT_BIN_DIR="$(cd "$ROOT_DIR/frontend" && swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"
else
  (cd "$ROOT_DIR/frontend" && swift build -c release)
  SWIFT_BIN_DIR="$(cd "$ROOT_DIR/frontend" && swift build -c release --show-bin-path)"
fi

FRONTEND_BIN="$SWIFT_BIN_DIR/$APP_NAME"
if [[ ! -x "$FRONTEND_BIN" ]]; then
  echo "Error: compiled binary not found at $FRONTEND_BIN" >&2
  exit 1
fi

echo "==> Generating macOS app icon"
TMP_ICON_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_ICON_DIR"' EXIT
ICONSET_DIR="$TMP_ICON_DIR/AppIcon.iconset"
swift "$ROOT_DIR/scripts/generate_icon.swift" "$ICONSET_DIR"
iconutil -c icns "$ICONSET_DIR" -o "$TMP_ICON_DIR/AppIcon.icns"

echo "==> Assembling $APP_BUNDLE"
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Helpers" "$APP_BUNDLE/Contents/Resources"

cp "$FRONTEND_BIN" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
cp "$ROOT_DIR/backend/bin/sftp-core" "$APP_BUNDLE/Contents/Helpers/sftp-core"
cp "$TMP_ICON_DIR/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
chmod +x "$APP_BUNDLE/Contents/MacOS/$APP_NAME" "$APP_BUNDLE/Contents/Helpers/sftp-core"

cat > "$APP_BUNDLE/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleDisplayName</key>
  <string>SFTP UI</string>
  <key>CFBundleExecutable</key>
  <string>$APP_NAME</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>$BUNDLE_ID</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>SFTP UI</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>$VERSION</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSApplicationCategoryType</key>
  <string>public.app-category.developer-tools</string>
  <key>LSMinimumSystemVersion</key>
  <string>15.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSPrincipalClass</key>
  <string>NSApplication</string>
</dict>
</plist>
EOF

echo "==> Ad-hoc signing $APP_BUNDLE"
codesign --force --deep --sign - "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"

if [[ "$BUILD_UNIVERSAL" == "1" ]]; then
  echo "==> Verifying universal binary architectures"
  lipo -info "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
  lipo -info "$APP_BUNDLE/Contents/Helpers/sftp-core"
fi

if [[ "$BUILD_DMG" == "1" ]]; then
  DMG_NAME="SFTPUI-${VERSION}.dmg"
  DMG_PATH="$DIST_DIR/$DMG_NAME"
  DMG_STAGE="$TMP_ICON_DIR/dmg-stage"
  mkdir -p "$DMG_STAGE"
  cp -R "$APP_BUNDLE" "$DMG_STAGE/"
  ln -s /Applications "$DMG_STAGE/Applications"
  rm -f "$DMG_PATH" "${DMG_PATH}.sha256"
  echo "==> Creating $DMG_PATH"
  hdiutil create -volname "SFTP UI" -srcfolder "$DMG_STAGE" -ov -format UDZO "$DMG_PATH" >/dev/null
  (cd "$DIST_DIR" && shasum -a 256 "$DMG_NAME" > "${DMG_NAME}.sha256")
  echo "DMG ready: $DMG_PATH"
  cat "${DMG_PATH}.sha256"
fi

echo "App bundle ready: $APP_BUNDLE"
