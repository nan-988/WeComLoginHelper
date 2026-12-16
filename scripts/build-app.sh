#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="${APP_NAME:-企微登录助手}"
BUNDLE_ID="${BUNDLE_ID:-com.local.WeComLoginHelper}"
VERSION="${VERSION:-1.0.0}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
SIGN_IDENTITY="${SIGN_IDENTITY:-WeComLoginHelper Local}"
DIST_DIR="$ROOT_DIR/dist"
APP_PATH="$DIST_DIR/$APP_NAME.app"
CONTENTS_DIR="$APP_PATH/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"

echo "==> Building release binary (WeComLoginApp)..."
cd "$ROOT_DIR"
swift build -c release --product WeComLoginApp

BIN_PATH="$ROOT_DIR/.build/release/WeComLoginApp"
if [[ ! -x "$BIN_PATH" ]]; then
    echo "Error: release binary not found at $BIN_PATH" >&2
    exit 1
fi

echo "==> Assembling $APP_PATH..."
rm -rf "$APP_PATH"
mkdir -p "$MACOS_DIR"
cp "$BIN_PATH" "$MACOS_DIR/WeComLoginApp"
chmod +x "$MACOS_DIR/WeComLoginApp"

if [[ -f "$ROOT_DIR/Assets/AppIcon.icns" ]]; then
    mkdir -p "$CONTENTS_DIR/Resources"
    cp "$ROOT_DIR/Assets/AppIcon.icns" "$CONTENTS_DIR/Resources/AppIcon.icns"
fi

cat > "$CONTENTS_DIR/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>$APP_NAME</string>
    <key>CFBundleDisplayName</key>
    <string>$APP_NAME</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleExecutable</key>
    <string>WeComLoginApp</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$BUILD_NUMBER</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
</dict>
</plist>
EOF

if security find-identity -v -p codesigning | grep -q "$SIGN_IDENTITY"; then
    echo "==> Signing $APP_PATH with persistent local certificate ($SIGN_IDENTITY)..."
    codesign --force --deep --sign "$SIGN_IDENTITY" --identifier "$BUNDLE_ID" "$APP_PATH"
else
    echo "==> Notice: Trusted certificate '$SIGN_IDENTITY' not found; falling back to ad-hoc signing."
    echo "    Run ./scripts/setup-signing-cert.sh once so TCC Accessibility survives rebuilds."
    codesign --force --deep --sign - --identifier "$BUNDLE_ID" "$APP_PATH"
fi

codesign --verify --deep --strict "$APP_PATH"
codesign -dr - "$APP_PATH"

echo "==> Done: $APP_PATH"
