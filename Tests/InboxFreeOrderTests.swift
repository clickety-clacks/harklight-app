import AttentionDomain
import Foundation
import HarklightNativeRelay
import XCTest
@testable import Harklight

final class InboxFreeOrderTests: XCTestCase {
    @MainActor
    func testListModelUpdatesLocalReplySearchAndRemovesReadReplies() {
        let parent = RequestKey(accountScope: ExactText("account"), senderID: ExactText("sender"),
                                messageID: ExactText("message"))
        let row = InboxRequestRow(key: parent, title: "Message", sender: "Sender", status: "")
        let reply = ReplyItemEntry(parent: parent,
            unseenReplies: [.init(turnID: ExactText("reply"), conversationSequence: 10, text: "Needle")],
            receivedAt: Date(timeIntervalSince1970: 100))
        let model = InboxListModel()
        func project(_ key: InboxListModel.ListKey, readThrough: UInt64? = nil) -> InboxListProjected {
            model.projected(rows: [.request(row)], key: key, rowForReply: { _ in nil },
                            locallyReadThrough: { _ in readThrough }, replyReceiptDate: { _ in nil })
        }
        let unseen = project(modelListKey(build: 1, search: "Needle", replies: [reply]))
        XCTAssertEqual(unseen.localReplies.map(\.parent), [parent])
        XCTAssertEqual(rowIDs(unseen.entries), [.reply(parent)])
        XCTAssertTrue(project(modelListKey(build: 1, search: "absent", replies: [reply])).entries.isEmpty)
        XCTAssertTrue(project(modelListKey(build: 1, search: "Needle", replies: [])).entries.isEmpty)
        XCTAssertTrue(project(modelListKey(build: 2, search: "Needle", replies: [reply]), readThrough: 10).entries.isEmpty)
        // Without a build token, each call must read the current conversation state.
        XCTAssertEqual(rowIDs(project(modelListKey(build: nil, search: "Needle", replies: [reply])).entries), [.reply(parent)])
        XCTAssertTrue(project(modelListKey(build: nil, search: "Needle", replies: [reply]), readThrough: 10).entries.isEmpty)
    }

    @MainActor
    func testListModelUsesNewServerReplyOwnershipWithoutDuplicatingLocalReply() {
        let parent = RequestKey(accountScope: ExactText("account"), senderID: ExactText("sender"),
                                messageID: ExactText("message"))
        let row = InboxRequestRow(key: parent, title: "Message", sender: "Sender", status: "")
        let reply = ReplyItemEntry(parent: parent,
            unseenReplies: [.init(turnID: ExactText("reply"), conversationSequence: 10, text: "Reply")],
            receivedAt: Date(timeIntervalSince1970: 100))
        let model = InboxListModel()
        func project(_ server: [InboxViewListItem]?) -> InboxListProjected {
            model.projected(rows: [.request(row)], key: modelListKey(build: 1, server: server, replies: [reply]),
                            rowForReply: { _ in nil }, locallyReadThrough: { _ in nil }, replyReceiptDate: { _ in nil })
        }
        XCTAssertEqual(project(nil).localReplies.count, 1)
        let result = project([reply.reference])
        XCTAssertTrue(result.localReplies.isEmpty)
        XCTAssertEqual(rowIDs(result.entries).filter { $0 == .reply(parent) }.count, 1)
    }

    private func modelListKey(build: UInt64?, search: String = "", server: [InboxViewListItem]? = nil,
                              version: Int? = nil, replies: [ReplyItemEntry] = []) -> InboxListModel.ListKey {
        .init(rowsBuild: build, tab: .inbox, search: search, activeFYIsOnly: false, hasFYIInboxRow: false,
              order: .priority, serverItems: server, freeOrderVersion: version,
              replyEntries: replies, progressEnabled: true)
    }

    private static func reopenWithServerCache(_ source: ClientRepository, context: ProfileContext,
                                       persistence: MemoryPendingActionPersistence) async throws -> ClientRepository {
        let inbox = try source.snapshot(context: context)
        let conversations = try source.conversationSnapshot(context: context)
        let serverThreads = conversations.threads.mapValues { original in
            var thread = original
            thread.drafts.removeAll()
            thread.answerDrafts = nil
            thread.uploadGroups = nil
            thread.uploadCleanups = nil
            thread.queuedMessages = nil
            if conversations.chatReadPositionSupport == true {
                thread.accountReadThroughConversationSequence =
                    conversations.chatReadPositions?[thread.request] ?? 0
            }
            return thread
        }
        let restored = try ClientRepository(context: context, persistence: persistence)
        try restored.restoreCachedServerState(CachedAttentionServerState(
            identity: context.identity, requests: inbox.requests, remoteStates: inbox.remoteStates,
            cursor: inbox.cursor, conversationCursor: conversations.cursor, conversations: serverThreads,
            inboxView: inbox.inboxView, currentRequestKeys: inbox.inboxCurrentKeys,
            chatReadPositions: conversations.chatReadPositions, pendingRelayOverlays: inbox.pendingRelayOverlays,
            inboxReferences: inbox.inboxReferences, conversationEvents: conversations.heldEvents,
            priorityLevels: inbox.priorityLevels.confirmedLevels), context: context)
        return restored
    }
    private let context = ProfileContext(identity: ProfileIdentity(
        trustedRelayAuthority: ExactText("relay.example"),
        personID: ExactText("reader"), deviceID: ExactText("device")), transportMode: .relay)

    private func reference(_ id: String, kind: String = "message",
                           state: String = "active", group: String = "common") -> [String: Any] {
        var result: [String: Any] = [
            "kind": kind, "sender_id": "agent", "message_id": id,
            "free_section": ["state": state, "group": group]
        ]
        if kind == "reply" {
            result["conversation_seq"] = 900
            result["open_at_conversation_seq"] = 900
            result["unseen_count"] = state == "active" ? 1 : 0
        }
        return result
    }

    private func decode(_ items: [[String: Any]]?, version: Any? = 1,
                        revision: String = "view-1") throws -> InboxView {
        let references = items?.compactMap { item -> InboxViewListItem? in
            guard let id = item["message_id"] as? String, let sender = item["sender_id"] as? String,
                  let kind = (item["kind"] as? String).flatMap(InboxViewListItemKind.init(rawValue:)) else {
                return nil
            }
            let section = item["free_section"] as? [String: Any]
            let placement: InboxFreeSection?
            if let state = (section?["state"] as? String).flatMap(InboxFreeSection.State.init(rawValue:)),
               let group = (section?["group"] as? String).flatMap(InboxFreeSection.Group.init(rawValue:)) {
                placement = InboxFreeSection(state: state, group: group)
            } else {
                placement = nil
            }
            return InboxViewListItem(kind: kind, key: RequestKey(accountScope: context.identity.personID,
                senderID: ExactText(sender), messageID: ExactText(id)),
                conversationSequence: (item["conversation_seq"] as? Int).flatMap(UInt64.init(exactly:)),
                openAtConversationSequence: (item["open_at_conversation_seq"] as? Int).flatMap(UInt64.init(exactly:)),
                unseenCount: item["unseen_count"] as? Int, freeSection: placement)
        }
        // These fixtures stand in for a complete projection. If a reference
        // was dropped, the partial list must lose its ordering authority.
        let complete = references?.count == items?.count
        return InboxView(revision: ExactText(revision), entries: [], listItems: complete ? references : nil,
                         freeOrderVersion: complete ? version as? Int : nil)
    }

    private func supported(_ view: InboxView) -> Bool {
        InboxFreeOrder.isSupported(version: view.freeOrderVersion, items: view.listItems)
    }

    @MainActor
    private func rows(for view: InboxView) -> [InboxItem] {
        (view.listItems ?? []).filter { $0.kind == .message }.map { item in
            .request(InboxRequestRow(key: item.key, title: item.key.messageID.rawValue,
                sender: "Assistant", status: "", isResolved: item.freeSection?.state == .history,
                hasUserAction: item.freeSection?.state == .history))
        }
    }

    private func rowIDs(_ entries: [InboxNormalListDisplayEntry]) -> [InboxNormalListDisplayEntry.ID] {
        entries.compactMap { if case .heading = $0 { return nil }; return $0.id }
    }

    @MainActor
    func testPostedUsesAuthoredDatesWhenAnOlderSavedInboxIsReopenedOffline() async throws {
        let older = RequestKey(accountScope: context.identity.personID,
            senderID: ExactText("agent"), messageID: ExactText("saved-older"))
        let newer = RequestKey(accountScope: context.identity.personID,
            senderID: ExactText("agent"), messageID: ExactText("saved-newer"))
        let storedView = InboxView(revision: ExactText("saved"),
            entries: [.init(key: older, priority: .high), .init(key: newer, priority: .normal)],
            listItems: [.init(kind: .message, key: older), .init(kind: .message, key: newer)])
        let savedData = try JSONEncoder().encode(storedView)
        XCTAssertFalse(String(decoding: savedData, as: UTF8.self).contains("itemCreatedAtMilliseconds"))
        let savedView = try JSONDecoder().decode(InboxView.self, from: savedData)
        let model = ServerModelV2Store(fileURL: nil)
        let items = try [older, newer].enumerated().map { index, key in
            try APIItem(json: JSONValue.parse(Data(#"""
            {"item_id":"\#(key.messageID.rawValue)","rev":1,"sender":"agent","request_revision":1,
             "message":{"title":"Saved message","created_at":\#((index + 1) * 1000)},
             "files":[],"seen":false,"chat":{"started":false},"rank":{"key":"\#(index)","section":"current"}}
            """#.utf8)))
        }
        try model.rebaseline(items: items, counts: APICounts(unresolved: 2), position: 1)
        let cached = ServerModelV2Projection.cachedState(model.snapshot, identity: context.identity)
        let initial = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        try initial.restoreCachedServerState(CachedAttentionServerState(identity: context.identity,
            requests: cached.requests, remoteStates: cached.remoteStates, cursor: 1, conversationCursor: 0,
            conversations: cached.conversations, inboxView: savedView,
            currentRequestKeys: cached.currentRequestKeys), context: context)
        let reopened = try await Self.reopenWithServerCache(initial, context: context,
            persistence: MemoryPendingActionPersistence())
        let presentation = try LivePresentationStore(disconnectedStore: reopened, context: context)
        let rows = presentation.inboxRows.map(InboxItem.request)
        let refs = try XCTUnwrap(presentation.presentation.inboxViewListItems)
        let priority = InboxNormalListProjection.entries(rows: rows, serverItems: refs, in: .inbox, search: "")
        let posted = InboxNormalListProjection.entries(rows: rows, serverItems: refs, in: .inbox, search: "", order: .posted)
        XCTAssertEqual(priority.map(\.id), [.message(.request(older)), .message(.request(newer))])
        XCTAssertEqual(posted.map(\.id), [.message(.request(newer)), .message(.request(older))])
    }

    @MainActor
    func testPostedOrderKeepsEveryFreeOrderRowAndUsesOriginalTimes() throws {
        let view = try decode([
            reference("older"), reference("newer"), reference("same-time"),
            reference("authored-date", group: "earlier_messages"),
            reference("without-date", group: "earlier_messages"),
            reference("newest-reply", kind: "reply", group: "earlier_chat_replies"),
            reference("undated-reply", kind: "reply", group: "earlier_chat_replies_unknown"),
            reference("history", state: "history")
        ])
        let times = ["older": 100, "newer": 300, "same-time": 300, "history": 200]
        let rows = rows(for: view).map { item -> InboxItem in
            guard case var .request(row) = item else { return item }
            row.createdAt = switch row.title {
            case "without-date": nil
            case "authored-date": Date(timeIntervalSince1970: 350)
            default: Date(timeIntervalSince1970: 600)
            }
            row.serverPostedAt = times[row.key.messageID.rawValue].map {
                Date(timeIntervalSince1970: Double($0))
            }
            return .request(row)
        }
        let references = try XCTUnwrap(view.listItems).map { item in
            guard item.key.messageID == ExactText("newest-reply") else { return item }
            return InboxViewListItem(kind: .reply, key: item.key,
                conversationSequence: item.conversationSequence,
                openAtConversationSequence: item.openAtConversationSequence,
                unseenCount: item.unseenCount, freeSection: item.freeSection,
                postedAtMilliseconds: 400_000)
        }
        let priority = InboxNormalListProjection.entries(rows: rows, serverItems: references,
            freeOrderVersion: 1, in: .inbox, search: "")
        let posted = InboxNormalListProjection.entries(rows: rows, serverItems: references,
            freeOrderVersion: 1, in: .inbox, search: "", order: .posted)
        func ids(_ entries: [InboxNormalListDisplayEntry]) -> [String] {
            entries.flatMap { entry -> [String] in
                switch entry {
                case let .message(message):
                    guard case let .request(row) = message else { return [] }
                    return [row.key.messageID.rawValue]
                case let .reply(item): return [item.key.messageID.rawValue]
                case .heading: return []
                }
            }
        }

        XCTAssertGreaterThan(priority.count, rowIDs(priority).count)
        XCTAssertEqual(posted.count, rows.count + 2, "No member should vanish inside a thread or section.")
        XCTAssertEqual(ids(posted), ["newest-reply", "authored-date", "newer", "same-time",
                                     "history", "older", "without-date", "undated-reply"])
        XCTAssertEqual(Set(ids(posted)), Set(ids(priority)))
    }

    @MainActor
    func testPostedOrderUsesTheLiveReplyQuotesServerTime() throws {
        let store = ServerModelV2Store(fileURL: nil)
        let original = #"{"item_id":"parent","rev":1,"sender":"agent","request_revision":1,"created_at_ms":100,"message":{"title":"Parent","created_at":999},"files":[],"seen":false,"chat":{"started":true,"last_origin_reply":"first","unread_replies":1,"reply_group":"earlier_chat_replies","reply_rank_key":"b"},"rank":{"key":"a","section":"current"}}"#
        let other = #"{"item_id":"other","rev":2,"sender":"agent","request_revision":1,"created_at_ms":200,"message":{"title":"Other"},"files":[],"seen":false,"chat":{"started":false},"rank":{"key":"c","section":"current"}}"#
        let first = #"{"entry_id":"first","item_id":"parent","rev":2,"position":1,"at_ms":150,"kind":"reply","author":"origin","request_revision":1,"text":"First reply","files":[]}"#
        let updated = #"{"item_id":"parent","rev":3,"sender":"agent","request_revision":1,"created_at_ms":100,"message":{"title":"Parent","created_at":999},"files":[],"seen":false,"chat":{"started":true,"last_origin_reply":"second","unread_replies":2,"reply_group":"earlier_chat_replies","reply_rank_key":"b"},"rank":{"key":"a","section":"current"}}"#
        let second = #"{"entry_id":"second","item_id":"parent","rev":4,"position":2,"at_ms":250,"kind":"reply","author":"origin","request_revision":1,"text":"Second reply","files":[]}"#
        func json(_ text: String) throws -> JSONValue { try JSONValue.parse(Data(text.utf8)) }
        let items = try [original, other].map { try APIItem(json: json($0)) }
        try store.rebaseline(items: items, counts: APICounts(unresolved: 2), position: 2)
        try store.apply(APIEntriesPage(json: json(#"{"rev":2,"entries":[\#(first)],"older":false}"#)), of: ExactText("parent"))

        func posted() throws -> [InboxNormalListDisplayEntry.ID] {
            let cached = ServerModelV2Projection.cachedState(store.snapshot, identity: context.identity)
            let repository = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
            try repository.restoreCachedServerState(cached, context: context)
            let presentation = try LivePresentationStore(store: repository, context: context)
            return InboxNormalListProjection.entries(rows: presentation.inboxRows.map(InboxItem.request),
                serverItems: presentation.presentation.inboxViewListItems,
                freeOrderVersion: presentation.presentation.inboxFreeOrderVersion,
                in: .inbox, search: "", order: .posted).map(\.id)
        }
        let parentKey = RequestKey(accountScope: context.identity.personID,
            senderID: ExactText("agent"), messageID: ExactText("parent"))
        let otherKey = RequestKey(accountScope: context.identity.personID,
            senderID: ExactText("agent"), messageID: ExactText("other"))
        XCTAssertEqual(try posted(), [.message(.request(otherKey)),
                                      .reply(parentKey), .message(.request(parentKey))])

        try store.apply([
            .init(rev: 3, kind: "item", data: Data(updated.utf8)),
            .init(rev: 4, kind: "entry", data: Data(second.utf8))
        ], cursor: 4)
        XCTAssertEqual(try posted(), [.reply(parentKey), .message(.request(otherKey)),
                                      .message(.request(parentKey))])
    }

    func testMissingUnsupportedAndMalformedMetadataRetainsCompatibleReferences() throws {
        let versions: [Any?] = [nil, 2, "1", true]
        for version in versions {
            let view = try decode([reference("parent")], version: version)
            XCTAssertFalse(supported(view))
            XCTAssertEqual(view.listItems?.count, 1)
        }
        let badSections: [Any?] = [nil, NSNull(), "active", [:],
            ["state": "active"], ["group": "common"],
            ["state": "pending", "group": "common"],
            ["state": "active", "group": "future"]]
        for section in badSections {
            var bad = reference("parent")
            bad["free_section"] = section
            let view = try decode([reference("chat", kind: "reply"), bad])
            XCTAssertFalse(supported(view))
            XCTAssertEqual(view.listItems?.map(\.key.messageID.rawValue), ["chat", "parent"])
        }
    }

    func testWrongKindsAndSectionRegressionsRejectWholeFreeViewWithoutDroppingRows() throws {
        let cases = [
            [reference("wrong", kind: "reply", group: "earlier_messages")],
            [reference("wrong", group: "earlier_chat_replies")],
            [reference("wrong", group: "earlier_chat_replies_unknown")],
            [reference("terminal", state: "history"), reference("open")],
            [reference("old", group: "earlier_messages"), reference("new")],
            [reference("new"), reference("old", group: "earlier_messages"), reference("new-again")],
            [reference("unknown", kind: "reply", group: "earlier_chat_replies_unknown"),
             reference("verified", kind: "reply", group: "earlier_chat_replies")]
        ]
        for items in cases {
            let view = try decode(items)
            XCTAssertFalse(supported(view))
            XCTAssertEqual(view.listItems?.count, items.count)
        }
    }

    @MainActor
    func testPartialFreeReferencesPreserveLoadedMessageAndHistoryAccessAfterRestart() async throws {
        let persistence = MemoryPendingActionPersistence()
        let store = try ClientRepository(context: context, persistence: persistence)
        var loadedRows: [InboxItem] = []
        for (index, id) in ["valid", "omitted-open", "omitted-history"].enumerated() {
            let key = RequestKey(accountScope: context.identity.personID,
                senderID: ExactText("agent"), messageID: ExactText(id))
            let payload = try JSONValue.parse(Data("{\"title\":\"\(id)\"}".utf8))
            try store.apply(RelayEvent(sequence: UInt64(index + 1),
                body: .delivery(StoredRequest(key: key, originalPayload: payload), .message)), context: context)
            loadedRows.append(.request(InboxRequestRow(key: key, title: id, sender: "Assistant", status: "",
                isResolved: id == "omitted-history", hasUserAction: id == "omitted-history")))
        }
        var malformedReply = reference("omitted-history", kind: "reply", state: "history")
        malformedReply.removeValue(forKey: "open_at_conversation_seq")
        let view = try decode([reference("valid"), reference("omitted-open", kind: "future"), malformedReply])
        try store.setInboxView(view, context: context)
        let restored = try await Self.reopenWithServerCache(store, context: context, persistence: persistence)
        let port = AttentionDomainPort(store: restored)
        let presentation = try port.observe(context: port.context)
        XCTAssertEqual(presentation.requests.count, 3)
        XCTAssertNil(presentation.inboxViewListItems)
        XCTAssertNil(presentation.inboxFreeOrderVersion)
        for tab in [InboxWorkspaceTab.inbox, .replied] {
            let visible = InboxNormalListProjection.entries(rows: loadedRows,
                serverItems: presentation.inboxViewListItems,
                freeOrderVersion: presentation.inboxFreeOrderVersion, in: tab, search: "")
            let expected = InboxListProjection.filteredRows(loadedRows, in: tab, search: "")
            XCTAssertEqual(rowIDs(visible), expected.map { .message($0.id) })
            XCTAssertEqual(visible.count, tab == .inbox ? 2 : 1)
            XCTAssertFalse(visible.contains { if case .heading = $0 { return true }; return false })
            XCTAssertFalse(visible.contains { if case .reply = $0 { return true }; return false },
                           "Fallback must not construct a mixed order from the remaining references.")
        }
    }


    func testSectionTransitionReplacesPersistedViewAndReachesPresentationAtomically() async throws {
        let persistence = MemoryPendingActionPersistence()
        let store = try ClientRepository(context: context, persistence: persistence)
        let active = try decode([reference("parent")])
        let history = try decode([reference("parent", state: "history")], revision: "view-2")
        try store.setInboxView(active, context: context)
        try store.setInboxView(history, context: context)
        let restored = try await Self.reopenWithServerCache(store, context: context, persistence: persistence)
        let port = AttentionDomainPort(store: restored)
        let presentation = try port.observe(context: port.context)
        XCTAssertEqual(presentation.inboxFreeOrderVersion, 1)
        XCTAssertEqual(presentation.inboxViewListItems, history.listItems)
        let compatible = try decode([reference("parent")], version: nil, revision: "view-3")
        try restored.setInboxView(compatible, context: context)
        let fallback = try port.observe(context: port.context)
        XCTAssertNil(fallback.inboxFreeOrderVersion)
        XCTAssertFalse(InboxFreeOrder.isSupported(version: fallback.inboxFreeOrderVersion,
                                                  items: fallback.inboxViewListItems))
    }

    @MainActor
    func testRetractedSearchCombinesCurrentAndExpiredRowsInSelectedOrder() throws {
        let view = try decode([
            reference("current-old"), reference("expired-new", state: "history"), reference("current-middle")
        ])
        let serverItems = try XCTUnwrap(view.listItems)
        let timestamps = ["current-old": 100.0, "current-middle": 200, "expired-new": 300]
        let seeded = rows(for: view).compactMap { item -> InboxRequestRow? in
            guard case var .request(row) = item else { return nil }
            row.isRetracted = true
            row.serverPostedAt = timestamps[row.key.messageID.rawValue].map(Date.init(timeIntervalSince1970:))
            return row
        }
        let history = try XCTUnwrap(seeded.first { $0.key.messageID.rawValue == "expired-new" })
        let current = seeded.filter { $0.key != history.key }.map(InboxItem.request)
        let priority = InboxNormalListProjection.retractedRows(
            current: current, history: [history], order: .priority, serverItems: serverItems)
        XCTAssertEqual(priority.map(\.id), serverItems.map { .request($0.key) })

        let posted = InboxNormalListProjection.retractedRows(
            current: current, history: [history], order: .posted, serverItems: serverItems)
        XCTAssertEqual(posted.map(\.id), [.request(history.key)] + current.reversed().map(\.id))
        guard case let .history(first)? = posted.first else {
            return XCTFail("The expired search match must keep its history presentation.")
        }
        XCTAssertEqual(first.key, history.key)
    }

    @MainActor
    func testLocallySeenReplyDoesNotRemainActiveInEitherInboxOrder() throws {
        let view = try decode([
            reference("seen-locally", kind: "reply"),
            reference("still-unseen", kind: "reply")
        ])
        let references = try XCTUnwrap(view.listItems)
        let read = try XCTUnwrap(references.first)
        let foreignKey = RequestKey(accountScope: ExactText("another-account"),
                                    senderID: read.key.senderID, messageID: read.key.messageID)
        let readThrough: [RequestKey: UInt64] = [read.key: 900, foreignKey: 950]
        let newer = InboxViewListItem(kind: .reply, key: read.key,
                                      conversationSequence: 901, unseenCount: 1)
        for order in InboxOrder.allCases {
            let entries = InboxNormalListProjection.entries(
                rows: [], serverItems: references, freeOrderVersion: view.freeOrderVersion,
                in: .inbox, search: "", order: order, locallyReadThrough: { readThrough[$0] })
            XCTAssertEqual(rowIDs(entries), [.reply(references[1].key)])

            let foreignReadOnly = InboxNormalListProjection.entries(
                rows: [], serverItems: references, freeOrderVersion: view.freeOrderVersion,
                in: .inbox, search: "", order: order,
                locallyReadThrough: { $0 == foreignKey ? 950 : nil })
            XCTAssertEqual(rowIDs(foreignReadOnly), references.map { .reply($0.key) })

            let local = InboxNormalListProjection.entries(rows: [], serverItems: nil,
                in: .inbox, search: "", order: order, localReplies: [read, newer],
                locallyReadThrough: { readThrough[$0] })
            XCTAssertEqual(local.compactMap { entry -> UInt64? in
                if case let .reply(item) = entry { return item.conversationSequence }
                return nil
            }, [901])
        }
    }

    @MainActor
    func testServerConfirmedReadRemovesReplyFromInboxAndReplied() throws {
        let active = try decode([reference("parent", kind: "reply")])
        let reference = try XCTUnwrap(active.listItems?.first)
        let history = try decode([self.reference("parent", kind: "reply", state: "history")], revision: "seen")
        for order in InboxOrder.allCases {
            let unseen = InboxNormalListProjection.entries(rows: [], serverItems: active.listItems,
                freeOrderVersion: active.freeOrderVersion, in: .inbox, search: "", order: order)
            XCTAssertEqual(rowIDs(unseen), [.reply(reference.key)])
            for tab in [InboxWorkspaceTab.inbox, .replied] {
                let seen = InboxNormalListProjection.entries(rows: [], serverItems: history.listItems,
                    freeOrderVersion: history.freeOrderVersion, in: tab, search: "", order: order)
                XCTAssertTrue(seen.isEmpty)
            }
        }
    }
}
