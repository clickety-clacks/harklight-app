import Foundation
import UIKit
import XCTest
@testable import Harklight
import AttentionDomain
import HarklightNativeRelay
import SwiftUI

final class InboxVisualRulesTests: XCTestCase {
    @MainActor
    func testOpeningStoreWithBuild351NewAreaDefaultsKeepsNormalRows() throws {
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("fixture.invalid"),
            personID: ExactText("person"), deviceID: ExactText("device"))
        let context = ProfileContext(identity: identity, transportMode: .relay)
        let repo = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        let key = RequestKey(accountScope: identity.personID, senderID: ExactText("sender"),
                             messageID: ExactText("cached-request"))
        let payload = try JSONValue.parse(Data(#"{"title":"Retained request"}"#.utf8))
        try repo.apply(RelayEvent(sequence: 1, body: .delivery(
            StoredRequest(key: key, originalPayload: payload), .message)), context: context)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        // Encoded by the old New-area ledger with an accepted request.
        let oldLedger = Data(#"""
        {
          "baselineEstablishedAccounts": [
            {
              "rawValue": "person"
            }
          ],
          "entriesByKey": [
            {
              "accountScope": {
                "rawValue": "person"
              },
              "messageID": {
                "rawValue": "cached-request"
              },
              "senderID": {
                "rawValue": "sender"
              }
            },
            {
              "acceptanceOrder": 1,
              "key": {
                "accountScope": {
                  "rawValue": "person"
                },
                "messageID": {
                  "rawValue": "cached-request"
                },
                "senderID": {
                  "rawValue": "sender"
                }
              },
              "receivedAt": 721692800
            }
          ],
          "highestAcceptanceOrderByAccount": [
            {
              "rawValue": "person"
            },
            1
          ],
          "knownMessageKeys": [
            {
              "accountScope": {
                "rawValue": "person"
              },
              "messageID": {
                "rawValue": "cached-request"
              },
              "senderID": {
                "rawValue": "sender"
              }
            }
          ]
        }
        """#.utf8)
        defaults.set(oldLedger, forKey: "harklight.new-message-area.v1")

        let store = try LivePresentationStore(store: repo, context: context, replyItemAreaDefaults: defaults)
        for order: InboxOrder in [.priority, .posted] {
            let entries = InboxNormalListProjection.entries(rows: store.inboxRows.map(InboxItem.request),
                serverItems: store.presentation.inboxViewListItems, in: .inbox, search: "", order: order)
            XCTAssertEqual(entries.map(\.id), [.message(.request(key))])
        }
        XCTAssertNotNil(store.replyItemAreaStore)
        XCTAssertEqual(defaults.data(forKey: "harklight.new-message-area.v1"), oldLedger)
    }

    @MainActor
    func testDigestDoesNotCacheAcrossAccountViews() async {
        let digest = FYIDigest()
        let highlights = FYIDigest.highlights([fyiRow("Garden")])
        func scope(_ account: String) -> FYIDigest.Scope {
            .inbox(ProfileContext(identity: ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
                personID: ExactText(account), deviceID: ExactText("device")), transportMode: .relay))
        }
        let firstScope = scope("first")
        let secondScope = scope("second")
        await digest.refresh(.init(highlights: highlights, scope: firstScope),
                             using: { _, _ in "First account summary" })
        XCTAssertEqual(digest.summary(for: firstScope), "First account summary")
        XCTAssertNil(digest.summary(for: secondScope))
        XCTAssertNil(digest.summary(for: .unavailable))
        await digest.refresh(.init(highlights: highlights, scope: .unavailable),
                             using: { _, _ in XCTFail("Read-only inbox must not generate"); return "" })
        XCTAssertNil(digest.summary(for: firstScope))
    }

    @MainActor
    func testCachedFYIsUseMetadataAcrossPagesWhenRelayIsDetached() throws {
        let rows = try NativeAppLaunch.makeFYITestStore().inboxRows
        let garden = try XCTUnwrap(rows.first { $0.title == "Community garden" })
        let museum = try XCTUnwrap(rows.first { $0.title == "Museum hours" })
        XCTAssertFalse(rows.contains { $0.key.messageID == ExactText("gone") })
        XCTAssertEqual(garden.key.messageID.rawValue, "legacy/fyi-garden")
        XCTAssertEqual(museum.key.messageID.rawValue, "i-204")
        XCTAssertEqual(garden.key.senderID.rawValue, "app:fixture/community")
        XCTAssertEqual(museum.key.senderID.rawValue, "fixture:community")
        XCTAssertEqual(garden.fyiPriorityScore, 0.9)
        XCTAssertEqual(museum.fyiPriorityScore, 0.5)
        XCTAssertEqual(garden.serverSeen, false)
        XCTAssertEqual(InboxOrder.priority.sortedFYIs(rows).map(\.key), [garden.key, museum.key])
        XCTAssertEqual(InboxOrder.posted.sortedFYIs(rows).map(\.key), [museum.key, garden.key])
    }

    @MainActor
    func testOpeningPlainFYILeavesItUnseenUntilExplicitSeen() throws {
        let store = try NativeAppLaunch.makeFYITestStore(gardenSeen: true)
        let row = try XCTUnwrap(store.inboxRows.first { $0.key.messageID == ExactText("i-204") })
        store.navigateMessage(from: nil, to: row.key)
        try store.refreshFromDurableStore()
        let opened = try XCTUnwrap(store.inboxRow(for: row.key))
        XCTAssertTrue(opened.isUnseenFYI)
        XCTAssertTrue(opened.isActiveFYI)
        XCTAssertFalse(opened.isSeenPending)
        XCTAssertFalse(opened.isRepliedFYI)
        XCTAssertTrue(opened.canMarkFYISeen)
        XCTAssertEqual(FYIDigest.highlights(store.inboxRows).map(\.key), [row.key])
        XCTAssertEqual(InboxBadge.count(requests: store.inboxRows, samples: SampleLibrary(),
                                       showsLocalExamples: false), 1)
        let afterOpen = try store.fyiTestSnapshot()
        XCTAssertTrue(afterOpen.pendingMessageOpens.isEmpty)
        XCTAssertTrue(afterOpen.intents.isEmpty)

        XCTAssertTrue(store.markFYISeen(row.key, requestRevision: row.requestRevision))
        let explicitSeen = try XCTUnwrap(store.fyiTestSnapshot().pendingMessageOpens.first)
        XCTAssertEqual(explicitSeen.requestKey, row.key)
        try store.refreshFromDurableStore()
        let pending = try XCTUnwrap(store.inboxRow(for: row.key))
        XCTAssertTrue(pending.isActiveFYI)
        XCTAssertTrue(pending.isSeenPending)
        XCTAssertNil(pending.fyiSeenAction)
        XCTAssertTrue(store.retrySeen(row.key, requestRevision: row.requestRevision))
        XCTAssertEqual(try store.fyiTestSnapshot().pendingMessageOpens.map(\.id), [explicitSeen.id])
    }

    @MainActor
    func testFinishingProgressWaitsForTheSavedSeenFlagBeforeOfferingAnAnswer() throws {
        for rejected in [false, true] {
            let store = try NativeAppLaunch.makeFYITestStore(includeProgress: true, progressPercent: 40)
            let running = try XCTUnwrap(store.inboxRows.first { $0.isProgress })
            XCTAssertTrue(store.markProgressSeen(running.key, requestRevision: running.requestRevision))
            let flag = try XCTUnwrap(store.fyiTestSnapshot().pendingMessageOpens.first)

            try store.applyFYIProgressTestSnapshot(percent: 40, seen: false, revision: 5, wireType: .progress)
            XCTAssertEqual(try store.fyiTestSnapshot().pendingMessageOpens.map(\.id), [flag.id])
            try store.applyFYIProgressTestSnapshot(percent: 100, seen: false, revision: 6, wireType: .progress)
            let finished = try XCTUnwrap(store.inboxRow(for: running.key))
            XCTAssertNotEqual(finished.requestRevision, flag.requestRevision)
            XCTAssertTrue(finished.isSeenPending)
            XCTAssertEqual(finished.progressTab, .inbox)
            XCTAssertNil(finished.progressSeenAction)
            XCTAssertFalse(store.markProgressSeen(finished.key, requestRevision: finished.requestRevision))
            XCTAssertTrue(store.retrySeen(finished.key, requestRevision: finished.requestRevision))
            let snapshot = try store.fyiTestSnapshot()
            XCTAssertEqual(snapshot.pendingMessageOpens.map(\.id), [flag.id])
            XCTAssertTrue(snapshot.intents.isEmpty)

            if !rejected {
                try store.applyFYIProgressTestSnapshot(percent: 100, seen: true, revision: 7,
                                                      requestRevision: 6, wireType: .progress)
                XCTAssertEqual(try store.fyiTestSnapshot().pendingMessageOpens.map(\.id), [flag.id])
            }
            try store.settleFYITestFlag(flag.id, rejected: rejected)
            let settled = try XCTUnwrap(store.inboxRow(for: running.key))
            XCTAssertFalse(settled.isSeenPending)
            XCTAssertEqual(settled.progressTab, rejected ? .inbox : .replied)
            XCTAssertEqual(settled.progressSeenAction, rejected ? .answer : nil)
        }
    }

    @MainActor
    func testSubstantiveProgressEditDiscardsAnOlderSeenFlag() throws {
        let store = try NativeAppLaunch.makeFYITestStore(includeProgress: true, progressPercent: 40)
        let row = try XCTUnwrap(store.inboxRows.first { $0.isProgress })
        XCTAssertTrue(store.markProgressSeen(row.key, requestRevision: row.requestRevision))

        try store.applyFYIProgressTestSnapshot(percent: 100, seen: false, revision: 6, title: "A revised task")
        let edited = try XCTUnwrap(store.inboxRow(for: row.key))
        XCTAssertTrue(edited.isUnseenProgress)
        XCTAssertFalse(edited.isSeenPending)
        XCTAssertEqual(edited.progressSeenAction, .answer)
        XCTAssertTrue(try store.fyiTestSnapshot().pendingMessageOpens.isEmpty)
    }

    @MainActor
    func testProgressUpdatesUseServerSeenAndLatestCompletionState() throws {
        let store = try NativeAppLaunch.makeFYITestStore(includeProgress: true,
            progressPercent: 40, gardenSeen: true, museumSeen: true)
        let original = try XCTUnwrap(store.inboxRows.first { $0.isProgress })
        XCTAssertTrue(store.markProgressSeen(original.key, requestRevision: original.requestRevision))
        let pending = try XCTUnwrap(store.inboxRow(for: original.key))
        XCTAssertTrue(pending.isSeenPending)
        XCTAssertEqual(pending.progressTab, .inbox)
        XCTAssertFalse(pending.hidesDuringInboxSubmission)

        let flag = try XCTUnwrap(store.fyiTestSnapshot().pendingMessageOpens.first)
        try store.applyFYIProgressTestSnapshot(percent: 40, seen: true, revision: 5)
        try store.settleFYITestFlag(flag.id)
        let seen = try XCTUnwrap(store.inboxRow(for: original.key))
        XCTAssertFalse(seen.isUnseenProgress)
        XCTAssertEqual(seen.progressTab, .inbox)
        XCTAssertFalse(seen.hidesDuringInboxSubmission)
        XCTAssertNotEqual(seen.progressTab, .replied)
        XCTAssertNil(seen.progressSeenAction)
        XCTAssertTrue(FYIDigest.highlights(store.inboxRows).isEmpty)
        XCTAssertEqual(ProgressInboxProjection.rows([.request(seen)], search: "").map(\.key), [original.key])

        try store.applyFYIProgressTestSnapshot(percent: 100, seen: true, revision: 6)
        let finished = try XCTUnwrap(store.inboxRow(for: original.key))
        XCTAssertFalse(finished.isUnseenProgress, "A carried Seen flag survives finishing")
        XCTAssertNotEqual(finished.progressTab, .inbox)
        XCTAssertEqual(finished.progressTab, .replied)
        XCTAssertNil(finished.progressSeenAction)
        XCTAssertEqual(ProgressInboxProjection.rows([.request(finished)], search: "Progress",
                                                    in: .replied).map(\.key), [original.key])
        XCTAssertTrue(ProgressInboxProjection.rows([.request(finished)], search: "").isEmpty)
        XCTAssertTrue(FYIDigest.highlights(store.inboxRows).isEmpty)
        try store.applyFYIProgressTestSnapshot(percent: 70, seen: false, revision: 7)
        let updated = try XCTUnwrap(store.inboxRow(for: original.key))
        XCTAssertTrue(updated.isUnseenProgress, "Server 0.2.8 clears Seen on a substantive Progress update")
        XCTAssertEqual(updated.progressSeenAction, .seenFlag)
        XCTAssertEqual(updated.progressTab, .inbox)
        XCTAssertNotEqual(updated.progressTab, .replied)
        XCTAssertFalse(store.markProgressSeen(original.key, requestRevision: original.requestRevision))


        try store.applyFYIProgressTestSnapshot(percent: 100, seen: false, revision: 8)
        XCTAssertEqual(store.inboxRow(for: original.key)?.progressSeenAction, .answer)
        try store.applyFYIProgressTestSnapshot(percent: 60, seen: true, revision: 9)
        XCTAssertNil(store.inboxRow(for: original.key)?.progressSeenAction, "A carried flag survives regression")
        try store.applyFYIProgressTestSnapshot(percent: 60, seen: false, revision: 10)
        XCTAssertEqual(store.inboxRow(for: original.key)?.progressSeenAction, .seenFlag)
    }

    @MainActor
    func testFYIProjectionReconciles135TerminalChangesAndKeepsLegacyRepliedSearch() throws {
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("fixture.invalid"),
            personID: ExactText("fyi-fixture"), deviceID: ExactText("device"))
        let context = ProfileContext(identity: identity, transportMode: .relay)
        let model = ServerModelV2Store(fileURL: nil)
        let repo = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = try LivePresentationStore(store: repo, context: context, replyItemAreaDefaults: defaults)

        let openCount = 135
        let itemCount = 840
        let initial = NativeAppLaunch.fyiBulkTestChanges(
            indices: 0..<itemCount, firstRevision: 1, openCount: openCount)
        try model.apply(initial, cursor: UInt64(itemCount))
        try repo.restoreCachedServerState(ServerModelV2Projection.cachedState(model.snapshot, identity: identity),
                                          context: context)
        try store.refreshFromDurableStore()
        let original = store.inboxRows
        let badgeBefore = InboxBadge.count(requests: original, samples: SampleLibrary(), showsLocalExamples: false)
        XCTAssertEqual(badgeBefore, openCount)
        XCTAssertEqual(original.filter(\.isActiveFYI).count, openCount)
        XCTAssertEqual(FYIDigest.highlights(original).count, 4)
        XCTAssertTrue(InboxOrder.priority.sortedFYIs(original.filter(\.isActiveFYI)).contains { $0.title == "Bulletin 1" })

        let batch = NativeAppLaunch.fyiBulkTestChanges(
            indices: 0..<openCount, firstRevision: itemCount + 1, openCount: 0)
        try model.apply(batch, cursor: UInt64(itemCount + openCount))
        try repo.restoreCachedServerState(ServerModelV2Projection.cachedState(model.snapshot, identity: identity),
                                          context: context)
        try store.refreshFromDurableStore()
        let liveRows = store.inboxRows
        XCTAssertTrue(liveRows.filter(\.isActiveFYI).isEmpty)
        XCTAssertTrue(FYIDigest.highlights(liveRows).isEmpty)
        let badgeCount = InboxBadge.count(requests: liveRows, samples: SampleLibrary(), showsLocalExamples: false)
        XCTAssertEqual(badgeCount, 0)

        for serverItems in [nil, store.presentation.inboxViewListItems] {
            let replied = InboxNormalListProjection.entries(rows: liveRows.map(InboxItem.request),
                serverItems: serverItems, in: .replied, search: "")
            XCTAssertGreaterThan(replied.count, 500)
            let search = InboxNormalListProjection.entries(rows: liveRows.map(InboxItem.request),
                serverItems: serverItems, in: .replied, search: "Bulletin 501")
            XCTAssertEqual(search.count, 1, "A legacy FYI stays searchable in Replied.")
        }
        let relaunched = try LivePresentationStore(store: repo, context: context)
        XCTAssertTrue(relaunched.inboxRows.filter(\.isActiveFYI).isEmpty)
    }

    @MainActor
    func testTerminalFYIsKeepOnlyEligibleSeenFlagsAndOpeningARetractionDoesNotMarkSeen() throws {
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("fixture.invalid"),
            personID: ExactText("terminal-fyi-fixture"), deviceID: ExactText("device"))
        let context = ProfileContext(identity: identity, transportMode: .relay)
        let repo = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        let model = ServerModelV2Store(fileURL: nil)
        let states = ["cleared", "expired", "retracted", "superseded"]
        let cases = states.flatMap { state in
            [false, true].flatMap { progress in
                [false, true].map { seen in (state: state, progress: progress, seen: seen) }
            }
        }
        let now = UInt64(Date().timeIntervalSince1970 * 1000)
        let sender = ExactText("fixture:community")

        func changes(terminal: Bool) -> [ServerModelV2Store.Change] {
            cases.enumerated().map { index, item in
                let rev = index + 1 + (terminal ? cases.count : 0)
                let progress = item.progress ? #","progress":{"percent":0,"updated_at":"2026-11-25T00:00:00Z","stage":"","segments":[]}"# : ""
                let outcome = terminal ? #","terminal":{"state":"\#(item.state)","at_ms":\#(now)}"# : ""
                let body = #"""
                    {"item_id":"terminal-\#(index)","sender":"\#(sender.rawValue)","rev":\#(rev),
                     "request_revision":1,"seen":\#(item.seen),"message":{"message_type":"fyi",
                     "title":"Synthetic terminal bulletin"\#(progress)},
                     "files":[],"chat":{"started":false},"rank":{"key":"\#(index)","section":"current"}\#(outcome)}
                    """#
                return .init(rev: UInt64(rev), kind: "item", data: Data(body.utf8))
            }
        }

        try model.apply(changes(terminal: false), cursor: UInt64(cases.count))
        try repo.restoreCachedServerState(ServerModelV2Projection.cachedState(model.snapshot, identity: identity), context: context)
        let store = try LivePresentationStore(store: repo, context: context)
        XCTAssertEqual(store.inboxRows.filter(\.isRepliedFYI).count, 4)

        try model.apply(changes(terminal: true), cursor: UInt64(cases.count * 2))
        try repo.restoreCachedServerState(ServerModelV2Projection.cachedState(model.snapshot, identity: identity), context: context)
        try store.refreshFromDurableStore()
        XCTAssertEqual(store.inboxRows.filter(\.isRepliedFYI).count, 2)
        XCTAssertTrue(store.inboxRows.filter(\.isActiveFYI).isEmpty)
        for (index, item) in cases.enumerated() {
            let key = RequestKey(accountScope: identity.personID, senderID: sender,
                                 messageID: ExactText("terminal-\(index)"))
            let row = try XCTUnwrap(store.inboxRow(for: key))
            let keepsSeenGroup = !item.progress && item.seen && (item.state == "cleared" || item.state == "expired")
            XCTAssertEqual(row.isRepliedFYI, keepsSeenGroup, "\(item)")
            if item.state == "retracted" {
                XCTAssertTrue(row.isRetracted)
                store.navigateMessage(from: nil, to: key)
            }
            if item.progress {
                XCTAssertFalse(row.isFYI)
                switch item.state {
                case "retracted":
                    XCTAssertNil(row.progressTab)
                    XCTAssertTrue(InboxItem.request(row).usesNormalMessageList)
                case "superseded":
                    XCTAssertTrue(ProgressInboxProjection.rows([.request(row)], search: "").isEmpty)
                    XCTAssertEqual(ProgressInboxProjection.rows([.request(row)],
                        search: "Synthetic terminal bulletin").map(\.key), [key])
                default:
                    XCTAssertEqual(row.progressTab, .replied)
                }
            }
        }
        XCTAssertTrue(try store.fyiTestSnapshot().pendingMessageOpens.isEmpty)
    }

    @MainActor
    func testPendingTypedAndUntypedFYIsStayInInboxUntilServerConfirmsSeen() throws {
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("fixture.invalid"),
            personID: ExactText("fixture-person"), deviceID: ExactText("fixture-device"))
        let context = ProfileContext(identity: identity, transportMode: .relay)
        let persistence = MemoryPendingActionPersistence()
        let repository = try ClientRepository(context: context, persistence: persistence)
        let model = ServerModelV2Store(fileURL: nil)
        let initialItems = NativeAppLaunch.fyiBulkTestChanges(indices: 0..<2, firstRevision: 1, openCount: 2)
        try model.apply(initialItems, cursor: 2)
        let cached = ServerModelV2Projection.cachedState(model.snapshot, identity: identity)
        try repository.restoreCachedServerState(cached, context: context)
        let store = try LivePresentationStore(store: repository, context: context)
        XCTAssertEqual(store.inboxRows.count, 2)
        XCTAssertEqual(store.inboxRows.compactMap(\.declaredMessageType), [.fyi])
        for row in store.inboxRows {
            XCTAssertTrue(store.markFYISeen(row.key, requestRevision: row.requestRevision))
        }

        let reopened = try ClientRepository(context: context, persistence: persistence)
        try reopened.restoreCachedServerState(cached, context: context)
        let relaunched = try LivePresentationStore(store: reopened, context: context)

        func checkRouting(confirmed: Bool, stage: String) {
            let rows = relaunched.inboxRows
            XCTAssertEqual(rows.count, 2)
            let items = rows.map(InboxItem.request)
            let references = rows.map { row in
                InboxViewListItem(kind: .message, key: row.key,
                    freeSection: InboxFreeSection(state: confirmed ? .history : .active, group: .common))
            }
            for row in rows {
                XCTAssertEqual(row.isActiveFYI, !confirmed, stage)
                XCTAssertEqual(row.isSeenPending, !confirmed, stage)
                XCTAssertEqual(row.isRepliedFYI, confirmed, stage)
                XCTAssertEqual(row.isBundledFYI(in: .replied), confirmed, stage)
            }
            for (serverItems, version) in [(nil, nil), (references, nil), (references, 1)] {
                for query in ["", "Bulletin"] {
                    let entries = InboxNormalListProjection.entries(rows: items,
                        serverItems: serverItems, freeOrderVersion: version, in: .replied, search: query)
                    XCTAssertEqual(entries.count, confirmed ? 2 : 0,
                                   "\(stage), order \(String(describing: version)), query \(query)")
                }
                let inbox = InboxNormalListProjection.entries(rows: items,
                    serverItems: serverItems, freeOrderVersion: version, in: .inbox, search: "Bulletin")
                XCTAssertEqual(inbox.count, confirmed ? 0 : 2, stage)
            }
        }

        checkRouting(confirmed: false, stage: "Offline relaunch")
        let saved = try relaunched.fyiTestSnapshot().intents
        XCTAssertEqual(saved.count, 2)
        for intent in saved.values {
            try reopened.recordAcceptedOperation(intent.intentID, operationID: intent.operationID,
                terminalSequence: 3, context: context)
        }
        try relaunched.refreshFromDurableStore()
        checkRouting(confirmed: false, stage: "Accepted, terminal still pending")

        let terminalItems = NativeAppLaunch.fyiBulkTestChanges(indices: 0..<2, firstRevision: 3,
                                                               openCount: 0, allSeen: true)
        try model.apply(terminalItems, cursor: 4)
        try reopened.restoreCachedServerState(
            ServerModelV2Projection.cachedState(model.snapshot, identity: identity), context: context)
        try relaunched.refreshFromDurableStore()
        checkRouting(confirmed: true, stage: "Confirmed by the server")
    }

    @MainActor
    func testDefinitivelyFailedSeenCanBeMarkedAgain() throws {
        let store = try NativeAppLaunch.makeFYITestStore(includeProgress: true, progressPercent: 100)
        let row = try XCTUnwrap(store.inboxRows.first { $0.isProgress })
        XCTAssertTrue(store.markProgressSeen(row.key, requestRevision: row.requestRevision))
        let original = try XCTUnwrap(store.fyiTestSnapshot().intents.values.first)
        try store.rejectFYITestAnswer(original)

        let failed = try XCTUnwrap(store.inboxRow(for: row.key))
        XCTAssertTrue(failed.hasFailedResponse)
        XCTAssertEqual(failed.seenSubmissionMark, .failed)
        XCTAssertEqual(failed.progressSeenAction, .answer)
        XCTAssertTrue(store.markProgressSeen(row.key, requestRevision: row.requestRevision))
        let pending = try XCTUnwrap(store.inboxRow(for: row.key))
        XCTAssertTrue(pending.isSeenPending)
        XCTAssertEqual(pending.seenSubmissionMark, .sending)
        XCTAssertNotEqual(store.request(for: row.key)?.intentReceipt?.opID, original.operationID)
    }

    private func fyiRow(_ id: String) -> InboxRequestRow {
        var row = InboxRequestRow(
            key: RequestKey(accountScope: ExactText("person"), senderID: ExactText("sender"),
                            messageID: ExactText(id)),
            title: id, sender: "Sender", status: "")
        row.declaredMessageType = .fyi
        return row
    }
}
