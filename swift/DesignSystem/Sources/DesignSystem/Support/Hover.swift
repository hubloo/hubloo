import SwiftUI

extension View {
    /// tracksHover keeps isHovered true while the pointer is over the view, each change animated as a
    /// small change of state.
    public func tracksHover(_ isHovered: Binding<Bool>) -> some View {
        onHover { hovering in
            withAnimation(Motion.quick) { isHovered.wrappedValue = hovering }
        }
    }
}
