import SwiftUI

/// A limit of the subscription, as the service reports it: a name and the used fraction.
public struct UsageLimit: Identifiable, Hashable, Sendable {
    /// The name of the limit, which is also its identity: "Semaine", "Fable".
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

/// The "Limites" block: its reset date on the right of the title, then one thin row per limit, five
/// at most before "voir plus". Without limits (no subscription), the block is not shown at all.
public struct LimitsSection: View {
    let limits: [UsageLimit]
    let reset: String?

    /// The block of the given limits, in the order the service gives them, with the reset date
    /// already written ("reset lun. 9 h").
    public init(_ limits: [UsageLimit], reset: String? = nil) {
        self.limits = limits
        self.reset = reset
    }

    public var body: some View {
        if !limits.isEmpty {
            InspectorSection("Limites", detail: reset) {
                CollapsibleList(limits, limit: 5, label: .more) { limit in
                    ProgressRow(limit.name, fraction: limit.fraction)
                }
            }
        }
    }
}

private let previewLimits = [
    UsageLimit(name: "Semaine", fraction: 0.38), UsageLimit(name: "Fable", fraction: 0.71),
    UsageLimit(name: "Sonnet", fraction: 0.12),
]

#Preview("Light") {
    LimitsSection(previewLimits, reset: "reset lun. 9 h")
        .previewSurface(.light, on: .background)
}

#Preview("Dark") {
    LimitsSection(previewLimits, reset: "reset lun. 9 h")
        .previewSurface(.dark, on: .background)
}
