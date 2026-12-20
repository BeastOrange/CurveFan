import Foundation

/// Resolves the temperature a controller should follow. Besides real SMC keys
/// it supports a virtual "hottest" sensor: the maximum over all CPU, GPU and
/// memory readings, so control always follows the hottest part of the SoC
/// instead of one fixed core.
public enum SensorSelection {
    public static let hottestKey = "MAX*"
    public static let hottestName = "Hottest sensor (max)"

    /// Plausible die-temperature range; readings outside are ignored as glitches.
    public static let plausibleRange: ClosedRange<Double> = 5...130

    static let hottestGroups: Set<SensorGroup> = [.cpu, .gpu, .memory]

    public static func hottest(in readings: [TemperatureReading]) -> TemperatureReading? {
        readings
            .filter { hottestGroups.contains($0.group) && plausibleRange.contains($0.value) }
            .max { $0.value < $1.value }
    }

    public static func temperature(for key: String, in readings: [TemperatureReading]) -> Double? {
        if key == hottestKey { return hottest(in: readings)?.value }
        return readings.first(where: { $0.key == key })?.value
    }

    public static func displayName(for key: String, in readings: [TemperatureReading]) -> String {
        if key.isEmpty { return "Pending" }
        if key == hottestKey {
            guard let hot = hottest(in: readings) else { return hottestName }
            return "\(hottestName) – \(hot.name)"
        }
        if let reading = readings.first(where: { $0.key == key }) { return "\(reading.name) (\(key))" }
        return key
    }
}
