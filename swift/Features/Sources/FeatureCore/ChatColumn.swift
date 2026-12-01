import Foundation

/// ChatColumn is a chat the centre of the window shows: a session, or the new chat ⌘D opened beside
/// one, which has no session until its first message.
public enum ChatColumn: Hashable, Sendable, Identifiable {
    case session(String)
    case draft(ChatDraft)

    public var id: String {
        switch self {
        case .session(let sessionID): sessionID
        case .draft(let draft): draft.focusKey
        }
    }
}

/// ChatDraft is the new chat ⌘D opens beside the active chat, on the machine and in the folder of
/// that chat, until its first message creates its session.
public struct ChatDraft: Hashable, Sendable {
    /// id tells the chat beside from the one before.
    public let id: Int
    /// anchorSessionID is the session it was opened beside, the one it joins the group of.
    public let anchorSessionID: String
    /// machineID and folder are where its session will run, those of the session beside it.
    public let machineID: String?
    public let folder: String?

    /// ChatDraft is the chat id opened beside anchorSessionID, on machineID and in folder.
    public init(id: Int, anchorSessionID: String, machineID: String?, folder: String?) {
        self.id = id
        self.anchorSessionID = anchorSessionID
        self.machineID = machineID
        self.folder = folder
    }

    /// focusKey is what a request for the focus of its field names.
    public var focusKey: String {
        "draft:\(id)"
    }
}
