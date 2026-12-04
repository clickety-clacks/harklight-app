import AttentionDomain
import Foundation
import HarklightNativeRelay
import Security
import XCTest
@testable import Harklight

final class V2PushRegistrationGenerationTests: XCTestCase {
    @MainActor
    func testColdBaselineDuringPUTRetriesTheSavedRegistrationAndRestoresRouting() async throws {
        let service = "push-generation-test-" + UUID().uuidString
        let enrollment = NativeEnrollmentStore(service: service)
        let record = NativeEnrollmentRecord(host: "relay.example", enrollmentPort: 18444, relayPort: 18443,
            trustedRootDER: Data([1]), identityLabel: "test", deviceID: "device",
            approvalCode: "TEST", statusSecret: "test", expiresAt: nil, statusExpiresAt: nil, personID: "person")
        let key: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                 kSecAttrService as String: service,
                                 kSecAttrAccount as String: "current-installation"]
        defer {
            try? enrollment.clearV2APNsToken()
            _ = SecItemDelete(key as CFDictionary)
        }
        var entry = key
        entry[kSecValueData as String] = try JSONEncoder().encode(record)
        XCTAssertEqual(SecItemAdd(entry as CFDictionary, nil), errSecSuccess)
        try enrollment.storeV2APNsToken(Data(repeating: 0x2a, count: 32))
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText(record.profileAuthority),
                                       personID: ExactText("person"), deviceID: ExactText("device"))
        let context = ProfileContext(identity: identity, transportMode: .relay)
        let repository = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        let transport = BaselineDuringPushTransport()
        let connection = try ClientAPIv2Connection(transport: transport, repository: repository, context: context,
            directory: nil, errors: NoopErrorLog(), foregroundOnlyWrites: true)
        let lifecycle = NativeRelayLifecycle(
            v2NotificationPermission: NativeNotificationPermission(status: { .authorized },
                                                                   request: { true }, register: {}),
            enrollment: enrollment,
            v2PushRetryBackoff: { _, _ in XCTFail("Generation recovery must not wait for a timed retry.") })
        lifecycle.installV2Connection(connection, context: context)
        lifecycle.sceneActivityChanged(isActive: true)
        _ = await lifecycle.refreshAfterPushAddressStored()
        // Clean up before assertions, including when the original implementation fails.
        await lifecycle.deactivate()
        let writes = await transport.puts
        let saved = try XCTUnwrap(enrollment.load()?.v2PushRegistration?.registration)
        XCTAssertNotNil(connection.model.snapshot.routablePushBindingID)
        XCTAssertTrue(saved.accepted)
        XCTAssertEqual(writes.count, 2, "The superseded response retries without another foreground or token event.")
        XCTAssertEqual(writes.map(\.idempotencyKey), [saved.operationID, saved.operationID])
        XCTAssertEqual(writes.first?.body, writes.last?.body, "Recovery reuses the persisted intent.")
    }
}

/// First PUT starts in the cold generation. It returns only once the inbox
/// baseline is installed, witnessed by Sync opening the feed. No timer controls
/// this ordering, and the second PUT behaves like an idempotent server replay.
private actor BaselineDuringPushTransport: ClientAPITransport {
    private(set) var puts: [APIRequest] = []
    private var inboxRelease: CheckedContinuation<Void, Never>?
    private var putRelease: CheckedContinuation<Void, Never>?
    private var feedStarted = false
    private var revision = 0
    private var environment: String?

    func send(_ request: APIRequest) async throws -> APIResponse {
        switch request.path {
        case "/v2/me":
            return reply(#"{"account":{"state":"active"},"features":{},"limits":{},"server":{"id":"server"},"principal":{"person_id":"person","device_id":"device"}}"#)
        case "/v2/inbox":
            if puts.isEmpty { await withCheckedContinuation { inboxRelease = $0 } }
            return reply(#"{"rev":0,"items":[],"counts":{"unresolved":0}}"#)
        case "/v2/devices/me/push":
            puts.append(request)
            if puts.count == 1 {
                inboxRelease?.resume()
                inboxRelease = nil
                if !feedStarted { await withCheckedContinuation { putRelease = $0 } }
            }
            let body = try JSONValue.parse(XCTUnwrap(request.body))
            revision = try XCTUnwrap(body.uniqueValue(named: "revision")?.integerValue)
            environment = body.uniqueValue(named: "environment")?.stringValue?.rawValue
            return settings(replayed: puts.count > 1)
        case "/v2/settings":
            return settings()
        default:
            XCTFail("Unexpected request: \(request.path)")
            throw URLError(.badURL)
        }
    }

    private func settings(replayed: Bool = false) -> APIResponse {
        let push = environment.map { #"{"state":"ready","revision":\#(revision),"environment":"\#($0)","binding_id":"binding-\#(revision)"}"# }
            ?? #"{"state":"canceled","revision":0}"#
        return reply(#"{"rev":\#(revision),"settings":{"rev":\#(revision),"priority_levels":[],"push":\#(push)}}"#,
                     replayed: replayed)
    }

    private func reply(_ body: String, replayed: Bool = false) -> APIResponse {
        APIResponse(status: 200, requestID: "test", body: Data(body.utf8), replayed: replayed)
    }

    nonisolated func changeFeed(after: Rev) -> AsyncThrowingStream<FeedEvent, any Error> {
        AsyncThrowingStream {
            $0.yield(.opened(requestID: "test"))
            Task { await self.releasePUTAfterBaseline() }
        }
    }

    private func releasePUTAfterBaseline() {
        feedStarted = true
        putRelease?.resume()
        putRelease = nil
    }

    func changeBatch(after: Rev) async throws -> FeedBatch {
        FeedBatch(changes: [], rev: after, more: false)
    }
}
