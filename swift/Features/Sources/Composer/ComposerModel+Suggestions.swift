import DesignSystem
import Kit

/// The "/" and "@" lists of the composer: the search of the entries for the text being written, the
/// highlight, and the completion of the token.
extension ComposerModel {
    /// ↑ and ↓ in an open list: moves the highlight, round the list. It returns whether a list was
    /// open.
    @discardableResult
    public func moveSelection(by offset: Int) -> Bool {
        guard !suggestions.isEmpty else { return false }
        let index = suggestions.firstIndex { $0.id == selectedSuggestionID } ?? 0
        let count = suggestions.count
        selectedSuggestionID = suggestions[((index + offset) % count + count) % count].id
        return true
    }

    /// Completes the token of the list with the given entry: a file by its whole path. A folder
    /// leaves the list open on what it holds.
    public func accept(_ suggestion: Suggestion) {
        guard let trigger else { return }
        let isFolder = trigger.kind == .file && suggestion.id.hasSuffix("/")
        let completion = trigger.kind == .file ? "@" + suggestion.id : suggestion.name
        dismissSuggestions()
        text = trigger.complete(text, with: completion, isOpen: isFolder)
    }

    /// Highlights the entry under the pointer, which Return then picks.
    public func highlight(_ suggestionID: Suggestion.ID) {
        selectedSuggestionID = suggestionID
    }

    /// Closes the list, and drops a search still running, so it never opens it again.
    func dismissSuggestions() {
        lookup?.cancel()
        suggestions = []
        selectedSuggestionID = nil
    }

    /// Asks the machine for the commands of the "/" list as the composer shows, rather than as "/"
    /// is typed: a machine that never listed those of the folder starts an agent to, which takes
    /// seconds.
    public func loadCommands() async {
        _ = await suggestionSource.refreshCommands(in: sessionID)
    }

    /// Updates the list for the text being written, in place of the search a keystroke started:
    /// only one search of the text runs, and the list follows it.
    public func refreshSuggestions() async {
        await startLookup().value
    }

    /// Starts the search of the text being written, and cancels the one it overtakes.
    @discardableResult
    func startLookup() -> Task<Void, Never> {
        lookup?.cancel()
        let task = Task { await self.search() }
        lookup = task
        return task
    }

    /// Searches the list for the text being written: closed without a token, else the entries the
    /// source finds for it. The commands known show at once, and the fresh ones once they come; the
    /// list shown for a file stays until its entries come. A search a later keystroke overtook
    /// before it started asks nothing, and one overtaken on its way changes nothing.
    private func search() async {
        guard !Task.isCancelled else { return }
        let detected = SuggestionTrigger.detect(in: text)
        trigger = detected
        guard let detected else {
            dismissSuggestions()
            return
        }
        show(await suggestionSource.suggestions(for: detected, in: sessionID), for: detected)
        // A list drawn from the commands last known takes the fresh ones once they come.
        guard detected.kind == .command, await suggestionSource.refreshCommands(in: sessionID),
            !Task.isCancelled, trigger == detected
        else { return }
        show(await suggestionSource.suggestions(for: detected, in: sessionID), for: detected)
    }

    /// Shows the entries found for a trigger, unless a later keystroke overtook it.
    private func show(_ found: [Suggestion], for detected: SuggestionTrigger) {
        guard !Task.isCancelled, trigger == detected else { return }
        suggestions = found
        if !suggestions.contains(where: { $0.id == selectedSuggestionID }) {
            selectedSuggestionID = suggestions.first?.id
        }
    }
}
