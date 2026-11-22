import Foundation

struct FanMenuControlState: Sendable {
    var hasFans: Bool
    var canControlFans: Bool
    var isApplying = false
    var isFanTestRunning = false
    var isAutomaticRecoveryPending = false
    var isWriteRestricted = false

    var canActivateProfile: Bool {
        hasFans && canControlFans && !isApplying && !isFanTestRunning && !isAutomaticRecoveryPending
            && !isWriteRestricted
    }

    /// Releasing control must remain available through an interrupted write,
    /// an authorization loss or an active test that needs cancellation.
    var canRequestAutomaticControl: Bool { hasFans || isFanTestRunning }
}

enum ProfileMenuPresentationPolicy {
    static func displayName(for profile: FanControlProfile, localize: (String) -> String) -> String {
        profile.isBuiltIn ? localize(profile.name) : profile.name
    }

    /// A saved selection is not evidence that a profile is controlling fans.
    /// Automatic, mixed, pending and manually overridden targets get no mark.
    static func activeProfile(
        selectedID: UUID?,
        profiles: [FanControlProfile],
        fans: [Fan],
        state: FanMenuControlState
    ) -> FanControlProfile? {
        guard state.canActivateProfile, !fans.isEmpty,
            let profile = profiles.first(where: { $0.id == selectedID }),
            fans.allSatisfy({ $0.mode == profile.activationMode && $0.hasValidatedRPMRange })
        else { return nil }
        if let fixedRPM = profile.fixedSpeedRPM {
            guard
                fans.allSatisfy({ fan in
                    guard let target = fan.targetRPM, target.isFinite else { return false }
                    let expected = min(max(Double(fixedRPM), fan.minimumRPM), fan.maximumRPM)
                    return abs(target - expected) < 1
                })
            else { return nil }
        }
        return profile
    }
}
