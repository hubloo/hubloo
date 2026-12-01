import AppKit
import XCTest

/// The composer of the chat of the harness: what the user types in it, and how the caret moves.
extension ChatHarness {
    /// A long draft of lineCount lines, as a log or a file pasted then expanded in the composer.
    static func longDraft(lineCount: Int = 500) -> String {
        (1...lineCount).map { "\($0): let value = compute(input[\($0)], with: options) // a line of a long draft" }
            .joined(separator: "\n")
    }

    /// The text view of the composer, which takes the focus when it shows.
    var composerEditor: NSTextView? {
        Self.views(in: window?.contentView).compactMap { $0 as? NSTextView }.first { $0.isEditable }
    }

    /// Puts text in the composer and the caret at its middle, as the user editing a long draft.
    func fill(_ text: String) {
        model.composer.text = text
        settle()
        let middle = NSRange(location: (text as NSString).length / 2, length: 0)
        composerEditor?.setSelectedRange(middle)
        composerEditor?.scrollRangeToVisible(middle)
        settle(frames: 5)
    }

    /// Types text in the composer, a character a frame, as the keyboard does; returns the work of
    /// every frame, or nil when the composer takes no text.
    func type(_ text: String) -> [Duration]? {
        guard let editor = composerEditor else { return nil }
        settle(frames: 5)
        return text.map { character in
            Self.work {
                editor.insertText(String(character), replacementRange: NSRange(location: NSNotFound, length: 0))
                RunLoop.main.run(mode: .default, before: .now)
                drawFrame()
            }
        }
    }

    /// Runs the commands of the keys in the composer, a key a frame, as the arrows move the caret;
    /// returns the work of every frame, or nil when the composer takes no text.
    func press(_ commands: [Selector]) -> [Duration]? {
        guard let editor = composerEditor else { return nil }
        settle(frames: 5)
        return commands.map { command in
            Self.work {
                editor.doCommand(by: command)
                RunLoop.main.run(mode: .default, before: .now)
                drawFrame()
            }
        }
    }

    /// The moves of the caret through a long text: down, up, then right and left, count of each.
    static func caretMoves(_ count: Int = 30) -> [Selector] {
        let moves = [
            #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)),
            #selector(NSResponder.moveRight(_:)), #selector(NSResponder.moveLeft(_:)),
        ]
        return moves.flatMap { Array(repeating: $0, count: count) }
    }
}
