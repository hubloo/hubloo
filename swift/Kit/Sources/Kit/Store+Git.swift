import Foundation

/// The durable events of the machines, among them the git state of the sessions and the projects
/// of the machines: the branch line of the sidebar, the git block of the inspector and the list of
/// projects.
extension Store {
    /// The latest git state of a session; nil until its service sends one.
    public func gitState(for sessionID: String) -> Hubloo_V1_GitState? {
        gitBySession.observed(sessionID)
    }

    /// The git states of every session, by session id: a lookup of many sessions reads them at once
    /// rather than one by one.
    public func gitStates() -> [String: Hubloo_V1_GitState] {
        gitBySession.observedAll()
    }

    /// The projects of every machine, by machine id then project id.
    public func projectsByMachineID() -> [String: [String: Hubloo_V1_Project]] {
        projectsByMachine
    }

    /// The projects the machine machineID found, by name.
    public func projects(of machineID: String) -> [Hubloo_V1_Project] {
        (projectsByMachine[machineID]?.values ?? [:].values)
            .sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }

    /// The project projectID of the machine machineID.
    public func project(_ projectID: String, of machineID: String) -> Hubloo_V1_Project? {
        projectsByMachine[machineID]?[projectID]
    }

    /// Applies a durable event of the machine machineID.
    func apply(_ event: Hubloo_V1_Event, from machineID: String) {
        cursors[machineID] = event.seq
        markCache(machineID) { $0.cursor = true }
        switch event.change {
        case .session(let session) where session.deleted:
            // The same id under another machine names another session.
            if machineOfSession[session.id] == machineID { forget(session.id) }
        case .session(let session):
            apply(session, from: machineID, live: liveAfter[machineID].map { event.seq > $0 } ?? false)
            if event.itemsReset {
                itemsWereReset(in: session.id)
            } else if session.imported {
                importedSessionChanged(session)
            }
        case .item(let item):
            apply(item)
        case .module(let module):
            apply(module)
        case .git(let git):
            apply(git)
        case .project(let project):
            apply(project, from: machineID)
        case nil:
            break
        }
    }

    /// Keeps the git state of a session: the events come in order, so the last is the latest.
    func apply(_ git: Hubloo_V1_GitState) {
        gitBySession[git.sessionID] = git
        if let machineID = machineOfSession[git.sessionID] {
            markCache(machineID) { $0.git.insert(git.sessionID) }
        }
    }

    /// Keeps a project of the machine machineID.
    func apply(_ project: Hubloo_V1_Project, from machineID: String) {
        projectsByMachine[machineID, default: [:]][project.id] = project
        markCache(machineID) { $0.projects.insert(project.id) }
    }
}
