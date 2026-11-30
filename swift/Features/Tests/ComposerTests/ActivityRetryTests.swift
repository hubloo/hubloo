import Kit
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
        #expect(reading?.detail == .text("API injoignable · nouvelle tentative 3/10"))

        activity.retry.kind = .unspecified
        activity.retry.maxRetries = 0
        #expect(ActivityReading(activity)?.detail == .text("nouvelle tentative 3"))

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
        #expect(details.allSatisfy { $0.hasSuffix("nouvelle tentative 1/10") })
    }
}
