import XCTest
@testable import Harklight
import AttentionDomain
@testable import HarklightNativeRelay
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

    private func relayStore(_ person: String) throws
        -> (ClientRepository, ProfileContext, LivePresentationStore) {
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
            personID: ExactText(person), deviceID: ExactText("device"))
        let context = ProfileContext(identity: identity, transportMode: .relay)
        let domain = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        return (domain, context, try LivePresentationStore(store: domain, context: context))
    }

    private func deliver(_ id: String, sequence: UInt64, to domain: ClientRepository,
                         context: ProfileContext) throws -> RequestKey {
        let key = RequestKey(accountScope: context.identity.personID, senderID: ExactText("sender"),
                             messageID: ExactText(id))
        try domain.apply(RelayEvent(sequence: sequence, body: .delivery(StoredRequest(key: key,
            originalPayload: try JSONValue.parse(Data(#"{"title":"Message \#(id)"}"#.utf8))), .message)),
            context: context)
        return key
    }

    // An Inbox that starts empty shows the first message that arrives.
    func testSharedInboxRowsFillAnEmptyInbox() throws {
        let (domain, context, store) = try relayStore("empty-inbox")
        XCTAssertTrue(store.inboxRows.isEmpty)
        let key = try deliver("first", sequence: 1, to: domain, context: context)
        try store.refreshFromDurableStore()
        XCTAssertEqual(store.inboxRows.map(\.key), [key])
    }

    // A Chat reply changes only the message's thread. The shared row must
    // still show the unread reply.
    func testSharedInboxRowsFollowAThreadOnlyChange() throws {
        let (domain, context, _) = try relayStore("thread-only")
        let key = try deliver("chat", sequence: 1, to: domain, context: context)
        let binding = ConversationBinding(request: key, revision: 1)
        try domain.applyConversation(ConversationEvent(sequence: 1, binding: binding,
            fact: .request(sessionHandle: ExactText("session"), payload: .null)), context: context)
        let store = try LivePresentationStore(store: domain, context: context)
        XCTAssertNotEqual(store.inboxRows.first?.chatUnread, true)
        let build = store.inboxRowsBuild

        let reply = ConversationTurn(id: ExactText("reply"), binding: binding, author: .origin,
            sessionHandle: ExactText("session"), text: ExactText("A reply"), kind: .reply)
        try domain.applyConversation(ConversationEvent(sequence: 2, binding: binding,
            fact: .turn(reply)), context: context)
        try store.refreshFromDurableStore()

        XCTAssertEqual(store.inboxRows.first?.chatUnread, true, "The row shows the new reply.")
        XCTAssertNotEqual(store.inboxRowsBuild, build, "The reply rebuilt the shared rows.")

        // Saving Chat text changes only the thread, not the presentation.
        let revision = store.presentation.revision
        let replyBuild = store.inboxRowsBuild
        XCTAssertTrue(store.updateConversation(for: key, revision: 1, text: "Draft"))
        XCTAssertEqual(store.presentation.revision, revision, "Only the thread changed.")
        _ = store.inboxRows
        XCTAssertNotEqual(store.inboxRowsBuild, replyBuild,
                          "A thread-only change invalidates the shared rows by itself.")
    }

    // A view that reads only one row is told to update when the store
    // changes, including when that row came from the shared rows.
    func testSingleInboxRowReaderIsNotifiedOfChanges() throws {
        let (domain, context, store) = try relayStore("single-reader")
        let key = try deliver("single", sequence: 1, to: domain, context: context)
        try store.refreshFromDurableStore()
        _ = store.inboxRows
        final class Flag: @unchecked Sendable { var fired = false }
        let changed = Flag()
        withObservationTracking { _ = store.inboxRow(for: key) } onChange: { changed.fired = true }

        store.enterReadOnlyMode()

        XCTAssertTrue(changed.fired)
        XCTAssertEqual(store.inboxRow(for: key)?.canNoComment, false)
    }

    // Diagnostic events arrive often during connection trouble. Only a
    // skipped-message event changes a row (its load warning); any other event
    // must leave the shared rows, and the lists built on them, in place.
    func testOnlySkippedMessageEventsRebuildTheSharedRows() throws {
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
            personID: ExactText("diagnostic-rows"), deviceID: ExactText("device"))
        let context = ProfileContext(identity: identity, transportMode: .relay)
        let domain = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        let key = RequestKey(accountScope: identity.personID, senderID: ExactText("sender"),
                             messageID: ExactText("skipped"))
        try domain.apply(RelayEvent(sequence: 1, body: .delivery(StoredRequest(key: key,
            originalPayload: try JSONValue.parse(Data(#"{"title":"Message"}"#.utf8))), .message)),
            context: context)
        let journal = NativeClientDiagnosticJournal(fileURL: nil)
        let store = try LivePresentationStore(store: domain, context: context, diagnostics: journal)
        XCTAssertEqual(store.inboxRows.first?.hasMessageLoadWarning, false)
        let build = store.inboxRowsBuild

        journal.record(NativeClientDiagnosticEvent(area: .localStore, phase: .projectionRefresh,
                                                   transition: .observed))
        _ = store.inboxRows
        XCTAssertEqual(store.inboxRowsBuild, build, "An unrelated event keeps the shared rows.")

        journal.record(NativeClientDiagnosticEvent(area: .conversation, phase: .conversationReplay,
            transition: .observed, causeCode: "conversation_message_skipped",
            conversationSequence: 3, request: key, requestRevision: 1))
        XCTAssertEqual(store.inboxRows.first?.hasMessageLoadWarning, true,
                       "A skipped-message event shows its warning on the row.")
        XCTAssertNotEqual(store.inboxRowsBuild, build)
    }
}
