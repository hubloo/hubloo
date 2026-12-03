import AppKit
import Composer
import DesignSystem
import XCTest

@testable import Chat
@testable import Kit

/// What must hold of the conversation of the harness once it rests: every row in the document in
/// the order of the model, each at the height of its layout, one under the other, each canvas
/// drawing the layout of its own row within its frame, and every message of the user once.
extension ChatHarness {
    /// The ways the conversation breaks what must hold, none when it holds; checked once the
    /// background rests, as the reader sees it.
    func invariantProblems() -> [String] {
        var problems: [String] = []
        if model.loadFailed { problems.append("the conversation failed to load") }
        guard let document, let controller, let scrollView else { return problems + ["no conversation shown"] }
        let rows = controller.rows
        let ids = rows.map(\.id)
        if ids != document.ids {
            problems.append("the document holds \(document.ids.count) rows, the conversation \(ids.count)")
        }
        let modelRows = model.rows
        if Array(rows) != Array(modelRows.suffix(rows.count)) {
            problems.append("the rows shown are not the last rows of the model")
        }
        if controller.hidden.isEmpty, rows.count != modelRows.count {
            problems.append("\(modelRows.count - rows.count) rows of the model are not shown")
        }
        problems += placementProblems(of: document, controller: controller)
        problems += canvasProblems(of: document, controller: controller)
        problems += drawingProblems(of: document)
        problems += messageProblems()
        // A conversation shorter than its view starts at the top of it.
        let clip = scrollView.contentView.bounds
        if document.totalHeight + scrollView.contentInsets.top + scrollView.contentInsets.bottom < clip.height,
            abs(clip.minY + scrollView.contentInsets.top) > 0.5
        {
            problems.append("a short conversation stands \(clip.minY + scrollView.contentInsets.top) below the top")
        }
        return problems
    }

    /// The rows placed one under the other from the top, each at the height of its layout and the
    /// gap under it, the document as tall as all of them.
    private func placementProblems(of document: TranscriptDocument, controller: TranscriptTableController)
        -> [String]
    {
        var problems: [String] = []
        if document.offsets.first != 0 { problems.append("the first row does not start at the top") }
        if abs(document.frame.height - document.totalHeight) > 0.5 {
            problems.append("the document is \(document.frame.height) tall for rows of \(document.totalHeight)")
        }
        for index in 0..<document.count {
            let id = document.ids[index]
            let height = document.heights[index]
            if abs(document.offsets[index + 1] - document.offsets[index] - height) > 0.001 || height <= 0 {
                problems.append("row \(index) overlaps the row under it")
            }
            guard let info = controller.infos[id] else {
                problems.append("row \(index) (\(id)) is not laid out")
                continue
            }
            if controller.rows.indices.contains(index), info.row != controller.rows[index] {
                problems.append("row \(index) (\(id)) was laid out from another content")
            }
            if controller.isStale(info) { problems.append("row \(index) (\(id)) is laid out at another size") }
            if abs(info.height + controller.rowGap - height) > 0.5 {
                problems.append("row \(index) (\(id)) stands \(height) tall for a layout of \(info.height)")
            }
            if let layout = controller.layout(of: id), abs(layout.height - info.height) > 0.5 {
                problems.append("row \(index) (\(id)) keeps a layout of \(layout.height) for \(info.height)")
            }
        }
        return problems
    }

    /// Each canvas in use on its row, drawing the layout of that row within its frame, and no
    /// canvas showing for no row.
    private func canvasProblems(of document: TranscriptDocument, controller: TranscriptTableController) -> [String] {
        var problems: [String] = []
        for index in 0..<document.count {
            guard let canvas = document.canvas(at: index), let info = controller.infos[document.ids[index]] else {
                continue
            }
            if canvas.frame != document.frame(of: index) { problems.append("the canvas of row \(index) is misplaced") }
            if canvas.isHidden { problems.append("the canvas of row \(index) is hidden") }
            if canvas.layoutVersion != info.version {
                problems.append("the canvas of row \(index) draws another layout than its row's")
            }
            let bottom = canvas.contentOrigin.y + canvas.rowLayout.height
            if bottom > canvas.frame.height + 0.5 { problems.append("row \(index) draws below its frame") }
            for item in canvas.rowLayout.items where item.frame.maxY > canvas.rowLayout.height + 1 {
                problems.append("row \(index) draws \(item.frame.maxY - canvas.rowLayout.height) past its layout")
                break
            }
            problems += hostedViewProblems(of: canvas, row: index, controller: controller)
        }
        let inUse = Set(document.canvasesInUse.values.map(ObjectIdentifier.init))
        for case let canvas as RowCanvas in document.subviews where !canvas.isHidden {
            if !inUse.contains(ObjectIdentifier(canvas)) { problems.append("a canvas shows for no row") }
        }
        return problems
    }

    /// The views of their own of a row within its frame, each as high as SwiftUI lays it out,
    /// whatever it opened.
    private func hostedViewProblems(of canvas: RowCanvas, row index: Int, controller: TranscriptTableController)
        -> [String]
    {
        canvas.hostedViews.flatMap { view -> [String] in
            var problems: [String] = []
            if !canvas.bounds.insetBy(dx: -0.5, dy: -0.5).contains(view.frame) {
                problems.append("a view of row \(index) stands out of its frame")
            }
            if let hosting = controller.hosted.values.first(where: { $0.view === view }) {
                let fitting = hosting.sizeThatFits(
                    in: CGSize(width: view.frame.width, height: .greatestFiniteMagnitude))
                if abs(ceil(fitting.height) - view.frame.height) > 1 {
                    problems.append("a view of row \(index) is \(view.frame.height) tall for \(ceil(fitting.height))")
                }
            }
            return problems
        }
    }

    /// Every message of the user the agent took shows once, in order, as do the messages pending
    /// and those waiting in the queue.
    private func messageProblems() -> [String] {
        var problems: [String] = []
        let items = store.items(for: sessionID, scope: .main) ?? []
        let taken = items.filter { $0.content.isUserMessage && !QueuedMessage.isWaiting($0) }.map(\.id)
        let waiting = items.filter(QueuedMessage.isWaiting).map(\.id)
        var shown: [String] = []
        var pendingShown: [String] = []
        var queuedShown: [String] = []
        for row in model.rows {
            switch row {
            case .user(let user):
                if let itemID = user.itemID { shown.append(itemID) } else { pendingShown.append(user.id) }
            case .queued(let message): queuedShown.append(message.id)
            default: break
            }
        }
        if shown != taken { problems.append("the messages sent show as \(shown.suffix(3)), not \(taken.suffix(3))") }
        let pending = store.pendingMessages(for: sessionID).map(\.clientMessageID)
        if pendingShown != pending {
            problems.append("\(pending.count) messages pending show as \(pendingShown.count)")
        }
        if queuedShown.count != waiting.count {
            problems.append("\(waiting.count) messages waiting show as \(queuedShown.count)")
        }
        return problems
    }

    /// Runs the main actor until the conversation rests, then fails with what it breaks.
    func assertInvariants(_ step: String, file: StaticString = #filePath, line: UInt = #line) {
        settleUntilInStep()
        let problems = invariantProblems()
        XCTAssertTrue(problems.isEmpty, "\(step): \(problems.joined(separator: "; "))", file: file, line: line)
    }

    /// Runs the main actor until the conversation rests in step with its model: the pages asked
    /// came and were taken, the Markdown rendering away from the main thread landed, and the
    /// background laid out every row it was given. The hang guard alone is a time.
    func settleUntilInStep(hangGuard: Duration = .seconds(30)) {
        let deadline = ContinuousClock.now + hangGuard
        repeat {
            settle(frames: 3)
            settleUntilBackgroundRests()
            guard let controller else { return }
            let held = controller.hidden.map(\.id) + controller.rows.map(\.id)
            let loading =
                store.items(for: sessionID, scope: model.scope) == nil
                || store.loadingLatest.keys.contains { $0.sessionID == sessionID }
                || store.loadingOlder.contains { $0.sessionID == sessionID }
                || model.renderCache.isRendering
            if held == model.rows.map(\.id), !loading { return }
        } while ContinuousClock.now < deadline
    }
}
