import DesignSystem
import FeatureCore
import SwiftUI

/// ChatFileDrop takes the files dropped anywhere on the card of a chat while it takes files
/// (ChatModel.takesFiles): the images go with the next message, the other files are mentioned in
/// its text, and the composer takes the focus, so the message about them is typed at once. While a
/// drag of some hovers the card, a zone over it shows where they land. One area over the whole card
/// takes them (FileDropArea), before the views of the conversation and of the composer under it.
struct ChatFileDrop: ViewModifier {
    let model: ChatModel
    /// The navigation of the window, absent from a preview.
    @Environment(Navigation.self) private var navigation: Navigation?
    /// isTargeted says files dragged over the card hover it.
    @State private var isTargeted = false

    func body(content: Content) -> some View {
        content
            .overlay {
                if isTargeted && model.takesFiles { DropZone(String(localized: "Attach", bundle: #bundle)) }
            }
            .overlay {
                #if canImport(AppKit)
                    FileDropArea(isEnabled: model.takesFiles, hovers: { isTargeted = $0 }, take: take)
                #endif
            }
    }

    private func take(_ files: DroppedFiles) {
        guard model.takesFiles else { return }
        model.composer.take(files)
        navigation?.focusComposer(of: model.sessionID)
    }
}
