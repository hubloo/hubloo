import Foundation
import Testing

@testable import Notifications

@Suite struct PendingSessionLinkTests {
    let start = ContinuousClock.now
    var link: PendingSessionLink { PendingSessionLink(sessionID: "ses_1", deadline: start + .seconds(10)) }

    @Test func opensTheSessionOnceTheStoreHoldsIt() {
        #expect(link.resolve(isKnown: true, isLoaded: false, now: start) == .open("ses_1"))
        #expect(link.resolve(isKnown: true, isLoaded: true, now: start + .seconds(11)) == .open("ses_1"))
    }

    @Test func waitsWhileTheSessionsLoad() {
        #expect(link.resolve(isKnown: false, isLoaded: false, now: start) == .wait)
        #expect(link.resolve(isKnown: false, isLoaded: false, now: start + .seconds(9)) == .wait)
    }

    @Test func asksOnceForASessionTheLoadedSessionsDoNotHold() {
        // An archived session, which the store reads on demand, is asked for before the link goes.
        var link = link
        #expect(link.resolve(isKnown: false, isLoaded: true, now: start) == .fetch("ses_1"))
        link.asked = true
        #expect(link.resolve(isKnown: true, isLoaded: true, now: start) == .open("ses_1"))
        #expect(link.resolve(isKnown: false, isLoaded: true, now: start) == .drop)
    }

    @Test func dropsALinkPastItsDeadline() {
        #expect(link.resolve(isKnown: false, isLoaded: false, now: start + .seconds(10)) == .drop)
    }

    @Test func readsTheSessionOfALinkTheAppDoesNotHoldYet() {
        #expect(sessionID("hubloo://session/ses_unknown") == "ses_unknown")
        #expect(sessionID("hubloo://session/../x") == nil)
        #expect(sessionID("https://session/ses_1") == nil)
    }

    func sessionID(_ link: String) -> String? {
        URL(string: link).flatMap { SessionLink.sessionID(from: $0) }
    }
}
