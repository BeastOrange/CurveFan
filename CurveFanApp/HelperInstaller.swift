import AppKit
import Foundation

/// Installs the privileged helper on first launch by delegating to the bundled
/// setup.sh script with administrator privileges via the native macOS password dialog.
@MainActor
enum HelperInstaller {

    private static let helperDst = "/Library/PrivilegedHelperTools/curvefan-helper"
    private static let launchDaemonPlist = "/Library/LaunchDaemons/com.curvefan.helper.plist"

    /// Returns true if the helper binary is already installed.
    static var isInstalled: Bool {
        FileManager.default.fileExists(atPath: helperDst)
    }

    /// Returns true if the helper install artifacts exist on disk.
    static var hasInstallArtifacts: Bool {
        FileManager.default.fileExists(atPath: helperDst)
            || FileManager.default.fileExists(atPath: launchDaemonPlist)
    }

    /// Shows a permission dialog and installs the helper if needed.
    /// Returns true if the helper is ready to use after this call.
    static func installIfNeeded(force: Bool = false) -> Bool {
        guard force || !isInstalled else { return true }

        guard let setupScript = bundledSetupScriptPath() else {
            showError("Bundled setup.sh not found in app bundle. Re-download CurveFan.")
            return false
        }

        let alert = NSAlert()
        alert.messageText = force ? "CurveFan needs to update its helper" : "CurveFan needs to install a helper"
        alert.informativeText = force
            ? "The installed helper is outdated and can't talk to this app build. macOS will ask for your password once to replace it."
            : "A privileged helper is required to read and control your fans. macOS will ask for your password once."
        alert.addButton(withTitle: force ? "Update Helper" : "Install Helper")
        alert.addButton(withTitle: "Quit")
        alert.alertStyle = .informational
        if alert.runModal() != .alertFirstButtonReturn {
            NSApplication.shared.terminate(nil)
            return false
        }

        let command = "bash \(shellQuoted(setupScript)) --helper-only"
        let appleScript = "do shell script \(appleScriptStringLiteral(command)) with administrator privileges"
        var errDict: NSDictionary?
        NSAppleScript(source: appleScript)?.executeAndReturnError(&errDict)

        if let err = errDict {
            let msg = err[NSAppleScript.errorMessage] as? String ?? "Unknown error"
            if !msg.contains("User cancelled") {
                showError("Helper installation failed: \(msg)")
            }
            return false
        }
        return isInstalled
    }

    private static func bundledSetupScriptPath() -> String? {
        Bundle.main.path(forResource: "setup", ofType: "sh")
    }

    private static func shellQuoted(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
    }

    private static func appleScriptStringLiteral(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    private static func showError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "CurveFan couldn't install the helper"
        alert.informativeText = message
        alert.alertStyle = .critical
        alert.runModal()
    }
}
