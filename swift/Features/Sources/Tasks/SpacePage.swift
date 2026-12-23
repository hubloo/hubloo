import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// SpacePage is the board of a space: its name, then its tasks in the column of their status. A
/// card opens its task; dragged, it takes the place it is dropped at.
struct SpacePage: View {
    let space: Hubloo_V1_Space
    let tree: TaskTree
    @Environment(Store.self) private var store
    @Environment(Navigation.self) private var navigation
    @Environment(SettingsModel.self) private var settings
    @State private var deleting: TaskDeletion?
    /// height is the height the page leaves the board.
    @State private var height: CGFloat = 0

    var body: some View {
        let (board, place) = (store.tasks, navigation.tasks)
        VStack(spacing: 0) {
            PageHeader {
                EditableText(
                    space.name, placeholder: space.name, role: .title, startsEditing: place.namedID == space.id,
                    onEnd: { place.endNaming() },
                    onCommit: { name in
                        guard !name.isEmpty else { return }
                        try await board.renameSpace(space.id, name: name)
                    }
                )
                .lineLimit(1)
            } corner: {
                OverflowMenu { close in
                    MenuItem(String(localized: "Delete", bundle: #bundle)) {
                        close()
                        deleting = TaskDeletion(space)
                    }
                }
            }
            if tree.top.isEmpty {
                StartPage(action: String(localized: "New task", bundle: #bundle)) {
                    await NewWork.task(in: board, navigation: place)
                }
            } else {
                ScrollView {
                    // Down to the bottom of the page, so a card drops anywhere in a column.
                    TaskColumns(
                        tasks: tree.top, stages: Stage.allCases, showsCounts: true,
                        minHeight: max(height - Spacing.l - Spacing.xl, Size.boardColumn)
                    ) { task in
                        TimelineView(.everyMinute) { context in
                            BoardCard(
                                title: task.title, detail: task.description_p,
                                lines: TaskPresentation.lines(of: task.id, in: tree),
                                age: Format.age(of: task.updateTime.date, now: context.date))
                        }
                    } open: {
                        place.open($0.id)
                    } delete: {
                        deleting = TaskDeletion($0, in: tree)
                    }
                    .padding(.horizontal, Spacing.chatSide)
                    .padding(.top, Spacing.l)
                    .padding(.bottom, Spacing.xl)
                }
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.height
                } action: {
                    height = $0
                }
            }
        }
        .confirmation(deleting?.confirmation, subject: $deleting) { deletion in
            Task { await deletion.perform(in: board, navigation: place, settings: settings) }
        }
    }
}
