import AttentionDomain
import Foundation
@testable import HarklightNativeRelay
import XCTest

/// A kept projector updates only the items a change touched. After every kind
/// of live change its result must equal projecting the whole model afresh:
/// the same order, sections, reply rows, threads and visibility.
final class ServerModelV2ProjectorTests: XCTestCase {
    private let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
                                           personID: ExactText("person-A"), deviceID: ExactText("installation-A"))
    private var rev = 0

    private func nextRev() -> Int {
        rev += 1
        return rev
    }

    private func put(_ store: ServerModelV2Store, _ item: (Int) -> String) throws {
        let rev = nextRev()
        try store.apply(kind: "item", rev: UInt64(rev), data: V2Fixture.json(item(rev)))
    }

    private func grouped(_ item: String, group: String = "common") -> String {
        item.replacingOccurrences(of: #""section":"current"}"#, with: #""section":"current","group":"\#(group)"}"#)
            .replacingOccurrences(of: #""section":"resolved"}"#, with: #""section":"resolved","group":"\#(group)"}"#)
    }

    private func progress(_ percent: Int) -> String {
        #"{"message_type":"progress","title":"Build","progress":{"percent":\#(percent),"updated_at":"2026-11-24T00:00:00Z","stage":"Running","segments":[{"stage":"Running","width":\#(percent)}]}}"#
    }

    private func chat(lastReply: String, unread: Int, replyKey: String) -> String {
        #"{"available":true,"started":true,"read_position":"r1","last_origin_reply":"\#(lastReply)","unread_replies":\#(unread),"reply_group":"common","reply_rank_key":"\#(replyKey)"}"#
    }

    /// A mixed inbox: open and resolved items, earlier messages, a Progress
    /// item, a Chat item with agent replies ranked among the items, and a
    /// thread of entries the person opened.
    private func seededStore() throws -> ServerModelV2Store {
        let store = ServerModelV2Store(fileURL: nil)
        try put(store) { self.grouped(V2Fixture.item("open-1", rev: $0, rankKey: "a2")) }
        try put(store) { self.grouped(V2Fixture.item("open-2", rev: $0, rankKey: "a4")) }
        try put(store) { self.grouped(V2Fixture.item("progress", rev: $0, rankKey: "a6", message: self.progress(10))) }
        try put(store) {
            self.grouped(V2Fixture.item("chat", rev: $0, rankKey: "a8",
                                        chat: self.chat(lastReply: "r2", unread: 1, replyKey: "a1")))
        }
        try put(store) { self.grouped(V2Fixture.item("earlier", rev: $0, rankKey: "c0"), group: "earlier_messages") }
        for index in 0..<6 {
            try put(store) {
                self.grouped(V2Fixture.item("done-\(index)", rev: $0, rankKey: "d\(index)", section: "resolved",
                    terminal: #"{"state":"answered","at_ms":9,"answer":{"kind":"reply","text":"ok"}}"#))
            }
        }
        for (id, position) in [("r1", 1), ("r2", 2)] {
            let rev = nextRev()
            try store.apply(kind: "entry", rev: UInt64(rev),
                            data: V2Fixture.json(V2Fixture.entry(id, item: "chat", rev: rev, position: position)))
        }
        try store.open("done-0")
        for (id, position, author) in [("t1", 1, "person"), ("t2", 2, "origin")] {
            let rev = nextRev()
            try store.apply(kind: "entry", rev: UInt64(rev), data: V2Fixture.json(
                V2Fixture.entry(id, item: "done-0", rev: rev, position: position, author: author)))
        }
        return store
    }

    private func assertSameAsFresh(_ kept: ServerModelV2Projector, _ store: ServerModelV2Store,
                                   handoffCaptions: Bool, _ step: String,
                                   file: StaticString = #filePath, line: UInt = #line) {
        let model = store.snapshot
        let incremental = kept.cachedState(model, identity: identity, handoffCaptions: handoffCaptions)
        let fresh = ServerModelV2Projection.cachedState(model, identity: identity, handoffCaptions: handoffCaptions)
        XCTAssertEqual(incremental.inboxView, fresh.inboxView, "Inbox order, sections and reply rows: \(step)",
                       file: file, line: line)
        XCTAssertEqual(incremental.requests, fresh.requests, "Requests: \(step)", file: file, line: line)
        XCTAssertEqual(incremental.remoteStates, fresh.remoteStates, "Terminal states: \(step)", file: file, line: line)
        XCTAssertEqual(incremental.conversations, fresh.conversations, "Threads: \(step)", file: file, line: line)
        XCTAssertEqual(incremental.currentRequestKeys, fresh.currentRequestKeys, "Visible items: \(step)",
                       file: file, line: line)
        XCTAssertEqual(incremental.chatReadPositions, fresh.chatReadPositions, "Read positions: \(step)",
                       file: file, line: line)
    }

    private func rows(_ kept: ServerModelV2Projector, _ store: ServerModelV2Store, handoffCaptions: Bool) -> [String] {
        (kept.cachedState(store.snapshot, identity: identity, handoffCaptions: handoffCaptions)
            .inboxView?.listItems ?? []).map {
            "\($0.kind == .reply ? "reply" : "message"):\($0.key.messageID.rawValue)"
        }
    }

    func testEveryKindOfLiveChangeMatchesAFreshProjection() throws {
        for handoffCaptions in [false, true] {
            rev = 0
            let store = try seededStore()
            let kept = ServerModelV2Projector()
            assertSameAsFresh(kept, store, handoffCaptions: handoffCaptions, "first projection")

            try put(store) { self.grouped(V2Fixture.item("new", rev: $0, rankKey: "a3")) }
            assertSameAsFresh(kept, store, handoffCaptions: handoffCaptions, "new message")

            try put(store) {
                self.grouped(V2Fixture.item("progress", rev: $0, rankKey: "a6", message: self.progress(55)))
            }
            assertSameAsFresh(kept, store, handoffCaptions: handoffCaptions, "Progress tick")

            try put(store) {
                self.grouped(V2Fixture.item("open-1", rev: $0, rankKey: "a2"))
                    .replacingOccurrences(of: #""score":0.930"#, with: #""score":0.250"#)
            }
            assertSameAsFresh(kept, store, handoffCaptions: handoffCaptions, "a new score in place")

            let entryRev = nextRev()
            try store.apply(kind: "entry", rev: UInt64(entryRev), data: V2Fixture.json(
                V2Fixture.entry("r3", item: "chat", rev: entryRev, position: 3)
                    .replacingOccurrences(of: #""files":[]}"#, with: #""files":[],"priority":{"level":"high","score":0.5}}"#)))
            assertSameAsFresh(kept, store, handoffCaptions: handoffCaptions, "Chat entry with its priority")
            try put(store) {
                self.grouped(V2Fixture.item("chat", rev: $0, rankKey: "a8",
                                            chat: self.chat(lastReply: "r3", unread: 2, replyKey: "a5")))
            }
            assertSameAsFresh(kept, store, handoffCaptions: handoffCaptions, "Chat reply moves its reply row")

            let personRev = nextRev()
            try store.apply(kind: "entry", rev: UInt64(personRev), data: V2Fixture.json(
                V2Fixture.entry("t3", item: "done-0", rev: personRev, position: 3, author: "person")))
            assertSameAsFresh(kept, store, handoffCaptions: handoffCaptions, "the person's Chat entry")

            try put(store) { self.grouped(V2Fixture.item("open-2", rev: $0, rankKey: "a0")) }
            assertSameAsFresh(kept, store, handoffCaptions: handoffCaptions, "rank change")
            XCTAssertEqual(rows(kept, store, handoffCaptions: handoffCaptions).prefix(3), ["message:open-2", "message:open-1", "message:new"])

            try put(store) {
                self.grouped(V2Fixture.item("open-1", rev: $0, rankKey: "d9", section: "resolved",
                    terminal: #"{"state":"answered","at_ms":9,"by_this_person":true,"answer":{"kind":"reply","text":"Ship it"}}"#))
            }
            assertSameAsFresh(kept, store, handoffCaptions: handoffCaptions, "answer moves the item to History")
            XCTAssertEqual(rows(kept, store, handoffCaptions: handoffCaptions).last, "message:open-1")

            try store.apply(kind: "item_removed", rev: UInt64(nextRev()), data: V2Fixture.json(#"{"item_id":"new"}"#))
            assertSameAsFresh(kept, store, handoffCaptions: handoffCaptions, "removal")
            XCTAssertFalse(rows(kept, store, handoffCaptions: handoffCaptions).contains("message:new"))

            try store.apply(kind: "item_removed", rev: UInt64(nextRev()), data: V2Fixture.json(#"{"item_id":"chat"}"#))
            assertSameAsFresh(kept, store, handoffCaptions: handoffCaptions, "removal of an item with a reply row")

            try put(store) { self.grouped(V2Fixture.item("new", rev: $0, rankKey: "a1")) }
            assertSameAsFresh(kept, store, handoffCaptions: handoffCaptions, "a removed item added again")
            XCTAssertEqual(rows(kept, store, handoffCaptions: handoffCaptions).prefix(2), ["message:open-2", "message:new"])

            let earlyRev = nextRev()
            try store.apply(kind: "entry", rev: UInt64(earlyRev), data: V2Fixture.json(
                V2Fixture.entry("l1", item: "late", rev: earlyRev, position: 1, author: "origin")))
            assertSameAsFresh(kept, store, handoffCaptions: handoffCaptions, "an entry before its item")
            try put(store) { self.grouped(V2Fixture.item("late", rev: $0, rankKey: "a5")) }
            assertSameAsFresh(kept, store, handoffCaptions: handoffCaptions, "the item after its entry")

            let baseline = try ["open-2", "late", "done-1"].enumerated().map { index, id in
                try APIItem(json: JSONValue.parse(Data(self.grouped(
                    V2Fixture.item(id, rev: nextRev(), rankKey: "e\(index)")).utf8)))
            }
            try store.rebaseline(items: baseline, counts: APICounts(unresolved: 3), position: UInt64(nextRev()))
            assertSameAsFresh(kept, store, handoffCaptions: handoffCaptions, "a rebaseline")
            XCTAssertEqual(rows(kept, store, handoffCaptions: handoffCaptions),
                           ["message:open-2", "message:late", "message:done-1"])
        }
    }

    func testAnUnchangedModelKeepsTheSameResult() throws {
        let store = try seededStore()
        let kept = ServerModelV2Projector()
        let first = kept.cachedState(store.snapshot, identity: identity)
        try store.apply([], cursor: UInt64(nextRev()))
        let second = kept.cachedState(store.snapshot, identity: identity)
        XCTAssertEqual(second.inboxView, first.inboxView)
        XCTAssertEqual(second.conversations, first.conversations)
    }

    func testManyNewItemsAtOnceMatchAFreshProjection() throws {
        let store = try seededStore()
        let kept = ServerModelV2Projector()
        _ = kept.cachedState(store.snapshot, identity: identity)
        var changes: [ServerModelV2Store.Change] = []
        for index in 0..<200 {
            let rev = nextRev()
            let item = grouped(V2Fixture.item("bulk-\(index)", rev: rev, rankKey: "b\(1000 - index)"))
            changes.append(.init(rev: UInt64(rev), kind: "item", data: Data(item.utf8)))
        }
        try store.apply(changes, cursor: UInt64(rev))
        assertSameAsFresh(kept, store, handoffCaptions: false, "a page of new items")
    }

    func testAnotherAccountOrCaptionSettingProjectsAfresh() throws {
        let store = try seededStore()
        let kept = ServerModelV2Projector()
        _ = kept.cachedState(store.snapshot, identity: identity)
        let other = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
                                    personID: ExactText("person-B"), deviceID: ExactText("installation-B"))
        let switched = kept.cachedState(store.snapshot, identity: other)
        XCTAssertTrue(switched.currentRequestKeys?.allSatisfy { $0.accountScope == other.personID } == true)
        XCTAssertEqual(switched.inboxView, ServerModelV2Projection.cachedState(store.snapshot, identity: other).inboxView)
        assertSameAsFresh(kept, store, handoffCaptions: true, "captions turned on")
    }
}
