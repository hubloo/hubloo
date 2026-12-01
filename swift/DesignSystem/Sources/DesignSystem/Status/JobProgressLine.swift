import SwiftUI

/// JobProgressLine is how far a background job went through its items: its state as an icon, a thin
/// bar and the count done once the total is known, and the items it could not handle as a red icon
/// and their number. It writes no word: the row it sits in names the job.
public struct JobProgressLine: View {
    let status: ActivityStatus
    let done: Int
    let total: Int
    let failed: Int
    @Environment(\.theme) private var theme

    /// JobProgressLine shows status, done of total items, and how many failed; the bar and the
    /// count show only once the total is known, the failures only when there are some.
    public init(status: ActivityStatus, done: Int, total: Int, failed: Int = 0) {
        self.status = status
        self.done = done
        self.total = total
        self.failed = failed
    }

    public var body: some View {
        HStack(spacing: Spacing.s) {
            if total > 0 {
                ProgressBar(fraction: Double(done) / Double(total))
                    .frame(width: Size.jobBar)
                Text(Format.progress(done: done, total: total))
                    .textStyle(.subtitle)
                    .monospacedDigit()
            }
            if failed > 0 {
                HStack(spacing: Spacing.xxs) {
                    Image(.failed)
                        .iconSize(.small)
                        .foregroundStyle(theme.danger)
                    Text(Format.count(failed))
                        .textStyle(.subtitle)
                        .monospacedDigit()
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(LocalizedStringResource("\(failed) failed", bundle: #bundle))
            }
            StatusIcon(status, size: .medium)
        }
    }
}

/// ReadOnlyMark is the lock of a conversation another process still writes, which the app cannot
/// write to meanwhile. It is an icon only, its meaning in its help.
public struct ReadOnlyMark: View {
    let help: String
    @Environment(\.theme) private var theme

    /// ReadOnlyMark gives help on hover and to the accessibility.
    public init(help: String) {
        self.help = help
    }

    public var body: some View {
        Image(.readOnly)
            .iconSize(.small)
            .foregroundStyle(theme.textSecondary)
            .help(help)
            .accessibilityLabel(help)
    }
}

// The previews show their samples as they are.
// swiftlint:disable design_system_text
private struct JobProgressPreview: View {
    var body: some View {
        VStack(alignment: .trailing, spacing: Spacing.m) {
            JobProgressLine(status: .working, done: 0, total: 0)
            JobProgressLine(status: .working, done: 128, total: 1240)
            JobProgressLine(status: .working, done: 640, total: 1240, failed: 3)
            JobProgressLine(status: .failed, done: 12, total: 1240, failed: 1)
            ReadOnlyMark(help: "Read only")
        }
    }
}

#Preview("Light") { JobProgressPreview().previewSurface(.light) }

#Preview("Dark") { JobProgressPreview().previewSurface(.dark) }
// swiftlint:enable design_system_text
