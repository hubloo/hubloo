import DesignSystem
import Foundation
import Kit
import SwiftUI

/// The card of `show_diff` (`DiffCard`), mapped onto the design system: its excerpts drawn as a file
/// card draws its diff, each with the note of the agent, and the size of the whole change in its
/// tag. A click on the path of an excerpt opens its file on this Mac (`CardContext.openFile`), and
/// a long excerpt folds under its first lines. It hosts no view and sends no answer.
extension CardRows {
    /// The command a click on the path of an excerpt runs, its index after it: it opens the file.
    private static let diffOpenPrefix = "card/diff/open/"
    /// The command of the fold of an excerpt, its index after it: it shows all its lines, or its
    /// first again.
    private static let diffFoldPrefix = "card/diff/fold/"

    /// The command a click on the path of the excerpt at index runs.
    static func diffOpenCommand(_ index: Int) -> String { diffOpenPrefix + String(index) }
    /// The command of the fold of the excerpt at index.
    static func diffFoldCommand(_ index: Int) -> String { diffFoldPrefix + String(index) }
    /// The key of `CardRowState.element` that holds whether the excerpt at index shows all its lines.
    static func diffFoldKey(_ index: Int) -> String { "fold/\(index)" }

    /// The diff card laid out at width, in the state the reader left it in.
    static func diff(
        _ entry: CardEntry, state: CardRowState, context: CardContext, width: CGFloat, locale: Locale
    ) -> RowLayout {
        guard let content = diffContent(entry.card.diff, state: state, context: context) else {
            return fallback(entry, state: state, width: width, locale: locale)
        }
        return ConversationLayouts.card(
            header: header(entry, default: .diff, tag: ConversationLayouts.diffTag(content, locale: locale)),
            state: displayState(entry, locale: locale), isOpen: state.isOpen, isSending: state.isSending, buttons: [],
            actions: actionButtons(entry), width: width, locale: locale
        ) { ConversationLayouts.diffBody(content, width: $0, locale: locale) }
    }

    /// The excerpts of a diff card as the design system draws them, folded as the reader left them;
    /// nil for one without an excerpt, which draws its fallback. A number of zero is none, as the
    /// service writes the number a line does not have. The path of a file that is still there takes
    /// the click that opens it while the session runs on this Mac.
    static func diffContent(
        _ diff: Hubloo_V1_DiffCard, state: CardRowState = CardRowState(), context: CardContext = CardContext()
    ) -> DiffCardContent? {
        guard !diff.excerpts.isEmpty else { return nil }
        let excerpts = diff.excerpts.enumerated().map { index, excerpt in
            let status = diffStatus(excerpt.status)
            let opens = status != .deleted && context.worksiteFile(excerpt.path) != nil
            return DiffCardContent.Excerpt(
                path: excerpt.path, status: status, added: Int(max(excerpt.added, 0)),
                removed: Int(max(excerpt.removed, 0)), lines: excerpt.lines.map(diffLine),
                note: excerpt.note.isEmpty ? nil : excerpt.note, openCommand: opens ? diffOpenCommand(index) : nil,
                foldCommand: diffFoldCommand(index), showsAllLines: state.element[diffFoldKey(index)] != nil)
        }
        return DiffCardContent(
            excerpts: excerpts, changedFiles: Int(max(diff.changedFiles, 0)), added: Int(max(diff.added, 0)),
            removed: Int(max(diff.removed, 0)), isTruncated: diff.truncated)
    }

    /// A line of an excerpt as the design system draws it; an unchanged line for a kind this app
    /// does not know.
    static func diffLine(_ line: Hubloo_V1_DiffExcerptLine) -> DiffCardContent.Line {
        let kind: DiffCardContent.LineKind =
            switch line.kind {
            case .addition: .addition
            case .removal: .removal
            case .gap: .gap
            case .context, .unspecified, .UNRECOGNIZED: .context
            }
        return DiffCardContent.Line(
            kind: kind, text: line.text, oldNumber: line.oldNumber > 0 ? Int(line.oldNumber) : nil,
            newNumber: line.newNumber > 0 ? Int(line.newNumber) : nil)
    }

    /// How the file of an excerpt changed, as the design system words it: a file untracked is new,
    /// and a status this app does not know is a file modified, which says nothing.
    static func diffStatus(_ status: Hubloo_V1_DiffFileStatus) -> DiffCardContent.Status {
        switch status {
        case .added, .untracked: .added
        case .deleted: .deleted
        case .renamed: .renamed
        case .modified, .unspecified, .UNRECOGNIZED: .modified
        }
    }

    /// The view the diff card hosts in its slot: none.
    @MainActor
    static func diffView(_ entry: CardEntry, state: CardRowState, context: CardContext) -> AnyView? {
        nil
    }

    /// The answer the diff card sends: none.
    static func diffAnswer(
        for entry: CardEntry, state: CardRowState, context: CardContext
    ) -> Hubloo_V1_CardAnswer? {
        nil
    }

    /// Runs a command of the diff card: the fold of an excerpt shows all its lines or its first
    /// again, and a click on its path opens its file through `SafeFile`, which shows a program in the
    /// Finder rather than run it. It takes no key.
    @MainActor
    static func performDiff(
        _ command: String, entry: CardEntry, state: inout CardRowState, context: CardContext
    ) async -> Bool {
        let excerpts = entry.card.diff.excerpts
        if let index = diffIndex(command, after: diffFoldPrefix), excerpts.indices.contains(index) {
            let key = diffFoldKey(index)
            state.element[key] = state.element[key] == nil ? "open" : nil
            return true
        }
        if let index = diffIndex(command, after: diffOpenPrefix), excerpts.indices.contains(index) {
            if diffStatus(excerpts[index].status) != .deleted { context.openFile(excerpts[index].path) }
            return true
        }
        return false
    }

    /// The index of the excerpt a command names after prefix; nil for another command.
    private static func diffIndex(_ command: String, after prefix: String) -> Int? {
        guard command.hasPrefix(prefix) else { return nil }
        return Int(command.dropFirst(prefix.count))
    }
}
