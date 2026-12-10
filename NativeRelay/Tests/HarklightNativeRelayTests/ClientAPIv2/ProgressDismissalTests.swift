import AttentionDomain
import Foundation
@testable import HarklightNativeRelay
import XCTest

final class ProgressDismissalTests: XCTestCase {
    private func waitUntil(_ condition: () async -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Dismissal did not reach the expected state")
    }

    private func connection(_ server: any ClientAPITransport, directory: URL? = nil, person: String = "person") throws -> ClientAPIv2Connection {
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
                                       personID: ExactText(person), deviceID: ExactText("device"))
        let context = ProfileContext(identity: identity, transportMode: .relay)
        let repository = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        return try ClientAPIv2Connection(transport: server, repository: repository, context: context,
            directory: directory, errors: RecordingErrorLogV2(), foregroundOnlyWrites: true,
            outboxWaitBeforeRetry: { _, _ in try await Task.sleep(for: .seconds(3600)) })
    }

    func testCapabilityAbsentAndFalseQueueNoWrite() async throws {
        for features in ["{}", #"{"progress_dismissal":false}"#] {
            let server = FakeClientAPIServer()
            server.meBody = #"{"account":{"state":"active"},"features":\#(features),"limits":{}}"#
            let connection = try connection(server)
            _ = try await connection.refreshMe()
            XCTAssertFalse(connection.presentation.progressDismissalEnabled)
            try await connection.dismissProgress(itemID: ExactText("progress"), requestRevision: 7)
            let pending = await connection.outbox.pending
            XCTAssertTrue(pending.isEmpty)
            XCTAssertEqual(server.received.map(\.path), ["/v2/me"])
        }
    }

    func testDismissPersistsExactRevisionWithoutSeenAndReopensWithSameKey() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = FakeClientAPIServer()
        server.meBody = #"{"account":{"state":"active"},"features":{"progress_dismissal":true},"limits":{}}"#
        let first = try connection(server, directory: directory)
        _ = try await first.refreshMe()
        try await first.dismissProgress(itemID: ExactText("shared/person-item"), requestRevision: 42)
        let saved = await first.outbox.pending
        let entry = try XCTUnwrap(saved.first)
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(entry.operation, "dismiss_progress")
        XCTAssertEqual(entry.write.path, "/v2/items/shared%2Fperson-item/dismiss")
        XCTAssertEqual(entry.write.method, .post)
        XCTAssertEqual(String(decoding: try XCTUnwrap(entry.write.body), as: UTF8.self), #"{"request_revision":42}"#)
        await first.outbox.close()
        let reopened = try connection(server, directory: directory)
        let replay = await reopened.outbox.pending
        XCTAssertEqual(replay.first?.idempotencyKey, entry.idempotencyKey)
        XCTAssertEqual(replay.first?.write, entry.write)
        XCTAssertTrue(reopened.presentation.progressDismissalEnabled)
        XCTAssertFalse(server.received.contains { $0.path.hasSuffix("/seen") || $0.path.hasSuffix("/answer") })
    }

    func testDismissedCacheSurvivesAndNewProgressReplacesSameItem() throws {
        let store = ServerModelV2Store(fileURL: nil)
        let initial = V2Fixture.item("progress", rev: 1, rankKey: "a")
        let dismissed = V2Fixture.item("progress", rev: 2, rankKey: "a", extra: #""progress_dismissed":true"#)
        let updated = V2Fixture.item("progress", rev: 3, rankKey: "a", extra: #""progress_dismissed":false"#)
        for (index, body) in [initial, dismissed, updated].enumerated() {
            try store.apply(kind: "item", rev: UInt64(index + 1), data: V2Fixture.json(body))
            XCTAssertEqual(store.snapshot.items.count, 1)
            XCTAssertEqual(store.snapshot.items[ExactText("progress")]?.acknowledged, false)
            XCTAssertEqual(store.snapshot.items[ExactText("progress")]?.progressDismissed == true, index == 1)
        }
        // A delayed dismissed response cannot hide the newer revision.
        try store.apply(APIWriteResult(json: V2Fixture.json(#"{"rev":2,"item":\#(dismissed)}"#)), generation: store.syncPosition.generation)
        XCTAssertEqual(store.snapshot.items[ExactText("progress")]?.rev, 3)
        XCTAssertEqual(store.snapshot.items[ExactText("progress")]?.progressDismissed, false)
    }

    func testUnknownResponseReplaysDismissWithOriginalKey() async throws {
        let server = FakeClientAPIServer()
        server.nextWriteFailures = [CommittedThenLost(error: URLError(.networkConnectionLost))]
        let persistence = MemoryOutboxPersistence()
        let outcomes = RecordingOutcomes()
        let box = try ActionOutbox(persistence: persistence, transport: server, outcomes: outcomes,
            errors: RecordingErrorLogV2(), waitBeforeRetry: { _, _ in try await Task.sleep(for: .seconds(3600)) })
        let write = try ClientAPIWrites.dismiss(itemID: ExactText("p"), requestRevision: 4)
        let entry = try await box.submit(target: write.target, operation: write.operation, write: write.write)
        await waitUntil { await box.pending.first?.outcomeUnknown == true }
        let pending = await box.pending
        XCTAssertEqual(pending.first?.outcomeUnknown, true)
        await box.close()
        let reopened = try ActionOutbox(persistence: persistence, transport: server, outcomes: outcomes,
            errors: RecordingErrorLogV2())
        await reopened.flush()
        await waitUntil { await reopened.pending.isEmpty }
        XCTAssertEqual(server.received.map(\.idempotencyKey), [entry.id, entry.id])
        XCTAssertEqual(outcomes.accepted.first?.1.replayed, true)
        XCTAssertEqual(server.head, 1)
    }

    func testStaleDismissRefreshesAndKeepsCachedItemVisible() async throws {
        let server = FakeClientAPIServer()
        server.meBody = #"{"account":{"state":"active"},"features":{"progress_dismissal":true},"limits":{}}"#
        server.nextWriteFailures = [APIError(status: 409, token: .staleRequest, retryable: false, requestID: "stale")]
        let connection = try connection(server)
        _ = try await connection.refreshMe()
        try connection.model.apply(kind: "item", rev: 1,
            data: V2Fixture.json(V2Fixture.item("p", rev: 1, rankKey: "a")))
        try await connection.dismissProgress(itemID: ExactText("p"), requestRevision: 1)
        await connection.outbox.resumeSending()
        await connection.outbox.flush()
        await waitUntil { server.received.contains { $0.method == .get && $0.path == "/v2/items/p" } }
        XCTAssertTrue(server.received.contains { $0.method == .get && $0.path == "/v2/items/p" })
        XCTAssertNotNil(connection.model.snapshot.items[ExactText("p")])
        XCTAssertNotEqual(connection.model.snapshot.items[ExactText("p")]?.progressDismissed, true)
        try await connection.dismissProgress(itemID: ExactText("p"), requestRevision: 2)
        await connection.outbox.flush()
        await waitUntil { server.received.filter { $0.path.hasSuffix("/dismiss") }.count == 2 }
        XCTAssertEqual(server.received.filter { $0.path.hasSuffix("/dismiss") }.count, 2)
    }

    func testReplaySuccessUsesCurrentVisibleItemRatherThanAssumingDismissed() async throws {
        let current = V2Fixture.item("p", rev: 3, rankKey: "a", extra: #""progress_dismissed":false"#)
        let server = DismissResultServer(current: current)
        let connection = try connection(server)
        _ = try await connection.refreshMe()
        try connection.model.apply(kind: "item", rev: 2,
            data: V2Fixture.json(V2Fixture.item("p", rev: 2, rankKey: "a", extra: #""progress_dismissed":true"#)))
        try await connection.dismissProgress(itemID: ExactText("p"), requestRevision: 1)
        await connection.outbox.resumeSending()
        await connection.outbox.flush()
        await waitUntil { await connection.outbox.pending.isEmpty }
        let item = try XCTUnwrap(connection.model.snapshot.items[ExactText("p")])
        XCTAssertEqual(item.rev, 3)
        XCTAssertEqual(item.progressDismissed, false)
        XCTAssertEqual(item.acknowledged, false)
        XCTAssertEqual(connection.model.snapshot.items.count, 1)
    }

    func testSameItemIDPendingDismissIsScopedToItsAccount() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let server = FakeClientAPIServer()
        server.meBody = #"{"account":{"state":"active"},"features":{"progress_dismissal":true},"limits":{}}"#
        let first = try connection(server, directory: root.appendingPathComponent("first"), person: "first")
        let second = try connection(server, directory: root.appendingPathComponent("second"), person: "second")
        _ = try await first.refreshMe()
        _ = try await second.refreshMe()
        try await first.dismissProgress(itemID: ExactText("same-id"), requestRevision: 4)
        let firstEntries = await first.outbox.pending
        let secondEntries = await second.outbox.pending
        XCTAssertEqual(firstEntries.count, 1)
        XCTAssertTrue(secondEntries.isEmpty)
        await first.outbox.close()
        let reopened = try connection(server, directory: root.appendingPathComponent("second"), person: "second")
        let reopenedEntries = await reopened.outbox.pending
        XCTAssertTrue(reopenedEntries.isEmpty)
    }

    func testSecondTapAfterLostResponseKeepsOneDurableOperationAndKey() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = FakeClientAPIServer()
        server.meBody = #"{"account":{"state":"active"},"features":{"progress_dismissal":true},"limits":{}}"#
        server.nextWriteFailures = [CommittedThenLost(error: URLError(.networkConnectionLost))]
        let connection = try connection(server, directory: directory)
        _ = try await connection.refreshMe()
        try await connection.dismissProgress(itemID: ExactText("p"), requestRevision: 1)
        await connection.outbox.resumeSending()
        await connection.outbox.flush()
        await waitUntil { await connection.outbox.pending.first?.outcomeUnknown == true }
        await connection.outbox.pauseSending()
        let original = await connection.outbox.pending.first
        try await connection.dismissProgress(itemID: ExactText("p"), requestRevision: 1)
        let pending = await connection.outbox.pending
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(pending.first?.idempotencyKey, original?.idempotencyKey)
        XCTAssertEqual(pending.first?.write, original?.write)
        XCTAssertEqual(pending.first?.outcomeUnknown, true)
        let saved = try FileOutboxPersistence(url: directory.appendingPathComponent("outbox-v2.json")).load()
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(saved.first?.idempotencyKey, original?.idempotencyKey)
        await connection.outbox.close()
    }

    func testSecondTapAfterInternalErrorRetriesOriginalKeyAndBytes() async throws {
        let server = FakeClientAPIServer()
        server.meBody = #"{"account":{"state":"active"},"features":{"progress_dismissal":true},"limits":{}}"#
        server.nextWriteFailures = [APIError(status: 500, token: .internalError,
                                            retryable: false, requestID: "dismiss-error")]
        let connection = try connection(server)
        _ = try await connection.refreshMe()
        try await connection.dismissProgress(itemID: ExactText("p"), requestRevision: 4)
        await connection.outbox.resumeSending()
        await connection.outbox.flush()
        await waitUntil { await connection.outbox.pending.first?.waitsForInternalErrorRetry == true }
        let pending = await connection.outbox.pending
        let original = try XCTUnwrap(pending.first)
        XCTAssertTrue(original.outcomeUnknown)
        try await connection.dismissProgress(itemID: ExactText("p"), requestRevision: 4)
        await waitUntil { await connection.outbox.pending.isEmpty }
        let writes = server.received.filter { $0.path == "/v2/items/p/dismiss" }
        XCTAssertEqual(writes.count, 2)
        XCTAssertEqual(writes.map(\.idempotencyKey), [original.id, original.id])
        XCTAssertEqual(writes.map(\.body), [original.write.body, original.write.body])
        XCTAssertEqual(server.head, 1)
    }

    func testPendingDismissalsCoalesceOnlyForTheSameItemAndRevision() async throws {
        let server = FakeClientAPIServer()
        server.meBody = #"{"account":{"state":"active"},"features":{"progress_dismissal":true},"limits":{}}"#
        let connection = try connection(server)
        _ = try await connection.refreshMe()
        try await connection.dismissProgress(itemID: ExactText("p"), requestRevision: 1)
        try await connection.dismissProgress(itemID: ExactText("p"), requestRevision: 1)
        try await connection.dismissProgress(itemID: ExactText("p"), requestRevision: 2)
        try await connection.dismissProgress(itemID: ExactText("q"), requestRevision: 1)
        let pending = await connection.outbox.pending
        XCTAssertEqual(pending.count, 3)
        XCTAssertEqual(Set(pending.map(\.idempotencyKey)).count, 3)
        XCTAssertEqual(pending.map(\.write.body), [
            Data(#"{"request_revision":1}"#.utf8),
            Data(#"{"request_revision":2}"#.utf8),
            Data(#"{"request_revision":1}"#.utf8)
        ])
    }

    func testDismissRequiresPositiveRevision() throws {
        XCTAssertThrowsError(try ClientAPIWrites.dismiss(itemID: ExactText("progress"), requestRevision: 0))
    }
}

/// A successful replay contains the current recipient projection, even after new Progress.
private struct DismissResultServer: ClientAPITransport {
    let current: String
    func send(_ request: APIRequest) async throws -> APIResponse {
        let body = request.path == "/v2/me"
            ? #"{"account":{"state":"active"},"features":{"progress_dismissal":true},"limits":{}}"#
            : #"{"rev":3,"item":\#(current)}"#
        return APIResponse(status: 200, requestID: "dismiss-replay", body: Data(body.utf8), replayed: request.method == .post)
    }
    func changeBatch(after: Rev) async throws -> FeedBatch { throw URLError(.unsupportedURL) }
    func changeFeed(after: Rev) -> AsyncThrowingStream<FeedEvent, any Error> {
        AsyncThrowingStream { $0.finish() }
    }
}
