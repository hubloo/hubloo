import DesignSystem
import FeatureCore
import Kit
import SwiftUI

#if os(macOS)
    import AppKit
#endif

/// ChatColumns lays the chats the window shows side by side, each in its card, sharing the centre
/// equally: the session open alone, or the chats of its group, the active one outlined. A press in a
/// chat of a group, or the focus landing in it, by a click or a key, makes it the active chat; a
/// press in any chat that leaves the focus out of it gives the focus to its composer. A session
/// dragged onto a half of a chat lands there (ChatDrop). Each chat tells the service it is shown,
/// and marks its session read while the window is in front.
struct ChatColumns<Chat: View, Draft: View>: View {
    /// columns are the chats shown, from left to right.
    let columns: [ChatColumn]
    /// active is the active chat.
    let active: ChatColumn?
    /// isInspectorShown says the inspector shows beside the chats: the last chat leaves the button
    /// of the inspector room in its header otherwise.
    let isInspectorShown: Bool
    /// arrival is the way the chats came in, nil for ones that show at once.
    let arrival: PageSlide?
    /// fits says the screen holds that many chats side by side.
    let fits: (Int) -> Bool
    let chat: (String) -> Chat
    /// draft draws the chat beside of ⌘D.
    let draft: (ChatDraft) -> Draft
    @Environment(Navigation.self) private var navigation

    var body: some View {
        EqualColumns(spacing: ShellLayout.gutter) {
            ForEach(columns) { column in
                switch column {
                case .session(let id): card(id)
                case .draft(let beside): draftCard(beside)
                }
            }
        }
    }

    private func card(_ id: String) -> some View {
        let isActive = active == .session(id)
        let isGrouped = columns.count > 1
        return chat(id)
            .environment(\.titleBarTopInset, ShellLayout.cardHeaderInset)
            .environment(\.titleBarTrailingInset, trailingInset(of: .session(id)))
            .environment(\.isActiveChat, isActive)
            .environment(\.isInGroup, isGrouped)
            .environment(\.chatArrival, arrival)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .surface(.card)
            .activeOutline(isGrouped && isActive)
            .modifier(ChatDrop(sessionID: id, fits: fits))
            .background { ShownSession(sessionID: id) }
            .background {
                #if os(macOS)
                    // A chat alone is the active one already; a press in it still gives the focus
                    // back to its composer.
                    ChatActivation {
                        if isGrouped { navigation.activate(id) }
                    } focusComposer: {
                        navigation.focusComposer(of: id)
                    }
                #endif
            }
            // The chat is drawn at once under the new session it takes over from, which fades only
            // once the chat had the time to draw its rows, so the sent message never fades into an
            // empty card.
            .transition(.asymmetric(insertion: .identity, removal: .opacity))
    }

    /// draftCard is the card of the chat beside of ⌘D, a new session until its first message.
    private func draftCard(_ beside: ChatDraft) -> some View {
        let isActive = active == .draft(beside)
        return draft(beside)
            .environment(\.titleBarTopInset, ShellLayout.cardHeaderInset)
            .environment(\.titleBarTrailingInset, trailingInset(of: .draft(beside)))
            .environment(\.isActiveChat, isActive)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .surface(.card)
            .activeOutline(isActive)
            .background {
                #if os(macOS)
                    ChatActivation {
                        navigation.activateDraft()
                    } focusComposer: {
                        navigation.activateDraft(focus: true)
                    }
                #endif
            }
            .transition(.opacity)
    }

    /// trailingInset is the room the header of column leaves the button of the inspector: the last
    /// chat runs under it once the inspector is hidden.
    private func trailingInset(of column: ChatColumn) -> CGFloat {
        column == columns.last && !isInspectorShown ? ShellLayout.hiddenInspectorHeaderInset : 0
    }
}

/// EqualColumns lays its views side by side in columns of one width, spacing apart, each as high
/// as the space: chats share the centre equally, whatever they hold. It asks its views for no size.
struct EqualColumns: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (index, frame) in Self.frames(in: bounds, count: subviews.count, spacing: spacing).enumerated() {
            subviews[index].place(at: frame.origin, proposal: ProposedViewSize(frame.size))
        }
    }

    /// frames are the frames of count columns spacing apart in bounds, from left to right.
    static func frames(in bounds: CGRect, count: Int, spacing: CGFloat) -> [CGRect] {
        guard count > 0 else { return [] }
        let width = max((bounds.width - spacing * CGFloat(count - 1)) / CGFloat(count), 0)
        return (0..<count).map { index in
            CGRect(
                x: bounds.minX + CGFloat(index) * (width + spacing), y: bounds.minY, width: width,
                height: bounds.height)
        }
    }
}

/// ShownSession tells the service the session is shown, again as its machine connects, and marks
/// the session read each time it holds something unread while the window is in front. It draws
/// nothing; it reads the session apart from its chat, so a change of the session draws it alone.
struct ShownSession: View {
    let sessionID: String
    @Environment(Store.self) private var store
    @Environment(Navigation.self) private var navigation

    var body: some View {
        Color.clear
            .task(id: readTrigger) {
                guard readTrigger.needsMarking else { return }
                let store = store
                let sessionID = sessionID
                await ReadTracking.markRead { try await store.markRead(sessionID) }
            }
            .task(id: viewTrigger) {
                guard viewTrigger.viewedSessionID != nil else { return }
                // The call captures the store alone, not the view, so it stays sendable.
                let store = store
                let sessionID = sessionID
                await ViewTracking.show { viewed in try await store.viewSession(sessionID, viewed: viewed) }
            }
    }

    /// viewTrigger changes when the session appears in the store, or its machine connects again, so
    /// the service, which forgets it when it restarts, is told again.
    private var viewTrigger: ViewTracking.Trigger {
        let machine = store.session(sessionID) != nil ? store.machine(of: sessionID) : nil
        return ViewTracking.Trigger(
            sessionID: sessionID, isReachable: machine.map { store.connectionState(of: $0) == .live } ?? false)
    }

    /// readTrigger changes when the session appears, turns unread or the window comes to the front.
    private var readTrigger: ReadTracking.Trigger {
        ReadTracking.Trigger(
            sessionID: sessionID, isUnread: store.session(sessionID)?.unread ?? false,
            isWindowActive: navigation.isWindowActive)
    }
}

#if os(macOS)
    /// ChatActivation makes a chat the active one as the user turns to it: a press of the mouse in its
    /// bounds, before the view under the pointer takes it, or the focus of the keyboard landing in it,
    /// by a click or a key such as Tab. A press that leaves the focus outside its bounds, or with no
    /// view, as a click in the conversation that selects nothing, gives the focus to its composer. It
    /// lies behind a chat: it draws nothing, is never hit, and lets every event through.
    struct ChatActivation: NSViewRepresentable {
        let activate: @MainActor () -> Void
        let focusComposer: @MainActor () -> Void

        init(activate: @escaping @MainActor () -> Void, focusComposer: @escaping @MainActor () -> Void) {
            self.activate = activate
            self.focusComposer = focusComposer
        }

        func makeNSView(context: Context) -> WatcherView {
            let view = WatcherView()
            view.activate = activate
            view.focusComposer = focusComposer
            return view
        }

        func updateNSView(_ view: WatcherView, context: Context) {
            view.activate = activate
            view.focusComposer = focusComposer
        }

        static func dismantleNSView(_ view: WatcherView, coordinator: ()) {
            view.stopWatching()
        }

        /// WatcherView watches the presses of its window through a local monitor of the app, and the
        /// view that holds the focus of its window.
        final class WatcherView: NSView {
            var activate: @MainActor () -> Void = {}
            var focusComposer: @MainActor () -> Void = {}
            // Read by the deinit, which runs on no actor.
            nonisolated(unsafe) private var monitor: Any?
            nonisolated(unsafe) private var responder: NSKeyValueObservation?

            deinit {
                if let monitor { NSEvent.removeMonitor(monitor) }
                responder?.invalidate()
            }

            override func hitTest(_ point: NSPoint) -> NSView? { nil }

            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                stopWatching()
                guard let window else { return }
                let watched: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
                monitor = NSEvent.addLocalMonitorForEvents(matching: watched) { [weak self] event in
                    MainActor.assumeIsolated { self?.take(event) }
                    return event
                }
                responder = window.observe(\.firstResponder) { [weak self] _, _ in
                    // Told as the focus moves, the chat turns active once the move is done.
                    Task { @MainActor in
                        guard let self, self.holdsFocus else { return }
                        self.activate()
                    }
                }
            }

            func stopWatching() {
                if let monitor { NSEvent.removeMonitor(monitor) }
                monitor = nil
                responder?.invalidate()
                responder = nil
            }

            /// take follows a press of the window, as the monitor hands it over before any view has it.
            func take(_ event: NSEvent) {
                guard let window, event.window === window,
                    bounds.contains(convert(event.locationInWindow, from: nil))
                else { return }
                activate()
                // Once the view under the pointer had the press, and took the focus if it takes it.
                RunLoop.main.perform(inModes: [.default]) { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, !self.holdsFocus else { return }
                        self.focusComposer()
                    }
                }
            }

            /// holdsFocus says the view that has the focus of its window lies within its bounds. A
            /// view its container clips away entirely, as the field of the search sliding into the
            /// sidebar over the chats, lies nowhere.
            var holdsFocus: Bool {
                guard let window, let responder = window.firstResponder as? NSView, responder !== window.contentView
                else { return false }
                let shown = responder.visibleRect
                guard !shown.isEmpty else { return false }
                let visible = responder.convert(shown, to: nil)
                return convert(bounds, to: nil).contains(CGPoint(x: visible.midX, y: visible.midY))
            }
        }
    }
#endif
