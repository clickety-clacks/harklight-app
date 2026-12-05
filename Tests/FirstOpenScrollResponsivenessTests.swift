import AttentionDomain
import CryptoKit
import Foundation
import HarklightNativeRelay
import Observation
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

private final class RevisionLog: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [UInt64] = []
    func append(_ revision: UInt64) { lock.withLock { log.append(revision) } }
    var values: [UInt64] { lock.withLock { log } }
}

private final class InvalidationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false
    func set() { lock.withLock { fired = true } }
    var value: Bool { lock.withLock { fired } }
}

@MainActor
final class FirstOpenScrollResponsivenessTests: XCTestCase {
    private let persistenceDelay: TimeInterval = 0.5

    func testDetailReadPersistenceDoesNotBlockTheMainActor() async throws {
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
            personID: ExactText("person"), deviceID: ExactText("device"))
        let context = ProfileContext(identity: identity, transportMode: .fixture)
        let persistence = DelayedAttentionPersistence()
        let domain = try ClientRepository(context: context, persistence: persistence)
        let request = RequestKey(accountScope: identity.personID,
            senderID: ExactText("sender"), messageID: ExactText("request"))
        let binding = ConversationBinding(request: request, revision: 1)
        let session = ExactText("session")
        let question = ConversationTurn(id: ExactText("question"), binding: binding,
            author: .person, sessionHandle: session, text: ExactText("Question"), kind: .discussion)
        let reply = ConversationTurn(id: ExactText("reply"), binding: binding,
            author: .origin, sessionHandle: session, text: ExactText("Reply"),
            inReplyTo: question.id, kind: .reply)
        try domain.applyConversation(ConversationEvent(sequence: 1, binding: binding,
            fact: .request(sessionHandle: session, payload: .null)), context: context)
        try domain.applyConversation(ConversationEvent(sequence: 2, binding: binding,
            fact: .turn(question)), context: context)
        try domain.applyConversation(ConversationEvent(sequence: 3, binding: binding,
            fact: .turn(reply)), context: context)
        try domain.finishConversationReplay(at: 3, chatReadPositions: [], context: context)
        let store = try LivePresentationStore(localFixtureStore: domain, context: context)

        let writesBefore = persistence.writes
        persistence.delayNextWrite(by: persistenceDelay)
        let mainActorDelay = await measureMainActorDelay {
            store.markConversationRead(request, through: reply.id)
        }
        await waitForWriteCount(persistence, atLeast: writesBefore + 1)
        try store.refreshFromDurableStore()
        XCTAssertFalse(store.hasUnreadAgentReply(request),
                       "A local example records a shown reply as read at once.")

        XCTAssertLessThan(mainActorDelay, persistenceDelay * 1_000 * 0.5,
                          "Opening a visible reply must not hold the detail scroll's main actor.")
        XCTAssertEqual(persistence.delayedWriteThreadWasMain, false,
                       "The attention plist encoding and persistence belong off main.")
        print(String(format: "detail persistence main-actor block: %.3f ms (controlled write delay: %.0f ms; writer on main: %@)",
                     mainActorDelay, persistenceDelay * 1000,
                     String(describing: persistence.delayedWriteThreadWasMain)))
    }

    func testConversationCatchUpPersistenceDoesNotBlockDetailAdoption() async throws {
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
            personID: ExactText("person"), deviceID: ExactText("device"))
        let context = ProfileContext(identity: identity, transportMode: .relay)
        let persistence = DelayedAttentionPersistence()
        let domain = try ClientRepository(context: context, persistence: persistence)
        let request = RequestKey(accountScope: identity.personID,
            senderID: ExactText("sender"), messageID: ExactText("request"))
        let payload = try JSONValue.parse(Data(#"{"title":"Conversation"}"#.utf8))
        try domain.apply(RelayEvent(sequence: 1, body: .delivery(
            StoredRequest(key: request, originalPayload: payload), .message)), context: context)
        let binding = ConversationBinding(request: request, revision: 1)
        let session = ExactText("session")
        let question = ConversationTurn(id: ExactText("question"), binding: binding,
            author: .person, sessionHandle: session, text: ExactText("Question"), kind: .discussion)
        try domain.applyConversation(ConversationEvent(sequence: 1, binding: binding,
            fact: .request(sessionHandle: session, payload: payload)), context: context)
        try domain.applyConversation(ConversationEvent(sequence: 2, binding: binding,
            fact: .turn(question)), context: context)
        let presentation = try LivePresentationStore(store: domain, context: context,
            replyItemAreaDefaults: DelayedUserDefaults())
        let reply = ConversationTurn(id: ExactText("reply"), binding: binding,
            author: .origin, sessionHandle: session, text: ExactText("Reply"),
            inReplyTo: question.id, kind: .reply)

        persistence.delayNextWrite(by: persistenceDelay)
        let catchUp = Task.detached {
            try domain.applyConversation(ConversationEvent(sequence: 3, binding: binding,
                fact: .turn(reply)), context: context)
        }
        await waitUntil { persistence.hasDelayedWriteStarted }
        let mainActorDelay = await measureMainActorDelay {
            try? presentation.refreshFromDurableStore()
        }
        try await catchUp.value
        try presentation.refreshFromDurableStore()

        XCTAssertLessThan(mainActorDelay, persistenceDelay * 1_000 * 0.5,
                          "Detail adoption must read the committed snapshot while catch-up persists.")
        XCTAssertEqual(persistence.delayedWriteThreadWasMain, false,
                       "Conversation catch-up persistence must run away from the detail's main actor.")
        XCTAssertTrue(presentation.hasUnreadAgentReply(request))
        print(String(format: "conversation catch-up adoption main-actor block: %.3f ms (controlled plist delay: %.0f ms; writer on main: %@)",
                     mainActorDelay, persistenceDelay * 1000,
                     String(describing: persistence.delayedWriteThreadWasMain)))
    }

    func testFirstOpenConversationAdoptionWithGrowingHistoryStaysWithinScrollBudget() async throws {
        let scrollBudgetMilliseconds = 16.7
        let payload = try JSONValue.parse(Data(#"{"title":"Backlog conversation"}"#.utf8))

        for count in [64, 256, 512] {
            let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
                personID: ExactText("person-\(count)"), deviceID: ExactText("device"))
            let context = ProfileContext(identity: identity, transportMode: .relay)
            let persistence = DelayedAttentionPersistence()
            let domain = try ClientRepository(context: context, persistence: persistence)
            let request = RequestKey(accountScope: identity.personID,
                senderID: ExactText("sender"), messageID: ExactText("request"))
            let binding = ConversationBinding(request: request, revision: 1)
            let session = ExactText("session")
            let delivery = RelayEvent(sequence: 1, body: .delivery(
                StoredRequest(key: request, originalPayload: payload), .message))
            let question = ConversationTurn(id: ExactText("question"), binding: binding,
                author: .person, sessionHandle: session, text: ExactText("Question"),
                kind: .discussion)

            let history = Task.detached {
                try domain.apply(delivery, context: context)
                try domain.applyConversation(ConversationEvent(sequence: 1, binding: binding,
                    fact: .request(sessionHandle: session, payload: payload)), context: context)
                try domain.applyConversation(ConversationEvent(sequence: 2, binding: binding,
                    fact: .turn(question)), context: context)
                for index in 1...count {
                    let reply = ConversationTurn(id: ExactText("reply-\(index)"), binding: binding,
                        author: .origin, sessionHandle: session, text: ExactText("Reply \(index)"),
                        inReplyTo: question.id, kind: .reply)
                    try domain.applyConversation(ConversationEvent(sequence: UInt64(index + 2),
                        binding: binding, fact: .turn(reply)), context: context)
                }
            }
            try await history.value

            let port = AttentionDomainPort(store: domain)
            let defaults = DelayedUserDefaults()
            let diagnostics = NativeClientDiagnosticJournal(fileURL: nil)
            let activation = try await LivePresentationStore.makeForActivation(
                store: domain, context: context, diagnostics: diagnostics,
                replyItemAreaDefaults: defaults)
            let model = activation.presentation
            let initialAdoption = activation.mainActorWorkMilliseconds
            let initialPreparationWall = activation.activationPreparationMilliseconds

            var revisionWaits: [Double] = []
            var revisionPreparationTimes: [Double] = []
            for offset in 1...16 {
                let reply = ConversationTurn(id: ExactText("catch-up-reply-\(offset)"),
                    binding: binding, author: .origin, sessionHandle: session,
                    text: ExactText("Catch-up reply \(offset)"), inReplyTo: question.id,
                    kind: .reply)
                let sequence = UInt64(count + offset + 2)
                let revision = Task.detached {
                    try domain.applyConversation(ConversationEvent(sequence: sequence,
                        binding: binding, fact: .turn(reply)), context: context)
                }
                try await revision.value
                let snapshot = try await Task.detached {
                    try port.observe(context: port.context)
                }.value
                let startedAt = DispatchTime.now().uptimeNanoseconds
                revisionWaits.append(try await model.adoptForLiveUpdates(snapshot))
                revisionPreparationTimes.append(
                    Double(DispatchTime.now().uptimeNanoseconds - startedAt) / 1_000_000)
            }

            let maximumRevisionWait = try XCTUnwrap(revisionWaits.max())
            XCTAssertLessThan(initialAdoption, scrollBudgetMilliseconds,
                              "Initial detail adoption with \(count) retained replies must fit a 60 Hz frame.")
            XCTAssertLessThan(maximumRevisionWait, scrollBudgetMilliseconds,
                              "Catch-up adoption with \(count + 16) replies must fit a 60 Hz frame.")
            XCTAssertEqual(model.replyItemAreaStore?.ledger.entriesByParent[request]?.unseenReplies.count,
                           16, "Catch-up replies must retain their existing unread behavior.")
            print(String(format: "conversation adoption history %d: initial MainActor %.3f ms / prep %.3f ms; max catch-up MainActor %.3f ms / prep %.3f ms",
                         count, initialAdoption, initialPreparationWall, maximumRevisionWait,
                         try XCTUnwrap(revisionPreparationTimes.max())))
        }
    }

    func testInboxReplyArrivalPersistenceDoesNotBlockTheMainActor() async throws {
        let defaults = DelayedUserDefaults()
        let key = "first-open-replies-\(UUID().uuidString)"
        let store = ReplyItemAreaStore(defaults: defaults, defaultsKey: key)
        let account = ExactText("account")
        store.reconcile([], accountScopes: [account])
        await waitForReplyLedger(defaults, key: key, entryCount: 0)

        let parent = RequestKey(accountScope: account,
            senderID: ExactText("sender"), messageID: ExactText("request"))
        let arrival = ReplyItemObservation(parent: parent, turnID: ExactText("reply"),
            conversationSequence: 1, isSeen: false, text: "Reply")
        let writesBefore = defaults.writes
        defaults.delayNextWrite(by: persistenceDelay)
        let mainActorDelay = await measureMainActorDelay {
            store.reconcile([arrival])
        }
        await waitForWriteCount(defaults, atLeast: writesBefore + 1)
        await waitForReplyLedger(defaults, key: key, entryCount: 1)

        XCTAssertLessThan(mainActorDelay, persistenceDelay * 1_000 * 0.5,
                          "Reply-arrival persistence must not hold the list's main actor.")
        XCTAssertEqual(defaults.delayedWriteThreadWasMain, false,
                       "Reply ledger encoding and UserDefaults writes belong off main.")
        print(String(format: "list reply persistence main-actor block: %.3f ms (controlled write delay: %.0f ms; writer on main: %@)",
                     mainActorDelay, persistenceDelay * 1000,
                     String(describing: defaults.delayedWriteThreadWasMain)))
    }

    // Typing in Chat saves the draft after each pause. The save re-encodes the
    // saved-actions file and flushes it to disk, which must not stall typing.
    func testChatTextSaveAfterTypingPauseRunsOffTheMainActor() async throws {
        let (domain, persistence, context, request) = try makeChatDomain(person: "chat-pause")
        let store = try LivePresentationStore(store: domain, context: context,
            replyItemAreaDefaults: DelayedUserDefaults())
        let writesBefore = persistence.writes
        persistence.delayNextWrite(by: persistenceDelay)

        let startedAt = DispatchTime.now().uptimeNanoseconds
        let save = Task { await store.saveConversationTextInBackground(
            for: request, revision: 1, text: "Typed while waiting") }
        await waitUntil { persistence.hasDelayedWriteStarted }
        let mainActorFreeAfter = Double(DispatchTime.now().uptimeNanoseconds - startedAt) / 1_000_000
        let saved = await save.value

        XCTAssertTrue(saved)
        XCTAssertEqual(persistence.writes, writesBefore + 1)
        XCTAssertEqual(persistence.delayedWriteThreadWasMain, false,
                       "The Chat draft write belongs off main.")
        XCTAssertLessThan(mainActorFreeAfter, persistenceDelay * 1_000 * 0.5,
                          "The main actor stays free while the draft is written.")
        XCTAssertEqual(store.conversationDraft(for: request, revision: 1).text, ExactText("Typed while waiting"))
        XCTAssertEqual(try domain.conversationSnapshot(context: context).threads[request]?.drafts[1]?.text,
                       ExactText("Typed while waiting"))
    }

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

    // Typing on while an earlier pause save is still writing: the next pause
    // save must not make the main actor wait for that write.
    func testSecondPauseSaveDoesNotWaitForAWriteInProgress() async throws {
        let (domain, persistence, context, request) = try makeChatDomain(person: "chat-overlap")
        let store = try LivePresentationStore(store: domain, context: context,
            replyItemAreaDefaults: DelayedUserDefaults())
        persistence.delayNextWrite(by: persistenceDelay)
        let first = Task { await store.saveConversationTextInBackground(for: request, revision: 1, text: "AB") }
        await waitUntil { persistence.hasDelayedWriteStarted }

        let startedAt = DispatchTime.now().uptimeNanoseconds
        let second = Task { await store.saveConversationTextInBackground(for: request, revision: 1, text: "ABC") }
        for _ in 0..<3 { await Task.yield() }
        let mainActorHeld = Double(DispatchTime.now().uptimeNanoseconds - startedAt) / 1_000_000
        _ = await first.value
        let saved = await second.value

        XCTAssertLessThan(mainActorHeld, persistenceDelay * 1_000 * 0.5,
                          "A pause save must not wait on main for another save's disk write.")
        XCTAssertTrue(saved)
        XCTAssertEqual(try domain.conversationSnapshot(context: context).threads[request]?.drafts[1]?.text,
                       ExactText("ABC"), "The newest pause save is the saved draft.")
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

    // A Chat pause save shows in the composer without re-rendering the Inbox:
    // the list's rows don't change, so nothing the list reads may change and
    // no revision is announced. The text is still durable, and the next
    // announced change carries it into adopted state.
    func testChatTextSaveAfterTypingPauseLeavesTheInboxUntouched() async throws {
        let (domain, _, context, request) = try makeChatDomain(person: "chat-quiet")
        let store = try LivePresentationStore(store: domain, context: context,
            replyItemAreaDefaults: DelayedUserDefaults())
        let announced = RevisionLog()
        let revisions = try domain.revisions(context: context, after: 0)
        let listener = Task { for await revision in revisions { announced.append(revision) } }
        defer { listener.cancel() }
        await waitUntil { announced.values.count == 1 }
        let initial = try XCTUnwrap(announced.values.first)
        XCTAssertEqual(store.presentation.revision, initial, "Baseline: the store shows the committed state.")
        let rowIDs = store.inboxRows.map(\.id)
        let invalidated = InvalidationFlag()
        withObservationTracking {
            _ = store.inboxRows
            _ = store.conversationThreads
            _ = store.presentation
        } onChange: { invalidated.set() }

        let saved = await store.saveConversationTextInBackground(for: request, revision: 1, text: "Quietly typed")
        try await Task.sleep(for: .milliseconds(200))

        XCTAssertTrue(saved)
        XCTAssertFalse(invalidated.value, "A typing-pause save must not change what the Inbox reads.")
        XCTAssertEqual(try domain.committedRevision(context: context), initial + 1, "The text was committed.")
        XCTAssertEqual(announced.values, [initial], "The pause save announces no revision.")
        XCTAssertEqual(store.inboxRows.map(\.id), rowIDs)
        XCTAssertEqual(store.conversationDraft(for: request, revision: 1).text, ExactText("Quietly typed"))
        XCTAssertEqual(try domain.conversationSnapshot(context: context).threads[request]?.drafts[1]?.text,
                       ExactText("Quietly typed"), "The text is saved durably.")

        let binding = ConversationBinding(request: request, revision: 1)
        let reply = ConversationTurn(id: ExactText("later-reply"), binding: binding, author: .origin,
            sessionHandle: ExactText("session"), text: ExactText("Later reply"), kind: .reply)
        try domain.applyConversation(ConversationEvent(sequence: 2, binding: binding,
            fact: .turn(reply)), context: context)
        await waitUntil { announced.values.count == 2 }
        XCTAssertEqual(announced.values, [initial, initial + 2], "The next real change is announced.")
        try store.refreshFromDurableStore()
        XCTAssertEqual(store.conversationThreads[request]?.drafts[1]?.text, ExactText("Quietly typed"))
        XCTAssertEqual(store.conversationDraft(for: request, revision: 1).text, ExactText("Quietly typed"))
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

    // A synchronous edit adopts the new store revision itself. The change
    // stream then delivers that same revision; it must not be adopted again,
    // while changes from elsewhere still are.
    func testStoreRevisionIsAdoptedOnce() async throws {
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
            personID: ExactText("adopt-once"), deviceID: ExactText("device"))
        let context = ProfileContext(identity: identity, transportMode: .relay)
        let domain = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        let key = RequestKey(accountScope: identity.personID,
                             senderID: ExactText("sender"), messageID: ExactText("adopt"))
        let payload = try JSONValue.parse(Data(#"{"title":"Question","answer_ui":{"schema":"attention-client.actions/1","actions":[{"id":"note","label":"Note","kind":"text"}]}}"#.utf8))
        try domain.apply(RelayEvent(sequence: 1,
            body: .delivery(StoredRequest(key: key, originalPayload: payload), .message)), context: context)
        let live = try LivePresentationStore(store: domain, context: context,
            replyItemAreaDefaults: DelayedUserDefaults())
        live.startObserving()
        defer { live.stopObserving() }
        await waitUntil { live.liveAdoptionCount == 1 }
        XCTAssertEqual(live.liveAdoptionCount, 1, "The first observed revision is adopted.")

        live.selectAction(ExactText("note"), input: nil, for: key, requestRevision: 1)
        XCTAssertEqual(live.presentation.requests.first?.draft.compatibility.selectedActionID, ExactText("note"))
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(live.liveAdoptionCount, 1, "The edit's own revision is not adopted a second time.")

        let other = RequestKey(accountScope: identity.personID,
                               senderID: ExactText("sender"), messageID: ExactText("later"))
        try await Task.detached {
            try domain.apply(RelayEvent(sequence: 2, body: .delivery(StoredRequest(key: other,
                originalPayload: try JSONValue.parse(Data(#"{"title":"Later"}"#.utf8))), .message)),
                context: context)
        }.value
        await waitUntil { live.liveAdoptionCount == 2 }
        XCTAssertTrue(live.presentation.requests.contains { $0.key == other },
                      "A change from elsewhere is still adopted.")
    }

    // A live update can be preparing revision R when a synchronous refresh
    // adopts R. When the live update resumes it must not apply R again.
    func testLiveUpdateSkipsARevisionAdoptedWhileItWasPreparing() async throws {
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
            personID: ExactText("adopt-overlap"), deviceID: ExactText("device"))
        let context = ProfileContext(identity: identity, transportMode: .relay)
        let domain = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        let first = RequestKey(accountScope: identity.personID,
                               senderID: ExactText("sender"), messageID: ExactText("first"))
        try domain.apply(RelayEvent(sequence: 1, body: .delivery(StoredRequest(key: first,
            originalPayload: try JSONValue.parse(Data(#"{"title":"First"}"#.utf8))), .message)),
            context: context)
        let live = try LivePresentationStore(store: domain, context: context,
            replyItemAreaDefaults: DelayedUserDefaults())
        let second = RequestKey(accountScope: identity.personID,
                                senderID: ExactText("sender"), messageID: ExactText("second"))
        try domain.apply(RelayEvent(sequence: 2, body: .delivery(StoredRequest(key: second,
            originalPayload: try JSONValue.parse(Data(#"{"title":"Second"}"#.utf8))), .message)),
            context: context)
        let port = AttentionDomainPort(store: domain)
        let snapshot = try port.observe(context: port.context)
        let before = live.liveAdoptionCount

        // Hold the live update after its preparation, before it applies.
        final class Gate { var isHeld = false; var release: CheckedContinuation<Void, Never>? }
        let gate = Gate()
        live.liveUpdateWillApply = {
            gate.isHeld = true
            await withCheckedContinuation { gate.release = $0 }
        }
        let liveUpdate = Task { try await live.adoptForLiveUpdates(snapshot) }
        await waitUntil { gate.isHeld && gate.release != nil }
        try live.refreshFromDurableStore()  // adopts the same revision synchronously
        gate.release?.resume()
        _ = try await liveUpdate.value

        XCTAssertEqual(live.liveAdoptionCount, before, "The revision is applied once, by the refresh.")
        XCTAssertTrue(live.presentation.requests.contains { $0.key == second })
    }

    // The reply editor saves typed text 450 ms after a pause. With live
    // updates running, the write and the Inbox projection stay off main.
    func testReplyTextSaveAfterTypingPauseRunsOffTheMainActor() async throws {
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
            personID: ExactText("reply-pause"), deviceID: ExactText("device"))
        let context = ProfileContext(identity: identity, transportMode: .relay)
        let persistence = DelayedAttentionPersistence()
        let domain = try ClientRepository(context: context, persistence: persistence)
        let key = RequestKey(accountScope: identity.personID,
                             senderID: ExactText("sender"), messageID: ExactText("reply-request"))
        let payload = try JSONValue.parse(Data(#"{"title":"Question","answer_ui":{"schema":"attention-client.actions/1","actions":[{"id":"note","label":"Note","kind":"text"}]}}"#.utf8))
        try domain.apply(RelayEvent(sequence: 1,
            body: .delivery(StoredRequest(key: key, originalPayload: payload), .message)), context: context)
        try domain.applyConversation(ConversationEvent(sequence: 1,
            binding: ConversationBinding(request: key, revision: 1),
            fact: .request(sessionHandle: ExactText("origin"), payload: payload)), context: context)
        let live = try LivePresentationStore(store: domain, context: context,
            replyItemAreaDefaults: DelayedUserDefaults())
        live.startObserving()
        defer { live.stopObserving() }
        live.selectAction(ExactText("note"), input: nil, for: key, requestRevision: 1)
        await waitUntil { live.presentation.requests.first?.draft.compatibility.selectedActionID == ExactText("note") }

        let writesBefore = persistence.writes
        persistence.delayNextWrite(by: persistenceDelay)
        live.stageCompatibilityText("Typed reply", action: ExactText("note"), for: key, requestRevision: 1)
        await waitUntil(timeout: 2) { persistence.hasDelayedWriteStarted }
        XCTAssertEqual(live.draft(for: key, revision: 1)?.compatibility.textByActionID[ExactText("note")],
                       ExactText("Typed reply"), "The edit stays visible while it is written.")
        await waitUntil(timeout: 2) {
            persistence.writes > writesBefore &&
                live.presentation.requests.first?.draft.compatibility.textByActionID[ExactText("note")] ==
                    ExactText("Typed reply")
        }

        XCTAssertEqual(persistence.delayedWriteThreadWasMain, false,
                       "The reply draft write belongs off main.")
        XCTAssertEqual(live.draft(for: key, revision: 1)?.compatibility.textByActionID[ExactText("note")],
                       ExactText("Typed reply"))
        let port = AttentionDomainPort(store: domain)
        XCTAssertEqual(try port.inspect(context: port.context, request: key, revision: 1).requests.first?
            .draft.compatibility.textByActionID[ExactText("note")], ExactText("Typed reply"))
    }

    // An open message must follow its own Chat, including a first arrival,
    // without refreshing its detail for activity on another message.
    func testSelectedConversationIgnoresUnrelatedChatUpdates() throws {
        let (domain, _, context, selected) = try makeChatDomain(person: "selected-chat", progress: true)
        let flags = RemoteFeatureFlags()
        let connection = UUID()
        flags.connect(context: context, connectionID: connection)
        flags.replace(RemoteFeatureFlagSnapshot(field: .object([
            JSONMember("progress_inbox", .bool(false))
        ])), connectionID: connection)
        let store = try LivePresentationStore(store: domain, context: context, featureFlags: flags)
        XCTAssertFalse(store.progressInboxEnabled)
        var displayed = try XCTUnwrap(store.request(for: selected))
        XCTAssertEqual(displayed.messageType, .progress)
        XCTAssertEqual(displayed.informationalSeenStatus, .available)
        XCTAssertFalse(store.progressSeenAlreadySet(for: displayed))
        for seen in [false, true] {
            try domain.setInboxView(InboxView(revision: ExactText("seen-\(seen)"),
                entries: [InboxViewEntry(key: selected, itemSeen: seen)]), context: context)
            try store.refreshFromDurableStore()
            displayed = try XCTUnwrap(store.request(for: selected))
            XCTAssertEqual(store.progressSeenAlreadySet(for: displayed), seen)
            XCTAssertEqual(store.progressSeenAlreadySet(for: displayed),
                           store.inboxRow(for: selected)?.serverSeen == true)
        }
        let other = RequestKey(accountScope: selected.accountScope,
            senderID: selected.senderID, messageID: ExactText("other-chat"))
        let payload = try JSONValue.parse(Data(#"{"title":"Other conversation"}"#.utf8))
        let binding = ConversationBinding(request: other, revision: 1)
        let session = ExactText("session")
        let missing = InvalidationFlag()
        withObservationTracking { _ = store.observedConversation(for: other) } onChange: { missing.set() }
        XCTAssertNil(store.observedConversation(for: other))
        try domain.applyConversation(ConversationEvent(sequence: 2, binding: binding,
            fact: .request(sessionHandle: session, payload: payload)), context: context)
        try store.refreshFromDurableStore()
        XCTAssertTrue(missing.value, "A first Chat arrival must update an already open message.")
        XCTAssertNotNil(store.observedConversation(for: other))

        var broadInvalidations = 0
        var selectedInvalidations = 0
        for sequence in 3...34 {
            let broad = InvalidationFlag()
            let narrow = InvalidationFlag()
            withObservationTracking { _ = store.conversationThreads } onChange: { broad.set() }
            withObservationTracking {
                _ = store.observedConversation(for: selected)
                _ = store.progressSeenAlreadySet(for: displayed)
            } onChange: { narrow.set() }
            let turn = ConversationTurn(id: ExactText("reply-\(sequence)"), binding: binding,
                author: .origin, sessionHandle: session, text: ExactText("Another reply"), kind: .reply)
            try domain.applyConversation(ConversationEvent(sequence: UInt64(sequence), binding: binding,
                fact: .turn(turn)), context: context)
            try store.refreshFromDurableStore()
            if broad.value { broadInvalidations += 1 }
            if narrow.value { selectedInvalidations += 1 }
        }
        XCTAssertEqual(broadInvalidations, 32)
        XCTAssertEqual(selectedInvalidations, 0)
        print("Chat observation invalidations for 32 unrelated replies: whole collection=\(broadInvalidations), selected thread=\(selectedInvalidations)")

        let changed = InvalidationFlag()
        withObservationTracking { _ = store.observedConversation(for: selected) } onChange: { changed.set() }
        let selectedBinding = ConversationBinding(request: selected, revision: 1)
        let reply = ConversationTurn(id: ExactText("selected-reply"), binding: selectedBinding,
            author: .origin, sessionHandle: session, text: ExactText("Selected reply"), kind: .reply)
        try domain.applyConversation(ConversationEvent(sequence: 35, binding: selectedBinding,
            fact: .turn(reply)), context: context)
        try store.refreshFromDurableStore()
        XCTAssertTrue(changed.value)
        XCTAssertEqual(store.observedConversation(for: selected)?.latestAgentReply?.id, reply.id)

        let removed = InvalidationFlag()
        withObservationTracking { _ = store.observedConversation(for: selected) } onChange: { removed.set() }
        try domain.restoreCachedServerState(CachedAttentionServerState(identity: context.identity,
            requests: [:], remoteStates: [:], cursor: 1, conversationCursor: 35,
            conversations: [:], inboxView: nil, currentRequestKeys: []), context: context)
        try store.refreshFromDurableStore()
        XCTAssertTrue(removed.value, "Replacing the server cache must clear a removed thread.")
        XCTAssertNil(store.observedConversation(for: selected))
    }

    func testReplyRowQuoteTargetsAndReadVisibilityFollowOnlyItsConversation() throws {
        let (domain, _, context, selected) = try makeChatDomain(person: "reply-row-observation")
        let binding = ConversationBinding(request: selected, revision: 1)
        let session = ExactText("session")
        for (sequence, text) in [(2, "First unread"), (3, "Latest quote")] {
            let turn = ConversationTurn(id: ExactText("selected-\(sequence)"), binding: binding,
                author: .origin, sessionHandle: session, text: ExactText(text), kind: .reply)
            try domain.applyConversation(ConversationEvent(sequence: UInt64(sequence), binding: binding,
                fact: .turn(turn)), context: context)
        }
        let other = RequestKey(accountScope: selected.accountScope,
            senderID: selected.senderID, messageID: ExactText("other-reply-row"))
        let otherBinding = ConversationBinding(request: other, revision: 1)
        try domain.applyConversation(ConversationEvent(sequence: 4, binding: otherBinding,
            fact: .request(sessionHandle: session, payload: .null)), context: context)
        let store = try LivePresentationStore(store: domain, context: context)
        var reference = InboxViewListItem(kind: .reply, key: selected,
            conversationSequence: 3, openAtConversationSequence: 2, unseenCount: 2)
        func row(observed: Bool) -> ReplyItemNormalRow? {
            observed ? InboxReplyObservation.row(for: reference, in: store)
                : ReplyItemNormalRowProjection.resolve(reference, in: store.conversation(for: selected))
        }
        func readThrough(observed: Bool) -> UInt64? {
            observed ? InboxReplyObservation.readThrough(for: selected, in: store)
                : store.conversation(for: selected)?.accountReadThroughConversationSequence
        }
        func visibleReplies(observed: Bool) -> [InboxNormalListDisplayEntry.ID] {
            InboxNormalListProjection.entries(rows: [], serverItems: [reference], in: .inbox, search: "",
                locallyReadThrough: { key in
                    XCTAssertEqual(key, selected)
                    return readThrough(observed: observed)
                }).map(\.id)
        }
        let initial = try XCTUnwrap(row(observed: true))
        XCTAssertEqual(initial, row(observed: false))
        XCTAssertEqual(initial.quotedReply.text, ExactText("Latest quote"))
        XCTAssertEqual(initial.openTargetTurnID, ExactText("selected-2"))
        XCTAssertEqual(visibleReplies(observed: true), [.reply(selected)])
        var broadInvalidations = 0
        var narrowInvalidations = 0
        for sequence in 5...36 {
            let broad = InvalidationFlag()
            let narrow = InvalidationFlag()
            withObservationTracking {
                _ = row(observed: false)
                _ = readThrough(observed: false)
            } onChange: { broad.set() }
            withObservationTracking {
                _ = row(observed: true)
                _ = readThrough(observed: true)
            } onChange: { narrow.set() }
            let turn = ConversationTurn(id: ExactText("other-\(sequence)"), binding: otherBinding,
                author: .origin, sessionHandle: session, text: ExactText("Unrelated reply"), kind: .reply)
            try domain.applyConversation(ConversationEvent(sequence: UInt64(sequence), binding: otherBinding,
                fact: .turn(turn)), context: context)
            try store.refreshFromDurableStore()
            if broad.value { broadInvalidations += 1 }
            if narrow.value { narrowInvalidations += 1 }
            XCTAssertEqual(row(observed: true), initial)
            XCTAssertEqual(row(observed: true), row(observed: false))
            XCTAssertEqual(readThrough(observed: true), readThrough(observed: false))
        }
        XCTAssertEqual(broadInvalidations, 32)
        XCTAssertEqual(narrowInvalidations, 0)
        print("Reply row observation for 32 unrelated Chat events: before=\(broadInvalidations), after=\(narrowInvalidations)")

        let selectedChanged = InvalidationFlag()
        withObservationTracking { _ = row(observed: true) } onChange: { selectedChanged.set() }
        let latest = ConversationTurn(id: ExactText("selected-new"), binding: binding,
            author: .origin, sessionHandle: session, text: ExactText("New quote"), kind: .reply)
        try domain.applyConversation(ConversationEvent(sequence: 37, binding: binding,
            fact: .turn(latest)), context: context)
        try store.refreshFromDurableStore()
        XCTAssertTrue(selectedChanged.value)
        reference = InboxViewListItem(kind: .reply, key: selected,
            conversationSequence: 37, openAtConversationSequence: 2, unseenCount: 3)
        XCTAssertEqual(row(observed: true), row(observed: false))
        XCTAssertEqual(row(observed: true)?.quotedReply.text, ExactText("New quote"))
        XCTAssertEqual(row(observed: true)?.openTargetTurnID, ExactText("selected-2"))

        let readChanged = InvalidationFlag()
        withObservationTracking { _ = readThrough(observed: true) } onChange: { readChanged.set() }
        try domain.applyConversation(ConversationEvent(sequence: 38,
            binding: ConversationBinding(request: selected, revision: 0),
            fact: .readPosition(eventID: ExactText("read-selected"), readThroughConversationSequence: 37)),
            context: context)
        try store.refreshFromDurableStore()
        XCTAssertTrue(readChanged.value)
        XCTAssertEqual(readThrough(observed: true), 37)
        XCTAssertEqual(readThrough(observed: true), readThrough(observed: false))
        XCTAssertEqual(visibleReplies(observed: true), [])
        XCTAssertEqual(visibleReplies(observed: true), visibleReplies(observed: false))
        XCTAssertEqual(row(observed: true), row(observed: false), "Reading hides the list reply, not its saved Chat.")
    }

    func testReplyChoicesKeepSelectionAndNotePresenceWhileTyping() {
        let key = RequestKey(accountScope: ExactText("account"), senderID: ExactText("sender"),
                             messageID: ExactText("choice-observation"))
        let yes = ProjectedAction(id: ExactText("yes"), label: ExactText("Yes"), kind: .value,
                                  value: .bool(true))
        let reply = ProjectedAction(id: ExactText("reply"), label: ExactText("Other"), kind: .text)
        let field = ExactText("answer")
        for compatibility in [true, false] {
            let projection: AdmittedRequestProjection = compatibility ? .compatibility([yes, reply])
                : .sender(AdmittedSenderProjection(
                    scene: ProjectedSceneNode(id: "scene", kind: .stack(.vertical, [])),
                    inputs: [ProjectedInput(id: field, label: ExactText("Answer"), kind: .response([yes, reply]))],
                    illustrations: [], submissionLabel: ExactText("Send")))
            let request = PresentedRequest(key: key, requestRevision: 1, acceptanceOrder: 1,
                title: ExactText("Question"), body: nil, originalContentJSON: "{}", selector: nil,
                draft: RequestDraft(inputs: [:]), lifecycleStatus: .open, receiptFacts: nil, intentReceipt: nil,
                projection: projection)
            let session = ReplyEditorDraftSession(request: request, canSubmitFromSnapshot: true)
            let inputID: ExactText? = compatibility ? nil : field
            let target = ReplyEditorTarget(inputID: inputID?.rawValue, actionID: reply.id.rawValue)
            func choices() -> ReplyEditorChoiceState? {
                compatibility ? session.compatibilityChoices : session.inputChoices[field]
            }
            session.selectAction(reply.id, inputID: inputID)
            XCTAssertEqual(choices()?.selectedActionID, reply.id)
            XCTAssertEqual(choices()?.actionsWithText, [])
            let becameNonempty = InvalidationFlag()
            withObservationTracking { _ = choices() } onChange: { becameNonempty.set() }
            session.updateText("a", target: target)
            XCTAssertTrue(becameNonempty.value, "The first character must reveal an existing text answer.")
            XCTAssertEqual(choices()?.actionsWithText, [reply.id])

            var broadInvalidations = 0
            var narrowInvalidations = 0
            for count in 2...33 {
                let broad = InvalidationFlag()
                let narrow = InvalidationFlag()
                withObservationTracking {
                    _ = session.draft
                    _ = session.hasLocalChanges
                    _ = session.noCommentSelected
                } onChange: { broad.set() }
                withObservationTracking {
                    _ = choices()
                    _ = session.hasLocalChanges
                    _ = session.noCommentSelected
                } onChange: { narrow.set() }
                let text = String(repeating: "a", count: count)
                session.updateText(text, target: target)
                if broad.value { broadInvalidations += 1 }
                if narrow.value { narrowInvalidations += 1 }
                XCTAssertEqual(choices()?.selectedActionID, reply.id)
                XCTAssertEqual(choices()?.actionsWithText, [reply.id])
                let savedText = compatibility ? session.draft.compatibility.textByActionID[reply.id]
                    : session.draft.inputs[field]?.textByActionID[reply.id]
                XCTAssertEqual(savedText, ExactText(text), "Every character remains in the local draft.")
            }
            XCTAssertEqual(broadInvalidations, 32)
            XCTAssertEqual(narrowInvalidations, 0)
            print("Reply choice observation (\(compatibility ? "compatibility" : "sender")), 32 continued keystrokes: before=\(broadInvalidations), after=\(narrowInvalidations)")
            let savedDraft = session.draft
            let becameEmpty = InvalidationFlag()
            withObservationTracking { _ = choices() } onChange: { becameEmpty.set() }
            session.updateText("", target: target)
            XCTAssertTrue(becameEmpty.value)
            XCTAssertEqual(choices()?.selectedActionID, reply.id)
            XCTAssertEqual(choices()?.actionsWithText, [])
            session.selectAction(yes.id, inputID: inputID)
            XCTAssertEqual(choices()?.selectedActionID, yes.id)
            session.updateText("A note", target: ReplyEditorTarget(inputID: inputID?.rawValue,
                                                                 actionID: yes.id.rawValue))
            XCTAssertEqual(choices()?.actionsWithText, [yes.id])
            session.selectNoComment()
            XCTAssertTrue(session.noCommentSelected)
            XCTAssertNil(choices()?.selectedActionID)
            XCTAssertEqual(choices()?.actionsWithText, [yes.id], "No comment keeps local words.")
            session.restore(savedDraft)
            XCTAssertFalse(session.noCommentSelected)
            XCTAssertEqual(choices()?.selectedActionID, reply.id)
            XCTAssertEqual(choices()?.actionsWithText, [reply.id])
            XCTAssertEqual(session.draft, savedDraft, "Edit restores all words and the selected answer.")
        }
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

    private func measureMainActorDelay(_ operation: () -> Void) async -> Double {
        let marker = Task { @MainActor in DispatchTime.now().uptimeNanoseconds }
        let startedAt = DispatchTime.now().uptimeNanoseconds
        operation()
        let markerAt = await marker.value
        return Double(markerAt - startedAt) / 1_000_000
    }

    private func waitForWriteCount(_ defaults: DelayedUserDefaults, atLeast count: Int) async {
        await waitUntil { defaults.writes >= count }
    }

    private func waitForWriteCount(_ persistence: DelayedAttentionPersistence, atLeast count: Int) async {
        await waitUntil { persistence.writes >= count }
    }

    private func waitForReplyLedger(_ defaults: DelayedUserDefaults, key: String,
                                   entryCount: Int) async {
        await waitUntil {
            guard let data = defaults.data(forKey: key),
                  let ledger = try? JSONDecoder().decode(ReplyItemLedger.self, from: data) else {
                return false
            }
            return ledger.entriesByParent.count == entryCount
        }
    }

    private func waitUntil(timeout: TimeInterval = 2, _ condition: @MainActor () -> Bool) async {
        for _ in 0..<Int(timeout * 200) {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Timed out waiting for the background persistence result.")
    }
}
