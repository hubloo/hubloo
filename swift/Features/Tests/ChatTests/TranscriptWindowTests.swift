import Testing

@testable import Chat

@Suite struct TranscriptWindowTests {
    private func rows(_ count: Int, from start: Int = 0) -> [TranscriptRow] {
        (start..<(start + count)).map { .notice(id: "n\($0)", text: "") }
    }

    @Test func holdsAShortConversationWhole() {
        let window = TranscriptWindow()
        let all = rows(TranscriptWindow.page - 1)
        #expect(window.rows(of: all).count == all.count)
        #expect(!window.hidesRows(of: all))
    }

    @Test func holdsTheLastPageOfALongConversation() {
        let window = TranscriptWindow()
        let all = rows(TranscriptWindow.page * 3)
        #expect(window.rows(of: all).map(\.id) == all.suffix(TranscriptWindow.page).map(\.id))
        #expect(window.hidesRows(of: all))
    }

    @Test func keepsItsFirstRowWhileRowsAreAppendedOnceHeld() {
        var window = TranscriptWindow()
        let all = rows(TranscriptWindow.page * 2)
        window.hold(all)
        let first = window.rows(of: all).first?.id
        let longer = all + rows(5, from: all.count)
        #expect(window.rows(of: longer).first?.id == first)
        #expect(window.rows(of: longer).count == TranscriptWindow.page + 5)
    }

    @Test func bringsOnePageMoreAboveThenLetsItGo() {
        var window = TranscriptWindow()
        let all = rows(TranscriptWindow.page * 3)
        window.extend(all)
        #expect(window.rows(of: all).count == TranscriptWindow.page * 2)
        window.extend(all)
        #expect(window.rows(of: all).count == all.count)
        #expect(!window.hidesRows(of: all))
        window.collapse()
        #expect(window == TranscriptWindow())
    }

    @Test func showsTheRowsLoadedAboveItsFirstRowOnceExtended() {
        var window = TranscriptWindow()
        let all = rows(TranscriptWindow.page)
        window.hold(all)
        let older = rows(TranscriptWindow.page, from: -TranscriptWindow.page) + all
        #expect(window.hidesRows(of: older))
        window.extend(older)
        #expect(window.rows(of: older).count == older.count)
    }
}
