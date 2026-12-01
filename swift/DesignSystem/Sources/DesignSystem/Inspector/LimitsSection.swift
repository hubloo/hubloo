import SwiftUI

/// A limit of the subscription, as the service reports it: a name and the used fraction.
public struct UsageLimit: Identifiable, Hashable, Sendable {
    /// The name of the limit, which is also its identity: "Week", "Fable".
    public let name: String
    /// The used fraction, from 0 to 1.
    public let fraction: Double

    public var id: String { name }

    /// A limit of the given name and used fraction.
    public init(name: String, fraction: Double) {
        self.name = name
        self.fraction = fraction
    }
}

/// The "Limits" block: its reset date on the right of the title, then one thin row per limit, five
/// at most before "Show more". Without limits (no subscription), the block is not shown at all.
public struct LimitsSection: View {
    let limits: [UsageLimit]
    let reset: String?

    /// The block of the given limits, in the order the service gives them, with the reset date
    /// already written ("resets Mon 9 AM").
    public init(_ limits: [UsageLimit], reset: String? = nil) {
        self.limits = limits
        self.reset = reset
    }

    public var body: some View {
        if !limits.isEmpty {
            InspectorSection(String(localized: "Limits", bundle: #bundle), detail: reset) {
                CollapsibleList(limits, limit: 5, label: .more) { limit in
                    ProgressRow(limit.name, fraction: limit.fraction)
                }
            }
        }
    }
}

private let previewLimits = [
    UsageLimit(name: "Week", fraction: 0.38), UsageLimit(name: "Fable", fraction: 0.71),
    UsageLimit(name: "Sonnet", fraction: 0.12),
]

// The previews show their samples as they are.
// swiftlint:disable design_system_text
#Preview("Light") {
    LimitsSection(previewLimits, reset: "resets Mon 9 AM")
        .previewSurface(.light, on: .background)
}

#Preview("Dark") {
    LimitsSection(previewLimits, reset: "resets Mon 9 AM")
        .previewSurface(.dark, on: .background)
}
// swiftlint:enable design_system_text
