import SwiftUI

/// Consecutive chips sharing a line, with the detail of the open one below them. Only one chip of
/// a row is open at a time: opening another closes the first, clicking the open one closes it.
public struct ChipRow<Item: Identifiable, Detail: View>: View {
    let items: [Item]
    let chip: (Item) -> ToolChipContent
    let detail: (Item) -> Detail
    @State private var openID: Item.ID?

    /// A row of the given items, each drawn as a chip of its content, with the detail it opens.
    public init(
        _ items: [Item], chip: @escaping (Item) -> ToolChipContent, @ViewBuilder detail: @escaping (Item) -> Detail
    ) {
        self.items = items
        self.chip = chip
        self.detail = detail
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            FlowLayout(spacing: Spacing.xs) {
                ForEach(items) { item in
                    ToolChip(chip(item), isOpen: openID == item.id) {
                        withAnimation(Motion.standard) {
                            openID = openID == item.id ? nil : item.id
                        }
                    }
                }
            }
            if let openItem = items.first(where: { $0.id == openID }) {
                detail(openItem)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }
}

private struct PreviewCall: Identifiable {
    let id: Int
    let content: ToolChipContent
}

private let previewCalls = [
    PreviewCall(id: 1, content: ToolChipContent(kind: .read, verb: "Lu", subject: "4 fichiers")),
    PreviewCall(
        id: 2, content: ToolChipContent(kind: .search, subject: "authenticate", count: "14", mono: true)),
]

private struct ChipRowPreview: View {
    var body: some View {
        ChipRow(previewCalls, chip: \.content) { call in
            ChipDetail {
                DetailLine("Détail de l'appel \(call.id)", symbol: .document)
            }
        }
    }
}

#Preview("Light") { ChipRowPreview().previewSurface(.light, width: Size.chat) }

#Preview("Dark") { ChipRowPreview().previewSurface(.dark, width: Size.chat) }
