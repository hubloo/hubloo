import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// ProjectsView is the Projets view, in two levels: the projects in their manual order, the one of
/// the open chat selected, then, once one is clicked, its sessions under a line back to the list,
/// those of a group of chats marked, as a group may span projects.
/// Going in and back slides like a page pushed and popped.
struct ProjectsView: View {
    @Environment(SidebarModel.self) private var model
    @Environment(Navigation.self) private var navigation

    var body: some View {
        if let projectID = navigation.openProject, let name = model.projectNames[projectID] {
            VStack(spacing: Spacing.xxs) {
                SidebarBackButton(name) {
                    withAnimation(Motion.standard) { navigation.openProject = nil }
                }
                SessionListView(items: model.projectSessions[projectID] ?? [], showsProject: false, showsGroup: true)
            }
            .transition(SidebarSlide.forward.pushed)
        } else {
            ProjectList(items: model.projects)
                .transition(SidebarSlide.backward.pushed)
        }
    }
}

/// ProjectList lists the projects as blocks, reordered by dragging, or its hint while there is none.
private struct ProjectList: View {
    let items: [TableListItem<String>]
    @Environment(SettingsModel.self) private var settings
    @Environment(Navigation.self) private var navigation
    @Environment(SidebarModel.self) private var model

    var body: some View {
        if items.isEmpty, model.isLaidOut, let hint = SidebarHint.hint(for: .projects) {
            hint.view.frame(maxHeight: .infinity, alignment: .top)
        } else {
            TableList(items, onMove: move) { id in
                if let box = model.projectRow(id) {
                    ProjectRowView(box: box)
                        .environment(navigation)
                        .environment(model)
                        .animationsFollowing(settings)
                }
            }
        }
    }

    private func move(_ offsets: IndexSet, _ destination: Int) {
        let order = ManualOrdering.moving(
            items.map(\.id), fromOffsets: offsets, toOffset: destination, order: settings.settings.order.projects)
        try? settings.update { $0.order.projects = order }
    }
}

/// ProjectRowView is the block of one project, which follows the row of its box, selected while it
/// holds the open chat; a click opens its sessions.
private struct ProjectRowView: View {
    let box: ProjectRowBox
    @Environment(Navigation.self) private var navigation
    @Environment(SidebarModel.self) private var model

    var body: some View {
        let row = box.row
        let selected = navigation.selectedSessionID.flatMap { model.projectOfSession[$0] }
        ProjectBlock(row.summary, isSelected: row.id == selected)
            .onTapGesture { open(row.id) }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { open(row.id) }
    }

    private func open(_ projectID: String) {
        withAnimation(Motion.standard) { navigation.openProject = projectID }
    }
}

#Preview("Light") {
    SidebarView {}
        .frame(width: Size.sidebar, height: Size.editorHeight)
        .previewEnvironment(.light, navigation: Navigation(sidebarMode: .projects))
}

#Preview("Dark") {
    SidebarView {}
        .frame(width: Size.sidebar, height: Size.editorHeight)
        .previewEnvironment(.dark, navigation: Navigation(sidebarMode: .projects))
}
