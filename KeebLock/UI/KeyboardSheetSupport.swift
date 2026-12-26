import Carbon
import SwiftUI

// Shared by the Cleanmap and Trailmap sheets.

extension KeyboardLayoutLookup {
    /// Modifier / special keycodes whose labels stay as their hard-coded
    /// glyphs. UCKeyTranslate would either return control chars or yield
    /// the same letter on every layout, so static is more useful.
    private static let staticLabelKeycodes: Set<UInt16> = [
        53,                                                        // esc
        122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111,    // F1–F12
        51, 48, 57, 36,                                            // delete tab caps return
        56, 60,                                                    // shift
        63, 59, 62, 58, 61, 55, 54, 49,                            // fn ctrl opt cmd space
        123, 124, 125, 126,                                        // arrows
    ]

    /// Layout-correct labels per keycode for the current input source; a key
    /// without an entry keeps its static `KeyboardKey.label`. Cheap (~50
    /// UCKeyTranslate calls), meant for view appear and layout switches.
    static func currentLabels() -> [UInt16: String] {
        guard let src = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return [:] }
        var map: [UInt16: String] = [:]
        for row in KeyboardLayout.rows {
            for key in row {
                guard let code = key.code,
                      !staticLabelKeycodes.contains(code) else { continue }
                if let label = translate(keycode: code, source: src) {
                    map[code] = label
                }
            }
        }
        return map
    }
}

extension Dictionary where Key == UInt16, Value == String {
    /// Label for a tile: the translated one when available.
    func label(for key: KeyboardKey) -> String {
        if let code = key.code, let translated = self[code] { return translated }
        return key.label
    }
}

/// Bottom bar of a sheet: destructive reset on the left, Done on the right.
struct ResetSheetFooter: View {
    let resetTitle: String
    let isResetDisabled: Bool
    let reset: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        HStack {
            Button(role: .destructive, action: reset) {
                Label(resetTitle, systemImage: "arrow.counterclockwise")
                    .foregroundStyle(.red)
            }
            .buttonStyle(.bordered)
            .tint(.red)
            .disabled(isResetDisabled)
            Spacer()
            Button("Done") { dismiss() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut("w", modifiers: .command)
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }
}
