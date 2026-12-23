import CoreGraphics
import Testing
@testable import KeebLock

struct ModifierTrackerTests {

    // MARK: - press/release pairing

    @Test func pressThenReleaseEmptiesTheHeldSet() {
        var tracker = ModifierTracker()
        #expect(tracker.handle(keycode: 56) == .press)
        #expect(tracker.held == [56])
        #expect(tracker.handle(keycode: 56) == .release)
        #expect(tracker.held.isEmpty)
    }

    @Test func consecutivePairsStayInPhase() {
        var tracker = ModifierTracker()
        let outcomes = (0..<5).map { _ in tracker.handle(keycode: 59) }
        #expect(outcomes == [.press, .release, .press, .release, .press])
    }

    // Caps Lock emits one event per physical press, never a release.
    @Test func everyCapsLockEventIsAPress() {
        var tracker = ModifierTracker()
        for _ in 0..<3 {
            #expect(tracker.handle(keycode: 57) == .press)
            #expect(tracker.held.isEmpty)
        }
    }

    @Test func nonModifierIsIgnored() {
        var tracker = ModifierTracker(held: [55])
        #expect(tracker.handle(keycode: 0) == .notAModifier)
        #expect(tracker.held == [55])
    }

    // A modifier held while clicking Start arrives as a lone release.
    @Test func seededModifierReleasesOnItsFirstEvent() {
        var tracker = ModifierTracker(held: [56])
        #expect(tracker.handle(keycode: 56) == .release)
        #expect(tracker.held.isEmpty)
    }

    @Test func leftAndRightVariantsAreIndependent() {
        var tracker = ModifierTracker(held: [55])
        #expect(tracker.handle(keycode: 54) == .press)
        #expect(tracker.held == [54, 55])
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
