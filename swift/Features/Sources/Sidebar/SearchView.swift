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
    @Environment(SettingsModel.self) private var settings
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Spacing.xs) {
                SearchField(
                    String(localized: "Search", bundle: #bundle), text: $model.query, isFocused: $isFieldFocused)
                if model.failed {
                    Image(.alert)
                        .iconSize(.small)
                        .foregroundStyle(theme.danger)
                        .accessibilityLabel(LocalizedStringResource("Search failed", bundle: #bundle))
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
                if let hint = model.hint {
                    hint.view.padding(.top, Spacing.xs)
                }
                Spacer(minLength: 0)
            } else {
                TableList(model.items) { id in
                    SearchItemView(id: id, model: model, open: open)
                        .environment(navigation)
                        .animationsFollowing(settings)
                }
            }
        }
        .task(id: model.query) { await model.run(in: store) }
        .onAppear { isFieldFocused = true }
        .onChange(of: navigation.searchFocusRequest) { isFieldFocused = true }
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

/// SearchItemView is a row of the list of the hits: the title of a group, or a hit, selected while
/// the arrow keys point to it; a click opens it.
private struct SearchItemView: View {
    let id: String
    let model: SearchModel
    let open: (SearchHitRow?) -> Void

    var body: some View {
        if let title = SearchResults.title(ofItem: id) {
            SectionLabel(title)
        } else if let row = model.row(id) {
            SearchResultRow(title: row.title, detail: row.detail, isSelected: row.id == model.selectedRowID)
                .onTapGesture { open(row) }
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { open(row) }
        }
    }
}

#Preview("Light") {
    SearchView().frame(width: Size.sidebar, height: Size.editorHeight).previewEnvironment(.light)
}

#Preview("Dark") {
    SearchView().frame(width: Size.sidebar, height: Size.editorHeight).previewEnvironment(.dark)
}
