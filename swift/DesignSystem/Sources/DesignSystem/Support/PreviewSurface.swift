import SwiftUI

/// What a component is laid on in its previews: the card of the chat and the inspector, or the
/// background of the window under the sidebar.
enum PreviewBackdrop {
    case surface
    case background
}

extension View {
    /// Frames a component for its previews, in the given appearance and on its usual backdrop.
    func previewSurface(
        _ scheme: ColorScheme, on backdrop: PreviewBackdrop = .surface, width: CGFloat = Size.inspector
    ) -> some View {
        modifier(PreviewSurfaceModifier(backdrop: backdrop, width: width))
            .environment(\.colorScheme, scheme)
            .preferredColorScheme(scheme)
    }
}

private struct PreviewSurfaceModifier: ViewModifier {
    let backdrop: PreviewBackdrop
    let width: CGFloat
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        content
            .padding(Spacing.l)
            .frame(width: width)
            .background(backdrop == .surface ? theme.surface : theme.background)
    }
}
