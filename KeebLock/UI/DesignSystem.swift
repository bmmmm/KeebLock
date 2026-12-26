import SwiftUI

// Design tokens — the single source for corner radii and label / stat fonts.
// Pick a step from here instead of a new value by eye.
//
// Plain CGFloat constants rather than an enum-with-cases: call sites read
// `Radius.md`, and the values stay usable anywhere a CGFloat is.

/// Corner-radius scale.
enum Radius {
    static let xs: CGFloat = 4
    static let sm: CGFloat = 8
    static let md: CGFloat = 12
    static let lg: CGFloat = 16
    static let xl: CGFloat = 24
}

// MARK: - Type scale

extension Font {
    /// All-caps section eyebrow ("DID YOU KNOW?", "KEYBOARD", "14-DAY
    /// ACTIVITY"). Apply alongside `.tracking(2)` and `.textCase(.uppercase)` —
    /// or use the `SectionEyebrow` view, which bundles all three.
    static let sectionEyebrow = Font.system(size: 11, weight: .heavy, design: .rounded)
}

// MARK: - Responsive UI scale

private struct UIScaleKey: EnvironmentKey {
    static let defaultValue: CGFloat = 1.0
}

extension EnvironmentValues {
    /// Continuous typography scale derived from the launcher window's current
    /// width. `1.0` at `UIScale.referenceWidth`; grows as the user enlarges
    /// the window so the launcher text fills the new width and stays readable
    /// at any size. Multiply explicit `.system(size:)` literals by this; the
    /// Settings form additionally maps it onto `dynamicTypeSize`.
    var uiScale: CGFloat {
        get { self[UIScaleKey.self] }
        set { self[UIScaleKey.self] = newValue }
    }
}

enum UIScale {
    /// Reference content size at which `uiScale == 1.0`. The launcher's base
    /// font sizes are tuned so the whole column fits exactly inside this box
    /// (including the TabView's tab bar + padding). The window keeps this
    /// width:height proportion, so the launcher scales but never needs to
    /// scroll. Ratio ≈ 0.73.
    static let referenceWidth: CGFloat = 600
    static let referenceHeight: CGFloat = 820

    /// Lower / upper clamp for the responsive scale. `minScale` is also the
    /// floor the window's `contentMinSize` is derived from, so the smallest
    /// allowed window is exactly the size at which the launcher still fits at
    /// `minScale` — drag any smaller is impossible, so the text can never
    /// collapse to unreadable and the no-scroll launcher can never clip.
    static let minScale: CGFloat = 0.92
    static let maxScale: CGFloat = 2.6

    /// The aspect ratio the window is pinned to (width : height).
    static var aspectRatio: CGSize { CGSize(width: referenceWidth, height: referenceHeight) }

    /// Smallest the window content is allowed to get — the reference box taken
    /// down to `minScale`. Used for both `contentMinSize` and the SwiftUI
    /// frame floor so the two agree and the launcher fits exactly at the floor.
    static var minContentSize: CGSize {
        CGSize(width: referenceWidth * minScale, height: referenceHeight * minScale)
    }

    /// Scale that makes the launcher fill the available window in BOTH
    /// dimensions without overflowing — the smaller of the width- and
    /// height-fit factors. Because the window is aspect-locked the two
    /// factors are equal in practice; the `min` is the belt-and-braces that
    /// guarantees "no scroll" even if the window is briefly off-ratio (e.g.
    /// clamped by the screen height). Clamped so it never collapses or
    /// explodes past readability.
    static func fit(in available: CGSize) -> CGFloat {
        guard available.width > 0, available.height > 0 else { return 1.0 }
        let byWidth = available.width / referenceWidth
        let byHeight = available.height / referenceHeight
        return min(maxScale, max(minScale, min(byWidth, byHeight)))
    }

    /// Bucket the continuous scale onto the discrete `DynamicTypeSize` ladder
    /// for the Settings form, whose native AppKit controls only respond to
    /// dynamic type. Stepped rather than smooth, but keeps the form's stock
    /// `.body`/`.caption` text growing with the window. The baseline is
    /// offset *well* up (scale 1.0 → `.xxxLarge`, ≈ the launcher's 19pt body)
    /// so the form reads as large as the launcher at the default window size,
    /// not stock-small next to it — and the top of the ladder runs into the
    /// accessibility sizes so the form keeps growing all the way to the
    /// launcher's max scale (2.6) instead of flatlining at a mid-size window.
    /// The form scrolls, so an aggressive baseline never clips — it just
    /// reads big.
    static func dynamicType(for scale: CGFloat) -> DynamicTypeSize {
        switch scale {
        case ..<0.95: return .xxLarge
        case ..<1.25: return .xxxLarge
        case ..<1.65: return .accessibility1
        case ..<2.10: return .accessibility2
        default:      return .accessibility3
        }
    }
}
