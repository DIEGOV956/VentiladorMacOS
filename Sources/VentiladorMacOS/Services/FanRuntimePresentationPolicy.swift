import Foundation

enum FanRuntimePresentationPolicy {
    /// Fan indices and left/right names do not prove that a rotor cools only
    /// the CPU or GPU. Use the hottest measured component unless explicitly set.
    static func thermalBinding(savedRawValue: String?, previous: FanThermalSourceBinding? = nil)
        -> FanThermalSourceBinding
    {
        savedRawValue.flatMap(FanThermalSourceBinding.init(rawValue:)) ?? previous ?? .hotspot
    }

    static func profileName(mode: FanMode?, selectedProfileName: String?, hasFans: Bool) -> String {
        guard hasFans else { return "Solo monitoreo" }
        switch mode {
        case .auto: return "Automático"
        case .manual: return selectedProfileName ?? "Manual"
        case .smart, .gamer: return selectedProfileName ?? "Inteligente"
        case nil: return "Modo mixto"
        }
    }
}
