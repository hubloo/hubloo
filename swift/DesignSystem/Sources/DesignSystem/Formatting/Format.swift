import Foundation

/// The formatting of the numbers, durations and ages the components show, so every screen writes
/// "42%", "1 min 43 s" or "1,240 lines" the same way, in the language and with the digits of the
/// reader. Each function takes the locale, the current one by default, so a view passes the locale
/// of its environment and a test asks for each language.
public enum Format {
    /// The minus sign of the removed lines of a diff, wider than a hyphen.
    static let minus = "\u{2212}"

    /// A fraction between 0 and 1 as a rounded percentage: "42%", "42 %" in French.
    public static func percent(_ fraction: Double, locale: Locale = .current) -> String {
        clampedFraction(fraction).formatted(
            .percent.precision(.fractionLength(0)).rounded(rule: .toNearestOrAwayFromZero).locale(locale))
    }

    /// A count with its digits grouped as the locale groups them: "1,240", "1 240" in French.
    public static func count(_ value: Int, locale: Locale = .current) -> String {
        value.formatted(.number.locale(locale))
    }

    /// How far a job went through its items: "12 / 1,240".
    public static func progress(done: Int, total: Int, locale: Locale = .current) -> String {
        localized(LocalizedStringResource("\(done) / \(total)", locale: locale, bundle: #bundle))
    }

    /// A number of lines: "1 line", "240 lines".
    public static func lines(_ count: Int, locale: Locale = .current) -> String {
        localized(LocalizedStringResource("\(count) lines", locale: locale, bundle: #bundle))
    }

    /// The longest time the durations and ages count, some thirty thousand years: a date or a
    /// duration a service sends wrong reads as that, rather than trap as it turns into an Int.
    static let longestInterval: TimeInterval = 1e12

    /// The whole seconds of interval, from zero to longestInterval; zero when it is not a number.
    static func wholeSeconds(_ interval: TimeInterval) -> Int {
        guard interval.isFinite else { return 0 }
        return Int(min(max(interval, 0), longestInterval).rounded(.down))
    }

    /// A duration as the activity line writes it: "48 s", "1 min 43 s", "12 min", "2 h 05".
    /// Seconds are dropped past ten minutes, where they no longer tell anything.
    public static func duration(_ interval: TimeInterval, locale: Locale = .current) -> String {
        let seconds = wholeSeconds(interval)
        switch seconds {
        case ..<60:
            return localized(LocalizedStringResource("\(seconds) s", locale: locale, bundle: #bundle))
        case ..<600 where seconds % 60 != 0:
            let minutes = seconds / 60
            let rest = twoDigits(seconds % 60)
            return localized(LocalizedStringResource("\(minutes) min \(rest) s", locale: locale, bundle: #bundle))
        case ..<3600:
            return localized(LocalizedStringResource("\(seconds / 60) min", locale: locale, bundle: #bundle))
        default:
            return hours(seconds / 60, locale: locale)
        }
    }

    /// How long something has run, then the time it is allowed when it has a limit, as the clock
    /// beside a spinner writes it: "48 s", "1 min 05 s (2 min)".
    public static func running(_ elapsed: TimeInterval, limit: TimeInterval?, locale: Locale = .current) -> String {
        let time = duration(elapsed, locale: locale)
        guard let limit else { return time }
        let allowed = duration(limit, locale: locale)
        return localized(LocalizedStringResource("\(time) (\(allowed))", locale: locale, bundle: #bundle))
    }

    /// A long running time to the minute, as the inspector writes how long a session has run:
    /// "< 1 min", "12 min", "2 h 05", "3 d 4 h". It never shows seconds, so a view that redraws it
    /// once a minute never shows a stale value.
    public static func minutes(_ interval: TimeInterval, locale: Locale = .current) -> String {
        let minutes = wholeSeconds(interval) / 60
        switch minutes {
        case 0:
            return localized(LocalizedStringResource("< 1 min", locale: locale, bundle: #bundle))
        case ..<60:
            return localized(LocalizedStringResource("\(minutes) min", locale: locale, bundle: #bundle))
        case ..<(60 * 24):
            return hours(minutes, locale: locale)
        default:
            let days = minutes / (60 * 24)
            let hours = minutes / 60 % 24
            return hours == 0
                ? localized(LocalizedStringResource("\(days) d", locale: locale, bundle: #bundle))
                : localized(LocalizedStringResource("\(days) d \(hours) h", locale: locale, bundle: #bundle))
        }
    }

    /// The age of an activity in the compact form of the sidebar: "2m", "4h", "3d", "2w".
    public static func age(of date: Date, now: Date = .now, locale: Locale = .current) -> String {
        let minutes = max(1, wholeSeconds(now.timeIntervalSince(date)) / 60)
        switch minutes {
        case ..<60:
            return localized(LocalizedStringResource("\(minutes)m", locale: locale, bundle: #bundle))
        case ..<(60 * 24):
            return localized(LocalizedStringResource("\(minutes / 60)h", locale: locale, bundle: #bundle))
        case ..<(60 * 24 * 7):
            return localized(LocalizedStringResource("\(minutes / (60 * 24))d", locale: locale, bundle: #bundle))
        default:
            return localized(
                LocalizedStringResource("\(minutes / (60 * 24 * 7))w", locale: locale, bundle: #bundle))
        }
    }

    /// A number of tokens, shortened past a thousand: "684 tokens", "4.2k tokens", "41k tokens".
    public static func tokens(_ count: Int, locale: Locale = .current) -> String {
        guard count.magnitude >= 1000 else {
            return localized(LocalizedStringResource("\(count) tokens", locale: locale, bundle: #bundle))
        }
        let shortened = compact(count, locale: locale)
        return localized(LocalizedStringResource("\(shortened) tokens", locale: locale, bundle: #bundle))
    }

    /// The added lines of a change: "+48".
    public static func added(_ count: Int, locale: Locale = .current) -> String {
        "+\(Format.count(count, locale: locale))"
    }

    /// The removed lines of a change, with a real minus sign: "−24".
    public static func removed(_ count: Int, locale: Locale = .current) -> String {
        "\(minus)\(Format.count(count, locale: locale))"
    }

    /// A fraction brought between 0 and 1, a value that is not a number counting as 0.
    static func clampedFraction(_ fraction: Double) -> Double {
        fraction.isFinite ? min(max(fraction, 0), 1) : 0
    }

    /// A number shortened with "k" or "M", with one decimal under ten: "4.2k", "41k".
    static func compact(_ value: Int, locale: Locale) -> String {
        let magnitude = Double(value.magnitude)
        let sign = value < 0 ? "-" : ""
        if magnitude < 1_000_000 {
            let thousands = sign + oneDecimal(magnitude / 1000, locale: locale)
            return localized(LocalizedStringResource("\(thousands)k", locale: locale, bundle: #bundle))
        }
        let millions = sign + oneDecimal(magnitude / 1_000_000, locale: locale)
        return localized(LocalizedStringResource("\(millions)M", locale: locale, bundle: #bundle))
    }

    /// Hours and minutes from a number of minutes: "2 h", "2 h 05".
    private static func hours(_ minutes: Int, locale: Locale) -> String {
        let hours = minutes / 60
        guard minutes % 60 != 0 else {
            return localized(LocalizedStringResource("\(hours) h", locale: locale, bundle: #bundle))
        }
        let rest = twoDigits(minutes % 60)
        return localized(LocalizedStringResource("\(hours) h \(rest)", locale: locale, bundle: #bundle))
    }

    /// A value written with one decimal under ten, cut rather than rounded so "9.99k" never reads "10k".
    private static func oneDecimal(_ value: Double, locale: Locale) -> String {
        guard value < 10 else { return Int(value.rounded(.down)).formatted(.number.locale(locale)) }
        return value.formatted(.number.precision(.fractionLength(0...1)).rounded(rule: .down).locale(locale))
    }

    private static func twoDigits(_ value: Int) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }

    private static func localized(_ resource: LocalizedStringResource) -> String {
        String(localized: resource)
    }
}
