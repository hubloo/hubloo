import DesignSystem
import Foundation
import Observation
import os

/// ChatSignposts measures the work of the chat in Instruments: building the rows, rendering the
/// Markdown, parsing the diffs.
enum ChatSignposts {
    static let signposter = OSSignposter(subsystem: "com.hubloo.app", category: "chat")
}

/// RenderCache holds the Markdown and the diffs of a conversation once rendered, so a redraw or a
/// scroll never renders them again. A small text renders on the spot; a large one renders away from
/// the main thread, and the view shows its plain text until it is ready. Each message or file has
/// its own slot, so a render that finishes redraws the row that waits for it alone.
@MainActor
public final class RenderCache {
    /// The size, in bytes, above which a text renders away from the main thread.
    static let inlineLimit = 2_000

    private var slots: [String: RenderSlot] = [:]
    private var messages: [String: (source: String, rendered: RenderedMarkdown)] = [:]
    /// The rendered chunks of each message, by message id then by the text of the chunk: a message
    /// drops its own chunks only, even those another message holds too.
    private var chunks: [String: [String: RenderedMarkdown]] = [:]
    private var waiting: [String: Set<String>] = [:]
    private var diffs: [String: (source: String, file: FileDiff)] = [:]
    private var inFlight: Set<String> = []

    public init() {}

    /// The number of rendered chunks kept, for the tests of the eviction.
    var chunkCount: Int { chunks.values.reduce(0) { $0 + $1.count } }

    /// The rendered Markdown of a text, or nil while a large part of it renders.
    ///
    /// The text is cut into its paragraphs and fenced blocks, each rendered once and kept by its
    /// content. While the agent writes, the last chunk keeps growing: it is drawn plainly, its code
    /// uncolored and a long one without its Markdown, and never kept; it renders fully once the text
    /// is complete. The chunks a message no longer holds are dropped.
    public func markdown(_ text: String, id: String, isStreaming: Bool = false) -> RenderedMarkdown? {
        _ = slot(id).version
        if !isStreaming, let cached = messages[id], cached.source == text { return cached.rendered }
        let split = MarkdownChunks.split(text)
        let growing = isStreaming ? split.last : nil
        let complete = growing == nil ? split : Array(split.dropLast())
        evict(keeping: Set(complete), of: id)
        var blocks: [MarkdownBlock] = []
        for chunk in complete {
            guard let rendered = rendered(chunk, for: id) else { return nil }
            blocks += rendered.blocks
        }
        if let growing {
            blocks += Self.plain(growing).blocks
        }
        let rendered = RenderedMarkdown(blocks: blocks)
        if !isStreaming { messages[id] = (text, rendered) }
        return rendered
    }

    /// The parsed diff of a file the agent changed. A long diff is parsed away from the main
    /// thread, and the card shows its header alone until it is ready.
    public func diff(_ unified: String, path: String, isNew: Bool, id: String) -> FileDiff {
        _ = slot(id).version
        if let cached = diffs[id], cached.source == unified { return cached.file }
        let tag = isNew ? "nouveau" : nil
        if unified.utf8.count <= Self.inlineLimit * 4 {
            let file = Self.parse(unified, path: path, tag: tag)
            diffs[id] = (unified, file)
            return file
        }
        schedule(key: "diff:" + id, for: id) {
            Self.parse(unified, path: path, tag: tag)
        } store: { cache, file in
            cache.diffs[id] = (unified, file)
        }
        return diffs[id]?.file ?? FileDiff(path: path, lines: [], tag: tag)
    }

    /// A complete chunk, rendered on the spot when small, away from the main thread when large.
    private func rendered(_ chunk: String, for id: String) -> RenderedMarkdown? {
        if let rendered = chunks[id]?[chunk] { return rendered }
        if chunk.utf8.count <= Self.inlineLimit {
            let rendered = Self.render(chunk)
            chunks[id, default: [:]][chunk] = rendered
            return rendered
        }
        schedule(key: "md:\(id)\u{0}\(chunk)", for: id) {
            Self.render(chunk)
        } store: { cache, rendered in
            cache.chunks[id, default: [:]][chunk] = rendered
        }
        return nil
    }

    /// Drops the chunks the message held before and holds no more: the versions of a paragraph
    /// that grew, a text that changed.
    private func evict(keeping kept: Set<String>, of id: String) {
        chunks[id] = chunks[id]?.filter { kept.contains($0.key) }
    }

    private func slot(_ id: String) -> RenderSlot {
        if let slot = slots[id] { return slot }
        let slot = RenderSlot()
        slots[id] = slot
        return slot
    }

    /// The chunk being written, drawn without the work that waits for it to be complete.
    private static func plain(_ chunk: String) -> RenderedMarkdown {
        if chunk.utf8.count > inlineLimit, !chunk.hasPrefix("```") {
            return RenderedMarkdown(blocks: [.text(AttributedString(chunk))])
        }
        return RenderedMarkdown.render(chunk, isComplete: false)
    }

    private nonisolated static func render(_ text: String) -> RenderedMarkdown {
        let state = ChatSignposts.signposter.beginInterval("RenderMarkdown", "\(text.utf8.count) bytes")
        defer { ChatSignposts.signposter.endInterval("RenderMarkdown", state) }
        return RenderedMarkdown.render(text)
    }

    private nonisolated static func parse(_ unified: String, path: String, tag: String?) -> FileDiff {
        let state = ChatSignposts.signposter.beginInterval("ParseDiff", "\(unified.utf8.count) bytes")
        defer { ChatSignposts.signposter.endInterval("ParseDiff", state) }
        return FileDiff(path: path, unified: unified, tag: tag)
    }

    /// Runs work away from the main thread once per key, then stores its result and redraws the
    /// rows waiting for it.
    private func schedule<Value: Sendable>(
        key: String, for id: String, work: @escaping @Sendable () -> Value,
        store: @escaping @MainActor (RenderCache, Value) -> Void
    ) {
        waiting[key, default: []].insert(id)
        guard inFlight.insert(key).inserted else { return }
        Task.detached(priority: .userInitiated) { [weak self] in
            let value = work()
            await MainActor.run {
                guard let self else { return }
                store(self, value)
                self.inFlight.remove(key)
                for waiter in self.waiting.removeValue(forKey: key) ?? [] {
                    self.slot(waiter).version += 1
                }
            }
        }
    }
}

/// RenderSlot is what the row of one message or file observes: it changes when a render the row
/// waits for finishes.
@MainActor @Observable
final class RenderSlot {
    var version = 0
}

/// MarkdownChunks cuts Markdown into its paragraphs and fenced blocks: the blank lines outside a
/// fence end a chunk, and a fence stays whole, its blank lines included.
enum MarkdownChunks {
    static func split(_ text: String) -> [String] {
        var chunks: [String] = []
        var current: [Substring] = []
        var inFence = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.drop(while: { $0 == " " }).hasPrefix("```") {
                inFence.toggle()
            } else if !inFence, line.allSatisfy(\.isWhitespace) {
                if !current.isEmpty { chunks.append(current.joined(separator: "\n")) }
                current = []
                continue
            }
            current.append(line)
        }
        if !current.isEmpty { chunks.append(current.joined(separator: "\n")) }
        return chunks
    }
}
