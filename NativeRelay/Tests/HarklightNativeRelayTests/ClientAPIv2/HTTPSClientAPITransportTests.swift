import AttentionDomain
import CryptoKit
import Foundation
@testable import HarklightNativeRelay
import XCTest

/// Answers requests from a per-test script, delivering bodies in chunks the
/// way a network does.
private final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    struct Reply {
        var status: Int
        var headers: [String: String] = [:]
        var chunks: [Data]
        var staysOpen = false
    }

    nonisolated(unsafe) static var handler: ((URLRequest) -> Reply)?
    nonisolated(unsafe) static var seen: [URLRequest] = []
    static let lock = NSLock()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let reply: Reply? = Self.lock.withLock {
            Self.seen.append(request)
            return Self.handler?(request)
        }
        guard let reply, let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/2",
                                             headerFields: reply.headers) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for chunk in reply.chunks { client?.urlProtocol(self, didLoad: chunk) }
        if !reply.staysOpen { client?.urlProtocolDidFinishLoading(self) }
    }

    override func stopLoading() {}
}

/// Holds a focus write after the access check and before HTTPS admission.
/// Cancellation deliberately cannot release it: teardown must return while held.
private final class EnteringFocusTransport: ClientAPITransport, @unchecked Sendable {
    let resume = AsyncGate()
    private let https: HTTPSClientAPITransport
    private let entered: XCTestExpectation
    private let finished: XCTestExpectation
    private let lock = NSLock()
    private var outcome: (request: APIRequest?, cancelled: Bool, finished: Bool) = (nil, false, false)

    init(https: HTTPSClientAPITransport, entered: XCTestExpectation, finished: XCTestExpectation) {
        self.https = https
        self.entered = entered
        self.finished = finished
    }

    var result: (request: APIRequest?, cancelled: Bool, finished: Bool) { lock.withLock { outcome } }

    func send(_ request: APIRequest) async throws -> APIResponse {
        lock.withLock { outcome.request = request }
        entered.fulfill()
        await resume.wait()
        defer {
            lock.withLock { outcome.finished = true }
            finished.fulfill()
        }
        do { return try await https.send(request) }
        catch {
            lock.withLock { outcome.cancelled = error is CancellationError }
            throw error
        }
    }

    func close() { https.close() }
    func changeFeed(after: Rev) -> AsyncThrowingStream<FeedEvent, any Error> {
        https.changeFeed(after: after)
    }
    func changeBatch(after: Rev) async throws -> FeedBatch { try await https.changeBatch(after: after) }
}

/// Releases ordinary matching Me requests in either completion order.
private actor OverlappingCompanyMeTransport: ClientAPITransport {
    let bodies: [Data]
    let entered: [XCTestExpectation]
    let gates: [AsyncGate]
    private var reads = 0

    init(bodies: [Data], entered: [XCTestExpectation], gates: [AsyncGate]) {
        self.bodies = bodies; self.entered = entered; self.gates = gates
    }
    func send(_ request: APIRequest) async throws -> APIResponse {
        guard request.path == "/v2/me", reads < bodies.count else { throw URLError(.unsupportedURL) }
        let index = reads; reads += 1
        if index > 0 {
            entered[index - 1].fulfill()
            await gates[index - 1].wait()
        }
        return APIResponse(status: 200, requestID: nil, body: bodies[index])
    }
    nonisolated func changeFeed(after: Rev) -> AsyncThrowingStream<FeedEvent, any Error> {
        AsyncThrowingStream { $0.finish() }
    }
    func changeBatch(after: Rev) async throws -> FeedBatch { throw URLError(.unsupportedURL) }
}

/// Hands decoded HTTPS events to Sync with the burst already queued.
private struct QueuedHTTPSFeedFixture: ClientAPITransport {
    let https: HTTPSClientAPITransport
    let events: [FeedEvent]

    func send(_ request: APIRequest) async throws -> APIResponse { try await https.send(request) }
    func changeBatch(after: Rev) async throws -> FeedBatch { try await https.changeBatch(after: after) }
    func changeFeed(after: Rev) -> AsyncThrowingStream<FeedEvent, any Error> {
        AsyncThrowingStream { continuation in
            for event in events { continuation.yield(event) }
            continuation.finish()
        }
    }
}

private actor SignInFixture: ClientAPITransport {
    private(set) var requests: [APIRequest] = []

    func send(_ request: APIRequest) async throws -> APIResponse {
        requests.append(request)
        switch request.path {
        case "/v2/items/fixture/reply":
            return APIResponse(status: 202, requestID: nil,
                body: Data(#"{"code":"accepted_reconcile"}"#.utf8), replayed: true)
        case "/v2/me":
            return APIResponse(status: 200, requestID: nil, body: Data(
                #"{"server":{"id":"server-1"},"principal":{"person_id":"person-1","device_id":"device-1"},"features":{"auth_migration":true}}"#.utf8
            ))
        case "/v2/auth/methods":
            return APIResponse(status: 200, requestID: nil, body: Data(#"{"methods":["owner_code"]}"#.utf8))
        case "/v2/auth/transactions":
            return APIResponse(status: 200, requestID: nil, body: Data(#"{"transaction":"fixture-transaction"}"#.utf8))
        case "/sign-in/code":
            return APIResponse(status: 204, requestID: nil, body: Data())
        case "/v2/auth/migration-grants":
            return APIResponse(status: 200, requestID: nil, body: Data(
                #"{"origin":"https://server.example","token":"fixture-grant"}"#.utf8
            ))
        case "/v2/auth/migration-complete", "/v2/auth/sign-out", "/v2/devices/old-device":
            return APIResponse(status: 204, requestID: nil, body: Data())
        case "/v2/devices":
            return APIResponse(status: 200, requestID: nil, body: Data(
                #"{"devices":[{"device_id":"old-device","label":"iPhone","signed_in_at":null,"current":false}]}"#.utf8
            ))
        case "/v2/devices/known":
            return APIResponse(status: 200, requestID: nil, body: Data(#"{"known":true}"#.utf8))
        case "/v2/auth/sign-in":
            return APIResponse(status: 200, requestID: nil, body: Data(
                #"{"person_id":"person-1","device_id":"device-1","duplicate":false,"method":"owner_code"}"#.utf8
            ))
        default:
            throw URLError(.unsupportedURL)
        }
    }

    nonisolated func changeFeed(after: Rev) -> AsyncThrowingStream<FeedEvent, any Error> {
        AsyncThrowingStream { $0.finish(throwing: URLError(.unsupportedURL)) }
    }

    func changeBatch(after: Rev) async throws -> FeedBatch {
        throw URLError(.unsupportedURL)
    }
}

final class HTTPSClientAPITransportTests: XCTestCase {
    private func transport(feedIdleInterval: Duration = .seconds(60), bearer: String? = nil,
                           _ handler: @escaping (URLRequest) -> StubURLProtocol.Reply) -> HTTPSClientAPITransport {
        StubURLProtocol.lock.withLock {
            StubURLProtocol.handler = handler
            StubURLProtocol.seen = []
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return HTTPSClientAPITransport(baseURL: URL(string: "https://server.example:8443")!,
                                       configuration: configuration, delegate: nil, feedIdleInterval: feedIdleInterval, bearer: bearer)
    }

    func testAccountDeactivationDoesNotWaitForOrCrashAnEnteringFocusWrite() async throws {
        let entered = expectation(description: "Focus passed the account access check")
        let finished = expectation(description: "The entering focus write unwound")
        let https = transport { _ in
            XCTFail("A focus write entering after account teardown must not reach the network.")
            return .init(status: 200, chunks: [Data(#"{"rev":1}"#.utf8)])
        }
        let entering = EnteringFocusTransport(https: https, entered: entered, finished: finished)
        defer { entering.resume.release() }
        let access = ClientAPIAccess(transport: entering)
        let focus = ClientAPIFocusChannel(transport: access, errors: RecordingErrorLogV2()) { _, _ in }
        await focus.enqueue(.inbox)
        await fulfillment(of: [entered], timeout: 2)

        // Match account deactivation: close access, then stop focus. Neither may
        // wait for the request that has already passed the outer access gate.
        access.close()
        await focus.stop()
        XCTAssertFalse(entering.result.finished, "Deactivation returns while the write is still held.")
        XCTAssertEqual(entering.result.request?.path, "/v2/devices/me/focus")
        XCTAssertEqual(entering.result.request?.method, .put)

        entering.resume.release()
        await fulfillment(of: [finished], timeout: 2)
        XCTAssertTrue(entering.result.cancelled, "The late write is cancelled without creating a session task.")
    }

    func testClosedAccountTransportRejectsRequestsWithoutReusingItsSession() async throws {
        let api = transport { _ in
            XCTFail("A closed account must not start another network request.")
            return .init(status: 200, chunks: [])
        }
        api.close()
        do {
            _ = try await api.send(.get("/v2/me"))
            XCTFail("A request queued during account teardown must be cancelled.")
        } catch { XCTAssertTrue(error is CancellationError, String(describing: error)) }
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            _ = try await api.download(.get("/v2/file"), to: destination)
            XCTFail("A closed account must not start a download.")
        } catch { XCTAssertTrue(error is CancellationError, String(describing: error)) }
        do {
            for try await _ in api.changeFeed(after: 0) { XCTFail("No feed event after closing.") }
            XCTFail("A closed account must not start its feed.")
        } catch { XCTAssertTrue(error is CancellationError, String(describing: error)) }
    }

    func testClosingAnAccountCancelsItsInFlightRequest() async throws {
        let started = expectation(description: "The account request is in flight")
        let api = transport { _ in
            started.fulfill()
            return .init(status: 200, chunks: [], staysOpen: true)
        }
        let request = Task { try await api.send(.get("/v2/me")) }
        await fulfillment(of: [started], timeout: 2)
        api.close()
        do {
            _ = try await request.value
            XCTFail("Account teardown cancels its outstanding request.")
        } catch {
            XCTAssertTrue(error is CancellationError || (error as? URLError)?.code == .cancelled,
                          String(describing: error))
        }
    }

    func testCompanyHoldHidesOnlyAfterBoundProofAndKeepsHiddenUntilActiveRecovery() throws {
        let api = transport { _ in .init(status: 200, chunks: []) }
        defer { api.close() }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let model = ServerModelV2Store(fileURL: file)
        let access = ClientAPIAccess(transport: api)
        access.restorePause(from: model, savedMePaused: false, errors: NoopErrorLog())
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("https://account.example.test"),
                                       personID: ExactText("person"), deviceID: ExactText("device"))
        func apply(_ state: String, company: Bool?, person: String = "person",
                   device: String = "device", server: String = "server") throws {
            var account: [String: Any] = ["state": state]
            if let company { account["company_locked"] = company }
            let data = try JSONSerialization.data(withJSONObject: ["account": account,
                "server": ["id": server], "principal": ["person_id": person, "device_id": device]])
            let me = try APIMe(json: JSONValue.parse(data))
            XCTAssertTrue(access.applyMe(me, check: access.beginMeCheck(), identity: identity,
                                         expectedServerID: ExactText("server")))
        }
        try apply("paused", company: nil)
        XCTAssertFalse(access.companyMessagesHidden, "An ordinary pause retains existing saved-message behavior.")
        try apply("paused", company: true, person: "unrelated")
        try apply("paused", company: true, device: "other-device")
        try apply("paused", company: true, server: "other-server")
        XCTAssertFalse(access.companyMessagesHidden)

        let earlierCheck = access.beginMeCheck()
        try apply("paused", company: true)
        XCTAssertTrue(access.companyMessagesHidden)
        XCTAssertEqual(ServerModelV2Store(fileURL: file).snapshot.companyMessagesHidden, true)
        let earlierActive = try APIMe(json: JSONValue.parse(Data(
            #"{"account":{"state":"active","company_locked":false},"server":{"id":"server"},"principal":{"person_id":"person","device_id":"device"}}"#.utf8)))
        XCTAssertFalse(access.applyMe(earlierActive, check: earlierCheck, identity: identity,
                                      expectedServerID: ExactText("server")))
        try apply("paused", company: nil)
        try apply("paused", company: false)
        XCTAssertTrue(access.companyMessagesHidden, "An independent remaining hold does not reveal messages.")
        try apply("active", company: false, person: "unrelated")
        XCTAssertTrue(access.companyMessagesHidden)
        try apply("active", company: false)
        XCTAssertFalse(access.companyMessagesHidden)
        XCTAssertNotEqual(ServerModelV2Store(fileURL: file).snapshot.companyMessagesHidden, true)
        try apply("paused", company: true)
        try apply("paused", company: nil)
        XCTAssertTrue(access.companyMessagesHidden)
        try apply("active", company: nil)
        XCTAssertFalse(access.companyMessagesHidden,
                       "Fresh matching active access establishes recovery even when the optional field is absent.")
    }

    func testOverlappingContactEditDoesNotFenceCurrentHoldOrRecovery() async throws {
        func body(name: String?, active: Bool = false) throws -> Data {
            var account: [String: Any] = ["state": active ? "active" : "paused", "company_locked": !active]
            if let name { account["company_sign_in_contact"] = ["name": name] }
            return try JSONSerialization.data(withJSONObject: ["server": ["id": "server-a"],
                "principal": ["person_id": "person", "device_id": "device"],
                "account": account, "features": [:], "limits": [:]])
        }
        // Active -> held, held contact edit, and held -> active, in either completion order.
        for (initiallyActive, recovered) in [(true, false), (false, false), (false, true)] {
            for contactCompletesFirst in [true, false] {
                let firstEntered = expectation(description: "earlier contact request entered")
                let laterEntered = expectation(description: "later access request entered")
                let gates = [AsyncGate(), AsyncGate()]
                defer { gates.forEach { $0.release() } }
                let laterBody = try body(name: recovered ? nil : "Current company help", active: recovered)
                let transport = OverlappingCompanyMeTransport(
                    bodies: try [body(name: initiallyActive ? nil : "Original help", active: initiallyActive),
                                 body(name: initiallyActive ? nil : "Edited help", active: initiallyActive), laterBody],
                    entered: [firstEntered, laterEntered], gates: gates)
                let identity = ProfileIdentity(trustedRelayAuthority: ExactText("https://company.example.test"),
                                               personID: ExactText("person"), deviceID: ExactText("device"))
                let context = ProfileContext(identity: identity, transportMode: .relay)
                let repository = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
                let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: directory) }
                let connection = try ClientAPIv2Connection(transport: transport, repository: repository,
                    context: context, directory: directory, errors: NoopErrorLog())
                _ = try await connection.refreshMe()
                let earlier = Task { try await connection.refreshMe() }
                await fulfillment(of: [firstEntered], timeout: 5)
                let later = Task { try await connection.refreshMe() }
                await fulfillment(of: [laterEntered], timeout: 5)
                if contactCompletesFirst {
                    gates[0].release()
                    _ = try await earlier.value
                    XCTAssertEqual(connection.access.companySignInContact,
                                   APICompanySignInContact(name: initiallyActive ? nil : "Edited help"))
                    XCTAssertEqual(connection.access.companyMessagesHidden, !initiallyActive)
                    gates[1].release()
                    _ = try await later.value
                } else {
                    gates[1].release()
                    _ = try await later.value
                    gates[0].release()
                    _ = try await earlier.value
                }
                let expected = APICompanySignInContact(name: recovered ? nil : "Current company help")
                XCTAssertEqual(connection.access.companyMessagesHidden, !recovered)
                XCTAssertEqual(connection.access.companySignInContact, expected)
                XCTAssertEqual(connection.model.snapshot.companySignInContact, expected)
                XCTAssertEqual(connection.model.snapshot.companyMessagesHidden, !recovered)
                let saved = try XCTUnwrap(ClientAPIv2Connection.savedMe(in: directory,
                    matching: identity, model: connection.model.snapshot))
                XCTAssertEqual(saved.accountState, recovered ? "active" : "paused")
                XCTAssertEqual(saved.companyLocked, !recovered)
                XCTAssertEqual(saved.companySignInContact, expected,
                               "Older metadata cannot replace the later matching response.")
            }
        }
    }

    func testCompanyContactEditsAreBoundToAcceptedMeWithoutChangingAccess() async throws {
        func body(_ contact: Any?, server: String = "server-a", person: String = "person",
                  device: String? = "device", state: String = "paused", held: Bool = true) throws -> Data {
            var principal = ["person_id": person]
            if let device { principal["device_id"] = device }
            var account: [String: Any] = ["state": state, "company_locked": held]
            if let contact { account["company_sign_in_contact"] = contact }
            return try JSONSerialization.data(withJSONObject: ["server": ["id": server],
                "principal": principal, "account": account, "features": [:], "limits": [:]])
        }
        let pair = APICompanySignInContact(name: "North help", email: "help@north.example.test")
        let replies = try [body(["name": " North help ", "email": " help@north.example.test "]),
            body(["name": "Foreign"], server: "server-b"), body(["name": "Foreign"], person: "other"),
            body(["name": "Foreign"], device: "other"), body(["name": "Foreign"], device: nil),
            body(["name": "Mira Example"]), body(["email": "new@north.example.test"]),
            body(["name": "  ", "email": "\n"]), body(nil), body(["name": 42]),
            body(nil, held: false), body(nil, state: "active", held: false)]
        let api = transport { request in
            let index = StubURLProtocol.seen.filter { $0.url?.path == "/v2/me" }.count - 1
            return .init(status: 200, chunks: [replies[min(max(index, 0), replies.count - 1)]])
        }
        defer { api.close() }
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("https://north.example.test"),
                                       personID: ExactText("person"), deviceID: ExactText("device"))
        let context = ProfileContext(identity: identity, transportMode: .relay)
        let repository = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let connection = try ClientAPIv2Connection(transport: api, repository: repository,
            context: context, directory: directory, errors: NoopErrorLog())
        _ = try await connection.refreshMe()
        XCTAssertEqual(connection.access.companySignInContact, pair)
        XCTAssertTrue(connection.access.companyMessagesHidden)
        let acceptedBytes = try Data(contentsOf: directory.appendingPathComponent("me-v2.json"))
        for _ in 0..<4 {
            _ = try await connection.refreshMe()
            XCTAssertEqual(connection.access.companySignInContact, pair)
            XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("me-v2.json")), acceptedBytes)
        }
        for expected in [APICompanySignInContact(name: "Mira Example"),
                         APICompanySignInContact(email: "new@north.example.test"),
                         APICompanySignInContact(), APICompanySignInContact(), APICompanySignInContact()] {
            _ = try await connection.refreshMe()
            XCTAssertEqual(connection.access.companySignInContact, expected)
            XCTAssertEqual(connection.model.snapshot.companySignInContact, expected)
            XCTAssertEqual(connection.access.state, .paused)
            XCTAssertTrue(connection.access.companyMessagesHidden, "Contact metadata never clears the hold.")
        }
        _ = try await connection.refreshMe()
        XCTAssertTrue(connection.access.companyMessagesHidden, "A remaining independent pause retains the mask.")
        XCTAssertTrue(connection.access.companySignInContact.isEmpty)
        _ = try await connection.refreshMe()
        XCTAssertFalse(connection.access.companyMessagesHidden)
        XCTAssertTrue(connection.access.companySignInContact.isEmpty)
    }

    func testConnectionPreservesEstablishedEnrollmentAcrossSuccessiveUnmatchedMeReadsAndReopen() async throws {
        func body(server: String?, person: String = "person", device: String = "device",
                  state: String = "active", company: Bool? = false) throws -> Data {
            var account: [String: Any] = ["state": state]
            if let company { account["company_locked"] = company }
            var value: [String: Any] = ["account": account, "features": [:], "limits": [:]]
            if let server {
                value["server"] = ["id": server]
                value["principal"] = ["person_id": person, "device_id": device]
            }
            return try JSONSerialization.data(withJSONObject: value)
        }
        let replies = try [
            body(server: "server-a", state: "paused", company: true),
            body(server: "server-b"), body(server: "server-b", company: nil),
            body(server: nil), body(server: "server-a", person: "different"),
            body(server: "server-a", device: "different"),
            body(server: "sibling-server", person: "sibling", device: "sibling-device"),
            body(server: "server-a", company: nil)
        ]
        let api = transport { request in
            let count = StubURLProtocol.seen.filter { $0.url?.path == "/v2/me" }.count
            return .init(status: 200, chunks: [replies[min(count - 1, replies.count - 1)]])
        }
        defer { api.close() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("account.example"),
                                       personID: ExactText("person"), deviceID: ExactText("device"))
        let context = ProfileContext(identity: identity, transportMode: .relay)
        let repository = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        let connection = try ClientAPIv2Connection(transport: api, repository: repository,
            context: context, directory: directory, errors: NoopErrorLog())
        _ = try await connection.refreshMe()
        let saved = try Data(contentsOf: directory.appendingPathComponent("me-v2.json"))
        for _ in 0..<5 {
            _ = try await connection.refreshMe()
            XCTAssertTrue(connection.access.companyMessagesHidden)
            XCTAssertEqual(connection.access.state, .paused)
            XCTAssertEqual(connection.model.snapshot.pushPrincipal?.serverID, ExactText("server-a"))
            XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("me-v2.json")), saved)
            let cold = ClientAPIv2Connection.loadModel(in: directory).snapshot
            XCTAssertEqual(cold.companyMessagesHidden, true)
            XCTAssertEqual(ClientAPIv2Connection.savedMe(in: directory, matching: identity, model: cold)?
                .pushPrincipal?.serverID, ExactText("server-a"))
        }
        let siblingIdentity = ProfileIdentity(trustedRelayAuthority: ExactText("sibling.example"),
            personID: ExactText("sibling"), deviceID: ExactText("sibling-device"))
        let siblingContext = ProfileContext(identity: siblingIdentity, transportMode: .relay)
        let siblingRepository = try ClientRepository(context: siblingContext, persistence: MemoryPendingActionPersistence())
        let sibling = try ClientAPIv2Connection(transport: api, repository: siblingRepository,
            context: siblingContext, directory: directory.appendingPathComponent("sibling"), errors: NoopErrorLog())
        _ = try await sibling.refreshMe()
        XCTAssertFalse(sibling.access.companyMessagesHidden)
        XCTAssertTrue(connection.access.companyMessagesHidden)

        let reopened = try ClientAPIv2Connection(transport: api, repository: repository,
            context: context, directory: directory, errors: NoopErrorLog())
        XCTAssertTrue(reopened.access.companyMessagesHidden)
        _ = try await reopened.refreshMe()
        XCTAssertFalse(reopened.access.companyMessagesHidden,
                       "Fresh matching active access restores after reopening without requiring an explicit false.")
        XCTAssertEqual(reopened.model.snapshot.pushPrincipal?.serverID, ExactText("server-a"))
        XCTAssertEqual(sibling.model.snapshot.pushPrincipal?.serverID, ExactText("sibling-server"))
    }

    func testLegacyCachedDiscoveryHydratesViewsWithoutBecomingCompanyAccessProof() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let legacy = Data(#"{"server":{"id":"legacy-server"},"principal":{"person_id":"person"},"account":{"state":"active","company_locked":true},"min_ios_app_build":999999,"features":{"progress_kind":true},"limits":{}}"#.utf8)
        try legacy.write(to: directory.appendingPathComponent("me-v2.json"))
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("legacy.example"),
                                       personID: ExactText("person"), deviceID: ExactText("device"))
        let context = ProfileContext(identity: identity, transportMode: .relay)
        let repository = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        let model = ClientAPIv2Connection.loadModel(in: directory)
        let cached = try XCTUnwrap(ClientAPIv2Connection.savedMe(in: directory, matching: identity, model: model.snapshot))
        XCTAssertEqual(cached.minimumIOSAppBuild, 999999)
        XCTAssertEqual(cached.features["progress_kind"], true)
        XCTAssertNil(cached.companyLock(for: identity), "An incomplete discovery identity is not company proof.")
        let replies = [legacy, Data(#"{"server":{"id":"server-a"},"principal":{"person_id":"person","device_id":"device"},"account":{"state":"active"},"features":{},"limits":{}}"#.utf8)]
        let api = transport { _ in
            let index = StubURLProtocol.seen.filter { $0.url?.path == "/v2/me" }.count - 1
            return .init(status: 200, chunks: [replies[min(index, replies.count - 1)]])
        }
        defer { api.close() }
        let ordinary = try ClientAPIv2Connection(transport: api, repository: repository,
            context: context, directory: directory, errors: NoopErrorLog())
        XCTAssertTrue(ordinary.presentation.hasRules)
        XCTAssertFalse(ordinary.access.companyMessagesHidden)
        let principal = try XCTUnwrap(APIMe(json: JSONValue.parse(replies[1])).pushPrincipal)
        try model.saveAccountAccess(paused: true, companyMessagesHidden: true, companyAccessPrincipal: principal)
        let held = try ClientAPIv2Connection(transport: api, repository: repository,
            context: context, directory: directory, errors: NoopErrorLog())
        XCTAssertTrue(held.presentation.hasRules, "Legacy cached view rules stay hydrated while hidden.")
        _ = try await held.refreshMe()
        XCTAssertTrue(held.access.companyMessagesHidden, "An incomplete active response cannot clear a known hide.")
        XCTAssertEqual(held.model.snapshot.companyAccessPrincipal?.serverID, ExactText("server-a"))
        _ = try await held.refreshMe()
        XCTAssertFalse(held.access.companyMessagesHidden)
    }

    func testSharedRequestsAndBothFeedTransportsCarryTheirScope() async throws {
        let api = transport { request in
            if request.value(forHTTPHeaderField: "Accept") == "text/event-stream" {
                return .init(status: 410, chunks: [Data(#"{"error":"cursor_expired","retryable":false}"#.utf8)])
            }
            return .init(status: 200, chunks: [Data(#"{"rev":41,"changes":[]}"#.utf8)])
        }
        let model = ServerModelV2Store(fileURL: nil)
        let access = ClientAPIAccess(transport: api)
        access.restorePause(from: model, savedMePaused: false, errors: NoopErrorLog())
        _ = try model.configureSharedMessages(serverID: ExactText("server"))
        try model.rebaseline(items: [], counts: APICounts(unresolved: 0),
                             position: 40, continuation: ExactText("feed_scope"))

        _ = try await access.send(.get("/v2/items/local"))
        _ = try await access.changeBatch(after: 40)
        do {
            for try await _ in access.changeFeed(after: 40) {
                XCTFail("A rejected continuation delivers no feed events.")
            }
            XCTFail("Expected cursor expiry.")
        } catch let error as APIError {
            XCTAssertEqual(error.token, .cursorExpired)
        }
        _ = try model.configureSharedMessages(serverID: nil)
        _ = try await access.send(.get("/v2/inbox"))
        let requests = StubURLProtocol.lock.withLock { StubURLProtocol.seen }
        XCTAssertEqual(requests.map { $0.value(forHTTPHeaderField: "Harklight-Features") },
                       ["shared_messages", "shared_messages", "shared_messages", nil])
        XCTAssertEqual(requests.map { $0.value(forHTTPHeaderField: "Harklight-Continuation") },
                       [nil, "feed_scope", "feed_scope", nil])
        XCTAssertEqual(requests[2].value(forHTTPHeaderField: "Last-Event-ID"), "40")
        XCTAssertEqual(requests.map { $0.value(forHTTPHeaderField: "Harklight-Api-Version") },
                       Array(repeating: HarklightAPIVersion.pin, count: 4),
                       "Every request, the live feed included, declares this build's API version.")
        XCTAssertNil(model.heldCursor)
    }

    func testProgressKindRequiresDiscoveryAndComposesWithSharedOnBothFeedTransports() async throws {
        let api = transport { request in
            if request.url?.path == "/v2/me" {
                let alreadyRead = StubURLProtocol.seen.filter { $0.url?.path == "/v2/me" }.count
                let body = alreadyRead == 1 ? #"{"features":{"progress_kind":true}}"# : #"{"features":{}}"#
                return .init(status: 200, chunks: [Data(body.utf8)])
            }
            if request.value(forHTTPHeaderField: "Accept") == "text/event-stream" {
                return .init(status: 410, chunks: [Data(#"{"error":"cursor_expired"}"#.utf8)])
            }
            return .init(status: 200, chunks: [Data(#"{"rev":41,"changes":[]}"#.utf8)])
        }
        let model = ServerModelV2Store(fileURL: nil)
        let access = ClientAPIAccess(transport: api)
        access.restorePause(from: model, savedMePaused: false, errors: NoopErrorLog())

        func discover() async throws {
            let check = access.beginMeCheck()
            let response = try await access.send(.get("/v2/me"))
            let me = try APIMe(json: JSONValue.parse(response.body))
            XCTAssertTrue(access.applyMe(me, check: check))
        }

        _ = try await access.send(.get("/v2/inbox"))
        try await discover()
        _ = try await access.send(.get("/v2/inbox"))
        _ = try model.configureSharedMessages(serverID: ExactText("server"))
        try model.rebaseline(items: [], counts: APICounts(unresolved: 0),
                             position: 40, continuation: ExactText("feed_scope"))
        _ = try await access.changeBatch(after: 40)
        do {
            for try await _ in access.changeFeed(after: 40) {
                XCTFail("The refused feed must not deliver events.")
            }
            XCTFail("Expected cursor expiry.")
        } catch let error as APIError {
            XCTAssertEqual(error.token, .cursorExpired)
        }

        try await discover()
        _ = try await access.send(.get("/v2/inbox"))
        let requests = StubURLProtocol.lock.withLock { StubURLProtocol.seen }
        XCTAssertEqual(requests.map { $0.value(forHTTPHeaderField: "Harklight-Features") },
                       [nil, nil, "progress_kind", "shared_messages,progress_kind",
                        "shared_messages,progress_kind", "shared_messages", "shared_messages"])
        XCTAssertEqual(requests[3].value(forHTTPHeaderField: "Harklight-Continuation"), "feed_scope")
        XCTAssertEqual(requests[4].value(forHTTPHeaderField: "Harklight-Continuation"), "feed_scope")
    }

    func testSharedDiscoveryCanReadMeAfterTheServerWithdrawsOptIn() async throws {
        let api = transport { request in
            if request.value(forHTTPHeaderField: "Harklight-Features") != nil {
                return .init(status: 400, chunks: [Data(#"{"error":"unsupported","retryable":false}"#.utf8)])
            }
            return .init(status: 200, chunks: [Data(#"{"server":{"id":"server"},"principal":{"person_id":"person"}}"#.utf8)])
        }
        let model = ServerModelV2Store(fileURL: nil)
        let access = ClientAPIAccess(transport: api)
        access.restorePause(from: model, savedMePaused: false, errors: NoopErrorLog())
        _ = try model.configureSharedMessages(serverID: ExactText("server"))
        let response = try await access.send(.get("/v2/me"))
        let me = try APIMe(json: JSONValue.parse(response.body))
        XCTAssertNil(me.sharedMessagesServerID)
        let requests = StubURLProtocol.lock.withLock { StubURLProtocol.seen }
        XCTAssertEqual(requests.map { $0.value(forHTTPHeaderField: "Harklight-Features") }, ["shared_messages", nil])
    }

    func testSharedDiscoveryRequiresAnAdvertisedCapabilityAndAffiliation() throws {
        func discovered(_ capability: Bool, affiliations: String) throws -> ExactText? {
            let wire = #"{"features":{"shared_messages":\#(capability)},"server":{"id":"server"},"principal":{"person_id":"person","organization_ids":\#(affiliations)}}"#
            return try APIMe(json: JSONValue.parse(Data(wire.utf8))).sharedMessagesServerID
        }
        XCTAssertEqual(try discovered(true, affiliations: #"["org"]"#), ExactText("server"))
        XCTAssertNil(try discovered(true, affiliations: "[]"))
        XCTAssertNil(try discovered(false, affiliations: #"["org"]"#))
    }

    func testAWriteCarriesItsKeyAndPreconditionAndAReplayedAnswerIsMarked() async throws {
        let key = UUID()
        let api = transport { _ in
            StubURLProtocol.Reply(status: 200, headers: ["Request-Id": "req-7", "Idempotent-Replayed": "true"],
                                  chunks: [Data(#"{"rev":42}"#.utf8)])
        }
        let response = try await api.send(APIRequest(method: .put, path: "/v2/settings/priority-levels",
                                                     body: Data("{}".utf8), idempotencyKey: key, ifMatch: "\"e1\""))
        let sent = try XCTUnwrap(StubURLProtocol.lock.withLock { StubURLProtocol.seen.first })
        XCTAssertEqual(sent.httpMethod, "PUT")
        XCTAssertEqual(sent.url?.absoluteString, "https://server.example:8443/v2/settings/priority-levels")
        XCTAssertEqual(sent.value(forHTTPHeaderField: "Idempotency-Key"), key.uuidString.lowercased())
        XCTAssertEqual(sent.value(forHTTPHeaderField: "If-Match"), "\"e1\"")
        XCTAssertEqual(response.requestID, "req-7")
        XCTAssertTrue(response.replayed)
        XCTAssertEqual(response.rev, 42)
    }

    func testBearerCutoverPreservesFrozenWriteAndFeedCursor() async throws {
        let key = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!
        let body = Data(#"{"request_rev":12,"comment":null}"#.utf8)
        let request = APIRequest(method: .post, path: "/v2/items/item%2F1/answer",
                                 body: body, idempotencyKey: key)
        let legacy = transport { _ in .init(status: 204, chunks: []) }
        _ = try await legacy.send(request)
        let original = try XCTUnwrap(StubURLProtocol.lock.withLock { StubURLProtocol.seen.first })

        let session = transport(bearer: "fixture-bearer") { request in
            if request.value(forHTTPHeaderField: "Accept") == "text/event-stream" {
                return .init(status: 200, headers: ["Content-Type": "text/event-stream"],
                             chunks: [Data("event: heartbeat\ndata: {}\n\n".utf8)])
            }
            return .init(status: 204, headers: ["Idempotent-Replayed": "true"], chunks: [])
        }
        let reply = try await session.send(request)
        XCTAssertTrue(reply.replayed)
        for try await _ in session.changeFeed(after: 12) {}
        let sent = StubURLProtocol.lock.withLock { StubURLProtocol.seen }
        XCTAssertEqual(sent.count, 2)
        let write = try XCTUnwrap(sent.first)
        let feed = try XCTUnwrap(sent.last)
        XCTAssertEqual(write.url?.path, original.url?.path)
        XCTAssertEqual(write.httpMethod, original.httpMethod)
        XCTAssertEqual(legacy.urlRequest(for: request).httpBody, body)
        XCTAssertEqual(session.urlRequest(for: request).httpBody, body)
        XCTAssertEqual(write.value(forHTTPHeaderField: "Idempotency-Key"),
                       original.value(forHTTPHeaderField: "Idempotency-Key"))
        XCTAssertEqual(write.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-bearer")
        XCTAssertEqual(feed.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-bearer")
        XCTAssertEqual(feed.value(forHTTPHeaderField: "Last-Event-ID"), "12")
        XCTAssertNil(write.value(forHTTPHeaderField: "Cookie"))
        XCTAssertNil(feed.value(forHTTPHeaderField: "Cookie"))
    }

    func testSignInProofUsesSPKIAndSignsTheExactTransactionAndSessionHash() throws {
        let pending = try NativeSessionProof()
        let encoded = try pending.signIn(reference: "fixture-transaction")
        let expectedHash = SHA256.hash(data: Data(pending.bearer.utf8))
            .map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(encoded.sessionHash, expectedHash)
        XCTAssertEqual(pending.bearer.count, 43)
        let publicDER = try decodeBase64URL(encoded.publicKey)
        let key = try P256.Signing.PublicKey(derRepresentation: publicDER)
        let signature = try P256.Signing.ECDSASignature(derRepresentation: decodeBase64URL(encoded.signature))
        XCTAssertTrue(key.isValidSignature(signature, for: Data(
            "harklight-v2:sign-in\nfixture-transaction\n\(expectedHash)".utf8
        )))
        let restored = try JSONDecoder().decode(NativeSessionProof.self, from: JSONEncoder().encode(pending))
        let activation = try P256.Signing.ECDSASignature(
            derRepresentation: decodeBase64URL(restored.activationSignature())
        )
        XCTAssertEqual(restored.bearer, pending.bearer)
        XCTAssertTrue(key.isValidSignature(activation, for: Data(
            "harklight-v2:migration-complete\n\(expectedHash)".utf8
        )))
    }

    func testLostRedemptionResponseRetriesThePersistedBody() throws {
        let proof = try NativeSessionProof()
        let pending = try NativeSessionRedemption(credential: .migration(token: "fixture-grant"),
                                                  label: "iPhone", proof: proof)
        let bytes = try JSONEncoder().encode(pending)
        let restored = try JSONDecoder().decode(NativeSessionRedemption.self, from: bytes)
        XCTAssertEqual(restored.request, pending.request)
        XCTAssertEqual(restored.proof.bearer, proof.bearer)
        let body = try XCTUnwrap(restored.request.body)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: String])
        XCTAssertEqual(Set(json.keys), ["token", "label", "public_key", "session_hash", "signature"])
        XCTAssertEqual(json["token"], "fixture-grant")
        XCTAssertEqual(restored.request.path, "/v2/auth/sign-in")
        XCTAssertEqual(restored.request.method, .post)
    }

    func testDiscoveryDistinguishesUnavailableAndRetryableFromAdvertisedMethods() async throws {
        for (status, body, expected) in [
            (404, #"{"error":"not_found","retryable":false}"#, [NativeSignInMethod]()),
            (200, #"{"methods":[]}"#, []),
            (200, #"{"methods":["email_code"]}"#, [.emailCode]),
            (200, #"{"methods":["email_code","company","passkey","apple","google","owner_code","link_token"]}"#,
             [.emailCode, .company, .passkey, .apple, .google, .ownerCode])
        ] {
            let client = transport { request in
                XCTAssertEqual(request.url?.path, "/v2/auth/methods")
                return .init(status: status, chunks: [Data(body.utf8)])
            }
            defer { client.close() }
            let methods = try await NativeSignInAPI(transport: client).methods()
            XCTAssertEqual(methods, expected)
        }
        let client = transport { _ in
            .init(status: 503, chunks: [Data(#"{"error":"unavailable","retryable":true}"#.utf8)])
        }
        defer { client.close() }
        do {
            _ = try await NativeSignInAPI(transport: client).methods()
            XCTFail("Temporary failures should remain retryable.")
        } catch let error as APIError {
            XCTAssertTrue(error.retryable)
        }
    }

    func testOwnerCodeUsesTheCommittedTransactionWithoutSendingVerifierUntilRedemption() async throws {
        let api = SignInFixture()
        let signIn = NativeSignInAPI(transport: api)
        let methods = try await signIn.methods()
        XCTAssertEqual(methods, [.ownerCode])
        let transaction = try await signIn.begin()
        try await signIn.verifyOwnerCode("fixture-code", transaction: transaction.reference)
        let pending = try NativeSessionRedemption(
            credential: .transaction(reference: transaction.reference, verifier: transaction.verifier),
            label: "iPhone", proof: NativeSessionProof()
        )
        let result = try await signIn.redeem(pending)
        XCTAssertEqual(result.method, .ownerCode)
        XCTAssertEqual(result.personID, "person-1")
        XCTAssertEqual(result.deviceID, "device-1")
        let sent = await api.requests
        XCTAssertEqual(sent.map(\.path), ["/v2/auth/methods", "/v2/auth/transactions", "/sign-in/code", "/v2/auth/sign-in"])
        let bodies = try sent.dropFirst().map { request in
            try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.body)) as? [String: String])
        }
        XCTAssertEqual(bodies[0], ["verifier_hash": NativeSessionProof.commitment(transaction.verifier)])
        XCTAssertEqual(bodies[1], ["code": "fixture-code", "transaction": "fixture-transaction"])
        XCTAssertEqual(bodies[2]["verifier"], transaction.verifier)
        XCTAssertEqual(bodies[2]["transaction"], "fixture-transaction")
    }

    func testSheetCallbackMustCarryOnlyThePendingReference() throws {
        let transaction = NativeSignInAPI.Transaction(reference: "test+ref", verifier: "secret")
        let origin = try XCTUnwrap(URL(string: "https://server.example:8443"))
        let url = try XCTUnwrap(transaction.sheetURL(origin: origin, method: .apple))
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.host, "server.example")
        XCTAssertEqual(components.port, 8443)
        XCTAssertEqual(components.path, "/sign-in")
        XCTAssertEqual(Set(components.queryItems ?? []), [
            URLQueryItem(name: "return", value: "app"),
            URLQueryItem(name: "transaction", value: "test+ref"),
            URLQueryItem(name: "method", value: "apple")
        ])
        XCTAssertTrue(transaction.matchesCallback(try XCTUnwrap(URL(string: "harklight://sign-in?transaction=test%2Bref"))))
        for rejected in [
            "harklight://sign-in?transaction=other",
            "harklight://sign-in?transaction=test%2Bref&transaction=other",
            "harklight://sign-in?transaction=test%2Bref&token=unexpected",
            "https://sign-in?transaction=test%2Bref",
            "harklight://join?transaction=test%2Bref"
        ] {
            XCTAssertFalse(transaction.matchesCallback(try XCTUnwrap(URL(string: rejected))))
        }
    }

    func testCompanySheetKeepsOriginalTransactionAndUsesHostedCompanyIdentification() throws {
        let transaction = NativeSignInAPI.Transaction(reference: "company+transaction", verifier: "fixture")
        let origin = try XCTUnwrap(URL(string: "https://hosted.example.test"))
        let url = try XCTUnwrap(transaction.sheetURL(origin: origin, method: .company))
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.path, "/account/sign-in/company")
        XCTAssertEqual(components.queryItems, [
            URLQueryItem(name: "return", value: "app"),
            URLQueryItem(name: "transaction", value: transaction.reference)
        ])
        XCTAssertTrue(transaction.matchesCallback(try XCTUnwrap(
            URL(string: "harklight://sign-in?transaction=company%2Btransaction"))))
        XCTAssertFalse(transaction.matchesCallback(try XCTUnwrap(
            URL(string: "harklight://sign-in?transaction=another"))))
    }

    func testTransactionRedemptionAcceptsCompanyAndEveryExistingMethod() async throws {
        for method in NativeSignInMethod.allCases {
            let client = transport { request in
                XCTAssertEqual(request.url?.path, "/v2/auth/sign-in")
                return .init(status: 200, chunks: [Data(
                    "{\"person_id\":\"company-person\",\"device_id\":\"company-device\",\"duplicate\":false,\"method\":\"\(method.rawValue)\"}".utf8
                )])
            }
            defer { client.close() }
            let pending = try NativeSessionRedemption(
                credential: .transaction(reference: "original", verifier: "fixture-verifier"),
                label: "Fixture device", proof: NativeSessionProof())
            let result = try await NativeSignInAPI(transport: client).redeem(pending)
            XCTAssertEqual(result.method, method)
            XCTAssertEqual(result.personID, "company-person")
            XCTAssertEqual(result.deviceID, "company-device")
        }
    }

    func testMigrationAndDeviceManagementUseTheSpecifiedRoutes() async throws {
        let fixture = SignInFixture()
        let api = NativeSignInAPI(transport: fixture)
        let grant = try await api.migrationGrant()
        XCTAssertEqual(grant.origin.absoluteString, "https://server.example")
        XCTAssertEqual(grant.token, "fixture-grant")
        try await api.completeMigration(signature: "frozen-signature")
        let devices = try await api.devices()
        XCTAssertEqual(devices.first?.id, "old-device")
        XCTAssertNil(devices.first?.signedInAt)
        let known = try await api.isKnown(deviceID: "old-device")
        XCTAssertTrue(known)
        try await api.removeDevice("old-device")
        try await api.signOut()
        let sent = await fixture.requests
        XCTAssertEqual(sent.map(\.method), [.post, .post, .get, .get, .delete, .post])
        XCTAssertEqual(sent[3].query, ["device_id": "old-device"])
        XCTAssertEqual(try JSONDecoder().decode([String: String].self, from: XCTUnwrap(sent[1].body)),
                       ["signature": "frozen-signature"])
    }

    func testMigrationStaysUnavailableWithoutTheMeFeature() async throws {
        let api = transport { _ in
            .init(status: 200, chunks: [Data(
                #"{"server":{"id":"server-1"},"principal":{"person_id":"person-1","device_id":"device-1"}}"#.utf8
            )])
        }
        let principal = try await NativeSignInAPI(transport: api).migrationPrincipal()
        XCTAssertNil(principal)
    }

    func testMigrationRequiresTheSameServerPersonAndDeviceBeforeReadingTheFeed() async throws {
        let api = NativeSignInAPI(transport: SignInFixture())
        let legacy = try await api.migrationPrincipal()
        let principal = try XCTUnwrap(legacy)
        XCTAssertEqual(principal.deviceID, ExactText("device-1"))
        try await api.verifyMigrationPrincipal(principal)
        let other = APIPushPrincipal(serverID: ExactText("server-1"), personID: ExactText("person-1"),
                                     deviceID: ExactText("other-device"))
        do {
            try await api.verifyMigrationPrincipal(other)
            XCTFail("A different device cannot activate the migration")
        } catch NativeSignInAPI.MigrationError.wrongPrincipal {}
    }

    func testAcceptedReconcileReceiptPreventsAnyResend() async throws {
        let fixture = SignInFixture()
        let persistence = MemoryOutboxPersistence()
        let outbox = try ActionOutbox(persistence: persistence, transport: fixture,
                                     outcomes: RecordingOutcomes(), errors: NoopErrorLog(), startsPaused: true)
        let write = FrozenWrite(method: .post, path: "/v2/items/fixture/reply", body: Data("{}".utf8))
        let entry = try await outbox.submit(target: "item:fixture", operation: "reply", write: write)
        await outbox.resumeSending()
        await outbox.flush()
        XCTAssertEqual(try persistence.load().first?.failure?.token, "accepted_reconcile")
        _ = try await outbox.submit(target: entry.target, operation: entry.operation,
                                    write: write, idempotencyKey: entry.id)
        await outbox.flush()
        let sent = await fixture.requests
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?.idempotencyKey, entry.id)
    }

    func testLegacyReconnectHoldsAnAttemptThatAgedWhileTheConnectionWasOpen() async throws {
        let fixture = SignInFixture()
        let persistence = MemoryOutboxPersistence()
        let firstCutoff = Date(timeIntervalSince1970: 10)
        let created = Date(timeIntervalSince1970: 11)
        let reconnectCutoff = Date(timeIntervalSince1970: 12)
        let write = FrozenWrite(method: .post, path: "/v2/items/fixture/replies", body: Data("{}".utf8))
        let entry = OutboxEntry(idempotencyKey: UUID(), target: "item:fixture", operation: "reply", write: write,
                                createdAt: created, outcomeUnknown: false, attempts: 1)
        try persistence.save([entry])
        let old = try ActionOutbox(persistence: persistence, transport: fixture, outcomes: RecordingOutcomes(),
            errors: NoopErrorLog(), startsPaused: true, legacyReceiptCutoff: firstCutoff)
        let initiallyPending = await old.pending
        XCTAssertEqual(initiallyPending.map(\.id), [entry.id])
        await old.close()
        let reconnected = try ActionOutbox(persistence: persistence, transport: fixture, outcomes: RecordingOutcomes(),
            errors: NoopErrorLog(), startsPaused: true, legacyReceiptCutoff: reconnectCutoff)
        await reconnected.resumeSending()
        await reconnected.flush()
        XCTAssertEqual(try persistence.load().first?.failure?.token, "outcome_uncertain")
        let sent = await fixture.requests
        XCTAssertTrue(sent.isEmpty)
    }

    func testInterruptedLegacySendWithoutAnUnknownFlagIsHeld() async throws {
        let fixture = SignInFixture()
        let persistence = MemoryOutboxPersistence()
        let entry = OutboxEntry(idempotencyKey: UUID(), target: "item:fixture", operation: "reply",
            write: FrozenWrite(method: .post, path: "/v2/items/fixture/replies", body: Data("{}".utf8)),
            createdAt: Date(timeIntervalSince1970: 1), outcomeUnknown: false, attempts: 1)
        try persistence.save([entry])
        let outbox = try ActionOutbox(persistence: persistence, transport: fixture, outcomes: RecordingOutcomes(),
            errors: NoopErrorLog(), legacyReceiptCutoff: Date(timeIntervalSince1970: 2))
        await outbox.flush()
        XCTAssertEqual(try persistence.load().first?.failure?.token, "outcome_uncertain")
        let sent = await fixture.requests
        XCTAssertTrue(sent.isEmpty)
    }

    func testOldAmbiguousLegacyIntentRequiresReadReconciliation() async throws {
        let fixture = SignInFixture()
        let persistence = MemoryOutboxPersistence()
        let entry = OutboxEntry(idempotencyKey: UUID(), target: "item:fixture", operation: "answer",
            write: FrozenWrite(method: .post, path: "/v2/items/fixture/answer", body: Data("{}".utf8)),
            createdAt: Date(timeIntervalSince1970: 1), outcomeUnknown: true, attempts: 1)
        try persistence.save([entry])
        let outbox = try ActionOutbox(persistence: persistence, transport: fixture, outcomes: RecordingOutcomes(),
            errors: NoopErrorLog(), legacyReceiptCutoff: Date(timeIntervalSince1970: 2))
        await outbox.flush()
        let held = try XCTUnwrap(persistence.load().first)
        XCTAssertEqual(held.id, entry.id)
        XCTAssertEqual(held.write, entry.write)
        XCTAssertEqual(held.failure?.token, "outcome_uncertain")
        _ = try await outbox.submit(target: entry.target, operation: entry.operation,
                                    write: entry.write, idempotencyKey: entry.id)
        await outbox.flush()
        let sent = await fixture.requests
        XCTAssertTrue(sent.isEmpty)
    }

    func testCarryingAuthorizedOutboxKeepsFrozenBodyKeyAndUncertainHold() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = FileOutboxPersistence(url: directory.appendingPathComponent("previous"))
        let destination = FileOutboxPersistence(url: directory.appendingPathComponent("current"))
        let first = OutboxEntry(idempotencyKey: UUID(), target: "item:one", operation: "answer",
            write: FrozenWrite(method: .post, path: "/v2/items/one/answer", body: Data(#"{"request_revision":1}"#.utf8)),
            createdAt: Date(timeIntervalSince1970: 1), outcomeUnknown: true, attempts: 1)
        let second = OutboxEntry(idempotencyKey: UUID(), target: "item:two", operation: "answer",
            write: FrozenWrite(method: .post, path: "/v2/items/two/answer", body: Data(#"{"request_revision":2}"#.utf8)),
            createdAt: Date(timeIntervalSince1970: 1), outcomeUnknown: false, attempts: 0)
        try source.save([first, second])
        try source.transferPending(to: destination, legacyReceiptCutoff: Date(timeIntervalSince1970: 2))
        XCTAssertTrue(try source.load().isEmpty)
        let received = try destination.load()
        XCTAssertEqual(received.map(\.id), [first.id, second.id])
        XCTAssertEqual(received.map(\.write), [first.write, second.write])
        XCTAssertEqual(received.map { $0.failure?.token }, ["outcome_uncertain", nil])
        try source.save([first, second])
        try source.transferPending(to: destination, legacyReceiptCutoff: Date(timeIntervalSince1970: 2))
        XCTAssertEqual(try destination.load(), received)
    }

    func testQueuedReplyRetryHeaderLeavesFrozenRequestUntouched() throws {
        let api = transport(bearer: "fixture-bearer") { _ in .init(status: 204, chunks: []) }
        let body = Data(#"{"text":"fixture","file_ids":["upload-1"]}"#.utf8)
        let key = UUID()
        var request = APIRequest(method: .post, path: "/v2/items/fixture/replies",
                                 body: body, idempotencyKey: key)
        XCTAssertNil(api.urlRequest(for: request).value(forHTTPHeaderField: "Harklight-Queued-Retry"))
        request.queuedRetry = true
        request.sharedMessages = true
        let retry = api.urlRequest(for: request)
        XCTAssertEqual(retry.value(forHTTPHeaderField: "Harklight-Queued-Retry"), "true")
        XCTAssertEqual(retry.value(forHTTPHeaderField: "Harklight-Features"), "shared_messages")
        XCTAssertEqual(retry.value(forHTTPHeaderField: "Idempotency-Key"), key.uuidString.lowercased())
        XCTAssertEqual(retry.httpBody, body)
        XCTAssertEqual(retry.httpMethod, "POST")
        XCTAssertEqual(retry.url?.path, request.path)
    }

    func testRestoredReconciliationReadsHeldWritesWithoutResending() async throws {
        let persistence = MemoryOutboxPersistence()
        let fixture = SignInFixture()
        let entries = ["outcome_uncertain", "accepted_reconcile"].map { token in
            var entry = OutboxEntry(idempotencyKey: UUID(), target: "item:fixture", operation: "reply",
                write: FrozenWrite(method: .post, path: "/v2/items/fixture/replies", body: Data("{}".utf8)),
                createdAt: Date(timeIntervalSince1970: 1), outcomeUnknown: true, attempts: 1)
            entry.failure = OutboxFailure(status: token == "accepted_reconcile" ? 202 : 0, token: token)
            return entry
        }
        try persistence.save(entries)
        let outbox = try ActionOutbox(persistence: persistence, transport: fixture, outcomes: RecordingOutcomes(),
            errors: NoopErrorLog(), onReconcile: { _ in
                (try? await fixture.send(.get("/v2/me"))) != nil
            })
        await outbox.resumeReconciliation()
        await outbox.resumeReconciliation()
        await outbox.flush()
        let sent = await fixture.requests
        XCTAssertEqual(sent.map(\.method), [.get, .get])
        XCTAssertEqual(sent.map(\.path), ["/v2/me", "/v2/me"])
        XCTAssertEqual(try persistence.load().map(\.failure?.token), ["outcome_uncertain", "accepted_reconcile"])
    }

    func testRefusedQueuedReplyCanReplaceOnlyItsFileHandles() async throws {
        let fixture = SignInFixture()
        let persistence = MemoryOutboxPersistence()
        let path = "/v2/items/fixture/replies"
        let original = FrozenWrite(method: .post, path: path, body: Data(#"{"text":"saved","file_ids":["old"]}"#.utf8))
        var entry = OutboxEntry(idempotencyKey: UUID(), target: "item:fixture", operation: "reply", write: original,
            createdAt: Date(timeIntervalSince1970: 1), outcomeUnknown: false, attempts: 1)
        entry.failure = OutboxFailure(status: 400, token: "invalid_field", field: "file_ids")
        try persistence.save([entry])
        let outbox = try ActionOutbox(persistence: persistence, transport: fixture,
                                     outcomes: RecordingOutcomes(), errors: NoopErrorLog(), startsPaused: true)
        let changedText = FrozenWrite(method: .post, path: path, body: Data(#"{"text":"edited","file_ids":["new"]}"#.utf8))
        do {
            try await outbox.replaceRejectedReplyFiles(entry.id, with: changedText)
            XCTFail("Changing reply text is a different intent")
        } catch let error as URLError where error.code == .badServerResponse {}
        XCTAssertEqual(try persistence.load().first, entry)
        let refreshed = FrozenWrite(method: .post, path: path, body: Data(#"{"text":"saved","file_ids":["new"]}"#.utf8))
        try await outbox.replaceRejectedReplyFiles(entry.id, with: refreshed)
        let pending = try XCTUnwrap(persistence.load().first)
        XCTAssertEqual(pending.id, entry.id)
        XCTAssertEqual(pending.write, refreshed)
        XCTAssertTrue(pending.request.queuedRetry)
        XCTAssertNil(pending.failure)
    }

    private func decodeBase64URL(_ string: String) throws -> Data {
        XCTAssertFalse(string.contains("="))
        let base64 = string.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        return try XCTUnwrap(Data(base64Encoded: base64 + String(repeating: "=", count: (4 - base64.count % 4) % 4)))
    }

    func testARefusalBecomesAnAPIErrorWithTokenRequestIdAndRetryAfter() async throws {
        let api = transport { _ in
            StubURLProtocol.Reply(status: 503, headers: ["Request-Id": "req-9", "Retry-After": "7"],
                                  chunks: [Data(#"{"error":"retry_later","retryable":true}"#.utf8)])
        }
        do {
            _ = try await api.send(.get("/v2/inbox", query: ["limit": "50"]))
            XCTFail("A 503 is an error.")
        } catch let error as APIError {
            XCTAssertEqual(error, APIError(status: 503, token: .retryLater, retryable: true,
                                           requestID: "req-9", retryAfter: 7))
        }
        XCTAssertEqual(StubURLProtocol.lock.withLock { StubURLProtocol.seen.first?.url?.query }, "limit=50")
    }

    func testTheFeedSplitsChunkedEventsAcrossLineEndingsAndIgnoresHeartbeats() async throws {
        let stream = "event: heartbeat\r\ndata: {}\r\n\r\nid: 5\r\nevent: item\r\ndata: {\"a\"\r\n:x\r\ndata: :1}\r\n\r\nevent: closing\ndata: {\"reason\":\"storage_unavailable\"}\n\n"
        let bytes = Array(stream.utf8)
        let chunks = stride(from: 0, to: bytes.count, by: 7).map { Data(bytes[$0..<min($0 + 7, bytes.count)]) }
        let api = transport { _ in
            StubURLProtocol.Reply(status: 200, headers: ["Request-Id": "feed-1", "Content-Type": "text/event-stream"],
                                  chunks: chunks)
        }
        var events: [FeedEvent] = []
        for try await event in api.changeFeed(after: 4) { events.append(event) }
        XCTAssertEqual(events, [
            .opened(requestID: "feed-1"),
            .heartbeat,
            .change(FeedChange(rev: 5, kind: .item, data: Data("{\"a\"\n:1}".utf8))),
            .closing(reason: "storage_unavailable")
        ])
        let sent = StubURLProtocol.lock.withLock { StubURLProtocol.seen.first }
        XCTAssertEqual(sent?.url?.query, "after=4")
        XCTAssertEqual(sent?.value(forHTTPHeaderField: "Accept"), "text/event-stream")
        XCTAssertEqual(sent?.value(forHTTPHeaderField: "Last-Event-ID"), "4", "The feed resumes by the standard header.")
    }

    func testQueuedHTTPSLiveBurstSavesAcrossShowBoundaryAndReopensFromDisk() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("model.json")
        let store = ServerModelV2Store(fileURL: file)
        try store.rebaseline(items: [], counts: APICounts(unresolved: 0), position: 1)
        let seedSaves = store.saveCount
        func item(_ revision: Int) -> String {
            let data = V2Fixture.item("arrival-\(revision)", rev: revision, rankKey: "a")
            return "id: \(revision)\nevent: item\ndata: \(data)\n\n"
        }
        let frames = item(2) + "event: heartbeat\ndata: {}\n\n"
            + (3...22).map(item).joined()
            + "event: show\ndata: {}\n\n" + item(23)
            + "event: closing\ndata: {\"reason\":\"revoked\"}\n\n"
        let https = transport { request in
            if request.value(forHTTPHeaderField: "Accept") == "text/event-stream" {
                return .init(status: 200, headers: ["Content-Type": "text/event-stream"], chunks: [Data(frames.utf8)])
            }
            return .init(status: 200, chunks: [Data(#"{"rev":1,"changes":[],"more":false}"#.utf8)])
        }
        defer { https.close() }
        var events: [FeedEvent] = []
        for try await event in https.changeFeed(after: 1) { events.append(event) }
        let transport = QueuedHTTPSFeedFixture(https: https, events: events)
        let errors = RecordingErrorLogV2()
        let show = expectation(description: "Show observes the persisted prefix")
        let sync = ChangeFeedSync(transport: transport,
            model: ServerModelSyncWriter(store: store, transport: transport, errors: errors), errors: errors,
            waitBeforeRetry: { _ in throw CancellationError() },
            onShow: { _ in
                let reopened = ServerModelV2Store(fileURL: file)
                XCTAssertEqual(reopened.heldCursor, 22)
                XCTAssertEqual(reopened.snapshot.items.count, 21)
                show.fulfill()
            })
        await sync.runForeground()
        await fulfillment(of: [show], timeout: 2)
        let reopened = ServerModelV2Store(fileURL: file)
        XCTAssertEqual(reopened.heldCursor, 23)
        XCTAssertEqual(Set(reopened.snapshot.items.keys), Set((2...23).map { ExactText("arrival-\($0)") }))
        XCTAssertEqual(store.saveCount - seedSaves, 3, "The twenty consecutive arrivals share one durable save.")
    }

    func testAGenuinelyIdleFeedEndsWithTheClientDeadlineError() async throws {
        let api = transport(feedIdleInterval: .milliseconds(250)) { _ in
            StubURLProtocol.Reply(status: 200, headers: ["Content-Type": "text/event-stream"],
                                  chunks: [], staysOpen: true)
        }
        var feed = api.changeFeed(after: 4).makeAsyncIterator()
        let first = try await feed.next()
        XCTAssertEqual(first, .opened(requestID: nil))
        do {
            _ = try await feed.next()
            XCTFail("Expected the client's own idle timeout.")
        } catch ChangeFeedIdleTimeout.expired {
            // The response stayed open and sent no bytes.
        }
    }

    func testRevokedClosingWithAnExplicitIDKeepsSyncRetryable() async throws {
        for frame in ["id: 8\nevent: closing\ndata: {\"reason\":\"revoked\"}\n\n",
                      "id:\nevent: closing\ndata: {\"reason\":\"revoked\"}\n\n"] {
            let api = transport { request in
                if request.value(forHTTPHeaderField: "Accept") != "text/event-stream" {
                    return StubURLProtocol.Reply(status: 200,
                        chunks: [Data(#"{"changes":[],"rev":7,"more":false}"#.utf8)])
                }
                return StubURLProtocol.Reply(status: 200, headers: ["Content-Type": "text/event-stream",
                    "Request-Id": "feed-7"], chunks: [Data(frame.utf8)])
            }
            defer { api.close() }
            let cursor = MemoryRevCursor(7)
            let model = RecordingSyncModel(snapshotRev: { 3 })
            let errors = RecordingErrorLogV2()
            let sync = ChangeFeedSync(transport: api, model: model.using(cursor), errors: errors,
                waitBeforeRetry: { _ in throw CancellationError() })
            await sync.runForeground()
            let report = try XCTUnwrap(errors.reports.first)
            XCTAssertEqual(report.phase, "stream")
            XCTAssertEqual(report.correlation.requestID, "feed-7")
            XCTAssertEqual(report.initiator, .unknown)
            XCTAssertTrue(report.retryable)
            XCTAssertNotEqual(report.reason, .serverReason("revoked"))
            let liveState = await sync.liveState
            XCTAssertEqual(liveState, .paused(.unknown))
            XCTAssertEqual(try cursor.load(), 7)
            XCTAssertEqual(model.rebaselines, 0)
            XCTAssertTrue(model.applied.isEmpty)
        }
    }

    func testAnExpiredFeedCursorIsReportedAsCursorExpired() async throws {
        let api = transport { _ in
            StubURLProtocol.Reply(status: 410, headers: ["Request-Id": "feed-2"],
                                  chunks: [Data(#"{"error":"cursor_expired","retryable":false}"#.utf8)])
        }
        do {
            for try await _ in api.changeFeed(after: 1) {}
            XCTFail("A 410 ends the feed with an error.")
        } catch let error as APIError {
            XCTAssertEqual(error.token, .cursorExpired)
            XCTAssertEqual(error.requestID, "feed-2")
        }
    }

    func testUploadHandleAttachesOnceAndOnlyTheReturnedFileRefDownloads() async throws {
        let server = StagedFileFixture()
        let api = transport(server.respond)
        let files = ClientAPIFiles(transport: api)
        let uploadKey = UUID()
        let name = ExactText("café 100%.bin")
        let upload = try await files.upload(server.bytes, name: name, contentType: "application/octet-stream",
                                            idempotencyKey: uploadKey)
        XCTAssertEqual(upload.name, name)
        XCTAssertEqual(upload.size, UInt64(server.bytes.count))
        let sent = try XCTUnwrap(StubURLProtocol.lock.withLock { StubURLProtocol.seen.first })
        XCTAssertEqual(sent.httpMethod, "POST")
        XCTAssertEqual(sent.value(forHTTPHeaderField: "Idempotency-Key"), uploadKey.uuidString.lowercased())
        XCTAssertEqual(sent.value(forHTTPHeaderField: "Content-Type"), "application/octet-stream")
        XCTAssertEqual(sent.value(forHTTPHeaderField: "Content-Length"), String(server.bytes.count))
        XCTAssertEqual(sent.value(forHTTPHeaderField: "Content-Disposition"),
                       "attachment; filename*=UTF-8''caf%C3%A9%20100%25.bin")

        let write = ClientAPIWrites.reply(itemID: ExactText("i"), text: ExactText("See file"), fileIDs: [upload.handle])
        let reply = try await api.send(APIRequest(method: write.write.method, path: write.write.path,
            body: write.write.body, idempotencyKey: UUID()))
        let entryJSON = try XCTUnwrap(JSONValue.parse(reply.body).uniqueValue(named: "entry"))
        let entry = try APIEntry(json: entryJSON)
        let ref = try XCTUnwrap(entry.files.first)
        XCTAssertNotEqual(ref.fileID.value, upload.handle.value)
        let downloaded = try await files.download(ref.fileID)
        XCTAssertEqual(downloaded, server.bytes)
        let downloadRequest = StubURLProtocol.lock.withLock { StubURLProtocol.seen.last }
        XCTAssertEqual(downloadRequest?.value(forHTTPHeaderField: "Accept"), "*/*")

        do {
            // Deliberately bypass the typed file client to probe the wire contract.
            _ = try await api.send(.get("/v2/files/staged%2F1"))
            XCTFail("An upload handle cannot download bytes.")
        } catch let error as APIError {
            XCTAssertEqual(error.status, 404)
            XCTAssertEqual(error.token, .notFound)
        }
        do {
            try await files.discard(upload.handle)
            XCTFail("An attached upload cannot be discarded.")
        } catch let error as APIError {
            XCTAssertEqual(error.status, 409)
            XCTAssertEqual(error.token, .alreadyClosed)
            XCTAssertEqual(ErrorLogReason.api(error).code, "already_closed")
        }
        do {
            _ = try await api.send(APIRequest(method: write.write.method, path: write.write.path,
                body: write.write.body, idempotencyKey: UUID()))
            XCTFail("An attached upload cannot be used in a second write.")
        } catch let error as APIError {
            XCTAssertEqual(error.status, 400)
            XCTAssertEqual(error.token, .invalidField)
        }
    }

    func testDiscardRemovesAnAbandonedUpload() async throws {
        let server = StagedFileFixture()
        let api = transport(server.respond)
        let files = ClientAPIFiles(transport: api)
        let upload = try await files.upload(server.bytes, name: ExactText("café 100%.bin"),
            contentType: "application/octet-stream", idempotencyKey: UUID())
        try await files.discard(upload.handle)
        let sent = try XCTUnwrap(StubURLProtocol.lock.withLock { StubURLProtocol.seen.last })
        XCTAssertEqual(sent.httpMethod, "DELETE")
        XCTAssertEqual(sent.url?.absoluteString, "https://server.example:8443/v2/files/staged%2F1")

        let write = ClientAPIWrites.reply(itemID: ExactText("i"), text: ExactText("See file"), fileIDs: [upload.handle])
        do {
            _ = try await api.send(APIRequest(method: write.write.method, path: write.write.path,
                body: write.write.body, idempotencyKey: UUID()))
            XCTFail("A discarded upload cannot be attached.")
        } catch let error as APIError {
            XCTAssertEqual(error.status, 400)
            XCTAssertEqual(error.token, .invalidField)
        }
    }

    func testAFileUploadSendsTheRetainedBytesDirectlyFromDisk() async throws {
        let server = StagedFileFixture()
        let api = transport(server.respond)
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try server.bytes.write(to: source, options: .atomic)
        defer { try? FileManager.default.removeItem(at: source) }
        let upload = try await ClientAPIFiles(transport: api).upload(from: source,
            byteCount: UInt64(server.bytes.count), name: ExactText("café 100%.bin"),
            contentType: "application/octet-stream", idempotencyKey: UUID())
        XCTAssertEqual(upload.handle.value, ExactText("staged/1"))
        let sent = try XCTUnwrap(StubURLProtocol.lock.withLock { StubURLProtocol.seen.first })
        XCTAssertEqual(sent.value(forHTTPHeaderField: "Content-Length"), String(server.bytes.count))
        XCTAssertEqual(sent.value(forHTTPHeaderField: "Content-Disposition"),
                       "attachment; filename*=UTF-8''caf%C3%A9%20100%25.bin")
    }

    func testDiskDownloadReturnsTheContentTypeAndWritesTheBytesWithoutABufferedBody() async throws {
        let first = Data([0x89, 0x50, 0x4e, 0x47])
        let second = Data([0x0d, 0x0a, 0x1a, 0x0a])
        let api = transport { _ in
            StubURLProtocol.Reply(status: 200, headers: ["Content-Type": "image/png", "Request-Id": "download"],
                                  chunks: [first, second])
        }
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: destination) }
        let result = try await ClientAPIFiles(transport: api).download(FileDownloadID(ExactText("download/1")),
                                                                     to: destination)
        XCTAssertEqual(result.contentType, "image/png")
        XCTAssertEqual(result.requestID, "download")
        XCTAssertTrue(result.body.isEmpty)
        XCTAssertEqual(try Data(contentsOf: destination), first + second)
    }

    func testDiskDownloadRejectsTheWrongContentTypeAndRemovesTheFile() async throws {
        let api = transport { _ in
            StubURLProtocol.Reply(status: 200, headers: ["Content-Type": "text/plain; charset=utf-8"],
                                  chunks: [Data("abc".utf8)])
        }
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: destination) }
        do {
            _ = try await ClientAPIFiles(transport: api).download(FileDownloadID(ExactText("download/1")),
                to: destination, expectedContentType: "image/png")
            XCTFail("The attachment and HTTP media types must agree.")
        } catch ConversationError.fileMediaTypeMismatch {
            XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        }
    }

    func testPreviouslySavedFileRefStillDecodesWithATypedDownloadID() throws {
        let legacy = Data(#"{"fileID":{"rawValue":"download/1"},"name":{"rawValue":"file.bin"},"size":3,"sha256":"hash"}"#.utf8)
        let ref = try JSONDecoder().decode(APIFileRef.self, from: legacy)
        XCTAssertEqual(ref.fileID, FileDownloadID(ExactText("download/1")))
        let saved = try JSONEncoder().encode(ref)
        XCTAssertEqual(try JSONDecoder().decode(APIFileRef.self, from: saved), ref)
    }
}

/// One staged file under the URL protocol's lock. The attachment consumes the
/// staging handle and gives the entry a different ID for its download.
private final class StagedFileFixture {
    private enum State { case absent, staged, attached }

    private var state = State.absent
    let bytes = Data([0, 255, 7])
    private let digest = String(repeating: "a", count: 64)

    func respond(_ request: URLRequest) -> StubURLProtocol.Reply {
        let path = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.percentEncodedPath
        switch (request.httpMethod, path) {
        case ("POST", "/v2/files"):
            guard body(of: request) == bytes else {
                return json(400, #"{"error":"invalid_field","retryable":false}"#)
            }
            state = .staged
            return json(201, #"{"file_id":"staged/1","name":"café 100%.bin","size":3,"sha256":"\#(digest)"}"#)
        case ("POST", "/v2/items/i/replies"):
            guard state == .staged, let body = body(of: request),
                  let decoded = try? JSONValue.parse(body),
                  decoded.uniqueValue(named: "file_ids")?.arrayValues == [.string(ExactText("staged/1"))] else {
                return json(400, #"{"error":"invalid_field","field":"file_ids","retryable":false}"#)
            }
            state = .attached
            return json(200, #"{"rev":2,"entry":{"entry_id":"reply","item_id":"i","rev":2,"position":1,"kind":"reply","author":"person","request_revision":1,"files":[{"file_id":"download/1","name":"café 100%.bin","size":3,"sha256":"\#(digest)"}]}}"#)
        case ("GET", "/v2/files/download%2F1") where state == .attached:
            return .init(status: 200, headers: ["Content-Type": "application/octet-stream"], chunks: [bytes])
        case ("DELETE", "/v2/files/staged%2F1") where state == .staged:
            state = .absent
            return .init(status: 204, chunks: [])
        case ("DELETE", "/v2/files/staged%2F1") where state == .attached:
            return json(409, #"{"error":"already_closed","retryable":false}"#)
        default:
            return json(404, #"{"error":"not_found","retryable":false}"#)
        }
    }

    private func body(of request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var bytes = Data()
        let capacity = 1024
        var buffer = [UInt8](repeating: 0, count: capacity)
        while true {
            let count = stream.read(&buffer, maxLength: capacity)
            if count < 0 { return nil }
            if count == 0 { return bytes }
            bytes.append(contentsOf: buffer.prefix(count))
        }
    }

    private func json(_ status: Int, _ value: String) -> StubURLProtocol.Reply {
        .init(status: status, headers: ["Content-Type": "application/json"], chunks: [Data(value.utf8)])
    }
}
