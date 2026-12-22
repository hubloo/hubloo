import DesignSystem
import FeatureCore
import Foundation
import Kit
import SwiftUI

/// ProofChip is the artefact that proves a criterion, after its text: its symbol and its name, which a
/// click opens.
struct ProofChip: View {
    let artefact: Hubloo_V1_Artefact
    /// among are the artefacts Quick Look steps through.
    let among: [Hubloo_V1_Artefact]
    let files: ArtefactFiles
    @Environment(\.openURL) private var openURL

    var body: some View {
        LinkChip(artefact.name, symbol: TaskPresentation.symbol(of: artefact.kind)) {
            files.open(artefact, among: among, openURL: openURL)
        }
    }
}

extension TaskPresentation {
    /// proof is the artefact that proves criterion among artefacts, nil for one a person ticked, or
    /// whose proof the page does not know.
    static func proof(of criterion: Hubloo_V1_TaskCriterion, among artefacts: [Hubloo_V1_Artefact])
        -> Hubloo_V1_Artefact?
    {
        guard !criterion.proofArtefactID.isEmpty else { return nil }
        return artefacts.first { $0.id == criterion.proofArtefactID }
    }
}

/// PullRequestLink is a pull request made for a task, as its page links to it.
struct PullRequestLink: Identifiable, Equatable {
    /// id is the address of the pull request.
    let id: String
    let title: String
    /// name is its repository and its number, "api #415".
    let name: String

    /// links are the pull requests of the task taskID, then those of the tasks under it, each once.
    static func links(of taskID: String, in tree: TaskTree) -> [PullRequestLink] {
        guard let task = tree.task(taskID) else { return [] }
        var seen: Set<String> = []
        return ([task] + tree.under(taskID)).flatMap(\.pullRequests).filter { seen.insert($0.url).inserted }.map {
            let repository = $0.repository.split(separator: "/").last.map(String.init) ?? $0.repository
            return PullRequestLink(id: $0.url, title: $0.title, name: "\(repository) #\($0.number)")
        }
    }
}

/// PullRequestsSection links to the pull requests made for a task and for those under it; it shows
/// only when there are some.
struct PullRequestsSection: View {
    let taskID: String
    let tree: TaskTree
    @Environment(\.openURL) private var openURL

    var body: some View {
        let links = PullRequestLink.links(of: taskID, in: tree)
        if !links.isEmpty {
            PageSection(String(localized: "Pull requests", bundle: #bundle)) {
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    ForEach(links) { link in
                        LinkRow(link.title, symbol: .pullRequest, detail: link.name) { open(link) }
                    }
                }
            }
        }
    }

    private func open(_ link: PullRequestLink) {
        if let url = URL(string: link.id), SafeLink.allows(url) { openURL(url) }
    }
}
