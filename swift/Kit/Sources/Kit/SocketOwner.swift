import Darwin
import Foundation

/// UntrustedSocketError says why the app refuses to talk to a socket: the requests carry the keys
/// and tokens of the user, which only a service of the user may read.
public enum UntrustedSocketError: Error, Equatable, Sendable {
    /// Something other than a socket lies at the path.
    case notASocket
    /// The socket belongs to another account.
    case foreignOwner
    /// The folder of the socket is not the user's alone, so another account could have put it there.
    case openFolder

    /// reason says, in words for the user, why the app does not talk to the service.
    public var reason: String {
        switch self {
        case .notASocket: "Le chemin du service ne mène pas à un socket"
        case .foreignOwner: "Le socket du service appartient à un autre compte"
        case .openFolder: "Le dossier du service est ouvert à d’autres comptes"
        }
    }
}

/// SocketOwner checks that a Unix socket is the user's own before the app connects to it.
enum SocketOwner {
    /// Throws unless path is a socket of the user uid, in a folder only that user can enter. A
    /// path holding nothing passes: connecting then fails as for a service that is not running.
    static func check(_ path: String, uid: uid_t = getuid()) throws {
        var socket = stat()
        guard lstat(path, &socket) == 0 else { return }
        guard socket.st_mode & S_IFMT == S_IFSOCK else { throw UntrustedSocketError.notASocket }
        guard socket.st_uid == uid else { throw UntrustedSocketError.foreignOwner }
        var folder = stat()
        let parent = (path as NSString).deletingLastPathComponent
        guard lstat(parent, &folder) == 0, folder.st_mode & S_IFMT == S_IFDIR, folder.st_uid == uid,
            folder.st_mode & 0o077 == 0
        else { throw UntrustedSocketError.openFolder }
    }
}
