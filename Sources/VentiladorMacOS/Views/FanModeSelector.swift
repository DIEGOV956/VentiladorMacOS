import SwiftUI

/// Separate native buttons keep release-to-Automatic actionable even when
/// taking active control is unavailable or an older request is pending.
struct FanModeSelector: View {
    let mode: FanMode?
    let canActivate: Bool
    var canRequestAutomatic = true
    let onSelect: (FanMode) -> Void

    var body: some View {
        HStack(spacing: 4) {
            modeButton("Auto".localized, mode: .auto, enabled: canRequestAutomatic)
            modeButton("Inteligente".localized, mode: .smart, enabled: canActivate)
            modeButton("Manual".localized, mode: .manual, enabled: canActivate)
        }
        .controlSize(.regular)
        .font(.caption)
        .accessibilityElement(children: .contain)
    }

    private func modeButton(_ title: String, mode choice: FanMode, enabled: Bool) -> some View {
        let selected = (mode == .gamer ? .smart : mode) == choice
        return Button {
            guard enabled else { return }
            onSelect(choice)
        } label: {
            HStack(spacing: 3) {
                if selected {
                    Image(systemName: "checkmark")
                        .font(.caption2.weight(.semibold))
                        .accessibilityHidden(true)
                }
                Text(title)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 20)
        }
        .modifier(FanModeButtonStyle(isSelected: selected))
        .disabled(!enabled)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct FanModeButtonStyle: ViewModifier {
    let isSelected: Bool
    @Environment(\.appTheme) private var theme

    @ViewBuilder
    func body(content: Content) -> some View {
        if isSelected {
            content.buttonStyle(.borderedProminent).tint(theme.accentFill)
        } else {
            content.buttonStyle(.bordered).tint(theme.accent)
        }
    }
}
