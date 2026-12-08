import FeatureCore
import Foundation

/// The long texts pasted into the composer, held aside as pills and sent after its text.
extension ComposerModel {
    /// Takes a pasted text: a long one is held aside as a pill, and true is returned; a short one is
    /// left to the text, and false is returned. The text in place of which it was pasted is the
    /// text view's to remove. With undoManager, Undo takes the pill away and Redo brings it back.
    @discardableResult
    public func paste(_ string: String, undoManager: UndoManager? = nil) -> Bool {
        guard PastedSnippet.isLong(string) else { return false }
        nextPasteID += 1
        insertPaste(PastedSnippet(id: nextPasteID, text: string), at: pastes.count, undoManager: undoManager)
        return true
    }

    /// Takes a paste out of the message. With undoManager, Undo brings the pill back where it was.
    public func removePaste(_ id: PastedSnippet.ID, undoManager: UndoManager? = nil) {
        guard let index = pastes.firstIndex(where: { $0.id == id }) else { return }
        let paste = pastes.remove(at: index)
        if sendFailed && !canSend { sendFailed = false }
        undoManager?.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated { model.insertPaste(paste, at: index, undoManager: undoManager) }
        }
        undoManager?.setActionName(String(localized: "Remove Pasted Text", bundle: #bundle))
    }

    private func insertPaste(_ paste: PastedSnippet, at index: Int, undoManager: UndoManager?) {
        pastes.insert(paste, at: min(index, pastes.count))
        undoManager?.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated { model.removePaste(paste.id, undoManager: undoManager) }
        }
        undoManager?.setActionName(String(localized: "Paste", bundle: #bundle))
    }

    /// Lays a paste in the text, after what is written, to edit it there. With undoManager, Undo
    /// brings the pill back; the text view takes the text out on its own.
    public func expandPaste(_ id: PastedSnippet.ID, undoManager: UndoManager? = nil) {
        guard let paste = pastes.first(where: { $0.id == id }) else { return }
        let separator = text.isEmpty || text.hasSuffix("\n") ? "" : "\n"
        text += separator + paste.text
        removePaste(id, undoManager: undoManager)
        undoManager?.setActionName(String(localized: "Expand Pasted Text", bundle: #bundle))
    }

    /// The message of a text and its pastes: the text, then each paste, separated by an empty line.
    /// A paste keeps its indentation, which code needs, and loses only the blank lines around it.
    static func message(typed: String, pastes: [PastedSnippet]) -> String {
        let pasted = pastes.map { paste in
            var lines = paste.text.split(separator: "\n", omittingEmptySubsequences: false)
            while let first = lines.first, isBlank(String(first)) { lines.removeFirst() }
            while let last = lines.last, isBlank(String(last)) { lines.removeLast() }
            return lines.joined(separator: "\n")
        }
        return ([typed] + pasted).filter { !isBlank($0) }.joined(separator: "\n\n")
    }
}
