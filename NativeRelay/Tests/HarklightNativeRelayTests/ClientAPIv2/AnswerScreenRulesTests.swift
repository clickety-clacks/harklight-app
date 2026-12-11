import AttentionDomain
import Foundation
import XCTest

/// A client API v2 client renders sender answer screens up to the Server's
/// published limits. One it still cannot show is unsupported, and the message
/// is shown as the update placeholder.
final class AnswerScreenRulesTests: XCTestCase {
    private let document = #"{"schema":"attention-client.ui/1","requires":["scene/1","result/1"],"illustrations":[],"inputs":[],"open":{"kind":"text","text":"Ready?","style":"body"},"resolved":{"kind":"text","text":"Done","style":"body"},"submission":{"label":"Done","result":{"kind":"literal","value":null}}}"#

    private func json(_ text: String) throws -> JSONValue { try JSONValue.parse(Data(text.utf8)) }

    private func v2(documentBytes: Int) -> AnswerScreenRules {
        var limits = SenderDocumentLimits.builtIn
        limits.documentBytes = documentBytes
        return AnswerScreenRules(limits: limits)
    }

    private func isSender(_ interface: RequestInterface) -> Bool {
        if case .sender = interface { return true }
        return false
    }

    func testAScreenAtThePublishedLimitRendersAndOneOverItIsUnsupported() throws {
        let screen = try json(document)
        let size = screen.jsonString.utf8.count
        XCTAssertTrue(isSender(RequestInterface.recognize(screen, rules: v2(documentBytes: size))),
                      "At the cap, the screen renders.")
        XCTAssertEqual(RequestInterface.recognize(screen, rules: v2(documentBytes: size - 1)),
                       .unsupported(.unfamiliar), "Over the cap, it is the update placeholder.")
    }

    func testAnUnknownSchemaOrAMalformedScreenIsUnsupported() throws {
        for screen in [#"{"schema":"attention-client.ui/9","anything":true}"#,
                       #"{"schema":"attention-client.ui/1","requires":"not-a-list"}"#] {
            XCTAssertEqual(RequestInterface.recognize(try json(screen), rules: AnswerScreenRules(limits: .builtIn)),
                           .unsupported(.unfamiliar))
            XCTAssertEqual(RequestInterface.recognize(try json(screen), rules: .today), .unsupported(.unfamiliar))
        }
    }

    func testAPlainMessageWithoutAScreenGetsThePlainReply() throws {
        XCTAssertEqual(RequestInterface.recognize(nil, rules: AnswerScreenRules(limits: .builtIn)), .plainReply)
    }

    func testThePublishedLimitsAreReadByTheirServerNames() throws {
        let published = #"{"document_bytes":262144,"requires":16,"illustrations":128,"primitives_per_illustration":2048,"primitives_total":4096,"inputs":64,"actions":256,"scene_nodes":1024,"scene_depth":32,"result_nodes":1024,"result_depth":32,"result_point_path":32,"array_items":1024,"object_members":512,"identifier_bytes":256}"#
        let limits = try XCTUnwrap(SenderDocumentLimits(answerUILimits: try json(published)))
        XCTAssertEqual(limits.documentBytes, 262_144)
        XCTAssertEqual(limits.identifierBytes, 256)
        XCTAssertNil(SenderDocumentLimits(answerUILimits: try json(#"{"document_bytes":1}"#)),
                     "A partial set is not used.")
    }
}
