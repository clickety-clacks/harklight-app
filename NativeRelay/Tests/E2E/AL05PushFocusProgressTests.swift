import AttentionDomain
import Foundation
import HarklightNativeRelay
import XCTest

/// AL-05: push registration, focus, priority levels and Progress dismissal
/// (areas: push, focus-priority, fyi-progress).
final class AL05PushFocusProgressTests: XCTestCase {
    /// The device registers its push address and the Server reports it back
    /// as this device's binding; removing it is reported too.
    func testPushRegistrationRoundTrip() async throws {
        let stack = try E2EStack.load()
        let client = try E2EClient(device: try stack.enrollDevice("al05-push"))
        defer { client.stop() }
        try await client.connectAndCatchUp()
        let before: APIPushStatus
        do {
            before = try await client.connection.push.status()
            _ = try await client.connection.push.register(token: ExactText(String(repeating: "cd", count: 32)),
                environment: .sandbox, revision: before.revision + 1, idempotencyKey: UUID())
        } catch let error as APIError where error.token == .unsupported {
            throw XCTSkip("this stack has no push sink (stack up --push-sink), so the Server refuses push")
        }
        let token = ExactText(String(repeating: "ab", count: 32))
        let registered = try await client.connection.push.register(
            token: token, environment: .sandbox, revision: before.revision + 2, idempotencyKey: UUID())
        XCTAssertEqual(registered.environment, .sandbox)
        XCTAssertNotNil(registered.bindingID, "the Server binds the address to this device")
        let read = try await client.connection.push.status()
        XCTAssertEqual(read.bindingID, registered.bindingID, "a fresh read reports the same binding")
        let removed = try await client.connection.push.remove(idempotencyKey: UUID())
        XCTAssertNil(removed.bindingID, "after removal the device has no push binding")
    }

    /// What the person is looking at reaches the agent, and an agent's
    /// request to open a message reaches the app.
    func testFocusReachesTheAgentAndShowReachesTheApp() async throws {
        let stack = try E2EStack.load()
        let agent = try stack.enrollAgent("al05-focus-bot")
        let client = try E2EClient(device: try stack.enrollDevice("al05-focus"))
        defer { client.stop() }
        let sent = try agent.send("request", title: "AL-05 focus", extra: ["--choice", "Proceed"])
        let itemID = try XCTUnwrap(sent.itemID)
        try await client.connectAndCatchUp()
        client.startForeground()
        _ = try await E2E.eventually("the feed goes live") { client.isLive ? true : nil }

        let focus = ClientAPIFocusChannel(transport: client.connection.access, errors: NoopErrorLog()) { _, _ in }
        let reply = await focus.report(.inbox)
        XCTAssertEqual(reply, .accepted, "the Server accepts the focus report")
        _ = try await E2E.eventually("the agent reads the person's focus on the inbox") {
            try agent.run(["focus"]).stdout.contains("inbox") ? true : nil
        }
        await focus.stop()

        try agent.run(["show", "--item-id", itemID])
        _ = try await E2E.eventually("the app receives the request to open the message") {
            client.shows.contains { String(decoding: $0, as: UTF8.self).contains(itemID) } ? true : nil
        }
    }

    /// The app places messages in the order and at the priority the Server
    /// gives them: the same order the person's own Server inbox reports.
    func testPriorityLevelsAreReadAndApplied() async throws {
        let stack = try E2EStack.load()
        let agent = try stack.enrollAgent("al05-priority-bot")
        let device = try stack.enrollDevice("al05-priority")
        let client = try E2EClient(device: device)
        defer { client.stop() }
        let low = try agent.send("fyi", title: "AL-05 low", extra: ["--importance", "low"])
        let high = try agent.send("request", title: "AL-05 high", extra: ["--importance", "high", "--choice", "Proceed"])
        try await client.connectAndCatchUp()
        await client.connection.refreshPriorityLevels(userInitiated: true)
        let highShown = try XCTUnwrap(client.presented(titled: high.title))
        let lowShown = try XCTUnwrap(client.presented(titled: low.title))
        XCTAssertNotNil(highShown.inboxPriority, "the Server's priority is projected")
        XCTAssertNotNil(lowShown.inboxPriority, "the Server's priority is projected")

        let app = client.connection.model.snapshot.orderedItems.compactMap(\.title)
            .filter { $0 == high.title || $0 == low.title }
        let server = try stack.verb(["person", device.name, "inbox"]).stdout
        let serverOrder = [high.title, low.title]
            .compactMap { title in server.range(of: title).map { (title, $0.lowerBound) } }
            .sorted { $0.1 < $1.1 }.map(\.0)
        XCTAssertEqual(serverOrder.count, 2, "the person's Server inbox lists both messages")
        XCTAssertEqual(app, serverOrder, "the app orders the inbox as the Server does")
    }

    /// Dismissing a Progress message reaches the Server, and an update
    /// brings it back.
    func testSeenSyncsAcrossDevicesWithoutAcknowledgingAndResetsOnRevision() async throws {
        let stack = try E2EStack.load()
        let phone = try E2EClient(device: try stack.enrollDevice("al05-seen-phone"))
        defer { phone.stop() }
        let tablet = try E2EClient(device: try stack.enrollDevice("al05-seen-tablet"))
        defer { tablet.stop() }

        try await phone.connectAndCatchUp()
        guard phone.connection.supportsViewedSeen else {
            throw XCTSkip("does not apply: the app and the Server do not negotiate synced Seen")
        }
        try await tablet.connectAndCatchUp()
        phone.startForeground()
        tablet.startForeground()

        let agent = try stack.enrollAgent("al05-seen-bot")
        let fyi = try agent.send("fyi", title: "AL-05 synced Seen")
        let progress = try agent.send("progress", title: "AL-05 synced Progress",
                                      extra: ["--progress", "10", "--progress-stage", "Build"])
        let fyiItem = try await E2E.eventually("the first device receives the FYI") {
            phone.item(titled: fyi.title)
        }
        let bar = try await E2E.eventually("the first device receives the Progress bar") {
            phone.item(titled: progress.title)
        }
        XCTAssertEqual(fyiItem.viewed, false)
        XCTAssertEqual(bar.viewed, false)

        let seen = try await phone.connection.markViewed(itemID: fyiItem.itemID,
                                                        requestRevision: fyiItem.requestRevision)
        XCTAssertEqual(seen, .seen)
        let results = try await phone.connection.markViewed([
            (itemID: bar.itemID, requestRevision: bar.requestRevision)
        ])
        XCTAssertEqual(results.map(\.outcome), [.seen])

        let synced = try await E2E.eventually("both Viewed writes reach the other device") {
            guard let fyiItem = tablet.item(titled: fyi.title), fyiItem.viewed == true,
                  let bar = tablet.item(titled: progress.title), bar.viewed == true else { return nil as [APIItem]? }
            return [fyiItem, bar]
        }
        for item in synced {
            XCTAssertNotEqual(item.acknowledged, true, "Seen never acknowledges an item")
        }

        let session = try XCTUnwrap(E2EAgent.find(progress.raw, "session") ?? E2EAgent.find(progress.raw, "session_id"))
        let request = try XCTUnwrap(progress.messageID ?? progress.itemID)
        try agent.run(["progress", "--session", session, "--request", request, "--percent", "60", "--stage", "Review"])

        let revised = try await E2E.eventually("the new revision makes the bar unseen again") {
            guard let updated = tablet.item(titled: progress.title), updated.requestRevision != bar.requestRevision
            else { return nil as APIItem? }
            return updated
        }
        XCTAssertEqual(revised.viewed, false)
        let stale = try await phone.connection.markViewed([(itemID: bar.itemID, requestRevision: bar.requestRevision)])
        XCTAssertEqual(stale.map(\.outcome), [.stale])
    }

    func testProgressDismissalAndReappearance() async throws {
        let stack = try E2EStack.load()
        let agent = try stack.enrollAgent("al05-progress-bot")
        let client = try E2EClient(device: try stack.enrollDevice("al05-progress"))
        defer { client.stop() }
        let progress = try agent.send("progress", title: "AL-05 progress",
                                      extra: ["--progress", "10", "--progress-stage", "Build"])
        let itemID = try XCTUnwrap(progress.itemID)
        try await client.connectAndCatchUp()
        client.startForeground()
        _ = try await E2E.eventually("the feed goes live") { client.isLive ? true : nil }
        let held = try XCTUnwrap(client.connection.model.snapshot.items[ExactText(itemID)])
        try await client.connection.dismissProgress(itemID: ExactText(itemID), requestRevision: held.requestRevision)
        _ = try await E2E.eventually("the dismissal comes back on the feed") {
            client.connection.model.snapshot.items[ExactText(itemID)]?.progressDismissed == true ? true : nil
        }
        let session = try XCTUnwrap(E2EAgent.find(progress.raw, "session") ?? E2EAgent.find(progress.raw, "session_id"),
                                    "the Progress send returned its session")
        let request = try XCTUnwrap(progress.messageID ?? progress.itemID)
        try agent.run(["progress", "--session", session, "--request", request, "--percent", "60", "--stage", "Review"])
        _ = try await E2E.eventually("an update brings the Progress message back at 60%") { () -> Bool? in
            guard let item = client.connection.model.snapshot.items[ExactText(itemID)],
                  item.progressDismissed != true,
                  let bar = MessageProgress.read(from: item.message)?.snapshot, bar.percent == 60 else { return nil }
            return true
        }
    }
}
