import SwiftUI

/// What the grey footer of a folded list says.
public enum FoldLabel: Sendable {
    /// "N more": the commits.
    case count
    /// "Show more": the limits, the checks of the CI.
    case more
    /// A label written elsewhere, such as by a module.
    case text(String)

    func title(hiddenCount: Int, isExpanded: Bool, locale: Locale) -> String {
        if isExpanded {
            return LocalizedStringResource("Show less", bundle: #bundle).string(in: locale)
        }
        switch self {
        case .count: return LocalizedStringResource("\(hiddenCount) more", bundle: #bundle).string(in: locale)
        case .more: return LocalizedStringResource("Show more", bundle: #bundle).string(in: locale)
        case .text(let text): return text
        }
    }
}

/// A list that shows its first rows, then a grey footer with a chevron that unfolds the rest. It is
/// never a blue link.
public struct CollapsibleList<Data: RandomAccessCollection, RowContent: View>: View
where Data.Element: Identifiable {
    let data: Data
    let limit: Int
    let label: FoldLabel
    let row: (Data.Element) -> RowContent
    @State private var isExpanded = false

    /// A list of the given elements that shows `limit` rows at most until it is unfolded.
    public init(
        _ data: Data, limit: Int = 5, label: FoldLabel = .count,
        @ViewBuilder row: @escaping (Data.Element) -> RowContent
    ) {
        self.data = data
        self.limit = limit
        self.label = label
        self.row = row
    }

    @Environment(\.locale) private var locale

    public var body: some View {
        let fold = ListFold(count: data.count, limit: limit, isExpanded: isExpanded)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(data.prefix(fold.visibleCount))) { element in
                row(element)
            }
            if fold.isFoldable {
                FoldFooter(
                    title: label.title(hiddenCount: fold.hiddenCount, isExpanded: isExpanded, locale: locale),
                    isExpanded: isExpanded
                ) {
                    withAnimation(Motion.standard) { isExpanded.toggle() }
                }
            }
        }
    }
}

/// The grey footer of a folded list: a chevron and its label, which darken under the pointer.
struct FoldFooter: View {
    let title: String
    let isExpanded: Bool
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: action) {
            HStack(spacing: Spacing.xxs) {
                Image(isExpanded ? .chevronUp : .chevronDown)
                    .iconSize(.small)
                    .foregroundStyle(isHovered ? theme.textPrimary : theme.textSecondary)
                    .accessibilityHidden(true)
                Text(title).textStyle(.subtitle, tone: isHovered ? .primary : .secondary)
            }
            .padding(.top, Spacing.xxs)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .tracksHover($isHovered)
    }
}

private struct PreviewCommit: Identifiable {
    let id: String
    let title: String
}

// The previews show their samples as they are.
// swiftlint:disable design_system_text
private let previewCommits = (1...12).map { PreviewCommit(id: "c\($0)", title: "Commit \($0)") }

#Preview("Light") {
    CollapsibleList(previewCommits, limit: 3) { Row($0.title, symbol: .commit) }
        .previewSurface(.light)
}

#Preview("Dark") {
    CollapsibleList(previewCommits, limit: 3) { Row($0.title, symbol: .commit) }
        .previewSurface(.dark)
}
// swiftlint:enable design_system_text
