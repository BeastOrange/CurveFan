import XCTest
@testable import CurveFanCore

final class FanSupportTests: XCTestCase {
    func testResolvedFanIDsUsesExplicitList() {
        XCTAssertEqual(FanSupport.resolvedFanIDs(fanIDs: [1, 0], knownFanCount: 1), [0, 1])
    }

    func testResolvedFanIDsFallsBackToKnownFanCount() {
        XCTAssertEqual(FanSupport.resolvedFanIDs(fanIDs: [], knownFanCount: 2), [0, 1])
    }

    func testResolvedFanIDsFallsBackToPrimaryWhenCountUnknown() {
        XCTAssertEqual(FanSupport.resolvedFanIDs(fanIDs: [], knownFanCount: 0), [0])
    }

    func testShouldUseAutoPresetWhenNoCurvesOrManualFans() {
        XCTAssertTrue(ControlState.shouldUseAutoPreset(hasActiveCurves: false, manualFanIDs: []))
    }

    func testShouldNotUseAutoPresetWhenCurvesRemain() {
        XCTAssertFalse(ControlState.shouldUseAutoPreset(hasActiveCurves: true, manualFanIDs: []))
    }

    func testShouldNotUseAutoPresetWhenManualFansRemain() {
        XCTAssertFalse(ControlState.shouldUseAutoPreset(hasActiveCurves: false, manualFanIDs: [1]))
    }
}