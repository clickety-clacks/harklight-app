import AttentionDomain
import Foundation
import XCTest
@testable import Harklight

/// Once a picture choice is answered, the answered card shows the picked
/// picture and its label, read from this device's accepted answer.
@MainActor
final class AnsweredPictureChoiceTests: XCTestCase {
    private let inputID = ExactText("pick")

    private func pictureProjection() throws -> AdmittedRequestProjection {
        let document = try SenderDocument.parse(JSONValue.parse(Data("""
        {"schema":"attention-client.ui/1",
         "requires":["scene/1","result/1","illustration/1","image/1","response/1"],
         "illustrations":[
           {"id":"first-art","label":"First picture","width":240,"height":160,
            "primitives":[{"kind":"image","x":0,"y":0,"width":240,"height":160,"file":"first.png"}]},
           {"id":"second-art","label":"Second picture","width":240,"height":160,
            "primitives":[{"kind":"image","x":0,"y":0,"width":240,"height":160,"file":"second.png"}]}],
         "inputs":[{"kind":"response","id":"pick","label":"Pick one","actions":[
           {"id":"first","label":"First","kind":"value","value":"first","illustration":"first-art"},
           {"id":"second","label":"Second","kind":"value","value":"second","illustration":"second-art"}]}],
         "open":{"kind":"input","id":"pick","layout":"cards"},
         "resolved":{"kind":"text","text":"Answer recorded","style":"body"},
         "submission":{"label":"Send","result":{"kind":"object","members":[
           {"name":"pick","value":{"kind":"input","id":"pick"}}]}}}
        """.utf8)), deliveredFileNames: [ExactText("first.png"), ExactText("second.png")])
        let actions = [
            ProjectedAction(id: ExactText("first"), label: ExactText("First"), kind: .value,
                            illustrationID: ExactText("first-art"), value: .string(ExactText("first"))),
            ProjectedAction(id: ExactText("second"), label: ExactText("Second"), kind: .value,
                            illustrationID: ExactText("second-art"), value: .string(ExactText("second"))),
            ProjectedAction(id: ExactText("write"), label: ExactText("Something else"), kind: .text)
        ]
        return .sender(AdmittedSenderProjection(
            scene: ProjectedSceneNode(id: "pick", kind: .input(inputID, .cards)),
            inputs: [ProjectedInput(id: inputID, label: ExactText("Pick one"), kind: .response(actions))],
            illustrations: document.illustrations,
            submissionLabel: ExactText("Send")))
    }

    func testAcceptedPictureAnswerShowsThePickedPictureAndLabel() throws {
        let answer = RequestDraft(inputs: [inputID: InputDraft(selectedActionID: ExactText("second"))])

        let pictures = AnsweredPictureChoice.pictures(acceptedOwnAnswer: answer,
                                                      projection: try pictureProjection())

        XCTAssertEqual(pictures.map(\.label), ["Second"])
        XCTAssertEqual(pictures.map(\.illustration.id.rawValue), ["second-art"])
        XCTAssertEqual(LiveRequestDetail.pictureAnswerText(pictures), "Second")
    }

    func testSeveralPictureInputsShowTheirPicksInInputOrder() throws {
        guard case let .sender(single) = try pictureProjection() else { return XCTFail("Sender projection") }
        let actions = [
            ProjectedAction(id: ExactText("first"), label: ExactText("First"), kind: .value,
                            illustrationID: ExactText("first-art"), value: .string(ExactText("first"))),
            ProjectedAction(id: ExactText("second"), label: ExactText("Second"), kind: .value,
                            illustrationID: ExactText("second-art"), value: .string(ExactText("second")))
        ]
        let cover = ExactText("cover"), back = ExactText("back")
        let projection = AdmittedRequestProjection.sender(AdmittedSenderProjection(
            scene: ProjectedSceneNode(id: "pick", kind: .input(cover, .cards)),
            inputs: [ProjectedInput(id: cover, label: ExactText("Cover"), kind: .response(actions)),
                     ProjectedInput(id: back, label: ExactText("Back"), kind: .response(actions))],
            illustrations: single.illustrations, submissionLabel: ExactText("Send")))
        let answer = RequestDraft(inputs: [back: InputDraft(selectedActionID: ExactText("first")),
                                           cover: InputDraft(selectedActionID: ExactText("second"))])

        let pictures = AnsweredPictureChoice.pictures(acceptedOwnAnswer: answer, projection: projection)

        XCTAssertEqual(pictures.map(\.illustration.id.rawValue), ["second-art", "first-art"])
        XCTAssertEqual(LiveRequestDetail.pictureAnswerText(pictures), "Second\nFirst")
    }

    func testWithoutALocalAnswerTheCardShowsWhatItShowedBefore() throws {
        let pictures = AnsweredPictureChoice.pictures(acceptedOwnAnswer: nil,
                                                      projection: try pictureProjection())

        XCTAssertTrue(pictures.isEmpty)
        XCTAssertNil(LiveRequestDetail.pictureAnswerText(pictures))
    }

    func testAPickThatMapsToNoPictureChoiceShowsNoPicture() throws {
        let projection = try pictureProjection()
        let unknown = RequestDraft(inputs: [inputID: InputDraft(selectedActionID: ExactText("gone"))])
        let written = RequestDraft(inputs: [inputID: InputDraft(
            selectedActionID: ExactText("write"),
            textByActionID: [ExactText("write"): ExactText("Neither")])])
        var noComment = RequestDraft(inputs: [inputID: InputDraft(selectedActionID: ExactText("first"))])
        noComment.noCommentSelected = true

        for answer in [unknown, written, noComment] {
            XCTAssertTrue(AnsweredPictureChoice.pictures(acceptedOwnAnswer: answer,
                                                         projection: projection).isEmpty)
        }
    }
}
