import SwiftUI

/// The long output of a command, inside the detail of its row: the command in full, then only the
/// last lines under a fade, and "Show all N lines" in grey under a chevron when everything can be
/// read, which shows them at once: every line
/// was received, or the owner can fetch them. An owner that shows every line itself and can fold
/// them back gets "Show less" under them, the chevron up. An output still empty draws no well, and
/// while the command runs, a running line stands under what came so far.
public struct LongOutput: View {
    let command: String?
    let lines: [String]
    let totalCount: Int
    let tailCount: Int
    let isRunning: Bool
    let onShowAll: (() -> Void)?
    let onShowLess: (() -> Void)?
    @State private var isExpanded = false
    @Environment(\.theme) private var theme
    @Environment(\.locale) private var locale

    /// defaultTailCount is the number of lines a long output shows while folded.
    public static let defaultTailCount = 8

    /// The output of the given lines. `totalCount` is the length of the whole output when only its
    /// end was received; without `onShowAll`, the lines received unfold in place, at once. With
    /// `onShowLess`, the output shown whole folds back as the owner does it.
    public init(
        command: String? = nil, lines: [String], totalCount: Int? = nil, tailCount: Int = defaultTailCount,
        isRunning: Bool = false, onShowAll: (() -> Void)? = nil, onShowLess: (() -> Void)? = nil
    ) {
        self.command = command
        self.lines = lines
        self.totalCount = max(totalCount ?? lines.count, lines.count)
        self.tailCount = tailCount
        self.isRunning = isRunning
        self.onShowAll = onShowAll
        self.onShowLess = onShowLess
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Spacing.inset) {
            if let command {
                DetailWell {
                    Text(verbatim: "$ \(command)").textStyle(.mono, tone: .secondary)
                }
            }
            if !lines.isEmpty {
                output
            }
            if isFolded, Self.canShowAll(lineCount: lines.count, totalCount: totalCount, canFetch: onShowAll != nil) {
                FoldFooter(title: Self.showAll(totalCount, locale: locale), isExpanded: false) {
                    if let onShowAll {
                        onShowAll()
                    } else {
                        isExpanded = true
                    }
                }
                .padding(.horizontal, Spacing.sm)
                .padding(.bottom, Spacing.xxs)
            } else if !isFolded, let onShowLess {
                FoldFooter(
                    title: ContentFold.title(lineCount: totalCount, isExpanded: true, locale: locale), isExpanded: true
                ) {
                    onShowLess()
                }
                .padding(.horizontal, Spacing.sm)
                .padding(.bottom, Spacing.xxs)
            }
            if isRunning {
                RunningLine()
            }
        }
    }

    /// The title of the footer that shows every line: "Show all 240 lines".
    static func showAll(_ count: Int, locale: Locale) -> String {
        LocalizedStringResource("Show all \(count) lines", bundle: #bundle).string(in: locale)
    }

    private var output: some View {
        DetailWell {
            Text(Self.shown(lines, tailCount: tailCount, isExpanded: isExpanded).joined(separator: "\n"))
                .textStyle(.mono)
                .lineSpacing(Spacing.xxxs)
                .textSelection(.enabled)
        }
        .overlay(alignment: .top) {
            if isFolded {
                LinearGradient(
                    colors: [theme.surfaceWell, theme.surfaceWell.opacity(0)], startPoint: .top, endPoint: .bottom
                )
                .frame(height: Size.fade)
                .clipShape(.rect(cornerRadius: Radius.well))
                .allowsHitTesting(false)
            }
        }
    }

    private var isFolded: Bool {
        !isExpanded && totalCount > tailCount
    }

    /// Whether "Voir les N lignes" leads anywhere: to the lines received, if they are all there, or
    /// to the owner, who fetches the rest.
    nonisolated static func canShowAll(lineCount: Int, totalCount: Int, canFetch: Bool) -> Bool {
        canFetch || lineCount >= totalCount
    }

    /// The lines shown: the last `tailCount` while folded, every line received once unfolded.
    nonisolated static func shown(_ lines: [String], tailCount: Int, isExpanded: Bool) -> ArraySlice<String> {
        isExpanded ? lines[...] : lines.suffix(max(tailCount, 0))
    }
}

private let previewOutput =
    (1...30).map { " PASS  test/integration/case\($0).test.ts" } + [
        "", "Tests: 214 passed, 214 total",
    ]

#Preview("Light") {
    ChipDetail {
        LongOutput(command: "npm run test:integration -- --runInBand", lines: previewOutput, totalCount: 1240)
    }
    .previewSurface(.light, width: Size.chat)
}

#Preview("Dark") {
    ChipDetail {
        LongOutput(command: "npm run test:integration -- --runInBand", lines: previewOutput, totalCount: 1240)
    }
    .previewSurface(.dark, width: Size.chat)
}
