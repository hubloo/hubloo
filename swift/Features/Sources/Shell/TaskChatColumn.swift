import DesignSystem
import FeatureCore
import Kit
import NewSession
import SwiftUI

/// TaskChatColumn is the small chat beside the page of a task, in the last column of the window: the
/// chat of the session that changes the task, in a card of its own, or, before its first message,
/// which creates that session, the question it answers and the composer. Its title says what the chat
/// is for, on the line of the button that hides the column. It leaves the keys to the page until the
/// user writes in it.
struct TaskChatColumn<Chat: View>: View {
    let taskID: String
    let secrets: any SecretStore
    /// chat draws the chat of a session, as the centre shows it.
    let chat: (String) -> Chat
    @Environment(Store.self) private var store
    @Environment(Navigation.self) private var navigation
    @State private var start = SmallChatStart.waiting

    var body: some View {
        ZStack {
            if let sessionID = start.sessionToShow(held: store.smallChatID(of: taskID)) {
                chat(sessionID)
                    // The user who just sent the first message goes on writing.
                    .environment(\.takesFocus, start != .waiting)
                    .background { ShownSession(sessionID: sessionID) }
                    .background {
                        #if os(macOS)
                            ChatActivation {
                            } focusComposer: {
                                navigation.focusComposer(of: sessionID)
                            }
                        #endif
                    }
                    .transition(.asymmetric(insertion: .identity, removal: .opacity))
            } else if let smallChat = TaskChat.small(of: taskID, in: store.tasks) {
                NewSessionView(secrets: secrets, smallChat: smallChat, start: $start)
                    // Where the chat that takes over shows it.
                    .overlay(alignment: .top) { TaskChatTitle().chatHeaderRow() }
                    .zIndex(1)
                    .transition(.asymmetric(insertion: .opacity, removal: .opacity.animation(Motion.handOff)))
            }
        }
        .arriving()
        .environment(\.isSmallChat, true)
        .environment(\.titleBarTopInset, ShellLayout.cardHeaderInset)
        .environment(\.titleBarTrailingInset, ShellLayout.hiddenInspectorHeaderInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(.rect(cornerRadius: Radius.card))
        // Behind the chat, as behind the page: the shadow of a surface falls from what is laid on it.
        .background { Color.clear.surface(.card) }
        .padding(.vertical, ShellLayout.gutter)
        .padding(.trailing, ShellLayout.gutter)
    }
}
