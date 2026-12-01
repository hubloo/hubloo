import Foundation

/// The sessions the store reads on demand. It loads the sessions not archived with every machine;
/// the archived ones, thousands of imports for a heavy user, are read one by one when the user opens
/// one, from a search hit say, then kept up to date by the events like the others.
extension Store {
    /// Replaces the sessions of machineID with those of a reload, the sessions not archived. The
    /// archived ones held, read on demand, stay, read again since the events missed may have
    /// changed them; one the service no longer has is forgotten.
    func reload(_ sessions: [Hubloo_V1_Session], cursor: Int64, from machineID: String) {
        var kept = Set(sessions.map(\.id))
        var archived: [String] = []
        for (sessionID, owner) in machineOfSession where owner == machineID && !kept.contains(sessionID) {
            if sessionsByID[sessionID]?.archived == true {
                kept.insert(sessionID)
                archived.append(sessionID)
            } else {
                forget(sessionID)
            }
        }
        if !archived.isEmpty, let client = machines[machineID]?.client {
            Task { await self.readAgain(archived, of: machineID, through: client) }
        }
        for session in sessions {
            // A reload after a resync mostly brings back the sessions held: only those that differ
            // are applied, so the views and the observers of the changes see only what changed. The
            // session held has no git state, kept apart: it is compared without it, and the git
            // state answered is kept when it differs.
            var held = session
            held.clearGit()
            if sessionsByID[session.id] != held || machineOfSession[session.id] != machineID {
                apply(session, from: machineID, live: false, gitReadAfter: cursor)
            } else {
                keepGit(of: session, readAfter: cursor)
            }
            noteLiveness(of: session)
        }
        cursors[machineID] = cursor
        markReplaced(machineID)
        // The events missed may have changed the items held: their latest page is read again.
        for list in itemLists.keys where kept.contains(list.sessionID) {
            Task { try? await self.loadLatestItems(of: list) }
        }
    }

    /// readAgain reads the sessions sessionIDs of machineID from its service, applying those that
    /// changed and forgetting those it no longer has. A failure leaves a session as it was held.
    func readAgain(_ sessionIDs: [String], of machineID: String, through client: ServiceClient) async {
        for sessionID in sessionIDs {
            do {
                let askedAt = cursors[machineID] ?? 0
                let session = try await client.getSession(sessionID)
                guard machineOfSession[sessionID] == machineID, Self.isNewer(session, than: sessionsByID[sessionID])
                else { continue }
                apply(session, from: machineID, live: false, gitReadAfter: askedAt)
                noteLiveness(of: session)
            } catch let error as APIError where error.code == Self.sessionNotFoundCode {
                if machineOfSession[sessionID] == machineID { forget(sessionID) }
            } catch {
                continue
            }
        }
    }

    /// Applies the event of a session of the machine machineID, but an archived session the store
    /// does not hold: the store reads those on demand.
    func applySession(of event: Hubloo_V1_Event, _ session: Hubloo_V1_Session, from machineID: String) {
        guard !session.archived || sessionsByID[session.id] != nil else { return }
        apply(session, from: machineID, live: liveAfter[machineID].map { event.seq > $0 } ?? false)
        if event.itemsReset {
            itemsWereReset(in: session.id)
        } else if session.imported {
            importedSessionChanged(session)
        }
    }

    /// Remembers which machine found each session of results, for one opened from a hit.
    func rememberMachines(of results: [SearchResult]) {
        foundOn = [:]
        for result in results {
            switch result.hit.target {
            case .session(let session): foundOn[session.sessionID] = result.machineID
            case .item(let item): foundOn[item.sessionID] = result.machineID
            case nil: break
            }
        }
    }

    /// fetchSession returns the session sessionID, read from its machine when the store does not hold
    /// it: the machine whose service found it in the last search, or each machine followed in turn.
    /// The store holds it from then on. When none gives it, it throws the error of the last machine
    /// asked that failed for another reason than not having it, since that machine may have it, else
    /// the error of the last machine asked; it returns nil when no machine is followed.
    @discardableResult
    public func fetchSession(_ sessionID: String) async throws -> Hubloo_V1_Session? {
        if let held = sessionsByID[sessionID] { return held }
        let candidates = foundOn[sessionID].map { [$0] } ?? machines.keys.sorted()
        var failure: (any Error)?
        for machineID in candidates {
            guard let client = machines[machineID]?.client else { continue }
            let askedAt = cursors[machineID] ?? 0
            let session: Hubloo_V1_Session
            do {
                session = try await client.getSession(sessionID)
            } catch {
                // A machine that could not answer outweighs one that does not have the session.
                if failure.map(Self.isSessionNotFound) ?? true { failure = error }
                continue
            }
            // An event may have brought it meanwhile: the more recent of the two stays. A machine
            // dropped meanwhile shows nothing of it.
            if let held = sessionsByID[sessionID], !Self.isNewer(session, than: held) { return held }
            guard machines[machineID] != nil else { return nil }
            apply(session, from: machineID, live: false, gitReadAfter: askedAt)
            noteLiveness(of: session)
            return session
        }
        if let failure { throw failure }
        return nil
    }

    /// answeringSessionID returns a session of machineID, any machine when nil, to ask what only a
    /// session answers, such as the models of the machine: latestSessionID(on:), or when the store
    /// holds no session of the machine, its most recent one, archived or not, read from its service
    /// and held from then on. Nil when no machine has a session or none answers.
    public func answeringSessionID(on machineID: String?) async -> String? {
        if let sessionID = latestSessionID(on: machineID) { return sessionID }
        let candidates = machineID.map { [$0] } ?? machines.keys.sorted()
        for machineID in candidates {
            let askedAt = cursors[machineID] ?? 0
            guard let client = machines[machineID]?.client,
                let latest = try? await client.listSessions(includeArchived: true, pageSize: 1).sessions.first
            else { continue }
            if sessionsByID[latest.id] == nil || Self.isNewer(latest, than: sessionsByID[latest.id]) {
                guard machines[machineID] != nil else { continue }
                apply(latest, from: machineID, live: false, gitReadAfter: askedAt)
                noteLiveness(of: latest)
            }
            return latest.id
        }
        return nil
    }

    /// isNewer tells whether session changed after held, nil holding nothing.
    nonisolated static func isNewer(_ session: Hubloo_V1_Session, than held: Hubloo_V1_Session?) -> Bool {
        guard let held else { return true }
        let left = session.updateTime
        let right = held.updateTime
        return (left.seconds, left.nanos) > (right.seconds, right.nanos)
    }
}
