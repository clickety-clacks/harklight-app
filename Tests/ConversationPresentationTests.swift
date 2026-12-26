@testable import AttentionDomain
import CryptoKit
import Foundation
import SwiftUI
import Observation
import UIKit
import XCTest
@testable import Harklight
import HarklightNativeRelay

@MainActor
final class ConversationPresentationTests: XCTestCase {
    func testDelayedReplyTargetResolvesOnlyTheMatchingConversationAndTurn() {
        let request = RequestKey(accountScope: ExactText("account"), senderID: ExactText("sender"),
                                 messageID: ExactText("conversation"))
        let other = RequestKey(accountScope: ExactText("another-account"), senderID: request.senderID,
                               messageID: request.messageID)
        let target = ConversationScrollTarget(serial: 1, request: request, turnID: nil, replySequence: 8)
        func reply(_ id: String, request: RequestKey, sequence: UInt64) -> ConversationTurn {
            ConversationTurn(id: ExactText(id), binding: ConversationBinding(request: request, revision: 1),
                author: .origin, sessionHandle: ExactText("example-session"), text: ExactText("Reply"),
                kind: .reply, conversationSequence: sequence)
        }

        let earlier = reply("earlier", request: request, sequence: 7)
        let differentAccount = reply("different-account", request: other, sequence: 8)
        let exact = reply("target", request: request, sequence: 8)
        let later = reply("later", request: request, sequence: 9)
        XCTAssertNil(target.loadedTurn(in: [earlier, differentAccount, later]))
        XCTAssertEqual(target.loadedTurn(in: [earlier, differentAccount, exact, later]), exact.id)
    }

    func testChatViewingPositionSurvivesReopenAndIsIsolatedByConversationAndAccount() throws {
        let suite = "ChatViewingPositionTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        func position(authority: String = "relay.example", account: String = "account",
                      sender: String = "sender", message: String = "conversation",
                      defaults: UserDefaults) -> ConversationViewingPosition {
            ConversationViewingPosition(authority: ExactText(authority),
                request: RequestKey(accountScope: ExactText(account), senderID: ExactText(sender),
                                    messageID: ExactText(message)), defaults: defaults)
        }

        let original = position(defaults: defaults)
        original.save(ExactText("earlier-turn"))
        let reopened = try XCTUnwrap(UserDefaults(suiteName: suite))
        XCTAssertEqual(position(defaults: reopened).turnID, ExactText("earlier-turn"))
        XCTAssertNil(position(message: "another-conversation", defaults: reopened).turnID)
        XCTAssertNil(position(sender: "another-sender", defaults: reopened).turnID)
        XCTAssertNil(position(account: "another-account", defaults: reopened).turnID)
        XCTAssertNil(position(authority: "another-relay.example", defaults: reopened).turnID)
    }

    func testSharedChatIdentifiesPeopleByIDAndCountsOnlyIncomingTurns() throws {
        var model = ServerModelV2()
        try model.putForTesting(sharedItem())
        for (position, speaker) in [(1, "reader"), (2, "other"), (3, nil), (4, "reader")] as [(Int, String?)] {
            let attribution = speaker.map {
                #","shared_entry_id":"shared-\#(position)","speaker":{"kind":"person","id":"\#($0)","display_name":"Dana","handle":null}"#
            } ?? ""
            let timestamp = speaker == nil ? "" : #","at_ms":\#(position * 1000)"#
            let json = #"{"entry_id":"entry-\#(position)","item_id":"local","rev":\#(position + 40),"position":\#(position),"kind":"reply","author":"person","request_revision":2,"text":"Checking","files":[]\#(attribution)\#(timestamp)}"#
            try model.putForTesting(APIEntry(json: JSONValue.parse(Data(json.utf8))))
        }
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
            personID: ExactText("reader"), deviceID: ExactText("device"))
        let restored = try JSONDecoder().decode(ServerModelV2.self, from: JSONEncoder().encode(model))
        var thread = try XCTUnwrap(ServerModelV2Projection.cachedState(restored, identity: identity)
            .conversations.values.first)
        XCTAssertEqual(thread.turns.map(\.isOwnTurn), [true, false, true, true])
        XCTAssertEqual(thread.turns.map(\.createdAtMilliseconds), [1000, 2000, nil, 4000])
        XCTAssertEqual(try JSONDecoder().decode([ConversationTurn].self,
            from: JSONEncoder().encode(thread.turns)), thread.turns)
        XCTAssertEqual(thread.latestIncomingReply?.id, ExactText("entry-2"))
        XCTAssertTrue(thread.hasUnreadAgentReply)
        thread.accountReadThroughConversationSequence = 2
        XCTAssertFalse(thread.hasUnreadAgentReply)
        XCTAssertNil(thread.latestAgentReply)
        XCTAssertFalse(thread.isComposerOpen)
        XCTAssertEqual(thread.shared?.members.map(\.seenRevision), [2, nil, 1])
        XCTAssertEqual(thread.answerSpeaker?.displayName, ExactText("Dana"))
        XCTAssertEqual(thread.sharedAnswerStatusText, "Answered by Dana")
        XCTAssertEqual(thread.shared?.canAnswer, false)
    }

    func testSharedSettlementMovesBothRecipientsToRepliedEvenInFreeOrder() throws {
        for (person, answered) in [("other", true), ("reader", false)] {
            let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
                personID: ExactText(person), deviceID: ExactText("device"))
            let context = ProfileContext(identity: identity, transportMode: .relay)
            let repository = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
            var model = ServerModelV2()
            let item = try sharedItem(answeredByViewer: answered)
            XCTAssertEqual(item.terminal?.byThisPerson, answered)
            model.putForTesting(item)
            try repository.restoreCachedServerState(
                ServerModelV2Projection.cachedState(model, identity: identity), context: context)
            let store = try LivePresentationStore(store: repository, context: context)
            let key = ServerModelV2Projection.key(for: item.itemID, sender: item.sender, identity: identity)
            let row = try XCTUnwrap(store.inboxRow(for: key))
            XCTAssertTrue(row.belongsToReplied)
            XCTAssertTrue(row.status.contains("Answered by Dana"))
            XCTAssertTrue(InboxNormalListProjection.entries(rows: [.request(row)],
                serverItems: store.presentation.inboxViewListItems, freeOrderVersion: 1,
                in: .inbox, search: "").isEmpty)
            XCTAssertEqual(InboxNormalListProjection.entries(rows: [.request(row)],
                serverItems: store.presentation.inboxViewListItems, freeOrderVersion: 1,
                in: .replied, search: "").count, 1)
        }
    }

    func testEveryoneAnswerShowsPeerOutcomeWhileMyAnswerIsStillOpen() throws {
        let answers = #"[{"person_id":"other","terminal":{"state":"answered","at_ms":300,"answer":{"kind":"choice","id":"yes","label":"Yes"},"by_this_person":false,"answer_id":"answer","speaker":{"kind":"person","id":"other","display_name":"Dana"}}}]"#
        let item = try sharedItem(policy: #"{"kind":"everyone"}"#, canAnswer: true,
                                  settled: false, answers: answers)
        let (store, _, key) = try sharedStore(item)
        let request = try XCTUnwrap(store.request(for: key))
        let shared = try XCTUnwrap(store.conversation(for: key)?.shared)
        let answersForDisplay = SharedAnswerPresentation.rows(in: shared)
        XCTAssertEqual(answersForDisplay.map(\.name), ["Dana"])
        XCTAssertEqual(answersForDisplay.map(\.answer), ["Yes"])
        XCTAssertEqual(request.lifecycleStatus, .open)
        XCTAssertTrue(shared.canAnswer)
        XCTAssertFalse(try XCTUnwrap(store.inboxRow(for: key)).belongsToReplied)
    }

    func testNamedNonDeciderHasNoQuickActionAndCannotQueueAnAnswer() throws {
        let item = try sharedItem(policy: #"{"kind":"named","people":["other"]}"#, settled: false)
        let (store, repository, key) = try sharedStore(item)
        let request = try XCTUnwrap(store.request(for: key))
        let selector = try repository.selector(for: key, context: store.notificationContext)
        XCTAssertFalse(try XCTUnwrap(store.inboxRow(for: key)).canNoComment)
        XCTAssertFalse(store.submitNoCommentFromUser(key, requestRevision: request.requestRevision))
        XCTAssertThrowsError(try store.submit(key, explicitCompatibilityAction: ExactText("yes"),
                                              requestRevision: request.requestRevision))
        XCTAssertThrowsError(try repository.submitNoComment(intentID: UUID(), selector: selector,
                                                             context: store.notificationContext)) {
            XCTAssertEqual($0 as? AttentionStoreError, .requestClosed)
        }
        XCTAssertTrue(try repository.inboxOperationInventory(context: store.notificationContext).isEmpty)
    }

    private func sharedStore(_ item: APIItem) throws -> (LivePresentationStore, ClientRepository, RequestKey) {
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
            personID: ExactText("reader"), deviceID: ExactText("device"))
        let context = ProfileContext(identity: identity, transportMode: .relay)
        let repository = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        var model = ServerModelV2()
        model.putForTesting(item)
        try repository.restoreCachedServerState(ServerModelV2Projection.cachedState(model, identity: identity),
                                                context: context)
        let key = ServerModelV2Projection.key(for: item.itemID, sender: item.sender, identity: identity)
        return (try LivePresentationStore(store: repository, context: context), repository, key)
    }

    func testSharedFYISeenFollowsTheExplicitFlagLifecycle() throws {
        let message = #"{"title":"Launch","message_type":"fyi","answer_ui":{"schema":"attention-client.actions/1","actions":[{"id":"seen","label":"Seen","kind":"value","value":{"acknowledgment":"seen"}}]}}"#
        let item = try sharedItem(policy: "null", settled: false, message: message)
        let (store, repository, key) = try sharedStore(item)
        let context = store.notificationContext
        func row() throws -> InboxRequestRow { try XCTUnwrap(store.inboxRow(for: key)) }

        store.navigateMessage(from: nil, to: key)
        try store.refreshFromDurableStore()
        XCTAssertTrue(try row().isUnseenFYI)
        XCTAssertFalse(try row().isSeenPending)
        XCTAssertTrue(try repository.snapshot(context: context).pendingMessageOpens.isEmpty)
        XCTAssertEqual(try row().fyiSeenAction, .seenFlag)
        XCTAssertTrue(try row().isActiveFYI)
        XCTAssertTrue(store.markFYISeen(key, requestRevision: item.requestRevision))
        try store.refreshFromDurableStore()
        XCTAssertTrue(try row().seenFlagPending)
        XCTAssertEqual(try row().informationalSeenStatus, .pending)
        XCTAssertNil(try row().fyiSeenAction)
        let opened = try XCTUnwrap(repository.snapshot(context: context).pendingMessageOpens.first)
        XCTAssertTrue(try repository.retireMessageOpen(opened.operationID, rejected: true, context: context))
        try store.refreshFromDurableStore()
        XCTAssertTrue(try row().seenFlagFailed)
        XCTAssertEqual(try row().fyiSeenAction, .seenFlag)

        var model = ServerModelV2()
        model.putForTesting(try sharedItem(policy: "null", settled: false, message: message, seen: true))
        try repository.restoreCachedServerState(
            ServerModelV2Projection.cachedState(model, identity: context.identity), context: context)
        try store.refreshFromDurableStore()
        let confirmed = try row()
        XCTAssertEqual(confirmed.informationalSeenStatus, .confirmed)
        XCTAssertFalse(confirmed.isUnseenFYI)
        XCTAssertTrue(confirmed.isRepliedFYI)
        XCTAssertFalse(confirmed.isActiveFYI)
        XCTAssertFalse(confirmed.seenFlagFailed)
        XCTAssertNil(confirmed.fyiSeenAction)
        XCTAssertTrue(try repository.inboxOperationInventory(context: context).isEmpty)
    }

    func testSharedFYIDecodesNullPolicyAndLegacyItemHasNoRoster() throws {
        let shared = try sharedItem(policy: "null")
        XCTAssertNil(shared.shared?.answerPolicy)
        let legacy = try sharedItem(includeShared: false)
        XCTAssertNil(legacy.shared)
        XCTAssertNil(legacy.terminal?.speaker)
    }

    private func sharedItem(policy: String = #"{"kind":"first"}"#, includeShared: Bool = true,
                            answeredByViewer: Bool = false, canAnswer: Bool = false,
                            settled: Bool = true, answers: String = "[]",
                            message: String = #"{"title":"Launch"}"#, seen: Bool = false) throws -> APIItem {
        let shared = includeShared ? #"""
        ,"shared":{"shared_id":"shared","chat_writable":false,"can_answer":\#(canAnswer),"answer_policy":\#(policy),
          "members":[
            {"person":{"kind":"person","id":"other","display_name":"Dana"},"seen_revision":2,"seen_at_ms":290},
            {"person":{"kind":"person","id":"reader","display_name":"Dana"},"seen_revision":null,"seen_at_ms":null},
            {"person":{"kind":"person","id":"earlier","display_name":"Sam"},"seen_revision":1,"seen_at_ms":200}
          ],"answers":\#(answers)}
        """# : ""
        let terminal = !settled || (includeShared && policy == "null") ? "" : #"""
        ,"terminal":{"state":"answered","at_ms":300,"answer":{"kind":"choice","id":"yes","label":"Yes"},
          "by_this_person":\#(answeredByViewer)\#(includeShared ? #","answer_id":"answer","speaker":{"kind":"person","id":"other","display_name":"Dana"}"# : "")}
        """#
        let json = #"""
        {"item_id":"local","rev":40,"sender":"Studio","request_revision":2,
          "message":\#(message),"files":[],"seen":\#(seen),
          "chat":{"available":true,"started":true,"read_position":"entry-1","unread_replies":1,"reply_group":"earlier_chat_replies"},
          "rank":{"key":"a","section":"\#(settled ? "resolved" : "current")","group":"common"}\#(terminal)\#(shared)}
        """#
        return try APIItem(json: JSONValue.parse(Data(json.utf8)))
    }

    func testCachedServedTurnKeepsCaptionUntilSameRevisionContractRefresh() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = ServerModelV2Store(fileURL: url)
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
            personID: ExactText("person"), deviceID: ExactText("device"))
        let item = try JSONValue.parse(Data(#"{"item_id":"item","rev":1,"sender":"Studio","request_revision":1,"message":{"title":"Hello","body":"Message"},"files":[],"seen":false,"chat":{"available":true,"started":true,"read_position":"sent"},"rank":{"key":"a","section":"current"}}"#.utf8))
        try store.apply([.init(rev: 1, kind: "item", data: Data(item.jsonString.utf8))], cursor: 1)
        func page(_ delivery: String) throws -> APIEntriesPage {
            let entry = try receiptJSON(delivery)
            return try APIEntriesPage(json: JSONValue.parse(Data(("{\"rev\":2,\"entries\":[" + entry.jsonString + "],\"older\":false}").utf8)))
        }
        try store.apply(page(#"{"delivered":true,"acted":true}"#), of: ExactText("item"))
        let supporting = try APIMe(json: JSONValue.parse(Data(#"{"features":{"handoff_captions":true}}"#.utf8)))
        try store.setHandoffCaptionsEnabled(true)
        let presentation = ServerModelV2Presentation(savedMe: supporting)
        XCTAssertEqual(store.snapshot.handoffCaptionRefreshItems, [ExactText("item")])
        func thread(_ store: ServerModelV2Store) throws -> ConversationThread {
            try XCTUnwrap(presentation.cachedState(store.snapshot, identity: identity).conversations.values.first)
        }
        func caption(_ thread: ConversationThread) throws -> ConversationSentChatStatusPresentation.Delivery {
            let turn = try XCTUnwrap(thread.turns.first)
            return ConversationSentChatStatusPresentation.delivery(for: turn,
                facts: try XCTUnwrap(thread.facts[turn.id]), hasReply: false,
                conversationAgentName: "Studio", nowMilliseconds: 10,
                personFeed: true, handoffCaptions: thread.handoffCaptions == true)
        }
        XCTAssertEqual(try caption(thread(store)), .awaitingPickup,
                       "A cached served turn must not turn Sending before its contract projection is refreshed.")
        let offline = ServerModelV2Store(fileURL: url)
        XCTAssertEqual(try caption(thread(offline)), .awaitingPickup)
        try offline.apply([page(#"{"delivered":true,"legacy_caption":true}"#)], of: ExactText("item"), complete: false)
        XCTAssertEqual(offline.snapshot.entries[ExactText("item")]?[ExactText("sent")]?.delivery?.legacyCaption, true,
                       "The entries route must upgrade a cached projection even at the same revision.")
        XCTAssertEqual(try thread(offline).accountReadThroughConversationSequence, 1)
        XCTAssertEqual(offline.heldCursor, 1)
        XCTAssertEqual(offline.snapshot.entries[ExactText("item")]?.count, 1)
        XCTAssertTrue(offline.snapshot.handoffCaptionRefreshItems.isEmpty)
        let relaunched = ServerModelV2Store(fileURL: url)
        XCTAssertTrue(relaunched.snapshot.handoffCaptionRefreshItems.isEmpty)
        // A second equal-revision page is a duplicate, not an ongoing bypass.
        try relaunched.apply(page(#"{"delivered":true,"outcome":"not_handed","reason":"stale"}"#), of: ExactText("item"))
        XCTAssertEqual(relaunched.snapshot.entries[ExactText("item")]?[ExactText("sent")]?.delivery?.legacyCaption, true)
        let otherAccount = ServerModelV2Store(fileURL: nil)
        try otherAccount.setHandoffCaptionsEnabled(true)
        XCTAssertTrue(otherAccount.snapshot.handoffCaptionRefreshItems.isEmpty)
    }

    func testHandoffFeatureRefreshIsConnectionScopedAndPreservesOlderServerHistory() throws {
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
            personID: ExactText("person"), deviceID: ExactText("device"))
        let model = ServerModelV2Store(fileURL: nil)
        try model.setHandoffCaptionsEnabled(true)
        let item = try JSONValue.parse(Data(#"{"item_id":"item","rev":1,"sender":"Studio","request_revision":1,"message":{"title":"Hello","body":"Message"},"files":[],"seen":false,"chat":{"available":true,"started":true},"rank":{"key":"a","section":"current"}}"#.utf8))
        try model.apply([.init(rev: 1, kind: "item", data: Data(item.jsonString.utf8))], cursor: 1)
        try model.apply(APIEntriesPage(json: JSONValue.parse(Data(#"{"rev":1,"entries":[],"older":false}"#.utf8))), of: ExactText("item"))
        let entry = try receiptJSON(#"{"delivered":true,"acted":true}"#)
        try model.apply([.init(rev: 2, kind: "entry", data: Data(entry.jsonString.utf8))], cursor: 2)
        func me(_ features: String) throws -> APIMe {
            try APIMe(json: JSONValue.parse(Data(features.utf8)))
        }
        let older = try me(#"{}"#) // Server 0.2.5 has no feature signal.
        let supporting = try me(#"{"features":{"handoff_captions":true}}"#)
        let presentation = ServerModelV2Presentation(savedMe: older)
        func projected(_ presentation: ServerModelV2Presentation) throws -> ConversationThread {
            try XCTUnwrap(presentation.cachedState(model.snapshot, identity: identity).conversations.values.first)
        }
        func caption(_ thread: ConversationThread) throws -> ConversationSentChatStatusPresentation.Delivery {
            let turn = try XCTUnwrap(thread.turns.first)
            return ConversationSentChatStatusPresentation.delivery(for: turn,
                facts: try XCTUnwrap(thread.facts[turn.id]), hasReply: false,
                conversationAgentName: "Studio", nowMilliseconds: 10,
                personFeed: thread.chatNeverCloses == true, handoffCaptions: thread.handoffCaptions == true)
        }
        XCTAssertEqual(try caption(projected(presentation)), .awaitingPickup)
        presentation.apply(supporting)
        XCTAssertEqual(try caption(projected(presentation)), .awaitingPickup)
        let saved = ServerModelV2Presentation(savedMe: supporting)
        XCTAssertEqual(try caption(projected(saved)), .awaitingPickup)
        let oldEntry = try receiptJSON(#"{"delivered":true,"legacy_caption":true}"#, rev: 3)
        try model.apply([.init(rev: 3, kind: "entry", data: Data(oldEntry.jsonString.utf8))], cursor: 3)
        let history = try projected(saved)
        XCTAssertEqual(try caption(history), .awaitingPickup)
        let historyTurn = try XCTUnwrap(history.turns.first)
        XCTAssertEqual(ConversationSentChatStatusPresentation.delivery(for: historyTurn,
            facts: try XCTUnwrap(history.facts[historyTurn.id]),
            availability: .init(state: .gone), hasReply: false, conversationAgentName: "Studio",
            nowMilliseconds: 10, personFeed: true, handoffCaptions: true), .saved)
        // A second account/Server connection gets only its own /me, not a global switch.
        let other = ServerModelV2Presentation(savedMe: older)
        XCTAssertFalse(try XCTUnwrap(projected(other).handoffCaptions))
        presentation.apply(try me(#"{"features":{"handoff_captions":false}}"#))
        XCTAssertFalse(try XCTUnwrap(projected(presentation).handoffCaptions))
    }


    private func receiptJSON(_ delivery: String, rev: UInt64 = 2) throws -> JSONValue {
        try JSONValue.parse(Data("""
        {"entry_id":"sent","item_id":"item","rev":\(rev),"position":1,
         "kind":"reply","author":"person","at_ms":10,"request_revision":1,
         "text":"Hello","files":[],"delivery":\(delivery)}
        """.utf8))
    }

    private func receiptStatus(_ thread: ConversationThread, hasReply: Bool = false,
                               availability: ConversationAvailabilityObservation? = nil)
        throws -> ConversationSentChatStatusPresentation.Delivery {
        let turn = try XCTUnwrap(thread.turns.first)
        return ConversationSentChatStatusPresentation.delivery(for: turn,
            facts: try XCTUnwrap(thread.facts[turn.id]), availability: availability,
            hasReply: hasReply, conversationAgentName: "Studio", nowMilliseconds: 9_000_000,
            personFeed: thread.chatNeverCloses == true, handoffCaptions: thread.handoffCaptions == true)
    }

    func testPersonFeedDeliveryDecodesOptionalAndFutureOutcomes() throws {
        for fields in ["", #", "outcome":null"#, #", "outcome":"future""#] {
            let entry = try APIEntry(json: receiptJSON(#"{"delivered":true,"acted":true\#(fields)}"#))
            XCTAssertEqual(entry.entryID, ExactText("sent"))
            XCTAssertEqual(entry.delivery?.delivered, true)
            let restored = try JSONDecoder().decode(APIEntry.self, from: JSONEncoder().encode(entry))
            XCTAssertEqual(restored, entry)
        }
        let entry = try APIEntry(json: receiptJSON(
            #"{"outcome":"not_handed","reason":"Try later","agent":"Release","rerouted":true}"#))
        XCTAssertEqual(entry.delivery?.outcome, "not_handed")
        XCTAssertEqual(entry.delivery?.reason, ExactText("Try later"))
        XCTAssertEqual(entry.delivery?.agent, ExactText("Release"))
        XCTAssertEqual(entry.delivery?.rerouted, true)
    }

    func testReceiptExpectationAcceptsOnlyTheFalseMarker() throws {
        let entry = try APIEntry(json: receiptJSON(#"{"delivered":true,"receipt_expected":false}"#))
        XCTAssertEqual(entry.delivery?.receiptExpected, false)
        for value in ["true", "null", "0", #""false""#, "{}"] {
            let unknown = try APIEntry(json: receiptJSON(#"{"delivered":true,"receipt_expected":\#(value)}"#))
            XCTAssertNil(unknown.delivery?.receiptExpected)
            XCTAssertEqual(unknown.delivery?.delivered, true)
        }
    }

    func testPersonFeedHandoffUpdatesLiveAndAfterReopeningOldCache() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
            personID: ExactText("person"), deviceID: ExactText("device"))
        let store = ServerModelV2Store(fileURL: url)
        let item = try JSONValue.parse(Data(#"{"item_id":"item","rev":1,"sender":"Studio","request_revision":1,"message":{"title":"Hello","body":"Message"},"files":[],"seen":false,"chat":{"available":true,"started":true},"rank":{"key":"a","score":1,"section":"current"}}"#.utf8))
        try store.apply([.init(rev: 1, kind: "item", data: Data(item.jsonString.utf8))], cursor: 1)
        let page = try APIEntriesPage(json: JSONValue.parse(Data(#"{"rev":1,"entries":[],"older":false}"#.utf8)))
        try store.apply(page, of: ExactText("item"))
        func apply(_ delivery: String, rev: UInt64, to target: ServerModelV2Store) throws {
            let json = try receiptJSON(delivery, rev: rev)
            try target.apply([.init(rev: rev, kind: "entry", data: Data(json.jsonString.utf8))], cursor: rev)
        }
        func thread(_ target: ServerModelV2Store) throws -> ConversationThread {
            try XCTUnwrap(ServerModelV2Projection.cachedState(target.snapshot, identity: identity, handoffCaptions: true).conversations.values.first)
        }
        // This saves exactly the delivery fields written before handoff outcomes existed.
        try apply(#"{"delivered":true,"acted":true}"#, rev: 2, to: store)
        let old = ServerModelV2Store(fileURL: url)
        XCTAssertEqual(old.snapshot.orderedEntries(of: ExactText("item")).count, 1)
        XCTAssertEqual(try receiptStatus(thread(old)), .awaitingPickup)
        try old.setHandoffCaptionsEnabled(true)
        try apply(#"{"delivered":true,"acted":false,"receipt_expected":false}"#, rev: 3, to: old)
        var migrated = try thread(ServerModelV2Store(fileURL: url))
        XCTAssertEqual(try receiptStatus(migrated), .saved)
        XCTAssertEqual(try receiptStatus(migrated, availability: .init(state: .gone)), .saved)
        let sent = try XCTUnwrap(migrated.turns.first)
        migrated.handoffCaptions = false
        XCTAssertEqual(try receiptStatus(migrated), .saved, "The explicit marker can be cached before /me.")
        migrated.turns.append(ConversationTurn(id: ExactText("server"), binding: sent.binding,
            author: .server, sessionHandle: sent.sessionHandle, text: ExactText("Server event"),
            inReplyTo: sent.id, kind: .reply))
        XCTAssertFalse(ConversationSentChatStatusPresentation.replyTargets(in: migrated).contains(sent.id))
        migrated.turns.append(ConversationTurn(id: ExactText("reply"), binding: sent.binding,
            author: .origin, sessionHandle: sent.sessionHandle, text: ExactText("Agent reply"),
            inReplyTo: sent.id, kind: .reply))
        let hasReply = ConversationSentChatStatusPresentation.replyTargets(in: migrated).contains(sent.id)
        XCTAssertEqual(try receiptStatus(migrated, hasReply: hasReply), .repliedBy(nil))
        try apply(#"{"delivered":true,"acted":true,"outcome":"not_handed","reason":"Agent unavailable","agent":"Studio"}"#, rev: 4, to: old)
        let negative = try thread(old)
        XCTAssertEqual(negative.facts[ExactText("sent")]?.deliveryAck2,
            .notHanded(atMilliseconds: 10, reason: ExactText("Agent unavailable"),
                       acknowledgerSystem: nil, acknowledgerAgent: ExactText("Studio")))
        XCTAssertNil(negative.facts[ExactText("sent")]?.actedBy)
        XCTAssertEqual(try receiptStatus(negative), .handoffFailed("Studio"))
        let reopened = ServerModelV2Store(fileURL: url)
        XCTAssertEqual(try receiptStatus(thread(reopened)), .handoffFailed("Studio"))
        try apply(#"{"delivered":true,"outcome":"handed","agent":"Release","rerouted":true,"receipt_expected":false}"#, rev: 5, to: reopened)
        XCTAssertEqual(try receiptStatus(thread(reopened)), .pickedUpBy("Release"))
        XCTAssertEqual(try receiptStatus(thread(ServerModelV2Store(fileURL: url))), .pickedUpBy("Release"))
        XCTAssertEqual(reopened.snapshot.orderedEntries(of: ExactText("item")).count, 1)
        let rows = ServerModelV2Projection.cachedState(reopened.snapshot, identity: identity).inboxView?.listItems
        XCTAssertEqual(rows?.map(\.kind), [.message], "Handoff changes do not manufacture an inbox reply row.")
    }

    func testFailedComposerSaveKeepsTheLatestTextAvailableForRetryInThisSession() throws {
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
                                       personID: ExactText("person"), deviceID: ExactText("device"))
        let context = ProfileContext(identity: identity, transportMode: .fixture)
        let persistence = MemoryPendingActionPersistence()
        let domain = try ClientRepository(context: context, persistence: persistence)
        let key = RequestKey(accountScope: identity.personID,
                             senderID: ExactText("sender"), messageID: ExactText("request"))
        let binding = ConversationBinding(request: key, revision: 1)
        try domain.applyConversation(ConversationEvent(sequence: 1, binding: binding,
            fact: .request(sessionHandle: ExactText("session"), payload: .null)), context: context)
        let model = try LivePresentationStore(localFixtureStore: domain, context: context)

        persistence.failNextCommit()
        XCTAssertFalse(model.updateConversation(for: key, revision: 1, text: "Latest unsent text"))
        XCTAssertEqual(model.unsavedConversationText(for: binding), "Latest unsent text")
        XCTAssertEqual(model.conversationDraft(for: key, revision: 1).text, ExactText(""))

        XCTAssertTrue(model.updateConversation(for: key, revision: 1, text: "Latest unsent text"))
        XCTAssertNil(model.unsavedConversationText(for: binding))
        XCTAssertEqual(model.conversationDraft(for: key, revision: 1).text,
                       ExactText("Latest unsent text"))
    }

    func testRejectedChatKeepsItsTextVisibleWithoutPublishingAnUnsentEditor() throws {
        let context = ProfileContext(identity: ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
            personID: ExactText("person"), deviceID: ExactText("device")), transportMode: .relay)
        let repository = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        let key = RequestKey(accountScope: context.identity.personID,
                             senderID: ExactText("sender"), messageID: ExactText("request"))
        let binding = ConversationBinding(request: key, revision: 1)
        try repository.applyConversation(ConversationEvent(sequence: 1, binding: binding,
            fact: .request(sessionHandle: ExactText("session"), payload: .null)), context: context)
        var thread = try XCTUnwrap(repository.conversationSnapshot(context: context).threads[key])
        let operation = UUID()
        thread.drafts[binding.revision] = ConversationDraft(binding: binding,
            text: ExactText("Retained rejected text"), disposition: .rejected(ExactText("closed")),
            operationID: operation)
        XCTAssertEqual(ConversationPendingSubmission.rows(in: thread).map(\.text),
                       [ExactText("Retained rejected text")])
        thread.drafts[binding.revision] = ConversationDraft(binding: binding, text: ExactText("Unsent edit"))
        XCTAssertTrue(ConversationPendingSubmission.rows(in: thread).isEmpty)
    }

    func testChatTextHasOneHomeAndRejectedEditRestoresTheComposer() throws {
        let context = ProfileContext(identity: ProfileIdentity(
            trustedRelayAuthority: ExactText("relay.example"), personID: ExactText("person"),
            deviceID: ExactText("device")), transportMode: .relay)
        let key = RequestKey(accountScope: context.identity.personID,
                             senderID: ExactText("sender"), messageID: ExactText("chat"))
        let binding = ConversationBinding(request: key, revision: 1)
        let domain = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        try domain.applyConversation(ConversationEvent(sequence: 1, binding: binding,
            fact: .request(sessionHandle: ExactText("session"), payload: .null)), context: context)
        try domain.saveConversationDraft(ConversationDraft(binding: binding,
            text: ExactText("Never discard this")), context: context)
        let model = try LivePresentationStore(store: domain, context: context)
        XCTAssertEqual(ConversationSubmittedText.composerText(for: model.conversationDraft(for: key, revision: 1)),
                       "Never discard this")
        let operation = try domain.prepareDiscussion(binding, context: context)
        let frame = Data("saved operation bytes".utf8)
        try domain.freezeDiscussionFrame(frame, binding: binding, operation: operation, context: context)
        try model.refreshFromDurableStore()
        XCTAssertEqual(ConversationSubmittedText.composerText(for: model.conversationDraft(for: key, revision: 1)), "")
        XCTAssertEqual(ConversationPendingSubmission.rows(in: try XCTUnwrap(model.conversation(for: key))).count, 1)
        try domain.markDiscussionOutcome(binding, operation: operation,
            rejection: ExactText("storage_unavailable"), context: context)
        XCTAssertEqual(try domain.prepareDiscussion(binding, context: context), operation,
                       "Retry must keep the original operation.")
        XCTAssertEqual(try domain.conversationSnapshot(context: context).threads[key]?.drafts[1]?.wireFrame, frame)
        try domain.markDiscussionOutcome(binding, operation: operation,
            rejection: ExactText("storage_unavailable"), context: context)
        try model.refreshFromDurableStore()
        XCTAssertEqual(ConversationSubmittedText.composerText(for: model.conversationDraft(for: key, revision: 1)), "")
        model.editRejectedDiscussion(for: key, revision: 1)
        let edited = model.conversationDraft(for: key, revision: 1)
        XCTAssertEqual(ConversationSubmittedText.composerText(for: edited), "Never discard this")
        XCTAssertNil(edited.operationID)
        XCTAssertNil(edited.wireFrame)
        XCTAssertTrue(ConversationPendingSubmission.rows(in: try XCTUnwrap(model.conversation(for: key))).isEmpty)
    }

    func testAcceptedDiscussionClearsOnlyTheSubmittedText() {
        XCTAssertEqual(ConversationSubmittedText.afterResult(
            accepted: true, submitted: "Sent", submittedEdit: 3,
            current: "Sent", currentEdit: 3), "")
        XCTAssertEqual(ConversationSubmittedText.afterResult(
            accepted: true, submitted: "Sent", submittedEdit: 3,
            current: "A later edit", currentEdit: 4), "A later edit")
        XCTAssertEqual(ConversationSubmittedText.afterResult(
            accepted: true, submitted: "Sent", submittedEdit: 3,
            current: "Sent", currentEdit: 5), "Sent",
            "Edits made after submission survive even if the text returns to its old value.")
        XCTAssertEqual(ConversationSubmittedText.afterResult(
            accepted: false, submitted: "Sent", submittedEdit: 3,
            current: "Sent", currentEdit: 3), "Sent")
        XCTAssertEqual(ConversationSubmittedText.afterResult(
            accepted: false, submitted: "Sent", submittedEdit: 3,
            current: "A later edit", currentEdit: 4), "A later edit")
    }

    func testTwoAckStatusUsesReportedStageAndRerouteFactsWithoutChangingLegacyOrAnswerCaptions() {
        let request = RequestKey(accountScope: ExactText("person"), senderID: ExactText("sender"),
                                 messageID: ExactText("request"))
        let binding = ConversationBinding(request: request, revision: 1)
        let chat = ConversationTurn(id: ExactText("person-turn"), binding: binding,
            author: .person, sessionHandle: ExactText("conversation-agent"), text: ExactText("Question"),
            kind: .discussion, deliveryAcks: true)
        let listening = ConversationAvailabilityObservation(state: .listening)
        let notListening = ConversationAvailabilityObservation(state: .notListening(lastDetachedAt: nil))
        let gone = ConversationAvailabilityObservation(state: .gone)
        func status(_ facts: ConversationTurnFacts,
                    availability: ConversationAvailabilityObservation? = nil,
                    hasReply: Bool = false, now: UInt64) -> ConversationSentChatStatusPresentation.Delivery {
            ConversationSentChatStatusPresentation.delivery(for: chat, facts: facts,
                availability: availability, hasReply: hasReply, conversationAgentName: "Studio",
                nowMilliseconds: now)
        }

        let unacknowledged = ConversationTurnFacts(acceptedAtMilliseconds: 40_000)
        XCTAssertEqual(status(unacknowledged, availability: listening, now: 159_999), .saved)
        XCTAssertEqual(status(unacknowledged, availability: listening, now: 160_000), .saved)
        XCTAssertEqual(status(unacknowledged, availability: listening, now: 9_000_000), .saved,
                       "An unreported ACK1 stays saved; elapsed time does not synthesize a stall.")
        XCTAssertEqual(status(unacknowledged, availability: notListening, now: 40_001), .waitingFor("Studio"))
        XCTAssertEqual(status(unacknowledged, availability: notListening, now: 9_000_000),
                       .waitingFor("Studio"),
                       "The first-stage caption comes from the latest Server availability, not age.")

        var waiting = unacknowledged
        waiting.deliveryAck1 = .listenerReceived(atMilliseconds: 40_000, ack2Expected: true,
            acknowledgerSystem: ExactText("Tightbeam"), acknowledgerAgent: nil)
        XCTAssertEqual(status(waiting, availability: notListening, now: 159_999), .receivedBy(nil))
        XCTAssertEqual(status(waiting, availability: notListening, now: 160_000), .receivedBy(nil),
                       "An ACK1-to-ACK2 wait stays quiet, even if availability is now not-listening.")
        XCTAssertEqual(status(waiting, availability: notListening, now: 9_000_000), .receivedBy(nil),
                       "A listener receipt remains distinct from agent pickup.")
        XCTAssertEqual(status(waiting, availability: gone, now: 160_000), .receivedBy(nil))

        var incapable = waiting
        incapable.deliveryAck1 = .listenerReceived(atMilliseconds: 40_000, ack2Expected: false,
            acknowledgerSystem: ExactText("Harklight Agent"), acknowledgerAgent: nil)
        XCTAssertEqual(status(incapable, availability: gone, now: 9_000_000), .receivedBy(nil),
                       "An explicit receipt proves only receipt on the agent device.")

        var handed = unacknowledged
        handed.deliveryAck2 = .handed(atMilliseconds: 50_000, rerouted: false,
            acknowledgerSystem: ExactText("Tightbeam"), acknowledgerAgent: ExactText("Release"))
        XCTAssertEqual(status(handed, availability: gone, now: 9_000_000), .pickedUpBy("Release"),
                       "rerouted is authoritative; the Client never compares agent names.")
        handed.deliveryAck2 = .handed(atMilliseconds: 50_000, rerouted: true,
            acknowledgerSystem: ExactText("Tightbeam"), acknowledgerAgent: ExactText("Release"))
        XCTAssertEqual(status(handed, availability: gone, now: 9_000_000), .pickedUpBy("Release"))
        handed.deliveryAck2 = .handed(atMilliseconds: 50_000, rerouted: true,
            acknowledgerSystem: ExactText("Tightbeam"), acknowledgerAgent: nil)
        XCTAssertEqual(status(handed, availability: listening, now: 9_000_000), .pickedUpBy(nil),
                       "A nameless handoff keeps a generic agent caption.")

        var notHanded = unacknowledged
        notHanded.deliveryAck2 = .notHanded(atMilliseconds: 50_000,
            reason: ExactText("Receiving system could not hand off the message."),
            acknowledgerSystem: ExactText("Harklight Agent"), acknowledgerAgent: nil)
        XCTAssertEqual(status(notHanded, availability: listening, now: 60_000),
                       .handoffFailed(nil))
        XCTAssertEqual(status(notHanded, availability: listening, now: 9_000_000),
                       .handoffFailed(nil),
                       "A reported negative ACK2 reason remains the source of the failure caption.")
        XCTAssertEqual(status(notHanded, availability: gone, now: 60_000), .handoffFailed(nil))
        notHanded.delivered = true
        XCTAssertEqual(status(notHanded, availability: gone, now: 60_000), .handoffFailed(nil),
                       "A device receipt does not erase the explicit failed handoff.")
        notHanded.delivered = false
        notHanded.actedBy = ExactText("action")
        XCTAssertEqual(status(notHanded, availability: listening, now: 60_000), .actedBy("action"))
        notHanded.actedBy = nil
        XCTAssertEqual(status(notHanded, availability: listening, hasReply: true, now: 60_000), .repliedBy(nil))

        let legacyTurn = ConversationTurn(id: chat.id, binding: binding, author: .person,
            sessionHandle: chat.sessionHandle, text: chat.text, kind: .discussion)
        XCTAssertEqual(ConversationSentChatStatusPresentation.delivery(for: legacyTurn,
            facts: unacknowledged, availability: listening, hasReply: false,
            conversationAgentName: "Studio", nowMilliseconds: 160_000), .saved,
            "An older Server keeps its current caption instead of showing a missing-ACK1 stall.")
        var markerlessButAcknowledged = unacknowledged
        markerlessButAcknowledged.deliveryAck1 = .listenerReceived(atMilliseconds: 155_000,
            ack2Expected: true, acknowledgerSystem: ExactText("Tightbeam"), acknowledgerAgent: nil)
        XCTAssertEqual(ConversationSentChatStatusPresentation.delivery(for: legacyTurn,
            facts: markerlessButAcknowledged, availability: listening, hasReply: false,
            conversationAgentName: "Studio", nowMilliseconds: 159_999), .receivedBy(nil),
            "An explicit ACK fact is usable even if a historical discussion lacks the marker.")
        let noComment = ConversationTurn(id: ExactText("no-comment"), binding: binding,
            author: .person, sessionHandle: chat.sessionHandle, text: ExactText("No comment"),
            kind: .terminal, deliveryAcks: true)
        XCTAssertEqual(ConversationSentChatStatusPresentation.delivery(for: noComment,
            facts: unacknowledged, availability: listening, hasReply: false,
            conversationAgentName: "Studio", nowMilliseconds: 160_000), .sent,
            "Answers and No comment keep the existing presentation regardless of ack facts.")
    }

    func testClosurePreservesUncertainDiscussionIdentityAndContent() throws {
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
            personID: ExactText("person"), deviceID: ExactText("device"))
        let context = ProfileContext(identity: identity, transportMode: .relay)
        let domain = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        let key = RequestKey(accountScope: identity.personID,
            senderID: ExactText("sender"), messageID: ExactText("uncertain"))
        let binding = ConversationBinding(request: key, revision: 1)
        try domain.applyConversation(ConversationEvent(sequence: 1, binding: binding,
            fact: .request(sessionHandle: ExactText("handle"), payload: .null)), context: context)
        try domain.saveConversationDraft(ConversationDraft(binding: binding,
            text: ExactText("Already submitted")), context: context)
        let operation = try domain.prepareDiscussion(binding, context: context)
        try domain.markDiscussionOutcome(binding, operation: operation, rejection: nil, context: context)
        let before = try XCTUnwrap(domain.conversationSnapshot(context: context).threads[key]?.drafts[1])
        try domain.applyConversation(ConversationEvent(sequence: 2, binding: binding,
            fact: .terminal(turn: ExactText("answer"), author: .server, state: .answered)),
            context: context)
        let model = try LivePresentationStore(store: domain, context: context)
        XCTAssertFalse(model.canEditDiscussionDraft(for: key))
        XCTAssertFalse(model.canSendDiscussion(for: key))
        XCTAssertEqual(model.conversationDraft(for: key, revision: 1), before,
                       "Closure cannot reclassify an earlier uncertain send or replace its operation.")
    }

    func testClosedRepositoryRejectsEditsBeforePresentationAdoption() throws {
        for terminal in [TerminalState.answered, .noComment] {
            let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
                personID: ExactText("person"), deviceID: ExactText("device"))
            let context = ProfileContext(identity: identity, transportMode: .relay)
            let domain = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
            let key = RequestKey(accountScope: identity.personID,
                senderID: ExactText("sender"), messageID: ExactText("request"))
            let binding = ConversationBinding(request: key, revision: 1)
            try domain.applyConversation(ConversationEvent(sequence: 1, binding: binding,
                fact: .request(sessionHandle: ExactText("handle"), payload: .null)), context: context)
            try domain.saveConversationDraft(ConversationDraft(binding: binding,
                text: ExactText("Original submitted text")), context: context)
            let operation = try domain.prepareDiscussion(binding, context: context)
            try domain.markDiscussionOutcome(binding, operation: operation,
                rejection: ExactText("storage_unavailable"), context: context)
            let before = try XCTUnwrap(domain.conversationSnapshot(context: context).threads[key]?.drafts[1])
            let directEdit = try LivePresentationStore(store: domain, context: context)
            let rejectedEdit = try LivePresentationStore(store: domain, context: context)
            try domain.applyConversation(ConversationEvent(sequence: 2, binding: binding,
                fact: .terminal(turn: ExactText("answer"), author: .server, state: terminal)),
                context: context)

            XCTAssertTrue(directEdit.canEditDiscussionDraft(for: key))
            XCTAssertTrue(rejectedEdit.canEditDiscussionDraft(for: key))
            rejectedEdit.editRejectedDiscussion(for: key, revision: 1)
            XCTAssertEqual(try domain.conversationSnapshot(context: context).threads[key]?.drafts[1], before)
            XCTAssertNotNil(rejectedEdit.conversationError(for: key, revision: 1))
            XCTAssertFalse(directEdit.updateConversation(for: key, revision: 1, text: "Stale edit"))
            XCTAssertEqual(try domain.conversationSnapshot(context: context).threads[key]?.drafts[1], before,
                           "Neither a stale editor nor Edit can clear the saved operation on a closed request.")
            XCTAssertNotNil(directEdit.conversationError(for: key, revision: 1))
        }
    }

    func testFailedTextWriteKeepsAttachmentReferencesForRetryAndDuplicateReplay() throws {
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
            personID: ExactText("person"), deviceID: ExactText("device"))
        let context = ProfileContext(identity: identity, transportMode: .relay)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let request = RequestKey(accountScope: identity.personID, senderID: ExactText("sender"), messageID: ExactText("legacy-inline"))
        let binding = ConversationBinding(request: request, revision: 1)
        let bytes = Data(repeating: 0xB4, count: 200_000)
        let digest = ExactText(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined())
        let inline = ConversationFile(id: ExactText("legacy-attachment"), name: ExactText("legacy-note.bin"),
            byteCount: UInt64(bytes.count), sha256: digest, content: .inline(bytes))
        let requestEvent = ConversationEvent(sequence: 1, binding: binding,
            fact: .request(sessionHandle: ExactText("session"), payload: .null))
        let turn = ConversationTurn(id: ExactText("legacy-turn"), binding: binding, author: .person,
            sessionHandle: ExactText("session"), text: ExactText("Retained exact bytes"), files: [inline])
        let turnEvent = ConversationEvent(sequence: 2, binding: binding, fact: .turn(turn))

        let backing = FilePendingActionPersistence(directoryURL: root.appendingPathComponent("State", isDirectory: true))
        let failingPersistence = FailOncePendingActionPersistence(backing: backing)
        let storage = try ConversationFileStorage(identity: identity, root: root.appendingPathComponent("Files", isDirectory: true))
        let store = try ClientRepository(context: context, persistence: failingPersistence,
            conversationFileReferences: storage)

        try store.applyConversation(requestEvent, context: context)
        try store.saveConversationDraft(ConversationDraft(binding: binding, text: ExactText("Before retry"), files: [inline]),
            context: context)
        try store.applyConversation(turnEvent, context: context)
        let beforeWrite = try XCTUnwrap(failingPersistence.load(identity: identity))

        let initiallyNormalized = try XCTUnwrap(store.conversationSnapshot(context: context).threads[request])
        let retainedTurnFile = try XCTUnwrap(initiallyNormalized.turns.first?.files.first)
        let retainedDraftFile = try XCTUnwrap(initiallyNormalized.drafts[1]?.files.first)
        guard case .localFile = retainedTurnFile.content, case .localFile = retainedDraftFile.content else {
            return XCTFail("Incoming files must be externalized before a text-only edit.")
        }
        XCTAssertEqual(retainedTurnFile.id, inline.id)
        XCTAssertEqual(retainedDraftFile.id, inline.id)

        failingPersistence.failNextCommit()
        XCTAssertThrowsError(try store.updateConversationDraftText(ExactText("Failed attempt"), for: binding, context: context)) { error in
            guard let storeError = error as? AttentionStoreError, case .persistence = storeError else {
                return XCTFail("Expected the injected durable-write failure; received \(error).")
            }
        }
        let recovered = try XCTUnwrap(store.conversationSnapshot(context: context).threads[request])
        XCTAssertEqual(recovered.drafts[1]?.text, ExactText("Before retry"), "The failed edit is not reported as saved.")
        XCTAssertEqual(recovered.turns.first?.files.first, retainedTurnFile)
        XCTAssertEqual(recovered.drafts[1]?.files.first, retainedDraftFile)
        let unchangedDiskBytes = try XCTUnwrap(failingPersistence.load(identity: identity))
        XCTAssertEqual(unchangedDiskBytes, beforeWrite, "A failed text write leaves the prior pending inputs intact.")

        let retried = try store.updateConversationDraftText(ExactText("Saved retry"), for: binding, context: context)
        XCTAssertEqual(retried.text, ExactText("Saved retry"))
        XCTAssertEqual(retried.binding, binding)
        XCTAssertEqual(retried.files, [retainedDraftFile])
        let retriedDiskBytes = try XCTUnwrap(failingPersistence.load(identity: identity))
        XCTAssertNil(retriedDiskBytes.range(of: bytes), "The successful retry persists references instead of inline payload bytes.")
        let retainedURL = try storage.fileURL(for: retainedTurnFile)
        XCTAssertEqual(try Data(contentsOf: retainedURL), bytes)

        let cursorBeforeDuplicate = try store.conversationSnapshot(context: context).cursor
        try store.applyConversation(turnEvent, context: context)
        let afterDuplicate = try XCTUnwrap(store.conversationSnapshot(context: context).threads[request])
        XCTAssertEqual(try store.conversationSnapshot(context: context).cursor, cursorBeforeDuplicate)
        XCTAssertEqual(afterDuplicate.turns.count, 1, "The original turn remains a single idempotently replayed fact.")
        XCTAssertEqual(afterDuplicate.turns.first?.id, turn.id)
        XCTAssertEqual(afterDuplicate.turns.first?.binding, binding)
        XCTAssertEqual(afterDuplicate.turns.first?.files.first, retainedTurnFile)
        let finalDiskBytes = try XCTUnwrap(failingPersistence.load(identity: identity))
        XCTAssertNil(finalDiskBytes.range(of: bytes), "Duplicate replay leaves the normalized persisted state unchanged.")
    }


    func testPendingDraftBuffersStayBoundToTheirRequestRevision() throws {
        let context = ProfileContext(identity: ProfileIdentity(trustedRelayAuthority: ExactText("fictional-relay"),
            personID: ExactText("draft-revision-person"), deviceID: ExactText("device")), transportMode: .relay)
        let domain = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        let key = RequestKey(accountScope: context.identity.personID,
                             senderID: ExactText("sender"), messageID: ExactText("draft-revision"))
        let first = try JSONValue.parse(Data(#"{"title":"First wording","answer_ui":{"schema":"attention-client.actions/1","actions":[{"id":"old","label":"Old choice","kind":"text"}]}}"#.utf8))
        let second = try JSONValue.parse(Data(#"{"title":"Revised wording","answer_ui":{"schema":"attention-client.actions/1","actions":[{"id":"new","label":"New choice","kind":"text"}]}}"#.utf8))
        try domain.apply(RelayEvent(sequence: 1,
            body: .delivery(StoredRequest(key: key, originalPayload: first), .message)), context: context)
        try domain.applyConversation(ConversationEvent(sequence: 1,
            binding: ConversationBinding(request: key, revision: 1),
            fact: .request(sessionHandle: ExactText("origin"), payload: first)), context: context)
        let live = try LivePresentationStore(store: domain, context: context)
        let port = AttentionDomainPort(store: domain)
        live.selectAction(ExactText("old"), input: nil, for: key, requestRevision: 1)
        live.stageCompatibilityText("Old-version draft", action: ExactText("old"),
                                    for: key, requestRevision: 1)
        try domain.applyConversation(ConversationEvent(sequence: 2,
            binding: ConversationBinding(request: key, revision: 2),
            fact: .request(sessionHandle: ExactText("origin"), payload: second)), context: context)

        // A newer revision may reach the store before the displayed projection
        // catches up. Text staged against that old display must not be saved.
        live.stageCompatibilityText("Late old-version text", action: ExactText("old"),
                                    for: key, requestRevision: 1)
        XCTAssertFalse(live.flushPendingDraft(for: key, requestRevision: 1))
        try live.refreshFromDurableStore()

        let historical = try XCTUnwrap(port.inspectAnswerDraft(context: port.context, request: key, revision: 1))
        let current = try XCTUnwrap(port.inspect(context: port.context, request: key, revision: 2).requests.first)
        XCTAssertEqual(historical.draft.compatibility.selectedActionID, ExactText("old"))
        XCTAssertNil(current.draft.compatibility.selectedActionID,
                     "Editing the version on screen must not apply its answer to the newer version.")
        XCTAssertNil(live.draft(for: key, revision: 2)?.compatibility.textByActionID[ExactText("old")],
                     "Text staged for the old request version must not appear under the revised message.")
        XCTAssertNil(live.draft(for: key, revision: 2)?.compatibility.textByActionID[ExactText("new")])
        XCTAssertNil(historical.selector,
                     "A new request version cannot issue an answer selector for the archived version.")
        XCTAssertTrue(try domain.snapshot(context: context).outbox.isEmpty)
    }

    func testHistoricalRequestReturnsUnavailableForRedactedRevision() throws {
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("fictional-relay"),
                                       personID: ExactText("historical-version-person"),
                                       deviceID: ExactText("device"))
        let context = ProfileContext(identity: identity, transportMode: .fixture)
        let domain = try ClientRepository(context: context,
                                             persistence: MemoryPendingActionPersistence())
        let key = RequestKey(accountScope: identity.personID,
                             senderID: ExactText("sender"), messageID: ExactText("historical-version"))
        let original = try JSONValue.parse(Data(#"{"title":"Original question","body":"Original wording"}"#.utf8))
        try domain.registerFixtureRequests([
            StoredRequest(key: key, originalPayload: original)
        ], context: context)
        try domain.applyConversation(ConversationEvent(sequence: 1,
            binding: ConversationBinding(request: key, revision: 1),
            fact: .request(sessionHandle: ExactText("origin"), payload: original)), context: context)
        let redacted = ConversationTurn(id: ExactText("2"),
            binding: ConversationBinding(request: key, revision: 2),
            author: .origin, sessionHandle: ExactText("origin"), text: ExactText(""),
            contentRedacted: true, kind: .revision)
        try domain.applyConversation(ConversationEvent(sequence: 2,
            binding: redacted.binding, fact: .redactedRevision(redacted)), context: context)

        let store = try LivePresentationStore(localFixtureStore: domain, context: context)
        XCTAssertNil(store.historicalRequest(for: key, revision: 2))
    }

    func testOverlappingAttachmentImportsKeepNewFilesAndHonorRemoval() async throws {
        let library = SampleLibrary()
        library.populate()
        let response = try XCTUnwrap(library.responses["sample-information-0"])
        let store = response.viewModel
        let key = response.key
        let revision = try XCTUnwrap(store.conversation(for: key)).currentRevision
        let generation = store.conversationImportGeneration(for: key, revision: revision)
        response.attachments = ["Removed.txt"]

        func retainedFile(_ name: String) -> ConversationFile {
            let bytes = Data(name.utf8)
            let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            return ConversationFile(id: ExactText(name), name: ExactText(name), byteCount: UInt64(bytes.count),
                                    sha256: ExactText(digest), content: .inline(bytes))
        }

        let firstSaved = await store.appendImportedConversationFile(for: key, revision: revision, generation: generation) {
            XCTAssertTrue(store.updateConversation(for: key, revision: revision, files: []))
            let secondSaved = await store.appendImportedConversationFile(for: key, revision: revision, generation: generation) {
                retainedFile("Second.txt")
            }
            XCTAssertTrue(secondSaved)
            return retainedFile("First.txt")
        }
        XCTAssertTrue(firstSaved)
        XCTAssertEqual(response.attachments, ["Second.txt", "First.txt"])

        let staleSaved = await store.appendImportedConversationFile(for: key, revision: revision, generation: generation) {
            response.sendLocalChat()
            return retainedFile("Stale.txt")
        }
        XCTAssertFalse(staleSaved)
        XCTAssertTrue(response.attachments.isEmpty)
    }

    func testRetainedOriginalSurvivesPickerReplacementAndMissingCopyRemainsUnavailable() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay"), personID: ExactText("person"), deviceID: ExactText("device"))
        let storage = try ConversationFileStorage(identity: identity, root: root)
        let source = root.appendingPathComponent("larger-than-inline.bin")
        let bytes = Data(repeating: 231, count: 3 * 1_048_576 + 17)
        try bytes.write(to: source)
        let file = try storage.retain(source)
        try Data("Replacement picker contents".utf8).write(to: source)
        let copy = try storage.fileURL(for: file)
        XCTAssertEqual(try Data(contentsOf: copy), bytes)
        try FileManager.default.removeItem(at: source)
        XCTAssertEqual(try Data(contentsOf: copy), bytes)
        XCTAssertEqual(file.byteCount, UInt64(bytes.count))
        XCTAssertEqual(file.sha256.rawValue, SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined())
        XCTAssertEqual(try storage.cachedPreview(for: file), copy)
        XCTAssertEqual(try storage.cachedPreview(for: file), copy)
        try FileManager.default.removeItem(at: copy)
        XCTAssertThrowsError(try storage.cachedPreview(for: file))
        let other = try ConversationFileStorage(identity: ProfileIdentity(trustedRelayAuthority: identity.trustedRelayAuthority,
            personID: ExactText("other-person"), deviceID: identity.deviceID), root: root)
        XCTAssertNotEqual(other.directory, storage.directory)
    }

    func testInlineRetentionAndPreviewPreserveReportedMetadataAndOriginalBytes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = try ConversationFileStorage(identity: ProfileIdentity(trustedRelayAuthority: ExactText("relay"),
            personID: ExactText("inline-person"), deviceID: ExactText("device")), root: root)
        let bytes = Data([0, 255, 2])
        let file = ConversationFile(id: ExactText("note"), name: ExactText("note.bin"), byteCount: 99,
            sha256: ExactText(String(repeating: "a", count: 64)), content: .inline(bytes))
        let retained = try storage.retainInlineContent(of: file)
        XCTAssertEqual(retained.id, file.id)
        XCTAssertEqual(retained.name, file.name)
        XCTAssertEqual(retained.byteCount, file.byteCount)
        XCTAssertEqual(retained.sha256, file.sha256)
        let url = try XCTUnwrap(storage.cachedPreview(for: retained))
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        XCTAssertEqual(try storage.cachedPreview(for: retained), url)
        let inlinePreview = try XCTUnwrap(storage.cachedPreview(for: file))
        XCTAssertEqual(try Data(contentsOf: inlinePreview), bytes)
        let malformed = ConversationFile(id: file.id, name: file.name, byteCount: file.byteCount,
            sha256: ExactText("not-a-digest"), content: .inline(bytes))
        XCTAssertThrowsError(try storage.retainInlineContent(of: malformed))
        XCTAssertThrowsError(try storage.cachedPreview(for: malformed))
    }
    func testInlinePreviewRetainsExactBytesAndAccountRemovalLeavesAnotherAccountUntouched() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let firstIdentity = ProfileIdentity(trustedRelayAuthority: ExactText("relay"), personID: ExactText("first"), deviceID: ExactText("device"))
        let secondIdentity = ProfileIdentity(trustedRelayAuthority: ExactText("relay"), personID: ExactText("second"), deviceID: ExactText("device"))
        let first = try ConversationFileStorage(identity: firstIdentity, root: root)
        let second = try ConversationFileStorage(identity: secondIdentity, root: root)
        let bytes = Data("Exact original file text\n".utf8)
        let digest = ExactText(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined())
        let file = ConversationFile(id: ExactText("note"), name: ExactText("note.txt"), byteCount: UInt64(bytes.count), sha256: digest, content: .inline(bytes))
        let firstURL = try XCTUnwrap(first.cachedPreview(for: file))
        let secondURL = try XCTUnwrap(second.cachedPreview(for: file))
        XCTAssertEqual(firstURL.lastPathComponent, "note.txt")
        XCTAssertEqual(try Data(contentsOf: firstURL), bytes)
        XCTAssertEqual(try first.cachedPreview(for: file), firstURL)
        try first.removeAccountFiles()
        XCTAssertFalse(FileManager.default.fileExists(atPath: firstURL.path))
        XCTAssertEqual(try Data(contentsOf: secondURL), bytes)
    }

    func testRetainedCopiesKeepTheirBasenameAndOlderCopyReferencesRemainReadable() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay"), personID: ExactText("person"), deviceID: ExactText("device"))
        let storage = try ConversationFileStorage(identity: identity, root: root)
        let source = root.appendingPathComponent("original.txt")
        let bytes = Data("Original picker bytes".utf8)
        try bytes.write(to: source)
        let retained = try storage.retain(source)
        let retainedURL = try XCTUnwrap(storage.cachedPreview(for: retained))
        XCTAssertEqual(retainedURL.lastPathComponent, "original.txt")
        let olderURL = storage.directory.appendingPathComponent("older-copy")
        try bytes.write(to: olderURL)
        let older = ConversationFile(id: ExactText("older"), name: ExactText("original.txt"), byteCount: retained.byteCount,
            sha256: retained.sha256, content: .localFile(ExactText("older-copy")))
        XCTAssertEqual(try storage.cachedPreview(for: older), olderURL)
        XCTAssertEqual(try Data(contentsOf: olderURL), bytes)
    }

    func testOpeningAMessageDuringCatchUpDoesNotQueueSeen() throws {
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
            personID: ExactText("person"), deviceID: ExactText("device"))
        let context = ProfileContext(identity: identity, transportMode: .relay)
        let key = RequestKey(accountScope: identity.personID,
            senderID: ExactText("sender"), messageID: ExactText("request"))
        let payload = try JSONValue.parse(Data(#"{"title":"A message"}"#.utf8))
        let previous = try ClientRepository(context: context,
            persistence: MemoryPendingActionPersistence())
        try previous.apply(RelayEvent(sequence: 1, body: .delivery(
            StoredRequest(key: key, originalPayload: payload), .message),
            conversation: RelayConversationMetadata(revision: 1,
                sessionHandle: ExactText("session"))), context: context)
        let saved = try previous.snapshot(context: context)
        // A cold launch from the saved cache whose current inbox does not yet
        // include this request: catch-up has not confirmed it.
        let domain = try ClientRepository(context: context,
            persistence: MemoryPendingActionPersistence())
        try domain.restoreCachedServerState(CachedAttentionServerState(identity: context.identity,
            requests: saved.requests, remoteStates: [:], cursor: 1, conversationCursor: 0,
            conversations: [:], inboxView: nil, currentRequestKeys: []), context: context)
        let model = try LivePresentationStore(store: domain, context: context)
        XCTAssertNotNil(model.request(for: key))
        XCTAssertFalse(model.canUseCurrentServerState(for: key),
                       "The inbox has not caught up with the server yet.")

        model.navigateMessage(from: nil, to: key)
        XCTAssertTrue(try domain.snapshot(context: context).pendingMessageOpens.isEmpty)
    }
}

private final class FailOncePendingActionPersistence: PendingActionPersistence, @unchecked Sendable {
    private let backing: FilePendingActionPersistence
    private let lock = NSLock()
    private var failNextWrite = false

    init(backing: FilePendingActionPersistence) {
        self.backing = backing
    }

    func failNextCommit() {
        lock.lock()
        failNextWrite = true
        lock.unlock()
    }

    func load(identity: ProfileIdentity) throws -> Data? {
        try backing.load(identity: identity)
    }

    func commit(_ data: Data, identity: ProfileIdentity) throws {
        lock.lock()
        let shouldFail = failNextWrite
        failNextWrite = false
        lock.unlock()
        if shouldFail {
            throw AttentionStoreError.persistence("Injected pre-replacement test write failure.")
        }
        try backing.commit(data, identity: identity)
    }
}


extension ConversationPresentationTests {
    func testV2RankedReplyWithoutFreeOrderGroupLoadsAndOpensAtTheFirstUnread() throws {
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
            personID: ExactText("person"), deviceID: ExactText("device"))
        let chat = #"{"started":true,"read_position":"r1","last_origin_reply":"r3","unread_replies":2,"reply_group":null,"reply_rank_key":"a5"}"#
        let item = #"{"item_id":"v2","rev":1,"sender":"agent-app","request_revision":1,"message":{"title":"Q"},"files":[],"seen":true,"chat":\#(chat),"rank":{"key":"b","section":"current"},"created_at_ms":1}"#
        var model = ServerModelV2()
        _ = model.putForTesting(try APIItem(json: JSONValue.parse(Data(item.utf8))))
        XCTAssertEqual(model.itemsNeedingEntries, [ExactText("v2")])
        for (id, position, text) in [("r1", 1, "first"), ("r2", 2, "second"), ("r3", 3, "third")] {
            let entry = #"{"entry_id":"\#(id)","item_id":"v2","rev":\#(position + 1),"position":\#(position),"kind":"reply","author":"origin","request_revision":1,"text":"\#(text)"}"#
            _ = model.putForTesting(try APIEntry(json: JSONValue.parse(Data(entry.utf8))))
        }
        let cached = ServerModelV2Projection.cachedState(model, identity: identity)
        XCTAssertTrue(model.itemsNeedingEntries.isEmpty)
        XCTAssertNil(cached.inboxView?.freeOrderVersion)
        XCTAssertEqual(cached.inboxView?.listItems?.map(\.kind), [.reply, .message])
        let reference = try XCTUnwrap(cached.inboxView?.listItems?.first { $0.kind == .reply })
        let thread = try XCTUnwrap(cached.conversations[reference.key])
        let row = try XCTUnwrap(ReplyItemNormalRowProjection.resolve(reference, in: thread))
        XCTAssertEqual(row.quotedReply.text, ExactText("third"))
        XCTAssertEqual(row.openTargetTurnID, ExactText("r2"))
    }
}

extension ConversationPresentationTests {
    func testV2ProcessNoticeKeepsSavedEntriesWithoutOfferingNewChatWrites() throws {
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
            personID: ExactText("person"), deviceID: ExactText("device"))
        let context = ProfileContext(identity: identity, transportMode: .relay)
        let domain = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        let process = #","sender_kind":"process","display_name":"Maintenance monitor""#
        let readOnlyShared = #","shared":{"shared_id":"shared","chat_writable":false,"can_answer":true,"members":[],"answers":[]}"#
        let scenarios: [(id: String, senderKind: String, availability: String, shared: String,
                         isProcess: Bool, writable: Bool)] = [
            ("process", process, #","available":false"#, "", true, false),
            ("process-empty", process, #","available":false"#, "", true, false),
            ("process-shared", process, #","available":false"#, readOnlyShared, true, false),
            ("agent", #","sender_kind":"agent""#, #","available":true"#, "", false, true),
            ("legacy", "", #","available":true"#, "", false, true),
            ("legacy-shared", "", #","available":true"#, readOnlyShared, false, false),
            ("sessionless", "", #","available":false"#, "", false, false),
            ("incomplete", "", "", "", false, false),
        ]
        // A saved reply is what a read of the item's entries returns; an unread
        // item's feed entries aren't kept, so load the page as the app would.
        let model = ServerModelV2Store(fileURL: nil)
        for (index, scenario) in scenarios.enumerated() {
            let itemJSON = #"{"item_id":"\#(scenario.id)","rev":1,"sender":"same-opaque-sender","request_revision":1,"message":{"title":"Notice"\#(scenario.senderKind)},"files":[],"seen":false,"chat":{"started":true\#(scenario.availability)},"rank":{"key":"\#(scenario.id)","section":"current"}\#(scenario.shared)}"#
            try model.apply([.init(rev: UInt64(index + 1), kind: "item", data: Data(itemJSON.utf8))],
                            cursor: UInt64(index + 1))
        }
        let entryJSON = #"{"entry_id":"saved","item_id":"process","rev":20,"position":2,"kind":"reply","author":"origin","request_revision":1,"text":"Retained reply"}"#
        let pageJSON = #"{"rev":20,"entries":["# + entryJSON + #"],"older":false}"#
        try model.apply(APIEntriesPage(json: JSONValue.parse(Data(pageJSON.utf8))), of: ExactText("process"))
        try domain.restoreCachedServerState(ServerModelV2Projection.cachedState(model.snapshot, identity: identity),
                                            context: context)
        let presentation = try LivePresentationStore(store: domain, context: context)
        for scenario in scenarios {
            let key = RequestKey(accountScope: identity.personID, senderID: ExactText("same-opaque-sender"),
                                 messageID: ExactText(scenario.id))
            let request = try XCTUnwrap(presentation.request(for: key))
            XCTAssertEqual(request.isProcessNotice, scenario.isProcess, scenario.id)
            XCTAssertEqual(presentation.canEditDiscussionDraft(for: key), scenario.writable, scenario.id)
            let thread = try XCTUnwrap(presentation.conversation(for: key))
            XCTAssertEqual(thread.hasSavedDiscussion, scenario.id == "process", scenario.id)
            if scenario.isProcess {
                XCTAssertEqual(request.senderDisplayName, ExactText("Maintenance monitor"))
                if scenario.id == "process" {
                    XCTAssertEqual(thread.turns.map(\.text), [ExactText("Retained reply")])
                }
                if scenario.id == "process-shared" {
                    XCTAssertEqual(thread.shared?.chatWritable, false)
                    XCTAssertEqual(thread.shared?.canAnswer, true)
                }
                let binding = ConversationBinding(request: key, revision: 1)
                try domain.saveConversationDraft(ConversationDraft(binding: binding, text: ExactText("draft")),
                                                 context: context)
                XCTAssertThrowsError(try domain.queueChatMessage(binding, context: context))
            }
        }
    }
}

extension ConversationPresentationTests {
    /// #384 review B-7: a refused queued message's row acts on that message
    /// by its id, never on the composer.
    func testV2PendingRowEditActsOnTheQueuedMessageNotTheComposer() throws {
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
            personID: ExactText("person"), deviceID: ExactText("device"))
        let context = ProfileContext(identity: identity, transportMode: .relay)
        let domain = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        let item = #"{"item_id":"v2","rev":1,"sender":"agent-app","request_revision":1,"message":{"title":"Q"},"files":[],"seen":false,"chat":{"available":true,"started":true},"rank":{"key":"a","section":"current"}}"#
        var model = ServerModelV2()
        _ = model.putForTesting(try APIItem(json: JSONValue.parse(Data(item.utf8))))
        try domain.restoreCachedServerState(ServerModelV2Projection.cachedState(model, identity: identity),
                                            context: context)
        let presentation = try LivePresentationStore(store: domain, context: context)
        let key = RequestKey(accountScope: identity.personID, senderID: ExactText("agent-app"),
                             messageID: ExactText("v2"))
        let binding = ConversationBinding(request: key, revision: 1)
        XCTAssertTrue(presentation.updateConversation(for: key, revision: 1, text: "first", files: []))
        let operation = try XCTUnwrap(domain.queueChatMessage(binding, context: context).operationID)
        try domain.recordQueuedChatMessage(operation, in: key, disposition: .rejected(ExactText("unavailable")),
                                           context: context)
        try presentation.refreshFromDurableStore()
        XCTAssertTrue(presentation.updateConversation(for: key, revision: 1, text: "typing", files: []))

        let thread = try XCTUnwrap(presentation.conversation(for: key))
        let row = try XCTUnwrap(ConversationPendingSubmission.rows(in: thread).first)
        XCTAssertTrue(row.isQueued)
        XCTAssertEqual(row.id, operation, "The row is the queued message, by its operation id.")

        presentation.editQueuedChatMessage(row.id, for: key)
        let edited = try XCTUnwrap(presentation.conversation(for: key))
        XCTAssertEqual(edited.drafts[1]?.text, ExactText("first\n\ntyping"), "Nothing typed is lost.")
        XCTAssertTrue(ConversationPendingSubmission.rows(in: edited).isEmpty)
    }
}

extension ConversationPresentationTests {
    func testIdenticalQueuedMessagesReconcileOnlyByOperationOrExactPostEntryAndSurviveRestart() throws {
        for hasOperationField in [false, true] {
            let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
                personID: ExactText("person"), deviceID: ExactText("device"))
            let context = ProfileContext(identity: identity, transportMode: .relay)
            let persistence = MemoryPendingActionPersistence()
            let domain = try ClientRepository(context: context, persistence: persistence)
            let item = #"{"item_id":"v2","rev":1,"sender":"agent-app","request_revision":1,"message":{"title":"Q"},"files":[],"seen":false,"chat":{"available":true,"started":true},"rank":{"key":"a","section":"current"}}"#
            let model = ServerModelV2Store(fileURL: nil)
            try model.apply([.init(rev: 1, kind: "item", data: Data(item.utf8))], cursor: 1)
            // Opening Chat reads its entries before accepting subsequent feed entries.
            try model.apply(APIEntriesPage(json: JSONValue.parse(Data(#"{"rev":1,"entries":[],"older":false}"#.utf8))),
                            of: ExactText("v2"))
            func publish(to repository: ClientRepository) throws {
                try repository.restoreCachedServerState(ServerModelV2Projection.cachedState(model.snapshot, identity: identity), context: context)
            }
            try publish(to: domain)
            let store = try LivePresentationStore(store: domain, context: context)
            let key = RequestKey(accountScope: identity.personID, senderID: ExactText("agent-app"), messageID: ExactText("v2"))
            let binding = ConversationBinding(request: key, revision: 1)
            let original = ConversationFile(id: ExactText("retained-image"), name: ExactText("photo.png"),
                byteCount: 99, sha256: ExactText(String(repeating: "a", count: 64)),
                content: .localFile(ExactText("retained/photo.png")))
            var sent: [ConversationDraft] = []
            for _ in 0..<2 {
                XCTAssertTrue(store.updateConversation(for: key, revision: 1, text: "identical", files: [original]))
                sent.append(try domain.queueChatMessage(binding, context: context))
                try store.refreshFromDurableStore()
            }
            let first = try XCTUnwrap(sent[0].operationID)
            let second = try XCTUnwrap(sent[1].operationID)
            XCTAssertNotEqual(first, second)
            func entry(_ id: String, operation: UUID, position: Int, otherPerson: Bool = false) throws -> JSONValue {
                var wire: [String: Any] = ["entry_id": id, "item_id": "v2", "rev": position + 1,
                    "position": position, "kind": "reply", "author": "person", "request_revision": 1,
                    "text": "identical", "at_ms": 123456]
                if hasOperationField { wire["client_operation_id"] = operation.uuidString.lowercased() }
                if otherPerson { wire["speaker"] = ["kind": "person", "id": "other-person", "display_name": "Other"] }
                let json = try JSONValue.parse(JSONSerialization.data(withJSONObject: wire))
                let decoded = try APIEntry(json: json)
                XCTAssertEqual(try JSONDecoder().decode(APIEntry.self, from: JSONEncoder().encode(decoded)), decoded)
                return json
            }
            func feed(_ value: JSONValue) throws {
                let rev = try APIEntry(json: value).rev
                try model.apply([.init(rev: rev, kind: "entry", data: Data(value.jsonString.utf8))], cursor: rev)
            }
            // Another person's equal text is never one of this account's sends.
            try feed(try entry("other", operation: first, position: 1, otherPerson: true))
            try publish(to: domain)
            XCTAssertEqual(try domain.queuedChatMessages(context: context).count, 2)
            // Deliver the second operation's echo before either POST result.
            try feed(try entry("second", operation: second, position: 2))
            try publish(to: domain)
            let beforePost = try domain.queuedChatMessages(context: context).compactMap(\.operationID)
            XCTAssertEqual(beforePost, hasOperationField ? [first] : [first, second],
                "An older payload cannot join a provisional message by equal text or time.")
            try domain.recordQueuedChatMessage(second, in: key,
                disposition: .acceptedPendingReplay(operation: second, turn: ExactText("second")), context: context)
            try publish(to: domain)
            XCTAssertEqual(try domain.queuedChatMessages(context: context).compactMap(\.operationID), [first])
            // The first POST result precedes its echo; it keeps the original card.
            try domain.recordQueuedChatMessage(first, in: key,
                disposition: .acceptedPendingReplay(operation: first, turn: ExactText("first")), context: context)
            try feed(try entry("first", operation: first, position: 3))
            try publish(to: domain)
            XCTAssertTrue(try domain.queuedChatMessages(context: context).isEmpty)
            let restarted = try ClientRepository(context: context, persistence: persistence)
            try publish(to: restarted)
            let thread = try XCTUnwrap(restarted.conversationSnapshot(context: context).threads[key])
            XCTAssertEqual(thread.localSubmissions?[ExactText("first")],
                ConversationLocalSubmission(operationID: first, submittedAt: sent[0].submittedAt, originalFiles: [original]))
            XCTAssertEqual(thread.localSubmissions?[ExactText("second")],
                ConversationLocalSubmission(operationID: second, submittedAt: sent[1].submittedAt, originalFiles: [original]))
            XCTAssertNil(thread.localSubmissions?[ExactText("other")])
            XCTAssertEqual(thread.turns.count, 3)
        }
    }
}
