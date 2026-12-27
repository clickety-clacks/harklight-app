import AttentionDomain
import SwiftUI
import UIKit

/// Shake-to-show diagnostics for Debug and TestFlight builds. Shaking the
/// device opens a sheet with recent navigation and store events and a
/// snapshot of the screen, for the person to copy and send back. App Store
/// builds neither record nor respond to a shake.
///
/// The report carries message and thread IDs, never message text, tokens or
/// account credentials.
@MainActor
enum ShakeDiagnostics {
    /// Debug builds, and TestFlight builds, whose App Store receipt is a sandbox receipt.
    static let isActive: Bool = {
        #if DEBUG
        return true
        #else
        return Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt"
        #endif
    }()

    private static var events = EventRing(capacity: 60)
    /// The last thing each destination drew, such as a message or a fallback.
    private static var renders: [String: String] = [:]
    private static var snapshotProviders: [String: () -> [String]] = [:]
    /// The open diagnostics sheet, while UIKit still shows it.
    private static weak var presentedSheet: UIViewController?

    static func record(_ event: @autoclosure () -> String) {
        guard isActive else { return }
        events.append(event())
    }

    /// Records an event that replaces the latest one of the same kind, so a
    /// burst of them takes one slot and can't push taps out of the buffer.
    static func record(collapsing kind: String, _ event: @autoclosure () -> String) {
        guard isActive else { return }
        events.append(event(), collapsing: kind)
    }

    /// Records what a destination now draws, keeping the latest for the snapshot.
    static func noteRender(_ slot: String, _ state: @autoclosure () -> String) {
        guard isActive else { return }
        let state = state()
        renders[slot] = state
        events.append("render \(slot): \(state)")
    }

    /// Adds lines to the snapshot section, read when the device is shaken.
    static func setSnapshotProvider(_ name: String, _ provider: @escaping () -> [String]) {
        guard isActive else { return }
        snapshotProviders[name] = provider
    }

    static func describe(_ key: RequestKey?) -> String {
        key.map { $0.messageID.rawValue } ?? "nil"
    }

    static func describe(_ thread: InboxThreadID?) -> String {
        thread.map { "\($0.senderID.rawValue)/\($0.name.rawValue)" } ?? "nil"
    }

    static func describe(_ target: RelatedMessageTarget) -> String {
        switch target {
        case let .fyi(key): "fyi:" + describe(key)
        case let .progressBar(key): "progress:" + describe(key)
        case let .supersedes(key): "supersedes:" + describe(key)
        case let .supersedesLookup(replacement, originalID): "lookup:\(describe(replacement))->\(originalID.rawValue)"
        case let .replacement(key): "replacement:" + describe(key)
        }
    }

    static func describe(_ path: [RelatedMessageTarget]) -> String {
        "[" + path.map(describe).joined(separator: ", ") + "]"
    }

    // MARK: Shake

    static func deviceDidShake(in window: UIWindow) {
        // A sheet that was dismissed by any route, or never presented, has no presenter.
        guard isActive, presentedSheet?.presentingViewController == nil else { return }
        // Read the screen before the sheet covers it.
        let report = report(window: window)
        var top = window.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        guard let top else { return }
        let sheet = UIHostingController(rootView: ShakeDiagnosticsSheet(report: report, close: {}))
        sheet.rootView = ShakeDiagnosticsSheet(report: report) { [weak sheet] in
            sheet?.dismiss(animated: true)
        }
        presentedSheet = sheet
        top.present(sheet, animated: true)
    }

    // MARK: Report

    static func report(window: UIWindow) -> String {
        var lines = ["Harklight diagnostics", "captured \(timestamp(Date()))"]
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        #if DEBUG
        let channel = "debug"
        #else
        let channel = "testflight"
        #endif
        lines.append("app \(version) (\(build)) \(channel)")
        let device = UIDevice.current
        lines.append("device \(modelIdentifier) \(device.systemName) \(device.systemVersion) idiom=\(idiom(device.userInterfaceIdiom))")

        lines.append("")
        lines.append("== screen ==")
        let traits = window.traitCollection
        let orientation = window.windowScene.map { orientationName($0.effectiveGeometry.interfaceOrientation) } ?? "unknown"
        lines.append("window \(size(window.bounds.size)) orientation=\(orientation)")
        lines.append("sizeClass h=\(sizeClass(traits.horizontalSizeClass)) v=\(sizeClass(traits.verticalSizeClass))")
        let split = firstSplit(in: window.rootViewController)
        let layout = device.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        lines.append("layout \(layout) split=\(split.map { $0.isCollapsed ? "collapsed" : "expanded(\(displayMode($0.displayMode)))" } ?? "none")")

        for name in snapshotProviders.keys.sorted() {
            lines.append("")
            lines.append("== \(name) ==")
            lines.append(contentsOf: snapshotProviders[name]?() ?? [])
        }

        lines.append("")
        lines.append("== drawn ==")
        if renders.isEmpty { lines.append("(nothing recorded)") }
        for slot in renders.keys.sorted() {
            lines.append("\(slot): \(renders[slot] ?? "")")
        }

        lines.append("")
        lines.append("== view controllers ==")
        var budget = 80
        if let root = window.rootViewController {
            describeController(root, depth: 0, into: &lines, budget: &budget)
        }
        var top = window.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        if let visible = topVisible(from: top) {
            lines.append("top \(controllerName(visible)) view=\(size(visible.view.bounds.size)) "
                + "descendants=\(descendantCount(visible.view, limit: 2000))")
        }

        lines.append("")
        lines.append("== recent events (\(events.count), oldest first) ==")
        lines.append(contentsOf: events.lines(timestamp: timestamp))
        return lines.joined(separator: "\n")
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    private static func timestamp(_ date: Date) -> String { timeFormatter.string(from: date) }

    private static var modelIdentifier: String {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] {
            return simulated + " (simulator)"
        }
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: &system.machine) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    private static func size(_ size: CGSize) -> String { "\(Int(size.width))x\(Int(size.height))" }

    private static func idiom(_ idiom: UIUserInterfaceIdiom) -> String {
        switch idiom {
        case .phone: "phone"
        case .pad: "pad"
        case .mac: "mac"
        default: "other"
        }
    }

    private static func sizeClass(_ sizeClass: UIUserInterfaceSizeClass) -> String {
        switch sizeClass {
        case .compact: "compact"
        case .regular: "regular"
        default: "unspecified"
        }
    }

    private static func orientationName(_ orientation: UIInterfaceOrientation) -> String {
        switch orientation {
        case .portrait: "portrait"
        case .portraitUpsideDown: "portraitUpsideDown"
        case .landscapeLeft: "landscapeLeft"
        case .landscapeRight: "landscapeRight"
        default: "unknown"
        }
    }

    private static func displayMode(_ mode: UISplitViewController.DisplayMode) -> String {
        switch mode {
        case .secondaryOnly: "secondaryOnly"
        case .oneBesideSecondary: "oneBesideSecondary"
        case .oneOverSecondary: "oneOverSecondary"
        case .twoBesideSecondary: "twoBesideSecondary"
        case .twoOverSecondary: "twoOverSecondary"
        case .twoDisplaceSecondary: "twoDisplaceSecondary"
        default: "automatic"
        }
    }

    /// SwiftUI's hosting controllers carry long generic names; the outer type is enough.
    private static func controllerName(_ controller: UIViewController) -> String {
        let name = String(describing: type(of: controller))
        let outer = name.split(separator: "<", maxSplits: 1).first.map(String.init) ?? name
        return outer.count > 60 ? String(outer.prefix(60)) + "…" : outer
    }

    private static func descendantCount(_ view: UIView, limit: Int) -> Int {
        var count = 0
        var pending = view.subviews
        while let next = pending.popLast(), count < limit {
            count += 1
            pending.append(contentsOf: next.subviews)
        }
        return count
    }

    private static func firstSplit(in controller: UIViewController?) -> UISplitViewController? {
        guard let controller else { return nil }
        if let split = controller as? UISplitViewController { return split }
        for child in controller.children {
            if let split = firstSplit(in: child) { return split }
        }
        return nil
    }

    private static func topVisible(from controller: UIViewController?) -> UIViewController? {
        guard let controller else { return nil }
        if let navigation = controller as? UINavigationController {
            return topVisible(from: navigation.topViewController) ?? navigation
        }
        if let split = controller as? UISplitViewController {
            return topVisible(from: split.viewControllers.last) ?? split
        }
        return controller
    }

    private static func describeController(_ controller: UIViewController, depth: Int,
                                           into lines: inout [String], budget: inout Int) {
        guard budget > 0, depth < 14 else { return }
        budget -= 1
        var line = String(repeating: "  ", count: depth) + controllerName(controller)
        if controller.isViewLoaded {
            line += " view=\(size(controller.view.bounds.size))"
            if controller.view.window == nil { line += " offscreen" }
            if controller.view.isHidden || controller.view.alpha == 0 { line += " hidden" }
        } else {
            line += " (view not loaded)"
        }
        if let navigation = controller as? UINavigationController {
            line += " stack=\(navigation.viewControllers.count)"
        }
        if let split = controller as? UISplitViewController {
            line += " collapsed=\(split.isCollapsed) mode=\(displayMode(split.displayMode))"
        }
        if let presented = controller.presentedViewController, presented.presentingViewController === controller {
            line += " presents=\(controllerName(presented))"
        }
        lines.append(line)
        for child in controller.children {
            describeController(child, depth: depth + 1, into: &lines, budget: &budget)
        }
        if let presented = controller.presentedViewController, presented.presentingViewController === controller {
            describeController(presented, depth: depth + 1, into: &lines, budget: &budget)
        }
    }
}

/// A fixed-size buffer of the most recent events. A repeat of the latest
/// event, or a newer event of the same collapsing kind, bumps its count
/// instead of taking a slot.
struct EventRing {
    private struct Entry {
        var time: Date
        var lastTime: Date
        var text: String
        var kind: String?
        var repeats: Int
    }

    private var entries: [Entry] = []
    private var next = 0
    let capacity: Int

    init(capacity: Int) {
        self.capacity = capacity
        entries.reserveCapacity(capacity)
    }

    var count: Int { entries.count }

    mutating func append(_ text: String, collapsing kind: String? = nil, at time: Date = Date()) {
        let latest = entries.isEmpty ? nil : (next + entries.count - 1) % entries.count
        if let latest, entries[latest].text == text || (kind != nil && entries[latest].kind == kind) {
            entries[latest].text = text
            entries[latest].repeats += 1
            entries[latest].lastTime = time
            return
        }
        let entry = Entry(time: time, lastTime: time, text: text, kind: kind, repeats: 1)
        if entries.count < capacity {
            entries.append(entry)
            next = 0
        } else {
            entries[next] = entry
            next = (next + 1) % capacity
        }
    }

    func lines(timestamp: (Date) -> String) -> [String] {
        let ordered = entries.count < capacity ? entries : Array(entries[next...] + entries[..<next])
        return ordered.map { entry in
            let repeats = entry.repeats > 1 ? " (x\(entry.repeats), last \(timestamp(entry.lastTime)))" : ""
            return "\(timestamp(entry.time)) \(entry.text)\(repeats)"
        }
    }
}

extension UIWindow {
    // A shake reaches the window through the responder chain from whatever
    // has focus, so it works even when the screen on top draws nothing.
    open override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        if motion == .motionShake {
            ShakeDiagnostics.deviceDidShake(in: self)
        }
        super.motionEnded(motion, with: event)
    }
}

struct ShakeDiagnosticsSheet: View {
    let report: String
    let close: () -> Void
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ScrollView([.vertical, .horizontal]) {
                Text(verbatim: report)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize()
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("shake-diagnostics-report")
            }
            .navigationTitle("Diagnostics")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", action: close)
                        .accessibilityIdentifier("shake-diagnostics-close")
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 6) {
                    Button {
                        UIPasteboard.general.string = report
                        copied = true
                    } label: {
                        Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .accessibilityIdentifier("shake-diagnostics-copy")
                    if copied {
                        Text("Copied \(report.count) characters to the clipboard")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("shake-diagnostics-copied")
                    }
                }
                .padding()
                .background(.bar)
            }
        }
        .modifier(HarklightAccentTint())
    }
}
