// PeerAuth.swift -- authorization for IPC peers.
//
// A peer is accepted only if
//   1. its UID is root or the current console user (LOCAL_PEERCRED), and
//   2. it is root, or its code signature is valid AND its cdhash is one of the
//      hashes pinned at install time in a root-owned file (LOCAL_PEERTOKEN +
//      Security framework). Any other process of the same user — malware, a
//      script, a browser exploit — is rejected even though it shares the UID.

import Foundation
import Darwin
import Security
import os

enum PeerAuth {
    /// Root-owned file (written by HelperInstaller / setup.sh) listing the allowed cdhashes,
    /// one lowercase hex string per line.
    static let pinnedHashesPath = "/Library/Application Support/CurveFan/allowed-cdhashes"

    static func peerIsAuthorized(socket fd: Int32) -> Bool {
        guard let uid = peerUID(socket: fd) else { return false }
        if uid == 0 { return true }
        guard uid == currentConsoleUID() else {
            os_log(.error, "rejected IPC peer: uid %{public}d is not the console user", uid)
            return false
        }
        #if DEBUG
        // Debug builds (local smoke tests with fake SMC) skip signature pinning.
        if ProcessInfo.processInfo.environment["CURVEFAN_HELPER_FAKE_SMC"] == "1" { return true }
        #endif
        return peerCodeIsPinned(socket: fd)
    }

    static func peerUID(socket fd: Int32) -> uid_t? {
        var peer = xucred()
        var size = socklen_t(MemoryLayout<xucred>.stride)
        let result = withUnsafeMutablePointer(to: &peer) { pointer in
            pointer.withMemoryRebound(to: UInt8.self, capacity: MemoryLayout<xucred>.stride) { raw in
                getsockopt(fd, SOL_LOCAL, LOCAL_PEERCRED, raw, &size)
            }
        }
        guard result == 0, peer.cr_version == XUCRED_VERSION else { return nil }
        return uid_t(peer.cr_uid)
    }

    /// UID of the user currently logged in at the console (/dev/console owner).
    /// Uses stat(2) directly instead of spawning /usr/bin/stat for every connection.
    static func currentConsoleUID() -> uid_t {
        var st = stat()
        guard stat("/dev/console", &st) == 0 else { return 0 }
        return st.st_uid
    }

    // MARK: - Code signature pinning

    private static func peerCodeIsPinned(socket fd: Int32) -> Bool {
        var token = audit_token_t()
        var size = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) == 0 else {
            os_log(.error, "rejected IPC peer: no audit token")
            return false
        }
        let tokenData = withUnsafeBytes(of: &token) { Data($0) }
        let attributes = [kSecGuestAttributeAudit: tokenData] as CFDictionary

        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code else {
            os_log(.error, "rejected IPC peer: cannot resolve code object")
            return false
        }

        let pinned = loadPinnedHashes()
        guard !pinned.isEmpty else {
            os_log(.error, "rejected IPC peer: no pinned cdhash at %{public}@", pinnedHashesPath)
            return false
        }

        // A requirement of the form `cdhash H"..." or cdhash H"..."` makes the
        // Security framework check both signature validity and the hash.
        let requirementText = pinned.map { "cdhash H\"\($0)\"" }.joined(separator: " or ")
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(requirementText as CFString, [], &requirement) == errSecSuccess,
              let requirement else {
            os_log(.error, "rejected IPC peer: invalid pinned requirement")
            return false
        }
        let status = SecCodeCheckValidity(code, [], requirement)
        if status != errSecSuccess {
            os_log(.error, "rejected IPC peer: code signature not pinned (status %{public}d)", status)
            return false
        }
        return true
    }

    /// Reads the pin file only if it is a regular file owned by root and not
    /// writable by group/others; otherwise it is ignored (fail closed).
    private static func loadPinnedHashes() -> [String] {
        var st = stat()
        guard lstat(pinnedHashesPath, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_uid == 0,
              (st.st_mode & 0o022) == 0,
              let text = try? String(contentsOfFile: pinnedHashesPath, encoding: .utf8) else {
            return []
        }
        let hexDigits = CharacterSet(charactersIn: "0123456789abcdef")
        return text
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { $0.count == 40 && $0.unicodeScalars.allSatisfy(hexDigits.contains) }
    }
}
