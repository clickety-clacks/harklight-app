import SwiftUI

/// Temporary phase-1 compatibility. Remove with the approved phase-2 visual
/// changes, rather than replacing device differences with guessed size cutoffs.
struct WorkspaceLayoutCompatibility: Equatable {
    let supportsInlineChat: Bool
    let usesPortraitOverlayChrome: Bool
    /// iPad shows a thread as its own column beside Inbox. A phone keeps
    /// one two-column split and opens the thread over Inbox in its column.
    var showsThreadColumn: Bool { supportsInlineChat }

    @MainActor
    static var current: Self {
        #if DEBUG
        if let fixture = WorkspaceViewportFixture.current { return fixture.viewport.compatibility }
        #endif
        let idiom = UIDevice.current.userInterfaceIdiom
        return Self(supportsInlineChat: idiom == .pad,
                    usesPortraitOverlayChrome: idiom == .phone)
    }
}

/// Presentation decisions use the app window, whose bounds do not shrink when
/// the keyboard opens. Column geometry and text focus are not policy inputs.
struct WorkspaceLayout: Equatable {
    enum ChatPresentation: Equatable {
        case inline, fullScreen, popover
    }

    static let minimumPopoverHeight: CGFloat = 740

    let windowSize: CGSize
    let horizontalSizeClass: UserInterfaceSizeClass?
    let compatibility: WorkspaceLayoutCompatibility

    var landscape: Bool { windowSize.width > windowSize.height }
    var isRegularSidebar: Bool { horizontalSizeClass == .regular }
    var inlineChat: Bool {
        compatibility.supportsInlineChat && windowSize.width >= 820 && landscape
    }
    var usesPortraitOverlayChrome: Bool {
        compatibility.usesPortraitOverlayChrome && isRegularSidebar
            && windowSize.height > windowSize.width
    }
    /// A phone at regular width (a large iPhone held sideways) shows no bottom
    /// bar for the message column, so Chat sits in the top bar there.
    var chatBelongsInTopBar: Bool { compatibility.usesPortraitOverlayChrome && isRegularSidebar }
    var inlineChatWidth: CGFloat { min(360, windowSize.width * 0.34) }

    /// A particular message may not support inline Chat even in a wide workspace.
    func chatPresentation(inlineChatEnabled: Bool = false) -> ChatPresentation {
        if inlineChatEnabled && inlineChat { return .inline }
        if horizontalSizeClass == .compact, windowSize.height > 0,
           windowSize.height < Self.minimumPopoverHeight { return .fullScreen }
        return .popover
    }
}

private struct WorkspaceLayoutKey: EnvironmentKey {
    static let defaultValue: WorkspaceLayout? = nil
}

extension EnvironmentValues {
    /// The window policy travels through navigation columns without re-reading
    /// their keyboard-sensitive geometry. Standalone detail hosts can omit it.
    var workspaceLayout: WorkspaceLayout? {
        get { self[WorkspaceLayoutKey.self] }
        set { self[WorkspaceLayoutKey.self] = newValue }
    }
}
