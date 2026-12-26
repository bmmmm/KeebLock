import Combine
import CoreGraphics
import Darwin
import Foundation

// Lightweight in-process telemetry for the lock loop. Counters are bumped from
// hot paths (event-tap callback, wipe scheduler, JSON I/O) and surfaced via
// the Settings → Debug panel and DebugLog snapshots. All public state is
// MainActor-isolated to match the project default; hot-path bumps are cheap
// integer mutations on the same actor that drives the event tap callback.
//
// AppSettings.shared.verbosePerfEnabled gates only the per-event STRING work
// (recordEvent / event ring). Callback-latency sampling and percentile rings
// run unconditionally: they cost ~10 ns each, and percentiles must not depend
// on a debug toggle that itself inflates the numbers.
@MainActor
final class PerfMetrics: ObservableObject {
    static let shared = PerfMetrics()

    /// Bumps once per 1 Hz rate-timer tick (and on sessionStart/Stop) so
    /// SwiftUI views observing PerfMetrics refresh at 1 Hz instead of
    /// per-event. Every other field stays a plain `var`, read on demand from
    /// inside body(): publishing from the CGEventTap callback can land during a
    /// view update ("Publishing changes from within view updates is not
    /// allowed") and lets the callback race the update phase.
    @Published private(set) var tickSeq: Int = 0

    // MARK: - Event-tap callback latency (ns) — plain, refreshed at 1 Hz
    private(set) var latency = LatencyTrack()
    // Per-type split, fed in lockstep with the combined track. Shows whether
    // mouse callback latency degrades during keyDown bursts (MainActor
    // saturation under mixed load). Separate rings also keep mouseMoved at
    // 60 Hz from pushing keyDown samples out of the combined window.
    private(set) var keyLatency = LatencyTrack()
    private(set) var mouseLatency = LatencyTrack()

    // MARK: - Per-second rates (sliding 1 s bucket)
    private(set) var eventTapEventsPerSec: Int = 0
    private(set) var mouseEventsPerSec: Int = 0
    private(set) var wipeCallsPerSec: Int = 0
    private(set) var mainHopsPerSec: Int = 0

    // MARK: - Allocation / I/O counters (cumulative across session)
    private(set) var nsEventAllocations: Int = 0
    private(set) var jsonEncodeCount: Int = 0
    private(set) var jsonDecodeCount: Int = 0
    private(set) var userDefaultsWrites: Int = 0
    /// Number of times macOS posted `tapDisabledByTimeout` against our
    /// event tap during this session. This is the smoking gun for the
    /// cursor-flicker symptom: when the callback misses its budget,
    /// macOS briefly disables the tap, so the cursor (which we normally
    /// swallow via mouseMoved) becomes reactive for a frame or two.
    /// Non-zero values here mean the lock loop blew its time budget.
    private(set) var tapTimeoutCount: Int = 0
    /// Cumulative wipe count across the session, distinct from
    /// `wipeBucket` (which is a sliding 1-second bucket reset on each
    /// rate-timer tick). Bumped from `recordWipe()` so it survives the
    /// tick reset and gives the perf-test snapshot a stable total.
    private(set) var wipesTotal: Int = 0

    // MARK: - Memory
    private(set) var memoryStartMB: Double = 0
    private(set) var memoryNowMB: Double = 0
    var memoryDeltaMB: Double { memoryNowMB - memoryStartMB }

    // MARK: - Internal sampling state

    private var eventBucket = 0
    private var mouseEventBucket = 0
    private var wipeBucket = 0
    private var mainHopBucket = 0

    private var rateTimer: Timer?

    /// Chronological ring of the last N events handled by the lock loop.
    /// Useful for spotting bursts / hangs — the per-second rates show a
    /// moving average, but a ring of timestamped tags shows whether 80
    /// of the 105 events landed in a single 50 ms window. Only filled
    /// when verbose-perf is on; zero cost otherwise.
    private var eventRing: [String] = []
    private let eventRingCapacity = 80
    private var eventRingHead = 0
    private var sessionStartTicks: UInt64 = 0

    // mach_absolute_time → ns conversion factor (1 on x86, 125/3 on Apple silicon).
    private static let machTimebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    private init() {}

    // MARK: - Lifecycle

    /// Begin a measurement window for the current lock session.
    func sessionStart() {
        reset()
        memoryStartMB = Self.currentResidentMB()
        memoryNowMB = memoryStartMB
        sessionStartTicks = mach_absolute_time()
        startRateTimer()
        tickSeq &+= 1
    }

    func sessionStop() {
        stopRateTimer()
        memoryNowMB = Self.currentResidentMB()
        tickSeq &+= 1
    }

    /// Discard all samples; called at session start so figures shown in
    /// Settings always reflect the current run.
    func reset() {
        latency.reset()
        keyLatency.reset()
        mouseLatency.reset()

        eventTapEventsPerSec = 0
        mouseEventsPerSec = 0
        wipeCallsPerSec = 0
        mainHopsPerSec = 0
        eventBucket = 0
        mouseEventBucket = 0
        wipeBucket = 0
        mainHopBucket = 0

        nsEventAllocations = 0
        jsonEncodeCount = 0
        jsonDecodeCount = 0
        userDefaultsWrites = 0
        tapTimeoutCount = 0
        wipesTotal = 0

        eventRing.removeAll(keepingCapacity: true)
        eventRingHead = 0
    }

    /// Append a one-line tag for the current event to the ring buffer.
    /// Includes elapsed-ms relative to session start so timing patterns
    /// are visible at a glance in the snapshot. Cheap when verbose-perf
    /// is off (single bool check + return). `tag` is autoclosured so
    /// interpolated call-sites (`"mouseAux btn=\(button)"` etc.) don't
    /// build the string at all on the hot path when verbose is off.
    func recordEvent(_ tag: @autoclosure () -> String) {
        guard AppSettings.shared.verbosePerfEnabled else { return }
        let elapsedMs = Self.ticksToNs(mach_absolute_time() &- sessionStartTicks) / 1_000_000
        let line = "+\(elapsedMs)ms \(tag())"
        if eventRing.count < eventRingCapacity {
            eventRing.append(line)
        } else {
            eventRing[eventRingHead] = line
            eventRingHead = (eventRingHead &+ 1) % eventRingCapacity
        }
    }

    /// Chronologically-ordered copy of the ring (oldest first). Used by
    /// DebugLog.snapshot to tail the recent activity into the report.
    func eventLines() -> [String] {
        guard !eventRing.isEmpty else { return [] }
        if eventRing.count < eventRingCapacity {
            return eventRing
        }
        let tail = Array(eventRing[eventRingHead...])
        let head = Array(eventRing[..<eventRingHead])
        return tail + head
    }

    // MARK: - Recording (cheap, called from hot paths)

    func recordCallback(machTicks: UInt64, type: CGEventType) {
        eventBucket &+= 1
        if Self.isMouseType(type) { mouseEventBucket &+= 1 }
        let ns = Self.ticksToNs(machTicks)

        // Unconditional: see the header note on verbosePerfEnabled.
        latency.record(ns)

        // Gestures, NX_SYSDEFINED and tap-disabled events feed only the
        // combined track — their latency characteristics differ enough that
        // mixing them into the mouse/key buckets would muddy the split.
        if Self.isKeyType(type) {
            keyLatency.record(ns)
        } else if Self.isMouseType(type) {
            mouseLatency.record(ns)
        }
    }

    private static func isKeyType(_ type: CGEventType) -> Bool {
        type == .keyDown || type == .keyUp || type == .flagsChanged
    }

    private static func isMouseType(_ type: CGEventType) -> Bool {
        switch type {
        case .mouseMoved, .leftMouseDown, .leftMouseDragged,
             .rightMouseDown, .rightMouseDragged,
             .otherMouseDown, .otherMouseDragged, .scrollWheel:
            return true
        default:
            return false
        }
    }

    func recordWipe()              { wipeBucket &+= 1; wipesTotal &+= 1 }
    func recordMainHop()           { mainHopBucket &+= 1 }
    func recordNSEventAlloc()      { nsEventAllocations &+= 1 }
    func recordJSONEncode()        { jsonEncodeCount &+= 1 }
    func recordJSONDecode()        { jsonDecodeCount &+= 1 }
    func recordUserDefaultsWrite() { userDefaultsWrites &+= 1 }
    func recordTapTimeout()        { tapTimeoutCount &+= 1 }

    // MARK: - Mach timing helpers

    /// Snapshot the high-resolution monotonic clock; subtract two snapshots to
    /// get a tick delta, then pass to `recordCallback(machTicks:)`.
    static func now() -> UInt64 { mach_absolute_time() }

    private static func ticksToNs(_ ticks: UInt64) -> UInt64 {
        let tb = machTimebase
        return ticks &* UInt64(tb.numer) / UInt64(tb.denom)
    }

    // MARK: - 1 Hz tick: snapshot rates + memory + p99

    private func startRateTimer() {
        // Never leak a previously-scheduled timer: a second sessionStart()
        // without an intervening sessionStop() (e.g. the perf-test restart)
        // would otherwise orphan the old timer on the main runloop, where it
        // keeps firing and double-resets the rate buckets.
        rateTimer?.invalidate()
        let timer = Timer(timeInterval: 1, repeats: true) { _ in
            Task { @MainActor in PerfMetrics.shared.tickRates() }
        }
        RunLoop.main.add(timer, forMode: .common)
        rateTimer = timer
    }

    private func stopRateTimer() {
        rateTimer?.invalidate()
        rateTimer = nil
    }

    private func tickRates() {
        eventTapEventsPerSec = eventBucket
        mouseEventsPerSec = mouseEventBucket
        wipeCallsPerSec = wipeBucket
        mainHopsPerSec = mainHopBucket
        eventBucket = 0
        mouseEventBucket = 0
        wipeBucket = 0
        mainHopBucket = 0
        memoryNowMB = Self.currentResidentMB()
        // 99th percentile from each rolling window. Sorting 1024 UInt64s is
        // ~10 µs — fine at 1 Hz, even when we now do it three times.
        latency.refreshP99()
        keyLatency.refreshP99()
        mouseLatency.refreshP99()
        // Single publish per second — drives all view refreshes that observe
        // PerfMetrics. recordCallback / recordEvent / recordWipe never
        // publish from the hot path themselves.
        tickSeq &+= 1
    }

    /// Nearest-rank percentile over an already-sorted ascending array.
    /// Undersample guard: a fraction `frac` needs at least `1/(1-frac)`
    /// samples before the nearest-rank index can land below the maximum
    /// (n=2 → p99 index 1 == max; n=50 → p999 index 49 == max). Below that
    /// threshold the percentile is indistinguishable from `max`, so we
    /// return `max` deliberately rather than passing it off as a meaningful
    /// p99/p999. The large-n path (count ≥ threshold) is the plain
    /// nearest-rank index, unchanged.
    fileprivate static func percentile(of sorted: [UInt64], frac: Double) -> UInt64 {
        guard let last = sorted.last else { return 0 }
        let threshold = Int((1.0 / (1.0 - frac)).rounded(.up))
        guard sorted.count >= threshold else { return last }
        let idx = Swift.max(0, Swift.min(sorted.count - 1, Int(Double(sorted.count) * frac)))
        return sorted[idx]
    }

    // MARK: - Memory

    private static func currentResidentMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size)
        let kerr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        guard kerr == KERN_SUCCESS else { return 0 }
        return Double(info.resident_size) / 1024 / 1024
    }

    // MARK: - Snapshot lines (consumed by DebugLog.snapshot)

    func snapshotLines() -> [String] {
        return [
            "------ Performance ------",
            "callback latency:  \(latencyLine(latency))",
            // Per-type split — useful when the combined number looks healthy
            // but one event class is bottlenecking. Mouse spike during a
            // keyDown burst is the proxy metric for MainActor saturation.
            "  key latency:     \(latencyLine(keyLatency))",
            "  mouse latency:   \(latencyLine(mouseLatency))",
            "rates (last 1s):   events=\(eventTapEventsPerSec)/s  mouse=\(mouseEventsPerSec)/s  wipes=\(wipeCallsPerSec)/s  mainHops=\(mainHopsPerSec)/s",
            "allocations:       NSEvent=\(nsEventAllocations)  JSONenc=\(jsonEncodeCount)  JSONdec=\(jsonDecodeCount)  UDwrites=\(userDefaultsWrites)",
            // tapTimeouts is the smoking-gun for the cursor-flicker / typing-lag
            // symptom: every increment is one moment where macOS disabled our
            // event tap because the callback blew its time budget. Non-zero
            // here under typical use confirms the diagnosis.
            "tap-health:        tapTimeouts=\(tapTimeoutCount)  wipesTotal=\(wipesTotal)",
            "memory:            start=\(fmt(memoryStartMB))MB  now=\(fmt(memoryNowMB))MB  Δ=\(fmtSigned(memoryDeltaMB))MB",
        ]
    }

    private func latencyLine(_ t: LatencyTrack) -> String {
        "avg=\(fmt(Double(t.avgNs) / 1000))µs  max=\(fmt(Double(t.maxNs) / 1000))µs  p99=\(fmt(Double(t.p99Ns) / 1000))µs  · \(t.samples) samples"
    }

    private func fmt(_ d: Double) -> String { String(format: "%.1f", d) }
    private func fmtSigned(_ d: Double) -> String { String(format: "%+.1f", d) }

    // MARK: - Perf-test snapshot

    #if DEBUG
    /// Structured snapshot for the perf-test harness: a JSON-ready payload
    /// with percentiles + a coarse histogram from the rolling latency rings.
    /// `recentEvents` is empty unless verbosePerfEnabled was on for the run.
    struct PerfTestSnapshot: Encodable {
        let suite: String
        let mode: String
        let timestamp: String
        let durationMs: Int
        let config: Config
        let latencyUs: LatencyStats          // combined (all event types)
        let keyLatencyUs: LatencyStats       // keyDown/Up + flagsChanged
        let mouseLatencyUs: LatencyStats     // mouseMoved/dragged/down + scroll
        let counters: Counters
        let memory: Memory
        let histogramUs: [HistogramBin]
        let recentEvents: [String]

        struct Config: Encodable {
            let cellsPerAxis: Int
            let screenCount: Int
            let wipeMode: String
            let totalEventsRequested: Int
        }
        struct LatencyStats: Encodable {
            let avg: Int, p50: Int, p95: Int, p99: Int, p999: Int, max: Int, samples: Int
        }
        struct Counters: Encodable {
            let eventsTotal: Int
            let mouseEventsTotal: Int
            let wipesTotal: Int
            let tapTimeouts: Int
            let nsEventAllocs: Int
            let userDefaultsWrites: Int
            let jsonEncodes: Int
            let jsonDecodes: Int
        }
        struct Memory: Encodable {
            let startMB: Double
            let endMB: Double
            let deltaMB: Double
        }
        struct HistogramBin: Encodable {
            let upperBoundUs: Int  // -1 = "no upper bound" for the last bin
            let count: Int
        }
    }

    func perfTestSnapshot(suite: String,
                          mode: String,
                          durationMs: Int,
                          totalEventsRequested: Int,
                          cellsPerAxis: Int,
                          screenCount: Int,
                          wipeMode: String) -> PerfTestSnapshot {
        // Sorted once: the histogram and the combined stats both read it.
        let sorted = latency.ring.sorted()
        // Bin edges in µs — chosen to expose the regime transitions:
        // sub-100µs = healthy, 100-500µs = busy, 500-1000µs = strained,
        // 1-5ms = budget risk, 5-50ms = the tap WILL get disabled.
        let bins: [Int] = [100, 500, 1_000, 5_000, 50_000]
        var hist: [PerfTestSnapshot.HistogramBin] = []
        var idx = 0
        for upper in bins {
            var count = 0
            while idx < sorted.count && Int(sorted[idx] / 1000) < upper {
                count += 1
                idx += 1
            }
            hist.append(.init(upperBoundUs: upper, count: count))
        }
        hist.append(.init(upperBoundUs: -1, count: sorted.count - idx))

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]

        return PerfTestSnapshot(
            suite: suite,
            mode: mode,
            timestamp: iso.string(from: Date()),
            durationMs: durationMs,
            config: .init(
                cellsPerAxis: cellsPerAxis,
                screenCount: screenCount,
                wipeMode: wipeMode,
                totalEventsRequested: totalEventsRequested
            ),
            latencyUs: Self.latencyStats(latency, sorted: sorted),
            keyLatencyUs: Self.latencyStats(keyLatency, sorted: keyLatency.ring.sorted()),
            mouseLatencyUs: Self.latencyStats(mouseLatency, sorted: mouseLatency.ring.sorted()),
            counters: .init(
                eventsTotal: latency.samples,
                mouseEventsTotal: mouseLatency.samples,
                wipesTotal: wipesTotal,
                tapTimeouts: tapTimeoutCount,
                nsEventAllocs: nsEventAllocations,
                userDefaultsWrites: userDefaultsWrites,
                jsonEncodes: jsonEncodeCount,
                jsonDecodes: jsonDecodeCount
            ),
            memory: .init(
                startMB: memoryStartMB,
                endMB: memoryNowMB,
                deltaMB: memoryDeltaMB
            ),
            histogramUs: hist,
            recentEvents: eventLines()
        )
    }

    /// `sorted` is `track.ring` sorted ascending. Percentiles go through
    /// `percentile(of:frac:)`, which carries the undersample guard: for small
    /// n a requested p99/p999 returns `max` deliberately instead of
    /// masquerading as a percentile.
    private static func latencyStats(_ track: LatencyTrack,
                                     sorted: [UInt64]) -> PerfTestSnapshot.LatencyStats {
        let percentileUs = { (frac: Double) -> Int in
            Int(Self.percentile(of: sorted, frac: frac) / 1000)
        }
        return .init(
            avg: Int(track.avgNs / 1000),
            p50: percentileUs(0.50),
            p95: percentileUs(0.95),
            p99: percentileUs(0.99),
            p999: percentileUs(0.999),
            max: Int(track.maxNs / 1000),
            samples: track.samples
        )
    }
    #endif
}

/// Max, average and p99 over one class of tap callbacks, in ns. The ring holds
/// the newest `capacity` samples for the percentiles; max, average and the
/// sample count cover the whole session.
struct LatencyTrack {
    private static let capacity = 1024

    private(set) var maxNs: UInt64 = 0
    private(set) var p99Ns: UInt64 = 0
    private(set) var samples = 0
    private(set) var ring: [UInt64] = []
    private var head = 0
    /// Cumulative sum, so the average needs no per-event division on the tap
    /// callback. Not a streaming average: UInt64 differences below the running
    /// mean would wrap. The sum itself overflows only after days of latency.
    private var totalNs: UInt64 = 0

    var avgNs: UInt64 { samples > 0 ? totalNs / UInt64(samples) : 0 }

    mutating func record(_ ns: UInt64) {
        samples &+= 1
        if ns > maxNs { maxNs = ns }
        totalNs &+= ns
        if ring.count < Self.capacity {
            ring.append(ns)
        } else {
            ring[head] = ns
            head = (head &+ 1) % Self.capacity
        }
    }

    /// Sorting 1024 UInt64s is ~10 µs — fine at 1 Hz, not per event.
    mutating func refreshP99() {
        p99Ns = PerfMetrics.percentile(of: ring.sorted(), frac: 0.99)
    }

    mutating func reset() {
        maxNs = 0
        p99Ns = 0
        samples = 0
        totalNs = 0
        ring.removeAll(keepingCapacity: true)
        head = 0
    }
}
