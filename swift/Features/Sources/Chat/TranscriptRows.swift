import Composer
import DesignSystem
import Kit
import SwiftUI

/// The rules of the chat that are not drawing.
enum ChatMetrics {
    /// A message longer than this many lines was pasted: it shows as a pill.
    static let pastedLineLimit = 12
}

/// FileFold says when a file card starts folded.
enum FileFold {
    static let expandedLineLimit = 40
}

/// What a tool row opens under it. While the call runs, a running line stands where its result
/// will come, rather than an empty result.
struct ToolDetailView: View {
    let detail: ToolDetail
    let isRunning: Bool

    var body: some View {
        ChipDetail {
            switch detail {
            case .files(let entries):
                ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in line(entry) }
                if isRunning { RunningLine() }
            case .lines(let entries, let more):
                ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in line(entry) }
                if more > 0 { DetailLine(String(localized: "+ \(more) more", bundle: #bundle), mono: false) }
                if isRunning { RunningLine() }
            case .output(let command, let lines):
                LongOutput(command: command, lines: lines, isRunning: isRunning)
            case .raw(let input, let output):
                DetailWell { Text(input).textStyle(.mono, tone: .secondary).textSelection(.enabled) }
                if !output.isEmpty || isRunning {
                    LongOutput(lines: ToolPresentation.resultLines(output, keepBlank: true), isRunning: isRunning)
                }
            }
        }
    }

    private func line(_ entry: DetailEntry) -> DetailLine {
        DetailLine(entry.text, symbol: entry.symbol, value: entry.value, mono: entry.mono)
    }
}

/// PastedText cuts a long message: the lines typed before the pasted block stay in the bubble, the
/// rest shows as "Texte collé · N lignes".
struct PastedText: Equatable {
    let lead: String
    /// The lines of the pasted block, nil for a message short enough to show whole.
    let pastedLineCount: Int?

    init(_ text: String, lineLimit: Int) {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count > lineLimit else {
            lead = text
            pastedLineCount = nil
            return
        }
        // What was typed is the first paragraph when it is short, the first line otherwise.
        let paragraph = lines.prefix { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let leadCount = paragraph.count <= 3 ? paragraph.count : 1
        lead = lines.prefix(leadCount).joined(separator: "\n")
        pastedLineCount = lines.dropFirst(leadCount).drop { $0.trimmingCharacters(in: .whitespaces).isEmpty }.count
    }
}
