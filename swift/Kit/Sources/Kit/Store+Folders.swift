import Foundation

/// What the machines tell of the folders of the user, which the app keeps in its settings.
extension Store {
    /// inspectFolder asks the machine machineID what the folder at path is, with the worksites its
    /// providers would prepare for a session in it when worksites is set.
    public func inspectFolder(_ path: String, on machineID: String, worksites: Bool = false) async throws
        -> Hubloo_V1_InspectFolderResponse
    {
        guard let machine = machines[machineID] else { throw StoreError.unknownMachine(machineID) }
        return try await machine.client.inspectFolder(path, worksites: worksites)
    }
}
