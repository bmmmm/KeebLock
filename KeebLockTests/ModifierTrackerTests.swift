import CoreGraphics
import Testing
@testable import KeebLock

struct ModifierTrackerTests {

    // MARK: - press/release pairing

    @Test func pressThenReleaseEmptiesTheHeldSet() {
        var tracker = ModifierTracker()
        #expect(tracker.handle(keycode: 56, flags: []) == .press)
        #expect(tracker.held == [56])
        #expect(tracker.handle(keycode: 56, flags: []) == .release)
        #expect(tracker.held.isEmpty)
    }

    @Test func consecutivePairsStayInPhase() {
        var tracker = ModifierTracker()
        let outcomes = (0..<5).map { _ in tracker.handle(keycode: 59, flags: []) }
        #expect(outcomes == [.press, .release, .press, .release, .press])
    }

    // Caps Lock emits one event per physical press, never a release.
    @Test func everyCapsLockEventIsAPress() {
        var tracker = ModifierTracker()
        for _ in 0..<3 {
            #expect(tracker.handle(keycode: 57, flags: []) == .press)
            #expect(tracker.held.isEmpty)
        }
    }

    @Test func nonModifierIsIgnored() {
        var tracker = ModifierTracker(held: [55])
        #expect(tracker.handle(keycode: 0, flags: []) == .notAModifier)
        #expect(tracker.held == [55])
    }

    // A modifier held while clicking Start arrives as a lone release.
    @Test func seededModifierReleasesOnItsFirstEvent() {
        var tracker = ModifierTracker(held: [56])
        #expect(tracker.handle(keycode: 56, flags: []) == .release)
        #expect(tracker.held.isEmpty)
    }

    @Test func leftAndRightVariantsAreIndependent() {
        var tracker = ModifierTracker(held: [55])
        #expect(tracker.handle(keycode: 54, flags: []) == .press)
        #expect(tracker.held == [54, 55])
    }

    // MARK: - events missed while the tap was disabled

    private static let flags: [(keycode: UInt16, flag: CGEventFlags)] = [
        (54, .maskCommand), (55, .maskCommand), (56, .maskShift), (60, .maskShift),
        (58, .maskAlternate), (61, .maskAlternate), (59, .maskControl), (62, .maskControl),
        (63, .maskSecondaryFn),
    ]

    @Test func missedReleaseDoesNotInvertThePairing() {
        for (keycode, flag) in Self.flags {
            var tracker = ModifierTracker()
            #expect(tracker.handle(keycode: keycode, flags: flag) == .press)
            tracker.noteInterruption()
            #expect(tracker.handle(keycode: keycode, flags: flag) == .press)
            #expect(tracker.handle(keycode: keycode, flags: []) == .release)
        }
    }

    @Test func missedPressDoesNotInvertThePairing() {
        for (keycode, flag) in Self.flags {
            var tracker = ModifierTracker()
            tracker.noteInterruption()
            #expect(tracker.handle(keycode: keycode, flags: []) == .release)
            #expect(tracker.handle(keycode: keycode, flags: flag) == .press)
        }
    }

    // Both Shift keys down: releasing one leaves the shared flag set, so past
    // the first event the pairing has to decide, not the flags.
    @Test func pairingDecidesAgainAfterTheFirstEvent() {
        var tracker = ModifierTracker()
        tracker.noteInterruption()
        #expect(tracker.handle(keycode: 56, flags: .maskShift) == .press)
        #expect(tracker.handle(keycode: 60, flags: .maskShift) == .press)
        #expect(tracker.handle(keycode: 60, flags: .maskShift) == .release)
        #expect(tracker.handle(keycode: 56, flags: []) == .release)
    }

    @Test func interruptionKeepsTheEscapeHatch() {
        var tracker = ModifierTracker(held: [55, 58])
        tracker.noteInterruption()
        #expect(tracker.isEscapeHatch(keycode: 53, flags: []))
    }

    // MARK: - ⌘⌥Esc escape hatch

    @Test func escapeHatchAcceptsEveryTrackedCommandOptionPair() {
        for command in [UInt16(54), 55] {
            for option in [UInt16(58), 61] {
                let tracker = ModifierTracker(held: [command, option])
                #expect(tracker.isEscapeHatch(keycode: 53, flags: []))
            }
        }
    }

    @Test func escapeHatchNeedsBothTrackedModifiers() {
        #expect(!ModifierTracker(held: [55]).isEscapeHatch(keycode: 53, flags: []))
        #expect(!ModifierTracker(held: [58]).isEscapeHatch(keycode: 53, flags: []))
    }

    @Test func escapeHatchAcceptsEventFlagsAlone() {
        let tracker = ModifierTracker()
        #expect(tracker.isEscapeHatch(keycode: 53, flags: [.maskCommand, .maskAlternate]))
        #expect(!tracker.isEscapeHatch(keycode: 53, flags: .maskCommand))
        #expect(!tracker.isEscapeHatch(keycode: 53, flags: .maskAlternate))
    }

    @Test func escapeHatchNeedsTheEscapeKey() {
        let tracker = ModifierTracker(held: [55, 58])
        #expect(!tracker.isEscapeHatch(keycode: 12, flags: [.maskCommand, .maskAlternate]))
    }
}
