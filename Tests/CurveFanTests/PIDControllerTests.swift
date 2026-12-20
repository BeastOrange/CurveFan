import XCTest
@testable import CurveFanCore

final class PIDControllerTests: XCTestCase {
    private func reading(_ key: String, _ group: SensorGroup, _ value: Double) -> TemperatureReading {
        TemperatureReading(key: key, name: key, group: group, value: value)
    }

    func testHottestPicksMaxAcrossCPUAndGPU() {
        let r = [reading("Tp01", .cpu, 66.7), reading("Tp02", .cpu, 73.4), reading("Tg0D", .gpu, 54.1)]
        XCTAssertEqual(SensorSelection.temperature(for: SensorSelection.hottestKey, in: r), 73.4)
        XCTAssertEqual(SensorSelection.temperature(for: "Tg0D", in: r), 54.1)
    }

    func testHottestIgnoresGlitchesAndAmbient() {
        let r = [reading("Tp01", .cpu, 60), reading("Tp02", .cpu, 250), reading("TaLP", .system, 80)]
        XCTAssertEqual(SensorSelection.temperature(for: SensorSelection.hottestKey, in: r), 60)
    }

    func testHottestEmpty() {
        XCTAssertNil(SensorSelection.temperature(for: SensorSelection.hottestKey, in: []))
    }

    func testBelowTargetSettlesAtMinimum() {
        var pid = PIDController(settings: PIDSettings(targetTemperature: 70))
        var rpm = 0
        for _ in 0..<60 { rpm = pid.update(temperature: 50, dt: 2, minRPM: 1000, maxRPM: 4900) }
        XCTAssertEqual(rpm, 1000)
    }

    func testAboveTargetRampsUpAndSaturatesAtMax() {
        var pid = PIDController(settings: PIDSettings(targetTemperature: 60))
        var rpm = 0
        for _ in 0..<120 { rpm = pid.update(temperature: 85, dt: 2, minRPM: 1000, maxRPM: 4900) }
        XCTAssertEqual(rpm, 4900)
    }

    func testOutputAlwaysWithinRange() {
        var pid = PIDController(settings: PIDSettings(targetTemperature: 70, kp: 2000, ki: 500, kd: 900))
        for t in stride(from: 20.0, through: 94.0, by: 3.7) {
            let rpm = pid.update(temperature: t, dt: 1, minRPM: 1000, maxRPM: 4900)
            XCTAssertTrue((1000...4900).contains(rpm))
        }
    }

    func testEmergencyForcesMax() {
        var pid = PIDController(settings: PIDSettings(targetTemperature: 90))
        XCTAssertEqual(pid.update(temperature: 96, dt: 2, minRPM: 1000, maxRPM: 4900), 4900)
    }

    func testBumplessStartFromCurrentRPM() {
        var pid = PIDController(settings: PIDSettings(targetTemperature: 70))
        let rpm = pid.update(temperature: 70, dt: 2, minRPM: 1000, maxRPM: 4900, currentRPM: 2500)
        XCTAssertEqual(rpm, 2500, accuracy: 1)
    }

    func testAntiWindupRecoversQuickly() {
        var pid = PIDController(settings: PIDSettings(targetTemperature: 60))
        for _ in 0..<300 { _ = pid.update(temperature: 90, dt: 2, minRPM: 1000, maxRPM: 4900) }
        // After a long saturation, cooling well below target must bring RPM
        // down within a handful of steps (integral did not wind up beyond range).
        var rpm = 4900
        for _ in 0..<20 { rpm = pid.update(temperature: 40, dt: 2, minRPM: 1000, maxRPM: 4900) }
        XCTAssertLessThan(rpm, 4900)
    }

    /// Closed-loop sanity check on a crude thermal model: heat input raises
    /// temperature, airflow (RPM) removes it. The PID must settle near target.
    func testClosedLoopHoldsTarget() {
        var pid = PIDController(settings: PIDSettings(targetTemperature: 70))
        var temp = 80.0
        var rpm = 1500
        let dt = 2.0
        for _ in 0..<600 {
            rpm = pid.update(temperature: temp, dt: dt, minRPM: 1000, maxRPM: 4900, currentRPM: rpm)
            let heating = 1.6            // °C/s from a sustained load
            let cooling = (temp - 30) * Double(rpm) / 90_000
            temp += (heating - cooling) * dt * 0.1
        }
        XCTAssertEqual(temp, 70, accuracy: 1.5)
        XCTAssertTrue((1000...4900).contains(rpm))
    }

    func testNonFiniteTemperatureIgnoredWithoutPoisoningState() {
        var pid = PIDController(settings: PIDSettings(targetTemperature: 70))
        let initial = pid.update(temperature: 70, dt: 2, minRPM: 1000, maxRPM: 4900, currentRPM: 2200)
        XCTAssertEqual(pid.update(temperature: .nan, dt: 2, minRPM: 1000, maxRPM: 4900, currentRPM: 2200), initial)
        XCTAssertEqual(pid.update(temperature: .infinity, dt: 2, minRPM: 1000, maxRPM: 4900, currentRPM: 2200), initial)
        XCTAssertEqual(pid.filteredTemperature, 70)
    }

    func testSettingsSanitizedClampsAndReplacesInvalidValues() {
        let dirty = PIDSettings(targetTemperature: 150, kp: -10, ki: .nan, kd: .infinity, sensorKey: "")
        let clean = dirty.sanitized()
        XCTAssertEqual(clean.targetTemperature, PIDSettings.targetRange.upperBound)
        XCTAssertEqual(clean.kp, 0)
        XCTAssertEqual(clean.ki, PIDSettings.default.ki)
        XCTAssertEqual(clean.kd, PIDSettings.default.kd)
        XCTAssertEqual(clean.sensorKey, SensorSelection.hottestKey)
    }
}
