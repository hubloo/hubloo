import DesignSystem
import FeatureCore
import Kit
import NewSession
import Onboarding
import Sidebar
import SwiftUI

/// HublooWindow is the main window: the sidebar, the chats and the inspector, in three resizable
/// columns whose widths it remembers, under one header row centred on the traffic lights. The centre
/// shows the session open, alone, or the chats of its group side by side, each with its own header
/// and composer, the active one outlined; the inspector follows the active chat. The chat and the
/// inspector of a session are slots, given the id of the session; the new session of ⌘N fills the
/// centre and hides the inspector. The button at the end of the header row, or ⌥⌘I, hides the
/// inspector of a session and shows it again. Chats side by side keep their minimum width: when the
/// window cannot hold them, the inspector hides for that view, then the window widens as far as its
/// screen allows. On the first launch, the onboarding comes first, then the import options of each
/// machine added, once.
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
    /// inspectorFits says the window holds the inspector beside the chats shown.
    @State private var inspectorFits = true
    /// room is the room the screen leaves the window.
    @State private var room = WindowRoom()

    /// HublooWindow builds the chat and the inspector of a session with chat and inspector; secrets
    /// go with the settings of a new session.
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
        let shown = navigation.shownSessionIDs
        let chats = max(shown.count, 1)
        WindowFrame(
            minWidth: room.minimumWidth(ColumnLayout.minimumWidth(chats: chats)), minHeight: ShellLayout.minimumHeight
        ) {
            if !settings.settings.profile.onboarded {
                OnboardingView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let machine = offeredMachine {
                ImportOfferView(machine: machine, socketPath: UnixSocketTransport.localMachine.path)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ColumnsView(
                    chats: chats,
                    sidebar: { SidebarView(onOpenSettings: { openSettings() }) },
                    center: { center(shown) },
                    inspector: isInspectorVisible ? navigation.inspectedSessionID.map { id in { inspector(id) } } : nil
                )
                .environment(\.isFullScreen, isFullScreen)
                .onGeometryChange(for: Bool.self) { proxy in
                    ColumnLayout.fitsInspector(total: proxy.size.width, chats: chats)
                } action: { fits in
                    inspectorFits = fits
                }
                .overlay(alignment: .topTrailing) {
                    // Over the header of the inspector, or over the card of the last chat once the
                    // inspector is hidden: at the same place either way.
                    if navigation.canToggleInspector {
                        InspectorToggle(isShown: isInspectorVisible, isEnabled: canToggleInspector(chats: chats)) {
                            toggleInspector(chats: chats)
                        }
                        .padding(.top, Size.titleBarInset)
                        .padding(.trailing, ShellLayout.inspectorToggleInset)
                    }
                }
            }
        }
        .background(theme.background)
        #if os(macOS)
            .background { WindowToolbar { isFullScreen = $0 } }
            .background { WindowRoomReader(room: room) }
        #endif
        // The View menu shows or hides the inspector of this window wherever its focus is.
        .focusedSceneValue(\.inspectorCommand, inspectorCommand(chats: chats))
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
        // Chats side by side that the window cannot hold widen it, as far as the screen allows.
        .onChange(of: chats, initial: true) { _, chats in
            room.widen(toAtLeast: ColumnLayout.minimumWidth(chats: chats))
        }
        .task {
            // A session deleted, archived or gone with its machine leaves no window open on it.
            await navigation.followRemovals(of: store)
        }
    }

    /// isInspectorVisible says the inspector shows: a session is open, the user did not hide it, and
    /// the window holds it beside the chats.
    private var isInspectorVisible: Bool {
        navigation.isInspectorShown && inspectorFits
    }

    /// canToggleInspector says the inspector can be hidden, or shown again: the window holds it beside
    /// the chats, or its screen lets it widen to.
    private func canToggleInspector(chats: Int) -> Bool {
        isInspectorVisible || inspectorFits || room.fits(ColumnLayout.minimumWidthWithInspector(chats: chats))
    }

    /// toggleInspector hides the inspector, or shows it again: where the window cannot hold it beside
    /// the chats, it widens as far as the screen allows.
    private func toggleInspector(chats: Int) {
        if isInspectorVisible {
            navigation.toggleInspector()
            return
        }
        if !navigation.isInspectorShown { navigation.toggleInspector() }
        if !inspectorFits {
            room.widen(toAtLeast: ColumnLayout.minimumWidthWithInspector(chats: chats))
        }
    }

    /// inspectorCommand is what the View menu offers for the inspector, nil on the new session.
    private func inspectorCommand(chats: Int) -> InspectorCommand? {
        guard navigation.canToggleInspector else { return nil }
        return InspectorCommand(isShown: isInspectorVisible, isEnabled: canToggleInspector(chats: chats)) {
            toggleInspector(chats: chats)
        }
    }

    /// offeredMachine is the connected machine whose import options were never offered.
    private var offeredMachine: OfferedMachine? {
        OfferedMachine.next(settings: settings.settings, info: store.machineInfo) {
            store.connectionState(of: $0) == .live
        }
    }

    @ViewBuilder private func center(_ shown: [String]) -> some View {
        if shown.isEmpty {
            NewSessionView(secrets: secrets)
                .surface(.card)
                .zIndex(1)
                .transition(.asymmetric(insertion: .opacity, removal: .opacity.animation(Motion.handOff)))
        } else {
            let room = room
            ChatColumns(
                sessionIDs: shown, activeSessionID: navigation.selectedSessionID,
                isInspectorShown: isInspectorVisible, fits: { room.fits(ColumnLayout.minimumWidth(chats: $0)) },
                chat: chat)
        }
    }
}

/// ReadTracking decides when a session the window shows is recorded as seen, alone or beside the
/// other chats of its group: whenever it holds something unread while the window is in front, be it
/// when it shows, when it appears in the store after being opened, or when the agent writes to it
/// while the user watches.
public enum ReadTracking {
    /// Trigger is what the decision depends on; the window marks the session again each time it
    /// changes.
    public struct Trigger: Hashable, Sendable {
        /// sessionID is the session shown, nil on the new session.
        public var sessionID: String?
        /// isUnread tells the store holds the session and has it unread.
        public var isUnread: Bool
        /// isWindowActive tells the window is in front.
        public var isWindowActive: Bool

        /// Trigger describes the session shown and the window.
        public init(sessionID: String?, isUnread: Bool, isWindowActive: Bool) {
            self.sessionID = sessionID
            self.isUnread = isUnread
            self.isWindowActive = isWindowActive
        }

        /// needsMarking says the session shown has something unread that the user sees.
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

/// ViewTracking tells the service which sessions the window shows, alone or side by side: the
/// service brings the inspector of each up to date as soon as it is shown, the context its last turn left and the limits of the account
/// included, before any message is sent.
public enum ViewTracking {
    /// Trigger is what the telling depends on; the window tells the service again each time it
    /// changes.
    public struct Trigger: Hashable, Sendable {
        /// sessionID is the session shown, nil on the new session.
        public var sessionID: String?
        /// isReachable tells the store holds the session and its machine is connected.
        public var isReachable: Bool

        /// Trigger describes the session shown and its machine.
        public init(sessionID: String?, isReachable: Bool) {
            self.sessionID = sessionID
            self.isReachable = isReachable
        }

        /// viewedSessionID is the session to tell the service about: the one shown, once it can be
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
