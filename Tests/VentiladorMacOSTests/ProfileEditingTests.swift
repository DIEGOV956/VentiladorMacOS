import XCTest
@testable import VentiladorMacOS

final class ProfileEditingTests: XCTestCase {
    private func fan(_ id: Int = 0, minimum: Double, maximum: Double) -> Fan {
        Fan(id: id, name: "Fan", actualRPM: 2000, minimumRPM: minimum, maximumRPM: maximum, mode: .auto)
    }

    func testFixedSpeedUsesIntersectionOfEveryFanRange() {
        let fans = [fan(minimum: 1200, maximum: 6000), fan(1, minimum: 2500, maximum: 7000)]
        let range = ProfileEditingPolicy.sharedRPMRange(for: fans)
        XCTAssertEqual(range, 2500...6000)
        XCTAssertNil(ProfileEditingPolicy.fixedRPM(2000, range: range))
        XCTAssertEqual(ProfileEditingPolicy.fixedRPM(5500, range: range), 5500)
    }

    func testUnknownFanlessAndDisjointCapabilitiesDoNotProduceDefaultSliders() {
        XCTAssertNil(ProfileEditingPolicy.sharedRPMRange(for: []))
        XCTAssertNil(ProfileEditingPolicy.sharedRPMRange(for: [fan(minimum: .nan, maximum: 6000)]))
        XCTAssertNil(ProfileEditingPolicy.sharedRPMRange(for: [fan(minimum: 1200, maximum: .infinity)]))
        XCTAssertNil(ProfileEditingPolicy.sharedRPMRange(for: [fan(minimum: 0, maximum: 0)]))
        XCTAssertNil(ProfileEditingPolicy.sharedRPMRange(for: [fan(minimum: 1000, maximum: 2000), fan(1, minimum: 3000, maximum: 6000)]))
    }

    func testFixedSpeedAccountsForIntegerPersistenceAndStoreLimits() {
        XCTAssertEqual(ProfileEditingPolicy.sharedRPMRange(for: [fan(minimum: 1200.5, maximum: 6500.9)]), 1201...6500)
        XCTAssertEqual(ProfileEditingPolicy.sharedRPMRange(for: [fan(minimum: 0, maximum: 9000)]), 800...7500)
        XCTAssertEqual(ProfileEditingPolicy.sharedRPMRange(for: [fan(minimum: 1200, maximum: 3000), fan(1, minimum: 3000, maximum: 5000)]), 3000...3000)
        XCTAssertNil(ProfileEditingPolicy.fixedRPM(.nan, range: 1200...6000))
        XCTAssertNil(ProfileEditingPolicy.fixedRPM(.infinity, range: 1200...6000))
        XCTAssertNil(ProfileEditingPolicy.fixedRPM(8000, range: 1000...9000))
    }

    func testTwoPointEditingKeepsFiniteSeparatedEndpointsInsidePersistedBounds() {
        for (minimum, maximum) in [(Double.nan, Double.infinity), (200, -100), (95, 95), (-100, 30)] {
            let range = ProfileEditingPolicy.twoPointTemperatures(minimum: minimum, maximum: maximum)
            XCTAssertTrue(ProfileEditingPolicy.minimumTemperatureRange.contains(range.minimum))
            XCTAssertTrue(ProfileEditingPolicy.maximumTemperatureRange.contains(range.maximum))
            XCTAssertGreaterThanOrEqual(range.maximum - range.minimum, 5)
        }
    }

    func testSensorReplacementWithSameCollectionCountDoesNotRetargetSavedRule() {
        let profile = FanControlProfile(name: "Custom", rules: [
            SensorFanRule(name: "Selected", source: .sensor, sourceID: "Tp0T", curve: []),
            SensorFanRule(name: "Disabled", source: .sensor, sourceID: "gone", isEnabled: false, curve: [])
        ])
        XCTAssertTrue(ProfileEditingPolicy.missingSensorIDs(in: profile, availableSensorIDs: ["Tp0T"]).isEmpty)
        XCTAssertEqual(ProfileEditingPolicy.missingSensorIDs(in: profile, availableSensorIDs: ["Tg0T"]), ["Tp0T"])
    }

    @MainActor
    func testCreatingProfilesWithoutActivationLeavesCurrentSelectionAlone() throws {
        let store = CoolingProfileStore(persistenceEnabled: false)
        let selectedID = store.selectedProfileID
        let fixed = try XCTUnwrap(store.addFixedSpeedProfile(name: "Fixed", rpm: 3000, selectOnCreate: false))
        let curve = try XCTUnwrap(store.addLinearTwoPointProfile(name: "Curve", selectOnCreate: false))
        let copy = try XCTUnwrap(store.addCustomProfile(selectOnCreate: false))
        XCTAssertEqual(store.selectedProfileID, selectedID)
        XCTAssertTrue([fixed.id, curve.id, copy.id].allSatisfy { id in store.profiles.contains { $0.id == id } })
        XCTAssertEqual(curve.rules.count, 1)
    }

    @MainActor
    func testEditableCopyUsesTheDisplayedProfileRatherThanTheActiveProfile() throws {
        let store = CoolingProfileStore(persistenceEnabled: false)
        let selectedID = store.selectedProfileID
        let displayed = try XCTUnwrap(store.addLinearTwoPointProfile(
            name: "Displayed curve", minTemp: 51, maxTemp: 83, selectOnCreate: false
        ))
        let copy = try XCTUnwrap(store.addCustomProfile(copying: displayed, selectOnCreate: false))

        XCTAssertEqual(store.selectedProfileID, selectedID)
        XCTAssertFalse(copy.isBuiltIn)
        XCTAssertNotEqual(copy.id, displayed.id)
        XCTAssertNotEqual(copy.rules.first?.id, displayed.rules.first?.id)
        XCTAssertEqual(copy.rules.first?.curve.map(\.temperature), [51, 83])
        XCTAssertEqual(copy.rules.first?.curve.map(\.fanFraction), [0, 1])
        XCTAssertTrue(Set(copy.rules.flatMap { $0.curve.map(\.id) }).isDisjoint(with: displayed.rules.flatMap { $0.curve.map(\.id) }))
    }
}
