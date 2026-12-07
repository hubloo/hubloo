import Foundation

/// UnsentMessage is a message that did not go through: its text, its images, and the identifier it
/// went under, which it goes under again as long as it stays the same.
struct UnsentMessage {
    let text: String
    let imageIDs: [UUID]
    let clientMessageID: String
}
