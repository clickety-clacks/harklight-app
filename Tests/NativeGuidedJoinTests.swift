import CryptoKit
import Foundation
import AttentionDomain
import HarklightNativeRelay
import Security
import XCTest
@testable import Harklight

@MainActor
final class NativeGuidedJoinTests: XCTestCase {
    func testV2SignOutSendsFinalFocusBeforeEnrollmentRemovalAndCleansOnlyThatProfile() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let enrollmentWire = FakeTransport()
        let join = NativeGuidedJoinStore(namespace: fixture.namespace, transport: enrollmentWire)
        let request = try join.prepare(fixture.invitation, deviceLabel: "My phone")
        fixture.retainForCleanup(request)
        enrollmentWire.handler = { _, _, _ in
            try response(["state": "approved", "person_id": fixture.invitation.personID,
                          "device_id": request.deviceID])
        }
        _ = try await join.checkApproval()
        let enrollment = NativeEnrollmentStore(service: fixture.namespace)
        try enrollment.storeV2APNsToken(Data([1, 2, 3]))
        let approved = try XCTUnwrap(join.approvedRecord())
        _ = try enrollment.updateV2PushRegistration(for: approved) {
            try $0.prepareRegistration(token: ExactText("010203"), environment: .sandbox)
        }
        let record = try XCTUnwrap(join.approvedRecord())
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText(record.profileAuthority),
            personID: ExactText(fixture.invitation.personID), deviceID: ExactText(record.deviceID))
        let context = ProfileContext(identity: identity, transportMode: .relay)
        let other = ProfileIdentity(trustedRelayAuthority: identity.trustedRelayAuthority,
            personID: identity.personID, deviceID: ExactText(UUID().uuidString))
        let directory = try NativeRelayLifecycle.v2Directory(for: identity)
        let otherDirectory = try NativeRelayLifecycle.v2Directory(for: other)
        defer {
            try? FileManager.default.removeItem(at: directory)
            try? FileManager.default.removeItem(at: otherDirectory)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: otherDirectory, withIntermediateDirectories: true)
        for leaf in ["server-model-v2.json", "me-v2.json", "error-log-v2.json"] {
            try Data("{}".utf8).write(to: directory.appendingPathComponent(leaf))
        }
        let repository = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        let v2Wire = SignOutFocusTransport()
        let connection = try ClientAPIv2Connection(transport: v2Wire, repository: repository, context: context,
            directory: directory, errors: NoopErrorLog(), foregroundOnlyWrites: true)
        let pendingKey = UUID()
        _ = try await connection.outbox.submit(target: "item:i", operation: "mark_seen",
            write: FrozenWrite(method: .post, path: "/v2/items/i/seen"), idempotencyKey: pendingKey)
        let lifecycle = NativeRelayLifecycle(v2FocusReporter: NativeFocusReporter())
        let attempt = UUID()
        lifecycle.installV2Connection(connection, context: context, attempt: attempt)
        lifecycle.installV2FocusChannel(ClientAPIFocusChannel(transport: connection.access, errors: NoopErrorLog()) { _, _ in },
                                        attempt: attempt)
        join.prepareV2Removal = { [weak join] record in
            try join?.markV2Departure(record, stagedText: [ExactText("Saved draft")])
            await lifecycle.prepareV2SignOut(for: record)
        }
        join.didConfirmV2Removal = { _ in await lifecycle.deactivate() }
        enrollmentWire.removalHandler = { url, body, _, _ in
            XCTAssertEqual(url.path, "/device/remove")
            let request = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: String])
            XCTAssertEqual(request["expected_device_id"], record.deviceID)
            let screens = await v2Wire.screens
            XCTAssertEqual(screens.last, "signed_out")
            XCTAssertTrue(lifecycle.isActive(for: context))
            XCTAssertTrue(FileManager.default.fileExists(atPath: directory.path))
            do {
                _ = try await connection.access.send(.get("/v2/me"))
                XCTFail("The v2 session is already closed at the enrollment request.")
            } catch is CancellationError {}
            return try response(["state": "removed", "person_id": fixture.invitation.personID,
                "device_id": record.deviceID, "enrollment_revision": 2])
        }
        try await join.removeCurrentAccount(record)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: directory.path)),
                       ["server-model-v2.json", "me-v2.json"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: otherDirectory.path))
        let archive = try XCTUnwrap(join.archivedDepartures().first)
        XCTAssertTrue(archive.hasV2TextRecovery)
        XCTAssertEqual(archive.stagedRevokedText, [ExactText("Saved draft")])
        XCTAssertTrue(archive.record.statusSecret.isEmpty)
        XCTAssertTrue(archive.record.approvalCode.isEmpty)
        XCTAssertNil(archive.record.v2PushRegistration)
        XCTAssertNil(try enrollment.v2APNsAddress())
        XCTAssertNil(try join.loadAttempt())
        XCTAssertNil(try join.approvedRecord())
        XCTAssertThrowsError(try enrollment.material(from: record))
        let certificateQuery: [String: Any] = [
            kSecClass as String: kSecClassCertificate, kSecAttrLabel as String: request.identityLabel
        ]
        XCTAssertEqual(SecItemCopyMatching(certificateQuery as CFDictionary, nil), errSecItemNotFound)
        let launch = NativeAppLaunch(arguments: [], enrollmentStore: NativeEnrollmentStore(service: fixture.namespace),
            joinStore: join, initialState: .enrollmentRequired, initialArchivedDepartures: [archive])
        XCTAssertEqual(launch.enrollmentRecoveryArchives.first?.archiveID, archive.archiveID)
    }

    func testFailedV2StandaloneRemovalKeepsLiveAccountAndRestoresItAfterRelaunch() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let wire = FakeTransport()
        let join = NativeGuidedJoinStore(namespace: fixture.namespace, transport: wire)
        let request = try join.prepare(fixture.invitation, deviceLabel: "My phone")
        fixture.retainForCleanup(request)
        wire.handler = { _, _, _ in
            try response(["state": "approved", "person_id": fixture.invitation.personID,
                          "device_id": request.deviceID])
        }
        _ = try await join.checkApproval()
        let enrollment = NativeEnrollmentStore(service: fixture.namespace)
        try enrollment.markForegroundRelayConfirmed(for: request.deviceID)
        try enrollment.markNotificationExplanationSeen(for: request.deviceID)
        let record = try XCTUnwrap(join.approvedRecord())
        let context = try enrollment.material(from: record).context
        let repository = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        let presentation = try LivePresentationStore(store: repository, context: context)
        let lifecycle = NativeRelayLifecycle(v2FocusReporter: NativeFocusReporter())
        let oldConnection = try ClientAPIv2Connection(transport: SignOutFocusTransport(), repository: repository,
            context: context, directory: nil, errors: NoopErrorLog())
        lifecycle.installV2Connection(oldConnection, context: context)
        defer { Task { await lifecycle.deactivate() } }
        let launch = NativeAppLaunch(arguments: [], enrollmentStore: enrollment, joinStore: join,
            initialState: .live(presentation), initialEnrollmentRecord: record, departureLifecycle: lifecycle)
        var removalRequests = 0
        wire.removalHandler = { _, _, _, _ in
            removalRequests += 1
            guard case let .live(current) = launch.state, current === presentation else {
                XCTFail("Signing out must leave the account live while removal is unconfirmed")
                throw URLError(.notConnectedToInternet)
            }
            XCTAssertFalse(current.isReadOnly)
            if removalRequests == 1 { throw URLError(.notConnectedToInternet) }
            return try response(["state": "removed", "person_id": fixture.invitation.personID,
                                 "device_id": request.deviceID, "enrollment_revision": 2])
        }
        await launch.disconnectCurrentAccount()
        XCTAssertEqual(removalRequests, 1)
        guard case let .live(current) = launch.state, current === presentation else {
            return XCTFail("A failed removal must leave the original account live")
        }
        XCTAssertFalse(current.isReadOnly)
        XCTAssertTrue(lifecycle.isActive(for: context))
        XCTAssertFalse(lifecycle.isPreparingV2SignOut(for: context))
        let pending = try XCTUnwrap(launch.unconfirmedAccountDepartures.first)
        XCTAssertTrue(launch.canRetryUnconfirmedDisconnectRemoval(for: pending))
        XCTAssertNotNil(launch.disconnectRemovalMessage(for: pending))
        XCTAssertEqual(try join.approvedRecord(), record)

        let reopened = NativeGuidedJoinStore(namespace: fixture.namespace, transport: wire)
        let cold = NativeAppLaunch(arguments: [], enrollmentStore: enrollment, joinStore: reopened,
            departureLifecycle: lifecycle)
        var restoredDeviceID: String?
        cold.guidedJoin.connectApproved = { restored in
            restoredDeviceID = restored.deviceID
            return true
        }
        await cold.restoreInstallation()
        XCTAssertEqual(restoredDeviceID, record.deviceID)
        XCTAssertEqual(cold.guidedJoin.screen, .connected)
        XCTAssertFalse(cold.guidedJoin.isShowing)
        XCTAssertTrue(cold.canRetryUnconfirmedDisconnectRemoval)
        XCTAssertEqual(removalRequests, 1)

        await launch.retryDisconnectRemoval(for: pending)
        XCTAssertEqual(removalRequests, 2)
        XCTAssertNil(try join.approvedRecord())
        XCTAssertTrue(try XCTUnwrap(join.departure()).removed)
        guard case .disconnected = launch.state else { return XCTFail("A confirmed retry must disconnect") }
    }


    func testLostJoinReplyRestoresAndRetriesTheSameDeviceRequest() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let transport = FakeTransport()
        let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
        let first = try store.prepare(fixture.invitation, deviceLabel: "My phone")
        fixture.retainForCleanup(first)
        var firstBody: Data?
        transport.handler = { _, method, body in
            XCTAssertEqual(method, "POST")
            let restored = try XCTUnwrap(NativeGuidedJoinStore(namespace: fixture.namespace,
                                                            transport: transport).loadAttempt())
            XCTAssertEqual(restored.deviceID, first.deviceID)
            XCTAssertEqual(restored.statusSecret, first.statusSecret)
            if firstBody == nil {
                firstBody = body
                throw URLError(.networkConnectionLost)
            }
            XCTAssertEqual(body, firstBody)
            return try fixture.pendingResponse()
        }
        do { _ = try await store.submit(); XCTFail("The first reply was lost") }
        catch is URLError {}
        let reopened = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
        let resumed = try reopened.prepare(fixture.invitation, deviceLabel: "Changed after interruption")
        var expected = first
        expected.enrollmentIntent = .legacy
        XCTAssertTrue(resumed == expected, "Only the persisted enrollment intent should change.")
        let pending = try await reopened.submit()
        XCTAssertEqual(pending.phase, .pending)
        XCTAssertEqual(pending.approvalCode, "ABCDEF2345")
        XCTAssertNil(try reopened.approvedRecord())
    }

    func testApprovalBeforeLostReplyIsRecoveredWithThePersistedSecret() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let transport = FakeTransport()
        let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
        let prepared = try store.prepare(fixture.invitation, deviceLabel: "My phone")
        fixture.retainForCleanup(prepared)
        transport.handler = { url, _, body in
            if url.path == "/enroll" { throw URLError(.networkConnectionLost) }
            XCTAssertEqual(url.path, "/enroll/status")
            let fields = try JSONSerialization.jsonObject(with: XCTUnwrap(body)) as? [String: String]
            XCTAssertEqual(fields?["status_secret"], prepared.statusSecret)
            return try response(["state": "approved", "person_id": fixture.invitation.personID,
                                 "device_id": prepared.deviceID])
        }
        do { _ = try await store.submit(); XCTFail("The reply must be lost") } catch is URLError {}
        let reopened = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
        let approved = try await reopened.checkApproval()
        XCTAssertEqual(approved.phase, .approved)
        let record = try XCTUnwrap(reopened.approvedRecord())
        XCTAssertEqual(record.personID, fixture.invitation.personID)
        XCTAssertEqual(record.deviceID, prepared.deviceID)
        _ = try NativeEnrollmentStore(service: fixture.namespace).material(from: record)
    }

    func testWrongPersonOrKeyApprovalCannotPublishAnApprovedInstallation() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let transport = FakeTransport()
        let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
        let prepared = try store.prepare(fixture.invitation, deviceLabel: "My phone")
        fixture.retainForCleanup(prepared)
        for (person, device) in [("another-person", prepared.deviceID),
                                 (fixture.invitation.personID, String(repeating: "0", count: 64))] {
            transport.handler = { _, _, _ in
                try response(["state": "approved", "person_id": person, "device_id": device])
            }
            do { _ = try await store.checkApproval(); XCTFail("A different binding must not approve this device") }
            catch NativeJoinError.wrongApproval {}
            XCTAssertNil(try store.approvedRecord())
            XCTAssertEqual(try store.loadAttempt()?.phase, .prepared)
        }
    }

    func testUnknownResumePreservesSavedIdentityWithoutClaimingExpiryOrCreatingAJoin() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let transport = FakeTransport()
        let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
        let first = try store.prepare(fixture.invitation, deviceLabel: "My phone")
        fixture.retainForCleanup(first)
        transport.handler = { _, _, _ in try response(["error": "expired"], status: 410) }
        let expired = try await store.submit()
        XCTAssertEqual(expired.phase, .expired)
        transport.handler = { url, _, _ in
            XCTAssertEqual(url.path, "/enroll/resume")
            return try response(["error": "not_found"], status: 404)
        }
        do { _ = try await store.checkApproval(); XCTFail("Unsupported or unknown recovery must remain unresolved") }
        catch NativeJoinError.unavailable {}
        XCTAssertEqual(try store.loadAttempt(), expired)
        let flow = NativeGuidedJoinCoordinator(store: store, deviceName: "My phone")
        await flow.restore()
        XCTAssertEqual(flow.screen, .unreachable)
        XCTAssertEqual(try store.loadAttempt()?.deviceID, first.deviceID)
        XCTAssertEqual(try store.loadAttempt()?.statusSecret, first.statusSecret)
    }

    func testAnotherAccountInvitationCannotSilentlyReplaceSavedProgress() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: FakeTransport())
        let first = try store.prepare(fixture.invitation, deviceLabel: "My phone")
        fixture.retainForCleanup(first)
        let other = try fixture.invitationWith(person: "another-person")
        XCTAssertThrowsError(try store.prepare(other, deviceLabel: "My phone"))
        XCTAssertEqual(try store.loadAttempt(), first)
    }

    func testFreshSameAccountLinkRefreshesSavedPendingStateWithoutAnotherJoin() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let transport = FakeTransport()
        let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
        let original = try store.prepare(fixture.invitation, deviceLabel: "My phone")
        fixture.retainForCleanup(original)
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        transport.handler = { _, _, _ in
            try response(["state": "pending", "approval_code": "ABCDEF2345", "expires_at": now - 1,
                          "status_expires_at": now + 86_400_000])
        }
        _ = try await store.submit()
        var statusChecks = 0
        let renewedDeadline = now + 86_400_000
        transport.handler = { url, method, body in
            if method == "GET" { return try response(["error": "invalid_request"], status: 400) }
            XCTAssertEqual(url.path, "/enroll/status", "The Server reports whether the saved Join is still pending")
            let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(body)) as? [String: String])
            XCTAssertEqual(fields["status_secret"], original.statusSecret)
            statusChecks += 1
            return try response(["state": "pending", "person_id": fixture.invitation.personID,
                                 "device_id": original.deviceID, "approval_code": "FGHIJK2345", "expires_at": renewedDeadline,
                                 "status_expires_at": renewedDeadline + 86_400_000, "request_generation": 2])
        }
        let flow = NativeGuidedJoinCoordinator(store: store, deviceName: "My phone")
        await flow.receive(fixture.url(try fixture.invitationWith(token: String(repeating: "2", count: 64))))
        XCTAssertEqual(statusChecks, 1)
        XCTAssertEqual(flow.screen, .pending)
        let saved = try XCTUnwrap(NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport).loadAttempt())
        XCTAssertEqual(saved.id, original.id)
        XCTAssertEqual(saved.deviceID, original.deviceID)
        XCTAssertEqual(saved.statusSecret, original.statusSecret)
        XCTAssertEqual(saved.approvalCode, "FGHIJK2345")
        XCTAssertEqual(saved.approvalExpiresAt, renewedDeadline)
    }

    func testPendingReplyDoesNotRequireStatusWindowToOutlastApprovalWindow() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let transport = FakeTransport()
        let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
        let prepared = try store.prepare(fixture.invitation, deviceLabel: "My phone")
        fixture.retainForCleanup(prepared)
        let approvalDeadline = Int64(Date().timeIntervalSince1970 * 1000) + 60_000
        let statusDeadline = approvalDeadline - 1_000
        let renewedApprovalDeadline = approvalDeadline + 60_000
        let renewedStatusDeadline = renewedApprovalDeadline - 1_000
        var statusRequests = 0
        var resumeRequests = 0
        transport.handler = { url, _, _ in
            switch url.path {
            case "/enroll":
                return try response(["state": "pending", "approval_code": "ABCDEF2345",
                                     "expires_at": approvalDeadline, "status_expires_at": statusDeadline])
            case "/enroll/status":
                statusRequests += 1
                return try response(["state": "pending", "approval_code": "ABCDEF2345",
                                     "expires_at": approvalDeadline, "status_expires_at": statusDeadline])
            case "/enroll/resume":
                resumeRequests += 1
                return try response(["state": "pending", "person_id": fixture.invitation.personID,
                                     "device_id": prepared.deviceID, "approval_code": "FGHIJK2345",
                                     "expires_at": renewedApprovalDeadline,
                                     "status_expires_at": renewedStatusDeadline, "request_generation": 1])
            default:
                XCTFail("Unexpected guided-join request: \(url.path)")
                throw NativeJoinError.invalidResponse
            }
        }

        let attempt = try await store.submit()
        XCTAssertEqual(attempt.phase, .pending)
        XCTAssertEqual(attempt.approvalExpiresAt, approvalDeadline)
        XCTAssertEqual(attempt.statusExpiresAt, statusDeadline)
        XCTAssertEqual(try store.loadAttempt(), attempt)

        let checked = try await store.checkApproval()
        XCTAssertEqual(checked.phase, .pending)
        XCTAssertEqual(checked.approvalExpiresAt, approvalDeadline)
        XCTAssertEqual(checked.statusExpiresAt, statusDeadline)

        var expired = checked
        expired.phase = .expired
        try fixture.saveLegacyAttempt(expired)
        let resumed = try await store.checkApproval()
        XCTAssertEqual(resumed.phase, .pending)
        XCTAssertEqual(resumed.approvalExpiresAt, renewedApprovalDeadline)
        XCTAssertEqual(resumed.statusExpiresAt, renewedStatusDeadline)
        XCTAssertEqual(statusRequests, 1)
        XCTAssertEqual(resumeRequests, 1)
    }

    func testPendingApprovalCodeRemainsAvailableWhenClientClockIsAhead() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let transport = FakeTransport()
        let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
        let original = try store.prepare(fixture.invitation, deviceLabel: "My phone")
        fixture.retainForCleanup(original)
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let serverDeadline = now - 60_000
        let statusDeadline = now + 86_400_000
        transport.handler = { _, _, _ in
            try response(["state": "pending", "approval_code": "ABCDEF2345",
                          "expires_at": serverDeadline, "status_expires_at": statusDeadline])
        }
        _ = try await store.submit()
        transport.handler = { url, _, _ in
            XCTAssertEqual(url.path, "/enroll/status", "The Server owns pending versus expired state")
            return try response(["state": "pending", "approval_code": "ABCDEF2345",
                                 "expires_at": serverDeadline, "status_expires_at": statusDeadline])
        }

        let flow = NativeGuidedJoinCoordinator(store: store, deviceName: "My phone")
        await flow.restore()

        XCTAssertEqual(flow.screen, .pending)
        XCTAssertEqual(flow.currentApprovalCode, "ABCDEF2345")
    }

    func testPreparedExpiredInvitationUsesServerAfterResumeHasNoReceipt() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let transport = FakeTransport()
        let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
        let original = try store.prepare(fixture.invitation, deviceLabel: "My phone")
        fixture.retainForCleanup(original)
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
        var invitation = try XCTUnwrap(fields["invitation"] as? [String: Any])
        invitation["expires_at"] = Int64(Date().timeIntervalSince1970 * 1000) - 60_000
        fields["invitation"] = invitation
        let aged = try JSONDecoder().decode(NativeJoinAttempt.self, from: JSONSerialization.data(withJSONObject: fields))
        try fixture.saveLegacyAttempt(aged)

        var statusQueries = 0
        var resumes = 0
        var joins = 0
        transport.handler = { url, _, body in
            switch url.path {
            case "/enroll/status":
                statusQueries += 1
                return try response(["error": "not_found"], status: 404)
            case "/enroll/resume":
                resumes += 1
                let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(body)) as? [String: String])
                XCTAssertEqual(fields["status_secret"], original.statusSecret)
                return try response(["error": "not_found"], status: 404)
            case "/enroll":
                joins += 1
                let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(body)) as? [String: String])
                XCTAssertEqual(fields["status_secret"], original.statusSecret)
                XCTAssertEqual(fields["invite_token"], original.invitation.inviteToken)
                return try response(["error": "expired"], status: 410)
            default:
                XCTFail("Unexpected request path: \(url.path)")
                return try response(["error": "not_found"], status: 404)
            }
        }

        let flow = NativeGuidedJoinCoordinator(store: store, deviceName: "My phone")
        await flow.restore()

        XCTAssertEqual(statusQueries, 1)
        XCTAssertEqual(resumes, 1)
        XCTAssertEqual(joins, 1)
        XCTAssertEqual(try store.loadAttempt()?.phase, .expired)
        XCTAssertEqual(flow.screen, .invitationExpired)
    }

    func testLegacyExpiredJoinResumesAutomaticallyAfterLostReplyAndRestart() async throws {
        for lostFirstReply in [false, true] {
            let fixture = try Fixture()
            defer { fixture.cleanup() }
            let transport = FakeTransport()
            let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
            var original = try store.prepare(fixture.invitation, deviceLabel: "My phone")
            fixture.retainForCleanup(original)
            let now = Int64(Date().timeIntervalSince1970 * 1000)
            original.phase = .expired
            original.approvalCode = lostFirstReply ? nil : "ABCDEF2345"
            original.approvalExpiresAt = lostFirstReply ? nil : now - 60_000
            original.statusExpiresAt = lostFirstReply ? nil : now + 86_400_000
            try fixture.saveLegacyAttempt(original)
            var firstBody: Data?
            var renewalCount = 0
            let renewedDeadline = now + 86_400_000
            transport.handler = { url, method, body in
                XCTAssertEqual(url.path, "/enroll/resume")
                XCTAssertEqual(method, "POST")
                let body = try XCTUnwrap(body)
                let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: String])
                XCTAssertEqual(fields["status_secret"], original.statusSecret)
                XCTAssertNil(fields["invite_token"], "Renewal cannot spend another invitation")
                XCTAssertNotNil(fields["public_certificate"])
                renewalCount += 1
                if firstBody == nil {
                    firstBody = body
                    throw URLError(.networkConnectionLost)
                }
                XCTAssertEqual(body, firstBody, "A lost renewal response must replay the original bound request")
                return try response(["state": "pending", "person_id": fixture.invitation.personID,
                                     "device_id": original.deviceID, "approval_code": "FGHIJK2345",
                                     "expires_at": renewedDeadline, "status_expires_at": renewedDeadline + 86_400_000,
                                     "request_generation": 2])
            }
            let interrupted = NativeGuidedJoinCoordinator(store: store, deviceName: "My phone")
            await interrupted.restore()
            XCTAssertEqual(interrupted.screen, .unreachable)
            XCTAssertNil(interrupted.currentApprovalCode)
            XCTAssertEqual(try store.loadAttempt(), original)
            let reopenedStore = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
            let reopened = NativeGuidedJoinCoordinator(store: reopenedStore, deviceName: "My phone")
            await reopened.restore()
            XCTAssertEqual(renewalCount, 2)
            XCTAssertEqual(reopened.screen, .pending)
            XCTAssertEqual(reopened.currentApprovalCode, "FGHIJK2345")
            reopened.invalidateApprovalObservation()
            XCTAssertNil(reopened.currentApprovalCode, "Returning offline cannot advertise a saved code as current")
            let resumed = try XCTUnwrap(reopenedStore.loadAttempt())
            XCTAssertEqual(resumed.id, original.id)
            XCTAssertEqual(resumed.deviceID, original.deviceID)
            XCTAssertEqual(resumed.certificateDER, original.certificateDER)
            XCTAssertEqual(resumed.statusSecret, original.statusSecret)
            XCTAssertEqual(resumed.approvalCode, "FGHIJK2345")
            XCTAssertEqual(resumed.approvalExpiresAt, renewedDeadline)
            XCTAssertEqual(resumed.requestGeneration, 2)
            XCTAssertNil(try reopenedStore.approvedRecord())
        }
    }

    func testLostInitialReplyRestoresPreparedRequestThroughResumeAfterStatusHorizon() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let transport = FakeTransport()
        let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
        let original = try store.prepare(fixture.invitation, deviceLabel: "My phone")
        fixture.retainForCleanup(original)
        var initialPosts = 0
        transport.handler = { url, _, _ in
            XCTAssertEqual(url.path, "/enroll")
            initialPosts += 1
            // The server accepted the original Join; its response was lost.
            throw URLError(.networkConnectionLost)
        }
        do { _ = try await store.submit(); XCTFail("The first reply is lost") }
        catch is URLError {}
        let interrupted = try XCTUnwrap(store.loadAttempt())
        XCTAssertEqual(interrupted.phase, .prepared)
        XCTAssertNil(interrupted.approvalCode)
        XCTAssertNil(interrupted.requestGeneration)
        // Model the same stored request after long offline time, without
        // changing the prepared phase into an observed expired response.
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(interrupted)) as? [String: Any])
        var invitation = try XCTUnwrap(fields["invitation"] as? [String: Any])
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        invitation["expires_at"] = now - 172_800_000
        fields["invitation"] = invitation
        let aged = try JSONDecoder().decode(NativeJoinAttempt.self, from: JSONSerialization.data(withJSONObject: fields))
        try fixture.saveLegacyAttempt(aged)
        var statusQueries = 0
        var resumes = 0
        transport.handler = { url, _, body in
            if url.path == "/enroll/status" {
                statusQueries += 1
                return try response(["error": "not_found"], status: 404)
            }
            XCTAssertEqual(url.path, "/enroll/resume", "A spent invitation cannot be replayed after a lost reply")
            let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(body)) as? [String: String])
            XCTAssertEqual(fields["status_secret"], original.statusSecret)
            XCTAssertNil(fields["invite_token"])
            let certificate = try XCTUnwrap(fields["public_certificate"])
            XCTAssertEqual(NativeEnrollmentSettings.certificateDER(from: certificate), original.certificateDER)
            resumes += 1
            if resumes == 1 { throw URLError(.networkConnectionLost) }
            return try response(["state": "pending", "person_id": original.invitation.personID,
                                 "device_id": original.deviceID, "approval_code": "FGHIJK2345",
                                 "expires_at": now + 86_400_000, "status_expires_at": now + 172_800_000,
                                 "request_generation": 2])
        }
        let restoring = NativeGuidedJoinCoordinator(store: store, deviceName: "My phone")
        await restoring.restore()
        XCTAssertEqual(restoring.screen, .unreachable)
        XCTAssertEqual(try store.loadAttempt(), aged)
        let reopened = NativeGuidedJoinCoordinator(
            store: NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport), deviceName: "My phone")
        await reopened.restore()
        XCTAssertEqual(reopened.screen, .pending)
        XCTAssertEqual(statusQueries, 2)
        XCTAssertEqual(resumes, 2)
        XCTAssertEqual(initialPosts, 1)
        let recovered = try XCTUnwrap(store.loadAttempt())
        XCTAssertEqual(recovered.id, original.id)
        XCTAssertEqual(recovered.identityLabel, original.identityLabel)
        XCTAssertEqual(recovered.statusSecret, original.statusSecret)
        XCTAssertEqual(recovered.deviceID, original.deviceID)
        XCTAssertEqual(recovered.certificateDER, original.certificateDER)
        XCTAssertEqual(recovered.requestGeneration, 2)
        XCTAssertEqual(recovered.approvalCode, "FGHIJK2345")
    }

    func testRenewalCannotAdoptAnotherPersonOrDevice() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let transport = FakeTransport()
        let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
        var original = try store.prepare(fixture.invitation, deviceLabel: "My phone")
        fixture.retainForCleanup(original)
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        original.phase = .expired
        original.approvalCode = "ABCDEF2345"
        original.approvalExpiresAt = now - 1
        original.statusExpiresAt = now + 86_400_000
        try fixture.saveLegacyAttempt(original)
        for (person, device) in [("another-person", original.deviceID),
                                 (fixture.invitation.personID, String(repeating: "0", count: 64))] {
            transport.handler = { _, _, _ in
                try response(["state": "pending", "person_id": person, "device_id": device,
                              "approval_code": "FGHIJK2345", "expires_at": now + 86_400_000,
                              "status_expires_at": now + 172_800_000, "request_generation": 2])
            }
            do { _ = try await store.checkApproval(); XCTFail("Renewal must preserve the original account/key binding") }
            catch NativeJoinError.wrongApproval {}
            XCTAssertEqual(try store.loadAttempt(), original)
            XCTAssertNil(try store.approvedRecord())
        }
    }

    func testExpiredRequestWithCancellationIntentCancelsWithoutRenewing() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let transport = FakeTransport()
        let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
        var original = try store.prepare(fixture.invitation, deviceLabel: "My phone")
        fixture.retainForCleanup(original)
        original.phase = .expired
        original.approvalCode = "ABCDEF2345"
        original.approvalExpiresAt = 1
        original.statusExpiresAt = 2
        original.cancellationRequested = true
        try fixture.saveLegacyAttempt(original)
        var cancellations = 0
        transport.handler = { url, _, _ in
            XCTAssertEqual(url.path, "/enroll/cancel", "Cancellation must not create a fresh approval generation")
            cancellations += 1
            return try response(["state": "cancelled"])
        }
        let flow = NativeGuidedJoinCoordinator(store: store, deviceName: "My phone")
        await flow.restore()
        await flow.retry()
        XCTAssertEqual(cancellations, 1)
        XCTAssertEqual(try store.loadAttempt()?.phase, .cancelled)
        XCTAssertEqual(try store.loadAttempt()?.deviceID, original.deviceID)
        XCTAssertEqual(try store.loadAttempt()?.cancellationRequested, true)
    }

    func testDeniedRevokedAndCancelledRequestsStayTerminalOnRestore() async throws {
        for state in ["denied", "revoked", "cancelled"] {
            let fixture = try Fixture()
            defer { fixture.cleanup() }
            let transport = FakeTransport()
            let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
            let original = try store.prepare(fixture.invitation, deviceLabel: "My phone")
            fixture.retainForCleanup(original)
            transport.handler = { _, _, _ in try fixture.pendingResponse() }
            _ = try await store.submit()
            transport.handler = { _, _, _ in try response(["state": state]) }
            let stopped = try await store.checkApproval()
            XCTAssertTrue(stopped.isTerminal)
            transport.handler = { _, _, _ in
                XCTFail("Owner refusal, revocation and cancellation must not automatically renew")
                throw NativeJoinError.unavailable
            }
            let flow = NativeGuidedJoinCoordinator(store: store, deviceName: "My phone")
            await flow.restore()
            await flow.retry()
            XCTAssertEqual(try store.loadAttempt(), stopped)
        }
    }

    func testDelayedResumeCannotOverwriteNewerGenerationOrCommittedCancellation() async throws {
        for cancelBeforeLateReply in [false, true] {
            let fixture = try Fixture()
            defer { fixture.cleanup() }
            let transport = FakeTransport()
            let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
            var original = try store.prepare(fixture.invitation, deviceLabel: "My phone")
            fixture.retainForCleanup(original)
            let now = Int64(Date().timeIntervalSince1970 * 1000)
            original.phase = .pending
            original.approvalCode = "ABCDEF2345"
            original.approvalExpiresAt = now + 60_000
            original.statusExpiresAt = now + 86_400_000
            original.requestGeneration = 1
            try fixture.saveLegacyAttempt(original)
            let (started, start) = AsyncStream<Void>.makeStream()
            let (released, release) = AsyncStream<Void>.makeStream()
            var statusCalls = 0
            transport.handler = { url, _, _ in
                if url.path == "/enroll/cancel" {
                    return try response(["state": "cancelled", "request_generation": 2])
                }
                XCTAssertEqual(url.path, "/enroll/resume")
                statusCalls += 1
                if statusCalls == 1 {
                    start.yield()
                    for await _ in released { break }
                    return try response(["state": "pending", "person_id": fixture.invitation.personID,
                                         "device_id": original.deviceID, "approval_code": "ABCDEF2345",
                                         "expires_at": now + 60_000, "status_expires_at": now + 86_400_000,
                                         "request_generation": 1])
                }
                return try response(["state": "pending", "person_id": fixture.invitation.personID,
                                     "device_id": original.deviceID, "approval_code": "FGHIJK2345",
                                     "expires_at": now + 86_400_000, "status_expires_at": now + 172_800_000,
                                     "request_generation": 2])
            }
            let delayed = Task { try await store.checkApproval() }
            for await _ in started { break }
            let latest = try await store.checkApproval()
            XCTAssertEqual(latest.requestGeneration, 2)
            if cancelBeforeLateReply { _ = try await store.cancel() }
            release.yield()
            let late = try await delayed.value
            let saved = try XCTUnwrap(store.loadAttempt())
            XCTAssertEqual(late, saved)
            XCTAssertEqual(saved.requestGeneration, 2)
            XCTAssertEqual(saved.approvalCode, "FGHIJK2345")
            XCTAssertEqual(saved.phase, cancelBeforeLateReply ? .cancelled : .pending)
        }
    }

    func testCurrentServerGenerationOwnsTheApprovalTuple() async throws {
        for generation in [Int64(2), Int64(3)] {
            for code in ["ABCDEF2345", "FGHIJK2345"] {
                let fixture = try Fixture()
                defer { fixture.cleanup() }
                let transport = FakeTransport()
                let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
                var original = try store.prepare(fixture.invitation, deviceLabel: "My phone")
                fixture.retainForCleanup(original)
                let now = Int64(Date().timeIntervalSince1970 * 1000)
                original.phase = .pending
                original.approvalCode = "ABCDEF2345"
                original.approvalExpiresAt = now + 86_400_000
                original.statusExpiresAt = now + 172_800_000
                original.requestGeneration = 2
                try fixture.saveLegacyAttempt(original)
                transport.handler = { _, _, _ in
                    try response(["state": "pending", "person_id": fixture.invitation.personID,
                                  "device_id": original.deviceID, "approval_code": code,
                                  "expires_at": now + 60_000, "status_expires_at": now + 120_000,
                                  "request_generation": generation])
                }
                let updated = try await store.checkApproval()
                XCTAssertEqual(updated.approvalCode, code)
                XCTAssertEqual(updated.approvalExpiresAt, now + 60_000)
                XCTAssertEqual(updated.statusExpiresAt, now + 120_000)
                XCTAssertEqual(updated.requestGeneration, generation)
                XCTAssertEqual(try store.loadAttempt(), updated)
            }
        }
    }

    func testStaleCancellationReconcilesCurrentTupleAndKeepsIntentAfterLostReply() async throws {
        for lostFirstReply in [false, true] {
            let fixture = try Fixture()
            defer { fixture.cleanup() }
            let transport = FakeTransport()
            let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
            var original = try store.prepare(fixture.invitation, deviceLabel: "My phone")
            fixture.retainForCleanup(original)
            let now = Int64(Date().timeIntervalSince1970 * 1000)
            original.phase = .expired
            original.approvalCode = lostFirstReply ? nil : "ABCDEF2345"
            original.approvalExpiresAt = lostFirstReply ? nil : now - 172_800_000
            original.statusExpiresAt = lostFirstReply ? nil : now - 86_400_000
            original.requestGeneration = lostFirstReply ? nil : 1
            try fixture.saveLegacyAttempt(original)
            var calls = 0
            var sentCurrentTuple: Data?
            transport.handler = { url, _, body in
                XCTAssertEqual(url.path, "/enroll/cancel", "Cancellation reconciliation never invokes renewal")
                XCTAssertEqual(try store.loadAttempt()?.cancellationRequested, true)
                let body = try XCTUnwrap(body)
                let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
                XCTAssertEqual(fields["status_secret"] as? String, original.statusSecret)
                XCTAssertEqual(fields["expected_device_id"] as? String, original.deviceID)
                calls += 1
                if calls == 1 {
                    let suppliedCode = try XCTUnwrap(fields["approval_code"] as? String)
                    XCTAssertEqual(suppliedCode.utf8.count, 10)
                    XCTAssertTrue(suppliedCode.utf8.allSatisfy { (65...90).contains($0) || (50...55).contains($0) })
                    XCTAssertGreaterThan(try XCTUnwrap(fields["expected_expires_at"] as? Int64), 0)
                    return try response(["error": "stale_request", "current": ["state": "expired",
                                         "person_id": fixture.invitation.personID, "device_id": original.deviceID,
                                         "approval_code": "FGHIJK2345", "expires_at": now - 60_000,
                                         "status_expires_at": now + 86_400_000, "request_generation": 2]], status: 409)
                }
                XCTAssertEqual(fields["approval_code"] as? String, "FGHIJK2345")
                XCTAssertEqual(fields["expected_expires_at"] as? Int64, now - 60_000)
                if calls == 2 {
                    sentCurrentTuple = body
                    throw URLError(.networkConnectionLost)
                }
                XCTAssertEqual(body, sentCurrentTuple)
                return try response(["state": "cancelled", "request_generation": 2])
            }
            let flow = NativeGuidedJoinCoordinator(store: store, deviceName: "My phone")
            await flow.cancelRequest()
            XCTAssertEqual(flow.screen, .unreachable)
            let reopenedStore = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
            XCTAssertEqual(try reopenedStore.loadAttempt()?.requestGeneration, 2)
            XCTAssertEqual(try reopenedStore.loadAttempt()?.cancellationRequested, true)
            let reopened = NativeGuidedJoinCoordinator(store: reopenedStore, deviceName: "My phone")
            await reopened.restore()
            XCTAssertEqual(calls, 3)
            XCTAssertEqual(reopened.screen, .cancelled)
            XCTAssertEqual(try reopenedStore.loadAttempt()?.phase, .cancelled)
        }
    }

    func testStaleCancellationFollowsRepeatedServerTupleChangesUntilCancelled() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let transport = FakeTransport()
        let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
        var original = try store.prepare(fixture.invitation, deviceLabel: "My phone")
        fixture.retainForCleanup(original)
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let initialTuple = (code: "ABCDEF2345", deadline: now - 120_000, generation: Int64(1))
        original.phase = .expired
        original.approvalCode = initialTuple.code
        original.approvalExpiresAt = initialTuple.deadline
        original.statusExpiresAt = now + 1_800_000
        original.requestGeneration = initialTuple.generation
        try fixture.saveLegacyAttempt(original)

        let currentTuples: [(code: String, deadline: Int64, generation: Int64)] = [
            ("FGHIJK2345", now - 60_000, 2),
            ("KLMNOP3456", now, 3),
            ("PQRSTU4567", now + 60_000, 4)
        ]
        var calls = 0
        transport.handler = { url, _, body in
            XCTAssertEqual(url.path, "/enroll/cancel", "Cancellation reconciliation never invokes renewal")
            XCTAssertEqual(try store.loadAttempt()?.cancellationRequested, true)
            let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(body)) as? [String: Any])
            let expectedTuple = calls == 0 ? initialTuple : currentTuples[calls - 1]
            XCTAssertEqual(fields["status_secret"] as? String, original.statusSecret)
            XCTAssertEqual(fields["expected_device_id"] as? String, original.deviceID)
            XCTAssertEqual(fields["approval_code"] as? String, expectedTuple.code)
            XCTAssertEqual(fields["expected_expires_at"] as? Int64, expectedTuple.deadline)
            calls += 1

            guard calls <= currentTuples.count else {
                return try response(["state": "cancelled", "request_generation": 4])
            }
            let tuple = currentTuples[calls - 1]
            return try response(["error": "stale_request", "current": [
                "state": "expired", "person_id": fixture.invitation.personID,
                "device_id": original.deviceID, "approval_code": tuple.code,
                "expires_at": tuple.deadline, "status_expires_at": now + 1_800_000,
                "request_generation": tuple.generation
            ]], status: 409)
        }

        let cancelled = try await store.cancel()
        XCTAssertEqual(calls, 4)
        XCTAssertEqual(cancelled.phase, .cancelled)
        XCTAssertEqual(cancelled.requestGeneration, 4)
        XCTAssertEqual(cancelled.deviceID, original.deviceID)
        XCTAssertEqual(cancelled.cancellationRequested, true)
    }

    func testStaleCancellationRejectsUnchangedEffectiveTupleAfterOneRequest() async throws {
        for staleGeneration in [Int64(1), Int64(2)] {
            let fixture = try Fixture()
            defer { fixture.cleanup() }
            let transport = FakeTransport()
            let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
            var original = try store.prepare(fixture.invitation, deviceLabel: "My phone")
            fixture.retainForCleanup(original)
            let now = Int64(Date().timeIntervalSince1970 * 1000)
            original.phase = .pending
            original.approvalCode = "FGHIJK2345"
            original.approvalExpiresAt = now + 60_000
            original.statusExpiresAt = now + 86_400_000
            original.requestGeneration = 2
            try fixture.saveLegacyAttempt(original)

            var calls = 0
            transport.handler = { url, _, body in
                XCTAssertEqual(url.path, "/enroll/cancel")
                let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(body)) as? [String: Any])
                XCTAssertEqual(fields["approval_code"] as? String, original.approvalCode)
                XCTAssertEqual(fields["expected_expires_at"] as? Int64, original.approvalExpiresAt)
                calls += 1
                let isOlderGeneration = staleGeneration < original.requestGeneration!
                return try response(["error": "stale_request", "current": [
                    "state": "pending", "person_id": fixture.invitation.personID,
                    "device_id": original.deviceID,
                    "approval_code": isOlderGeneration ? "ABCDEF2345" : original.approvalCode!,
                    "expires_at": isOlderGeneration ? now - 60_000 : original.approvalExpiresAt!,
                    "status_expires_at": original.statusExpiresAt!, "request_generation": staleGeneration
                ]], status: 409)
            }

            do {
                _ = try await store.cancel()
                XCTFail("A reply that cannot advance the effective tuple must stop cancellation reconciliation")
            } catch NativeJoinError.invalidResponse {}
            XCTAssertEqual(calls, 1)
            XCTAssertEqual(try store.loadAttempt()?.cancellationRequested, true)
            XCTAssertEqual(try store.loadAttempt()?.approvalCode, original.approvalCode)
            XCTAssertEqual(try store.loadAttempt()?.requestGeneration, original.requestGeneration)
        }
    }

    func testCanonicallySimilarButDifferentWireAccountCannotApproveThisInstallation() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let transport = FakeTransport()
        let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
        let invitation = try fixture.invitationWith(person: "caf\u{00e9}")
        let prepared = try store.prepare(invitation, deviceLabel: "My phone")
        fixture.retainForCleanup(prepared)
        transport.handler = { _, _, _ in
            try response(["state": "approved", "person_id": "cafe\u{0301}", "device_id": prepared.deviceID])
        }
        do { _ = try await store.checkApproval(); XCTFail("Approval must name the exact account from the invitation") }
        catch NativeJoinError.wrongApproval {}
        XCTAssertNil(try store.approvedRecord())
        XCTAssertEqual(try store.loadAttempt()?.phase, .prepared)
    }

    func testDestinationCheckDoesNotDiscloseTheInvitationOrCreateARequest() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let transport = FakeTransport()
        let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
        transport.handler = { url, method, body in
            XCTAssertEqual(method, "GET")
            XCTAssertNil(body)
            XCTAssertNil(url.query)
            XCTAssertNil(url.fragment)
            XCTAssertFalse(url.absoluteString.contains(fixture.invitation.inviteToken))
            return try response(["error": "invalid_request"], status: 400)
        }
        try await store.verifyDestination(fixture.invitation)
        XCTAssertNil(try store.loadAttempt())
    }

    func testTamperedTrustOrDeviceDestinationIsRejected() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        var fields = fixture.payload
        fields["ca_sha256"] = String(repeating: "0", count: 64)
        XCTAssertThrowsError(try NativeJoinInvitation.decodePayload(JSONSerialization.data(withJSONObject: fields)))
        fields = fixture.payload
        fields["device_url"] = "https://another-server.test:18443"
        XCTAssertThrowsError(try NativeJoinInvitation.decodePayload(JSONSerialization.data(withJSONObject: fields)))
    }

    func testV2InvitationRequiresAnHTTPSDeviceOriginAndIgnoresRelayURL() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        var fields = fixture.payload
        fields["relay_url"] = "wss://another-server.test:8123/relay"
        let decoded = try NativeJoinInvitation.decodePayload(JSONSerialization.data(withJSONObject: fields))
        XCTAssertEqual(decoded.deviceURL, URL(string: "https://relay.example.test:18443"))
        for origin in [nil, "http://relay.example.test:18443", "https://relay.example.test:18443/v2",
                       "https://relay.example.test:18443?x=1", "https://relay.example.test:18443#x",
                       "https://user@relay.example.test:18443"] as [String?] {
            fields["device_url"] = origin
            XCTAssertThrowsError(try NativeJoinInvitation.decodePayload(JSONSerialization.data(withJSONObject: fields)))
        }
    }

    func testUnsupportedInvitationVersionIsRefusedBeforeAnyRequest() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        var fields = fixture.payload
        fields["v"] = 3
        let data = try JSONSerialization.data(withJSONObject: fields)
        let encoded = data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let url = try XCTUnwrap(URL(string: "harklight://join#" + encoded))
        let transport = FakeTransport()
        transport.handler = { _, _, _ in
            XCTFail("An unsupported invitation must not reach the network.")
            throw NativeJoinError.refused
        }
        let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
        let flow = NativeGuidedJoinCoordinator(store: store, deviceName: "My phone")
        await flow.receive(url)
        XCTAssertEqual(flow.screen, .refused)
        XCTAssertEqual(flow.message, "Joining could not be confirmed. Ask the owner for help; your existing account and identity have been kept.")
        XCTAssertNil(try store.loadAttempt())
    }

    func testUnsupportedSavedInvitationDoesNotBlockAReissuedInvitation() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: FakeTransport())
        let prior = try store.prepare(fixture.invitation, deviceLabel: "My phone")
        fixture.retainForCleanup(prior)
        var saved = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(prior)) as? [String: Any])
        var unsupported = fixture.payload
        unsupported["v"] = 3
        saved["invitation"] = unsupported
        try fixture.saveAttemptData(JSONSerialization.data(withJSONObject: saved))

        XCTAssertNil(try store.loadAttempt())
        let replacement = try fixture.invitationWith(token: String(repeating: "2", count: 64))
        let reissued = try store.prepare(replacement, deviceLabel: "My phone")
        fixture.retainForCleanup(reissued)
        XCTAssertEqual(try store.loadAttempt()?.invitation, replacement)
    }

    func testConnectedScreenWaitsForOwnerApprovalAndRelayProgress() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let transport = FakeTransport()
        let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
        let flow = NativeGuidedJoinCoordinator(store: store, deviceName: "My phone")
        var relayReached = false
        flow.connectApproved = { _ in relayReached }
        transport.handler = { url, method, _ in
            if method == "GET" { return try response(["error": "invalid_request"], status: 400) }
            if url.path == "/enroll" { return try fixture.pendingResponse() }
            let saved = try XCTUnwrap(store.loadAttempt())
            return try response(["state": "approved", "person_id": fixture.invitation.personID,
                                 "device_id": saved.deviceID])
        }
        await flow.receive(fixture.url())
        XCTAssertEqual(flow.screen, .confirmation)
        XCTAssertNil(try store.loadAttempt())
        await flow.join()
        fixture.retainForCleanup(try XCTUnwrap(store.loadAttempt()))
        XCTAssertEqual(flow.screen, .pending)
        await flow.retry()
        XCTAssertEqual(flow.screen, .approvedFinishing)
        XCTAssertTrue(flow.isShowing)
        XCTAssertNotNil(flow.message, "An observed first-connection failure must explain why join is waiting")
        XCTAssertFalse(flow.busy, "The visible Try again action must be enabled after failure")
        XCTAssertFalse(flow.isApprovedConnectBusy)
        relayReached = true
        await flow.retry()
        XCTAssertEqual(flow.screen, .connected)
    }

    func testDestinationProbeDoesNotRefuseRedirectStatus() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let transport = FakeTransport()
        let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
        var requests = 0
        transport.handler = { url, method, body in
            XCTAssertEqual(url, fixture.invitation.enrollmentURL)
            XCTAssertEqual(method, "GET")
            XCTAssertNil(body)
            requests += 1
            return try response(["location": "/enroll"], status: 302)
        }

        try await store.verifyDestination(fixture.invitation)

        XCTAssertEqual(requests, 1)
        XCTAssertNil(try store.loadAttempt())
    }

    func testOfflineInvitationCheckCanRetryWithoutSendingAJoinRequest() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let transport = FakeTransport()
        let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
        let flow = NativeGuidedJoinCoordinator(store: store, deviceName: "My phone")
        var reachable = false
        transport.handler = { _, method, body in
            XCTAssertEqual(method, "GET")
            XCTAssertNil(body)
            if !reachable { throw URLError(.notConnectedToInternet) }
            return try response(["error": "invalid_request"], status: 400)
        }
        await flow.receive(fixture.url())
        XCTAssertEqual(flow.screen, .unreachable)
        XCTAssertNil(try store.loadAttempt())
        reachable = true
        await flow.retry()
        XCTAssertEqual(flow.screen, .confirmation)
        XCTAssertNil(try store.loadAttempt())
    }

    func testUnansweredNotificationPromptDoesNotHoldTheInbox() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let transport = FakeTransport()
        let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
        let flow = NativeGuidedJoinCoordinator(store: store, deviceName: "My phone")
        flow.connectApproved = { _ in true }
        transport.handler = { _, method, _ in
            if method == "GET" { return try response(["error": "invalid_request"], status: 400) }
            let saved = try XCTUnwrap(store.loadAttempt())
            let deadline = Int64(Date().timeIntervalSince1970 * 1000) + 600_000
            return try response(["state": "approved", "person_id": fixture.invitation.personID,
                                 "device_id": saved.deviceID, "approval_code": "ABCDEF2345",
                                 "expires_at": deadline, "status_expires_at": deadline + 86_400_000])
        }
        await flow.receive(fixture.url())
        await flow.join()
        fixture.retainForCleanup(try XCTUnwrap(store.loadAttempt()))
        XCTAssertEqual(flow.screen, .connected)
        flow.continueConnected()
        let (started, start) = AsyncStream<Void>.makeStream()
        let (released, release) = AsyncStream<Void>.makeStream()
        flow.notificationChoice = { enabled in
            XCTAssertTrue(enabled)
            start.yield()
            for await _ in released { break }
        }
        let choosing = Task { await flow.chooseNotifications(true) }
        for await _ in started { break }
        XCTAssertFalse(flow.isShowing, "The real inbox is available while notification permission is unanswered")
        release.yield()
        await choosing.value
    }

    func testEstablishedInstallationKeepsItsInboxAvailableAfterOfflineRestore() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let transport = FakeTransport()
        let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
        let prepared = try store.prepare(fixture.invitation, deviceLabel: "My phone")
        fixture.retainForCleanup(prepared)
        transport.handler = { _, _, _ in
            try response(["state": "approved", "person_id": fixture.invitation.personID,
                          "device_id": prepared.deviceID])
        }
        _ = try await store.checkApproval()
        let records = NativeEnrollmentStore(service: fixture.namespace)
        try records.markForegroundRelayConfirmed(for: prepared.deviceID)
        try records.markNotificationExplanationSeen(for: prepared.deviceID)
        let reopened = NativeGuidedJoinCoordinator(store: store, deviceName: "My phone")
        reopened.connectApproved = { _ in false }
        await reopened.restore()
        XCTAssertFalse(reopened.isShowing)
        XCTAssertNotEqual(reopened.screen, .connected, "Offline restore must not claim current connectivity")
        XCTAssertEqual(try store.approvedRecord()?.deviceID, prepared.deviceID)
    }

    func testFailedRemoteRemovalCannotReplaceTheCurrentAccount() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let transport = FakeTransport()
        let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
        let prepared = try store.prepare(fixture.invitation, deviceLabel: "My phone")
        fixture.retainForCleanup(prepared)
        transport.handler = { _, method, _ in
            if method == "GET" { return try response(["error": "invalid_request"], status: 400) }
            return try response(["state": "approved", "person_id": fixture.invitation.personID,
                                 "device_id": prepared.deviceID])
        }
        _ = try await store.checkApproval()
        let old = try store.approvedRecord()
        let flow = NativeGuidedJoinCoordinator(store: store, deviceName: "My phone")
        let other = try fixture.invitationWith(person: "another-person")
        await flow.receive(fixture.url(other))
        XCTAssertEqual(flow.screen, .existingAccount)
        XCTAssertEqual(try store.approvedRecord(), old)
        flow.considerReplacement()
        transport.removalHandler = { _, _, _, _ in throw URLError(.networkConnectionLost) }
        await flow.confirmReplacement()
        XCTAssertEqual(flow.screen, .replacementConfirmation)
        XCTAssertEqual(try store.approvedRecord(), old)
    }

    func testEarlierApprovedInstallationKeepsItsDurableInboxOfflineAfterUpgrade() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let transport = FakeTransport()
        let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
        let prepared = try store.prepare(fixture.invitation, deviceLabel: "My phone")
        fixture.retainForCleanup(prepared)
        transport.handler = { _, _, _ in
            try response(["state": "approved", "person_id": fixture.invitation.personID,
                          "device_id": prepared.deviceID])
        }
        _ = try await store.checkApproval()
        let current = try XCTUnwrap(store.approvedRecord())
        var earlier = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(current)) as? [String: Any])
        for name in ["foregroundRelayConfirmed", "notificationExplanationSeen", "serverDisplayName", "accountDisplayName"] {
            earlier.removeValue(forKey: name)
        }
        let oldData = try JSONSerialization.data(withJSONObject: earlier)
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: fixture.namespace,
                     kSecAttrAccount as String: "current-installation"]
        guard SecItemUpdate(query as CFDictionary, [kSecValueData as String: oldData] as CFDictionary) == errSecSuccess else {
            throw NativeEnrollmentError.identityStorage
        }
        let restoring = NativeGuidedJoinCoordinator(store: store, deviceName: "My phone")
        restoring.connectApproved = { _ in false }
        await restoring.restore()
        XCTAssertFalse(restoring.isShowing, "The earlier joined account can still read its saved inbox offline")
        XCTAssertNotEqual(restoring.screen, .connected)
        XCTAssertEqual(try store.approvedRecord()?.deviceID, current.deviceID)
    }

    func testLostCancellationReplyResumesTheExactRequestAndReportsConfirmedCancellation() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let transport = FakeTransport()
        let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
        let original = try store.prepare(fixture.invitation, deviceLabel: "My phone")
        fixture.retainForCleanup(original)
        transport.handler = { _, _, _ in try fixture.pendingResponse() }
        let pending = try await store.submit()
        var sent: Data?
        transport.handler = { url, _, body in
            XCTAssertEqual(url.path, "/enroll/cancel")
            let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(body)) as? [String: Any])
            XCTAssertEqual(Set(fields.keys), ["status_secret", "approval_code", "expected_device_id", "expected_expires_at"])
            XCTAssertEqual(fields["expected_device_id"] as? String, original.deviceID)
            XCTAssertEqual(fields["approval_code"] as? String, pending.approvalCode)
            XCTAssertEqual(fields["expected_expires_at"] as? Int64, pending.approvalExpiresAt)
            if sent == nil { sent = body; throw URLError(.networkConnectionLost) }
            XCTAssertEqual(body, sent)
            return try response(["state": "cancelled"])
        }
        let flow = NativeGuidedJoinCoordinator(store: store, deviceName: "My phone")
        await flow.cancelRequest()
        XCTAssertNotEqual(flow.screen, .cancelled)
        XCTAssertTrue(try XCTUnwrap(store.loadAttempt()).cancellationRequested == true)
        let reopened = NativeGuidedJoinCoordinator(store: NativeGuidedJoinStore(namespace: fixture.namespace,
                                                                                transport: transport), deviceName: "My phone")
        await reopened.restore()
        XCTAssertEqual(reopened.screen, .cancelled)
        XCTAssertNil(try store.approvedRecord())
    }

    func testApprovalWinningCancellationRaceStaysApprovedAndNeedsRelayProof() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let transport = FakeTransport()
        let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
        let prepared = try store.prepare(fixture.invitation, deviceLabel: "My phone")
        fixture.retainForCleanup(prepared)
        transport.handler = { _, _, _ in try fixture.pendingResponse() }
        _ = try await store.submit()
        transport.handler = { url, _, _ in
            XCTAssertEqual(url.path, "/enroll/cancel")
            return try response(["state": "approved", "person_id": fixture.invitation.personID,
                                 "device_id": prepared.deviceID])
        }
        let flow = NativeGuidedJoinCoordinator(store: store, deviceName: "My phone")
        flow.connectApproved = { _ in false }
        await flow.cancelRequest()
        XCTAssertEqual(flow.screen, .approvedFinishing)
        XCTAssertEqual(try store.approvedRecord()?.deviceID, prepared.deviceID)
        XCTAssertNotEqual(flow.screen, .cancelled)
    }

    func testLostRemovalReplyReconnectsOldAccountAndKeepsRemovalRetryable() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let transport = FakeTransport()
        let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
        let prepared = try store.prepare(fixture.invitation, deviceLabel: "My phone")
        fixture.retainForCleanup(prepared)
        transport.handler = { _, _, _ in
            try response(["state": "approved", "person_id": fixture.invitation.personID,
                          "device_id": prepared.deviceID])
        }
        _ = try await store.checkApproval()
        let enrollmentStore = NativeEnrollmentStore(service: fixture.namespace)
        try enrollmentStore.markForegroundRelayConfirmed(for: prepared.deviceID)
        try enrollmentStore.markNotificationExplanationSeen(for: prepared.deviceID)
        let record = try XCTUnwrap(store.approvedRecord())
        var replacementPayload = fixture.payload
        replacementPayload["invite_token"] = String(repeating: "2", count: 64)
        replacementPayload["person_label"] = "Replacement workspace"
        let replacement = try NativeJoinInvitation.decodePayload(
            JSONSerialization.data(withJSONObject: replacementPayload))
        var calls = 0
        transport.removalHandler = { url, body, root, identity in
            XCTAssertEqual(url.path, "/device/remove")
            XCTAssertEqual(root, record.trustedRootDER)
            let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: String])
            XCTAssertEqual(fields, ["expected_device_id": prepared.deviceID])
            var certificate: SecCertificate?
            XCTAssertEqual(SecIdentityCopyCertificate(identity, &certificate), errSecSuccess)
            let cert = try XCTUnwrap(certificate)
            XCTAssertTrue(DeviceCertificateBinding.matches(SecCertificateCopyData(cert) as Data,
                                                           expectedDeviceID: prepared.deviceID))
            calls += 1
            if calls == 1 { throw URLError(.networkConnectionLost) }
            return try response(["state": "removed", "person_id": fixture.invitation.personID,
                                 "device_id": prepared.deviceID, "enrollment_revision": 2])
        }
        do { try await store.removeCurrentAccount(record, replacement: replacement); XCTFail("Lost reply") }
        catch is URLError {}
        XCTAssertEqual(try store.approvedRecord(), record)
        _ = try NativeEnrollmentStore(service: fixture.namespace).material(from: record)
        let reopenedStore = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
        let oldContext = ProfileContext(identity: ProfileIdentity(
            trustedRelayAuthority: ExactText(record.profileAuthority),
            personID: ExactText(try XCTUnwrap(record.personID)),
            deviceID: ExactText(record.deviceID)), transportMode: .relay)
        let oldDomain = try ClientRepository(context: oldContext,
                                                 persistence: MemoryPendingActionPersistence())
        let oldPresentation = try LivePresentationStore(store: oldDomain, context: oldContext)
        let launch = NativeAppLaunch(arguments: [],
            enrollmentStore: enrollmentStore,
            joinStore: reopenedStore, initialState: .live(oldPresentation),
            initialEnrollmentRecord: record)
        let flow = launch.guidedJoin
        flow.connectApproved = { _ in true }
        await flow.restore()
        XCTAssertEqual(flow.screen, .connected)
        XCTAssertEqual(flow.currentAccount?.deviceID, prepared.deviceID)
        XCTAssertFalse(flow.isShowing)
        let pending = try XCTUnwrap(launch.unconfirmedAccountDepartures.first)
        XCTAssertEqual(pending.record.deviceID, prepared.deviceID)
        XCTAssertEqual(pending.replacement, replacement)
        XCTAssertFalse(pending.removed)
        XCTAssertTrue(launch.canRetryUnconfirmedDisconnectRemoval(for: pending))
        let removalNotice = try XCTUnwrap(pending.unconfirmedRemovalNotice)
        XCTAssertTrue(removalNotice.contains("The invitation for \(replacement.claimedAccountLabel) is waiting"),
                      "The removal notice names the saved replacement invitation")

        await launch.retryDisconnectRemoval(for: pending)
        XCTAssertEqual(calls, 2)
        XCTAssertTrue(try XCTUnwrap(reopenedStore.departure()).removed)
        XCTAssertNil(try reopenedStore.approvedRecord())
        if case .enrollmentRequired = launch.state {} else {
            XCTFail("Confirming removal of the current account must leave the live account")
        }
        XCTAssertTrue(flow.isShowing, "The replacement invitation must be offered immediately")
        XCTAssertEqual(flow.screen, .confirmation)
        XCTAssertEqual(flow.invitation, replacement)
        let restoringAfterReceipt = NativeGuidedJoinCoordinator(store: reopenedStore, deviceName: "My phone")
        await restoringAfterReceipt.restore()
        XCTAssertEqual(restoringAfterReceipt.screen, .confirmation)
        let next = try reopenedStore.prepare(replacement, deviceLabel: "My phone")
        fixture.retainForCleanup(next)
        XCTAssertNotEqual(next.deviceID, prepared.deviceID, "A revoked identity cannot become the new installation")
    }

    func testWrongRemovalReceiptDoesNotClearTheJoinedAccount() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let transport = FakeTransport()
        let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
        let prepared = try store.prepare(fixture.invitation, deviceLabel: "My phone")
        fixture.retainForCleanup(prepared)
        transport.handler = { _, _, _ in
            try response(["state": "approved", "person_id": fixture.invitation.personID,
                          "device_id": prepared.deviceID])
        }
        _ = try await store.checkApproval()
        let record = try XCTUnwrap(store.approvedRecord())
        transport.removalHandler = { _, _, _, _ in
            try response(["state": "removed", "person_id": "another-person",
                          "device_id": prepared.deviceID, "enrollment_revision": 2])
        }
        do {
            try await store.removeCurrentAccount(record, replacement: fixture.invitationWith(person: "another-person"))
            XCTFail("A different person's receipt cannot remove this account")
        } catch NativeJoinError.wrongApproval {}
        XCTAssertEqual(try store.approvedRecord(), record)
        XCTAssertFalse(try XCTUnwrap(store.departure()).removed)
    }

    func testRestartAfterReplacementRequestSavedBeforeOldReceiptCleanupKeepsTheNewRequest() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let transport = FakeTransport()
        let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
        let original = try store.prepare(fixture.invitation, deviceLabel: "My phone")
        fixture.retainForCleanup(original)
        transport.handler = { _, _, _ in
            try response(["state": "approved", "person_id": fixture.invitation.personID,
                          "device_id": original.deviceID])
        }
        _ = try await store.checkApproval()
        let record = try XCTUnwrap(store.approvedRecord())
        let invitation = try fixture.invitationWith(token: String(repeating: "2", count: 64))
        transport.removalHandler = { _, _, _, _ in
            try response(["state": "removed", "person_id": fixture.invitation.personID,
                          "device_id": original.deviceID, "enrollment_revision": 2])
        }
        try await store.removeCurrentAccount(record, replacement: invitation)
        let receipt = try XCTUnwrap(store.departure())
        let next = try store.prepare(invitation, deviceLabel: "My phone")
        fixture.retainForCleanup(next)
        // Recreate the interruption between the successor's durable write and
        // deletion of the already-confirmed old removal receipt.
        let attributes: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                        kSecAttrService as String: fixture.namespace,
                                        kSecAttrAccount as String: "guided-departure",
                                        kSecValueData as String: try JSONEncoder().encode(receipt)]
        guard SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess else {
            throw NativeEnrollmentError.identityStorage
        }
        var retriedBody: [String: String]?
        transport.handler = { url, _, body in
            if url.path == "/enroll/status" || url.path == "/enroll/resume" {
                return try response(["error": "not_found"], status: 404)
            }
            retriedBody = try JSONSerialization.jsonObject(with: XCTUnwrap(body)) as? [String: String]
            return try fixture.pendingResponse()
        }
        let reopened = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
        let flow = NativeGuidedJoinCoordinator(store: reopened, deviceName: "My phone")
        await flow.restore()
        XCTAssertEqual(flow.screen, .pending)
        XCTAssertEqual(try reopened.loadAttempt()?.id, next.id)
        XCTAssertEqual(retriedBody?["status_secret"], next.statusSecret)
        XCTAssertNil(try reopened.departure())
        XCTAssertNil(try reopened.approvedRecord(), "Old removal proof does not approve the replacement")
    }

    func testInvitationJoinsWithFreshIdentityWhileStandaloneDisconnectIsUnconfirmed() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let transport = FakeTransport()
        let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
        let (original, record) = try await approvedInstallation(fixture, store: store, transport: transport)
        var removalCalls: [String: Int] = [:]
        var nextPersonID: String?
        transport.removalHandler = { url, body, root, identity in
            XCTAssertEqual(url.path, "/device/remove")
            XCTAssertEqual(root, record.trustedRootDER)
            let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: String])
            let deviceID = try XCTUnwrap(fields["expected_device_id"])
            let saved = try XCTUnwrap(store.unconfirmedDepartures().first { $0.record.deviceID == deviceID })
            XCTAssertFalse(saved.removed, "The intent is durable before the server call")
            var certificate: SecCertificate?
            XCTAssertEqual(SecIdentityCopyCertificate(identity, &certificate), errSecSuccess)
            XCTAssertTrue(DeviceCertificateBinding.matches(
                SecCertificateCopyData(try XCTUnwrap(certificate)) as Data,
                expectedDeviceID: deviceID))
            let count = (removalCalls[deviceID] ?? 0) + 1
            removalCalls[deviceID] = count
            if count == 1 || (deviceID == original.deviceID && count == 2) {
                throw URLError(.networkConnectionLost)
            }
            let personID = deviceID == original.deviceID ? fixture.invitation.personID : try XCTUnwrap(nextPersonID)
            return try response(["state": "removed", "person_id": personID,
                                 "device_id": deviceID, "enrollment_revision": 3])
        }

        try store.prepareAccountDeparture(record)
        XCTAssertTrue(removalCalls.isEmpty, "Preparing the durable intent does not contact the server")
        do {
            try await store.removeCurrentAccount(record)
            XCTFail("The first removal reply is lost")
        } catch is URLError {}
        XCTAssertEqual(try store.approvedRecord(), record)
        XCTAssertFalse(try XCTUnwrap(store.departure()).removed)

        let reopened = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
        let nextInvitation = try fixture.invitationWith(token: String(repeating: "2", count: 64),
                                                        person: "another-invited-person")
        nextPersonID = nextInvitation.personID
        transport.handler = { url, method, _ in
            if method == "GET" && url.path == "/enroll" {
                return try response(["error": "invalid_request"], status: 400)
            }
            if url.path == "/enroll" { return try fixture.pendingResponse() }
            let nextAttempt = try XCTUnwrap(reopened.loadAttempt())
            return try response(["state": "approved", "person_id": nextInvitation.personID,
                                 "device_id": nextAttempt.deviceID])
        }
        let disconnectedApp = NativeAppLaunch(arguments: [],
            enrollmentStore: NativeEnrollmentStore(service: fixture.namespace), joinStore: reopened,
            initialState: .disconnected(nil))
        let flow = disconnectedApp.guidedJoin
        flow.connectApproved = { _ in true }
        await disconnectedApp.receiveInvitation(fixture.url(nextInvitation))
        XCTAssertTrue(flow.isShowing, "The ordinary invitation flow opens while old removal is unconfirmed")
        XCTAssertEqual(flow.screen, .confirmation)
        XCTAssertEqual(removalCalls[original.deviceID], 1)
        XCTAssertEqual(try reopened.approvedRecord(), record)
        XCTAssertTrue(disconnectedApp.unconfirmedDisconnectWarning?.contains("may still list this phone as registered") == true)

        XCTAssertFalse(try XCTUnwrap(reopened.departure()).removed,
                       "Opening an invitation must not claim that the old server confirmed removal")
        await flow.join()
        let next = try XCTUnwrap(reopened.loadAttempt())
        XCTAssertFalse(try XCTUnwrap(reopened.departure()).removed)
        XCTAssertEqual(try reopened.approvedRecord(), record)

        fixture.retainForCleanup(next)
        XCTAssertNotEqual(next.deviceID, original.deviceID,
                          "A different invitation receives a fresh installation identity")
        XCTAssertEqual(next.invitation.personID, "another-invited-person")
        XCTAssertFalse(try XCTUnwrap(reopened.departure()).removed)
        XCTAssertEqual(try reopened.approvedRecord(), record,
                       "The old account stays saved until the new account is approved")

        await flow.retry()
        XCTAssertEqual(flow.screen, .connected)
        let nextRecord = try XCTUnwrap(reopened.approvedRecord())
        XCTAssertEqual(nextRecord.deviceID, next.deviceID)
        XCTAssertEqual(nextRecord.personID, "another-invited-person")
        XCTAssertFalse(try XCTUnwrap(reopened.departure()).removed,
                       "Approving the new invitation does not claim old removal was confirmed")
        XCTAssertEqual(try reopened.departure()?.record.deviceID, original.deviceID,
                       "The removal retry remains attached to the old account")

        let persistence = MemoryPendingActionPersistence()
        let oldContext = ProfileContext(identity: ProfileIdentity(
            trustedRelayAuthority: ExactText(record.profileAuthority),
            personID: ExactText(record.personID!), deviceID: ExactText(record.deviceID)),
            transportMode: .relay)
        let oldDomain = try ClientRepository(context: oldContext, persistence: persistence)
        let oldKey = RequestKey(accountScope: oldContext.identity.personID,
                                senderID: ExactText("previous-server"), messageID: ExactText("saved-message"))
        let oldPayload = try JSONValue.parse(Data(#"{"sender_id":"previous-server","message_id":"saved-message","title":"Old account message","answer_ui":{"schema":"attention-client.actions/1","actions":[{"id":"reply","label":"Reply","kind":"text"}]}}"#.utf8))
        let oldRequest = StoredRequest(key: oldKey, originalPayload: oldPayload)
        _ = try oldDomain.apply(RelayEvent(sequence: 1, body: .delivery(oldRequest, .message)),
                                context: oldContext)
        let oldSelector = try oldDomain.selector(for: oldKey, context: oldContext)
        try oldDomain.saveDraft(RequestDraft(interface: oldRequest.interface), selector: oldSelector,
                                context: oldContext)
        let oldAnswerID = UUID()
        _ = try oldDomain.submitNoComment(intentID: oldAnswerID, selector: oldSelector, context: oldContext)
        XCTAssertNotNil(try oldDomain.lookupIntent(oldAnswerID, context: oldContext))

        let oldPresentation = try LivePresentationStore(store: oldDomain, context: oldContext)
        try oldPresentation.refreshFromDurableStore()
        XCTAssertNotNil(oldPresentation.request(for: oldKey))
        XCTAssertNotNil(oldPresentation.draft(for: oldKey), "The old account draft stays with its message")

        let newContext = ProfileContext(identity: ProfileIdentity(
            trustedRelayAuthority: ExactText(nextRecord.profileAuthority),
            personID: ExactText(nextRecord.personID!), deviceID: ExactText(nextRecord.deviceID)),
            transportMode: .relay)
        let newDomain = try ClientRepository(context: newContext, persistence: persistence)
        let newPresentation = try LivePresentationStore(store: newDomain, context: newContext)
        XCTAssertTrue(newPresentation.presentation.requests.isEmpty,
                      "The new account cannot see messages stored under the prior device identity")
        XCTAssertNil(newPresentation.draft(for: oldKey))
        XCTAssertNil(try newDomain.lookupIntent(oldAnswerID, context: newContext),
                     "A pending answer cannot enter the new account's outbox")

        let connectedApp = NativeAppLaunch(arguments: [],
            enrollmentStore: NativeEnrollmentStore(service: fixture.namespace),
            joinStore: reopened, initialState: .live(newPresentation), initialEnrollmentRecord: nextRecord)
        XCTAssertNotNil(connectedApp.unconfirmedDisconnectWarning)
        XCTAssertTrue(connectedApp.canRetryUnconfirmedDisconnectRemoval,
                      "Retry remains available while the new account is connected")
        XCTAssertEqual(connectedApp.unconfirmedAccountDepartures.map { $0.record.deviceID }, [original.deviceID])
        let firstPending = try XCTUnwrap(connectedApp.unconfirmedAccountDepartures.first)
        await connectedApp.retryDisconnectRemoval(for: firstPending)
        XCTAssertEqual(removalCalls[original.deviceID], 2)
        XCTAssertFalse(try XCTUnwrap(reopened.departure()).removed)
        if case .live = connectedApp.state {} else {
            XCTFail("Retrying an earlier account removal must keep the new account connected")
        }

        await connectedApp.disconnectCurrentAccount()
        XCTAssertEqual(try reopened.departure()?.record.deviceID, next.deviceID,
                       "The new account gets its own removal record")
        XCTAssertFalse(try XCTUnwrap(reopened.departure()).removed)
        XCTAssertEqual(try reopened.approvedRecord()?.deviceID, next.deviceID,
                       "An unconfirmed removal keeps the new account's saved identity")
        XCTAssertEqual(Set(connectedApp.unconfirmedAccountDepartures.map { $0.record.deviceID }),
                       Set([original.deviceID, next.deviceID]),
                       "The earlier and current removals both remain available")
        let oldPending = try XCTUnwrap(connectedApp.unconfirmedAccountDepartures.first {
            $0.record.deviceID == original.deviceID
        })
        let newPending = try XCTUnwrap(connectedApp.unconfirmedAccountDepartures.first {
            $0.record.deviceID == next.deviceID
        })
        XCTAssertFalse(oldPending.removed)
        XCTAssertNil(oldPending.replacement, "Disconnecting the new account leaves the old removal independently retryable")
        XCTAssertFalse(newPending.removed)
        XCTAssertNil(newPending.replacement)
        XCTAssertTrue(connectedApp.canRetryUnconfirmedDisconnectRemoval(for: oldPending))
        XCTAssertTrue(connectedApp.canRetryUnconfirmedDisconnectRemoval(for: newPending))
        XCTAssertNotNil(connectedApp.unconfirmedDisconnectWarning(for: oldPending))
        XCTAssertNotNil(connectedApp.unconfirmedDisconnectWarning(for: newPending))

        await connectedApp.retryDisconnectRemoval(for: oldPending)
        XCTAssertTrue(try XCTUnwrap(reopened.archivedDepartures().first {
            $0.record.deviceID == original.deviceID
        }).removed)
        XCTAssertEqual(try reopened.departure()?.record.deviceID, next.deviceID,
                       "Confirming the earlier removal does not change the disconnected account")
        XCTAssertFalse(try XCTUnwrap(reopened.departure()).removed)

        await connectedApp.retryDisconnectRemoval(for: newPending)
        XCTAssertTrue(try XCTUnwrap(reopened.departure()).removed)
        XCTAssertNil(try reopened.approvedRecord(), "The new account's removal clears only its own enrollment")
        XCTAssertEqual(removalCalls[original.deviceID], 3)
        XCTAssertEqual(removalCalls[next.deviceID], 2)
    }

    func testAddingAnInvitationAfterRestartKeepsTheExistingCertificateAccount() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let transport = FakeTransport()
        let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
        let (_, first) = try await approvedInstallation(fixture, store: store, transport: transport)
        let invitation = try fixture.invitationWith(token: String(repeating: "2", count: 64), person: "second-person")
        let attempt = try store.prepare(invitation, deviceLabel: "Phone", addingAccount: true)
        fixture.retainForCleanup(attempt)
        XCTAssertNotEqual(attempt.identityLabel, first.identityLabel)
        XCTAssertEqual(try store.approvedRecord(), first)

        let reopened = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
        XCTAssertEqual(try reopened.loadAttempt()?.addingAccount, true)
        transport.handler = { _, _, _ in
            try response(["state": "approved", "person_id": invitation.personID, "device_id": attempt.deviceID])
        }
        _ = try await reopened.checkApproval()
        let second = try XCTUnwrap(reopened.approvedRecord())
        XCTAssertEqual(second.personID, "second-person")
        let enrollment = NativeEnrollmentStore(service: fixture.namespace)
        XCTAssertEqual(try enrollment.accounts(), [first, second])
        _ = try enrollment.material(from: first)
        XCTAssertNil(try reopened.departure())

        try enrollment.storeV2APNsToken(Data([1, 2]))
        reopened.prepareV2Removal = { _ in }
        _ = try reopened.prepareAccountDeparture(second)
        try enrollment.selectAccount(try XCTUnwrap(first.accountIdentity))
        transport.removalHandler = { _, _, _, _ in
            try response(["state": "removed", "person_id": invitation.personID,
                          "device_id": second.deviceID, "enrollment_revision": 1])
        }
        try await reopened.removeCurrentAccount(second)
        XCTAssertEqual(try enrollment.accounts(), [first])
        XCTAssertEqual(try enrollment.load(), first)
        XCTAssertEqual(try enrollment.v2APNsAddress(), "0102")
    }

    func testSecondInvitationCanProceedWhileReplacementRemovalIsUnconfirmed() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let transport = FakeTransport()
        let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
        let (original, originalRecord) = try await approvedInstallation(fixture, store: store, transport: transport)
        try store.prepareAccountDeparture(originalRecord)
        transport.removalHandler = { _, body, _, _ in
            let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: String])
            XCTAssertEqual(fields["expected_device_id"], original.deviceID)
            throw URLError(.networkConnectionLost)
        }
        do {
            try await store.removeCurrentAccount(originalRecord)
            XCTFail("The original removal must remain unconfirmed")
        } catch is URLError {}

        let firstInvitation = try fixture.invitationWith(token: String(repeating: "2", count: 64),
                                                        person: "replacement-account")
        let replacementInvitation = try fixture.invitationWith(token: String(repeating: "3", count: 64),
                                                               person: "next-replacement-account")
        let secondInvitation = try fixture.invitationWith(token: String(repeating: "4", count: 64),
                                                          person: "second-invitation-account")
        let reopened = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
        transport.handler = { url, method, _ in
            if method == "GET" && url.path == "/enroll" {
                return try response(["error": "invalid_request"], status: 400)
            }
            if method == "POST" && url.path == "/enroll" {
                return try fixture.pendingResponse()
            }
            let attempt = try XCTUnwrap(reopened.loadAttempt())
            return try response(["state": "approved", "person_id": attempt.invitation.personID,
                                 "device_id": attempt.deviceID])
        }
        var removalCalls: [String: Int] = [:]
        transport.removalHandler = { _, body, _, _ in
            let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: String])
            let deviceID = try XCTUnwrap(fields["expected_device_id"])
            removalCalls[deviceID, default: 0] += 1
            throw URLError(.networkConnectionLost)
        }
        let launch = NativeAppLaunch(arguments: [],
            enrollmentStore: NativeEnrollmentStore(service: fixture.namespace),
            joinStore: reopened, initialState: .disconnected(nil))
        let flow = launch.guidedJoin
        flow.connectApproved = { _ in true }
        await flow.receive(fixture.url(firstInvitation))
        XCTAssertEqual(flow.screen, .confirmation)
        await flow.join()
        XCTAssertEqual(flow.screen, .pending)
        await flow.retry()
        XCTAssertEqual(flow.screen, .connected)
        let firstRecord = try XCTUnwrap(reopened.approvedRecord())
        XCTAssertNotEqual(firstRecord.deviceID, original.deviceID)

        await flow.receive(fixture.url(replacementInvitation))
        XCTAssertEqual(flow.screen, .existingAccount)
        flow.considerReplacement()
        await flow.confirmReplacement()
        XCTAssertEqual(flow.screen, .replacementConfirmation)
        XCTAssertEqual(removalCalls[firstRecord.deviceID], 1)
        XCTAssertEqual(try reopened.departure()?.record.deviceID, firstRecord.deviceID)
        XCTAssertEqual(try reopened.departure()?.replacement, replacementInvitation)
        XCTAssertEqual(Set(launch.unconfirmedAccountDepartures.map { $0.record.deviceID }),
                       Set([original.deviceID, firstRecord.deviceID]))

        await flow.receive(fixture.url(secondInvitation))
        XCTAssertEqual(flow.screen, .confirmation,
                       "A second invitation remains available while the prior removal is pending")
        XCTAssertEqual(flow.invitation, secondInvitation)
        XCTAssertEqual(Set(launch.unconfirmedAccountDepartures.map { $0.record.deviceID }),
                       Set([original.deviceID, firstRecord.deviceID]))
        for departure in launch.unconfirmedAccountDepartures {
            XCTAssertTrue(launch.canRetryUnconfirmedDisconnectRemoval(for: departure))
            XCTAssertTrue(launch.unconfirmedDisconnectWarning(for: departure)?.contains(
                "You can continue with another invitation and retry this removal later.") == true)
        }
        await flow.join()
        let secondAttempt = try XCTUnwrap(reopened.loadAttempt())
        XCTAssertEqual(secondAttempt.invitation, secondInvitation)
        XCTAssertEqual(secondAttempt.phase, .pending)
        XCTAssertFalse(try XCTUnwrap(reopened.departure()).removed)
        XCTAssertEqual(try reopened.departure()?.record.deviceID, firstRecord.deviceID)
        XCTAssertEqual(try reopened.departure()?.replacement, secondInvitation,
                       "The outstanding removal follows the invitation now being completed")
        XCTAssertEqual(launch.unconfirmedAccountDepartures.count, 2)
    }

    func testFullInvitationPasteChecksDestinationBeforeAJoinAndReadsDisplayOnlyLabels() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        var payload = fixture.payload
        payload["person_label"] = "Mike"
        payload["inviter_label"] = "Server owner"
        let invitation = try NativeJoinInvitation.decodePayload(JSONSerialization.data(withJSONObject: payload))
        let transport = FakeTransport()
        transport.handler = { _, method, body in
            XCTAssertEqual(method, "GET")
            XCTAssertNil(body)
            return try response(["error": "invalid_request"], status: 400)
        }
        let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
        let flow = NativeGuidedJoinCoordinator(store: store, deviceName: "My phone")
        await flow.pasteInvitation(" \n" + fixture.url(invitation).absoluteString + "\n")
        XCTAssertEqual(flow.screen, .confirmation)
        XCTAssertEqual(flow.invitation?.claimedAccountLabel, "Mike")
        XCTAssertEqual(flow.invitation?.approvingOwnerLabel, "Server owner")
        XCTAssertEqual(flow.invitation?.personID, fixture.invitation.personID)
        XCTAssertNil(try store.loadAttempt())
    }

    func testApprovedAccountSavesOnlyTheInvitationPersonLabelAsItsName() async throws {
        for label in ["Mike", nil] as [String?] {
            let fixture = try Fixture()
            defer { fixture.cleanup() }
            var payload = fixture.payload
            payload["person_label"] = label
            let invitation = try NativeJoinInvitation.decodePayload(JSONSerialization.data(withJSONObject: payload))
            let transport = FakeTransport()
            let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
            let prepared = try store.prepare(invitation, deviceLabel: "My phone")
            fixture.retainForCleanup(prepared)
            transport.handler = { _, _, _ in
                try response(["state": "approved", "person_id": invitation.personID,
                              "device_id": prepared.deviceID])
            }
            _ = try await store.checkApproval()
            let record = try XCTUnwrap(store.approvedRecord())
            XCTAssertEqual(record.personID, invitation.personID)
            XCTAssertEqual(record.deviceURL, invitation.deviceURL)
            XCTAssertEqual(record.enrollmentPort, invitation.enrollmentURL.port)
            XCTAssertEqual(record.accountDisplayName, label)
            XCTAssertEqual(record.savedAccountName, label)
        }
    }

    func testEarlierSavedInvitationPlaceholderIsNotShownAsTheAccountName() {
        var record = NativeEnrollmentRecord(host: "example.test", enrollmentPort: 443, relayPort: 443,
                                            trustedRootDER: Data(), identityLabel: "identity",
                                            deviceID: "device", approvalCode: "", statusSecret: "",
                                            expiresAt: 1, statusExpiresAt: 1, personID: "person")
        record.accountDisplayName = NativeJoinInvitation.unnamedAccountPlaceholder
        XCTAssertNil(record.savedAccountName)
        XCTAssertEqual(record.accountDisplayName, NativeJoinInvitation.unnamedAccountPlaceholder,
                       "Reading the name leaves the saved record unchanged")
        record.accountDisplayName = "Mike"
        XCTAssertEqual(record.savedAccountName, "Mike")
    }

    func testKeepingTheCurrentAccountWorksWhenInvitationOpensBeforeStartupRestore() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let transport = FakeTransport()
        let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
        let prepared = try store.prepare(fixture.invitation, deviceLabel: "My phone")
        fixture.retainForCleanup(prepared)
        transport.handler = { _, method, _ in
            if method == "GET" { return try response(["error": "invalid_request"], status: 400) }
            return try response(["state": "approved", "person_id": fixture.invitation.personID,
                                 "device_id": prepared.deviceID])
        }
        _ = try await store.checkApproval()
        let records = NativeEnrollmentStore(service: fixture.namespace)
        try records.markForegroundRelayConfirmed(for: prepared.deviceID)
        try records.markNotificationExplanationSeen(for: prepared.deviceID)
        let flow = NativeGuidedJoinCoordinator(store: store, deviceName: "My phone")
        var openedAccount: String?
        flow.connectApproved = { record in openedAccount = record.personID; return false }
        await flow.receive(fixture.url(try fixture.invitationWith(person: "another-person")))
        XCTAssertEqual(flow.screen, .existingAccount)
        await flow.keepCurrentAccount()
        XCTAssertEqual(openedAccount, fixture.invitation.personID)
        XCTAssertFalse(flow.isShowing, "Keeping the original account reopens its real durable inbox even offline")
        XCTAssertEqual(try store.approvedRecord()?.personID, fixture.invitation.personID)
    }

    func testKeepingTheCurrentAccountPreservesItsActiveConnection() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let transport = FakeTransport()
        let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
        let (attempt, _) = try await approvedInstallation(fixture, store: store, transport: transport)
        let records = NativeEnrollmentStore(service: fixture.namespace)
        try records.markForegroundRelayConfirmed(for: attempt.deviceID)
        try records.markNotificationExplanationSeen(for: attempt.deviceID)
        let savedAccount = try XCTUnwrap(store.approvedRecord())
        let flow = NativeGuidedJoinCoordinator(store: store, deviceName: "My phone")
        flow.canKeepCurrentConnection = { $0 == savedAccount }
        flow.connectApproved = { _ in
            XCTFail("Keeping an active account should not reopen its connection")
            return false
        }

        await flow.receive(fixture.url(try fixture.invitationWith(person: "another-person")))
        XCTAssertEqual(flow.screen, .existingAccount)
        await flow.keepCurrentAccount()

        XCTAssertEqual(flow.screen, .connected)
        XCTAssertFalse(flow.isShowing)
        XCTAssertNil(flow.invitation)
        XCTAssertEqual(try store.approvedRecord(), savedAccount)
    }

    func testDelayedStartupRestoreCannotReplaceTheInvitationThePersonJustOpened() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let transport = FakeTransport()
        let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
        let prepared = try store.prepare(fixture.invitation, deviceLabel: "My phone")
        fixture.retainForCleanup(prepared)
        transport.handler = { _, method, _ in
            if method == "GET" { return try response(["error": "invalid_request"], status: 400) }
            return try response(["state": "approved", "person_id": fixture.invitation.personID,
                                 "device_id": prepared.deviceID])
        }
        _ = try await store.checkApproval()
        let flow = NativeGuidedJoinCoordinator(store: store, deviceName: "My phone")
        var openedSavedAccount = false
        flow.connectApproved = { _ in openedSavedAccount = true; return true }
        let next = try fixture.invitationWith(person: "another-person")
        await flow.receive(fixture.url(next))
        await flow.restore()
        XCTAssertEqual(flow.screen, .existingAccount, "The deliberate account choice stays visible")
        XCTAssertEqual(flow.invitation?.personID, next.personID)
        XCTAssertTrue(flow.isShowing)
        XCTAssertFalse(openedSavedAccount, "Startup restore must not override the explicit invitation choice")
    }

    // The Server no longer expires waiting requests or invitations: its
    // expiry fields are null. An older Server still sends numbers.
    private func nullExpiryInvitation(_ fixture: Fixture, key: String? = "expires_at") throws -> NativeJoinInvitation {
        var payload = fixture.payload
        if let key { payload[key] = NSNull() } else { payload.removeValue(forKey: "expires_at") }
        return try NativeJoinInvitation.decodePayload(JSONSerialization.data(withJSONObject: payload))
    }

    func testInvitationWithNullOrAbsentExpiryIsValidAndNumericExpiryStillLoads() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        XCTAssertNotNil(fixture.invitation.expiresAt, "A numeric expiry from an older Server is kept")
        for nullInvitation in [try nullExpiryInvitation(fixture), try nullExpiryInvitation(fixture, key: nil)] {
            XCTAssertNil(nullInvitation.expiresAt)
            XCTAssertNoThrow(try nullInvitation.validate())
            let roundTrip = try JSONDecoder().decode(NativeJoinInvitation.self,
                                                     from: JSONEncoder().encode(nullInvitation))
            XCTAssertEqual(roundTrip, nullInvitation)
        }
        var invalid = fixture.payload
        invalid["expires_at"] = 0
        XCTAssertThrowsError(try NativeJoinInvitation.decodePayload(JSONSerialization.data(withJSONObject: invalid)),
                             "A numeric expiry still has to be positive")
    }

    func testJoinWithNullExpiryReachesPendingAndNeverShowsExpired() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let invitation = try nullExpiryInvitation(fixture)
        let transport = FakeTransport()
        var cancelBodies: [[String: Any]] = []
        transport.handler = { url, method, body in
            if method == "GET" { return try response(["error": "invalid_request"], status: 400) }
            switch url.path {
            case "/enroll":
                return try response(["state": "pending", "approval_code": "ABCDEF2345",
                                     "expires_at": NSNull(), "status_expires_at": NSNull()])
            case "/enroll/status":
                return try response(["state": "pending", "person_id": invitation.personID,
                                     "device_id": try XCTUnwrap(try NativeGuidedJoinStore(
                                        namespace: fixture.namespace, transport: transport).loadAttempt()).deviceID,
                                     "approval_code": "ABCDEF2345", "expires_at": NSNull(),
                                     "status_expires_at": NSNull(), "request_generation": 1])
            case "/enroll/cancel":
                cancelBodies.append(try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(body)) as? [String: Any]))
                return try response(["state": "cancelled"])
            default:
                XCTFail("Unexpected guided-join request: \(url.path)")
                throw NativeJoinError.invalidResponse
            }
        }
        let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
        let flow = NativeGuidedJoinCoordinator(store: store, deviceName: "My phone")
        await flow.pasteInvitation(fixture.url(invitation).absoluteString)
        XCTAssertEqual(flow.screen, .confirmation)
        await flow.join()
        fixture.retainForCleanup(try XCTUnwrap(store.loadAttempt()))
        XCTAssertEqual(flow.screen, .pending, "A request with no deadline is waiting, not expired")
        var attempt = try XCTUnwrap(store.loadAttempt())
        XCTAssertEqual(attempt.phase, .pending)
        XCTAssertEqual(attempt.approvalCode, "ABCDEF2345")
        XCTAssertNil(attempt.approvalExpiresAt)
        XCTAssertNil(attempt.statusExpiresAt)

        // Status with a generation, as sent by the Server after a restart.
        attempt = try await store.checkApproval()
        XCTAssertEqual(attempt.phase, .pending)
        XCTAssertEqual(attempt.approvalCode, "ABCDEF2345")
        XCTAssertNil(attempt.approvalExpiresAt)
        XCTAssertEqual(try NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport).loadAttempt(), attempt,
                       "The saved request reloads with no deadline")

        // Cancelling binds the exact request the Server gave us: its deadline is null.
        attempt = try await store.cancel()
        XCTAssertEqual(attempt.phase, .cancelled)
        let body = try XCTUnwrap(cancelBodies.first)
        XCTAssertEqual(Set(body.keys), ["status_secret", "approval_code", "expected_device_id", "expected_expires_at"])
        XCTAssertTrue(body["expected_expires_at"] is NSNull)
        XCTAssertEqual(body["approval_code"] as? String, "ABCDEF2345")
    }

    func testResumeAndStaleCancellationWithNullExpiryFollowTheServersCurrentRequest() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let transport = FakeTransport()
        let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
        let original = try store.prepare(fixture.invitation, deviceLabel: "My phone")
        fixture.retainForCleanup(original)
        // A lost first reply left no code: resume reads the saved request back.
        var lost = original
        lost.phase = .expired
        try fixture.saveLegacyAttempt(lost)
        transport.handler = { url, _, _ in
            XCTAssertEqual(url.path, "/enroll/resume")
            return try response(["state": "pending", "person_id": fixture.invitation.personID,
                                 "device_id": original.deviceID, "approval_code": "FGHIJK2345",
                                 "expires_at": NSNull(), "status_expires_at": NSNull(), "request_generation": 1])
        }
        let resumed = try await store.checkApproval()
        XCTAssertEqual(resumed.phase, .pending)
        XCTAssertEqual(resumed.approvalCode, "FGHIJK2345")
        XCTAssertNil(resumed.approvalExpiresAt)

        // Cancellation with no saved code sends the stale placeholder, learns the
        // Server's current null-deadline request, and cancels it exactly.
        try fixture.saveLegacyAttempt(lost)
        var deadlines: [Any?] = []
        transport.handler = { url, _, body in
            XCTAssertEqual(url.path, "/enroll/cancel")
            let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(body)) as? [String: Any])
            deadlines.append(fields["expected_expires_at"])
            if fields["approval_code"] as? String != "FGHIJK2345" {
                return try response(["error": "stale_request", "current": [
                    "state": "pending", "person_id": fixture.invitation.personID, "device_id": original.deviceID,
                    "approval_code": "FGHIJK2345", "expires_at": NSNull(), "status_expires_at": NSNull(),
                    "request_generation": 1]], status: 409)
            }
            return try response(["state": "cancelled"])
        }
        let cancelled = try await store.cancel()
        XCTAssertEqual(cancelled.phase, .cancelled)
        XCTAssertEqual(deadlines.count, 2)
        XCTAssertEqual(deadlines[0] as? Int64, 1, "No saved code: the deliberately stale placeholder is unchanged")
        XCTAssertTrue(deadlines[1] is NSNull, "The Server's null deadline is echoed as null")
    }

    func testApprovalWithNullExpiryKeepsAnAccountRecordWithNoDeadline() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let invitation = try nullExpiryInvitation(fixture)
        let transport = FakeTransport()
        let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
        let attempt = try store.prepare(invitation, deviceLabel: "My phone")
        fixture.retainForCleanup(attempt)
        transport.handler = { _, _, _ in
            try response(["state": "approved", "person_id": invitation.personID, "device_id": attempt.deviceID,
                          "approval_code": "ABCDEF2345", "expires_at": NSNull(), "status_expires_at": NSNull(),
                          "request_generation": 1])
        }
        let approved = try await store.checkApproval()
        XCTAssertEqual(approved.phase, .approved)
        let record = try XCTUnwrap(store.approvedRecord())
        XCTAssertNil(record.expiresAt)
        XCTAssertNil(record.statusExpiresAt)
        XCTAssertEqual(record.personID, invitation.personID)
        XCTAssertEqual(try store.approvedRecord(), record, "The record with no deadlines reloads")
    }

    func testSavedRecordsFromEarlierBuildsAndNullDeadlinesDecode() throws {
        func recordJSON(_ deadlines: [String: Any]) throws -> Data {
            var fields: [String: Any] = ["host": "relay.example.test", "enrollmentPort": 443, "relayPort": 443,
                                         "trustedRootDER": Data().base64EncodedString(),
                                         "identityLabel": "identity", "deviceID": "device", "approvalCode": "ABCDEF2345",
                                         "statusSecret": String(repeating: "a", count: 64), "personID": "person"]
            fields.merge(deadlines) { $1 }
            return try JSONSerialization.data(withJSONObject: fields)
        }
        let earlier = try JSONDecoder().decode(NativeEnrollmentRecord.self,
                                               from: recordJSON(["expiresAt": 1_700_000_000_000,
                                                                 "statusExpiresAt": 1_700_086_400_000]))
        XCTAssertEqual(earlier.expiresAt, 1_700_000_000_000)
        XCTAssertEqual(earlier.statusExpiresAt, 1_700_086_400_000)
        let none = try JSONDecoder().decode(NativeEnrollmentRecord.self,
                                            from: recordJSON(["expiresAt": NSNull(), "statusExpiresAt": NSNull()]))
        XCTAssertNil(none.expiresAt)
        XCTAssertNil(none.statusExpiresAt)
        XCTAssertNoThrow(try JSONDecoder().decode(NativeEnrollmentRecord.self, from: recordJSON([:])))
        let reencoded = try JSONDecoder().decode(NativeEnrollmentRecord.self, from: JSONEncoder().encode(none))
        XCTAssertEqual(reencoded, none)
    }

    func testEnrollmentIntentRequiresSuccessfulCapabilityDiscoveryAndSurvivesRetry() async throws {
        for (status, capabilities, typed) in [
            (200, ["enrollment_kind"], true),
            (200, ["other"], false),
            (404, ["enrollment_kind"], false),
            (0, [], false)
        ] {
            let fixture = try Fixture()
            defer { fixture.cleanup() }
            let transport = FakeTransport()
            let store = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
            let attempt = try store.prepare(fixture.invitation, deviceLabel: "Phone", addingAccount: typed)
            fixture.retainForCleanup(attempt)
            var discoveries = 0
            transport.discoveryHandler = { url, root in
                discoveries += 1
                XCTAssertEqual(url, fixture.invitation.enrollmentURL)
                XCTAssertEqual(root, fixture.invitation.trustedRootDER)
                if status == 0 { throw URLError(.notConnectedToInternet) }
                return try response(["capabilities": capabilities], status: status)
            }
            var original: Data?
            transport.handler = { url, method, body in
                XCTAssertEqual(url, fixture.invitation.enrollmentURL)
                XCTAssertEqual(method, "POST")
                let body = try XCTUnwrap(body)
                let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: String])
                XCTAssertEqual(fields["enrollment_kind"], typed ? "device" : nil)
                let legacyKeys: Set<String> = ["invite_token", "public_certificate", "label", "status_secret"]
                XCTAssertEqual(Set(fields.keys), typed ? legacyKeys.union(["enrollment_kind"]) : legacyKeys)
                if let original {
                    XCTAssertEqual(body, original)
                    return try fixture.pendingResponse()
                }
                original = body
                throw URLError(.networkConnectionLost)
            }
            do {
                _ = try await store.submit()
                XCTFail("Expected the synthetic lost response.")
            } catch let error as URLError {
                XCTAssertEqual(error.code, .networkConnectionLost)
            }
            let reopened = NativeGuidedJoinStore(namespace: fixture.namespace, transport: transport)
            let retried = try await reopened.submit()
            XCTAssertEqual(retried.phase, .pending)
            XCTAssertEqual(discoveries, 1)
        }
    }

    private final class FakeTransport: NativeJoinTransport {
        var handler: ((URL, String, Data?) async throws -> NativeJoinResponse)?
        var discoveryHandler: ((URL, Data) async throws -> NativeJoinResponse)?
        var removalHandler: (@MainActor (URL, Data, Data, SecIdentity) async throws -> NativeJoinResponse)?
        func enrollmentDiscovery(_ url: URL, rootDER: Data) async throws -> NativeJoinResponse {
            guard let discoveryHandler else { return NativeJoinResponse(statusCode: 404, data: Data()) }
            return try await discoveryHandler(url, rootDER)
        }
        func request(_ url: URL, method: String, body: Data?, rootDER: Data) async throws -> NativeJoinResponse {
            guard let handler else { throw NativeJoinError.unavailable }
            return try await handler(url, method, body)
        }
        func remove(_ url: URL, body: Data, rootDER: Data, identity: SecIdentity) async throws -> NativeJoinResponse {
            guard let removalHandler else { throw NativeJoinError.unavailable }
            return try await removalHandler(url, body, rootDER, identity)
        }
    }

    private func approvedInstallation(_ fixture: Fixture,
                                      store: NativeGuidedJoinStore,
                                      transport: FakeTransport) async throws -> (NativeJoinAttempt, NativeEnrollmentRecord) {
        let attempt = try store.prepare(fixture.invitation, deviceLabel: "My phone")
        fixture.retainForCleanup(attempt)
        transport.handler = { _, _, _ in
            try response(["state": "approved", "person_id": fixture.invitation.personID,
                          "device_id": attempt.deviceID])
        }
        _ = try await store.checkApproval()
        return (attempt, try XCTUnwrap(store.approvedRecord()))
    }

    private final class Fixture {
        let namespace = "Harklight.guided-join-test." + UUID().uuidString
        let payload: [String: Any]
        let invitation: NativeJoinInvitation
        private var labels: Set<String> = []
        private let approvalDeadline = Int64(Date().timeIntervalSince1970 * 1000) + 600_000

        init() throws {
            let root = try NativeInstallationIdentityStore(namespace: namespace + ".fixture-root").loadOrCreate()
            labels.insert(root.label)
            let pem = "-----BEGIN CERTIFICATE-----\n" + root.certificateDER.base64EncodedString() +
                "\n-----END CERTIFICATE-----\n"
            payload = ["v": 2, "person_id": "invited-person", "server_name": "relay.example.test",
                       "enrollment_url": "https://relay.example.test:18444/enroll",
                       "device_url": "https://relay.example.test:18443", "ca_pem": pem,
                       "ca_sha256": SHA256.hash(data: root.certificateDER).map { String(format: "%02x", $0) }.joined(),
                       "invite_token": String(repeating: "1", count: 64),
                       "expires_at": Int64(Date().timeIntervalSince1970 * 1000) + 1_800_000]
            invitation = try NativeJoinInvitation.decodePayload(JSONSerialization.data(withJSONObject: payload))
        }

        func invitationWith(token: String? = nil, person: String? = nil) throws -> NativeJoinInvitation {
            var next = payload
            if let token { next["invite_token"] = token }
            if let person { next["person_id"] = person }
            return try NativeJoinInvitation.decodePayload(JSONSerialization.data(withJSONObject: next))
        }

        func pendingResponse() throws -> NativeJoinResponse {
            let deadline = approvalDeadline
            return try response(["state": "pending", "approval_code": "ABCDEF2345", "expires_at": deadline,
                                 "status_expires_at": deadline + 86_400_000])
        }

        func url(_ value: NativeJoinInvitation? = nil) -> URL {
            let data = try! JSONEncoder().encode(value ?? invitation)
            let encoded = data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
            return URL(string: "harklight://join#" + encoded)!
        }

        func retainForCleanup(_ attempt: NativeJoinAttempt) { labels.insert(attempt.identityLabel) }

        // Model the durable format written by the previously shipped app,
        // including an expired request retained across an app upgrade.
        func saveLegacyAttempt(_ attempt: NativeJoinAttempt) throws {
            try saveAttemptData(JSONEncoder().encode(attempt))
        }

        func saveAttemptData(_ data: Data) throws {
            let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                       kSecAttrService as String: namespace,
                                       kSecAttrAccount as String: "guided-request"]
            let status = SecItemUpdate(query as CFDictionary,
                                      [kSecValueData as String: data] as CFDictionary)
            guard status == errSecSuccess else { throw NativeEnrollmentError.identityStorage }
        }

        func cleanup() {
            SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                           kSecAttrService as String: namespace] as CFDictionary)
            for label in labels {
                SecItemDelete([kSecClass as String: kSecClassCertificate, kSecAttrLabel as String: label] as CFDictionary)
                let tag = String(label.dropLast(".certificate".count))
                SecItemDelete([kSecClass as String: kSecClassKey,
                               kSecAttrApplicationTag as String: Data(tag.utf8)] as CFDictionary)
            }
        }
    }
}

private func response(_ fields: [String: Any], status: Int = 200) throws -> NativeJoinResponse {
    NativeJoinResponse(statusCode: status, data: try JSONSerialization.data(withJSONObject: fields))
}

private actor SignOutFocusTransport: ClientAPITransport {
    private(set) var screens: [String] = []

    func send(_ request: APIRequest) async throws -> APIResponse {
        guard request.path == "/v2/devices/me/focus", let data = request.body,
              let screen = try JSONValue.parse(data).uniqueValue(named: "screen")?.stringValue?.rawValue else {
            XCTFail("Only the final focus write should reach the v2 transport.")
            throw URLError(.unsupportedURL)
        }
        screens.append(screen)
        return APIResponse(status: 200, requestID: "focus", body: Data(#"{"rev":1}"#.utf8))
    }

    nonisolated func changeFeed(after: Rev) -> AsyncThrowingStream<FeedEvent, any Error> {
        AsyncThrowingStream { $0.finish() }
    }

    func changeBatch(after: Rev) async throws -> FeedBatch {
        FeedBatch(changes: [], rev: after, more: false)
    }
}
