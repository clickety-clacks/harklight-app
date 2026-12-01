import AttentionDomain
import Foundation
@testable import HarklightNativeRelay
import XCTest

private func soon(_ message: String, file: StaticString = #filePath, line: UInt = #line,
                  _ condition: @escaping () async -> Bool) async {
    let deadline = ContinuousClock.now + .seconds(3)
    while ContinuousClock.now < deadline {
        if await condition() { return }
        try? await Task.sleep(for: .milliseconds(5))
    }
    XCTFail("Timed out: \(message)", file: file, line: line)
}

/// Serves `GET /v2/me` and passes everything else to the fake server.
private final class WithMe: ClientAPITransport, @unchecked Sendable {
    let server: FakeClientAPIServer
    var me: String?
    /// Fails this many `/v2/me` reads first.
    var failMe = 0
    var refuseShared = false
    var offline = false
    var meFailure: APIError?
    private(set) var meReads = 0
    init(_ server: FakeClientAPIServer, me: String?) {
        self.server = server
        self.me = me
    }
    func send(_ request: APIRequest) async throws -> APIResponse {
        if offline { throw URLError(.notConnectedToInternet) }
        if refuseShared && request.sharedMessages { throw Self.sharedUnavailable }
        guard request.path == "/v2/me" else { return try await server.send(request) }
        meReads += 1
        if let meFailure { throw meFailure }
        if failMe > 0 { failMe -= 1; throw URLError(.networkConnectionLost) }
        guard let me else { throw URLError(.notConnectedToInternet) }
        return APIResponse(status: 200, requestID: "req-me", body: Data(me.utf8))
    }
    func changeFeed(after: Rev) -> AsyncThrowingStream<FeedEvent, any Error> { server.changeFeed(after: after) }
    func changeFeed(after: Rev, continuation: String) -> AsyncThrowingStream<FeedEvent, any Error> {
        if refuseShared {
            return AsyncThrowingStream { $0.finish(throwing: Self.sharedUnavailable) }
        }
        return server.changeFeed(after: after)
    }
    func changeBatch(after: Rev) async throws -> FeedBatch { try await server.changeBatch(after: after) }
    func changeBatch(after: Rev, continuation: String) async throws -> FeedBatch {
        if refuseShared { throw Self.sharedUnavailable }
        return try await server.changeBatch(after: after)
    }

    private static var sharedUnavailable: APIError {
        APIError(status: 400, token: .unsupported, retryable: false, requestID: nil)
    }
}

/// Refuses every request, as with no connection.
private struct Offline: ClientAPITransport {
    func send(_ request: APIRequest) async throws -> APIResponse { throw URLError(.notConnectedToInternet) }
    func changeFeed(after: Rev) -> AsyncThrowingStream<FeedEvent, any Error> {
        AsyncThrowingStream { $0.finish(throwing: URLError(.notConnectedToInternet)) }
    }
    func changeBatch(after: Rev) async throws -> FeedBatch { throw URLError(.notConnectedToInternet) }
}

/// The v2 lifecycle's composition root (B3): Sync, the outbox, `/v2/me`
/// and publishing the model into the app's repository.
final class ClientAPIv2ConnectionTests: XCTestCase {
    private let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
                                           personID: ExactText("person-A"), deviceID: ExactText("installation-A"))
    private let me = #"{"account":{"state":"active"},"features":{},"limits":{"upload_cap_bytes_per_file":1,"inline_decoded_bytes_per_entry":1,"retention_days":30,"answer_ui_limits":{"document_bytes":262144,"requires":16,"illustrations":128,"primitives_per_illustration":2048,"primitives_total":4096,"inputs":64,"actions":256,"scene_nodes":1024,"scene_depth":32,"result_nodes":1024,"result_depth":32,"result_point_path":32,"array_items":1024,"object_members":512,"identifier_bytes":256}}}"#

    private lazy var context = ProfileContext(identity: identity, transportMode: .relay)

    private func connection(_ transport: any ClientAPITransport, _ repository: ClientRepository,
                            directory: URL? = nil,
                            errors: any ErrorLogging = RecordingErrorLogV2()) throws -> ClientAPIv2Connection {
        try ClientAPIv2Connection(transport: transport, repository: repository, context: context,
                                  directory: directory, errors: errors,
                                  waitBeforeRetry: { _ in try await Task.sleep(for: .milliseconds(20)) },
                                  outboxWaitBeforeRetry: { _, _ in try await Task.sleep(for: .seconds(3600)) },
                                  meWaitBeforeRetry: { _ in try await Task.sleep(for: .milliseconds(10)) })
    }

    private func itemIDs(_ repository: ClientRepository) throws -> Set<String> {
        Set(try repository.snapshot(context: context).requests.keys.map(\.messageID.rawValue))
    }

    func testForegroundReadsTheRulesThenPublishesTheBaselineAndEveryChange() async throws {
        let server = FakeClientAPIServer()
        server.inboxItems = [V2Fixture.item("a", rev: 1, rankKey: "a")]
        let repository = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        let v2 = try connection(WithMe(server, me: me), repository)
        let run = Task { await v2.runForeground() }
        await soon("the baseline is published") { (try? self.itemIDs(repository)) == ["a"] }
        let rules = try repository.snapshot(context: context).answerScreenRules
        XCTAssertEqual(rules.limits.documentBytes, 262_144, "The published limits are in force.")
        XCTAssertTrue(rules.degradesUnshowableScreens)

        await soon("the feed is open") { server.openFeedCount == 1 }
        _ = server.commit("item", V2Fixture.item("b", rev: Int(server.head) + 1, rankKey: "b"))
        await soon("the change is published") { (try? self.itemIDs(repository)) == ["a", "b"] }
        run.cancel()
    }

    func testPushCatchesUpFromTheDurablePositionAndSkipsOlderRevisions() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = FakeClientAPIServer()
        let repository = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        let v2 = try connection(WithMe(server, me: me), repository, directory: directory)
        try await v2.refreshMe()
        try await v2.catchUp()
        let baseline = try XCTUnwrap(v2.model.heldCursor)
        let initialBatchCount = server.batchPositions.count
        let revision = server.commit("item", V2Fixture.item("push", rev: Int(baseline) + 1, rankKey: "a"))

        let atCursor = try await v2.catchUp(forPushRevision: baseline)
        XCTAssertFalse(atCursor)
        XCTAssertEqual(server.batchPositions.count, initialBatchCount)
        let newer = try await v2.catchUp(forPushRevision: revision)
        XCTAssertTrue(newer)
        XCTAssertEqual(server.batchPositions.last, baseline)
        XCTAssertEqual(v2.model.heldCursor, revision)
        XCTAssertEqual(try itemIDs(repository), ["push"])
        let older = try await v2.catchUp(forPushRevision: baseline)
        XCTAssertFalse(older)
        XCTAssertEqual(server.batchPositions.count, initialBatchCount + 1)

        try FileManager.default.removeItem(at: directory.appendingPathComponent("server-model-v2.json"))
        let afterRemoval = try await v2.catchUp(forPushRevision: revision)
        XCTAssertFalse(afterRemoval)
        XCTAssertEqual(server.batchPositions.count, initialBatchCount + 2,
                       "An in-memory cursor cannot skip a push after its saved model is gone.")
    }

    func testForegroundDoesNotStartSyncOrSavedWritesBeforeMe() async throws {
        let server = FakeClientAPIServer()
        server.inboxItems = [V2Fixture.item("a", rev: 1, rankKey: "a")]
        let repository = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        let transport = WithMe(server, me: nil)
        let v2 = try connection(transport, repository)
        _ = try v2.model.configureSharedMessages(serverID: ExactText("server"))
        let item = RequestKey(accountScope: identity.personID, senderID: ExactText("agent-app"),
                              messageID: ExactText("a"))
        let key = try repository.enqueueMessageOpen(item, requestRevision: 1, context: context).id
        _ = try await v2.outbox.submit(target: "item:a", operation: "mark_seen",
            write: ClientAPIWrites.seen(itemID: item.messageID).write, idempotencyKey: key)
        let run = Task { await v2.runForeground() }
        defer { run.cancel() }
        await soon("startup retries discovery") { transport.meReads >= 2 }
        XCTAssertNil(v2.model.heldCursor)
        XCTAssertTrue(server.received.isEmpty, "Neither Sync nor the saved write uses an unnegotiated scope.")
        transport.me = me
        await soon("the baseline is published") { (try? self.itemIDs(repository)) == ["a"] }
        await soon("the saved write is sent") { server.received.contains { $0.idempotencyKey == key } }
    }

    func testBackgroundCatchUpRenegotiatesAfterSharedOptInIsWithdrawn() async throws {
        let server = FakeClientAPIServer()
        server.inboxItems = [V2Fixture.item("ordinary", rev: 1, rankKey: "a")]
        let repository = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        let transport = WithMe(server, me: me)
        let v2 = try connection(transport, repository)
        try await v2.refreshMe()
        _ = try v2.model.configureSharedMessages(serverID: ExactText("server"))
        try v2.model.rebaseline(items: [], counts: APICounts(unresolved: 0),
                                position: 40, continuation: ExactText("old-token"))
        transport.refuseShared = true

        try await v2.catchUp()

        XCTAssertEqual(transport.meReads, 2)
        XCTAssertNil(v2.model.snapshot.sharedContinuation)
        XCTAssertEqual(try itemIDs(repository), ["ordinary"])
        XCTAssertEqual(v2.model.heldCursor, server.head)
    }

    func testForegroundReconnectRebaselinesWhenSharedOptInIsWithdrawn() async throws {
        let server = FakeClientAPIServer()
        let ordinary = V2Fixture.item("ordinary", rev: 1, rankKey: "a")
        server.commit("item", ordinary)
        server.inboxItems = [ordinary]
        let repository = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        let sharedMe = #"{"account":{"state":"active"},"server":{"id":"server"},"principal":{"person_id":"person-A","organization_ids":["org"]},"features":{"shared_messages":true}}"#
        let transport = WithMe(server, me: sharedMe)
        let v2 = try connection(transport, repository)
        _ = try v2.model.configureSharedMessages(serverID: ExactText("server"))
        try v2.model.rebaseline(items: [], counts: APICounts(unresolved: 0),
                                position: 1, continuation: ExactText("old-token"))
        let run = Task { await v2.runForeground() }
        defer { run.cancel() }
        await soon("the shared feed opens") { v2.sync.feedStatus.openingCount == 1 }
        XCTAssertNotNil(v2.model.snapshot.sharedContinuation)

        transport.me = me
        transport.refuseShared = true
        server.failFeeds(URLError(.networkConnectionLost))

        await soon("the feed reopens in legacy scope") { v2.sync.feedStatus.openingCount == 2 }
        XCTAssertNil(v2.model.snapshot.sharedServerID)
        XCTAssertNil(v2.model.snapshot.sharedContinuation)
        XCTAssertEqual(try itemIDs(repository), ["ordinary"])
        XCTAssertEqual(server.received.filter { $0.path == "/v2/inbox" }.map(\.sharedMessages), [false])
        server.commit("item", V2Fixture.item("later", rev: 2, rankKey: "b"))
        await soon("the legacy feed applies live changes") { (try? self.itemIDs(repository)) == ["ordinary", "later"] }
    }

    func testARelaunchShowsTheSavedModelUnderTheSavedRulesBeforeAnyRequest() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = FakeClientAPIServer()
        server.inboxItems = [V2Fixture.item("a", rev: 1, rankKey: "a")]
        let first = try connection(WithMe(server, me: me), try ClientRepository(context: context,
            persistence: MemoryPendingActionPersistence()), directory: directory)
        let run = Task { await first.runForeground() }
        await soon("saved") { first.model.heldCursor != nil && first.presentation.hasRules }
        run.cancel()

        let repository = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        let relaunched = try connection(Offline(), repository, directory: directory)
        let offline = Task { await relaunched.runForeground() }
        await soon("the saved model is shown") { (try? self.itemIDs(repository)) == ["a"] }
        XCTAssertEqual(try repository.snapshot(context: context).answerScreenRules.limits.documentBytes, 262_144,
                       "Under the saved rules.")
        offline.cancel()
    }

    /// #393 review M1: one failed `/v2/me` read does not leave the session
    /// unpublished; it is read again until it succeeds, and its record resolves.
    func testAFailedRulesReadIsRetriedUntilTheModelCanBePublished() async throws {
        let server = FakeClientAPIServer()
        server.inboxItems = [V2Fixture.item("a", rev: 1, rankKey: "a")]
        let repository = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        let transport = WithMe(server, me: me)
        transport.failMe = 2
        let errors = RecordingErrorLogV2()
        let v2 = try connection(transport, repository, errors: errors)
        let run = Task { await v2.runForeground() }
        await soon("published after the retries") { (try? self.itemIDs(repository)) == ["a"] }
        XCTAssertEqual(transport.meReads, 3)
        XCTAssertEqual(errors.reports.filter { $0.operation == "me" }.count, 2)
        XCTAssertTrue(errors.resolutions.contains("snapshot.me"), "The record resolves once it is read.")
        run.cancel()
    }

    func testReadingRulesLeavesACacheSaveFailureOpenUntilASaveSucceeds() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = directory.appendingPathComponent("me-v2.json")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)

        let repository = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        let errors = RecordingErrorLogV2()
        let v2 = try connection(WithMe(FakeClientAPIServer(), me: me), repository,
                                directory: directory, errors: errors)
        try await v2.refreshMe()

        XCTAssertEqual(errors.reports.filter { $0.operation == "me_save" && $0.phase == "save" }.count, 1)
        XCTAssertTrue(errors.resolutions.contains("snapshot.me"))
        XCTAssertFalse(errors.resolutions.contains("snapshot.me_save"))

        try FileManager.default.removeItem(at: cache)
        try await v2.refreshMe()

        XCTAssertEqual(try Data(contentsOf: cache), Data(me.utf8))
        XCTAssertTrue(errors.resolutions.contains("snapshot.me_save"))
    }

    func testFrozenSeenDoesNotSendAfterAnObservedSubstantiveEdit() async throws {
        let persistence = MemoryPendingActionPersistence()
        let repository = try ClientRepository(context: context, persistence: persistence)
        let server = FakeClientAPIServer()
        let v2 = try connection(server, repository)
        let key = RequestKey(accountScope: identity.personID, senderID: ExactText("agent-app"),
                             messageID: ExactText("a"))
        let original = V2Fixture.item("a", rev: 1, rankKey: "a",
                                      message: #"{"message_type":"fyi","title":"Original"}"#)
        let edited = V2Fixture.item("a", rev: 2, rankKey: "a",
                                    message: #"{"message_type":"fyi","title":"Edited"}"#)
            .replacingOccurrences(of: #""request_revision":1"#, with: #""request_revision":2"#)
        func observe(_ value: String, at revision: UInt64) throws {
            let item = try APIItem(json: V2Fixture.json(value))
            try v2.model.rebaseline(items: [item], counts: APICounts(unresolved: 1), position: revision)
            try repository.restoreCachedServerState(
                ServerModelV2Projection.cachedState(v2.model.snapshot, identity: identity), context: context)
        }

        try observe(original, at: 1)
        await v2.outbox.pauseSending()
        let queued = try repository.enqueueMessageOpen(key, requestRevision: 1, context: context)
        await v2.sendSavedContentOpens()
        let frozen = await v2.outbox.pending
        XCTAssertEqual(frozen.map(\.id), [queued.id])

        try observe(edited, at: 2)
        XCTAssertTrue(try repository.snapshot(context: context).pendingMessageOpens.isEmpty)
        await v2.outbox.resumeSending()
        await v2.outbox.flush()
        await soon("the obsolete frozen write is removed") { await v2.outbox.pending.isEmpty }
        XCTAssertFalse(server.received.contains { $0.method == .post && $0.path.hasSuffix("/seen") })
    }

    func testUpgradeDoesNotReplayLegacyOpensFromEitherQueue() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = MemoryPendingActionPersistence()
        let oldStore = try ClientRepository(context: context, persistence: persistence)
        let message = #"{"message_type":"fyi","title":"Bulletin"}"#
        let key = RequestKey(accountScope: identity.personID, senderID: ExactText("agent-app"),
                             messageID: ExactText("legacy"))
        let navigation = try oldStore.enqueueMessageOpen(key, requestRevision: 1, context: context)
        let alreadyFrozen = UUID()
        let bytes = try XCTUnwrap(persistence.load(identity: identity))
        var plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: bytes, options: [], format: nil)
            as? [String: Any])
        var opens = try XCTUnwrap(plist["messageOpens"] as? [[String: Any]])
        opens[0].removeValue(forKey: "explicitlyMarkedSeen")
        plist["messageOpens"] = opens
        try persistence.commit(PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0),
                               identity: identity)
        let frozen = ClientAPIWrites.seen(itemID: key.messageID)
        let outbox = FileOutboxPersistence(url: directory.appendingPathComponent("outbox-v2.json"))
        try outbox.save([navigation.id, alreadyFrozen].map {
            OutboxEntry(idempotencyKey: $0, target: frozen.target, operation: frozen.operation,
                        write: frozen.write, createdAt: Date(), outcomeUnknown: false, attempts: 0)
        })

        let reopened = try ClientRepository(context: context, persistence: persistence)
        let server = FakeClientAPIServer()
        server.inboxItems = [V2Fixture.item("legacy", rev: 1, rankKey: "a", message: message),
            V2Fixture.item("historical", rev: 2, rankKey: "b", message: message)
                .replacingOccurrences(of: #""seen":false"#, with: #""seen":true"#)]
        let v2 = try connection(WithMe(server, me: me), reopened, directory: directory)
        let run = Task { await v2.runForeground() }
        defer { run.cancel() }
        await soon("the upgrade baseline is published") { (try? self.itemIDs(reopened)) == ["legacy", "historical"] }
        await v2.sendSavedContentOpens()
        let snapshot = try reopened.snapshot(context: context)
        XCTAssertTrue(snapshot.pendingMessageOpens.isEmpty)
        XCTAssertTrue(try outbox.load().isEmpty)
        XCTAssertFalse(server.received.contains { $0.method == .post && $0.path.hasSuffix("/seen") })
        XCTAssertEqual(snapshot.inboxView?.entries.first { $0.key == key }?.itemSeen, false)
        XCTAssertEqual(snapshot.inboxView?.entries.first { $0.key.messageID == ExactText("historical") }?.itemSeen, true)
    }

    /// #393 review M2 (L-29): writes saved before a relaunch are sent once,
    /// under their saved keys, when the connection starts; refused ones stay
    /// failed until the person retries.
    func testSavedWritesAreSentOnceAfterARelaunchAndRefusedOnesStayFailed() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = MemoryPendingActionPersistence()
        let repository = try ClientRepository(context: context, persistence: persistence)
        let key = RequestKey(accountScope: identity.personID, senderID: ExactText("agent-app"), messageID: ExactText("a"))
        let seen = try repository.enqueueMessageOpen(key, requestRevision: 1, context: context)
        let offline = try connection(Offline(), repository, directory: directory)
        let pending = try await offline.outbox.submit(target: "item:a", operation: "mark_seen",
            write: ClientAPIWrites.seen(itemID: key.messageID).write, idempotencyKey: seen.id)
        await soon("its first send ended") { await offline.outbox.pending.first?.attempts == 1 }

        let refusing = FakeClientAPIServer()
        refusing.nextWriteFailures = [APIError(status: 409, token: .alreadyAnswered, retryable: false, requestID: "r")]
        let refusedBox = try ClientAPIv2Connection(transport: refusing, repository: try ClientRepository(
            context: context, persistence: MemoryPendingActionPersistence()), context: context,
            directory: directory.appendingPathComponent("other"), errors: RecordingErrorLogV2(),
            outboxWaitBeforeRetry: { _, _ in try await Task.sleep(for: .seconds(3600)) })
        let refused = try await refusedBox.outbox.submit(target: "item:b", operation: "answer",
            write: FrozenWrite(method: .post, path: "/v2/items/b/answer", body: Data("{}".utf8)))
        await soon("refused") { await refusedBox.outbox.failedWrites.count == 1 }

        let server = FakeClientAPIServer()
        let relaunched = try connection(WithMe(server, me: me), try ClientRepository(context: context,
            persistence: persistence), directory: directory)
        let run = Task { await relaunched.runForeground() }
        await soon("the saved write is sent") { server.received.contains { $0.path == "/v2/items/a/seen" } }
        await soon("and leaves the outbox") { await relaunched.outbox.pending.isEmpty }
        XCTAssertEqual(server.received.filter { $0.method != .get }.map(\.idempotencyKey), [pending.idempotencyKey],
                       "Sent once, under its saved key.")

        let refusedAgain = try connection(WithMe(server, me: me), try ClientRepository(context: context,
            persistence: MemoryPendingActionPersistence()), directory: directory.appendingPathComponent("other"))
        let second = Task { await refusedAgain.runForeground() }
        await soon("the feed is open") { server.openFeedCount >= 1 }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(server.received.contains { $0.path == "/v2/items/b/answer" }, "A refused write is not resent.")
        let failed = await refusedAgain.outbox.failedWrites
        XCTAssertEqual(failed.map(\.idempotencyKey), [refused.idempotencyKey], "It stays failed, with Retry.")
        run.cancel()
        second.cancel()
    }

    /// §5 "Choices and Other": a Server without `choice_notes` refuses a choice
    /// with a note (`400 invalid_field`); the client reads `/v2/me` again and
    /// stops offering notes, and the refused answer stays failed for Edit.
    func testAnOldServersRefusalOfAChoiceNoteRefreshesTheCapability() async throws {
        let withNotes = me.replacingOccurrences(of: #""features":{}"#, with: #""features":{"choice_notes":true}"#)
        let server = FakeClientAPIServer()
        let transport = WithMe(server, me: withNotes)
        let v2 = try connection(transport, try ClientRepository(context: context,
                                                                persistence: MemoryPendingActionPersistence()))
        try await v2.refreshMe()
        XCTAssertEqual(v2.presentation.answerScreenRules?.choiceNotes, true, "The Server advertised notes.")
        // The Server is downgraded: it no longer advertises them, and refuses a note.
        transport.me = me
        server.nextWriteFailures = [APIError(status: 400, token: .invalidField, retryable: false, requestID: "r")]
        let reads = transport.meReads
        let note = FrozenWrite(method: .post, path: "/v2/items/a/answer",
                               body: Data(#"{"request_revision":1,"choice":"yes","comment":"Friday"}"#.utf8))
        _ = try await v2.outbox.submit(target: "item:a", operation: "answer", write: note)
        await soon("the capability is read again") { transport.meReads > reads }
        await soon("notes are no longer offered") { v2.presentation.answerScreenRules?.choiceNotes == false }
        let failed = await v2.outbox.failedWrites
        XCTAssertEqual(failed.map(\.operation), ["answer"], "The refused answer stays failed, so the person can Edit it.")
    }

    /// Only a choice with a note triggers it: a plain choice refused the same way does not.
    func testOtherInvalidFieldRefusalsDoNotRefreshTheCapability() async throws {
        let server = FakeClientAPIServer()
        let transport = WithMe(server, me: me)
        let v2 = try connection(transport, try ClientRepository(context: context,
                                                                persistence: MemoryPendingActionPersistence()))
        server.nextWriteFailures = [APIError(status: 400, token: .invalidField, retryable: false, requestID: "r")]
        let plain = FrozenWrite(method: .post, path: "/v2/items/a/answer",
                                body: Data(#"{"request_revision":1,"choice":"yes"}"#.utf8))
        _ = try await v2.outbox.submit(target: "item:a", operation: "answer", write: plain)
        await soon("refused") { await v2.outbox.failedWrites.count == 1 }
        XCTAssertEqual(transport.meReads, 0)
    }

    private func failedProfileRead(
        context: ProfileContext? = nil
    ) async throws -> (ClientAPIv2Connection, WithMe, ErrorLogStore) {
        let context = context ?? self.context
        let transport = WithMe(FakeClientAPIServer(), me: me)
        transport.failMe = 1
        let log = ErrorLogStore(fileURL: nil, build: .unavailable)
        let repository = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        let connection = try ClientAPIv2Connection(transport: transport, repository: repository,
            context: context, directory: nil, errors: log,
            meWaitBeforeRetry: { _ in throw CancellationError() })
        let read = await connection.readMeUntilRead()
        XCTAssertFalse(read)
        guard case .failing? = ErrorLogDisplay.inContext(records: log.records, surface: .inbox, now: Date()) else {
            XCTFail("The failed profile read must show Couldn't refresh.")
            return (connection, transport, log)
        }
        return (connection, transport, log)
    }

    private func assertProfileReadRecovered(_ log: ErrorLogStore,
                                            file: StaticString = #filePath, line: UInt = #line) throws {
        let record = try XCTUnwrap(log.records.first, file: file, line: line)
        XCTAssertEqual(log.records.count, 1, "History stays in Settings.", file: file, line: line)
        XCTAssertTrue(record.isResolved, file: file, line: line)
        if case .failing? = ErrorLogDisplay.inContext(records: log.records, surface: .inbox, now: Date()) {
            XCTFail("The refresh banner must disappear.", file: file, line: line)
        }
    }

    func testPullRefreshClearsEarlierProfileReadFailureAndKeepsHistory() async throws {
        let (connection, _, log) = try await failedProfileRead()
        try await connection.catchUp(userInitiated: true)
        try assertProfileReadRecovered(log)
    }

    func testPushRefreshClearsEarlierProfileReadFailureAndKeepsHistory() async throws {
        let (connection, _, log) = try await failedProfileRead()
        _ = try await connection.catchUp(forPushRevision: nil)
        try assertProfileReadRecovered(log)
    }

    func testForegroundActivationClearsEarlierProfileReadFailureAndKeepsHistory() async throws {
        let (connection, _, log) = try await failedProfileRead()
        let foreground = Task { await connection.runForeground() }
        await soon("foreground connected") { connection.sync.hasOpenFeed }
        foreground.cancel()
        await foreground.value
        try assertProfileReadRecovered(log)
    }

    func testPausedAccountPollClearsEarlierProfileReadFailureAndKeepsHistory() async throws {
        let (connection, transport, log) = try await failedProfileRead()
        connection.access.pause()
        transport.me = me.replacingOccurrences(of: "active", with: "paused")
        try await connection.refreshMe()
        XCTAssertEqual(connection.access.state, .paused)
        try assertProfileReadRecovered(log)
    }

    func testRefreshRecoveryStaysWithItsAccountAcrossProfileContexts() async throws {
        let other = ProfileContext(identity: ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
            personID: ExactText("person-B"), deviceID: ExactText("installation-B")), transportMode: .relay)
        let (accountA, _, logA) = try await failedProfileRead()
        let (accountB, _, logB) = try await failedProfileRead(context: other)
        try await accountB.catchUp(userInitiated: true)
        try assertProfileReadRecovered(logB)
        XCTAssertFalse(try XCTUnwrap(logA.records.first).isResolved)

        // A new B failure must also survive A's subsequent recovery.
        logB.report(ErrorLogReport(concern: .snapshot, connectionRole: .request,
            operation: "me", phase: "read", reason: .from(error: URLError(.notConnectedToInternet)), retryable: true))
        try await accountA.catchUp(userInitiated: true)
        try assertProfileReadRecovered(logA)
        XCTAssertTrue(logB.records.contains { !$0.isResolved })
    }

    func testSuccessfulCatchUpKeepsProfileInternalErrorUntilProfileReadSucceeds() async throws {
        let transport = WithMe(FakeClientAPIServer(), me: me)
        transport.meFailure = APIError(status: 500, token: .internalError, retryable: false, requestID: "me-error")
        let log = ErrorLogStore(fileURL: nil, build: .unavailable)
        let repository = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        let connection = try self.connection(transport, repository, errors: log)
        let read = await connection.readMeUntilRead()
        XCTAssertFalse(read)
        XCTAssertFalse(connection.canPollMe)
        try await connection.catchUp(userInitiated: true)
        _ = try await connection.catchUp(forPushRevision: nil)
        guard case let .failing(record)? = ErrorLogDisplay.inContext(records: log.records, surface: .inbox, now: Date()) else {
            return XCTFail("An endpoint-specific failure must retain its Try again action.")
        }
        XCTAssertEqual(record.code, APIErrorToken.internalError.rawValue)
        XCTAssertFalse(connection.canPollMe)

        transport.meFailure = nil
        try await connection.refreshMe(userInitiated: true)
        XCTAssertTrue(connection.canPollMe)
        try assertProfileReadRecovered(log)
    }

    func testFailedCatchUpDoesNotClearEarlierProfileReadFailure() async throws {
        let (connection, transport, log) = try await failedProfileRead()
        transport.offline = true
        do {
            try await connection.catchUp(userInitiated: true)
            XCTFail("Expected the refresh to fail")
        } catch {}
        XCTAssertFalse(try XCTUnwrap(log.records.first { $0.operation == "me" }).isResolved)
    }

    func testSuccessfulPublishClearsOnlyTheRecoveredInboxWarning() async throws {
        let server = FakeClientAPIServer()
        server.inboxItems = [V2Fixture.item("a", rev: 1, rankKey: "a")]
        let persistence = MemoryPendingActionPersistence()
        let repository = try ClientRepository(context: context, persistence: persistence)
        let errors = ErrorLogStore(fileURL: nil, build: .unavailable)
        let v2 = try connection(WithMe(server, me: me), repository, errors: errors)
        try await v2.refreshMe()
        try await v2.catchUp()
        XCTAssertEqual(try itemIDs(repository), ["a"])

        persistence.failNextCommit()
        _ = server.commit("item", V2Fixture.item("b", rev: Int(server.head) + 1, rankKey: "b"))
        try await v2.catchUp()
        XCTAssertEqual(try itemIDs(repository), ["a"])
        guard case let .failing(failure)? = ErrorLogDisplay.inContext(
            records: errors.records, surface: .inbox, now: Date()) else {
            return XCTFail("The local publish failure must remain visible in Inbox.")
        }
        XCTAssertEqual(failure.operation, "publish")
        XCTAssertEqual(failure.phase, "restore")
        XCTAssertEqual(failure.code, "restore_persistence")

        errors.report(ErrorLogReport(concern: .snapshot, connectionRole: .request,
            operation: "me_save", phase: "save", reason: .app("save_failed"), retryable: true))
        _ = server.commit("item", V2Fixture.item("c", rev: Int(server.head) + 1, rankKey: "c"))
        try await v2.catchUp()
        XCTAssertEqual(try itemIDs(repository), ["a", "b", "c"])
        let recovered = try XCTUnwrap(errors.records.first { $0.id == failure.id })
        XCTAssertTrue(recovered.isResolved, "A successful repository restore clears its earlier failure.")
        XCTAssertEqual(errors.records.filter { !$0.isResolved }.map(\.operation), ["me_save"])
    }

    func testRefreshRepublishesTheSavedModelWithoutWaitingForAnotherMessage() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = FakeClientAPIServer()
        server.inboxItems = [V2Fixture.item("a", rev: 1, rankKey: "a")]
        let persistence = MemoryPendingActionPersistence()
        let repository = try ClientRepository(context: context, persistence: persistence)
        let port = AttentionDomainPort(store: repository)
        let errors = ErrorLogStore(fileURL: nil, build: .unavailable)
        let v2 = try connection(WithMe(server, me: me), repository, directory: directory, errors: errors)
        try await v2.refreshMe()
        try await v2.catchUp()

        persistence.failNextCommit()
        let savedRevision = server.commit("item", V2Fixture.item("b", rev: Int(server.head) + 1, rankKey: "b"))
        try await v2.catchUp()
        let visible = try port.observe(context: port.context)
        XCTAssertEqual(visible.requests.map(\.key.messageID.rawValue), ["a"])
        let saved = try XCTUnwrap(visible.requests.first)
        let opened = try XCTUnwrap(port.inspect(context: port.context, request: saved.key).requests.first)
        XCTAssertEqual(opened.title, ExactText("Question"))
        XCTAssertNotNil(opened.selector, "The committed row remains inspectable.")
        let pendingKey = RequestKey(accountScope: saved.key.accountScope, senderID: saved.key.senderID,
                                    messageID: ExactText("b"))
        XCTAssertThrowsError(try port.inspect(context: port.context, request: pendingKey),
                             "The fetched-only row must not acquire an action selector.")
        XCTAssertTrue(try repository.snapshot(context: context).pendingMessageOpens.isEmpty)
        XCTAssertEqual(v2.model.heldCursor, savedRevision)
        let storedModel = ServerModelV2Store(fileURL: directory.appendingPathComponent("server-model-v2.json"))
        XCTAssertEqual(storedModel.heldCursor, savedRevision)
        XCTAssertTrue(errors.records.contains { $0.operation == "publish" && !$0.isResolved })

        try await v2.catchUp(userInitiated: true)
        XCTAssertEqual(server.batchPositions.last, savedRevision)
        XCTAssertEqual(try itemIDs(repository), ["a", "b"])
        XCTAssertFalse(errors.records.contains { $0.operation == "publish" && !$0.isResolved })
        XCTAssertTrue(server.received.allSatisfy { $0.method == .get })
    }

    func testFailedFetchDoesNotBlockRecoveryOfASavedModel() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = FakeClientAPIServer()
        server.inboxItems = [V2Fixture.item("a", rev: 1, rankKey: "a")]
        let persistence = MemoryPendingActionPersistence()
        let repository = try ClientRepository(context: context, persistence: persistence)
        let errors = ErrorLogStore(fileURL: nil, build: .unavailable)
        let v2 = try connection(WithMe(server, me: me), repository, directory: directory, errors: errors)
        try await v2.refreshMe()
        try await v2.catchUp()

        persistence.failNextCommit()
        let revision = server.commit("item", V2Fixture.item("b", rev: Int(server.head) + 1, rankKey: "b"))
        try await v2.catchUp()
        XCTAssertEqual(try itemIDs(repository), ["a"])
        XCTAssertEqual(v2.model.persistedCursor(), revision)
        XCTAssertTrue(errors.records.contains { $0.operation == "publish" && !$0.isResolved })

        server.nextBatchFailure = APIError(status: 503, token: .retryLater, retryable: true, requestID: "req-busy")
        do {
            try await v2.catchUp(userInitiated: true)
            XCTFail("The refresh still needs to report the failed network request.")
        } catch let error as APIError {
            XCTAssertEqual(error.token, .retryLater)
        }

        XCTAssertEqual(try itemIDs(repository), ["a", "b"])
        XCTAssertEqual(v2.model.persistedCursor(), revision)
        XCTAssertFalse(errors.records.contains { $0.operation == "publish" && !$0.isResolved })
        XCTAssertTrue(errors.records.contains { $0.operation == ChangeFeedSync.catchUpOperation && !$0.isResolved })
        XCTAssertTrue(server.received.allSatisfy { $0.method == .get })
    }

    func testFailedModelSaveReplaysFromTheLastDurableCursor() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = FakeClientAPIServer()
        server.inboxItems = [V2Fixture.item("a", rev: 1, rankKey: "a")]
        let repository = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        let v2 = try connection(WithMe(server, me: me), repository, directory: directory)
        try await v2.refreshMe()
        try await v2.catchUp()
        let baseline = try XCTUnwrap(v2.model.persistedCursor())

        let modelFile = directory.appendingPathComponent("server-model-v2.json")
        let savedFile = directory.appendingPathComponent("saved-model.json")
        try FileManager.default.moveItem(at: modelFile, to: savedFile)
        try FileManager.default.createDirectory(at: modelFile, withIntermediateDirectories: false)
        let newRevision = server.commit("item", V2Fixture.item("b", rev: Int(server.head) + 1, rankKey: "b"))
        do {
            try await v2.catchUp()
            XCTFail("A feed batch must not succeed without a saved model.")
        } catch {
            XCTAssertEqual(v2.model.heldCursor, baseline)
            XCTAssertEqual(ServerModelV2Store(fileURL: savedFile).heldCursor, baseline)
            XCTAssertEqual(try itemIDs(repository), ["a"])
        }

        try FileManager.default.removeItem(at: modelFile)
        try FileManager.default.moveItem(at: savedFile, to: modelFile)
        try await v2.catchUp(userInitiated: true)
        XCTAssertEqual(server.batchPositions.last, baseline)
        XCTAssertEqual(v2.model.persistedCursor(), newRevision)
        XCTAssertEqual(try itemIDs(repository), ["a", "b"])
        XCTAssertTrue(server.received.allSatisfy { $0.method == .get })
    }

    func testAFailedPublishRecordsItsCauseByName() {
        XCTAssertEqual(ClientAPIv2Connection.restoreFailure(AttentionStoreError.wrongAccount),
                       .app("restore_wrong_account"))
        XCTAssertEqual(ClientAPIv2Connection.restoreFailure(AttentionStoreError.persistence("private words")),
                       .app("restore_persistence"), "Only the case name, never its text.")
    }
}
