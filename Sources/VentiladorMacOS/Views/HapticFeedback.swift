// HapticFeedback.swift
// Subtle macOS Force Touch trackpad feedback for fan controls and mode switching.

import AppKit

enum HapticFeedback {
    /// Plays subtle alignment feedback (ideal for switching discrete modes or presets).
    @MainActor
    static func performAlignment() {
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
    }

    /// Plays subtle level change feedback (ideal for continuous slider changes).
    @MainActor
    static func performLevelChange() {
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .default)
    }
}
