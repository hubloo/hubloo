import DesignSystem
import FeatureCore
import SwiftUI

/// NewSessionDrop takes the files dropped on a new session, which go with its first message, and
/// shows over the whole session, while a drag of some hovers it, where they land. The window takes
/// the drops on the new session of ⌘N, wherever on the window they land, and hands them over
/// (Navigation.newSessionDrop); the chat beside of ⌘D and the small chat of a task take those on
/// their own card (FileDropArea).
struct NewSessionDrop: ViewModifier {
    let model: NewSessionModel
    /// takesWindow says the session is the new session of ⌘N, which takes the drops of the window.
    let takesWindow: Bool
    let take: @MainActor (DroppedFiles) -> Void
    @Environment(Navigation.self) private var navigation
    /// isTargeted says files dragged over the card of the session hover it.
    @State private var isTargeted = false

    func body(content: Content) -> some View {
        content
            .overlay {
                if showsZone { DropZone(String(localized: "Attach", bundle: #bundle)) }
            }
            .overlay {
                #if canImport(AppKit)
                    if !takesWindow {
                        FileDropArea(isEnabled: !model.isSent, hovers: { isTargeted = $0 }, take: take)
                    }
                #endif
            }
            .onChange(of: navigation.newSessionDrop) {
                if takesWindow, let files = navigation.takeNewSessionDrop() { take(files) }
            }
            .onChange(of: model.isSent, initial: true) { _, isSent in
                if takesWindow { navigation.newSessionTakesFiles = !isSent }
            }
    }

    /// showsZone says files dragged over the session, or over the window for the new session of
    /// ⌘N, hover it while its message has not left.
    private var showsZone: Bool {
        guard !model.isSent else { return false }
        return takesWindow ? navigation.isDraggingFilesOverNewSession : isTargeted
    }
}
