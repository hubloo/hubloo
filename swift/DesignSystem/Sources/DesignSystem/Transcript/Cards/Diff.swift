import Foundation

#if os(macOS)
    import AppKit
#endif

/// DiffCardContent is what a diff card shows: a guided review of a change, a few excerpts of its
/// diff with what the agent says of each, and the size of the whole change.
public struct DiffCardContent: Sendable, Hashable {
    /// Excerpt is one excerpt of a diff card: lines of the diff of one file, and the note of the
    /// agent under them.
    public struct Excerpt: Sendable, Hashable {
        /// The path of the file, relative to the folder of the session.
        public var path: String
        /// How the file changed, which a grey word after its path says unless it is only modified.
        public var status: Status
        /// The lines added to and removed from the whole file, not the excerpt alone.
        public var added: Int
        public var removed: Int
        /// The lines of the excerpt, in the order of the diff.
        public var lines: [Line]
        /// What the agent says of the excerpt, in plain text; nil for nothing.
        public var note: String?
        /// The command a click on its path runs, which opens the file; nil when the path takes no
        /// click, as for a deleted file or a session of another Mac.
        public var openCommand: String?
        /// The command of the fold under its first `ConversationLayouts.visibleDiffLines` lines,
        /// which shows them all or its first again; nil for an excerpt shown whole.
        public var foldCommand: String?
        /// Whether a folded excerpt shows all its lines.
        public var showsAllLines: Bool

        public init(
            path: String, status: Status = .modified, added: Int, removed: Int, lines: [Line], note: String? = nil,
            openCommand: String? = nil, foldCommand: String? = nil, showsAllLines: Bool = false
        ) {
            self.path = path
            self.status = status
            self.added = added
            self.removed = removed
            self.lines = lines
            self.note = note
            self.openCommand = openCommand
            self.foldCommand = foldCommand
            self.showsAllLines = showsAllLines
        }
    }

    /// Status is how the file of an excerpt changed.
    public enum Status: Sendable, Hashable, CaseIterable {
        case modified
        /// The file is new, known to git or not yet.
        case added
        case deleted
        /// The file moved, and may have changed too.
        case renamed
    }

    /// LineKind is what a line of an excerpt is.
    public enum LineKind: Sendable, Hashable, CaseIterable {
        /// An unchanged line around the changes.
        case context
        /// An added line.
        case addition
        /// A removed line.
        case removal
        /// The unchanged lines left out between two parts of the excerpt.
        case gap
    }

    /// Line is one line of an excerpt.
    public struct Line: Sendable, Hashable {
        public var kind: LineKind
        /// The text of the line, without the sign of the diff.
        public var text: String
        /// The number of the line before the change, nil for an added line or a gap.
        public var oldNumber: Int?
        /// The number of the line after the change, nil for a removed line or a gap.
        public var newNumber: Int?

        public init(kind: LineKind, text: String, oldNumber: Int? = nil, newNumber: Int? = nil) {
            self.kind = kind
            self.text = text
            self.oldNumber = oldNumber
            self.newNumber = newNumber
        }

        /// The gap between two parts of an excerpt.
        public static let gap = Line(kind: .gap, text: "")

        /// The number of the gutter: the one after the change, or before it for a removed line.
        var number: Int? { newNumber ?? oldNumber }
    }

    /// The excerpts, in the order to read them.
    public var excerpts: [Excerpt]
    /// How many files the whole change touches.
    public var changedFiles: Int
    /// The lines added and removed across those files.
    public var added: Int
    public var removed: Int
    /// Whether git listed the files of the change up to its cap only: the change holds more files,
    /// which the counts leave out.
    public var isTruncated: Bool

    public init(excerpts: [Excerpt], changedFiles: Int, added: Int, removed: Int, isTruncated: Bool = false) {
        self.excerpts = excerpts
        self.changedFiles = changedFiles
        self.added = added
        self.removed = removed
        self.isTruncated = isTruncated
    }
}

extension DiffCardContent.Status {
    /// The grey word after the path of an excerpt, nil for a file only modified.
    func word(locale: Locale) -> String? {
        let word: LocalizedStringResource? =
            switch self {
            case .modified: nil
            case .added: LocalizedStringResource("new", table: "CardDiff", bundle: #bundle)
            case .deleted: LocalizedStringResource("deleted", table: "CardDiff", bundle: #bundle)
            case .renamed: LocalizedStringResource("renamed", table: "CardDiff", bundle: #bundle)
            }
        return word?.string(in: locale)
    }
}

#if os(macOS)
    extension ConversationLayouts {
        /// The grey tag of the header of a diff card: how many files the whole change touches, then
        /// its lines added and removed, a zero side left out, "14 files, +186 −41"; "500+ files"
        /// once git stopped listing them. Nil for a change of no file.
        public static func diffTag(_ content: DiffCardContent, locale: Locale) -> String? {
            guard content.changedFiles > 0 else { return nil }
            let count = content.changedFiles
            let files =
                content.isTruncated
                ? LocalizedStringResource("\(count)+ files", table: "CardDiff", bundle: #bundle)
                : LocalizedStringResource("\(count) files", table: "CardDiff", bundle: #bundle)
            let counts = [
                content.added > 0 ? Format.added(content.added, locale: locale) : nil,
                content.removed > 0 ? Format.removed(content.removed, locale: locale) : nil,
            ].compactMap { $0 }.joined(separator: " ")
            return AccessibilityText.sentence([files.string(in: locale), counts])
        }

        /// The body of a diff card: its excerpts one under the other, in the order to read them.
        /// Each is the path of its file in the monospaced style, the grey word of a file new,
        /// deleted or moved after it and the lines added and removed in the whole file at its end,
        /// in their colors, as the header of a file card; then its lines in the faint well code sits
        /// in, as a file card draws its diff: a line a row, on the background of its kind from one
        /// edge of the well to the other, its number in a grey gutter, its sign, and "⋯" in the
        /// gutter for the lines left out between two parts; then the note of the agent. A click on
        /// the path runs the open command of its excerpt; an excerpt with a fold command shows its
        /// first `visibleDiffLines` lines and the fold under them. A change git listed only in part
        /// ends on a grey line that says so. VoiceOver reads it as `diffSpokenText`.
        public static func diffBody(_ content: DiffCardContent, width: CGFloat, locale: Locale) -> RowLayout {
            var result = DiffLayout(width: width, locale: locale).layout(content)
            result.accessibilityLabel = diffSpokenText(content, locale: locale)
            return result
        }

        /// The grey line that ends a change git listed only in part.
        static func diffTruncation(locale: Locale) -> String {
            LocalizedStringResource(
                "The change holds more files than git lists: the counts cover the files listed.", table: "CardDiff",
                bundle: #bundle
            ).string(in: locale)
        }

        /// What VoiceOver reads of the path of an excerpt that opens its file: "Open idle.go".
        static func diffOpenLabel(_ path: String, locale: Locale) -> String {
            LocalizedStringResource("Open \(path)", table: "CardDiff", bundle: #bundle).string(in: locale)
        }

        /// What VoiceOver says of the body of a diff card, in place of its texts: each excerpt as its
        /// file, the word of its change and its counts, then a line per line of the diff shown with
        /// its number and whether it is added or removed, as the color of its row tells, and the
        /// note; the line of a change listed only in part last.
        private static func diffSpokenText(_ content: DiffCardContent, locale: Locale) -> String {
            var lines: [String] = []
            for excerpt in content.excerpts {
                lines.append(
                    AccessibilityText.file(
                        path: excerpt.path, tag: excerpt.status.word(locale: locale), added: excerpt.added,
                        removed: excerpt.removed, locale: locale))
                lines += excerpt.shownLines.map { spokenLine($0, locale: locale) }
                if let note = excerpt.trimmedNote { lines.append(note) }
            }
            if content.isTruncated { lines.append(diffTruncation(locale: locale)) }
            return lines.joined(separator: "\n")
        }

        /// What VoiceOver says of a line of an excerpt: "line 41, added, deadline := …".
        private static func spokenLine(_ line: DiffCardContent.Line, locale: Locale) -> String {
            let kind: LocalizedStringResource? =
                switch line.kind {
                case .context: nil
                case .addition: LocalizedStringResource("added", table: "CardDiff", bundle: #bundle)
                case .removal: LocalizedStringResource("removed", table: "CardDiff", bundle: #bundle)
                case .gap: LocalizedStringResource("lines left out", table: "CardDiff", bundle: #bundle)
                }
            let number = line.number.map {
                LocalizedStringResource("line \($0)", table: "CardDiff", bundle: #bundle).string(in: locale)
            }
            return AccessibilityText.sentence([number, kind?.string(in: locale), line.text])
        }
    }

    extension DiffCardContent.Excerpt {
        /// The note without the blanks around it, nil when nothing is left.
        var trimmedNote: String? {
            guard let note = note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty else { return nil }
            return note
        }

        /// The lines it shows: its first `visibleDiffLines` while folded, else all of them.
        var shownLines: [DiffCardContent.Line] {
            guard foldCommand != nil, !showsAllLines else { return lines }
            return Array(lines.prefix(ConversationLayouts.visibleDiffLines))
        }
    }

#endif
