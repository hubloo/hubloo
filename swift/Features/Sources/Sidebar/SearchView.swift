import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// SearchView is the Recherche view: a field, then the sessions, the passages of the conversations
/// and the projects that match, archived and imported sessions included. ⌘K gives the field the
/// focus; the arrow keys move through the hits and the return key opens one.
struct SearchView: View {
    @State private var model = SearchModel()
    @FocusState private var isFieldFocused: Bool
    @Environment(Store.self) private var store
    @Environment(Navigation.self) private var navigation
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Spacing.xs) {
                SearchField("Rechercher", text: $model.query, isFocused: $isFieldFocused)
                if model.failed {
                    Image(.alert)
                        .iconSize(.small)
                        .foregroundStyle(theme.danger)
                        .accessibilityLabel("Recherche impossible")
                }
            }
            .padding(.horizontal, Spacing.xxxs)
            .onSubmit { open(model.selectedRow) }
            .onKeyPress(.downArrow) {
                model.moveSelection(.next)
                return .handled
            }
            .onKeyPress(.upArrow) {
                model.moveSelection(.previous)
                return .handled
            }
            if model.results.isEmpty {
                if let hint = SidebarHint.hint(for: .search, query: model.searchedQuery, failed: model.failed) {
                    hint.view.padding(.top, Spacing.xs)
                }
                Spacer(minLength: 0)
            } else {
                List {
                    group("Sessions", model.results.sessions)
                    group("Dans les conversations", model.results.conversations)
                    group("Projets", model.results.projects)
                }
                .sidebarListStyle()
            }
        }
        .task(id: model.query) { await model.run(in: store) }
        .onAppear { isFieldFocused = true }
        .onChange(of: navigation.searchFocusRequest) { isFieldFocused = true }
    }

    @ViewBuilder
    private func group(_ title: String, _ rows: [SearchHitRow]) -> some View {
        if !rows.isEmpty {
            Section {
                ForEach(rows) { row in
                    SearchResultRow(title: row.title, detail: row.detail, isSelected: row.id == model.selectedRowID)
                        .onTapGesture { open(row) }
                        .sidebarRow()
                        .accessibilityAddTraits(.isButton)
                }
            } header: {
                SectionLabel(title)
                    .sidebarRow()
            }
        }
    }

    private func open(_ row: SearchHitRow?) {
        guard let row else { return }
        model.selectedRowID = row.id
        switch row.target {
        case .session(let sessionID):
            navigation.open(sessionID)
        case .project(let projectID):
            withAnimation(Motion.standard) {
                navigation.openProject = projectID
                navigation.sidebarMode = .projects
            }
        }
    }
}

#Preview("Light") {
    SearchView().frame(width: Size.sidebar, height: Size.editorHeight).previewEnvironment(.light)
}

#Preview("Dark") {
    SearchView().frame(width: Size.sidebar, height: Size.editorHeight).previewEnvironment(.dark)
}
