import SwiftUI

/// The block of a group of chats in the sidebar: one row that holds the blocks of its sessions under
/// a line naming it, "Group of 2", on a soft fill of its own. While the window shows the group, the
/// line takes the accent and the fill its tint. Its line and the blocks of its sessions stand as far
/// apart as the rows of the list. A click on the line opens the group as it was left; the blocks of
/// its sessions take their own clicks.
public struct GroupBlock<Sessions: View>: View {
    let count: Int
    let isShown: Bool
    let open: () -> Void
    let sessions: Sessions
    @Environment(\.theme) private var theme

    /// The block of a group of count sessions, shown in the window when isShown; sessions draws the
    /// blocks of its sessions, open runs on a click on its line.
    public init(count: Int, isShown: Bool, @ViewBuilder sessions: () -> Sessions, open: @escaping () -> Void) {
        self.count = count
        self.isShown = isShown
        self.open = open
        self.sessions = sessions()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Spacing.rowMargin * 2) {
            HStack(spacing: Spacing.xxs) {
                Image(.group).iconSize(.small)
                Text("Group of \(count)", bundle: #bundle).textStyle(.subtitle, tone: isShown ? .accent : .secondary)
                Spacer(minLength: 0)
            }
            .foregroundStyle(isShown ? theme.accentText : theme.textSecondary)
            .frame(height: Size.sidebarLine)
            .modifier(SidebarSelection(isSelected: false))
            .onTapGesture(perform: open)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Group of \(count)", bundle: #bundle))
            .accessibilityAddTraits(isShown ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { open() }
            sessions
        }
        .padding(Spacing.inset)
        .background(isShown ? theme.groupShownFill : theme.groupFill, in: .rect(cornerRadius: Radius.well))
    }
}

// The previews show their samples as they are.
// swiftlint:disable design_system_text
private struct GroupBlockPreview: View {
    var body: some View {
        VStack(spacing: Spacing.s) {
            GroupBlock(count: 2, isShown: true) {
                SessionBlock(
                    SessionSummary(id: "1", folder: "boite-propre", title: "Finder on the tablet", age: "1m"),
                    isSelected: true)
                SessionBlock(
                    SessionSummary(id: "2", folder: "hubloo", title: "Chats side by side", age: "now", status: .working)
                )
            } open: {
            }
            GroupBlock(count: 2, isShown: false) {
                SessionBlock(SessionSummary(id: "3", folder: "notes", title: "Tasks of the week", age: "9m"))
                SessionBlock(SessionSummary(id: "4", folder: "notes", title: "A post for the launch", age: "10m"))
            } open: {
            }
            SessionBlock(SessionSummary(id: "5", folder: "stand", title: "Half-height walls", age: "11m"))
        }
    }
}

#Preview("Light") { GroupBlockPreview().previewSurface(.light, on: .background, width: Size.sidebar) }

#Preview("Dark") { GroupBlockPreview().previewSurface(.dark, on: .background, width: Size.sidebar) }
// swiftlint:enable design_system_text
