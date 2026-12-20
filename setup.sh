#!/bin/bash
set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

SOCKET_PATH="/var/run/curvefan-helper.socket"
HELPER_BIN="/Library/PrivilegedHelperTools/curvefan-helper"
PLIST_PATH="/Library/LaunchDaemons/com.curvefan.helper.plist"
APP_DEST="/Applications/CurveFan.app"
PIN_DIR="/Library/Application Support/CurveFan"

log_info()  { echo -e "${GREEN}[INFO]${NC} $1"; }
log_warn()  { echo -e "${YELLOW}[WARN]${NC} $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $1"; }

bundled_app_root() {
    local resources_dir="$1"
    local contents_dir

    contents_dir="$(cd "$resources_dir/.." 2>/dev/null && pwd -P)" || return 1
    if [ "$(basename "$contents_dir")" != "Contents" ]; then
        return 1
    fi
    if [ ! -f "$contents_dir/Info.plist" ]; then
        return 1
    fi

    cd "$contents_dir/.." && pwd -P
}

check_status() {
    echo "CurveFan Installation Status:"
    echo "=============================="
    if pgrep -f curvefan-helper > /dev/null 2>&1; then
        echo -e "  Helper daemon: ${GREEN}RUNNING${NC}"
    else
        echo -e "  Helper daemon: ${RED}NOT RUNNING${NC}"
    fi
    if [ -f "$PIN_DIR/allowed-cdhashes" ]; then
        echo -e "  Pinned app:    ${GREEN}$(tr '\n' ' ' < "$PIN_DIR/allowed-cdhashes")${NC}"
    else
        echo -e "  Pinned app:    ${RED}NONE (helper will reject the app)${NC}"
    fi
    if [ -f "$HELPER_BIN" ]; then
        echo -e "  Helper binary: ${GREEN}$HELPER_BIN${NC}"
    else
        echo -e "  Helper binary: ${RED}NOT INSTALLED${NC}"
    fi
    if [ -f "$PLIST_PATH" ]; then
        echo -e "  LaunchDaemon:  ${GREEN}$PLIST_PATH${NC}"
    else
        echo -e "  LaunchDaemon:  ${RED}NOT INSTALLED${NC}"
    fi
    if [ -d "$APP_DEST" ]; then
        echo -e "  App bundle:    ${GREEN}$APP_DEST${NC}"
    else
        echo -e "  App bundle:    ${RED}NOT INSTALLED${NC}"
    fi
    if [ -S "$SOCKET_PATH" ]; then
        echo -e "  Socket:        ${GREEN}$SOCKET_PATH${NC}"
        ls -l "$SOCKET_PATH"
    else
        echo -e "  Socket:        ${YELLOW}NOT ACTIVE${NC}"
    fi
}

do_install() {
    SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd -P)"
    APP_BUNDLE_SRC="$(bundled_app_root "$SCRIPT_DIR" || true)"

    # Prefer the bundled helper/app (DMG install path). Fall back to a
    # repo-side release build when running setup.sh from a source checkout.
    if [ -f "$SCRIPT_DIR/CurveFanHelper" ]; then
        HELPER_SRC="$SCRIPT_DIR/CurveFanHelper"
    elif [ -f .build/release/CurveFanHelper ]; then
        HELPER_SRC=".build/release/CurveFanHelper"
    elif [ -f .build/apple/Products/Release/CurveFanHelper ]; then
        HELPER_SRC=".build/apple/Products/Release/CurveFanHelper"
    else
        if [ "$(id -u)" = "0" ] && [ -n "${SUDO_USER:-}" ]; then
            log_info "Building as $SUDO_USER to avoid root-owned .build artifacts..."
            sudo -u "$SUDO_USER" swift build -c release || { log_error "Build failed"; exit 1; }
            sudo -u "$SUDO_USER" bash build_app.sh release || { log_error "App bundle build failed"; exit 1; }
        else
            log_info "Building CurveFan..."
            swift build -c release || { log_error "Build failed"; exit 1; }
            bash build_app.sh release || { log_error "App bundle build failed"; exit 1; }
        fi
        HELPER_SRC=".build/release/CurveFanHelper"
    fi

    log_info "Verifying helper and app signatures before replacing the running daemon..."
    if [ ! -f "$HELPER_SRC" ] || [ -L "$HELPER_SRC" ]; then
        log_error "Invalid or missing CurveFanHelper binary at $HELPER_SRC"
        exit 1
    fi

    local IN_PLACE_APP=0
    if [ -n "$APP_BUNDLE_SRC" ] && [ -d "$APP_DEST" ] && [ "$APP_BUNDLE_SRC" = "$(cd "$APP_DEST" && pwd -P)" ]; then
        APP_SRC="$APP_DEST"
        IN_PLACE_APP=1
    elif [ -n "$APP_BUNDLE_SRC" ]; then
        APP_SRC="$APP_BUNDLE_SRC"
    elif [ -d ".build/release/CurveFan.app" ]; then
        APP_SRC=".build/release/CurveFan.app"
    else
        log_error "Cannot find CurveFan.app to install"
        exit 1
    fi

    STAGE="$(sudo mktemp -d /private/var/tmp/curvefan-setup.XXXXXX)"
    trap 'sudo rm -rf "$STAGE"' EXIT
    sudo ditto "$APP_SRC" "$STAGE/CurveFan.app"
    sudo cp "$HELPER_SRC" "$STAGE/CurveFanHelper"
    sudo codesign --verify --strict "$STAGE/CurveFanHelper" || { log_error "Helper signature invalid"; exit 1; }
    sudo codesign --verify --strict "$STAGE/CurveFan.app" || { log_error "App signature invalid"; exit 1; }
    APP_CDHASH="$(sudo codesign -dvvv "$STAGE/CurveFan.app" 2>&1 | sed -n 's/^CDHash=//p' | head -1)"
    if ! printf '%s' "$APP_CDHASH" | grep -Eq '^[0-9a-f]{40}$'; then
        log_error "Cannot read CDHash of $APP_SRC"
        exit 1
    fi

    log_info "Stopping the running helper (it restores auto fan control on SIGTERM)..."
    sudo launchctl bootout system/com.curvefan.helper 2>/dev/null || true
    for _ in {1..10}; do
        sudo launchctl print system/com.curvefan.helper >/dev/null 2>&1 || break
        sleep 0.2
    done

    if [ -e "$SOCKET_PATH" ]; then
        log_info "Removing stale socket at $SOCKET_PATH..."
        sudo rm -f "$SOCKET_PATH" || true
    fi

    log_info "Installing helper daemon..."
    sudo install -d -o root -g wheel -m 755 /Library/PrivilegedHelperTools
    sudo install -o root -g wheel -m 755 "$STAGE/CurveFanHelper" "$HELPER_BIN"
    log_info "Helper binary installed"

    if [ "$IN_PLACE_APP" = "1" ]; then
        log_info "App bundle already at $APP_DEST (in-place helper install)"
    else
        log_info "Installing app bundle..."
        sudo rm -rf "$APP_DEST"
        sudo ditto "$STAGE/CurveFan.app" "$APP_DEST"
        log_info "App installed at $APP_DEST"
    fi
    sudo chown -R root:wheel "$APP_DEST"
    sudo chmod -R u+rwX,go+rX "$APP_DEST"

    # Pin the cdhash of the verified snapshot: the helper accepts IPC
    # only from this exact build.
    log_info "Authorizing $APP_DEST for the helper..."
    sudo install -d -o root -g wheel -m 755 "$PIN_DIR"
    printf '%s\n' "$APP_CDHASH" | sudo tee "$STAGE/allowed-cdhashes" > /dev/null
    sudo install -o root -g wheel -m 644 "$STAGE/allowed-cdhashes" "$PIN_DIR/allowed-cdhashes"

    log_info "Setting up LaunchDaemon..."
    SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd -P)"
    if [ -f "$SCRIPT_DIR/com.curvefan.helper.plist" ]; then
        sudo cp "$SCRIPT_DIR/com.curvefan.helper.plist" "$PLIST_PATH"
    else
        sudo tee "$PLIST_PATH" > /dev/null << 'PLISTEOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.curvefan.helper</string>
    <key>ProgramArguments</key>
    <array>
        <string>/Library/PrivilegedHelperTools/curvefan-helper</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>StandardErrorPath</key>
    <string>/var/log/curvefan-helper.log</string>
    <key>StandardOutPath</key>
    <string>/var/log/curvefan-helper.log</string>
</dict>
</plist>
PLISTEOF
    fi
    sudo chown root:wheel "$PLIST_PATH"
    sudo chmod 644 "$PLIST_PATH"

    log_info "Loading daemon..."
    sudo launchctl enable system/com.curvefan.helper
    sudo launchctl bootstrap system "$PLIST_PATH"

    local ready=0
    for _ in {1..20}; do
        if pgrep -f curvefan-helper > /dev/null 2>&1 && [ -S "$SOCKET_PATH" ]; then
            ready=1
            break
        fi
        sleep 0.5
    done

    if [ "$ready" = "1" ]; then
        log_info "CurveFan helper daemon is running"
    else
        log_error "Daemon failed to start. Check logs: /var/log/curvefan-helper.log"
        if [ -f /var/log/curvefan-helper.log ]; then
            echo "----- Last 30 lines of helper log -----"
            tail -30 /var/log/curvefan-helper.log || true
            echo "---------------------------------------"
        fi
        sudo launchctl print system/com.curvefan.helper 2>&1 || true
        exit 1
    fi

    log_info ""
    log_info "Installation complete!"
    log_info "You can now use the CurveFan app."
    log_info ""
    log_warn "If the app does not open, run: sudo xattr -cr $APP_DEST"
}

case "${1:-}" in
    --check)
        check_status
        exit 0
        ;;
    --uninstall)
        echo "Use uninstall.sh instead"
        exit 0
        ;;
    *)
        if [ "$(id -u)" != "0" ]; then
            log_warn "This script needs sudo for daemon installation."
            log_info "Running with sudo..."
        fi
        do_install
        ;;
esac
