import Foundation

/// What the reader opens of the tool rows: their details, and every line of an output in one. The
/// model keeps them by the id of the entry rather than the rows, so a row rebuilt as its call runs,
/// a row that leaves and comes back with the chat of a sub-agent or a page read again, or a
/// conversation shown again, stays as the reader left it: a slot for each entry the reader opened.
extension ChatModel {
    /// openDetails are the tool rows whose detail is open, by the id of their entry.
    public var openDetails: Set<String> { Set(details.filter(\.value.isOpen).keys) }

    /// isDetailOpen tells whether the detail of a tool row is open. A row observes its own detail
    /// alone, so a click redraws the row clicked and none other: the slot is made as it is first
    /// read, for the row to observe it before the detail ever opens.
    public func isDetailOpen(_ entryID: String) -> Bool {
        detail(entryID).isOpen
    }

    /// toggleDetail opens the detail of a tool row, or closes it when it is open.
    public func toggleDetail(_ entryID: String) {
        detail(entryID).isOpen.toggle()
        didToggleDetail?(entryID)
    }

    /// showsWholeOutput tells whether the detail of a tool row shows every line of its output.
    public func showsWholeOutput(_ entryID: String) -> Bool {
        details[entryID]?.showsWholeOutput ?? false
    }

    /// showWholeOutput shows every line of the output in the detail of a tool row, or only its last
    /// ones: its row lays out again at the height the detail takes.
    public func showWholeOutput(_ entryID: String, _ shows: Bool) {
        guard detail(entryID).showsWholeOutput != shows else { return }
        detail(entryID).showsWholeOutput = shows
        didToggleDetail?(entryID)
    }

    private func detail(_ entryID: String) -> DetailSlot {
        if let slot = details[entryID] { return slot }
        let slot = DetailSlot()
        details[entryID] = slot
        return slot
    }
}

/// DetailSlot is what the row of a tool observes of its detail.
@MainActor @Observable
final class DetailSlot {
    var isOpen = false
    var showsWholeOutput = false
}
