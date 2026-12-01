import Composer
import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// The chat of a session: its title, editable with a click, the conversation in a lazy list that
/// loads older pages as it reaches them, and the composer floating over its bottom. The chat of a
/// sub-agent opens in place, under a breadcrumb back to the session, without title or composer.
///
/// It builds its model once, when it first appears: give it an `.id` of its session where the
/// session changes.
public struct ChatScreen: View {
    let sessionID: String
    let store: Store
    let outbox: ComposerOutbox
    let relaunch: Relaunch?
    let settings: SettingsModel?
    @State private var model: ChatModel?

    /// The chat of the session sessionID, reading and commanding through the Store, the messages
    /// written while the agent works waiting in the outbox of the app. relaunch serves a message
    /// relaunching an imported session; the composer follows settings, those of the app.
    public init(
        sessionID: String, store: Store, outbox: ComposerOutbox,
        relaunch: Relaunch? = nil, settings: SettingsModel? = nil
    ) {
        self.sessionID = sessionID
        self.store = store
        self.outbox = outbox
        self.relaunch = relaunch
        self.settings = settings
    }

    public var body: some View {
        if let model {
            ChatContent(model: model)
        } else {
            Color.clear.onAppear {
                model = ChatModel(
                    sessionID: sessionID, store: store, outbox: outbox, relaunch: relaunch, settings: settings)
            }
        }
    }
}

/// The chat drawn from its model.
struct ChatContent: View {
    let model: ChatModel
    @FocusState private var isRewindFocused: Bool
    @Environment(\.theme) private var theme

    public var body: some View {
        VStack(spacing: 0) {
            header
                .titleBarControl()
                .layoutMark(.chatTitle)
                .padding(.horizontal, Spacing.xl)
                .padding(.top, Spacing.l)
                .padding(.bottom, Spacing.m)
                .frame(maxWidth: .infinity, alignment: .leading)
            if model.loadFailed {
                // Above the conversation rather than over it: the first row stays in sight.
                FailureLine("Conversation non chargée", retry: { Task { await model.load() } })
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
                            ComposerView(model: model.composer, dock: rewindDock)
                                .layoutMark(.chatComposer)
                                .frame(maxWidth: Size.readableChat)
                                .padding(.horizontal, Spacing.xl)
                                .padding(.bottom, Spacing.l)
                        }
                    }
                }
        }
        // The title bar overlaps the top of the card: a surface spread over it would paint the card
        // up to the top of the window.
        .background(theme.surface, ignoresSafeAreaEdges: [])
        .focusable(model.rewind != nil)
        .focused($isRewindFocused)
        .focusEffectDisabled()
        .onKeyPress(keys: [.upArrow, .downArrow, .return, .escape], action: rewindKey)
        .onChange(of: model.rewind != nil) { _, isRewinding in isRewindFocused = isRewinding }
        .alert(model.failure ?? "", isPresented: isFailing) {
            Button("OK", role: .cancel) { model.dismissFailure() }
        }
        .task { await model.load() }
        .task(id: model.isReadOnly) { await model.followLiveness() }
    }

    @ViewBuilder private var header: some View {
        if let agent = model.openedAgent {
            Breadcrumb(parent: model.title, current: agent.name) {
                withAnimation(Motion.standard) { model.closeAgent() }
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
        return DockContent(
            question: "Revenir à « \(rewind.selected.text.prefix(80)) »",
            actions: scopes + [DockAction(id: "cancel", title: "Annuler", key: .escape) { model.cancelRewind() }])
    }

    /// The command the menu bar runs while the focus is in the conversation, out of the composer.
    private var stopCommand: ChatKeyCommands? {
        guard model.stopsOnEscape else { return nil }
        let composer = model.composer
        return ChatKeyCommands(stop: { Task { await composer.stop() } })
    }

    /// isFailing shows the alert of a refused action while the model holds one.
    private var isFailing: Binding<Bool> {
        Binding(get: { model.failure != nil }, set: { if !$0 { model.dismissFailure() } })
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

/// The conversation in a lazy list: it opens on the latest rows, follows the text being written
/// while the reader is at the bottom, leaves the reader where they are once they scroll up, and keeps
/// the rows in view when older ones load above them. It holds the last page of rows of a long
/// session, and the pages above as the reader reaches them (`TranscriptWindow`).
struct TranscriptList: View {
    let model: ChatModel
    @State private var position = ScrollPosition(edge: .bottom)
    @State private var follow = ScrollFollow()
    @State private var window = TranscriptWindow()

    var body: some View {
        let all = model.rows
        let rows = window.rows(of: all)
        let hidesRows = window.hidesRows(of: all)
        let rewind = model.rewind
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Spacing.l) {
                if hidesRows || (model.hasOlderItems && model.openedAgent == nil) {
                    PageMark(isLoading: !hidesRows)
                        // Once each time it comes into view, and again when rows load: the page they
                        // bring may stand above the rows held. A page brought pushes it out of view,
                        // so the pages never come several at a time.
                        .task(id: all.count) {
                            if hidesRows { window.extend(all) } else { await model.loadOlder() }
                        }
                }
                ForEach(rows) { row in
                    TranscriptRowView(row: row, model: model)
                        .opacity(Self.opacity(of: row, during: rewind))
                        .id(row.id)
                }
            }
            .frame(maxWidth: Size.readableChat)
            .padding(.horizontal, Spacing.xl)
            .padding(.top, Spacing.xl)
            .padding(.bottom, Spacing.l)
            .frame(maxWidth: .infinity)
        }
        // The bottom anchors where the list opens, never a change of size: the list follows the text
        // and keeps the rows in view itself, so a detail opening under a chip never moves it. A
        // conversation shorter than the view starts at its top, where the new session left the
        // first message.
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(.top, for: .alignment)
        .scrollPosition($position)
        .onScrollGeometryChange(for: ScrollMetrics.self, of: ScrollMetrics.init) { old, new in
            switch follow.scrolled(from: old, to: new) {
            case .pinToBottom: position.scrollTo(edge: .bottom)
            case .moveTo(let offset): position.scrollTo(y: offset)
            case .none: break
            }
            // The window reads where the reader is, not whether the list follows them: sizes still
            // settling while they scroll leave the follow as it was.
            if new.distanceToBottom > Size.followDistance {
                if window.firstID == nil { window.hold(all) }
            } else if follow.isPinned, window.firstID != nil {
                window.collapse()
            }
        }
        .onChange(of: rows.first?.id) { old, new in
            // Rows came above the first one when it is still there, further down.
            if let old, old != new, rows.contains(where: { $0.id == old }) { follow.didPrepend() }
        }
        .onAppear {
            let follow = $follow
            model.willToggleDetail = { follow.wrappedValue.didToggle() }
        }
        .animation(Motion.quick, value: rewind)
    }

    /// While the rewind chooses, every row fades but the messages of the user, and the chosen one
    /// stands out from the others.
    static func opacity(of row: TranscriptRow, during rewind: RewindState?) -> Double {
        guard let rewind else { return 1 }
        guard case .user(let user) = row, user.isConfirmed else { return Opacity.receded }
        return user.id == rewind.selected.id ? 1 : Opacity.unchosen
    }
}

/// The mark at the top of the list that brings the page above when it comes into view. The rows
/// the window holds back come at once, so it shows nothing for them; it turns while the items above
/// come from the service. A spinner left turning out of view, once a page pushed it up, kept the
/// main thread busy for frames on end, while the reader scrolled.
private struct PageMark: View {
    let isLoading: Bool

    var body: some View {
        if isLoading {
            Spinner(size: .medium).frame(maxWidth: .infinity)
        } else {
            Color.clear.frame(maxWidth: .infinity).frame(height: IconSize.medium.points)
        }
    }
}

/// ScrollMetrics is what the list needs of the geometry of its scroll view.
struct ScrollMetrics: Equatable {
    var offset: CGFloat
    var contentHeight: CGFloat
    var containerHeight: CGFloat

    init(offset: CGFloat, contentHeight: CGFloat, containerHeight: CGFloat) {
        self.offset = offset
        self.contentHeight = contentHeight
        self.containerHeight = containerHeight
    }

    init(_ geometry: ScrollGeometry) {
        self.init(
            offset: geometry.contentOffset.y, contentHeight: geometry.contentSize.height,
            containerHeight: geometry.containerSize.height)
    }

    /// How far the bottom of the content is below the bottom of the view.
    var distanceToBottom: CGFloat { contentHeight - offset - containerHeight }
}

/// ScrollFollow decides where the list goes when its content changes. A reader at the bottom stays
/// pinned to it as the agent writes; a reader who scrolled up is never moved, and when older rows
/// load above them the offset grows by their height, so the rows they read stay in place.
struct ScrollFollow: Equatable {
    /// Where the list moves.
    enum Action: Equatable {
        case none
        case pinToBottom
        case moveTo(CGFloat)
    }

    private(set) var isPinned = true
    private var isPrepending = false
    private var isToggling = false

    /// Older rows were added above the first one: the next growth of the content is theirs.
    mutating func didPrepend() {
        isPrepending = true
    }

    /// The reader opens or closes a detail: the next change of the geometry is theirs. The list goes
    /// back to the offset it was at, even at the bottom edge, so the content that opens grows below
    /// the row clicked rather than pushing it from under the pointer. It stays pinned only if its
    /// bottom is still in view. A toggle that changes no height ends with that first change.
    mutating func didToggle() {
        isToggling = true
    }

    /// What follows a change of the geometry. Only a move of the reader, the content keeping its
    /// height, or a detail they open or close, changes whether the list is pinned: a growth of the
    /// agent never unpins it.
    mutating func scrolled(from old: ScrollMetrics, to new: ScrollMetrics) -> Action {
        let growth = new.contentHeight - old.contentHeight
        if isToggling {
            isToggling = false
            if growth != 0 {
                // A detail closed at the bottom leaves less to scroll: the list keeps what remains.
                let kept = min(old.offset, max(new.contentHeight - new.containerHeight, 0))
                isPinned = new.contentHeight - kept - new.containerHeight <= Size.followDistance
                return new.offset == kept ? .none : .moveTo(kept)
            }
        }
        guard growth != 0 else {
            isPinned = new.distanceToBottom <= Size.followDistance
            return .none
        }
        if isPinned { return .pinToBottom }
        if isPrepending, growth > 0 {
            isPrepending = false
            return .moveTo(new.offset + growth)
        }
        return .none
    }
}
