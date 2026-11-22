import Foundation
import XCTest
import VentiladorXPCProtocol

final class SMCReviewTests: XCTestCase {
    func testDiagnosticsRemainValidBeforeFirstHeartbeat() throws {
        let payload: [String: Any] = [
            "automaticRecoveryPending": true,
            "lastHeartbeatAgeSeconds": FanWatchdogPolicy.diagnosticHeartbeatAge(elapsed: .infinity)
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertTrue(decoded["lastHeartbeatAgeSeconds"] is NSNull)
        XCTAssertEqual(decoded["automaticRecoveryPending"] as? Bool, true)
        XCTAssertTrue(FanWatchdogPolicy.shouldRestoreAutomatic(manualFanCount: 1, elapsed: .infinity))
    }

    func testDiagnosticsUseNullForInvalidHeartbeatAgesAndPreserveValidAges() throws {
        for age in [Double.nan, .infinity, -.infinity, -1] {
            let payload = ["lastHeartbeatAgeSeconds": FanWatchdogPolicy.diagnosticHeartbeatAge(elapsed: age)]
            let data = try JSONSerialization.data(withJSONObject: payload)
            let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertTrue(decoded["lastHeartbeatAgeSeconds"] is NSNull)
        }
        for age in [0.0, 0.25, 12, 3600] {
            let payload = ["lastHeartbeatAgeSeconds": FanWatchdogPolicy.diagnosticHeartbeatAge(elapsed: age)]
            let data = try JSONSerialization.data(withJSONObject: payload)
            let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(decoded["lastHeartbeatAgeSeconds"] as? Double, age)
        }
    }
}
