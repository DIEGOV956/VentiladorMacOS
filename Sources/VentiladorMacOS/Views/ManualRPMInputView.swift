import SwiftUI

/// Keep typing separate from hardware writes; only Apply or Return commits it.
struct ManualRPMInputView: View {
    let targetRPM: Double
    let minimumRPM: Double
    let maximumRPM: Double
    let onApply: (Double) -> Void

    @State private var text = ""
    @FocusState private var isEditing: Bool

    private var requestedRPM: Double? {
        ManualRPMEntryPolicy.validatedRPM(text, minimumRPM: minimumRPM, maximumRPM: maximumRPM)
    }

    private var validationMessage: String? {
        guard requestedRPM == nil else { return nil }
        return "Introduce un número entero entre %d y %d RPM.".localized(minimumRPM.safeInt, maximumRPM.safeInt)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                TextField("RPM personalizado".localized, text: $text)
                    .textFieldStyle(.roundedBorder)
                    .monospacedDigit()
                    .focused($isEditing)
                    .onSubmit(apply)
                    .onExitCommand {
                        synchronize()
                        isEditing = false
                    }
                    .accessibilityLabel("RPM personalizado".localized)
                    .accessibilityHint(validationMessage ?? "Introduce un valor numérico de RPM entre %d y %d".localized(minimumRPM.safeInt, maximumRPM.safeInt))
                    .help("Introduce un valor de RPM entre %d y %d".localized(minimumRPM.safeInt, maximumRPM.safeInt))
                Text("RPM")
                    .font(.caption)
                    .foregroundStyle(AppPalette.secondaryText)
                Button("Aplicar".localized, action: apply)
                    .buttonStyle(.bordered)
                    .disabled(requestedRPM == nil)
                    .controlSize(.small)
                    .accessibilityLabel("Aplicar velocidad personalizada".localized)
                    .accessibilityHint("Establece la velocidad del ventilador al valor en RPM introducido".localized)
                    .help("Aplica el valor manual de RPM especificado".localized)
            }
            Text("Rango: %d–%d RPM".localized(minimumRPM.safeInt, maximumRPM.safeInt))
                .font(.caption.weight(.medium))
                .foregroundStyle(AppPalette.secondaryText)
            if let validationMessage {
                Label(validationMessage, systemImage: "exclamationmark.circle")
                    .font(.caption)
                    .foregroundStyle(AppPalette.warningText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .combine)
            }
        }
        .onAppear(perform: synchronize)
        .onChange(of: targetRPM) { _, _ in
            if !isEditing { synchronize() }
        }
    }

    private func synchronize() { text = String(targetRPM.safeInt) }

    private func apply() {
        guard let rpm = requestedRPM else { return }
        isEditing = false
        text = String(rpm.safeInt)
        HapticFeedback.performAlignment()
        onApply(rpm)
    }
}
