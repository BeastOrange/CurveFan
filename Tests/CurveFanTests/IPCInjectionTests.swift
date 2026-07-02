import XCTest
@testable import CurveFanCore

// Minimal transport double for injection testing.
private struct FailingTransport: IPCTransport {
    func roundTrip(_ data: Data) async throws -> Data {
        throw IPCError.noResponse
    }
}

private struct ImmediateWakeSource: WakeEventSource {
    func observeWake(using handler: @escaping @Sendable () -> Void) async {
        handler()
    }
}

private actor WakeTrackingTransport: IPCTransport {
    private var getFanInfoFansStorage: [Int] = []
    private var unlockFansStorage: [Int] = []
    private var writeRPMCallsStorage: [(fan: Int, rpm: Int)] = []

    var getFanInfoFans: [Int] {
        get async { getFanInfoFansStorage }
    }

    var unlockFans: [Int] {
        get async { unlockFansStorage }
    }

    var writeRPMCalls: [(fan: Int, rpm: Int)] {
        get async { writeRPMCallsStorage }
    }

    func roundTrip(_ data: Data) async throws -> Data {
        let payload = try IPCSerializer.decodeRequest(data)
        let encoder = JSONEncoder()
        switch payload.command {
        case .getFanInfo(let fan):
            getFanInfoFansStorage.append(fan)
            let info: FanInfo
            if fan == 0 {
                info = FanInfo(fanCount: 2, actualRPM: 2400, minRPM: 1200, maxRPM: 7200, mode: .auto)
            } else if fan == 1 {
                info = FanInfo(fanCount: 2, actualRPM: 3000, minRPM: 1200, maxRPM: 7200, mode: .manual)
            } else {
                throw IPCError.daemonError("unexpected fan \(fan)")
            }
            return try encoder.encode(IPCResponse(success: true, value: nil, fanInfo: info, error: nil))
        case .unlockFanControl(let fan):
            unlockFansStorage.append(fan)
            return try encoder.encode(IPCResponse(success: true, value: nil, error: nil))
        case .writeFanRPM(let fan, let rpm):
            writeRPMCallsStorage.append((fan: fan, rpm: rpm))
            return try encoder.encode(IPCResponse(success: true, value: nil, error: nil))
        default:
            throw IPCError.daemonError("unexpected command")
        }
    }
}

private struct LegacyPingOnlyTransport: IPCTransport {
    func roundTrip(_ data: Data) async throws -> Data {
        let request = String(data: data, encoding: .utf8) ?? ""
        if request == #"{"ping":{}}"# {
            return try JSONEncoder().encode(IPCResponse(success: true, value: nil, error: nil))
        }
        throw IPCError.invalidFrame("unsupported request")
    }
}

final class IPCInjectionTests: XCTestCase {

    func testTemperatureReaderAcceptsInjectedClient() async {
        let transport = FailingTransport()
        let client = IPCClient(transport: transport)
        let reader = TemperatureReader(ipc: client)

        // Should not be the shared singleton.
        // We exercise the injected path; it will fail at transport and return empty.
        let readings = await reader.readings(for: .m5Gen)
        XCTAssertTrue(readings.isEmpty)
    }

    func testFanControllerAcceptsInjectedClient() async {
        let transport = FailingTransport()
        let client = IPCClient(transport: transport)
        let controller = FanController(ipc: client)

        // Exercise a throwing path using the injected client.
        do {
            _ = try await controller.getFanInfo(0)
            XCTFail("Expected throw from injected failing transport")
        } catch {
            // Success: the injected client was used (real shared would try real socket).
            XCTAssertTrue(error is IPCError || (error as? IPCError) != nil || error.localizedDescription.contains("No response"))
        }
    }

    func testWakeHandlingProcessesAllFansFromFanCount() async {
        let transport = WakeTrackingTransport()
        let client = IPCClient(transport: transport)
        let controller = FanController(ipc: client)

        await controller.restoreManualFansAfterWake()

        let queriedFans = await transport.getFanInfoFans
        let unlockedFans = await transport.unlockFans
        let writes = await transport.writeRPMCalls
        XCTAssertEqual(queriedFans, [0, 1])
        XCTAssertEqual(unlockedFans, [1])
        XCTAssertEqual(writes.map(\.fan), [1])
        XCTAssertEqual(writes.map(\.rpm), [3000])
    }

    func testWakeHandlingViaWakeEventSource() async {
        let transport = WakeTrackingTransport()
        let client = IPCClient(transport: transport)
        let controller = FanController(ipc: client)

        await controller.observeWakeEvents(from: ImmediateWakeSource())
        try? await Task.sleep(nanoseconds: 200_000_000)

        let queriedFans = await transport.getFanInfoFans
        let unlockedFans = await transport.unlockFans
        XCTAssertEqual(queriedFans, [0, 1])
        XCTAssertEqual(unlockedFans, [1])
    }

    func testIPCClientCanDetectLegacyHelper() async {
        let transport = LegacyPingOnlyTransport()
        let client = IPCClient(transport: transport)

        let ping = await client.ping()
        let legacyPing = await client.legacyPing()

        XCTAssertFalse(ping)
        XCTAssertTrue(legacyPing)
    }
}
