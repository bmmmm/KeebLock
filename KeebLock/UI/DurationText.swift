import Foundation

/// Display strings for a duration in whole seconds.
enum DurationText {
    /// "40s", "3m 5s"
    static func compact(_ seconds: Int) -> String {
        let m = seconds / 60
        let s = seconds % 60
        if m == 0 { return "\(s)s" }
        return "\(m)m \(s)s"
    }

    /// "40s", "3 min", "3 min 5s", "1 h 4 min"
    static func spelled(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds)s" }
        let m = seconds / 60
        let r = seconds % 60
        if m < 60 { return r == 0 ? "\(m) min" : "\(m) min \(r)s" }
        let h = m / 60
        let rm = m % 60
        return rm == 0 ? "\(h) h" : "\(h) h \(rm) min"
    }

    /// Countdown style: "3:05"
    static func clock(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}
