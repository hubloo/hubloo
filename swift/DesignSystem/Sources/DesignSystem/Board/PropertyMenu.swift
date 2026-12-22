import SwiftUI

/// PropertyMenu is a property of a page written on the line under its title: its icon and its value,
/// or what it would hold in fainter words, which a click opens a menu on.
public struct PropertyMenu<Content: View>: View {
    let title: String
    let symbol: Symbol?
    let stage: Stage?
    let isEmpty: Bool
    let content: (@escaping () -> Void) -> Content
    @State private var isPresented = false
    @State private var isHovered = false
    @Environment(\.theme) private var theme

    /// The property of the given title, led by the icon of stage or by symbol; isEmpty says title is
    /// only what it would hold. content draws the entries of its menu, given what closes it.
    public init(
        _ title: String, symbol: Symbol? = nil, stage: Stage? = nil, isEmpty: Bool = false,
        @ViewBuilder content: @escaping (_ close: @escaping () -> Void) -> Content
    ) {
        self.title = title
        self.symbol = symbol
        self.stage = stage
        self.isEmpty = isEmpty
        self.content = content
    }

    public var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            HStack(spacing: Spacing.xs) {
                if let stage {
                    StageIcon(stage)
                } else if let symbol {
                    Image(symbol).iconSize(.small).foregroundStyle(theme.textSecondary).accessibilityHidden(true)
                }
                Text(title)
                    .textStyle(.heading, tone: .secondary, weight: .regular)
                    .lineLimit(1)
                    .opacity(isEmpty && !isHovered ? Opacity.hint : 1)
            }
            .padding(.horizontal, Spacing.xs)
            .padding(.vertical, Spacing.xxxs)
            .background(isHovered || isPresented ? theme.hoverFill : .clear, in: .rect(cornerRadius: Radius.tight))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(Motion.quick) { isHovered = hovering }
        }
        // The text, not its padding, stands on the edge of the page.
        .padding(.horizontal, -Spacing.xs)
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 0) {
                content { isPresented = false }
            }
            .padding(Spacing.xxs)
            .frame(minWidth: Size.menu, alignment: .leading)
        }
    }
}

/// OverflowMenu is the "…" of a page: a button that opens a menu of what is done rarely.
public struct OverflowMenu<Content: View>: View {
    let content: (@escaping () -> Void) -> Content
    @State private var isPresented = false

    /// The menu whose entries content draws, given what closes it.
    public init(@ViewBuilder content: @escaping (_ close: @escaping () -> Void) -> Content) {
        self.content = content
    }

    public var body: some View {
        PlainIconButton(.ellipsis, help: String(localized: "More", bundle: #bundle)) { isPresented.toggle() }
            .popover(isPresented: $isPresented, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 0) {
                    content { isPresented = false }
                }
                .padding(Spacing.xxs)
                .frame(minWidth: Size.menu, alignment: .leading)
            }
    }
}

// The previews show their samples as they are.
// swiftlint:disable design_system_text
private struct PropertyMenuPreview: View {
    var body: some View {
        HStack(spacing: Spacing.l) {
            PropertyMenu("In progress", stage: .running) { _ in MenuItem("To do", stage: .todo) {} }
            PropertyMenu("api, mobile-app", symbol: .folder) { _ in MenuItem("api", isChecked: true) {} }
            PropertyMenu("Waits for…", isEmpty: true) { _ in MenuItem("Design", stage: .done) {} }
            OverflowMenu { _ in MenuItem("Delete") {} }
        }
    }
}

#Preview("Light") { PropertyMenuPreview().previewSurface(.light, width: Size.chatMinimum) }

#Preview("Dark") { PropertyMenuPreview().previewSurface(.dark, width: Size.chatMinimum) }
// swiftlint:enable design_system_text
