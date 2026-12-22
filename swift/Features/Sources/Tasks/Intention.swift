import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// IntentionSection shows what the intention of a task wants and does not want, a line each, under a
/// heading that opens its document. Without an intention, a grey line starts the chat that writes one,
/// whose agent speaks first.
struct IntentionSection: View {
    let task: Hubloo_V1_Task
    /// work runs what works on the task, once it has its folders.
    let work: (@escaping @MainActor () -> Void) -> Void
    @Environment(Store.self) private var store
    @Environment(Navigation.self) private var navigation

    var body: some View {
        PageSection(String(localized: "Brief", bundle: #bundle)) {
            let points = IntentionPoint.points(of: task)
            if !points.isEmpty {
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    ForEach(points) { IntentionLine(point: $0) }
                }
            } else if !task.hasIntention_p {
                AddLine(title: String(localized: "Add a brief…", bundle: #bundle)) {
                    work { navigation.startIntention(of: task.id, in: store.tasks) }
                }
            }
        }
        .opening(task.hasIntention_p ? { navigation.tasks.openIntention(of: task.id) } : nil)
    }
}

/// IntentionPoint is a line of an intention: something wanted, or not.
struct IntentionPoint: Identifiable, Equatable {
    /// id is the place of the line, which two lines of the same words do not share.
    let id: Int
    let text: String
    let isWanted: Bool

    /// points are the lines of the intention of task, what it wants first.
    static func points(of task: Hubloo_V1_Task) -> [IntentionPoint] {
        (task.wants.map { ($0, true) } + task.notWants.map { ($0, false) }).enumerated().map {
            IntentionPoint(id: $0, text: $1.0, isWanted: $1.1)
        }
    }
}

/// IntentionLine is a line of an intention: a green check for what is wanted, a grey cross for what is
/// not.
private struct IntentionLine: View {
    let point: IntentionPoint
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.xxs) {
            // On the edge of the page, its text under the one of the criteria.
            Image(point.isWanted ? .checkmark : .close)
                .iconSize(.small)
                .frame(width: IconSize.medium.slot, alignment: .leading)
                .foregroundStyle(point.isWanted ? theme.success : theme.textSecondary)
                .accessibilityLabel(
                    point.isWanted
                        ? LocalizedStringResource("Wanted", bundle: #bundle)
                        : LocalizedStringResource("Not wanted", bundle: #bundle))
            Text(verbatim: point.text)
                .textStyle(.text)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// IntentionPage is the document of the intention of a task: its path, its title, then the document as
/// its agent wrote it.
struct IntentionPage: View {
    let task: Hubloo_V1_Task
    let space: Hubloo_V1_Space
    let tree: TaskTree
    @Environment(Store.self) private var store
    /// rendered is the document cut into its blocks, away from the main thread.
    @State private var rendered: RenderedMarkdown?

    var body: some View {
        let title = String(localized: "Brief", bundle: #bundle)
        let document = store.tasks.intention(of: task.id)
        VStack(spacing: 0) {
            PageHeader { TaskPath(task: task, space: space, tree: tree, page: title) }
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.l) {
                    Text(title).textStyle(.title)
                    if let rendered { AgentMessage(rendered) }
                }
                .frame(maxWidth: Size.composer, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Spacing.chatSide)
                .padding(.top, Spacing.xxs)
                .padding(.bottom, Spacing.xl)
            }
        }
        .environment(\.openURL, .safeLinks)
        .task(id: document) {
            guard let document else { return }
            let blocks = await Task.detached(priority: .userInitiated) { RenderedMarkdown.render(document) }.value
            if !Task.isCancelled { rendered = blocks }
        }
    }
}
