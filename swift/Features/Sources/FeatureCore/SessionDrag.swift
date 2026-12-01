import Foundation
import UniformTypeIdentifiers

/// SessionDrag is a session dragged within the window: a row of the sidebar onto a chat, to form or
/// grow a group, or the title of a chat of a group onto another chat, to move it, or onto the
/// sidebar, to take it out of its group. The drag carries the id of the session under a type of the
/// app, and the navigation keeps which session it is while it lasts, so a place it hovers knows at
/// once what a drop would do.
public enum SessionDrag {
    /// typeIdentifier is the type of the pasteboard a session dragged goes under, which the app
    /// declares.
    public static let typeIdentifier = "com.hubloo.session"

    /// type is typeIdentifier as a type of content.
    public static let type = UTType(exportedAs: typeIdentifier)

    /// provider is what a drag of the session sessionID carries.
    public static func provider(for sessionID: String) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: typeIdentifier, visibility: .ownProcess) { load in
            load(Data(sessionID.utf8), nil)
            return nil
        }
        return provider
    }
}
