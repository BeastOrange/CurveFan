import Foundation

/// Stable identities for built-in presets and their default curves.
public enum BuiltInPresetID {
    public static let auto = UUID(uuidString: "A1000000-0000-4000-8000-000000000001")!
    public static let quiet = UUID(uuidString: "A1000000-0000-4000-8000-000000000002")!
    public static let balanced = UUID(uuidString: "A1000000-0000-4000-8000-000000000003")!
    public static let maxCool = UUID(uuidString: "A1000000-0000-4000-8000-000000000004")!
}

public enum BuiltInCurveID {
    public static let quiet = UUID(uuidString: "B1000000-0000-4000-8000-000000000001")!
    public static let balanced = UUID(uuidString: "B1000000-0000-4000-8000-000000000002")!
    public static let maxCool = UUID(uuidString: "B1000000-0000-4000-8000-000000000003")!
}