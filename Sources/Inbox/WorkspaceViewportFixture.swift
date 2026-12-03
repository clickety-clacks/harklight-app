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
/// Uses an actual app window and keyboard. Bottom alignment makes keyboard
/// occlusion relative to the requested viewport, rather than the host display.
struct WorkspaceViewportDriver: UIViewRepresentable {
    let viewport: WorkspaceViewport

    func makeUIView(context: Context) -> FrameView {
        let view = FrameView()
        view.isUserInteractionEnabled = false
        view.viewport = viewport
        return view
    }

    func updateUIView(_ view: FrameView, context: Context) {
        view.viewport = viewport
        view.setNeedsLayout()
    }

    final class FrameView: UIView {
        var viewport: WorkspaceViewport?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard let viewport, let window, let scene = window.windowScene else { return }
            let bounds = scene.coordinateSpace.bounds
            guard viewport.size.width <= bounds.width, viewport.size.height <= bounds.height else { return }
            // Share the scene's horizontal origin with accessibility hit testing;
            // keep bottom alignment so the real keyboard occludes this window.
            let frame = CGRect(x: bounds.minX,
                               y: bounds.maxY - viewport.size.height,
                               width: viewport.size.width, height: viewport.size.height)
            window.rootViewController?.traitOverrides.horizontalSizeClass =
                viewport.sizeClass == .compact ? .compact : .regular
            if window.frame != frame { window.frame = frame }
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
        content
            .background {
                if let fixture = WorkspaceViewportFixture.current {
                    WorkspaceViewportDriver(viewport: fixture.viewport)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if let fixture = WorkspaceViewportFixture.current, fixture.canResize {
                    WorkspaceViewportResizeControl(resize: fixture.resize)
                }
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
