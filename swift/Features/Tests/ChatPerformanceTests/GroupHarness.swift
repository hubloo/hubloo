import AppKit
import Composer
import DesignSystem
import FeatureCore
import FeatureTesting
import Kit
import QuartzCore
import SwiftUI
import XCTest

@testable import Chat

/// GroupHarness shows the chats of a group side by side in a window of its own, as the centre of
/// the window lays them: two or three synthetic sessions of 2,000 items each, every agent writing an
/// answer into a last item. It measures what each frame costs the main thread while the agents
/// write together, and while the reader scrolls one chat as the others write.
///
/// The window is borderless and lies off every screen. A test drives it from the main thread
/// outside of any task, so that running the run loop also runs the tasks of the main actor.
@MainActor
final class GroupHarness {
    /// The width of each chat: the centre of a large display shared by three.
    static let chatWidth: CGFloat = 480
    static let height: CGFloat = 900

    let store: Store
    let stream: ScriptedStreamTransport
    /// The models of the chats, from left to right.
    let models: [ChatModel]
    private(set) var window: NSWindow?

    /// A harness on count sessions side by side, their agents writing.
    init(chats count: Int) {
        let sessions = (0..<count).map { index in
            SyntheticSession(id: "ses_group_\(index)", itemCount: 2_000, seed: UInt64(42 + index))
        }
        let shown = sessions.map { $0.streaming(into: Self.streamingItemID(of: $0.session.id)) }
        var machine = StoreSnapshot.MachineSnapshot()
        for entry in shown {
            machine.sessions.append(entry.session)
            machine.items[entry.session.id] = entry.items.filter { $0.agentID.isEmpty }
            machine.itemScopes[entry.session.id] = .main
        }
        let store = Store(snapshot: StoreSnapshot(machines: [ChatHarness.machine: machine]), flushInterval: .zero)
        self.store = store
        let stream = ScriptedStreamTransport()
        self.stream = stream
        let outbox = ComposerOutbox()
        models = shown.map { ChatModel(sessionID: $0.session.id, store: store, outbox: outbox) }
        let transport = FakeTransport()
        transport.on(
            "GET", "/v1/sessions", answer: Hubloo_V1_ListSessionsResponse.with { $0.sessions = shown.map(\.session) })
        for entry in shown {
            let items = entry.items
            transport.on("GET", "/v1/sessions/\(entry.session.id)/items") { request in
                ChatHarness.page(of: items, query: request.path, pageSize: 50)
            }
        }
        Task {
            await store.connect(
                machine: ChatHarness.machine, client: ServiceClient(transport: transport), transport: stream)
        }
        spin { store.connectionState(of: ChatHarness.machine) == .live }
    }

    /// streamingItemID is the item the agent of sessionID writes into.
    static func streamingItemID(of sessionID: String) -> String {
        "itm_streaming_\(sessionID)"
    }

    /// Opens the chats side by side and draws frames until each conversation shows.
    func open() {
        let size = CGSize(
            width: Self.chatWidth * CGFloat(models.count) + Spacing.s * CGFloat(models.count), height: Self.height)
        let window = HarnessWindow(
            contentRect: CGRect(origin: ChatHarness.offscreen, size: size), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.setFrameOrigin(ChatHarness.offscreen)
        self.window = window
        Self.openWindows.append(window)
        let models = models
        window.contentView = NSHostingView(
            rootView: WindowFrame(minWidth: size.width, minHeight: Size.windowMinimumHeight) {
                HStack(spacing: Spacing.s) {
                    ForEach(Array(models.enumerated()), id: \.offset) { index, model in
                        GroupChat(model: model)
                            .environment(\.isActiveChat, index == models.count - 1)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .padding(.trailing, Spacing.s)
            })
        window.orderFrontRegardless()
        drawFrame()
        for _ in 0..<ChatHarness.openFrameLimit where scrollViews.count < models.count {
            RunLoop.main.run(mode: .default, before: .now)
            drawFrame()
        }
        settle()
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

    /// The scroll views of the conversations, from left to right.
    var scrollViews: [NSScrollView] {
        ChatHarness.views(in: window?.contentView).compactMap { $0 as? NSScrollView }
            .filter { ($0.documentView?.frame.height ?? 0) > Self.height }
            .sorted { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
    }

    /// Makes every agent write script at once, one frame of a 120 Hz display at a time, while the
    /// reader scrolls the chat at index scrolled by distance a frame, if any; returns the work of
    /// every frame, or nil when the text stopped reaching the store.
    func stream(_ script: LiveTextScript, scrolling scrolled: Int? = nil, by distance: CGFloat = -40) -> [Duration]? {
        let writers = scrolled.map { index in models.indices.filter { $0 != index } } ?? Array(models.indices)
        let scrollView = scrolled.flatMap { scrollViews.indices.contains($0) ? scrollViews[$0] : nil }
        var durations: [Duration] = []
        var next = 0
        var now = Duration.zero
        var expected = 0
        while next < script.deltas.count {
            now += ChatHarness.frameBudget
            var arrived = true
            durations.append(
                ChatHarness.work {
                    if let scrollView { scroll(scrollView, by: distance) }
                    while next < script.deltas.count, script.deltas[next].time <= now {
                        let delta = script.deltas[next]
                        for index in writers {
                            let sessionID = models[index].sessionID
                            stream.connection.pushText(
                                delta.text, offset: delta.offset, item: Self.streamingItemID(of: sessionID),
                                session: sessionID)
                        }
                        next += 1
                        expected = delta.offset + delta.text.utf8.count
                    }
                    spin(timeout: 1) { writers.allSatisfy { liveTextLength(of: $0) >= expected } }
                    arrived = writers.allSatisfy { liveTextLength(of: $0) >= expected }
                    drawFrame()
                })
            if !arrived { return nil }
        }
        return durations
    }

    /// scrollOffset is the offset from its top of the conversation at index.
    func scrollOffset(of index: Int) -> CGFloat {
        let views = scrollViews
        return views.indices.contains(index) ? views[index].contentView.bounds.origin.y : 0
    }

    /// Scrolls scrollView by distance, as a wheel of a trackpad does.
    private func scroll(_ scrollView: NSScrollView, by distance: CGFloat) {
        let center = NotificationCenter.default
        let clip = scrollView.contentView
        var origin = clip.bounds.origin
        origin.y = max(0, origin.y + distance)
        center.post(name: NSScrollView.willStartLiveScrollNotification, object: scrollView)
        clip.scroll(to: origin)
        scrollView.reflectScrolledClipView(clip)
        center.post(name: NSScrollView.didLiveScrollNotification, object: scrollView)
        center.post(name: NSScrollView.didEndLiveScrollNotification, object: scrollView)
    }

    /// The live text the store holds for the chat at index.
    private func liveTextLength(of index: Int) -> Int {
        let sessionID = models[index].sessionID
        return store.liveState(for: sessionID).text[Self.streamingItemID(of: sessionID)]?.utf8.count ?? 0
    }

    /// Draws frames until the main thread rests: the renders finishing in the background land.
    func settle(frames count: Int = 60) {
        for _ in 0..<count {
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.005))
            drawFrame()
        }
    }

    /// Runs the main thread until done says so, for at most timeout seconds.
    func spin(timeout: TimeInterval = 2, until done: () -> Bool) {
        let deadline = Date(timeIntervalSinceNow: timeout)
        while !done(), Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.000_5))
        }
    }

    func drawFrame() {
        guard let window, let view = window.contentView else { return }
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        CATransaction.flush()
    }
}

/// GroupChat shows the chat of a model in its card, as the centre of the window lays each chat of a
/// group: its content once it appears.
private struct GroupChat: View {
    let model: ChatModel
    @State private var isShown = false

    var body: some View {
        if isShown {
            ChatContent(model: model).surface(.card)
        } else {
            Color.clear.onAppear { isShown = true }
        }
    }
}
