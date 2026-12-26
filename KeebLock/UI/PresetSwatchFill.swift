import SwiftUI

/// Fill of a color-preset swatch: rainbow for random, struck-through gray for
/// transparent, else the color. The caller sizes and clips it; `side` is that
/// size, for the diagonal.
struct PresetSwatchFill: View {
    let preset: ColorPreset
    let side: CGFloat

    var body: some View {
        switch preset {
        case .random:
            LinearGradient.presetRainbow
        case .transparent:
            ZStack {
                Color.gray.opacity(0.25)
                Path { p in
                    p.move(to: .init(x: 0, y: side))
                    p.addLine(to: .init(x: side, y: 0))
                }
                .stroke(Color.red, lineWidth: 2)
            }
        default:
            preset.swiftUIColor
        }
    }
}
