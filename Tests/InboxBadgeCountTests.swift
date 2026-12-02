import XCTest
@testable import Harklight
import AttentionDomain
import Observation

/// The icon badge counts the Inbox rows that still need attention: the rows
/// the Inbox tab lists, excluding retractions and FYIs that no longer
/// require attention. Zero when nothing needs attention.
@MainActor
final class InboxBadgeCountTests: XCTestCase {
    private func row(_ messageID: String, status: String = "Pending",
                     hasUserAction: Bool = false, localSeenSelected: Bool = false,
                     informationalSeenStatus: InformationalSeenStatus? = nil,
                     hasFailedResponse: Bool = false,
                     isRetracted: Bool = false) -> InboxRequestRow {
        var row = InboxRequestRow(
            key: RequestKey(accountScope: ExactText("person"), senderID: ExactText("sender"),
                            messageID: ExactText(messageID)),
            title: "Message " + messageID, sender: "Planning assistant", status: status)
        row.hasUserAction = hasUserAction
        row.localSeenSelected = localSeenSelected
        row.informationalSeenStatus = informationalSeenStatus
        row.hasFailedResponse = hasFailedResponse
        row.isRetracted = isRetracted
        return row
    }

    func testEmptyInboxCountsZeroSoTheBadgeClears() {
        XCTAssertEqual(InboxBadge.count(requests: [], samples: SampleLibrary(),
                                        showsLocalExamples: true), 0)
        XCTAssertEqual(InboxBadge.count(requests: [], samples: SampleLibrary(),
                                        showsLocalExamples: false), 0)
    }

    func testOnlyRowsWithoutAnExplicitActionCount() {
        let requests = [
            row("open"),
            row("answered", status: "Answered", hasUserAction: true),
            row("seen-locally", localSeenSelected: true),
            row("seen-pending", informationalSeenStatus: .pending),
            row("seen-confirmed", informationalSeenStatus: .confirmed),
            row("seen-available", informationalSeenStatus: .available),
        ]
        // The pending answer stays in Inbox FYIs and no longer needs attention.
        XCTAssertEqual(InboxBadge.count(requests: requests, samples: SampleLibrary(),
                                        showsLocalExamples: true), 2)
    }

    func testSharedItemCountsOnceForUnreadChatOrRequestAttention() {
        var settled = row("shared", status: "Answered by Dana", hasUserAction: true)
        settled.sharedUnreadChatCount = 2
        var open = row("open-shared")
        open.sharedUnreadChatCount = 2
        XCTAssertEqual(InboxBadge.count(requests: [open, settled], samples: SampleLibrary(),
                                        showsLocalExamples: false), 2)
        XCTAssertEqual(InboxBadge.count(requests: [settled], samples: SampleLibrary(),
                                        showsLocalExamples: false), 1)
        settled.sharedUnreadChatCount = 0
        XCTAssertEqual(InboxBadge.count(requests: [settled], samples: SampleLibrary(),
                                        showsLocalExamples: false), 0)
    }

    func testSharedRequestNeedsAnswerEligibilityOrUnreadChatToCount() {
        var recipient = row("shared-non-decider")
        recipient.sharedRequestCanAnswer = false
        XCTAssertEqual(InboxBadge.count(requests: [recipient], samples: SampleLibrary(),
                                        showsLocalExamples: false), 0)
        recipient.sharedUnreadChatCount = 1
        XCTAssertEqual(InboxBadge.count(requests: [recipient], samples: SampleLibrary(),
                                        showsLocalExamples: false), 1)
    }

    func testFailedDeliveryReturnsAnActedRowToTheCount() {
        let failed = row("refused", status: "Answer not delivered",
                         hasUserAction: true, hasFailedResponse: true)
        XCTAssertEqual(InboxBadge.count(requests: [failed], samples: SampleLibrary(),
                                        showsLocalExamples: true), 1)
    }

    func testRetractedRowsStayListedButStopCounting() {
        let requests = [
            row("open"),
            row("retracted", status: "Retracted", isRetracted: true),
        ]
        let listed = InboxListProjection.filteredRows(requests.map(InboxItem.request),
                                                      in: .inbox, search: "")
        XCTAssertEqual(listed.count, 2)
        XCTAssertEqual(InboxBadge.count(requests: requests, samples: SampleLibrary(),
                                        showsLocalExamples: true), 1)
    }

    func testAnAnswerRefusedByRetractionDoesNotReturnToTheCount() {
        // A failed delivery normally returns an acted row to the count, but a
        // retraction refusal means nothing is awaited from the person anymore.
        let refused = row("refused-by-retraction", status: "Retracted",
                          hasUserAction: true, hasFailedResponse: true, isRetracted: true)
        XCTAssertEqual(InboxBadge.count(requests: [refused], samples: SampleLibrary(),
                                        showsLocalExamples: true), 0)
    }

    func testBadgeMatchesTheInboxTabListMinusRetractedRows() {
        let samples = SampleLibrary()
        samples.populate()
        let requests = [
            row("open"),
            row("answered", status: "Answered", hasUserAction: true),
            row("refused", hasUserAction: true, hasFailedResponse: true),
            row("retracted", status: "Retracted", isRetracted: true),
        ]
        for showsLocalExamples in [true, false] {
            let items = showsLocalExamples ? samples.inboxItems(appendingTo: requests)
                : requests.map(InboxItem.request)
            let listed = InboxListProjection.filteredRows(items, in: .inbox,
                                                          search: "")
            XCTAssertTrue(listed.contains { $0.isRetracted },
                          "A retracted row must stay visible in the Inbox list")
            XCTAssertEqual(InboxBadge.count(requests: requests, samples: samples,
                                            showsLocalExamples: showsLocalExamples),
                           listed.filter { !$0.isRetracted }.count)
        }
    }

    func testLocalExamplesCountWhileShownAndLeaveWhenTheyMoveToReplied() throws {
        let samples = SampleLibrary()
        samples.populate()
        let shown = InboxBadge.count(requests: [], samples: samples, showsLocalExamples: true)
        XCTAssertGreaterThan(shown, 0)
        XCTAssertEqual(InboxBadge.count(requests: [], samples: samples,
                                        showsLocalExamples: false), 0)

        // A failed delivery keeps a row in the Inbox regardless of local actions,
        // and a retracted example never counts, so demonstrate removal on an
        // example with neither.
        let unreplied = try XCTUnwrap(samples.inboxItems(appendingTo: []).first {
            guard case let .example(_, response) = $0 else { return false }
            return !$0.belongsToReplied && !$0.isRetracted &&
                response.inboxRow?.hasFailedResponse != true
        })
        guard case let .example(_, response) = unreplied else {
            return XCTFail("Expected a local example row")
        }
        response.finished = true
        let afterAction = InboxBadge.count(requests: [], samples: samples,
                                           showsLocalExamples: true)
        XCTAssertEqual(afterAction, shown - 1)
    }

    // The list and the badge share one build of the rows. A view that read
    // them must still update when a message arrives, and see the new row.
    func testSharedInboxRowsUpdateWhenAMessageArrives() throws {
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
            personID: ExactText("badge-rows"), deviceID: ExactText("device"))
        let context = ProfileContext(identity: identity, transportMode: .relay)
        let domain = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        func deliver(_ id: String, sequence: UInt64) throws {
            let key = RequestKey(accountScope: identity.personID, senderID: ExactText("sender"),
                                 messageID: ExactText(id))
            try domain.apply(RelayEvent(sequence: sequence, body: .delivery(StoredRequest(key: key,
                originalPayload: try JSONValue.parse(Data(#"{"title":"Message \#(id)"}"#.utf8))), .message)),
                context: context)
        }
        try deliver("first", sequence: 1)
        let store = try LivePresentationStore(store: domain, context: context)
        let before = store.inboxRows.map(\.key.messageID)
        XCTAssertEqual(before, [ExactText("first")])

        final class Flag: @unchecked Sendable { var fired = false }
        let changed = Flag()
        withObservationTracking { _ = store.inboxRows } onChange: { changed.fired = true }
        try deliver("second", sequence: 2)
        try store.refreshFromDurableStore()

        XCTAssertTrue(changed.fired, "A view showing the shared rows is told to update.")
        XCTAssertEqual(Set(store.inboxRows.map(\.key.messageID)), [ExactText("first"), ExactText("second")])
        XCTAssertEqual(InboxBadge.count(requests: store.inboxRows, samples: SampleLibrary(),
                                        showsLocalExamples: false), 2)
    }

    // Due phrases show local time. After the time zone changes, the next read
    // shows the due time in the new zone, even though no message changed.
    func testSharedInboxRowsFollowATimeZoneChange() throws {
        let original = NSTimeZone.default
        defer { NSTimeZone.default = original }
        NSTimeZone.default = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
            personID: ExactText("due-zone"), deviceID: ExactText("device"))
        let context = ProfileContext(identity: identity, transportMode: .relay)
        let domain = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        let key = RequestKey(accountScope: identity.personID, senderID: ExactText("sender"),
                             messageID: ExactText("due"))
        let due = 1_793_300_000_000
        try domain.apply(RelayEvent(sequence: 1, body: .delivery(StoredRequest(key: key,
            originalPayload: try JSONValue.parse(Data(#"{"title":"Due message"}"#.utf8))), .message)),
            context: context)
        try domain.setInboxView(InboxView(revision: ExactText("view"), algorithm: ExactText("jev-set"),
            basis: ExactText("fallback"), entries: [InboxViewEntry(key: key, priority: .normal,
                dueAtMilliseconds: due)]), context: context)
        let store = try LivePresentationStore(store: domain, context: context)
        let inUTC = try XCTUnwrap(store.inboxRows.first?.duePhrase)
        XCTAssertEqual(inUTC, InboxDuePhrase.presentation(for: due))

        NSTimeZone.default = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))

        let inTokyo = try XCTUnwrap(store.inboxRows.first?.duePhrase)
        XCTAssertEqual(inTokyo, InboxDuePhrase.presentation(for: due))
        XCTAssertNotEqual(inTokyo.timeLine, inUTC.timeLine, "The due time is shown in the new zone.")
    }

    // Views key card order and list projections by the rows build. Switching
    // saved accounts replaces the store under the same view, so two stores
    // with the same messages count and settings must never share a build.
    func testInboxRowsBuildsAreUniqueAcrossStores() throws {
        func store(_ person: String, message: String) throws -> LivePresentationStore {
            let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
                personID: ExactText(person), deviceID: ExactText("device"))
            let context = ProfileContext(identity: identity, transportMode: .relay)
            let domain = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
            let key = RequestKey(accountScope: identity.personID, senderID: ExactText("sender"),
                                 messageID: ExactText(message))
            try domain.apply(RelayEvent(sequence: 1, body: .delivery(StoredRequest(key: key,
                originalPayload: try JSONValue.parse(Data(#"{"title":"Message"}"#.utf8))), .message)),
                context: context)
            return try LivePresentationStore(store: domain, context: context)
        }
        let first = try store("account-one", message: "one")
        let second = try store("account-two", message: "two")
        _ = first.inboxRows
        let firstBuild = first.inboxRowsBuild
        _ = second.inboxRows
        XCTAssertNotEqual(second.inboxRowsBuild, firstBuild,
                          "Each store's first build has its own number.")
        XCTAssertEqual(first.inboxRowsBuild, firstBuild, "Reading the rows again keeps the build.")
    }

    // A single row asked for by a view matches the shared list row and follows
    // store changes at once, whether or not the shared rows are current.
    func testSingleInboxRowFollowsTheSharedRows() throws {
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
            personID: ExactText("single-row"), deviceID: ExactText("device"))
        let context = ProfileContext(identity: identity, transportMode: .relay)
        let domain = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        let key = RequestKey(accountScope: identity.personID, senderID: ExactText("sender"),
                             messageID: ExactText("single"))
        try domain.apply(RelayEvent(sequence: 1, body: .delivery(StoredRequest(key: key,
            originalPayload: try JSONValue.parse(Data(#"{"title":"Single"}"#.utf8))), .message)),
            context: context)
        let store = try LivePresentationStore(store: domain, context: context)
        XCTAssertEqual(store.inboxRow(for: key)?.canNoComment, true, "Built directly before any list read.")
        let listed = try XCTUnwrap(store.inboxRows.first { $0.key == key })
        let single = try XCTUnwrap(store.inboxRow(for: key))
        XCTAssertEqual(single.title, listed.title)
        XCTAssertEqual(single.canNoComment, listed.canNoComment)

        store.enterReadOnlyMode()

        XCTAssertEqual(store.inboxRow(for: key)?.canNoComment, false,
                       "A store change reaches the single row without a list read.")
        XCTAssertEqual(store.inboxRows.first { $0.key == key }?.canNoComment, false)
    }
}
