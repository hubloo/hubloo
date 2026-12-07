import DesignSystem
import SwiftUI

/// SendingLine is the activity line of a new chat while its first message goes, on the pill of
/// glass the chat shows its lines on, so the line looks the same once the chat opens.
struct SendingLine: View {
    let sentAt: Date

    var body: some View {
        GlassPill {
            TimelineView(.periodic(from: sentAt, by: 60)) { context in
                ActivityLine(phase: .sending, elapsed: context.date.timeIntervalSince(sentAt))
            }
        }
    }
}
