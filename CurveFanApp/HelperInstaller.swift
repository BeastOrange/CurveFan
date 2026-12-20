import AppKit
import Foundation

/// Installs (or re-authorizes) the privileged helper from the app bundle using
/// the native macOS administrator password dialog.
///
/// Hardening compared with the previous implementation:
/// - no shell script is written to a user-writable temp file: the root script
///   is passed inline to `do shell script`, so it cannot be swapped before it runs;
/// - as root, the app bundle is first snapshotted into a root-only staging
///   directory; the helper, the signature checks and the pinned cdhash all come
///   from that snapshot, so nothing user-writable is read twice;
/// - the cdhash of the snapshotted app is pinned in a root-owned file; the helper
///   then accepts IPC only from that exact build (see `PeerAuth`).
///
/// Residual risk: without Developer ID signing the app itself is the root of
/// trust. Moving to `SMAppService.daemon` with a signed helper and a team-ID
/// requirement would remove the need for this script entirely.
@MainActor
enum HelperInstaller {

    private static let helperDst = "/Library/PrivilegedHelperTools/curvefan-helper"
    private static let plistDst  = "/Library/LaunchDaemons/com.curvefan.helper.plist"
    private static let pinDir    = "/Library/Application Support/CurveFan"

    /// Returns true if the helper binary is already installed.
    static var isInstalled: Bool {
        FileManager.default.fileExists(atPath: helperDst)
    }

    /// Shows a permission dialog and installs or re-authorizes the helper.
    /// `force` reinstalls even if a helper is present (outdated helper, or the
    /// app was updated and the helper no longer recognizes this build).
    /// Returns true if the helper is installed after this call.
    static func installIfNeeded(force: Bool = false) -> Bool {
        guard force || !isInstalled else { return true }

        let appPath = Bundle.main.bundlePath
        guard Bundle.main.path(forResource: "CurveFanHelper", ofType: nil) != nil else {
            showError("Embedded helper not found in app bundle. Re-download CurveFan.")
            return false
        }

        let alert = NSAlert()
        alert.messageText = force ? "CurveFan needs to re-authorize its helper" : "CurveFan needs to install a helper"
        alert.informativeText = force
            ? "The installed helper is outdated or does not recognize this build of CurveFan (for example after an update). macOS will ask for your password once to reinstall it and authorize this build."
            : "A privileged helper is required to read and control your fans. It will only accept commands from this build of CurveFan. macOS will ask for your password once."
        alert.addButton(withTitle: force ? "Re-authorize Helper" : "Install Helper")
        alert.addButton(withTitle: "Quit")
        alert.alertStyle = .informational
        if alert.runModal() != .alertFirstButtonReturn {
            NSApplication.shared.terminate(nil)
            return false
        }

        let script = rootScript(appPath: appPath)
        let appleScript = "do shell script \"\(appleScriptEscaped(script))\" with administrator privileges"
        var errDict: NSDictionary?
        NSAppleScript(source: appleScript)?.executeAndReturnError(&errDict)

        if let err = errDict {
            let code = err[NSAppleScript.errorNumber] as? Int
            let msg = err[NSAppleScript.errorMessage] as? String ?? "Unknown error"
            if code != -128 && !msg.contains("User cancelled") {
                showError("Helper installation failed: \(msg)")
            }
            return false
        }
        return isInstalled
    }

    /// The script run as root by `do shell script` (POSIX sh). Only `appPath`
    /// is interpolated, shell-quoted.
    static func rootScript(appPath: String) -> String {
        """
        set -eu
        APP=\(shellQuoted(appPath))
        LABEL=com.curvefan.helper
        HELPER_DST=\(shellQuoted(helperDst))
        PLIST_DST=\(shellQuoted(plistDst))
        PIN_DIR=\(shellQuoted(pinDir))
        STAGE="$(mktemp -d /private/var/tmp/curvefan-install.XXXXXX)"
        trap 'rm -rf "$STAGE"' EXIT
        ditto "$APP" "$STAGE/CurveFan.app"
        codesign --verify --strict "$STAGE/CurveFan.app"
        HELPER_SRC="$STAGE/CurveFan.app/Contents/Resources/CurveFanHelper"
        [ -f "$HELPER_SRC" ] && [ ! -L "$HELPER_SRC" ] || { echo "invalid embedded helper" >&2; exit 1; }
        codesign --verify --strict "$HELPER_SRC"
        APP_CDHASH="$(codesign -dvvv "$STAGE/CurveFan.app" 2>&1 | sed -n 's/^CDHash=//p' | head -1)"
        printf '%s' "$APP_CDHASH" | grep -Eq '^[0-9a-f]{40}$' || { echo "cannot read app CDHash" >&2; exit 1; }
        launchctl bootout "system/$LABEL" 2>/dev/null || true
        i=0
        while [ "$i" -lt 10 ]; do
            launchctl print "system/$LABEL" >/dev/null 2>&1 || break
            sleep 0.2
            i=$((i + 1))
        done
        rm -f /var/run/curvefan-helper.socket
        install -d -o root -g wheel -m 755 /Library/PrivilegedHelperTools
        install -o root -g wheel -m 755 "$HELPER_SRC" "$HELPER_DST"
        install -d -o root -g wheel -m 755 "$PIN_DIR"
        printf '%s\\n' "$APP_CDHASH" > "$STAGE/allowed-cdhashes"
        install -o root -g wheel -m 644 "$STAGE/allowed-cdhashes" "$PIN_DIR/allowed-cdhashes"
        cat > "$STAGE/helper.plist" <<'ENDPLIST'
        \(plistContent())
        ENDPLIST
        install -o root -g wheel -m 644 "$STAGE/helper.plist" "$PLIST_DST"
        launchctl enable "system/$LABEL"
        launchctl bootstrap system "$PLIST_DST"
        """
    }

    static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func appleScriptEscaped(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    private static func showError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "CurveFan couldn't install the helper"
        alert.informativeText = message
        alert.alertStyle = .critical
        alert.runModal()
    }

    private static func plistContent() -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key>      <string>com.curvefan.helper</string>
            <key>ProgramArguments</key>
            <array><string>/Library/PrivilegedHelperTools/curvefan-helper</string></array>
            <key>RunAtLoad</key>  <true/>
            <key>KeepAlive</key>  <true/>
            <key>StandardErrorPath</key> <string>/var/log/curvefan-helper.log</string>
            <key>StandardOutPath</key>   <string>/var/log/curvefan-helper.log</string>
        </dict>
        </plist>
        """
    }
}
