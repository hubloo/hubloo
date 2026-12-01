import CryptoKit
import Foundation

/// SessionsDigest computes the digest of sessions a StateFingerprint holds, as the service does: the
/// SHA-256 of, for each session in the increasing order of its id compared byte by byte in UTF-8,
/// its id, a line feed, its update time in nanoseconds since the Unix epoch in decimal, and a line
/// feed.
public enum SessionsDigest {
    /// Version names a session as it stands: its id and when it last changed, in nanoseconds since
    /// the Unix epoch.
    public struct Version: Sendable {
        public let id: String
        public let updateNanos: Int64

        public init(of session: Hubloo_V1_Session) {
            id = session.id
            updateNanos = session.updateTime.seconds * 1_000_000_000 + Int64(session.updateTime.nanos)
        }
    }

    /// The digest of sessions, whatever their order.
    public static func of(_ sessions: some Sequence<Hubloo_V1_Session>) -> Data {
        of(versions: sessions.map(Version.init(of:)))
    }

    /// The digest of the sessions of versions, whatever their order.
    public static func of(versions: [Version]) -> Data {
        let sorted = versions.sorted { $0.id.utf8.lexicographicallyPrecedes($1.id.utf8) }
        var hash = SHA256()
        for version in sorted {
            hash.update(data: Data("\(version.id)\n\(version.updateNanos)\n".utf8))
        }
        return Data(hash.finalize())
    }

    /// of(versions:) away from the actor of the caller: the store hashes its sessions off the main
    /// actor.
    @concurrent
    static func computed(versions: [Version]) async -> Data {
        of(versions: versions)
    }
}

extension Store {
    /// The versions of the sessions not archived of the machine machineID the store holds, which its
    /// connection hashes to compare with the fingerprint of the service: the archived sessions the
    /// store holds are only those it was asked for.
    func sessionVersions(of machineID: String) -> [SessionsDigest.Version] {
        machineOfSession.compactMap { sessionID, owner in
            guard owner == machineID, let session = sessionsByID[sessionID], !session.archived else { return nil }
            return SessionsDigest.Version(of: session)
        }
    }

    /// The digest of the sessions of the machine machineID the store holds, read on the main actor
    /// and hashed off it. The connection asks once it handed over every event up to the cursor of
    /// the fingerprint: the batch waiting is applied first.
    func sessionsDigest(of machineID: String) async -> Data {
        drainInbox()
        return await SessionsDigest.computed(versions: sessionVersions(of: machineID))
    }
}
