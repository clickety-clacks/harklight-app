import AttentionDomain
import Foundation
@testable import HarklightNativeRelay
import XCTest

/// Review L-27: the answer-screen rules from `GET /v2/me` are in force before
/// the first v2 projection.
final class ServerModelV2PresentationTests: XCTestCase {
    private let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
                                           personID: ExactText("person-A"), deviceID: ExactText("installation-A"))
    private let screen = #"{"schema":"attention-client.ui/1","requires":["scene/1","result/1"],"illustrations":[],"inputs":[],"open":{"kind":"text","text":"Ready?","style":"body"},"resolved":{"kind":"text","text":"Done","style":"body"},"submission":{"label":"Done","result":{"kind":"literal","value":null}}}"#
    private func me(documentBytes: Int) throws -> APIMe {
        let limits = #"{"document_bytes":\#(documentBytes),"requires":16,"illustrations":128,"primitives_per_illustration":2048,"primitives_total":4096,"inputs":64,"actions":256,"scene_nodes":1024,"scene_depth":32,"result_nodes":1024,"result_depth":32,"result_point_path":32,"array_items":1024,"object_members":512,"identifier_bytes":256}"#
        return try APIMe(json: V2Fixture.json(#"{"account":{"state":"active"},"features":{},"limits":{"upload_cap_bytes_per_file":1,"inline_decoded_bytes_per_entry":1,"answer_ui_limits":\#(limits),"retention_days":30}}"#))
    }

    private func model() throws -> ServerModelV2 {
        let store = ServerModelV2Store(fileURL: nil)
        try store.apply(kind: "item", rev: 1, data: V2Fixture.json(V2Fixture.item(
            "item-1", rev: 1, rankKey: "a", message: #"{"title":"Question","answer_ui":\#(screen)}"#)))
        return store.snapshot
    }

    private func projectedRequest(_ presentation: ServerModelV2Presentation,
                                  identity: ProfileIdentity) throws -> PresentedRequest {
        let context = ProfileContext(identity: identity, transportMode: .relay)
        let repository = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        try repository.restoreCachedServerState(presentation.cachedState(model(), identity: identity), context: context)
        let port = AttentionDomainPort(store: repository)
        return try XCTUnwrap(port.observe(context: port.context).requests.first)
    }

    func testTheModelIsNotProjectedBeforeTheRulesAreRead() throws {
        let presentation = ServerModelV2Presentation()
        XCTAssertFalse(presentation.hasRules)
        XCTAssertThrowsError(try presentation.cachedState(model(), identity: identity)) {
            XCTAssertEqual($0 as? ServerModelV2Presentation.PresentationError, .rulesNotRead)
        }
    }

    func testThePublishedLimitsDecideHowTheProjectedScreenIsShown() throws {
        let size = Data(try V2Fixture.json(screen).jsonString.utf8).count
        let presentation = ServerModelV2Presentation()

        presentation.apply(try me(documentBytes: size))
        let atCap = try projectedRequest(presentation, identity: identity)
        guard case .sender = atCap.projection else { return XCTFail("At the published cap, the screen renders.") }

        presentation.apply(try me(documentBytes: size - 1))
        let overCap = try projectedRequest(presentation, identity: identity)
        guard case let .compatibility(actions) = overCap.projection else {
            return XCTFail("Over the cap, the screen degrades to the plain reply.")
        }
        XCTAssertEqual(actions.map(\.id), [ExactText("reply")])
        XCTAssertTrue(overCap.customAnswerScreenNotShown)
    }

    func testAccountsKeepTheirOwnLimitsAcrossInterleavedProjectionAndOfflineReopen() throws {
        let size = Data(try V2Fixture.json(screen).jsonString.utf8).count
        let other = ProfileIdentity(trustedRelayAuthority: identity.trustedRelayAuthority,
                                    personID: ExactText("person-B"), deviceID: ExactText("installation-B"))
        let loose = try me(documentBytes: size)
        let strict = try me(documentBytes: size - 1)
        let first = ServerModelV2Presentation(savedMe: loose)
        let second = ServerModelV2Presentation(savedMe: strict)
        XCTAssertFalse(try projectedRequest(first, identity: identity).customAnswerScreenNotShown)
        XCTAssertTrue(try projectedRequest(second, identity: other).customAnswerScreenNotShown)
        first.apply(loose)
        XCTAssertTrue(try projectedRequest(second, identity: other).customAnswerScreenNotShown)
        XCTAssertFalse(try projectedRequest(ServerModelV2Presentation(savedMe: loose),
                                            identity: identity).customAnswerScreenNotShown)
    }

    func testASavedReadPutsTheRulesInForceAtLaunch() throws {
        let saved = try me(documentBytes: 262_144)
        let presentation = ServerModelV2Presentation(savedMe: saved)
        XCTAssertTrue(presentation.hasRules)
        let cached = try presentation.cachedState(model(), identity: identity)
        XCTAssertEqual(cached.answerScreenRules.limits.documentBytes, 262_144)
        XCTAssertTrue(cached.answerScreenRules.degradesUnshowableScreens)
    }

    func testAnIncompleteLimitSetStillUsesTheV2RulesWithTheBuiltInLimits() throws {
        let me = try APIMe(json: V2Fixture.json(#"{"account":{"state":"active"},"features":{},"limits":{"answer_ui_limits":{"document_bytes":5}}}"#))
        XCTAssertNil(me.answerUILimits)
        let presentation = ServerModelV2Presentation(savedMe: me)
        XCTAssertEqual(try presentation.cachedState(model(), identity: identity).answerScreenRules,
                       AnswerScreenRules(limits: .builtIn, degradesUnshowableScreens: true))
    }

    func testUploadCapDistinguishesNumericUnlimitedAndMissing() throws {
        let presentation = ServerModelV2Presentation(savedMe: try me(documentBytes: 262_144))
        XCTAssertEqual(presentation.uploadCap, .bytes(1))
        let unlimited = try APIMe(json: V2Fixture.json(#"{"limits":{"upload_cap_bytes_per_file":"none"}}"#))
        presentation.apply(unlimited)
        XCTAssertEqual(presentation.uploadCap, .unlimited)
        let missing = try APIMe(json: V2Fixture.json(#"{"limits":{}}"#))
        presentation.apply(missing)
        XCTAssertNil(presentation.uploadCap)
    }
}
