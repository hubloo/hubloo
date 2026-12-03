import Foundation
import Kit
import Observation

/// ChatGroupKeeper takes out of the groups of chats the sessions the user is done with: deleted,
/// gone with their machine, or archived by the user, here or on another device, while the app runs
/// or while it was closed. A session the service archived on its own, as its pull request merged,
/// stays in its group, which reopens as it was left. A group left with one session dissolves, the
/// session going on alone.
@MainActor
public enum ChatGroupKeeper {
    /// Lookup is what the keeper reads of the groups: their sessions the store holds as archived by
    /// the user, those it does not hold, and whether a machine is there to ask.
    struct Lookup: Sendable, Equatable {
        var archivedByUser: Set<String>
        var unknown: Set<String>
        var canAsk: Bool
    }

    /// run keeps the groups of navigation free of the sessions the user is done with, until the
    /// task that runs it is cancelled. The store holds neither the archived sessions nor those of a
    /// launch before it loads: once a machine is live, or once canAsk says so, as when every machine
    /// of the app loaded or is out of reach, each session of a group it does not hold is
    /// asked for, again each time the store loses it, and dropped when no machine has it or it
    /// comes archived by the user. It looks up the sessions of the groups alone. The reads are its
    /// child tasks, cancelled with it.
    public static func run(
        store: Store, navigation: Navigation, canAsk: (@MainActor () -> Bool)? = nil,
        retryDelays: [Duration] = [.seconds(1), .seconds(5), .seconds(30)]
    ) async {
        let lookups = Observations {
            let sessionIDs = navigation.groups.sessionIDs
            return Lookup(
                archivedByUser: sessionIDs.filter { store.session($0).map(isArchivedByUser) == true },
                unknown: sessionIDs.filter { store.session($0) == nil },
                canAsk: canAsk?() ?? store.connectionStates.values.contains(.live))
        }
        await withTaskGroup(of: Void.self) { reads in
            var asked: Set<String> = []
            for await lookup in lookups {
                if !lookup.archivedByUser.isEmpty { navigation.forget(lookup.archivedByUser) }
                // A session the store holds again is asked for anew once it loses it.
                asked.formIntersection(lookup.unknown)
                guard lookup.canAsk else { continue }
                for sessionID in lookup.unknown.sorted() where asked.insert(sessionID).inserted {
                    reads.addTask {
                        await forgetIfGone(sessionID, from: store, in: navigation, retryDelays: retryDelays)
                    }
                }
            }
            reads.cancelAll()
        }
    }

    /// isArchivedByUser says session was archived by the user, not by the service on its own.
    static func isArchivedByUser(_ session: Hubloo_V1_Session) -> Bool {
        session.archived && !session.archivedAutomatically
    }

    /// forgetIfGone asks the store for the session sessionID, and again after each of retryDelays
    /// while it fails for another reason than a session no machine has, and takes it out of the
    /// groups of navigation when no machine has it. A session that comes archived by the user is
    /// taken out by the lookup that sees it.
    static func forgetIfGone(
        _ sessionID: String, from store: Store, in navigation: Navigation, retryDelays: [Duration]
    ) async {
        for delay in [Duration.zero] + retryDelays {
            if delay > .zero, (try? await Task.sleep(for: delay)) == nil { return }
            do {
                try await store.fetchSession(sessionID)
                return
            } catch {
                if Store.isSessionNotFound(error) {
                    navigation.forget([sessionID])
                    return
                }
                if Task.isCancelled { return }
            }
        }
    }
}
