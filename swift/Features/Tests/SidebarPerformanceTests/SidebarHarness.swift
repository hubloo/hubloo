import AppKit
import Darwin
import DesignSystem
import FeatureCore
import FeatureTesting
import Kit
import QuartzCore
import SwiftProtobuf
import SwiftUI
import XCTest

@testable import Sidebar

/// SidebarHarness shows the sidebar of a heavy user, the sessions of SyntheticSidebar with ten
/// groups of chats among them, in a window of its own, and measures what each frame costs the main thread, as ChatHarness does for the chat:
/// the updates of the store, of the views, their layout and drawing, and the idle time of the
/// frame, in which the main thread does what waits for it. A frame that works longer than the
/// budget of a 120 Hz display is a hitch.
///
/// The window is borderless, lies off every screen and is never ordered in: nothing shows and
/// nothing takes the focus, while the hosting view lays out and draws as in a shown window.
///
/// A test drives it from the main thread outside of any task, so that running the run loop also
/// runs the tasks of the main actor.
@MainActor
final class SidebarHarness {
    /// The time of a frame on a 120 Hz display.
    static let frameBudget: Duration = .microseconds(8_333)
    /// Where the window of the harness lies: off every screen.
    static let offscreen = CGPoint(x: -20_000, y: -20_000)
    /// The frames between two keys while typing: about fifteen keys a second.
    static let framesPerKey = 8
    /// The frames between two changes of a session while live updates arrive: every 100 ms.
    static let framesPerLiveUpdate = 12

    let synthetic: SyntheticSidebar
    let store: Store
    let navigation: Navigation
    let settings: SettingsModel
    private var streams: [String: ScriptedStreamTransport] = [:]
    private var sequences: [String: Int64] = [:]
    private(set) var window: NSWindow?
    /// The live updates pushed so far, which pick the session each changes.
    private var liveUpdates = 0

    /// A harness on sessionCount sessions listed, workingCount of them working, among the sessions
    /// of the heavy user, the others archived imports; every machine connected, the sidebar in mode.
    init(sessionCount: Int, workingCount: Int = 0, mode: SidebarMode = .inProgress) {
        synthetic = SyntheticSidebar(
            sessionCount: sessionCount, workingCount: workingCount,
            archivedCount: max(0, SyntheticSidebar.heavyUserTotal - sessionCount))
        store = Store(snapshot: synthetic.snapshot, flushInterval: .zero)
        navigation = Navigation(sidebarMode: mode, groups: Self.groups(of: synthetic))
        settings = PreviewFixtures.settingsModel()
        for machine in SyntheticSidebar.machines {
            let transport = FakeTransport()
            let sessions = synthetic.sessions(of: machine)
            transport.on("GET", "/v1/sessions", answer: Hubloo_V1_ListSessionsResponse.with { $0.sessions = sessions })
            transport.on(
                "GET", "/v1/search",
                answer: Hubloo_V1_SearchResponse.with { $0.hits = synthetic.searchHits(of: machine) })
            let stream = ScriptedStreamTransport()
            streams[machine] = stream
            let store = store
            Task {
                await store.connect(machine: machine, client: ServiceClient(transport: transport), transport: stream)
            }
        }
        spin { SyntheticSidebar.machines.allSatisfy { self.store.connectionState(of: $0) == .live } }
    }

    /// groups are the groups of chats of the heavy user: ten groups of three of the sessions listed,
    /// each shown as one row.
    static func groups(of synthetic: SyntheticSidebar) -> ChatGroups {
        let listed = synthetic.sessions.filter { !$0.archived && $0.parentSessionID.isEmpty }.map(\.id)
        let grouped = stride(from: 0, to: min(listed.count, 30) - 2, by: 3).map { start in
            ChatGroup(id: "grp_perf_\(start)", sessionIDs: Array(listed[start..<start + 3]))
        }
        return ChatGroups(grouped)
    }

    /// Opens the sidebar in a window and draws frames until its list shows; returns the work of the
    /// main thread until then.
    @discardableResult
    func open(height: CGFloat = 900) -> Duration {
        let window = NSWindow(
            contentRect: CGRect(origin: Self.offscreen, size: CGSize(width: Size.sidebar, height: height)),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.setFrameOrigin(Self.offscreen)
        self.window = window
        Self.openWindows.append(window)
        return Self.work {
            window.contentView = NSHostingView(
                rootView: SidebarView {}
                    .environment(store)
                    .environment(settings)
                    .environment(navigation)
                    .environment(\.colorScheme, .light))
            draw()
            for _ in 0..<10 where scrollView == nil {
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
            window.contentView = nil
        }
        openWindows = []
    }

    /// Draws frames until the main thread rests.
    func settle(frames count: Int = 30) {
        for _ in 0..<count {
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.005))
            draw()
        }
    }

    /// The scroll view of the list shown: the tallest in the window.
    var scrollView: NSScrollView? {
        Self.views(in: window?.contentView).compactMap { $0 as? NSScrollView }.max {
            ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0)
        }
    }

    /// The height of the content of the list shown.
    var contentHeight: CGFloat {
        scrollView?.documentView?.frame.height ?? 0
    }

    /// The offset of the list from its top.
    var scrollOffset: CGFloat {
        scrollView?.contentView.bounds.origin.y ?? 0
    }

    /// Scrolls the list from its top to its bottom, as a fast flick of the trackpad does: in about
    /// frames frames, between 40 and 120 points a frame; returns the work of each frame. Every
    /// liveEvery frames when given, a session changes, as its agent works.
    func scrollToBottom(frames: Int = 600, liveEvery: Int? = nil) -> [Duration] {
        guard let scrollView else { return [] }
        let visible = scrollView.contentView.bounds.height
        let distance = min(120, max(40, (contentHeight - visible) / CGFloat(frames)))
        var durations: [Duration] = []
        var frame = 0
        while scrollOffset + visible < contentHeight - 1, frame < frames * 3 {
            let live = liveEvery.map { frame % $0 == 0 } ?? false
            durations.append(contentsOf: scroll(by: distance, frames: 1, live: live))
            frame += 1
        }
        return durations
    }

    /// Scrolls the list by distance points a frame, for count frames; returns the work of each
    /// frame. What is left of a frame once drawn is idle time, which counts in the frame too.
    func scroll(by distance: CGFloat, frames count: Int, live: Bool = false) -> [Duration] {
        (0..<count).map { _ in
            frame {
                if live { pushLiveUpdate() }
                guard let scrollView else { return }
                let clip = scrollView.contentView
                var origin = clip.bounds.origin
                origin.y = max(0, min(origin.y + distance, contentHeight - clip.bounds.height))
                clip.scroll(to: origin)
                scrollView.reflectScrolledClipView(clip)
                NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: scrollView)
            }
        }
    }

    /// Types text in the search field, a key every framesPerKey frames, as the keyboard does;
    /// returns the work of every frame, those between the keys included, in which the hits land.
    /// Nil when the field takes no text.
    func type(_ text: String) -> [Duration]? {
        guard let window,
            let field = Self.views(in: window.contentView).compactMap({ $0 as? NSTextField }).first(where: \.isEditable)
        else { return nil }
        window.makeFirstResponder(field)
        guard let editor = window.firstResponder as? NSTextView else { return nil }
        settle(frames: 5)
        var durations: [Duration] = []
        for character in text {
            durations.append(
                frame {
                    editor.insertText(String(character), replacementRange: NSRange(location: NSNotFound, length: 0))
                })
            for _ in 1..<Self.framesPerKey {
                durations.append(frame {})
            }
        }
        // The field editor leaves the field, so no later window of a test finds it still editing.
        window.makeFirstResponder(nil)
        settle(frames: 5)
        return durations
    }

    /// Runs one frame: body, the run loop, the drawing, then the run loop until the frame ends.
    private func frame(_ body: () -> Void) -> Duration {
        let deadline = Date(timeIntervalSinceNow: Self.frameBudget / .seconds(1))
        return Self.work {
            body()
            RunLoop.main.run(mode: .default, before: .now)
            draw()
            while Date() < deadline {
                RunLoop.main.run(mode: .default, before: deadline)
            }
        }
    }

    /// Makes one session change its state, as the service sends it, in turn: one of those shown near
    /// the top, one listed anywhere, and an archived import.
    func pushLiveUpdate() {
        liveUpdates += 1
        let sessions = synthetic.sessions
        let listed = sessions.prefix { !$0.archived }.count
        let index =
            switch liveUpdates % 3 {
            case 0: liveUpdates % min(20, listed)
            case 1: (liveUpdates * 97) % listed
            default: listed + (liveUpdates * 89) % max(1, sessions.count - listed)
            }
        guard sessions.indices.contains(index), var session = store.session(sessions[index].id) else { return }
        guard session.state != .working else { return }
        session.state = session.state == .done ? .waiting : .done
        session.unread = session.state == .done
        session.updateTime = Google_Protobuf_Timestamp(
            date: synthetic.now.addingTimeInterval(TimeInterval(liveUpdates)))
        let machine = session.machineID
        sequences[machine, default: 0] += 1
        streams[machine]?.connection.pushSession(session, seq: sequences[machine] ?? 0)
    }

    private static func views(in root: NSView?) -> [NSView] {
        guard let root else { return [] }
        return [root] + root.subviews.flatMap { views(in: $0) }
    }

    /// Runs the main thread, without drawing, for seconds.
    static func rest(for seconds: TimeInterval) {
        let end = Date(timeIntervalSinceNow: seconds)
        while Date() < end {
            RunLoop.main.run(mode: .default, before: end)
        }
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

    /// Skips a measurement in a debug build, whose numbers say nothing of the app.
    nonisolated static func skipInDebug() throws {
        #if DEBUG
            throw XCTSkip("measured in release only: make perf-swift PERF_FILTER=SidebarPerformanceTests")
        #endif
    }
}
