import AttentionDomain
import Foundation
@testable import HarklightNativeRelay
import XCTest

/// What the person chose on a UI/1 answer, with a note on any pick
/// (`features.ui1_selections`, `docs/client-api-v2.md` UI1Selections).
final class UI1SelectionsTests: XCTestCase {
    private let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
                                           personID: ExactText("person-A"), deviceID: ExactText("installation-A"))
    /// A picture pick, a written choice, a typed field and a point.
    private let screen = #"{"schema":"attention-client.ui/1","requires":["scene/1","result/1","illustration/1","response/1","text/1","point/1"],"illustrations":[{"id":"map","label":"Map","width":100,"height":100,"primitives":[]}],"inputs":[{"kind":"response","id":"pick","label":"Pick one","actions":[{"id":"first","label":"First","kind":"value","value":"first","illustration":"map"},{"id":"second","label":"Second","kind":"value","value":"second"},{"id":"write","label":"Something else","kind":"text"}]},{"kind":"text","id":"why","label":"Why"},{"kind":"point","id":"where","label":"Where","illustration":"map"}],"open":{"kind":"stack","axis":"vertical","children":[{"kind":"input","id":"pick","layout":"cards"},{"kind":"input","id":"why","layout":"editor"},{"kind":"input","id":"where","layout":"diagram"}]},"resolved":{"kind":"text","text":"Done","style":"body"},"submission":{"label":"Send","result":{"kind":"object","members":[{"name":"pick","value":{"kind":"input","id":"pick"}},{"name":"why","value":{"kind":"input","id":"why"}},{"name":"where","value":{"kind":"input","id":"where"}}]}}}"#

    private func json(_ text: String) throws -> JSONValue { try JSONValue.parse(Data(text.utf8)) }

    private func submission(_ inputs: [TypedInputRecord]) -> Submission {
        Submission(requestKey: RequestKey(accountScope: identity.personID, senderID: ExactText("agent-app"),
                                          messageID: ExactText("item-1")),
                   answer: .object([JSONMember("pick", .string(ExactText("first")))]), answerKind: nil,
                   intentID: UUID(), operationID: UUID(), operation: .null, typedInputs: inputs,
                   descriptorFingerprint: "", contentFingerprint: "", requestRevision: 2,
                   answerUISchema: ExactText("attention-client.ui/1"))
    }

    private func body(_ inputs: [TypedInputRecord], selections: Bool) throws -> String {
        let write = try ClientAPIWrites.answer(submission(inputs), ui1Selections: selections)
        return String(decoding: write.write.body ?? Data(), as: UTF8.self)
    }

    private func me(_ features: String) throws -> APIMe {
        try APIMe(json: json(#"{"account":{"state":"active"},"features":"# + features + #","limits":{}}"#))
    }

    // MARK: The flag

    func testTheFlagIsOnOnlyWhenTheServerSaysTrue() throws {
        XCTAssertFalse(AnswerScreenRules.v2(try me("{}")).ui1Selections, "Absent")
        XCTAssertFalse(AnswerScreenRules.v2(try me(#"{"ui1_selections":false}"#)).ui1Selections)
        XCTAssertTrue(AnswerScreenRules.v2(try me(#"{"ui1_selections":true}"#)).ui1Selections)
        XCTAssertFalse(AnswerScreenRules.today.ui1Selections)
    }

    // MARK: Writes

    func testWithTheFlagOffTheAnswerSendsOnlyItsResult() throws {
        let inputs: [TypedInputRecord] = [.responseNote(input: ExactText("pick"), action: ExactText("first"),
                                                        note: ExactText("The brighter one"))]
        XCTAssertEqual(try body(inputs, selections: false),
                       #"{"request_revision":2,"result":{"pick":"first"}}"#,
                       "An older Server refuses `selections`, so it is never sent.")
    }

    func testWithTheFlagOnTheAnswerSendsEachPickAndItsNote() throws {
        let inputs: [TypedInputRecord] = [
            .responseNote(input: ExactText("pick"), action: ExactText("first"), note: ExactText("  The brighter one\n")),
            .text(input: ExactText("why"), text: ExactText("Light")),
            .point(input: ExactText("where"), point: PointValue(x: 120, y: 480))
        ]
        XCTAssertEqual(try body(inputs, selections: true),
                       #"{"request_revision":2,"result":{"pick":"first"},"selections":[{"input":"pick","action":"first","note":"The brighter one"},{"input":"why","text":"Light"},{"input":"where","point":{"x":120,"y":480}}]}"#)
    }

    func testAPickWithoutANoteOrWithABlankOneSendsNoNote() throws {
        XCTAssertEqual(try body([.responseValue(input: ExactText("pick"), action: ExactText("second"))], selections: true),
                       #"{"request_revision":2,"result":{"pick":"first"},"selections":[{"input":"pick","action":"second"}]}"#)
        XCTAssertEqual(try body([.responseNote(input: ExactText("pick"), action: ExactText("second"), note: ExactText(" \n"))],
                                selections: true),
                       #"{"request_revision":2,"result":{"pick":"first"},"selections":[{"input":"pick","action":"second"}]}"#)
    }

    func testAWrittenChoiceSendsItsText() throws {
        XCTAssertEqual(try body([.responseText(input: ExactText("pick"), action: ExactText("write"), text: ExactText("Neither"))],
                                selections: true),
                       #"{"request_revision":2,"result":{"pick":"first"},"selections":[{"input":"pick","action":"write","text":"Neither"}]}"#)
    }

    func testARefusedAnswerWithSelectionsIsRecognised() throws {
        let write = try ClientAPIWrites.answer(submission([.responseValue(input: ExactText("pick"), action: ExactText("first"))]),
                                               ui1Selections: true)
        XCTAssertTrue(ClientAPIWrites.hasSelections(write.write))
        let plain = try ClientAPIWrites.answer(submission([.responseValue(input: ExactText("pick"), action: ExactText("first"))]))
        XCTAssertFalse(ClientAPIWrites.hasSelections(plain.write))
    }

    /// The same path a tap takes: the port keeps the note with the pick, and
    /// a queued answer replays to the same write from storage.
    func testThePortKeepsANoteWithThePickAndItReplaysFromStorage() throws {
        let model = ServerModelV2Store(fileURL: nil)
        try model.apply(kind: "item", rev: 1, data: V2Fixture.json(V2Fixture.item("item-1", rev: 1, rankKey: "a",
            message: #"{"title":"Q","answer_ui":\#(screen)}"#)))
        let context = ProfileContext(identity: identity, transportMode: .relay)
        let repository = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        try repository.restoreCachedServerState(
            ServerModelV2Projection.cachedState(model.snapshot, identity: identity), context: context)
        let port = AttentionDomainPort(store: repository)
        let key = RequestKey(accountScope: identity.personID, senderID: ExactText("agent-app"), messageID: ExactText("item-1"))
        let selector = try XCTUnwrap(port.inspect(context: port.context, request: key).requests.first?.selector)
        let receipt = try port.submit(SubmitIntent(context: port.context, selector: selector, intentID: UUID(), inputs: [
            .responseNote(input: ExactText("pick"), action: ExactText("first"), note: ExactText("The brighter one")),
            .text(input: ExactText("why"), text: ExactText("Light")),
            .point(input: ExactText("where"), point: PointValue(x: 1, y: 2))
        ]))
        let sent = try XCTUnwrap(repository.lookupIntent(receipt.intentID, context: context))
        let stored = try JSONDecoder().decode(Submission.self, from: JSONEncoder().encode(sent))
        let body = String(decoding: try ClientAPIWrites.answer(stored, ui1Selections: true).write.body ?? Data(),
                          as: UTF8.self)
        XCTAssertEqual(body, #"{"request_revision":1,"result":{"pick":"first","why":"Light","where":{"x":1,"y":2}},"selections":[{"input":"pick","action":"first","note":"The brighter one"},{"input":"why","text":"Light"},{"input":"where","point":{"x":1,"y":2}}]}"#)
    }

    // MARK: Reads

    func testTheTerminalsSelectionsReachTheRequestWithTheirNote() throws {
        let model = ServerModelV2Store(fileURL: nil)
        try model.apply(kind: "item", rev: 1, data: V2Fixture.json(V2Fixture.item("item-1", rev: 1, rankKey: "a",
            message: #"{"title":"Q","answer_ui":\#(screen)}"#,
            terminal: #"{"state":"answered","at_ms":9,"answer":{"kind":"result","value":{"pick":"first"}},"selections":[{"input":"pick","action":"first","note":"The brighter one"},{"input":"why","text":"Light"},{"input":"where","point":{"x":120,"y":480}},{"action":"no-input"},{"input":"gone","action":"x"}]}"#)))
        let state = try ServerModelV2Projection.cachedState(model.snapshot, identity: identity)
        let key = RequestKey(accountScope: identity.personID, senderID: ExactText("agent-app"), messageID: ExactText("item-1"))
        XCTAssertEqual(state.remoteStates[key]?.selections, [
            UI1Selection(input: ExactText("pick"), action: ExactText("first"), note: ExactText("The brighter one")),
            UI1Selection(input: ExactText("why"), text: ExactText("Light")),
            UI1Selection(input: ExactText("where"), point: PointValue(x: 120, y: 480)),
            UI1Selection(input: ExactText("gone"), action: ExactText("x"))
        ], "An element without an input id is left out; the rest are kept as served.")

        let context = ProfileContext(identity: identity, transportMode: .relay)
        let repository = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        try repository.restoreCachedServerState(state, context: context)
        let request = try XCTUnwrap(AttentionDomainPort(store: repository)
            .inspect(context: AttentionDomainPort(store: repository).context, request: key).requests.first)
        let picks = try XCTUnwrap(request.answeredSelections)
        XCTAssertEqual(picks.inputs[ExactText("pick")]?.selectedActionID, ExactText("first"))
        XCTAssertEqual(picks.inputs[ExactText("pick")]?.note, ExactText("The brighter one"))
        XCTAssertEqual(picks.inputs[ExactText("why")]?.text, ExactText("Light"))
        XCTAssertEqual(picks.inputs[ExactText("where")]?.point, PointValue(x: 120, y: 480))
    }

    func testAPointServedAsANumberWithAFractionStillShows() throws {
        XCTAssertEqual(UI1Selection.list(try json(#"[{"input":"where","point":{"x":120.0,"y":480.4}}]"#)),
                       [UI1Selection(input: ExactText("where"), point: PointValue(x: 120, y: 480))])
    }

    /// The inbox projects only what changed; a terminal whose selections
    /// change is a change, so the pick shown is never a stale one.
    func testTheIncrementalProjectorPicksUpChangedSelections() throws {
        let model = ServerModelV2Store(fileURL: nil)
        let key = RequestKey(accountScope: identity.personID, senderID: ExactText("agent-app"), messageID: ExactText("item-1"))
        func terminal(_ selections: String) -> String {
            #"{"state":"answered","at_ms":9,"answer":{"kind":"result","value":{"pick":"first"}}"# + selections + "}"
        }
        try model.apply(kind: "item", rev: 1, data: V2Fixture.json(V2Fixture.item("item-1", rev: 1, rankKey: "a",
            message: #"{"title":"Q","answer_ui":\#(screen)}"#, terminal: terminal(""))))
        let projector = ServerModelV2Projector()
        XCTAssertNil(projector.cachedState(model.snapshot, identity: identity).remoteStates[key]?.selections)

        try model.apply(kind: "item", rev: 2, data: V2Fixture.json(V2Fixture.item("item-1", rev: 2, rankKey: "a",
            message: #"{"title":"Q","answer_ui":\#(screen)}"#,
            terminal: terminal(#","selections":[{"input":"pick","action":"first","note":"Later note"}]"#))))
        XCTAssertEqual(projector.cachedState(model.snapshot, identity: identity).remoteStates[key]?.selections,
                       [UI1Selection(input: ExactText("pick"), action: ExactText("first"), note: ExactText("Later note"))])

        try model.apply(kind: "item", rev: 3, data: V2Fixture.json(V2Fixture.item("item-1", rev: 3, rankKey: "a",
            message: #"{"title":"Q","answer_ui":\#(screen)}"#,
            terminal: terminal(#","selections":[{"input":"pick","action":"second"}]"#))))
        XCTAssertEqual(projector.cachedState(model.snapshot, identity: identity).remoteStates[key]?.selections,
                       [UI1Selection(input: ExactText("pick"), action: ExactText("second"))])
    }

    func testATerminalWithoutSelectionsHasNone() throws {
        let model = ServerModelV2Store(fileURL: nil)
        try model.apply(kind: "item", rev: 1, data: V2Fixture.json(V2Fixture.item("item-1", rev: 1, rankKey: "a",
            message: #"{"title":"Q","answer_ui":\#(screen)}"#,
            terminal: #"{"state":"answered","at_ms":9,"answer":{"kind":"result","value":null}}"#)))
        let state = try ServerModelV2Projection.cachedState(model.snapshot, identity: identity)
        let key = RequestKey(accountScope: identity.personID, senderID: ExactText("agent-app"), messageID: ExactText("item-1"))
        XCTAssertNil(state.remoteStates[key]?.selections)
    }
}
