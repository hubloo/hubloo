import Foundation

/// The French formatting of the numbers, durations and ages the components show, so every screen
/// writes "42 %", "1 min 43" or "1 240 lignes" the same way.
public enum Format {
    /// The narrow no-break space French puts before "%" and between groups of digits.
    static let narrowSpace = "\u{202F}"
    /// The minus sign of the removed lines of a diff, wider than a hyphen.
    static let minus = "\u{2212}"

    /// A fraction between 0 and 1 as a rounded percentage: "42 %".
    public static func percent(_ fraction: Double) -> String {
        "\(Int((clampedFraction(fraction) * 100).rounded()))\(narrowSpace)%"
    }

    /// A count with its digits grouped by three: "1 240".
    public static func count(_ value: Int) -> String {
        let digits = String(value.magnitude)
        var groups: [Substring] = []
        var end = digits.endIndex
        while end > digits.startIndex {
            let start = digits.index(end, offsetBy: -3, limitedBy: digits.startIndex) ?? digits.startIndex
            groups.insert(digits[start..<end], at: 0)
            end = start
        }
        return (value < 0 ? "-" : "") + groups.joined(separator: narrowSpace)
    }

    /// How far a job went through its items: "12 / 1 240".
    public static func progress(done: Int, total: Int) -> String {
        "\(count(done))\(narrowSpace)/\(narrowSpace)\(count(total))"
    }

    /// A number of lines: "1 ligne", "240 lignes".
    public static func lines(_ count: Int) -> String {
        "\(Format.count(count)) \(count > 1 ? "lignes" : "ligne")"
    }

    /// A duration as the activity line and the inspector write it: "48 s", "1 min 43", "12 min",
    /// "2 h 05". Seconds are dropped past ten minutes, where they no longer tell anything.
    public static func duration(_ interval: TimeInterval) -> String {
        let seconds = interval.isFinite ? max(0, Int(interval.rounded(.down))) : 0
        switch seconds {
        case ..<60:
            return "\(seconds) s"
        case ..<600:
            let rest = seconds % 60
            return rest == 0 ? "\(seconds / 60) min" : "\(seconds / 60) min \(twoDigits(rest))"
        case ..<3600:
            return "\(seconds / 60) min"
        default:
            let minutes = seconds / 60 % 60
            return minutes == 0 ? "\(seconds / 3600) h" : "\(seconds / 3600) h \(twoDigits(minutes))"
        }
    }

    /// A long running time to the minute, as the inspector writes how long a session has run:
    /// "< 1 min", "12 min", "2 h 05", "3 j 4 h". It never shows seconds, so a view that redraws it
    /// once a minute never shows a stale value.
    public static func minutes(_ interval: TimeInterval) -> String {
        let minutes = interval.isFinite ? max(0, Int(interval.rounded(.down))) / 60 : 0
        switch minutes {
        case 0:
            return "<\(narrowSpace)1 min"
        case ..<60:
            return "\(minutes) min"
        case ..<(60 * 24):
            let rest = minutes % 60
            return rest == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(twoDigits(rest))"
        default:
            let hours = minutes / 60 % 24
            return hours == 0 ? "\(minutes / (60 * 24)) j" : "\(minutes / (60 * 24)) j \(hours) h"
        }
    }

    /// The age of an activity in the compact form of the sidebar: "2m", "4h", "3j", "2 sem.".
    public static func age(of date: Date, now: Date = .now) -> String {
        let minutes = max(1, Int(now.timeIntervalSince(date) / 60))
        switch minutes {
        case ..<60: return "\(minutes)m"
        case ..<(60 * 24): return "\(minutes / 60)h"
        case ..<(60 * 24 * 7): return "\(minutes / (60 * 24))j"
        default: return "\(minutes / (60 * 24 * 7)) sem."
        }
    }

    /// A number of tokens, shortened past a thousand: "684 tokens", "4,2 k tokens", "41 k tokens".
    public static func tokens(_ count: Int) -> String {
        "\(compact(count)) tokens"
    }

    /// The added lines of a change: "+48".
    public static func added(_ count: Int) -> String {
        "+\(Format.count(count))"
    }

    /// The removed lines of a change, with a real minus sign: "−24".
    public static func removed(_ count: Int) -> String {
        "\(minus)\(Format.count(count))"
    }

    /// A fraction brought between 0 and 1, a value that is not a number counting as 0.
    static func clampedFraction(_ fraction: Double) -> Double {
        fraction.isFinite ? min(max(fraction, 0), 1) : 0
    }

    /// A number shortened with "k" or "M", with one French decimal under ten: "4,2 k", "41 k".
    static func compact(_ value: Int) -> String {
        let magnitude = Double(value.magnitude)
        let sign = value < 0 ? "-" : ""
        switch magnitude {
        case ..<1000:
            return "\(value)"
        case ..<1_000_000:
            return sign + oneDecimal(magnitude / 1000) + "\(narrowSpace)k"
        default:
            return sign + oneDecimal(magnitude / 1_000_000) + "\(narrowSpace)M"
        }
    }

    private static func oneDecimal(_ value: Double) -> String {
        guard value < 10 else { return "\(Int(value.rounded(.down)))" }
        let tenths = Int((value * 10).rounded(.down))
        return tenths % 10 == 0 ? "\(tenths / 10)" : "\(tenths / 10),\(tenths % 10)"
    }

    private static func twoDigits(_ value: Int) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }
}
