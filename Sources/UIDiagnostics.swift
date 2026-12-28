import AttentionDomain
import Observation
import SwiftUI

/// State capture for UI tests, active only with `--harklight-ui-diagnostics`.
/// It records navigation events and exposes current view and store state as
/// invisible accessibility text that a test can read at its failure point.
@MainActor @Observable
final class UIDiagnostics {
    static let shared = UIDiagnostics()

    @ObservationIgnored let enabled = ProcessInfo.processInfo.arguments.contains("--harklight-ui-diagnostics")
    private(set) var events: [String] = []
    @ObservationIgnored private var sequence = 0

    func record(_ event: @autoclosure () -> String) {
        guard enabled || ShakeDiagnostics.isActive else { return }
        let event = event()
        ShakeDiagnostics.record(event)
        guard enabled else { return }
        sequence += 1
        events.append("\(sequence) \(event)")
        if events.count > 30 { events.removeFirst(events.count - 30) }
    }

    var eventSummary: String { "events=[" + events.joined(separator: "; ") + "]" }

    static func describe(_ selection: InboxSelection?) -> String {
        switch selection {
        case let .request(key): "request:" + key.messageID.rawValue
        case let .sample(id): "sample:" + id
        case .fyis: "fyis"
        case .progress: "progress"
        case let .notificationPending(serial): "notification-pending:\(serial)"
        case nil: "nil"
        }
    }

    static func describe(_ key: RequestKey?) -> String {
        key.map { $0.messageID.rawValue } ?? "nil"
    }
}

struct UIDiagnosticsProbe: View {
    let identifier: String
    let summary: String

    var body: some View {
        Text(summary)
            .font(.system(size: 1))
            .foregroundStyle(.clear)
            .frame(width: 1, height: 1)
            .clipped()
            .allowsHitTesting(false)
            .accessibilityLabel(summary)
            .accessibilityIdentifier(identifier)
    }
}

extension View {
    /// Adds a diagnostics probe only when UI diagnostics are enabled.
    @ViewBuilder
    func uiDiagnostics(_ identifier: String, _ summary: @autoclosure () -> String) -> some View {
        if UIDiagnostics.shared.enabled {
            overlay(alignment: .topLeading) { UIDiagnosticsProbe(identifier: identifier, summary: summary()) }
        } else {
            self
        }
    }
}

extension LivePresentationStore {
    /// Cleanup, upload binding and composer readiness for one request.
    func uiDiagnosticSummary(for key: RequestKey, revision: UInt64) -> String {
        let thread = conversation(for: key)
        let draft = conversationDraft(for: key, revision: revision)
        let groups = (thread?.uploadGroups ?? [:]).values.sorted { $0.operationID.uuidString < $1.operationID.uuidString }
            .map { group in
                "op=\(group.operationID.uuidString.prefix(8)) rev=\(group.binding.revision) cleanup=\(group.cleanupID.map { String($0.uuidString.prefix(8)) } ?? "nil") originals=\(group.originals.map { $0.id.rawValue }) uploaded=\(group.uploaded.count)"
            }
        let cleanups = (thread?.uploadCleanups ?? [:]).values.sorted { $0.id.uuidString < $1.id.uuidString }
            .map { cleanup in
                let outcome: String = switch cleanup.outcome {
                case .pending: "pending"
                case .unknown: "unknown"
                case let .acknowledged(result): "acknowledged-\(result.state.rawValue)"
                }
                return "id=\(cleanup.id.uuidString.prefix(8)) rev=\(cleanup.binding.revision) ops=\(cleanup.uploadOperations.map { String($0.uuidString.prefix(8)) }) outcome=\(outcome)"
            }
        let files = draft.files.map { "\($0.id.rawValue):reselect=\(uploadNeedsReselection($0, for: key, revision: revision))" }
        return [
            "request=\(UIDiagnostics.describe(key)) revision=\(revision) currentRevision=\(thread.map { String($0.currentRevision) } ?? "nil")",
            "modelRevision=\(presentation.revision) turns=\(thread?.turns.count ?? 0) latestTurn=\(thread?.turns.last?.id.rawValue ?? "nil")",
            "readOnly=\(isReadOnly) local=\(isLocalExample) error=\(conversationError(for: key, revision: revision) ?? "nil")",
            "draft text=\(draft.text.rawValue.count) disposition=\(draft.disposition) files=\(files)",
            "pendingCleanup=\(hasPendingUploadCleanup(for: key, revision: revision)) unreadyUpload=\(hasUnreadyUploadReference(for: key, revision: revision)) abandoned=\(hasAbandonedDiscussion(for: key, revision: revision))",
            "groups=\(groups) cleanups=\(cleanups)",
            UIDiagnostics.shared.eventSummary,
        ].joined(separator: " | ")
    }
}

#if DEBUG
import HarklightNativeRelay

/// Only the isolated real-sign-in journey can hold its seeded reply response.
/// Authentication, the POST, and every feed/readback still use the real transport.
@MainActor @Observable
final class ChatReplyResponseTestControl {
    static let shared = ChatReplyResponseTestControl()
    private(set) var heldOperation = ""
    private(set) var heldEntry = ""
    /// Whether the held POST result named its own operation
    /// (`Entry.client_operation_id`). Servers that predate it omit the field.
    private(set) var heldNamesOperation = false
    @ObservationIgnored private var gate: ReplyResponseGate?
    @ObservationIgnored private var observation: Task<Void, Never>?

    func wrap(_ upstream: any ClientAPITransport) -> any ClientAPITransport {
        guard ProcessInfo.processInfo.arguments.contains("--harklight-test-real-sign-in") else { return upstream }
        guard ProcessInfo.processInfo.environment["HARKLIGHT_TEST_HELD_REPLY_PATH"] != nil ||
                ProcessInfo.processInfo.environment["HARKLIGHT_TEST_FAIL_SECOND_UPLOAD"] == "1" ||
                ProcessInfo.processInfo.environment["HARKLIGHT_TEST_HOLD_OLDER_ENTRIES_PATH"] != nil else { return upstream }
        let path = ProcessInfo.processInfo.environment["HARKLIGHT_TEST_HELD_REPLY_PATH"] ?? ""
        observation?.cancel()
        let gate = ReplyResponseGate(upstream: upstream, replyPath: path,
            beforeSend: ProcessInfo.processInfo.environment["HARKLIGHT_TEST_HOLD_REPLY_BEFORE_SEND"] == "1",
            olderEntriesPath: ProcessInfo.processInfo.environment["HARKLIGHT_TEST_HOLD_OLDER_ENTRIES_PATH"])
        self.gate = gate
        heldOperation = ""
        heldEntry = ""
        observation = Task { [weak self] in
            for await held in gate.held {
                guard !Task.isCancelled else { return }
                self?.heldOperation = held.operationID.uuidString
                self?.heldEntry = held.entryID
                self?.heldNamesOperation = held.namesOperation
            }
        }
        return gate
    }

    func release() {
        let gate = gate
        Task {
            await gate?.release()
            heldOperation = ""
            heldEntry = ""
            heldNamesOperation = false
        }
    }
}

/// A transport outage on just the second synthetic image. The first upload
/// and all allowed retries still go to the isolated Server unchanged.
@MainActor @Observable
final class ChatUploadTestFault {
    static let shared = ChatUploadTestFault()
    private(set) var firstConfirmed = false
    private(set) var secondBlocked = false
    private(set) var firstAttempts = 0
    var allowsSecond = false
    private(set) var uploadHeld = false
    var completedReplyAttempts: Set<String> = []
    @ObservationIgnored private var heldUpload: CheckedContinuation<Void, Never>?
    @ObservationIgnored private var didHoldUpload = false
    @ObservationIgnored private var keys: [UUID] = []
    @ObservationIgnored let seedsImages = ProcessInfo.processInfo.arguments.contains("--harklight-test-real-sign-in") &&
        (ProcessInfo.processInfo.environment["HARKLIGHT_TEST_SEED_IMAGES"] == "1" ||
         ProcessInfo.processInfo.environment["HARKLIGHT_TEST_FAIL_SECOND_UPLOAD"] == "1")
    @ObservationIgnored let enabled = ProcessInfo.processInfo.arguments.contains("--harklight-test-real-sign-in") &&
        ProcessInfo.processInfo.environment["HARKLIGHT_TEST_FAIL_SECOND_UPLOAD"] == "1"
    @ObservationIgnored fileprivate let holdsFirstUpload = ProcessInfo.processInfo.arguments.contains("--harklight-test-real-sign-in") &&
        ProcessInfo.processInfo.environment["HARKLIGHT_TEST_HOLD_FIRST_UPLOAD"] == "1"

    /// A delay, not a failed upload: after cancellation the test releases this
    /// request and checks that no reply can be committed from the retired intent.
    func holdUploadIfNeeded(_ request: APIRequest) async {
        guard holdsFirstUpload, !didHoldUpload, request.method == .post, request.path == "/v2/files" else { return }
        didHoldUpload = true
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                heldUpload = continuation
                uploadHeld = true
            }
        } onCancel: {
            Task { @MainActor in self.releaseUpload() }
        }
    }

    func releaseUpload() {
        let pending = heldUpload
        heldUpload = nil
        uploadHeld = false
        pending?.resume()
    }

    func rejects(_ request: APIRequest) -> Bool {
        guard enabled, request.method == .post, request.path == "/v2/files",
              let key = request.idempotencyKey else { return false }
        if !keys.contains(key) { keys.append(key) }
        if keys.first == key { firstAttempts += 1 }
        if keys.count > 1, keys[1] == key, !allowsSecond { secondBlocked = true; return true }
        return false
    }

    func confirmed(_ request: APIRequest, _ response: APIResponse) {
        guard enabled, request.method == .post, request.path == "/v2/files",
              request.idempotencyKey == keys.first, (200..<300).contains(response.status) else { return }
        firstConfirmed = true
    }
}

private struct ChatReplyResponseTestControls: View {
    private let control = ChatReplyResponseTestControl.shared
    private let upload = ChatUploadTestFault.shared
    var body: some View {
        VStack(spacing: 8) {
        if upload.holdsFirstUpload {
            ForEach(upload.completedReplyAttempts.sorted(), id: \.self) { attempt in
                UIDiagnosticsProbe(identifier: "chat-test-completed-reply-attempt-" + attempt,
                                   summary: attempt)
            }
            .onReceive(NotificationCenter.default.publisher(
                for: Notification.Name("HarklightTestQueuedReplyAttemptCompleted")).receive(on: DispatchQueue.main)) { notification in
                if let result = notification.object as? String {
                    upload.completedReplyAttempts.insert(result)
                }
            }
        }
        if upload.uploadHeld {
            Button("Release test upload") { upload.releaseUpload() }
                .accessibilityIdentifier("chat-test-release-upload")
                .buttonStyle(.bordered).frame(minHeight: 44)
        }
        if upload.enabled, upload.secondBlocked {
            Button("Allow test upload") { upload.allowsSecond = true }
                .accessibilityIdentifier("chat-test-allow-upload")
                .accessibilityValue("firstConfirmed=\(upload.firstConfirmed);firstAttempts=\(upload.firstAttempts);allowed=\(upload.allowsSecond)")
                .buttonStyle(.bordered).frame(minHeight: 44)
        }
        if !control.heldEntry.isEmpty {
            Button("Release test response") { control.release() }
                .accessibilityIdentifier("chat-test-release-response")
                .accessibilityValue(control.heldOperation + "|" + control.heldEntry)
                .buttonStyle(.bordered).frame(minHeight: 44)
            if control.heldNamesOperation {
                UIDiagnosticsProbe(identifier: "chat-test-held-response-names-operation", summary: control.heldOperation)
            }
        }
        }
    }
}

/// Fixture-only. Wrap an already authenticated transport in the iOS test runner.
final class ReplyResponseGate: ClientAPITransport {
    struct Held: Sendable {
        let operationID: UUID
        let entryID: String
        var namesOperation = false
    }

    let held: AsyncStream<Held>
    private let upstream: any ClientAPITransport
    private let replyPath: String
    private let beforeSend: Bool
    private let olderEntriesPath: String?
    private let gate: Gate

    init(upstream: any ClientAPITransport, replyPath: String, beforeSend: Bool = false,
         olderEntriesPath: String? = nil) {
        let signal = AsyncStream<Held>.makeStream(bufferingPolicy: .bufferingNewest(1))
        self.held = signal.stream
        self.upstream = upstream
        self.replyPath = replyPath
        self.beforeSend = beforeSend
        self.olderEntriesPath = olderEntriesPath
        self.gate = Gate(signal: signal.continuation)
    }

    func send(_ request: APIRequest) async throws -> APIResponse {
        await ChatUploadTestFault.shared.holdUploadIfNeeded(request)
        try Task.checkCancellation()
        if await ChatUploadTestFault.shared.rejects(request) {
            throw APIError(status: 500, token: .internalError, retryable: false, requestID: nil)
        }
        if beforeSend, request.method == .post, request.path == replyPath, let key = request.idempotencyKey {
            // The real outbox already handed off; no Server entry or feed can
            // replace the pending card before this assertion boundary.
            await gate.parkFirst(Held(operationID: key, entryID: "before-send"))
            try Task.checkCancellation()
        }
        let response = try await upstream.send(request)
        if request.method == .get, request.path == olderEntriesPath,
           request.query["before"] != nil, response.status == 200 {
            let readID = UUID()
            await withTaskCancellationHandler {
                await gate.parkOlderRead(readID)
            } onCancel: {
                Task { await self.gate.cancelOlderRead(readID) }
            }
            try Task.checkCancellation()
        }
        await ChatUploadTestFault.shared.confirmed(request, response)
        if !beforeSend, request.method == .post,
           request.path == replyPath,
           let key = request.idempotencyKey,
           response.status == 200,
           !response.replayed,
           let body = try? JSONDecoder().decode(CommittedReply.self, from: response.body),
           body.entry.client_operation_id.map({ UUID(uuidString: $0) == key }) ?? true {
            // The result answers this request's own key. A Server that echoes
            // the operation must echo this one; an older Server omits it.
            await gate.parkFirst(Held(operationID: key, entryID: body.entry.entry_id,
                                      namesOperation: body.entry.client_operation_id != nil))
        }
        return response
    }

    func release() async { await gate.release() }

    func close() {
        upstream.close()
        Task { await gate.release() }
        Task { @MainActor in ChatUploadTestFault.shared.releaseUpload() }
    }

    func download(_ request: APIRequest, to destination: URL) async throws -> APIResponse {
        try await upstream.download(request, to: destination)
    }

    func changeFeed(after: Rev) -> AsyncThrowingStream<FeedEvent, any Error> {
        upstream.changeFeed(after: after)
    }

    func changeBatch(after: Rev) async throws -> FeedBatch {
        try await upstream.changeBatch(after: after)
    }

    func changeFeed(after: Rev, continuation: String) -> AsyncThrowingStream<FeedEvent, any Error> {
        upstream.changeFeed(after: after, continuation: continuation)
    }

    func changeBatch(after: Rev, continuation: String) async throws -> FeedBatch {
        try await upstream.changeBatch(after: after, continuation: continuation)
    }

    func changeFeed(after: Rev, continuation: String?, progressKind: Bool)
        -> AsyncThrowingStream<FeedEvent, any Error> {
        upstream.changeFeed(after: after, continuation: continuation, progressKind: progressKind)
    }

    func changeBatch(after: Rev, continuation: String?, progressKind: Bool) async throws -> FeedBatch {
        try await upstream.changeBatch(after: after, continuation: continuation, progressKind: progressKind)
    }

    private struct CommittedReply: Decodable {
        struct Entry: Decodable {
            let entry_id: String
            let client_operation_id: String?
        }
        let entry: Entry
    }

    private actor Gate {
        let signal: AsyncStream<Held>.Continuation
        var consumed = false
        var releaseResponse: CheckedContinuation<Void, Never>?
        var olderReadsReleased = false
        var olderReads: [UUID: CheckedContinuation<Void, Never>] = [:]
        var canceledOlderReads: Set<UUID> = []

        init(signal: AsyncStream<Held>.Continuation) { self.signal = signal }

        func parkFirst(_ held: Held) async {
            guard !consumed else { return }
            consumed = true
            await withCheckedContinuation { waiter in
                releaseResponse = waiter
                signal.yield(held)
                signal.finish()
            }
        }

        // Every overlapping history read stays behind the same explicit
        // fixture boundary. Canceling one view task cannot release another.
        func parkOlderRead(_ id: UUID) async {
            guard !olderReadsReleased, !Task.isCancelled,
                  !canceledOlderReads.contains(id) else { return }
            await withCheckedContinuation { waiter in
                olderReads[id] = waiter
                signal.yield(Held(operationID: id, entryID: "older-page"))
            }
        }

        func cancelOlderRead(_ id: UUID) {
            canceledOlderReads.insert(id)
            olderReads.removeValue(forKey: id)?.resume()
        }

        func release() {
            olderReadsReleased = true
            let waiters = olderReads.values
            olderReads.removeAll()
            for waiter in waiters { waiter.resume() }
            consumed = true
            signal.finish()
            releaseResponse?.resume()
            releaseResponse = nil
        }
    }
}

#endif

extension View {
    @ViewBuilder
    func chatReplyResponseTestControls(historyLoaded: Bool = false, turnCount: Int = 0) -> some View {
#if DEBUG
        // Keep fixture controls away from the native sheet grabber/cutout.
        // Overlaying the center changes no production layout or card frame.
        overlay(alignment: .center) {
            VStack {
                ChatReplyResponseTestControls()
                if ProcessInfo.processInfo.arguments.contains("--harklight-test-real-sign-in"),
                   ProcessInfo.processInfo.environment["HARKLIGHT_TEST_HOLD_OLDER_ENTRIES_PATH"] != nil {
                    UIDiagnosticsProbe(identifier: "chat-test-history-state",
                        summary: "loaded=\(historyLoaded);turns=\(turnCount)")
                }
            }
        }
#else
        self
#endif
    }
}
