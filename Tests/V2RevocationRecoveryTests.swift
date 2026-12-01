import AttentionDomain
import Foundation
import HarklightNativeRelay
import Security
import XCTest
@testable import Harklight

final class V2RevocationRecoveryTests: XCTestCase {
    @MainActor
    func testStartupRetainsSelectedAccountWithUnavailableCertificate() async throws {
        let namespace = "account-restore-test-" + UUID().uuidString
        let enrollment = NativeEnrollmentStore(service: namespace)
        let join = NativeGuidedJoinStore(namespace: namespace)
        defer { _ = SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                                  kSecAttrService as String: namespace] as CFDictionary) }
        let origin = try XCTUnwrap(URL(string: "https://other.example"))
        let result = try JSONDecoder().decode(NativeSignInAPI.Result.self, from:
            Data(#"{"person_id":"other-person","device_id":"other-device","duplicate":false}"#.utf8))
        let other = try enrollment.retainSignedInSession(origin: origin, proof: NativeSessionProof(), result: result,
            label: "Phone", attachedLegacy: nil, addingAccount: true)
        let selected = NativeEnrollmentRecord(host: "relay.example", enrollmentPort: 18444, relayPort: 18443,
            trustedRootDER: Data([1]), identityLabel: "missing-certificate", deviceID: "device",
            approvalCode: "", statusSecret: "", expiresAt: nil, statusExpiresAt: nil, personID: "person")
        try enrollment.retainAccount(selected)

        let launch = NativeAppLaunch(arguments: [], enrollmentStore: enrollment, joinStore: join,
            archivedPersistence: { MemoryPendingActionPersistence() })
        await launch.restoreInstallation()
        guard case let .reenrolmentRequired(recovery) = launch.state else {
            return XCTFail("The unavailable account must remain selected for recovery.")
        }
        XCTAssertEqual(recovery, selected)
        XCTAssertEqual(try enrollment.load(), selected)
        XCTAssertEqual(try enrollment.accounts(), [other, selected])
    }

    @MainActor
    func testLegacyEnrollmentSurvivesAddingSwitchingAndRemovingAnotherAccount() throws {
        let namespace = "account-upgrade-test-" + UUID().uuidString
        let store = NativeEnrollmentStore(service: namespace)
        let keychainKey: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                         kSecAttrService as String: namespace]
        defer { _ = SecItemDelete(keychainKey as CFDictionary) }
        let legacy = NativeEnrollmentRecord(host: "legacy.example", enrollmentPort: 18444, relayPort: 18443,
            trustedRootDER: Data([1]), identityLabel: "legacy-certificate", deviceID: "device",
            approvalCode: "TEST", statusSecret: "test", expiresAt: nil, statusExpiresAt: nil, personID: "person")
        var entry = keychainKey
        entry[kSecAttrAccount as String] = "current-installation"
        entry[kSecValueData as String] = try JSONEncoder().encode(legacy)
        XCTAssertEqual(SecItemAdd(entry as CFDictionary, nil), errSecSuccess)
        XCTAssertEqual(try store.load(), legacy)

        let origin = try XCTUnwrap(URL(string: "https://hosted.example"))
        let proof = try NativeSessionProof()
        let hostedResult = try JSONDecoder().decode(NativeSignInAPI.Result.self, from:
            Data(#"{"person_id":"person","device_id":"device","duplicate":false}"#.utf8))
        XCTAssertThrowsError(try store.retainSignedInSession(origin: origin, proof: proof, result: hostedResult,
            label: "Phone", attachedLegacy: nil))
        let hosted = try store.retainSignedInSession(origin: origin, proof: proof, result: hostedResult,
            label: "Phone", attachedLegacy: nil, addingAccount: true)
        let reopened = NativeEnrollmentStore(service: namespace)
        XCTAssertEqual(try reopened.accounts(), [legacy, hosted])
        XCTAssertEqual(try reopened.load(), hosted)

        let anotherProof = try NativeSessionProof()
        let anotherResult = try JSONDecoder().decode(NativeSignInAPI.Result.self, from:
            Data(#"{"person_id":"another-person","device_id":"another-device","duplicate":false}"#.utf8))
        let another = try reopened.retainSignedInSession(origin: origin, proof: anotherProof, result: anotherResult,
            label: "Phone", attachedLegacy: nil, addingAccount: true)
        XCTAssertEqual(try reopened.accounts(), [legacy, hosted, another])
        XCTAssertEqual(try reopened.load(), another)

        let removal = try XCTUnwrap(reopened.updateV2PushRegistration(for: legacy) {
            $0.preparePermissionRemoval(hasBinding: true)
        })
        XCTAssertEqual(try reopened.load(), another)
        XCTAssertEqual(try reopened.accounts().first?.v2PushRegistration?.permissionRemovalID, removal)

        try reopened.selectAccount(try XCTUnwrap(legacy.accountIdentity))
        let updatedLegacy = try XCTUnwrap(reopened.load())
        XCTAssertTrue(updatedLegacy.sameNotificationProfile(as: legacy))
        XCTAssertEqual(updatedLegacy.v2PushRegistration?.permissionRemovalID, removal)
        XCTAssertEqual(try reopened.load(), updatedLegacy)
        try reopened.clearAfterConfirmedRemoval(of: hosted)
        XCTAssertEqual(try reopened.accounts(), [updatedLegacy, another])
        XCTAssertEqual(try reopened.load(), updatedLegacy)
    }

    @MainActor
    func testRevocationKeepsQueuedTextAndFlushedDraftBeforeAndAfterReenrolment() async throws {
        let namespace = "v2-revocation-test-" + UUID().uuidString
        let enrollment = NativeEnrollmentStore(service: namespace)
        let join = NativeGuidedJoinStore(namespace: namespace)
        let record = NativeEnrollmentRecord(host: "relay.example", enrollmentPort: 18444, relayPort: 18443,
            trustedRootDER: Data([1]), identityLabel: "test", deviceID: UUID().uuidString,
            approvalCode: "TEST", statusSecret: "test", expiresAt: nil, statusExpiresAt: nil, personID: "person")
        let keychainKey: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                         kSecAttrService as String: namespace]
        defer { _ = SecItemDelete(keychainKey as CFDictionary) }
        var entry = keychainKey
        entry[kSecAttrAccount as String] = "current-installation"
        entry[kSecValueData as String] = try JSONEncoder().encode(record)
        XCTAssertEqual(SecItemAdd(entry as CFDictionary, nil), errSecSuccess)

        let identity = ProfileIdentity(trustedRelayAuthority: ExactText(record.profileAuthority),
                                       personID: ExactText("person"), deviceID: ExactText(record.deviceID))
        let context = ProfileContext(identity: identity, transportMode: .relay)
        let persistence = MemoryPendingActionPersistence()
        let store = try ClientRepository(context: context, persistence: persistence)
        let model = ServerModelV2Store(fileURL: nil)
        let item = #"{"item_id":"item","rev":1,"sender":"sender","request_revision":1,"message":{"title":"Question","answer_ui":{"schema":"attention-client.actions/1","actions":[{"id":"reply","label":"Reply","kind":"text"}]}},"files":[],"seen":false,"rank":{"key":"a","section":"current"},"chat":{"available":true,"started":true}}"#
        try model.apply([ServerModelV2Store.Change(rev: 1, kind: "item", data: Data(item.utf8))], cursor: 1)
        try store.restoreCachedServerState(ServerModelV2Projection.cachedState(model.snapshot, identity: identity),
                                           context: context)
        let key = RequestKey(accountScope: identity.personID, senderID: ExactText("sender"), messageID: ExactText("item"))
        let binding = ConversationBinding(request: key, revision: 1)
        try store.saveConversationDraft(ConversationDraft(binding: binding, text: ExactText("Queued chat")), context: context)
        _ = try store.queueChatMessage(binding, context: context)
        let live = try LivePresentationStore(store: store, context: context)
        live.updateCompatibilityText("Still typing", action: ExactText("reply"), for: key, requestRevision: 1)
        XCTAssertEqual(try store.unsentText(context: context), [ExactText("Queued chat")])

        let launch = NativeAppLaunch(arguments: [], enrollmentStore: enrollment, joinStore: join,
            initialState: .live(live), initialEnrollmentRecord: record, archivedPersistence: { persistence })
        launch.applyV2AccountAccess(.revoked, for: context)
        XCTAssertTrue(live.isReadOnly)
        let text = [ExactText("Queued chat"), ExactText("Still typing")]
        XCTAssertEqual(launch.revokedRecoveryText, text)
        XCTAssertEqual(try store.unsentText(context: context), text, "The staged draft was flushed before leaving the view.")
        let firstArchive = try XCTUnwrap(join.archivedDepartures().first)
        XCTAssertEqual(try launch.recoveredUnsentText(for: firstArchive), text)
        XCTAssertEqual(try launch.signedOutQueueText(for: firstArchive), text)

        XCTAssertTrue(launch.beginV2Reenrolment())
        XCTAssertNil(try enrollment.load())
        let archive = try XCTUnwrap(launch.enrollmentRecoveryArchives.first)
        XCTAssertEqual(try launch.recoveredUnsentText(for: archive), text)
        XCTAssertEqual(launch.guidedJoin.screen, .welcome)

        // Reopening before re-enrollment reloads the same read-only
        // destination from the archive catalog, without an active account.
        let relaunched = NativeAppLaunch(arguments: [], enrollmentStore: enrollment, joinStore: join,
            archivedPersistence: { persistence })
        await relaunched.restoreInstallation()
        guard case .enrollmentRequired = relaunched.state else { return XCTFail("Expected invitation entry.") }
        let recovered = try XCTUnwrap(relaunched.enrollmentRecoveryArchives.first)
        XCTAssertEqual(recovered.archiveID, archive.archiveID)
        XCTAssertEqual(try relaunched.recoveredUnsentText(for: recovered), text)
        var other = record
        other.personID = "other-person"
        other.v2Revoked = true
        try enrollment.retainAccount(other)
        let otherArchive = try join.archiveRevokedInstallation(other, stagedText: [ExactText("Other account draft")],
                                                               clearActive: true, v2SignOut: true)
        XCTAssertEqual(try relaunched.signedOutRecoveryProfiles().count, 2)
        XCTAssertEqual(try relaunched.signedOutQueueText(for: recovered), text)
        XCTAssertEqual(try relaunched.signedOutQueueText(for: otherArchive), [ExactText("Other account draft")])
        let replacement = ProfileIdentity(trustedRelayAuthority: identity.trustedRelayAuthority,
            personID: identity.personID, deviceID: ExactText("replacement-device"))
        let replacementContext = ProfileContext(identity: replacement, transportMode: .relay)
        let replacementStore = try ClientRepository(context: replacementContext, persistence: persistence)
        XCTAssertEqual(try replacementStore.unsentText(context: replacementContext), [])
    }
}
