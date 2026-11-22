import SwiftUI

/// A native, anchored picker with enough space for names and RPM values.
/// The list has an opaque semantic surface: telemetry behind the popover must
/// never compete with the choices or the effective-profile checkmark.
struct CoolingProfilePicker: View {
    @ObservedObject var monitor: FanMonitorService
    @ObservedObject private var store: CoolingProfileStore
    var expands: Bool
    var fixedSpeedOnly: Bool
    var onCreateProfile: (() -> Void)?

    @Environment(\.appTheme) private var theme
    @State private var isPresented = false
    @State private var createAfterDismissal = false

    init(monitor: FanMonitorService, expands: Bool = false, fixedSpeedOnly: Bool = false,
         onCreateProfile: (() -> Void)? = nil) {
        self.monitor = monitor
        self.store = monitor.profileStore
        self.expands = expands
        self.fixedSpeedOnly = fixedSpeedOnly
        self.onCreateProfile = onCreateProfile
    }

    private var activeProfileAccessibilityValue: String {
        let presentation = CoolingProfileMenuPresentation(monitor: monitor, store: store)
        guard let profile = presentation.activeProfile, !fixedSpeedOnly || profile.fixedSpeedRPM != nil else {
            return ""
        }
        let name = ProfileMenuPresentationPolicy.displayName(for: profile) { $0.localized }
        guard let rpm = profile.fixedSpeedRPM else { return name }
        return "\(name), \(rpm.formatted()) \("revoluciones por minuto".localized)"
    }

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            HStack(spacing: 8) {
                CoolingProfileMenuLabel(monitor: monitor, expands: expands)
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: expands ? .infinity : nil)
            .frame(minHeight: 24)
        }
        .buttonStyle(.bordered)
        .controlSize(.regular)
        .tint(theme.accent)
        .accessibilityLabel((fixedSpeedOnly ? "Perfiles manuales" : "Perfil de ventilación").localized)
        .accessibilityValue(activeProfileAccessibilityValue)
        .accessibilityHint("Muestra los perfiles disponibles.".localized)
        .help("Selecciona un perfil de ventilación.".localized)
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            CoolingProfilePickerContent(
                monitor: monitor,
                fixedSpeedOnly: fixedSpeedOnly,
                onSelect: { isPresented = false },
                onCreateProfile: onCreateProfile == nil ? nil : {
                    createAfterDismissal = true
                    isPresented = false
                }
            )
            .presentationBackground(AppPalette.surface)
            .onExitCommand { isPresented = false }
            .onDisappear {
                guard createAfterDismissal else { return }
                createAfterDismissal = false
                let create = onCreateProfile
                // Present the parent's sheet after this transient view has
                // gone away, rather than stacking a sheet over the popover.
                Task { @MainActor in
                    await Task.yield()
                    create?()
                }
            }
        }
    }
}

private struct CoolingProfilePickerContent: View {
    @ObservedObject var monitor: FanMonitorService
    @ObservedObject private var store: CoolingProfileStore
    var fixedSpeedOnly: Bool
    var onSelect: () -> Void
    var onCreateProfile: (() -> Void)?

    @ScaledMetric(relativeTo: .body) private var rowHeight: CGFloat = 56
    @Environment(\.appTheme) private var theme

    init(monitor: FanMonitorService, fixedSpeedOnly: Bool, onSelect: @escaping () -> Void,
         onCreateProfile: (() -> Void)?) {
        self.monitor = monitor
        self.store = monitor.profileStore
        self.fixedSpeedOnly = fixedSpeedOnly
        self.onSelect = onSelect
        self.onCreateProfile = onCreateProfile
    }

    private var presentation: CoolingProfileMenuPresentation {
        CoolingProfileMenuPresentation(monitor: monitor, store: store)
    }

    private var hasBothGroups: Bool {
        !adaptiveProfiles.isEmpty && !store.fixedSpeedProfiles.isEmpty
    }

    private var adaptiveProfiles: [FanControlProfile] {
        fixedSpeedOnly ? [] : store.adaptiveProfiles
    }

    private var listHeight: CGFloat {
        let count = adaptiveProfiles.count + store.fixedSpeedProfiles.count
        let headings: CGFloat = hasBothGroups ? 48 : 0
        return min(320, max(rowHeight, CGFloat(count) * rowHeight) + headings + 16)
    }

    private var unavailableMessage: String {
        let state = presentation.state
        if state.isApplying { return "Aplicando perfil…".localized }
        if state.isFanTestRunning { return "Hay una prueba de ventiladores en curso.".localized }
        if state.isAutomaticRecoveryPending { return "Esperando la devolución del control a macOS.".localized }
        return "El control de ventiladores no está disponible.".localized
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text((fixedSpeedOnly ? "Perfiles manuales" : "Perfil de ventilación").localized)
                .font(.headline)
                .foregroundStyle(.primary)
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .accessibilityAddTraits(.isHeader)

            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if !adaptiveProfiles.isEmpty {
                        if hasBothGroups { groupHeading("Curvas") }
                        ForEach(adaptiveProfiles) { profileRow($0) }
                    }
                    if !store.fixedSpeedProfiles.isEmpty {
                        if hasBothGroups { groupHeading("Velocidad fija") }
                        ForEach(store.fixedSpeedProfiles) { profileRow($0) }
                    }
                    if adaptiveProfiles.isEmpty && store.fixedSpeedProfiles.isEmpty {
                        Text((fixedSpeedOnly ? "No hay perfiles de velocidad fija." : "No hay perfiles disponibles.").localized)
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .padding(12)
                    }
                }
                .padding(8)
            }
            .frame(height: listHeight)
            .scrollIndicators(.automatic)

            if !presentation.state.canActivateProfile {
                Label(unavailableMessage, systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
            }

            if let onCreateProfile {
                Divider()
                Button(action: onCreateProfile) {
                    Label("Crear perfil…".localized, systemImage: "plus")
                        .font(.body)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(minHeight: 28)
                        .padding(.horizontal, 8)
                }
                .buttonStyle(.borderless)
                .disabled(!store.canCreateProfile)
                .padding(8)
            }
        }
        .frame(width: 308)
        // Semantic colors follow light/dark appearance and Increase Contrast.
        // An opaque list also honors Reduce Transparency without a custom blur.
        .background(AppPalette.surface)
        .tint(theme.accent)
    }

    private func groupHeading(_ title: String) -> some View {
        Text(title.localized)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.top, 6)
            .accessibilityAddTraits(.isHeader)
    }

    private func profileRow(_ profile: FanControlProfile) -> some View {
        CoolingProfilePickerRow(
            name: ProfileMenuPresentationPolicy.displayName(for: profile) { $0.localized },
            rpm: profile.fixedSpeedRPM,
            isActive: presentation.activeProfile?.id == profile.id,
            isEnabled: presentation.state.canActivateProfile
        ) {
            guard monitor.activateProfile(profile) else { return }
            HapticFeedback.performAlignment()
            onSelect()
        }
    }
}

private struct CoolingProfilePickerRow: View {
    var name: String
    var rpm: Int?
    var isActive: Bool
    var isEnabled: Bool
    var action: () -> Void

    @Environment(\.appTheme) private var theme
    @State private var isHovered = false
    @FocusState private var isFocused: Bool

    private var detail: String {
        rpm.map { "\($0) RPM" } ?? "Curva de temperatura".localized
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(name)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(detail)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: "checkmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(theme.accent)
                    .opacity(isActive ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(minHeight: 48)
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .focused($isFocused)
        .background {
            RoundedRectangle(cornerRadius: 8)
                .fill(isActive ? theme.subtleFill
                      : isHovered && isEnabled ? Color(nsColor: .controlColor) : .clear)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(isFocused ? theme.accent : .clear, lineWidth: 2)
        }
        .onHover { isHovered = $0 }
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.55)
        .accessibilityLabel(name)
        .accessibilityValue(detail)
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .help(name)
    }
}
