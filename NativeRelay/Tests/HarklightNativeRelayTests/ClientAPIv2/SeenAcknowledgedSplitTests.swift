import AttentionDomain
import Foundation
@testable import HarklightNativeRelay
import XCTest

/// Seen vs Acknowledged (contract revision 3, `HarklightAPIVersion.seenAcknowledgedSplit`). Before the
/// split, `seen` is the checkmark and there is no viewed state. From it, the
/// checkmark is `acknowledged` (`POST /v2/items/{id}/acknowledge`) and `seen`
/// means the person viewed the item's current revision.
final class SeenAcknowledgedSplitTests: XCTestCase {
    private let split = HarklightAPIVersion.seenAcknowledgedSplit
    private let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
                                           personID: ExactText("person"), deviceID: ExactText("device"))
    private lazy var context = ProfileContext(identity: identity, transportMode: .relay)

    private func me(api: String?) -> String {
        let member = api.map { #","api":{"version":"\#($0)","oldest":"2026-12-09","newest":"\#($0)"}"# } ?? ""
        let features = api == split ? #"{"seen":true}"# : "{}"
        return #"{"account":{"state":"active"},"features":\#(features),"limits":{}\#(member)}"#
    }

    /// An item as a Server on the split version renders it.
    private func splitItem(_ id: String, rev: Int, acknowledged: Bool, seen: Bool, extra: String = "") -> String {
        V2Fixture.item(id, rev: rev, rankKey: id, extra: extra)
            .replacingOccurrences(of: #""seen":false"#, with: #""acknowledged":\#(acknowledged),"seen":\#(seen)"#)
    }

    private func key(_ id: String) -> RequestKey {
        RequestKey(accountScope: identity.personID, senderID: ExactText("agent-app"), messageID: ExactText(id))
    }

    private func waitUntil(_ what: String, file: StaticString = #filePath, line: UInt = #line,
                           _ condition: () async -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Timed out: \(what)", file: file, line: line)
    }

    private func body(_ request: APIRequest?) -> String {
        String(decoding: request?.body ?? Data(), as: UTF8.self)
    }

    /// Runs a connection against `server` until its inbox is published,
    /// then saves a checkmark on `acknowledge` and sends it.
    private func acknowledgeThroughTheApp(_ server: FakeClientAPIServer, pin: String, acknowledge: String,
                                          check: (ClientAPIv2Connection, ClientRepository) async throws -> Void)
        async throws {
        let repository = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        let connection = try ClientAPIv2Connection(transport: server, repository: repository, context: context,
            directory: nil, errors: RecordingErrorLogV2(), apiPin: pin)
        let run = Task { await connection.runForeground() }
        defer { run.cancel() }
        await waitUntil("the inbox is published") {
            (try? repository.snapshot(context: context).requests.count) == server.inboxItems.count
        }
        try await check(connection, repository)
        let open = try repository.enqueueMessageOpen(key(acknowledge), requestRevision: 1, context: context)
        await connection.sendSavedContentOpens()
        await waitUntil("the checkmark is sent") { server.received.contains { $0.idempotencyKey == open.id } }
        run.cancel()
        await run.value
    }

    // MARK: Baseline

    func testThisBuildDoesNotSpeakTheSplitToANewerServer() async throws {
        XCTAssertLessThan(HarklightAPIVersion.pin, HarklightAPIVersion.seenAcknowledgedSplit,
                          "The pin has not reached the split.")
        let server = FakeClientAPIServer()
        server.meBody = me(api: HarklightAPIVersion.pin)
        let connection = try ClientAPIv2Connection(transport: server, repository: ClientRepository(context: context,
            persistence: MemoryPendingActionPersistence()), context: context, directory: nil,
            errors: RecordingErrorLogV2())
        _ = try await connection.refreshMe()
        XCTAssertFalse(connection.seenAcknowledgedSplit)
        let viewing = try await connection.markViewed(itemID: ExactText("i"), requestRevision: 1)
        XCTAssertNil(viewing)
        XCTAssertEqual(server.received.map(\.path), ["/v2/me"])
    }

    func testBeforeTheSplitTheCheckmarkIsSeenAndThereIsNoViewedState() async throws {
        // Today's build, and a newer build against a Server that predates
        // versioning (it reports no `api`), behave exactly as today.
        for pin in [HarklightAPIVersion.pin, split] {
            let server = FakeClientAPIServer()
            server.meBody = me(api: nil)
            server.inboxItems = [V2Fixture.item("done", rev: 1, rankKey: "a")
                                    .replacingOccurrences(of: #""seen":false"#, with: #""seen":true"#),
                                 V2Fixture.item("open", rev: 2, rankKey: "b")]
            try await acknowledgeThroughTheApp(server, pin: pin, acknowledge: "open") { connection, repository in
                XCTAssertFalse(connection.seenAcknowledgedSplit)
                let done = try XCTUnwrap(connection.model.snapshot.items[ExactText("done")])
                XCTAssertTrue(done.acknowledged, "Before the split, `seen` is the checkmark.")
                XCTAssertNil(done.viewed, "A Server before the split has no Seen state.")
                let entries = try XCTUnwrap(repository.snapshot(context: context).inboxView?.entries)
                let entry = try XCTUnwrap(entries.first { $0.key == key("done") })
                XCTAssertEqual(entry.itemSeen, true)
                XCTAssertNil(entry.itemViewed)

                let before = server.received.count
                let single = try await connection.markViewed(itemID: ExactText("open"), requestRevision: 1)
                XCTAssertNil(single)
                let bulk = try await connection.markViewed([(itemID: ExactText("open"), requestRevision: 1)])
                XCTAssertEqual(bulk, [])
                XCTAssertEqual(server.received.count, before, "No Seen write reaches a Server without Seen.")
            }
            let writes = server.received.filter { $0.method == .post }
            XCTAssertEqual(writes.map(\.path), ["/v2/items/open/seen"])
            XCTAssertEqual(writes.map { body($0) }, ["{}"])
        }
    }

    // MARK: The split version

    func testAfterTheSplitTheCheckmarkIsAcknowledgeAndViewingIsSeen() async throws {
        let server = FakeClientAPIServer()
        server.meBody = me(api: split)
        server.inboxItems = [splitItem("viewed", rev: 1, acknowledged: false, seen: true),
                             splitItem("open", rev: 2, acknowledged: false, seen: false),
                             splitItem("done", rev: 3, acknowledged: true, seen: true,
                                       extra: #""terminal":{"state":"answered","at_ms":9,"answer":{"kind":"acknowledged"}}"#)]
        try await acknowledgeThroughTheApp(server, pin: split, acknowledge: "open") { connection, repository in
            XCTAssertTrue(connection.seenAcknowledgedSplit)
            let viewed = try XCTUnwrap(connection.model.snapshot.items[ExactText("viewed")])
            XCTAssertFalse(viewed.acknowledged)
            XCTAssertEqual(viewed.viewed, true)
            let snapshot = try repository.snapshot(context: context)
            let entries = try XCTUnwrap(snapshot.inboxView?.entries)
            XCTAssertEqual(entries.first { $0.key == key("viewed") }?.itemSeen, false)
            XCTAssertEqual(entries.first { $0.key == key("viewed") }?.itemViewed, true)
            XCTAssertEqual(entries.first { $0.key == key("open") }?.itemViewed, false)
            XCTAssertEqual(snapshot.remoteStates[key("done")]?.accountAnswerOutcome, .seen,
                           "The checkmark's answer outcome is `acknowledged` from this version.")

            let viewing = try await connection.markViewed(itemID: ExactText("open"), requestRevision: 1)
            XCTAssertEqual(viewing, .seen)
            let write = server.received.last
            XCTAssertEqual(write?.method, .post)
            XCTAssertEqual(write?.path, "/v2/items/open/seen")
            XCTAssertEqual(body(write), #"{"request_revision":1}"#)
            XCTAssertNil(write?.idempotencyKey, "Seen writes converge; they carry no Idempotency-Key.")

            server.nextWriteFailures = [APIError(status: 409, token: .staleRequest, retryable: false, requestID: "s")]
            let stale = try await connection.markViewed(itemID: ExactText("open"), requestRevision: 1)
            XCTAssertEqual(stale, .stale)
        }
        let acknowledged = try XCTUnwrap(server.received.last { $0.idempotencyKey != nil })
        XCTAssertEqual(acknowledged.path, "/v2/items/open/acknowledge")
        XCTAssertEqual(body(acknowledged), "{}")
    }

    func testSharedItemsAreNeverMarkedViewed() async throws {
        let server = FakeClientAPIServer()
        server.meBody = me(api: split)
        let connection = try ClientAPIv2Connection(transport: server, repository: ClientRepository(context: context,
            persistence: MemoryPendingActionPersistence()), context: context, directory: nil,
            errors: RecordingErrorLogV2(), apiPin: split)
        _ = try await connection.refreshMe()
        _ = try connection.model.configureSharedMessages(serverID: ExactText("server"))
        try connection.model.apply(kind: "item", rev: 1, data: V2Fixture.json(splitItem("shared_room", rev: 1,
            acknowledged: false, seen: false,
            extra: #""shared":{"shared_id":"room","chat_writable":true,"can_answer":true,"answer_policy":{"kind":"first"},"members":[],"answers":[]}"#)))
        XCTAssertNotNil(connection.model.snapshot.items[ExactText("shared_room")]?.shared)
        let single = try await connection.markViewed(itemID: ExactText("shared_room"), requestRevision: 1)
        XCTAssertNil(single)
        let bulk = try await connection.markViewed([(itemID: ExactText("shared_room"), requestRevision: 1)])
        XCTAssertEqual(bulk, [])
        XCTAssertEqual(server.received.map(\.path), ["/v2/me"])
    }

    func testMarkAllSeenSendsTheDisplayedSnapshotAndReadsEachRow() async throws {
        let server = BulkViewedServer(me: me(api: split), results: #"""
            {"results":[{"item_id":"a","request_revision":4,"outcome":"seen"},
                        {"item_id":"b","request_revision":2,"outcome":"already_seen"},
                        {"item_id":"c","request_revision":7,"outcome":"stale"},
                        {"item_id":"d","request_revision":1,"outcome":"ineligible"},
                        {"item_id":"e","request_revision":3,"outcome":"retryable"},
                        {"item_id":"f","request_revision":5,"outcome":"a_later_outcome"}]}
            """#)
        let connection = try ClientAPIv2Connection(transport: server, repository: ClientRepository(context: context,
            persistence: MemoryPendingActionPersistence()), context: context, directory: nil,
            errors: RecordingErrorLogV2(), apiPin: split)
        _ = try await connection.refreshMe()
        let rows = [("a", 4), ("b", 2), ("c", 7), ("d", 1), ("e", 3), ("f", 5)].map { id, revision in
            (itemID: ExactText(id), requestRevision: UInt64(revision))
        }
        let results = try await connection.markViewed(rows)
        XCTAssertEqual(results.map(\.outcome), [.seen, .alreadySeen, .stale, .ineligible, .retryable, .retryable])
        XCTAssertEqual(results.map(\.itemID.rawValue), ["a", "b", "c", "d", "e", "f"])
        XCTAssertEqual(results.filter(\.outcome.isSeen).map(\.itemID.rawValue), ["a", "b"])

        let write = try XCTUnwrap(server.received.last)
        XCTAssertEqual(write.method, .post)
        XCTAssertEqual(write.path, "/v2/items/seen")
        XCTAssertNil(write.idempotencyKey)
        XCTAssertEqual(body(write), #"{"items":[{"item_id":"a","request_revision":4},{"item_id":"b","request_revision":2},"# +
                       #"{"item_id":"c","request_revision":7},{"item_id":"d","request_revision":1},"# +
                       #"{"item_id":"e","request_revision":3},{"item_id":"f","request_revision":5}]}"#)
    }

    // MARK: Saved models

    func testAModelSavedBeforeTheSplitStillDecodes() throws {
        let item = try APIItem(json: V2Fixture.json(V2Fixture.item("i", rev: 1, rankKey: "a")
            .replacingOccurrences(of: #""seen":false"#, with: #""seen":true"#)))
        // As an earlier build saved it: the checkmark under `seen`, and no viewed state.
        var saved = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(item)) as? [String: Any])
        saved.removeValue(forKey: "viewed")
        XCTAssertEqual(saved["seen"] as? Bool, true)
        let decoded = try JSONDecoder().decode(APIItem.self, from: JSONSerialization.data(withJSONObject: saved))
        XCTAssertTrue(decoded.acknowledged)
        XCTAssertNil(decoded.viewed)
        XCTAssertEqual(decoded, item)

        let viewed = try APIItem(json: V2Fixture.json(splitItem("v", rev: 2, acknowledged: false, seen: true)))
        let reread = try JSONDecoder().decode(APIItem.self, from: JSONEncoder().encode(viewed))
        XCTAssertEqual(reread.viewed, true)
        XCTAssertFalse(reread.acknowledged)
    }

    func testTheSplitAppliesOnlyWhenBothSidesSpeakIt() {
        let newer = APIVersionRange(version: split, oldest: HarklightAPIVersion.baseline, newest: split)
        let older = APIVersionRange(version: HarklightAPIVersion.baseline, oldest: HarklightAPIVersion.baseline,
                                    newest: HarklightAPIVersion.baseline)
        XCTAssertTrue(HarklightAPIVersion.includesSeenAcknowledgedSplit(newer, pin: split))
        XCTAssertFalse(HarklightAPIVersion.includesSeenAcknowledgedSplit(newer, pin: HarklightAPIVersion.baseline))
        XCTAssertFalse(HarklightAPIVersion.includesSeenAcknowledgedSplit(older, pin: split))
        XCTAssertFalse(HarklightAPIVersion.includesSeenAcknowledgedSplit(nil, pin: split))
        XCTAssertTrue(HarklightAPIVersion.includesSeenAcknowledgedSplit(
            APIVersionRange(version: "2999-01-01", oldest: nil, newest: nil), pin: "2999-01-01"))
    }
}

/// Answers `GET /v2/me` and the bulk Seen write with fixed bodies.
private final class BulkViewedServer: ClientAPITransport, @unchecked Sendable {
    private let lock = NSLock()
    private let me: String
    private let results: String
    private var _received: [APIRequest] = []
    var received: [APIRequest] { lock.withLock { _received } }

    init(me: String, results: String) {
        self.me = me
        self.results = results
    }

    func send(_ request: APIRequest) async throws -> APIResponse {
        lock.withLock { _received.append(request) }
        let body = request.path == "/v2/me" ? me : results
        return APIResponse(status: 200, requestID: "bulk", body: Data(body.utf8))
    }
    func changeBatch(after: Rev) async throws -> FeedBatch { throw URLError(.unsupportedURL) }
    func changeFeed(after: Rev) -> AsyncThrowingStream<FeedEvent, any Error> {
        AsyncThrowingStream { $0.finish() }
    }
}
