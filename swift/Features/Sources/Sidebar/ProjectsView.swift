import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// ProjectsView is the Projets view, in two levels: the projects in their manual order, then, once
/// one is clicked, its sessions under a line back to the list.
struct ProjectsView: View {
    @Environment(Store.self) private var store
    @Environment(SettingsModel.self) private var settings
    @Environment(Navigation.self) private var navigation

    var body: some View {
        let sessions = store.sessions()
        let order = settings.settings.order
        if let projectID = navigation.openProject,
            let project = ProjectIndex.projects(from: sessions).first(where: { $0.id == projectID })
        {
            VStack(spacing: Spacing.xxs) {
                SidebarBackButton(project.name) { navigation.openProject = nil }
                SessionListView(
                    sessions: SidebarLists.sessions(ofProject: projectID, in: sessions, order: order),
                    showsProject: false)
            }
            .transition(.move(edge: .trailing).combined(with: .opacity))
        } else {
            ProjectList(projects: SidebarLists.projects(sessions, order: order))
                .transition(.move(edge: .leading).combined(with: .opacity))
        }
    }
}

/// ProjectList lists the projects as blocks, reordered by dragging.
private struct ProjectList: View {
    let projects: [ProjectGroup]
    @Environment(SettingsModel.self) private var settings
    @Environment(Navigation.self) private var navigation

    var body: some View {
        TimelineView(.everyMinute) { context in
            List {
                ForEach(projects) { project in
                    ProjectBlock(project.summary(now: context.date))
                        .onTapGesture {
                            withAnimation(Motion.standard) { navigation.openProject = project.id }
                        }
                        .sidebarRow()
                        .accessibilityAddTraits(.isButton)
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
