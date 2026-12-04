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
/// session changes.
public struct ChatScreen: View {
    let sessionID: String
    let store: Store
    let relaunch: Relaunch?
    let settings: SettingsModel?
    @State private var model: ChatModel?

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
                let built = ChatModel(sessionID: sessionID, store: store, relaunch: relaunch, settings: settings)
                if let settings {
                    // A fork is a new chat: its folder comes into the list of the user.
                    built.onFork = { [store, sessionID] _ in
                        Task { await FolderKeeper.addFolder(of: sessionID, store: store, settings: settings) }
                    }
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
    @Environment(\.theme) private var theme
    /// The navigation of the window, absent from a preview.
    @Environment(Navigation.self) private var navigation: Navigation?
    /// Where the header row of the window crosses the card: the line the header is centred on, and
    /// the room a control of the window takes over its end.
    @Environment(\.titleBarTopInset) private var titleBarTopInset
    @Environment(\.titleBarTrailingInset) private var titleBarTrailingInset
    /// Whether the chat shows beside the other chats of its group: its title may be dragged then.
    @Environment(\.isInGroup) private var isInGroup

    public var body: some View {
        VStack(spacing: 0) {
            header
                .titleBarControl()
                .layoutMark(.chatTitle)
                .padding(.leading, Spacing.chatSide)
                .padding(.trailing, max(Spacing.chatSide, titleBarTrailingInset))
                // On the line of the traffic lights, with "Hubloo" and "Session".
                .frame(height: Size.profileBlock)
                .padding(.top, titleBarTopInset)
                .padding(.bottom, Spacing.m)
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
                // The composer reads Escape while it has the focus; anywhere else in the
                // conversation, as in a selected text, Escape still stops the agent. A sheet, a
                // popover or the title being edited keep their own.
                .onKeyPress(.escape) { model.escapeInConversation() ? .handled : .ignored }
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
                                .padding(.horizontal, Spacing.xl)
                                .padding(.bottom, Spacing.l)
                                .frame(maxWidth: .infinity)
                                .backgroundPreferenceValue(ComposerLines.self) { lines in
                                    if let lines { band(under: lines) }
                                }
                        }
                    }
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
    }

    @ViewBuilder private var header: some View {
        if let agent = model.openedAgent {
            Breadcrumb(parent: model.title, current: agent.name) {
                withAnimation(Motion.standard) { model.closeAgent() }
            }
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

    /// The surface of the card under the lines above the composer, from their top to the bottom of
    /// the chat and across its whole width: the conversation runs under the composer, and its text
    /// would show through theirs as the reader scrolls. It ends at the bottom of the card, whose
    /// corners it rounds as the card does. It takes no press, so the wheel over it still scrolls the
    /// conversation.
    private func band(under lines: Anchor<CGRect>) -> some View {
        GeometryReader { proxy in
            let top = min(max(proxy[lines].minY, 0), proxy.size.height)
            theme.surface
                .clipShape(.rect(bottomLeadingRadius: Radius.card, bottomTrailingRadius: Radius.card))
                .frame(height: proxy.size.height - top)
                .layoutMark(.composerBand)
                .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .allowsHitTesting(false)
    }

    /// The dock of the rewind, once a message is chosen: what to restore.
    private var rewindDock: DockContent? {
        guard let rewind = model.rewind, rewind.isConfirming else { return nil }
        let scopes = RewindScope.allCases.enumerated().map { index, scope in
            DockAction(id: scope.title, title: scope.title, isPrimary: index == 0, key: index == 0 ? .return : nil) {
                Task { await model.performRewind(scope) }
            }
        }
        return DockContent(
            question: String(localized: "Go back to “\(String(rewind.selected.text.prefix(80)))”", bundle: #bundle),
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
