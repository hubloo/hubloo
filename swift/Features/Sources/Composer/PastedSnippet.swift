import Foundation

/// PastedSnippet is a long text pasted into the composer, held aside as a pill rather than laid in
/// the text, and sent after it with the message.
public struct PastedSnippet: Identifiable, Equatable, Sendable {
    /// The most characters a paste lays in the text; a longer one becomes a pill.
    public static let characterLimit = 800
    /// The most lines a paste lays in the text; a longer one becomes a pill.
    public static let lineLimit = 10

    public let id: Int
    /// The text pasted, whole.
    public let text: String
    /// Its number of lines, a last line break left out.
    public let lineCount: Int

    /// The paste number id of text.
    public init(id: Int, text: String) {
        self.id = id
        self.text = text
        lineCount = Self.lineCount(of: text)
    }

    /// Whether a paste of text is long enough to be held as a pill, as a terminal agent does: over
    /// characterLimit characters or lineLimit lines.
    public static func isLong(_ text: String) -> Bool {
        lineCount(of: text) > lineLimit || text.count > characterLimit
    }

    /// The lines of text: one more than its line breaks, but for a break that ends it.
    static func lineCount(of text: String) -> Int {
        let breaks = text.utf8.reduce(0) { $1 == UInt8(ascii: "\n") ? $0 + 1 : $0 }
        return text.hasSuffix("\n") ? max(breaks, 1) : breaks + 1
    }
}
