import Foundation
import CurveFanCore
import os

/// Owns active fan curves, effective-temperature tracking, and the rate-limited
/// curve-evaluation + SMC-write engine that drives preset-based fan control.
@MainActor
final class CurveApplicator {
    private var activeCurves: [Int: (curve: FanCurve, sensorKey: String)] = [:]
    private var curveEffectiveTemperatures: [Int: Double] = [:]
    private let maxCurveRPMChangePerSecond = 600
    private let maxCurveTemperatureChangePerSecond = 3.0
    private let controller = FanController.shared
    /// PID controllers (temperature target mode), mutually exclusive with curves per fan.
    private(set) var activePIDs: [Int: PIDController] = [:]

    func setCurve(fan: Int, curve: FanCurve, sensorKey: String, initialTemperature: Double?) {
        activePIDs[fan] = nil
        activeCurves[fan] = (curve: curve, sensorKey: sensorKey)
        curveEffectiveTemperatures[fan] = initialTemperature
    }

    func setPID(fan: Int, settings: PIDSettings) {
        activeCurves[fan] = nil
        curveEffectiveTemperatures[fan] = nil
        activePIDs[fan] = PIDController(settings: settings)
    }

    /// Changes target/gains of running PIDs without resetting their state.
    func updatePIDSettings(_ settings: PIDSettings) {
        for fan in activePIDs.keys {
            activePIDs[fan]?.settings = settings
        }
    }

    func clearCurve(fan: Int) {
        activeCurves[fan] = nil
        curveEffectiveTemperatures[fan] = nil
        activePIDs[fan] = nil
    }

    func clearAll() {
        activeCurves.removeAll()
        curveEffectiveTemperatures.removeAll()
        activePIDs.removeAll()
    }

    var hasActiveCurves: Bool { !activeCurves.isEmpty || !activePIDs.isEmpty }

    private func applyActivePIDs(temperatures: [TemperatureReading], fanInfo: [Int: FanInfo], pollingInterval: TimeInterval) async {
        for fan in activePIDs.keys.sorted() {
            guard var pid = activePIDs[fan], let info = fanInfo[fan] else { continue }
            guard let temp = SensorSelection.temperature(for: pid.settings.sensorKey, in: temperatures), temp.isFinite else {
                os_log(.error, "CurveFan PID: no valid temperature for sensor %{public}@", pid.settings.sensorKey)
                continue
            }
            let target = pid.update(
                temperature: temp,
                dt: pollingInterval,
                minRPM: Int(info.minRPM),
                maxRPM: Int(info.maxRPM),
                currentRPM: Int(info.actualRPM)
            )
            activePIDs[fan] = pid
            // Same slew limit as curves, except the emergency path goes straight to max.
            let rpm = temp >= PIDController.emergencyTemperature ? target : FanCurve.rateLimitedRPM(
                current: Int(info.actualRPM),
                target: target,
                interval: pollingInterval,
                maxRPMChangePerSecond: maxCurveRPMChangePerSecond
            )
            do {
                try await controller.unlockAndSetRPM(fan, rpm: rpm)
            } catch {
                os_log(.error, "CurveFan PID control failed: %{public}@", error.localizedDescription)
            }
        }
    }

    /// Drives any active preset curves from the temperatures and fan info already
    /// fetched this poll cycle, so curve control adds no extra SMC round trips.
    func applyActiveCurves(temperatures: [TemperatureReading], fanInfo: [Int: FanInfo], pollingInterval: TimeInterval) async {
        await applyActivePIDs(temperatures: temperatures, fanInfo: fanInfo, pollingInterval: pollingInterval)
        guard !activeCurves.isEmpty else { return }
        for (fan, entry) in activeCurves {
            guard let info = fanInfo[fan],
                  let temp = SensorSelection.temperature(for: entry.sensorKey, in: temperatures) else {
                continue
            }
            let effectiveTemperature = FanCurve.rateLimitedTemperature(
                current: curveEffectiveTemperatures[fan] ?? temp,
                target: temp,
                interval: pollingInterval,
                maxChangePerSecond: maxCurveTemperatureChangePerSecond
            )
            curveEffectiveTemperatures[fan] = effectiveTemperature

            let target = entry.curve.rpm(
                for: effectiveTemperature,
                minRPM: Int(info.minRPM),
                maxRPM: Int(info.maxRPM)
            )
            guard target > 0 else {
                curveEffectiveTemperatures[fan] = nil
                await controller.restoreAutoLogging(fan)
                continue
            }
            let current = Int(info.actualRPM)
            let limitedTarget = FanCurve.rateLimitedRPM(
                current: current,
                target: target,
                interval: pollingInterval,
                maxRPMChangePerSecond: maxCurveRPMChangePerSecond
            )
            do {
                try await controller.unlockAndSetRPM(fan, rpm: limitedTarget)
            } catch {
                os_log(.error, "CurveFan curve control failed: %{public}@", error.localizedDescription)
            }
        }
    }
}
