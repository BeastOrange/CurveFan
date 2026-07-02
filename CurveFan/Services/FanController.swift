import Foundation
import os

public actor FanController {
    public static let shared = FanController()
    private let ipc: IPCClient

    public init(ipc: IPCClient = .shared) {
        self.ipc = ipc
    }

    public func getFanInfo(_ fan: Int) async throws -> FanInfo {
        let resp = try await ipc.send(.getFanInfo(fan: fan))
        guard resp.success, let info = resp.fanInfo else {
            throw IPCError.daemonError(resp.error ?? "unknown")
        }
        return info
    }

    public func unlockAndSetRPM(_ fan: Int, rpm: Int) async throws {
        let unlock = try await ipc.send(.unlockFanControl(fan: fan))
        guard unlock.success else { throw IPCError.daemonError(unlock.error ?? "unlock failed") }

        let write = try await ipc.send(.writeFanRPM(fan: fan, rpm: rpm))
        guard write.success else { throw IPCError.daemonError(write.error ?? "write failed") }
    }

    public func restoreAuto(_ fan: Int) async throws {
        let resp = try await ipc.send(.restoreFanControl(fan: fan))
        guard resp.success else { throw IPCError.daemonError(resp.error ?? "restore failed") }
    }

    public func restoreAutoLogging(_ fan: Int) async {
        do {
            try await restoreAuto(fan)
        } catch {
            os_log(.error, "CurveFan restore auto failed: %{public}@", error.localizedDescription)
        }
    }

    public func restoreManualFansAfterWake() async {
        do {
            let primary = try await getFanInfo(0)
            let fanCount = max(primary.fanCount, 1)
            for fan in 0..<fanCount {
                let info = fan == 0 ? primary : try await getFanInfo(fan)
                if info.mode == .manual {
                    try await unlockAndSetRPM(fan, rpm: Int(info.actualRPM))
                }
            }
        } catch {
            os_log(.error, "CurveFan wake handling failed: %{public}@", error.localizedDescription)
        }
    }

    public func observeWakeEvents(from source: WakeEventSource) async {
        await source.observeWake { [weak self] in
            guard let self else { return }
            Task {
                await self.restoreManualFansAfterWake()
            }
        }
    }
}
