import XCTest
@testable import VentiladorMacOS

final class WelcomeTourTests: XCTestCase {
    func testNewTourHasIndependentVersionForExistingUsers() {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "hasSeenWelcome")
        XCTAssertTrue(WelcomeTourPolicy.shouldPresent(defaults: defaults))
        WelcomeTourPolicy.complete(defaults: defaults)
        XCTAssertFalse(WelcomeTourPolicy.shouldPresent(defaults: defaults))
        XCTAssertTrue(defaults.bool(forKey: "hasSeenWelcome"))
    }

    func testCompletionSurvivesReopeningAndKeepsFutureVersion() {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        WelcomeTourPolicy.complete(defaults: defaults)
        let reopened = UserDefaults(suiteName: suite)!
        XCTAssertFalse(WelcomeTourPolicy.shouldPresent(defaults: reopened))
        reopened.set(WelcomeTourPolicy.currentVersion + 1, forKey: WelcomeTourPolicy.completedVersionKey)
        WelcomeTourPolicy.complete(defaults: reopened)
        XCTAssertEqual(
            reopened.integer(forKey: WelcomeTourPolicy.completedVersionKey), WelcomeTourPolicy.currentVersion + 1)
    }
}
