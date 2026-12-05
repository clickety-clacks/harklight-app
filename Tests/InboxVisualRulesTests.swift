import Foundation
import UIKit
import XCTest
@testable import Harklight
import AttentionDomain
import HarklightNativeRelay
import SwiftUI

final class InboxVisualRulesTests: XCTestCase {
    @MainActor
    func testInboxRowGrowsAtLargestAccessibilitySize() throws {
        var row = InboxRequestRow(
            key: RequestKey(accountScope: ExactText("snapshot"), senderID: ExactText("sender"),
                            messageID: ExactText("accessible-row")),
            title: "Please review the delivery plan", sender: "Product updates", status: "")
        row.bodyText = "The delivery plan is ready for your review. Please confirm the next step."
        row.inboxPriority = .now
        row.duePhrase = .init(dayLine: "Due tomorrow", timeLine: "at 9:30 AM",
                              accessibilityLabel: "Due tomorrow at 9:30 AM")
        row.createdAt = Date(timeIntervalSince1970: 1796230387)
        for width in [393.0, 768.0] {
            func render(_ size: DynamicTypeSize) throws -> UIImage {
                let renderer = ImageRenderer(content: InboxRowContent(row: row, messageTab: .inbox)
                    .environment(\.dynamicTypeSize, size)
                    .environment(\.colorScheme, .light)
                    .padding(16)
                    .frame(width: width)
                    .background(.white))
                renderer.scale = 2
                return try XCTUnwrap(renderer.uiImage)
            }
            let standard = try render(.large)
            let accessible = try render(.accessibility5)
            XCTAssertGreaterThan(accessible.size.height, standard.size.height,
                                 "The row must grow with the largest accessibility text size.")
            let attachment = XCTAttachment(image: accessible)
            attachment.name = "inbox-accessibility5-\(Int(width))"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    func testServerMembershipChangesFinishBeforePriorityReorder() {
        let previous = ["first", "removed", "last"]
        let desired = ["inserted", "last", "first"]

        let membership = ["first", "inserted", "last"]
        XCTAssertEqual(InboxListMotion.nextStage(from: previous, to: desired), .membership(membership))
        XCTAssertEqual(InboxListMotion.nextStage(from: membership, to: desired), .reorder(desired))
        XCTAssertNil(InboxListMotion.nextStage(from: desired, to: desired))
    }

    func testFailedSubmissionReturnsToOriginalIndexBeforeApplyingNewPriority() {
        let previous = ["first", "submitted", "last"]
        let withoutSubmission = ["first", "last"]
        XCTAssertEqual(InboxListMotion.nextStage(from: previous, to: withoutSubmission),
                       .membership(withoutSubmission))

        let desired = ["submitted", "last", "first"]
        XCTAssertEqual(InboxListMotion.nextStage(from: withoutSubmission, to: desired,
                                                restoring: ["submitted": 1]), .membership(previous))
        XCTAssertEqual(InboxListMotion.nextStage(from: previous, to: desired), .reorder(desired))
    }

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
            XCTAssertEqual(entries.map(\.id), [.message(.row(.request(key)))])
        }
        XCTAssertNotNil(store.replyItemAreaStore)
        XCTAssertEqual(defaults.data(forKey: "harklight.new-message-area.v1"), oldLedger)
    }

    func testFYIPostedSortUsesOriginalServerTimeInsteadOfUpdatedContent() {
        var later = fyiRow("later")
        later.serverPostedAt = Date(timeIntervalSince1970: 200)
        later.createdAt = Date(timeIntervalSince1970: 10)
        later.fyiPriority = .low
        var earlier = fyiRow("earlier")
        earlier.serverPostedAt = Date(timeIntervalSince1970: 100)
        earlier.createdAt = Date(timeIntervalSince1970: 400)
        earlier.fyiPriority = .high

        XCTAssertEqual(InboxOrder.posted.sortedFYIs([earlier, later]).map(\.key), [later.key, earlier.key])
        XCTAssertEqual(InboxOrder.priority.sortedFYIs([later, earlier]).map(\.key), [earlier.key, later.key])
    }

    @MainActor
    func testPreparedFYIsPreserveOrderVisibilityAndCurrentRows() {
        var high = fyiRow("high")
        high.serverPostedAt = Date(timeIntervalSince1970: 100)
        high.fyiPriority = .high
        high.declaredMessageKind = .blocker
        var later = fyiRow("later")
        later.serverPostedAt = Date(timeIntervalSince1970: 200)
        later.fyiPriority = .low
        var tie = InboxRequestRow(key: RequestKey(accountScope: high.key.accountScope,
            senderID: ExactText("a-sender"), messageID: ExactText("tie")), title: "Tie", sender: "Sender", status: "")
        tie.declaredMessageType = .fyi
        tie.serverPostedAt = later.serverPostedAt
        tie.fyiPriority = .low
        var undated = fyiRow("undated")
        undated.fyiPriority = .low
        var seen = fyiRow("seen")
        seen.serverSeen = true
        var pending = fyiRow("pending")
        pending.hidesDuringInboxSubmission = true
        pending.serverPostedAt = Date(timeIntervalSince1970: 300)
        let plain = InboxRequestRow(key: RequestKey(accountScope: high.key.accountScope,
            senderID: high.key.senderID, messageID: ExactText("plain")), title: "Plain", sender: "Sender", status: "")
        let rows = [plain, high, later, tie, undated, seen, pending]
        let model = InboxListModel()
        func projected(_ rows: [InboxRequestRow], build: UInt64?, tab: InboxMessageTab = .inbox,
                       active: Bool = true) -> FYIListProjected {
            model.fyiProjection(rows: rows, key: .init(rowsBuild: build, tab: tab, activeFYIsOnly: active))
        }
        let inbox = projected(rows, build: 1)
        XCTAssertEqual(inbox.items.map(\.key), [high.key, later.key, tie.key, undated.key, pending.key])
        XCTAssertEqual(inbox.sorted(.priority).map(\.key), [high.key, tie.key, later.key, undated.key])
        XCTAssertEqual(inbox.sorted(.posted).map(\.key), [tie.key, later.key, high.key, undated.key])
        XCTAssertEqual(inbox.digest.latest?.key, tie.key)
        XCTAssertEqual(inbox.digest.unseenCount, 4)
        XCTAssertTrue(inbox.digest.importance.hasBlocker)
        XCTAssertEqual(inbox.digest.importance.priority, .high)
        XCTAssertEqual(inbox.rollbackKeys, [pending.key])
        XCTAssertEqual(inbox.visibleKeys, [high.key, later.key, tie.key, undated.key])
        XCTAssertEqual(projected(rows, build: 1, tab: .replied).items.map(\.key), [seen.key])
        XCTAssertTrue(projected(rows, build: 1, tab: .replied, active: false).items.isEmpty)
        let archived = projected(rows, build: 1, active: false)
        XCTAssertEqual(archived.items.map(\.key), rows.filter(\.isFYI).map(\.key))
        XCTAssertTrue(archived.sorted(.posted).contains { $0.key == seen.key })
        // Switching mode and sort must not replace the live Inbox with archived rows.
        XCTAssertEqual(projected(rows, build: 1).sorted(.posted).map(\.key), inbox.sorted(.posted).map(\.key))
        var updated = rows
        updated[1].serverSeen = true
        updated[2].bodyText = "The sender updated these details."
        let next = projected(updated, build: 2)
        XCTAssertFalse(next.visibleKeys.contains(high.key))
        XCTAssertEqual(next.sorted(.priority).first { $0.key == later.key }?.bodyText, updated[2].bodyText)
        XCTAssertEqual(projected(updated, build: 2, tab: .replied).items.map(\.key), [high.key, seen.key])
        XCTAssertTrue(projected(rows, build: nil).visibleKeys.contains(high.key))
        XCTAssertFalse(projected(updated, build: nil).visibleKeys.contains(high.key),
                       "A fixture without a row build must still reflect current Seen state.")
    }

    @MainActor
    func testPreparedFYIReadsMatchRepeatedSortsForOneThousandMessages() {
        let rows = (0..<1_000).map { index in
            var row = fyiRow("fyi-\(index)")
            row.serverPostedAt = index.isMultiple(of: 13) ? nil : Date(timeIntervalSince1970: Double(index % 40))
            row.fyiPriorityScore = Double(index % 100) / 100
            row.bodyText = "Details \(index)"
            return row
        }
        func oldRows() -> [InboxRequestRow] {
            FYIDigest.rows(rows, in: .inbox, activeFYIsOnly: true).filter { !$0.hidesDuringInboxSubmission }
        }
        let iterations = 50
        var oldOrder: [InboxRequestRow] = []
        var oldLatest: InboxRequestRow?
        var oldChecksum = 0
        var oldImportance = FYIDigestImportance()
        let beforeStart = CFAbsoluteTimeGetCurrent()
        for _ in 0..<iterations {
            let visible = oldRows()
            oldOrder = InboxOrder.priority.sortedFYIs(visible)
            oldLatest = InboxOrder.posted.sortedFYIs(visible).first
            oldImportance = FYIDigestImportance(items: visible)
            oldChecksum += oldOrder.count + visible.filter(\.isUnseenFYI).count + (oldImportance.isEmpty ? 0 : 1)
        }
        let before = CFAbsoluteTimeGetCurrent() - beforeStart
        let model = InboxListModel()
        let key = InboxListModel.FYIKey(rowsBuild: 1, tab: .inbox, activeFYIsOnly: true)
        let prepareStart = CFAbsoluteTimeGetCurrent()
        let prepared = model.fyiProjection(rows: rows, key: key)
        _ = prepared.sorted(.priority)
        _ = prepared.digest
        let preparation = CFAbsoluteTimeGetCurrent() - prepareStart
        var newChecksum = 0
        let afterStart = CFAbsoluteTimeGetCurrent()
        for _ in 0..<iterations {
            let kept = model.fyiProjection(rows: rows, key: key)
            newChecksum += kept.sorted(.priority).count + kept.digest.unseenCount + (kept.digest.importance.isEmpty ? 0 : 1)
        }
        let after = CFAbsoluteTimeGetCurrent() - afterStart
        XCTAssertEqual(newChecksum, oldChecksum)
        XCTAssertEqual(prepared.sorted(.priority).map(\.key), oldOrder.map(\.key))
        XCTAssertEqual(prepared.sorted(.priority).map(\.bodyText), oldOrder.map(\.bodyText))
        XCTAssertEqual(prepared.sorted(.posted).map(\.key), InboxOrder.posted.sortedFYIs(oldRows()).map(\.key))
        XCTAssertEqual(prepared.digest.latest?.key, oldLatest?.key)
        XCTAssertEqual(prepared.digest.importance, oldImportance)
        print(String(format: "FYI projection, 1000 messages x %d reads: before=%.3f ms, after=%.3f ms, preparation=%.3f ms",
                     iterations, before * 1_000, after * 1_000, preparation * 1_000))
    }

    func testFYISeenUsesExistingResponseStateAndKeepsConfirmedRows() {
        var item = fyiRow("item")
        item.informationalSeenStatus = .available
        item.canMarkSeen = true
        XCTAssertTrue(item.canMarkFYISeen)
        item.informationalSeenStatus = .pending
        item.canMarkSeen = false
        XCTAssertTrue(item.isUnseenFYI)
        XCTAssertFalse(item.canMarkFYISeen)
        item.informationalSeenStatus = .confirmed
        item.serverSeen = false
        XCTAssertFalse(item.isUnseenFYI)
        XCTAssertEqual(InboxOrder.priority.sortedFYIs([item]).map(\.key), [item.key])
    }

    func testFYIRowActionsDistinguishUnavailableSeenFromRetry() {
        var item = fyiRow("item")
        func actions(replied: Bool = false, live: Bool = true) -> [InboxRowAction] {
            item.fyiRowActions(isLive: live, isReplied: replied)
        }

        XCTAssertEqual(actions(), [], "Missing Seen data does not expose an action.")
        item.canSetSeenFlag = true
        XCTAssertEqual(actions(), [.seen])
        XCTAssertEqual(actions(live: false), [], "An archive cannot send.")
        XCTAssertEqual(actions(replied: true), [], "Replied cannot offer a second Seen.")

        item.seenFlagPending = true
        XCTAssertEqual(actions(), [], "A pending write cannot be duplicated.")
        item.canRetrySeen = true
        XCTAssertEqual(actions(), [.retrySeen])

        item = fyiRow("ended")
        item.canSetSeenFlag = true
        item.seenHasEnded = true
        XCTAssertEqual(actions(), [])
        item.seenHasEnded = false
        item.isRetracted = true
        XCTAssertEqual(actions(), [])
    }

    func testExplicitFYIWithoutResponseUsesOrdinaryNativeSeen() {
        var item = fyiRow("item")
        item.canSetSeenFlag = true
        item.serverSeen = false
        XCTAssertTrue(item.canMarkFYISeen)
        item.serverSeen = true
        XCTAssertFalse(item.canMarkFYISeen)
        item.declaredMessageType = .request
        XCTAssertFalse(item.isFYI)
    }

    @MainActor
    func testNormalFYIsReachTheDigestModel() async {
        let rows = ["Garden", "Museum", "Station", "Library", "Market"].enumerated().map { index, title in
            var row = fyiRow(title)
            row.serverPostedAt = Date(timeIntervalSince1970: TimeInterval(100 - index))
            return row
        }
        let highlights = FYIDigest.highlights(Array(rows.reversed()))
        XCTAssertEqual(highlights.map(\.key), rows.prefix(4).map(\.key))
        let digest = FYIDigest()
        var calls: [String] = []
        await digest.refresh(.init(highlights: highlights), using: { text, _ in
            calls.append(text)
            return "Garden reopened. Museum extended hours."
        })
        XCTAssertEqual(calls.count, 1)
        XCTAssertTrue(calls.first?.contains("Garden") == true)
        XCTAssertTrue(calls.first?.contains("Museum") == true)
        XCTAssertEqual(digest.summary, "Garden reopened. Museum extended hours.")
    }

    @MainActor
    func testDigestPrefersUnseenAndRanksHighPriorityFirst() {
        var urgentSeen = fyiRow("Urgent seen")
        urgentSeen.fyiPriority = .now
        urgentSeen.serverSeen = true
        var high = fyiRow("High")
        high.fyiPriority = .high
        var urgent = fyiRow("Urgent")
        urgent.fyiPriorityScore = 0.92
        var retracted = fyiRow("Retracted")
        retracted.fyiPriority = .now
        retracted.isRetracted = true
        let rows = [fyiRow("Normal"), high, urgentSeen, retracted, urgent]
        XCTAssertEqual(FYIDigest.highlights(rows).map(\.key), [urgent.key, high.key])
        XCTAssertEqual(FYIDigest.highlights([urgentSeen, fyiRow("Normal")]).map(\.key),
                       [fyiRow("Normal").key])
    }

    @MainActor
    func testDigestIsEmptyWhenAllFYIsAreSeen() {
        var high = fyiRow("High")
        high.fyiPriority = .high
        high.serverSeen = true
        var urgent = fyiRow("Urgent")
        urgent.fyiPriority = .now
        urgent.serverSeen = true
        XCTAssertTrue(FYIDigest.highlights([high, urgent]).isEmpty)
    }

    @MainActor
    func testDigestDropsTerminalPlainFYIWithoutAnOpenedFlag() throws {
        let store = try NativeAppLaunch.makeFYITestStore(includeProgress: true, progressPercent: 100,
            progressTerminal: #"{"state":"expired","at_ms":1700000003000}"#)
        let expired = try XCTUnwrap(store.inboxRows.first { $0.isProgress })
        var plain = expired
        plain.declaredMessageType = .fyi
        plain.progress = nil
        plain.informationalSeenStatus = nil

        XCTAssertTrue(FYIDigest.highlights([plain]).isEmpty)
    }

    @MainActor
    func testDigestFallsBackWhenTheModelRefusesAllHighlights() async {
        let digest = FYIDigest()
        let request = FYIDigest.Request(highlights: FYIDigest.highlights([fyiRow("Garden"), fyiRow("Museum")]))
        var calls: [String] = []
        var failures: [OnDeviceMessageSummarizer.Failure] = []
        await digest.refresh(request, using: { text, _ in
            calls.append(text)
            throw OnDeviceMessageSummarizer.Failure.guardrail
        }, onFallback: { failures.append($0) })
        XCTAssertEqual(calls.count, 3)
        XCTAssertTrue(calls.first?.contains("Garden") == true)
        XCTAssertTrue(calls.first?.contains("Museum") == true)
        XCTAssertNil(digest.summary)
        XCTAssertEqual(failures, [.guardrail])
    }

    @MainActor
    func testDigestFallsBackWhileModelIsUnavailableAndRecoversWhenReady() async {
        let digest = FYIDigest()
        var request = FYIDigest.Request(highlights: FYIDigest.highlights([fyiRow("Garden")]),
                                        unavailability: .modelNotReady)
        var failures: [OnDeviceMessageSummarizer.Failure] = []
        await digest.refresh(request, using: { _, _ in
            XCTFail("The unavailable model should not be called")
            return "Unexpected"
        }, onFallback: { failures.append($0) })
        XCTAssertNil(digest.summary)
        XCTAssertEqual(failures, [.modelNotReady])
        request.unavailability = nil
        await digest.refresh(request, using: { _, _ in "Garden reopened." })
        XCTAssertEqual(digest.summary, "Garden reopened.")
    }

    @MainActor
    func testDigestSummarizesAllPartsOnContextOverflowAndThenCombines() async {
        let digest = FYIDigest()
        var garden = fyiRow("Garden")
        garden.bodyText = "Path reopened today. The gate closes at dusk."
        let request = FYIDigest.Request(highlights: FYIDigest.highlights([garden, fyiRow("Museum")]))
        let fullGardenText = "Garden\n" + (garden.bodyText ?? "")
        var sourceParts: [String] = []
        var combinations = 0
        var failures: [OnDeviceMessageSummarizer.Failure] = []
        await digest.refresh(request, using: { prompt, _ in
            if prompt.hasPrefix("Earlier highlights:") {
                combinations += 1
                return "Garden reopened. Museum extended hours."
            }
            if prompt.contains(fullGardenText) {
                throw OnDeviceMessageSummarizer.Failure.contextTooLong
            }
            sourceParts.append(prompt.components(separatedBy: ":\n")[1])
            return "Partial"
        }, onFallback: { failures.append($0) })
        XCTAssertEqual(sourceParts.count, 3)
        XCTAssertEqual(sourceParts.dropLast().joined(), fullGardenText)
        XCTAssertEqual(sourceParts.last, "Museum")
        XCTAssertEqual(combinations, 2)
        XCTAssertEqual(digest.summary, "Garden reopened. Museum extended hours.")
        XCTAssertTrue(failures.isEmpty)
    }

    @MainActor
    func testDigestKeepsFinishedSummaryDuringReplacementAndIgnoresSupersededResult() async {
        let digest = FYIDigest()
        let garden = FYIDigest.Request(highlights: FYIDigest.highlights([fyiRow("Garden")]))
        let museum = FYIDigest.Request(highlights: FYIDigest.highlights([fyiRow("Museum")]))
        let library = FYIDigest.Request(highlights: FYIDigest.highlights([fyiRow("Library")]))
        await digest.refresh(garden, using: { _, _ in
            XCTAssertNil(digest.summary)
            return "Garden reopened."
        })
        await digest.refresh(museum, using: { _, _ in
            XCTAssertEqual(digest.summary, "Garden reopened.")
            await digest.refresh(library, using: { _, _ in
                XCTAssertEqual(digest.summary, "Garden reopened.")
                return "Library extended hours."
            })
            return "Museum closed."
        })
        XCTAssertEqual(digest.summary, "Library extended hours.")
        await digest.refresh(library, using: { _, _ in
            XCTFail("The finished digest should be reused")
            return "Unexpected"
        })
    }

    @MainActor
    func testDigestCancellationLeavesFinishedSummaryAndPermitsReplacement() async {
        let digest = FYIDigest()
        let garden = FYIDigest.Request(highlights: FYIDigest.highlights([fyiRow("Garden")]))
        let museum = FYIDigest.Request(highlights: FYIDigest.highlights([fyiRow("Museum")]))
        await digest.refresh(garden, using: { _, _ in "Garden reopened." })
        let cancelled = Task {
            await digest.refresh(museum, using: { _, _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return "Discarded"
            }, onFallback: { _ in XCTFail("Cancellation is not a fallback") })
        }
        await cancelled.value
        XCTAssertEqual(digest.summary, "Garden reopened.")
        await digest.refresh(museum, using: { _, _ in "Museum closed." })
        XCTAssertEqual(digest.summary, "Museum closed.")
    }

    @MainActor
    func testDigestRecordsOnlySafeFailureCodeAndLimitsSummaryToFourLines() async {
        let digest = FYIDigest()
        let journal = NativeClientDiagnosticJournal(fileURL: nil)
        let request = FYIDigest.Request(highlights: FYIDigest.highlights([fyiRow("Garden")]))
        await digest.refresh(request, using: { _, _ in "   " }, onFallback: { failure in
            journal.record(area: .conversation, phase: .projectionRefresh,
                           transition: .failed, causeCode: failure.rawValue)
        })
        XCTAssertEqual(journal.events.map(\.causeCode), ["model_empty_output"])
        XCTAssertNil(digest.summary)
        await digest.refresh(request, using: { _, _ in "One\nTwo\nThree\nFour\nFive" })
        XCTAssertEqual(digest.summary, "One\nTwo\nThree\nFour")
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
    func testDigestKeepsOtherHighlightsWhenOneMessageIsRefused() async {
        let digest = FYIDigest()
        let request = FYIDigest.Request(highlights: FYIDigest.highlights([fyiRow("Garden"), fyiRow("Museum")]))
        var failures: [OnDeviceMessageSummarizer.Failure] = []
        await digest.refresh(request, using: { text, _ in
            if text.contains("Garden") { throw OnDeviceMessageSummarizer.Failure.unsupportedLanguage }
            return "Museum open late."
        }, onFallback: { failures.append($0) })
        XCTAssertEqual(digest.summary, "Museum open late.")
        XCTAssertEqual(failures, [.unsupportedLanguage])
    }

    @MainActor
    func testUnrelatedChangesDoNotRegenerateDigest() async {
        let digest = FYIDigest()
        let first = fyiRow("Garden")
        var second = fyiRow("Museum")
        await digest.refresh(.init(highlights: FYIDigest.highlights([first, second])),
                             using: { _, _ in "Summary" })
        second.requestRevision += 1
        second.hasDeliveryWarning = true
        await digest.refresh(.init(highlights: FYIDigest.highlights([second, first])),
                             using: { _, _ in XCTFail("The selected text and priority order are unchanged"); return "" })
        XCTAssertEqual(digest.summary, "Summary")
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
    func testProgressWithSeparateSeenOffersAnActionAndTrustsTheServerFlag() throws {
        func row(percent: Int?, seen: Bool, terminal: String = "") throws -> InboxRequestRow {
            let store = try NativeAppLaunch.makeFYITestStore(includeProgress: true,
                progressPercent: percent, progressSeen: seen, progressTerminal: terminal)
            return try XCTUnwrap(store.inboxRows.first { $0.key.messageID == ExactText("progress-fyi") })
        }
        for percent in [nil, 0, 40, 100] {
            let unseen = try row(percent: percent, seen: false)
            XCTAssertTrue(unseen.isUnseenProgress)
            XCTAssertEqual(unseen.progressSeenAction, percent == 100 ? .answer : .seenFlag)
            let seen = try row(percent: percent, seen: true)
            XCTAssertFalse(seen.isUnseenProgress)
            XCTAssertNil(seen.progressSeenAction)
        }
        let answered = try row(percent: 100, seen: false,
            terminal: #"{"state":"answered","at_ms":1700000003000,"answer":{"kind":"seen"}}"#)
        XCTAssertFalse(answered.isUnseenProgress)
        XCTAssertNil(answered.progressSeenAction)
        let closed = try row(percent: 100, seen: false,
            terminal: #"{"state":"expired","at_ms":1700000003000}"#)
        XCTAssertFalse(closed.isUnseenProgress)
        XCTAssertNil(closed.progressSeenAction)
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
    func testProgressOpenStaysUnseenAndExplicitSeenQueuesAcknowledgement() throws {
        for percent in [nil, 0, 40, 100] {
            let store = try NativeAppLaunch.makeFYITestStore(includeProgress: true, progressPercent: percent)
            let row = try XCTUnwrap(store.inboxRows.first { $0.isProgress })
            store.navigateMessage(from: nil, to: row.key)
            try store.refreshFromDurableStore()
            let opened = try XCTUnwrap(store.inboxRow(for: row.key))
            XCTAssertTrue(opened.isUnseenProgress)
            XCTAssertEqual(opened.progressTab, .inbox)
            XCTAssertNotNil(opened.progressSeenAction)
            XCTAssertFalse(opened.isSeenPending)
            let afterOpen = try store.fyiTestSnapshot()
            XCTAssertTrue(afterOpen.pendingMessageOpens.isEmpty)
            XCTAssertTrue(afterOpen.intents.isEmpty)

            XCTAssertTrue(store.markProgressSeen(row.key, requestRevision: row.requestRevision))
            let snapshot = try store.fyiTestSnapshot()
            if percent == 100 {
                let answer = try XCTUnwrap(snapshot.intents.values.first)
                XCTAssertEqual(answer.typedInputs, [.compatibilityValue(action: ExactText("seen"))])
                XCTAssertTrue(snapshot.pendingMessageOpens.isEmpty)
                let pending = try XCTUnwrap(store.inboxRow(for: row.key))
                XCTAssertEqual(pending.informationalSeenStatus, .pending)
                XCTAssertNil(pending.progressSeenAction)
                XCTAssertFalse(store.markProgressSeen(row.key, requestRevision: row.requestRevision))
                XCTAssertTrue(store.retrySeen(row.key, requestRevision: row.requestRevision))
                XCTAssertEqual(try store.fyiTestSnapshot().intents.values.map(\.operationID), [answer.operationID])
            } else {
                XCTAssertTrue(snapshot.intents.isEmpty)
                XCTAssertEqual(snapshot.pendingMessageOpens.map(\.requestKey), [row.key])
            }
        }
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
        let start = DispatchTime.now().uptimeNanoseconds
        try model.apply(batch, cursor: UInt64(itemCount + openCount))
        try repo.restoreCachedServerState(ServerModelV2Projection.cachedState(model.snapshot, identity: identity),
                                          context: context)
        try store.refreshFromDurableStore()
        let liveRows = store.inboxRows
        XCTAssertTrue(liveRows.filter(\.isActiveFYI).isEmpty)
        XCTAssertTrue(FYIDigest.highlights(liveRows).isEmpty)
        let oldBadgeCount = liveRows.filter { !$0.isProgress && !$0.belongsToReplied && !$0.isRetracted }.count
        let badgeCount = InboxBadge.count(requests: liveRows, samples: SampleLibrary(), showsLocalExamples: false)
        XCTAssertGreaterThan(oldBadgeCount, 0)
        XCTAssertEqual(badgeCount, 0)
        let projected = DispatchTime.now().uptimeNanoseconds

        for serverItems in [nil, store.presentation.inboxViewListItems] {
            let replied = InboxNormalListProjection.entries(rows: liveRows.map(InboxItem.request),
                serverItems: serverItems, in: .replied, search: "")
            XCTAssertGreaterThan(replied.count, 500)
            let search = InboxNormalListProjection.entries(rows: liveRows.map(InboxItem.request),
                serverItems: serverItems, in: .replied, search: "Bulletin 501")
            XCTAssertEqual(search.count, 1, "A legacy FYI stays searchable in Replied.")
        }
        let searched = DispatchTime.now().uptimeNanoseconds
        let relaunched = try LivePresentationStore(store: repo, context: context)
        XCTAssertTrue(relaunched.inboxRows.filter(\.isActiveFYI).isEmpty)
        print("FYI 840-item fixture: apply 135 changes and project \(Double(projected - start) / 1_000_000) ms, "
            + "four Replied/search projections \(Double(searched - projected) / 1_000_000) ms")
    }

    @MainActor
    func testEndedUnansweredProgressIsReachableInReplied() throws {
        let store = try NativeAppLaunch.makeFYITestStore(includeProgress: true, progressPercent: 40,
            progressTerminal: #"{"state":"expired","at_ms":1700000003000}"#)
        let items = store.inboxRows.map(InboxItem.request)
        let progress = try XCTUnwrap(store.inboxRows.first { $0.isProgress })
        XCTAssertTrue(ProgressInboxProjection.rows(items, search: "Progress with a Seen response").isEmpty)
        XCTAssertEqual(ProgressInboxProjection.rows(items, search: "Progress with a Seen response",
                                                    in: .replied).map(\.key), [progress.key])
        for list in [nil, store.presentation.inboxViewListItems] {
            for tab in [InboxWorkspaceTab.inbox, .replied] {
                XCTAssertTrue(InboxNormalListProjection.entries(rows: items, serverItems: list,
                    in: tab, search: "Progress with a Seen response").isEmpty)
            }
        }
        XCTAssertFalse(store.inboxRows.contains { $0.isProgress && $0.isActiveFYI })
        XCTAssertFalse(FYIDigest.highlights(store.inboxRows).contains { $0.key.messageID == ExactText("progress-fyi") })
        store.navigateMessage(from: nil, to: progress.key)
        XCTAssertTrue(try store.fyiTestSnapshot().pendingMessageOpens.isEmpty)
    }

    @MainActor
    func testSettledPlainFYIsJoinRepliedWithoutBadgeAttention() throws {
        let store = try NativeAppLaunch.makeFYITestStore(gardenSeen: true, museumSeen: true)
        XCTAssertEqual(store.inboxRows.count, 2)
        XCTAssertTrue(store.inboxRows.allSatisfy { $0.isRepliedFYI && $0.belongsToReplied })
        XCTAssertEqual(InboxBadge.count(requests: store.inboxRows, samples: SampleLibrary(),
                                       showsLocalExamples: false), 0)
    }

    @MainActor
    func testFYIPlacementUsesAuthoritativeSeenAndKeepsOrdinaryAnswersUngrouped() {
        var opened = fyiRow("Opened")
        opened.serverSeen = true
        opened.seenHasEnded = true
        var answeredOtherwise = opened
        answeredOtherwise.fyiAnsweredOtherwise = true
        answeredOtherwise.informationalSeenStatus = .resolvedWithoutSeen
        answeredOtherwise.hasUserAction = true
        var pending = fyiRow("Waiting")
        pending.informationalSeenStatus = .pending
        var confirmed = fyiRow("Confirmed")
        confirmed.declaredMessageType = nil
        confirmed.serverSeen = false
        confirmed.informationalSeenStatus = .confirmed

        XCTAssertTrue(opened.isRepliedFYI)
        XCTAssertTrue(confirmed.isRepliedFYI)
        XCTAssertFalse(answeredOtherwise.isRepliedFYI)
        XCTAssertTrue(answeredOtherwise.belongsToReplied)
        var seenAction = opened
        seenAction.seenHasEnded = false
        seenAction.informationalSeenStatus = .available
        XCTAssertFalse(seenAction.isRepliedFYI)
        XCTAssertTrue(seenAction.isActiveFYI)
        XCTAssertTrue(pending.isActiveFYI)
        XCTAssertFalse(pending.isRepliedFYI)
        XCTAssertFalse(pending.belongsToReplied)
        opened.seenHasEnded = false
        opened.serverSeen = false
        XCTAssertTrue(opened.isActiveFYI)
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
    func testSeenFYISearchStaysOnRepliedWithFreeOrder() {
        var row = fyiRow("Stored Seen bulletin")
        row.informationalSeenStatus = .confirmed
        let items = [InboxItem.request(row)]
        let references = [InboxViewListItem(kind: .message, key: row.key,
            freeSection: InboxFreeSection(state: .history, group: .common))]
        XCTAssertTrue(InboxNormalListProjection.entries(rows: items, serverItems: references,
            freeOrderVersion: 1, in: .inbox, search: "Stored Seen").isEmpty)
        XCTAssertEqual(InboxNormalListProjection.entries(rows: items, serverItems: references,
            freeOrderVersion: 1, in: .replied, search: "Stored Seen").count, 1)
    }

    @MainActor
    func testLargeSeenFYIGroupRemainsSearchableAndDoesNotCountAsUnseen() {
        var seen = (0..<900).map { index in
            var row = fyiRow("Seen bulletin \(index)")
            row.informationalSeenStatus = .confirmed
            row.serverSeen = false
            return row
        }
        let inbox = (0..<100).map { fyiRow("New bulletin \($0)") }
        let start = DispatchTime.now().uptimeNanoseconds
        let rows = seen + inbox
        XCTAssertEqual(InboxOrder.priority.sortedFYIs(rows.filter(\.isRepliedFYI)).count, 900)
        XCTAssertEqual(rows.filter(\.isActiveFYI).count, 100)
        XCTAssertEqual(FYIDigest.highlights(rows).count, 4)
        XCTAssertEqual(InboxBadge.count(requests: rows, samples: SampleLibrary(), showsLocalExamples: false), 100)
        XCTAssertEqual(InboxListProjection.filteredRows(rows.map(InboxItem.request),
            in: .replied, search: "Seen bulletin 899").count, 1)
        let destination = InboxNotificationDestination(route: NativeInboxNavigation(serial: 1, request: seen[0].key),
            rows: rows.map(InboxItem.request), usesFreeOrder: true)
        XCTAssertEqual(destination.workspaceTab, .replied)
        seen[0].informationalSeenStatus = .available
        XCTAssertTrue(seen[0].isActiveFYI)
        XCTAssertFalse(seen[0].isRepliedFYI)
        print("FYI 900 Seen + 100 Inbox: sort, search, digest, badge and move \(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000) ms")
    }

    @MainActor
    func testConfirmedProgressRemainsReachableFromReplied() throws {
        let store = try NativeAppLaunch.makeFYITestStore(includeProgress: true, progressPercent: 100,
            progressTerminal: #"{"state":"answered","at_ms":1700000003000,"answer":{"kind":"seen"}}"#)
        let rows = store.inboxRows
        let progress = try XCTUnwrap(rows.first { $0.isProgress })
        XCTAssertFalse(progress.isActiveFYI)
        XCTAssertTrue(FYIDigest.rows(rows, in: .replied, activeFYIsOnly: true).isEmpty)
        XCTAssertEqual(ProgressInboxProjection.rows(rows.map(InboxItem.request), search: "Progress",
                                                    in: .replied).map(\.key), [progress.key])
        let notification = InboxNotificationDestination(route: NativeInboxNavigation(serial: 1,
            request: progress.key), rows: rows.map(InboxItem.request), usesFreeOrder: true)
        XCTAssertEqual(notification.workspaceTab, .replied)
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

    @MainActor
    func testDigestStopsShowingSummaryAsSoonAsAHighlightLeaves() async {
        let garden = fyiRow("Garden")
        let museum = fyiRow("Museum")
        let digest = FYIDigest()
        let scope = FYIDigest.Scope.inbox(nil)
        await digest.refresh(.init(highlights: FYIDigest.highlights([garden, museum])),
                             using: { _, _ in "Garden and museum highlights." })
        XCTAssertNotNil(digest.summary(for: scope, visibleKeys: [garden.key, museum.key]))
        XCTAssertNil(digest.summary(for: scope, visibleKeys: [museum.key]))
    }

    func testEqualFYIPriorityUsesPostedOrder() {
        var earlier = fyiRow("Earlier")
        var later = fyiRow("Later")
        earlier.serverPostedAt = Date(timeIntervalSince1970: 1)
        later.serverPostedAt = Date(timeIntervalSince1970: 2)
        let rows = [earlier, later]
        XCTAssertEqual(InboxOrder.priority.sortedFYIs(rows).map(\.key), InboxOrder.posted.sortedFYIs(rows).map(\.key))
    }

    func testFYIDigestShowsTheStrongestBlockerAndPriorityAmongItsFYIs() {
        let plain = fyiRow("plain")
        var blocker = fyiRow("blocker")
        blocker.declaredMessageKind = .blocker
        var high = fyiRow("high")
        high.inboxScore = 0.8
        var urgent = fyiRow("urgent")
        urgent.inboxScore = 0.95
        var low = fyiRow("low")
        low.inboxScore = 0.1

        XCTAssertTrue(FYIDigestImportance(items: [plain, low]).isEmpty)
        XCTAssertEqual(FYIDigestImportance(items: [plain, blocker]),
                       FYIDigestImportance(hasBlocker: true, priority: nil))
        XCTAssertEqual(FYIDigestImportance(items: [plain, high]).priority, .high)
        XCTAssertEqual(FYIDigestImportance(items: [high, urgent, low]).priority, .urgent)
        XCTAssertEqual(FYIDigestImportance(items: [blocker, high]),
                       FYIDigestImportance(hasBlocker: true, priority: .high))

        // An answered or confirmed FYI keeps its FYI priority after the
        // general Inbox fields are cleared.
        var seenUrgent = fyiRow("seen-urgent")
        seenUrgent.fyiPriorityScore = 0.95
        XCTAssertNil(seenUrgent.inboxScore)
        XCTAssertEqual(FYIDigestImportance(items: [plain, seenUrgent]).priority, .urgent)
        var seenHigh = fyiRow("seen-high")
        seenHigh.fyiPriority = .high
        XCTAssertEqual(FYIDigestImportance(items: [seenHigh]).priority, .high)
    }

    func testFYIDigestDropsAModelAddedLabelButKeepsRealHighlights() {
        XCTAssertEqual(FYIDigest.withoutDigestLabel("FYI Digest:\n1. **Usage limit hit** on the account"),
                       "1. **Usage limit hit** on the account")
        XCTAssertEqual(FYIDigest.withoutDigestLabel("**FYI Digest:** Usage limit hit"), "Usage limit hit")
        XCTAssertEqual(FYIDigest.withoutDigestLabel("## Highlights\n- Build shipped"), "- Build shipped")
        XCTAssertEqual(FYIDigest.withoutDigestLabel("Summary of the build passed"), "Summary of the build passed")
        XCTAssertEqual(FYIDigest.withoutDigestLabel("Digest fixes landed"), "Digest fixes landed")
        XCTAssertEqual(FYIDigest.withoutDigestLabel("Highlights:"), "Highlights:")
    }

    private func fyiRow(_ id: String) -> InboxRequestRow {
        var row = InboxRequestRow(
            key: RequestKey(accountScope: ExactText("person"), senderID: ExactText("sender"),
                            messageID: ExactText(id)),
            title: id, sender: "Sender", status: "")
        row.declaredMessageType = .fyi
        return row
    }

    func testAbsoluteScoreUsesExistingPlainLanguageLabelsAndOmitsNormal() {
        func renderedLabel(for score: Double?) -> String? {
            guard let display = InboxPriorityDisplay.forScore(score) else { return nil }
            return String(localized: display.title)
        }

        XCTAssertEqual(renderedLabel(for: 0.10), "Low priority")
        XCTAssertNil(renderedLabel(for: 0.50))
        XCTAssertEqual(renderedLabel(for: 0.75), "High priority")
        XCTAssertEqual(renderedLabel(for: 0.95), "Urgent")
    }

    func testAbsoluteScoreMappingUsesExactThresholdsAndRejectsUnusableValues() {
        XCTAssertEqual(InboxPriorityDisplay.forScore(0.0), .low)
        XCTAssertEqual(InboxPriorityDisplay.forScore(0.249_999), .low)
        XCTAssertNil(InboxPriorityDisplay.forScore(0.25))
        XCTAssertNil(InboxPriorityDisplay.forScore(0.699_999))
        XCTAssertEqual(InboxPriorityDisplay.forScore(0.70), .high)
        XCTAssertEqual(InboxPriorityDisplay.forScore(0.899_999), .high)
        XCTAssertEqual(InboxPriorityDisplay.forScore(0.90), .urgent)
        XCTAssertEqual(InboxPriorityDisplay.forScore(1.0), .urgent)

        XCTAssertNil(InboxPriorityDisplay.forScore(nil))
        XCTAssertNil(InboxPriorityDisplay.forScore(-0.001))
        XCTAssertNil(InboxPriorityDisplay.forScore(1.001))
        XCTAssertNil(InboxPriorityDisplay.forScore(.nan))
        XCTAssertNil(InboxPriorityDisplay.forScore(.infinity))
    }

    func testAlarmUsesExistingPriorityPresentationRegardlessOfScore() {
        for score in [nil, 0.10, 0.50, 0.95] {
            let alarm = InboxPriorityDisplay.forEntry(score: score, priority: .normal, isAlarm: true)
            XCTAssertEqual(alarm, .alarm)
        }
        XCTAssertEqual(String(localized: InboxPriorityDisplay.alarm.title), "Alarm")
        XCTAssertEqual(InboxPriorityDisplay.forEntry(score: 0.10, priority: .now), .low)
    }

    func testServerEntryPriorityFallsBackOnlyWhenScoreIsUnusable() {
        let priorities: [(InboxMessagePriority, InboxPriorityDisplay?)] = [
            (.low, .low), (.normal, nil), (.high, .high), (.now, .urgent)
        ]
        for (priority, expected) in priorities {
            XCTAssertEqual(InboxPriorityDisplay.forEntry(score: nil, priority: priority), expected)
            for score in [-0.001, 1.001, Double.nan, Double.infinity] {
                XCTAssertEqual(InboxPriorityDisplay.forEntry(score: score, priority: priority), expected)
            }
            // A usable Normal score omits the label even with an Urgent priority.
            XCTAssertNil(InboxPriorityDisplay.forEntry(score: 0.50, priority: priority))
            XCTAssertEqual(InboxPriorityDisplay.forEntry(score: 0.75, priority: priority), .high)
        }
        for (score, expected) in [(0.10, InboxPriorityDisplay.low), (0.75, .high), (0.95, .urgent)] {
            XCTAssertEqual(InboxPriorityDisplay.forEntry(score: score, priority: nil), expected)
        }
        XCTAssertNil(InboxPriorityDisplay.forEntry(score: 0.50, priority: nil))
        XCTAssertNil(InboxPriorityDisplay.forEntry(score: nil, priority: nil))
        XCTAssertNil(InboxPriorityDisplay.forEntry(
            score: nil, priority: InboxMessagePriority(rawValue: "unknown")))
    }

    func testServerTierSelectsItsMatchingInboxRowStyle() {
        XCTAssertEqual(AttentionTier.top.inboxRowStyleTier, .top)
        XCTAssertEqual(AttentionTier.middle.inboxRowStyleTier, .middle)
        XCTAssertEqual(AttentionTier.low.inboxRowStyleTier, .low)
    }

    func testUrgentAndHighRowsTakeTheirWashAndLeadingEdgeInEachAppearance() throws {
        let darkUrgent = try XCTUnwrap(InboxPriorityRowTreatment.forLevel(.urgent, colorScheme: .dark))
        XCTAssertEqual(darkUrgent, InboxPriorityRowTreatment(washHex: "#2F1F20", edgeHex: "#FF8A5C"))
        let darkHigh = try XCTUnwrap(InboxPriorityRowTreatment.forLevel(.high, colorScheme: .dark))
        XCTAssertEqual(darkHigh, InboxPriorityRowTreatment(washHex: "#25221C", edgeHex: "#FFC857"))
        let lightUrgent = try XCTUnwrap(InboxPriorityRowTreatment.forLevel(.urgent, colorScheme: .light))
        XCTAssertEqual(lightUrgent, InboxPriorityRowTreatment(washHex: "#EED5D0", edgeHex: "#A13811"))
        let lightHigh = try XCTUnwrap(InboxPriorityRowTreatment.forLevel(.high, colorScheme: .light))
        XCTAssertEqual(lightHigh, InboxPriorityRowTreatment(washHex: "#EFE3CC", edgeHex: "#7D5100"))
        XCTAssertNil(InboxPriorityRowTreatment.forLevel(nil, colorScheme: .light))
        XCTAssertNil(InboxPriorityRowTreatment.forLevel(.low, colorScheme: .dark))
        XCTAssertEqual(HarklightDesignSystem.shape(.priorityEdge), 2)
    }

    func testIPadOpenRowUsesAnEightPointBarAndSixteenPointIndent() {
        XCTAssertEqual(InboxRowSelectionDecoration.barWidth, 8)
        XCTAssertEqual(InboxRowSelectionDecoration.contentInset, 16)
        // The bar is the type color at 55 percent over the page background.
        let palette = HarklightDesignSystem.source.dark
        let expected = HarklightRGBA(token: "#9D8CFF").mixed(0.55, over: HarklightRGBA(token: "#070B14"))
        XCTAssertEqual(palette.typeColorToken(.request), "#9D8CFF")
        XCTAssertEqual(expected.red, 0.55 * 0x9D / 255 + 0.45 * 0x07 / 255, accuracy: 0.0001)
    }

    func testRowLabelsMeetContrastOnPageAndPriorityWashes() {
        for appearance in [HarklightDesignSystem.source.light, HarklightDesignSystem.source.dark] {
            let surfaces = [appearance.color.background, appearance.derived.urgentWash,
                            appearance.derived.highWash]
            for surface in surfaces {
                for text in [appearance.color.text, appearance.color.secondary, appearance.color.label] {
                    XCTAssertGreaterThanOrEqual(
                        HarklightRGBA.contrast(HarklightRGBA(token: text), HarklightRGBA(token: surface)), 4.5,
                        "\(text) on \(surface)")
                }
            }
        }
    }

    func testCachedRowDatesMatchOriginalAcrossLocalesCalendarsAndDayBoundaries() {
        for locale in [Locale(identifier: "en_US"), Locale(identifier: "en_GB"), Locale(identifier: "fr_FR")] {
            for zone in ["America/Los_Angeles", "Europe/London", "Asia/Tokyo"] {
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = TimeZone(identifier: zone)!
                let now = Date(timeIntervalSince1970: 1796230387)
                for offset in [-1, 0, 1, 2, 6, 7, 365] {
                    let date = calendar.date(byAdding: .day, value: -offset, to: now)!
                    let formatter = DateFormatter()
                    formatter.locale = locale
                    formatter.calendar = calendar
                    formatter.timeZone = calendar.timeZone
                    let expected: String
                    switch offset {
                    case 0: formatter.timeStyle = .short; expected = formatter.string(from: date)
                    case 1: expected = String(localized: "Yesterday")
                    case 2...6:
                        formatter.setLocalizedDateFormatFromTemplate("EEEE")
                        expected = formatter.string(from: date)
                    default: formatter.dateStyle = .short; expected = formatter.string(from: date)
                    }
                    XCTAssertEqual(InboxFriendlyDate.label(for: date, now: now, calendar: calendar, locale: locale), expected)
                }
            }
        }
    }

    func testOpenMessageDateReadsDayThenTime() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let locale = Locale(identifier: "en_US_POSIX")
        func date(_ day: Int, hour: Int = 9, minute: Int = 12) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 10, day: day,
                                               hour: hour, minute: minute))!
        }
        let now = date(19, hour: 14)
        func label(_ day: Int) -> String {
            InboxFriendlyDate.detailLabel(for: date(day), now: now, calendar: calendar, locale: locale)
                .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        }
        XCTAssertEqual(label(19), "Today, 9:12 AM")
        XCTAssertEqual(label(18), "Yesterday, 9:12 AM")
        XCTAssertEqual(label(15), "Thursday, 9:12 AM")
        XCTAssertEqual(label(13), "Tuesday, 9:12 AM")
        XCTAssertEqual(label(12), "Oct 12, 2026, 9:12 AM")
    }

    func testOpenMessageDateUsesLocalTimeAndChangesDayAtMidnight() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        let locale = Locale(identifier: "en_GB")
        func date(_ day: Int, hour: Int, minute: Int) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 10, day: day,
                                               hour: hour, minute: minute))!
        }
        let message = date(19, hour: 14, minute: 34)
        func label(at now: Date) -> String {
            InboxFriendlyDate.DetailFormatter(now: now, calendar: calendar, locale: locale)
                .label(for: message)
        }
        XCTAssertEqual(label(at: date(19, hour: 14, minute: 35)), "Today, 14:34")
        XCTAssertEqual(label(at: date(19, hour: 23, minute: 59)), "Today, 14:34")
        XCTAssertEqual(label(at: date(20, hour: 0, minute: 0)), "Yesterday, 14:34")
    }

    func testDuePhrasePresentationSplitsBetweenDayAndTimeButKeepsOneAccessiblePhrase() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let locale = Locale(identifier: "en_US_POSIX")
        let now = calendar.date(from: DateComponents(year: 2026, month: 10, day: 19,
                                                    hour: 14, minute: 0))!
        let tomorrow = calendar.date(from: DateComponents(year: 2026, month: 10, day: 20,
                                                         hour: 9, minute: 0))!

        let presentation = InboxDuePhrase.presentation(
            for: Int(tomorrow.timeIntervalSince1970 * 1_000),
            now: now, calendar: calendar, locale: locale)
        let normalizedTimeLine = presentation.timeLine
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        let normalizedAccessibilityLabel = presentation.accessibilityLabel
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")

        XCTAssertEqual(presentation.dayLine, "Due tomorrow")
        XCTAssertEqual(normalizedTimeLine, "at 9:00 AM")
        XCTAssertEqual(normalizedAccessibilityLabel, "Due tomorrow at 9:00 AM")
    }

    func testSenderLabelUsesLastKindAndAgentSegment() {
        XCTAssertEqual(InboxSenderDisplay.name(for: "fixture:Facilities"), "Facilities")
        XCTAssertEqual(InboxSenderDisplay.name(for: "app:tightbeam-harklight-0.1"), "tightbeam-harklight-0.1")
        XCTAssertEqual(InboxSenderDisplay.name(for: "app:tightbeam/harklight-pdo"), "harklight-pdo")
        XCTAssertEqual(InboxSenderDisplay.name(for: "app:"), "app:")
        XCTAssertEqual(InboxSenderDisplay.name(for: "Planning assistant"), "Planning assistant")
    }

    func testFriendlyDateUsesTimeYesterdayWeekdayAndShortDate() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let locale = Locale(identifier: "en_US_POSIX")
        func date(_ day: Int, hour: Int = 9, minute: Int = 41) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 10, day: day,
                                               hour: hour, minute: minute))!
        }
        let now = date(19, hour: 14)
        let todayLabel = InboxFriendlyDate.label(for: date(19), now: now,
                                                  calendar: calendar, locale: locale)
        let normalizedTodayLabel = todayLabel
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        XCTAssertEqual(normalizedTodayLabel, "9:41 AM")
        XCTAssertEqual(InboxFriendlyDate.label(for: date(18), now: now,
                                                calendar: calendar, locale: locale), "Yesterday")
        XCTAssertEqual(InboxFriendlyDate.label(for: date(15), now: now,
                                                calendar: calendar, locale: locale), "Thursday")
        XCTAssertEqual(InboxFriendlyDate.label(for: date(7), now: now,
                                                calendar: calendar, locale: locale), "10/7/26")
    }

    // MARK: Returning to the last viewed message

    private func restoreStep(hasLastViewed: Bool = true,
                             replyTargetRequested: Bool = false,
                             replyEntryListed: Bool = false,
                             otherReplyTargetPending: Bool = false,
                             inRows: Bool = true,
                             inProgress: Bool = false,
                             inTabRows: Bool = true,
                             searchIsEmpty: Bool = true,
                             answerInFlight: Bool = false,
                             waitedForAnswer: Bool = false) -> LastViewedRestorePlan.Step {
        LastViewedRestorePlan.next(hasLastViewed: hasLastViewed,
                                   replyTargetRequested: replyTargetRequested,
                                   replyEntryListed: replyEntryListed,
                                   otherReplyTargetPending: otherReplyTargetPending,
                                   inRows: inRows,
                                   inProgress: inProgress,
                                   inTabRows: inTabRows,
                                   searchIsEmpty: searchIsEmpty,
                                   answerInFlight: answerInFlight,
                                   waitedForAnswer: waitedForAnswer)
    }

    func testRestoreScrollsToAListedMessage() {
        XCTAssertEqual(restoreStep(), .scrollToRow(asReplyItem: false))
        XCTAssertEqual(restoreStep(replyTargetRequested: true, replyEntryListed: true),
                       .scrollToRow(asReplyItem: true))
        XCTAssertEqual(restoreStep(inProgress: true), .revealProgress)
        XCTAssertEqual(restoreStep(hasLastViewed: false), .finish)
    }

    func testRestoreWaitsForAReplyItemThatIsNotListedYet() {
        XCTAssertEqual(restoreStep(replyTargetRequested: true, replyEntryListed: false), .wait)
        XCTAssertEqual(restoreStep(otherReplyTargetPending: true, inRows: false), .wait)
        XCTAssertEqual(restoreStep(inRows: false), .finish)
    }

    func testRestoreClearsSearchOnceWhenSearchHidesTheMessage() {
        XCTAssertEqual(restoreStep(inTabRows: false, searchIsEmpty: false), .clearSearch)
        XCTAssertEqual(restoreStep(replyTargetRequested: true, replyEntryListed: true,
                                   inTabRows: false, searchIsEmpty: false), .scrollToReplyItem)
    }

    /// B5: the last viewed message left this tab (for example it was answered
    /// and moved to Replied). Restoring must stop once search is empty, or
    /// every later search keystroke clears the field again.
    func testRestoreStopsWhenTheMessageLeftTheTab() {
        var search = "inv"
        var restoring = true
        var clears = 0
        // The list re-runs the plan on every search change while restoring.
        for typed in ["", "i", "in", "inv"] {
            guard restoring else {
                search = typed
                continue
            }
            switch restoreStep(inTabRows: false, searchIsEmpty: search.isEmpty) {
            case .clearSearch:
                clears += 1
                search = ""
            case .finish:
                restoring = false
                search = typed
            default:
                XCTFail("unexpected step")
            }
        }
        XCTAssertEqual(clears, 1)
        XCTAssertFalse(restoring)
        XCTAssertEqual(search, "inv")
    }

    /// After #536 a message whose answer was still sending, and so had left
    /// the list, was never scrolled back into view when the send failed and
    /// the row returned. The restore now waits for the answer instead.
    func testPendingAnswerRestoreScrollsBackAfterFailedSend() {
        // The answer is sending and the row has left this tab.
        XCTAssertEqual(restoreStep(inTabRows: false, answerInFlight: true), .waitForAnswer)
        // The row has left all rows while sending.
        XCTAssertEqual(restoreStep(inRows: false, inTabRows: false, answerInFlight: true), .waitForAnswer)
        // The send failed: the row is back, so the list scrolls to it.
        XCTAssertEqual(restoreStep(inTabRows: true, answerInFlight: false, waitedForAnswer: true),
                       .scrollToRow(asReplyItem: false))
    }

    @MainActor
    func testFailedAnswerReturnsInsideAnExistingThread() {
        func row(_ id: String) -> InboxRequestRow {
            InboxRequestRow(key: RequestKey(accountScope: ExactText("account"),
                senderID: ExactText("sender"), messageID: ExactText(id)),
                title: "Message \(id)", sender: "Sender", status: "",
                thread: ExactText("thread"), hasInboxViewEntry: true)
        }
        let a = row("a"), b = row("b")
        var c = row("c")
        let target = InboxSelection.request(c.key)
        c.hasUserAction = true
        c.hidesDuringInboxSubmission = true
        let sending = InboxNormalListProjection.entries(
            rows: [.request(a), .request(b), .request(c)],
            serverItems: nil, in: .inbox, search: "")
        XCTAssertFalse(LastViewedRestorePlan.targetIsListed(target, in: sending))
        XCTAssertEqual(restoreStep(inTabRows: false, answerInFlight: true), .waitForAnswer)

        c.hidesDuringInboxSubmission = false
        c.hasFailedResponse = true
        let failed = InboxNormalListProjection.entries(
            rows: [.request(a), .request(b), .request(c)],
            serverItems: nil, in: .inbox, search: "")
        XCTAssertEqual(sending.map(\.id), failed.map(\.id),
                       "Returning C does not change the A,B thread's outer ID.")
        let returned = LastViewedRestorePlan.targetIsListed(target, in: failed)
        XCTAssertTrue(returned)
        XCTAssertEqual(restoreStep(inTabRows: returned, waitedForAnswer: true),
                       .scrollToRow(asReplyItem: false))
    }

    @MainActor
    func testFailedRowRestoreWaitsForDisplayedInsertion() {
        let key = RequestKey(accountScope: ExactText("account"), senderID: ExactText("sender"),
                             messageID: ExactText("returned"))
        let row = InboxItem.request(InboxRequestRow(key: key, title: "Returned", sender: "Sender", status: ""))
        let desired: [InboxNormalListDisplayEntry] = [.message(.row(row))]
        XCTAssertTrue(LastViewedRestorePlan.targetIsListed(.request(key), in: desired))
        // The data has returned, but the outgoing animation still owns the list.
        XCTAssertNil(LastViewedRestorePlan.renderedScrollTarget(.request(key), in: .inbox,
            entries: [], threadMembers: [:], expandedGroups: []))
        // Only staged insertion supplies a scroll opportunity.
        XCTAssertEqual(LastViewedRestorePlan.renderedScrollTarget(.request(key), in: .inbox,
            entries: desired, threadMembers: [:], expandedGroups: []),
            .row(.init(tab: .inbox, selection: .request(key))))
    }

    @MainActor
    func testFailedThreadMemberRestoreWaitsForDisplayedMemberAndExpansion() {
        func item(_ id: String) -> InboxItem {
            .request(InboxRequestRow(key: RequestKey(accountScope: ExactText("account"),
                senderID: ExactText("sender"), messageID: ExactText(id)), title: id, sender: "Sender", status: ""))
        }
        let a = item("a"), b = item("b"), c = item("c")
        let group = InboxListEntry.thread(thread: ExactText("thread"), members: [a, b, c])
        let headers: [InboxNormalListDisplayEntry] = [.message(group)]
        XCTAssertTrue(LastViewedRestorePlan.targetIsListed(c.id, in: headers))
        // currentRows can replace the header before animated child membership changes.
        XCTAssertNil(LastViewedRestorePlan.renderedScrollTarget(c.id, in: .inbox,
            entries: headers, threadMembers: [group.id: [a, b]], expandedGroups: [group.id]))
        // A freshly expanded group has no staged children yet.
        XCTAssertNil(LastViewedRestorePlan.renderedScrollTarget(c.id, in: .inbox,
            entries: headers, threadMembers: [:], expandedGroups: [group.id]))
        XCTAssertNil(LastViewedRestorePlan.renderedScrollTarget(c.id, in: .inbox,
            entries: headers, threadMembers: [group.id: [a, b, c]], expandedGroups: []))
        XCTAssertEqual(LastViewedRestorePlan.renderedScrollTarget(c.id, in: .inbox,
            entries: headers, threadMembers: [group.id: [a, b, c]], expandedGroups: [group.id]),
            .thread(group: .init(tab: .inbox, selection: a.id, placement: .threadGroup),
                    member: .init(tab: .inbox, selection: c.id)))
    }

    func testPendingRestoreCannotFollowATabSwitchOrReviveOnReturn() {
        var restore = LastViewedRestoreSession()
        restore.begin(in: .inbox)
        XCTAssertTrue(restore.isActive(in: .inbox))
        XCTAssertFalse(restore.isActive(in: .replied))
        restore.changeTab(to: .inbox)
        XCTAssertTrue(restore.isActive(in: .inbox))
        restore.changeTab(to: .replied)
        XCTAssertFalse(restore.isActive(in: .replied))
        restore.changeTab(to: .inbox)
        XCTAssertFalse(restore.isActive(in: .inbox))
    }

    func testNotificationReplacementCancelsRestoreEvenInTheSameTab() {
        var restore = LastViewedRestoreSession()
        restore.begin(in: .inbox)
        restore.cancel() // The applied-notification path cancels before changing selection.
        XCTAssertFalse(restore.isActive(in: .inbox))
        restore.changeTab(to: .inbox)
        XCTAssertFalse(restore.isActive(in: .inbox))
        restore.begin(in: .replied) // A later ordinary return starts independently.
        XCTAssertTrue(restore.isActive(in: .replied))
    }

    func testRestoreEndsWhenThePendingAnswerIsAccepted() {
        XCTAssertEqual(restoreStep(inTabRows: false, answerInFlight: false, waitedForAnswer: true), .finish)
        XCTAssertEqual(restoreStep(inRows: false, inTabRows: false, answerInFlight: false,
                                   waitedForAnswer: true), .finish)
    }

    /// B5 must stay fixed while the restore waits for an answer: typing ends
    /// the restore and never clears what was typed.
    func testRestoreWaitingForAnswerNeverClearsTypedSearch() {
        var search = ""
        var restoring = true
        var waited = false
        var clears = 0
        for typed in ["", "i", "in", "inv"] {
            search = typed
            guard restoring else { continue }
            switch restoreStep(inTabRows: false, searchIsEmpty: search.isEmpty,
                               answerInFlight: true, waitedForAnswer: waited) {
            case .waitForAnswer:
                waited = true
            case .clearSearch:
                clears += 1
                search = ""
            case .finish:
                restoring = false
            default:
                XCTFail("unexpected step")
            }
        }
        XCTAssertEqual(clears, 0)
        XCTAssertFalse(restoring)
        XCTAssertEqual(search, "inv")
    }

    func testSearchStillClearsOnceWhenNotWaitingForAnAnswer() {
        XCTAssertEqual(restoreStep(inTabRows: false, searchIsEmpty: false, answerInFlight: true), .clearSearch)
        XCTAssertEqual(restoreStep(inRows: false, inTabRows: false, searchIsEmpty: false,
                                   answerInFlight: true), .finish)
    }
}

extension InboxVisualRulesTests {
    @MainActor
    private final class NavigationEffects {
        var events: [String] = []
        var passive = false
        var route: NativeInboxNavigation?
        var selectedSample: String? = "old-sample"
        var selectionAtRemember: InboxSelection?
        var selectionAtNavigate: InboxSelection?
        var lastViewedAtSelect: InboxSelection?

        func context(for model: InboxNavigationModel) -> InboxNavigationContext {
            InboxNavigationContext(
                clearPassiveContent: { _ in self.events.append("clear-passive") },
                isPassive: { _ in self.events.append("is-passive"); return self.passive },
                contentWasTouched: { _ in self.events.append("touch") },
                recordOwnOpen: { self.events.append("own-open") },
                cancelPendingNotification: { self.events.append("cancel-pending") },
                userOpenedMessage: { self.events.append("user-open") },
                visibleNotificationNavigation: { self.events.append("read-route"); return self.route },
                recordDiagnostic: { _ in self.events.append("diagnostic") },
                flushPendingDraft: { _ in self.events.append("flush-draft") },
                rememberFYIRestoration: { _ in
                    self.events.append("remember-fyi")
                    self.selectionAtRemember = model.selection
                    self.selectedSample = "sample-after-selection"
                },
                navigateMessage: { _, _ in
                    self.events.append("navigate-message")
                    self.selectionAtNavigate = model.selection
                },
                selectedSampleID: { self.events.append("read-sample"); return self.selectedSample },
                selectRequest: { _ in
                    self.events.append("select-request")
                    self.lastViewedAtSelect = model.lastViewedSelection
                },
                selectSample: { next, old in
                    self.events.append("select-sample:\(next ?? "nil"):\(old ?? "nil")")
                },
                currentItem: { selection in
                    self.events.append("read-item")
                    guard case let .request(key) = selection else { return nil }
                    return .request(InboxRequestRow(key: key, title: "Message", sender: "Sender", status: ""))
                })
        }
    }

    private func navigationKey(_ id: String) -> RequestKey {
        RequestKey(accountScope: ExactText("account"), senderID: ExactText("sender"),
                   messageID: ExactText(id))
    }

    @MainActor
    func testOpeningMessageRetainsSelectionAndSampleEffectOrder() {
        let model = InboxNavigationModel()
        let effects = NavigationEffects()
        let target = InboxSelection.request(navigationKey("a"))
        XCTAssertTrue(effects.events.isEmpty)
        model.navigate(from: nil, to: target, context: effects.context(for: model))
        XCTAssertEqual(effects.events, ["is-passive", "touch", "own-open", "user-open", "read-route",
            "diagnostic", "remember-fyi", "navigate-message", "read-sample", "select-request",
            "select-sample:nil:sample-after-selection"])
        XCTAssertEqual(effects.selectionAtRemember, target)
        XCTAssertEqual(effects.selectionAtNavigate, target)
        XCTAssertEqual(effects.lastViewedAtSelect, target)
        XCTAssertEqual(model.listTabOnMessageEntry, .inbox)
        XCTAssertFalse(model.navigatedBetweenMessages)
    }

    @MainActor
    func testSelectingTheSameMessageStillTouchesItsPassiveContent() {
        let model = InboxNavigationModel()
        let effects = NavigationEffects()
        let target = InboxSelection.request(navigationKey("a"))
        model.selection = target
        model.retainedCardNavigationIDs = [target]
        model.navigate(from: target, to: target, context: effects.context(for: model))
        XCTAssertEqual(effects.events, ["is-passive", "touch", "own-open"])
        XCTAssertEqual(model.retainedCardNavigationIDs, [target])
    }

    @MainActor
    func testLeavingPendingNotificationCancelsItBeforeOpeningPassiveMessage() {
        let model = InboxNavigationModel()
        let effects = NavigationEffects()
        effects.passive = true
        let previous = InboxSelection.notificationPending(7)
        let target = InboxSelection.request(navigationKey("a"))
        model.selection = previous
        model.navigate(from: previous, to: target, context: effects.context(for: model))
        XCTAssertEqual(effects.events, ["is-passive", "touch", "own-open", "cancel-pending", "read-route",
            "diagnostic", "remember-fyi", "navigate-message", "select-request", "select-sample:nil:nil"])
        XCTAssertEqual(model.selection, target)
    }

    @MainActor
    func testMovingBetweenMessagesFlushesDepartureBeforeReturningToList() {
        let model = InboxNavigationModel()
        let effects = NavigationEffects()
        let first = InboxSelection.request(navigationKey("a"))
        let second = InboxSelection.request(navigationKey("b"))
        model.navigate(from: nil, to: first, context: effects.context(for: model))
        effects.events.removeAll()
        model.navigate(from: first, to: second, context: effects.context(for: model))
        XCTAssertEqual(effects.events, ["clear-passive", "is-passive", "touch", "own-open", "user-open",
            "read-route", "diagnostic", "flush-draft", "remember-fyi", "navigate-message",
            "select-request", "select-sample:nil:nil"])
        XCTAssertTrue(model.navigatedBetweenMessages)
        effects.events.removeAll()
        model.navigate(from: second, to: nil, context: effects.context(for: model))
        XCTAssertEqual(effects.events, ["clear-passive", "read-route", "diagnostic", "flush-draft",
            "remember-fyi", "navigate-message", "select-sample:nil:nil", "read-item", "diagnostic"])
        XCTAssertNil(model.selection)
        XCTAssertEqual(model.lastViewedSelection, second)
        XCTAssertTrue(model.lastViewedRestore.isActive(in: .inbox))
        XCTAssertFalse(model.lastViewedRestore.isActive(in: .replied))
    }
}

extension InboxVisualRulesTests {
    @MainActor
    func testNotificationAppliesPresentationBeforeConsumptionWithoutOrdinaryNavigation() {
        let model = InboxNavigationModel()
        let effects = NavigationEffects()
        let old = InboxSelection.request(navigationKey("old"))
        let key = navigationKey("notification")
        let route = NativeInboxNavigation(serial: 9, request: key, opensChat: true,
                                          chatEntryID: ExactText("chat-entry"))
        model.workspaceTab = .replied
        model.selection = old
        model.search = "previous filter"
        model.searchPresented = true
        model.lastViewedRestore.begin(in: .replied)
        model.retainedCardNavigationIDs = [old]
        let context = InboxNotificationNavigationContext(navigation: effects.context(for: model),
            dismissSettings: {
                effects.events.append("dismiss-settings")
                XCTAssertFalse(model.lastViewedRestore.isActive(in: .replied))
                XCTAssertEqual(model.appliedNotificationNavigation, route)
                XCTAssertEqual(model.selection, old)
            }, destination: { route in
                effects.events.append("destination")
                XCTAssertNil(model.retainedCardNavigationIDs)
                return InboxNotificationDestination(route: route, rows: [])
            }, routeDidApply: { serial in
                effects.events.append("consume:\(serial)")
                XCTAssertEqual(model.selection, .request(key))
                XCTAssertEqual(model.appliedNotificationNavigation?.chatEntryID, ExactText("chat-entry"))
            })
        model.applyNotification(route, context: context)
        XCTAssertEqual(effects.events, ["dismiss-settings", "destination", "remember-fyi",
                                       "select-request", "consume:9"])
        XCTAssertEqual(model.workspaceTab, .inbox)
        XCTAssertEqual(model.rememberedTabDetails[.replied]?.selection, old)
        XCTAssertEqual(model.search, "")
        XCTAssertFalse(model.searchPresented)
        XCTAssertEqual(model.lastViewedSelection, .request(key))
        model.dismissedNotificationSerial = route.serial
        effects.events.removeAll()
        model.applyNotification(route, context: context)
        XCTAssertTrue(effects.events.isEmpty, "A dismissed notification must not reopen or be consumed again.")
    }

    @MainActor
    func testTypingCancelsOnlyTheMatchingPendingNotificationAndKeepsSearch() {
        let model = InboxNavigationModel()
        let effects = NavigationEffects()
        let pending = NativeInboxNavigation(serial: 17, request: nil)
        effects.route = pending
        model.selection = .notificationPending(17)
        model.search = "typed words"
        model.searchDidChange(model.search, activeRoute: {
            NativeInboxNavigation(serial: 18, request: nil)
        }, context: effects.context(for: model))
        XCTAssertEqual(model.selection, .notificationPending(17))
        XCTAssertTrue(effects.events.isEmpty)
        model.searchDidChange(model.search, activeRoute: { pending }, context: effects.context(for: model))
        XCTAssertEqual(effects.events.first, "cancel-pending")
        XCTAssertNil(model.selection)
        XCTAssertEqual(model.search, "typed words")
        XCTAssertEqual(model.dismissedNotificationSerial, 17)
    }

    @MainActor
    func testSwitchingTabsRestoresItsDetailAndCancelsThePreviousListReturn() {
        let model = InboxNavigationModel()
        let effects = NavigationEffects()
        let oldKey = navigationKey("inbox")
        let nextKey = navigationKey("replied-detail")
        model.selection = .request(oldKey)
        model.lastViewedRestore.begin(in: .inbox)
        model.rememberedTabDetails[.replied] = .init(selection: .fyis, path: [.fyi(nextKey)])
        let context = InboxTabNavigationContext(navigation: effects.context(for: model),
            isCompact: { true }, activeFYIsOnly: { true },
            isSelectionAvailable: { item, tab in item == .fyis && tab == .replied },
            containsFYI: { key, tab in key == nextKey && tab == .replied },
            detailRequest: { selection, path in
                if case let .fyi(key)? = path.last { return key }
                if case let .request(key)? = selection { return key }
                return nil
            }, clearFYISeenError: {
                effects.events.append("clear-error")
                XCTAssertEqual(model.selection, .fyis)
                XCTAssertEqual(model.relatedMessageNavigationPath, [.fyi(nextKey)])
            }, reportVisibleDetailFocus: { effects.events.append("focus") })
        model.switchBrowsingTab(to: .replied, context: context)
        XCTAssertEqual(effects.events, ["flush-draft", "navigate-message", "select-request",
                                       "clear-error", "remember-fyi", "focus"])
        XCTAssertEqual(effects.selectionAtNavigate, .request(oldKey))
        XCTAssertEqual(effects.selectionAtRemember, .fyis)
        XCTAssertEqual(model.rememberedTabDetails[.inbox]?.selection, .request(oldKey))
        XCTAssertFalse(model.lastViewedRestore.isActive(in: .inbox))
        XCTAssertFalse(model.lastViewedRestore.isActive(in: .replied))
        XCTAssertEqual(model.preferredCompactColumn, .detail)
        effects.events.removeAll()
        model.relatedPathDidChange(from: [], to: [.fyi(nextKey)], context: effects.context(for: model),
                                   reportFocus: { effects.events.append("focus") })
        XCTAssertEqual(effects.events, ["focus"], "Restoring a remembered path must not open it a second time.")
        XCTAssertFalse(model.restoringTabPath)
    }

    @MainActor
    func testSwitchingTabsDropsAnUnavailableRememberedFYIMember() {
        let model = InboxNavigationModel()
        let effects = NavigationEffects()
        let unavailable = navigationKey("removed")
        model.rememberedTabDetails[.replied] = .init(selection: .fyis, path: [.fyi(unavailable)])
        model.switchBrowsingTab(to: .replied, context: InboxTabNavigationContext(
            navigation: effects.context(for: model), isCompact: { true }, activeFYIsOnly: { true },
            isSelectionAvailable: { _, _ in true }, containsFYI: { _, _ in false },
            detailRequest: { _, _ in nil }, clearFYISeenError: {}, reportVisibleDetailFocus: {}))
        XCTAssertEqual(model.selection, .fyis)
        XCTAssertTrue(model.relatedMessageNavigationPath.isEmpty)
        XCTAssertFalse(effects.events.contains("select-request"))
    }

    @MainActor
    func testNotificationChatConsumptionPreservesEntryAndNewerRoute() {
        let model = InboxNavigationModel()
        let key = navigationKey("chat")
        let route = NativeInboxNavigation(serial: 21, request: key, opensChat: true,
                                          chatEntryID: ExactText("entry"))
        let newer = NativeInboxNavigation(serial: 22, request: key, opensChat: true,
                                          chatEntryID: ExactText("newer-entry"))
        model.testNotificationNavigation = newer
        model.appliedNotificationNavigation = route
        model.dismissedInlineChatRequests.insert(key)
        let target = ConversationScrollTarget(serial: 21, request: key, turnID: ExactText("entry"),
                                              replySequence: nil)
        var consumed: UInt64?
        model.notificationChatDidOpen(route, key: key, target: target, inlineChat: true) { serial in
            consumed = serial
            XCTAssertFalse(model.appliedNotificationNavigation?.opensChat ?? true)
        }
        XCTAssertEqual(consumed, 21)
        XCTAssertEqual(model.inlineChatScrollTarget, target)
        XCTAssertFalse(model.dismissedInlineChatRequests.contains(key))
        XCTAssertEqual(model.appliedNotificationNavigation?.chatEntryID, ExactText("entry"))
        XCTAssertTrue(model.testNotificationNavigation?.opensChat ?? false)
        XCTAssertEqual(model.testNotificationNavigation?.serial, 22)
    }

    @MainActor
    func testReplyChatRoutesAdvanceAndOldConsumptionCannotClearTheNewTarget() throws {
        let model = InboxNavigationModel()
        let effects = NavigationEffects()
        let key = navigationKey("reply-parent")
        model.openReplyItem(parent: key, targetTurnID: nil, targetConversationSequence: 5,
                            context: effects.context(for: model))
        let first = try XCTUnwrap(model.replyChatRoute)
        model.openReplyItem(parent: key, targetTurnID: ExactText("second"), targetConversationSequence: 6,
                            context: effects.context(for: model))
        let second = try XCTUnwrap(model.replyChatRoute)
        XCTAssertEqual(second.serial, first.serial &+ 1)
        XCTAssertEqual(second.targetTurnID, ExactText("second"))
        model.replyChatDidOpen(first, key: key, target: nil, inlineChat: true)
        XCTAssertEqual(model.replyChatRoute, second)
        model.replyChatDidOpen(second, key: key, target: nil, inlineChat: true)
        XCTAssertNil(model.replyChatRoute)
    }
}
