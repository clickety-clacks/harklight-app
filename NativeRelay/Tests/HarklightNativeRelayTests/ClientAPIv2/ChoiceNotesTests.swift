import AttentionDomain
import Foundation
@testable import HarklightNativeRelay
import XCTest

/// Choices plus Other, and a note on any choice (`features.choice_notes`,
/// `docs/client-api-v2.md` §5 "Choices and Other").
final class ChoiceNotesTests: XCTestCase {
    private let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
                                           personID: ExactText("person-A"), deviceID: ExactText("installation-A"))
    private let choicesAndReply = #"{"schema":"attention-client.actions/1","actions":[{"id":"yes","label":"Yes","kind":"value","value":"yes"},{"id":"reply","label":"Explain why","kind":"text"},{"id":"no","label":"No","kind":"value","value":"no"}]}"#
    private let choicesOnly = #"{"schema":"attention-client.actions/1","actions":[{"id":"yes","label":"Yes","kind":"value","value":"yes"},{"id":"no","label":"No","kind":"value","value":"no"}]}"#
    private let textOnly = #"{"schema":"attention-client.actions/1","actions":[{"id":"reply","label":"Reply","kind":"text"}]}"#
    private let seenOnly = #"{"schema":"attention-client.actions/1","actions":[{"id":"seen","label":"Seen","kind":"value","value":{"acknowledgment":"seen"}}]}"#

    private func json(_ text: String) throws -> JSONValue { try JSONValue.parse(Data(text.utf8)) }

    private func rules(_ on: Bool) -> AnswerScreenRules {
        AnswerScreenRules(limits: .builtIn, degradesUnshowableScreens: true, choiceNotes: on)
    }

    private func actions(_ description: String, notes: Bool) throws -> [AnswerAction] {
        guard case let .compatibility(form) = RequestInterface.recognize(try json(description), rules: rules(notes)) else {
            XCTFail("expected an actions form"); return []
        }
        return form.actions
    }

    private func submission(_ inputs: [TypedInputRecord]) -> Submission {
        Submission(requestKey: RequestKey(accountScope: identity.personID, senderID: ExactText("agent-app"),
                                          messageID: ExactText("item-1")),
                   answer: .null, answerKind: nil, intentID: UUID(), operationID: UUID(), operation: .null,
                   typedInputs: inputs, descriptorFingerprint: "", contentFingerprint: "", requestRevision: 2)
    }

    private func body(_ inputs: [TypedInputRecord]) throws -> String {
        let write = try ClientAPIWrites.answer(submission(inputs), answerUI: try json(choicesAndReply))
        return String(decoding: write.write.body ?? Data(), as: UTF8.self)
    }

    // MARK: Writes

    func testAChoiceWithANoteSendsTheChoiceAndItsComment() throws {
        XCTAssertEqual(try body([.compatibilityChoiceNote(action: ExactText("yes"), note: ExactText("Only on Friday"))]),
                       #"{"request_revision":2,"choice":"yes","comment":"Only on Friday"}"#)
    }

    func testANoteIsSentTrimmedWhileTheDraftKeepsWhatWasTyped() throws {
        let typed = ExactText("  hi there\n")
        let record = TypedInputRecord.compatibilityChoiceNote(action: ExactText("yes"), note: typed)
        XCTAssertEqual(try body([record]), #"{"request_revision":2,"choice":"yes","comment":"hi there"}"#)
        XCTAssertEqual(record, .compatibilityChoiceNote(action: ExactText("yes"), note: typed),
                       "The stored record, which rebuilds the draft, is untouched.")
    }

    func testABlankNoteSendsOnlyTheChoice() throws {
        XCTAssertEqual(try body([.compatibilityChoiceNote(action: ExactText("yes"), note: ExactText(" \n\t"))]),
                       #"{"request_revision":2,"choice":"yes"}"#)
    }

    func testAChoiceWithoutANoteAndOtherKeepTheirShapes() throws {
        XCTAssertEqual(try body([.compatibilityValue(action: ExactText("no"))]),
                       #"{"request_revision":2,"choice":"no"}"#)
        XCTAssertEqual(try body([.compatibilityText(action: ExactText("reply"), text: ExactText("Neither"))]),
                       #"{"request_revision":2,"comment":"Neither"}"#,
                       "Other is answered with a comment, which reads as a reply.")
    }

    /// The same path a tap takes: the port accepts a note only on a listed choice.
    func testThePortTakesANoteOnAChoiceAndRefusesItOnSeen() throws {
        func submit(_ description: String, _ inputs: [TypedInputRecord]) throws -> Submission {
            let model = ServerModelV2Store(fileURL: nil)
            try model.apply(kind: "item", rev: 1, data: V2Fixture.json(V2Fixture.item("item-1", rev: 1, rankKey: "a",
                message: #"{"title":"Q","answer_ui":\#(description)}"#)))
            let context = ProfileContext(identity: identity, transportMode: .relay)
            let repository = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
            try repository.restoreCachedServerState(
                ServerModelV2Projection.cachedState(model.snapshot, identity: identity), context: context)
            let port = AttentionDomainPort(store: repository)
            let key = RequestKey(accountScope: identity.personID, senderID: ExactText("agent-app"),
                                 messageID: ExactText("item-1"))
            let selector = try XCTUnwrap(port.inspect(context: port.context, request: key).requests.first?.selector)
            let receipt = try port.submit(SubmitIntent(context: port.context, selector: selector,
                                                       intentID: UUID(), inputs: inputs))
            return try XCTUnwrap(repository.lookupIntent(receipt.intentID, context: context))
        }
        let sent = try submit(choicesAndReply,
                              [.compatibilityChoiceNote(action: ExactText("yes"), note: ExactText("ok"))])
        XCTAssertEqual(String(decoding: try ClientAPIWrites.answer(sent, answerUI: try json(choicesAndReply)).write.body ?? Data(),
                              as: UTF8.self),
                       #"{"request_revision":1,"choice":"yes","comment":"ok"}"#)
        XCTAssertThrowsError(try submit(seenOnly,
            [.compatibilityChoiceNote(action: ExactText("seen"), note: ExactText("ok"))]),
                             "Seen takes no note.")
    }

    /// An answer queued offline is one durable record: it survives storage as
    /// the same choice plus comment, and replays to the same write.
    func testAQueuedChoiceWithANoteReplaysIntactFromStorage() throws {
        let queued = submission([.compatibilityChoiceNote(action: ExactText("yes"), note: ExactText("Friday"))])
        let stored = try JSONDecoder().decode(Submission.self, from: JSONEncoder().encode(queued))
        XCTAssertEqual(stored.typedInputs, queued.typedInputs)
        let write = try ClientAPIWrites.answer(stored, answerUI: try json(choicesAndReply))
        XCTAssertEqual(String(decoding: write.write.body ?? Data(), as: UTF8.self),
                       #"{"request_revision":2,"choice":"yes","comment":"Friday"}"#)
    }

    /// A note draft is kept like a reply draft: per action, in the saved draft.
    func testANoteDraftIsKeptWithTheSavedDraft() throws {
        let draft = RequestDraft(interface: .plainReply)
        var kept = draft
        kept.compatibility.selectedActionID = ExactText("yes")
        kept.compatibility.textByActionID[ExactText("yes")] = ExactText("Friday")
        let back = try JSONDecoder().decode(RequestDraft.self, from: JSONEncoder().encode(kept))
        XCTAssertEqual(back.compatibility.textByActionID[ExactText("yes")], ExactText("Friday"))
        XCTAssertTrue(back.compatibility.hasEdits)
    }

    // MARK: Other as the last choice

    func testOtherIsTheLastChoiceWhateverTheSendersTextActionIsCalled() throws {
        let shown = try actions(choicesAndReply, notes: true)
        XCTAssertEqual(shown.map(\.id.rawValue), ["yes", "no", "reply"])
        XCTAssertEqual(shown.last?.kind, .text)
    }

    func testARequestStoredWithoutATextActionGetsAClientSideOther() throws {
        let shown = try actions(choicesOnly, notes: true)
        XCTAssertEqual(shown.map(\.id.rawValue), ["yes", "no", "harklight:other"])
        XCTAssertEqual(shown.last?.kind, .text)
    }

    func testWithTheFeatureOffOrMissingTheFormIsAsSent() throws {
        XCTAssertEqual(try actions(choicesAndReply, notes: false).map(\.id.rawValue), ["yes", "reply", "no"])
        XCTAssertEqual(try actions(choicesOnly, notes: false).map(\.id.rawValue), ["yes", "no"])
        let missing = try APIMe(json: json(#"{"account":{"state":"active"},"features":{},"limits":{}}"#))
        XCTAssertFalse(AnswerScreenRules.v2(missing).choiceNotes)
        let off = try APIMe(json: json(#"{"account":{"state":"active"},"features":{"choice_notes":false},"limits":{}}"#))
        XCTAssertFalse(AnswerScreenRules.v2(off).choiceNotes)
        let on = try APIMe(json: json(#"{"account":{"state":"active"},"features":{"choice_notes":true},"limits":{}}"#))
        XCTAssertTrue(AnswerScreenRules.v2(on).choiceNotes)
    }

    func testRequestsWithoutChoicesAreUnchanged() throws {
        XCTAssertEqual(try actions(textOnly, notes: true).map(\.id.rawValue), ["reply"],
                       "An open text question gains no Other.")
        XCTAssertEqual(try actions(seenOnly, notes: true).map(\.id.rawValue), ["seen"],
                       "Seen alone is not a choice.")
    }

    // MARK: Outcomes and stored state

    private func outcome(_ answer: String) throws -> AccountAnswerOutcome? {
        let model = ServerModelV2Store(fileURL: nil)
        try model.apply(kind: "item", rev: 1, data: V2Fixture.json(V2Fixture.item("r", rev: 1, rankKey: "a",
            terminal: #"{"state":"answered","at_ms":9,"answer":\#(answer)}"#)))
        return ServerModelV2Projection.cachedState(model.snapshot, identity: identity)
            .remoteStates[RequestKey(accountScope: identity.personID, senderID: ExactText("agent-app"),
                                     messageID: ExactText("r"))]?.accountAnswerOutcome
    }

    func testAChoiceOutcomeCarriesItsNote() throws {
        XCTAssertEqual(try outcome(#"{"kind":"choice","id":"yes","label":"Yes","note":"Friday"}"#),
                       .choice(id: ExactText("yes"), label: ExactText("Yes"), note: ExactText("Friday")))
        XCTAssertEqual(try outcome(#"{"kind":"choice","id":"yes","label":"Yes"}"#),
                       .choice(id: ExactText("yes"), label: ExactText("Yes"), note: nil))
        XCTAssertEqual(try outcome(#"{"kind":"choice","id":"yes","label":"Yes","note":""}"#),
                       .choice(id: ExactText("yes"), label: ExactText("Yes"), note: nil), "An empty note is no note.")
    }

    func testStoredStateFromBeforeNotesStillDecodes() throws {
        // Stored before notes: no note member at all, which is what a note-less outcome encodes to.
        let plain = try JSONEncoder().encode(AccountAnswerOutcome.choice(id: ExactText("yes"), label: ExactText("Yes")))
        XCTAssertFalse(String(decoding: plain, as: UTF8.self).contains("note"))
        XCTAssertEqual(try JSONDecoder().decode(AccountAnswerOutcome.self, from: plain),
                       .choice(id: ExactText("yes"), label: ExactText("Yes"), note: nil))
        let noted = AccountAnswerOutcome.choice(id: ExactText("yes"), label: ExactText("Yes"), note: ExactText("n"))
        XCTAssertEqual(try JSONDecoder().decode(AccountAnswerOutcome.self, from: JSONEncoder().encode(noted)), noted)
    }

    func testAStoredRemoteStateFromBeforeNotesStillDecodes() throws {
        let state = RemoteRequestState(state: .answered,
            accountAnswerOutcome: .choice(id: ExactText("yes"), label: ExactText("Yes")))
        let data = try JSONEncoder().encode(state)
        XCTAssertEqual(try JSONDecoder().decode(RemoteRequestState.self, from: data).accountAnswerOutcome,
                       .choice(id: ExactText("yes"), label: ExactText("Yes"), note: nil))
    }

    func testSharedAnswersCarryTheirNotesInBothViews() throws {
        let person = #"{"person_id":"p1","terminal":{"state":"answered","at_ms":9,"answer":{"kind":"choice","id":"yes","label":"Yes","note":"Friday"}}}"#
        let sender = #"{"person_id":"p2","terminal":{"state":"answered","at_ms":9,"answer":"yes","outcome":{"kind":"choice","id":"no","label":"No","note":"Later"}}}"#
        let item = try APIItem(json: V2Fixture.json(V2Fixture.item("s", rev: 1, rankKey: "a",
            extra: #""shared":{"shared_id":"room","chat_writable":true,"can_answer":true,"answer_policy":{"kind":"everyone"},"members":[],"answers":[\#(person),\#(sender)]}"#)))
        let answers = try XCTUnwrap(item.shared?.answers)
        XCTAssertEqual(answers.map { $0.terminal.answer?.note?.rawValue }, ["Friday", "Later"])
        XCTAssertEqual(answers.map { $0.terminal.answer?.label?.rawValue }, ["Yes", "No"])
    }
}
