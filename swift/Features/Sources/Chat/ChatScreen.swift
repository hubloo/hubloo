import Composer
import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// The chat of a session: its title, editable with a click, the conversation in a lazy list that
/// loads older pages as it reaches them, and the composer floating over its bottom. The chat of a
/// sub-agent opens in place, under a breadcrumb back to the session, without title or composer.
/// Files dropped anywhere on it go into its composer (ChatFileDrop).
///
/// It builds its model once, when it first appears: give it an `.id` of its session where the
/// session changes. Its composer gets back what it held and had not sent as it showed last, which the
/// navigation of the window keeps.
public struct ChatScreen: View {
    let sessionID: String
    let store: Store
    let relaunch: Relaunch?
    let settings: SettingsModel?
    @State private var model: ChatModel?
    /// The navigation of the window, absent from a preview.
    @Environment(Navigation.self) private var navigation: Navigation?

    /// The chat of the session sessionID, reading and commanding through the Store. relaunch serves
    /// a message relaunching an imported session; the composer follows settings, those of the app.
    public init(sessionID: String, store: Store, relaunch: Relaunch? = nil, settings: SettingsModel? = nil) {
        self.sessionID = sessionID
        self.store = store
        self.relaunch = relaunch
        self.settings = settings
    }

    public var body: some View {
        if let model {
            ChatContent(model: model)
        } else {
            Color.clear.onAppear {
                let built = ChatModel(
                    sessionID: sessionID, store: store, relaunch: relaunch, settings: settings,
                    drafts: navigation?.composerDrafts)
                if let settings {
                    // A fork is a new chat: its folder comes into the list of the user.
                    built.onFork = { [store, sessionID] _ in
                        Task { await FolderKeeper.addFolder(of: sessionID, store: store, settings: settings) }
                    }
                }
                built.onOpenSender = { [navigation, store] in
                    // The session may have gone since its message was laid out.
                    if store.session($0) != nil { navigation?.openMainChat($0) }
                }
                model = built
            }
        }
    }
}

/// The chat drawn from its model.
struct ChatContent: View {
    let model: ChatModel
    @FocusState private var isRewindFocused: Bool
    /// The reason the user gives as they decline the question of a card.
    @State private var declineReason = ""
    @Environment(\.theme) private var theme
    /// The navigation of the window, absent from a preview.
    @Environment(Navigation.self) private var navigation: Navigation?
    /// Where the header row of the window crosses the card: the line the header is centred on, and
    /// the room a control of the window takes over its end.
    @Environment(\.titleBarTopInset) private var titleBarTopInset
    @Environment(\.titleBarTrailingInset) private var titleBarTrailingInset
    /// Whether the chat shows beside the other chats of its group: its title may be dragged then.
    @Environment(\.isInGroup) private var isInGroup
    /// Whether the chat is the small one beside the page of a task: it shows no title.
    @Environment(\.isSmallChat) private var isSmallChat

    public var body: some View {
        VStack(spacing: 0) {
            header
                .titleBarControl()
                .layoutMark(.chatTitle)
                .padding(.leading, Spacing.chatSide)
                .padding(.trailing, max(Spacing.chatSide, titleBarTrailingInset))
                // On the line of the traffic lights, with "Hubloo" and "Session", and as far above
                // the conversation as under the top of the card: it stands centred between them.
                .frame(height: Size.profileBlock)
                .padding(.vertical, titleBarTopInset)
                .frame(maxWidth: .infinity, alignment: .leading)
            if model.loadFailed {
                // Above the conversation rather than over it: the first row stays in sight.
                FailureLine(
                    String(localized: "Conversation not loaded", bundle: #bundle),
                    retry: { Task { await model.load() } }
                )
                .padding(.bottom, Spacing.s)
            }
            TranscriptList(model: model)
                .layoutMark(.conversation)
                // The composer reads Escape while it has the focus; anywhere else in the
                // conversation, as in a selected text, Escape still stops the agent. A sheet, a
                // popover or the title being edited keep their own.
                .onKeyPress(.escape) {
                    navigation?.stayInChat()
                    if model.escapeInConversation() { return .handled }
                    // The rewind takes its own Escape, further up.
                    guard model.rewind == nil, let navigation else { return .ignored }
                    return navigation.returnToTasks(from: model.sessionID) ? .handled : .ignored
                }
                .focusedValue(\.chatKeyCommands, stopCommand)
                .safeAreaInset(edge: .bottom) {
                    if model.openedAgent == nil {
                        if model.isReadOnly {
                            ReadOnlyMark(help: SessionPresentation.readOnlyHelp)
                                .layoutMark(.chatComposer)
                                .frame(maxWidth: .infinity)
                                .padding(.bottom, Spacing.l)
                        } else {
                            // The rewind holds the keys while it chooses a message.
                            ComposerView(model: model.composer, dock: rewindDock, regainsFocus: model.rewind == nil)
                                .layoutMark(.chatComposer)
                                .frame(maxWidth: Size.composer)
                                .padding(.horizontal, isSmallChat ? Spacing.m : Spacing.xl)
                                .padding(.bottom, isSmallChat ? Spacing.m : Spacing.l)
                                .frame(maxWidth: .infinity)
                        }
                    }
                }
                // A question of a card, a button that asks first or its element: its own sheet, apart
                // from the alert of a failure.
                .confirmation(model.pendingCardConfirmation?.confirmation, subject: pendingCardConfirmation) {
                    model.answer($0, confirmed: true)
                }
                // A decline that asks why: a sheet of the Mac, whose title and field are the app's
                // words, the question of the agent quoted under the title, its reason optional. An
                // alert rather than a confirmation, for its field.
                .alert(
                    Text("Refuse this request?", bundle: #bundle), isPresented: isDeclining,
                    presenting: model.pendingDecline
                ) { decline in
                    TextField(
                        String(localized: "Reason for the agent (optional)", bundle: #bundle), text: $declineReason)
                    Button(String(localized: "Refuse", bundle: #bundle)) {
                        let reason = declineReason
                        declineReason = ""
                        Task { await model.confirmDecline(decline, comment: reason) }
                    }
                    Button(String(localized: "Cancel", bundle: #bundle), role: .cancel) {
                        declineReason = ""
                        model.cancelDecline()
                    }
                } message: { decline in
                    Text("“\(decline.title)”", bundle: #bundle)
                }
        }
        // The title bar overlaps the top of the card: a surface spread over it would paint the card
        // up to the top of the window.
        .background(theme.surface, ignoresSafeAreaEdges: [])
        .modifier(ChatFileDrop(model: model))
        .focusable(model.rewind != nil)
        .focused($isRewindFocused)
        .focusEffectDisabled()
        .onKeyPress(keys: [.upArrow, .downArrow, .return, .escape], action: rewindKey)
        .onChange(of: model.rewind != nil) { _, isRewinding in isRewindFocused = isRewinding }
        .confirmation(model.failure.map { Confirmation.alert($0) }, subject: failure) { _ in }
        .onChange(of: navigation?.mainChatRequest) { _, request in model.follow(request) }
        .task { await model.load() }
        .task(id: model.isReadOnly) { await model.followLiveness() }
        .onDisappear { model.close() }
    }

    @ViewBuilder private var header: some View {
        if let agent = model.openedAgent {
            Breadcrumb(parent: model.title, current: agent.name) {
                withAnimation(Motion.standard) { model.closeAgent() }
            }
        } else if isSmallChat {
            Color.clear
        } else if isInGroup {
            // Dragged onto another chat, the chat moves there; onto the sidebar, it leaves its group.
            EditableTitle(model.title) { title in Task { await model.rename(title) } }
                .onDrag {
                    navigation?.draggedSessionID = model.sessionID
                    navigation?.isDraggingTitle = true
                    return SessionDrag.provider(for: model.sessionID)
                }
        } else {
            EditableTitle(model.title) { title in Task { await model.rename(title) } }
        }
    }

    /// The dock of the rewind, once a message is chosen: what to restore.
    private var rewindDock: DockContent? {
        guard let rewind = model.rewind, rewind.isConfirming else { return nil }
        let scopes = RewindScope.allCases.enumerated().map { index, scope in
            DockAction(id: scope.title, title: scope.title, isPrimary: index == 0, key: index == 0 ? .return : nil) {
                Task { await model.performRewind(scope) }
            }
        }
        let quoted = String(rewind.selected.shownText.prefix(80))
        return DockContent(
            question: String(localized: "Go back to “\(quoted)”", bundle: #bundle),
            actions: scopes + [
                DockAction(id: "cancel", title: String(localized: "Cancel", bundle: #bundle), key: .escape) {
                    model.cancelRewind()
                }
            ])
    }

    /// The command the menu bar runs while the focus is in the conversation, out of the composer.
    private var stopCommand: ChatKeyCommands? {
        guard model.stopsOnEscape else { return nil }
        let composer = model.composer
        return ChatKeyCommands(stop: { Task { await composer.stop() } })
    }

    /// failure is the refused action the alert tells while the model holds one; closing the alert
    /// lets go of it.
    private var failure: Binding<String?> {
        Binding(get: { model.failure }, set: { if $0 == nil { model.dismissFailure() } })
    }

    /// pendingCardConfirmation is the question of a card the sheet asks; closing the sheet answers no,
    /// unless its action answered yes first.
    private var pendingCardConfirmation: Binding<PendingCardConfirmation?> {
        Binding(
            get: { model.pendingCardConfirmation },
            set: { closed in
                guard closed == nil, let question = model.pendingCardConfirmation else { return }
                model.closeConfirmation(question)
            })
    }

    /// isDeclining tells the sheet asking why the user declines a card shows; closing it lets go of
    /// the card.
    private var isDeclining: Binding<Bool> {
        Binding(get: { model.pendingDecline != nil }, set: { if !$0 { model.cancelDecline() } })
    }

    private func rewindKey(_ press: KeyPress) -> KeyPress.Result {
        guard let rewind = model.rewind, !rewind.isConfirming else { return .ignored }
        switch press.key {
        case .upArrow: model.moveRewind(by: -1)
        case .downArrow: model.moveRewind(by: 1)
        case .return: model.confirmRewind()
        default: model.cancelRewind()
        }
        return .handled
    }
}

/// The conversation, in an AppKit table that lays out each row once and scrolls on the render
/// server (`TranscriptTable`): it opens on the latest rows, follows the text being written while the
/// reader is at the bottom, and leaves the reader where they are once they scroll up. It runs under
/// the composer, which floats over its bottom.
struct TranscriptList: View {
    let model: ChatModel

    var body: some View {
        GeometryReader { proxy in
            TranscriptTable(model: model, bottomInset: proxy.safeAreaInsets.bottom)
                .ignoresSafeArea(edges: .bottom)
        }
    }

    /// While the rewind chooses, every row fades but the messages of the user, and the chosen one
    /// stands out from the others.
    static func opacity(of row: TranscriptRow, during rewind: RewindState?) -> Double {
        guard let rewind else { return 1 }
        guard case .user(let user) = row, user.isConfirmed else { return Opacity.receded }
        return user.id == rewind.selected.id ? 1 : Opacity.unchosen
    }
}
