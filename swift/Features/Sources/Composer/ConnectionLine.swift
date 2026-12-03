import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// ConnectionLine says, above the composer, that the machine of the session is out of reach: in
/// how long it is tried again, counted down second by second, with a button that tries it now, then
/// that the try is underway.
struct ConnectionLine: View {
    let reading: ConnectionReading
    let retry: () -> Void
    @Environment(\.locale) private var locale

    var body: some View {
        if let start = reading.countdownStart(at: .now) {
            TimelineView(.periodic(from: start, by: 1)) { context in
                line(at: context.date)
            }
        } else {
            line(at: .now)
        }
    }

    /// The line as it reads at date. A try underway leaves no button: there is nothing to hurry.
    private func line(at date: Date) -> some View {
        FailureLine(
            reading.text(at: date, locale: locale), retryTitle: String(localized: "Reconnect", bundle: #bundle),
            retry: reading.secondsLeft(at: date) == nil ? nil : retry)
    }
}

#Preview("Light") { ConnectionLinePreview().padding(Spacing.l).previewEnvironment(.light) }

#Preview("Dark") { ConnectionLinePreview().padding(Spacing.l).previewEnvironment(.dark) }

private struct ConnectionLinePreview: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            if let waiting = ConnectionReading(.reconnecting(attempt: 3, next: .now + 8), machineName: "Turing") {
                ConnectionLine(reading: waiting) {}
            }
            if let trying = ConnectionReading(.reconnecting(attempt: 3, next: nil), machineName: "Turing") {
                ConnectionLine(reading: trying) {}
            }
        }
    }
}
