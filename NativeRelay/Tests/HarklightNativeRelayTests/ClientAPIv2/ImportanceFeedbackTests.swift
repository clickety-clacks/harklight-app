import AttentionDomain
import Foundation
@testable import HarklightNativeRelay
import XCTest

/// A real Server answers the importance routes as unknown without the
/// feature and records nothing, so only a stand-in can show that no request
/// was sent.
final class ImportanceFeedbackTests: XCTestCase {
    func testNothingIsSentWithoutTheFeature() async throws {
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
                                       personID: ExactText("person"), deviceID: ExactText("device"))
        let context = ProfileContext(identity: identity, transportMode: .relay)
        let server = FakeClientAPIServer()
        server.meBody = #"{"account":{"state":"active"},"features":{"seen":true},"limits":{}}"#
        let connection = try ClientAPIv2Connection(transport: server, repository: ClientRepository(context: context,
            persistence: MemoryPendingActionPersistence()), context: context, directory: nil,
            errors: RecordingErrorLogV2())
        _ = try await connection.refreshMe()

        try await connection.reportOpened(itemID: ExactText("i"), requestRevision: 1, context: .other)
        let marked = try await connection.setImportanceMark(.buried, itemID: ExactText("i"), requestRevision: 1,
                                                            context: .other)
        XCTAssertFalse(marked)
        XCTAssertEqual(server.received.map(\.path), ["/v2/me"])
    }
}
