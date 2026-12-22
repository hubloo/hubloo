import SwiftUI

/// FileTile is a file, an image, a video or a link on a page: its picture, or its symbol while it has
/// none, then its name, with its version once it has several.
public struct FileTile: View {
    let name: String
    let symbol: Symbol
    let picture: Image?
    let version: Int
    @State private var isHovered = false
    @Environment(\.theme) private var theme

    /// The tile of the given name; picture is what the file looks like.
    public init(_ name: String, symbol: Symbol, picture: Image? = nil, version: Int = 1) {
        self.name = name
        self.symbol = symbol
        self.picture = picture
        self.version = version
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            RoundedRectangle(cornerRadius: Radius.small)
                .fill(isHovered ? theme.solidFill : theme.surfaceSecondary)
                .frame(height: Size.fileTile)
                .overlay {
                    if let picture {
                        picture.resizable().scaledToFill()
                    } else {
                        Image(symbol).iconSize(.large).foregroundStyle(theme.textSecondary)
                    }
                }
                .clipShape(.rect(cornerRadius: Radius.small))
            HStack(spacing: Spacing.xs) {
                Image(symbol).iconSize(.small).foregroundStyle(theme.textSecondary)
                Text(name).textStyle(.heading, tone: .primary, weight: .regular).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                if version > 1 {
                    Text(verbatim: "v\(version)").textStyle(.subtitle)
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
}

// The previews show their samples as they are.
// swiftlint:disable design_system_text
private struct FileTilePreview: View {
    var body: some View {
        HStack(spacing: Spacing.m) {
            FileTile("Share API.md", symbol: .fileText, version: 3)
            FileTile("Map.png", symbol: .photo)
            FileTile("figma.com", symbol: .link)
        }
    }
}

#Preview("Light") { FileTilePreview().previewSurface(.light, width: Size.gallery) }

#Preview("Dark") { FileTilePreview().previewSurface(.dark, width: Size.gallery) }
// swiftlint:enable design_system_text
