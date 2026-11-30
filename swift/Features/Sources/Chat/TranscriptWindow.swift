/// TranscriptWindow decides which of the latest rows the list holds. A lazy list still sizes every
/// row it holds to place the bottom and to follow the text being written, so a long session opens
/// on its last page of rows. Once the reader leaves the bottom, the window holds from a fixed first
/// row, so the rows the agent appends never push one out above the reader; reaching the top brings
/// a page more above, and coming back to the bottom lets them go again.
struct TranscriptWindow: Equatable {
    /// The rows of a page: a few screens, enough to read on before the next page comes.
    static let page = 50

    /// The id of the first row held, nil while the window follows the last page.
    private(set) var firstID: String?

    /// The rows the list holds, of rows.
    func rows(of rows: [TranscriptRow]) -> ArraySlice<TranscriptRow> {
        guard let start = start(in: rows) else { return rows.suffix(Self.page) }
        return rows[start...]
    }

    /// Whether rows remain above those the list holds.
    func hidesRows(of rows: [TranscriptRow]) -> Bool {
        (start(in: rows) ?? max(rows.count - Self.page, 0)) > 0
    }

    /// The reader left the bottom: the window holds from its first row on, whatever is appended.
    mutating func hold(_ rows: [TranscriptRow]) {
        guard firstID == nil else { return }
        firstID = self.rows(of: rows).first?.id
    }

    /// The reader reached the top: a page more above.
    mutating func extend(_ rows: [TranscriptRow]) {
        let start = start(in: rows) ?? max(rows.count - Self.page, 0)
        firstID = rows.isEmpty ? nil : rows[max(start - Self.page, 0)].id
    }

    /// The reader is back at the bottom: the window follows the last page again.
    mutating func collapse() {
        firstID = nil
    }

    private func start(in rows: [TranscriptRow]) -> Int? {
        guard let firstID else { return nil }
        return rows.firstIndex { $0.id == firstID }
    }
}
