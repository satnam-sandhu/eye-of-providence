#!/bin/bash
# Eye of Providence installer
#
# From a checkout (builds from source, installs to /Applications, launches):
#   scripts/install.sh [--no-open]
#
# One-liner (downloads the latest release zip; no Xcode needed):
#   curl -fsSL https://raw.githubusercontent.com/satnam-sandhu/eye-of-providence/main/scripts/install.sh | bash
#
# Build from source via the one-liner:
#   curl -fsSL https://raw.githubusercontent.com/satnam-sandhu/eye-of-providence/main/scripts/install.sh | bash -s -- --source
set -euo pipefail

REPO="satnam-sandhu/eye-of-providence"
GIT_URL="https://github.com/$REPO.git"
ZIP_URL="https://github.com/$REPO/releases/latest/download/Eye.of.Providence-arm64.zip"
APP_NAME="Eye of Providence"
DEST="/Applications/$APP_NAME.app"

OPEN_AFTER=1
FORCE_SOURCE=0

for arg in "$@"; do
    case "$arg" in
        --no-open) OPEN_AFTER=0 ;;
        --source) FORCE_SOURCE=1 ;;
        -h|--help)
            cat <<EOF
Eye of Providence installer

USAGE
  scripts/install.sh [--source] [--no-open]

  curl -fsSL https://raw.githubusercontent.com/$REPO/main/scripts/install.sh | bash
  curl -fsSL https://raw.githubusercontent.com/$REPO/main/scripts/install.sh | bash -s -- --source

Without arguments in a checkout it builds from source. When piped it downloads
the latest GitHub release zip (no Xcode required), installs
"$APP_NAME.app" into /Applications, removes the quarantine flag, and launches it.
EOF
            exit 0
            ;;
    esac
done

SCRIPT_PATH="${BASH_SOURCE[0]:-}"
ROOT=""
if [[ -n "$SCRIPT_PATH" && -f "$SCRIPT_PATH" ]]; then
    ROOT="$(cd "$(dirname "$SCRIPT_PATH")/.." && pwd)"
fi

TMP_DIR=""
cleanup() {
    if [[ -n "$TMP_DIR" && -d "$TMP_DIR" ]]; then
        rm -rf "$TMP_DIR"
    fi
}
trap cleanup EXIT

quit_running() {
    osascript -e 'tell application id "local.eyeofprovidence.monitor" to quit' >/dev/null 2>&1 || true
    pkill -f "$APP_NAME.app/Contents/MacOS/EyeOfProvidenceApp" >/dev/null 2>&1 || true
    sleep 1
}

install_app() {
    local src="$1"
    if [[ ! -d "$src" ]]; then
        echo "error: app bundle not found at $src" >&2
        exit 1
    fi
    if [[ ! -w /Applications ]]; then
        echo "error: /Applications is not writable by $(whoami)." >&2
        exit 1
    fi
    quit_running
    rm -rf "$DEST"
    ditto "$src" "$DEST"
    xattr -dr com.apple.quarantine "$DEST" >/dev/null 2>&1 || true
    echo "Installed: $DEST"
}

APP_PATH=""

# Piped one-liner: prefer the prebuilt release, fall back to building from source.
if [[ "$FORCE_SOURCE" == 0 && -z "$ROOT" ]]; then
    TMP_DIR="$(mktemp -d)"
    echo "==> Downloading the latest Eye of Providence release…"
    if curl -fsSL "$ZIP_URL" -o "$TMP_DIR/app.zip"; then
        mkdir -p "$TMP_DIR/unpacked"
        ditto -x -k "$TMP_DIR/app.zip" "$TMP_DIR/unpacked"
        APP_PATH="$(find "$TMP_DIR/unpacked" -maxdepth 4 -name "$APP_NAME.app" -type d | head -n 1)"
        if [[ -z "$APP_PATH" ]]; then
            echo "error: $APP_NAME.app was not found in the release archive." >&2
            exit 1
        fi
    else
        echo "==> Prebuilt release unavailable; falling back to building from source…"
        FORCE_SOURCE=1
    fi
fi

if [[ -z "$APP_PATH" ]]; then
    if [[ -n "$ROOT" && -f "$ROOT/Package.swift" && "$FORCE_SOURCE" == 0 ]]; then
        BUILD_ROOT="$ROOT"
        echo "==> Building from local checkout…"
    else
        command -v git >/dev/null 2>&1 || { echo "error: git is required to build from source." >&2; exit 1; }
        command -v swift >/dev/null 2>&1 || { echo "error: Swift/Xcode is required to build from source. Install Xcode, or omit --source to use the release download." >&2; exit 1; }
        if [[ -z "$TMP_DIR" ]]; then
            TMP_DIR="$(mktemp -d)"
        fi
        echo "==> Cloning $REPO…"
        git clone --depth 1 "$GIT_URL" "$TMP_DIR/src" >/dev/null 2>&1
        BUILD_ROOT="$TMP_DIR/src"
    fi
    "$BUILD_ROOT/scripts/build_app.sh" release
    APP_PATH="$BUILD_ROOT/dist/$APP_NAME.app"
fi

install_app "$APP_PATH"

if [[ "$OPEN_AFTER" == 1 ]]; then
    open "$DEST"
    echo "Launched Eye of Providence (look for the ● dot in the menu bar)."
fi
