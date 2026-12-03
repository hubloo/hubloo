import SwiftUI

/// The views of the sidebar, in the order of the switcher.
public enum SidebarMode: String, CaseIterable, Sendable, Hashable {
    /// The sessions in progress, in their manual order. The default.
    case inProgress
    /// The folders of the user.
    case folders
    /// The recent sessions, by time.
    case recents
    /// The search (⌘K).
    case search

    /// The name of the view, as a tooltip and an accessibility label.
    public var title: String {
        String(localized: titleResource)
    }

    /// The name of the view, looked up in the locale of the environment where a view shows it.
    var titleResource: LocalizedStringResource {
        switch self {
        case .inProgress: LocalizedStringResource("In progress", bundle: #bundle)
        case .folders: LocalizedStringResource("Folders", bundle: #bundle)
        case .recents: LocalizedStringResource("Recent", bundle: #bundle)
        case .search: LocalizedStringResource("Search (⌘K)", bundle: #bundle)
        }
    }

    /// The symbol of the view.
    public var symbol: Symbol {
        switch self {
        case .inProgress: .inProgress
        case .folders: .folder
        case .recents: .clock
        case .search: .search
        }
    }
}

/// The four-icon segmented control at the top of the sidebar. The icons carry no badge; the one
/// under the pointer darkens.
public struct ViewSwitcher: View {
    @Binding var selection: SidebarMode
    @State private var hovered: SidebarMode?
    @Namespace private var namespace
    @Environment(\.theme) private var theme

    /// A switcher bound to the view shown.
    public init(selection: Binding<SidebarMode>) {
        _selection = selection
    }

    public var body: some View {
        HStack(spacing: 0) {
            ForEach(SidebarMode.allCases, id: \.self) { mode in
                Button {
                    withAnimation(Motion.quick) { selection = mode }
                } label: {
                    Image(mode.symbol)
                        .iconSize(.large)
                        .foregroundStyle(selection == mode || hovered == mode ? theme.textPrimary : theme.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, Spacing.xs)
                        .background {
                            if selection == mode {
                                Color.clear
                                    .raisedSegment(true)
                                    .matchedGeometryEffect(id: "selection", in: namespace)
                            }
                        }
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    withAnimation(Motion.quick) { hovered = hovering ? mode : (hovered == mode ? nil : hovered) }
                }
                .help(mode.titleResource)
                .accessibilityLabel(mode.titleResource)
                .accessibilityAddTraits(selection == mode ? .isSelected : [])
            }
        }
        .segmentedTrack()
    }
}

private struct ViewSwitcherPreview: View {
    @State private var selection = SidebarMode.inProgress

    var body: some View {
        ViewSwitcher(selection: $selection)
    }
}

#Preview("Light") { ViewSwitcherPreview().previewSurface(.light, on: .background, width: Size.sidebar) }

#Preview("Dark") { ViewSwitcherPreview().previewSurface(.dark, on: .background, width: Size.sidebar) }
