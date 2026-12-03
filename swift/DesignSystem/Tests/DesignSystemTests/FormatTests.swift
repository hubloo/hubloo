import Foundation
import Testing

@testable import DesignSystem

@Suite struct FormatTests {
    private let english = Locale(identifier: "en")
    private let french = Locale(identifier: "fr")
    /// The narrow no-break space French puts between groups of digits and around a slash.
    private let narrow = "\u{202F}"
    /// The no-break space French puts before "%".
    private let noBreak = "\u{A0}"

    static let percents: [(Double, String)] = [
        (0.42, "42"), (0, "0"), (1, "100"), (1.7, "100"), (-0.2, "0"), (0.004, "0"), (0.996, "100"), (0.425, "43"),
    ]

    @Test(arguments: percents)
    func percentRoundsAndClamps(fraction: Double, expected: String) {
        #expect(Format.percent(fraction, locale: english) == "\(expected)%")
        #expect(Format.percent(fraction, locale: french) == "\(expected)\(noBreak)%")
    }

    @Test func percentIgnoresNotANumber() {
        #expect(Format.percent(.nan, locale: english) == "0%")
    }

    @Test func countGroupsDigitsAsTheLocaleDoes() {
        #expect(Format.count(7, locale: english) == "7")
        #expect(Format.count(999, locale: english) == "999")
        #expect(Format.count(1240, locale: english) == "1,240")
        #expect(Format.count(1_234_567, locale: english) == "1,234,567")
        #expect(Format.count(-1240, locale: english) == "-1,240")
        #expect(Format.count(1240, locale: french) == "1\(narrow)240")
    }

    @Test func progressWritesTheDoneAndTheTotal() {
        #expect(Format.progress(done: 12, total: 1240, locale: english) == "12 / 1,240")
        #expect(Format.progress(done: 12, total: 1240, locale: french) == "12\(narrow)/\(narrow)1\(narrow)240")
    }

    @Test func linesAgreeInNumber() {
        #expect(Format.lines(1, locale: english) == "1 line")
        #expect(Format.lines(240, locale: english) == "240 lines")
        #expect(Format.lines(1240, locale: english) == "1,240 lines")
        #expect(Format.lines(0, locale: english) == "0 lines")
        #expect(Format.lines(1, locale: french) == "1 ligne")
        #expect(Format.lines(0, locale: french) == "0 ligne")
        #expect(Format.lines(240, locale: french) == "240 lignes")
        #expect(Format.lines(1240, locale: french) == "1\(narrow)240 lignes")
    }

    @Test func aLanguageTheAppLacksReadsEnglish() {
        let german = Locale(identifier: "de")
        #expect(Format.lines(2, locale: german).hasSuffix(" lines"))
        #expect(Format.age(of: .now.addingTimeInterval(-3 * 86400), locale: german) == "3d")
    }

    static let durations: [(TimeInterval, String)] = [
        (0, "0 s"), (48.9, "48 s"), (60, "1 min"), (72, "1 min 12 s"), (103, "1 min 43 s"), (65, "1 min 05 s"),
        (599, "9 min 59 s"), (600, "10 min"), (725, "12 min"), (3600, "1 h"), (7500, "2 h 05"), (-5, "0 s"),
    ]

    @Test(arguments: durations)
    func durationDropsSecondsPastTenMinutes(seconds: TimeInterval, expected: String) {
        #expect(Format.duration(seconds, locale: english) == expected)
        #expect(Format.duration(seconds, locale: french) == expected)
    }

    @Test func aDurationOrAnAgeOutOfRangeReadsWithoutTrapping() {
        for interval in [TimeInterval.greatestFiniteMagnitude, -.greatestFiniteMagnitude, .infinity, .nan, 1e19] {
            _ = Format.duration(interval, locale: english)
            _ = Format.minutes(interval, locale: english)
        }
        #expect(Format.duration(.nan, locale: english) == "0 s")
        #expect(Format.minutes(-.infinity, locale: english) == "< 1 min")
        let now = Date(timeIntervalSinceReferenceDate: 1_000_000)
        #expect(Format.age(of: Date(timeIntervalSinceReferenceDate: 1e300), now: now, locale: english) == "1m")
        _ = Format.age(of: Date(timeIntervalSinceReferenceDate: -1e300), now: now, locale: english)
    }

    static let ages: [(TimeInterval, Written)] = [
        (10, Written("1m", "1m")), (120, Written("2m", "2m")), (3599, Written("59m", "59m")),
        (3600, Written("1h", "1h")), (4 * 3600, Written("4h", "4h")),
        (3 * 86400, Written("3d", "3j")), (15 * 86400, Written("2w", "2 sem.")),
    ]

    @Test(arguments: ages)
    func ageIsCompact(secondsAgo: TimeInterval, expected: Written) {
        let now = Date(timeIntervalSinceReferenceDate: 1_000_000)
        let date = now.addingTimeInterval(-secondsAgo)
        #expect(Format.age(of: date, now: now, locale: english) == expected.english)
        #expect(Format.age(of: date, now: now, locale: french) == expected.french)
    }

    static let minuteDurations: [(TimeInterval, Written)] = [
        (59.9, Written("< 1 min", "<\u{202F}1 min")), (64, Written("1 min", "1 min")), (119, Written("1 min", "1 min")),
        (725, Written("12 min", "12 min")), (3599, Written("59 min", "59 min")), (3600, Written("1 h", "1 h")),
        (7500, Written("2 h 05", "2 h 05")),
        (86399, Written("23 h 59", "23 h 59")), (86400, Written("1 d", "1 j")),
        (3 * 86400 + 4 * 3600 + 59, Written("3 d 4 h", "3 j 4 h")),
        (-5, Written("< 1 min", "<\u{202F}1 min")), (.infinity, Written("< 1 min", "<\u{202F}1 min")),
    ]

    @Test(arguments: minuteDurations)
    func minutesNeverShowSeconds(seconds: TimeInterval, expected: Written) {
        #expect(Format.minutes(seconds, locale: english) == expected.english)
        #expect(Format.minutes(seconds, locale: french) == expected.french)
    }

    @Test func tokensAreShortenedPastAThousand() {
        #expect(Format.tokens(1, locale: english) == "1 token")
        #expect(Format.tokens(684, locale: english) == "684 tokens")
        #expect(Format.tokens(4210, locale: english) == "4.2k tokens")
        #expect(Format.tokens(4000, locale: english) == "4k tokens")
        #expect(Format.tokens(9999, locale: english) == "9.9k tokens")
        #expect(Format.tokens(41_000, locale: english) == "41k tokens")
        #expect(Format.tokens(1_250_000, locale: english) == "1.2M tokens")
        #expect(Format.tokens(684, locale: french) == "684 tokens")
        #expect(Format.tokens(4210, locale: french) == "4,2\(narrow)k tokens")
        #expect(Format.tokens(1_250_000, locale: french) == "1,2\(narrow)M tokens")
    }

    @Test func diffCountsCarryTheirSign() {
        #expect(Format.added(48, locale: english) == "+48")
        #expect(Format.removed(24, locale: english) == "\u{2212}24")
        #expect(Format.added(1240, locale: english) == "+1,240")
        #expect(Format.added(1240, locale: french) == "+1\(narrow)240")
    }
}

/// Written is a value as English and as French write it.
struct Written: Sendable {
    let english: String
    let french: String

    init(_ english: String, _ french: String) {
        self.english = english
        self.french = french
    }
}
