import Foundation

/// SessionLink is the link that opens the app on a session: hubloo://session/<id>. Any app or page
/// may open such a link, so the app reads one only when it names a session it holds.
public enum SessionLink {
    static let scheme = "hubloo"
    static let host = "session"

    /// The link that opens sessionID; without one, or with an identifier no link may carry, the link
    /// opens the app. nil only if the system cannot build it.
    public static func url(for sessionID: String?) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        if let sessionID, isValid(sessionID) { components.path = "/" + sessionID }
        return components.url
    }

    /// The session url opens: hubloo://session/ then exactly one identifier of 1 to 64 letters,
    /// digits, - or _, of a session isKnown knows. nil for any other link.
    public static func sessionID(from url: URL, isKnown: (String) -> Bool) -> String? {
        guard let sessionID = sessionID(from: url), isKnown(sessionID) else { return nil }
        return sessionID
    }

    /// The session url names: hubloo://session/ then exactly one identifier of 1 to 64 letters,
    /// digits, - or _, whether or not the app holds that session yet. nil for any other link.
    public static func sessionID(from url: URL) -> String? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            components.scheme == scheme, components.host == host,
            components.user == nil, components.password == nil, components.port == nil,
            components.query == nil, components.fragment == nil
        else { return nil }
        let parts = components.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].isEmpty else { return nil }
        let sessionID = String(parts[1])
        guard isValid(sessionID) else { return nil }
        return sessionID
    }

    private static func isValid(_ sessionID: String) -> Bool {
        (1...64).contains(sessionID.utf8.count)
            && sessionID.utf8.allSatisfy { byte in
                switch byte {
                case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                    UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "_"), UInt8(ascii: "-"):
                    true
                default:
                    false
                }
            }
    }
}
