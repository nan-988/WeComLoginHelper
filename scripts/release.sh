#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT_DIR/scripts/version.env"

VERSION=""
NOTES=""
NOTES_FILE=""
DRY_RUN=0

while (( $# > 0 )); do
    case "$1" in
        --dry-run)
            DRY_RUN=1
            shift
            ;;
        --notes)
            NOTES="${2:-}"
            shift 2
            ;;
        --notes-file)
            NOTES_FILE="${2:-}"
            shift 2
            ;;
        -h|--help)
            cat <<'EOF'
用法：./scripts/release.sh [VERSION] [--notes "更新说明" | --notes-file path] [--dry-run]
示例：
  ./scripts/release.sh --dry-run
  ./scripts/release.sh 1.2.1 --notes "修复若干问题并优化体验"
EOF
            exit 0
            ;;
        *)
            if [[ -z "$VERSION" ]]; then
                VERSION="${1#v}"
                shift
            else
                echo "Error: Unknown argument '$1'" >&2
                exit 1
            fi
            ;;
    esac
done

VERSION="${VERSION:-$DEFAULT_VERSION}"
if [[ ! "$VERSION" =~ '^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$' ]]; then
    echo "Error: Invalid SemVer '$VERSION' (expected X.Y.Z)" >&2
    exit 1
fi

BUILD_NUMBER="$DEFAULT_BUILD_NUMBER"
if [[ "$VERSION" != "$DEFAULT_VERSION" ]]; then
    BUILD_NUMBER="$(( DEFAULT_BUILD_NUMBER + 1 ))"
fi

if (( ! DRY_RUN )); then
    CUR_BRANCH="$(git -C "$ROOT_DIR" branch --show-current)"
    if [[ "$CUR_BRANCH" != "main" ]]; then
        echo "Error: Must release from 'main' branch (current: '$CUR_BRANCH')." >&2
        exit 1
    fi
    if [[ -n "$(git -C "$ROOT_DIR" status --short)" ]]; then
        echo "Error: Working tree is not clean. Commit or stash changes first." >&2
        exit 1
    fi
    if git -C "$ROOT_DIR" rev-parse "v$VERSION" >/dev/null 2>&1; then
        echo "Error: Git tag 'v$VERSION' already exists." >&2
        exit 1
    fi
fi

echo "==> Running unit tests..."
cd "$ROOT_DIR"
if ! swift run --build-system native wecom-login-tests | tail -n 10; then
    echo "Error: Unit tests failed." >&2
    exit 1
fi

if (( ! DRY_RUN )) && [[ "$VERSION" != "$DEFAULT_VERSION" ]]; then
    cat > "$ROOT_DIR/scripts/version.env" <<EOF
DEFAULT_VERSION="$VERSION"
DEFAULT_BUILD_NUMBER="$BUILD_NUMBER"
EOF
fi

echo "==> Building Universal .app and .dmg (v$VERSION / build $BUILD_NUMBER)..."
VERSION="$VERSION" BUILD_NUMBER="$BUILD_NUMBER" "$ROOT_DIR/scripts/build-dmg.sh"

DIST_DIR="$ROOT_DIR/dist"
APP_NAME="企微登录助手"
ZIP_NAME="WeComLoginHelper-${VERSION}-universal.zip"
DMG_NAME="${APP_NAME}-${VERSION}.dmg"
SUMS_NAME="SHA256SUMS.txt"

echo "==> Creating auto-update archive dist/$ZIP_NAME..."
rm -f "$DIST_DIR/$ZIP_NAME" "$DIST_DIR/$SUMS_NAME"
ditto -c -k --sequesterRsrc --keepParent "$DIST_DIR/$APP_NAME.app" "$DIST_DIR/$ZIP_NAME"

echo "==> Generating dist/$SUMS_NAME..."
(cd "$DIST_DIR" && shasum -a 256 "$ZIP_NAME" "$DMG_NAME" > "$SUMS_NAME")
cat "$DIST_DIR/$SUMS_NAME"
(cd "$DIST_DIR" && shasum -a 256 -c "$SUMS_NAME")

if (( DRY_RUN )); then
    echo "==> Dry run complete! Artifacts ready in $DIST_DIR:"
    ls -lh "$DIST_DIR/$ZIP_NAME" "$DIST_DIR/$DMG_NAME" "$DIST_DIR/$SUMS_NAME"
    exit 0
fi

if [[ "$VERSION" != "$DEFAULT_VERSION" ]]; then
    git add scripts/version.env
    git commit -m "chore(release): bump version to v$VERSION"
fi

git tag -a "v$VERSION" -m "v$VERSION"

PUSH_ARGS=()
if ! git ls-remote --exit-code origin >/dev/null 2>&1; then
    SYS_HTTP_PORT="$(scutil --proxy 2>/dev/null | awk '/HTTPPort/ {print $3; exit}')"
    if [[ -n "$SYS_HTTP_PORT" ]]; then
        PUSH_ARGS=(-c "http.proxy=http://127.0.0.1:${SYS_HTTP_PORT}" -c "https.proxy=http://127.0.0.1:${SYS_HTTP_PORT}")
    fi
fi

echo "==> Pushing main and tag v$VERSION..."
git "${PUSH_ARGS[@]}" push origin main
git "${PUSH_ARGS[@]}" push origin "v$VERSION"

echo "==> Publishing GitHub Release v$VERSION..."
RELEASE_ARGS=(
    release create "v$VERSION"
    "$DIST_DIR/$ZIP_NAME"
    "$DIST_DIR/$DMG_NAME"
    "$DIST_DIR/$SUMS_NAME"
    --title "v$VERSION"
)
if [[ -n "$NOTES_FILE" ]]; then
    RELEASE_ARGS+=(--notes-file "$NOTES_FILE")
elif [[ -n "$NOTES" ]]; then
    RELEASE_ARGS+=(--notes "$NOTES")
else
    RELEASE_ARGS+=(--generate-notes)
fi

gh "${RELEASE_ARGS[@]}"
echo "==> Released v$VERSION successfully!"
