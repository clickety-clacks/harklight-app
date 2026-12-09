import AttentionDomain
import Foundation
import HarklightNativeRelay
import XCTest

/// AL-01: connect, sign in, sync the inbox, resume the feed (areas: enroll, feed).
///
/// A device enrolled through the real owner-approval flow connects with its
/// certificate, reads `/v2/me`, takes a full baseline of what an agent sent,
/// follows the live feed, resumes from its saved cursor after a restart of
/// the client, and keeps following across a Server stop and start.
final class AL01ConnectSyncTests: XCTestCase {
    func testConnectSyncAndResumeTheFeed() async throws {
        let stack = try E2EStack.load()
        let agent = try stack.enrollAgent("al01-bot")
        let device = try stack.enrollDevice("al01-phone")

        let before = try agent.send("fyi", title: "AL-01 before connect")
        let request = try agent.send("request", title: "AL-01 request", extra: ["--choice", "Proceed", "--choice", "Defer"])

        // Connect and sign in: the certificate is accepted and the account is active.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("al01-\(E2E.run)")
        let first = try E2EClient(device: device, directory: directory)
        let me = try await first.connection.refreshMe()
        XCTAssertEqual(me.accountState, "active", "the enrolled device reads its account")

        // Baseline: everything already sent is held.
        try await first.connection.catchUp()
        XCTAssertNotNil(first.item(titled: before.title), "the FYI sent before connecting is in the inbox")
        XCTAssertNotNil(first.item(titled: request.title), "the request sent before connecting is in the inbox")

        // Live: a message sent while following arrives without another catch-up.
        first.startForeground()
        _ = try await E2E.eventually("the feed goes live") { first.isLive ? true : nil }
        let live = try agent.send("fyi", title: "AL-01 live")
        _ = try await E2E.eventually("the live message arrives") { first.item(titled: live.title) }
        first.stop()

        // Resume: a new client on the same saved state starts from its cursor
        // and still sees what arrived while it was away.
        let away = try agent.send("fyi", title: "AL-01 while away")
        let second = try E2EClient(device: device, directory: directory)
        XCTAssertNotNil(second.item(titled: live.title) ?? second.connection.model.snapshot.items.values
            .first { $0.title == live.title }, "the saved model is read back before any network")
        try await second.connection.catchUp()
        XCTAssertNotNil(second.item(titled: away.title), "what arrived while away is caught up")
        XCTAssertNotNil(second.item(titled: before.title), "the earlier inbox is still held")

        // Server stopped and started: the feed reconnects and keeps following.
        second.startForeground()
        _ = try await E2E.eventually("the resumed feed goes live") { second.isLive ? true : nil }
        try stack.stopServer()
        try stack.startServer()
        let afterRestart = try agent.send("fyi", title: "AL-01 after Server restart")
        _ = try await E2E.eventually("a message sent after the restart arrives", timeout: .seconds(90)) {
            second.item(titled: afterRestart.title)
        }
        second.stop()
    }

    /// The owner revokes a device that is following the feed: its feed ends,
    /// the device knows it is revoked, and a later account read is refused.
    func testOwnerRevokeEndsTheFeedAndEveryLaterRequest() async throws {
        let stack = try E2EStack.load()
        let agent = try stack.enrollAgent("al01r-bot")
        let device = try stack.enrollDevice("al01r-phone")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("al01r-\(E2E.run)")
        let client = try E2EClient(device: device, directory: directory)
        try await client.connection.catchUp()
        client.startForeground()
        _ = try await E2E.eventually("the feed goes live") { client.isLive ? true : nil }
        let sent = try agent.send("fyi", title: "AL-01 before revoke")
        _ = try await E2E.eventually("the message arrives before revoke") { client.item(titled: sent.title) }

        try stack.revoke(device)
        _ = try await E2E.eventually("the device learns it is revoked", timeout: .seconds(60)) {
            client.connection.access.state == .revoked && client.liveStates.last == .stopped ? true : nil
        }

        // A later account read is refused as unauthorized, and a fresh foreground run stays revoked.
        do {
            _ = try await client.connection.refreshMe()
            XCTFail("a revoked device must not read its account")
        } catch let error as APIError {
            XCTAssertEqual(error.token, .unauthorized)
        }
        await client.connection.runForeground()
        XCTAssertEqual(client.connection.access.state, .revoked)
        XCTAssertNotNil(client.item(titled: sent.title), "what was held before revoke is not altered by the attempt")
        client.stop()
    }
}
