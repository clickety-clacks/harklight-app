import SwiftUI

/// Owns focus at the Search field, so focusing it does not subscribe the entire
/// workspace to focus changes. Search text and presentation remain with navigation.
struct InboxSearchChrome: ViewModifier {
    @Binding var text: String
    @Binding var presented: Bool
    let usesPortraitOverlayChrome: Bool
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .searchable(text: $text, isPresented: $presented,
                        prompt: usesPortraitOverlayChrome ? Text(verbatim: "") : Text("Search messages"))
            .searchToolbarBehavior(usesPortraitOverlayChrome ? .automatic : .minimize)
            .searchFocused($focused)
            .preference(key: ReplyEditorFocusKey.self, value: focused)
            .onChange(of: focused) { _, focused in
                if focused {
                    NativePushedViewCoordinator.shared.replyEditorFocusChanged(true, resetActivity: true)
                }
            }
    }
}
