import FeatureCore
import SwiftUI

/// NewSessionWindowDrop takes the files dropped anywhere on the window while it shows the new
/// session of ⌘N and its message has not left, and hands them to it (Navigation.newSessionDrop),
/// telling it meanwhile whether a drag of some hovers the window, for it to show where they land.
/// One area over the whole window takes them (FileDropArea), before the drop views under it.
struct NewSessionWindowDrop: ViewModifier {
    /// isEnabled says the window shows the new session of ⌘N.
    let isEnabled: Bool
    @Environment(Navigation.self) private var navigation

    func body(content: Content) -> some View {
        #if canImport(AppKit)
            let navigation = navigation
            content
                .overlay {
                    FileDropArea(
                        isEnabled: isEnabled && navigation.newSessionTakesFiles,
                        hovers: { navigation.isDraggingFilesOverNewSession = $0 },
                        take: { navigation.dropOnNewSession($0) })
                }
        #else
            content
        #endif
    }
}
