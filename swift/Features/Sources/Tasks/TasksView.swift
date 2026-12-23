import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// TasksView is the centre of the window while the tasks show: the board of a space, the page of a
/// task, its artefacts or its intention. It keeps the board of the store on the page shown, and moves
/// off what is deleted.
public struct TasksView: View {
    @Environment(Store.self) private var store
    @Environment(Navigation.self) private var navigation
    private let builder: SessionSettingsBuilder

    /// TasksView sends the secrets of secrets with the settings of an execution.
    public init(secrets: any SecretStore) {
        builder = SessionSettingsBuilder(secrets: secrets)
    }

    public var body: some View {
        let board = store.tasks
        @Bindable var place = navigation.tasks
        let tree = place.spaceID.flatMap(board.tree)
        // A stack, unlike a group, stands while it is empty: what moves to the first space runs in it.
        ZStack {
            if let spaces = board.spaces {
                if spaces.isEmpty {
                    StartPage(action: String(localized: "New space", bundle: #bundle)) {
                        await NewWork.space(in: board, navigation: place)
                    }
                } else if let spaceID = place.spaceID {
                    ArrivingPages(ShownPlace(spaceID: spaceID, place: place.place), first: .forward) { old, new in
                        ShownPlace.slide(from: old, to: new, spaces: spaces.map(\.id), tree: tree)
                    } content: { shown in
                        if let tree = board.tree(of: shown.spaceID),
                            let space = spaces.first(where: { $0.id == shown.spaceID })
                        {
                            page(of: shown.place, space: space, tree: tree)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            // Escape goes back, unless a text being edited, a menu or a sheet takes it first.
            Button {
                if let tree { place.back(in: tree) }
            } label: {
                Text(verbatim: "")
            }
            .keyboardShortcut(.cancelAction)
            .opacity(0)
            .accessibilityHidden(true)
        }
        .onChange(of: board.spaces?.map(\.id), initial: true) { _, ids in
            if let ids { place.settle(spaces: ids, tree: tree) }
        }
        .onChange(of: place.isGone(from: tree)) {
            if let ids = board.spaces?.map(\.id) { place.settle(spaces: ids, tree: tree) }
        }
        .confirmation(place.failure.map { .alert($0) }, subject: $place.failure) { _ in }
        .task(id: place.place) { await board.show(place.place.taskID, intention: place.place.isIntention) }
    }

    @ViewBuilder private func page(of place: TaskNavigation.Place, space: Hubloo_V1_Space, tree: TaskTree) -> some View
    {
        switch place {
        case .board:
            SpacePage(space: space, tree: tree)
        case .task(let id):
            if let task = tree.task(id) {
                TaskPageView(task: task, space: space, tree: tree, builder: builder)
            }
        case .intention(let id):
            if let task = tree.task(id) {
                IntentionPage(task: task, space: space, tree: tree)
            }
        case .artefacts(let id):
            if let task = tree.task(id) {
                ArtefactsPage(task: task, space: space, tree: tree)
            }
        }
    }
}

/// ShownPlace is what the centre shows: a place of a space.
struct ShownPlace: Hashable {
    let spaceID: String
    let place: TaskNavigation.Place

    /// slide is the way from a place to another: along the order of spaces from one space to another, else
    /// back to what holds the place left, as its task or one above in tree, and on to anything else.
    static func slide(from old: ShownPlace, to new: ShownPlace, spaces: [String], tree: TaskTree?) -> PageSlide {
        if old.spaceID != new.spaceID {
            let places = [old, new].map { spaces.firstIndex(of: $0.spaceID) ?? 0 }
            return places[1] < places[0] ? .backward : .forward
        }
        if old.place.taskID == new.place.taskID, case .task = new.place { return .backward }
        return TaskPresentation.slide(from: old.place.taskID, to: new.place.taskID, in: tree)
    }
}

/// StartPage is what the centre shows while there is nothing: a question, and the button that makes
/// the first thing.
struct StartPage: View {
    let action: String
    let perform: () async -> Void

    var body: some View {
        VStack(spacing: Spacing.l) {
            Text("Where do we start?", bundle: #bundle).textStyle(.title)
            ActionButton(action, style: .primary) { Task { await perform() } }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// PageHeader is the header row of a page, on the line of the traffic lights, over what the page
/// scrolls under it. What acts on the whole page stands in the corner of the card, where the button of the
/// last column stands on the pages that have one; a page has one or the other. The header leaves that
/// button its room once the column is hidden.
struct PageHeader<Content: View, Corner: View>: View {
    private let content: Content
    private let corner: Corner
    @Environment(\.titleBarTopInset) private var titleBarTopInset
    @Environment(\.titleBarTrailingInset) private var titleBarTrailingInset
    @Environment(\.cardCornerInset) private var cardCornerInset
    @Environment(\.theme) private var theme

    /// The header that holds content, with corner in the corner of the card.
    init(@ViewBuilder content: () -> Content, @ViewBuilder corner: () -> Corner = { EmptyView() }) {
        self.content = content()
        self.corner = corner()
    }

    var body: some View {
        HStack(spacing: Spacing.s) {
            HStack(spacing: Spacing.s) { content }
                .titleBarControl()
                .frame(maxWidth: .infinity, alignment: .leading)
            corner.titleBarControl().layoutMark(.pageCorner)
        }
        .frame(height: Size.profileBlock)
        .padding(.leading, Spacing.chatSide)
        .padding(.trailing, trailing)
        .padding(.vertical, titleBarTopInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.surface)
        .zIndex(1)
    }

    /// trailing is the room past the header, up to the edge of the card.
    private var trailing: CGFloat {
        Corner.self == EmptyView.self ? max(Spacing.chatSide, titleBarTrailingInset) : cardCornerInset
    }
}

/// TaskPath is the path to a page of a task: its space, the tasks above it, then current.
struct TaskPath: View {
    let task: Hubloo_V1_Task
    let space: Hubloo_V1_Space
    let tree: TaskTree
    /// page is the page under the task, nil for the page of the task itself.
    var page: String?
    @Environment(Navigation.self) private var navigation

    var body: some View {
        let place = navigation.tasks
        let above = tree.path(to: task.id) + (page == nil ? [] : [task])
        PagePath(
            [PageStep(id: space.id, title: space.name) { place.openSpace(space.id) }]
                + above.map { step in PageStep(id: step.id, title: step.title) { place.open(step.id) } },
            current: page ?? task.title)
    }
}
