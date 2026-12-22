import SwiftUI

/// FileLook is what a file shows of itself on its tile.
public enum FileLook {
    /// An image, which fills the tile from its top.
    case picture(Image)
    /// A frame of a video, under the mark that it plays, with its length already written ("0:42").
    case video(Image, length: String?)
    /// The first page of a document, laid on the tile.
    case page(Image)
    /// The start of a text, on a page.
    case text(String)
}

/// FileTile is a file, an image, a video or a link on a page: what it looks like, or its symbol while
/// it has no look, then its name, with its version once it has several.
public struct FileTile: View {
    let name: String
    let symbol: Symbol
    let look: FileLook?
    let version: Int
    @State private var isHovered = false
    @Environment(\.theme) private var theme

    /// The tile of the given name; look is what the file shows of itself.
    public init(_ name: String, symbol: Symbol, look: FileLook? = nil, version: Int = 1) {
        self.name = name
        self.symbol = symbol
        self.look = look
        self.version = version
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            RoundedRectangle(cornerRadius: Radius.small)
                .fill(isHovered ? theme.solidFill : theme.surfaceSecondary)
                .frame(height: Size.fileTile)
                .overlay(alignment: .topLeading) { face }
                .clipShape(.rect(cornerRadius: Radius.small))
            HStack(spacing: Spacing.xs) {
                Image(symbol).iconSize(.small).foregroundStyle(theme.textSecondary)
                Text(name).textStyle(.heading, tone: .primary, weight: .regular).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                if version > 1 {
                    Text(verbatim: "v\(version)")
                        .textStyle(.subtitle)
                        .padding(.horizontal, Spacing.xxs)
                        .background(theme.surfaceSecondary, in: .rect(cornerRadius: Radius.tight))
                }
            }
        }
        .contentShape(.rect)
        .onHover { hovering in
            withAnimation(Motion.quick) { isHovered = hovering }
        }
        .help(name)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder private var face: some View {
        switch look {
        case .picture(let picture): picture.resizable().scaledToFill()
        case .video(let frame, let length):
            // The marks stand on the tile, not on the picture, which may run past it.
            Color.clear
                .overlay(alignment: .topLeading) { frame.resizable().scaledToFill() }
                .overlay { PlayMark() }
                .overlay(alignment: .bottomTrailing) {
                    if let length { VideoLength(length: length) }
                }
        case .page(let picture): FileSheet { picture.resizable().scaledToFill() }
        case .text(let text):
            FileSheet {
                Text(text)
                    .textStyle(.mono, tone: .secondary)
                    .fixedSize()
                    .padding(Spacing.s)
            }
        case nil:
            Image(symbol)
                .iconSize(.large)
                .foregroundStyle(theme.textSecondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// FileSheet is the page of a document laid on its tile, cut where the page ends.
private struct FileSheet<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.theme) private var theme

    var body: some View {
        RoundedRectangle(cornerRadius: Radius.tight)
            .fill(theme.surface)
            .overlay(alignment: .topLeading) { content }
            .clipShape(.rect(cornerRadius: Radius.tight))
            .padding(.horizontal, Spacing.m)
            .padding(.vertical, Spacing.sm)
    }
}

/// PlayMark says a picture is a video.
private struct PlayMark: View {
    @Environment(\.theme) private var theme

    var body: some View {
        Image(.play)
            .iconSize(.large)
            .imageScale(.large)
            .foregroundStyle(theme.onAccent)
            .elevation(.raised)
            .accessibilityHidden(true)
    }
}

/// VideoLength is how long a video lasts, over its picture.
private struct VideoLength: View {
    let length: String
    @Environment(\.theme) private var theme

    var body: some View {
        Text(length)
            .textStyle(.subtitle, tone: .inverse)
            .padding(.horizontal, Spacing.xxs)
            .background(theme.textPrimary, in: .rect(cornerRadius: Radius.tight))
            .padding(Spacing.xs)
    }
}

private struct FileTilePreview: View {
    var body: some View {
        HStack(spacing: Spacing.m) {
            FileTile(
                "Share API.md", symbol: .fileText, look: .text("# Share API\n\nPOST /shares creates a share."),
                version: 3)
            FileTile("Map.png", symbol: .photo)
            FileTile("figma.com", symbol: .link)
        }
    }
}

#Preview("Light") { FileTilePreview().previewSurface(.light, width: Size.gallery) }

#Preview("Dark") { FileTilePreview().previewSurface(.dark, width: Size.gallery) }
