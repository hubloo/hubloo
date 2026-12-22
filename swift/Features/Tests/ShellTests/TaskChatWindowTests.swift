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

private func session(_ id: String, _ role: Hubloo_V1_TaskRole = .unspecified, of taskID: String = "")
    -> Hubloo_V1_Session
{
    var session = PreviewFixtures.session(id, "Title \(id)", cwd: "/dev/api", state: .done)
    session.taskID = taskID
    session.taskRole = role
    return session
}

/// The small chat beside the page of a task and the new chat of a task, in the main window. SwiftUI
/// edits the fields of all its windows with one field editor: these tests run one at a time.
@MainActor @Suite(.serialized) struct TaskChatWindowTests {
    @Test func thePageKeepsTheKeysUntilTheUserWritesInTheSmallChat() async throws {
        let app = await TaskWindow()
        app.navigation.tasks.open("dev")
        try await app.settle { $0.fields.count == 1 }
        try await app.holds { $0.window.firstResponder as? InputTextView == nil }
        #expect(app.navigation.tasks.place == .task("dev"))
    }

    @Test func theFirstMessageMakesTheSmallChatOfTheTask() async throws {
        let app = await TaskWindow()
        app.transport.on(
            "POST", "/v1/sessions", answer: Hubloo_V1_CreateSessionResponse.with { $0.session.id = "small" })
        app.navigation.tasks.open("dev")
        try await app.settle { $0.fields.count == 1 }

        try app.send("Shorten the description")

        try await app.settle { $0.created.count == 1 }
        let request = try #require(app.created.first)
        #expect(request.taskID == "dev")
        #expect(request.taskRole == .panel)
        #expect(request.cwd == "/dev/app", "the first folder of the task")
        #expect(request.settings.hasWorksite)
        #expect(request.settings.worksite.isEmpty)
        #expect(app.navigation.tasks.place == .task("dev"), "the page stays")
        #expect(app.navigation.tasks.isShown)
        app.stream.connection.pushSession(session("small", .panel, of: "dev"), seq: 1)
        try await app.settle { $0.conversations == 1 }
        #expect(app.settings.settings.folders.folders.isEmpty, "it brings no folder into the list of the user")
        #expect(app.store.sessions().isEmpty, "no list shows it")
    }

    @Test func whatIsWrittenInTheSmallChatWaitsForItsPage() async throws {
        let app = await TaskWindow()
        app.navigation.tasks.open("dev")
        try await app.settle { $0.fields.count == 1 }
        try app.write("Half a thought")
        try await app.settle { $0.fields.first?.string == "Half a thought" }

        app.navigation.tasks.openIntention(of: "dev")
        try await app.settle { $0.fields.isEmpty }
        app.navigation.tasks.open("share")
        try await app.settle { $0.fields.first?.string == "" }
        app.navigation.tasks.open("dev")

        try await app.settle { $0.fields.first?.string == "Half a thought" }
    }

    @Test func theSmallChatOfAnotherTaskNeverShows() async throws {
        let app = await TaskWindow(sessions: [session("small", .panel, of: "dev"), session("s1")])
        app.navigation.tasks.open("dev")
        try await app.settle { $0.conversations == 1 }
        app.navigation.tasks.open("share")
        try await app.settle { $0.conversations == 0 && $0.fields.count == 1 }
        app.navigation.toggleInspector()
        try await app.settle { $0.fields.isEmpty }
        app.navigation.open("s1")
        try await app.settle { $0.conversations == 1 }
        #expect(app.navigation.isInspectorShown, "the inspector of the chats is another choice")
    }

    @Test func theSmallChatAndTheInspectorEachKeepTheirWidth() async throws {
        let app = await TaskWindow(
            sessions: [session("small", .panel, of: "dev"), session("s1")], inspectorWidth: 300)
        app.navigation.tasks.open("dev")
        try await app.settle { $0.lastColumn == ColumnLayout.taskChatDefault }
        app.navigation.open("s1")
        try await app.settle { $0.lastColumn == 300 }

        app.storage.set(520, forKey: "hubloo.window.taskChatWidth")
        try await app.holds { $0.lastColumn == 300 }
        app.navigation.tasks.isShown = true

        try await app.settle { $0.lastColumn == 520 }
    }

    @Test func aMessageTakesTheWholeWidthOfTheSmallChatAlone() async throws {
        let app = await TaskWindow(sessions: [session("small", .panel, of: "dev"), session("s1")], message: Self.long)
        app.navigation.tasks.open("dev")
        try await app.settle { $0.bubble != nil }
        let small = try #require(app.bubble)
        #expect(small.frame.width <= small.row + 0.5)
        #expect(small.frame.width > Size.bubble(in: small.row) + 0.5, "no gap is kept on its left: \(small)")

        app.navigation.open("s1")
        try await app.settle { $0.bubble.map { $0.row != small.row } == true }
        let chat = try #require(app.bubble)
        #expect(chat.frame.width <= Size.bubble(in: chat.row) + 0.5, "a chat of the centre keeps it: \(chat)")
    }

    /// A message of the user of several lines.
    private static let long = String(repeating: "Say what the page does before how it does it. ", count: 12)

    @Test func aWindowWithoutRoomForTheSmallChatLeavesItToThePage() async throws {
        let app = await TaskWindow(sessions: [session("s1")], width: 960)
        app.navigation.tasks.open("dev")
        try await app.holds { $0.fields.isEmpty }
        #expect(app.navigation.isSideColumnShown, "the user did not hide it")
        app.navigation.open("s1")
        try await app.settle { $0.lastColumn != nil }
    }

    @Test func aNewChatOfATaskIsTheNewSessionForIt() async throws {
        let app = await TaskWindow()
        app.transport.on(
            "POST", "/v1/sessions", answer: Hubloo_V1_CreateSessionResponse.with { $0.session.id = "chat" })
        app.navigation.tasks.open("dev")
        app.navigation.startNewSession(for: TaskChat.new(of: "dev", in: app.store.tasks))
        try await app.settle { $0.window.firstResponder is InputTextView }

        try app.send("Cut it in two")

        try await app.settle { $0.created.count == 1 }
        let request = try #require(app.created.first)
        #expect(request.taskID == "dev")
        #expect(request.taskRole == .chat)
        #expect(request.cwd == "/dev/app")
        #expect(!request.settings.hasWorksite, "where any session of the folder would work")
        app.stream.connection.pushSession(session("chat", .chat, of: "dev"), seq: 1)
        try await app.settle { $0.navigation.selectedSessionID == "chat" && $0.conversations == 1 }
        #expect(app.navigation.newSessionTask == nil)
    }

    @Test func escapeInAChatOpenedFromATaskComesBackToIt() async throws {
        let app = await TaskWindow(sessions: [session("chat", .worker, of: "dev")])
        app.navigation.tasks.open("share")
        app.navigation.openFromTasks("chat")
        try await app.settle { $0.window.firstResponder is InputTextView }

        try app.write("Half a thought")
        try app.escape()
        try await Task.sleep(for: .milliseconds(600))
        try await app.holds { !$0.navigation.tasks.isShown }
        let field = try #require(app.fields.first)
        #expect(field.string == "Half a thought", "what is written keeps the reader in the chat")
        field.insertText("", replacementRange: NSRange(location: 0, length: field.string.utf16.count))
        try app.escape()

        try await app.settle { $0.navigation.tasks.isShown }
        #expect(app.navigation.tasks.place == .task("share"))
    }
}

@Suite struct TaskChatToggleTests {
    @Test func theButtonNamesTheColumnItHides() {
        #expect(InspectorToggle.help(isShown: true, isTaskChat: true) == "Hide chat (⌥⌘I)")
        #expect(InspectorToggle.help(isShown: false, isTaskChat: true) == "Show chat (⌥⌘I)")
        #expect(InspectorToggle.menuTitle(isShown: true, isTaskChat: true) == "Hide Chat")
        #expect(InspectorToggle.menuTitle(isShown: false, isTaskChat: true) == "Show Chat")
        #expect(
            InspectorToggle.help(isShown: false, isEnabled: false, isTaskChat: true)
                == "No room for the chat beside this page")
    }
}

/// ColumnProbe receives the widths the window lays its chats, by their session, and its inspector at.
@MainActor private final class ColumnProbe {
    var chats: [String: CGFloat] = [:]
    var inspector: CGFloat?
}

/// TaskWindow is the main window on the tasks of a service, off every screen and never ordered in,
/// which says it takes the keys as the window in front does.
@MainActor private final class TaskWindow {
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
        message: String? = nil
    ) async {
        storage = UserDefaults(suiteName: storageName) ?? .standard
        if let inspectorWidth { storage.set(inspectorWidth, forKey: "hubloo.window.inspectorWidth") }
        let machineID = PreviewFixtures.machineID
        let tasks: [Hubloo_V1_Task] = [("share", ""), ("dev", "share")].map { id, parent in
            .with {
                $0.id = id
                $0.title = "Title \(id)"
                $0.spaceID = "spc_1"
                $0.parentID = parent
                if id == "dev" { $0.folders = [.with { $0.path = "/dev/app" }] }
            }
        }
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
            .previewEnvironment(.light, store: store, settings: settings, navigation: navigation)
            .defaultAppStorage(storage))
        window.contentView = host
    }

    deinit { UserDefaults.standard.removePersistentDomain(forName: storageName) }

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
