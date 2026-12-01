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

    private func connection(_ server: FakeClientAPIServer, directory: URL? = nil) throws -> ClientAPIv2Connection {
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
                                       personID: ExactText("person"), deviceID: ExactText("device"))
        let context = ProfileContext(identity: identity, transportMode: .relay)
        let repository = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        return try ClientAPIv2Connection(transport: server, repository: repository, context: context,
            directory: directory, errors: RecordingErrorLogV2(), foregroundOnlyWrites: true)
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
            XCTAssertEqual(store.snapshot.items[ExactText("progress")]?.seen, false)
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

    func testDismissRequiresPositiveRevision() throws {
        XCTAssertThrowsError(try ClientAPIWrites.dismiss(itemID: ExactText("progress"), requestRevision: 0))
    }
}
