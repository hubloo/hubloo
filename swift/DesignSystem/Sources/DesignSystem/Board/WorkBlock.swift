import SwiftUI

/// What the sidebar shows of a piece of work, or of a place that holds some.
public struct WorkSummary: Identifiable, Hashable, Sendable {
    /// Its identity.
    public let id: String
    /// Its name.
    public var name: String
    /// What it counts or names, side by side under its name.
    public var meta: [MetaLine]
    /// The age of its last change, already written ("2m"); absent when it holds nothing.
    public var age: String?
    /// Where it stands; absent when it holds nothing.
    public var stage: Stage?

    /// The summary of the given name.
    public init(id: String, name: String, meta: [MetaLine] = [], age: String? = nil, stage: Stage? = nil) {
        self.id = id
        self.name = name
        self.meta = meta
        self.age = age
        self.stage = stage
    }

    /// lineCount is the number of lines of its block, which sets its height: the longer of its two
    /// columns.
    public var lineCount: Int {
        max(meta.isEmpty ? 1 : 2, (age == nil ? 0 : 1) + (stage == nil ? 0 : 1))
    }
}

/// The block of a piece of work in the sidebar, in two columns as every block there: its name and
/// what it counts on the left, its age and where it stands on the right.
public struct WorkBlock: View {
    let work: WorkSummary
    let isSelected: Bool

    /// The block of the given work.
    public init(_ work: WorkSummary, isSelected: Bool = false) {
        self.work = work
        self.isSelected = isSelected
    }

    public var body: some View {
        SidebarColumns {
            Text(work.name)
                .textStyle(.heading, tone: .primary, weight: isSelected ? .semibold : .medium)
                .lineLimit(1)
                .frame(height: Size.sidebarLine)
            if !work.meta.isEmpty {
                HStack(spacing: Spacing.s) {
                    ForEach(work.meta, id: \.self) { SidebarMetaLine(symbol: $0.symbol, text: $0.text) }
                }
            }
            if let age = work.age {
                Text(age).textStyle(.subtitle).frame(height: Size.sidebarLine).sidebarTrailing()
            }
            if let stage = work.stage {
                StageIcon(stage).frame(height: Size.sidebarLine).sidebarTrailing()
            }
        }
        .modifier(SidebarSelection(isSelected: isSelected))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The quiet line that ends a list of the sidebar with what adds to it: "+ New space".
public struct SidebarAddRow: View {
    let title: String
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.theme) private var theme

    /// The line of the given title, which runs action.
    public init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: Spacing.xxs) {
                Image(.plus).iconSlot(.small).accessibilityHidden(true)
                Text(title)
                    .textStyle(.heading, tone: isHovered ? .primary : .secondary, weight: .regular)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(isHovered ? theme.textPrimary : theme.textSecondary)
            .frame(height: Size.sidebarLine)
            .padding(.horizontal, Spacing.sm)
            .padding(.vertical, Spacing.xs)
            .background(isHovered ? theme.hoverFill : .clear, in: .rect(cornerRadius: Radius.small))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(Motion.quick) { isHovered = hovering }
        }
    }
}

// The previews show their samples as they are.
// swiftlint:disable design_system_text
private struct WorkBlockPreview: View {
    var body: some View {
        VStack(spacing: Spacing.xxs) {
            WorkBlock(
                WorkSummary(
                    id: "1", name: "Home", meta: [MetaLine(.checklist, "1/4")], age: "2m", stage: .running),
                isSelected: true)
            WorkBlock(
                WorkSummary(
                    id: "2", name: "Routes", meta: [MetaLine(.folder, "api")], age: "1h", stage: .blocked))
            WorkBlock(WorkSummary(id: "3", name: "Empty"))
            SidebarAddRow("New space") {}
        }
    }
}

#Preview("Light") { WorkBlockPreview().previewSurface(.light, on: .background, width: Size.sidebar) }

#Preview("Dark") { WorkBlockPreview().previewSurface(.dark, on: .background, width: Size.sidebar) }
// swiftlint:enable design_system_text
