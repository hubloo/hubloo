import Kit

extension FolderList {
    /// taskFolders are the folders of the user on machineID, as a task names them.
    public func taskFolders(on machineID: String) -> [Hubloo_V1_TaskFolder] {
        folders.compactMap { folder in
            folder.paths[machineID].map { path in
                .with {
                    $0.name = folder.name
                    $0.path = path
                    $0.remote = folder.remote
                    $0.place = folder.place
                }
            }
        }
    }
}

extension TaskBoard {
    /// keepFolder gives the task taskID the folder at path its first chat starts in, one of folders, so
    /// that what the chat plans is done there. A task that touches a folder already, itself or by the
    /// tasks under it, keeps its own; a failure leaves it without one, for the chat to name.
    public func keepFolder(_ path: String, of taskID: String, among folders: [Hubloo_V1_TaskFolder]) async {
        guard let tree = spaceID(of: taskID).flatMap(tree), tree.folders(of: taskID).isEmpty,
            let folder = folders.first(where: { FolderPath.key($0.path) == FolderPath.key(path) })
        else { return }
        try? await updateTask(taskID) { $0.folders.folders = [folder] }
    }
}
