import AppKit
import DesignSystem
import FeatureTesting
import Kit
import XCTest

@testable import Chat

extension ChatHarness {
    /// Plays script into the streaming item, one frame of a 120 Hz display at a time; returns the
    /// work of every frame, or nil when the text stopped reaching the store.
    func stream(_ script: LiveTextScript) -> [Duration]? {
        var durations: [Duration] = []
        var next = 0
        var now = Duration.zero
        var expected = 0
        while next < script.deltas.count {
            now += Self.frameBudget
            var arrived = true
            durations.append(
                Self.work {
                    while next < script.deltas.count, script.deltas[next].time <= now {
                        let delta = script.deltas[next]
                        stream.connection.pushText(
                            delta.text, offset: delta.offset, item: Self.streamingItemID,
                            session: sessionID)
                        next += 1
                        expected = delta.offset + delta.text.utf8.count
                    }
                    runMainLoop { liveTextLength >= expected }
                    arrived = liveTextLength >= expected
                    drawFrame()
                })
            if !arrived { return nil }
        }
        return durations
    }

    /// Opens then closes the detail of each tool line shown of the last rows of tools, count times in
    /// all, as the reader clicks them; returns the work of the frame of each click and of the
    /// frames after it, the list holding the row under the pointer.
    func toggleDetails(_ count: Int, framesAfter: Int = 3) -> [Duration] {
        let block =
            model.rows.reversed().lazy.compactMap { row -> (id: String, entries: [ToolEntry])? in
                if case .tools(let id, let entries) = row { (id, entries) } else { nil }
            }.first
        let unfolded = block.flatMap { controller?.unfoldedTools[$0.id] } ?? false
        let entries = Array(ToolPresentation.shown(block?.entries ?? [], unfolded: unfolded))
        guard !entries.isEmpty else { return [] }
        var durations: [Duration] = []
        for index in 0..<count {
            let entry = entries[index / 2 % entries.count]
            durations.append(
                Self.work {
                    model.toggleDetail(entry.id)
                    RunLoop.main.run(mode: .default, before: .now)
                    drawFrame()
                })
            for _ in 0..<framesAfter {
                durations.append(
                    Self.work {
                        RunLoop.main.run(mode: .default, before: .now)
                        drawFrame()
                    })
            }
        }
        return durations
    }

    /// Sets the zoom of the app, as ⌘+ and ⌘- do, and draws the frame that takes it, then
    /// framesAfter frames as the background lays out the rows again; returns the work of each frame,
    /// the zoom's first.
    func zoom(to zoom: Zoom, framesAfter: Int = 0) -> [Duration] {
        var durations = [
            Self.work {
                Zoom.apply(zoom)
                RunLoop.main.run(mode: .default, before: .now)
                drawFrame()
            }
        ]
        for _ in 0..<framesAfter {
            let deadline = Date(timeIntervalSinceNow: Self.frameBudget / .seconds(1))
            durations.append(
                Self.work {
                    RunLoop.main.run(mode: .default, before: .now)
                    drawFrame()
                    while Date() < deadline {
                        RunLoop.main.run(mode: .default, before: deadline)
                    }
                })
        }
        return durations
    }

    /// Turns the setting that shows the work of the agent in settings, as the settings and the View
    /// menu do, and draws the frame that takes it, then framesAfter frames as the background lays
    /// out the rows that came; returns the work of each frame, the setting's first.
    func showToolsAndEdits(_ shows: Bool, in settings: SettingsModel, framesAfter: Int = 0) -> [Duration] {
        var durations = [
            Self.work {
                try? settings.update { $0.appearance.showToolsAndEdits = shows }
                RunLoop.main.run(mode: .default, before: .now)
                drawFrame()
            }
        ]
        for _ in 0..<framesAfter {
            let deadline = Date(timeIntervalSinceNow: Self.frameBudget / .seconds(1))
            durations.append(
                Self.work {
                    RunLoop.main.run(mode: .default, before: .now)
                    drawFrame()
                    while Date() < deadline {
                        RunLoop.main.run(mode: .default, before: deadline)
                    }
                })
        }
        return durations
    }

    /// Resizes the window by step points a frame, narrower then wider, between its width and
    /// that width less span, for count frames, as the reader drags its edge; returns the work of
    /// each frame. afterEach runs once each frame is drawn, out of its work.
    func resize(
        step: CGFloat = 8, span: CGFloat = 320, frames count: Int, afterEach: () -> Void = {}
    ) -> [Duration] {
        guard let window else { return [] }
        let start = window.frame.width
        var width = start
        var direction: CGFloat = -1
        return (0..<count).map { _ in
            let next = width + direction * step
            if next < start - span || next > start { direction.negate() }
            width += direction * step
            let work = Self.work {
                window.setContentSize(CGSize(width: width, height: window.frame.height))
                RunLoop.main.run(mode: .default, before: .now)
                drawFrame()
            }
            afterEach()
            return work
        }
    }
}
