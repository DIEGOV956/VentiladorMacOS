import SwiftUI

struct ManualFanTargetNotice: View {
    let status: ManualFanTargetStatus?

    var body: some View {
        if let status, status.requiresThermalProtection {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Mínimo térmico de la app: %d RPM".localized(status.protectedRPM.rounded().safeInt))
                        .font(.caption.weight(.medium))
                    Text("Se conserva tu solicitud y se retomará al bajar la temperatura.".localized)
                        .font(.caption2)
                        .foregroundStyle(AppPalette.secondaryText)
                }
                .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "thermometer.medium")
                    .accessibilityHidden(true)
            }
            .foregroundStyle(AppPalette.warningText)
            .accessibilityElement(children: .combine)
            .help("La protección térmica puede elevar el objetivo. Las RPM actuales se miden por separado.".localized)
        }
    }
}
