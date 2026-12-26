import Testing
@testable import KeebLock

@MainActor
struct DebugSnapshotTests {

    /// Latency stats are sampled whatever the switch says; it only gates the
    /// event ring. A snapshot must not suggest otherwise.
    @Test func verbosePerfLineDescribesTheEventLogOnly() {
        #expect(DebugLog.verbosePerfLine(true) == "verbose perf:    on (event log, cursor-jump snapshots)")
        #expect(DebugLog.verbosePerfLine(false) == "verbose perf:    off (no event log or cursor-jump snapshots)")
    }
}
