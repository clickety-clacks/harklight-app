import AttentionDomain
import Foundation
@testable import HarklightNativeRelay
import XCTest

/// Product ruling APP-07: each chat message is its own operation with its own
/// id, and the composer never freezes while messages send.
final class ChatMessageQueueTests: XCTestCase {
    private let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
                                           personID: ExactText("person-A"), deviceID: ExactText("installation-A"))

    private func repository(v2: Bool, persistence: any PendingActionPersistence = MemoryPendingActionPersistence(),
                            context suppliedContext: ProfileContext? = nil, itemID: String = "i")
        throws -> (ClientRepository, ProfileContext, ConversationBinding) {
        let context = suppliedContext ?? ProfileContext(identity: identity, transportMode: .relay)
        let repository = try ClientRepository(context: context, persistence: persistence)
        let store = ServerModelV2Store(fileURL: nil)
        try store.apply(kind: "item", rev: 1, data: V2Fixture.json(V2Fixture.item(itemID, rev: 1, rankKey: "a")))
        var cached = ServerModelV2Projection.cachedState(store.snapshot, identity: identity)
        if !v2 {
            var threads = cached.conversations
            for key in threads.keys { threads[key]?.chatNeverCloses = nil }
            cached = CachedAttentionServerState(identity: identity, requests: cached.requests,
                remoteStates: cached.remoteStates, cursor: 0, conversationCursor: 0, conversations: threads,
                inboxView: cached.inboxView, currentRequestKeys: cached.currentRequestKeys)
        }
        try repository.restoreCachedServerState(cached, context: context)
        let key = RequestKey(accountScope: identity.personID, senderID: ExactText("agent-app"), messageID: ExactText(itemID))
        return (repository, context, ConversationBinding(request: key, revision: 1))
    }

    private func type(_ text: String, _ repository: ClientRepository, _ binding: ConversationBinding,
                      _ context: ProfileContext) throws {
        try repository.saveConversationDraft(ConversationDraft(binding: binding, text: ExactText(text)), context: context)
    }

    func testEachMessageIsItsOwnSavedOperationAndTheComposerEmptiesForTheNext() throws {
        let (repository, context, binding) = try repository(v2: true)
        var ids: [UUID] = []
        for text in ["one", "two", "three"] {
            try type(text, repository, binding, context)
            let message = try repository.queueChatMessage(binding, context: context)
            ids.append(try XCTUnwrap(message.operationID))
            let thread = try XCTUnwrap(repository.conversationSnapshot(context: context).threads[binding.request])
            XCTAssertEqual(thread.drafts[1]?.text, ExactText(""), "The composer is free for the next message.")
        }
        XCTAssertEqual(Set(ids).count, 3, "Each message has its own operation id.")
        let thread = try XCTUnwrap(repository.conversationSnapshot(context: context).threads[binding.request])
        XCTAssertEqual(thread.queuedMessages?.map(\.text.rawValue), ["one", "two", "three"], "Kept in send order.")
        XCTAssertEqual(thread.queuedMessages?.compactMap(\.operationID), ids, "Saved before anything is sent.")
    }

    func testUpgradeKeepsUnmatchedTextCopyableAfterTheItemIDChangesAndAfterRelaunch() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = FilePendingActionPersistence(directoryURL: directory)
        let (previous, oldContext, oldBinding) = try repository(v2: false, persistence: persistence, itemID: "i42")
        try type("saved with the old protocol", previous, oldBinding, oldContext)
        let legacyOperation = try previous.prepareDiscussion(oldBinding, context: oldContext)
        try previous.markDiscussionOutcome(oldBinding, operation: legacyOperation, rejection: nil, context: oldContext)
        let (alreadyV2, _, existingV2Binding) = try repository(v2: true, persistence: persistence,
            context: oldContext, itemID: "i77")
        try type("already queued for v2", alreadyV2, existingV2Binding, oldContext)
        let existingV2Key = try XCTUnwrap(alreadyV2.queueChatMessage(existingV2Binding, context: oldContext).operationID)

        let context = ProfileContext(identity: identity, transportMode: .relay)
        let upgraded = try ClientRepository(context: context, persistence: persistence)
        try upgraded.migratePendingItemActionsToClientAPI(context: context)
        let connection = try ClientAPIv2Connection(transport: FakeClientAPIServer(), repository: upgraded,
            context: context, directory: directory.appendingPathComponent("v2"), errors: NoopErrorLog())
        XCTAssertNil(connection.model.persistedCursor())
        XCTAssertEqual(try upgraded.queuedChatMessages(context: context).compactMap(\.operationID), [existingV2Key])

        let (reopened, _, remapped) = try repository(v2: true, persistence: persistence, context: context, itemID: "i77")
        try reopened.migratePendingItemActionsToClientAPI(context: context)
        let threads = try reopened.conversationSnapshot(context: context).threads
        XCTAssertNil(threads[oldBinding.request])
        XCTAssertTrue(try XCTUnwrap(threads[remapped.request]).drafts.isEmpty)
        XCTAssertEqual(try reopened.recoveredPreviousProtocolText(context: context),
                       [ExactText("saved with the old protocol")])
        XCTAssertEqual(try reopened.unsentText(context: context).map(\.rawValue),
                       ["already queued for v2", "saved with the old protocol"])
        XCTAssertEqual(try reopened.heldPreviousProtocolOperations(context: context), [legacyOperation])

        let other = ProfileContext(identity: ProfileIdentity(trustedRelayAuthority: identity.trustedRelayAuthority,
            personID: ExactText("another person"), deviceID: identity.deviceID), transportMode: .relay)
        let otherAccount = try ClientRepository(context: other, persistence: persistence)
        try otherAccount.migratePendingItemActionsToClientAPI(context: other)
        XCTAssertTrue(try otherAccount.recoveredPreviousProtocolText(context: other).isEmpty)
        XCTAssertThrowsError(try reopened.recoveredPreviousProtocolText(context: other))
        try type("explicitly typed after migration", reopened, remapped, context)
        let newMessage = try reopened.queueChatMessage(remapped, context: context)
        XCTAssertNotEqual(newMessage.operationID, legacyOperation)
        XCTAssertEqual(newMessage.text, ExactText("explicitly typed after migration"))
    }

    func testAReplySavedBeforeOutboxHandoffSurvivesWarmRelaunch() async throws {
        try await assertReplyRecovery(cold: false)
    }

    func testAReplySavedBeforeOutboxHandoffSurvivesColdRelaunchWithDelayedBaseline() async throws {
        try await assertReplyRecovery(cold: true)
    }

    func testReplyAcceptedBeforeTheColdBaselineClearsTheOverlayWithoutResending() async throws {
        try await assertReplyRecovery(cold: true, acceptBeforeBaseline: true)
    }

    func testAcceptedReplyConfirmationRetriesFailedReadWithoutResending() async throws {
        try await assertReplyRecovery(cold: true, acceptBeforeBaseline: true, failFirstEntries: true)
    }

    func testAnIndependentThreadReadResolvesAcceptedReplyConfirmation() async throws {
        try await assertReplyRecovery(cold: true, acceptBeforeBaseline: true, failFirstEntries: true,
                                      independentThreadRead: true)
    }

    private func assertReplyRecovery(cold: Bool, acceptBeforeBaseline: Bool = false,
                                     failFirstEntries: Bool = false, independentThreadRead: Bool = false) async throws {
        let persistence = MemoryPendingActionPersistence()
        let (first, context, binding) = try repository(v2: true, persistence: persistence)
        try type("saved before handoff", first, binding, context)
        let message = try first.queueChatMessage(binding, context: context)
        let operation = try XCTUnwrap(message.operationID)
        let reopened: ClientRepository
        if cold {
            reopened = try ClientRepository(context: context, persistence: persistence)
            XCTAssertTrue(try reopened.conversationSnapshot(context: context).threads.isEmpty)
        } else {
            reopened = try repository(v2: true, persistence: persistence, context: context).0
        }
        XCTAssertEqual(try reopened.queuedChatMessages(context: context).map(\.operationID), [operation])

        let server = FakeClientAPIServer()
        let inboxGate = AsyncGate()
        let writeGate = AsyncGate()
        if cold { server.holdInbox = inboxGate }
        server.holdWrites = ["/v2/items/i/replies": writeGate]
        server.inboxItems = [V2Fixture.item("i", rev: 1, rankKey: "a")]
        server.meBody = #"{"account":{"state":"active"},"features":{},"limits":{}}"#
        server.replyEntry = { rev in
            #"{"entry_id":"accepted","item_id":"i","rev":\#(rev),"position":1,"kind":"reply","author":"person","request_revision":1,"text":"saved before handoff","files":[]}"#
        }
        let errors = RecordingErrorLogV2()
        let retryGate = AsyncGate()
        if failFirstEntries {
            server.nextEntriesFailure = APIError(status: 503, token: .storageUnavailable, retryable: true,
                                                 requestID: "req-entries")
        }
        let connection = try ClientAPIv2Connection(transport: server, repository: reopened,
            context: context, directory: nil, errors: errors, replyWaitBeforeRetry: { _ in await retryGate.wait() })
        let foreground = Task { await connection.runForeground() }
        defer { inboxGate.release(); writeGate.release(); retryGate.release(); foreground.cancel() }

        let deadline = ContinuousClock.now + .seconds(2)
        while !server.received.contains(where: { $0.idempotencyKey == operation }),
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        let sent = server.received.filter { $0.idempotencyKey == operation }
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?.path, "/v2/items/i/replies")
        XCTAssertEqual(sent.first?.body, Data(#"{"text":"saved before handoff"}"#.utf8))
        if cold { XCTAssertNil(connection.model.heldCursor, "The POST started before the inbox was unlocked.") }

        if acceptBeforeBaseline {
            writeGate.release()
            let receipt = ConversationDraft.Disposition.acceptedPendingReplay(
                operation: operation, turn: ExactText("accepted"))
            let acceptanceDeadline = ContinuousClock.now + .seconds(2)
            while try reopened.queuedChatMessages(context: context).first?.disposition != receipt,
                  ContinuousClock.now < acceptanceDeadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTAssertEqual(try reopened.queuedChatMessages(context: context).first?.disposition, receipt)
            XCTAssertNil(connection.model.heldCursor, "The reply was accepted before the baseline.")
            XCTAssertEqual(server.head, 1, "The baseline will include the accepted revision.")
        }
        inboxGate.release()
        let feedDeadline = ContinuousClock.now + .seconds(2)
        while server.openFeedCount == 0, ContinuousClock.now < feedDeadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(server.openFeedCount, 1)
        writeGate.release()
        if failFirstEntries {
            let reportDeadline = ContinuousClock.now + .seconds(2)
            while errors.reports.first(where: { $0.operation == "confirm_reply" }) == nil,
                  ContinuousClock.now < reportDeadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            let report = try XCTUnwrap(errors.reports.first { $0.operation == "confirm_reply" })
            XCTAssertEqual(report.correlation.resourceID, "i")
            XCTAssertEqual(report.correlation.requestID, "req-entries")
            XCTAssertEqual(report.httpStatus, 503)
            let receipt = ConversationDraft.Disposition.acceptedPendingReplay(
                operation: operation, turn: ExactText("accepted"))
            XCTAssertEqual(try reopened.queuedChatMessages(context: context).first?.disposition, receipt)
            XCTAssertEqual(server.received.filter { $0.path.hasSuffix("/entries") }.count, 1)
            if independentThreadRead {
                try await connection.loadEntriesIfNeeded(itemID: binding.request.messageID)
            } else {
                retryGate.release()
            }
        }
        let overlayDeadline = ContinuousClock.now + .seconds(2)
        while !(try reopened.queuedChatMessages(context: context)).isEmpty,
              ContinuousClock.now < overlayDeadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(try reopened.queuedChatMessages(context: context).isEmpty)
        let accepted = try reopened.conversationSnapshot(context: context).threads[binding.request]
        XCTAssertTrue(accepted?.turns.contains { $0.id == ExactText("accepted") } == true)
        if failFirstEntries {
            XCTAssertTrue(errors.resolutions.contains("snapshot.confirm_reply"))
            XCTAssertEqual(server.received.filter { $0.path.hasSuffix("/entries") }.count, 2)
            XCTAssertEqual(connection.model.heldCursor, 1, "The read retry does not advance the cursor.")
        }
        XCTAssertEqual(server.received.filter { $0.idempotencyKey == operation }.count, 1)
    }

    func testForegroundOnlyWritesStopRetryingInTheBackgroundAndResumeByKey() async throws {
        let (repository, context, binding) = try repository(v2: true)
        try type("keep the same key", repository, binding, context)
        let message = try repository.queueChatMessage(binding, context: context)
        let operation = try XCTUnwrap(message.operationID)
        let server = FakeClientAPIServer()
        server.nextWriteFailures = [URLError(.networkConnectionLost)]
        server.inboxItems = [V2Fixture.item("i", rev: 1, rankKey: "a")]
        server.replyEntry = { revision in
            #"{"entry_id":"accepted","item_id":"i","rev":\#(revision),"position":1,"kind":"reply","author":"person","request_revision":1,"text":"keep the same key","files":[]}"#
        }
        let connection = try ClientAPIv2Connection(transport: server, repository: repository,
            context: context, directory: nil, errors: RecordingErrorLogV2(), foregroundOnlyWrites: true,
            outboxWaitBeforeRetry: { _, _ in try await Task.sleep(for: .seconds(3600)) })
        try await connection.submitQueuedReply(message)
        // Only the eligibility read goes out while writes wait for the foreground.
        XCTAssertTrue(server.received.allSatisfy { $0.method == .get })
        let first = Task { await connection.runForeground() }
        defer { first.cancel() }
        let deadline = ContinuousClock.now + .seconds(2)
        while !server.received.contains(where: { $0.idempotencyKey == operation }),
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        first.cancel()
        await first.value

        try await connection.catchUp()
        XCTAssertEqual(server.received.filter { $0.idempotencyKey == operation }.count, 1)
        let pending = await connection.outbox.pending
        XCTAssertEqual(pending.map(\.id), [operation])
        let second = Task { await connection.runForeground() }
        defer { second.cancel() }
        let resumed = ContinuousClock.now + .seconds(2)
        while try !repository.queuedChatMessages(context: context).isEmpty, ContinuousClock.now < resumed {
            try await Task.sleep(for: .milliseconds(5))
        }
        second.cancel()
        await second.value
        XCTAssertTrue(try repository.queuedChatMessages(context: context).isEmpty)
        let accepted = try repository.conversationSnapshot(context: context).threads[binding.request]
        XCTAssertEqual(accepted?.turns.filter { $0.id == ExactText("accepted") }.count, 1)
        // Foreground recovery may race with settlement and replay the same
        // operation. Every attempt must carry the saved key and body.
        let attempts = server.received.filter { $0.path.hasSuffix("/replies") }
        XCTAssertGreaterThanOrEqual(attempts.count, 2)
        XCTAssertTrue(attempts.allSatisfy { $0.idempotencyKey == operation })
        let original = try XCTUnwrap(attempts.first?.body)
        XCTAssertTrue(attempts.allSatisfy { $0.body == original })
    }

    /// A restored queue must not send fresh Chat to an item that refuses it,
    /// and an item the connection hasn't seen yet is read before anything is
    /// sent. A refused item records no POST; an accepting one stages the reply.
    func testRestoredQueueConfirmsItemEligibilityBeforeSendingFreshReplies() async throws {
        let process = #"{"title":"Notice","body":"b","sender_kind":"process","display_name":"Monitor"}"#
        let cases: [(name: String, message: String, chat: String, extra: String, sends: Bool)] = [
            ("process", process, #"{"available":false,"started":false}"#, "", false),
            ("unavailable", #"{"title":"Question","body":"b"}"#, #"{"available":false,"started":false}"#, "", false),
            ("shared-read-only", #"{"title":"Question","body":"b"}"#, #"{"available":true,"started":false}"#,
             #""shared":{"shared_id":"room","chat_writable":false,"can_answer":true,"answer_policy":{"kind":"first"},"members":[],"answers":[]}"#, false),
            ("accepting", #"{"title":"Question","body":"b"}"#, #"{"available":true,"started":false}"#, "", true),
        ]
        for testCase in cases {
            let (repository, context, binding) = try repository(v2: true)
            try type("queued before relaunch", repository, binding, context)
            let message = try repository.queueChatMessage(binding, context: context)
            let server = FakeClientAPIServer()
            server.inboxItems = [V2Fixture.item("i", rev: 1, rankKey: "a", message: testCase.message,
                                                chat: testCase.chat, extra: testCase.extra)]
            // A fresh connection after relaunch: its model hasn't read the item.
            let connection = try ClientAPIv2Connection(transport: server, repository: repository,
                context: context, directory: nil, errors: RecordingErrorLogV2(), foregroundOnlyWrites: true,
                outboxWaitBeforeRetry: { _, _ in try await Task.sleep(for: .seconds(3600)) })
            if testCase.sends {
                try await connection.submitQueuedReply(message)
                let pending = await connection.outbox.pending
                XCTAssertEqual(pending.map(\.id), [try XCTUnwrap(message.operationID)], testCase.name)
            } else {
                do {
                    try await connection.submitQueuedReply(message)
                    XCTFail("\(testCase.name): a refused item must not take fresh Chat.")
                } catch ConversationError.closed {
                } catch {
                    XCTFail("\(testCase.name): unexpected \(error)")
                }
                let pending = await connection.outbox.pending
                XCTAssertTrue(pending.isEmpty, testCase.name)
            }
            XCTAssertTrue(server.received.contains { $0.method == .get && $0.path == "/v2/items/i" },
                          "\(testCase.name): the item is read before deciding.")
            XCTAssertFalse(server.received.contains { $0.path.hasSuffix("/replies") }, testCase.name)
        }
    }

    /// Work restored into the outbox before a relaunch has never been sent. A
    /// relaunched connection restores it from disk and drains it only after a
    /// fresh read confirms the item takes Chat; a refusing item gets no write.
    func testRestoredFreshOutboxReplyDrainsOnlyAfterConfirmedEligibility() async throws {
        let accepting = V2Fixture.item("i", rev: 1, rankKey: "a")
        let process = V2Fixture.item("i", rev: 2, rankKey: "a",
            message: #"{"title":"Notice","body":"b","sender_kind":"process"}"#,
            chat: #"{"available":false,"started":false}"#)
        for (name, relaunchItem, expectsWrite) in [("refusing", process, false), ("accepting", accepting, true)] {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let (repository, context, binding) = try repository(v2: true)
            try type("staged before relaunch", repository, binding, context)
            let message = try repository.queueChatMessage(binding, context: context)
            let operation = try XCTUnwrap(message.operationID)
            let server = FakeClientAPIServer()
            server.inboxItems = [accepting]
            server.replyEntry = { revision in
                #"{"entry_id":"accepted","item_id":"i","rev":\#(revision),"position":1,"kind":"reply","author":"person","request_revision":1,"text":"staged before relaunch","files":[]}"#
            }
            // Before the relaunch: staged in the saved outbox, never sent.
            do {
                let first = try ClientAPIv2Connection(transport: server, repository: repository,
                    context: context, directory: directory, errors: RecordingErrorLogV2(), foregroundOnlyWrites: true,
                    outboxWaitBeforeRetry: { _, _ in try await Task.sleep(for: .seconds(3600)) })
                try await first.submitQueuedReply(message)
                let staged = await first.outbox.pending
                XCTAssertEqual(staged.map(\.id), [operation], name)
                XCTAssertFalse(staged.contains(where: ClientAPIv2Connection.isReconciling), name)
            }
            func replyWrites() -> [APIRequest] {
                server.received.filter { $0.method != .get && $0.path == "/v2/items/i/replies" }
            }
            XCTAssertTrue(replyWrites().isEmpty, name)

            // After the relaunch the item is \(name); the restored entry drains
            // only if a fresh read confirms Chat.
            server.inboxItems = [relaunchItem]
            let relaunched = try ClientAPIv2Connection(transport: server, repository: repository,
                context: context, directory: directory, errors: RecordingErrorLogV2(), foregroundOnlyWrites: true,
                outboxWaitBeforeRetry: { _, _ in try await Task.sleep(for: .seconds(3600)) })
            let restored = await relaunched.outbox.pending
            XCTAssertEqual(restored.map(\.id), [operation], "\(name): restored from disk")
            let run = Task { await relaunched.runForeground() }
            let deadline = ContinuousClock.now + .seconds(2)
            while replyWrites().isEmpty, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            run.cancel()
            await run.value
            if expectsWrite {
                // Delivery is once per key: recovery and the outbox can rarely
                // both submit, but every write carries the saved key and body,
                // so the server applies it once.
                let writes = replyWrites()
                XCTAssertFalse(writes.isEmpty, name)
                XCTAssertTrue(writes.allSatisfy { $0.idempotencyKey == operation }, name)
                XCTAssertEqual(Set(writes.compactMap(\.body)).count, 1, "\(name): one frozen body")
            } else {
                XCTAssertTrue(replyWrites().isEmpty, "\(name): no Chat write to a refusing item")
            }
            XCTAssertTrue(server.received.contains { $0.method == .get && $0.path == "/v2/items/i" },
                          "\(name): the item is read before deciding")
        }
    }

    /// The outbox gate itself: unconfirmed and refusing items hold fresh
    /// replies; a read that omits availability doesn't confirm; real
    /// reconciliation (unknown outcome) still resends.
    func testFreshReplyGateNeedsExplicitAvailabilityAndExemptsReconciliation() async throws {
        let (repository, context, binding) = try repository(v2: true)
        try type("gate", repository, binding, context)
        let message = try repository.queueChatMessage(binding, context: context)
        let server = FakeClientAPIServer()
        server.inboxItems = [V2Fixture.item("i", rev: 1, rankKey: "a")]
        let connection = try ClientAPIv2Connection(transport: server, repository: repository,
            context: context, directory: nil, errors: RecordingErrorLogV2(), foregroundOnlyWrites: true,
            outboxWaitBeforeRetry: { _, _ in try await Task.sleep(for: .seconds(3600)) })
        try await connection.submitQueuedReply(message)
        let pending = await connection.outbox.pending
        let staged = try XCTUnwrap(pending.first)
        XCTAssertTrue(connection.replyMayLeave(staged))

        server.inboxItems = [V2Fixture.item("i", rev: 2, rankKey: "a", chat: #"{"started":false}"#)]
        let incomplete = try await connection.confirmChatEligibility(ExactText("i"))
        XCTAssertEqual(incomplete, .unknown)
        XCTAssertFalse(connection.replyMayLeave(staged), "An incomplete read doesn't confirm.")

        var reconciling = staged
        reconciling.outcomeUnknown = true
        XCTAssertTrue(connection.replyMayLeave(reconciling), "Same-key reconciliation still resends.")

        server.inboxItems = []
        do {
            _ = try await connection.confirmChatEligibility(ExactText("i"))
            XCTFail("A missing item must not confirm.")
        } catch {}
        XCTAssertFalse(connection.replyMayLeave(staged))
    }

    func testAgentExitRefusesAStaleChatWriteAndKeepsItsText() async throws {
        let (repository, context, binding) = try repository(v2: true)
        try type("unsent Chat", repository, binding, context)
        let message = try repository.queueChatMessage(binding, context: context)
        let server = FakeClientAPIServer()
        server.inboxItems = [V2Fixture.item("i", rev: 1, rankKey: "a")]
        let refusal = #"{"error":"already_retracted","reason":"asking_agent_exited","retryable":false}"#
        server.nextWriteFailures = [APIError(status: 409, body: Data(refusal.utf8),
                                             requestID: "exit", retryAfter: nil)]
        let connection = try ClientAPIv2Connection(transport: server, repository: repository,
            context: context, directory: nil, errors: RecordingErrorLogV2())
        try await connection.submitQueuedReply(message)
        let rejected = ConversationDraft.Disposition.rejected(ExactText("asking_agent_exited"))
        let deadline = ContinuousClock.now + .seconds(2)
        while try repository.queuedChatMessages(context: context).first?.disposition != rejected,
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let thread = try XCTUnwrap(repository.conversationSnapshot(context: context).threads[binding.request])
        XCTAssertEqual(thread.queuedMessages?.first?.text, ExactText("unsent Chat"))
        XCTAssertEqual(thread.queuedMessages?.first?.disposition, rejected)
        XCTAssertTrue(thread.isAgentExitRetracted)
        XCTAssertFalse(thread.isComposerOpen)
        XCTAssertEqual(server.received.filter { $0.method == .post }.map(\.path), ["/v2/items/i/replies"])
    }

    func testOneMessagesOutcomeLeavesTheOthersAlone() throws {
        let (repository, context, binding) = try repository(v2: true)
        var ids: [UUID] = []
        for text in ["one", "two"] {
            try type(text, repository, binding, context)
            ids.append(try XCTUnwrap(repository.queueChatMessage(binding, context: context).operationID))
        }
        try repository.recordQueuedChatMessage(ids[0], in: binding.request,
                                               disposition: .rejected(ExactText("too_large")), context: context)
        let queue = try XCTUnwrap(repository.conversationSnapshot(context: context).threads[binding.request]?.queuedMessages)
        XCTAssertEqual(queue[0].disposition, .rejected(ExactText("too_large")))
        XCTAssertEqual(queue[0].text, ExactText("one"), "A refused message keeps its text.")
        XCTAssertEqual(queue[1].disposition, .submitting(ids[1]))
    }

    func testTodaysThreadsDoNotQueueAndAnEmptyComposerSendsNothing() throws {
        let (today, context, binding) = try repository(v2: false)
        try type("hello", today, binding, context)
        XCTAssertThrowsError(try today.queueChatMessage(binding, context: context),
                             "The current protocol keeps one send per revision.")
        let (v2, v2Context, v2Binding) = try repository(v2: true)
        XCTAssertThrowsError(try v2.queueChatMessage(v2Binding, context: v2Context))
    }

    func testTheOutboxSendsAQueuedMessageUnderItsOwnId() async throws {
        let server = FakeClientAPIServer()
        let persistence = MemoryOutboxPersistence()
        server.persistedKeys = { persistence.keys }
        let box = try ActionOutbox(persistence: persistence, transport: server, outcomes: RecordingOutcomes(),
                                   errors: RecordingErrorLogV2(), startsPaused: true, waitBeforeRetry: { _, _ in try await Task.sleep(for: .seconds(3600)) })
        let id = UUID()
        let write = FrozenWrite(method: .post, path: "/v2/items/i/replies", body: Data(#"{"text":"one"}"#.utf8))
        let entry = try await box.submit(target: "i", operation: "reply", write: write, idempotencyKey: id)
        let again = try await box.submit(target: "i", operation: "reply", write: write, idempotencyKey: id)
        XCTAssertEqual(entry.idempotencyKey, id)
        XCTAssertEqual(again.idempotencyKey, id, "Handing the same message over twice queues it once.")
        // Both handoffs must happen while the message is still pending. A
        // successful send removes it, so a later handoff may legitimately send
        // the same server-idempotent request again.
        let pending = await box.pending
        XCTAssertEqual(pending.map(\.idempotencyKey), [id])
        await box.resumeSending()
        await box.flush()
        XCTAssertEqual(server.received.map(\.idempotencyKey), [id])
    }

    // MARK: #384 review B-6 and B-7, L-28 and L-30

    private func restoreProjection(_ repository: ClientRepository, _ context: ProfileContext,
                                   entries: [String] = []) throws {
        let store = ServerModelV2Store(fileURL: nil)
        try store.apply(kind: "item", rev: 1, data: V2Fixture.json(V2Fixture.item("i", rev: 1, rankKey: "a")))
        if !entries.isEmpty { try store.open("i") }
        for (index, entry) in entries.enumerated() {
            try store.apply(kind: "entry", rev: UInt64(index + 2), data: V2Fixture.json(entry))
        }
        try repository.restoreCachedServerState(ServerModelV2Projection.cachedState(store.snapshot, identity: identity),
                                                context: context)
    }

    private func queue(_ repository: ClientRepository, _ context: ProfileContext) throws -> [ConversationDraft] {
        try repository.conversationSnapshot(context: context).threads[
            RequestKey(accountScope: identity.personID, senderID: ExactText("agent-app"), messageID: ExactText("i"))
        ]?.queuedMessages ?? []
    }

    func testQueuedMessagesSurviveTheNextProjectionRestoreAndARelaunch() throws {
        let persistence = MemoryPendingActionPersistence()
        let context = ProfileContext(identity: identity, transportMode: .relay)
        let repository = try ClientRepository(context: context, persistence: persistence)
        try restoreProjection(repository, context)
        let key = RequestKey(accountScope: identity.personID, senderID: ExactText("agent-app"), messageID: ExactText("i"))
        let binding = ConversationBinding(request: key, revision: 1)
        try type("one", repository, binding, context)
        let message = try repository.queueChatMessage(binding, context: context)
        try repository.recordQueuedChatMessage(try XCTUnwrap(message.operationID), in: key,
                                               disposition: .rejected(ExactText("too_large")), context: context)

        try restoreProjection(repository, context)
        XCTAssertEqual(try queue(repository, context).map(\.text.rawValue), ["one"],
                       "The next projection restore keeps the queue.")

        let relaunched = try ClientRepository(context: context, persistence: persistence)
        try restoreProjection(relaunched, context)
        let kept = try queue(relaunched, context)
        XCTAssertEqual(kept.map(\.text.rawValue), ["one"], "A relaunch keeps the queue.")
        XCTAssertEqual(kept.first?.operationID, message.operationID, "With the id it was saved under.")
        XCTAssertEqual(kept.first?.disposition, .rejected(ExactText("too_large")), "And the refusal.")
    }

    func testAQueuedMessageLeavesTheQueueOnceItsEntryIsHeld() throws {
        let (repository, context, binding) = try repository(v2: true)
        try type("one", repository, binding, context)
        let operation = try XCTUnwrap(repository.queueChatMessage(binding, context: context).operationID)
        try repository.recordQueuedChatMessage(operation, in: binding.request,
            disposition: .acceptedPendingReplay(operation: operation, turn: ExactText("e1")), context: context)
        try restoreProjection(repository, context,
                              entries: [V2Fixture.entry("e1", item: "i", rev: 2, position: 1, author: "person", text: "one")])
        XCTAssertTrue(try queue(repository, context).isEmpty)
    }

    func testRetryActsOnTheRefusedMessageByItsIdAndLeavesTheComposerAlone() throws {
        let (repository, context, binding) = try repository(v2: true)
        var ids: [UUID] = []
        for text in ["one", "two"] {
            try type(text, repository, binding, context)
            ids.append(try XCTUnwrap(repository.queueChatMessage(binding, context: context).operationID))
        }
        try repository.recordQueuedChatMessage(ids[0], in: binding.request,
                                               disposition: .rejected(ExactText("unavailable")), context: context)
        try type("still typing", repository, binding, context)

        let retried = try repository.retryQueuedChatMessage(ids[0], in: binding.request, context: context)
        XCTAssertEqual(retried.operationID, ids[0], "Retry keeps the message's id.")
        XCTAssertEqual(retried.text, ExactText("one"))
        let thread = try XCTUnwrap(repository.conversationSnapshot(context: context).threads[binding.request])
        XCTAssertEqual(thread.queuedMessages?.map(\.disposition), [.submitting(ids[0]), .submitting(ids[1])])
        XCTAssertEqual(thread.drafts[1]?.text, ExactText("still typing"), "The composer is not sent.")
    }

    func testEditReturnsTheRefusedMessageToTheComposerWithoutLosingTypedText() throws {
        let (repository, context, binding) = try repository(v2: true)
        try type("one", repository, binding, context)
        let operation = try XCTUnwrap(repository.queueChatMessage(binding, context: context).operationID)
        XCTAssertThrowsError(try repository.editQueuedChatMessage(operation, in: binding.request, context: context),
                             "Only a refused message can be edited.")
        try repository.recordQueuedChatMessage(operation, in: binding.request,
                                               disposition: .rejected(ExactText("too_large")), context: context)
        try type("and more", repository, binding, context)

        try repository.editQueuedChatMessage(operation, in: binding.request, context: context)
        let thread = try XCTUnwrap(repository.conversationSnapshot(context: context).threads[binding.request])
        XCTAssertEqual(thread.drafts[1]?.text, ExactText("one\n\nand more"))
        XCTAssertNil(thread.queuedMessages)
    }

    func testQueuedTextStaysOutOfTheServerCache() throws {
        let (repository, context, binding) = try repository(v2: true)
        try type("private words", repository, binding, context)
        try repository.queueChatMessage(binding, context: context)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let connection = try ClientAPIv2Connection(transport: FakeClientAPIServer(), repository: repository,
            context: context, directory: directory, errors: NoopErrorLog())
        try connection.model.apply(kind: "item", rev: 1,
            data: V2Fixture.json(V2Fixture.item("i", rev: 1, rankKey: "a")))
        let model = directory.appendingPathComponent("server-model-v2.json")
        let encoded = String(decoding: try Data(contentsOf: model), as: UTF8.self)
        XCTAssertFalse(encoded.contains("private words"))
        XCTAssertEqual(try repository.queuedChatMessages(context: context).map(\.text.rawValue), ["private words"])
    }

    func testTheOutboxResendsARefusedWriteHandedOverAgainUnderItsKey() async throws {
        let server = FakeClientAPIServer()
        server.nextWriteFailures = [APIError(status: 413, token: .payloadTooLarge, retryable: false, requestID: "r")]
        let persistence = MemoryOutboxPersistence()
        server.persistedKeys = { persistence.keys }
        let outcomes = RecordingOutcomes()
        let box = try ActionOutbox(persistence: persistence, transport: server, outcomes: outcomes,
                                   errors: RecordingErrorLogV2(), waitBeforeRetry: { _, _ in try await Task.sleep(for: .seconds(3600)) })
        let id = UUID()
        let write = FrozenWrite(method: .post, path: "/v2/items/i/replies", body: Data(#"{"text":"one"}"#.utf8))
        try await box.submit(target: "item:i", operation: "reply", write: write, idempotencyKey: id)
        var deadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < deadline, outcomes.rejected.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        let again = try await box.submit(target: "item:i", operation: "reply", write: write, idempotencyKey: id)
        XCTAssertNil(again.failure)
        deadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < deadline, outcomes.accepted.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(server.received.map(\.idempotencyKey), [id, id], "Retry resends under the same key.")
        let failed = await box.failedWrites
        XCTAssertTrue(failed.isEmpty)
    }
}
