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
