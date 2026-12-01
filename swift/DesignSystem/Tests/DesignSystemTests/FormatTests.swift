import Foundation
import Testing

@testable import DesignSystem

@Suite struct FormatTests {
    private let space = "\u{202F}"

    static let percents: [(Double, String)] = [
        (0.42, "42"), (0, "0"), (1, "100"), (1.7, "100"), (-0.2, "0"), (0.004, "0"), (0.996, "100"),
    ]

    @Test(arguments: percents)
    func percentRoundsAndClamps(fraction: Double, expected: String) {
        #expect(Format.percent(fraction) == "\(expected)\(space)%")
    }

    @Test func percentIgnoresNotANumber() {
        #expect(Format.percent(.nan) == "0\(space)%")
    }

    @Test func countGroupsDigitsByThree() {
        #expect(Format.count(7) == "7")
        #expect(Format.count(999) == "999")
        #expect(Format.count(1240) == "1\(space)240")
        #expect(Format.count(1_234_567) == "1\(space)234\(space)567")
        #expect(Format.count(-1240) == "-1\(space)240")
    }

    @Test func progressWritesTheDoneAndTheTotal() {
        #expect(Format.progress(done: 12, total: 1240) == "12\(space)/\(space)1\(space)240")
    }

    @Test func linesAgreeInNumber() {
        #expect(Format.lines(1) == "1 ligne")
        #expect(Format.lines(240) == "240 lignes")
        #expect(Format.lines(1240) == "1\(space)240 lignes")
    }

    static let durations: [(TimeInterval, String)] = [
        (0, "0 s"), (48.9, "48 s"), (60, "1 min"), (72, "1 min 12 s"), (103, "1 min 43 s"), (65, "1 min 05 s"),
        (599, "9 min 59 s"), (600, "10 min"), (725, "12 min"), (3600, "1 h"), (7500, "2 h 05"), (-5, "0 s"),
    ]

    static let ages: [(TimeInterval, String)] = [
        (10, "1m"), (120, "2m"), (3599, "59m"), (3600, "1h"), (4 * 3600, "4h"), (3 * 86400, "3j"),
        (15 * 86400, "2 sem."),
    ]

    @Test(arguments: durations)
    func durationDropsSecondsPastTenMinutes(seconds: TimeInterval, expected: String) {
        #expect(Format.duration(seconds) == expected)
    }

    @Test(arguments: ages)
    func ageIsCompact(secondsAgo: TimeInterval, expected: String) {
        let now = Date(timeIntervalSinceReferenceDate: 1_000_000)
        #expect(Format.age(of: now.addingTimeInterval(-secondsAgo), now: now) == expected)
    }

    static let minuteDurations: [(TimeInterval, String)] = [
        (59.9, "<\u{202F}1 min"), (64, "1 min"), (119, "1 min"), (725, "12 min"), (3599, "59 min"), (3600, "1 h"),
        (7500, "2 h 05"), (86399, "23 h 59"), (86400, "1 j"), (3 * 86400 + 4 * 3600 + 59, "3 j 4 h"),
        (-5, "<\u{202F}1 min"),
        (.infinity, "<\u{202F}1 min"),
    ]

    @Test(arguments: minuteDurations)
    func minutesNeverShowSeconds(seconds: TimeInterval, expected: String) {
        #expect(Format.minutes(seconds) == expected)
    }

    @Test func tokensAreShortenedPastAThousand() {
        #expect(Format.tokens(684) == "684 tokens")
        #expect(Format.tokens(4210) == "4,2\(space)k tokens")
        #expect(Format.tokens(4000) == "4\(space)k tokens")
        #expect(Format.tokens(41_000) == "41\(space)k tokens")
        #expect(Format.tokens(1_250_000) == "1,2\(space)M tokens")
    }

    @Test func diffCountsCarryTheirSign() {
        #expect(Format.added(48) == "+48")
        #expect(Format.removed(24) == "\u{2212}24")
        #expect(Format.added(1240) == "+1\(space)240")
    }
}
