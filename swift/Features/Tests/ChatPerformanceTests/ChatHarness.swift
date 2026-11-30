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
    /// Where the window of the harness lies: off every screen.
    static let offscreen = CGPoint(x: -20_000, y: -20_000)
    /// What the user types in the composer, a key a frame.
    static let typedMessage = String(repeating: "Peux-tu ajouter les tests et ouvrir la PR ? ", count: 4)

    /// Skips a measurement in a debug build, whose numbers say nothing of the app.
    nonisolated static func skipInDebug() throws {
        #if DEBUG
            throw XCTSkip("measured in release only: make perf-swift")
        #endif
    }

    let synthetic: SyntheticSession
    let store: Store
    /// The model of the chat shown, which the harness drives as the clicks of the reader do.
    let model: ChatModel
    let stream: ScriptedStreamTransport
    private(set) var window: NSWindow?
    /// The items appended so far, which number the events of the stream.
    private var appended = 0

    /// A harness on a session of itemCount items, its agent writing into a last item when streaming,
    /// its stream live.
    init(itemCount: Int = 2_000, endsWithLongAnswer: Bool = false, streaming: Bool = false) {
        synthetic = SyntheticSession(itemCount: itemCount, endsWithLongAnswer: endsWithLongAnswer)
        let shown =
            streaming
            ? synthetic.streaming(into: Self.streamingItemID) : (session: synthetic.session, items: synthetic.items)
        // No wait before a flush: the harness paces the live text by frames.
        store = Store(
            snapshot: synthetic.snapshot(machine: Self.machine, items: shown.items, session: shown.session),
            flushInterval: .zero)
        stream = ScriptedStreamTransport()
        model = ChatModel(sessionID: synthetic.session.id, store: store, outbox: ComposerOutbox())
        let transport = FakeTransport()
        transport.on(
            "GET", "/v1/sessions", answer: Hubloo_V1_ListSessionsResponse.with { $0.sessions = [shown.session] })
        transport.on(
            "GET", "/v1/sessions/\(synthetic.session.id)/items",
            answer: Hubloo_V1_ListItemsResponse.with { $0.items = Array(shown.items.suffix(50)) })
        let store = store
        let stream = stream
        Task {
            await store.connect(machine: Self.machine, client: ServiceClient(transport: transport), transport: stream)
        }
        spin { store.connectionState(of: Self.machine) == .live }
    }

    /// Opens the chat in a window and draws frames until its conversation shows; returns the work
    /// of the main thread until then. The window is borderless and placed far off every screen: it
    /// draws as a shown window does, never seen and never taking the focus.
    @discardableResult
    func open(size: CGSize = CGSize(width: 900, height: 900)) -> Duration {
        let window = NSWindow(
            contentRect: CGRect(origin: Self.offscreen, size: size), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.setFrameOrigin(Self.offscreen)
        self.window = window
        Self.openWindows.append(window)
        return Self.work {
            // The root the main window gives the chat: a frame of its minimum size.
            window.contentView = NSHostingView(
                rootView: WindowFrame(minWidth: Size.chatMinimum, minHeight: Size.windowMinimumHeight) {
                    HarnessChat(model: model)
                })
            window.orderFrontRegardless()
            draw()
            for _ in 0..<Self.openFrameLimit where scrollView == nil {
                RunLoop.main.run(mode: .default, before: .now)
                draw()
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
            draw()
        }
    }

    /// The scroll view of the conversation: the tallest in the window.
    var scrollView: NSScrollView? {
        Self.views(in: window?.contentView).compactMap { $0 as? NSScrollView }.max {
            ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0)
        }
    }

    /// The offset of the conversation from its top.
    var scrollOffset: CGFloat {
        scrollView?.contentView.bounds.origin.y ?? 0
    }

    /// Scrolls the conversation by distance points a frame, upward when negative, for count frames,
    /// as the reader does with a trackpad; returns the work of each frame. What is left of a frame
    /// once drawn is idle time, in which the main thread does what waits for it: that work counts
    /// in the frame too.
    func scroll(by distance: CGFloat, frames count: Int) -> [Duration] {
        (0..<count).map { _ in
            let deadline = Date(timeIntervalSinceNow: Self.frameBudget / .seconds(1))
            return Self.work {
                if let scrollView {
                    let clip = scrollView.contentView
                    var origin = clip.bounds.origin
                    origin.y = max(0, origin.y + distance)
                    clip.scroll(to: origin)
                    scrollView.reflectScrolledClipView(clip)
                    NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: scrollView)
                }
                RunLoop.main.run(mode: .default, before: .now)
                draw()
                while Date() < deadline {
                    RunLoop.main.run(mode: .default, before: deadline)
                }
            }
        }
    }

    /// Plays script into the streaming item, one frame of a 120 Hz display at a time; returns the
    /// work of every frame, or nil when the text stopped reaching the store.
    func stream(_ script: LiveTextScript) -> [Duration]? {
        var durations: [Duration] = []
        var next = 0
        var now = Duration.zero
        var expected = 0
        while next < script.deltas.count {
            now += Self.frameBudget
            var arrived = true
            durations.append(
                Self.work {
                    while next < script.deltas.count, script.deltas[next].time <= now {
                        let delta = script.deltas[next]
                        stream.connection.pushText(
                            delta.text, offset: delta.offset, item: Self.streamingItemID,
                            session: synthetic.session.id)
                        next += 1
                        expected = delta.offset + delta.text.utf8.count
                    }
                    spin(timeout: 1) { liveTextLength >= expected }
                    arrived = liveTextLength >= expected
                    draw()
                })
            if !arrived { return nil }
        }
        return durations
    }

    /// Types text in the composer, a character a frame, as the keyboard does; returns the work of
    /// every frame, or nil when the composer takes no text.
    func type(_ text: String) -> [Duration]? {
        // The composer takes the focus when it shows: its field editor is in the window.
        guard let editor = Self.views(in: window?.contentView).compactMap({ $0 as? NSTextView }).first else {
            return nil
        }
        settle(frames: 5)
        return text.map { character in
            Self.work {
                editor.insertText(String(character), replacementRange: NSRange(location: NSNotFound, length: 0))
                RunLoop.main.run(mode: .default, before: .now)
                draw()
            }
        }
    }

    /// Opens then closes the detail of each tool line of the last rows of tools, count times in
    /// all, as the reader clicks them; returns the work of the frame of each click and of the
    /// frames after it, the list holding the row under the pointer.
    func toggleDetails(_ count: Int, framesAfter: Int = 3) -> [Duration] {
        let entries =
            model.rows.reversed().lazy.compactMap { row -> [ToolEntry]? in
                if case .tools(_, let entries) = row { entries } else { nil }
            }.first ?? []
        guard !entries.isEmpty else { return [] }
        var durations: [Duration] = []
        for index in 0..<count {
            let entry = entries[index / 2 % entries.count]
            durations.append(
                Self.work {
                    model.toggleDetail(entry.id)
                    RunLoop.main.run(mode: .default, before: .now)
                    draw()
                })
            for _ in 0..<framesAfter {
                durations.append(
                    Self.work {
                        RunLoop.main.run(mode: .default, before: .now)
                        draw()
                    })
            }
        }
        return durations
    }

    /// Resizes the window by step points a frame, narrower then wider, between its width and
    /// that width less span, for count frames, as the reader drags its edge; returns the work of
    /// each frame.
    func resize(step: CGFloat = 8, span: CGFloat = 320, frames count: Int) -> [Duration] {
        guard let window else { return [] }
        let start = window.frame.width
        var width = start
        var direction: CGFloat = -1
        return (0..<count).map { _ in
            if width - step < start - span || width + step > start { direction.negate() }
            width += direction * step
            return Self.work {
                window.setContentSize(CGSize(width: width, height: window.frame.height))
                RunLoop.main.run(mode: .default, before: .now)
                draw()
            }
        }
    }

    private static func views(in root: NSView?) -> [NSView] {
        guard let root else { return [] }
        return [root] + root.subviews.flatMap { views(in: $0) }
    }

    /// Makes the agent answer count messages, each a row appended to the conversation, and waits
    /// for the store to hold them.
    func append(_ count: Int) {
        let sessionID = synthetic.session.id
        let start = (store.items(for: sessionID) ?? []).count
        for index in 0..<count {
            appended += 1
            stream.connection.pushItem(
                .with {
                    $0.id = "itm_appended_\(appended)"
                    $0.sessionID = sessionID
                    $0.position = Int64(100_000 + appended)
                    $0.agentText = .with { $0.text = "Réponse \(index) : c'est fait." }
                }, seq: Int64(appended))
        }
        spin { (store.items(for: sessionID) ?? []).count >= start + count }
        settle()
    }

    /// The live text the store holds.
    var liveTextLength: Int {
        store.liveState(for: synthetic.session.id).text[Self.streamingItemID]?.utf8.count ?? 0
    }

    /// Runs the main thread until done says so, for at most timeout seconds.
    func spin(timeout: TimeInterval = 2, until done: () -> Bool) {
        let deadline = Date(timeIntervalSinceNow: timeout)
        while !done(), Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.000_5))
        }
    }

    private func draw() {
        guard let window, let view = window.contentView else { return }
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        CATransaction.flush()
    }

    /// The time the calling thread worked while body ran.
    static func work(_ body: () -> Void) -> Duration {
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        body()
        return .nanoseconds(Int64(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start))
    }
}

/// HarnessChat shows the chat of a model as ChatScreen does: its content once it appears.
private struct HarnessChat: View {
    let model: ChatModel
    @State private var isShown = false

    var body: some View {
        if isShown {
            ChatContent(model: model)
        } else {
            Color.clear.onAppear { isShown = true }
        }
    }
}

/// FrameStats sums up the frames of a measurement.
struct FrameStats: CustomStringConvertible {
    let count: Int
    let median: Double
    let p95: Double
    let worst: Double
    /// The work of all the frames, in milliseconds.
    let total: Double
    /// The share of the frames over the budget.
    let hitchRate: Double
    /// The time over the budget, in milliseconds per second of frames: the hitch time ratio of
    /// Instruments.
    let hitchTimeRatio: Double

    init(_ durations: [Duration], budget: Duration = .microseconds(8_333)) {
        let milliseconds = durations.map { $0 / .milliseconds(1) }.sorted()
        let limit = budget / .milliseconds(1)
        count = milliseconds.count
        median = milliseconds.isEmpty ? 0 : milliseconds[milliseconds.count / 2]
        p95 = milliseconds.isEmpty ? 0 : milliseconds[min(milliseconds.count - 1, milliseconds.count * 95 / 100)]
        worst = milliseconds.last ?? 0
        total = milliseconds.reduce(0, +)
        let over = milliseconds.filter { $0 > limit }
        hitchRate = milliseconds.isEmpty ? 0 : Double(over.count) / Double(count)
        let seconds = Double(count) * limit / 1_000
        hitchTimeRatio = seconds == 0 ? 0 : over.map { $0 - limit }.reduce(0, +) / seconds
    }

    var description: String {
        String(
            format: "frames=%d median=%.2fms p95=%.2fms worst=%.2fms total=%.0fms hitches=%.1f%% hitch-time=%.1fms/s",
            count, median, p95, worst, total, hitchRate * 100, hitchTimeRatio)
    }
}
