import SwiftUI

/// Keep the List and its modifier structure stable when the size class changes.
struct InboxRefreshControl: ViewModifier {
    let action: (@MainActor () async -> Void)?
    let isRegularSidebar: Bool
    @Environment(\.self) private var inheritedEnvironment

    func body(content: Content) -> some View {
        let inherited = inheritedEnvironment
        return content
            .background { WorkspaceNativeRefreshProbe() }
            .transformEnvironment(\.self) { environment in
                // RefreshAction is read-only. This boundary adds only that key,
                // so restoring its inherited environment removes native refresh
                // without changing the List's identity or its other inputs.
                if isRegularSidebar || action == nil { environment = inherited }
            }
            .refreshable { await action?() }
    }
}
