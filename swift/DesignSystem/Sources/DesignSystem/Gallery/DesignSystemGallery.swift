import SwiftUI

/// The pages of the gallery, one per family of components.
public enum GalleryPage: String, CaseIterable, Sendable, Identifiable {
    case tokens, status, inspector, sidebar, boards, avatars, chat, cards, composer, forms

    public var id: String { rawValue }

    /// The title of the page.
    public var title: String {
        switch self {
        case .tokens: "Tokens"
        case .status: "States"
        case .inspector: "Inspector"
        case .sidebar: "Sidebar"
        case .boards: "Boards"
        case .avatars: "Avatars"
        case .chat: "Chat"
        case .cards: "Cards"
        case .composer: "Composer"
        case .forms: "Forms"
        }
    }
}

/// Every component of the design system, page by page: for the previews, and for a look at the
/// whole system in both appearances.
public struct DesignSystemGallery: View {
    let pages: [GalleryPage]
    @Environment(\.theme) private var theme

    /// The gallery of the given pages, all of them by default.
    public init(pages: [GalleryPage] = GalleryPage.allCases) {
        self.pages = pages
    }

    public var body: some View {
        ScrollView {
            GalleryContent(pages: pages)
                .padding(Spacing.xl)
        }
        .background(theme.background)
    }
}

/// The pages of the gallery without their scroll view, so they can be measured and rendered whole.
struct GalleryContent: View {
    let pages: [GalleryPage]

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xl) {
            ForEach(pages) { page in
                VStack(alignment: .leading, spacing: Spacing.m) {
                    Text(page.title).textStyle(.title)
                    GalleryPageView(page: page)
                }
            }
        }
        .frame(width: Size.gallery, alignment: .leading)
    }
}

/// One page of the gallery.
struct GalleryPageView: View {
    let page: GalleryPage

    var body: some View {
        switch page {
        case .tokens: GalleryTokens()
        case .status: GalleryStatus()
        case .inspector: GalleryInspector()
        case .sidebar: GallerySidebar()
        case .boards: GalleryBoards()
        case .avatars: GalleryAvatars()
        case .chat: GalleryChat()
        case .cards:
            #if os(macOS)
                GalleryCards()
            #else
                EmptyView()
            #endif
        case .composer: GalleryComposer()
        case .forms: GalleryForms()
        }
    }
}

/// A labeled example of the gallery, on the backdrop the component usually sits on.
struct GalleryItem<Content: View>: View {
    let title: String
    let backdrop: PreviewBackdrop
    let content: Content
    @Environment(\.theme) private var theme

    init(_ title: String, on backdrop: PreviewBackdrop = .surface, @ViewBuilder content: () -> Content) {
        self.title = title
        self.backdrop = backdrop
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Text(title).textStyle(.subtitle)
            content
                .padding(Spacing.l)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    backdrop == .surface ? theme.surface : theme.background, in: .rect(cornerRadius: Radius.card)
                )
                .elevation(.card)
        }
    }
}

#Preview("Light") {
    DesignSystemGallery().preferredColorScheme(.light)
}

#Preview("Dark") {
    DesignSystemGallery().preferredColorScheme(.dark)
}
