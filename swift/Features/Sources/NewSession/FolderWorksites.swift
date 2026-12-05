import Foundation
import Kit

/// FolderWorksites is where the agent of a new session may work in a folder, as its machine told:
/// the worksites the providers of the machine would prepare, then the folder itself on its branch.
/// The line of the new session names the branch the agent will work on, which is what the choice
/// changes for the user: a new branch apart, or the branch of the folder with its changes.
public struct FolderWorksites: Equatable, Sendable {
    /// Entry is a choice of the menu of the worksite.
    public struct Entry: Equatable, Sendable, Identifiable {
        /// id is what the settings of the session name: the provider of a worksite, empty for the
        /// folder.
        public let id: String
        public let title: String
        public let detail: String
    }

    /// machineID and folder are the machine and the folder the answer is about.
    public let machineID: String
    public let folder: String
    /// branch is the current branch of the folder, empty on a detached HEAD.
    public let branch: String
    /// offers are the worksites the providers would prepare, the one a session gets without a
    /// choice first.
    public let offers: [Hubloo_V1_WorksiteOffer]

    public init(machineID: String, folder: String, branch: String, offers: [Hubloo_V1_WorksiteOffer]) {
        self.machineID = machineID
        self.folder = folder
        self.branch = branch
        self.offers = offers
    }

    /// defaultChoice is where a session works without a choice: the first worksite offered.
    var defaultChoice: String? { offers.first?.provider }

    /// title is what the line shows for choice: a new branch for a worksite, the branch of the
    /// folder for the folder.
    func title(of choice: String?) -> String {
        if choice == "" { return folderTitle }
        return String(localized: "New branch", bundle: #bundle)
    }

    /// entries are the choices of the menu: each worksite offered, then the folder.
    var entries: [Entry] {
        offers.map { offer in
            Entry(
                id: offer.provider,
                title: offer.base.isEmpty
                    ? String(localized: "New branch", bundle: #bundle)
                    : String(localized: "New branch from \(offer.base)", bundle: #bundle),
                detail: String(localized: "In a \(offer.title) environment, apart from your folder", bundle: #bundle))
        }
            + [
                Entry(
                    id: "", title: folderTitle,
                    detail: branch.isEmpty
                        ? String(localized: "Its current commit, with your changes", bundle: #bundle)
                        : String(localized: "The current branch of the folder, with your changes", bundle: #bundle))
            ]
    }

    /// folderTitle names the folder by its branch, which the app shows as git names it.
    private var folderTitle: String {
        branch.isEmpty ? String(localized: "This folder", bundle: #bundle) : branch
    }
}
