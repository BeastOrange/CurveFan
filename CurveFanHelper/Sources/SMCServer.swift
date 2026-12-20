// SMCServer.swift -- Unix socket lifecycle and per-connection accept loop.
// Each connection is handled concurrently on DispatchQueue.global().async.
// JSON encoder/decoder are created per connection to avoid shared mutable state.

import Foundation
import CurveFanCore
import Darwin
import os

actor SMCServer {
    private let path: String
    private let handler: CommandHandler
    private var listenFD: Int32 = -1
    private var acceptTask: Task<Void, Never>?
    private var ownerTask: Task<Void, Never>?

    init(path: String, handler: CommandHandler) {
        self.path = path
        self.handler = handler
    }

    /// Opens the listening socket and starts the accept loop.
    /// Fatal on socket/bind/listen failure (same as original behavior).
    func start() {
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { fatalError("socket() failed") }
        listenFD = fd

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        withUnsafeMutablePointer(to: &addr.sun_path) { pointer in
            pointer.withMemoryRebound(to: Int8.self, capacity: capacity) { buffer in
                _ = path.withCString { p in strncpy(buffer, p, capacity - 1) }
            }
        }

        let addrLength = socklen_t(MemoryLayout<sockaddr_un>.size)
        // Create the socket node with 0600 from the start so
        // there is no window between bind() and chmod() where it is reachable.
        let previousUmask = umask(0o077)
        let bindResult = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                Darwin.bind(fd, sockaddrPointer, addrLength)
            }
        }
        umask(previousUmask)
        guard bindResult == 0 else {
            fatalError("bind() failed: \(String(cString: strerror(errno)))")
        }

        Self.configureSocketPermissions(path: path)
        guard listen(fd, 5) == 0 else { fatalError("listen() failed") }
        os_log(.info, "listening on %{public}@", path)

        // Launch the blocking accept loop off the actor's executor using a snapshot of the fd.
        let acceptFD = listenFD
        acceptTask = Task.detached { [handler] in
            Self.runAcceptLoop(listenFD: acceptFD, handler: handler)
        }
        // The daemon starts at boot before anyone logs in (console owner = root),
        // and the console user can change: keep the socket owned by whoever is
        // at the console now.
        let socketPath = path
        ownerTask = Task.detached {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                Self.configureSocketPermissions(path: socketPath)
            }
        }
    }

    func stop() async {
        acceptTask?.cancel()
        acceptTask = nil
        ownerTask?.cancel()
        ownerTask = nil
        if listenFD >= 0 {
            close(listenFD)
            listenFD = -1
        }
        unlink(path)
    }

    /// Cap concurrent connections so a local peer cannot
    /// exhaust helper threads/file descriptors.
    private static let connectionSlots = DispatchSemaphore(value: 8)

    private static func runAcceptLoop(listenFD: Int32, handler: CommandHandler) {
        while !Task.isCancelled {
            connectionSlots.wait()
            let client = accept(listenFD, nil, nil)
            guard client >= 0 else {
                connectionSlots.signal()
                if Task.isCancelled { return }
                continue
            }
            // A peer that connects and never sends a full frame must not hold
            // a slot forever.
            var timeout = timeval(tv_sec: 5, tv_usec: 0)
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            var noSigPipe: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            DispatchQueue.global().async { [handler] in
                Task {
                    defer {
                        close(client)
                        connectionSlots.signal()
                    }
                    guard PeerAuth.peerIsAuthorized(socket: client) else {
                        os_log(.error, "rejected unauthorized IPC peer")
                        return
                    }
                    let encoder = JSONEncoder()
                    do {
                        let request = try receiveFrame(socket: client)
                        let response: IPCResponse
                        if let payload = try? IPCSerializer.decodeRequest(request) {
                            guard IPCSerializer.isCompatibleVersion(payload.version) else {
                                response = IPCResponse(
                                    success: false,
                                    value: nil,
                                    error: "unsupported IPC protocol version \(payload.version)"
                                )
                                let responseData = try encoder.encode(response)
                                try sendFrame(responseData, socket: client)
                                return
                            }
                            response = await handler.respond(to: payload.command)
                        } else {
                            response = IPCResponse(success: false, value: nil, error: "invalid command")
                        }
                        let responseData = try encoder.encode(response)
                        try sendFrame(responseData, socket: client)
                    } catch {
                        os_log(.error, "IPC error: %{public}@", error.localizedDescription)
                    }
                }
            }
        }
    }

    private static func configureSocketPermissions(path: String) {
        let consoleUID = PeerAuth.currentConsoleUID()
        var st = stat()
        // lstat + S_IFSOCK: never follow or chown anything that is not our socket.
        guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFSOCK else { return }
        if st.st_uid != consoleUID {
            lchown(path, consoleUID, 0)
        }
        // Root-only until a console user exists; never group-accessible.
        if (st.st_mode & 0o7777) != 0o600 {
            chmod(path, 0o600)
        }
    }
}

private func sendFrame(_ data: Data, socket: Int32) throws {
    let frame = try IPCFraming.encode(data)
    try frame.withUnsafeBytes { raw in
        try sendAll(raw, socket: socket)
    }
}

private func receiveFrame(socket: Int32) throws -> Data {
    var header = [UInt8](repeating: 0, count: 4)
    try readAll(into: &header, socket: socket)
    let length = try IPCFraming.decodeLength(header)
    var payload = [UInt8](repeating: 0, count: length)
    try readAll(into: &payload, socket: socket)
    return Data(payload)
}

private func sendAll(_ bytes: UnsafeRawBufferPointer, socket: Int32) throws {
    guard let base = bytes.baseAddress else { return }
    var sent = 0
    while sent < bytes.count {
        let n = send(socket, base.advanced(by: sent), bytes.count - sent, 0)
        guard n > 0 else { throw SMCError.invalidData("short IPC write") }
        sent += n
    }
}

private func readAll(into buffer: inout [UInt8], socket: Int32) throws {
    var received = 0
    while received < buffer.count {
        let remaining = buffer.count - received
        let n = buffer.withUnsafeMutableBytes { raw in
            recv(socket, raw.baseAddress!.advanced(by: received), remaining, 0)
        }
        guard n > 0 else { throw SMCError.invalidData("short IPC read") }
        received += n
    }
}
