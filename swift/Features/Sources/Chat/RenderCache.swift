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
    /// The most messages being written whose memo is kept: one is written at a time, and the
    /// memo of one that stopped without completing is dropped with the others.
    static let memoLimit = 4

    private var slots: [String: RenderSlot] = [:]
    private var messages: [String: (source: String, rendered: RenderedMarkdown)] = [:]
    /// The rendered chunks of each message, by message id then by the text of the chunk: a message
    /// drops its own chunks only, even those another message holds too.
    private var chunks: [String: [String: RenderedMarkdown]] = [:]
    /// What the last render of the chunk being written of each message parsed, which the next
    /// render of the chunk, a few words longer, reuses.
    private var memos: [String: MarkdownMemo] = [:]
    /// The complete chunks of each message being written, rendered, up to its chunk still growing.
    private var writing: [String: Written] = [:]
    private var waiting: [String: Set<String>] = [:]
    private var diffs: [String: (source: String, file: FileDiff)] = [:]
    private var inFlight: Set<String> = []
    /// What follows a render that finished away from the main thread, with the id of each text or
    /// file that waited for it: the conversation lays out its row again.
    var didRender: ((String) -> Void)?

    public init() {}

    /// The number of rendered chunks kept, for the tests of the eviction.
    var chunkCount: Int { chunks.values.reduce(0) { $0 + $1.count } }

    /// Whether a render runs away from the main thread, for the tests that wait for it to land.
    var isRendering: Bool { !inFlight.isEmpty }

    /// renderedMessages is the Markdown of the complete texts rendered whole, as the cache holds it
    /// now, for the rows laid out away from the main thread.
    var renderedMessages: RenderedMessages {
        RenderedMessages(messages: messages)
    }

    /// The rendered Markdown of a text, or nil while a large part of it renders.
    ///
    /// The text is cut into its paragraphs and fenced blocks, each rendered once and kept by its
    /// content. While the agent writes, the last chunk keeps growing: it is rendered as it will most
    /// likely end, on the spot, reusing what its previous render parsed so only its last line is
    /// parsed again, and never kept; it is kept once the text is complete. A text that carries on
    /// the one last rendered is cut from where its last chunk starts, or not cut at all when it adds
    /// no line, so a token costs the chunk it lands in, whatever the length of the message. The
    /// chunks a message no longer holds are dropped.
    public func markdown(_ text: String, id: String, isStreaming: Bool = false) -> RenderedMarkdown? {
        _ = slot(id).version
        if !isStreaming, let cached = messages[id], cached.source == text { return cached.rendered }
        if isStreaming, let written = writing[id] {
            switch written.next(text) {
            case .grown(let growing):
                keep(Written(text: text, growingStart: written.growingStart, rendered: written.rendered), for: id)
                return RenderedMarkdown(joining: [written.rendered, renderGrowing(String(growing), id: id)])
            case .tail(let tail):
                return render(written, tail: tail, of: text, id: id)
            case nil:
                break
            }
        }
        writing[id] = nil
        let split = MarkdownChunks.split(Substring(text))
        let growing = isStreaming ? split.last : nil
        let complete = (growing == nil ? split : split.dropLast()).map(String.init)
        evict(keeping: Set(complete), of: id)
        var parts: [RenderedMarkdown] = []
        for chunk in complete {
            guard let rendered = rendered(chunk, for: id) else { return nil }
            parts.append(rendered)
        }
        if let growing {
            let head = RenderedMarkdown(joining: parts)
            keep(Written(text: text, growing: growing, rendered: head), for: id)
            return RenderedMarkdown(joining: [head, renderGrowing(String(growing), id: id)])
        }
        let rendered = RenderedMarkdown(joining: parts)
        messages[id] = (text, rendered)
        memos[id] = nil
        return rendered
    }

    /// The render of a text being written that carries on the one last rendered: the chunks of its
    /// tail are cut, those it completed rendered and kept, its last one rendered as it grows.
    private func render(_ written: Written, tail: Substring, of text: String, id: String) -> RenderedMarkdown {
        let split = MarkdownChunks.split(tail)
        guard let growing = split.last else { return written.rendered }
        var head = written.rendered
        if split.count > 1 {
            var parts = [head]
            for chunk in split.dropLast() {
                // A chunk that stops growing renders on the spot, its memo at hand.
                if memos[id] == nil { memos[id] = MarkdownMemo() }
                parts.append(rendered(String(chunk), for: id) ?? RenderedMarkdown(blocks: []))
            }
            head = RenderedMarkdown(joining: parts)
        }
        keep(Written(text: text, growing: growing, rendered: head), for: id)
        return RenderedMarkdown(joining: [head, renderGrowing(String(growing), id: id)])
    }

    /// Keeps what the render of a message being written leaves for the next one, for as few
    /// messages as the memos.
    private func keep(_ written: Written, for id: String) {
        if writing[id] == nil, writing.count >= Self.memoLimit { writing.removeAll() }
        writing[id] = written
    }

    /// The chunk being written, rendered with the memo of its previous render.
    private func renderGrowing(_ chunk: String, id: String) -> RenderedMarkdown {
        if memos[id] == nil, memos.count >= Self.memoLimit { memos.removeAll() }
        var memo = memos[id] ?? MarkdownMemo()
        let rendered = Self.render(chunk, memo: &memo)
        memos[id] = memo
        return rendered
    }

    /// The parsed diff of a file the agent changed. A long diff is parsed away from the main
    /// thread, and the card shows its header alone until it is ready.
    public func diff(_ unified: String, path: String, isNew: Bool, id: String) -> FileDiff {
        _ = slot(id).version
        if let cached = diffs[id], cached.source == unified { return cached.file }
        let tag = isNew ? String(localized: "new", bundle: #bundle) : nil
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

    /// A complete chunk, rendered on the spot when small or when it just stopped growing, away from
    /// the main thread when large.
    private func rendered(_ chunk: String, for id: String) -> RenderedMarkdown? {
        if let rendered = chunks[id]?[chunk] { return rendered }
        if chunk.utf8.count <= Self.inlineLimit || memos[id] != nil {
            var memo = memos[id] ?? MarkdownMemo()
            let rendered = Self.render(chunk, isComplete: true, memo: &memo)
            chunks[id, default: [:]][chunk] = rendered
            return rendered
        }
        schedule(key: "md:\(id)\u{0}\(chunk)", for: id) {
            var memo = MarkdownMemo()
            return Self.render(chunk, isComplete: true, memo: &memo)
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

    private nonisolated static func render(
        _ text: String, isComplete: Bool = false, memo: inout MarkdownMemo
    ) -> RenderedMarkdown {
        let state = ChatSignposts.signposter.beginInterval("RenderMarkdown", "\(text.utf8.count) bytes")
        defer { ChatSignposts.signposter.endInterval("RenderMarkdown", state) }
        return RenderedMarkdown.render(text, isComplete: isComplete, memo: &memo)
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
                    self.didRender?(waiter)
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

/// RenderedMessages is the Markdown of the complete texts a render cache held at a moment, which any
/// thread reads.
struct RenderedMessages: Sendable {
    let messages: [String: (source: String, rendered: RenderedMarkdown)]

    /// The Markdown of text by its id, nil unless the cache held it rendered from that very text.
    func markdown(_ text: String, id: String) -> RenderedMarkdown? {
        guard let kept = messages[id], kept.source == text else { return nil }
        return kept.rendered
    }
}

/// Written is what the render of a message being written keeps for the next one: its text, where
/// its chunk still growing starts, and the complete chunks before it, rendered, which no token can
/// change.
struct Written {
    /// What a text carrying on the one written holds past its complete chunks.
    enum Next: Equatable {
        /// The growing chunk alone: the text adds no line, so its chunks are those written.
        case grown(Substring)
        /// The rest of the text from the growing chunk, to cut again.
        case tail(Substring)
    }

    let text: String
    /// Where the growing chunk starts, in bytes.
    let growingStart: Int
    let rendered: RenderedMarkdown
    /// Whether the last line of the text may be blank, which a token may turn into the first line
    /// of another chunk.
    let endsOnBlankLine: Bool

    init(text: String, growingStart: Int, rendered: RenderedMarkdown) {
        self.text = text
        self.growingStart = growingStart
        self.rendered = rendered
        // A line of ASCII spaces is blank; one holding any other byte is read as maybe blank, which
        // only costs a cut.
        let lastLine = text.utf8.reversed().prefix { $0 != UInt8(ascii: "\n") }
        endsOnBlankLine = !lastLine.contains { $0 < 0x80 && !Self.spaces.contains($0) }
    }

    init(text: String, growing: Substring, rendered: RenderedMarkdown) {
        self.init(
            text: text, growingStart: text.utf8.distance(from: text.startIndex, to: growing.startIndex),
            rendered: rendered)
    }

    private static let spaces: Set<UInt8> = [0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x20]

    /// What the given text holds past the complete chunks, nil when it does not carry on them.
    func next(_ text: String) -> Next? {
        guard Self.starts(text, with: self.text, count: growingStart) else { return nil }
        let start = text.utf8.index(text.startIndex, offsetBy: growingStart)
        let count = self.text.utf8.count
        if !endsOnBlankLine, Self.starts(text, with: self.text, count: count),
            !text.utf8[text.utf8.index(text.startIndex, offsetBy: count)...].contains(UInt8(ascii: "\n"))
        {
            return .grown(text[start...])
        }
        return .tail(text[start...])
    }

    /// Whether the first count bytes of text are those of prefix.
    private static func starts(_ text: String, with prefix: String, count: Int) -> Bool {
        var text = text
        var prefix = prefix
        return text.withUTF8 { text in
            prefix.withUTF8 { prefix in
                guard count <= text.count, count <= prefix.count else { return false }
                guard count > 0, let left = text.baseAddress, let right = prefix.baseAddress else { return true }
                return memcmp(left, right, count) == 0
            }
        }
    }
}

/// MarkdownChunks cuts Markdown into its blocks at the blank lines outside fences, so each chunk
/// renders alone: a fence stays whole, its blank lines included, and a blank line followed by an
/// indented one does not cut, since the indented line carries on the item of a list above it. Each
/// chunk is the part of the text it spans.
enum MarkdownChunks {
    static func split(_ text: Substring) -> [Substring] {
        var chunks: [Substring] = []
        var current: [Substring] = []
        var blanks: [Substring] = []
        var fence: (character: Character, count: Int)?
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.drop { $0 == " " }
            if let open = fence {
                current.append(line)
                let run = trimmed.prefix { $0 == open.character }.count
                if run >= open.count, trimmed.dropFirst(run).allSatisfy(\.isWhitespace) { fence = nil }
                continue
            }
            if line.allSatisfy(\.isWhitespace) {
                if !current.isEmpty { blanks.append(line) }
                continue
            }
            if !blanks.isEmpty {
                if line.first == " " || line.first == "\t" {
                    current += blanks
                } else {
                    chunks.append(span(current, of: text))
                    current = []
                }
                blanks = []
            }
            if let first = trimmed.first, first == "`" || first == "~" {
                let run = trimmed.prefix { $0 == first }.count
                if run >= 3 { fence = (first, run) }
            }
            current.append(line)
        }
        if !current.isEmpty { chunks.append(span(current, of: text)) }
        return chunks
    }

    /// The text from the first of the lines to the end of the last.
    private static func span(_ lines: [Substring], of text: Substring) -> Substring {
        text[lines[0].startIndex..<lines[lines.count - 1].endIndex]
    }
}
