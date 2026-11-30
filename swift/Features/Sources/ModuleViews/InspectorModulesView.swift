import DesignSystem
import SwiftUI

/// InspectorModulesView is the list of the blocks of the inspector, in the order of the service. A
/// module with nothing to draw has no block, so an empty list draws nothing.
public struct InspectorModulesView: View {
    let modules: [InspectorModule]

    /// The view of modules, already in the order of the service (InspectorModule.blocks).
    public init(_ modules: [InspectorModule]) {
        self.modules = modules
    }

    public var body: some View {
        if !modules.isEmpty {
            VStack(spacing: Spacing.s) {
                ForEach(modules) { ModuleBlockView($0) }
            }
        }
    }
}

/// ModuleBlockView is the block of one module: a section draws its own card, any other root is laid
/// on a card of its own, as the context line is.
public struct ModuleBlockView: View {
    let module: InspectorModule

    /// The block of module.
    public init(_ module: InspectorModule) {
        self.module = module
    }

    public var body: some View {
        if case .section = module.root {
            ModuleNodeView(module.root, module: module)
        } else {
            ModuleNodeView(module.root, module: module)
                .padding(.horizontal, Spacing.m)
                .padding(.vertical, Spacing.s)
                .frame(maxWidth: .infinity, alignment: .leading)
                .surface(.card)
        }
    }
}

private struct InspectorPreview: View {
    let scheme: ColorScheme
    @State private var actions = ModuleActions { _ in try await Task.sleep(for: .seconds(2)) }
    @Environment(\.theme) private var theme

    var body: some View {
        InspectorModulesView(InspectorModule.blocks(ModuleSamples.states))
            .padding(Spacing.m)
            .frame(width: Size.inspector)
            .background(theme.background)
            .environment(\.moduleActions, actions)
            .environment(\.colorScheme, scheme)
            .preferredColorScheme(scheme)
    }
}

#Preview("Light") { InspectorPreview(scheme: .light) }

#Preview("Dark") { InspectorPreview(scheme: .dark) }
