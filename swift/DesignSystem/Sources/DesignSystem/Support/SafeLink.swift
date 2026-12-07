import Foundation

/// SafeLink is the rule every link the agent writes goes through before it is drawn as a link, in
/// the text of a message or on a card, and again before a row opens it: a web page or an address to
/// write to opens, never a file, a shell or another app, which the agent could otherwise reach
/// through a click of the reader.
enum SafeLink {
    /// Whether link may be drawn as a link and opened.
    static func allows(_ link: URL) -> Bool {
        switch link.scheme?.lowercased() {
        case "http", "https": link.host?.isEmpty == false
        case "mailto": true
        default: false
        }
    }
}
