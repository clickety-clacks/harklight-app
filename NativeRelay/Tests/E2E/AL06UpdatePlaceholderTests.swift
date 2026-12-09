import AttentionDomain
import Foundation
import HarklightNativeRelay
import XCTest

/// AL-06: content from a newer Server is shown as the update placeholder
/// (area: inbox).
///
/// A message whose answer format or message type this build does not know is
/// shown as "Can't show this message. Please update Harklight.", with its
/// title kept.
final class AL06UpdatePlaceholderTests: XCTestCase {
    func testUnknownAnswerFormatAndMessageTypeAreShownAsThePlaceholder() async throws {
        let stack = try E2EStack.load()
        let agent = try stack.enrollAgent("al06-bot")
        let client = try E2EClient(device: try stack.enrollDevice("al06-phone"))
        defer { client.stop() }

        // A real Server stores an answer_ui with a schema it does not know
        // and delivers it unchanged. `send --answer-ui` takes only UI/1, so
        // the screen arrives as a revision.
        let future = try agent.send("request", title: "AL-06 future answer", extra: ["--reply"])
        let futureID = try XCTUnwrap(future.itemID, "the send returned an item id")
        let revision = try JSONSerialization.data(withJSONObject: [
            "title": future.title,
            "body": "Not shown",
            "message_type": "request",
            "created_at": Int(Date().timeIntervalSince1970 * 1000),
            "answer_ui": ["schema": "attention-client.ui/9", "anything": true]
        ] as [String: Any])
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("al06-\(UUID().uuidString).json")
        try revision.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        try agent.run(["revise", "--item-id", futureID, "--base-revision", "1", "--message-json", file.path])

        let known = try agent.send("request", title: "AL-06 known", extra: ["--reply"])
        try await client.connectAndCatchUp()

        let shown = try XCTUnwrap(client.presented(titled: future.title), "the message stays in the inbox")
        XCTAssertTrue(shown.needsNewerApp, "an unknown answer format is the update placeholder")
        XCTAssertEqual(shown.title?.rawValue, future.title, "its title stays visible")
        XCTAssertFalse(try XCTUnwrap(client.presented(titled: known.title)).needsNewerApp,
                       "a known answer format is shown as before")

        // Stand-in (future-message-type): a real Server refuses a message type
        // it does not know, so one real item's held copy is given a type
        // added after this build, as a newer Server would deliver it.
        let item = try XCTUnwrap(client.item(titled: known.title))
        let reply = try await client.device.transport().send(
            .get("/v2/items/" + item.itemID.rawValue.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!))
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: reply.body) as? [String: Any])
        var raw = try XCTUnwrap(body["item"] as? [String: Any])
        var message = try XCTUnwrap(raw["message"] as? [String: Any])
        message["message_type"] = "future_type"
        raw["message"] = message
        raw["rev"] = Int(item.rev) + 1
        let cursor = try XCTUnwrap(client.connection.model.heldCursor)
        try client.connection.model.apply([ServerModelV2Store.Change(
            rev: item.rev + 1, kind: "item", data: JSONSerialization.data(withJSONObject: raw))], cursor: cursor)
        client.connection.publishModel()

        let typed = try XCTUnwrap(client.presented(titled: known.title))
        XCTAssertTrue(typed.needsNewerApp, "an unknown message type is the update placeholder")
        XCTAssertEqual(typed.title?.rawValue, known.title, "its title stays visible")
    }
}
