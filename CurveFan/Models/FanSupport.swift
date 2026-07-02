import Foundation

public enum FanSupport {
    /// Resolves explicit fan IDs, falling back to `0..<knownFanCount` when empty.
    public static func resolvedFanIDs(fanIDs: [Int], knownFanCount: Int) -> [Int] {
        if !fanIDs.isEmpty { return fanIDs.sorted() }
        guard knownFanCount > 0 else { return [0] }
        return Array(0..<knownFanCount)
    }
}

public enum ControlState {
    /// True when no fan is under curve or manual CurveFan control.
    public static func shouldUseAutoPreset(hasActiveCurves: Bool, manualFanIDs: Set<Int>) -> Bool {
        !hasActiveCurves && manualFanIDs.isEmpty
    }
}