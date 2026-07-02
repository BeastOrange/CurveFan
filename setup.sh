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

log_info()  { echo -e "${GREEN}[INFO]${NC} $1"; }
log_warn()  { echo -e "${YELLOW}[WARN]${NC} $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $1"; }

run_privileged() {
    if [ "$(id -u)" = "0" ]; then
        "$@"
    else
        sudo "$@"
    fi
}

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

resolve_helper_src() {
    local script_dir="$1"

    if [ -f "$script_dir/CurveFanHelper" ]; then
        echo "$script_dir/CurveFanHelper"
        return 0
    fi
    if [ -f .build/release/CurveFanHelper ]; then
        echo ".build/release/CurveFanHelper"
        return 0
    fi
    if [ -f .build/apple/Products/Release/CurveFanHelper ]; then
        echo ".build/apple/Products/Release/CurveFanHelper"
        return 0
    fi
    return 1
}

maybe_build_release_artifacts() {
    if [ "$(id -u)" = "0" ] && [ -n "${SUDO_USER:-}" ]; then
        log_info "Building as $SUDO_USER to avoid root-owned .build artifacts..."
        sudo -u "$SUDO_USER" swift build -c release || { log_error "Build failed"; exit 1; }
        sudo -u "$SUDO_USER" bash build_app.sh release || { log_error "App bundle build failed"; exit 1; }
    else
        log_info "Building CurveFan..."
        swift build -c release || { log_error "Build failed"; exit 1; }
        bash build_app.sh release || { log_error "App bundle build failed"; exit 1; }
    fi
}

install_helper_binary() {
    local helper_src="$1"

    log_info "Installing helper daemon..."
    run_privileged mkdir -p /Library/PrivilegedHelperTools

    if [ ! -f "$helper_src" ]; then
        log_error "Cannot find CurveFanHelper binary at $helper_src"
        exit 1
    fi

    run_privileged cp "$helper_src" "$HELPER_BIN"
    run_privileged chown root:wheel "$HELPER_BIN"
    run_privileged chmod 755 "$HELPER_BIN"
    log_info "Helper binary installed"
}

stop_old_daemon() {
    log_info "Stopping any running helper processes..."
    run_privileged pkill -9 -f curvefan-helper 2>/dev/null || true
    sleep 0.5

    if [ -e "$SOCKET_PATH" ]; then
        log_info "Removing stale socket at $SOCKET_PATH..."
        run_privileged rm -f "$SOCKET_PATH" || true
    fi
}

install_launch_daemon_plist() {
    local script_dir="$1"
    local plist_src="$script_dir/com.curvefan.helper.plist"

    log_info "Setting up LaunchDaemon..."
    if [ ! -f "$plist_src" ]; then
        log_error "Missing LaunchDaemon template at $plist_src"
        exit 1
    fi

    run_privileged cp "$plist_src" "$PLIST_PATH"
    run_privileged chown root:wheel "$PLIST_PATH"
    run_privileged chmod 644 "$PLIST_PATH"
}

load_daemon() {
    log_info "Loading daemon..."
    run_privileged launchctl unload "$PLIST_PATH" 2>/dev/null || true
    run_privileged launchctl load -w "$PLIST_PATH"
    run_privileged launchctl kickstart -k system/com.curvefan.helper 2>/dev/null || true
}

wait_for_socket() {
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
        return 0
    fi

    log_error "Daemon failed to start. Check logs: /var/log/curvefan-helper.log"
    if [ -f /var/log/curvefan-helper.log ]; then
        echo "----- Last 30 lines of helper log -----"
        tail -30 /var/log/curvefan-helper.log || true
        echo "---------------------------------------"
    fi
    run_privileged launchctl print system/com.curvefan.helper 2>&1 || true
    return 1
}

install_app_bundle() {
    local script_dir="$1"
    local app_bundle_src
    app_bundle_src="$(bundled_app_root "$script_dir" || true)"

    if [ -n "$app_bundle_src" ] && [ -d "$APP_DEST" ] && [ "$app_bundle_src" = "$(cd "$APP_DEST" && pwd -P)" ]; then
        log_info "App bundle already at $APP_DEST (in-place helper install)"
        return 0
    fi

    log_info "Installing app bundle..."
    run_privileged rm -rf "$APP_DEST"
    local app_src=""
    if [ -n "$app_bundle_src" ]; then
        app_src="$app_bundle_src"
    elif [ -d ".build/release/CurveFan.app" ]; then
        app_src=".build/release/CurveFan.app"
    else
        log_error "Cannot find CurveFan.app to install"
        exit 1
    fi
    run_privileged cp -R "$app_src" "$APP_DEST"
    run_privileged chown -R root:wheel "$APP_DEST"
    run_privileged chmod -R u+rwX,go+rX "$APP_DEST"
    log_info "App installed at $APP_DEST"
}

do_install_helper_only() {
    local script_dir
    script_dir="$(cd "$(dirname "$0")" && pwd -P)"

    local helper_src
    if ! helper_src="$(resolve_helper_src "$script_dir")"; then
        maybe_build_release_artifacts
        helper_src="$(resolve_helper_src "$script_dir")" || {
            log_error "Cannot find CurveFanHelper binary"
            exit 1
        }
    fi

    install_helper_binary "$helper_src"
    stop_old_daemon
    install_launch_daemon_plist "$script_dir"
    load_daemon
    wait_for_socket || exit 1

    log_info "Helper installation complete."
}

do_install() {
    local script_dir
    script_dir="$(cd "$(dirname "$0")" && pwd -P)"

    do_install_helper_only
    install_app_bundle "$script_dir"

    log_info ""
    log_info "Installation complete!"
    log_info "You can now use the CurveFan app."
    log_info ""
    log_warn "If the app does not open, run: sudo xattr -cr $APP_DEST"
}

check_status() {
    echo "CurveFan Installation Status:"
    echo "=============================="
    if pgrep -f curvefan-helper > /dev/null 2>&1; then
        echo -e "  Helper daemon: ${GREEN}RUNNING${NC}"
    else
        echo -e "  Helper daemon: ${RED}NOT RUNNING${NC}"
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

case "${1:-}" in
    --check)
        check_status
        exit 0
        ;;
    --helper-only)
        if [ "$(id -u)" != "0" ]; then
            log_warn "Helper installation needs administrator privileges."
        fi
        do_install_helper_only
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