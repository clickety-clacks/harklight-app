import AttentionDomain
import Foundation
@testable import HarklightNativeRelay
import XCTest

/// Server 0.2.45: Chat closes ten minutes after the message closes. The Server
/// reports `chat.closes_at_ms` and `chat.closed`; the app closes Chat on its
/// own clock, and older Servers keep today's rules.
final class ChatCloseWindowTests: XCTestCase {
    private let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
                                           personID: ExactText("person-A"), deviceID: ExactText("installation-A"))
    private static let terminalAt: UInt64 = 1_760_000_000_000
    private static let closesAt: UInt64 = terminalAt + 600_000

    private func date(_ milliseconds: UInt64) -> Date {
        Date(timeIntervalSince1970: Double(milliseconds) / 1_000)
    }

    private func item(chat: String) -> String {
        V2Fixture.item("i", rev: 1, rankKey: "a",
                       terminal: #"{"state":"answered","at_ms":\#(Self.terminalAt)}"#, chat: chat)
    }

    private func thread(chat: String) throws -> ConversationThread {
        let store = ServerModelV2Store(fileURL: nil)
        try store.apply(kind: "item", rev: 1, data: V2Fixture.json(item(chat: chat)))
        let cached = ServerModelV2Projection.cachedState(store.snapshot, identity: identity)
        return try XCTUnwrap(cached.conversations.values.first)
    }

    func testChatIsOpenBeforeItsClosingTime() throws {
        let thread = try thread(chat: #"{"available":true,"started":true,"closes_at_ms":\#(Self.closesAt),"closed":false}"#)
        XCTAssertEqual(thread.chatClosesAtMilliseconds, Self.closesAt)
        XCTAssertEqual(thread.chatClosesAt, date(Self.closesAt))
        let justBefore = date(Self.closesAt - 1)
        XCTAssertFalse(thread.isChatClosed(at: justBefore))
        XCTAssertTrue(thread.isComposerOpen(at: justBefore), "The reply field stays until the closing time.")
        XCTAssertTrue(thread.allowsDiscussion(at: justBefore))
    }

    func testChatClosesAtItsClosingTimeWithoutAnyServerChange() throws {
        let thread = try thread(chat: #"{"available":true,"started":true,"closes_at_ms":\#(Self.closesAt),"closed":false}"#)
        for now in [date(Self.closesAt), date(Self.closesAt + 60_000)] {
            XCTAssertTrue(thread.isChatClosed(at: now))
            XCTAssertFalse(thread.isComposerOpen(at: now))
            XCTAssertFalse(thread.allowsDiscussion(at: now))
        }
        XCTAssertNotEqual(thread.hasNoConversation, true,
                          "Chat still has its conversation; only closed and the closing time decide.")
    }

    func testReportedClosedClosesChatBeforeItsClosingTime() throws {
        let thread = try thread(chat: #"{"available":true,"started":true,"closes_at_ms":\#(Self.closesAt),"closed":true}"#)
        let early = date(Self.terminalAt + 1)
        XCTAssertTrue(thread.isChatClosed(at: early), "The agent closed Chat.")
        XCTAssertFalse(thread.isComposerOpen(at: early))
        XCTAssertFalse(thread.allowsDiscussion(at: early))
    }

    func testOlderServersWithoutTheFieldsKeepChatOpen() throws {
        let thread = try thread(chat: #"{"available":true,"started":true}"#)
        XCTAssertNil(thread.chatClosesAtMilliseconds)
        XCTAssertNil(thread.chatClosed)
        XCTAssertFalse(thread.isChatClosed(at: .distantFuture))
        XCTAssertTrue(thread.isComposerOpen(at: .distantFuture), "Behaviour is unchanged on older Servers.")
        XCTAssertTrue(thread.allowsDiscussion(at: .distantFuture))
    }

    func testAnOpenItemWithoutAClosingTimeKeepsChatOpen() throws {
        let store = ServerModelV2Store(fileURL: nil)
        try store.apply(kind: "item", rev: 1, data: V2Fixture.json(V2Fixture.item(
            "i", rev: 1, rankKey: "a", chat: #"{"available":true,"started":false,"closed":false}"#)))
        let cached = ServerModelV2Projection.cachedState(store.snapshot, identity: identity)
        let thread = try XCTUnwrap(cached.conversations.values.first)
        XCTAssertTrue(thread.isComposerOpen(at: .distantFuture))
    }

    func testTheClosingTimeChangeReachesTheIncrementalProjection() throws {
        let store = ServerModelV2Store(fileURL: nil)
        try store.apply(kind: "item", rev: 1, data: V2Fixture.json(V2Fixture.item("i", rev: 1, rankKey: "a")))
        let first = ServerModelV2Projection.cachedState(store.snapshot, identity: identity)
        XCTAssertNil(first.conversations.values.first?.chatClosesAtMilliseconds)
        let closing = V2Fixture.item("i", rev: 2, rankKey: "a",
                                     terminal: #"{"state":"answered","at_ms":\#(Self.terminalAt)}"#,
                                     chat: #"{"available":true,"started":false,"closes_at_ms":\#(Self.closesAt)}"#)
        try store.apply(kind: "item", rev: 2, data: V2Fixture.json(closing))
        let second = ServerModelV2Projection.cachedState(store.snapshot, identity: identity)
        XCTAssertEqual(second.conversations.values.first?.chatClosesAtMilliseconds, Self.closesAt)
    }

    // MARK: Sends

    private func repository(chat: String) throws -> (ClientRepository, ProfileContext, ConversationBinding) {
        let context = ProfileContext(identity: identity, transportMode: .relay)
        let repository = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        let store = ServerModelV2Store(fileURL: nil)
        try store.apply(kind: "item", rev: 1, data: V2Fixture.json(item(chat: chat)))
        try repository.restoreCachedServerState(ServerModelV2Projection.cachedState(store.snapshot, identity: identity),
                                                context: context)
        let key = RequestKey(accountScope: identity.personID, senderID: ExactText("agent-app"), messageID: ExactText("i"))
        return (repository, context, ConversationBinding(request: key, revision: 1))
    }

    func testASendRacingTheClosingTimeIsRefusedAsChatClosedAndKeepsItsText() throws {
        let later = UInt64(Date().addingTimeInterval(3_600).timeIntervalSince1970 * 1_000)
        let (repository, context, binding) = try repository(
            chat: #"{"available":true,"started":true,"closes_at_ms":\#(later)}"#)
        try repository.saveConversationDraft(ConversationDraft(binding: binding, text: ExactText("one more thing")),
                                             context: context)
        let operation = try XCTUnwrap(repository.queueChatMessage(binding, context: context).operationID)
        try repository.recordQueuedChatMessage(operation, in: binding.request,
            disposition: .rejected(ExactText(APIErrorToken.alreadyClosed.rawValue)), context: context)
        let thread = try XCTUnwrap(repository.conversationSnapshot(context: context).threads[binding.request])
        let refused = try XCTUnwrap(thread.queuedMessages?.first)
        XCTAssertEqual(refused.text, ExactText("one more thing"), "The typed text stays recoverable.")
        XCTAssertEqual(refused.disposition, .rejected(ExactText("already_closed")))
        XCTAssertTrue(refused.isPermanentlyRefused, "Chat closed is not retried.")
    }

    func testTheAppDoesNotQueueAMessageAfterChatClosed() throws {
        let (repository, context, binding) = try repository(
            chat: #"{"available":true,"started":true,"closes_at_ms":\#(Self.closesAt)}"#)
        try repository.saveConversationDraft(ConversationDraft(binding: binding, text: ExactText("too late")),
                                             context: context)
        XCTAssertThrowsError(try repository.queueChatMessage(binding, context: context))
        let thread = try XCTUnwrap(repository.conversationSnapshot(context: context).threads[binding.request])
        XCTAssertEqual(thread.drafts[1]?.text, ExactText("too late"), "The typed text is kept.")
    }

    func testAReplyRefusedWithAlreadyClosedReachesTheOutcomeWithItsToken() async throws {
        let server = FakeClientAPIServer()
        server.nextWriteFailures = [APIError(status: 409, token: .alreadyClosed, retryable: false, requestID: "r")]
        let outcomes = RecordingOutcomes()
        let box = try ActionOutbox(persistence: MemoryOutboxPersistence(), transport: server, outcomes: outcomes,
                                   errors: RecordingErrorLogV2(),
                                   waitBeforeRetry: { _, _ in try await Task.sleep(for: .seconds(3600)) })
        let write = FrozenWrite(method: .post, path: "/v2/items/i/replies", body: Data(#"{"text":"one"}"#.utf8))
        try await box.submit(target: "item:i", operation: "reply", write: write, idempotencyKey: UUID())
        let deadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < deadline, outcomes.rejected.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(outcomes.rejected.first?.1.token, .alreadyClosed)
        let pending = await box.pending
        XCTAssertTrue(pending.isEmpty, "A Chat closed refusal is final.")
    }
}
