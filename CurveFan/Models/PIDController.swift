import Foundation

/// User-tunable settings for temperature-target fan control.
public struct PIDSettings: Codable, Equatable, Sendable {
    /// Temperature to hold, °C.
    public var targetTemperature: Double
    /// Proportional gain, RPM per °C of error.
    public var kp: Double
    /// Integral gain, RPM per °C·s of accumulated error.
    public var ki: Double
    /// Derivative gain, RPM per (°C/s) of temperature rise.
    public var kd: Double
    /// SMC key or `SensorSelection.hottestKey`.
    public var sensorKey: String

    public init(
        targetTemperature: Double = 70,
        kp: Double = 150,
        ki: Double = 10,
        kd: Double = 0,
        sensorKey: String = SensorSelection.hottestKey
    ) {
        self.targetTemperature = targetTemperature
        self.kp = kp
        self.ki = ki
        self.kd = kd
        self.sensorKey = sensorKey
    }

    public static let `default` = PIDSettings()
    public static let targetRange: ClosedRange<Double> = 40...95

    /// Returns settings clamped to valid finite ranges for safe persistence/use.
    public func sanitized() -> PIDSettings {
        let target = targetTemperature.isFinite
            ? min(max(targetTemperature, Self.targetRange.lowerBound), Self.targetRange.upperBound)
            : Self.default.targetTemperature
        let safeKp = kp.isFinite ? max(kp, 0) : Self.default.kp
        let safeKi = ki.isFinite ? max(ki, 0) : Self.default.ki
        let safeKd = kd.isFinite ? max(kd, 0) : Self.default.kd
        let key = sensorKey.isEmpty ? SensorSelection.hottestKey : sensorKey
        return PIDSettings(targetTemperature: target, kp: safeKp, ki: safeKi, kd: safeKd, sensorKey: key)
    }
}

/// Discrete PID controller producing a fan RPM that holds a target temperature.
///
/// - error = temperature − target (hotter than target → more RPM)
/// - output = minRPM + P + I + D, clamped to the fan's range
/// - the measured temperature is low-pass filtered (Apple Silicon sensors are spiky)
/// - derivative acts on the measurement, not the error, so changing the
///   target does not cause a kick
/// - anti-windup: the integral is held inside the output range and does not
///   grow while the output is saturated in the same direction
/// - bumpless start: the first update seeds the integral so the output starts
///   from the fan's current RPM
/// - safety: at or above `emergencyTemperature` the output is forced to max
public struct PIDController: Sendable, Equatable {
    public var settings: PIDSettings
    public static let emergencyTemperature: Double = 95
    /// Time constant of the measurement low-pass filter, seconds.
    public static let filterTimeConstant: Double = 4

    public private(set) var integral: Double = 0
    public private(set) var filteredTemperature: Double?
    public private(set) var lastOutput: Int?

    public init(settings: PIDSettings) {
        self.settings = settings
    }

    public mutating func reset() {
        integral = 0
        filteredTemperature = nil
        lastOutput = nil
    }

    public mutating func update(
        temperature: Double,
        dt: TimeInterval,
        minRPM: Int,
        maxRPM: Int,
        currentRPM: Int? = nil
    ) -> Int {
        let lo = min(minRPM, maxRPM)
        let hi = max(minRPM, maxRPM)
        let span = Double(hi - lo)
        guard temperature.isFinite else {
            return lastOutput ?? currentRPM.map { min(max($0, lo), hi) } ?? lo
        }
        let step = dt.isFinite ? max(dt, 0.001) : 0.001

        if temperature >= Self.emergencyTemperature {
            filteredTemperature = temperature
            integral = span
            lastOutput = hi
            return hi
        }

        let previous = filteredTemperature
        let alpha = step / (Self.filterTimeConstant + step)
        let filtered = previous.map { $0 + alpha * (temperature - $0) } ?? temperature
        filteredTemperature = filtered

        let error = filtered - settings.targetTemperature
        let p = settings.kp * error
        let derivative = previous.map { (filtered - $0) / step } ?? 0
        let d = settings.kd * derivative

        if lastOutput == nil, let currentRPM {
            // Bumpless transfer: continue from the RPM the fan has right now.
            integral = Double(currentRPM - lo) - p - d
        }
        integral = min(max(integral, 0), span)

        let unsaturated = Double(lo) + p + integral + d
        let saturatedHigh = unsaturated >= Double(hi) && error > 0
        let saturatedLow = unsaturated <= Double(lo) && error < 0
        if !saturatedHigh && !saturatedLow {
            integral = min(max(integral + settings.ki * error * step, 0), span)
        }

        let output = Double(lo) + p + integral + d
        let rpm = Int(min(max(output, Double(lo)), Double(hi)).rounded())
        lastOutput = rpm
        return rpm
    }
}
