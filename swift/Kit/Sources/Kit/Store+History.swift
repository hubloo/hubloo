import Foundation

/// ImportPoll is the task that reads the progress of the import of a machine while it runs.
struct ImportPoll {
    let token: String
    let task: Task<Void, Never>
}

/// The import of the history of each machine: its settings, kept by the service for the user, and
/// the progress of the import of the existing conversations. Each read or change carries an
/// identifier the store generates, and only the answer of the latest one is kept: a slow answer
/// never undoes a later change.
extension Store {
    /// importSettings returns how the history of the machine machineID is imported, nil until
    /// loadImport(of:) or a change has read them.
    public func importSettings(of machineID: String) -> Hubloo_V1_ImportSettings? {
        importSettingsByMachine[machineID]
    }

    /// importProgress returns how far the import of the existing conversations of machineID went,
    /// nil when none ran since its service started.
    public func importProgress(of machineID: String) -> Hubloo_V1_ImportProgress? {
        importProgressByMachine[machineID]
    }

    /// loadImport reads the import settings and progress of the machine machineID, and follows the
    /// progress while an import runs.
    public func loadImport(of machineID: String) async throws {
        let client = try client(ofMachine: machineID)
        let requestID = beginImportRequest(on: machineID)
        let readSettings = try await client.importSettings()
        let readProgress = try await client.importProgress()
        guard importRequests[machineID] == requestID else { return }
        importSettingsByMachine[machineID] = readSettings
        importProgressByMachine[machineID] = readProgress
        if readProgress?.running == true { followImport(of: machineID) }
    }

    /// updateImport changes what is given of the import settings of the machine machineID. Asking
    /// for the existing conversations starts their import, whose progress the store then follows
    /// until it ends, even when a later change answered first; no longer asking for them stops it.
    public func updateImport(of machineID: String, importExisting: Bool? = nil, autoImport: Bool? = nil)
        async throws
    {
        let client = try client(ofMachine: machineID)
        let requestID = beginImportRequest(on: machineID)
        let settings = try await client.updateImportSettings(importExisting: importExisting, autoImport: autoImport)
        if importRequests[machineID] == requestID { importSettingsByMachine[machineID] = settings }
        if settings.importExisting { followImport(of: machineID) }
    }

    /// followImport reads the progress of the import of machineID every importPollInterval until it
    /// no longer runs, then reads the settings again for when it went through.
    func followImport(of machineID: String) {
        guard importPolls[machineID] == nil else { return }
        let token = makeID()
        let task = Task { [weak self] in
            await self?.pollImport(of: machineID, token: token)
            self?.endImportPoll(token, of: machineID)
        }
        importPolls[machineID] = ImportPoll(token: token, task: task)
    }

    /// isFollowingImport tells whether the store reads the progress of the import of machineID.
    func isFollowingImport(_ machineID: String) -> Bool {
        importPolls[machineID] != nil
    }

    func stopFollowingImport(of machineID: String) {
        importPolls.removeValue(forKey: machineID)?.task.cancel()
    }

    func forgetImport(of machineID: String) {
        importSettingsByMachine[machineID] = nil
        importProgressByMachine[machineID] = nil
        importRequests[machineID] = nil
    }

    /// pollImport reads the progress until the import no longer runs. It lets go of the machine
    /// before reading the settings a last time, so an import started meanwhile is followed anew.
    private func pollImport(of machineID: String, token: String) async {
        while !Task.isCancelled, let client = machines[machineID]?.client {
            // A failed read is tried again: the service may be restarting while its import resumes.
            do {
                let progress = try await client.importProgress()
                guard !Task.isCancelled else { return }
                importProgressByMachine[machineID] = progress
                if progress?.running != true {
                    endImportPoll(token, of: machineID)
                    await refreshImportSettings(of: machineID, through: client)
                    return
                }
            } catch {}
            do { try await sleep(importPollInterval) } catch { return }
        }
    }

    /// refreshImportSettings reads the settings again once an import ended, unless the user changed
    /// them meanwhile: that change answers with fresher settings than this read.
    private func refreshImportSettings(of machineID: String, through client: ServiceClient) async {
        let requestID = importRequests[machineID]
        guard let settings = try? await client.importSettings(), importRequests[machineID] == requestID else {
            return
        }
        importSettingsByMachine[machineID] = settings
    }

    private func endImportPoll(_ token: String, of machineID: String) {
        if importPolls[machineID]?.token == token { importPolls[machineID] = nil }
    }

    private func beginImportRequest(on machineID: String) -> String {
        let requestID = makeID()
        importRequests[machineID] = requestID
        return requestID
    }

    private func client(ofMachine machineID: String) throws -> ServiceClient {
        guard let machine = machines[machineID] else { throw StoreError.unknownMachine(machineID) }
        return machine.client
    }
}
