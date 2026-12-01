import Testing

@testable import Chat

/// The rows of a conversation in chunks: the rows they hold, wherever they were put, and the chunks
/// two versions share once one changes its end.
@Suite struct RowListTests {
    private static let size = RowList.chunkSize

    private func rows(_ range: Range<Int>) -> [TranscriptRow] {
        range.map { .notice(id: "r\($0)", text: "") }
    }

    private func ids(_ list: RowList) -> [String] {
        list.map(\.id)
    }

    @Test func holdsTheRowsAppendedOneByOneOrByRuns() {
        var single = RowList()
        for row in rows(0..<(Self.size * 2 + 5)) { single.append(row) }
        var runs = RowList()
        runs.append(contentsOf: rows(0..<3))
        runs.append(contentsOf: rows(3..<(Self.size + 1)))
        runs.append(contentsOf: rows((Self.size + 1)..<(Self.size * 2 + 5)))

        let expected = rows(0..<(Self.size * 2 + 5)).map(\.id)
        #expect(ids(single) == expected)
        #expect(ids(runs) == expected)
        #expect(single.count == expected.count)
        #expect(single[Self.size].id == "r\(Self.size)")
        #expect(single.last?.id == expected.last)
    }

    @Test func putsRowsBeforeTheFirstAndAfterTheLast() {
        var list = RowList(rows(3000..<3010))
        list.prepend(contentsOf: rows(2990..<3000))
        list.prepend(contentsOf: rows(0..<2990))
        list.append(contentsOf: rows(3010..<3100))
        list.prepend(contentsOf: [])

        #expect(ids(list) == rows(0..<3100).map(\.id))
        for position in [0, 5, Self.size - 1, Self.size, 2989, 2990, 3009, 3099] {
            #expect(list[position].id == "r\(position)")
        }
    }

    @Test func dropsTheRowsFromAnIndexOn() {
        let whole = RowList(rows(0..<(Self.size * 3)))
        for cut in [0, 1, Self.size - 1, Self.size, Self.size + 7, Self.size * 3, Self.size * 4] {
            var list = whole
            list.removeRows(from: cut)
            list.append(contentsOf: rows(9000..<9003))
            let kept = rows(0..<min(cut, Self.size * 3)) + rows(9000..<9003)
            #expect(ids(list) == kept.map(\.id), "cut at \(cut)")
        }
        var prepended = RowList(rows(500..<600))
        prepended.prepend(contentsOf: rows(0..<500))
        prepended.removeRows(from: 300)
        prepended.append(contentsOf: rows(300..<400))
        #expect(ids(prepended) == rows(0..<400).map(\.id))
    }

    @Test func aVersionChangingItsEndSharesTheOtherChunks() {
        let before = RowList(rows(0..<(Self.size * 3 + 10)))
        var after = before
        #expect(after.isCopy(of: before))
        after.removeRows(from: Self.size * 3 + 5)
        after.append(.streaming)

        #expect(!after.isCopy(of: before))
        let runs = RowList.runs(before, after, in: 0..<(Self.size * 3 + 5))
        #expect(runs.map(\.start) == [0, Self.size, Self.size * 2, Self.size * 3])
        #expect(runs.prefix(3).allSatisfy { SameStorage.same($0.old, $0.new) })
        #expect(ids(before) == rows(0..<(Self.size * 3 + 10)).map(\.id), "the version before stays as it was")
    }

    @Test func comparesRunsOfListsChunkedApart() {
        // The rows of the controller, the older ones put before them, and those of the model, built
        // whole: their chunks do not line up, their runs do.
        var shown = RowList(rows(100..<(Self.size * 2)))
        shown.prepend(contentsOf: rows(0..<100))
        var built = RowList(rows(0..<(Self.size * 2)))
        built.removeRows(from: Self.size + 3)
        built.append(.streaming)
        built.append(contentsOf: rows((Self.size + 4)..<(Self.size * 2)))

        let changed = TranscriptTableController.RowsChange.changes(shown, built, in: 0..<(Self.size * 2))
        #expect(changed == [Self.size + 3])
        let runs = RowList.runs(shown, built, in: 0..<(Self.size * 2))
        #expect(runs.map(\.old.count).reduce(0, +) == Self.size * 2)
    }

    @Test func keepsNoRoomPastAChunkWhetherRowsComeBeforeOrAfter() {
        // The rows of a conversation as it opens, the older ones put before them page after page,
        // and as a build finishes them, row after row and run after run.
        var opened = RowList(rows(40_802..<40_832))
        var next = 40_802
        while next > 0 {
            let start = max(next - 400, 0)
            opened.prepend(contentsOf: rows(start..<next))
            next = start
        }
        var built = RowList()
        for start in stride(from: 0, to: 40_832, by: 7) {
            built.append(contentsOf: rows(start..<min(start + 6, 40_832)))
            built.append(.streaming)
        }
        var chunk: [TranscriptRow] = []
        chunk.reserveCapacity(Self.size)

        #expect(ids(opened) == rows(0..<40_832).map(\.id))
        for list in [opened, built] {
            #expect(list.capacity <= list.chunks.count * chunk.capacity, "room for \(list.capacity) of \(list.count)")
        }
    }
}
