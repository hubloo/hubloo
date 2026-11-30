import Foundation

/// The git states of the sessions and the projects of the machines in a SQLiteCache, sealed like the
/// other records.
extension SQLiteCache {
    /// Writes the git states of the sessions held and the projects of the machine.
    func writeGit(_ changes: CacheBatch.MachineChanges, of machineID: String) throws {
        let held = "SELECT 1 FROM session WHERE machine_id = ? AND id = ?"
        let upsertGit = try database.prepare(
            "INSERT OR REPLACE INTO git_state (machine_id, session_id, data) VALUES (?, ?, ?)")
        for (sessionID, git) in changes.gitStates {
            guard try database.exists(held, [.text(machineID), .text(sessionID)]) else { continue }
            let data = try seal.seal(git, ["git", machineID, sessionID])
            try upsertGit.run([.text(machineID), .text(sessionID), .blob(data)])
        }
        let upsertProject = try database.prepare(
            "INSERT OR REPLACE INTO project (machine_id, id, data) VALUES (?, ?, ?)")
        for project in changes.projects {
            let data = try seal.seal(project, ["project", machineID, project.id])
            try upsertProject.run([.text(machineID), .text(project.id), .blob(data)])
        }
    }

    /// Creates the tables of the git states of the sessions and of the projects of the machines.
    static func createGitTables(_ database: SQLiteDatabase) throws {
        try database.execute(
            """
            CREATE TABLE git_state (
              machine_id TEXT NOT NULL,
              session_id TEXT NOT NULL,
              data BLOB NOT NULL,
              PRIMARY KEY (machine_id, session_id),
              FOREIGN KEY (machine_id, session_id) REFERENCES session(machine_id, id) ON DELETE CASCADE
            );
            CREATE TABLE project (
              machine_id TEXT NOT NULL REFERENCES machine(id) ON DELETE CASCADE,
              id TEXT NOT NULL,
              data BLOB NOT NULL,
              PRIMARY KEY (machine_id, id)
            );
            """)
    }
}
