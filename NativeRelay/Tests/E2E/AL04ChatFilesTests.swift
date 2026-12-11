import AttentionDomain
import CryptoKit
import Foundation
import HarklightNativeRelay
import XCTest

/// AL-04: the chat queue and uploads (areas: chat, files).
///
/// A chat message typed in the app is saved as its own operation and sent
/// by the connection; the agent reads it. The agent replies with text and a
/// file; the app reads the reply and downloads the file with the same bytes.
/// A picture uploaded by the app reaches the agent intact.
final class AL04ChatFilesTests: XCTestCase {
    func testChatBothWaysWithFiles() async throws {
        let stack = try E2EStack.load()
        let agent = try stack.enrollAgent("al04-bot")
        let client = try E2EClient(device: try stack.enrollDevice("al04-phone"))
        defer { client.stop() }

        let sent = try agent.send("request", title: "AL-04 chat", extra: ["--choice", "Proceed"])
        let itemID = try XCTUnwrap(sent.itemID)
        try await client.connectAndCatchUp()
        client.startForeground()
        _ = try await E2E.eventually("the feed goes live") { client.isLive ? true : nil }

        // The person's chat message: typed, saved, queued and sent.
        let request = try XCTUnwrap(client.presented(titled: sent.title))
        let binding = ConversationBinding(request: request.key, revision: request.requestRevision)
        let personText = "Person chat \(E2E.run)"
        try client.repository.saveConversationDraft(ConversationDraft(binding: binding, text: ExactText(personText)),
                                                    context: client.context)
        _ = try client.repository.queueChatMessage(binding, context: client.context)
        client.connection.signalQueuedReplies()
        _ = try await E2E.eventually("the agent reads the person's chat message", timeout: .seconds(45)) {
            try agent.run(["message-entries", "--item-id", itemID]).stdout.contains(personText) ? true : nil
        }
        _ = try await E2E.eventually("the queued message is settled in the app") {
            try client.repository.queuedChatMessages(context: client.context)
                .allSatisfy { $0.text.rawValue != personText } ? true : nil
        }

        // The agent's reply with a file reaches the app, and the file downloads intact.
        let bytes = Data("agent file \(E2E.run)\n".utf8)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("al04-\(E2E.run).txt")
        try bytes.write(to: file)
        let agentText = "Agent chat \(E2E.run)"
        try agent.run(["reply", "--item-id", itemID, "--body", agentText, "--file", file.path])
        let entry = try await E2E.eventually("the app holds the agent's reply", timeout: .seconds(45)) { () -> APIEntry? in
            try await client.connection.loadEntriesIfNeeded(itemID: ExactText(itemID))
            return client.connection.model.snapshot.entries[ExactText(itemID)]?.values
                .first { $0.text?.rawValue == agentText }
        }
        let ref = try XCTUnwrap(entry.files.first, "the reply carries the file")
        let downloaded = try await client.connection.files.download(ref.fileID)
        XCTAssertEqual(downloaded, bytes, "the downloaded bytes are the bytes the agent sent")
        XCTAssertEqual(ref.sha256, SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined())

        // A picture from the app: uploaded, attached to a reply, read by the agent.
        let picture = Data((0..<4096).map { UInt8($0 % 251) })
        let created = try await client.connection.files.upload(picture, name: ExactText("al04-\(E2E.run).bin"),
                                                               contentType: "application/octet-stream",
                                                               idempotencyKey: UUID())
        let write = ClientAPIWrites.reply(itemID: ExactText(itemID), text: ExactText("Picture \(E2E.run)"),
                                          fileIDs: [created.handle])
        try await client.connection.outbox.submit(target: write.target, operation: write.operation, write: write.write)
        let digest = SHA256.hash(data: picture).map { String(format: "%02x", $0) }.joined()
        _ = try await E2E.eventually("the agent reads the picture reply", timeout: .seconds(45)) {
            let text = try agent.run(["message-entries", "--item-id", itemID]).stdout
            return text.contains("Picture \(E2E.run)") && text.contains(digest) ? true : nil
        }
    }

    /// A file the person sent shows nothing while waiting, then "Your agent
    /// opened it" once the agent reports use, over the live feed.
    func testSentFileStatusUpdatesWhenTheAgentReportsUse() async throws {
        let stack = try E2EStack.load()
        let agent = try stack.enrollAgent("al04-use-bot")
        let device = try stack.enrollDevice("al04-use-phone")
        let client = try E2EClient(device: device)
        defer { client.stop() }

        let sent = try agent.send("request", title: "AL-04 file use", extra: ["--choice", "Proceed"])
        let itemID = try XCTUnwrap(sent.itemID)
        try await client.connectAndCatchUp()
        client.startForeground()
        _ = try await E2E.eventually("the feed goes live") { client.isLive ? true : nil }
        try await client.connection.loadEntriesIfNeeded(itemID: ExactText(itemID))

        let created = try await client.connection.files.upload(Data("sent file \(E2E.run)\n".utf8),
            name: ExactText("al04-use-\(E2E.run).txt"), contentType: "text/plain", idempotencyKey: UUID())
        let text = "File to open \(E2E.run)"
        let write = ClientAPIWrites.reply(itemID: ExactText(itemID), text: ExactText(text),
                                          fileIDs: [created.handle])
        try await client.connection.outbox.submit(target: write.target, operation: write.operation, write: write.write)

        let key = try XCTUnwrap(client.presented(titled: sent.title)).key
        func shown() throws -> (turn: ConversationTurn, line: String?)? {
            let port = client.port
            guard let thread = try port.conversations(context: port.context).threads[key],
                  let turn = thread.turns.first(where: { $0.text.rawValue == text }),
                  let file = turn.files.first else { return nil }
            return (turn, thread.facts[turn.id]?.fileStatusLine(file.id))
        }
        let waiting = try await E2E.eventually("the app shows the sent file", timeout: .seconds(45)) { try shown() }
        XCTAssertNil(waiting.line, "nothing extra while waiting")

        let fileID = try XCTUnwrap(waiting.turn.files.first).id.rawValue
        // As a real agent does: receive the message, report the handoff, then the file.
        try agent.run(["read", "--all-sessions"])
        try agent.run(["receipt", "--item-id", itemID, "--entry-id", waiting.turn.id.rawValue])
        try agent.run(["file-use", "--item-id", itemID, "--entry-id", waiting.turn.id.rawValue,
                       "--file-id", fileID, "--transferred", "--used"])

        // Skip only if the Server itself does not send file reports to devices.
        let transport = try device.transport()
        defer { transport.close() }
        let response = try await transport.send(.get("/v2/items/\(itemID)/entries"))
        guard String(decoding: response.body, as: UTF8.self).contains("\"file_uses\"") else {
            throw XCTSkip("does not apply: this Server does not send file reports to devices")
        }
        _ = try await E2E.eventually("the status updates live", timeout: .seconds(45)) {
            try shown()?.line == "Your agent opened it" ? true : nil
        }
    }
}
