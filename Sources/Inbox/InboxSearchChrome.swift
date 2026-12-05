import SwiftUI

/// Owns focus at the Search field, so focusing it does not subscribe the entire
/// workspace to focus changes. Search text and presentation remain with navigation.
struct InboxSearchChrome: ViewModifier {
    @Binding var text: String
    @Binding var presented: Bool
    let usesPortraitOverlayChrome: Bool
    let usesSidebarSearchButton: Bool
    @FocusState private var focused: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if usesSidebarSearchButton && !presented {
            content
        } else {
            searchField(content)
        }
    }

    private func searchField(_ content: Content) -> some View {
        let query = Binding(get: { text }, set: { value in
            let wasFiltering = !text.isEmpty
            text = value
            if usesSidebarSearchButton && wasFiltering && value.isEmpty {
                presented = false
            }
        })
        return content
            .searchable(text: query, isPresented: $presented,
                        placement: usesSidebarSearchButton ? .sidebar : .automatic,
                        prompt: usesPortraitOverlayChrome ? Text(verbatim: "") : Text("Search messages"))
            .searchToolbarBehavior(usesPortraitOverlayChrome || usesSidebarSearchButton ? .automatic : .minimize)
            .searchFocused($focused)
            .onAppear {
                if usesSidebarSearchButton { focused = true }
            }
            .onDisappear { focused = false }
            .preference(key: ReplyEditorFocusKey.self, value: focused)
            .onChange(of: focused) { _, focused in
                if focused {
                    NativePushedViewCoordinator.shared.replyEditorFocusChanged(true, resetActivity: true)
                }
            }
    }
}
