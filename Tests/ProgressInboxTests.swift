import AttentionDomain
import HarklightNativeRelay
import XCTest
@testable import Harklight

@MainActor
final class ProgressInboxTests: XCTestCase {
    private func row(_ id: String, time: String = "2026-11-09T10:00:00Z",
                     percent: Int = 45, marked: Bool = true) throws -> InboxRequestRow {
        var row = InboxRequestRow(key: RequestKey(accountScope: ExactText("account"),
            senderID: ExactText("sender"), messageID: ExactText(id)),
            title: id, sender: "Studio", status: "Pending")
        row.declaredMessageType = marked ? .progress : .fyi
        row.canSetSeenFlag = true
        if marked {
            row.progressIsFinished = percent == 100
            let raw = """
            {"message_type":"fyi","progress":{"updated_at":"\(time)",
             "percent":\(percent),"stage":"coding","segments":[{"stage":"coding","width":\(percent)}]}}
            """
            row.progress = MessageProgress.read(from: try JSONValue.parse(Data(raw.utf8)))
        }
        return row
    }

    func testRemoteFlagOffRestoresOrdinaryRowsWithoutHidingProgressData() throws {
        let context = ProfileContext(identity: ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
            personID: ExactText("flag-person"), deviceID: ExactText("flag-device")), transportMode: .relay)
        let domain = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        let flags = RemoteFeatureFlags()
        let id = UUID()
        flags.connect(context: context, connectionID: id)
        let live = try LivePresentationStore(store: domain, context: context, featureFlags: flags)
        let key = RequestKey(accountScope: context.identity.personID,
            senderID: ExactText("sender"), messageID: ExactText("progress-work"))
        let payload = try JSONValue.parse(Data(#"""
            {"title":"Work in progress","body":"Keep this message visible","message_type":"fyi",
             "progress":{"updated_at":"2026-11-09T10:00:00Z","percent":45,"stage":"coding",
                         "segments":[{"stage":"coding","width":45}]}}
            """#.utf8))
        _ = try domain.apply(RelayEvent(sequence: 1,
            body: .delivery(StoredRequest(key: key, originalPayload: payload), .message)), context: context)
        try live.refreshFromDurableStore()

        XCTAssertEqual(live.request(for: key)?.messageType, .progress)
        XCTAssertEqual(live.request(for: key)?.supportsProgressDismissal, true)
        let onItems = live.inboxRows.map(InboxItem.request)
        XCTAssertEqual(ProgressInboxProjection.rows(onItems, search: "").map(\.key), [key])
        XCTAssertTrue(InboxListProjection.filteredRows(onItems, in: .inbox, search: "").isEmpty)

        flags.replace(RemoteFeatureFlagSnapshot(field: .object([
            JSONMember("progress_inbox", .bool(false))
        ])), connectionID: id)
        XCTAssertFalse(live.progressInboxEnabled)
        XCTAssertNotNil(live.request(for: key)?.messageProgress, "The flag must not delete Server data")
        let ordinary = try XCTUnwrap(live.inboxRow(for: key))
        XCTAssertNil(ordinary.progress, "OFF restores ordinary row rendering and controls")
        XCTAssertTrue(ordinary.isProgress, "Server badge classification survives the UI flag")
        XCTAssertEqual(ordinary.title, "Work in progress")
        XCTAssertEqual(ordinary.bodyText, "Keep this message visible")
        let offItems = live.inboxRows.map(InboxItem.request)
        XCTAssertTrue(ProgressInboxProjection.rows(offItems, search: "", enabled: false).isEmpty)
        XCTAssertEqual(InboxListProjection.filteredRows(offItems, in: .inbox, search: "").map(\.id),
                       [.request(key)])
        for serverItems in [nil, [InboxViewListItem(kind: .message, key: key)]] as [[InboxViewListItem]?] {
            let entries = InboxNormalListProjection.entries(rows: offItems,
                serverItems: serverItems, in: .inbox, search: "")
            let selections = entries.flatMap { entry -> [InboxSelection] in
                guard case let .message(message) = entry else { return [] }
                return message.members.map(\.id)
            }
            XCTAssertEqual(selections, [.request(key)], "OFF restores both old-server and server-ranked lists")
        }
        XCTAssertEqual(InboxBadge.count(requests: live.inboxRows, samples: SampleLibrary(),
                                       showsLocalExamples: false), 0, "Visible Progress rows stay excluded to match the Server APNs badge")

        flags.replace(RemoteFeatureFlagSnapshot(field: .object([
            JSONMember("progress_inbox", .bool(true))
        ])), connectionID: id)
        XCTAssertEqual(ProgressInboxProjection.rows(live.inboxRows.map(InboxItem.request),
                                                   search: "").map(\.key), [key])
    }

    func testNativeAndLegacyProgressClassifyOnceWhileRequestRemainsRequest() throws {
        let context = ProfileContext(identity: ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
            personID: ExactText("progress-person"), deviceID: ExactText("progress-device")), transportMode: .relay)
        let domain = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        let live = try LivePresentationStore(store: domain, context: context)
        for (index, wireType) in ["fyi", "progress", "request"].enumerated() {
            let key = RequestKey(accountScope: context.identity.personID,
                senderID: ExactText("sender"), messageID: ExactText("work-\(index)"))
            let payload = try JSONValue.parse(Data("""
                {"title":"Work update","message_type":"\(wireType)","progress":null}
                """.utf8))
            _ = try domain.apply(RelayEvent(sequence: UInt64(index + 1),
                body: .delivery(StoredRequest(key: key, originalPayload: payload), .message)), context: context)
            try live.refreshFromDurableStore()
            let request = try XCTUnwrap(live.request(for: key))
            let isProgress = wireType != "request"
            XCTAssertEqual(request.messageType, isProgress ? .progress : .request)
            XCTAssertEqual(request.messageProgress, isProgress ? .unavailable : nil)
            XCTAssertEqual(request.usesProgressControls, isProgress)
            XCTAssertEqual(request.supportsProgressDismissal, isProgress)
            let row = try XCTUnwrap(live.inboxRow(for: key))
            XCTAssertEqual(row.isProgress, isProgress)
            XCTAssertFalse(row.isFYI)
            XCTAssertNil(row.fyiSeenAction)
            XCTAssertFalse(live.markFYISeen(key, requestRevision: row.requestRevision))
        }
    }

    func testProgressSortsByAgentTimeThenIdentityWithUnavailableLast() throws {
        let a = try row("a")
        let b = try row("b")
        let latest = try row("latest", time: "2026-11-09T11:00:00Z")
        let bad = try row("unavailable", time: "bad")
        let rows = ProgressInboxProjection.rows([bad, b, latest, a].map(InboxItem.request), search: "")
        XCTAssertEqual(rows.map(\.title), ["latest", "a", "b", "unavailable"])
        XCTAssertEqual(rows.last?.progress, .unavailable)
    }

    func testDismissedProgressLeavesActiveListAndReappearsOnceWithSameIdentity() throws {
        var item = try row("work", percent: 100)
        item.progressDismissed = true
        XCTAssertTrue(ProgressInboxProjection.rows([.request(item)], search: "").isEmpty)
        item.progressDismissed = false
        XCTAssertEqual(ProgressInboxProjection.rows([.request(item)], search: "").map(\.key), [item.key])
    }

    func testDismissalHidesSeenRunningProgressWithoutClearingSeen() throws {
        var item = try row("running")
        item.serverSeen = true
        item.canDismissProgress = true
        XCTAssertEqual(item.progressTab, .inbox)
        XCTAssertFalse(item.isUnseenProgress)
        XCTAssertEqual(item.progressRowActions(isLive: true, isReplied: false), [.dismissProgress])
        XCTAssertTrue(item.fyiRowActions(isLive: true, isReplied: false).isEmpty)
        item.progressDismissed = true
        XCTAssertNil(item.progressTab)
        XCTAssertFalse(item.isUnseenProgress)
        XCTAssertTrue(item.progressRowActions(isLive: true, isReplied: false).isEmpty)
        item.progressDismissed = false
        XCTAssertEqual(item.progressTab, .inbox)
        XCTAssertFalse(item.isUnseenProgress)
    }

    func testDismissedFinishedSeenProgressLeavesRepliedAndSearch() throws {
        var item = try row("finished", percent: 100)
        item.progressIsFinished = true
        item.informationalSeenStatus = .confirmed
        XCTAssertEqual(ProgressInboxProjection.rows([.request(item)], search: "finished", in: .replied).count, 1)
        item.progressDismissed = true
        XCTAssertFalse(item.isActiveFYI)
        XCTAssertFalse(item.isRepliedFYI)
        XCTAssertFalse(InboxItem.request(item).usesNormalMessageList)
        XCTAssertTrue(ProgressInboxProjection.rows([.request(item)], search: "finished", in: .replied).isEmpty)
    }

    func testFinishedUnseenStaysInInboxWhileTerminalProgressMovesToReplied() throws {
        let complete = try row("complete", percent: 100)
        var closed = try row("closed")
        closed.isResolved = true
        var retracted = try row("retracted")
        retracted.isRetracted = true
        let items = [complete, closed, retracted].map(InboxItem.request)
        XCTAssertEqual(ProgressInboxProjection.rows(items, search: "").map(\.key), [complete.key])
        XCTAssertEqual(ProgressInboxProjection.rows(items, search: "", in: .replied).map(\.key), [closed.key])
        let ordinary = InboxNormalListProjection.entries(rows: items, serverItems: nil, in: .inbox, search: "")
        XCTAssertEqual(InboxNormalListProjection.inboxSections(ordinary).retracted.map(\.id),
                       [.request(retracted.key)])
    }

    func testProgressNeverCountsOrLeaksIntoOrdinaryListsIncludingServerOrder() throws {
        let ordinary = try row("ordinary", marked: false)
        let complete = try row("complete", percent: 100)
        let malformed = try row("malformed", time: "bad")
        var runningSeen = try row("running-seen")
        runningSeen.serverSeen = true
        var repliedProgress = complete
        repliedProgress.serverSeen = true
        var sharedProgress = try row("shared")
        sharedProgress.sharedUnreadChatCount = 1
        let progressRows = [complete, malformed, runningSeen, sharedProgress]
        let requests = [ordinary] + progressRows
        XCTAssertTrue(progressRows.allSatisfy { $0.isProgress && !$0.isFYI && !$0.isUnseenFYI })
        XCTAssertEqual(InboxOrder.priority.sortedFYIs(requests).map(\.key), [ordinary.key])
        XCTAssertEqual(InboxOrder.posted.sortedFYIs(requests).map(\.key), [ordinary.key])
        let inboxFYIs = FYIDigest.rows(requests, in: .inbox, activeFYIsOnly: true)
        XCTAssertEqual(inboxFYIs.filter(\.canMarkFYISeen).map(\.key), [ordinary.key])
        XCTAssertTrue(progressRows.allSatisfy { $0.fyiRowActions(isLive: true, isReplied: false).isEmpty })
        XCTAssertEqual(FYIDigest.rows(requests, in: .inbox, activeFYIsOnly: true).map(\.key), [ordinary.key])
        XCTAssertEqual(FYIDigest.rows(requests, in: .inbox, activeFYIsOnly: false).map(\.key), [ordinary.key])
        XCTAssertTrue(FYIDigest.rows([repliedProgress], in: .replied, activeFYIsOnly: true).isEmpty)
        XCTAssertEqual(FYIDigest.highlights(requests).map(\.key), [ordinary.key])
        let items = requests.map(InboxItem.request)
        XCTAssertEqual(InboxBadge.count(requests: requests, samples: SampleLibrary(),
                                       showsLocalExamples: false), 1)
        for tab in [InboxWorkspaceTab.inbox, .replied] {
            let filtered = InboxListProjection.filteredRows(items, in: tab, search: "")
            XCTAssertFalse(filtered.contains(where: \.isProgress))
            let server = requests.map { InboxViewListItem(kind: .message, key: $0.key) }
            let entries = InboxNormalListProjection.entries(rows: items, serverItems: server, in: tab, search: "")
            let keys = entries.flatMap { entry -> [InboxSelection] in
                guard case let .message(message) = entry else { return [] }
                return message.members.map(\.id)
            }
            for progress in [complete, malformed, runningSeen, sharedProgress] {
                XCTAssertFalse(keys.contains(.request(progress.key)))
            }
        }
    }

    func testFiveAndMoreDoesNotDependOnOrdinaryInboxAndSearchKeepsProgress() throws {
        let requests = try (0..<7).map { try row("work-\($0)") }
        let items = requests.map(InboxItem.request)
        let rows = ProgressInboxProjection.rows(items, search: "")
        XCTAssertEqual(ProgressInboxProjection.shown(rows, expanded: false).count, 5)
        XCTAssertEqual(ProgressInboxProjection.shown(rows, expanded: true).count, 7)
        XCTAssertEqual(ProgressInboxProjection.rows(items, search: "work-6").map(\.title), ["work-6"])
        XCTAssertTrue(InboxListProjection.filteredRows(items, in: .inbox, search: "").isEmpty)
        XCTAssertTrue(ProgressInboxProjection.rows([], search: "").isEmpty)
    }
}
