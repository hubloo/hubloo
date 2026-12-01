import AppKit
import Composer
import DesignSystem
import FeatureCore
import Foundation
import Kit
import Testing

@testable import Chat

/// The messages agents send each other: the prompt of a sub-agent, in the main chat and at the
/// top of its own, and the cards of SendMessage. The inputs and outputs are shaped as the Claude
/// Agent SDK writes them.
@Suite struct PeerMessageTests {
    private static let prompt = """
        List every caller of `redirectTo` in internal/ and say which pass a next parameter.

        The contract is at https://example.com/docs/redirect, report the file and the line of each.
        """
    private static let agentInput =
        #"{"description":"Find the callers of redirectTo","prompt":"List every caller of `redirectTo` in internal/ and say which pass a next parameter.\n\nThe contract is at https://example.com/docs/redirect, report the file and the line of each.","subagent_type":"Explore"}"#
    private static let agentOutput = """
        Two callers: login.go passes next.
        agentId: a45a20496a42c0c07 (internal ID - do not mention to user. Use SendMessage with to: 'a45a20496a42c0c07', summary: '<5-10 words>' to continue this agent.)
        """
    private static let sendInput =
        #"{"to":"a45a20496a42c0c07","summary":"Check the redirect","message":"Look at **login.go:52** and tell me whether next is escaped."}"#
    private static let sendOutput = """
        {"success":true,"message":"Resumed agent. Its final report follows this JSON, framed by the harness."}

        next is passed through url.QueryEscape: it is escaped.
        """

    private func layout(_ row: TranscriptRow, state: RowState = RowState()) -> RowLayout {
        NativeRows.layout(row, state: state, in: .background(width: 500, readingSize: .medium))
    }

    private func texts(_ layout: RowLayout) -> [String] {
        layout.texts.map(\.block.text.string)
    }

    /// The text a select all of the given rows copies.
    private func copied(_ rows: [String: RowLayout], order: [String]) -> String {
        guard let all = SelectionText.all(rows: order, layout: { rows[$0] }) else { return "" }
        return SelectionText.text(of: all, rows: order, layout: { rows[$0] })
    }

    /// The link a click on the given text of a layout reaches.
    private func link(to text: String, in layout: RowLayout) -> URL? {
        for item in layout.texts {
            let range = (item.block.text.string as NSString).range(of: text)
            guard range.location != NSNotFound, let rect = item.block.rects(for: range).first else { continue }
            return item.block.link(at: CGPoint(x: rect.midX, y: rect.midY))
        }
        return nil
    }

    private var mainItems: [Hubloo_V1_Item] {
        var builder = ItemBuilder()
        builder.user("Who calls redirectTo?")
        builder.tool("Agent", input: Self.agentInput, output: Self.agentOutput)
        return builder.items
    }

    private func message(_ input: String, output: String, name: String = "SendMessage") -> PeerMessage? {
        var builder = ItemBuilder()
        builder.tool(name, input: input, output: output)
        if case .peerMessage(let message) = TranscriptBuilder().rows(for: builder.items).first { return message }
        return nil
    }

    @Test func theSubAgentLineExpandsToItsWholePromptInMarkdown() throws {
        let rows = TranscriptBuilder().rows(for: mainItems)
        let row = try #require(rows.first { if case .agents = $0 { true } else { false } })
        guard case .agents(_, let entries) = row else { return }
        let agent = try #require(entries.first)
        #expect(agent.task == "Find the callers of redirectTo")
        #expect(agent.prompt == Self.prompt)
        #expect(agent.handles == ["a45a20496a42c0c07"])

        let closed = layout(row)
        #expect(!copied([row.id: closed], order: [row.id]).contains("redirectTo"))
        let toggle = RowAction.command(ConversationLayouts.toggleAgentPromptCommand(agent.id))
        #expect(closed.hits.map(\.action) == [.command(ConversationLayouts.openAgentCommand(agent.id)), toggle])
        #expect(closed.hits.last?.isExpanded == false)
        #expect(closed.hits.last?.label == "Prompt of Explore")

        var state = RowState()
        state.openTools[agent.id] = 0
        let open = layout(row, state: state)
        #expect(open.height > closed.height)
        #expect(open.hits.last?.isExpanded == true)
        // The Markdown renders: no backticks, the URL a link a click reaches.
        #expect(texts(open).contains { $0.hasPrefix("List every caller of redirectTo in internal/") })
        #expect(
            link(to: "https://example.com/docs/redirect", in: open) == URL(string: "https://example.com/docs/redirect"))
        // The prompt is copied as any message; the name, the task and the title of its well are labels.
        #expect(
            copied([row.id: open], order: [row.id])
                == Self.prompt.replacingOccurrences(of: "`", with: ""))
    }

    @Test func aSubAgentWithoutAPromptHasNothingToExpand() {
        var builder = ItemBuilder()
        builder.tool("Agent", input: #"{"subagent_type":"Explore"}"#)
        let row = TranscriptBuilder().rows(for: builder.items)[0]
        #expect(layout(row).hits.count == 1)
    }

    @Test func theChatOfASubAgentOpensOnItsPromptFromTheMainAgent() throws {
        var items = mainItems
        var builder = ItemBuilder()
        builder.text("Searching the callers.")
        var sub = builder.items[0]
        sub.id = "itm_sub"
        sub.agentID = "tu_2"
        items.append(sub)
        let rows = TranscriptBuilder(agentID: "tu_2", agentPrompt: Self.prompt).rows(for: items)
        #expect(rows.map(\.id) == ["prompt:tu_2", "itm_sub", "streaming"])
        #expect(rows.first == .agentPrompt(id: "prompt:tu_2", text: Self.prompt))
        #expect(rows.first?.isItem == false)

        let laid = layout(try #require(rows.first))
        #expect(texts(laid).first == "Sent by the main agent")
        #expect(link(to: "https://example.com", in: laid) == URL(string: "https://example.com/docs/redirect"))
        #expect(copied(["p": laid], order: ["p"]) == Self.prompt.replacingOccurrences(of: "`", with: ""))
        // The main chat never shows it.
        #expect(!TranscriptBuilder(agentPrompt: Self.prompt).rows(for: items).contains { $0.id.hasPrefix("prompt:") })
    }

    @Test func aPromptThatCameAsTheFirstMessageOfTheSubAgentShowsOnce() {
        var builder = ItemBuilder()
        builder.user(Self.prompt, imported: true)
        builder.text("Searching the callers.")
        let items = builder.items.map { item -> Hubloo_V1_Item in
            var item = item
            item.agentID = "tu_2"
            return item
        }
        let rows = TranscriptBuilder(agentID: "tu_2", agentPrompt: Self.prompt).rows(for: items)
        #expect(rows.map(\.id) == ["prompt:tu_2", "itm_2", "streaming"])
    }

    @Test func aSendMessageIsACardNamingTheSubAgentWithItsTextAndReply() throws {
        var builder = ItemBuilder()
        builder.user("Who calls redirectTo?")
        builder.tool("Agent", input: Self.agentInput, output: Self.agentOutput)
        builder.tool("SendMessage", input: Self.sendInput, output: Self.sendOutput)
        let rows = TranscriptBuilder().rows(for: builder.items)
        guard case .peerMessage(let message) = rows.first(where: { $0.id == "itm_3" }) else {
            Issue.record("no message")
            return
        }
        #expect(message.recipient == .agent("a45a20496a42c0c07", label: "Find the callers of redirectTo"))
        #expect(message.reply == "next is passed through url.QueryEscape: it is escaped.")
        #expect(message.failure == nil)
        #expect(message.status == .done)

        let laid = layout(.peerMessage(message))
        #expect(
            texts(laid) == [
                "To Find the callers of redirectTo", "Look at login.go:52 and tell me whether next is escaped.",
                "Reply from Find the callers of redirectTo", "next is passed through url.QueryEscape: it is escaped.",
            ])
        #expect(laid.hits.isEmpty)
        // Selected and copied with the rows around it, without its headers.
        let text = layout(.agentText(id: "t", text: "Asking the reviewer.", followsLive: false))
        #expect(
            copied(["t": text, "m": laid], order: ["t", "m"])
                == "Asking the reviewer.\n\nLook at login.go:52 and tell me whether next is escaped.\n\n"
                + "next is passed through url.QueryEscape: it is escaped.")
    }

    @Test func aRecipientNamesTheMainAgentOrHidesAnIdItCannotName() throws {
        let toMain = try #require(message(#"{"to":"main","message":"Done."}"#, output: ""))
        #expect(texts(layout(.peerMessage(toMain))).first == "To the main agent")
        let unknown = try #require(message(#"{"to":"a0ddb0154aaa450e1","message":"Go on."}"#, output: ""))
        #expect(texts(layout(.peerMessage(unknown))).first == "To a sub-agent")
        let named = try #require(message(#"{"to":"reviewer","message":"Go on."}"#, output: ""))
        #expect(texts(layout(.peerMessage(named))).first == "To reviewer")
        // An input that cannot be read names no one, and certainly not the main agent.
        let broken = try #require(message(#"{"to":"#, output: ""))
        #expect(broken.recipient == .unknown)
        #expect(texts(layout(.peerMessage(broken))).first == "To an agent")
    }

    @Test func aMessageTheSDKCouldNotDeliverShowsAsFailedWithItsReason() throws {
        let reason = "Agent a45a20496a42c0c07 could not be resumed: its worktree no longer exists."
        let failed = try #require(
            message(Self.sendInput, output: #"{"success":false,"message":"\#(reason)"}"#))
        #expect(failed.status == .failed)
        #expect(failed.failure == reason)
        #expect(failed.reply == nil)
        let laid = layout(.peerMessage(failed))
        #expect(texts(laid).suffix(2) == ["Not delivered", reason])

        let handback = try #require(
            message(
                #"{"message":"Two callers."}"#,
                output: #"{"success":false,"message":"Nothing was sent. Write your report as plain text instead."}"#,
                name: "SubagentHandback"))
        #expect(handback.recipient == .mainAgent)
        #expect(handback.status == .failed)
        #expect(handback.failure == "Nothing was sent. Write your report as plain text instead.")
    }

    @Test func readsTheOutcomesTheSDKWrites() {
        let delivered = #"{"success":true,"message":"Message sent to reviewer's inbox"}"#
        #expect(PeerOutcome(output: delivered, status: .succeeded) == PeerOutcome())
        #expect(PeerOutcome(output: "", status: .running) == PeerOutcome())
        #expect(PeerOutcome(output: "Plain answer.", status: .succeeded) == PeerOutcome(reply: "Plain answer."))
        // A version that puts the report in the message of the JSON.
        let inline = #"{"success":true,"message":"Resumed agent reviewer. Result:\nIt is escaped."}"#
        #expect(PeerOutcome(output: inline, status: .succeeded) == PeerOutcome(reply: "It is escaped."))
        // An agent that could not be resumed: not delivered, its last report read from its transcript.
        let stored =
            #"{"success":true,"message":"Agent reviewer was not resumed, and your message was not delivered. A further message to it will try to resume the agent. Its final report, read from its saved transcript:\nIt is escaped."}"#
        #expect(
            PeerOutcome(output: stored, status: .succeeded)
                == PeerOutcome(
                    reply: "It is escaped.",
                    failure: "Agent reviewer was not resumed, and your message was not delivered."))
    }

    @Test func aRequestOfATeamReadsAsWhatItAsksOrAnswers() throws {
        let request = try #require(
            message(#"{"to":"reviewer","message":{"type":"shutdown_request","reason":"done"}}"#, output: ""))
        #expect(request.text == "Shutdown requested\n\ndone")
        let approved = try #require(
            message(
                #"{"to":"main","message":{"type":"shutdown_response","request_id":"r1","approve":true}}"#, output: ""))
        #expect(approved.text == "Shutdown approved")
        let denied = try #require(
            message(
                #"{"to":"main","message":{"type":"shutdown_response","request_id":"r1","approve":false,"reason":"still busy"}}"#,
                output: ""))
        #expect(denied.text == "Shutdown denied\n\nstill busy")
    }

    @Test func aSubAgentChatNamesItsSiblingsFromTheAgentsOfTheSession() {
        var builder = ItemBuilder()
        builder.tool("SendMessage", input: Self.sendInput, output: "")
        var item = builder.items[0]
        item.agentID = "tu_9"
        let directory = TranscriptBuilder.directory(of: TranscriptBuilder.agents(in: mainItems).values)
        let rows = TranscriptBuilder(agentID: "tu_9", agentDirectory: directory).rows(for: [item])
        guard case .peerMessage(let message) = rows.first else {
            Issue.record("no message")
            return
        }
        #expect(message.recipient == .agent("a45a20496a42c0c07", label: "Find the callers of redirectTo"))
    }

    @Test func messagesNameTheirAgentsAsTheRowsAreBuiltAgainForTheItemsThatCome() throws {
        let builder = TranscriptBuilder()
        func key(_ items: [Hubloo_V1_Item]) -> RowsKey {
            RowsKey(items: items, agentID: "", pending: [], queued: [], agentPrompt: "", agentDirectory: [:])
        }
        func recipients(_ rows: [TranscriptRow]) -> [PeerRecipient] {
            rows.compactMap { if case .peerMessage(let message) = $0 { message.recipient } else { nil } }
        }
        // A message sent before the call that names its agent came back.
        var builder1 = ItemBuilder()
        builder1.user("Go.")
        builder1.tool("SendMessage", input: Self.sendInput, output: "")
        builder1.user("And?")
        var items = builder1.items
        let first = builder.assemble(items[...])
        #expect(first.unresolved == [1])
        let cache = RowsCache(key: key(items), rows: builder.finish(first), assembled: first, builder: builder)
        var more = ItemBuilder()
        more.tool("Agent", input: Self.agentInput, output: Self.agentOutput)
        var agent = more.items[0]
        agent.id = "itm_agent"
        items.append(agent)
        let reassembled = try #require(cache.reassembled(for: key(items), with: builder))
        #expect(reassembled.unresolved == [1])
        let label = PeerRecipient.agent("a45a20496a42c0c07", label: "Find the callers of redirectTo")
        #expect(recipients(builder.finish(reassembled)) == [label])
        // A message after the agent is named as it is assembled: nothing is left to look up.
        var after = ItemBuilder()
        after.tool("SendMessage", input: Self.sendInput, output: "")
        var message = after.items[0]
        message.id = "itm_after"
        items.append(message)
        let next = try #require(
            RowsCache(key: key(Array(items.dropLast())), rows: [], assembled: reassembled, builder: builder)
                .reassembled(for: key(items), with: builder))
        #expect(next.unresolved == [1])
        #expect(recipients(builder.finish(next)) == [label, label])
    }
}
