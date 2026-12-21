import AppKit
import Composer
import Darwin
import DesignSystem
import FeatureCore
import FeatureTesting
import Kit
import QuartzCore
import SwiftUI
import XCTest

@testable import Chat

/// ChatHarness shows the chat of a synthetic session in a window of its own, and measures what each
/// frame costs the main thread: the store taking the live text, the update of the views, their
/// layout and their drawing, then the commit of the layers. It counts the time the main thread
/// works, not the time it waits for the stream, so a busy machine skews it little. A frame that
/// works longer than the budget of a 120 Hz display is a hitch.
///
/// A test drives it from the main thread outside of any task, so that running the run loop also
/// runs the tasks of the main actor.
@MainActor
final class ChatHarness {
    static let machine = "mac_perf"
    static let streamingItemID = "itm_streaming"
    /// The time of a frame on a 120 Hz display.
    static let frameBudget: Duration = .microseconds(8_333)
    /// The frames the chat may take to show its conversation once its window opens.
    static let openFrameLimit = 10
    /// The most frames the elastic edge of a live scroll takes to come back to the bottom.
    static let easeFrameLimit = 600
    /// The chat of a Studio Display, the sidebar and the inspector beside it.
    static let wideWindow = CGSize(width: 1_980, height: 1_300)
    /// What the user types in the composer, a key a frame.
    static let typedMessage = String(repeating: "Peux-tu ajouter les tests et ouvrir la PR ? ", count: 4)

    /// Skips a measurement in a debug build, whose numbers say nothing of the app.
    nonisolated static func skipInDebug() throws {
        #if DEBUG
            throw XCTSkip("measured in release only: make perf-swift")
        #endif
    }

    /// The session shown.
    let sessionID: String
    let store: Store
    /// The model of the chat shown, which the harness drives as the clicks of the reader do.
    let model: ChatModel
    let stream: ScriptedStreamTransport
    private(set) var window: NSWindow?
    /// The bounds of the marked views of the chat, in the window, as it last laid them out, once
    /// opened to read them.
    private(set) var marks: [LayoutMark: CGRect] = [:]
    /// The items appended so far, which number the events of the stream.
    var appended = 0

    /// A harness on a session of itemCount items, its agent writing into a last item when streaming,
    /// one message of the user in imageEvery carrying images when given, its stream live, its chat
    /// following settings when given.
    init(
        itemCount: Int = 2_000, endsWithLongAnswer: Bool = false, streaming: Bool = false, imageEvery: Int = 0,
        settings: SettingsModel? = nil
    ) {
        let synthetic = SyntheticSession(
            itemCount: itemCount, endsWithLongAnswer: endsWithLongAnswer, imageEvery: imageEvery)
        sessionID = synthetic.session.id
        let shown =
            streaming
            ? synthetic.streaming(into: Self.streamingItemID) : (session: synthetic.session, items: synthetic.items)
        // No wait before a flush: the harness paces the live text by frames.
        store = Store(
            snapshot: synthetic.snapshot(machine: Self.machine, items: shown.items, session: shown.session),
            flushInterval: .zero)
        stream = ScriptedStreamTransport()
        model = ChatModel(sessionID: sessionID, store: store, settings: settings)
        let transport = FakeTransport()
        transport.on(
            "GET", "/v1/sessions", answer: Hubloo_V1_ListSessionsResponse.with { $0.sessions = [shown.session] })
        let items = shown.items
        transport.on("GET", "/v1/sessions/\(sessionID)/items") { request in
            Self.page(of: items, query: request.path, pageSize: 50)
        }
        let store = store
        let stream = stream
        Task {
            await store.connect(machine: Self.machine, client: ServiceClient(transport: transport), transport: stream)
        }
        runMainLoop { store.connectionState(of: Self.machine) == .live }
    }

    /// A harness on a session the store has not loaded yet, its items served by pages of pageSize,
    /// the latest first, as the service serves them; those of every agent when the service does not
    /// know scopes.
    init(session: Hubloo_V1_Session, items: [Hubloo_V1_Item], pageSize: Int = 100, knowsScopes: Bool = true) {
        sessionID = session.id
        store = Store(
            snapshot: StoreSnapshot(machines: [Self.machine: .init(sessions: [session])]), flushInterval: .zero)
        stream = ScriptedStreamTransport()
        model = ChatModel(sessionID: session.id, store: store)
        let transport = FakeTransport()
        transport.on("GET", "/v1/sessions", answer: Hubloo_V1_ListSessionsResponse.with { $0.sessions = [session] })
        transport.on("GET", "/v1/sessions/\(session.id)") { _ in
            Hubloo_V1_GetSessionResponse.with { $0.session = session }
        }
        transport.on("GET", "/v1/sessions/\(session.id)/items") { request in
            Self.page(of: items, query: request.path, pageSize: pageSize, knowsScopes: knowsScopes)
        }
        // A message sent is taken: its item comes on the stream, which the test pushes.
        transport.on("POST", "/v1/sessions/\(session.id)/messages", answer: Hubloo_V1_SendMessageResponse())
        let store = store
        let stream = stream
        Task {
            await store.connect(machine: Self.machine, client: ServiceClient(transport: transport), transport: stream)
        }
        runMainLoop { store.connectionState(of: Self.machine) == .live }
    }

    /// A harness on a session of a running service, reached on its Unix socket as the app reaches
    /// it: its items come in pages from the service itself.
    init(socket path: String, sessionID: String) {
        self.sessionID = sessionID
        store = Store(snapshot: StoreSnapshot(machines: [:]), flushInterval: .zero)
        stream = ScriptedStreamTransport()
        model = ChatModel(sessionID: sessionID, store: store)
        let store = store
        Task {
            await store.connect(
                machine: Self.machine, client: ServiceClient(transport: UnixSocketTransport(path: path)),
                transport: UnixSocketStreamTransport(path: path))
        }
        runMainLoop { store.session(sessionID) != nil }
    }

    /// The page of items a request asks, as the service answers it: the latest before a position.
    nonisolated static func page(
        of items: [Hubloo_V1_Item], query path: String, pageSize: Int, knowsScopes: Bool = true
    ) -> Hubloo_V1_ListItemsResponse {
        let query = URLComponents(string: path)?.queryItems ?? []
        let before = query.first { $0.name == "before" }.flatMap { Int64($0.value ?? "") } ?? 0
        let limit = query.first { $0.name == "limit" }.flatMap { Int($0.value ?? "") } ?? pageSize
        let scope = knowsScopes ? query.first { $0.name == "agent_scope" }?.value : nil
        let agent = query.first { $0.name == "agent_id" }?.value ?? ""
        let scoped =
            switch scope {
            case "AGENT_SCOPE_MAIN": items.filter { $0.agentID.isEmpty }
            case "AGENT_SCOPE_AGENT": items.filter { $0.agentID == agent }
            default: items
            }
        let older = before > 0 ? scoped.filter { $0.position < before } : scoped
        let page = older.suffix(limit)
        return Hubloo_V1_ListItemsResponse.with {
            $0.items = Array(page)
            $0.hasMore_p = older.count > page.count
        }
    }

    /// Opens the chat in a window and draws frames until its conversation shows; returns the work
    /// of the main thread until then. The window is borderless and placed far off every screen: it
    /// draws as a shown window does, never seen and never taking the focus. readsMarks has the
    /// harness follow the marks of the chat, for the tests that read them: the measures go without,
    /// as the app does.
    @discardableResult
    func open(size: CGSize = CGSize(width: 900, height: 900), readsMarks: Bool = false) -> Duration {
        let window = HarnessWindow(size: size)
        self.window = window
        Self.openWindows.append(window)
        return Self.work {
            // The root the main window gives the chat: a frame of its minimum size, following the
            // zoom of the app.
            window.contentView = NSHostingView(
                rootView: WindowFrame(minWidth: Size.chatMinimum, minHeight: Size.windowMinimumHeight) {
                    HarnessChat(model: model, onMarks: readsMarks ? { [weak self] in self?.marks = $0 } : nil)
                }
                .followingZoom())
            window.orderFrontRegardless()
            drawFrame()
            for _ in 0..<Self.openFrameLimit where scrollView == nil {
                RunLoop.main.run(mode: .default, before: .now)
                drawFrame()
            }
        }
    }

    /// The windows of the harnesses still open, which a test closes when it ends.
    private static var openWindows: [NSWindow] = []

    /// Closes the windows every harness opened.
    static func closeAll() {
        for window in openWindows {
            window.orderOut(nil)
            window.contentView = nil
        }
        openWindows = []
    }

    /// Closes the window.
    func close() {
        window?.orderOut(nil)
        window?.contentView = nil
        window = nil
    }

    /// Draws frames until the main thread rests: the renders finishing in the background land.
    func settle(frames count: Int = 30) {
        for _ in 0..<count {
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.005))
            drawFrame()
        }
    }

    /// The scroll view of the conversation: the tallest in the window.
    var scrollView: NSScrollView? {
        if let found = foundScrollView, found.window === window { return found }
        let found = Self.views(in: window?.contentView).compactMap { $0 as? NSScrollView }.max {
            ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0)
        }
        // The conversation keeps its scroll view: once it holds rows, it is found once.
        if (found?.documentView?.frame.height ?? 0) > 0 { foundScrollView = found }
        return found
    }

    private weak var foundScrollView: NSScrollView?

    /// The offset of the conversation from its top.
    var scrollOffset: CGFloat {
        scrollView?.contentView.bounds.origin.y ?? 0
    }

    /// Scrolls the conversation by distance points a frame, upward when negative, for count frames,
    /// as the reader does with a trackpad; returns the work of each frame. What is left of a frame
    /// once drawn is idle time, in which the main thread does what waits for it: that work counts
    /// in the frame too.
    func scroll(by distance: CGFloat, frames count: Int, legacyWheel: Bool = false) -> [Duration] {
        (0..<count).map { _ in
            let deadline = Date(timeIntervalSinceNow: Self.frameBudget / .seconds(1))
            return Self.work {
                if let scrollView {
                    // A move of the wheel, as AppKit tells it: a live scroll of its own, or for the
                    // wheel of a classic mouse the move alone.
                    let center = NotificationCenter.default
                    let clip = scrollView.contentView
                    var origin = clip.bounds.origin
                    origin.y = max(0, origin.y + distance)
                    if !legacyWheel {
                        center.post(name: NSScrollView.willStartLiveScrollNotification, object: scrollView)
                    }
                    clip.scroll(to: origin)
                    scrollView.reflectScrolledClipView(clip)
                    center.post(name: NSScrollView.didLiveScrollNotification, object: scrollView)
                    if !legacyWheel {
                        center.post(name: NSScrollView.didEndLiveScrollNotification, object: scrollView)
                    }
                }
                RunLoop.main.run(mode: .default, before: .now)
                drawFrame()
                while Date() < deadline {
                    RunLoop.main.run(mode: .default, before: deadline)
                }
            }
        }
    }

    /// The view a press at point, in the window as its marks are, reaches.
    func hitView(at point: CGPoint) -> NSView? {
        guard let host = window?.contentView, let superview = host.superview else { return nil }
        return host.hitTest(host.convert(point, to: superview))
    }

    static func views(in root: NSView?) -> [NSView] {
        guard let root else { return [] }
        return [root] + root.subviews.flatMap { views(in: $0) }
    }

    /// Makes the agent answer count messages, each a row appended to the conversation, and waits
    /// for the store to hold them.
    func append(_ count: Int) {
        let sessionID = sessionID
        let start = (store.items(for: sessionID, scope: .main) ?? []).count
        for index in 0..<count {
            append(text: "Réponse \(index) : c'est fait.")
        }
        runMainLoop { (store.items(for: sessionID, scope: .main) ?? []).count >= start + count }
        settle()
    }

    /// Pushes an item on the stream, after those pushed before; returns its position.
    @discardableResult
    func push(_ fill: (inout Hubloo_V1_Item) -> Void) -> Int64 {
        appended += 1
        var item = Hubloo_V1_Item()
        item.sessionID = sessionID
        item.position = Int64(100_000_000 + appended)
        fill(&item)
        stream.connection.pushItem(item, seq: Int64(appended))
        return item.position
    }

    /// Makes the agent answer one message, an item pushed on the stream.
    func append(text: String) {
        appended += 1
        let number = appended
        let sessionID = sessionID
        stream.connection.pushItem(
            .with {
                $0.id = "itm_appended_\(number)"
                $0.sessionID = sessionID
                $0.position = Int64(100_000_000 + number)
                $0.agentText = .with { $0.text = text }
            }, seq: Int64(number))
    }

    /// The live text the store holds.
    var liveTextLength: Int {
        store.liveState(for: sessionID).text[Self.streamingItemID]?.utf8.count ?? 0
    }

    func drawFrame() {
        guard let window, let view = window.contentView else { return }
        Self.keepOffscreen(window)
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        CATransaction.flush()
    }

    /// Takes a window of a harness out of sight and fails the test, should it ever stand on a
    /// screen: no test shows a window to the user.
    static func keepOffscreen(_ window: NSWindow) {
        guard NSScreen.screens.contains(where: { $0.frame.intersects(window.frame) }) else { return }
        window.orderOut(nil)
        XCTFail("the window of the harness stands on a screen at \(window.frame)")
    }

    /// The time the calling thread worked while body ran.
    static func work(_ body: () -> Void) -> Duration {
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        body()
        return .nanoseconds(Int64(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start))
    }
}

/// HarnessChat shows the chat of a model as ChatScreen does: its content once it appears. It tells
/// onMarks, when given, the bounds of its marked views, in the window, as they change.
private struct HarnessChat: View {
    let model: ChatModel
    let onMarks: (([LayoutMark: CGRect]) -> Void)?
    @State private var isShown = false

    var body: some View {
        if isShown, let onMarks {
            ChatContent(model: model)
                .overlayPreferenceValue(LayoutMarks.self) { anchors in
                    Color.clear.onGeometryChange(for: [LayoutMark: CGRect].self) { proxy in
                        let origin = proxy.frame(in: .global).origin
                        return anchors.mapValues { proxy[$0].offsetBy(dx: origin.x, dy: origin.y) }
                    } action: {
                        onMarks($0)
                    }
                }
        } else if isShown {
            ChatContent(model: model)
        } else {
            Color.clear.onAppear { isShown = true }
        }
    }
}
