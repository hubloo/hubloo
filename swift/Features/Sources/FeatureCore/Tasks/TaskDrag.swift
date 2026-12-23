import Foundation
import UniformTypeIdentifiers

/// TaskDrag is a card dragged on a board, to the place it takes in its column or in another. The drag
/// carries the id of the task under a type of the app.
public enum TaskDrag {
    /// typeIdentifier is the type of the pasteboard a card dragged goes under, which the app declares.
    public static let typeIdentifier = "com.hubloo.task"

    /// type is typeIdentifier as a type of content.
    public static let type = UTType(exportedAs: typeIdentifier)

    /// provider is what a drag of the task taskID carries.
    public static func provider(for taskID: String) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: typeIdentifier, visibility: .ownProcess) { load in
            load(Data(taskID.utf8), nil)
            return nil
        }
        return provider
    }
}
