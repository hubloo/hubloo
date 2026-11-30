import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// ProjectsView is the Projets view, in two levels: the projects in their manual order, the one of
/// the open chat selected, then, once one is clicked, its sessions under a line back to the list.
/// Going in and back slides like a page pushed and popped.
struct ProjectsView: View {
    @Environment(Store.self) private var store
    @Environment(SettingsModel.self) private var settings
    @Environment(Navigation.self) private var navigation

    var body: some View {
        let sessions = store.sessions()
        let order = settings.settings.order
        let lookup = ProjectLookup(store: store, sessions: sessions)
        if let projectID = navigation.openProject,
            let project = ProjectIndex.projects(from: sessions, lookup: lookup).first(where: { $0.id == projectID })
        {
            VStack(spacing: Spacing.xxs) {
                SidebarBackButton(project.name) {
                    withAnimation(Motion.standard) { navigation.openProject = nil }
                }
                SessionListView(
                    sessions: SidebarLists.sessions(ofProject: projectID, in: sessions, order: order, lookup: lookup),
                    showsProject: false)
            }
            .transition(SidebarSlide.forward.pushed)
        } else {
            ProjectList(
                projects: SidebarLists.projects(sessions, order: order, lookup: lookup),
                selectedProject: SidebarLists.selectedProject(
                    of: navigation.selectedSessionID, in: sessions, lookup: lookup)
            )
            .transition(SidebarSlide.backward.pushed)
        }
    }
}

/// ProjectList lists the projects as blocks, reordered by dragging, or its hint while there is none.
private struct ProjectList: View {
    let projects: [ProjectGroup]
    let selectedProject: String?
    @Environment(SettingsModel.self) private var settings
    @Environment(Navigation.self) private var navigation

    var body: some View {
        if projects.isEmpty, let hint = SidebarHint.hint(for: .projects) {
            hint.view.frame(maxHeight: .infinity, alignment: .top)
        } else {
            list
        }
    }

    private var list: some View {
        TimelineView(.everyMinute) { context in
            List {
                ForEach(projects) { project in
                    ProjectBlock(project.summary(now: context.date), isSelected: project.id == selectedProject)
                        .onTapGesture {
                            withAnimation(Motion.standard) { navigation.openProject = project.id }
                        }
                        .sidebarRow()
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction {
                            withAnimation(Motion.standard) { navigation.openProject = project.id }
                        }
                }
                .onMove { offsets, destination in
                    let order = ManualOrdering.moving(
                        projects.map(\.id), fromOffsets: offsets, toOffset: destination,
                        order: settings.settings.order.projects)
                    try? settings.update { $0.order.projects = order }
                }
            }
            .sidebarListStyle()
        }
    }
}

#Preview("Light") {
    ProjectsView().frame(width: Size.sidebar, height: Size.editorHeight).previewEnvironment(.light)
}

#Preview("Dark") {
    ProjectsView().frame(width: Size.sidebar, height: Size.editorHeight).previewEnvironment(.dark)
}
