import SwiftUI
import UIKit

/// A: one three-column split view; an unthreaded message gives the middle
///    column zero width with the SwiftUI modifier.
/// B: as A, and the UIKit split controller's supplementary widths set to zero.
/// C: a three-column split view for threads, a two-column one otherwise.
/// D: a two-column split view whose sidebar stack pushes the thread.
let variant = ProcessInfo.processInfo.arguments.first { $0.hasPrefix("--variant=") }.map { String($0.suffix(1)) } ?? "A"

struct Msg: Hashable, Identifiable { let id: String; let thread: String?; let color: Color }
let inbox: [Msg] = (0..<40).map { i in
    i % 2 == 0 ? Msg(id: "U\(i)", thread: nil, color: .orange) : Msg(id: "T\(i)", thread: "Thread \(i)", color: .teal)
}

@main struct ProtoApp: App { var body: some Scene { WindowGroup { Root() } } }

@MainActor @Observable final class Probe {
    weak var vc: UIViewController?
    var split: UISplitViewController? { vc?.splitViewController }
    var text: String {
        guard let s = split else { return "none" }
        let mode = ["automatic", "secondaryOnly", "oneBeside", "oneOver", "twoBeside", "twoOver", "twoDisplace"][max(0, min(6, s.displayMode.rawValue))]
        return "collapsed=\(s.isCollapsed) style=\(s.style.rawValue) mode=\(mode) behavior=\(s.splitBehavior.rawValue) primary=\(Int(s.primaryColumnWidth)) supp=\(s.style == .tripleColumn ? Int(s.supplementaryColumnWidth) : -1)"
    }
}
struct Reader: UIViewControllerRepresentable {
    let probe: Probe
    func makeUIViewController(context: Context) -> UIViewController { let v = UIViewController(); probe.vc = v; return v }
    func updateUIViewController(_ v: UIViewController, context: Context) { probe.vc = v }
}

struct Root: View {
    @State private var selected: Msg?
    @State private var visibility = NavigationSplitViewVisibility.all
    @State private var compact = NavigationSplitViewColumn.sidebar
    @State private var path: [String] = []
    @State private var probe = Probe()
    @State private var state = ""

    private var threaded: Bool { selected?.thread != nil }

    private var selection: Binding<Msg?> {
        Binding(get: { selected }, set: { open($0) })
    }
    private func open(_ next: Msg?) {
        withAnimation {
            selected = next
            guard let next else { return }
            visibility = next.thread != nil ? .doubleColumn : .all
            compact = .detail
            path = next.thread.map { [$0] } ?? []
        }
        if variant == "B", let s = probe.split, s.style == .tripleColumn {
            let zero = next?.thread == nil
            s.minimumSupplementaryColumnWidth = zero ? 0 : 280
            s.preferredSupplementaryColumnWidth = zero ? 0 : 320
            s.maximumSupplementaryColumnWidth = zero ? 0 : 400
        }
    }

    var body: some View {
        content.safeAreaInset(edge: .bottom) {
            Text(state).font(.caption2).accessibilityIdentifier("state")
        }
        .task { while !Task.isCancelled { let t = probe.text + " compact=\(compact) vis=\(visibility)"; if t != state { state = t }; try? await Task.sleep(for: .milliseconds(200)) } }
    }

    @ViewBuilder private var content: some View {
        switch variant {
        case "C":
            if threaded { three } else { two }
        case "D":
            NavigationSplitView(preferredCompactColumn: $compact) {
                NavigationStack(path: $path) {
                    sidebar.navigationDestination(for: String.self) { _ in middle }
                }
            } detail: { detail }
        default: three
        }
    }
    private var three: some View {
        NavigationSplitView(columnVisibility: $visibility, preferredCompactColumn: $compact) { sidebar } content: {
            if variant == "A" || variant == "B" {
                if threaded { middle.navigationSplitViewColumnWidth(min: 280, ideal: 320, max: 400) }
                else { Color.red.navigationSplitViewColumnWidth(0) }
            } else { middle }
        } detail: { detail }
    }
    private var two: some View {
        NavigationSplitView(preferredCompactColumn: $compact) { sidebar } detail: { detail }
    }
    private var sidebar: some View {
        List(inbox, selection: selection) { m in
            Text(m.id + (m.thread.map { " · " + $0 } ?? "")).tag(m).accessibilityIdentifier("row-" + m.id)
        }
        .navigationTitle("Inbox")
        .background { Reader(probe: probe).frame(width: 1, height: 1) }
    }
    private var middle: some View {
        List(selection: selection) {
            if let t = selected?.thread {
                ForEach(0..<4) { i in
                    let m = i == 3 ? (inbox.first { $0.thread == t } ?? selected!) : Msg(id: "\(t)-\(i)", thread: t, color: [.pink, .purple, .indigo][i])
                    Text("Thread message \(m.id)").tag(m).accessibilityIdentifier("thread-" + m.id)
                }
            }
        }
        .navigationTitle(selected?.thread ?? "No thread")
    }
    private var detail: some View {
        NavigationStack {
            VStack { Text("Message \(selected?.id ?? "none")").font(.largeTitle).accessibilityIdentifier("detail") }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background((selected?.color ?? .gray).opacity(0.25))
                .navigationTitle(selected?.id ?? "")
                .navigationBarTitleDisplayMode(.inline)
        }
    }
}
