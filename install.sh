#!/bin/bash
# install.sh — run from inside the mounted DMG: sudo bash /Volumes/CurveFan/install.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_SRC="$SCRIPT_DIR/CurveFan.app"
SETUP_SCRIPT="$APP_SRC/Contents/Resources/setup.sh"

[ "$(id -u)" != "0" ] && exec sudo "$0" "$@"

if [ ! -f "$SETUP_SCRIPT" ]; then
    echo "error: setup.sh not found in app bundle at $SETUP_SCRIPT" >&2
    exit 1
fi

echo "[1/2] Clearing quarantine..."
xattr -cr "$APP_SRC" 2>/dev/null || true
if [ -f "$SCRIPT_DIR/CurveFanHelper" ]; then
    xattr -cr "$SCRIPT_DIR/CurveFanHelper" 2>/dev/null || true
fi

echo "[2/2] Installing via bundled setup.sh..."
bash "$SETUP_SCRIPT"

echo ""
echo "Installation complete. Open CurveFan from /Applications."
echo ""
echo "If macOS still blocks the app:"
echo "  sudo xattr -cr /Applications/CurveFan.app"