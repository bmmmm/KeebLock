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

    // MARK: - ⌘⌥Esc under Secure Event Input

    private func window(_ owner: String, _ level: Int) -> [String: Any] {
        [kCGWindowOwnerName as String: owner, kCGWindowLayer as String: level]
    }

    @Test func onlyALoginwindowDialogBelowTheLockCounts() {
        let isBehind = LockController.isSystemDialogBehindLock
        #expect(isBehind([window("Finder", 0), window("loginwindow", 996)]))
        #expect(!isBehind([window("Dock", 996)]))
        #expect(!isBehind([window("loginwindow", 0)]))
        #expect(!isBehind([window("loginwindow", 1000)]))
        #expect(!isBehind([]))
    }

    @Test func onlyANewlyOpenedForceQuitWindowUnlocks() throws {
        try withController { controller in
            controller.forceQuitWasOpen = true
            defer { controller.forceQuitWasOpen = false }
            #expect(!controller.forceQuitJustOpened(isOpen: true))
            #expect(!controller.forceQuitJustOpened(isOpen: false))
            #expect(controller.forceQuitJustOpened(isOpen: true))
        }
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

    // MARK: - counter readouts

    @Test func readoutsRefreshOncePerInput() throws {
        try withController { controller in
            controller.lastInputAt = 1
            let tick = controller.displayTick
            controller.refreshReadouts()
            controller.refreshReadouts()
            #expect(controller.displayTick == tick + 1)
            controller.lastInputAt = 2
            controller.refreshReadouts()
            #expect(controller.displayTick == tick + 2)
        }
    }

    // A counter that moves without setting lastInputAt would stay stale on
    // screen. Raw values are listed in installEventTap().
    @Test(arguments: [1, 3, 10, 12, 18, 22, 25, 30, 31, 32] as [UInt32])
    func everyCountedEventSetsLastInput(rawType: UInt32) throws {
        try withController { controller in
            let type = try #require(CGEventType(rawValue: rawType))
            let isKey = type == .keyDown || type == .flagsChanged
            let event = try #require(isKey
                ? CGEvent(keyboardEventSource: nil, virtualKey: type == .keyDown ? 0 : 56, keyDown: true)
                : CGEvent(source: nil))
            controller.modifiers = ModifierTracker()
            controller.lastInputAt = nil
            let before = counters(controller)
            _ = controller.handleEvent(type: type, event: event)
            #expect(counters(controller) != before)
            #expect(controller.lastInputAt != nil)
        }
    }

    private func counters(_ c: LockController) -> [Int] {
        [c.keystrokeCount, c.letterCount, c.numberCount, c.symbolCount, c.controlKeyCount,
         c.functionKeyCount, c.mediaKeyCount, c.leftClickCount, c.rightClickCount,
         c.middleClickCount, c.backClickCount, c.forwardClickCount, c.scrollCount,
         c.swipeCount, c.pinchCount, c.rotateCount]
    }
}
