import AttentionDomain
import Foundation
import HarklightNativeRelay
import Security
import UserNotifications
import XCTest
@testable import Harklight

final class V2PushPermissionTests: XCTestCase {
    @MainActor
    func testV2RegistrationStoresTheCurrentTokenAndClearsItIfEmpty() throws {
        let enrollment = NativeEnrollmentStore(service: "push-token-test-" + UUID().uuidString)
        defer { try? enrollment.clearV2APNsToken() }

        try enrollment.storeV2APNsToken(Data(repeating: 0x2a, count: 32))
        XCTAssertEqual(try enrollment.v2APNsAddress(), String(repeating: "2a", count: 32))

        XCTAssertThrowsError(try enrollment.storeV2APNsToken(Data()))
        XCTAssertNil(try enrollment.v2APNsAddress())
    }

    private func saveEnrollment() throws
        -> (NativeEnrollmentStore, NativeEnrollmentRecord, () -> Void) {
        let service = "v2-push-permission-test-" + UUID().uuidString
        let enrollment = NativeEnrollmentStore(service: service)
        let record = NativeEnrollmentRecord(host: "relay.example", enrollmentPort: 18444, relayPort: 18443,
            trustedRootDER: Data([1]), identityLabel: "test", deviceID: "device",
            approvalCode: "TEST", statusSecret: "test", expiresAt: nil, statusExpiresAt: nil, personID: "person")
        let keychainKey: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                         kSecAttrService as String: service,
                                         kSecAttrAccount as String: "current-installation"]
        let cleanup: () -> Void = {
            try? enrollment.clearV2APNsToken()
            _ = SecItemDelete(keychainKey as CFDictionary)
        }
        var entry = keychainKey
        entry[kSecValueData as String] = try JSONEncoder().encode(record)
        XCTAssertEqual(SecItemAdd(entry as CFDictionary, nil), errSecSuccess)
        return (enrollment, record, cleanup)
    }

    @MainActor
    func testCompanyAccessBindingSurvivesNormalInactivePushReconciliationAndColdReopen() async throws {
        let (enrollment, held, cleanup) = try saveEnrollment()
        defer { cleanup() }
        var selected = held
        selected.personID = "selected-person"
        try enrollment.retainAccount(selected)
        let identity = try XCTUnwrap(held.accountIdentity)
        let context = ProfileContext(identity: identity, transportMode: .relay)
        let repository = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let transport = V2PermissionTransport()
        await transport.setMeResponse(#"{"server":{"id":"server-a"},"principal":{"person_id":"person","device_id":"device"},"account":{"state":"paused","company_locked":true},"features":{},"limits":{}}"#)
        let accessChanges = CompanyTestAccessChanges()
        let access = ClientAPIAccess(transport: transport, onChanged: { accessChanges.record($0) })
        let connection = try ClientAPIv2Connection(transport: access, repository: repository,
            context: context, directory: directory, errors: NoopErrorLog())
        let blockedModelURL = directory.appendingPathComponent("server-model-v2.json")
        if FileManager.default.fileExists(atPath: blockedModelURL.path) {
            try FileManager.default.removeItem(at: blockedModelURL)
        }
        try FileManager.default.createDirectory(at: blockedModelURL, withIntermediateDirectories: false)
        await transport.setInboxPaused(true)
        do { _ = try await connection.access.send(.get("/v2/inbox")); XCTFail("Expected ordinary pause") }
        catch let error as APIError { XCTAssertEqual(error.token, .accountPaused) }
        XCTAssertEqual(connection.access.state, .paused, "Runtime pause survives a failed durable save.")
        XCTAssertEqual(accessChanges.values.last, .paused, "Existing access-change notification is preserved.")
        let readsAtPause = await transport.inboxReads
        do { _ = try await connection.access.send(.get("/v2/inbox")); XCTFail("Runtime pause must gate another request") }
        catch let error as APIError { XCTAssertEqual(error.token, .accountPaused) }
        let readsAfterPause = await transport.inboxReads
        XCTAssertEqual(readsAfterPause, readsAtPause, "No additional network request while runtime-paused.")
        XCTAssertNil(connection.model.snapshot.companyMessagesHidden, "An ordinary legacy pause preserves unknown.")
        XCTAssertNil(connection.model.snapshot.companyAccessPrincipal)
        try FileManager.default.removeItem(at: blockedModelURL)
        await transport.setInboxPaused(false)
        for company in ["", ",\"company_locked\":false"] {
            await transport.setMeResponse("{\"server\":{\"id\":\"server-a\"},\"principal\":{\"person_id\":\"person\",\"device_id\":\"device\"},\"account\":{\"state\":\"paused\"" + company + "},\"features\":{},\"limits\":{}}")
            _ = try await connection.refreshMe()
            XCTAssertNil(connection.model.snapshot.companyMessagesHidden, "Omitted or false without active is no visibility decision.")
        }
        let previousMe = try Data(contentsOf: directory.appendingPathComponent("me-v2.json"))
        let modelURL = directory.appendingPathComponent("server-model-v2.json")
        let previousModel = try Data(contentsOf: modelURL)
        try FileManager.default.removeItem(at: modelURL)
        try FileManager.default.createDirectory(at: modelURL, withIntermediateDirectories: false)
        await transport.setMeResponse(#"{"server":{"id":"server-a"},"principal":{"person_id":"person","device_id":"device"},"account":{"state":"paused","company_locked":true},"features":{},"limits":{}}"#)
        _ = try await connection.refreshMe()
        XCTAssertNil(connection.model.snapshot.companyMessagesHidden, "A failed durable write leaves the prior model decision intact.")
        XCTAssertFalse(connection.access.companyMessagesHidden)
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("me-v2.json")), previousMe,
                       "Discovery is not published ahead of the failed durable access decision.")
        try FileManager.default.removeItem(at: modelURL)
        try previousModel.write(to: modelURL)
        _ = try await connection.refreshMe()
        XCTAssertEqual(connection.model.snapshot.companyAccessPrincipal?.serverID, ExactText("server-a"))
        XCTAssertTrue(connection.access.companyMessagesHidden)
        let lifecycle = NativeRelayLifecycle(enrollment: enrollment)
        await transport.setMeResponse(#"{"server":{"id":"server-b"},"principal":{"person_id":"person","device_id":"device"},"account":{"state":"active"},"features":{},"limits":{}}"#)
        try await lifecycle.reconcileInactivePush(held, model: connection.model, allowed: false) { transport }
        XCTAssertEqual(connection.model.snapshot.pushPrincipal?.serverID, ExactText("server-b"),
                       "Ordinary push metadata keeps its existing reconciliation behavior.")
        XCTAssertEqual(connection.model.snapshot.companyAccessPrincipal?.serverID, ExactText("server-a"))
        let cold = try ClientAPIv2Connection(transport: transport, repository: repository,
            context: context, directory: directory, errors: NoopErrorLog())
        _ = try await cold.refreshMe()
        XCTAssertTrue(cold.access.companyMessagesHidden)
        XCTAssertEqual(ClientAPIv2Connection.savedMe(in: directory, matching: identity, model: cold.model.snapshot)?
            .pushPrincipal?.serverID, ExactText("server-a"))
        try cold.model.savePushPrincipal(nil)
        let reopened = try ClientAPIv2Connection(transport: transport, repository: repository,
            context: context, directory: directory, errors: NoopErrorLog())
        _ = try await reopened.refreshMe()
        XCTAssertTrue(reopened.access.companyMessagesHidden)
        XCTAssertEqual(reopened.model.snapshot.companyAccessPrincipal?.serverID, ExactText("server-a"))
        await transport.setMeResponse(#"{"server":{"id":"server-a"},"principal":{"person_id":"person","device_id":"device"},"account":{"state":"active"},"features":{},"limits":{}}"#)
        _ = try await reopened.refreshMe()
        XCTAssertFalse(reopened.access.companyMessagesHidden)
        var visibility: (ProfileIdentity, Bool)?
        lifecycle.onCompanyMessageVisibilityChanged = { visibility = ($0, $1) }
        await transport.setMeResponse(#"{"server":{"id":"server-a"},"principal":{"person_id":"person","device_id":"device"},"account":{"state":"paused","company_locked":true},"features":{},"limits":{}}"#)
        _ = try await reopened.refreshMe() // Cache the accepted hold before inactive recovery.
        try await lifecycle.reconcileInactivePush(held, model: reopened.model, allowed: false) { transport }
        XCTAssertEqual(visibility?.0, identity)
        XCTAssertEqual(visibility?.1, true)
        XCTAssertEqual(reopened.model.snapshot.companyMessagesHidden, true)
        await transport.setMeResponse(#"{"server":{"id":"server-a"},"principal":{"person_id":"person","device_id":"device"},"account":{"state":"active"},"features":{},"limits":{}}"#)
        try await lifecycle.reconcileInactivePush(held, model: reopened.model, allowed: false) { transport }
        XCTAssertEqual(visibility?.1, false)
        XCTAssertNotEqual(reopened.model.snapshot.companyMessagesHidden, true)
        XCTAssertEqual(reopened.model.snapshot.companyMessagesHidden, false)
        // Inactive reads do not replace ordinary cached discovery. Its old hold
        // must not override the newer persisted recovery at first publication.
        let oldHold = try XCTUnwrap(ClientAPIv2Connection.savedMe(in: directory,
            matching: identity, model: reopened.model.snapshot))
        XCTAssertEqual(oldHold.companyLock(for: identity, expectedServerID: ExactText("server-a")), true)
        let offline = try ClientAPIv2Connection(transport: transport, repository: repository,
            context: context, directory: directory, errors: NoopErrorLog())
        XCTAssertFalse(offline.access.companyMessagesHidden, "Cold open publishes confirmed recovery before networking.")
        let archiveModel = ClientAPIv2Connection.loadModel(in: directory)
        let archiveMe = ClientAPIv2Connection.savedMe(in: directory, matching: identity, model: archiveModel.snapshot)
        XCTAssertFalse(archiveModel.snapshot.restoredCompanyMessagesHidden(cachedCompanyLocked:
            archiveMe?.companyLock(for: identity, expectedServerID: archiveModel.snapshot.companyAccessPrincipal?.serverID)),
            "The archive publication uses the same durable recovery with older discovery.")
        XCTAssertEqual(oldHold.pushPrincipal?.serverID, ExactText("server-a"))
        XCTAssertEqual(try enrollment.load(), selected, "The unrelated selected account is unchanged.")
    }

    @MainActor
    func testInactiveCompanyContactEditAndRemovalSurviveColdReopenWithoutCrossingProfiles() async throws {
        let (enrollment, record, cleanup) = try saveEnrollment()
        defer { cleanup() }
        var sibling = record; sibling.personID = "selected-person"
        try enrollment.retainAccount(sibling)
        let identity = try XCTUnwrap(record.accountIdentity)
        let context = ProfileContext(identity: identity, transportMode: .relay)
        let repository = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let transport = V2PermissionTransport()
        func me(_ contact: [String: String]?, server: String = "server-a") throws -> String {
            var account: [String: Any] = ["state": "paused", "company_locked": true]
            if let contact { account["company_sign_in_contact"] = contact }
            return String(decoding: try JSONSerialization.data(withJSONObject: ["server": ["id": server],
                "principal": ["person_id": "person", "device_id": "device"],
                "account": account, "features": [:], "limits": [:]]), as: UTF8.self)
        }
        await transport.setMeResponse(try me(["name": "North help", "email": "help@north.example.test"]))
        let active = try ClientAPIv2Connection(transport: transport, repository: repository,
            context: context, directory: directory, errors: NoopErrorLog())
        _ = try await active.refreshMe()
        let originalMe = try Data(contentsOf: directory.appendingPathComponent("me-v2.json"))
        let lifecycle = NativeRelayLifecycle(enrollment: enrollment)
        var observed: (ProfileIdentity, APICompanySignInContact)?
        lifecycle.onCompanySignInContactChanged = { observed = ($0, $1) }
        await transport.setMeResponse(try me(["name": "North edited"]))
        try await lifecycle.reconcileInactivePush(record, model: active.model, allowed: false) { transport }
        XCTAssertEqual(observed?.0, identity)
        XCTAssertEqual(observed?.1, APICompanySignInContact(name: "North edited"))
        let cold = try ClientAPIv2Connection(transport: transport, repository: repository,
            context: context, directory: directory, errors: NoopErrorLog())
        XCTAssertEqual(cold.access.companySignInContact, APICompanySignInContact(name: "North edited"))
        await transport.setMeResponse(try me(nil))
        try await lifecycle.reconcileInactivePush(record, model: active.model, allowed: false) { transport }
        XCTAssertEqual(observed?.1, APICompanySignInContact())
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("me-v2.json")), originalMe,
                       "The existing inactive path does not replace ordinary discovery.")
        let removed = try ClientAPIv2Connection(transport: transport, repository: repository,
            context: context, directory: directory, errors: NoopErrorLog())
        XCTAssertTrue(removed.access.companySignInContact.isEmpty, "Old cached contact must not revive after accepted removal.")
        let archived = ClientAPIv2Connection.loadModel(in: directory)
        let cached = ClientAPIv2Connection.savedMe(in: directory, matching: identity, model: archived.snapshot)
        XCTAssertTrue(archived.snapshot.restoredCompanySignInContact(cachedContact:
            cached?.companySignInContact(for: identity, expectedServerID: archived.snapshot.companyAccessPrincipal?.serverID)).isEmpty)
        observed = nil
        await transport.setMeResponse(try me(["name": "Wrong company"], server: "server-b"))
        try await lifecycle.reconcileInactivePush(record, model: active.model, allowed: false) { transport }
        XCTAssertNil(observed)
        XCTAssertEqual(active.model.snapshot.companySignInContact, APICompanySignInContact())
        await transport.setMeResponse(try me(["name": "Unsaved edit"]))
        let file = directory.appendingPathComponent("server-model-v2.json")
        let previous = try Data(contentsOf: file)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        do {
            try await lifecycle.reconcileInactivePush(record, model: active.model, allowed: false) { transport }
            XCTFail("Expected the blocked model save to fail.")
        } catch { }
        XCTAssertNil(observed)
        XCTAssertEqual(active.model.snapshot.companySignInContact, APICompanySignInContact())
        try FileManager.default.removeItem(at: file); try previous.write(to: file)
        XCTAssertEqual(try enrollment.load(), sibling)
        XCTAssertTrue(active.access.companyMessagesHidden)
    }

    @MainActor
    func testInactivePushTokenUpdatesOnlyTheAuthenticatedAccount() async throws {
        let (enrollment, inactive, cleanup) = try saveEnrollment()
        defer { cleanup() }
        var selected = inactive
        selected.personID = "selected-person"
        try enrollment.retainAccount(selected)
        try enrollment.storeV2APNsToken(Data(repeating: 0x2a, count: 32))
        let transport = V2PermissionTransport()
        let lifecycle = NativeRelayLifecycle(enrollment: enrollment)
        let model = ServerModelV2Store(fileURL: nil)
        try await lifecycle.reconcileInactivePush(selected, model: model, allowed: true) { transport }
        let wrongPrincipalWrites = await transport.writes
        XCTAssertTrue(wrongPrincipalWrites.isEmpty)

        try await lifecycle.reconcileInactivePush(inactive, model: model, allowed: true) { transport }
        let first = try XCTUnwrap(enrollment.accounts().first?.v2PushRegistration?.registration)
        XCTAssertTrue(first.accepted)
        XCTAssertNotNil(model.snapshot.routablePushBindingID)
        XCTAssertEqual(try enrollment.load(), selected)

        try enrollment.storeV2APNsToken(Data(repeating: 0x3b, count: 32))
        let latest = try XCTUnwrap(enrollment.accounts().first)
        try await lifecycle.reconcileInactivePush(latest, model: model, allowed: true) { transport }
        let second = try XCTUnwrap(enrollment.accounts().first?.v2PushRegistration?.registration)
        XCTAssertEqual(second.token, ExactText(String(repeating: "3b", count: 32)))
        XCTAssertNotEqual(first.operationID, second.operationID)
        let writes = await transport.writes
        XCTAssertEqual(writes.map(\.idempotencyKey), [first.operationID, second.operationID])
        XCTAssertEqual(try enrollment.load(), selected)
    }

    /// An account that isn't open, registered before the app saved Server IDs,
    /// gets its Server ID the next time the app is open, without registering again.
    @MainActor
    func testInactiveAccountWithoutACachedServerIDReadsItWithoutRegisteringAgain() async throws {
        let (enrollment, inactive, cleanup) = try saveEnrollment()
        defer { cleanup() }
        var selected = inactive
        selected.personID = "selected-person"
        try enrollment.retainAccount(selected)
        try enrollment.storeV2APNsToken(Data(repeating: 0x2a, count: 32))
        let transport = V2PermissionTransport()
        let lifecycle = NativeRelayLifecycle(enrollment: enrollment)
        let model = ServerModelV2Store(fileURL: nil)
        try await lifecycle.reconcileInactivePush(inactive, model: model, allowed: true) { transport }
        XCTAssertEqual(model.snapshot.pushPrincipal?.serverID, ExactText("server"))

        try model.savePushPrincipal(nil)
        let registered = try XCTUnwrap(enrollment.accounts().first)
        XCTAssertEqual(registered.v2PushRegistration?.registration?.accepted, true)
        XCTAssertNotNil(model.snapshot.routablePushBindingID)
        try await lifecycle.reconcileInactivePush(registered, model: model, allowed: true) { transport }
        XCTAssertEqual(model.snapshot.pushPrincipal?.serverID, ExactText("server"))
        let writes = await transport.writes
        XCTAssertEqual(writes.count, 1, "The accepted registration is not sent again.")
        XCTAssertEqual(try enrollment.load(), selected)
    }

    @MainActor
    func testOpeningAppRepairsCanceledPushForSelectedAccount() async throws {
        let (enrollment, record, cleanup) = try saveEnrollment()
        defer { cleanup() }
        try enrollment.storeV2APNsToken(Data(repeating: 0x2a, count: 32))
        let identity = try XCTUnwrap(record.accountIdentity)
        let context = ProfileContext(identity: identity, transportMode: .relay)
        let repository = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        let transport = V2PermissionTransport()
        let connection = try ClientAPIv2Connection(transport: transport, repository: repository, context: context,
                                                    directory: nil, errors: NoopErrorLog(), foregroundOnlyWrites: true)
        try connection.model.rebaseline(items: [], counts: APICounts(unresolved: 0), position: 0)
        let lifecycle = NativeRelayLifecycle(
            v2NotificationPermission: NativeNotificationPermission(status: { .authorized }, request: { false }, register: {}),
            enrollment: enrollment)
        lifecycle.installV2Connection(connection, context: context)
        lifecycle.sceneActivityChanged(isActive: true)
        _ = await lifecycle.refreshAfterPushAddressStored()
        let accepted = try XCTUnwrap(enrollment.load()?.v2PushRegistration?.registration)
        XCTAssertTrue(accepted.accepted)
        await transport.displaceBinding(revision: 4)

        lifecycle.sceneActivityChanged(isActive: true)
        _ = await lifecycle.refreshAfterPushAddressStored()
        let repaired = try XCTUnwrap(enrollment.load()?.v2PushRegistration?.registration)
        XCTAssertTrue(repaired.accepted)
        XCTAssertEqual(repaired.revision, 5)
        XCTAssertEqual(repaired.token, accepted.token)
        XCTAssertNotEqual(repaired.operationID, accepted.operationID)
        XCTAssertEqual(connection.model.snapshot.routablePushBindingID, ExactText("binding-5"))
        let writes = await transport.writes
        XCTAssertEqual(writes.map(\.method), [.put, .put])
        await lifecycle.deactivate()
    }

    @MainActor
    func testRepairsCanceledPushForAccountThatIsNotSelected() async throws {
        let (enrollment, inactive, cleanup) = try saveEnrollment()
        defer { cleanup() }
        var selected = inactive
        selected.personID = "selected-person"
        try enrollment.retainAccount(selected)
        try enrollment.storeV2APNsToken(Data(repeating: 0x2a, count: 32))
        let transport = V2PermissionTransport()
        let lifecycle = NativeRelayLifecycle(
            v2NotificationPermission: NativeNotificationPermission(status: { .authorized }, request: { false }, register: {}),
            enrollment: enrollment)
        let model = ServerModelV2Store(fileURL: nil)
        try await lifecycle.reconcileInactivePush(inactive, model: model, allowed: true) { transport }
        let registered = try XCTUnwrap(enrollment.accounts().first)
        XCTAssertTrue(registered.v2PushRegistration?.registration?.accepted == true)
        await transport.displaceBinding(revision: 4)

        try await lifecycle.reconcileInactivePush(registered, model: model, allowed: true) { transport }
        let repaired = try XCTUnwrap(enrollment.accounts().first?.v2PushRegistration?.registration)
        XCTAssertEqual(repaired.revision, 5)
        XCTAssertTrue(repaired.accepted)
        XCTAssertEqual(model.snapshot.routablePushBindingID, ExactText("binding-5"))
        XCTAssertEqual(try enrollment.load(), selected)
        let writes = await transport.writes
        XCTAssertEqual(writes.map(\.method), [.put, .put])
    }

    @MainActor
    func testFirstDeniedForegroundLooksUpAndRemovesAnUncachedBinding() async throws {
        let (enrollment, record, cleanup) = try saveEnrollment()
        defer { cleanup() }
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText(record.profileAuthority),
                                       personID: ExactText("person"), deviceID: ExactText("device"))
        let context = ProfileContext(identity: identity, transportMode: .relay)
        let repository = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        let transport = V2PermissionTransport(hasServerBinding: true, holdFirstDelete: true)
        let connection = try ClientAPIv2Connection(transport: transport, repository: repository, context: context,
                                                    directory: nil, errors: NoopErrorLog(), foregroundOnlyWrites: true)
        // Keep the initial inbox baseline from superseding the settings read.
        // The push settings and the registration journal are still both empty.
        try connection.model.rebaseline(items: [], counts: APICounts(unresolved: 0), position: 0)
        let lifecycle = NativeRelayLifecycle(
            v2NotificationPermission: NativeNotificationPermission(status: { .denied },
                                                                   request: { false }, register: {}),
            enrollment: enrollment)
        XCTAssertNil(connection.model.snapshot.settings)
        XCTAssertNil(try enrollment.load()?.v2PushRegistration)
        lifecycle.installV2Connection(connection, context: context)
        lifecycle.sceneActivityChanged(isActive: true)
        let firstPass = Task { await lifecycle.refreshAfterPushAddressStored() }
        let firstDeleteStarted = await transport.waitForFirstDelete()
        XCTAssertTrue(firstDeleteStarted, "The denied first foreground must look up and remove the server binding.")
        let persistedRemoval = Result { try enrollment.load()?.v2PushRegistration?.permissionRemovalID }
        let firstDeleteKey = await transport.writes.first(where: { $0.method == .delete })?.idempotencyKey
        XCTAssertNotNil(connection.model.snapshot.settings?.push?.bindingID)
        XCTAssertNil(connection.model.snapshot.routablePushBindingID)
        await transport.releaseFirstDelete()
        _ = await firstPass.value
        _ = await lifecycle.refreshAfterPushAddressStored()
        let readCount = await transport.settingsReads
        let writes = await transport.writes
        await lifecycle.deactivate()
        let savedRemoval = try XCTUnwrap(persistedRemoval.get(),
                                         "The removal key must be durably saved while the first DELETE is held.")
        XCTAssertEqual(firstDeleteKey, savedRemoval)
        XCTAssertEqual(readCount, 1)
        XCTAssertEqual(writes.map(\.method), [.delete, .delete])
        XCTAssertEqual(writes.map(\.idempotencyKey), [savedRemoval, savedRemoval])
        XCTAssertNil(connection.model.snapshot.settings?.push?.bindingID)
        XCTAssertNil(try enrollment.load()?.v2PushRegistration?.permissionRemovalID)
    }

    @MainActor
    func testPermissionBlocksSavedPUTAndDisablesRoutingUntilRemovalAndRegistration() async throws {
        let (enrollment, record, cleanup) = try saveEnrollment()
        defer { cleanup() }
        try enrollment.storeV2APNsToken(Data(repeating: 0x2a, count: 32))
        let token = ExactText(try XCTUnwrap(enrollment.v2APNsAddress()))
        let environment: APIPushEnvironment = PushRegistrationProfile.current == .sandbox ? .sandbox : .production
        let saved = try XCTUnwrap(enrollment.updateV2PushRegistration(for: record) {
            try $0.prepareRegistration(token: token, environment: environment)
        })
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText(record.profileAuthority),
                                       personID: ExactText("person"), deviceID: ExactText("device"))
        let context = ProfileContext(identity: identity, transportMode: .relay)
        let repository = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        let transport = V2PermissionTransport()
        let connection = try ClientAPIv2Connection(transport: transport, repository: repository, context: context,
                                                    directory: nil, errors: NoopErrorLog(), foregroundOnlyWrites: true)
        var permission = UNAuthorizationStatus.notDetermined
        // Permission transitions are independent of the initial Inbox baseline;
        // generation-recovery coverage separately checks the same-key PUT replay.
        try connection.model.rebaseline(items: [], counts: APICounts(unresolved: 0), position: 0)
        let lifecycle = NativeRelayLifecycle(
            v2NotificationPermission: NativeNotificationPermission(status: { permission },
                                                                   request: { false }, register: {}),
            enrollment: enrollment)
        lifecycle.installV2Connection(connection, context: context)
        lifecycle.sceneActivityChanged(isActive: true)
        _ = await lifecycle.refreshAfterPushAddressStored()
        let whileUndetermined = await transport.writes
        XCTAssertTrue(whileUndetermined.isEmpty)

        permission = .authorized
        _ = await lifecycle.refreshAfterPushAddressStored()
        let firstBinding = try XCTUnwrap(connection.model.snapshot.routablePushBindingID)
        let registered = await transport.writes
        XCTAssertEqual(registered.map(\.idempotencyKey), [saved.operationID])

        permission = .denied
        _ = await lifecycle.refreshAfterPushAddressStored()
        XCTAssertNil(connection.model.snapshot.routablePushBindingID, "Routing stops even before DELETE succeeds.")
        XCTAssertEqual(connection.model.snapshot.settings?.push?.bindingID, firstBinding)
        let firstRemoval = try XCTUnwrap(enrollment.load()?.v2PushRegistration?.permissionRemovalID)
        _ = await lifecycle.refreshAfterPushAddressStored()
        XCTAssertNil(connection.model.snapshot.settings?.push?.bindingID)
        let removed = await transport.writes
        XCTAssertEqual(removed.map(\.method), [.put, .delete, .delete])
        XCTAssertEqual(removed.dropFirst().map(\.idempotencyKey), [firstRemoval, firstRemoval])

        permission = .authorized
        _ = await lifecycle.refreshAfterPushAddressStored()
        XCTAssertNotEqual(try XCTUnwrap(connection.model.snapshot.routablePushBindingID), firstBinding)
        let final = await transport.writes
        XCTAssertEqual(final.map(\.method), [.put, .delete, .delete, .put])
        XCTAssertNotEqual(final.last?.idempotencyKey, saved.operationID)
        await lifecycle.deactivate()
    }

    @MainActor
    func testOnlyTransientFailuresRetryThePushRegistration() {
        for code in [URLError.Code.timedOut, .notConnectedToInternet, .networkConnectionLost,
                     .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed] {
            XCTAssertTrue(NativeRelayLifecycle.v2PushFailureIsTransient(URLError(code)), "\(code)")
        }
        for code in [URLError.Code.cancelled, .userAuthenticationRequired, .serverCertificateUntrusted,
                     .serverCertificateHasBadDate, .clientCertificateRejected, .secureConnectionFailed,
                     .badURL, .unsupportedURL, .badServerResponse] {
            XCTAssertFalse(NativeRelayLifecycle.v2PushFailureIsTransient(URLError(code)), "\(code)")
        }
        XCTAssertTrue(NativeRelayLifecycle.v2PushFailureIsTransient(
            APIError(status: 503, token: .retryLater, retryable: true, requestID: nil)))
        XCTAssertFalse(NativeRelayLifecycle.v2PushFailureIsTransient(
            APIError(status: 403, token: .accountPaused, retryable: false, requestID: nil)))
        XCTAssertFalse(NativeRelayLifecycle.v2PushFailureIsTransient(CocoaError(.fileReadUnknown)))
    }

    @MainActor
    func testTransientRegistrationFailureRetriesTheSavedPUTWithoutAnotherTrigger() async throws {
        let outcome = try await runRetry(firstFailure: URLError(.networkConnectionLost))
        XCTAssertNotNil(outcome.binding, "A backoff retry must register the saved PUT on its own.")
        XCTAssertEqual(outcome.methods, [.put, .put])
        XCTAssertEqual(outcome.keys, [outcome.saved, outcome.saved], "The retry reuses the saved operation key.")
        XCTAssertEqual(outcome.waits.count, 1)
        XCTAssertNil(outcome.waits.first?.retryAfter)
    }

    @MainActor
    func testRetryableServerAnswerWaitsForItsRetryAfter() async throws {
        let outcome = try await runRetry(firstFailure: APIError(status: 503, token: .retryLater, retryable: true,
                                                                requestID: nil, retryAfter: 120))
        XCTAssertNotNil(outcome.binding)
        XCTAssertEqual(outcome.waits.map(\.retryAfter), [120])
    }

    @MainActor
    func testPermanentRegistrationFailureDoesNotRetry() async throws {
        let outcome = try await runRetry(firstFailure: URLError(.serverCertificateUntrusted), expectsRetry: false)
        XCTAssertNil(outcome.binding)
        XCTAssertEqual(outcome.methods, [.put])
        XCTAssertTrue(outcome.waits.isEmpty)
    }

    private struct RetryOutcome {
        let binding: ExactText?
        let methods: [APIRequest.Method]
        let keys: [UUID?]
        let saved: UUID
        let waits: [RetryGate.Wait]
    }

    @MainActor
    private func runRetry(firstFailure: Error, expectsRetry: Bool = true) async throws -> RetryOutcome {
        let (enrollment, record, cleanup) = try saveEnrollment()
        defer { cleanup() }
        try enrollment.storeV2APNsToken(Data(repeating: 0x2a, count: 32))
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText(record.profileAuthority),
                                       personID: ExactText("person"), deviceID: ExactText("device"))
        let context = ProfileContext(identity: identity, transportMode: .relay)
        let repository = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        let transport = V2PermissionTransport(firstPutFailure: firstFailure)
        let connection = try ClientAPIv2Connection(transport: transport, repository: repository, context: context,
                                                    directory: nil, errors: NoopErrorLog(), foregroundOnlyWrites: true)
        let gate = RetryGate()
        let lifecycle = NativeRelayLifecycle(
            v2NotificationPermission: NativeNotificationPermission(status: { .authorized },
                                                                   request: { true }, register: {}),
            enrollment: enrollment,
            v2PushRetryBackoff: { attempt, retryAfter in await gate.wait(attempt: attempt, retryAfter: retryAfter) })
        lifecycle.installV2Connection(connection, context: context)
        lifecycle.sceneActivityChanged(isActive: true)
        _ = await lifecycle.refreshAfterPushAddressStored()
        XCTAssertNil(connection.model.snapshot.routablePushBindingID, "The first PUT failed.")
        let saved = try XCTUnwrap(enrollment.load()?.v2PushRegistration?.registration?.operationID)
        if expectsRetry {
            // Nothing else happens: no token, lifecycle or account change.
            let held = await gate.waitUntilHeld()
            XCTAssertTrue(held, "The failure must schedule a backoff retry.")
            await gate.release()
            let started = await transport.waitForPuts(2)
            XCTAssertTrue(started, "The released retry must send the saved PUT.")
            _ = await lifecycle.v2PushRegistrationInFlight?.value
        }
        let writes = await transport.writes
        let waits = await gate.waits
        let binding = connection.model.snapshot.routablePushBindingID
        await lifecycle.deactivate()
        return RetryOutcome(binding: binding, methods: writes.map(\.method), keys: writes.map(\.idempotencyKey),
                            saved: saved, waits: waits)
    }
}

private actor RetryGate {
    struct Wait: Equatable {
        let attempt: Int
        let retryAfter: TimeInterval?
    }
    private(set) var waits: [Wait] = []
    private var held: CheckedContinuation<Void, Never>?
    private var holders: [CheckedContinuation<Bool, Never>] = []

    func wait(attempt: Int, retryAfter: TimeInterval?) async {
        waits.append(Wait(attempt: attempt, retryAfter: retryAfter))
        holders.forEach { $0.resume(returning: true) }
        holders = []
        await withCheckedContinuation { held = $0 }
    }

    func waitUntilHeld() async -> Bool {
        if !waits.isEmpty { return true }
        return await withCheckedContinuation { holders.append($0) }
    }

    func release() {
        held?.resume()
        held = nil
    }
}

private actor V2PermissionTransport: ClientAPITransport {
    private(set) var writes: [APIRequest] = []
    private(set) var settingsReads = 0
    private var revision: Int
    private var environment: String?
    private var failFirstDelete = true
    private var firstPutFailure: Error?
    private var putWaiters: [(Int, CheckedContinuation<Bool, Never>)] = []
    private var holdFirstDelete: Bool
    private var firstDeleteRelease: CheckedContinuation<Void, Never>?

    init(hasServerBinding: Bool = false, holdFirstDelete: Bool = false, firstPutFailure: Error? = nil) {
        self.firstPutFailure = firstPutFailure
        revision = hasServerBinding ? 7 : 0
        self.holdFirstDelete = holdFirstDelete
        environment = hasServerBinding ? "sandbox" : nil
    }

    func displaceBinding(revision: Int) {
        self.revision = revision
        environment = nil
    }

    private var meResponse: String?
    private(set) var inboxReads = 0
    private var inboxPaused = false
    func setInboxPaused(_ value: Bool) { inboxPaused = value }
    func setMeResponse(_ response: String) { meResponse = response }

    func send(_ request: APIRequest) async throws -> APIResponse {
        if request.path == "/v2/me" {
            if let meResponse { return reply(meResponse) }
            return reply(#"{"account":{"state":"active"},"features":{},"limits":{},"server":{"id":"server"},"principal":{"person_id":"person","device_id":"device"}}"#)
        }
        if request.path == "/v2/inbox" { inboxReads += 1 }
        if request.path == "/v2/inbox", inboxPaused {
            throw APIError(status: 403, token: .accountPaused, retryable: false, requestID: nil)
        }
        if request.path == "/v2/inbox" { return reply(#"{"rev":0,"items":[],"counts":{"unresolved":0}}"#) }
        if request.path == "/v2/settings" { settingsReads += 1 }
        if request.path == "/v2/devices/me/push" {
            writes.append(request)
            if request.method == .delete {
                if failFirstDelete {
                    failFirstDelete = false
                    if holdFirstDelete {
                        await withCheckedContinuation { firstDeleteRelease = $0 }
                    }
                    throw URLError(.networkConnectionLost)
                }
                revision += 1
                environment = nil
            } else {
                let puts = writes.filter { $0.method == .put }.count
                putWaiters.removeAll { count, waiter in
                    guard puts >= count else { return false }
                    waiter.resume(returning: true)
                    return true
                }
                if let failure = firstPutFailure {
                    firstPutFailure = nil
                    throw failure
                }
                let body = try JSONValue.parse(XCTUnwrap(request.body))
                revision = try XCTUnwrap(body.uniqueValue(named: "revision")?.integerValue)
                environment = body.uniqueValue(named: "environment")?.stringValue?.rawValue
            }
        }
        let push = environment.map { #"{"state":"ready","revision":\#(revision),"environment":"\#($0)","binding_id":"binding-\#(revision)"}"# }
            ?? #"{"state":"canceled","revision":\#(revision)}"#
        return reply(#"{"rev":\#(revision),"settings":{"rev":\#(revision),"priority_levels":[],"push":\#(push)}}"#)
    }

    func waitForFirstDelete() async -> Bool {
        for _ in 0..<200 {
            if writes.contains(where: { $0.method == .delete }) { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return false
    }

    func waitForPuts(_ count: Int) async -> Bool {
        if writes.filter({ $0.method == .put }).count >= count { return true }
        return await withCheckedContinuation { putWaiters.append((count, $0)) }
    }

    func releaseFirstDelete() {
        holdFirstDelete = false
        firstDeleteRelease?.resume()
        firstDeleteRelease = nil
    }

    private func reply(_ body: String) -> APIResponse {
        APIResponse(status: 200, requestID: "test", body: Data(body.utf8))
    }

    nonisolated func changeFeed(after: Rev) -> AsyncThrowingStream<FeedEvent, any Error> {
        AsyncThrowingStream { $0.yield(.opened(requestID: "test")) }
    }

    func changeBatch(after: Rev) async throws -> FeedBatch {
        FeedBatch(changes: [], rev: after, more: false)
    }
}

private final class CompanyTestAccessChanges: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [ClientAPIAccessState] = []
    func record(_ state: ClientAPIAccessState) { lock.lock(); recorded.append(state); lock.unlock() }
    var values: [ClientAPIAccessState] { lock.lock(); defer { lock.unlock() }; return recorded }
}
