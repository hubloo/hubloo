import SwiftUI

/// The detail of a tool row, opened under it: a grey surface holding lines (files read, results of
/// a search) or wells (the output of a command).
public struct ChipDetail<Content: View>: View {
    let content: Content

    /// A detail of the given content.
    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Spacing.inset) {
            content
        }
        .padding(Spacing.inset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surface(.group)
    }
}

/// A well of card color inside a grey surface: the output of a command, the body of a plan.
public struct DetailWell<Content: View>: View {
    let content: Content

    /// A well of the given content.
    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xxs) {
            content
        }
        .padding(.vertical, Spacing.s)
        .padding(.horizontal, Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surface(.well)
    }
}

/// A line of a detail: a grey symbol, a monospaced text such as a path, and a grey trailing value.
public struct DetailLine: View {
    let symbol: Symbol?
    let text: String
    let value: String?
    let mono: Bool
    @Environment(\.theme) private var theme

    /// A line of the given text; the symbol and the value are optional.
    public init(_ text: String, symbol: Symbol? = nil, value: String? = nil, mono: Bool = true) {
        self.symbol = symbol
        self.text = text
        self.value = value
        self.mono = mono
    }

    public var body: some View {
        HStack(spacing: Spacing.s) {
            if let symbol {
                Image(symbol)
                    .iconSize(.medium)
                    .foregroundStyle(theme.textSecondary)
            }
            Text(text)
                .textStyle(mono ? .mono : .heading, tone: mono ? .primary : .secondary, weight: mono ? nil : .regular)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: Spacing.s)
            if let value {
                Text(value).textStyle(.subtitle)
            }
        }
        .padding(.horizontal, Spacing.sm)
        .padding(.vertical, Spacing.inset)
    }
}

/// The line of a detail whose result has not come yet: a grey spinner and "Running…", in place of
/// an empty result.
public struct RunningLine: View {
    /// The line of a result to come.
    public init() {}

    public var body: some View {
        HStack(spacing: Spacing.s) {
            Spinner(size: .medium)
            Text("Running…", bundle: #bundle).textStyle(.heading, tone: .secondary, weight: .regular)
        }
        .padding(.horizontal, Spacing.sm)
        .padding(.vertical, Spacing.inset)
    }
}

private struct ChipDetailPreview: View {
    var body: some View {
        VStack(spacing: Spacing.m) {
            ChipDetail {
                DetailLine("src/middleware/index.ts", symbol: .document, value: "42 lines")
                DetailLine("src/routes/users.ts", symbol: .document, value: "88 lines")
                DetailLine("+ 12 more", mono: false)
            }
            ChipDetail {
                LongOutput(command: "npm run e2e", lines: [], isRunning: true)
            }
            ChipDetail {
                DetailWell {
                    Text(verbatim: "$ npm run build").textStyle(.mono, tone: .secondary)
                    Text(verbatim: "Build OK in 4.2 s").textStyle(.mono, tone: .success)
                }
            }
        }
    }
}

#Preview("Light") { ChipDetailPreview().previewSurface(.light) }

#Preview("Dark") { ChipDetailPreview().previewSurface(.dark) }
