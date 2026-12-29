#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT_DIR/scripts/version.env"
APP_NAME="${APP_NAME:-企微登录助手}"
VERSION="${VERSION:-$DEFAULT_VERSION}"
DIST_DIR="$ROOT_DIR/dist"
APP_PATH="$DIST_DIR/$APP_NAME.app"
DMG_PATH="$DIST_DIR/$APP_NAME-$VERSION.dmg"

if [[ "${1:-}" != "--skip-build" ]] || [[ ! -d "$APP_PATH" ]]; then
    APP_NAME="$APP_NAME" VERSION="$VERSION" "$ROOT_DIR/scripts/build-app.sh"
else
    PLIST_PATH="$APP_PATH/Contents/Info.plist"
    if [[ ! -f "$PLIST_PATH" ]]; then
        echo "Error: Missing Info.plist at $PLIST_PATH; cannot verify version for --skip-build." >&2
        exit 1
    fi
    APP_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST_PATH" 2>/dev/null || true)"
    if [[ "$APP_VERSION" != "$VERSION" ]]; then
        echo "Error: Version mismatch for --skip-build: $APP_PATH has CFBundleShortVersionString='${APP_VERSION:-<missing>}', expected '$VERSION'." >&2
        exit 1
    fi
fi

STAGING_DIR="$(mktemp -d)"
trap 'rm -rf "$STAGING_DIR"' EXIT

echo "==> Preparing DMG staging folder..."
ditto "$APP_PATH" "$STAGING_DIR/$APP_NAME.app"
ln -s /Applications "$STAGING_DIR/Applications"

cat > "$STAGING_DIR/使用说明.txt" <<'EOF'
企微登录助手 · 使用说明
========================

运行环境：
- macOS 14 及以上（Apple Silicon / Intel 通用）
- 本机已安装并登录 Mac 版「企业微信」

说明与安全提示：
- 本镜像用于个人自用或内部测试验证；若面向团队正式分发，建议由企业 IT 渠道分发或使用 Apple Developer 证书完成签名与公证。
- 请勿在首次使用前跳过系统安全检查；如遇到系统来源提示，请参见 Apple 官方《在 Mac 上安全地打开 App》。
- 临时登录链接属于敏感凭据，目标会话仅建议使用「文件传输助手」等本人可见会话，勿发送至同事或工作群。

使用步骤：
1. 将「企微登录助手.app」拖入「Applications（应用程序）」文件夹并打开。首次安装默认显示菜单栏和 Dock 图标，检测到旧版设置时保留仅菜单栏。
   点按 Dock 图标可打开偏好设置，右键点按可截图、扫码或贴图。
   若找不到菜单栏图标，在「应用程序」中再次打开已运行的助手，在「通用与快捷键 → 显示模式」选择「菜单栏和 Dock 栏」或「仅 Dock 栏」。
2. 首次按快捷键 ⌥⇧L 时，按弹窗提示在「系统设置 → 隐私与安全性 → 辅助功能」中勾选「企微登录助手」。
3. 若所在公司使用自建单点登录（SSO）域名而非官方 open.work.weixin.qq.com，请打开「偏好设置…」，在「域名白名单」中补充公司扫码域名（及确认页跳转域名）。
4. 日常建议保持「企业微信」主窗口打开或按 ⌘H 隐藏在后台；浏览器出现扫码登录页时按 ⌥⇧L 框选单个二维码即可。
5. 在「偏好设置…」中，可设置本人可见的目标会话、自定义全局快捷键及开机自启。
EOF

echo "==> Creating $DMG_PATH..."
rm -f "$DMG_PATH"
hdiutil create \
    -volname "$APP_NAME" \
    -srcfolder "$STAGING_DIR" \
    -ov \
    -format UDZO \
    "$DMG_PATH"

echo "==> Verifying $DMG_PATH..."
hdiutil verify "$DMG_PATH"
ls -lh "$DMG_PATH"
