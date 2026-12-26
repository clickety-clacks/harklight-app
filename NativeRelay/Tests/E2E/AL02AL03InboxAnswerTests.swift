import AttentionDomain
import Foundation
import HarklightNativeRelay
import XCTest

extension E2EClient {
    /// Reads `/v2/me` (the answer-screen rules) and takes a full baseline, so
    /// the repository holds what the app's screens would show.
    func connectAndCatchUp() async throws {
        _ = try await connection.refreshMe()
        try await connection.catchUp()
    }

    var port: AttentionDomainPort { AttentionDomainPort(store: repository) }

    func presented(titled title: String) throws -> PresentedRequest? {
        let port = self.port
        return try port.observe(context: port.context).requests.first { $0.title?.rawValue == title }
    }

    func compatibilityActions(titled title: String) throws -> [ProjectedAction] {
        let request = try XCTUnwrap(presented(titled: title), "\(title) is presented")
        guard case let .compatibility(actions) = request.projection else {
            XCTFail("\(title) is not a choices screen: \(request.projection)")
            return []
        }
        return actions
    }
}

/// AL-02: decode and project what a real Server sends (area: inbox).
///
/// Every kind of message a real Agent sends is decoded by the library and
/// projected into what the app shows: an FYI with Seen, a request with its
/// choices and Other, a request for a written reply, and a Progress message
/// with its bar.
final class AL02DecodeProjectTests: XCTestCase {
    func testEveryMessageKindIsDecodedAndProjected() async throws {
        let stack = try E2EStack.load()
        let agent = try stack.enrollAgent("al02-bot")
        let client = try E2EClient(device: try stack.enrollDevice("al02-phone"))
        defer { client.stop() }

        let fyi = try agent.send("fyi", title: "AL-02 FYI", body: "Plain **FYI** body")
        let choice = try agent.send("request", title: "AL-02 choice",
                                    extra: ["--choice", "Proceed", "--choice", "Defer"])
        let reply = try agent.send("request", title: "AL-02 written reply", extra: ["--reply"])
        let progress = try agent.send("progress", title: "AL-02 progress",
                                      extra: ["--progress", "30", "--progress-stage", "Build"])
        try await client.connectAndCatchUp()

        let fyiShown = try XCTUnwrap(client.presented(titled: fyi.title), "the FYI is in the inbox")
        XCTAssertEqual(fyiShown.messageType, .fyi)
        XCTAssertEqual(fyiShown.body?.rawValue, "Plain **FYI** body", "the body arrives exactly as sent")
        XCTAssertEqual(fyiShown.informationalSeenStatus, .available, "an FYI offers Seen")

        let choices = try client.compatibilityActions(titled: choice.title)
        XCTAssertEqual(Array(choices.map(\.label.rawValue).prefix(2)), ["Proceed", "Defer"],
                       "the sender's choices, in order")
        XCTAssertEqual(choices.last?.kind, .text, "Other is the last choice")
        XCTAssertEqual(try client.presented(titled: choice.title)?.messageType, .request)

        let replyActions = try client.compatibilityActions(titled: reply.title)
        XCTAssertTrue(replyActions.contains { $0.kind == .text }, "a written-reply request takes text")

        let progressShown = try XCTUnwrap(client.presented(titled: progress.title), "the Progress message is held")
        XCTAssertEqual(progressShown.messageType, .progress)
        let bar = try XCTUnwrap(progressShown.messageProgress?.snapshot, "the Progress bar is readable")
        XCTAssertEqual(bar.percent, 30, accuracy: 0.001)
        XCTAssertEqual(bar.stage, "Build")

        // The model holds each item once, in the Server's order.
        let held = client.connection.model.snapshot.orderedItems.compactMap(\.title)
        for title in [fyi.title, choice.title, reply.title, progress.title] {
            XCTAssertEqual(held.filter { $0 == title }.count, 1, "\(title) is held once")
        }
    }
}

/// AL-03: answer shapes (area: answer).
///
/// The person answers through the same path a tap takes (the port records a
/// durable intent; the connection hands it to the outbox), and the agent
/// reads back exactly what was chosen: a choice with a note, Other with
/// text, a written reply, and No comment.
final class AL03AnswerShapesTests: XCTestCase {
    private func answer(_ client: E2EClient, title: String,
                        inputs: (([ProjectedAction]) throws -> [TypedInputRecord])?) async throws {
        let request = try XCTUnwrap(client.presented(titled: title))
        let port = client.port
        // Opening the request binds the answer screen to its current revision, as the detail view does.
        let opened = try port.inspect(context: port.context, request: request.key).requests.first
        let selector = try XCTUnwrap(opened?.selector, "\(title) can be answered")
        let intent = UUID()
        if let inputs {
            let actions = try client.compatibilityActions(titled: title)
            _ = try port.submit(SubmitIntent(context: port.context, selector: selector, intentID: intent,
                                             inputs: try inputs(actions)))
        } else {
            _ = try port.submitNoComment(context: port.context, selector: selector, intentID: intent)
        }
        try await client.connection.sendSavedAnswer(intent)
    }

    /// The agent reads the request as answered, with exactly this outcome
    /// (`terminal.outcome` of `message-get`).
    private func agentSees(_ agent: E2EAgent, _ sent: E2EAgent.Sent, _ outcome: [String: String]) async throws {
        let itemID = try XCTUnwrap(sent.itemID, "the send returned an item id")
        let terminal = try await E2E.eventually("the agent reads the answer to \(sent.title)", timeout: .seconds(45)) {
            Self.terminal(in: try agent.json(["message-get", "--item-id", itemID]))
        }
        XCTAssertEqual(terminal["state"] as? String, "answered", sent.title)
        // The Server's own choice id is not compared; what the person chose and wrote is.
        let actual = (terminal["outcome"] as? [String: Any] ?? [:]).compactMapValues { $0 as? String }
            .filter { ["kind", "label", "note", "text"].contains($0.key) }
        XCTAssertEqual(actual, outcome, "the agent reads the outcome the person gave for \(sent.title)")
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

    func testEachAnswerShapeReachesTheAgent() async throws {
        let stack = try E2EStack.load()
        let agent = try stack.enrollAgent("al03-bot")
        let client = try E2EClient(device: try stack.enrollDevice("al03-phone"))
        defer { client.stop() }

        let withNote = try agent.send("request", title: "AL-03 choice with note",
                                      extra: ["--choice", "Proceed", "--choice", "Defer"])
        let other = try agent.send("request", title: "AL-03 other", extra: ["--choice", "Proceed", "--choice", "Defer"])
        let written = try agent.send("request", title: "AL-03 written", extra: ["--reply"])
        let noComment = try agent.send("request", title: "AL-03 no comment", extra: ["--choice", "Proceed"])
        try await client.connectAndCatchUp()
        let me = try await client.connection.refreshMe()
        let notes = me.features["choice_notes"] == true
        client.startForeground()
        _ = try await E2E.eventually("the feed goes live") { client.isLive ? true : nil }

        let note = "Only on Friday \(E2E.run)"
        try await answer(client, title: withNote.title) { actions in
            let proceed = try XCTUnwrap(actions.first { $0.label.rawValue == "Proceed" })
            return notes ? [.compatibilityChoiceNote(action: proceed.id, note: ExactText(note))]
                         : [.compatibilityValue(action: proceed.id)]
        }
        let otherText = "Neither, wait \(E2E.run)"
        try await answer(client, title: other.title) { actions in
            let text = try XCTUnwrap(actions.last { $0.kind == .text })
            return [.compatibilityText(action: text.id, text: ExactText(otherText))]
        }
        let writtenText = "Written reply \(E2E.run)"
        try await answer(client, title: written.title) { actions in
            let text = try XCTUnwrap(actions.first { $0.kind == .text })
            return [.compatibilityText(action: text.id, text: ExactText(writtenText))]
        }
        try await answer(client, title: noComment.title, inputs: nil)

        var proceed = ["kind": "choice", "label": "Proceed"]
        if notes { proceed["note"] = note }
        try await agentSees(agent, withNote, proceed)
        try await agentSees(agent, other, ["kind": "reply", "text": otherText])
        try await agentSees(agent, written, ["kind": "reply", "text": writtenText])
        try await agentSees(agent, noComment, ["kind": "no_comment"])

        // The app sees each request answered once the Server confirms it.
        for title in [withNote.title, other.title, written.title, noComment.title] {
            _ = try await E2E.eventually("\(title) shows answered") {
                try client.presented(titled: title)?.isResolved == true ? true : nil
            }
        }
    }

    /// A refusal the app could not save (a full disk, here a read-only data
    /// folder) is kept as seen: the Error Log shows the save problem with
    /// Retry, Retry saves it, and after a relaunch the refused answer stays
    /// stopped instead of being sent again.
    func testARefusalThatFailedToSaveStaysStoppedAfterRetryAndRelaunch() async throws {
        let stack = try E2EStack.load()
        let agent = try stack.enrollAgent("al03s-bot")
        let device = try stack.enrollDevice("al03s-phone")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("al03s-\(E2E.run)")
        let errors = ErrorLogStore(fileURL: nil, build: .unavailable)
        let client = try E2EClient(device: device, directory: directory, errors: errors)
        defer { client.stop() }
        func setMode(_ mode: Int) throws {
            try FileManager.default.setAttributes([FileAttributeKey.posixPermissions: NSNumber(value: mode)],
                                                  ofItemAtPath: directory.path)
        }
        // The Error Log's operation name for a failed outbox save.
        let outcomeSave = "outbox_outcome_save"
        defer { try? setMode(0o700) }

        let withdrawn = try agent.send("request", title: "AL-03 refused after save failure",
                                       extra: ["--choice", "Proceed", "--choice", "Defer"])
        try await client.connectAndCatchUp()

        // The answer is saved but held back (as while the app is in the
        // background); meanwhile the agent withdraws the request, so the
        // Server will refuse it.
        await client.connection.outbox.pauseSending()
        try agent.run(["retract", "--item-id", try XCTUnwrap(withdrawn.itemID)])
        try await answer(client, title: withdrawn.title) { actions in
            let proceed = try XCTUnwrap(actions.first { $0.label.rawValue == "Proceed" })
            return [.compatibilityValue(action: proceed.id)]
        }
        let waiting = await client.connection.outbox.pending
        let queued = try XCTUnwrap(waiting.first { $0.operation == "answer" },
                                   "the answer is saved and waiting to send")
        let saved = FileOutboxPersistence(url: directory.appendingPathComponent("outbox-v2.json"))
        XCTAssertEqual(try saved.load().map(\.id), [queued.id])

        // The data folder can no longer be written when the refusal arrives.
        try setMode(0o500)
        await client.connection.outbox.resumeSending()
        await client.connection.outbox.flush()
        let refused = await client.connection.outbox.failedWrites
        XCTAssertEqual(refused.map(\.id), [queued.id], "the app keeps the refusal it saw")
        let stale: [OutboxEntry] = try saved.load()
        XCTAssertNil(stale.first?.failure, "the refusal really did not reach the disk")
        let records: [ErrorLogRecord] = errors.records
        let open: ErrorLogRecord? = records.first { (record: ErrorLogRecord) -> Bool in
            record.concern == ErrorLogConcern.actions && record.operation == outcomeSave && !record.isResolved
        }
        let problem = try XCTUnwrap(open, "the Error Log shows the save problem")
        XCTAssertTrue(problem.retryable, "the Error Log offers Retry")

        // Space comes back; the person taps Retry in the Error Log.
        try setMode(0o700)
        try await client.connection.retryInternalError(problem)
        let onDisk: [OutboxEntry] = try saved.load()
        let savedRefusal: OutboxEntry? = onDisk.first { (entry: OutboxEntry) -> Bool in entry.id == queued.id }
        XCTAssertNotNil(savedRefusal?.failure, "Retry saves the refusal")
        let after: [ErrorLogRecord] = errors.records
        let resolved = after.contains { (record: ErrorLogRecord) -> Bool in
            record.operation == outcomeSave && record.isResolved
        }
        XCTAssertTrue(resolved, "the save problem is resolved")

        // Relaunch: the refused answer is still stopped and nothing is sent again.
        client.stop()
        await client.connection.outbox.close()
        let relaunched = try E2EClient(device: device, directory: directory)
        defer { relaunched.stop() }
        await relaunched.connection.outbox.flush()
        let pendingAfter = await relaunched.connection.outbox.pending
        let refusedAfter = await relaunched.connection.outbox.failedWrites
        XCTAssertTrue(pendingAfter.isEmpty, "nothing is waiting to send after the relaunch")
        XCTAssertEqual(refusedAfter.map(\.id), [queued.id], "the refused answer stays stopped")
    }

    /// The answer limits come from the Server, not from built-in defaults.
    func testAnswerLimitsAreReadFromTheServer() async throws {
        let stack = try E2EStack.load()
        let client = try E2EClient(device: try stack.enrollDevice("al03-limits"))
        defer { client.stop() }
        let me = try await client.connection.refreshMe()
        XCTAssertNotNil(me.answerUILimits, "the Server reports answer-screen limits")
        XCTAssertNotNil(me.uploadCap, "the Server reports the upload cap")
    }
}
