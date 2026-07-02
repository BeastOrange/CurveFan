import XCTest
@testable import CurveFanCore

final class PresetTests: XCTestCase {
    func testPresetDefaults() {
        let defaults = PresetFactory.defaults
        XCTAssertEqual(defaults.count, 4)
        XCTAssertEqual(defaults[0].name, "Auto")
        XCTAssertEqual(defaults[1].name, "Quiet")
        XCTAssertEqual(defaults[2].name, "Balanced")
        XCTAssertEqual(defaults[3].name, "MaxCool")
    }

    func testDefaultsUseProvidedSensorKey() {
        let defaults = PresetFactory.defaults(maxRPM: 6550, sensorKey: "Tp01")
        for preset in defaults.dropFirst() {
            XCTAssertEqual(preset.fanToSensor[0], "Tp01")
            XCTAssertEqual(preset.fanToCurve[0]?.sensorKey, "Tp01")
        }
    }

    func testAutoPresetHasNoCurves() {
        let auto = Preset.auto
        XCTAssertTrue(auto.fanToCurve.isEmpty)
    }

    func testQuietPresetHasCurve() {
        let quiet = Preset.quiet(maxRPM: 5000)
        XCTAssertNotNil(quiet.fanToCurve[0])
        XCTAssertEqual(quiet.fanToCurve[0]?.points.count, 4)
        XCTAssertEqual(quiet.fanToCurve[0]?.points.first?.temperature, 20)
        XCTAssertEqual(quiet.fanToCurve[0]?.points.last?.temperature, 100)
    }

    func testPresetCodable() throws {
        let preset = Preset(name: "Test", fanToCurve: [
            0: FanCurve(name: "TestCurve", points: [
                CurvePoint(temperature: 30, rpm: 1000),
                CurvePoint(temperature: 80, rpm: 5000)
            ])
        ], fanToSensor: [0: "Tp01"])

        let data = try JSONEncoder().encode(preset)
        let decoded = try JSONDecoder().decode(Preset.self, from: data)
        XCTAssertEqual(decoded.name, "Test")
        XCTAssertEqual(decoded.fanToCurve.count, 1)
        XCTAssertEqual(decoded.fanToSensor[0], "Tp01")
    }

    func testCustomPresetCodablePreservesMultipleFans() throws {
        let curve = FanCurve(name: "Shared", points: [
            CurvePoint(temperature: 30, rpm: 1200),
            CurvePoint(temperature: 90, rpm: 6000)
        ], sensorKey: "TC0P")
        let preset = Preset(
            name: "Dual Fan",
            fanToCurve: [0: curve, 1: curve],
            fanToSensor: [0: "TC0P", 1: "TC0P"]
        )

        let data = try JSONEncoder().encode(preset)
        let decoded = try JSONDecoder().decode(Preset.self, from: data)

        XCTAssertEqual(decoded.fanToCurve.count, 2)
        XCTAssertEqual(decoded.fanToCurve[0]?.points, curve.points)
        XCTAssertEqual(decoded.fanToCurve[1]?.sensorKey, "TC0P")
        XCTAssertEqual(decoded.fanToSensor[1], "TC0P")
    }

    func testPresetStoreLoadAllEmptyDirectoryDoesNotIncludeDefaults() async throws {
        let directory = try makeTemporaryPresetDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = PresetStore(presetsDir: directory)
        let loaded = await store.load()

        XCTAssertTrue(loaded.isEmpty)
        XCTAssertEqual(PresetFactory.defaults.count, 4)
    }

    func testPresetStoreSaveAndLoadCustomPreset() async throws {
        let directory = try makeTemporaryPresetDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let preset = Preset(name: "Custom", fanToCurve: [
            0: FanCurve(points: [
                CurvePoint(temperature: 30, rpm: 1200),
                CurvePoint(temperature: 90, rpm: 6000)
            ], sensorKey: "TC0P")
        ], fanToSensor: [0: "TC0P"])

        let store = PresetStore(presetsDir: directory)
        try await store.save(preset)
        let reloaded = PresetStore(presetsDir: directory)
        let loaded = await reloaded.load()

        XCTAssertEqual(loaded, [preset])
    }

    func testPresetStoreDeleteRemovesPreset() async throws {
        let directory = try makeTemporaryPresetDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let preset = Preset(name: "ToDelete", fanToCurve: [
            0: FanCurve(points: [
                CurvePoint(temperature: 30, rpm: 1200),
                CurvePoint(temperature: 90, rpm: 6000)
            ], sensorKey: "TC0P")
        ], fanToSensor: [0: "TC0P"])

        let store = PresetStore(presetsDir: directory)
        try await store.save(preset)
        try await store.delete(id: preset.id)
        let loaded = await store.load()

        XCTAssertTrue(loaded.isEmpty)
    }

    func testPresetIdsAreUnique() {
        let a = Preset(name: "A")
        let b = Preset(name: "B")
        XCTAssertNotEqual(a.id, b.id)
    }

    func testBuiltInPresetIDsAreStableAcrossFactoryCalls() {
        let first = PresetFactory.defaults(maxRPM: 6000, sensorKey: "Tp01")
        let second = PresetFactory.defaults(maxRPM: 7200, sensorKey: "Tc0P")

        XCTAssertEqual(first.map(\.id), second.map(\.id))
        XCTAssertEqual(first[0].id, BuiltInPresetID.auto)
        XCTAssertEqual(first[1].id, BuiltInPresetID.quiet)
        XCTAssertEqual(first[2].id, BuiltInPresetID.balanced)
        XCTAssertEqual(first[3].id, BuiltInPresetID.maxCool)
    }

    func testBuiltInCurveIDsAreStableAcrossFactoryCalls() {
        let first = PresetFactory.defaults(maxRPM: 6000, sensorKey: "Tp01")
        let second = PresetFactory.defaults(maxRPM: 7200, sensorKey: "Tc0P")

        XCTAssertEqual(first[1].fanToCurve[0]?.id, BuiltInCurveID.quiet)
        XCTAssertEqual(first[2].fanToCurve[0]?.id, BuiltInCurveID.balanced)
        XCTAssertEqual(first[3].fanToCurve[0]?.id, BuiltInCurveID.maxCool)
        XCTAssertEqual(first[1].fanToCurve[0]?.id, second[1].fanToCurve[0]?.id)
    }

    func testIsAutoUsesStableIDNotName() {
        XCTAssertTrue(Preset.auto.isAuto)

        let namedAuto = Preset(name: "Auto", fanToCurve: [:], fanToSensor: [:])
        XCTAssertFalse(namedAuto.isAuto)
    }

    func testPrimaryCurveAndSensorUseLowestFanID() {
        let fanOneCurve = FanCurve(
            id: UUID(uuidString: "11111111-1111-4111-8111-111111111111")!,
            name: "Fan1",
            points: [
                CurvePoint(temperature: 30, rpm: 1500),
                CurvePoint(temperature: 90, rpm: 5000)
            ],
            sensorKey: "TC1P"
        )
        let fanThreeCurve = FanCurve(
            id: UUID(uuidString: "33333333-3333-4333-8333-333333333333")!,
            name: "Fan3",
            points: [
                CurvePoint(temperature: 35, rpm: 1600),
                CurvePoint(temperature: 95, rpm: 5200)
            ],
            sensorKey: "TC3P"
        )
        let preset = Preset(
            name: "Sparse Fans",
            fanToCurve: [3: fanThreeCurve, 1: fanOneCurve],
            fanToSensor: [3: "sensor3", 1: "sensor1"]
        )

        XCTAssertEqual(preset.primaryFanID, 1)
        XCTAssertEqual(preset.primaryCurve?.id, fanOneCurve.id)
        XCTAssertEqual(preset.primarySensorKey, "sensor1")
    }

    func testCurveForFanFallsBackToPrimaryCurve() {
        let primary = FanCurve(
            name: "Shared",
            points: [
                CurvePoint(temperature: 25, rpm: 1200),
                CurvePoint(temperature: 85, rpm: 4800)
            ],
            sensorKey: "TC0P"
        )
        let preset = Preset(name: "Built-in style", fanToCurve: [0: primary], fanToSensor: [:])

        XCTAssertEqual(preset.curve(for: 0)?.name, "Shared")
        XCTAssertEqual(preset.curve(for: 1)?.name, "Shared")
    }

    func testSensorKeyForFanFallsBackToPrimarySensorKey() {
        let curve = FanCurve(
            name: "Shared",
            points: [
                CurvePoint(temperature: 25, rpm: 1200),
                CurvePoint(temperature: 85, rpm: 4800)
            ],
            sensorKey: "TC0P"
        )
        let preset = Preset(name: "Built-in style", fanToCurve: [0: curve], fanToSensor: [0: "sensor0"])

        XCTAssertEqual(preset.sensorKey(for: 0), "sensor0")
        XCTAssertEqual(preset.sensorKey(for: 1), "sensor0")
    }

    func testPrimarySensorFallsBackToCurveSensorKey() {
        let curve = FanCurve(
            name: "Fallback",
            points: [
                CurvePoint(temperature: 25, rpm: 1200),
                CurvePoint(temperature: 85, rpm: 4800)
            ],
            sensorKey: "TC0P"
        )
        let preset = Preset(name: "Fallback", fanToCurve: [2: curve], fanToSensor: [:])

        XCTAssertEqual(preset.primaryFanID, 2)
        XCTAssertEqual(preset.primarySensorKey, "TC0P")
    }

    private func makeTemporaryPresetDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CurveFanTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
