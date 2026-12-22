import AppKit
import Composer
import DesignSystem
import Kit
import Testing

@testable import Chat

@MainActor
@Suite struct TranscriptDocumentTests {
    /// A document in a scroll view of the given height, its rows the given heights.
    private func document(heights: [CGFloat], viewport: CGFloat = 200) -> (NSScrollView, TranscriptDocument) {
        let scrollView = NSScrollView(frame: CGRect(x: 0, y: 0, width: 400, height: viewport))
        let document = TranscriptDocument(frame: CGRect(x: 0, y: 0, width: 400, height: 0))
        scrollView.documentView = document
        document.setRows(heights.indices.map { "r\($0)" }, heights: heights)
        return (scrollView, document)
    }

    @Test func placesEachRowAtTheSumOfTheHeightsAbove() {
        let (_, document) = document(heights: [10, 20, 30])
        #expect(document.offsets == [0, 10, 30, 60])
        #expect(document.frame.height == 60)
        #expect(document.frame(of: 2) == CGRect(x: 0, y: 30, width: 400, height: 30))
    }

    @Test func findsTheRowAtAHeight() {
        let (_, document) = document(heights: [10, 20, 30])
        #expect(document.index(at: 0) == 0)
        #expect(document.index(at: 9.9) == 0)
        #expect(document.index(at: 10) == 1)
        #expect(document.index(at: 59) == 2)
        #expect(document.index(at: 500) == 2)
        #expect(document.indices(in: CGRect(x: 0, y: 15, width: 1, height: 20)) == 1..<3)
    }

    @Test func holdsCanvasesForTheRowsInViewAndAScreenAround() {
        let (scrollView, document) = document(heights: Array(repeating: 100, count: 50))
        scrollView.contentView.scroll(to: CGPoint(x: 0, y: 2_000))
        document.tile()
        // The view shows rows 20 to 22; a screen of 200 points around adds two rows each side.
        #expect(Set(document.canvasesInUse.keys) == Set((18...24).map { "r\($0)" }))
    }

    @Test func aCanvasFollowsItsRowWhenRowsComeAbove() {
        let (_, document) = document(heights: [100, 100])
        var configured: [Int] = []
        document.configure = { _, index in configured.append(index) }
        let canvas = document.canvasesInUse["r0"]
        document.setRows(["new", "r0", "r1"], heights: [50, 100, 100])
        // The same canvas stands lower, configured for where its row now stands.
        #expect(document.canvasesInUse["r0"] === canvas)
        #expect(document.canvasesInUse["r0"]?.frame.minY == 50)
        #expect(Set(configured) == [0, 1, 2])
    }

    @Test func rowsReplacedMoveOnlyTheRowsBelowThem() {
        let (_, document) = document(heights: [10, 20, 30, 40])

        document.replace(1..<3, with: ["new"], heights: [5])

        #expect(document.ids == ["r0", "new", "r3"])
        #expect(document.offsets == [0, 10, 15, 55])
        #expect(document.index(of: "r3") == 2)
        #expect(document.index(of: "r1") == nil)
    }

    @Test func aMessageLeavingTheQueueSplicesTheEndOfTheRows() {
        let queued = TranscriptRow.queued(QueuedMessage(id: "itm_9", clientMessageID: "msg_9", text: "stop"))
        let taken = TranscriptRow.user(UserRow(id: "itm_10", itemID: "itm_10", text: "stop"))
        let head = (0..<100).map { TranscriptRow.notice(id: "n\($0)", text: "") }

        let change = TranscriptTableController.RowsChange(
            from: RowList(head + [.streaming, queued]), to: RowList(head + [taken, .streaming]), knownSame: 100)

        guard case .spliced(let removed, let inserted, let changed) = change else {
            Issue.record("the rows are taken whole")
            return
        }
        #expect(removed == 100..<102)
        #expect(inserted == 100..<102)
        #expect(changed.isEmpty)
    }

    @Test func aRowThatGoesGivesBackItsCanvas() {
        let (_, document) = document(heights: [100, 100])
        document.setRows(["r1"], heights: [100])
        #expect(document.canvasesInUse.keys.sorted() == ["r1"])
    }

    @Test func escapeGoesToTheChatFirst() {
        let (_, document) = document(heights: [100])
        var escapes = 0
        document.onEscape = {
            escapes += 1
            return true
        }
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false,
            keyCode: TranscriptDocument.escapeKey)
        if let event { document.keyDown(with: event) }
        #expect(escapes == 1)
    }
}

@Suite struct NativeRowsTests {
    private func layout(_ row: TranscriptRow, state: RowState = RowState()) -> RowLayout {
        NativeRows.layout(row, state: state, in: .background(width: 500, readingSize: .medium, zoom: .actualSize))
    }

    @Test func aPastedMessageShowsItsLeadAndAPill() {
        let text = "Regarde ça :\n\n" + (1...40).map { "ligne \($0)" }.joined(separator: "\n")
        let row = TranscriptRow.user(UserRow(id: "u", itemID: "i", text: text))
        let cut = layout(row).texts.map(\.block.text.string)
        #expect(cut.contains("Regarde ça :"))
        let isPill = { (text: String) in (1...60).contains { text == PastedTextPill.title(lineCount: $0) } }
        #expect(cut.contains(where: isPill))
        var state = RowState()
        state.pastedExpanded = true
        #expect(!layout(row, state: state).texts.map(\.block.text.string).contains(where: isPill))
    }

    @Test func theTextBeingWrittenFollowsItsLiveText() {
        var state = RowState()
        state.live = " et la suite"
        let laid = layout(.agentText(id: "a", text: "Le début", followsLive: true), state: state)
        #expect(laid.texts.map(\.block.text.string) == ["Le début et la suite"])
    }

    @Test func aQueuedMessageKeepsASlotOfItsHeight() {
        var state = RowState()
        state.hostedHeight = 42
        let laid = layout(
            .queued(QueuedMessage(id: "itm_9", clientMessageID: "msg_9", text: "plus tard")), state: state)
        #expect(laid.height == 42)
        #expect(laid.slots.map(\.key) == [NativeRows.hostedSlot])
    }

    @Test func textsStreamingIntoNewItemsStack() {
        var state = RowState()
        state.streaming = [StreamingText(id: "s1", text: "Un"), StreamingText(id: "s2", text: "Deux")]
        let laid = layout(.streaming, state: state)
        #expect(laid.texts.map(\.block.text.string) == ["Un", "Deux"])
        #expect((laid.texts.last?.origin.y ?? 0) > 0)
    }

    @Test func aCompactionOpensItsSummaryUnderItsMark() {
        let row = TranscriptRow.compaction(id: "c", summary: "Le résumé.", idle: false)
        let closed = layout(row)
        #expect(closed.texts.map(\.block.text.string) == [NoticeText.compactedLine])
        #expect(closed.hits.map(\.action) == [.command(ConversationLayouts.toggleCompactionCommand)])
        var state = RowState()
        state.openTools["c"] = 0
        let open = layout(row, state: state)
        #expect(open.texts.map(\.block.text.string) == [NoticeText.compactedLine, "Le résumé."])
        #expect(open.height > closed.height)
        // A mark without a summary has nothing to open.
        #expect(layout(.compaction(id: "d", summary: "", idle: false)).hits.isEmpty)
    }

    @Test func theMarkOfACompactionMadeWhileIdleSaysSo() {
        let laid = layout(.compaction(id: "c", summary: "Le résumé.", idle: true))
        #expect(laid.texts.map(\.block.text.string) == ["Compacted while idle, before the cache expired"])
        #expect(laid.hits.map(\.label) == ["Compacted while idle, before the cache expired"])
    }

    @MainActor @Test(arguments: [CGFloat(440), 1_200, 2_560])
    func theRowsTakeTheWidthOfTheConversationLessItsSides(width: CGFloat) {
        #expect(TranscriptTableController.contentWidth(for: width) == width - Spacing.chatSide * 2)
    }

    /// The right edge of what a row draws, of where a click acts and of its slots.
    private func rightEdge(_ layout: RowLayout) -> CGFloat {
        (layout.items.map(\.frame.maxX) + layout.hits.map(\.frame.maxX) + layout.slots.map(\.frame.maxX)).max() ?? 0
    }

    @Test(arguments: [CGFloat(392), 1_000, 2_512])
    func everyKindOfRowRunsTheWholeWidthItIsLaidOutAt(width: CGFloat) {
        let words = String(repeating: "Le texte court sur toute la largeur de la conversation. ", count: 120)
        let code = String(repeating: "let value = compute(value) ", count: 120)
        let read = Hubloo_V1_ToolCall.with {
            $0.name = "Read"
            $0.inputJson = #"{"file_path":"src/main.swift"}"#
            $0.status = .succeeded
        }
        let edit = Hubloo_V1_ToolCall.with {
            $0.name = "Edit"
            $0.filePath = "/a.swift"
            $0.diff = "@@ -1,1 +1,1 @@\n-\(code)\n+\(code)\n"
        }
        let agent = AgentEntry(
            id: "ag", name: "Explore", task: "where is the auth?", status: .working, prompt: "", handles: [],
            label: "Explore")
        let rows: [TranscriptRow] = [
            .agentText(id: "text", text: words, followsLive: false),
            .agentText(id: "code", text: "```swift\n\(code)\n```", followsLive: false),
            .tools(id: "tools", entries: [ToolEntry(id: "e", calls: [read])]),
            .file(id: "file", call: edit),
            .agents(id: "agents", entries: [agent]),
            .plan(id: "plan", text: "1. \(words)\n2. Test", followsLive: false),
        ]
        for row in rows {
            let laid = NativeRows.layout(
                row, state: RowState(), in: .background(width: width, readingSize: .medium, zoom: .actualSize))
            let edge = rightEdge(laid)
            // A paragraph wraps short of the end by a word at most; a card runs to it.
            let slack: CGFloat = row.id == "text" ? Size.bubbleIndent : 0.5
            #expect(edge <= width + 0.5 && edge > width - slack, "\(row.id) ends at \(edge) of \(width)")
        }
    }

    @Test func aShortDiffStartsOpenAndALongOneFolded() {
        let short = Hubloo_V1_ToolCall.with {
            $0.name = "Edit"
            $0.filePath = "/a.swift"
            $0.diff = "@@ -1,1 +1,1 @@\n-a\n+b\n"
        }
        let long = Hubloo_V1_ToolCall.with {
            $0.name = "Edit"
            $0.filePath = "/b.swift"
            $0.diff = "@@ -1,60 +1,60 @@\n" + (1...60).map { "+left\($0)" }.joined(separator: "\n")
        }
        let open = layout(.file(id: "f", call: short))
        let folded = layout(.file(id: "g", call: long))
        #expect(open.texts.count > 1)
        // A folded card draws its header alone: its path and its counts.
        #expect(!folded.texts.contains { $0.block.text.string.contains("x1") })
    }
}

/// The batches the background lays out: a new width that comes once a batch of rows away from the
/// view is made, before it runs or while it does, leaves its layouts nothing to stand for, while a
/// batch near the view lands whatever the width.
@Suite struct LayoutBatchTests {
    typealias Controller = TranscriptTableController

    private func batch(_ kind: Controller.BatchKind, madeAt widthChange: Int) -> Controller.Batch {
        let jobs = (0..<8).map { index in
            Controller.Job(
                row: .agentText(id: "t\(index)", text: "Un paragraphe \(index).", followsLive: false), state: RowState()
            )
        }
        return Controller.Batch(
            kind: kind, jobs: jobs, width: 400, readingSize: .medium, zoom: .actualSize, bubbleSpan: .share,
            widthChange: widthChange)
    }

    @Test func aBatchAwayFromTheViewStopsAtANewWidth() {
        let changes = WidthChanges()
        let made = changes.current
        for kind in [Controller.BatchKind.stale, .hidden] {
            #expect(Controller.layOut(batch(kind, madeAt: made), widthChanges: changes)?.count == 8)
        }
        changes.advance()
        for kind in [Controller.BatchKind.stale, .hidden] {
            #expect(Controller.layOut(batch(kind, madeAt: made), widthChanges: changes) == nil, "\(kind)")
        }
    }

    @Test func aBatchNearTheViewLandsAtANewWidth() throws {
        let changes = WidthChanges()
        let made = changes.current
        changes.advance()
        let laid = try #require(Controller.layOut(batch(.near, madeAt: made), widthChanges: changes))
        #expect(laid.count == 8)
        #expect(laid.allSatisfy { $0.width == 400 && $0.height > 0 })
    }
}
