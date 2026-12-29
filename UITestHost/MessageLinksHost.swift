import AttentionDomain
import CryptoKit
import HarklightNativeRelay
import ObjectiveC
import SwiftUI
import UIKit

/// Shows one sent text at a time on a real message surface and records the
/// address each tap asks the system to open, instead of leaving the app.
/// With `--message-links-open`, taps reach the system as they do in the app.
@MainActor
struct MessageLinksHost: View {
    private let surface = ProcessInfo.processInfo.environment["MESSAGE_LINKS_SURFACE"] ?? "request"
    private let opensLinks = ProcessInfo.processInfo.arguments.contains("--message-links-open")
    private let texts: [String]
    @State private var index = 0
    @State private var fixture: MessageLinksFixture
    @State private var samples = SampleLibrary()
    @State private var opened = OpenedAddresses.shared

    init() {
        do {
            let data = Data((ProcessInfo.processInfo.environment["MESSAGE_LINKS_TEXTS"] ?? "[]").utf8)
            texts = try JSONDecoder().decode([String].self, from: data)
            _fixture = State(initialValue: try MessageLinksFixture(text: texts[0]))
        } catch { preconditionFailure("Cannot prepare message link examples: \(error)") }
        if !opensLinks {
            OpenedAddresses.recordInsteadOfOpening()
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Next example") {
                    do {
                        fixture = try MessageLinksFixture(text: texts[index + 1])
                        opened.values = []
                        index += 1
                    } catch { preconditionFailure("Cannot show the next example: \(error)") }
                }
                .accessibilityIdentifier("message-links-next")
                .disabled(index + 1 >= texts.count)
                if ProcessInfo.processInfo.environment["MESSAGE_HTML"] != nil {
                    // Revises every message in place: the HTML becomes
                    // MESSAGE_HTML_REVISED, or is cleared when that is absent.
                    Button("Revise HTML") {
                        do { try fixture.revise(html: ProcessInfo.processInfo.environment["MESSAGE_HTML_REVISED"]) }
                        catch { preconditionFailure("Cannot revise the examples: \(error)") }
                    }
                    .accessibilityIdentifier("message-html-revise")
                }
                Spacer()
                Text("\(index)").accessibilityIdentifier("message-links-index")
                Text("Opened")
                    .accessibilityIdentifier("message-links-opened")
                    .accessibilityValue(opened.values.joined(separator: "\n"))
            }
            .font(.caption)
            .padding(.horizontal)
            content.id(index)
                .modifier(HarklightAccentTint())
                .task(id: index) { if !opensLinks { await opened.recordTextViewLinks() } }
        }
    }

    @ViewBuilder private var content: some View {
        let store = fixture.store
        switch surface {
        case "chat":
            ConversationPanel(store: store, key: fixture.key("request"), sender: "Example agent",
                              title: "Example request")
        case "revision":
            RevisionFileReadHost(request: store.request(for: fixture.key("request"))!, store: store)
        case "history":
            NavigationStack {
                HistoricalAnswerDraftView(request: store.request(for: fixture.key("request"))!, store: store)
            }
        case "inbox":
            LiveContentView(store: store, samples: samples)
        case "progress":
            NavigationStack {
                let request = store.request(for: fixture.key("progress"))!
                ProgressMessageDetail(request: request, progress: request.messageProgress!,
                                      store: store, context: .standalone)
            }
        default:
            NavigationStack {
                LiveRequestDetail(request: store.request(for: fixture.key(surface))!, store: store)
            }
        }
    }
}

@MainActor
private final class MessageLinksFixture {
    let store: LivePresentationStore
    private let context: ProfileContext
    private let domain: ClientRepository
    private var model: ServerModelV2Store
    private var messages: [(String, [String: Any])] = []

    init(text: String) throws {
        context = ProfileContext(identity: ProfileIdentity(trustedRelayAuthority: ExactText("local-test"),
            personID: ExactText("local-reader-\(UUID().uuidString)"), deviceID: ExactText("local-device")),
            transportMode: .relay)
        let domain = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        self.domain = domain
        var model = ServerModelV2Store(fileURL: nil)
        let fileMode = ProcessInfo.processInfo.environment["MESSAGE_FILES_ENABLED"]
        var files: [[String: Any]] = []
        var retainedDraftFiles: [ConversationFile] = []
        if fileMode != nil {
            let picture = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 80)).image { renderer in
                UIColor.systemBlue.setFill()
                renderer.fill(CGRect(x: 0, y: 0, width: 120, height: 80))
            }.pngData()!
            let document = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 240, height: 320)).pdfData { renderer in
                renderer.beginPage()
                ("File placement guide" as NSString).draw(at: CGPoint(x: 20, y: 20), withAttributes: nil)
            }
            let storage = try ConversationFileStorage(identity: context.identity)
            for (id, name, type, bytes) in [
                ("file-doc", "Guide.pdf", "application/pdf", document),
                ("file-image", "Photo.png", "image/png", picture)
            ] {
                let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
                files.append(["file_id": id, "name": name, "size": bytes.count,
                    "sha256": digest, "content_type": type])
                let file = ConversationFile(id: ExactText(id), name: ExactText(name),
                    byteCount: UInt64(bytes.count), sha256: ExactText(digest),
                    content: .v2Download(FileDownloadID(ExactText(id)), contentType: type))
                try bytes.write(to: storage.previewDestination(for: file))
                retainedDraftFiles.append(ConversationFile(id: file.id, name: file.name,
                    byteCount: file.byteCount, sha256: file.sha256,
                    content: .localFile(ExactText("Downloads/\(digest)/\(name)"))))
            }
        }
        var messages: [String: [String: Any]] = [
            "request": ["title": "Example request", "body": text, "answer_ui": [
                "schema": "attention-client.actions/1", "actions": [["id": "reply", "label": "Reply", "kind": "text"]]]],
            "fyi": ["title": "Example FYI", "message_type": "fyi", "body": text],
            "progress": ["title": "Example Progress", "message_type": "progress", "body": text, "progress": [
                "updated_at": "2026-12-19T10:00:00Z", "percent": 40, "stage": "coding", "note": text,
                "segments": [["stage": "coding", "width": 40, "note": text, "reported_percent": 40, "delta": 40]]]],
        ]
        if let html = ProcessInfo.processInfo.environment["MESSAGE_HTML"] {
            for id in messages.keys { messages[id]?["html"] = html }
            // The note stays text; keep it apart from the body the HTML replaces.
            messages["progress"]?["progress"] = ["updated_at": "2026-12-19T10:00:00Z", "percent": 40,
                "stage": "coding", "note": "Progress note",
                "segments": [["stage": "coding", "width": 40, "note": "Progress note",
                              "reported_percent": 40, "delta": 40]]]
        }
        let ordered = messages.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
        self.messages = ordered
        for (index, (id, message)) in ordered.enumerated() {
            let rev = UInt64(index + 1)
            let item: [String: Any] = ["item_id": id, "rev": rev, "sender": "example", "request_revision": 1,
                "message": message, "files": files + (fileMode == nil ? [] : [
                    ["file_id": "inherited-form-file", "name": "Old-form.pdf", "size": 1, "sha256": String(repeating: "0", count: 64)]
                ]), "seen": false,
                "chat": ["started": id == "request", "available": true],
                "rank": ["key": id, "section": "current"]]
            try model.apply([.init(rev: rev, kind: "item",
                                   data: JSONSerialization.data(withJSONObject: item))], cursor: rev)
        }
        // An opened message reads its chat as a page.
        var entries = ["person", "origin"].enumerated().map { position, author -> [String: Any] in
            ["entry_id": "entry-\(author)", "item_id": "request", "rev": position + 5, "position": position + 2,
             "kind": "reply", "author": author, "request_revision": 1, "text": text, "files": files.reversed().map { $0 }]
        }
        entries.insert(["entry_id": "revision-1", "item_id": "request", "rev": 4, "position": 1,
            "kind": "revision", "author": "origin", "request_revision": 1, "files": files], at: 0)
        try model.apply(APIEntriesPage(json: Self.json(["rev": 6, "entries": entries, "older": false])),
                        of: ExactText("request"))
        for itemID in ["progress", "fyi"] {
            let entry: [String: Any] = ["entry_id": itemID + "-revision", "item_id": itemID,
                "rev": 4, "position": 1, "kind": "revision", "author": "origin", "request_revision": 1, "files": files]
            try model.apply(APIEntriesPage(json: Self.json(["rev": 6, "entries": [entry], "older": false])),
                of: ExactText(itemID))
        }
        try domain.restoreCachedServerState(
            ServerModelV2Projection.cachedState(model.snapshot, identity: context.identity), context: context)
        if ProcessInfo.processInfo.environment["MESSAGE_FILES_DRAFT"] == "true" {
            let requestKey = RequestKey(accountScope: context.identity.personID, senderID: ExactText("example"),
                                        messageID: ExactText("request"))
            try domain.saveConversationDraft(ConversationDraft(
                binding: ConversationBinding(request: requestKey, revision: 1),
                text: ExactText("Draft kept"), files: retainedDraftFiles), context: context)
        }
        if ProcessInfo.processInfo.environment["MESSAGE_FILES_REFUSED"] == "true" {
            let requestKey = RequestKey(accountScope: context.identity.personID, senderID: ExactText("example"),
                                        messageID: ExactText("request"))
            let binding = ConversationBinding(request: requestKey, revision: 1)
            try domain.saveConversationDraft(ConversationDraft(binding: binding,
                text: ExactText("[Guide](attachment:1)"), files: [retainedDraftFiles[0]]), context: context)
            let queued = try domain.queueChatMessage(binding, context: context)
            try domain.recordQueuedChatMessage(queued.operationID!, in: requestKey,
                disposition: .rejected(ExactText("storage_quota_exceeded")), context: context)
            try domain.saveConversationDraft(ConversationDraft(binding: binding,
                text: ExactText("[Photo](attachment:1)"), files: [retainedDraftFiles[1]]), context: context)
        }
        let flags = RemoteFeatureFlags()
        let connectionID = UUID()
        flags.connect(context: context, connectionID: connectionID)
        if let fileMode {
            flags.replace(RemoteFeatureFlagSnapshot(field: .object([
                JSONMember("message_files", .bool(fileMode == "true"))
            ])), connectionID: connectionID)
        }
        self.model = model
        store = try LivePresentationStore(store: domain, context: context, featureFlags: flags)
    }

    /// Sends version 2 of every message with `html` replaced, or cleared when nil.
    func revise(html: String?) throws {
        for (index, (id, message)) in messages.enumerated() {
            var revised = message
            revised["html"] = html
            let rev = UInt64(100 + index)
            let item: [String: Any] = ["item_id": id, "rev": rev, "sender": "example", "request_revision": 2,
                "message": revised, "files": [], "seen": false,
                "chat": ["started": id == "request", "available": true],
                "rank": ["key": id, "section": "current"]]
            try model.apply([.init(rev: rev, kind: "item",
                                   data: JSONSerialization.data(withJSONObject: item))], cursor: rev)
        }
        try domain.restoreCachedServerState(
            ServerModelV2Projection.cachedState(model.snapshot, identity: context.identity), context: context)
        try store.refreshFromDurableStore()
    }

    func key(_ id: String) -> RequestKey {
        RequestKey(accountScope: context.identity.personID, senderID: ExactText("example"), messageID: ExactText(id))
    }

    private static func json(_ value: [String: Any]) throws -> JSONValue {
        try JSONValue.parse(JSONSerialization.data(withJSONObject: value))
    }
}

@MainActor
@Observable
private final class OpenedAddresses: NSObject, UITextViewDelegate {
    static let shared = OpenedAddresses()
    var values: [String] = []

    /// SwiftUI text opens links through the application.
    static func recordInsteadOfOpening() {
        let selector = NSSelectorFromString("openURL:options:completionHandler:")
        guard let method = class_getInstanceMethod(UIApplication.self, selector) else {
            preconditionFailure("UIApplication has no open method.")
        }
        let record: @convention(block) (AnyObject, NSURL, AnyObject?, AnyObject?) -> Void = { _, url, _, _ in
            let address = url.absoluteString ?? ""
            MainActor.assumeIsolated { shared.values.append(address) }
        }
        method_setImplementation(method, imp_implementationWithBlock(record))
    }

    /// A message body is a UIKit text view, which hands a tapped link to its
    /// delegate before opening it.
    func recordTextViewLinks() async {
        while !Task.isCancelled {
            for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
                scene.windows.forEach(adoptBodies)
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    private func adoptBodies(in view: UIView) {
        if let body = view as? UITextView, !body.isEditable, body.delegate == nil { body.delegate = self }
        view.subviews.forEach(adoptBodies)
    }

    func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem,
                  defaultAction: UIAction) -> UIAction? {
        guard case let .link(url) = textItem.content else { return defaultAction }
        return UIAction { _ in self.values.append(url.absoluteString) }
    }
}


@MainActor
private struct RevisionFileReadHost: View {
    let request: PresentedRequest
    let store: LivePresentationStore
    @State private var reads = 0
    @State private var gate = RevisionReadGate()
    @State private var nextGate = RevisionReadGate()
    @State private var nextRevision = false
    var body: some View {
        ScrollView {
            Button("Complete failed revision read") { gate.release() }
                .accessibilityIdentifier("complete-revision-read")
            Button("Show another revision") { nextRevision = true }
                .accessibilityIdentifier("switch-revision")
            Button("Complete next revision read") { nextGate.release() }
                .accessibilityIdentifier("complete-next-revision-read")
            RevisionMessageBody(text: request.body!.rawValue, key: request.key,
                revision: nextRevision ? request.requestRevision + 1 : request.requestRevision, enabled: true,
                loadFiles: {
                    let loadingNext = nextRevision
                    if loadingNext { await nextGate.wait() }
                    reads += 1
                    if reads == 1 {
                        await gate.wait()
                        throw URLError(.networkConnectionLost)
                    }
                    let files = try await store.messageBodyFiles(for: request.key, revision: request.requestRevision)
                    return loadingNext ? Array(files.reversed()) : files
                },
                previewFile: { file in try await store.prepareConversationPreview(file, for: request.key, revision: request.requestRevision) },
                legacyFiles: request.deliveredFiles)
                .padding()
        }
        .onDisappear { gate.release(); nextGate.release() }
    }
}


@MainActor
private final class RevisionReadGate {
    private var continuation: CheckedContinuation<Void, Never>?
    func wait() async { await withCheckedContinuation { continuation = $0 } }
    func release() { continuation?.resume(); continuation = nil }
}
