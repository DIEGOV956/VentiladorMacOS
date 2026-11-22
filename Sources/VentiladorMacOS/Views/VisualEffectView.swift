// VisualEffectView.swift
// Native macOS NSVisualEffectView wrapper for Apple-grade materials and vibrancy.

import SwiftUI
import AppKit

struct VisualEffectView: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .underWindowBackground
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow
    var state: NSVisualEffectView.State = .followsWindowActiveState

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = state
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = state
    }
}

/// Reserve Liquid Glass for floating controls. Content cards retain standard
/// surfaces, and accessibility preferences always take precedence over glass.
private struct AppControlGlassModifier<S: Shape>: ViewModifier {
    var shape: S
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceTransparency || contrast == .increased {
            content
                .background(AppPalette.surface, in: shape)
                .overlay { shape.stroke(AppPalette.separator, lineWidth: 1) }
        } else if #available(macOS 26, *) {
            // A panel of text and controls needs regular glass. Clear glass is
            // intended for controls over photos/video, not telemetry panels.
            content.glassEffect(.regular, in: shape)
        } else {
            content.background(.regularMaterial, in: shape)
        }
    }
}

extension View {
    func appControlGlass(in shape: some Shape) -> some View {
        modifier(AppControlGlassModifier(shape: shape))
    }
}
