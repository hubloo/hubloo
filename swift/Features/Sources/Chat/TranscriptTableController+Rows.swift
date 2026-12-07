import AppKit
import Composer
import DesignSystem
import Kit
import SwiftUI

extension TranscriptTableController {
    /// Gives a canvas the layout of its row. A row whose layout the background has yet to bring
    /// shows empty, at its height, for the few frames it takes.
    func configure(_ canvas: RowCanvas, row index: Int) {
        guard rows.indices.contains(index), let info = infos[rows[index].id] else { return }
        let row = rows[index]
        if canvas.layoutVersion != info.version {
            if let layout = layout(of: row.id) {
                canvas.layoutVersion = info.version
                canvas.rowLayout = layout
            } else {
                canvas.layoutVersion = -1
                canvas.rowLayout = .empty(width: width)
                wake()
            }
        }
        canvas.alphaValue = TranscriptList.opacity(of: row, during: rewind)
        canvas.selectedRanges = selectedRanges(of: row.id)
        canvas.onAction = { [weak self] action in self?.perform(action, on: row.id) }
        canvas.onLink = { url in NSWorkspace.shared.open(url) }
        installSlots(in: canvas, row: row, layout: canvas.rowLayout)
    }

    /// Puts the views of their own of a row in their slots, and takes out those of another row.
    func installSlots(in canvas: RowCanvas, row: TranscriptRow, layout: RowLayout) {
        var keep: Set<ObjectIdentifier> = []
        for slot in layout.slots {
            guard let hosting = hosting(for: slot, in: row) else { continue }
            keep.insert(ObjectIdentifier(hosting))
            if hosting.superview !== canvas { canvas.addSubview(hosting) }
            let origin = canvas.contentOrigin
            hosting.frame = slot.frame.offsetBy(dx: origin.x, dy: origin.y)
        }
        for subview in canvas.hostedViews where !keep.contains(ObjectIdentifier(subview)) {
            subview.removeFromSuperview()
        }
    }

    func hosting(for slot: RowSlot, in row: TranscriptRow) -> NSView? {
        switch row {
        case .queued: hosted[row.id]?.view
        case .tools(_, let entries):
            entries.first { ConversationLayouts.detailSlot($0.id) == slot.key }.flatMap {
                hosted["detail:\($0.id)"]?.view
            }
        case .card(let entry): slot.key == CardCommand.slot(entry.id) ? hostedCard(entry) : nil
        default: nil
        }
    }

    func updateOpacity() {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.quickDuration
            for (id, canvas) in document.canvasesInUse {
                guard let row = infos[id]?.row else { continue }
                canvas.animator().alphaValue = TranscriptList.opacity(of: row, during: rewind)
            }
        }
    }

    /// What VoiceOver reads of a row, from its content: a row out of view keeps no layout.
    func accessibilityText(of index: Int) -> String? {
        guard rows.indices.contains(index) else { return nil }
        return accessibilityText(of: rows[index])
    }

    // One case per kind of row: the switch grows with them, and stays exhaustive.
    // swiftlint:disable cyclomatic_complexity

    /// What VoiceOver reads of a row, from its content.
    func accessibilityText(of row: TranscriptRow) -> String? {
        switch row {
        case .user(let user): return user.shownText
        case .agentText(let id, let text, _), .plan(let id, let text, _):
            return text + (infos[id]?.state.live ?? "")
        case .tools(let id, let entries):
            let unfolded = unfoldedTools[id] ?? false
            let lines = ToolPresentation.shown(entries, unfolded: unfolded).map {
                AccessibilityText.tool(ToolPresentation.row(for: $0))
            }
            let fold = ToolPresentation.fold(for: entries, unfolded: unfolded).map { AccessibilityText.toolFold($0) }
            return (lines + [fold].compactMap { $0 }).joined(separator: "\n")
        case .file(_, let call): return ToolPresentation.path(of: call)
        case .agents(_, let entries): return entries.map { "\($0.name), \($0.task)" }.joined(separator: "\n")
        case .agentPrompt, .peerMessage: return PeerMessageText.content(of: row).map(PeerMessageText.accessibility)
        case .notice(_, let text): return text
        case .compaction(_, _, let idle): return NoticeText.compactionTitle(idle: idle)
        case .queued(let message): return model.queuedLine(of: message) ?? message.text
        case .streaming: return infos["streaming"]?.state.streaming.map(\.text).joined(separator: "\n\n")
        case .card(let entry): return CardRows.accessibilityText(entry, locale: .current)
        }
    }
    // swiftlint:enable cyclomatic_complexity

    // MARK: - Views of their own

    func detailHeight(_ entry: ToolEntry) -> CGFloat {
        let detail = ToolPresentation.detail(for: entry)
        let showsAll = model.showsWholeOutput(entry.id)
        var content = Hasher()
        content.combine(String(describing: detail))
        content.combine(entry.isRunning)
        content.combine(showsAll)
        return hostedHeight(key: "detail:\(entry.id)", content: content.finalize()) {
            AnyView(
                ToolDetailView(
                    detail: detail, isRunning: entry.isRunning, showsAll: showsAll,
                    onShowAll: { [weak model] in model?.showWholeOutput(entry.id, true) },
                    onShowLess: { [weak model] in model?.showWholeOutput(entry.id, false) }
                )
                .environment(\.readingSize, self.readingSize))
        }
    }

    /// The view the card of an entry hosts in its slot, at the reading size and the zoom of the
    /// conversation, made again only when the card, its state, its context, the reading size or the
    /// zoom change; nil when its element hosts none. Its links open only what a link of the agent
    /// may open (`OpenURLAction.safeLinks`).
    func hostedCard(_ entry: CardEntry) -> NSView? {
        let key = CardCommand.slot(entry.id)
        let made = HostedCard(
            entry: entry, state: model.cardState(entry.id),
            context: model.cardContext(for: entry, readingSize: readingSize), readingSize: readingSize, zoom: zoom)
        if let hosting = hosted[key], hostedCards[key] == made { return hosting.view }
        guard let view = CardRows.hostedView(entry, state: made.state, context: made.context) else {
            hosted[key] = nil
            hostedCards[key] = nil
            return nil
        }
        let rooted = AnyView(
            view.environment(\.readingSize, readingSize).environment(\.zoom, zoom).environment(\.openURL, .safeLinks))
        if let hosting = hosted[key] {
            hosting.rootView = rooted
        } else {
            let hosting = NSHostingController(rootView: rooted)
            hosting.sizingOptions = []
            hosted[key] = hosting
        }
        hostedCards[key] = made
        return hosted[key]?.view
    }

    func queuedHeight(_ message: QueuedMessage) -> CGFloat {
        var content = Hasher()
        content.combine(message.text)
        // The previews of a message never change: their number tells its content.
        content.combine(message.images.count)
        content.combine(model.queuedLine(of: message))
        return hostedHeight(key: TranscriptRow.queued(message).id, content: content.finalize()) {
            self.queuedView(message)
        }
    }

    /// The view of a message waiting in the queue: its bubble, or the line of the button of a card
    /// it was sent by, which shows none of its text and is only removed.
    func queuedView(_ message: QueuedMessage) -> AnyView {
        let composer = model.composer
        if let line = model.queuedLine(of: message) {
            return AnyView(
                QueuedActionLine(line, onRemove: { Task { await composer.remove(message) } })
                    .environment(\.readingSize, readingSize))
        }
        return AnyView(
            QueuedMessageBubble(
                message.text,
                images: TranscriptImage.previews(message.images.map(\.data), of: message.id).compactMap {
                    $0.decoded?.image
                },
                onSendNow: { Task { await composer.sendNow(message) } },
                onEdit: { Task { await composer.edit(message) } },
                onRemove: { Task { await composer.remove(message) } }
            )
            .environment(\.readingSize, readingSize))
    }

    /// The height of a view of its own at the width of the rows, measured again only when its
    /// content, the width, the reading size or the zoom change. SwiftUI measures it in the width of
    /// the rows, where its text wraps; the view takes the frame of its slot, and AppKit sizes nothing.
    func hostedHeight(key: String, content: Int, view: () -> AnyView) -> CGFloat {
        if let measured = hostedHeights[key], hosted[key] != nil, measured.content == content,
            measured.width == width, measured.readingSize == readingSize, measured.zoom == zoom
        {
            return measured.height
        }
        let hosting: NSHostingController<AnyView>
        if let existing = hosted[key] {
            hosting = existing
            hosting.rootView = view()
        } else {
            hosting = NSHostingController(rootView: view())
            hosting.sizingOptions = []
            hosted[key] = hosting
        }
        let fitting = hosting.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
        let height = ceil(fitting.height)
        hostedHeights[key] = HostedHeight(
            content: content, width: width, readingSize: readingSize, zoom: zoom, height: height)
        return height
    }

    // MARK: - Actions

    /// Runs what a click on a row asks.
    func perform(_ action: RowAction, on rowID: String) {
        let command: String
        switch action {
        case .command(let name): command = name
        case .copy(_, let key): command = key
        }
        if command.hasPrefix(CardRows.commandPrefix), case .card(let entry) = rows.first(where: { $0.id == rowID }) {
            model.giveKeys(to: entry)
            if Self.focusesCard(command) { document.window?.makeFirstResponder(document) }
            Task { await model.perform(card: command, on: entry) }
            return
        }
        model.giveKeys(to: nil)
        if performOnCode(command, rowID: rowID) { return }
        switch command {
        case ConversationLayouts.toggleFileCommand:
            let current = infos[rowID]?.state.fileExpanded ?? defaultFileExpanded(rowID)
            expandedFiles[rowID] = !current
            relayout(rowID)
        case ConversationLayouts.toggleAllLinesCommand:
            fileAllLines.formSymmetricDifference([rowID])
            relayout(rowID)
        case ConversationLayouts.toggleCompactionCommand:
            model.toggleDetail(rowID)
        case ConversationLayouts.expandPastedCommand:
            expandedPasted.insert(rowID)
            relayout(rowID)
        case ConversationLayouts.toggleToolFoldCommand:
            unfoldedTools[rowID] = !(infos[rowID]?.state.toolsUnfolded ?? false)
            relayout(rowID)
        default:
            performOnRow(command, rowID: rowID)
        }
    }

    /// Whether a click on a hit of a card that runs command gives the conversation the focus, so the
    /// card takes the keys: a control of its element does, as a click on its body does; a button of
    /// the chrome, which answers, declines, sends an action or opens it, leaves the focus where it
    /// was, in the composer say.
    static func focusesCard(_ command: String) -> Bool {
        let chrome = [
            CardCommand.answer, CardCommand.decline, CardCommand.declineWithReason, CardCommand.open,
            CardCommand.activate,
        ]
        return !chrome.contains(command) && !command.hasPrefix(CardCommand.act(""))
    }

    /// The card the keys pressed in the conversation go to: the one the reader clicked last, as its
    /// row now stands; nil, and the keys given to none, once its row left or its question settled.
    func keyedCard() -> CardEntry? {
        guard let id = model.keyedCardID else { return nil }
        guard case .card(let entry) = infos[id]?.row, !entry.isSettled else {
            model.giveKeys(to: nil)
            return nil
        }
        return entry
    }

    /// Gives the keys to the card under a press in the conversation, or to none for a press
    /// elsewhere.
    func pressed(at point: CGPoint) {
        guard let index = document.index(at: point.y), document.frame(of: index).contains(point),
            case .card(let entry) = infos[document.ids[index]]?.row
        else {
            model.giveKeys(to: nil)
            return
        }
        model.giveKeys(to: entry)
    }

    /// Opens a tool line or a sub-agent, or runs an action on a message of the user.
    func performOnRow(_ command: String, rowID: String) {
        if command.hasPrefix("tool/toggle/") {
            model.toggleDetail(String(command.dropFirst("tool/toggle/".count)))
        } else if command.hasPrefix("agent/prompt/") {
            model.toggleDetail(String(command.dropFirst("agent/prompt/".count)))
        } else if command.hasPrefix("agent/open/") {
            let id = String(command.dropFirst("agent/open/".count))
            withAnimation(Motion.standard) { model.openAgent(id) }
        } else if let action = UserMessageAction.allCases.first(where: {
            ConversationLayouts.actionCommand($0) == command
        }), let row = rows.first(where: { $0.id == rowID }), case .user(let user) = row {
            Task { await model.perform(action, on: user) }
        }
    }

    /// Lays out the row of a tool line whose detail opened or closed.
    func detailToggled(_ entryID: String) {
        let row = rows.first { row in
            switch row {
            case .tools(_, let entries): entries.contains { $0.id == entryID }
            case .compaction(let id, _, _): id == entryID
            case .agents(_, let entries): entries.contains { $0.id == entryID }
            case .card(let entry): entry.id == entryID
            default: false
            }
        }
        if let row { relayout(row.id) }
    }

    /// Folds, unfolds or marks as copied a block of code of a message, when the command is one of
    /// those.
    func performOnCode(_ command: String, rowID: String) -> Bool {
        let parts = command.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, let order = Int(parts[2]) else { return false }
        let key = parts[0]
        switch parts[1] {
        case "code-fold":
            unfoldedCode[key, default: []].formSymmetricDifference([order])
            relayout(rowID)
        case "code-copy":
            copiedCode[key, default: []].insert(order)
            relayout(rowID)
            Task { [weak self] in
                try? await Task.sleep(for: Self.copiedDelay)
                self?.copiedCode[key]?.remove(order)
                self?.relayout(rowID)
            }
        default:
            return false
        }
        return true
    }

    func defaultFileExpanded(_ rowID: String) -> Bool {
        guard case .file(_, let call) = rows.first(where: { $0.id == rowID }) else { return false }
        return DiffLine.parse(call.diff).count <= FileFold.expandedLineLimit
    }

    /// Lays one row out again after the reader opened or closed something in it. A reader at the
    /// bottom stays there, what opens pushing the conversation up to end right above the composer,
    /// as long as the top of the row stays in view; else, as for a reader up in the conversation,
    /// the top of the row stays where it was and what opens grows below it. A row folded back while
    /// the top of the view stands within it keeps its end where it was instead: what folded stands
    /// above the footer the reader clicked, which stays under the pointer.
    func relayout(_ rowID: String) {
        let followed = followsBottom
        let viewTop = scrollView.contentView.bounds.minY
        let before = document.index(of: rowID).map { index in
            (
                top: document.offsets[index] - viewTop, end: document.offsets[index + 1] - viewTop,
                height: document.heights[index]
            )
        }
        let anchoredInRow = !followed && captureAnchor()?.id == rowID
        touched.insert(rowID)
        update(to: rows, snapshot: snapshot(), keepAnchor: !followed)
        guard let before, let index = document.index(of: rowID) else {
            isPinned = distanceToBottom <= Size.followDistance
            return
        }
        if followed, document.offsets[index] - scrollView.contentView.bounds.minY < scrollView.contentInsets.top {
            scroll(to: document.offsets[index] - before.top)
        } else if anchoredInRow, document.heights[index] < before.height {
            scroll(to: document.offsets[index + 1] - before.end)
        }
        isPinned = distanceToBottom <= Size.followDistance
    }
}

/// The rows an update compares and lays out again.
extension TranscriptTableController {
    /// The index in all of the first row shown that is still there, nil when none of the first ones
    /// is.
    func firstSurvivor(in all: RowList) -> Int? {
        guard let first = rows.first else { return nil }
        if let index = all.firstIndex(where: { $0.id == first.id }) { return index }
        let positions = Dictionary(all.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        return rows.prefix(Self.firstRows).lazy.compactMap { positions[$0.id] }.first
    }

    /// The rows that may have changed when no item came: those following the live text, and those
    /// the reader touched.
    func changeable(_ shown: RowList, snapshot: Snapshot) -> [Int] {
        var indices: [Int] = []
        // The streaming row and the queued messages close the rows, after the rows of items.
        for index in shown.indices.reversed() {
            switch shown[index] {
            case .streaming, .queued: indices.append(index)
            case .user(let user) where !user.isConfirmed: continue
            default: break
            }
            if shown[index].isItem { break }
        }
        // The one row that follows the live text, which the model points at.
        if let liveRow = snapshot.liveRow {
            let index = liveRow - (snapshot.rows.count - shown.count)
            if shown.indices.contains(index), !indices.contains(index) { indices.append(index) }
        }
        for id in touched {
            if let index = document.index(of: id), !indices.contains(index) { indices.append(index) }
        }
        return indices
    }
}

extension TranscriptTableController {
    /// Forgets what rows gone from the conversation left: their layouts, memos and views of their
    /// own.
    func prune(keeping kept: Set<String>, previous: Set<String>) {
        for id in previous.subtracting(kept) {
            staleIDs.remove(id)
            infos[id] = nil
            cache.remove(id)
            memos[id] = nil
            lastRendered[id] = nil
        }
        let entries = Set(
            rows.flatMap { row -> [String] in
                switch row {
                case .tools(_, let entries): entries.map { "detail:\($0.id)" }
                case .queued: [row.id]
                case .card(let entry): [CardCommand.slot(entry.id)]
                default: []
                }
            })
        for key in hosted.keys where !entries.contains(key) {
            hosted[key] = nil
            hostedHeights[key] = nil
            hostedCards[key] = nil
        }
    }
}
