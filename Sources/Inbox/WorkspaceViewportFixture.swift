#if DEBUG
import Observation
#endif
import SwiftUI

#if DEBUG

/// Explicit test inputs for window shapes unavailable on the simulator host.
/// These choose no layout result. The real policy still decides from the inputs.
struct WorkspaceViewport: Equatable {
    let name: String
    let size: CGSize
    let sizeClass: UserInterfaceSizeClass
    let compatibility: WorkspaceLayoutCompatibility

    static func named(_ name: String) -> Self? {
        let phone = WorkspaceLayoutCompatibility(supportsInlineChat: false, usesPortraitOverlayChrome: true)
        let tablet = WorkspaceLayoutCompatibility(supportsInlineChat: true, usesPortraitOverlayChrome: false)
        switch name {
        case "duo-folded-portrait":
            return Self(name: name, size: CGSize(width: 466, height: 678), sizeClass: .compact, compatibility: phone)
        case "duo-folded-landscape":
            return Self(name: name, size: CGSize(width: 678, height: 466), sizeClass: .compact, compatibility: phone)
        case "duo-unfolded-portrait":
            return Self(name: name, size: CGSize(width: 669, height: 951), sizeClass: .regular, compatibility: phone)
        case "duo-unfolded-landscape":
            return Self(name: name, size: CGSize(width: 951, height: 669), sizeClass: .regular, compatibility: phone)
        case "ipad-split-narrow":
            return Self(name: name, size: CGSize(width: 507, height: 834), sizeClass: .compact, compatibility: tablet)
        case "ipad-split-wide":
            return Self(name: name, size: CGSize(width: 839, height: 834), sizeClass: .regular, compatibility: tablet)
        // Private proposal captures reuse existing styles through explicit inputs.
        // These are not the proposed production classifier or native-device proof.
        case "preview-duo-landscape-before", "preview-duo-landscape-inline":
            return Self(name: name, size: CGSize(width: 951, height: 669), sizeClass: .regular,
                        compatibility: name.hasSuffix("-inline") ? tablet : phone)
        case "preview-wide-phone-before", "preview-wide-phone-fullheight",
             "preview-short-ipad-inline", "preview-short-ipad-fullheight":
            return Self(name: name, size: CGSize(width: 956, height: 440),
                        sizeClass: name.hasSuffix("-fullheight") ? .compact : .regular,
                        compatibility: name == "preview-short-ipad-inline" ? tablet : phone)
        case "preview-ipad-portrait-before", "preview-ipad-portrait-icons":
            return Self(name: name, size: CGSize(width: 669, height: 951), sizeClass: .regular,
                        compatibility: name.hasSuffix("-icons") ? phone : tablet)
        default:
            return nil
        }
    }
}

/// A resize changes the input value without replacing the workspace subtree.
@MainActor @Observable
final class WorkspaceViewportFixture {
    static let current: WorkspaceViewportFixture? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let name = arguments.first(where: { $0.hasPrefix("--harklight-test-viewport=") })?
            .split(separator: "=", maxSplits: 1).last,
              let viewport = WorkspaceViewport.named(String(name)) else { return nil }
        let alternate = arguments.first(where: { $0.hasPrefix("--harklight-test-resize-to=") })?
            .split(separator: "=", maxSplits: 1).last.flatMap { WorkspaceViewport.named(String($0)) }
        return WorkspaceViewportFixture(viewport: viewport, alternate: alternate)
    }()

    private(set) var viewport: WorkspaceViewport
    private var alternate: WorkspaceViewport?

    init(viewport: WorkspaceViewport, alternate: WorkspaceViewport? = nil) {
        self.viewport = viewport
        self.alternate = alternate
    }

    var canResize: Bool { alternate != nil }

    /// Identity tests need the same optional refresh capability as a live Inbox,
    /// without sending a network request during a window resize.
    var refreshAction: (@MainActor () async -> Void)? {
        guard canResize else { return nil }
        return {}
    }

    func resize() {
        guard let next = alternate else { return }
        alternate = viewport
        viewport = next
    }
}
#endif

#if DEBUG
/// A logical test window inside the host's normal, interactive window.
/// Keep its top fixed while the real keyboard reduces the available height.
struct WorkspaceViewportContainer<Content: View>: View {
    let viewport: WorkspaceViewport
    let content: Content
    var identifier = "workspace-test-viewport"
    var anchorsToSceneBottom = true
    var surfaceIdentifier: String?
    @State private var hostWindowSize: CGSize = .zero

    var body: some View {
        GeometryReader { available in
            let hostHeight = hostWindowSize.height > 0 ? hostWindowSize.height : available.size.height
            // The workspace is positioned in the scene; a presented Chat already
            // has its own bounded surface and must not subtract scene padding again.
            let reservedTop = anchorsToSceneBottom
                ? max(0, hostHeight - viewport.size.height - available.frame(in: .global).minY)
                : 0
            // The root fixture keeps its requested logical window. An adapted
            // Chat sheet can offer less width than that window, so its content
            // must fit the actual presentation instead of extending past it.
            let visibleWidth = anchorsToSceneBottom
                ? viewport.size.width
                : min(viewport.size.width, available.size.width)
            let visibleHeight = max(1, min(viewport.size.height, available.size.height - reservedTop))
            content
                .environment(\.horizontalSizeClass, viewport.sizeClass)
                .frame(width: visibleWidth, height: visibleHeight, alignment: .topLeading)
                .background {
                    Color.clear
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Logical test window")
                        .accessibilityIdentifier(identifier)
                        .allowsHitTesting(false)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        }
        .background {
            if let surfaceIdentifier {
                Color.clear
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Offered presentation surface")
                    .accessibilityIdentifier(surfaceIdentifier)
                    .allowsHitTesting(false)
            }
        }
        .ignoresSafeArea(.container)
        .background(WorkspaceWindowReader { hostWindowSize = $0 })
        .background(WorkspaceViewportTraits(sizeClass: viewport.sizeClass))
    }
}

/// Match UIKit's adaptive presentation inputs to the SwiftUI policy inputs,
/// without changing the scene-owned window's frame or bounds.
private struct WorkspaceViewportTraits: UIViewRepresentable {
    let sizeClass: UserInterfaceSizeClass

    func makeUIView(context: Context) -> TraitView {
        let view = TraitView()
        view.isUserInteractionEnabled = false
        view.sizeClass = sizeClass
        return view
    }

    func updateUIView(_ view: TraitView, context: Context) {
        view.sizeClass = sizeClass
        view.applyTraits()
    }

    final class TraitView: UIView {
        var sizeClass: UserInterfaceSizeClass = .regular
        override func didMoveToWindow() {
            super.didMoveToWindow()
            applyTraits()
        }
        func applyTraits() {
            // A presented panel has its own hosting controller. Its adaptive
            // presentation must receive the same class as the logical window.
            var responder: UIResponder? = self
            while let current = responder {
                if let controller = current as? UIViewController {
                    controller.traitOverrides.horizontalSizeClass =
                        sizeClass == .compact ? .compact : .regular
                    return
                }
                responder = current.next
            }
        }
    }
}

struct WorkspaceViewportResizeControl: View {
    let resize: () -> Void

    var body: some View {
        Button(action: resize) {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.body)
                .frame(minWidth: 44, minHeight: 44)
        }
        .buttonStyle(.borderedProminent)
        .accessibilityLabel("Resize test viewport")
        .accessibilityIdentifier("workspace-viewport-resize")
    }
}
#endif

/// The release build has no fixture driver or controls.
struct WorkspaceViewportTestChrome: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        #if DEBUG
        if let fixture = WorkspaceViewportFixture.current {
            WorkspaceViewportContainer(viewport: fixture.viewport, content: content)
                .overlay(alignment: .bottomTrailing) {
                    if fixture.canResize {
                        WorkspaceViewportResizeControl(resize: fixture.resize)
                    }
                }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

/// Reports the actual framework capability received by the List in UI proofs.
struct WorkspaceNativeRefreshProbe: View {
    #if DEBUG
    @Environment(\.refresh) private var refresh

    var body: some View {
        Color.clear.uiDiagnostics("inbox-native-refresh-availability", refresh == nil ? "unavailable" : "available")
    }
    #else
    var body: some View { EmptyView() }
    #endif
}


/// Popovers retain their existing 420 by 640 proposal. Full-height Chat keeps
/// the logical window's style inputs while fitting its native presentation;
/// an adapted sheet can have horizontal insets within the host window.
struct WorkspaceViewportChatPresentation: ViewModifier {
    let fillsScreen: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        #if DEBUG
        if fillsScreen, let fixture = WorkspaceViewportFixture.current {
            WorkspaceViewportContainer(viewport: fixture.viewport, content: content,
                                       identifier: "workspace-test-chat-viewport",
                                       anchorsToSceneBottom: false,
                                       surfaceIdentifier: "workspace-test-chat-presentation")
                // Preserve a preferred size when the presentation asks for one.
                // A smaller explicit proposal (including the keyboard) still wins.
                .frame(idealWidth: fixture.viewport.size.width, idealHeight: fixture.viewport.size.height)
        } else {
            content
        }
        #else
        content
        #endif
    }
}
