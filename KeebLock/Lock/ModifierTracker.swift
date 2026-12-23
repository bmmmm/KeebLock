import CoreGraphics

/// Pairs `flagsChanged` events into presses and releases and answers whether
/// the ⌘⌥Esc escape hatch applies. A value type without clock or system
/// queries so both rules stay unit-testable; seeding from the live keyboard
/// state and the warmup decision belong to `LockController`.
struct ModifierTracker {
    enum Outcome: Equatable {
        case notAModifier, press, release
    }

    /// Keycodes that fire as `flagsChanged` rather than `keyDown`. Press AND
    /// release fire the same event type for a given keycode, distinguished by
    /// tracking the held set. Includes both left/right variants for
    /// shift/cmd/opt/ctrl plus caps-lock and fn.
    static let keycodes: Set<UInt16> = [
        54, 55, 56, 57, 58, 59, 60, 61, 62, 63,
    ]
    static let capsLock: UInt16 = 57
    static let escape: UInt16 = 53

    private(set) var held: Set<UInt16>

    init(held: Set<UInt16> = []) {
        self.held = held
    }

    /// First event for a keycode = press, second = release. Must be called
    /// for every flagsChanged, warmup included: skipping a warmup-era press
    /// makes its later release look like a press — a spurious wipe, and worse,
    /// inverted parity for that modifier for the rest of the session.
    mutating func handle(keycode: UInt16) -> Outcome {
        guard Self.keycodes.contains(keycode) else { return .notAModifier }
        // Caps Lock toggles: macOS emits ONE flagsChanged per physical press
        // (the lock-state change), not a press/release pair. Pairing it
        // classified every second press as a "release" and dropped its wipe.
        // Keep it out of `held` so it can't desync the pairing set.
        if keycode == Self.capsLock { return .press }
        if held.remove(keycode) != nil { return .release }
        held.insert(keycode)
        return .press
    }

    var commandHeld: Bool { held.contains(54) || held.contains(55) }
    var optionHeld: Bool { held.contains(58) || held.contains(61) }

    /// Escape with both Command and Option held, checking BOTH the tracked
    /// set (robust — flagsChanged populates it even in warmup) and the event's
    /// own flags.
    func isEscapeHatch(keycode: UInt16, flags: CGEventFlags) -> Bool {
        guard keycode == Self.escape else { return false }
        return (commandHeld && optionHeld) || flags.contains([.maskCommand, .maskAlternate])
    }
}
