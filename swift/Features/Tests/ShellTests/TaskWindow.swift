import AppKit
import Chat
import DesignSystem
import FeatureCore
import FeatureTesting
import Inspector
import Kit
import SwiftUI
import Testing

@testable import Shell

/// TaskWindow is the main window on the tasks of a service, off every screen and never ordered in,
/// which says it takes the keys as the window in front does.
@MainActor final class TaskWindow {
    let transport = FakeTransport()
    let stream = ScriptedStreamTransport()
    let store: Store
    let navigation = Navigation()
    let settings = PreviewFixtures.settingsModel()
    let window: NSWindow
    /// storage keeps the widths of the columns, those of this window alone.
    let storage: UserDefaults
    private let storageName = "hubloo.tests.task-window.\(UUID().uuidString)"
    private let host: NSView
    private let probe = ColumnProbe()

    private final class KeyWindow: OffscreenWindow {
        override var isKeyWindow: Bool { true }
        override var canBecomeKey: Bool { true }
    }

    init(
        sessions: [Hubloo_V1_Session] = [], width: CGFloat = 1300, inspectorWidth: Double? = nil,
        message: String? = nil, executed: Bool = false
    ) async {
        storage = UserDefaults(suiteName: storageName) ?? .standard
        if let inspectorWidth { storage.set(inspectorWidth, forKey: "hubloo.window.inspectorWidth") }
        let machineID = PreviewFixtures.machineID
        let tasks = Self.tasks(executed: executed)
        transport.on(
            "GET", "/v1/spaces", answer: Hubloo_V1_ListSpacesResponse.with { $0.spaces = [.with { $0.id = "spc_1" }] })
        transport.on("GET", "/v1/spaces/spc_1/tasks", answer: Hubloo_V1_ListTasksResponse.with { $0.tasks = tasks })
        for task in tasks {
            transport.on("GET", "/v1/tasks/\(task.id)", answer: Hubloo_V1_GetTaskResponse.with { $0.task = task })
        }
        transport.on("GET", "/v1/machine", answer: Hubloo_V1_GetMachineResponse.with { $0.machine.id = machineID })
        transport.on("GET", "/v1/sessions", answer: Hubloo_V1_ListSessionsResponse.with { $0.sessions = sessions })
        let store = Self.store(holding: sessions, message: message, answering: transport)
        self.store = store
        // The machine is live: a session starts only on such a one.
        await store.connect(
            machine: machineID, client: ServiceClient(transport: LocalFakeTransport(transport)), transport: stream)
        store.followTasks(of: machineID)
        await eventually("the tasks") {
            store.tasks.tree(of: "spc_1") != nil && store.connectionState(of: machineID) == .live
        }
        // The scripted stream names no machine: the settings do, for the new sessions to offer it.
        try? settings.update {
            $0.machines = [
                MachineEntry(
                    id: machineID, name: "Mac", transport: .localSocket(path: "/tmp/hubloo"), importOffered: true)
            ]
        }
        navigation.tasks.isShown = true
        navigation.tasks.openSpace("spc_1")
        window = KeyWindow(size: CGSize(width: width, height: 800))
        let probe = probe
        host = NSHostingView(
            rootView: HublooWindow(secrets: InMemorySecretStore()) { id in
                ChatScreen(sessionID: id, store: store)
                    .onGeometryChange(for: CGFloat.self, of: \.size.width) { probe.chats[id] = $0 }
            } inspector: { id in
                InspectorScreen(sessionID: id, store: store)
                    .onGeometryChange(for: CGFloat.self, of: \.size.width) { probe.inspector = $0 }
            }
            .overlayPreferenceValue(LayoutMarks.self) { anchors in
                Color.clear.onGeometryChange(for: [LayoutMark: CGRect].self) { proxy in
                    anchors.mapValues { proxy[$0] }
                } action: {
                    probe.marks = $0
                }
            }
            .previewEnvironment(.light, store: store, settings: settings, navigation: navigation)
            .defaultAppStorage(storage))
        window.contentView = host
    }

    deinit { UserDefaults.standard.removePersistentDomain(forName: storageName) }

    /// The task "share" and the one under it, "dev", in a folder.
    private static let tasks: [Hubloo_V1_Task] = [("share", ""), ("dev", "share")].map { id, parent in
        .with {
            $0.id = id
            $0.title = "Title \(id)"
            $0.spaceID = "spc_1"
            $0.parentID = parent
            if id == "dev" {
                $0.folders = [
                    .with {
                        $0.name = "app"
                        $0.path = "/dev/app"
                    }
                ]
            }
        }
    }

    /// The same tasks, agents doing the sub-task of "share" when it is executed.
    private static func tasks(executed: Bool) -> [Hubloo_V1_Task] {
        tasks.map { task in
            var task = task
            if executed, task.id == "share" { task.execution.mode = .agents }
            return task
        }
    }

    /// A store holding sessions, each with message when there is one, as transport answers for them.
    private static func store(
        holding sessions: [Hubloo_V1_Session], message: String?, answering transport: FakeTransport
    ) -> Store {
        var held: [String: [Hubloo_V1_Item]] = [:]
        for session in sessions {
            guard let message else { break }
            let item = Hubloo_V1_Item.with {
                $0.id = "itm_\(session.id)"
                $0.sessionID = session.id
                $0.position = 1
                $0.userMessage.text = message
            }
            held[session.id] = [item]
            transport.on(
                "GET", "/v1/sessions/\(session.id)/items",
                answer: Hubloo_V1_ListItemsResponse.with { $0.items = [item] })
        }
        return Store(
            snapshot: StoreSnapshot(machines: [
                PreviewFixtures.machineID: .init(
                    sessions: sessions, items: held, itemScopes: held.mapValues { _ in .main })
            ]))
    }

    /// How wide the last column is: the small chat of the session "small", its card and the gap after
    /// it, while the tasks show, the inspector otherwise.
    var lastColumn: CGFloat? {
        navigation.tasks.isShown ? probe.chats["small"].map { $0 + ShellLayout.gutter } : probe.inspector
    }

    /// Where the text of the only composer of the window stands.
    var fieldFrame: CGRect? { fields.first.map { $0.convert($0.bounds, to: nil) } }

    /// What the rows of the conversation in view say, those that say something.
    var rows: [String] {
        views { $0 as? RowCanvas }.filter { !$0.isHidden }
            .sorted { $0.frame.minY < $1.frame.minY }
            .compactMap { $0.rowLayout.texts.first?.block.text.string }
    }

    /// Where the window lays the views marked, from its top.
    var marks: [LayoutMark: CGRect] { probe.marks }

    /// The texts of the composers of the window.
    var fields: [InputTextView] { views { $0 as? InputTextView } }

    /// How many conversations the window shows.
    var conversations: Int {
        views { String(describing: type(of: $0)) == "TranscriptDocument" ? $0 : nil }.count
    }

    /// The sessions the window asked the service for.
    var created: [Hubloo_V1_CreateSessionRequest] {
        transport.requests.filter { $0.method == "POST" && $0.path == "/v1/sessions" }
            .compactMap { try? Hubloo_V1_CreateSessionRequest(serializedBytes: $0.body) }
    }

    /// The bubble of the message of the user in the conversation the window shows, and the width of its
    /// row, once laid out at the width of its view.
    var bubble: (frame: CGRect, row: CGFloat)? {
        let canvases = views { $0 as? RowCanvas }.filter { !$0.isHidden }
        for canvas in canvases where canvas.rowLayout.width + Spacing.chatSide * 2 == canvas.superview?.frame.width {
            for case .bubble(let frame, _) in canvas.rowLayout.items { return (frame, canvas.rowLayout.width) }
        }
        return nil
    }

    private func views<Found>(_ match: (NSView) -> Found?) -> [Found] {
        func find(_ view: NSView) -> [Found] { match(view).map { [$0] } ?? view.subviews.flatMap(find) }
        return find(host)
    }

    /// Types text in the only composer of the window.
    func write(_ text: String) throws {
        let field = try #require(fields.first)
        window.makeFirstResponder(field)
        field.insertText(text, replacementRange: field.selectedRange())
        host.layoutSubtreeIfNeeded()
    }

    /// Presses Escape in the only composer of the window.
    func escape() throws {
        try #require(fields.first).doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    }

    /// Types text in the only composer of the window, then sends it as Return does.
    func send(_ text: String) throws {
        try write(text)
        let field = try #require(fields.first)
        field.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    }

    /// Lays the window out a few more passes, and checks that kept stays true all along.
    func holds(_ kept: (TaskWindow) -> Bool) async throws {
        for _ in 0..<20 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
            try #require(kept(self))
        }
    }

    /// Lays the window out, the tasks of the main actor running between the passes as in the app,
    /// until done says so.
    func settle(until done: (TaskWindow) -> Bool) async throws {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(10))
        await eventually("the window to settle") {
            if done(self) { return true }
            host.layoutSubtreeIfNeeded()
            return false
        }
        try #require(done(self))
    }
}

/// ColumnProbe receives the widths the window lays its chats, by their session, and its inspector at,
/// and where it lays the views marked.
@MainActor private final class ColumnProbe {
    var chats: [String: CGFloat] = [:]
    var inspector: CGFloat?
    var marks: [LayoutMark: CGRect] = [:]
}
