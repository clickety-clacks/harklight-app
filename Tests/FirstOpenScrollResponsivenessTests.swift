import AttentionDomain
import CryptoKit
import Foundation
import HarklightNativeRelay
import XCTest
@testable import Harklight

private final class DelayedUserDefaults: UserDefaults, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]
    private var nextWriteDelay: TimeInterval?
    private var writeCount = 0
    private var delayedWriteWasOnMainThread: Bool?

    override func data(forKey defaultName: String) -> Data? {
        lock.withLock { values[defaultName] }
    }

    override func set(_ value: Any?, forKey defaultName: String) {
        let delay = lock.withLock {
            let delay = nextWriteDelay
            nextWriteDelay = nil
            if delay != nil { delayedWriteWasOnMainThread = Thread.isMainThread }
            return delay
        }
        if let delay { Thread.sleep(forTimeInterval: delay) }
        lock.withLock {
            values[defaultName] = value as? Data
            writeCount += 1
        }
    }

    func delayNextWrite(by interval: TimeInterval) {
        lock.withLock { nextWriteDelay = interval }
    }

    var writes: Int { lock.withLock { writeCount } }
    var delayedWriteThreadWasMain: Bool? { lock.withLock { delayedWriteWasOnMainThread } }
}

private final class DelayedAttentionPersistence: PendingActionPersistence, @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    private var nextWriteDelay: TimeInterval?
    private var writeCount = 0
    private var delayedWriteWasOnMainThread: Bool?
    private var delayedWriteDidStart = false

    func load(identity: ProfileIdentity) throws -> Data? { lock.withLock { data } }

    func commit(_ data: Data, identity: ProfileIdentity) throws {
        let delay = lock.withLock {
            let delay = nextWriteDelay
            nextWriteDelay = nil
            if delay != nil {
                delayedWriteWasOnMainThread = Thread.isMainThread
                delayedWriteDidStart = true
            }
            return delay
        }
        if let delay { Thread.sleep(forTimeInterval: delay) }
        lock.withLock {
            self.data = data
            writeCount += 1
        }
    }

    func delayNextWrite(by interval: TimeInterval) {
        lock.withLock {
            nextWriteDelay = interval
            delayedWriteDidStart = false
        }
    }

    var writes: Int { lock.withLock { writeCount } }
    var delayedWriteThreadWasMain: Bool? { lock.withLock { delayedWriteWasOnMainThread } }
    var hasDelayedWriteStarted: Bool { lock.withLock { delayedWriteDidStart } }
}

@MainActor
final class FirstOpenScrollResponsivenessTests: XCTestCase {
    // Send, an attachment change or leaving Chat saves at once. A pause save
    // still being written must never replace that newer text.
    func testImmediateChatSaveWinsOverPauseSavesInFlight() async throws {
        let (domain, persistence, context, request) = try makeChatDomain(person: "chat-order")
        let store = try LivePresentationStore(store: domain, context: context,
            replyItemAreaDefaults: DelayedUserDefaults())
        persistence.delayNextWrite(by: 0.2)
        let first = Task { await store.saveConversationTextInBackground(
            for: request, revision: 1, text: "Hel") }
        await waitUntil { persistence.hasDelayedWriteStarted }
        let second = Task { await store.saveConversationTextInBackground(
            for: request, revision: 1, text: "Hello") }
        await Task.yield()

        XCTAssertTrue(store.updateConversation(for: request, revision: 1, text: "Hello there"))
        _ = await first.value
        _ = await second.value

        XCTAssertEqual(try domain.conversationSnapshot(context: context).threads[request]?.drafts[1]?.text,
                       ExactText("Hello there"), "The newest text is the saved draft.")
        XCTAssertEqual(store.conversationDraft(for: request, revision: 1).text, ExactText("Hello there"))
        XCTAssertNil(store.conversationError(for: request, revision: 1))
    }

    func testQuotaEditIncludesDirtyComposerAndFencesDebounceBeforeReservation() async throws {
        let (domain, _, context, request) = try makeChatDomain(person: "quota-edit-dirty")
        let binding = ConversationBinding(request: request, revision: 1)
        let bytes = Data("file".utf8)
        let digest = ExactText(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined())
        let first = ConversationFile(id: ExactText("guide"), name: ExactText("Guide.txt"),
            byteCount: UInt64(bytes.count), sha256: digest, content: .inline(bytes))
        let second = ConversationFile(id: ExactText("photo"), name: ExactText("Photo.txt"),
            byteCount: UInt64(bytes.count), sha256: digest, content: .inline(bytes))
        try domain.saveConversationDraft(ConversationDraft(binding: binding,
            text: ExactText("[Guide](attachment:1)"), files: [first]), context: context)
        let queued = try domain.queueChatMessage(binding, context: context)
        let operation = try XCTUnwrap(queued.operationID)
        try domain.recordQueuedChatMessage(operation, in: request,
            disposition: .rejected(ExactText("storage_quota_exceeded")), context: context)
        try domain.saveConversationDraft(ConversationDraft(binding: binding,
            text: ExactText("Saved before typing"), files: [second]), context: context)
        let flags = RemoteFeatureFlags()
        let connection = UUID()
        flags.connect(context: context, connectionID: connection)
        flags.replace(RemoteFeatureFlagSnapshot(field: .object([JSONMember("message_files", .bool(true))])),
            connectionID: connection)
        let store = try LivePresentationStore(store: domain, context: context, featureFlags: flags)
        let session = ConversationComposerTextSession()
        session.stagedBinding = binding
        session.stagedIdentity = context.identity
        session.savedText = "Saved before typing"
        session.stagedText = "[Current dirty](attachment:1)"
        let pause = ComposerTypingPauseGate()
        let delayed = Task {
            await pause.wait()
            await session.persistAfterTypingPause(in: store)
        }
        session.textSaveTask = delayed
        await waitUntil { pause.isWaiting }
        XCTAssertTrue(session.editQueuedMessage(operation, in: store, for: request))
        let expected = "[Guide](attachment:1)\n\n[Current dirty](attachment:2)"
        XCTAssertEqual(session.stagedText, expected)
        XCTAssertEqual(session.savedText, expected)
        pause.release()
        await delayed.value
        let draft = try XCTUnwrap(domain.conversationSnapshot(context: context).threads[request]?.drafts[1])
        XCTAssertEqual(draft.text.rawValue, expected)
        XCTAssertEqual(draft.files.map(\.id), [first.id, second.id])
        XCTAssertTrue(try domain.queuedChatMessages(context: context).isEmpty)
        XCTAssertEqual(session.stagedText, expected)
        XCTAssertNil(session.textSaveTask)
    }

    // Saved "A", a pause save of "AB" still writing, undo back to "A", Send:
    // the immediate save must write "A" and the pause save must not land.
    func testImmediateSaveAfterUndoWinsOverPauseSaveInFlight() async throws {
        let (domain, persistence, context, request) = try makeChatDomain(person: "chat-undo")
        let store = try LivePresentationStore(store: domain, context: context,
            replyItemAreaDefaults: DelayedUserDefaults())
        let session = ConversationComposerTextSession()
        session.stagedBinding = ConversationBinding(request: request, revision: 1)
        session.stagedText = "A"
        XCTAssertTrue(session.persist(in: store))
        session.stagedText = "AB"
        persistence.delayNextWrite(by: 0.3)
        let pause = Task { await session.persistAfterTypingPause(in: store) }
        await waitUntil { persistence.hasDelayedWriteStarted }
        session.stagedText = "A"

        XCTAssertTrue(session.persist(in: store))
        await pause.value

        XCTAssertEqual(try domain.conversationSnapshot(context: context).threads[request]?.drafts[1]?.text,
                       ExactText("A"), "The text on screen at Send is the saved draft.")
        XCTAssertEqual(store.conversationDraft(for: request, revision: 1).text, ExactText("A"))
        XCTAssertEqual(session.savedText, "A")
    }

    // Empty, type, clear, leave Chat: the cleared text must not come back.
    func testLeavingAfterClearingWinsOverPauseSaveInFlight() async throws {
        let (domain, persistence, context, request) = try makeChatDomain(person: "chat-clear")
        let store = try LivePresentationStore(store: domain, context: context,
            replyItemAreaDefaults: DelayedUserDefaults())
        let session = ConversationComposerTextSession()
        session.stagedBinding = ConversationBinding(request: request, revision: 1)
        session.stagedText = "Never mind"
        persistence.delayNextWrite(by: 0.3)
        let pause = Task { await session.persistAfterTypingPause(in: store) }
        await waitUntil { persistence.hasDelayedWriteStarted }
        session.stagedText = ""

        XCTAssertTrue(session.persist(in: store))
        await pause.value

        XCTAssertEqual(try domain.conversationSnapshot(context: context).threads[request]?.drafts[1]?.text ?? ExactText(""),
                       ExactText(""), "Cleared text stays cleared.")
        XCTAssertEqual(store.conversationDraft(for: request, revision: 1).text, ExactText(""))
    }

    // Saved "A", a slow pause save of "AB", undo to "A", then another pause
    // (no Send): the second pause save must still run, so "A" ends up saved.
    func testPauseAfterUndoStillSavesWhileAnEarlierPauseSaveIsWriting() async throws {
        let (domain, persistence, context, request) = try makeChatDomain(person: "chat-undo-pause")
        let store = try LivePresentationStore(store: domain, context: context,
            replyItemAreaDefaults: DelayedUserDefaults())
        let session = ConversationComposerTextSession()
        session.stagedBinding = ConversationBinding(request: request, revision: 1)
        session.stagedText = "A"
        XCTAssertTrue(session.persist(in: store))
        session.stagedText = "AB"
        persistence.delayNextWrite(by: 0.3)
        let slow = Task { await session.persistAfterTypingPause(in: store) }
        await waitUntil { persistence.hasDelayedWriteStarted }
        session.stagedText = "A"

        await session.persistAfterTypingPause(in: store)
        await slow.value

        XCTAssertEqual(try domain.conversationSnapshot(context: context).threads[request]?.drafts[1]?.text,
                       ExactText("A"), "The text on screen after the last pause is the saved draft.")
        XCTAssertEqual(session.savedText, "A")
    }

    // Adding an attachment while a pause save is writing must keep that
    // saved text: the attachment change builds on it, not on older text.
    func testAttachmentAddedDuringPauseSaveKeepsTheSavedText() async throws {
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
            personID: ExactText("chat-attach"), deviceID: ExactText("device"))
        let context = ProfileContext(identity: identity, transportMode: .fixture)
        let persistence = DelayedAttentionPersistence()
        // Durable drafts keep attachments as account-owned local files.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = try ConversationFileStorage(identity: identity, root: root)
        let domain = try ClientRepository(context: context, persistence: persistence,
            conversationFileReferences: storage)
        let request = RequestKey(accountScope: identity.personID,
            senderID: ExactText("sender"), messageID: ExactText("attach"))
        let binding = ConversationBinding(request: request, revision: 1)
        try domain.applyConversation(ConversationEvent(sequence: 1, binding: binding,
            fact: .request(sessionHandle: ExactText("session"), payload: .null)), context: context)
        try domain.finishConversationReplay(at: 1, chatReadPositions: [], context: context)
        let store = try LivePresentationStore(localFixtureStore: domain, context: context)
        XCTAssertTrue(store.updateConversation(for: request, revision: 1, text: "A"))
        let bytes = Data([1, 2, 3])
        let file = ConversationFile(id: ExactText("photo"), name: ExactText("photo.bin"), byteCount: 3,
            sha256: ExactText(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()),
            content: .inline(bytes))

        persistence.delayNextWrite(by: 0.3)
        let pause = Task { await store.saveConversationTextInBackground(for: request, revision: 1, text: "AB") }
        await waitUntil { persistence.hasDelayedWriteStarted }
        XCTAssertTrue(store.updateConversation(for: request, revision: 1, appendingFile: file))
        _ = await pause.value

        let draft = try XCTUnwrap(domain.conversationSnapshot(context: context).threads[request]?.drafts[1])
        XCTAssertEqual(draft.text, ExactText("AB"), "The text saved during the attachment change is kept.")
        XCTAssertEqual(draft.files.map(\.id), [ExactText("photo")], "The attachment is kept with the text.")
        XCTAssertEqual(store.conversationDraft(for: request, revision: 1).files.map(\.id), [ExactText("photo")])
    }

    // Pause-save text, then Send: the sent text must not come back in the
    // composer, and a pause save still writing must not write it back.
    func testSendingConsumesPauseSavedTextForGood() async throws {
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
            personID: ExactText("chat-send"), deviceID: ExactText("device"))
        let context = ProfileContext(identity: identity, transportMode: .fixture)
        let persistence = DelayedAttentionPersistence()
        let domain = try ClientRepository(context: context, persistence: persistence)
        let request = RequestKey(accountScope: identity.personID,
            senderID: ExactText("sender"), messageID: ExactText("send"))
        let binding = ConversationBinding(request: request, revision: 1)
        try domain.applyConversation(ConversationEvent(sequence: 1, binding: binding,
            fact: .request(sessionHandle: ExactText("session"), payload: .null)), context: context)
        try domain.finishConversationReplay(at: 1, chatReadPositions: [], context: context)
        let store = try LivePresentationStore(localFixtureStore: domain, context: context)

        let firstSaved = await store.saveConversationTextInBackground(for: request, revision: 1, text: "Sent once")
        XCTAssertTrue(firstSaved)
        XCTAssertEqual(store.conversationDraft(for: request, revision: 1).text, ExactText("Sent once"))
        store.sendDiscussion(for: request, revision: 1)
        XCTAssertNil(store.conversationError(for: request, revision: 1))
        XCTAssertNotEqual(store.conversationDraft(for: request, revision: 1).text, ExactText("Sent once"),
                          "The sent text does not come back to the composer.")
        let sent = store.conversationThreads[request]?.turns.filter { $0.text == ExactText("Sent once") }.count
        XCTAssertEqual(sent, 1)

        // Send while one pause save is writing and a newer one waits its turn:
        // the writing one is sent, and the waiting one never refills the draft.
        persistence.delayNextWrite(by: 0.3)
        let writing = Task { await store.saveConversationTextInBackground(for: request, revision: 1, text: "Second") }
        await waitUntil { persistence.hasDelayedWriteStarted }
        let waiting = Task { await store.saveConversationTextInBackground(for: request, revision: 1, text: "Second, edited") }
        for _ in 0..<3 { await Task.yield() }
        store.sendDiscussion(for: request, revision: 1)
        _ = await writing.value
        let waitingSaved = await waiting.value
        XCTAssertFalse(waitingSaved, "A pause save queued behind Send is stale.")
        let stored = try domain.conversationSnapshot(context: context).threads[request]?.drafts[1]?.text
        XCTAssertNotEqual(stored, ExactText("Second, edited"), "A late pause save does not refill the sent draft.")
        XCTAssertNotEqual(store.conversationDraft(for: request, revision: 1).text, ExactText("Second, edited"))
        XCTAssertEqual(store.conversationThreads[request]?.turns.filter { $0.text == ExactText("Second") }.count, 1)
    }

    private func makeChatDomain(person: String, progress: Bool = false) throws
        -> (ClientRepository, DelayedAttentionPersistence, ProfileContext, RequestKey) {
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
            personID: ExactText(person), deviceID: ExactText("device"))
        let context = ProfileContext(identity: identity, transportMode: .relay)
        let persistence = DelayedAttentionPersistence()
        let domain = try ClientRepository(context: context, persistence: persistence)
        let request = RequestKey(accountScope: identity.personID,
            senderID: ExactText("sender"), messageID: ExactText("chat"))
        let content = progress
            ? #"{"title":"Conversation","message_type":"progress","answer_ui":{"schema":"attention-client.actions/1","actions":[{"id":"seen","label":"Seen","kind":"value","value":{"acknowledgment":"seen"}}]}}"#
            : #"{"title":"Conversation"}"#
        let payload = try JSONValue.parse(Data(content.utf8))
        try domain.apply(RelayEvent(sequence: 1, body: .delivery(
            StoredRequest(key: request, originalPayload: payload), .message)), context: context)
        let binding = ConversationBinding(request: request, revision: 1)
        try domain.applyConversation(ConversationEvent(sequence: 1, binding: binding,
            fact: .request(sessionHandle: ExactText("session"), payload: payload)), context: context)
        return (domain, persistence, context, request)
    }

    private func waitUntil(timeout: TimeInterval = 2, _ condition: @MainActor () -> Bool) async {
        for _ in 0..<Int(timeout * 200) {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Timed out waiting for the background persistence result.")
    }
}


@MainActor
private final class ComposerTypingPauseGate {
    private var continuation: CheckedContinuation<Void, Never>?
    var isWaiting: Bool { continuation != nil }
    func wait() async { await withCheckedContinuation { continuation = $0 } }
    func release() { continuation?.resume(); continuation = nil }
}
