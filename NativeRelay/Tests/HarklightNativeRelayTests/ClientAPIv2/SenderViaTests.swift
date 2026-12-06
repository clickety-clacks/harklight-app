import AttentionDomain
import Foundation
@testable import HarklightNativeRelay
import XCTest

/// The sender label is a friendly name the agent picks; `via` is the proven
/// connection the item or Chat entry came through.
final class SenderViaTests: XCTestCase {
    private let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
                                           personID: ExactText("person-A"), deviceID: ExactText("installation-A"))
    private let deviceVia = #""via":{"kind":"device","label":"Build Host Tightbeam","id":"conn-7"}"#

    private func via(_ kind: String, _ label: String) -> APIVia {
        APIVia(kind: kind, label: ExactText(label), id: ExactText("conn"))
    }

    // MARK: Display rule

    func testLabelIsFollowedByTheConnection() {
        XCTAssertEqual(SenderLine.text(label: "Claude Code", via: via("device", "Build Host Tightbeam")),
                       "Claude Code · via Build Host Tightbeam")
        XCTAssertEqual(SenderLine.text(label: "Release bot", via: via("connector", "Connector")),
                       "Release bot · via Connector")
    }

    func testLabelMatchingTheConnectionIsShownOnce() {
        XCTAssertEqual(SenderLine.text(label: "Build Host Tightbeam", via: via("device", "Build Host Tightbeam")),
                       "Build Host Tightbeam")
        XCTAssertEqual(SenderLine.text(label: "  build host TIGHTBEAM ", via: via("device", "Build Host Tightbeam")),
                       "  build host TIGHTBEAM ", "Trimmed, case-insensitive match; the label stays as sent.")
        XCTAssertEqual(SenderLine.text(label: "Harklight", via: via("harklight", "Harklight")), "Harklight")
    }

    func testMissingConnectionShowsTheLabelAloneWithNoPlaceholder() {
        XCTAssertEqual(SenderLine.text(label: "Claude Code", via: nil), "Claude Code")
    }

    func testOldPrefixedLabelsAreShownVerbatim() {
        XCTAssertEqual(SenderLine.text(label: "app:tightbeam/harklight-pdo", via: nil),
                       "app:tightbeam/harklight-pdo")
        XCTAssertEqual(SenderLine.text(label: "app:tightbeam/harklight-pdo", via: via("device", "Build Host Tightbeam")),
                       "app:tightbeam/harklight-pdo · via Build Host Tightbeam")
    }

    func testConnectionIdIsNeverShown() {
        let line = SenderLine.text(label: "Claude Code",
                                   via: APIVia(kind: "device", label: ExactText("Laptop"), id: ExactText("conn-secret-id")))
        XCTAssertFalse(line.contains("conn-secret-id"))
    }

    // MARK: Harklight notices

    func testOnlyTheHarklightKindMarksAGenuineNotice() {
        XCTAssertTrue(via("harklight", "Harklight").isHarklightNotice)
        XCTAssertFalse(via("device", "Harklight").isHarklightNotice, "A connection label never marks a notice.")
        XCTAssertFalse(via("connector", "app:harklight/notices").isHarklightNotice)
        XCTAssertFalse(via("Harklight", "Harklight").isHarklightNotice, "The kind is matched exactly.")
    }

    // MARK: Decoding

    func testItemsDecodeViaBesideTheSender() throws {
        let item = try APIItem(json: V2Fixture.json(V2Fixture.item("i", rev: 1, rankKey: "a", extra: deviceVia)))
        XCTAssertEqual(item.sender, ExactText("agent-app"))
        XCTAssertEqual(item.via, APIVia(kind: "device", label: ExactText("Build Host Tightbeam"), id: ExactText("conn-7")))

        let shared = try APIItem(json: V2Fixture.json(V2Fixture.item("s", rev: 2, rankKey: "b",
            extra: #""shared":{"shared_id":"room","chat_writable":true,"can_answer":true,"answer_policy":{"kind":"first"},"members":[],"answers":[]},"via":{"kind":"connector","label":"Connector"}"#)))
        XCTAssertEqual(shared.via, APIVia(kind: "connector", label: ExactText("Connector"), id: nil))
    }

    func testItemsFromOlderServersHaveNoVia() throws {
        let item = try APIItem(json: V2Fixture.json(V2Fixture.item("i", rev: 1, rankKey: "a")))
        XCTAssertNil(item.via)
    }

    func testEntriesDecodeVia() throws {
        let agent = try APIEntry(json: V2Fixture.json(
            #"{"entry_id":"e1","item_id":"i","rev":2,"position":1,"kind":"reply","author":"origin","at_ms":10,"request_revision":1,"text":"hi","files":[],"via":{"kind":"harklight","label":"Harklight","id":"server"}}"#))
        XCTAssertEqual(agent.via?.kind, "harklight")
        XCTAssertEqual(agent.via?.label, ExactText("Harklight"))

        let person = try APIEntry(json: V2Fixture.json(V2Fixture.entry("e2", item: "i", rev: 3, position: 2, author: "person")))
        XCTAssertNil(person.via)
    }

    func testViaSurvivesTheSavedModel() throws {
        let item = try APIItem(json: V2Fixture.json(V2Fixture.item("i", rev: 1, rankKey: "a", extra: deviceVia)))
        let decoded = try JSONDecoder().decode(APIItem.self, from: JSONEncoder().encode(item))
        XCTAssertEqual(decoded.via, item.via)
    }

    // MARK: Projection

    func testFeedItemsAndEntriesCarryViaToTheMessageAndChat() throws {
        let store = ServerModelV2Store(fileURL: nil)
        try store.apply(kind: "item", rev: 1, data: V2Fixture.json(V2Fixture.item("i", rev: 1, rankKey: "a",
            chat: #"{"available":true,"started":true}"#, extra: deviceVia)))
        try store.open("i")
        let entry = #"{"entry_id":"e1","item_id":"i","rev":2,"position":1,"kind":"reply","author":"origin","at_ms":10,"request_revision":1,"text":"hi","files":[],"via":{"kind":"device","label":"Laptop"}}"#
        try store.apply(kind: "entry", rev: 2, data: V2Fixture.json(entry))
        try store.apply(kind: "entry", rev: 3, data: V2Fixture.json(
            V2Fixture.entry("e2", item: "i", rev: 3, position: 2, author: "person")))

        let cached = ServerModelV2Projection.cachedState(store.snapshot, identity: identity)
        let key = RequestKey(accountScope: identity.personID, senderID: ExactText("agent-app"), messageID: ExactText("i"))
        XCTAssertEqual(cached.requests[key]?.via?.label, ExactText("Build Host Tightbeam"))
        let turns = try XCTUnwrap(cached.conversations[key]?.turns)
        XCTAssertEqual(turns.map { $0.via?.label }, [ExactText("Laptop"), nil])

        let context = ProfileContext(identity: identity, transportMode: .relay)
        let repository = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        try repository.restoreCachedServerState(cached, context: context)
        let port = AttentionDomainPort(store: repository)
        let presented = try XCTUnwrap(port.observe(context: port.context).requests.first)
        XCTAssertEqual(presented.via?.label, ExactText("Build Host Tightbeam"))
    }
}
