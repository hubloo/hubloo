import Foundation
import Kit

/// TaskOpening is what the app says at the top of a chat of a task, so that the user sees at once
/// which task it is about, and in which folders. The app writes it: it goes neither to the service nor
/// to the agent, and never says that the agent read anything.
public struct TaskOpening: Hashable, Sendable {
    /// title is the title of the task.
    public let title: String
    /// folders are the names of the folders the task touches.
    public let folders: [String]
    /// asks says it asks the user what they want to do: not where the agent speaks first.
    public let asks: Bool

    /// TaskOpening speaks of the task title, in folders, and asks what to do unless asks is false.
    public init(title: String, folders: [String] = [], asks: Bool = true) {
        self.title = title
        self.folders = folders
        self.asks = asks
    }

    /// TaskOpening speaks of the task taskID of board, as above; nil while the board does not hold it.
    @MainActor
    public init?(of taskID: String, in board: TaskBoard, asks: Bool = true) {
        guard let tree = board.spaceID(of: taskID).flatMap(board.tree), let task = tree.task(taskID) else {
            return nil
        }
        self.init(title: task.title, folders: tree.folders(of: taskID).map(\.name), asks: asks)
    }

    /// TaskOpening opens the chat of session; nil for a session the user did not open to talk of a
    /// task: one without a task, the small chat beside a page, those of an execution.
    @MainActor
    public init?(of session: Hubloo_V1_Session, in board: TaskBoard) {
        guard session.taskRole == .chat else { return nil }
        self.init(of: session.taskID, in: board, asks: session.taskStart == .unspecified)
    }

    /// text is the message in the language of locale, the names it holds in bold as they are written:
    /// nothing in them reads as Markdown.
    public func text(in locale: Locale = .current) -> AttributedString {
        // A mark no name holds stands for each name while the sentence is written.
        let names = [title] + folders
        let marks = names.indices.map { Character(Unicode.Scalar(Self.firstMark + UInt32($0)) ?? " ") }
        let task = String(marks[0])
        let list = marks.dropFirst().map { String($0) }.formatted(.list(type: .and).locale(locale))
        var place =
            folders.isEmpty
            ? LocalizedStringResource("We are on the task \(task).", bundle: #bundle)
            : LocalizedStringResource("We are on the task \(task), in \(list).", bundle: #bundle)
        var question = LocalizedStringResource("What do you want to do?", bundle: #bundle)
        place.locale = locale
        question.locale = locale

        let named = Dictionary(zip(marks, names)) { first, _ in first }
        var text = AttributedString()
        for character in String(localized: place) {
            guard let name = named[character] else {
                text += AttributedString(String(character))
                continue
            }
            var bold = AttributedString(name)
            bold.inlinePresentationIntent = .stronglyEmphasized
            text += bold
        }
        return asks ? text + AttributedString("\n" + String(localized: question)) : text
    }

    /// firstMark starts the private use area of Unicode, where no script has a character.
    private static let firstMark: UInt32 = 0xE000
}
