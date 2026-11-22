import XCTest
@testable import VentiladorMacOS

final class ProfileMenuPresentationTests: XCTestCase {
    private func fan(_ id: Int = 0, mode: FanMode = .smart, target: Double? = 3000, maximum: Double = 6000) -> Fan {
        Fan(id: id, name: "Fan", actualRPM: 3000, minimumRPM: 1200, maximumRPM: maximum, targetRPM: target, mode: mode)
    }

    func testCustomNamesAreNotTranslatedEvenWhenTheyMatchBuiltInLabels() {
        let custom = FanControlProfile(name: "Inteligente")
        let builtIn = FanControlProfile.unifiedIntelligent
        XCTAssertEqual(ProfileMenuPresentationPolicy.displayName(for: custom) { "translated \($0)" }, "Inteligente")
        XCTAssertEqual(ProfileMenuPresentationPolicy.displayName(for: builtIn) { "translated \($0)" }, "translated Inteligente")
    }

    func testCustomCurveIsActiveOnlyWhenSelectedAndActuallyInSmartMode() {
        let custom = FanControlProfile(name: "My Curve")
        let profiles = [FanControlProfile.unifiedIntelligent, custom]
        XCTAssertEqual(ProfileMenuPresentationPolicy.activeProfile(selectedID: custom.id, profiles: profiles, fans: [fan()], state: .init(hasFans: true, canControlFans: true))?.id, custom.id)
        XCTAssertNil(ProfileMenuPresentationPolicy.activeProfile(selectedID: custom.id, profiles: profiles, fans: [fan(mode: .auto)], state: .init(hasFans: true, canControlFans: true)))
        XCTAssertNil(ProfileMenuPresentationPolicy.activeProfile(selectedID: custom.id, profiles: profiles, fans: [fan(mode: .manual)], state: .init(hasFans: true, canControlFans: true)))
        XCTAssertNil(ProfileMenuPresentationPolicy.activeProfile(selectedID: custom.id, profiles: profiles, fans: [fan(), fan(1, mode: .auto)], state: .init(hasFans: true, canControlFans: true)))
        XCTAssertNil(ProfileMenuPresentationPolicy.activeProfile(selectedID: custom.id, profiles: profiles, fans: [fan()], state: .init(hasFans: true, canControlFans: true, isApplying: true)))
    }

    func testMissingSelectionAndFanlessStateDoNotImplyAnActiveProfile() {
        let profile = FanControlProfile.unifiedIntelligent
        XCTAssertNil(ProfileMenuPresentationPolicy.activeProfile(selectedID: nil, profiles: [profile], fans: [fan()], state: .init(hasFans: true, canControlFans: true)))
        XCTAssertNil(ProfileMenuPresentationPolicy.activeProfile(selectedID: UUID(), profiles: [profile], fans: [fan()], state: .init(hasFans: true, canControlFans: true)))
        XCTAssertNil(ProfileMenuPresentationPolicy.activeProfile(selectedID: profile.id, profiles: [profile], fans: [], state: .init(hasFans: true, canControlFans: true)))
    }

    func testManualOverrideOrUnknownTargetClearsFixedProfileCheckmark() {
        let fixed = FanControlProfile(name: "Fixed", fixedSpeedRPM: 3000)
        XCTAssertEqual(ProfileMenuPresentationPolicy.activeProfile(selectedID: fixed.id, profiles: [fixed], fans: [fan(mode: .manual)], state: .init(hasFans: true, canControlFans: true))?.id, fixed.id)
        let targets: [Double?] = [3020, 4000, .nan, nil]
        for target in targets {
            XCTAssertNil(ProfileMenuPresentationPolicy.activeProfile(selectedID: fixed.id, profiles: [fixed], fans: [fan(mode: .manual, target: target)], state: .init(hasFans: true, canControlFans: true)))
        }
        XCTAssertNil(ProfileMenuPresentationPolicy.activeProfile(selectedID: fixed.id, profiles: [fixed], fans: [fan(mode: .auto)], state: .init(hasFans: true, canControlFans: true)))
    }

    func testFixedProfileRecognizesTargetsClampedToEachFansPhysicalLimit() {
        let fixed = FanControlProfile(name: "Fixed", fixedSpeedRPM: 6000)
        let fans = [fan(mode: .manual, target: 6000), fan(1, mode: .manual, target: 5000, maximum: 5000)]
        XCTAssertEqual(ProfileMenuPresentationPolicy.activeProfile(selectedID: fixed.id, profiles: [fixed], fans: fans, state: .init(hasFans: true, canControlFans: true))?.id, fixed.id)
    }

    func testActiveProfileIsHiddenDuringTestRecoveryOrUnavailableControl() {
        let profile = FanControlProfile.unifiedIntelligent
        let unavailableStates: [FanMenuControlState] = [
            .init(hasFans: true, canControlFans: false),
            .init(hasFans: true, canControlFans: true, isApplying: true),
            .init(hasFans: true, canControlFans: true, isFanTestRunning: true),
            .init(hasFans: true, canControlFans: true, isAutomaticRecoveryPending: true),
            .init(hasFans: true, canControlFans: true, isWriteRestricted: true)
        ]
        for state in unavailableStates {
            XCTAssertNil(ProfileMenuPresentationPolicy.activeProfile(selectedID: profile.id, profiles: [profile], fans: [fan()], state: state))
            XCTAssertFalse(state.canActivateProfile)
            XCTAssertTrue(state.canRequestAutomaticControl)
        }
    }

    func testAutomaticCanCancelTestEvenWhenFanDiscoveryWasLost() {
        let testing = FanMenuControlState(hasFans: false, canControlFans: false, isFanTestRunning: true)
        XCTAssertTrue(testing.canRequestAutomaticControl)
        XCTAssertFalse(testing.canActivateProfile)
        XCTAssertFalse(FanMenuControlState(hasFans: false, canControlFans: false).canRequestAutomaticControl)
    }
}
