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
    private var lastActivity = ProcessInfo.processInfo.systemUptime
    private var manualFans: Set<Int> = []

    init(timeout: TimeInterval = 30) {
        self.timeout = timeout
    }

    func heartbeat() { lastActivity = ProcessInfo.processInfo.systemUptime }
    func markManual(_ fan: Int) { manualFans.insert(fan) }
    func markAuto(_ fan: Int) { manualFans.remove(fan) }
    func markAllAuto() { manualFans.removeAll() }

    /// Returns the fans to restore and the activity timestamp if expired, and
    /// clears them. Uses monotonic uptime so sleep/wake and NTP adjustments do
    /// not falsely trigger the watchdog.
    func expiredManualFans() -> (fans: [Int], activity: TimeInterval)? {
        let now = ProcessInfo.processInfo.systemUptime
        guard !manualFans.isEmpty, now - lastActivity > timeout else { return nil }
        let snapshot = (fans: manualFans.sorted(), activity: lastActivity)
        manualFans.removeAll()
        return snapshot
    }

    /// Re-queues fans whose restore failed transiently, unless new IPC arrived
    /// since the expiration snapshot (in which case the client owns state again).
    func retainForRetry(_ fans: [Int], since activity: TimeInterval) {
        guard lastActivity == activity else { return }
        manualFans.formUnion(fans)
    }

    nonisolated func start(restore: @escaping @Sendable ([Int]) async -> [Int]) {
        Task.detached { [self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard let expired = await self.expiredManualFans() else { continue }
                os_log(.error, "watchdog: no IPC heartbeat, restoring auto fan control")
                let failed = await restore(expired.fans)
                if !failed.isEmpty {
                    await self.retainForRetry(failed, since: expired.activity)
                }
            }
        }
    }
}
