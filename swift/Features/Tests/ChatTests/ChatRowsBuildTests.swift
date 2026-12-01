import Composer
import FeatureCore
import FeatureTesting
import Foundation
import Testing

@testable import Chat
@testable import Kit

/// The rows built again from the items that changed alone are always those of the whole
/// conversation, whatever comes: texts, tools joining a group, files, messages of the user, a tool
/// that finishes long after it started, a page before the others.
@MainActor
@Suite struct ChatRowsBuildTests {
    private func store(with items: [Hubloo_V1_Item]) -> Store {
        let session = PreviewFixtures.session("ses_1", "Auth", cwd: "/repo", state: .working)
        return Store(
            snapshot: StoreSnapshot(
                machines: ["m": .init(sessions: [session], items: ["ses_1": items], itemScopes: ["ses_1": .main])]),
            flushInterval: .zero)
    }

    private func item(_ number: Int, _ fill: (inout Hubloo_V1_Item) -> Void) -> Hubloo_V1_Item {
        var item = Hubloo_V1_Item()
        item.id = "itm_\(number)"
        item.sessionID = "ses_1"
        item.position = Int64(number)
        fill(&item)
        return item
    }

    private func tool(_ number: Int, name: String = "Bash", status: Hubloo_V1_ToolCallStatus = .running)
        -> Hubloo_V1_Item
    {
        item(number) {
            $0.toolCall = .with {
                $0.name = name
                $0.toolUseID = "toolu_\(number)"
                $0.inputJson = name == "Edit" ? #"{"file_path":"/src/a.swift"}"# : #"{"command":"ls"}"#
                $0.status = status
            }
        }
    }

    private func text(_ number: Int) -> Hubloo_V1_Item {
        item(number) { $0.agentText = .with { $0.text = "Texte \(number)" } }
    }

    private func message(_ number: Int) -> Hubloo_V1_Item {
        item(number) { $0.userMessage = .with { $0.text = "Message \(number)" } }
    }

    private func expectWhole(_ model: ChatModel, _ store: Store, _ step: String) {
        let whole = TranscriptBuilder().rows(for: store.items(for: "ses_1", scope: .main) ?? [])
        #expect(model.rows == whole, "\(step)")
    }

    @Test func theRowsBuiltItemByItemAreThoseOfTheWholeConversation() {
        let store = store(with: (100..<140).map { $0 % 7 == 0 ? message($0) : $0 % 3 == 0 ? text($0) : tool($0) })
        let model = ChatModel(sessionID: "ses_1", store: store, outbox: ComposerOutbox(), commands: NoCommands())
        expectWhole(model, store, "opened")
        var number = 140
        for round in 0..<30 {
            switch round % 6 {
            case 0: store.apply(text(number))
            case 1: store.apply(tool(number))
            case 2: store.apply(tool(number, name: "Edit"))
            case 3: store.apply(message(number))
            case 4:
                // A tool started rows ago finishes: an item before the last that closes the groups.
                store.apply(tool(number - 4, status: .succeeded))
            default: store.apply(tool(number))
            }
            number += 1
            expectWhole(model, store, "round \(round)")
        }
        // A tool of the first items finishes, far before the last text.
        store.apply(tool(101, status: .failed))
        expectWhole(model, store, "an old tool finished")
    }

    @Test func theRowsKeepTheirFirstRowsOnlyWhenTheyStayTheSame() {
        let store = store(with: (100..<160).map { $0 % 5 == 0 ? text($0) : tool($0) })
        let model = ChatModel(sessionID: "ses_1", store: store, outbox: ComposerOutbox(), commands: NoCommands())
        let before = model.rows
        let revision = model.rowsBuilder.revision
        store.apply(text(160))
        let after = model.rows
        let kept = model.rowsBuilder.keptRows(since: revision) ?? 0
        #expect(kept > 0)
        #expect(Array(before[..<kept]) == Array(after[..<kept]), "the rows said kept are the same")
        // The text that followed the live text no longer does: it is not among the rows kept.
        if let live = before.firstIndex(where: \.followsLiveText) { #expect(kept <= live) }
    }
}

extension RowsCache {
    /// The cache of rows assembled from items that stand in for a list the store does not hold.
    static func built(_ items: [Hubloo_V1_Item], _ assembled: AssembledRows, builder: TranscriptBuilder) -> RowsCache {
        RowsCache(
            key: key(items, builder: builder), items: items, rows: builder.finish(assembled), assembled: assembled,
            offset: 0, builder: builder, previous: nil, change: nil)
    }

    /// The rows of items assembled again from those kept, compared item by item.
    func reassembled(_ items: [Hubloo_V1_Item], builder: TranscriptBuilder) -> AssembledRows? {
        var cache = self
        return cache.reassembled(items, key: Self.key(items, builder: builder), change: nil, builder: builder)?
            .assembled
    }

    private static func key(_ items: [Hubloo_V1_Item], builder: TranscriptBuilder) -> RowsKey {
        RowsKey(
            revision: nil, items: items, agentID: builder.agentID, pending: [], queued: [],
            agentPrompt: builder.agentPrompt, agentDirectory: builder.agentDirectory)
    }
}
