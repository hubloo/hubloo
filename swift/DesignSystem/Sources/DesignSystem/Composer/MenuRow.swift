import SwiftUI

/// A row of the menus and suggestion lists of the composer: a leading slot, a name, a grey detail,
/// and the badge of a state. The highlighted row is filled with the dark accent, its texts turn
/// white; a faded row, a choice that cannot be taken, keeps its badge, which says why, as it is.
struct MenuRow<Leading: View>: View {
    let title: String
    let detail: String?
    let mono: Bool
    let isHighlighted: Bool
    let leading: Leading
    var badge: StateBadge?
    var isFaded = false
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: Spacing.s) {
            HStack(spacing: Spacing.s) {
                leading
                    .frame(width: IconSize.large.points)
                Text(title)
                    .textStyle(
                        mono ? .mono : .heading, tone: isHighlighted ? .onAccent : .primary,
                        weight: mono ? nil : .regular
                    )
                    .lineLimit(1)
                Spacer(minLength: Spacing.s)
                if let detail {
                    Text(detail)
                        .textStyle(.subtitle, tone: isHighlighted ? .onAccent : .secondary)
                        .lineLimit(1)
                }
            }
            .opacity(isFaded ? Opacity.unavailable : 1)
            if let badge {
                badge.image(tint: isHighlighted ? theme.onAccent : theme.textSecondary, size: .small)
            }
        }
        .padding(.vertical, Spacing.xs)
        .padding(.horizontal, Spacing.s)
        .background(isHighlighted ? theme.accentFill : .clear, in: .rect(cornerRadius: Radius.small))
        .contentShape(.rect)
    }
}
