import SwiftUI

/// Shared native menu content so every quick selector offers the same curves
/// and applies the same access and effective-state checks.
struct CoolingProfileMenuItems: View {
    @ObservedObject var monitor: FanMonitorService
    @ObservedObject private var store: CoolingProfileStore

    init(monitor: FanMonitorService) {
        self.monitor = monitor
        self.store = monitor.profileStore
    }

    private var presentation: CoolingProfileMenuPresentation {
        CoolingProfileMenuPresentation(monitor: monitor, store: store)
    }

    var body: some View {
        if !store.adaptiveProfiles.isEmpty {
            if store.fixedSpeedProfiles.isEmpty {
                ForEach(store.adaptiveProfiles) { profileButton($0) }
            } else {
                Section("Curvas".localized) {
                    ForEach(store.adaptiveProfiles) { profileButton($0) }
                }
            }
        }
        if !store.fixedSpeedProfiles.isEmpty {
            if store.adaptiveProfiles.isEmpty {
                ForEach(store.fixedSpeedProfiles) { profileButton($0) }
            } else {
                Section("Velocidad fija".localized) {
                    ForEach(store.fixedSpeedProfiles) { profileButton($0) }
                }
            }
        }
    }

    private func profileButton(_ profile: FanControlProfile) -> some View {
        Button {
            guard monitor.activateProfile(profile) else { return }
            HapticFeedback.performAlignment()
        } label: {
            HStack {
                Text(ProfileMenuPresentationPolicy.displayName(for: profile) { $0.localized })
                if let rpm = profile.fixedSpeedRPM {
                    Text("(\(rpm) RPM)")
                }
                if presentation.activeProfile?.id == profile.id {
                    Image(systemName: "checkmark")
                        .accessibilityHidden(true)
                }
            }
        }
        .disabled(!presentation.state.canActivateProfile)
        .accessibilityAddTraits(presentation.activeProfile?.id == profile.id ? .isSelected : [])
    }
}

struct CoolingProfileMenuLabel: View {
    @ObservedObject var monitor: FanMonitorService
    @ObservedObject private var store: CoolingProfileStore
    var expands: Bool

    init(monitor: FanMonitorService, expands: Bool = false) {
        self.monitor = monitor
        self.store = monitor.profileStore
        self.expands = expands
    }

    private var activeProfile: FanControlProfile? {
        CoolingProfileMenuPresentation(monitor: monitor, store: store).activeProfile
    }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "slider.horizontal.3")
                .symbolRenderingMode(.hierarchical)
            Text(activeProfile.map { ProfileMenuPresentationPolicy.displayName(for: $0) { $0.localized } }
                 ?? "Perfiles".localized)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: expands ? .infinity : 140, alignment: .leading)
            if expands, let rpm = activeProfile?.fixedSpeedRPM {
                Text("\(rpm) RPM")
                    .monospacedDigit()
                    .foregroundStyle(AppPalette.secondaryText)
            }
        }
        .accessibilityElement(children: .combine)
    }
}


extension FanMenuControlState {
    @MainActor
    init(monitor: FanMonitorService) {
        self.init(
            hasFans: !monitor.fans.isEmpty,
            canControlFans: monitor.canControlFans,
            isApplying: !monitor.pendingFanControls.isEmpty,
            isFanTestRunning: monitor.isFanTestRunning,
            isAutomaticRecoveryPending: monitor.isAutomaticRecoveryPending,
            isWriteRestricted: monitor.isWriteRestricted
        )
    }
}

/// Both the label and menu rows use this snapshot, so accessibility,
/// recovery and test states cannot disagree about which profile is active.
@MainActor
struct CoolingProfileMenuPresentation {
    let state: FanMenuControlState
    let activeProfile: FanControlProfile?

    init(monitor: FanMonitorService, store: CoolingProfileStore) {
        let state = FanMenuControlState(monitor: monitor)
        self.state = state
        activeProfile = ProfileMenuPresentationPolicy.activeProfile(
            selectedID: store.selectedProfileID,
            profiles: store.adaptiveProfiles + store.fixedSpeedProfiles,
            fans: monitor.fans,
            state: state
        )
    }
}
