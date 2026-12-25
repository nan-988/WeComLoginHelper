#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT_DIR/scripts/version.env"
APP_NAME="${APP_NAME:-企微登录助手}"
BUNDLE_ID="${BUNDLE_ID:-com.local.WeComLoginHelper}"
VERSION="${VERSION:-$DEFAULT_VERSION}"
BUILD_NUMBER="${BUILD_NUMBER:-$DEFAULT_BUILD_NUMBER}"
SIGN_IDENTITY="${SIGN_IDENTITY:-WeComLoginHelper Local}"

has_codesign_identity() {
    local needle="$1"
    local identities="$2"
    [[ -n "$needle" ]] && [[ "$identities" == *"\"$needle\""* || "$identities" == *" $needle "* ]]
}
ARCHS="${ARCHS:-arm64 x86_64}"
DIST_DIR="$ROOT_DIR/dist"
APP_PATH="$DIST_DIR/$APP_NAME.app"
CONTENTS_DIR="$APP_PATH/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"

cd "$ROOT_DIR"
BUILT_BINS=()
for arch in ${=ARCHS}; do
    echo "==> Building release binary (WeComLoginApp) for $arch..."
    if build_output=$(swift build -c release --arch "$arch" --product WeComLoginApp 2>&1); then
        print -r -- "$build_output"
    else
        build_status=$?
        print -ru2 -- "$build_output"
        [[ "$build_output" == *"Could not initialize build system"*"Unknown error parsing property list"* ]] || exit "$build_status"
        echo "==> Swift Build could not parse a property list. Retrying $arch with SwiftPM's native build system."
        swift build --build-system native -c release --arch "$arch" --product WeComLoginApp
    fi

    arch_bin="$ROOT_DIR/.build/${arch}-apple-macosx/release/WeComLoginApp"
    if [[ ! -x "$arch_bin" ]]; then
        bin_dir="$(swift build --build-system native -c release --arch "$arch" --show-bin-path 2>/dev/null | tail -n 1)"
        arch_bin="$bin_dir/WeComLoginApp"
    fi
    if [[ ! -x "$arch_bin" ]]; then
        echo "Error: release binary for $arch not found at $arch_bin" >&2
        exit 1
    fi
    BUILT_BINS+=("$arch_bin")
done

echo "==> Assembling $APP_PATH..."
rm -rf "$APP_PATH"
mkdir -p "$MACOS_DIR"
if (( ${#BUILT_BINS[@]} == 1 )); then
    cp "${BUILT_BINS[1]}" "$MACOS_DIR/WeComLoginApp"
else
    echo "==> Creating Universal Binary with lipo (${ARCHS})..."
    lipo -create "${BUILT_BINS[@]}" -output "$MACOS_DIR/WeComLoginApp"
fi
chmod +x "$MACOS_DIR/WeComLoginApp"
lipo -info "$MACOS_DIR/WeComLoginApp"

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

VALID_IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null || true)"
if has_codesign_identity "$SIGN_IDENTITY" "$VALID_IDENTITIES"; then
    echo "==> Signing $APP_PATH with persistent local certificate ($SIGN_IDENTITY)..."
    codesign --force --sign "$SIGN_IDENTITY" --identifier "$BUNDLE_ID" "$APP_PATH"
else
    echo "==> Notice: Trusted certificate '$SIGN_IDENTITY' not found; falling back to ad-hoc signing."
    echo "    Run ./scripts/setup-signing-cert.sh once so TCC Accessibility survives rebuilds."
    codesign --force --sign - --identifier "$BUNDLE_ID" "$APP_PATH"
fi

codesign --verify --deep --strict "$APP_PATH"
codesign -dr - "$APP_PATH"

echo "==> Done: $APP_PATH"
