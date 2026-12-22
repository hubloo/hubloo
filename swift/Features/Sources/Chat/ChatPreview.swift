import Composer
import DesignSystem
import FeatureCore
import Kit
import SwiftUI

#Preview("Light") {
    ChatScreen(sessionID: ChatPreviewData.sessionID, store: ChatPreviewData.store())
        .frame(width: Size.chat, height: Size.windowHeight)
        .previewEnvironment(.light)
}

#Preview("Dark") {
    ChatScreen(sessionID: ChatPreviewData.sessionID, store: ChatPreviewData.store())
        .frame(width: Size.chat, height: Size.windowHeight)
        .previewEnvironment(.dark)
}

/// A conversation for the previews of the chat, with each kind of row.
@MainActor
enum ChatPreviewData {
    nonisolated static let sessionID = "ses_preview"

    static func store() -> Store {
        var session = PreviewFixtures.session(sessionID, "Auth in a middleware", cwd: "/repo/api", state: .working)
        session.settings.model = "claude-opus-5-5"
        session.settings.effort = "high"
        session.settings.permissionMode = "auto"
        return Store(
            snapshot: StoreSnapshot(machines: [
                PreviewFixtures.machineID: .init(sessions: [session], items: [sessionID: items()])
            ]))
    }

    private static func items() -> [Hubloo_V1_Item] {
        var builder = ItemBuilder()
        builder.user("Move the route auth into a middleware and add the tests")
        builder.text("First I look at how the auth works **today**.")
        builder.tool("Read", input: #"{"file_path":"src/routes/users.ts"}"#, output: "1\n2\n3")
        builder.tool("Read", input: #"{"file_path":"src/lib/jwt.ts"}"#, output: "1\n2")
        builder.tool("Grep", input: #"{"pattern":"authenticate"}"#, output: "src/routes/users.ts:12\nsrc/lib/jwt.ts:3")
        builder.tool(
            "Agent", input: #"{"subagent_type":"Explore","description":"where is jwt used?"}"#, status: .succeeded)
        builder.tool(
            "Edit", input: "{}", filePath: "src/middleware/auth.ts",
            diff:
                "@@ -10,2 +10,3 @@\n import { verify } from \"../lib/jwt\"\n-// TODO\n+export const requireAuth = () => {}\n+// done"
        )
        builder.tool("Bash", input: #"{"command":"npm run build"}"#, output: "error TS2304", status: .failed)
        builder.tool("Bash", input: #"{"command":"npm test -- auth"}"#, output: "Tests: 12 passed", status: .succeeded)
        builder.text("Done:\n```ts\nrouter.use(requireAuth)\n```")
        builder.plan("1. Add `express-rate-limit`\n2. Limit /login\n3. Test the edge case")
        return builder.items
    }
}

/// ItemBuilder writes the items of a preview, one position after the other.
struct ItemBuilder {
    private(set) var items: [Hubloo_V1_Item] = []

    private mutating func append(_ content: Hubloo_V1_Item.OneOf_Content) {
        var item = Hubloo_V1_Item()
        item.id = "itm_\(items.count + 1)"
        item.sessionID = ChatPreviewData.sessionID
        item.position = Int64(items.count + 1)
        item.content = content
        items.append(item)
    }

    /// user writes a message of the user, with the previews of its images; an imported one has no
    /// identifier of the app, a queued one waits in the queue of the agent.
    mutating func user(_ text: String, imported: Bool = false, queued: Bool = false, previews: [Data] = []) {
        var message = Hubloo_V1_UserMessage()
        message.text = text
        message.queued = queued
        message.images = previews.map { data in
            var preview = Hubloo_V1_ImagePreview()
            preview.mediaType = "image/jpeg"
            preview.data = data
            return preview
        }
        if !imported { message.clientMessageID = "msg_\(items.count + 1)" }
        append(.userMessage(message))
    }

    /// received writes a message the agent of the session sessionID sent in place of the user, or the
    /// service when it is empty; a queued one waits in the queue of the agent, a hidden one is for the
    /// agent alone.
    mutating func received(
        _ text: String, from name: String, sessionID: String = "", queued: Bool = false, hidden: Bool = false
    ) {
        var message = Hubloo_V1_UserMessage()
        message.text = text
        message.queued = queued
        message.hidden = hidden
        message.clientMessageID = "msg_\(items.count + 1)"
        message.sender.sessionID = sessionID
        message.sender.name = name
        append(.userMessage(message))
    }

    mutating func text(_ text: String) {
        var agentText = Hubloo_V1_AgentText()
        agentText.text = text
        append(.agentText(agentText))
    }

    /// compaction writes the notice of a compaction of the conversation, with its summary, made
    /// while the agent was idle or not.
    mutating func compaction(summary: String, idle: Bool = false) {
        var notice = Hubloo_V1_Notice()
        notice.kind = .compacted
        notice.summary = summary
        notice.idle = idle
        append(.notice(notice))
    }

    mutating func plan(_ text: String) {
        var plan = Hubloo_V1_Plan()
        plan.text = text
        append(.plan(plan))
    }

    /// card writes a card the agent shows.
    mutating func card(_ card: Hubloo_V1_Card) {
        append(.card(card))
    }

    /// cardAction writes the message the user sent by clicking the button actionID of the card
    /// cardID: text is the sentence the agent was given; a queued one waits in the queue of the
    /// agent.
    mutating func cardAction(_ text: String, cardID: String, actionID: String, queued: Bool = false) {
        var message = Hubloo_V1_UserMessage()
        message.text = text
        message.queued = queued
        message.clientMessageID = "msg_\(items.count + 1)"
        message.cardAction.cardID = cardID
        message.cardAction.actionID = actionID
        append(.userMessage(message))
    }

    mutating func tool(
        _ name: String, input: String, output: String = "", filePath: String = "", diff: String = "",
        status: Hubloo_V1_ToolCallStatus = .succeeded
    ) {
        var call = Hubloo_V1_ToolCall()
        call.toolUseID = "tu_\(items.count + 1)"
        call.name = name
        call.inputJson = input
        call.output = output
        call.filePath = filePath
        call.diff = diff
        call.status = status
        append(.toolCall(call))
    }
}
