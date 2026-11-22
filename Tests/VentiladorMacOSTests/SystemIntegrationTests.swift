import Foundation
import XCTest
import VentiladorAutomationCore
@testable import VentiladorMacOS

final class SystemIntegrationTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testAutomationRequestsRoundTripOnlyInsideTheirFreshnessWindow() {
        for mode in AutomationMode.allCases {
            let request = AutomationCommand(action: mode, now: now)
            XCTAssertEqual(AutomationCommand.parse(request.url, now: now), request)
            XCTAssertEqual(AutomationCommand.parse(request.url, now: now.addingTimeInterval(60)), request)
            XCTAssertNil(AutomationCommand.parse(request.url, now: now.addingTimeInterval(60.01)))
            XCTAssertNil(AutomationCommand.parse(request.url, now: now.addingTimeInterval(-0.01)))
        }
        let profile = AutomationCommand(profileID: UUID(), now: now)
        XCTAssertEqual(AutomationCommand.parse(profile.url, now: now), profile)
    }

    func testAutomationURLsRejectDuplicateExtraAndUnrecognizedParameters() {
        let request = AutomationCommand(action: .maximum, now: now)
        for suffix in ["&action=automatic", "&profileID=\(UUID())", "&unknown=true", "#fragment"] {
            XCTAssertNil(AutomationCommand.parse(URL(string: request.url.absoluteString + suffix)!, now: now))
        }
        XCTAssertNil(
            AutomationCommand.parse(
                URL(
                    string: request.url.absoluteString.replacingOccurrences(
                        of: "action=maximum", with: "action=write-rpm"))!, now: now))
        XCTAssertNil(
            AutomationCommand.parse(
                URL(
                    string: request.url.absoluteString.replacingOccurrences(
                        of: "ventilador://automation", with: "https://automation"))!, now: now))
    }

    func testReviewingAnExternalURLNeverEnqueuesHardwareControlAndRejectsReplay() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let request = AutomationCommand(action: .maximum, now: now)
        XCTAssertEqual(FanAutomationBridge.reviewRequest(url: request.url, defaults: defaults, now: now), request)
        XCTAssertNil(defaults.object(forKey: FanAutomationBridge.pendingActionKey))
        XCTAssertNil(defaults.object(forKey: FanAutomationBridge.pendingProfileIDKey))
        XCTAssertNil(FanAutomationBridge.reviewRequest(url: request.url, defaults: defaults, now: now))
    }

    func testReviewReplayCacheRemainsBounded() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for _ in 0..<160 {
            let request = AutomationCommand(action: .automatic, now: now)
            XCTAssertNotNil(FanAutomationBridge.reviewRequest(url: request.url, defaults: defaults, now: now))
        }
        XCTAssertEqual(defaults.stringArray(forKey: FanAutomationBridge.reviewedRequestIDsKey)?.count, 128)
        XCTAssertNil(defaults.object(forKey: FanAutomationBridge.pendingActionKey))
    }

    func testLegacyStaleAndFuturePendingRequestsAreDiscarded() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for date in [nil, now.addingTimeInterval(-61), now.addingTimeInterval(1)] as [Date?] {
            defaults.set("maximum", forKey: FanAutomationBridge.pendingActionKey)
            defaults.set(UUID().uuidString, forKey: FanAutomationBridge.pendingProfileIDKey)
            if let date {
                defaults.set(date, forKey: FanAutomationBridge.pendingIssuedAtKey)
            } else {
                defaults.removeObject(forKey: FanAutomationBridge.pendingIssuedAtKey)
            }
            XCTAssertTrue(FanAutomationBridge.discardExpiredRequest(defaults: defaults, now: now))
            XCTAssertNil(defaults.object(forKey: FanAutomationBridge.pendingActionKey))
            XCTAssertNil(defaults.object(forKey: FanAutomationBridge.pendingProfileIDKey))
            XCTAssertNil(defaults.object(forKey: FanAutomationBridge.pendingIssuedAtKey))
        }
        defaults.set("automatic", forKey: FanAutomationBridge.pendingActionKey)
        defaults.set(now, forKey: FanAutomationBridge.pendingIssuedAtKey)
        XCTAssertFalse(FanAutomationBridge.discardExpiredRequest(defaults: defaults, now: now))
    }

    func testWidgetSnapshotPreservesTimestampAndExpiresWithoutInventingMeasurements() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let snapshot = SharedThermalSnapshot(
            timestamp: now, compositeTemperature: 55, maximumTemperature: 70,
            actualFanRPMs: [2_000, 2_100], modeRawValue: "auto", profileName: "Automático",
            controlAuthorized: false, profiles: [])
        let store = SharedSnapshotStore(directory: directory)
        XCTAssertTrue(try store.write(snapshot))
        XCTAssertEqual(store.read(), snapshot)
        XCTAssertTrue(snapshot.isFresh(at: now.addingTimeInterval(60)))
        XCTAssertFalse(snapshot.isFresh(at: now.addingTimeInterval(61)))
        XCTAssertFalse(snapshot.isFresh(at: now.addingTimeInterval(-1)))
        store.invalidate()
        XCTAssertNil(store.read())
        XCTAssertFalse(try SharedSnapshotStore(directory: nil).write(snapshot))
    }

    func testWidgetSnapshotRejectsNonfiniteValuesDuplicateProfilesAndOversizedFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let descriptor = AutomationProfileDescriptor(id: UUID(), name: "Fixture", isBuiltIn: true)
        for profiles in [[descriptor, descriptor], []] {
            let snapshot = SharedThermalSnapshot(
                timestamp: now, compositeTemperature: profiles.isEmpty ? .nan : 55, maximumTemperature: 70,
                actualFanRPMs: [], modeRawValue: nil, profileName: "Fixture", controlAuthorized: false,
                profiles: profiles)
            XCTAssertThrowsError(try SharedSnapshotStore(directory: directory).write(snapshot))
        }
        try Data(repeating: 0x20, count: SharedSnapshotStore.maximumBytes + 1)
            .write(to: directory.appendingPathComponent("thermal-widget-state.json"))
        XCTAssertNil(SharedSnapshotStore(directory: directory).read())
    }
}
