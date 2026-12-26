import SwiftUI

/// Shared chrome of the launcher "vibes" cards (Game/Sound, Effect, Color,
/// Wipe): each toggle supplies only its icon, label, tint, and action.
///
/// `isActive` drives the fill (tint vs subtle surface), the white-vs-secondary
/// foreground, and the 0.96 rest-scale. Always-on cards (Wipe — wiping has no
/// "off" state) pass `isActive: true`, so they sit at full scale and full tint.
/// Cards that also change appearance while staying active (Effect cycling its
/// type, Wipe cycling its mode) add their own `.animation(..., value:)` for
/// that transition on top of this one.
struct LauncherChip<Icon: View>: View {
    let label: String
    let activeColor: Color
    let isActive: Bool
    let action: () -> Void
    @ViewBuilder var icon: () -> Icon

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                icon()
                Text(label)
                    .font(.caption.weight(.bold))
                    .tracking(0.3)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 84)
            .background {
                RoundedRectangle(cornerRadius: Radius.lg, style: .continuous)
                    .fill(isActive ? activeColor : Color.surfaceSubtle)
                    .shadow(color: isActive ? activeColor.opacity(0.45) : .clear, radius: 10, y: 5)
            }
            .foregroundStyle(isActive ? .white : Color.secondary)
            .contentShape(RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
        }
        .buttonStyle(.plain)
        .scaleEffect(isActive ? 1.0 : 0.96)
        .animation(.spring(response: 0.28, dampingFraction: 0.58), value: isActive)
    }
}
