import AttentionDomain
import Foundation
import XCTest
@testable import Harklight

/// The answered card shows a UI/1 answer's picks from the terminal's
/// selections (`features.ui1_selections`), on every device: the action's
/// label, its picture and the person's note, never the raw result.
@MainActor
final class UI1SelectionDisplayTests: XCTestCase {
    private let pick = ExactText("pick")

    private func projection() -> AdmittedRequestProjection {
        let document = try? SenderDocument.parse(JSONValue.parse(Data("""
        {"schema":"attention-client.ui/1",
         "requires":["scene/1","result/1","illustration/1","image/1","response/1"],
         "illustrations":[{"id":"first-art","label":"First picture","width":240,"height":160,
            "primitives":[{"kind":"image","x":0,"y":0,"width":240,"height":160,"file":"first.png"}]}],
         "inputs":[{"kind":"response","id":"pick","label":"Pick one","actions":[
           {"id":"first","label":"First","kind":"value","value":"first","illustration":"first-art"}]}],
         "open":{"kind":"input","id":"pick","layout":"cards"},
         "resolved":{"kind":"text","text":"Done","style":"body"},
         "submission":{"label":"Send","result":{"kind":"input","id":"pick"}}}
        """.utf8)), deliveredFileNames: [ExactText("first.png")])
        let actions = [
            ProjectedAction(id: ExactText("first"), label: ExactText("First"), kind: .value,
                            illustrationID: ExactText("first-art"), value: .string(ExactText("first"))),
            ProjectedAction(id: ExactText("second"), label: ExactText("Second"), kind: .value,
                            value: .string(ExactText("second"))),
            ProjectedAction(id: ExactText("write"), label: ExactText("Something else"), kind: .text)
        ]
        return .sender(AdmittedSenderProjection(
            scene: ProjectedSceneNode(id: "pick", kind: .input(pick, .cards)),
            inputs: [ProjectedInput(id: pick, label: ExactText("Pick one"), kind: .response(actions))],
            illustrations: document?.illustrations ?? [], submissionLabel: ExactText("Send")))
    }

    func testAPicturePickShowsItsLabelPictureAndNote() throws {
        let answer = try XCTUnwrap(RequestDraft.answered(selections: [
            UI1Selection(input: pick, action: ExactText("first"), note: ExactText("The brighter one"))
        ], projection: projection()))

        XCTAssertEqual(AnswerConfirmationText.formatted(accountAnswerOutcome: .result(.null), submittedAnswer: answer,
                                                        projection: projection()), "First")
        XCTAssertEqual(AnsweredPictureChoice.pictures(acceptedOwnAnswer: answer, projection: projection())
            .map(\.illustration.id.rawValue), ["first-art"])
        XCTAssertEqual(AnswerConfirmationText.notes(answer, projection: projection()), "The brighter one")
    }

    func testAPickWithoutANoteShowsNoNote() throws {
        let answer = try XCTUnwrap(RequestDraft.answered(selections: [
            UI1Selection(input: pick, action: ExactText("second"))
        ], projection: projection()))
        XCTAssertEqual(AnswerConfirmationText.formatted(answer, projection: projection()), "Second")
        XCTAssertNil(AnswerConfirmationText.notes(answer, projection: projection()))
    }

    func testAWrittenChoiceShowsItsText() throws {
        let answer = try XCTUnwrap(RequestDraft.answered(selections: [
            UI1Selection(input: pick, action: ExactText("write"), text: ExactText("Neither"))
        ], projection: projection()))
        XCTAssertEqual(AnswerConfirmationText.formatted(answer, projection: projection()), "Neither")
    }

    /// Ids the screen doesn't have are left out; nothing left means the card
    /// falls back to this device's answer, then to what it showed before.
    func testSelectionsTheScreenDoesNotHaveAreLeftOut() {
        XCTAssertNil(RequestDraft.answered(selections: [UI1Selection(input: pick, action: ExactText("gone"))],
                                           projection: projection()))
        XCTAssertNil(RequestDraft.answered(selections: [UI1Selection(input: ExactText("other"), action: ExactText("first"))],
                                           projection: projection()))
        XCTAssertNil(RequestDraft.answered(selections: nil, projection: projection()))
        XCTAssertNil(RequestDraft.answered(selections: [UI1Selection(input: pick, action: ExactText("first"))],
                                           projection: .compatibility([])))
    }

    /// This device's own answer carries its note too, for the fallback.
    func testALocalAnswerKeepsItsNote() {
        let answer = RequestDraft(inputs: [pick: InputDraft(selectedActionID: ExactText("second"),
                                                            note: ExactText("Only on Friday"))])
        XCTAssertEqual(AnswerConfirmationText.notes(answer, projection: projection()), "Only on Friday")
    }
}
