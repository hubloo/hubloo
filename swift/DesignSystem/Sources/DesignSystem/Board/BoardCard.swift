import SwiftUI

/// MetaLine is a grey line of a card or a block: a symbol and what it counts or names.
public struct MetaLine: Hashable, Sendable {
    /// The symbol of the line.
    public var symbol: Symbol
    /// What it says.
    public var text: String

    /// MetaLine says text after symbol.
    public init(_ symbol: Symbol, _ text: String) {
        self.symbol = symbol
        self.text = text
    }
}

/// The card of a piece of work on a board: its title, the start of its description, its grey lines,
/// and its age at the bottom, on the trailing edge. A line with nothing to say is left out.
public struct BoardCard: View {
    let title: String
    let detail: String
    let lines: [MetaLine]
    let age: String?
    @State private var isHovered = false
    @Environment(\.theme) private var theme

    /// The card of the given title and detail, which shows two lines of it.
    public init(title: String, detail: String = "", lines: [MetaLine] = [], age: String? = nil) {
        self.title = title
        self.detail = detail
        self.lines = lines
        self.age = age
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xxs) {
            Text(title)
                .textStyle(.text, tone: .primary, weight: .semibold)
                .lineLimit(3)
            if !detail.isEmpty {
                Text(detail)
                    .textStyle(.heading, tone: .secondary, weight: .regular)
                    .lineLimit(2)
            }
            if !lines.isEmpty {
                VStack(alignment: .leading, spacing: Spacing.xxs) {
                    ForEach(lines, id: \.self) { line in
                        HStack(spacing: Spacing.xxs) {
                            Image(line.symbol)
                                .iconSlot(.small)
                                .foregroundStyle(theme.textSecondary)
                                .accessibilityHidden(true)
                            Text(line.text).textStyle(.subtitle).lineLimit(1)
                        }
                        .frame(height: Size.sidebarLine)
                    }
                }
                .padding(.top, Spacing.xxs)
            }
            if let age {
                Text(age)
                    .textStyle(.subtitle)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.top, Spacing.xxs)
            }
        }
        .padding(Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isHovered ? theme.solidFill : theme.surfaceSecondary, in: .rect(cornerRadius: Radius.well))
        .contentShape(.rect(cornerRadius: Radius.well))
        .onHover { hovering in
            withAnimation(Motion.quick) { isHovered = hovering }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The head of a column of a board: the icon of its stage, its name, and how many cards it holds.
public struct BoardColumnTitle: View {
    let stage: Stage
    let count: Int?

    /// The head of the column of stage; count is left out when nil.
    public init(_ stage: Stage, count: Int? = nil) {
        self.stage = stage
        self.count = count
    }

    public var body: some View {
        HStack(spacing: Spacing.xs) {
            StageIcon(stage)
            Text(stage.titleResource).textStyle(.heading, tone: .secondary).lineLimit(1)
            if let count {
                Text(verbatim: "\(count)").textStyle(.heading, tone: .secondary, weight: .regular)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

// The previews show their samples as they are.
// swiftlint:disable design_system_text
private struct BoardCardPreview: View {
    var body: some View {
        HStack(alignment: .top, spacing: Spacing.m) {
            VStack(alignment: .leading, spacing: Spacing.s) {
                BoardColumnTitle(.todo, count: 2)
                BoardCard(
                    title: "Back up the NAS", detail: "An encrypted copy out of the house, every night.", age: "4d")
            }
            VStack(alignment: .leading, spacing: Spacing.s) {
                BoardColumnTitle(.running, count: 1)
                BoardCard(
                    title: "Share a ride",
                    detail: "A rider shares a ride live with a friend: a link opens a map that follows them.",
                    lines: [
                        MetaLine(.folder, "api, mobile-app"), MetaLine(.checklist, "2 of 8 sub-tasks"),
                        MetaLine(.criterion, "2 of 5 criteria"),
                    ], age: "2m")
            }
        }
    }
}

#Preview("Light") { BoardCardPreview().previewSurface(.light, width: Size.gallery) }

#Preview("Dark") { BoardCardPreview().previewSurface(.dark, width: Size.gallery) }
// swiftlint:enable design_system_text
