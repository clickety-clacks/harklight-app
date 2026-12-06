import AttentionDomain
import HarklightNativeRelay
import XCTest
@testable import Harklight

/// Server 0.2.45: Chat closes ten minutes after the message closes.
@MainActor
final class ChatClosePresentationTests: XCTestCase {
    private let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
                                           personID: ExactText("person-A"), deviceID: ExactText("installation-A"))

    func testAlreadyClosedIsShownAsChatClosed() {
        XCTAssertEqual(ConversationDraftPresentationText.rejectionMessage(ExactText("already_closed")),
                       "Chat closed. Your message is saved.")
        XCTAssertNotEqual(ConversationDraftPresentationText.rejectionMessage(ExactText("already_closed")),
                          ConversationDraftPresentationText.rejectionMessage(ExactText("something_else")))
    }

    private func store(closesAt: UInt64, closed: Bool) throws -> (LivePresentationStore, RequestKey) {
        let context = ProfileContext(identity: identity, transportMode: .relay)
        let model = ServerModelV2Store(fileURL: nil)
        let terminalAt = closesAt - 600_000
        let item = #"{"item_id":"i","sender":"agent-app","rev":1,"request_revision":1,"message":{"title":"Question"},"files":[],"seen":false,"chat":{"available":true,"started":true,"closes_at_ms":\#(closesAt),"closed":\#(closed)},"availability":{"state":"not_listening"},"rank":{"key":"a","section":"current"},"terminal":{"state":"answered","at_ms":\#(terminalAt)}}"#
        try model.apply([ServerModelV2Store.Change(rev: 1, kind: "item", data: Data(item.utf8))], cursor: 1)
        let repository = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        try repository.restoreCachedServerState(
            ServerModelV2Projection.cachedState(model.snapshot, identity: context.identity), context: context)
        let key = ServerModelV2Projection.key(for: ExactText("i"), sender: ExactText("agent-app"),
                                              identity: context.identity)
        return (try LivePresentationStore(store: repository, context: context), key)
    }

    func testTheStoreSchedulesARefreshAtTheClosingTime() throws {
        let closesAt = UInt64(Date().addingTimeInterval(600).timeIntervalSince1970 * 1_000)
        let deadline = Date(timeIntervalSince1970: Double(closesAt) / 1_000)
        let (store, key) = try store(closesAt: closesAt, closed: false)
        XCTAssertEqual(store.nextChatCloseDeadline, deadline)
        let thread = try XCTUnwrap(store.conversation(for: key))
        XCTAssertTrue(thread.isComposerOpen(at: deadline.addingTimeInterval(-1)))
        XCTAssertFalse(thread.isComposerOpen(at: deadline))

        store.refreshChatClosing(at: deadline)
        XCTAssertNil(store.nextChatCloseDeadline, "Nothing is left to schedule once Chat has closed.")
    }

    func testNoRefreshIsScheduledForAChatAlreadyClosed() throws {
        let closesAt = UInt64(Date().addingTimeInterval(600).timeIntervalSince1970 * 1_000)
        let (store, _) = try store(closesAt: closesAt, closed: true)
        XCTAssertNil(store.nextChatCloseDeadline)
    }
}
