import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// SearchView is the Recherche view: a field, then the sessions, the passages of the conversations
/// and the folders that match, archived and imported sessions included. ⌘K gives the field the
/// focus; the arrow keys move through the hits and the return key opens one.
struct SearchView: View {
    @State private var model = SearchModel()
    @State private var isFieldFocused = false
    @Environment(Store.self) private var store
    @Environment(Navigation.self) private var navigation
    @Environment(SettingsModel.self) private var settings
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Spacing.xs) {
                // Each key goes to the model, whose query no body reads: a key draws the field
                // alone, and the hits once they land.
                SearchField(String(localized: "Search", bundle: #bundle), isFocused: $isFieldFocused, onKey: key) {
                    model.query = $0
                }
                if model.failed {
                    Image(.alert)
                        .iconSize(.small)
                        .foregroundStyle(theme.danger)
                        .accessibilityLabel(LocalizedStringResource("Search failed", bundle: #bundle))
                }
            }
            .padding(.horizontal, Spacing.xxxs)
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
        .onAppear {
            model.attach(to: store, settings: settings)
            isFieldFocused = true
        }
        .onDisappear { model.detach() }
        .onChange(of: navigation.searchFocusRequest) { isFieldFocused = true }
    }

    /// key opens the hit the arrow keys point to on Return, and moves them with ↑ and ↓.
    private func key(_ key: SearchFieldKey) -> Bool {
        switch key {
        case .submit: open(model.selectedRow)
        case .upArrow: model.moveSelection(.previous)
        case .downArrow: model.moveSelection(.next)
        }
        return true
    }

    private func open(_ row: SearchHitRow?) {
        // The Folders view slides in; a chat opens at once.
        if case .folder = row?.target {
            withAnimation(Motion.standard) { model.open(row, in: navigation) }
        } else {
            model.open(row, in: navigation)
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
