import DesignSystem
import FeatureCore
import Kit
import NewSession
import Onboarding
import Sidebar
import SwiftUI
import Tasks

#if os(macOS)
    import AppKit
#endif

/// HublooWindow is the main window: the sidebar, the chats and the inspector, in three resizable
/// columns whose widths it remembers, under one header row centred on the traffic lights. The centre
/// shows the session open, alone, or the chats of its group side by side, each with its own header
/// and composer, the active one outlined; the inspector follows the active chat. The chat and the
/// inspector of a session are slots, given the id of the session; the new session of ⌘N fills the
/// centre and hides the inspector; files dropped anywhere on the window go with its first message.
/// The button at the end of the header row, or ⌥⌘I, hides the inspector of a session and shows it
/// again. Chats side by side keep their minimum width: when the window cannot hold them, the
/// inspector hides for that view, then the window widens as far as its screen allows. On the first
/// launch, the onboarding comes first, then the import options of each machine added, once.
///
/// While the user looks at their tasks, the board of a space or the page of a task takes the centre.
/// The page of a task has its small chat in place of the inspector, hidden and shown the same way.
///
/// It reads the Store, the SettingsModel and the Navigation from the environment.
public struct HublooWindow<Chat: View, Inspector: View>: View {
    let secrets: any SecretStore
    let chat: (String) -> Chat
    let inspector: (String) -> Inspector
    @Environment(Store.self) private var store
    @Environment(SettingsModel.self) private var settings
    @Environment(Navigation.self) private var navigation
    @Environment(MachineConnections.self) private var connections: MachineConnections?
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
        let columns = navigation.shownColumns
        let chats = max(columns.count, 1)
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
                    chats: chats, pane: isInspectorVisible ? pane : nil,
                    sidebar: { SidebarView(onOpenSettings: { openSettings() }, tasks: { TaskSidebar() }) },
                    center: {
                        // Chats side by side each read their own insets over these.
                        center(columns).cardHeader(underToggle: navigation.sideColumn != nil && !isInspectorVisible)
                    },
                    side: side
                )
                .environment(\.isFullScreen, isFullScreen)
                .modifier(NewSessionWindowDrop(isEnabled: columns.isEmpty && !navigation.tasks.isShown))
                .onGeometryChange(for: Bool.self) { proxy in
                    ColumnLayout.fitsInspector(total: proxy.size.width, chats: chats, side: navigation.sideColumn)
                } action: { fits in
                    inspectorFits = fits
                }
                .overlay(alignment: .topTrailing) {
                    // Over the header of the inspector, or over the card of the last chat once the
                    // inspector is hidden: at the same place either way.
                    if navigation.canToggleInspector {
                        InspectorToggle(
                            isShown: isInspectorVisible, isEnabled: canToggleInspector(chats: chats),
                            isTaskChat: navigation.sideColumn != .inspector
                        ) {
                            toggleInspector(chats: chats)
                        }
                        .arriving()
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
        // The File and Session menus run the commands of the chats side by side of this window.
        .focusedSceneValue(\.chatColumnCommands, columnCommands)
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
        .onChange(of: room.screenWidth, initial: true) { _, width in
            navigation.chatsThatFit = width.map(ColumnLayout.chatsThatFit(width:)) ?? .max
        }
        // A session that joins a group, by a drop, ⌘D or ⌘-click, keeps the row of the group in place.
        .onChange(of: navigation.lastPlaced) { _, placed in
            if let placed { keepGroupInPlace(joinedBy: placed.sessionID) }
        }
        .task {
            // A session deleted, archived or gone with its machine leaves no window open on it.
            await navigation.followRemovals(of: store)
        }
    }

    /// isInspectorVisible says the inspector, or the small chat of a task in its place, shows: the
    /// user did not hide it, and the window holds it beside the chats.
    private var isInspectorVisible: Bool {
        navigation.isSideColumnShown && inspectorFits
    }

    /// canToggleInspector says the inspector can be hidden, or shown again: the window holds it beside
    /// the chats, or its screen lets it widen to.
    private func canToggleInspector(chats: Int) -> Bool {
        isInspectorVisible || inspectorFits
            || room.fits(ColumnLayout.minimumWidthWithInspector(chats: chats, side: navigation.sideColumn))
    }

    /// toggleInspector hides the inspector, or shows it again: where the window cannot hold it beside
    /// the chats, it widens as far as the screen allows.
    private func toggleInspector(chats: Int) {
        if isInspectorVisible {
            navigation.toggleInspector()
            return
        }
        if !navigation.isSideColumnShown { navigation.toggleInspector() }
        if !inspectorFits {
            room.widen(toAtLeast: ColumnLayout.minimumWidthWithInspector(chats: chats, side: navigation.sideColumn))
        }
    }

    /// inspectorCommand is what the View menu offers for the inspector, nil on the new session.
    private func inspectorCommand(chats: Int) -> InspectorCommand? {
        guard let column = navigation.sideColumn else { return nil }
        return InspectorCommand(
            isShown: isInspectorVisible, isEnabled: canToggleInspector(chats: chats), isTaskChat: column != .inspector
        ) {
            toggleInspector(chats: chats)
        }
    }

    /// offeredMachine is this Mac, connected, when its import options were never offered.
    private var offeredMachine: OfferedMachine? {
        OfferedMachine.next(
            settings: settings.settings, info: store.machineInfo, localMachineID: connections?.localMachineID
        ) {
            store.connectionState(of: $0) == .live
        }
    }

    /// center is the card of what the user looks at, or the cards of the chats. A page comes in on its card,
    /// which stays; a chat shows at once.
    @ViewBuilder private func center(_ columns: [ChatColumn]) -> some View {
        if navigation.tasks.isShown {
            TasksView(secrets: secrets)
                .clipShape(.rect(cornerRadius: Radius.card))
                // Behind the page: the shadow of a surface falls from each thing laid on it as well.
                .background { Color.clear.surface(.card) }
        } else if columns.isEmpty {
            NewSessionView(secrets: secrets)
                .arriving()
                .surface(.card)
                .zIndex(1)
                // Fades over the chat its first message opens; any other chat takes its place at once.
                .transition(
                    .asymmetric(
                        insertion: .identity,
                        removal: navigation.newSessionHandsOver ? .opacity.animation(Motion.handOff) : .identity))
        } else {
            let room = room
            let secrets = secrets
            ChatColumns(
                columns: columns, active: navigation.activeColumn, isInspectorShown: isInspectorVisible,
                fits: { room.fits(ColumnLayout.minimumWidth(chats: $0)) }, chat: chat,
                draft: { NewSessionView(secrets: secrets, draft: $0) })
        }
    }

    /// pane is what the last column holds, hidden or not: the inspector of the active chat, empty while the
    /// active chat has no session yet, the chat beside of ⌘D or the new chat of a task, so that the column
    /// keeps its place and nothing moves. Beside the page of a task, it is its small chat.
    private var pane: SidePane? {
        guard let column = navigation.sideColumn else { return nil }
        if case .taskChat(let taskID) = column { return .taskChat(taskID) }
        if let id = navigation.inspectedSessionID { return .session(id) }
        return navigation.newSessionTask == nil ? .empty : .newChat
    }

    /// side draws what the last column holds.
    @ViewBuilder private func side(_ pane: SidePane) -> some View {
        switch pane {
        case .taskChat(let taskID): TaskChatColumn(taskID: taskID, secrets: secrets, chat: chat).id(taskID)
        case .session(let id): inspector(id)
        case .newChat: InspectorPlaceholder()
        case .empty: theme.background
        }
    }

    /// columnCommands are the commands of the chats side by side: ⌘D opens a new chat beside the
    /// active one, as far as the screen holds it, ⌘⌥← and ⌘⌥→ step between the chats, and ⌘W takes
    /// the active chat out of its group, or closes the chat beside, while the window shows several.
    private var columnCommands: ChatColumnCommands {
        ChatColumnCommands(
            newChatBeside: newChatBeside, previousChat: stepChat(.previous), nextChat: stepChat(.next),
            closeChat: closeChat)
    }

    /// newChatBeside opens a new chat beside the active one, on its machine and in its folder, or
    /// refuses where the screen holds no chat more; nil without a session open.
    private var newChatBeside: (@MainActor () -> Void)? {
        guard !navigation.tasks.isShown, let anchor = navigation.selectedSessionID else { return nil }
        let navigation = navigation
        let store = store
        return {
            if !navigation.openDraft(machineID: store.machine(of: anchor), folder: store.session(anchor)?.cwd) {
                Self.refuse()
            }
        }
    }

    /// stepChat makes the chat before or after the active one active, nil at an end.
    private func stepChat(_ direction: ChatGroups.Direction) -> (@MainActor () -> Void)? {
        guard navigation.adjacentColumn(direction) != nil else { return nil }
        let navigation = navigation
        return { navigation.stepChat(direction) }
    }

    /// closeChat is what ⌘W does while the window shows several chats: close the chat beside when it
    /// is the active chat, or when it stands beside a session alone, else take the active chat out of
    /// its group, its agent going on alone.
    private var closeChat: (@MainActor () -> Void)? {
        let navigation = navigation
        switch navigation.activeColumn {
        case .draft: return { navigation.closeDraft() }
        case .session(let active) where navigation.shownColumns.count > 1:
            if navigation.shownGroup == nil { return { navigation.closeDraft() } }
            return { navigation.leaveGroup(active) }
        case .session, nil: return nil
        }
    }

    /// keepGroupInPlace writes the session that joined a group next to it in the manual order, when
    /// it would otherwise bring the row of the group up with it.
    private func keepGroupInPlace(joinedBy sessionID: String) {
        guard
            let order = SidebarLists.orderKeepingGroup(
                joinedBy: sessionID, groups: navigation.groups, sessions: store.sessions(),
                order: settings.settings.order)
        else { return }
        try? settings.update { $0.order.sessions = order }
    }

    /// refuse tells, with the sound of the Mac, a key that has nothing to do.
    private static func refuse() {
        #if os(macOS)
            NSSound.beep()
        #endif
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

#Preview("Light", traits: .fixedLayout(width: Size.windowWidth, height: Size.windowHeight)) {
    HublooWindow(secrets: InMemorySecretStore()) { id in
        ChatPlaceholder(sessionID: id)
    } inspector: { _ in
        InspectorPlaceholder()
    }
    .previewEnvironment(.light, navigation: Navigation(selection: .session("s1")))
}

#Preview("Dark", traits: .fixedLayout(width: Size.windowWidth, height: Size.windowHeight)) {
    HublooWindow(secrets: InMemorySecretStore()) { id in
        ChatPlaceholder(sessionID: id)
    } inspector: { _ in
        InspectorPlaceholder()
    }
    .previewEnvironment(.dark)
}
