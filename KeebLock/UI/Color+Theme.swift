import SwiftUI

// Semantic color layer.
//
// Accent: prefer the `.tint` ShapeStyle (e.g. `.foregroundStyle(.tint)`,
// `.fill(.tint.opacity(0.08))`). The root WindowGroup sets
// `.tint(appTheme.color)`, so `.tint` already carries the active theme — leaf
// views should read it from the environment instead of reaching into
// AppSettings.shared.appTheme.color. Genuine *status* colors (.red / .orange /
// .green build-shield, overdrive warning) and per-effect activeColors stay
// literal: they encode meaning, not theme.
extension Color {
    // MARK: Launcher / settings surfaces (light-mode-aware, built on .primary)

    /// Default subtle surface fill — inactive launcher chips, card backings.
    static let surfaceSubtle = Color.primary.opacity(0.06)

    // MARK: Muted foreground ladder (over the dark HUD, built on white)

    /// Standard muted text.
    static let muted = Color.white.opacity(0.70)
    /// Quieter muted text — captions, hints.
    static let mutedSubtle = Color.white.opacity(0.55)
}

extension LinearGradient {
    /// Five-stop spectrum that represents the "random color" preset.
    static let presetRainbow = LinearGradient(
        colors: [.pink, .yellow, .green, .blue, .purple],
        startPoint: .leading, endPoint: .trailing
    )
}
