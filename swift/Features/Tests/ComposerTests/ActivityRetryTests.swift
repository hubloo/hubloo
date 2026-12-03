import Foundation
import Kit
import SwiftProtobuf
import Testing

@testable import Composer

@Suite struct ActivityRetryTests {
    @Test func aRetryOfTheAPIStallsTheLineWithItsCauseAndAttempt() {
        var activity = Hubloo_V1_Activity()
        activity.phase = .sending
        activity.inputTokens = 41
        activity.retry.attempt = 3
        activity.retry.maxRetries = 10
        activity.retry.kind = .network
        let reading = ActivityReading(activity)
        #expect(reading?.isStalled == true)
        #expect(reading?.phase == .waiting)
        #expect(reading?.detail == .text("API unreachable · retry 3/10"))

        activity.retry.kind = .unspecified
        activity.retry.maxRetries = 0
        #expect(ActivityReading(activity)?.detail == .text("retry 3"))

        activity.clearRetry()
        #expect(ActivityReading(activity)?.isStalled == false)
        #expect(ActivityReading(activity)?.detail == .sent(41))

        activity.retry.attempt = 1
        activity.phase = .idle
        #expect(ActivityReading(activity) == nil)
    }

    @Test func everyCauseOfARetryReadsApart() {
        let kinds = Hubloo_V1_ApiErrorKind.allCases.filter { $0 != .unspecified }
        let details = kinds.map { kind in
            var retry = Hubloo_V1_ApiRetry()
            retry.attempt = 1
            retry.maxRetries = 10
            retry.kind = kind
            return ActivityReading.retryDetail(retry)
        }
        #expect(Set(details).count == kinds.count)
        #expect(details.allSatisfy { $0.hasSuffix("retry 1/10") })
    }

    /// An activity whose call to the API waits to be tried again at retryTime, in a turn started
    /// at since.
    private func retrying(since: Date, at retryTime: Date?) -> Hubloo_V1_Activity {
        var activity = Hubloo_V1_Activity()
        activity.phase = .sending
        activity.since = Google_Protobuf_Timestamp(date: since)
        activity.retry.attempt = 3
        activity.retry.maxRetries = 10
        activity.retry.kind = .network
        if let retryTime { activity.retry.retryTime = Google_Protobuf_Timestamp(date: retryTime) }
        return activity
    }

    @Test func aRetryCountsDownTheSecondsLeftBeforeIt() throws {
        let since = Date(timeIntervalSinceReferenceDate: 1_000)
        let retryTime = since.addingTimeInterval(10)
        let reading = try #require(ActivityReading(retrying(since: since, at: retryTime)))

        #expect(reading.detail(at: retryTime.addingTimeInterval(-8)) == .text("API unreachable · retry 3/10 in 8 s"))
        #expect(
            reading.detail(at: retryTime.addingTimeInterval(-7.4)) == .text("API unreachable · retry 3/10 in 8 s"),
            "a second begun counts whole")
        #expect(reading.detail(at: retryTime.addingTimeInterval(-1)) == .text("API unreachable · retry 3/10 in 1 s"))
        #expect(reading.detail(at: retryTime) == .text("API unreachable · retry 3/10"), "the retry is under way")
        #expect(reading.detail(at: retryTime.addingTimeInterval(5)) == .text("API unreachable · retry 3/10"))
        #expect(reading.detail == .text("API unreachable · retry 3/10"))
    }

    @Test func aRetryWithoutItsTimeShowsNoCountdown() throws {
        let since = Date(timeIntervalSinceReferenceDate: 1_000)
        let reading = try #require(ActivityReading(retrying(since: since, at: nil)))

        #expect(reading.detail(at: since) == .text("API unreachable · retry 3/10"))
        #expect(reading.tick == since)
    }

    @Test func theLineTicksOnTheWholeSecondsBeforeTheRetry() throws {
        let since = Date(timeIntervalSinceReferenceDate: 1_000)
        let retryTime = since.addingTimeInterval(10.4)
        let reading = try #require(ActivityReading(retrying(since: since, at: retryTime)))

        #expect(abs(reading.tick.timeIntervalSince(retryTime.addingTimeInterval(-11))) < 1e-6)
        #expect(reading.tick <= since, "the line has ticked since the turn started")
        for second in 1...11 {
            let date = reading.tick.addingTimeInterval(TimeInterval(11 - second))
            #expect(reading.detail(at: date) == .text("API unreachable · retry 3/10 in \(second) s"))
        }
    }

    @Test func theLineTicksFromTheStartOfTheTurnWithoutARetry() throws {
        let since = Date(timeIntervalSinceReferenceDate: 1_000)
        var activity = retrying(since: since, at: since.addingTimeInterval(4))
        activity.clearRetry()
        let reading = try #require(ActivityReading(activity))

        #expect(reading.tick == since)
        #expect(reading.detail(at: since.addingTimeInterval(1)) == nil)
    }

    @Test func aRetryTimeOrAWaitOutOfRangeIsLeftOut() throws {
        let since = Date(timeIntervalSinceReferenceDate: 1_000)
        var activity = retrying(since: since, at: nil)
        activity.retry.retryTime = Google_Protobuf_Timestamp(seconds: Int64.max / 2)
        let reading = try #require(ActivityReading(activity))
        #expect(reading.detail(at: since) == .text("API unreachable · retry 3/10"))
        #expect(reading.tick <= since && reading.tick >= since.addingTimeInterval(-1))

        var retry = Hubloo_V1_ApiRetry()
        retry.attempt = 1
        retry.kind = .network
        retry.noResponseAfter = Google_Protobuf_Duration(seconds: Int64.max / 2)
        #expect(ActivityReading.retryDetail(retry, in: Int.max).hasPrefix("API unreachable · retry 1 in"))
    }

    @Test func aRetryNamesTheStatusTheAPIAnswered() {
        var retry = Hubloo_V1_ApiRetry()
        retry.attempt = 2
        retry.maxRetries = 10
        retry.kind = .overloaded
        retry.httpStatus = 529
        #expect(ActivityReading.retryDetail(retry) == "API overloaded · HTTP 529 · retry 2/10")

        retry.kind = .unspecified
        retry.httpStatus = 418
        #expect(ActivityReading.retryDetail(retry, in: 5) == "HTTP 418 · retry 2/10 in 5 s")
    }

    @Test func aRetryOfASilentAPISaysHowLongTheCallWaited() {
        var retry = Hubloo_V1_ApiRetry()
        retry.attempt = 1
        retry.maxRetries = 1
        retry.kind = .network
        retry.noResponseAfter = Google_Protobuf_Duration(seconds: 30)
        #expect(ActivityReading.retryDetail(retry) == "no answer from the API after 30 s · retry 1/1")
    }
}
