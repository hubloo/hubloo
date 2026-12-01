import Composer
import DesignSystem
import Foundation
import Kit
import Testing

@testable import Chat

@Suite struct TranscriptBuilderTests {
    private func describe(_ rows: [TranscriptRow]) -> [String] {
        rows.compactMap { row in
            switch row {
            case .user(let user): "user:\(user.text)\(user.isConfirmed ? "" : " (pending)")"
            case .agentText(_, let text, let followsLive): "text:\(text)" + (followsLive ? " (live)" : "")
            case .tools(_, let entries):
                "tools:" + entries.map { $0.calls.map(\.name).joined(separator: "+") }.joined(separator: ",")
            case .file(_, let call): "file:\(call.filePath)"
            case .agents(_, let entries): "agents:" + entries.map(\.name).joined(separator: ",")
            case .plan(_, let text, _): "plan:\(PlanOutline(markdown: text).steps.count)"
            case .notice(_, let text): "notice:\(text)"
            case .queued(let message): "queued:\(message.text)"
            case .streaming, .compaction: nil
            }
        }
    }

    @Test func groupsConsecutiveToolsAndMergesTheReads() {
        var builder = ItemBuilder()
        builder.user("go")
        builder.tool("Read", input: #"{"file_path":"a.ts"}"#)
        builder.tool("Read", input: #"{"file_path":"b.ts"}"#)
        builder.tool("Grep", input: #"{"pattern":"x"}"#)
        builder.tool("Edit", input: "{}", filePath: "a.ts", diff: "+x")
        builder.tool("Bash", input: #"{"command":"make"}"#)
        let rows = TranscriptBuilder().rows(for: builder.items)
        #expect(describe(rows) == ["user:go", "tools:Read+Read,Grep", "file:a.ts", "tools:Bash"])
    }

    @Test func hidesTheTasksThePlanToolAndTheToolsOfTheApp() {
        var builder = ItemBuilder()
        builder.tool("TodoWrite", input: "{}")
        builder.tool("mcp__hubloo__set_title", input: "{}")
        builder.tool("ExitPlanMode", input: "{}")
        builder.tool("Bash", input: #"{"command":"ls"}"#)
        #expect(describe(TranscriptBuilder().rows(for: builder.items)) == ["tools:Bash"])
    }

    @Test func groupsConsecutiveSubAgents() {
        var builder = ItemBuilder()
        builder.tool("Agent", input: #"{"subagent_type":"Sécurité","description":"audite"}"#)
        builder.tool("Agent", input: #"{"description":"profile /orders"}"#, status: .running)
        let rows = TranscriptBuilder().rows(for: builder.items)
        #expect(describe(rows) == ["agents:Sécurité,profile /orders"])
        guard case .agents(_, let entries) = rows.first else { return }
        #expect(entries.map(\.status) == [.done, .working])
    }

    @Test func onlyTheLastTextFollowsTheLiveTextThenTheStreamingRowComes() {
        var builder = ItemBuilder()
        builder.text("Avant")
        builder.tool("Bash", input: #"{"command":"ls"}"#)
        builder.text("")
        let rows = TranscriptBuilder().rows(for: builder.items)
        #expect(describe(rows) == ["text:Avant", "tools:Bash", "text: (live)"])
        #expect(rows.last == .streaming)
    }

    @Test func pendingAndQueuedMessagesComeLast() {
        let pending = UserRow(id: "c1", itemID: nil, text: "envoyé")
        let rows = TranscriptBuilder(pending: [pending], queued: [QueuedMessage(text: "après")]).rows(for: [])
        #expect(describe(rows) == ["user:envoyé (pending)", "queued:après"])
    }

    @Test func aSubAgentChatShowsOnlyItsItems() {
        var builder = ItemBuilder()
        builder.text("principal")
        builder.text("du sous-agent")
        var items = builder.items
        items[1].agentID = "tu_x"
        #expect(describe(TranscriptBuilder(agentID: "tu_x").rows(for: items)) == ["text:du sous-agent (live)"])
        #expect(describe(TranscriptBuilder().rows(for: items)) == ["text:principal (live)"])
    }

    @Test func rowsKeepTheIdsOfTheirFirstItem() {
        var builder = ItemBuilder()
        builder.tool("Read", input: "{}")
        builder.tool("Read", input: "{}")
        #expect(TranscriptBuilder().rows(for: builder.items).map(\.id) == ["itm_1", "streaming"])
    }
}

@Suite struct ToolPresentationTests {
    private func entry(
        _ name: String, input: String, output: String = "", status: Hubloo_V1_ToolCallStatus = .succeeded
    )
        -> ToolEntry
    {
        var call = Hubloo_V1_ToolCall()
        call.name = name
        call.inputJson = input
        call.output = output
        call.status = status
        return ToolEntry(id: "e", calls: [call])
    }

    private func reads(_ statuses: [Hubloo_V1_ToolCallStatus]) -> ToolEntry {
        ToolEntry(
            id: "e",
            calls: statuses.enumerated().map { index, status in
                var call = Hubloo_V1_ToolCall()
                call.name = "Read"
                call.inputJson = #"{"file_path":"/r/f\#(index).ts"}"#
                call.status = status
                return call
            })
    }

    @Test func aFailedCommandShowsACrossAfterItsLabel() {
        let row = ToolPresentation.row(for: entry("Bash", input: #"{"command":"npm test\n--ci"}"#, status: .failed))
        #expect(row.result == .failed)
        #expect(row.kind == .command)
        #expect(row.subject == "npm test")
        #expect(row.mono)
    }

    @Test func readsAreNamedByTheirFile() {
        let row = ToolPresentation.row(for: entry("Read", input: #"{"file_path":"/r/src/auth.ts"}"#))
        #expect(row.kind == .read)
        #expect(row.verb == nil)
        #expect(row.subject == "auth.ts")
        #expect(row.result == nil)
        #expect(ToolPresentation.row(for: entry("Read", input: #"{"file_path":"/m.png"}"#)).kind == .image)
    }

    @Test func mergedReadsSayHowManyFilesAreReadThenWereRead() {
        let running = ToolPresentation.row(for: reads([.succeeded, .running]))
        #expect(running.subject == "Lecture de 2 fichiers")
        #expect(running.result == .running)
        let done = ToolPresentation.row(for: reads([.succeeded, .succeeded, .succeeded]))
        #expect(done.subject == "3 fichiers lus")
        #expect(done.result == nil)
    }

    @Test func aFailedReadKeepsItsIconAndShowsACross() {
        let row = ToolPresentation.row(for: reads([.succeeded, .failed]))
        #expect(row.kind == .read)
        #expect(row.result == .failed)
    }

    @Test func searchesCountTheirResults() {
        let row = ToolPresentation.row(for: entry("Grep", input: #"{"pattern":"jwt"}"#, output: "a\nb\n\nc\n"))
        #expect(row.count == "3")
        #expect(ToolPresentation.row(for: entry("Grep", input: "{}", status: .running)).result == .running)
    }

    @Test func theWebShowsOnlyTheQueryOrTheSite() {
        #expect(
            ToolPresentation.row(for: entry("WebSearch", input: #"{"query":"express order"}"#)).subject
                == "express order")
        let fetch = ToolPresentation.row(for: entry("WebFetch", input: #"{"url":"https://expressjs.com/en/guide"}"#))
        #expect(fetch.subject == "expressjs.com")
        #expect(fetch.kind == .webFetch)
    }

    @Test func anMCPToolShowsItsServerThenItsTool() {
        let row = ToolPresentation.row(for: entry("mcp__github__create_pull_request", input: "{}"))
        #expect(row.subject == "github")
        #expect(row.count == "create_pull_request")
        #expect(row.result == .succeeded)
    }

    @Test func anEntryRunsWhileOneOfItsCallsRuns() {
        #expect(reads([.succeeded, .running]).isRunning)
        #expect(!reads([.succeeded, .failed]).isRunning)
    }

    @Test func aLongSearchListsAFewResultsThenTheRest() {
        let output = (1...5).map { "f\($0)" }.joined(separator: "\n")
        #expect(
            ToolPresentation.detail(for: entry("Grep", input: "{}", output: output))
                == .lines(
                    ["f1", "f2", "f3"].map {
                        DetailEntry(text: $0, symbol: .document, value: nil, mono: true)
                    },
                    more: 2))
    }

    @Test func aSkillShowsItsName() {
        let row = ToolPresentation.row(for: entry("Skill", input: #"{"command":"review"}"#))
        #expect(row.kind == .skill)
        #expect(row.verb == "Skill")
        #expect(row.subject == "review")
        #expect(ToolPresentation.row(for: ToolEntry(id: "e", calls: [])).subject == "")
    }

    @Test func readsOpenTheirFilesWithTheLinesRead() {
        let read = entry("Read", input: #"{"file_path":"/r/a.ts"}"#, output: "1\n2\n3\n")
        #expect(ToolPresentation.detail(for: read) == .files([DetailEntry(file: "/r/a.ts", value: "3 lignes")]))
        var call = Hubloo_V1_ToolCall()
        call.name = "Read"
        call.filePath = "/r/b.ts"
        call.inputJson = #"{"file_path":"/elsewhere.ts"}"#
        #expect(
            ToolPresentation.detail(for: ToolEntry(id: "e", calls: [call]))
                == .files([DetailEntry(file: "/r/b.ts", value: nil)]), "the path the service carries comes first")
        let merged = ToolPresentation.detail(for: reads([.succeeded, .succeeded]))
        #expect(merged == .files(["/r/f0.ts", "/r/f1.ts"].map { DetailEntry(file: $0, value: nil) }))
    }

    @Test func aPageOfTheWebOpensItsAddressThenWhatItSaid() {
        let detail = ToolPresentation.detail(
            for: entry("WebFetch", input: #"{"url":"https://a.dev"}"#, output: "titre\n\nrésumé\nfin\nplus"))
        let lines = ["https://a.dev", "titre", "résumé"].map {
            DetailEntry(text: $0, symbol: .globe, value: nil, mono: false)
        }
        #expect(detail == .lines(lines, more: 2))
    }

    @Test func anyOtherToolOpensItsInputAndOutput() {
        let detail = ToolPresentation.detail(for: entry("TodoWrite", input: #"{"todos":[]}"#, output: "ok"))
        #expect(detail == .raw(input: #"{"todos":[]}"#, output: "ok"))
        #expect(ToolPresentation.detail(for: ToolEntry(id: "e", calls: [])) == .raw(input: "", output: ""))
    }

    @Test func aCommandOpensItsWholeOutput() {
        let detail = ToolPresentation.detail(for: entry("Bash", input: #"{"command":"make"}"#, output: "a\n\nb\n"))
        #expect(detail == .output(command: "make", lines: ["a", "", "b"]))
    }
}

@Suite struct ChatHelpersTests {
    @Test func aLongMessageKeepsWhatWasTypedAndPillsThePaste() {
        let text = "Regarde ce log\n\n" + (1...40).map { "line \($0)" }.joined(separator: "\n")
        let pasted = PastedText(text, lineLimit: 12)
        #expect(pasted.lead == "Regarde ce log")
        #expect(pasted.pastedLineCount == 40)
        #expect(PastedText("court", lineLimit: 12).pastedLineCount == nil)
    }

    @Test func markdownIsCutAtTheBlankLinesOutsideFences() {
        let chunks = MarkdownChunks.split("a\nb\n\nc\n```\nx\n\ny\n```\n\n")
        #expect(chunks == ["a\nb", "c\n```\nx\n\ny\n```"])
        #expect(MarkdownChunks.split("~~~~\n```\n\n~~~~\n\nb") == ["~~~~\n```\n\n~~~~", "b"])
    }

    @Test func anIndentedLineAfterABlankOneCarriesOnItsChunk() {
        #expect(MarkdownChunks.split("- a\n\n  suite de a\n\nb") == ["- a\n\n  suite de a", "b"])
    }

    @MainActor
    @Test func theCacheRendersASmallTextOnTheSpotAndKeepsIt() {
        let cache = RenderCache()
        let first = cache.markdown("**a**\n\nb", id: "i")
        #expect(first?.blocks.count == 2)
        #expect(cache.markdown("**a**\n\nb", id: "i") == first)
        #expect(cache.diff("@@ -1 +1 @@\n-a\n+b", path: "a", isNew: false, id: "d").lines.count == 3)
    }

    @MainActor
    @Test func aChunkBeingWrittenIsColoredAndNeverKept() {
        let cache = RenderCache()
        let streaming = cache.markdown("Fait.\n\n```swift\nlet a", id: "i", isStreaming: true)
        guard case .code(let snippet) = streaming?.blocks.last else {
            Issue.record("no code")
            return
        }
        #expect(snippet.spans.map(\.kind) == [.keyword])
        #expect(cache.chunkCount == 1)
        let complete = cache.markdown("Fait.\n\n```swift\nlet a = 1\n```", id: "i")
        guard case .code(let colored) = complete?.blocks.last else { return }
        #expect(colored.spans.map(\.kind) == [.keyword, .number])
        #expect(cache.chunkCount == 2)
    }

    @MainActor
    @Test func aLargeTextBeingWrittenRendersOnTheSpotUntilComplete() {
        let cache = RenderCache()
        let large = String(repeating: "mot ", count: 1_000)
        #expect(cache.markdown(large + "**gr", id: "big", isStreaming: true)?.blocks.count == 1)
        #expect(cache.markdown(large + "**gras**", id: "big", isStreaming: true)?.blocks.count == 1)
        #expect(cache.markdown(large + "**gras**", id: "big")?.blocks.count == 1)
    }

    @MainActor
    @Test func theChunksAMessageNoLongerHoldsAreDropped() {
        let cache = RenderCache()
        _ = cache.markdown("un\n\ndeux", id: "i")
        _ = cache.markdown("un\n\ntrois", id: "i")
        #expect(cache.chunkCount == 2)
    }

    @MainActor
    @Test func aMessageDroppingAChunkLeavesTheSameChunkOfAnotherMessage() {
        let cache = RenderCache()
        _ = cache.markdown("commun\n\nun", id: "i")
        _ = cache.markdown("commun\n\ndeux", id: "j")
        _ = cache.markdown("autre", id: "i")
        #expect(cache.chunkCount == 3)
    }

    @MainActor
    @Test func theCacheRendersALargeTextAwayThenRedraws() async throws {
        let cache = RenderCache()
        let large = String(repeating: "mot ", count: 1_000)
        #expect(cache.markdown(large, id: "big") == nil)
        for _ in 0..<200 where cache.markdown(large, id: "big") == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(cache.markdown(large, id: "big")?.blocks.count == 1)
    }
}

@Suite struct ScrollFollowTests {
    private func metrics(offset: CGFloat, content: CGFloat) -> ScrollMetrics {
        ScrollMetrics(offset: offset, contentHeight: content, containerHeight: 500)
    }

    @Test func aReaderAtTheBottomFollowsTheText() {
        var follow = ScrollFollow()
        #expect(
            follow.scrolled(from: metrics(offset: 500, content: 1_000), to: metrics(offset: 500, content: 1_200))
                == .pinToBottom)
    }

    @Test func aReaderWhoScrolledUpIsNeverMoved() {
        var follow = ScrollFollow()
        _ = follow.scrolled(from: metrics(offset: 500, content: 1_000), to: metrics(offset: 200, content: 1_000))
        #expect(!follow.isPinned)
        #expect(
            follow.scrolled(from: metrics(offset: 200, content: 1_000), to: metrics(offset: 200, content: 1_300))
                == .none)
    }

    @Test func olderRowsLoadedAboveKeepTheReaderInPlace() {
        var follow = ScrollFollow()
        _ = follow.scrolled(from: metrics(offset: 500, content: 1_000), to: metrics(offset: 0, content: 1_000))
        follow.didPrepend()
        #expect(
            follow.scrolled(from: metrics(offset: 0, content: 1_000), to: metrics(offset: 0, content: 1_800))
                == .moveTo(800))
    }

    @Test func aDetailOpenedAtTheBottomGrowsBelowTheRowClicked() {
        var follow = ScrollFollow()
        follow.didToggle()
        #expect(
            follow.scrolled(from: metrics(offset: 500, content: 1_000), to: metrics(offset: 800, content: 1_300))
                == .moveTo(500))
        #expect(!follow.isPinned)
        #expect(
            follow.scrolled(from: metrics(offset: 500, content: 1_300), to: metrics(offset: 500, content: 1_400))
                == .none)
    }

    @Test func aDetailOpenedAboveTheBottomLeavesTheListAlone() {
        var follow = ScrollFollow()
        _ = follow.scrolled(from: metrics(offset: 500, content: 1_000), to: metrics(offset: 100, content: 1_000))
        follow.didToggle()
        #expect(
            follow.scrolled(from: metrics(offset: 100, content: 1_000), to: metrics(offset: 100, content: 1_300))
                == .none)
    }

    @Test func aSmallDetailKeepsTheListPinned() {
        var follow = ScrollFollow()
        follow.didToggle()
        #expect(
            follow.scrolled(from: metrics(offset: 500, content: 1_000), to: metrics(offset: 520, content: 1_020))
                == .moveTo(500))
        #expect(follow.isPinned)
        #expect(
            follow.scrolled(from: metrics(offset: 500, content: 1_020), to: metrics(offset: 500, content: 1_200))
                == .pinToBottom)
    }

    @Test func aDetailClosedAtTheBottomAsksForNoOffsetOutOfRange() {
        var follow = ScrollFollow()
        follow.didToggle()
        #expect(
            follow.scrolled(from: metrics(offset: 800, content: 1_300), to: metrics(offset: 500, content: 1_000))
                == .none)
        #expect(follow.isPinned)
    }

    @Test func aToggleThatChangesNoHeightEndsAtTheNextChange() {
        var follow = ScrollFollow()
        follow.didToggle()
        _ = follow.scrolled(from: metrics(offset: 500, content: 1_000), to: metrics(offset: 500, content: 1_000))
        #expect(
            follow.scrolled(from: metrics(offset: 500, content: 1_000), to: metrics(offset: 500, content: 1_200))
                == .pinToBottom)
    }

    @Test func scrollingBackToTheBottomPinsAgain() {
        var follow = ScrollFollow()
        _ = follow.scrolled(from: metrics(offset: 500, content: 1_000), to: metrics(offset: 100, content: 1_000))
        _ = follow.scrolled(from: metrics(offset: 100, content: 1_000), to: metrics(offset: 470, content: 1_000))
        #expect(follow.isPinned)
    }
}
