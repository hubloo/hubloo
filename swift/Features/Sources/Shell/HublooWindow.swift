import DesignSystem
import FeatureCore
import Kit
import NewSession
import Onboarding
import Sidebar
import SwiftUI

/// HublooWindow is the main window: the sidebar, the chat and the inspector, in three resizable
/// columns whose widths it remembers, under one header row centred on the traffic lights. The chat
/// and the inspector of a session are slots, given the id of the session open; the new session of ⌘N
/// fills the centre and hides the inspector. The button at the end of the header row, or ⌥⌘I, hides
/// the inspector of a session and shows it again. On the first launch, the onboarding comes first,
/// then the import options of each machine added, once.
///
/// It reads the Store, the SettingsModel and the Navigation from the environment.
public struct HublooWindow<Chat: View, Inspector: View>: View {
    let secrets: any SecretStore
    let chat: (String) -> Chat
    let inspector: (String) -> Inspector
    @Environment(Store.self) private var store
    @Environment(SettingsModel.self) private var settings
    @Environment(Navigation.self) private var navigation
    @Environment(\.openSettings) private var openSettings
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// isFullScreen says the window is in full screen, as its toolbar tells.
    @State private var isFullScreen = false

    /// HublooWindow builds the chat and the inspector of the open session with chat and inspector;
    /// secrets go with the settings of a new session.
    public init(
        secrets: any SecretStore, @ViewBuilder chat: @escaping (String) -> Chat,
        @ViewBuilder inspector: @escaping (String) -> Inspector
    ) {
        self.secrets = secrets
        self.chat = chat
        self.inspector = inspector
    }

    public var body: some View {
        // swiftlint:disable:next redundant_discardable_let
        let _ = BodyCount.record(.window)
        WindowFrame(minWidth: ColumnLayout.minimumWidth, minHeight: ShellLayout.minimumHeight) {
            if !settings.settings.profile.onboarded {
                OnboardingView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let machine = offeredMachine {
                ImportOfferView(machine: machine, socketPath: UnixSocketTransport.localMachine.path)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ColumnsView(
                    sidebar: { SidebarView(onOpenSettings: { openSettings() }) },
                    center: { center },
                    inspector: navigation.inspectedSessionID.map { id in { inspector(id) } }
                )
                .environment(\.isFullScreen, isFullScreen)
                .overlay(alignment: .topTrailing) {
                    // Over the header of the inspector, or over the card of the chat once the
                    // inspector is hidden: at the same place either way.
                    if navigation.canToggleInspector {
                        InspectorToggle(isShown: navigation.isInspectorShown) { navigation.toggleInspector() }
                            .padding(.top, Size.titleBarInset)
                            .padding(.trailing, ShellLayout.inspectorToggleInset)
                    }
                }
            }
        }
        .background(theme.background)
        #if os(macOS)
            .background { WindowToolbar { isFullScreen = $0 } }
        #endif
        // The View menu shows or hides the inspector of this window wherever its focus is.
        .focusedSceneValue(\.inspectorCommand, InspectorCommand.of(navigation))
        .ignoresSafeArea(.container, edges: .top)
        .backgroundPreferenceValue(TitleBarControls.self) { anchors in
            #if os(macOS)
                // From the top of the window, over the title bar: laid in the safe area, the strip
                // would start under it and no click on the title bar would land in it.
                GeometryReader { proxy in
                    TitleBarDoubleClick(
                        stripHeight: ShellLayout.titleBarStrip, controls: anchors.map { proxy[$0] },
                        animates: settings.settings.appearance.animates(reduceMotion: reduceMotion))
                }
                .ignoresSafeArea()
            #endif
        }
        .appearance(of: settings.settings)
        .onChange(of: appearsActive, initial: true) { _, isActive in
            navigation.isWindowActive = isActive
        }
        .task {
            // A session deleted, archived or gone with its machine leaves no window open on it.
            await navigation.followRemovals(of: store)
        }
        .task(id: readTrigger) {
            guard let id = readTrigger.sessionID, readTrigger.needsMarking else { return }
            await ReadTracking.markRead { try await store.markRead(id) }
        }
        .task(id: viewTrigger) {
            guard let id = viewTrigger.viewedSessionID else { return }
            // The call captures the store alone, not the generic view, so it stays sendable.
            let store = store
            await ViewTracking.show { viewed in try await store.viewSession(id, viewed: viewed) }
        }
    }

    /// viewTrigger changes when the open session changes, appears in the store, or its machine
    /// connects again, so the service, which forgets it when it restarts, is told again.
    private var viewTrigger: ViewTracking.Trigger {
        let id = navigation.selectedSessionID
        let machine = id.flatMap { store.session($0) != nil ? store.machine(of: $0) : nil }
        return ViewTracking.Trigger(
            sessionID: id, isReachable: machine.map { store.connectionState(of: $0) == .live } ?? false)
    }

    /// offeredMachine is the connected machine whose import options were never offered.
    private var offeredMachine: OfferedMachine? {
        OfferedMachine.next(settings: settings.settings, info: store.machineInfo) {
            store.connectionState(of: $0) == .live
        }
    }

    /// readTrigger changes when the open session appears, turns unread or the window comes to the
    /// front, so the session is marked read again each time it gets something new while it is seen.
    private var readTrigger: ReadTracking.Trigger {
        let id = navigation.selectedSessionID
        return ReadTracking.Trigger(
            sessionID: id, isUnread: id.flatMap { store.session($0)?.unread } ?? false,
            isWindowActive: navigation.isWindowActive)
    }

    @ViewBuilder private var center: some View {
        if let id = navigation.selectedSessionID {
            // The chat is drawn at once under the new session it takes over from, which fades
            // only once the chat had the time to draw its rows, so the sent message never fades
            // into an empty card.
            chat(id).id(id)
                .environment(\.titleBarTopInset, ShellLayout.cardHeaderInset)
                .environment(
                    \.titleBarTrailingInset, navigation.isInspectorShown ? 0 : ShellLayout.hiddenInspectorHeaderInset
                )
                .transition(.asymmetric(insertion: .identity, removal: .opacity))
        } else {
            NewSessionView(secrets: secrets)
                .zIndex(1)
                .transition(.asymmetric(insertion: .opacity, removal: .opacity.animation(Motion.handOff)))
        }
    }
}

/// ReadTracking decides when the session open in the window is recorded as seen: whenever it holds
/// something unread while the window is in front, be it when it opens, when it appears in the store
/// after being opened, or when the agent writes to it while the user watches.
public enum ReadTracking {
    /// Trigger is what the decision depends on; the window marks the session again each time it
    /// changes.
    public struct Trigger: Hashable, Sendable {
        /// sessionID is the session open, nil on the new session.
        public var sessionID: String?
        /// isUnread tells the store holds the session and has it unread.
        public var isUnread: Bool
        /// isWindowActive tells the window is in front.
        public var isWindowActive: Bool

        /// Trigger describes the open session and the window.
        public init(sessionID: String?, isUnread: Bool, isWindowActive: Bool) {
            self.sessionID = sessionID
            self.isUnread = isUnread
            self.isWindowActive = isWindowActive
        }

        /// needsMarking says the open session has something unread that the user sees.
        public var needsMarking: Bool {
            sessionID != nil && isUnread && isWindowActive
        }
    }

    /// retryDelays are the waits between the attempts to mark a session read: a service that blinks
    /// would otherwise leave the dot on a session the user has seen.
    public static let retryDelays: [Duration] = [.milliseconds(500), .seconds(1), .seconds(2)]

    /// markRead runs mark, and again after each of delays while it fails, until it succeeds or the
    /// task is cancelled: the window cancels it when the session or its state changes.
    public static func markRead(
        isolation: isolated (any Actor)? = #isolation, delays: [Duration] = retryDelays,
        sleep: @Sendable (Duration) async throws -> Void = SystemClock.sleep,
        mark: () async throws -> Void
    ) async {
        for delay in [Duration.zero] + delays {
            do {
                if delay > .zero { try await sleep(delay) }
                try await mark()
                return
            } catch {
                if Task.isCancelled { return }
            }
        }
    }
}

/// ViewTracking tells the service which session the window shows: the service brings its inspector
/// up to date as soon as it is shown, the context its last turn left and the limits of the account
/// included, before any message is sent.
public enum ViewTracking {
    /// Trigger is what the telling depends on; the window tells the service again each time it
    /// changes.
    public struct Trigger: Hashable, Sendable {
        /// sessionID is the session open, nil on the new session.
        public var sessionID: String?
        /// isReachable tells the store holds the session and its machine is connected.
        public var isReachable: Bool

        /// Trigger describes the open session and its machine.
        public init(sessionID: String?, isReachable: Bool) {
            self.sessionID = sessionID
            self.isReachable = isReachable
        }

        /// viewedSessionID is the session to tell the service about: the one open, once it can be
        /// reached.
        public var viewedSessionID: String? {
            isReachable ? sessionID : nil
        }
    }

    /// show runs view with true, waits until the task is cancelled, then runs view with false: the
    /// window cancels it when the session leaves. A failure is left alone, the next change of the
    /// trigger telling the service again.
    public static func show(
        isolation: isolated (any Actor)? = #isolation,
        until wait: @Sendable () async -> Void = { while (try? await Task.sleep(for: .seconds(3600))) != nil {} },
        view: @escaping @Sendable (Bool) async throws -> Void
    ) async {
        try? await view(true)
        await wait()
        // The task is cancelled: the call that says the session left runs in a task of its own.
        await Task { try? await view(false) }.value
    }
}

/// ShellLayout holds the measures of the window.
public enum ShellLayout {
    /// minimumHeight is the shortest window.
    public static let minimumHeight = Size.windowMinimumHeight
    /// gutter is the gap around the card of the chat, part of the frame of the window: it keeps its
    /// size at every zoom.
    public static let gutter = Zoom.with(.actualSize) { Spacing.s }
    /// titleBarStrip is the height of the top of the window where a double click fills the screen,
    /// as on a title bar: the header row.
    public static let titleBarStrip = Size.titleBar
    /// cardHeaderInset is the gap from the top of the card of the chat to the line of the controls of
    /// the header row, which its header is centred on. The controls of a large zoom fill the header
    /// row: the header of the card then starts at the top of the card, never above it.
    public static var cardHeaderInset: CGFloat { max(Size.titleBarInset - gutter, 0) }
    /// inspectorToggleInset is the gap from the trailing edge of the window to the button of the
    /// inspector: the margin of the blocks of the inspector under it.
    public static var inspectorToggleInset: CGFloat { Spacing.m }
    /// hiddenInspectorHeaderInset is the room the header of the card of the chat leaves free at its
    /// trailing end while the inspector is hidden: the button of the inspector, from the edge of the
    /// card, and a gap.
    public static var hiddenInspectorHeaderInset: CGFloat {
        inspectorToggleInset + Size.profileBlock - gutter + Spacing.s
    }
}

#Preview("Light", traits: .fixedLayout(width: Size.windowWidth, height: Size.windowHeight)) {
    HublooWindow(secrets: InMemorySecretStore()) { id in
        ChatPlaceholder(sessionID: id)
    } inspector: { id in
        InspectorPlaceholder(sessionID: id)
    }
    .previewEnvironment(.light, navigation: Navigation(selection: .session("s1")))
}

#Preview("Dark", traits: .fixedLayout(width: Size.windowWidth, height: Size.windowHeight)) {
    HublooWindow(secrets: InMemorySecretStore()) { id in
        ChatPlaceholder(sessionID: id)
    } inspector: { id in
        InspectorPlaceholder(sessionID: id)
    }
    .previewEnvironment(.dark)
}
