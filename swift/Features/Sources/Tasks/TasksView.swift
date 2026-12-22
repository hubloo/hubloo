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
    private let defaults: UserDefaults

    /// TasksView sends the secrets of secrets with the settings of an execution, and remembers in
    /// defaults that this Mac made its first space.
    public init(secrets: any SecretStore, defaults: UserDefaults = .standard) {
        builder = SessionSettingsBuilder(secrets: secrets)
        self.defaults = defaults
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
                } else if let tree, let space = spaces.first(where: { $0.id == place.spaceID }) {
                    page(of: place, space: space, tree: tree)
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
        .task(id: board.spaces == nil) { await NewWork.firstSpace(in: board, defaults: defaults) }
    }

    @ViewBuilder private func page(of place: TaskNavigation, space: Hubloo_V1_Space, tree: TaskTree) -> some View {
        switch place.place {
        case .board:
            SpacePage(space: space, tree: tree).id(space.id)
        case .task(let id):
            if let task = tree.task(id) {
                TaskPageView(task: task, space: space, tree: tree, builder: builder).id(id)
            }
        case .intention(let id):
            if let task = tree.task(id) {
                IntentionPage(task: task, space: space, tree: tree).id(id)
            }
        case .artefacts(let id):
            if let task = tree.task(id) {
                ArtefactsPage(task: task, space: space, tree: tree).id(id)
            }
        }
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
/// scrolls under it. It leaves the button of the last column its room once that column is hidden.
struct PageHeader<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.titleBarTopInset) private var titleBarTopInset
    @Environment(\.titleBarTrailingInset) private var titleBarTrailingInset
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: Spacing.s) { content }
            .titleBarControl()
            .frame(height: Size.profileBlock)
            .padding(.leading, Spacing.chatSide)
            .padding(.trailing, max(Spacing.chatSide, titleBarTrailingInset))
            .padding(.vertical, titleBarTopInset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.surface)
            .zIndex(1)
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
