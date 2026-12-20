import AttentionDomain
import Foundation
import HarklightNativeRelay
import Security
import XCTest
@testable import Harklight

final class V2RevocationRecoveryTests: XCTestCase {
    func testRootWaitsForRestorationInsteadOfFlashingSignIn() {
        XCTAssertEqual(AppRoute.resolve(.init(state: .enrollmentRequired, isRestoring: true)), .restoring)
        XCTAssertEqual(AppRoute.resolve(.init(state: .enrollmentRequired)), .signIn)
    }

    func testFailedSignedInOpeningOffersRecoveryInsteadOfSignInOrWelcome() {
        XCTAssertEqual(AppRoute.resolve(.init(state: .enrollmentRequired,
            accountOpenFailed: true, showsEnrollment: true)), .recovery)
        XCTAssertEqual(AppRoute.resolve(.init(state: .enrollmentRequired,
            isOpeningAccount: true)), .restoring)
    }

    func testLocallyReadyInboxAndJoinProgressStayVisibleWhileNetworkRestorationIsPending() {
        // Activation has published the local Inbox, but foreground network
        // confirmation still holds restoreInstallation open.
        XCTAssertEqual(AppRoute.resolve(.init(state: .live, isRestoring: true,
            hasInbox: true)), .inbox)
        // A pending join likewise retains its progress and cancel controls
        // while its network restore operation is still outstanding.
        XCTAssertEqual(AppRoute.resolve(.init(state: .enrollmentRequired, isRestoring: true,
            showsEnrollment: true, hasJoinProgress: true)), .enrolment)
    }

    func testRootPreservesArchiveInvitationAndInboxPrecedence() {
        XCTAssertEqual(AppRoute.resolve(.init(state: .reenrolmentRequired,
            hasSelectedArchive: true, showsEnrollment: true)), .signIn)
        XCTAssertEqual(AppRoute.resolve(.init(state: .live,
            hasSelectedArchive: true, showsEnrollment: true, hasInbox: true)), .archive)
        XCTAssertEqual(AppRoute.resolve(.init(state: .live,
            showsEnrollment: true, hasInbox: true)), .enrolment)
        XCTAssertEqual(AppRoute.resolve(.init(state: .disconnected,
            hasDisconnectedArchive: true, hasInbox: true)), .archive)
        XCTAssertEqual(AppRoute.resolve(.init(state: .live, hasInbox: true)), .inbox)
        XCTAssertEqual(AppRoute.resolve(.init(state: .fixture, fixtureCanOpen: true)), .inbox)
        XCTAssertEqual(AppRoute.resolve(.init(state: .fixture)), .recovery)
    }

    @MainActor
    func testOrdinaryLaunchStoresRestoringRouteBeforeAnyAsyncWork() {
        let namespace = "app-route-test-" + UUID().uuidString
        let launch = NativeAppLaunch(arguments: [], enrollmentStore: NativeEnrollmentStore(service: namespace),
            joinStore: NativeGuidedJoinStore(namespace: namespace))
        XCTAssertEqual(launch.route, .restoring)
    }

    @MainActor
    func testUnreadableSavedActionsRetainSignedInAccountAndOfferRetry() async throws {
        let namespace = "account-open-failure-test-" + UUID().uuidString
        let enrollment = NativeEnrollmentStore(service: namespace)
        defer { _ = SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                                  kSecAttrService as String: namespace] as CFDictionary) }
        let origin = try XCTUnwrap(URL(string: "https://session.example"))
        let result = try JSONDecoder().decode(NativeSignInAPI.Result.self, from:
            Data("{\"person_id\":\"\(namespace)\",\"device_id\":\"device\",\"duplicate\":false}".utf8))
        let record = try enrollment.retainSignedInSession(origin: origin, proof: NativeSessionProof(),
            result: result, label: "Phone", attachedLegacy: nil)
        let launch = NativeAppLaunch(arguments: [], enrollmentStore: enrollment,
            joinStore: NativeGuidedJoinStore(namespace: namespace),
            accountPersistence: { throw CocoaError(.fileReadCorruptFile) })
        XCTAssertEqual(launch.route, .restoring)
        await launch.restoreInstallation()
        XCTAssertTrue(launch.accountOpenFailed)
        XCTAssertEqual(launch.route, .recovery)
        XCTAssertEqual(launch.activeEnrollmentRecord, record)
        XCTAssertEqual(try enrollment.load(), record)
        await launch.retryAccountOpening()
        XCTAssertEqual(launch.route, .recovery, "A failed retry keeps an explanation and the retry action.")
        XCTAssertEqual(try enrollment.load(), record)
        await NativeRelayLifecycle.shared.deactivate()
    }

    @MainActor
    func testHostedSetupSignInRecoversOnlyTheRevokedAccountsAuthorizedReplies() async throws {
        let namespace = "hosted-recovery-" + UUID().uuidString
        let origin = try XCTUnwrap(URL(string: "https://hosted-recovery.example"))
        let enrollment = NativeEnrollmentStore(service: namespace)
        defer { _ = SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                                  kSecAttrService as String: namespace] as CFDictionary) }
        func archived(_ device: String, person: String, signedOut: Bool) -> NativeAccountDeparture {
            var record = NativeEnrollmentRecord(host: "hosted-recovery.example", enrollmentPort: 443,
                relayPort: 443, trustedRootDER: Data(), identityLabel: "", deviceID: device,
                approvalCode: "", statusSecret: "", expiresAt: nil, statusExpiresAt: nil, personID: person,
                localProfileAuthority: origin.absoluteString)
            record.signedInOrigin = origin
            record.v2Revoked = true
            return NativeAccountDeparture(record: record, replacement: nil, removed: true, v2SignOut: signedOut)
        }
        let recoverable = archived("revoked", person: namespace, signedOut: false)
        let signedOut = archived("signed-out", person: namespace, signedOut: true)
        let otherPerson = archived("other", person: namespace + "-other", signedOut: false)
        let archives = [recoverable, signedOut, otherPerson]
        let destination = ProfileIdentity(trustedRelayAuthority: ExactText(origin.absoluteString),
            personID: ExactText(namespace), deviceID: ExactText("new-device"))
        let identities = try archives.map { try XCTUnwrap($0.record.accountIdentity) } + [destination]
        let directories = try identities.map { try NativeRelayLifecycle.v2Directory(for: $0) }
        defer { for directory in directories { try? FileManager.default.removeItem(at: directory) } }
        let entryID = UUID()
        let body = Data(#"{"text":"Unsent reply"}"#.utf8)
        let encoded: [String: Any] = ["idempotencyKey": entryID.uuidString, "target": "item:question",
            "operation": "reply", "write": ["method": "POST", "path": "/v2/items/question/replies",
                "body": body.base64EncodedString(), "contentType": "application/json"],
            "createdAt": Date().timeIntervalSinceReferenceDate, "outcomeUnknown": false, "attempts": 0]
        let entry = try JSONDecoder().decode(OutboxEntry.self,
            from: JSONSerialization.data(withJSONObject: encoded))
        let queues = directories.map { FileOutboxPersistence(url: $0.appendingPathComponent("outbox-v2.json")) }
        for queue in queues.dropLast() { try queue.save([entry]) }

        let transport = HostedRecoveryExchange(personID: namespace)
        let session = try await NativeSignInAPI(transport: transport).redeemHostedLink(
            NativeHostedSignInLink(url: XCTUnwrap(URL(string:
                "harklight://hosted-signin?server=https%3A%2F%2Fhosted-recovery.example&token=setup-fixture"))),
            label: "Phone")
        let launch = NativeAppLaunch(arguments: [], enrollmentStore: enrollment,
            joinStore: NativeGuidedJoinStore(namespace: namespace), initialState: .enrollmentRequired,
            initialArchivedDepartures: archives)
        try await launch.acceptHostedSignIn(origin: origin, session: session)
        await NativeRelayLifecycle.shared.deactivate()

        XCTAssertTrue(try queues[0].load().isEmpty, "The authorized revoked queue moves into the new session.")
        XCTAssertEqual(try queues[3].load().map(\.id), [entryID])
        XCTAssertEqual(try queues[3].load().first?.write.body, body)
        XCTAssertEqual(try queues[1].load().map(\.id), [entryID], "Explicit sign-out keeps its recovery queue.")
        XCTAssertEqual(try queues[2].load().map(\.id), [entryID], "Another person's replies must stay separate.")
        XCTAssertEqual(try enrollment.load()?.deviceID, "new-device")
        XCTAssertFalse(launch.showsEnrollment)
    }

    @MainActor
    func testSessionSignInAndColdRestoreOpenInboxInsteadOfWelcome() async throws {
        let namespace = "session-landing-test-" + UUID().uuidString
        let enrollment = NativeEnrollmentStore(service: namespace)
        let join = NativeGuidedJoinStore(namespace: namespace)
        defer { _ = SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                                  kSecAttrService as String: namespace] as CFDictionary) }
        let origin = try XCTUnwrap(URL(string: "https://session.example"))
        let result = try JSONDecoder().decode(NativeSignInAPI.Result.self, from:
            Data("{\"person_id\":\"\(namespace)\",\"device_id\":\"device\",\"duplicate\":false}".utf8))
        let record = try enrollment.retainSignedInSession(origin: origin, proof: NativeSessionProof(),
            result: result, label: "Phone", attachedLegacy: nil)

        // finishSharedSignIn hands the retained session to this exact connection path.
        let signedIn = NativeAppLaunch(arguments: [], enrollmentStore: enrollment, joinStore: join)
        try await signedIn.connectSignedInSession(record)
        XCTAssertNotNil(signedIn.inboxPresentation)
        XCTAssertFalse(signedIn.showsEnrollment, "Session sign-in must reveal the Inbox, not Welcome.")
        await NativeRelayLifecycle.shared.deactivate()

        let cold = NativeAppLaunch(arguments: [], enrollmentStore: enrollment,
            joinStore: NativeGuidedJoinStore(namespace: namespace))
        await cold.restoreInstallation()
        XCTAssertNotNil(cold.inboxPresentation)
        XCTAssertFalse(cold.showsEnrollment, "Cold restore of a signed-in session must reveal the Inbox.")
        cold.guidedJoin.beginReconnect()
        XCTAssertTrue(cold.showsEnrollment, "Explicitly starting a join must still show Welcome.")
        await NativeRelayLifecycle.shared.deactivate()
    }

    @MainActor
    func testColdAccountLinkRoutesCachedCollisionAndInactivePushSwitchesBack() async throws {
        let namespace = "account-routing-test-" + UUID().uuidString
        let enrollment = NativeEnrollmentStore(service: namespace)
        let router = NativeNotificationRouter(defaults: try XCTUnwrap(UserDefaults(suiteName: namespace)))
        let server = String(repeating: "a", count: 32)
        let binding = "00000000-0000-0000-0000-000000000001"
        var directories: [URL] = []
        defer {
            for directory in directories { try? FileManager.default.removeItem(at: directory) }
            UserDefaults.standard.removePersistentDomain(forName: namespace)
            _ = SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                               kSecAttrService as String: namespace] as CFDictionary)
        }

        func enroll(_ name: String) throws -> NativeEnrollmentRecord {
            let origin = try XCTUnwrap(URL(string: "https://\(name).example"))
            let person = "\(namespace)/\(name)"
            let result = try JSONDecoder().decode(NativeSignInAPI.Result.self, from:
                Data(#"{"person_id":"\#(person)","device_id":"\#(name)-device","duplicate":false}"#.utf8))
            let record = try enrollment.retainSignedInSession(origin: origin, proof: NativeSessionProof(),
                result: result, label: "Phone", attachedLegacy: nil, addingAccount: true)
            let identity = try XCTUnwrap(record.accountIdentity)
            let directory = try NativeRelayLifecycle.v2Directory(for: identity)
            directories.append(directory)
            let cache = ServerModelV2Store(fileURL: directory.appendingPathComponent("server-model-v2.json"))
            try cache.savePushPrincipal(APIPushPrincipal(serverID: ExactText(server),
                personID: identity.personID, deviceID: identity.deviceID))
            try cache.apply([
                .init(rev: 1, kind: "item", data: Data(#"{"item_id":"item","rev":1,"sender":"sender","request_revision":1,"message":{"title":"Cached"},"files":[],"seen":false,"rank":{"key":"a","section":"current"},"chat":{"available":true,"started":true}}"#.utf8)),
                .init(rev: 2, kind: "settings", data: Data(#"{"rev":2,"priority_levels":[],"push":{"state":"ready","revision":2,"environment":"sandbox","binding_id":"\#(binding)"}}"#.utf8))
            ], cursor: 2)
            return record
        }

        let target = try enroll("target")
        let previouslySelected = try enroll("previous")
        let targetIdentity = try XCTUnwrap(target.accountIdentity)
        let previousIdentity = try XCTUnwrap(previouslySelected.accountIdentity)
        let launch = NativeAppLaunch(arguments: [], enrollmentStore: enrollment,
            joinStore: NativeGuidedJoinStore(namespace: namespace), notificationRouter: router,
            refreshOperation: { _ in .unavailable })
        var link = try XCTUnwrap(URLComponents(string: "harklight://chat/sender/item"))
        link.queryItems = [URLQueryItem(name: "server_id", value: server),
                           URLQueryItem(name: "person_id", value: targetIdentity.personID.rawValue)]
        await launch.receiveInvitation(try XCTUnwrap(link.url))
        XCTAssertNil(launch.notificationNavigation)
        await launch.restoreInstallation()
        XCTAssertEqual(try enrollment.load()?.accountIdentity, targetIdentity)
        XCTAssertEqual(launch.inboxPresentation?.notificationContext.identity, targetIdentity)
        XCTAssertEqual(launch.notificationNavigation?.request,
            RequestKey(accountScope: targetIdentity.personID, senderID: ExactText("sender"), messageID: ExactText("item")))
        XCTAssertEqual(launch.notificationNavigation?.opensChat, true)

        await launch.receiveInvitation(try XCTUnwrap(URL(string: "harklight://message/sender/item")))
        XCTAssertEqual(try enrollment.load()?.accountIdentity, targetIdentity)
        XCTAssertEqual(launch.notificationNavigationMessage, "This link could match more than one Harklight account.")

        link.queryItems?[1].value = "unenrolled"
        await launch.receiveInvitation(try XCTUnwrap(link.url))
        XCTAssertEqual(try enrollment.load()?.accountIdentity, targetIdentity)
        XCTAssertEqual(launch.notificationNavigationMessage, "This link is for a Harklight account that isn't on this device.")

        await NativeRelayLifecycle.shared.deactivate()
        let lifecycle = NativeRelayLifecycle(v2NotificationPermission: NativeNotificationPermission(
            status: { .authorized }, request: { true }, register: {}), enrollment: enrollment)
        router.pendingV2Tap = try JSONValue.parse(Data(#"{"attention":{"v":2,"type":"sync","server":"\#(server)","locator":{"v":2,"binding_id":"\#(binding)","person_id":"\#(previousIdentity.personID.rawValue)","device_id":"\#(previousIdentity.deviceID.rawValue)","item_id":"item","rev":2,"target":"chat","entry_id":"exact-entry"}}}"#.utf8))
        await launch.handleNotification(lifecycle: lifecycle)
        XCTAssertEqual(try enrollment.load()?.accountIdentity, previousIdentity)
        XCTAssertEqual(launch.inboxPresentation?.notificationContext.identity, previousIdentity)
        XCTAssertEqual(launch.notificationNavigation?.request,
            RequestKey(accountScope: previousIdentity.personID, senderID: ExactText("sender"), messageID: ExactText("item")))
        XCTAssertEqual(launch.notificationNavigation?.opensChat, true)
        XCTAssertEqual(launch.notificationNavigation?.chatEntryID, ExactText("exact-entry"))
        await lifecycle.deactivate()
    }

    /// Two accounts on one phone: Hosted is open, and the person's own Server
    /// isn't. That account's saved data has its push binding but no Server ID,
    /// as data saved by an earlier app version does. Its pushes still show a
    /// banner while the app is open, and tapping one opens that account. A
    /// relayed push naming only Hosted's Server opens Hosted at its Inbox, and
    /// tapping a Hosted push opens Hosted and shows its message.
    @MainActor
    func testPushForTheAccountThatIsNotOpenShowsAndOpensWithoutACachedServerID() async throws {
        let namespace = "inactive-account-push-test-" + UUID().uuidString
        let enrollment = NativeEnrollmentStore(service: namespace)
        let router = NativeNotificationRouter(defaults: try XCTUnwrap(UserDefaults(suiteName: namespace)))
        let ownServer = String(repeating: "a", count: 32)
        let hostedServer = String(repeating: "b", count: 32)
        let binding = "00000000-0000-0000-0000-000000000001"
        var directories: [URL] = []
        defer {
            for directory in directories { try? FileManager.default.removeItem(at: directory) }
            UserDefaults.standard.removePersistentDomain(forName: namespace)
            _ = SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                               kSecAttrService as String: namespace] as CFDictionary)
        }

        func enroll(_ name: String, cachedServer: String?) throws -> NativeEnrollmentRecord {
            let origin = try XCTUnwrap(URL(string: "https://\(name).example"))
            let person = "\(namespace)/\(name)"
            let result = try JSONDecoder().decode(NativeSignInAPI.Result.self, from:
                Data(#"{"person_id":"\#(person)","device_id":"\#(name)-device","duplicate":false}"#.utf8))
            let record = try enrollment.retainSignedInSession(origin: origin, proof: NativeSessionProof(),
                result: result, label: "Phone", attachedLegacy: nil, addingAccount: true)
            let identity = try XCTUnwrap(record.accountIdentity)
            let directory = try NativeRelayLifecycle.v2Directory(for: identity)
            directories.append(directory)
            let cache = ServerModelV2Store(fileURL: directory.appendingPathComponent("server-model-v2.json"))
            if let cachedServer {
                try cache.savePushPrincipal(APIPushPrincipal(serverID: ExactText(cachedServer),
                    personID: identity.personID, deviceID: identity.deviceID))
            }
            try cache.apply([
                .init(rev: 1, kind: "item", data: Data(#"{"item_id":"item","rev":1,"sender":"sender","request_revision":1,"message":{"title":"Cached"},"files":[],"seen":false,"rank":{"key":"a","section":"current"},"chat":{"available":true,"started":true}}"#.utf8)),
                .init(rev: 2, kind: "settings", data: Data(#"{"rev":2,"priority_levels":[],"push":{"state":"ready","revision":2,"environment":"sandbox","binding_id":"\#(binding)"}}"#.utf8))
            ], cursor: 2)
            return record
        }

        let own = try enroll("own", cachedServer: nil)
        let hosted = try enroll("hosted", cachedServer: hostedServer)
        let ownIdentity = try XCTUnwrap(own.accountIdentity)
        let hostedIdentity = try XCTUnwrap(hosted.accountIdentity)
        let launch = NativeAppLaunch(arguments: [], enrollmentStore: enrollment,
            joinStore: NativeGuidedJoinStore(namespace: namespace), notificationRouter: router,
            refreshOperation: { _ in .unavailable })
        await launch.restoreInstallation()
        XCTAssertEqual(try enrollment.load()?.accountIdentity, hostedIdentity)

        func push(to identity: ProfileIdentity, from server: String) throws -> JSONValue {
            try JSONValue.parse(Data(#"{"aps":{"alert":{"title":"Build finished","body":"Ready"},"sound":"default","content-available":1},"attention":{"v":2,"type":"sync","server":"\#(server)","locator":{"v":2,"binding_id":"\#(binding)","person_id":"\#(identity.personID.rawValue)","device_id":"\#(identity.deviceID.rawValue)","item_id":"item","rev":2}}}"#.utf8))
        }

        await NativeRelayLifecycle.shared.deactivate()
        let lifecycle = NativeRelayLifecycle(v2NotificationPermission: NativeNotificationPermission(
            status: { .authorized }, request: { true }, register: {}), enrollment: enrollment)
        let ownPush = try push(to: ownIdentity, from: ownServer)
        let recipient = await lifecycle.pushRecipient(ownPush)
        XCTAssertEqual(recipient, .account(own), "The push belongs to the account it names.")
        let otherServer = await lifecycle.pushRecipient(try push(to: hostedIdentity, from: ownServer))
        XCTAssertEqual(otherServer, .missing, "A cached Server ID that differs still rules the account out.")

        router.pendingV2Tap = ownPush
        await launch.handleNotification(lifecycle: lifecycle)
        XCTAssertEqual(try enrollment.load()?.accountIdentity, ownIdentity)
        XCTAssertEqual(launch.inboxPresentation?.notificationContext.identity, ownIdentity)

        // A push relayed for a self-hosted Server names only the Server. Tapping
        // one for Hosted's Server opens Hosted at its Inbox.
        router.pendingV2Tap = try JSONValue.parse(Data(#"{"attention":{"v":2,"type":"sync","server":"\#(hostedServer)"}}"#.utf8))
        await launch.handleNotification(lifecycle: lifecycle)
        XCTAssertEqual(try enrollment.load()?.accountIdentity, hostedIdentity)
        XCTAssertEqual(launch.notificationNavigation?.opensInbox, true)

        router.pendingV2Tap = ownPush
        await launch.handleNotification(lifecycle: lifecycle)
        XCTAssertEqual(try enrollment.load()?.accountIdentity, ownIdentity)

        // Now Hosted isn't open. Tapping its push opens Hosted and shows that message.
        router.pendingV2Tap = try push(to: hostedIdentity, from: hostedServer)
        await launch.handleNotification(lifecycle: lifecycle)
        XCTAssertEqual(try enrollment.load()?.accountIdentity, hostedIdentity)
        XCTAssertEqual(launch.inboxPresentation?.notificationContext.identity, hostedIdentity)
        XCTAssertEqual(launch.notificationNavigation?.request,
            RequestKey(accountScope: hostedIdentity.personID, senderID: ExactText("sender"), messageID: ExactText("item")))
        await lifecycle.deactivate()
    }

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
    func testTemporarilyUnreadableCredentialsKeepEnrollmentAndRecoverAfterUnlock() async throws {
        for itemClass in [kSecClassGenericPassword, kSecClassKey, kSecClassCertificate, kSecClassIdentity] {
            for status in [errSecInteractionNotAllowed, errSecNotAvailable, errSecDecode] {
                let namespace = "locked-credential-test-" + UUID().uuidString
                let enrollment = NativeEnrollmentStore(service: namespace)
                let join = NativeGuidedJoinStore(namespace: namespace)
                let identities = NativeInstallationIdentityStore(namespace: namespace + ".key.fixture")
                defer {
                    try? identities.retire()
                    _ = SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                                       kSecAttrService as String: namespace] as CFDictionary)
                }
                let identity = try identities.loadOrCreate()
                let record = NativeEnrollmentRecord(host: "relay.example", enrollmentPort: 18444, relayPort: 18443,
                    trustedRootDER: identity.certificateDER, identityLabel: identity.label, deviceID: identity.deviceID,
                    approvalCode: "", statusSecret: "", expiresAt: nil, statusExpiresAt: nil, personID: "person")
                try enrollment.retainAccount(record)
                let keychain = TemporarilyUnreadableKeychain(itemClass: itemClass, status: status)
                let lockedEnrollment = NativeEnrollmentStore(service: namespace, keychainLookup: keychain.lookup)
                let launch = NativeAppLaunch(arguments: [], enrollmentStore: lockedEnrollment, joinStore: join)
                await launch.restoreInstallation()
                XCTAssertEqual(launch.route, .restoring, "A temporary Keychain error must quietly reconnect.")
                XCTAssertTrue(launch.waitingForStoredAccount)
                XCTAssertFalse(launch.accountOpenFailed)
                XCTAssertEqual(try enrollment.load(), record)
                XCTAssertTrue(try join.archivedDepartures().isEmpty)
                await launch.retryAccountOpening()
                XCTAssertEqual(launch.route, .restoring, "A retry before unlock preserves the enrollment.")

                let lifecycle = NativeRelayLifecycle(enrollment: enrollment)
                launch.guidedJoin.connectApproved = { restored in
                    XCTAssertEqual(restored, record)
                    try await launch.activate(lockedEnrollment.material(from: restored), lifecycle: lifecycle)
                    return true
                }
                keychain.unlock()
                if itemClass as String == kSecClassGenericPassword as String {
                    await launch.retryAccountOpening()
                } else {
                    // The protected-data event and foreground loop use this same path.
                    await launch.retryStoredInstallationIfNeeded()
                }
                XCTAssertEqual(launch.route, .inbox)
                XCTAssertEqual(launch.inboxPresentation?.notificationContext.identity, record.accountIdentity)
                XCTAssertEqual(try enrollment.load(), record)
                XCTAssertTrue(try join.archivedDepartures().isEmpty)
                launch.guidedJoin.connectApproved = nil
                await lifecycle.deactivate()
            }
        }
    }

    @MainActor
    func testUnreadableLocalStoreKeepsApprovedDeviceEnrolledAndReconnectsAfterUnlock() async throws {
        let namespace = "locked-store-test-" + UUID().uuidString
        let enrollment = NativeEnrollmentStore(service: namespace)
        let join = NativeGuidedJoinStore(namespace: namespace)
        let identities = NativeInstallationIdentityStore(namespace: namespace + ".key.fixture")
        defer {
            try? identities.retire()
            _ = SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                               kSecAttrService as String: namespace] as CFDictionary)
        }
        let identity = try identities.loadOrCreate()
        let record = NativeEnrollmentRecord(host: "relay.example", enrollmentPort: 18444, relayPort: 18443,
            trustedRootDER: identity.certificateDER, identityLabel: identity.label, deviceID: identity.deviceID,
            approvalCode: "", statusSecret: "", expiresAt: nil, statusExpiresAt: nil, personID: "person")
        try enrollment.retainAccount(record)
        let store = TemporarilyUnreadableStore()
        let launch = NativeAppLaunch(arguments: [], enrollmentStore: enrollment, joinStore: join,
            accountPersistence: { try store.open() })
        await launch.restoreInstallation()
        XCTAssertEqual(launch.route, .restoring, "An approved phone must not be offered sign-in.")
        XCTAssertTrue(launch.waitingForStoredAccount)
        XCTAssertEqual(try enrollment.load(), record)
        // The protected-data event and foreground loop use this same path.
        await launch.retryStoredInstallationIfNeeded()
        XCTAssertEqual(launch.route, .restoring, "A retry before unlock preserves the enrollment.")

        let lifecycle = NativeRelayLifecycle(enrollment: enrollment)
        launch.guidedJoin.connectApproved = { restored in
            XCTAssertEqual(restored, record)
            XCTAssertEqual(launch.route, .restoring, "Opening the account must not show sign-in.")
            try await launch.activate(enrollment.material(from: restored), lifecycle: lifecycle)
            return true
        }
        store.unlock()
        // A scene task can be cancelled while reopening the account. The
        // selected activation still owns reopening until it is superseded.
        let retry = Task { @MainActor in await launch.retryStoredInstallationIfNeeded() }
        retry.cancel()
        await retry.value
        XCTAssertEqual(launch.route, .inbox)
        XCTAssertEqual(launch.inboxPresentation?.notificationContext.identity, record.accountIdentity)
        XCTAssertFalse(launch.waitingForStoredAccount)
        XCTAssertEqual(try enrollment.load(), record)
        launch.guidedJoin.connectApproved = nil
        await lifecycle.deactivate()
    }

    @MainActor
    func testKnownRevokedCredentialStillRequiresSignInWhileKeychainIsLocked() async throws {
        let namespace = "revoked-locked-test-" + UUID().uuidString
        let enrollment = NativeEnrollmentStore(service: namespace)
        defer { _ = SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                                  kSecAttrService as String: namespace] as CFDictionary) }
        var record = NativeEnrollmentRecord(host: "relay.example", enrollmentPort: 18444, relayPort: 18443,
            trustedRootDER: Data([1]), identityLabel: "missing", deviceID: "device",
            approvalCode: "", statusSecret: "", expiresAt: nil, statusExpiresAt: nil, personID: "person")
        record.v2Revoked = true
        try enrollment.retainAccount(record)
        let keychain = TemporarilyUnreadableKeychain(itemClass: kSecClassIdentity, status: errSecInteractionNotAllowed)
        let launch = NativeAppLaunch(arguments: [],
            enrollmentStore: NativeEnrollmentStore(service: namespace, keychainLookup: keychain.lookup),
            joinStore: NativeGuidedJoinStore(namespace: namespace))
        await launch.restoreInstallation()
        XCTAssertEqual(launch.route, .signIn)
        guard case .reenrolmentRequired = launch.state else { return XCTFail("Expected revoked recovery.") }
        XCTAssertFalse(launch.accountOpenFailed)
    }

    func testSigningInAgainAsTheSavedAccountWorksAndAnotherPersonIsStillRefused() throws {
        let origin = try XCTUnwrap(URL(string: "https://session.example"))
        func result(person: String, device: String, oldDevice: String = "unknown") throws -> NativeSignInAPI.Result {
            try JSONDecoder().decode(NativeSignInAPI.Result.self, from: Data(
                "{\"person_id\":\"\(person)\",\"device_id\":\"\(device)\",\"duplicate\":false,\"old_device\":\"\(oldDevice)\"}".utf8))
        }
        func signIn(_ store: NativeEnrollmentStore, _ result: NativeSignInAPI.Result,
                    attachedLegacy: NativeEnrollmentRecord? = nil) throws -> NativeEnrollmentRecord {
            try store.retainSignedInSession(origin: origin, proof: NativeSessionProof(), result: result,
                                            label: "Phone", attachedLegacy: attachedLegacy)
        }
        // An invitation-approved phone, as in the report, and a signed-in one.
        let approved = NativeEnrollmentRecord(host: "session.example", enrollmentPort: 18444, relayPort: 18443,
            trustedRootDER: Data([1]), identityLabel: "certificate", deviceID: "device",
            approvalCode: "", statusSecret: "", expiresAt: nil, statusExpiresAt: nil, personID: "person")
        for savesApprovedDevice in [true, false] {
            let namespace = "sign-in-again-test-" + UUID().uuidString
            let store = NativeEnrollmentStore(service: namespace)
            defer { _ = SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                                      kSecAttrService as String: namespace] as CFDictionary) }
            let saved: NativeEnrollmentRecord
            if savesApprovedDevice {
                try store.retainAccount(approved)
                saved = approved
            } else {
                saved = try signIn(store, result(person: "person", device: "device"))
            }

            XCTAssertThrowsError(try signIn(store, result(person: "another-person", device: "another-device")))
            XCTAssertEqual(try store.accounts(), [saved])

            // A new device from the server is kept beside the saved account,
            // so the earlier sign-in and what it saved stay reachable.
            let again = try signIn(store, result(person: "person", device: "new-device"))
            XCTAssertEqual(try store.accounts(), [saved, again])
            XCTAssertEqual(try store.load(), again)
        }

        // A server that attaches the session to the approved device keeps one account.
        let namespace = "sign-in-again-test-" + UUID().uuidString
        let store = NativeEnrollmentStore(service: namespace)
        defer { _ = SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                                  kSecAttrService as String: namespace] as CFDictionary) }
        try store.retainAccount(approved)
        let attached = try signIn(store, result(person: "person", device: "device", oldDevice: "attached"),
                                  attachedLegacy: approved)
        XCTAssertEqual(attached.accountIdentity, approved.accountIdentity)
        XCTAssertEqual(try store.accounts(), [attached])
        XCTAssertEqual(try store.load(), attached)
    }

    @MainActor
    func testSigningInAgainAsTheSavedAccountLeavesOneEntryAndRemovesTheEarlierDevice() async throws {
        // An invitation-approved phone, as in the report, and a signed-in one.
        for savesApprovedDevice in [true, false] {
            try await signInAgainWithNewDevice(savesApprovedDevice: savesApprovedDevice, oldDevice: "unknown")
        }
    }

    @MainActor
    func testServerReportingTheEarlierDeviceRemovedLeavesNoEntryThatOpensToSignIn() async throws {
        try await signInAgainWithNewDevice(savesApprovedDevice: true, oldDevice: "removed")
    }

    /// Signs in again as the saved account at the same server, which answers
    /// with a new device, and checks that the person is left with one entry.
    @MainActor
    private func signInAgainWithNewDevice(savesApprovedDevice: Bool, oldDevice: String) async throws {
        let namespace = "sign-in-again-" + UUID().uuidString
        let origin = try XCTUnwrap(URL(string: "https://sign-in-again.example"))
        let enrollment = NativeEnrollmentStore(service: namespace)
        let join = NativeGuidedJoinStore(namespace: namespace)
        defer { _ = SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                                  kSecAttrService as String: namespace] as CFDictionary) }
        func result(person: String, device: String) throws -> NativeSignInAPI.Result {
            try JSONDecoder().decode(NativeSignInAPI.Result.self, from: Data(
                "{\"person_id\":\"\(person)\",\"device_id\":\"\(device)\",\"duplicate\":false}".utf8))
        }
        let saved: NativeEnrollmentRecord
        if savesApprovedDevice {
            saved = NativeEnrollmentRecord(host: "sign-in-again.example", enrollmentPort: 18444, relayPort: 18443,
                trustedRootDER: Data([1]), identityLabel: "certificate", deviceID: "earlier-device",
                approvalCode: "", statusSecret: "", expiresAt: nil, statusExpiresAt: nil, personID: "person")
            try enrollment.retainAccount(saved)
        } else {
            saved = try enrollment.retainSignedInSession(origin: origin, proof: NativeSessionProof(),
                result: result(person: "person", device: "earlier-device"), label: "Phone", attachedLegacy: nil)
        }
        // Another person's account on the same server is not touched.
        let other = try enrollment.retainSignedInSession(origin: origin, proof: NativeSessionProof(),
            result: result(person: "another-person", device: "other-device"), label: "Phone",
            attachedLegacy: nil, addingAccount: true)
        try enrollment.selectAccount(XCTUnwrap(saved.accountIdentity))

        // The earlier entry has a queued reply and a draft that was never sent.
        let earlierIdentity = try XCTUnwrap(saved.accountIdentity)
        let newIdentity = ProfileIdentity(trustedRelayAuthority: ExactText(origin.absoluteString),
            personID: ExactText("person"), deviceID: ExactText("new-device"))
        let directories = try [earlierIdentity, newIdentity].map { try NativeRelayLifecycle.v2Directory(for: $0) }
        defer { for directory in directories { try? FileManager.default.removeItem(at: directory) } }
        let queues = directories.map { FileOutboxPersistence(url: $0.appendingPathComponent("outbox-v2.json")) }
        let entry = try Self.queuedReply("Queued before signing in again")
        try queues[0].save([entry])
        let persistence = MemoryPendingActionPersistence()
        let earlierContext = ProfileContext(identity: earlierIdentity, transportMode: .relay)
        let earlierStore = try ClientRepository(context: earlierContext, persistence: persistence)
        let model = ServerModelV2Store(fileURL: nil)
        let item = #"{"item_id":"item","rev":1,"sender":"sender","request_revision":1,"message":{"title":"Question","answer_ui":{"schema":"attention-client.actions/1","actions":[{"id":"reply","label":"Reply","kind":"text"}]}},"files":[],"seen":false,"rank":{"key":"a","section":"current"},"chat":{"available":true,"started":true}}"#
        try model.apply([ServerModelV2Store.Change(rev: 1, kind: "item", data: Data(item.utf8))], cursor: 1)
        try earlierStore.restoreCachedServerState(
            ServerModelV2Projection.cachedState(model.snapshot, identity: earlierIdentity), context: earlierContext)
        let key = RequestKey(accountScope: earlierIdentity.personID, senderID: ExactText("sender"),
                             messageID: ExactText("item"))
        try earlierStore.saveConversationDraft(ConversationDraft(binding: ConversationBinding(request: key, revision: 1),
            text: ExactText("Draft before signing in again")), context: earlierContext)

        let server = SignInAgainServer(result: Data(
            "{\"person_id\":\"person\",\"device_id\":\"new-device\",\"duplicate\":false,\"old_device\":\"\(oldDevice)\"}".utf8))
        let launch = NativeAppLaunch(arguments: [], enrollmentStore: enrollment, joinStore: join,
            initialState: .enrollmentRequired, accountPersistence: { persistence },
            archivedPersistence: { persistence }, signInTransport: { _, bearer in server.connection(bearer: bearer) })
        let pending = try await launch.beginSharedSignIn(origin: origin, rememberMethod: false,
                                                         allowsLegacyRecovery: true)
        try await launch.finishSharedSignIn(pending)
        await NativeRelayLifecycle.shared.deactivate()

        // One entry for the person: the new sign-in.
        XCTAssertEqual(Set(try enrollment.accounts().map(\.deviceID)), ["new-device", "other-device"])
        XCTAssertEqual(launch.signedInAccounts.filter { $0.personID == "person" }.map(\.deviceID), ["new-device"])
        XCTAssertEqual(try enrollment.load()?.deviceID, "new-device")
        XCTAssertEqual(launch.inboxPresentation?.notificationContext.identity, newIdentity)
        XCTAssertTrue(try enrollment.accounts().contains(other))
        // The earlier device is removed on the server, so it is sent no more
        // notifications. A device the server already removed is left alone.
        XCTAssertEqual(server.removedDevices, oldDevice == "removed" ? [] : ["earlier-device"])
        XCTAssertTrue(server.removalBearers.allSatisfy { $0 != nil }, "Removal uses the new sign-in.")
        // What the earlier entry held is not lost: its queued reply moves to
        // the new sign-in and its draft stays readable from the signed-out entry.
        XCTAssertTrue(try queues[0].load().isEmpty)
        XCTAssertEqual(try queues[1].load().map(\.id), [entry.id])
        let archive = try XCTUnwrap(join.archivedDepartures().first { $0.record.deviceID == "earlier-device" })
        XCTAssertTrue(try launch.recoveredUnsentText(for: archive).contains(ExactText("Draft before signing in again")))

        // Reopening the app opens the new sign-in, with no earlier entry
        // left to open to sign-in.
        let relaunched = NativeAppLaunch(arguments: [], enrollmentStore: enrollment, joinStore: join,
            accountPersistence: { persistence }, archivedPersistence: { persistence })
        await relaunched.restoreInstallation()
        XCTAssertEqual(relaunched.route, .inbox)
        XCTAssertEqual(relaunched.inboxPresentation?.notificationContext.identity, newIdentity)
        XCTAssertEqual(relaunched.signedInAccounts.filter { $0.personID == "person" }.count, 1)
        await NativeRelayLifecycle.shared.deactivate()
    }

    private static func queuedReply(_ text: String) throws -> OutboxEntry {
        let body = try JSONSerialization.data(withJSONObject: ["text": text])
        let encoded: [String: Any] = ["idempotencyKey": UUID().uuidString, "target": "item:question",
            "operation": "reply", "write": ["method": "POST", "path": "/v2/items/question/replies",
                "body": body.base64EncodedString(), "contentType": "application/json"],
            "createdAt": Date().timeIntervalSinceReferenceDate, "outcomeUnknown": false, "attempts": 0]
        return try JSONDecoder().decode(OutboxEntry.self, from: JSONSerialization.data(withJSONObject: encoded))
    }

    @MainActor
    func testApprovedDeviceReconnectsInsteadOfSigningInAfterLocalOrTransientLaunchErrors() async throws {
        let failures: [(String, any Error)] = [
            ("device key unreadable while locked", NativeEnrollmentError.credentialUnavailable),
            ("another local file unreadable", CocoaError(.fileReadNoPermission)),
            ("server unreachable", URLError(.notConnectedToInternet)),
            ("server temporarily failing", APIError(status: 503, token: .retryLater, retryable: true, requestID: nil)),
            ("saved account changed while opening", NativeJoinError.superseded)
        ]
        for (name, failure) in failures {
            try await openApprovedDevice(failingFirstWith: failure) { launch, record in
                XCTAssertEqual(launch.route, .restoring, "\(name): an approved phone must not be offered sign-in.")
                XCTAssertTrue(launch.waitingForStoredAccount, name)
                // The unlock event, foreground loop and Retry use this path.
                await launch.retryStoredInstallationIfNeeded()
                XCTAssertEqual(launch.route, .inbox, name)
                XCTAssertEqual(launch.inboxPresentation?.notificationContext.identity, record.accountIdentity, name)
                XCTAssertFalse(launch.waitingForStoredAccount, name)
            }
        }
    }

    @MainActor
    func testApprovedDeviceRefusedOrPermanentlyBrokenStillGoesToSignIn() async throws {
        let failures: [(String, any Error)] = [
            ("server refuses the device", APIError(status: 401, token: .unauthorized, retryable: false, requestID: nil)),
            ("device key missing or mismatched", NativeEnrollmentError.invalidIdentity),
            ("server rejects the request", APIError(status: 400, token: .invalidField, retryable: false, requestID: nil)),
            ("server identity can't be verified", URLError(.serverCertificateUntrusted))
        ]
        for (name, failure) in failures {
            try await openApprovedDevice(failingFirstWith: failure) { launch, _ in
                XCTAssertEqual(launch.route, .signIn, name)
                XCTAssertFalse(launch.waitingForStoredAccount, name)
            }
        }
    }

    @MainActor
    func testSigningInAgainFromAHostedLinkWhileTheEarlierEntryIsOpenLeavesOneEntry() async throws {
        let namespace = "hosted-sign-in-again-" + UUID().uuidString
        let origin = try XCTUnwrap(URL(string: "https://hosted-recovery.example"))
        let enrollment = NativeEnrollmentStore(service: namespace)
        let join = NativeGuidedJoinStore(namespace: namespace)
        defer { _ = SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                                  kSecAttrService as String: namespace] as CFDictionary) }
        let earlierResult = try JSONDecoder().decode(NativeSignInAPI.Result.self, from:
            Data("{\"person_id\":\"\(namespace)\",\"device_id\":\"earlier-device\",\"duplicate\":false}".utf8))
        let earlier = try enrollment.retainSignedInSession(origin: origin, proof: NativeSessionProof(),
            result: earlierResult, label: "Phone", attachedLegacy: nil)
        let identities = try [earlier.accountIdentity, ProfileIdentity(
            trustedRelayAuthority: ExactText(origin.absoluteString), personID: ExactText(namespace),
            deviceID: ExactText("new-device"))].map { try XCTUnwrap($0) }
        let directories = try identities.map { try NativeRelayLifecycle.v2Directory(for: $0) }
        defer { for directory in directories { try? FileManager.default.removeItem(at: directory) } }
        let persistence = MemoryPendingActionPersistence()
        let server = SignInAgainServer(result: Data())
        let launch = NativeAppLaunch(arguments: [], enrollmentStore: enrollment, joinStore: join,
            accountPersistence: { persistence }, archivedPersistence: { persistence },
            signInTransport: { _, bearer in server.connection(bearer: bearer) })
        await launch.restoreInstallation()
        let open = try XCTUnwrap(launch.inboxPresentation)
        XCTAssertEqual(open.notificationContext.identity, identities[0])

        let session = try await NativeSignInAPI(transport: HostedRecoveryExchange(personID: namespace))
            .redeemHostedLink(NativeHostedSignInLink(url: XCTUnwrap(URL(string:
                "harklight://hosted-signin?server=https%3A%2F%2Fhosted-recovery.example&token=setup-fixture"))),
                label: "Phone")
        try await launch.acceptHostedSignIn(origin: origin, session: session)
        await NativeRelayLifecycle.shared.deactivate()

        XCTAssertEqual(try enrollment.accounts().map(\.deviceID), ["new-device"])
        XCTAssertEqual(server.removedDevices, ["earlier-device"])
        XCTAssertTrue(open.isReadOnly, "The earlier entry's open Inbox stops taking new input.")
        XCTAssertEqual(launch.inboxPresentation?.notificationContext.identity, identities[1])
        XCTAssertNotNil(try join.archivedDepartures().first { $0.record.deviceID == "earlier-device" })
    }

    /// Launches with a saved invitation-approved account whose first opening
    /// fails, then hands the launch to `check`.
    @MainActor
    private func openApprovedDevice(failingFirstWith failure: any Error,
                                    check: (NativeAppLaunch, NativeEnrollmentRecord) async throws -> Void) async throws {
        let namespace = "approved-launch-error-" + UUID().uuidString
        let enrollment = NativeEnrollmentStore(service: namespace)
        let identities = NativeInstallationIdentityStore(namespace: namespace + ".key.fixture")
        defer {
            try? identities.retire()
            _ = SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                               kSecAttrService as String: namespace] as CFDictionary)
        }
        let identity = try identities.loadOrCreate()
        let record = NativeEnrollmentRecord(host: "relay.example", enrollmentPort: 18444, relayPort: 18443,
            trustedRootDER: identity.certificateDER, identityLabel: identity.label, deviceID: identity.deviceID,
            approvalCode: "", statusSecret: "", expiresAt: nil, statusExpiresAt: nil, personID: "person")
        try enrollment.retainAccount(record)
        let persistence = MemoryPendingActionPersistence()
        // A file error fails the real account opening; other failures come
        // from the connection step that follows reading the saved account.
        let failsFileOpening = failure is CocoaError
        let attempts = AttemptCounter()
        let launch = NativeAppLaunch(arguments: [], enrollmentStore: enrollment,
            joinStore: NativeGuidedJoinStore(namespace: namespace),
            accountPersistence: {
                if failsFileOpening, attempts.next() == 1 { throw failure }
                return persistence
            })
        let lifecycle = NativeRelayLifecycle(enrollment: enrollment)
        var connections = 0
        launch.guidedJoin.connectApproved = { restored in
            connections += 1
            if !failsFileOpening, connections == 1 { throw failure }
            try await launch.activate(enrollment.material(from: restored), lifecycle: lifecycle)
            return true
        }
        await launch.restoreInstallation()
        XCTAssertEqual(try enrollment.load(), record, "The saved account is kept either way.")
        try await check(launch, record)
        launch.guidedJoin.connectApproved = nil
        await lifecycle.deactivate()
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
    func testAccountSwitchKeepsSeenAndDraftsInTheirOriginalProfile() throws {
        let namespace = "account-seen-test-" + UUID().uuidString
        let enrollment = NativeEnrollmentStore(service: namespace)
        defer { _ = SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                                  kSecAttrService as String: namespace] as CFDictionary) }
        func account(_ name: String) -> NativeEnrollmentRecord {
            NativeEnrollmentRecord(host: "relay.example", enrollmentPort: 18444, relayPort: 18443,
                trustedRootDER: Data([1]), identityLabel: name, deviceID: UUID().uuidString,
                approvalCode: "TEST", statusSecret: "test", expiresAt: nil, statusExpiresAt: nil, personID: name)
        }
        let first = account("first")
        let second = account("second")
        try enrollment.retainAccount(first)
        try enrollment.retainAccount(second)
        let persistence = MemoryPendingActionPersistence()

        func selectedStore(_ account: NativeEnrollmentRecord, seen: Bool = false) throws
            -> (LivePresentationStore, RequestKey, RequestKey) {
            try enrollment.selectAccount(XCTUnwrap(account.accountIdentity))
            let selected = try XCTUnwrap(enrollment.load())
            let identity = try XCTUnwrap(selected.accountIdentity)
            XCTAssertEqual(identity, account.accountIdentity)
            let context = ProfileContext(identity: identity, transportMode: .relay)
            let repository = try ClientRepository(context: context, persistence: persistence)
            let model = ServerModelV2Store(fileURL: nil)
            let fyi = #"{"item_id":"bulletin","rev":1,"sender":"sender","request_revision":1,"message":{"message_type":"fyi","title":"Bulletin"},"files":[],"seen":\#(seen),"rank":{"key":"a","section":"current"},"chat":{"started":false}}"#
            let question = #"{"item_id":"question","rev":2,"sender":"sender","request_revision":1,"message":{"title":"Question","answer_ui":{"schema":"attention-client.actions/1","actions":[{"id":"reply","label":"Reply","kind":"text"}]}},"files":[],"seen":false,"rank":{"key":"b","section":"current"},"chat":{"started":false}}"#
            try model.apply([.init(rev: 1, kind: "item", data: Data(fyi.utf8)),
                             .init(rev: 2, kind: "item", data: Data(question.utf8))], cursor: 2)
            try repository.restoreCachedServerState(
                ServerModelV2Projection.cachedState(model.snapshot, identity: identity), context: context)
            let fyiKey = RequestKey(accountScope: identity.personID, senderID: ExactText("sender"),
                                    messageID: ExactText("bulletin"))
            let draftKey = RequestKey(accountScope: identity.personID, senderID: ExactText("sender"),
                                      messageID: ExactText("question"))
            return (try LivePresentationStore(store: repository, context: context), fyiKey, draftKey)
        }

        let (firstStore, firstFYI, firstDraft) = try selectedStore(first)
        firstStore.updateCompatibilityText("First account draft", action: ExactText("reply"), for: firstDraft)
        XCTAssertTrue(firstStore.flushPendingDrafts())
        XCTAssertTrue(firstStore.markFYISeen(firstFYI, requestRevision: 1))
        let explicit = try XCTUnwrap(firstStore.fyiTestSnapshot().pendingMessageOpens.first)

        let (secondStore, secondFYI, secondDraft) = try selectedStore(second)
        secondStore.navigateMessage(from: nil, to: secondFYI)
        XCTAssertTrue(try XCTUnwrap(secondStore.inboxRow(for: secondFYI)).isUnseenFYI)
        XCTAssertTrue(try secondStore.fyiTestSnapshot().pendingMessageOpens.isEmpty)
        XCTAssertEqual(secondStore.draft(for: secondDraft)?.textContents, [])

        let (reopened, reopenedFYI, reopenedDraft) = try selectedStore(first, seen: true)
        XCTAssertEqual(try reopened.fyiTestSnapshot().pendingMessageOpens, [explicit])
        XCTAssertTrue(try XCTUnwrap(reopened.inboxRow(for: reopenedFYI)).isRepliedFYI)
        XCTAssertEqual(reopened.draft(for: reopenedDraft)?.textContents, [ExactText("First account draft")])
    }

    @MainActor
    func testLocalAccountDeletionRemovesOnlySelectedPersistenceAndArchive() async throws {
        let namespace = "local-account-delete-" + UUID().uuidString
        let enrollment = NativeEnrollmentStore(service: namespace)
        let join = NativeGuidedJoinStore(namespace: namespace)
        let persistence = MemoryPendingActionPersistence()
        defer {
            SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                           kSecAttrService as String: namespace] as CFDictionary)
        }

        func account(_ name: String) -> NativeEnrollmentRecord {
            NativeEnrollmentRecord(host: name + ".example", enrollmentPort: 443, relayPort: 443,
                trustedRootDER: Data(), identityLabel: "", deviceID: namespace + name,
                approvalCode: "", statusSecret: "", expiresAt: nil, statusExpiresAt: nil, personID: name)
        }

        let kept = account("kept")
        let deleted = account("deleted")
        var deletedArchive = account("deleted-archive")
        deletedArchive.v2Revoked = true
        let keptID = try XCTUnwrap(kept.accountIdentity)
        let deletedID = try XCTUnwrap(deleted.accountIdentity)
        let archiveID = try XCTUnwrap(deletedArchive.accountIdentity)
        let saved = Data("test storage".utf8)
        for identity in [keptID, deletedID, archiveID] {
            try persistence.commit(saved, identity: identity)
        }
        try enrollment.retainAccount(kept)
        try enrollment.retainAccount(deletedArchive)
        let archive = try join.archiveRevokedInstallation(deletedArchive, stagedText: [ExactText("Archive draft")],
                                                          clearActive: true, v2SignOut: true)
        try enrollment.retainAccount(deleted)
        let launch = NativeAppLaunch(arguments: [], enrollmentStore: enrollment, joinStore: join,
                                     archivedPersistence: { persistence }, signInTransport: { _, _ in
            XCTFail("Removing local records must not open a Server connection.")
            throw URLError(.unsupportedURL)
        })
        try await launch.deleteLocalAccount(deleted, archives: [archive])

        XCTAssertEqual(try enrollment.accounts().map(\.accountIdentity), [keptID])
        XCTAssertEqual(try enrollment.load()?.accountIdentity, keptID)
        XCTAssertEqual(try persistence.load(identity: keptID), saved)
        XCTAssertNil(try persistence.load(identity: deletedID))
        XCTAssertNil(try persistence.load(identity: archiveID))
        XCTAssertTrue(try join.archivedDepartures().isEmpty)
    }

    @MainActor
    func testDeletingSignedInAccountRetriesOnlyItsPushRemovalBeforeDiscardingLocalData() async throws {
        let namespace = "local-push-delete-" + UUID().uuidString
        let enrollment = NativeEnrollmentStore(service: namespace)
        let join = NativeGuidedJoinStore(namespace: namespace)
        let persistence = MemoryPendingActionPersistence()
        defer {
            SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                           kSecAttrService as String: namespace] as CFDictionary)
        }

        let origin = try XCTUnwrap(URL(string: "https://fixture.example"))
        let proof = try NativeSessionProof()
        var deleted = NativeEnrollmentRecord(host: "fixture.example", enrollmentPort: 443, relayPort: 443,
            trustedRootDER: Data(), identityLabel: "", deviceID: namespace + "-deleted",
            approvalCode: "", statusSecret: "", expiresAt: nil, statusExpiresAt: nil, personID: "deleted")
        deleted.sessionMigration = .active(origin: origin, proof: proof)
        var kept = NativeEnrollmentRecord(host: "fixture.example", enrollmentPort: 443, relayPort: 443,
            trustedRootDER: Data(), identityLabel: "", deviceID: namespace + "-kept",
            approvalCode: "", statusSecret: "", expiresAt: nil, statusExpiresAt: nil, personID: "kept")
        kept.sessionMigration = .active(origin: origin, proof: try NativeSessionProof())
        let deletedID = try XCTUnwrap(deleted.accountIdentity)
        let keptID = try XCTUnwrap(kept.accountIdentity)
        let saved = Data("test storage".utf8)
        try persistence.commit(saved, identity: deletedID)
        try persistence.commit(saved, identity: keptID)
        try enrollment.retainAccount(deleted)
        try enrollment.retainAccount(kept)

        let push = LocalAccountPushRemovalTransport()
        let launch = NativeAppLaunch(arguments: [], enrollmentStore: enrollment, joinStore: join,
            archivedPersistence: { persistence }, signInTransport: { requestedOrigin, bearer in
                XCTAssertEqual(requestedOrigin, origin)
                XCTAssertEqual(bearer, proof.bearer)
                return push
            })
        do {
            try await launch.deleteLocalAccount(deleted, archives: [])
            XCTFail("An unconfirmed push removal must preserve the signed-in account.")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .notConnectedToInternet)
        }
        let pending = try XCTUnwrap(enrollment.accounts().first(where: { $0.accountIdentity == deletedID }))
        let removal = try XCTUnwrap(pending.v2PushRegistration?.removalID)
        XCTAssertEqual(try persistence.load(identity: deletedID), saved)
        XCTAssertEqual(try enrollment.load()?.accountIdentity, keptID)

        try await launch.deleteLocalAccount(deleted, archives: [])
        let requests = await push.requests
        XCTAssertEqual(requests.map(\.method), [.delete, .delete])
        XCTAssertEqual(requests.map(\.path), ["/v2/devices/me/push", "/v2/devices/me/push"])
        XCTAssertEqual(requests.map(\.idempotencyKey), [removal, removal])
        XCTAssertEqual(try enrollment.accounts().map(\.accountIdentity), [keptID])
        XCTAssertNil(try persistence.load(identity: deletedID))
        XCTAssertEqual(try persistence.load(identity: keptID), saved)
    }

    @MainActor
    func testUnsentPromptsUsePersistedRecencyAndStayInTheirAccount() throws {
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("first.example"),
                                       personID: ExactText("person"), deviceID: ExactText("phone"))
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
        XCTAssertTrue(try store.unsentConversationPrompts(context: context).isEmpty)
        for index in 1...7 {
            try store.saveConversationDraft(ConversationDraft(binding: binding, text: ExactText("Prompt \(index)")),
                                            context: context)
            _ = try store.queueChatMessage(binding, context: context)
        }

        let reopened = try ClientRepository(context: context, persistence: persistence)
        let prompts = try reopened.unsentConversationPrompts(context: context)
        XCTAssertEqual(prompts.map(\.text.rawValue), (1...7).reversed().map { "Prompt \($0)" })
        XCTAssertEqual(prompts.prefix(5).map(\.text.rawValue), (3...7).reversed().map { "Prompt \($0)" })
        XCTAssertTrue(prompts.allSatisfy { $0.binding == binding && $0.timestamp != nil })

        let other = ProfileContext(identity: ProfileIdentity(trustedRelayAuthority: ExactText("other.example"),
            personID: identity.personID, deviceID: identity.deviceID), transportMode: .relay)
        XCTAssertThrowsError(try reopened.unsentConversationPrompts(context: other))
        let otherStore = try ClientRepository(context: other, persistence: persistence)
        XCTAssertTrue(try otherStore.unsentConversationPrompts(context: other).isEmpty)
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

private actor LocalAccountPushRemovalTransport: ClientAPITransport {
    private(set) var requests: [APIRequest] = []

    func send(_ request: APIRequest) async throws -> APIResponse {
        requests.append(request)
        if requests.count == 1 { throw URLError(.notConnectedToInternet) }
        return APIResponse(status: 200, requestID: "test",
            body: Data(#"{"rev":2,"settings":{"rev":2,"priority_levels":[],"push":{"state":"canceled","revision":2}}}"#.utf8))
    }

    nonisolated func changeFeed(after: Rev) -> AsyncThrowingStream<FeedEvent, any Error> {
        AsyncThrowingStream { $0.finish() }
    }

    func changeBatch(after: Rev) async throws -> FeedBatch { throw URLError(.unsupportedURL) }
}

private struct HostedRecoveryExchange: ClientAPITransport {
    let personID: String
    func send(_ request: APIRequest) async throws -> APIResponse {
        guard request.path == "/v2/auth/sign-in" else { throw URLError(.unsupportedURL) }
        let fields: [String: Any] = ["person_id": personID, "device_id": "new-device",
            "duplicate": false, "method": "link_token", "display_name": "Recovered account", "email": ""]
        return APIResponse(status: 200, requestID: nil, body: try JSONSerialization.data(withJSONObject: fields))
    }
    func changeFeed(after: Rev) -> AsyncThrowingStream<FeedEvent, any Error> {
        AsyncThrowingStream { $0.finish() }
    }
    func changeBatch(after: Rev) async throws -> FeedBatch { throw URLError(.unsupportedURL) }
}

/// A server that signs the saved account in again with a new device.
private final class SignInAgainServer: @unchecked Sendable {
    private let lock = NSLock()
    private let result: Data
    private var removed: [(String, String?)] = []

    init(result: Data) { self.result = result }

    var removedDevices: [String] { lock.withLock { removed.map(\.0) } }
    var removalBearers: [String?] { lock.withLock { removed.map(\.1) } }

    func connection(bearer: String?) -> any ClientAPITransport { Connection(server: self, bearer: bearer) }

    fileprivate func answer(_ request: APIRequest, bearer: String?) throws -> APIResponse {
        func json(_ object: Any) throws -> APIResponse {
            APIResponse(status: 200, requestID: nil, body: try JSONSerialization.data(withJSONObject: object))
        }
        switch (request.method, request.path) {
        case (.post, "/v2/auth/transactions"): return try json(["transaction": "transaction"])
        case (.post, "/v2/auth/sign-in"): return APIResponse(status: 200, requestID: nil, body: result)
        case (.get, "/v2/devices/known"): return try json(["known": true])
        case (.delete, let path) where path.hasPrefix("/v2/devices/"):
            let device = String(path.dropFirst("/v2/devices/".count))
            lock.withLock { removed.append((device, bearer)) }
            return APIResponse(status: 204, requestID: nil, body: Data())
        default: throw URLError(.unsupportedURL)
        }
    }

    private struct Connection: ClientAPITransport {
        let server: SignInAgainServer
        let bearer: String?
        func send(_ request: APIRequest) async throws -> APIResponse { try server.answer(request, bearer: bearer) }
        func changeFeed(after: Rev) -> AsyncThrowingStream<FeedEvent, any Error> {
            AsyncThrowingStream { $0.finish() }
        }
        func changeBatch(after: Rev) async throws -> FeedBatch { throw URLError(.unsupportedURL) }
    }
}

private final class AttemptCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int { lock.withLock { count += 1; return count } }
}

/// Returns the OS status seen while protected Keychain data is unavailable,
/// then reads the same real fixture identity after unlock.
/// Fails the way the protected unsent-actions file does while the phone is locked.
private final class TemporarilyUnreadableStore: @unchecked Sendable {
    private let lock = NSLock()
    private let persistence = MemoryPendingActionPersistence()
    private var isLocked = true

    func unlock() { lock.withLock { isLocked = false } }

    func open() throws -> any PendingActionPersistence {
        if lock.withLock({ isLocked }) {
            throw AttentionStoreError.persistence("The file is protected while the phone is locked.")
        }
        return persistence
    }
}

private final class TemporarilyUnreadableKeychain: @unchecked Sendable {
    private let lock = NSLock()
    private let itemClass: CFString
    private let status: OSStatus
    private var isLocked = true

    init(itemClass: CFString, status: OSStatus) {
        self.itemClass = itemClass
        self.status = status
    }

    func unlock() { lock.withLock { isLocked = false } }

    func lookup(_ query: CFDictionary, _ result: UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus {
        let fields = query as NSDictionary
        if lock.withLock({ isLocked }), fields[kSecReturnAttributes] as? Bool != true,
           fields[kSecClass] as? String == itemClass as String {
            return status
        }
        return SecItemCopyMatching(query, result)
    }
}
