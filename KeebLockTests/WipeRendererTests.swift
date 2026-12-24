import AppKit
import Testing
@testable import KeebLock

@MainActor
struct WipeRendererTests {

    // The key that completes a stage may also unlock, so the session record
    // reads the count in the same main-queue turn.
    @Test(.enabled(if: NSScreen.screens.first != nil))
    func completedStageCountsImmediately() throws {
        let renderer = WipeRenderer(
            screen: try #require(NSScreen.screens.first),
            fixedBg: nil, fixedPixel: nil, cellsPerAxis: 2, stageThreshold: 1.0
        )
        let cells = renderer.snapshotState().totalCells
        for _ in 0..<(cells - 1) { renderer.wipeRandomCell() }
        #expect(renderer.stageReached == 1)
        renderer.wipeRandomCell()
        #expect(renderer.stageReached == 2)
    }
}
