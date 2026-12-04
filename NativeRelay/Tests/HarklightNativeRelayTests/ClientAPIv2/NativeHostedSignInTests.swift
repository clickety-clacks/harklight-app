import AttentionDomain
import CryptoKit
import Foundation
@testable import HarklightNativeRelay
import XCTest

private actor HostedExchangeStub: ClientAPITransport {
    let failure: APIError?
    private(set) var requests: [APIRequest] = []
    init(failure: APIError? = nil) { self.failure = failure }
    func send(_ request: APIRequest) async throws -> APIResponse {
        requests.append(request)
        if let failure { throw failure }
        return APIResponse(status: 200, requestID: nil, body: Data(
            #"{"person_id":"person","device_id":"device","duplicate":false,"method":"link_token","display_name":"Test Person","email":"person@example.test"}"#.utf8))
    }
    nonisolated func changeFeed(after: Rev) -> AsyncThrowingStream<FeedEvent, any Error> {
        AsyncThrowingStream { $0.finish() }
    }
    func changeBatch(after: Rev) async throws -> FeedBatch { throw URLError(.unsupportedURL) }
}

final class NativeHostedSignInTests: XCTestCase {
    private func url(server: String = "https://EXAMPLE.test:443/", token: String = "opaque+/= token") throws -> URL {
        var value = URLComponents(string: "harklight://hosted-signin")!
        value.queryItems = [URLQueryItem(name: "server", value: server), URLQueryItem(name: "token", value: token)]
        return try XCTUnwrap(value.url)
    }

    func testSetupLinkPreservesOpaqueTokenAndNormalizesHTTPSOrigin() throws {
        let link = try NativeHostedSignInLink(url: url())
        XCTAssertEqual(link.origin.absoluteString, "https://example.test")
        XCTAssertEqual(link.token, "opaque+/= token")
        XCTAssertEqual(try NativeHostedSignInLink(url: url(server: "https://example.test:8443")).origin.port, 8443)
    }

    func testRejectsNonOriginAndNonHTTPSBeforeExchange() throws {
        for server in ["http://example.test", "https://example.test/path", "https://user@example.test",
                       "https://user:pass@example.test", "https://example.test?x=y", "https://example.test#x",
                       "https://example.test:0", "https://example.test:65536", "https:///", "example.test"] {
            XCTAssertThrowsError(try NativeHostedSignInLink(url: url(server: server)), server)
        }
    }

    func testRejectsMissingOrAmbiguousLinkParameters() throws {
        for raw in ["harklight://hosted-signin", "harklight://hosted-signin?server=https://example.test",
                    "harklight://hosted-signin?server=https://example.test&token=",
                    "harklight://hosted-signin?server=https://example.test&token=a&token=b",
                    "harklight://hosted-signin?server=https://example.test&server=https://other.test&token=a",
                    "harklight://hosted-signin?server=https://example.test&token=a&account_label=someone",
                    "harklight://hosted-signin/path?server=https://example.test&token=a",
                    "harklight://user@hosted-signin?server=https://example.test&token=a",
                    "harklight://hosted-signin:42?server=https://example.test&token=a",
                    "harklight://hosted-signin?server=https://example.test&token=a#fragment",
                    "https://hosted-signin?server=https://example.test&token=a"] {
            XCTAssertThrowsError(try NativeHostedSignInLink(url: XCTUnwrap(URL(string: raw))), raw)
        }
    }

    func testExchangeUsesDeviceProofBoundToTokenAndKeepsAppGeneratedBearer() async throws {
        let stub = HostedExchangeStub()
        let token = "opaque-token"
        let session = try await NativeSignInAPI(transport: stub).redeemHostedLink(
            NativeHostedSignInLink(url: url(token: token)), label: "Phone")
        let requests = await stub.requests
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(request.path, "/v2/auth/sign-in")
        XCTAssertEqual(request.method, .post)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.body)) as? [String: String])
        XCTAssertEqual(Set(fields.keys), ["method", "token", "label", "public_key", "session_hash", "signature"])
        XCTAssertEqual(fields["method"], "link_token")
        XCTAssertEqual(fields["token"], token)
        XCTAssertEqual(fields["label"], "Phone")
        XCTAssertEqual(fields["session_hash"], NativeSessionProof.commitment(session.proof.bearer))
        let key = try P256.Signing.PublicKey(derRepresentation: decode(XCTUnwrap(fields["public_key"])))
        let signature = try P256.Signing.ECDSASignature(derRepresentation: decode(XCTUnwrap(fields["signature"])))
        XCTAssertTrue(key.isValidSignature(signature, for: session.proof.signInMessage(reference: token)))
        XCTAssertFalse(key.isValidSignature(signature, for: session.proof.signInMessage(reference: "different")))
        XCTAssertEqual(session.result.personID, "person")
        XCTAssertEqual(session.result.deviceID, "device")
        XCTAssertEqual(session.result.displayName, "Test Person")
        XCTAssertEqual(session.result.email, "person@example.test")
        XCTAssertEqual(session.result.method, .linkToken)
    }

    func testDistinctContractErrorsPropagateWithoutAutomaticRetry() async throws {
        for (status, wire, expected) in [(401, "link_expired", APIErrorToken.linkExpired),
                                         (409, "link_used", .linkUsed), (401, "link_invalid", .linkInvalid),
                                         (404, "not_found", .notFound)] {
            let failure = APIError(status: status, body: Data("{\"error\":\"\(wire)\",\"retryable\":false}".utf8),
                                   requestID: nil, retryAfter: nil)
            let stub = HostedExchangeStub(failure: failure)
            do {
                _ = try await NativeSignInAPI(transport: stub).redeemHostedLink(
                    NativeHostedSignInLink(url: url()), label: "Phone")
                XCTFail("Expected refusal")
            } catch let error as APIError {
                XCTAssertEqual(error.token, expected)
                XCTAssertFalse(error.retryable)
            }
            let requests = await stub.requests
            XCTAssertEqual(requests.count, 1)
        }
    }

    private func decode(_ value: String) throws -> Data {
        var encoded = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        encoded += String(repeating: "=", count: (4 - encoded.count % 4) % 4)
        return try XCTUnwrap(Data(base64Encoded: encoded))
    }
}
