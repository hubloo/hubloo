import Foundation
import Testing

@testable import Notifications

@Suite struct SessionLinkTests {
    let known: Set<String> = ["ses_01jd8x9k2m", "a", String(repeating: "x", count: 64)]

    func sessionID(_ link: String) -> String? {
        guard let url = URL(string: link) else { return nil }
        return SessionLink.sessionID(from: url) { known.contains($0) }
    }

    @Test func readsTheSessionOfALink() {
        #expect(sessionID("hubloo://session/ses_01jd8x9k2m") == "ses_01jd8x9k2m")
        #expect(sessionID("hubloo://session/a") == "a")
        #expect(sessionID("hubloo://session/" + String(repeating: "x", count: 64)) != nil)
    }

    @Test(arguments: [
        "hubloo://session/ses_unknown",
        "hubloo://session/" + String(repeating: "x", count: 65),
        "hubloo://session/",
        "hubloo://session",
        "hubloo://session//ses_01jd8x9k2m",
        "hubloo://session/ses_01jd8x9k2m/",
        "hubloo://session/ses_01jd8x9k2m/more",
        "hubloo://session/ses_01jd8x9k2m?x=1",
        "hubloo://session/ses_01jd8x9k2m#top",
        "hubloo://session/ses%2E01",
        "hubloo://session/..",
        "hubloo://session/ses.01",
        "hubloo://user@session/ses_01jd8x9k2m",
        "hubloo://session:80/ses_01jd8x9k2m",
        "hubloo://sessions/ses_01jd8x9k2m",
        "hubloo:///session/ses_01jd8x9k2m",
        "https://session/ses_01jd8x9k2m",
        "file:///session/ses_01jd8x9k2m",
    ])
    func ignoresAnyOtherLink(link: String) {
        #expect(sessionID(link) == nil)
    }

    @Test func writesTheLinkOfASession() {
        #expect(SessionLink.url(for: "ses_01jd8x9k2m")?.absoluteString == "hubloo://session/ses_01jd8x9k2m")
        #expect(SessionLink.url(for: nil)?.absoluteString == "hubloo://session")
        #expect(SessionLink.url(for: "../etc")?.absoluteString == "hubloo://session")
        #expect(SessionLink.url(for: "ses_01jd8x9k2m").flatMap { sessionID($0.absoluteString) } == "ses_01jd8x9k2m")
    }
}
