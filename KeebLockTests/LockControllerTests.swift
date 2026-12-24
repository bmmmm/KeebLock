import AppKit
import Testing
@testable import KeebLock

/// Runs on the shared controller without ever starting a lock: no event tap,
/// no lock windows.
@MainActor
struct LockControllerTests {

    /// Synchronous on the main actor, so tests can't see each other's state.
    private func withController(_ body: (LockController) throws -> Void) throws {
        let controller = LockController.shared
        try #require(!controller.isLocked && controller.eventTap == nil)
        // Saved to the user's preferences when the test host quits.
        let savedCounts = controller.overallKeyCounts
        controller.soundPlayer.setVolume(0)
        controller.keystrokeCount = 0
        defer {
            controller.isLocked = false
            controller.isStopping = false
            controller.removeKeyMonitor()
            controller.overallKeyCounts = savedCounts
        }
        try body(controller)
    }

    private func keyEvent(_ keycode: CGKeyCode, _ type: CGEventType) throws -> NSEvent {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: keycode, keyDown: true))
        event.type = type
        event.flags = []
        return try #require(NSEvent(cgEvent: event))
    }

    // MARK: - keys that reach the app instead of the tap

    @Test func keysReachingTheAppCountWhileLocked() throws {
        try withController { controller in
            controller.modifiers = ModifierTracker(held: [56])
            controller.installKeyMonitor()
            controller.isLocked = true

            NSApp.sendEvent(try keyEvent(0, .keyDown))
            #expect(controller.keystrokeCount == 1)
            NSApp.sendEvent(try keyEvent(56, .flagsChanged))
            #expect(controller.modifiers.held.isEmpty)
            #expect(controller.handleKeyInApp(try keyEvent(0, .keyDown)) == nil)
            #expect(controller.keystrokeCount == 2)
        }
    }

    @Test func keysPassWhenUnlockedAndOnceUnlockingBegins() throws {
        try withController { controller in
            let key = try keyEvent(0, .keyDown)
            #expect(controller.handleKeyInApp(key) === key)
            controller.isLocked = true
            controller.isStopping = true
            #expect(controller.handleKeyInApp(key) === key)
            #expect(controller.keystrokeCount == 0)
        }
    }
}
