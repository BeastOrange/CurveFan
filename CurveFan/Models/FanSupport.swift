import Foundation

public enum FanSupport {
    /// Resolves explicit fan IDs, falling back to `0..<knownFanCount` when empty.
    public static func resolvedFanIDs(fanIDs: [Int], knownFanCount: Int) -> [Int] {
        if !fanIDs.isEmpty { return fanIDs.sorted() }
        guard knownFanCount > 0 else { return [0] }
        return Array(0..<knownFanCount)
    }
}