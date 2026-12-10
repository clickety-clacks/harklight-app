import AttentionDomain
import Foundation
import HarklightNativeRelay
import XCTest

/// AL-03: grouped questions (area: answer).
///
/// An agent sends one request with two questions (`attention-client.choice-groups/1`).
/// The app shows each question with its choices and Other, answers both
/// through the same path a tap takes (a choice with a note, and Other with
/// text), and the agent reads one answer per question. The app then shows
/// the Server's answer for each question.
final class AL03GroupedChoicesTests: XCTestCase {
    /// The Server's grouped-choices API version.
    static let groupedVersion = "2026-12-11"

    func testEachQuestionsAnswerReachesTheAgent() async throws {
        let stack = try E2EStack.load()
        // Does not apply when the parts under test predate grouped questions:
        // an Agent without the option, or a Server that doesn't offer them.
        // e2e/run leaves the row out and says why in `note`.
        let help = try E2EProcess.run(stack.agent.path, ["send", "--help"], check: true)
        guard (help.stdout + help.stderr).contains("--choice-groups-json") else {
            throw XCTSkip("does not apply: this Agent predates grouped questions (send has no --choice-groups-json)")
        }
        // Its own person: the Server holds grouped sends back while any app
        // device the person used recently declares a version before grouped
        // questions, and other journeys' devices belong to the first person.
        // The device declares the app's own pin, so this checks the pin that
        // ships; the Agent declares the grouped version.
        let person = E2E.unique("al03-groups-person")
        try stack.verb(["enroll", "person", person])
        let ownStack = try stack.reloaded()
        let enrolled = try ownStack.enrollAgent("al03-groups-bot", person: person)
        let agent = E2EAgent(binary: enrolled.binary,
                             env: enrolled.env.merging(["HARKLIGHT_API_VERSION": Self.groupedVersion]) { $1 },
                             senderID: enrolled.senderID)
        let client = try E2EClient(device: try ownStack.enrollDevice("al03-groups-phone", person: person))
        defer { client.stop() }
        // Connected before the send, so the Server's device check counts it.
        try await client.connectAndCatchUp()
        client.startForeground()
        _ = try await E2E.eventually("the feed goes live") { client.isLive ? true : nil }

        let groupsFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("al03-groups-\(UUID().uuidString).json")
        try Data("""
        [{"id":"day","question":"Which day?","choices":[{"id":"tue","label":"Tuesday"},{"id":"thu","label":"Thursday"}]},
         {"id":"place","question":"Where?","choices":[{"id":"office","label":"Office"},{"id":"park","label":"Park"}]}]
        """.utf8).write(to: groupsFile)
        defer { try? FileManager.default.removeItem(at: groupsFile) }
        // The Agent prints a refusal's reason on stdout, so read it there.
        let title = "AL-03 grouped \(E2E.unique("t"))"
        let output = try agent.run(["send", "--session", "new", "--sender-id", agent.senderID, "--type", "request",
                                    "--title", title, "--body", "e2e body",
                                    "--choice-groups-json", groupsFile.path], check: false)
        let result = output.stdout.split(separator: "\n").reversed().lazy
            .compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }.first
            ?? (try? JSONSerialization.jsonObject(with: Data(output.stdout.utf8)) as? [String: Any])
        guard output.status == 0 else {
            // Only the Agent's own refusal (the Server under test doesn't offer
            // grouped questions; it carries no request_id) does not apply. A
            // refusal the Server sent means a device, such as this app, declares
            // an API version before grouped questions: that fails.
            if let result, E2EAgent.find(result, "reason") == "grouped_choices_unsupported",
               E2EAgent.find(result, "request_id") == nil {
                throw XCTSkip("does not apply: the Server under test does not offer grouped questions")
            }
            throw E2EError("grouped send exited \(output.status): \(output.stdout.suffix(600))\(output.stderr.suffix(600))")
        }
        let sent = E2EAgent.Sent(title: title, itemID: result.flatMap { E2EAgent.find($0, "item_id") },
                                 messageID: result.flatMap { E2EAgent.find($0, "message_id") }, raw: result ?? [:])

        // Shown as two questions, each with its choices and Other last.
        let request = try await E2E.eventually("the grouped request arrives") {
            try client.presented(titled: sent.title)
        }
        guard case let .groups(groups) = request.projection else {
            return XCTFail("the grouped request is not shown as questions: \(request.projection)")
        }
        XCTAssertEqual(groups.map(\.id.rawValue), ["day", "place"])
        XCTAssertEqual(groups.map(\.question.rawValue), ["Which day?", "Where?"])
        for group in groups {
            XCTAssertEqual(group.actions.last?.kind, .text, "\(group.id.rawValue) ends with Other")
            XCTAssertEqual(group.actions.filter { $0.kind == .text }.count, 1)
        }
        let day = groups[0], place = groups[1]
        let tuesday = try XCTUnwrap(day.actions.first { $0.label.rawValue == "Tuesday" })
        let placeOther = try XCTUnwrap(place.actions.last)

        // Answered as a tap does: the port records a durable intent; the
        // connection hands it to the outbox.
        let note = "Morning if possible \(E2E.run)"
        let otherText = "The library meeting room \(E2E.run)"
        let port = client.port
        let opened = try port.inspect(context: port.context, request: request.key).requests.first
        let selector = try XCTUnwrap(opened?.selector, "the grouped request can be answered")
        let intent = UUID()
        _ = try port.submit(SubmitIntent(context: port.context, selector: selector, intentID: intent, inputs: [
            .responseNote(input: day.id, action: tuesday.id, note: ExactText(note)),
            .responseText(input: place.id, action: placeOther.id, text: ExactText(otherText))
        ]))
        try await client.connection.sendSavedAnswer(intent)

        // The agent reads one answer per question, in the request's order.
        let itemID = try XCTUnwrap(sent.itemID, "the send returned an item id")
        let terminal = try await E2E.eventually("the agent reads the grouped answer", timeout: .seconds(45)) {
            Self.terminal(in: try agent.json(["message-get", "--item-id", itemID]))
        }
        XCTAssertEqual(terminal["state"] as? String, "answered")
        let outcome = try XCTUnwrap(terminal["outcome"] as? [String: Any], "the agent reads an outcome")
        XCTAssertEqual(outcome["kind"] as? String, "groups")
        let answers = try XCTUnwrap(outcome["groups"] as? [[String: Any]])
        XCTAssertEqual(answers.map { $0["id"] as? String }, ["day", "place"])
        let dayAnswer = try XCTUnwrap(answers.first?["answer"] as? [String: Any])
        XCTAssertEqual(dayAnswer["kind"] as? String, "choice")
        XCTAssertEqual(dayAnswer["label"] as? String, "Tuesday")
        XCTAssertEqual(dayAnswer["note"] as? String, note)
        let placeAnswer = try XCTUnwrap(answers.last?["answer"] as? [String: Any])
        XCTAssertEqual(placeAnswer["kind"] as? String, "reply")
        XCTAssertEqual(placeAnswer["text"] as? String, otherText)
        let raw = try XCTUnwrap(terminal["answer"] as? [String: Any], "the raw answer is keyed by question")
        XCTAssertEqual(raw["day"] as? String, "tue")
        XCTAssertEqual(raw["place"] as? String, otherText)

        // The app shows the Server's answer for each question.
        let answered = try await E2E.eventually("the app shows each question's answer") { () -> [AccountGroupAnswerOutcome]? in
            guard let presented = try client.presented(titled: sent.title), presented.isResolved,
                  case let .groups(outcomes)? = presented.accountAnswerOutcome else { return nil }
            return outcomes
        }
        XCTAssertEqual(answered, [
            AccountGroupAnswerOutcome(id: day.id, answer: .choice(id: tuesday.id, label: ExactText("Tuesday"),
                                                                    note: ExactText(note))),
            AccountGroupAnswerOutcome(id: place.id, answer: .reply(ExactText(otherText)))
        ])
    }

    private static func terminal(in object: Any) -> [String: Any]? {
        if let dict = object as? [String: Any] {
            if let terminal = dict["terminal"] as? [String: Any], terminal["outcome"] != nil { return terminal }
            for value in dict.values { if let found = terminal(in: value) { return found } }
        } else if let array = object as? [Any] {
            for value in array { if let found = terminal(in: value) { return found } }
        }
        return nil
    }
}
