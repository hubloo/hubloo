import AppKit
import Chat
import Composer
import Darwin
import DesignSystem
import FeatureCore
import FeatureTesting
import Inspector
import Kit
import ModuleViews
import QuartzCore
import Shell
import SwiftProtobuf
import SwiftUI
import XCTest

/// WindowHarness shows the main window of a heavy user, as the app does: the sidebar, the chat and
/// the inspector of one session, among thousands held, most of them archived imports. Twenty
/// sessions work meanwhile, each streaming its text, its items, its activity, its state and its git
/// state through the stream of its machine, at the pace of an agent. The harness measures the work
/// of the main thread per second and counts the bodies of the views that frame the sessions.
///
/// The window is borderless, lies off every screen and is never ordered in: nothing shows and
/// nothing takes the focus. A test drives it from the main thread outside of any task, so that
/// running the run loop also runs the tasks of the main actor.
@MainActor
final class WindowHarness {
    /// The time of a frame on a 120 Hz display.
    static let frameBudget: Duration = .microseconds(8_333)
    /// The frames of a second.
    static let framesPerSecond = 120
    /// Where the window of the harness lies: off every screen.
    static let offscreen = CGPoint(x: -20_000, y: -20_000)
    /// The sessions the store holds: those listed, the rest archived imports.
    static let sessionCount = 9_000
    /// The sessions listed, neither archived nor imported.
    static let listedCount = 300
    /// The sessions whose agent works.
    static let workingCount = 20

    let synthetic: SyntheticSidebar
    let store: Store
    let navigation: Navigation
    let settings: SettingsModel
    /// The session open in the window.
    let openSessionID: String
    private var streams: [String: ScriptedStreamTransport] = [:]
    private var sequences: [String: Int64] = [:]
    private var window: NSWindow?
    private var script = AgentScript()

    /// A harness whose window opens on a session at rest, or on one of those working when asked.
    init(openWorking: Bool = false) {
        synthetic = SyntheticSidebar(
            sessionCount: Self.listedCount, workingCount: Self.workingCount,
            archivedCount: Self.sessionCount - Self.listedCount)
        openSessionID = openWorking ? "ses_0" : "ses_\(Self.workingCount + 5)"
        store = Store(snapshot: synthetic.snapshot)
        navigation = Navigation(selection: .session(openSessionID))
        settings = PreviewFixtures.settingsModel()
        let conversation = SyntheticSession(id: openSessionID, itemCount: 200)
        for machine in SyntheticSidebar.machines {
            let transport = FakeTransport()
            transport.on(
                "GET", "/v1/sessions",
                answer: Hubloo_V1_ListSessionsResponse.with { $0.sessions = synthetic.sessions(of: machine) })
            transport.on(
                "GET", "/v1/sessions/\(openSessionID)/items",
                answer: Hubloo_V1_ListItemsResponse.with { $0.items = conversation.items.filter(\.agentID.isEmpty) })
            let stream = ScriptedStreamTransport()
            streams[machine] = stream
            let store = store
            Task {
                await store.connect(machine: machine, client: ServiceClient(transport: transport), transport: stream)
            }
        }
        let live = spin { SyntheticSidebar.machines.allSatisfy { self.store.connectionState(of: $0) == .live } }
        // A machine that never connects streams nothing: a window drawn for nothing would pass.
        if !live { XCTFail("the machines are not all live") }
        script = AgentScript(sessions: synthetic.sessions.filter { $0.state == .working }, now: synthetic.now)
    }

    /// Opens the window and draws frames until the main thread rests.
    func open() {
        let window = NSWindow(
            contentRect: CGRect(origin: Self.offscreen, size: CGSize(width: 1_400, height: 900)),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.setFrameOrigin(Self.offscreen)
        self.window = window
        Self.openWindows.append(window)
        let store = store
        let outbox = ComposerOutbox()
        let settings = settings
        window.contentView = NSHostingView(
            rootView: HublooWindow(secrets: InMemorySecretStore()) { id in
                ChatScreen(sessionID: id, store: store, outbox: outbox, settings: settings).id(id)
            } inspector: { id in
                InspectorScreen(sessionID: id, store: store) { states in
                    InspectorModulesView(InspectorModule.blocks(states))
                }
                .id(id)
            }
            .environment(store)
            .environment(settings)
            .environment(navigation)
            .environment(\.colorScheme, .light))
        settle(frames: 120)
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

    /// Draws count frames, the agents at rest.
    func settle(frames count: Int) {
        for _ in 0..<count {
            _ = frame {}
        }
    }

    /// Runs seconds of frames, the agents streaming when asked, and returns the work of the main
    /// thread and the bodies evaluated, per second.
    func measure(seconds: Int, streaming: Bool) -> WindowStats {
        let frames = seconds * Self.framesPerSecond
        let planned = streaming ? (0..<frames).map { _ in script.nextFrame(sequences: &sequences) } : []
        let activities = workingActivities()
        defer {
            // The agents say their activity every second: a store that applied none of it measured
            // a window that had nothing to draw.
            if streaming, workingActivities() == activities { XCTFail("the store applied nothing that streamed") }
        }
        BodyCount.reset()
        BodyCount.isCounting = true
        defer { BodyCount.isCounting = false }
        let start = ContinuousClock.now
        var durations: [Duration] = []
        let work = Self.work {
            for index in 0..<frames {
                durations.append(
                    frame {
                        guard planned.indices.contains(index) else { return }
                        for (machine, data) in planned[index] {
                            self.streams[machine]?.connection.push(serialized: data)
                        }
                    })
            }
        }
        let elapsed = (ContinuousClock.now - start) / .seconds(1)
        return WindowStats(
            seconds: elapsed, work: work, frames: FrameStats(durations), bodies: BodyCount.counts,
            events: planned.map(\.count).reduce(0, +))
    }

    /// Sets the zoom of the app, as ⌘+ and ⌘- do; returns the work of the frame that takes it, then
    /// of framesAfter frames.
    func zoom(to zoom: Zoom, framesAfter: Int) -> [Duration] {
        [frame { Zoom.apply(zoom) }] + (0..<framesAfter).map { _ in frame {} }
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

    /// The activities the store holds of the sessions that work, by session id.
    private func workingActivities() -> [String: Hubloo_V1_Activity] {
        var activities: [String: Hubloo_V1_Activity] = [:]
        for session in synthetic.sessions where session.state == .working {
            activities[session.id] = store.activity(for: session.id)
        }
        return activities
    }

    /// Runs the main thread until done says so, for at most timeout seconds; returns whether done
    /// said so.
    @discardableResult
    func spin(timeout: TimeInterval = 5, until done: () -> Bool) -> Bool {
        let deadline = Date(timeIntervalSinceNow: timeout)
        while !done(), Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.000_5))
        }
        return done()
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
            throw XCTSkip("measured in release only: make perf-swift PERF_FILTER=WindowPerformanceTests")
        #endif
    }
}

/// WindowStats sums up a measurement of the window.
struct WindowStats: CustomStringConvertible {
    /// The wall time measured, in seconds.
    let seconds: Double
    /// The work of the main thread over the measurement.
    let work: Duration
    /// The work of each frame.
    let frames: FrameStats
    /// The evaluations of the bodies counted.
    let bodies: [BodyCount.Counted: Int]
    /// The frames the agents sent.
    let events: Int

    /// The work of the main thread per second, in milliseconds.
    var workPerSecond: Double { work / .milliseconds(1) / seconds }

    /// The evaluations of the body of view per second.
    func bodiesPerSecond(_ view: BodyCount.Counted) -> Double {
        Double(bodies[view] ?? 0) / seconds
    }

    var description: String {
        let bodies = BodyCount.Counted.allCases.map { String(format: "%@=%.1f/s", $0.rawValue, bodiesPerSecond($0)) }
        return String(
            format: "main=%.1fms/s events=%.0f/s %@ p95=%.2fms hitches=%.1f%%", workPerSecond,
            Double(events) / seconds, bodies.joined(separator: " "), frames.p95, frames.hitchRate * 100)
    }
}

/// AgentScript is what twenty agents at work send, frame by frame of a 120 Hz display, encoded once
/// before the measurement: each writes about thirty deltas of text a second, finishes an item every
/// second and a half, tells its activity every second, changes its session every three seconds and
/// its git state every five. The sessions are offset from one another, so the frames spread.
struct AgentScript {
    private struct Frame {
        var machine: String
        var frame: Hubloo_V1_ServerFrame.OneOf_Frame
        /// Whether the frame is durable, numbered by the sequence of its machine.
        var durable: Bool
    }

    private let sessions: [Hubloo_V1_Session]
    private let now: Date
    private var tick = 0

    init(sessions: [Hubloo_V1_Session] = [], now: Date = .now) {
        self.sessions = sessions
        self.now = now
    }

    /// The frames of the next frame of the display, each encoded with the next sequence of its
    /// machine when it is durable.
    mutating func nextFrame(sequences: inout [String: Int64]) -> [(String, Data)] {
        tick += 1
        var encoded: [(String, Data)] = []
        for (index, session) in sessions.enumerated() {
            for var frame in frames(of: session, index: index, tick: tick) {
                if frame.durable, case .event(var event) = frame.frame {
                    sequences[frame.machine, default: 0] += 1
                    event.seq = sequences[frame.machine] ?? 0
                    frame.frame = .event(event)
                }
                encoded.append((frame.machine, ScriptedStreamConnection.serialized(frame.frame)))
            }
        }
        return encoded
    }

    private func frames(of session: Hubloo_V1_Session, index: Int, tick: Int) -> [Frame] {
        let machine = session.machineID
        let step = tick + index * 9
        let itemID = "itm_\(session.id)_\(step / 180)"
        var frames: [Frame] = []
        if (tick + index * 3) % 4 == 0 {
            let delta = textDelta(of: session, into: itemID, at: Int64(step % 180 / 4 * 5))
            frames.append(Frame(machine: machine, frame: delta, durable: false))
        }
        if step % 180 == 179 {
            let item = finishedItem(of: session, id: itemID, at: Int64(1_000 + step / 180))
            frames.append(Frame(machine: machine, frame: item, durable: true))
        }
        if (tick + index * 6) % 120 == 0 {
            frames.append(Frame(machine: machine, frame: activity(of: session, tick: tick), durable: false))
        }
        if (tick + index * 18) % 360 == 0 {
            var changed = session
            changed.updateTime = Google_Protobuf_Timestamp(date: now.addingTimeInterval(TimeInterval(tick) / 120))
            frames.append(Frame(machine: machine, frame: .event(.with { $0.session = changed }), durable: true))
        }
        if (tick + index * 30) % 600 == 0 {
            frames.append(Frame(machine: machine, frame: repositoryState(of: session, tick: tick), durable: true))
        }
        return frames
    }

    private func textDelta(of session: Hubloo_V1_Session, into itemID: String, at offset: Int64)
        -> Hubloo_V1_ServerFrame.OneOf_Frame
    {
        .live(
            .with {
                $0.sessionID = session.id
                $0.textDelta = .with {
                    $0.itemID = itemID
                    $0.text = "word "
                    $0.offset = offset
                }
            })
    }

    private func finishedItem(of session: Hubloo_V1_Session, id itemID: String, at position: Int64)
        -> Hubloo_V1_ServerFrame.OneOf_Frame
    {
        .event(
            .with {
                $0.item = .with {
                    $0.id = itemID
                    $0.sessionID = session.id
                    $0.position = position
                    $0.agentText = .with { $0.text = String(repeating: "word ", count: 45) }
                }
            })
    }

    private func activity(of session: Hubloo_V1_Session, tick: Int) -> Hubloo_V1_ServerFrame.OneOf_Frame {
        .live(
            .with {
                $0.sessionID = session.id
                $0.activity = .with {
                    $0.phase = tick % 240 < 120 ? .tool : .receiving
                    $0.tool = "Bash"
                    $0.outputTokens = Int64(tick)
                    $0.since = Google_Protobuf_Timestamp(date: now)
                }
            })
    }

    /// The git state of session, its lines added moving with tick.
    private func repositoryState(of session: Hubloo_V1_Session, tick: Int) -> Hubloo_V1_ServerFrame.OneOf_Frame {
        .event(
            .with {
                $0.git = .with {
                    $0.sessionID = session.id
                    $0.isRepo = true
                    $0.branch = "main"
                    $0.added = Int32(tick % 400)
                }
            })
    }
}
