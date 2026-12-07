import Foundation

#if os(macOS)
    import AppKit
#endif

/// CodeTourCardContent is what a code tour card shows: steps through code, each a few lines of a
/// file of the worksite and what they do, the step the reader is on, and whether the list of the
/// steps stands in its place.
public struct CodeTourCardContent: Sendable, Hashable {
    /// Step is one step of a code tour.
    public struct Step: Sendable, Hashable {
        /// What the step shows, in a few words: its line in the list of the steps.
        public var title: String
        /// The path of the file, relative to the worksite: its extension names the language the
        /// code is colored in.
        public var path: String
        /// The first and the last line the step points at, counted from 1.
        public var startLine: Int
        public var endLine: Int
        /// What those lines do, in plain text.
        public var note: String
        /// The lines the step shows, those it points at and a few around them, as the file held
        /// them when the card was shown.
        public var lines: [String]
        /// The number of the first of lines.
        public var firstLine: Int
        /// Whether a click on its path opens its file, which only a file of the worksite on this
        /// Mac does: the path is then drawn as a link.
        public var opensFile: Bool

        public init(
            title: String, path: String, startLine: Int, endLine: Int, note: String, lines: [String], firstLine: Int,
            opensFile: Bool = false
        ) {
            self.title = title
            self.path = path
            self.startLine = startLine
            self.endLine = endLine
            self.note = note
            self.lines = lines
            self.firstLine = firstLine
            self.opensFile = opensFile
        }
    }

    /// The steps, in the order the tour takes them.
    public var steps: [Step]
    /// The index of the step the reader is on, kept within the steps.
    public var current: Int
    /// Whether the list of the steps shows in place of the current step.
    public var showsSteps: Bool
    /// Whether the current step shows all its lines, past the first a step shows folded.
    public var showsAllLines: Bool

    public init(steps: [Step], current: Int = 0, showsSteps: Bool = false, showsAllLines: Bool = false) {
        self.steps = steps
        self.current = steps.isEmpty ? 0 : min(max(current, 0), steps.count - 1)
        self.showsSteps = showsSteps
        self.showsAllLines = showsAllLines
    }

    /// Whether there is a step before the current one.
    public var hasPrevious: Bool { current > 0 }

    /// Whether there is a step after the current one.
    public var hasNext: Bool { current < steps.count - 1 }
}

/// CodeTourCommand names the commands of a code tour card, which its header, its list of steps and
/// its body run and the chat hands to the element: they start with the prefix of the commands of
/// the cards.
public enum CodeTourCommand {
    /// Goes to the next step; nothing on the last.
    public static let next = "card/code-tour/next"
    /// Goes to the step before; nothing on the first.
    public static let previous = "card/code-tour/previous"
    /// Shows the list of the steps in place of the step, or the step again.
    public static let toggleSteps = "card/code-tour/steps"
    /// Shows all the lines of a long step, or folds them again.
    public static let fold = "card/code-tour/fold"

    private static let stepPrefix = "card/code-tour/step/"
    private static let openPrefix = "card/code-tour/open/"

    /// Goes to the step at index, closing the list of the steps.
    public static func step(_ index: Int) -> String { "\(stepPrefix)\(index)" }

    /// The index the command of a step names; nil for another command.
    public static func stepIndex(of command: String) -> Int? {
        index(in: command, after: stepPrefix)
    }

    /// Opens the file of the step at index.
    public static func open(_ index: Int) -> String { "\(openPrefix)\(index)" }

    /// The index of the step whose file the command opens; nil for another command.
    public static func openIndex(of command: String) -> Int? {
        index(in: command, after: openPrefix)
    }

    private static func index(in command: String, after prefix: String) -> Int? {
        guard command.hasPrefix(prefix) else { return nil }
        return Int(command.dropFirst(prefix.count))
    }
}

extension CodeTourCardContent.Step {
    /// Whether the line numbered number is one the step points at.
    func points(at number: Int) -> Bool {
        number >= startLine && number <= endLine
    }

    /// The language the code is colored in, named after the extension of its file, or its name
    /// when it has none, as a Makefile; the highlighter leaves a language it does not know plain.
    var language: String? {
        let name = (path as NSString).lastPathComponent
        let ext = (name as NSString).pathExtension
        let language = ext.isEmpty ? name : ext
        return language.isEmpty ? nil : language.lowercased()
    }

    /// The name of its file, without its folders.
    var fileName: String {
        (path as NSString).lastPathComponent
    }

    /// Where it points, as its line under the title writes it: "lines 118–125", or "line 12".
    func place(locale: Locale) -> String {
        let resource =
            startLine == endLine
            ? LocalizedStringResource("line \(startLine)", table: "CardCodeTour", bundle: #bundle)
            : LocalizedStringResource("lines \(startLine)–\(endLine)", table: "CardCodeTour", bundle: #bundle)
        return resource.string(in: locale)
    }

    /// Where it points, as VoiceOver says it: "lines 118 to 125", or "line 12".
    func spokenPlace(locale: Locale) -> String {
        let resource =
            startLine == endLine
            ? LocalizedStringResource("line \(startLine)", table: "CardCodeTour", bundle: #bundle)
            : LocalizedStringResource("lines \(startLine) to \(endLine)", table: "CardCodeTour", bundle: #bundle)
        return resource.string(in: locale)
    }
}

#if os(macOS)
    extension ConversationLayouts {
        /// The body of a code tour card: the step the reader is on, or the list of the steps while
        /// the reader shows it. A step is its title, the path of its file and the lines it points
        /// at in grey, its code in the faint well with the numbers of its lines, then its note. The
        /// path is a link that opens the file when the step says it can. The lines it points at
        /// are colored by the language of the file, a bar beside their numbers, the lines around
        /// them grey; a long step shows its first lines, folded as a long block of code, until the
        /// reader shows them all. The list is a line per step, its number, its title and the name
        /// of its file, the current step in bold; a click on a line goes to its step.
        public static func codeTourBody(_ content: CodeTourCardContent, width: CGFloat, locale: Locale) -> RowLayout {
            guard content.steps.indices.contains(content.current) else { return .empty(width: width) }
            if content.showsSteps { return CodeTourListLayout(content, width: width, locale: locale).layout() }
            return CodeTourStepLayout(
                content.steps[content.current], index: content.current, showsAllLines: content.showsAllLines,
                width: width, locale: locale
            ).layout()
        }

        /// The grey tag after the title of a code tour card: "Step 2 of 5"; nil for a tour of one
        /// step, which has nowhere to go.
        public static func codeTourTag(_ content: CodeTourCardContent, locale: Locale) -> String? {
            guard content.steps.count > 1 else { return nil }
            let index = content.current + 1
            let count = content.steps.count
            return LocalizedStringResource("Step \(index) of \(count)", table: "CardCodeTour", bundle: #bundle)
                .string(in: locale)
        }

        /// The buttons of the header of a code tour card: the list of the steps, the step before
        /// and the next one; none for a tour of one step. The arrows stop at the ends of the tour:
        /// the step before does nothing on the first step, the next one nothing on the last.
        public static func codeTourButtons(_ content: CodeTourCardContent, locale: Locale) -> [CardHeaderButton] {
            guard content.steps.count > 1 else { return [] }
            let list =
                content.showsSteps
                ? LocalizedStringResource("Hide the steps", table: "CardCodeTour", bundle: #bundle)
                : LocalizedStringResource("Show the steps", table: "CardCodeTour", bundle: #bundle)
            let previous = LocalizedStringResource("Previous step", table: "CardCodeTour", bundle: #bundle)
            let next = LocalizedStringResource("Next step", table: "CardCodeTour", bundle: #bundle)
            return [
                CardHeaderButton(
                    symbol: .plan, command: CodeTourCommand.toggleSteps, label: list.string(in: locale)),
                CardHeaderButton(
                    symbol: .chevronLeft, command: CodeTourCommand.previous, label: previous.string(in: locale)),
                CardHeaderButton(
                    symbol: .chevronRight, command: CodeTourCommand.next, label: next.string(in: locale)),
            ]
        }
    }

    /// CodeTourStepLayout lays out one step of a code tour: its title, where it points, its code
    /// and its note, one under the other.
    private struct CodeTourStepLayout {
        let step: CodeTourCardContent.Step
        let index: Int
        let showsAllLines: Bool
        let width: CGFloat
        let locale: Locale
        /// The lines it draws: all of them, or the first of a long step folded.
        let lines: [String]

        /// The lines a long step shows folded, as many as a diff of a file shows.
        static let foldedLines = 20

        init(_ step: CodeTourCardContent.Step, index: Int, showsAllLines: Bool, width: CGFloat, locale: Locale) {
            self.step = step
            self.index = index
            self.showsAllLines = showsAllLines
            self.width = width
            self.locale = locale
            lines = showsAllLines ? step.lines : Array(step.lines.prefix(Self.foldedLines))
        }

        func layout() -> RowLayout {
            var result = RowLayout(width: width, height: 0)
            let title = TextBlock(NativeText.label(step.title, style: .text), width: width)
            result.items.append(.text(title, origin: .zero, clip: nil))
            var top = title.size.height + Spacing.xxxs
            let place = self.place()
            result.append(place.offset(down: top))
            top += place.height
            if !lines.isEmpty {
                top += Spacing.xs
                let well = CardBody.well(code(width: ConversationLayouts.wellBodyWidth(width)), width: width)
                result.append(well.offset(down: top))
                top += well.height
                let fold = CardBody.fold(
                    shown: Self.foldedLines, total: step.lines.count, unit: .lines, isOpen: showsAllLines,
                    command: CodeTourCommand.fold, width: width, locale: locale)
                result.append(fold.offset(down: top))
                top += fold.height
            }
            let note = step.note.trimmingCharacters(in: .whitespacesAndNewlines)
            if !note.isEmpty {
                top += Spacing.s
                let block = TextBlock(NativeText.label(note, style: .text), width: width)
                result.items.append(.text(block, origin: CGPoint(x: 0, y: top), clip: nil))
                top += block.size.height
            }
            result.height = top
            result.accessibilityLabel = spokenText(note: note)
            return result
        }

        /// The line under the title: the path of the file, then the lines the step points at, on one
        /// line. The path gives way from its start, so the name of the file and the lines stay. A
        /// path that opens its file is drawn as a link of a message, and a click on it opens the
        /// file.
        private func place() -> RowLayout {
            let path = NativeText.label(step.path, style: .mono, color: step.opensFile ? .accentText : .textSecondary)
            let suffix = NativeText.label(" · \(step.place(locale: locale))", style: .subtitle, color: .textSecondary)
            let text = NSMutableAttributedString(attributedString: path)
            text.append(suffix)
            let block = TextBlock(text, width: width, maximumLines: 1, lineBreak: .byTruncatingHead)
            var result = RowLayout(
                width: width, height: block.size.height, items: [.text(block, origin: .zero, clip: nil)])
            guard step.opensFile else { return result }
            // The path takes what the lines leave of the line, as far as it reaches.
            let pathWidth = TextBlock(path, width: width, maximumLines: 1).usedWidth
            let suffixWidth = TextBlock(suffix, width: width, maximumLines: 1).usedWidth
            let frame = CGRect(
                x: 0, y: 0, width: max(min(pathWidth, block.usedWidth - suffixWidth), 0), height: block.size.height)
            let label = LocalizedStringResource("Open \(step.fileName)", table: "CardCodeTour", bundle: #bundle)
            result.hits.append(
                RowHit(frame, action: .command(CodeTourCommand.open(index)), label: label.string(in: locale)))
            return result
        }

        /// What VoiceOver says of the step: its title and where it points, the lines it draws that
        /// it points at, then its note.
        private func spokenText(note: String) -> String {
            let pointed = lines.enumerated().filter { step.points(at: step.firstLine + $0.offset) }.map(\.element)
            let heading = AccessibilityText.sentence([step.title, step.path, step.spokenPlace(locale: locale)])
            return ([heading] + pointed + [note]).filter { !$0.isEmpty }.joined(separator: "\n")
        }

        /// The code in its well: the numbers of the lines in a column on the left, a bar beside
        /// those the step points at, and the code, a long line wrapping under itself.
        private func code(width: CGFloat) -> RowLayout {
            var result = RowLayout(width: width, height: 0)
            let numbers = lines.indices.map { step.firstLine + $0 }
            let numberBlocks = numbers.map { number in
                TextBlock(
                    NativeText.label(
                        String(number), style: .mono, color: step.points(at: number) ? .textPrimary : .textSecondary),
                    width: width, maximumLines: 1, selectable: false)
            }
            let column = numberBlocks.map(\.size.width).max() ?? 0
            let bar = Spacing.xxxs
            let codeLeft = column + Spacing.xs * 2 + bar
            let codeWidth = max(width - codeLeft, 1)
            let block = TextBlock(colored(width: codeWidth), width: codeWidth)
            let lines = lineFrames(in: block)
            for (number, frame) in zip(numberBlocks, lines) {
                result.items.append(
                    .text(number, origin: CGPoint(x: column - number.size.width, y: frame.top), clip: nil))
            }
            let pointed = zip(numbers, lines).filter { step.points(at: $0.0) }.map(\.1)
            if let first = pointed.first, let last = pointed.last {
                let frame = CGRect(x: column + Spacing.xs, y: first.top, width: bar, height: last.bottom - first.top)
                result.items.append(.fill(frame, radius: bar / 2, color: .textSecondary))
            }
            result.items.append(.text(block, origin: CGPoint(x: codeLeft, y: 0), clip: nil))
            result.height = block.size.height
            return result
        }

        /// The code, the lines the step points at in the colors of their language, those around
        /// them grey. A tab takes four columns, and a line too long for width wraps under itself
        /// past its own indentation, so its rest never reads as a line of its own.
        private func colored(width: CGFloat) -> NSAttributedString {
            let code = lines.joined(separator: "\n")
            let font = NativeFont.style(.mono)
            // Every character of the font takes the width of a digit.
            let digits = String(repeating: "0", count: 10)
            let sample = TextBlock(NativeText.label(digits, style: .mono), width: width, maximumLines: 1)
            let column = sample.usedWidth / CGFloat(digits.count)
            let text = NSMutableAttributedString(
                string: code, attributes: [.font: font, .foregroundColor: NativeColor.textPrimary.nsColor])
            // The runs count scalars, the attributed string UTF-16 units.
            var offsets: [Int] = [0]
            offsets.reserveCapacity(code.unicodeScalars.count + 1)
            for scalar in code.unicodeScalars { offsets.append(offsets[offsets.count - 1] + scalar.utf16.count) }
            for span in SyntaxHighlighter.spans(in: code, language: step.language) {
                let lower = min(span.range.lowerBound, offsets.count - 1)
                let upper = min(span.range.upperBound, offsets.count - 1)
                guard upper > lower else { continue }
                text.addAttribute(
                    .foregroundColor, value: NativeColor.syntax(span.kind).nsColor,
                    range: NSRange(location: offsets[lower], length: offsets[upper] - offsets[lower]))
            }
            var start = 0
            for (index, line) in lines.enumerated() {
                let length = (line as NSString).length
                let paragraph = NSMutableParagraphStyle()
                paragraph.tabStops = []
                paragraph.defaultTabInterval = column * CGFloat(Self.tabColumns)
                paragraph.headIndent = min(CGFloat(Self.indentation(of: line) + 2) * column, width / 2)
                let isLast = index == lines.count - 1
                text.addAttribute(
                    .paragraphStyle, value: paragraph,
                    range: NSRange(location: start, length: isLast ? length : length + 1))
                if !step.points(at: step.firstLine + index) {
                    text.addAttribute(
                        .foregroundColor, value: NativeColor.textSecondary.nsColor,
                        range: NSRange(location: start, length: length))
                }
                start += length + 1
            }
            return text
        }

        /// The columns a tab takes.
        private static let tabColumns = 4

        /// The columns the blanks at the start of line take, a tab reaching the next stop.
        private static func indentation(of line: String) -> Int {
            var columns = 0
            for character in line {
                switch character {
                case " ": columns += 1
                case "\t": columns = (columns / tabColumns + 1) * tabColumns
                default: return columns
                }
            }
            return columns
        }

        /// Where each line of the code stands in its block, from the top of its first line to the
        /// bottom of its last, as it wraps.
        private func lineFrames(in block: TextBlock) -> [(top: CGFloat, bottom: CGFloat)] {
            var frames: [(top: CGFloat, bottom: CGFloat)] = []
            var start = 0
            for (index, line) in lines.enumerated() {
                let length = (line as NSString).length
                // The line feed closing a line stands on its last line, so an empty line has one.
                let isLast = index == lines.count - 1
                let rects = block.rects(for: NSRange(location: start, length: isLast ? length : length + 1))
                let previous = frames.last?.bottom ?? 0
                if let top = rects.map(\.minY).min(), let bottom = rects.map(\.maxY).max() {
                    frames.append((top, bottom))
                } else {
                    frames.append((previous, max(block.size.height, previous)))
                }
                start += length + 1
            }
            return frames
        }
    }

    /// CodeTourListLayout lays out the list of the steps of a code tour: a line per step, which a
    /// click opens.
    private struct CodeTourListLayout {
        let content: CodeTourCardContent
        let width: CGFloat
        let locale: Locale

        /// The share of the width the name of a file takes at most.
        private static let fileShare: CGFloat = 0.35

        init(_ content: CodeTourCardContent, width: CGFloat, locale: Locale) {
            self.content = content
            self.width = width
            self.locale = locale
        }

        func layout() -> RowLayout {
            var result = RowLayout(width: width, height: 0)
            let numbers = content.steps.indices.map { index in
                TextBlock(
                    NativeText.label(
                        String(index + 1), style: .text, color: index == content.current ? .textPrimary : .textSecondary
                    ), width: width, maximumLines: 1, selectable: false)
            }
            let column = numbers.map(\.size.width).max() ?? 0
            let titleLeft = column + Spacing.s
            var top: CGFloat = 0
            var spoken: [String] = []
            for (index, step) in content.steps.enumerated() {
                let isCurrent = index == content.current
                let file = TextBlock(
                    NativeText.label(step.fileName, style: .mono, color: .textSecondary),
                    width: max(width * Self.fileShare, 1), maximumLines: 1, lineBreak: .byTruncatingMiddle,
                    selectable: false)
                let title = TextBlock(
                    NativeText.label(step.title, style: .text, weight: isCurrent ? .semibold : nil),
                    width: max(width - titleLeft - file.size.width - Spacing.m, 1), maximumLines: 1,
                    lineBreak: .byTruncatingTail, selectable: false)
                let rowTop = top + Spacing.xxs
                let baseline = rowTop + title.firstBaseline
                let number = numbers[index]
                result.items += [
                    .text(
                        number, origin: CGPoint(x: column - number.size.width, y: baseline - number.firstBaseline),
                        clip: nil),
                    .text(title, origin: CGPoint(x: titleLeft, y: rowTop), clip: nil),
                    .text(
                        file, origin: CGPoint(x: width - file.size.width, y: baseline - file.firstBaseline), clip: nil),
                ]
                let height = title.size.height + Spacing.xxs * 2
                let line = AccessibilityText.sentence([
                    String(index + 1), step.title, step.fileName,
                    isCurrent
                        ? LocalizedStringResource("current step", table: "CardCodeTour", bundle: #bundle)
                            .string(in: locale) : nil,
                ])
                let frame = CGRect(x: -Spacing.xs, y: top, width: width + Spacing.xs, height: height)
                result.hits.append(
                    RowHit(frame, action: .command(CodeTourCommand.step(index)), label: line, hoverFill: .fill))
                spoken.append(line)
                top += height
            }
            result.height = top
            result.accessibilityLabel = spoken.joined(separator: "\n")
            return result
        }
    }
#endif
