// FanWatchdog.swift -- fail-safe for manual fan control.
//
// If the app sets a fan to manual and then crashes, hangs or is killed with
// SIGKILL, the fan would stay at a fixed RPM forever. The app polls the helper
// every 1-5 s, so any IPC request counts as a heartbeat; when no request has
// arrived for `timeout` seconds while some fan is in manual mode, the helper
// restores macOS automatic fan control on its own.

import Foundation
import os

actor FanWatchdog {
    private let timeout: TimeInterval
    private var lastActivity = Date()
    private var manualFans: Set<Int> = []

    init(timeout: TimeInterval = 30) {
        self.timeout = timeout
    }

    func heartbeat() { lastActivity = Date() }
    func markManual(_ fan: Int) { manualFans.insert(fan) }
    func markAuto(_ fan: Int) { manualFans.remove(fan) }
    func markAllAuto() { manualFans.removeAll() }

    /// Returns the fans to restore if the heartbeat expired, and forgets them.
    func expiredManualFans() -> [Int] {
        guard !manualFans.isEmpty, Date().timeIntervalSince(lastActivity) > timeout else { return [] }
        let fans = manualFans.sorted()
        manualFans.removeAll()
        return fans
    }

    nonisolated func start(restore: @escaping @Sendable ([Int]) async -> Void) {
        Task.detached { [self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                let fans = await self.expiredManualFans()
                if !fans.isEmpty {
                    os_log(.error, "watchdog: no IPC heartbeat, restoring auto fan control")
                    await restore(fans)
                }
            }
        }
    }
}
