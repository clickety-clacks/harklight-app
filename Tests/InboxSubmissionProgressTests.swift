@testable import AttentionDomain
import Foundation
import Observation
import XCTest
@testable import Harklight

@MainActor
final class InboxSubmissionProgressTests: XCTestCase {
    private let key = RequestKey(accountScope: ExactText("account"), senderID: ExactText("sender"),
                                 messageID: ExactText("question"))
    private let sentAt = Date(timeIntervalSince1970: 100)
    private var binding: ConversationBinding { ConversationBinding(request: key, revision: 1) }

    func testOwnReplayKeepsSendDateAndOnlyItsLinkedReplySettlesIt() throws {
        let operation = UUID()
        var state = ConversationState()
        try state.apply(ConversationEvent(sequence: 1, binding: binding,
            fact: .request(sessionHandle: ExactText("session"), payload: .null)))
        state.threads[key]?.drafts[1] = ConversationDraft(binding: binding, text: ExactText("Prompt"),
            disposition: .submitting(operation), operationID: operation, submittedAt: sentAt)
        let own = turn("own", author: .person, operation: operation)
        try state.apply(ConversationEvent(sequence: 2, binding: binding, fact: .turn(own)))
        var thread = try XCTUnwrap(state.threads[key])
        XCTAssertNil(thread.drafts[1])
        XCTAssertEqual(thread.facts[own.id]?.submittedAt, sentAt)
        XCTAssertEqual(project(thread)[key], .init(state: .awaiting, since: sentAt))
        thread.turns.append(turn("unrelated", author: .origin, replyTo: "another-prompt"))
        XCTAssertNotNil(project(thread)[key])
        thread.turns.append(turn("reply", author: .origin, replyTo: "own"))
        XCTAssertNil(project(thread)[key])
        let restored = try JSONDecoder().decode(ConversationThread.self, from: JSONEncoder().encode(thread))
        XCTAssertNil(project(restored)[key], "Restart cannot resurrect a settled spinner.")
    }

    func testNewPendingPromptSurvivesReplyToAnOlderPrompt() {
        var thread = makeThread()
        let old = turn("old", author: .person, operation: UUID())
        thread.turns = [old, turn("old-reply", author: .origin, replyTo: "old")]
        thread.facts[old.id] = ConversationTurnFacts(acceptedAtMilliseconds: 1_000)
        let operation = UUID()
        thread.drafts[1] = ConversationDraft(binding: binding, text: ExactText("New prompt"),
            disposition: .submitting(operation), operationID: operation, submittedAt: sentAt)
        XCTAssertEqual(project(thread)[key], .init(state: .awaiting, since: sentAt))
    }

    func testDurablePreparationPublishesImmediatelyToTheExistingModel() throws {
        let context = ProfileContext(identity: ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
            personID: key.accountScope, deviceID: ExactText("device")), transportMode: .relay)
        let persistence = MemoryPendingActionPersistence()
        let repository = try ClientRepository(context: context, persistence: persistence)
        _ = try repository.apply(RelayEvent(sequence: 1,
            body: .delivery(StoredRequest(key: key, originalPayload: .null), .message)), context: context)
        try repository.applyConversation(ConversationEvent(sequence: 1, binding: binding,
            fact: .request(sessionHandle: ExactText("session"), payload: .null)), context: context)
        let model = try LivePresentationStore(store: repository, context: context)
        XCTAssertNil(model.submissionProgress[key])
        try repository.saveConversationDraft(ConversationDraft(binding: binding, text: ExactText("Prompt")),
                                             context: context)
        let operation = try repository.prepareDiscussion(binding, context: context)
        let draft = try XCTUnwrap(repository.conversationSnapshot(context: context).threads[key]?.drafts[1])
        let date = try XCTUnwrap(draft.submittedAt)
        let observed = ChangeFlag()
        withObservationTracking { _ = model.submissionProgress } onChange: { observed.mark() }
        try model.refreshFromDurableStore()
        XCTAssertTrue(observed.value)
        XCTAssertEqual(model.submissionProgress[key], .init(state: .awaiting, since: date))
        XCTAssertEqual(model.inboxRows.first(where: { $0.key == key })?.submissionProgress,
                       .init(state: .awaiting))
        XCTAssertEqual(try repository.prepareDiscussion(binding, context: context), operation)
        XCTAssertEqual(try repository.conversationSnapshot(context: context).threads[key]?.drafts[1]?.submittedAt, date)
        let cache = try repository.serverCacheSnapshot(context: context)
        let conversations = try repository.conversationSnapshot(context: context)
        let restored = try ClientRepository(context: context, persistence: persistence)
        try restored.restoreCachedServerState(CachedAttentionServerState(identity: context.identity,
            requests: cache.requests, remoteStates: cache.remoteStates, cursor: cache.cursor,
            conversationCursor: conversations.cursor, conversations: conversations.threads,
            inboxView: nil, currentRequestKeys: [key]), context: context)
        XCTAssertEqual(try restored.conversationSnapshot(context: context).threads[key]?.drafts[1]?.submittedAt, date)
    }

    private func makeThread() -> ConversationThread {
        ConversationThread(request: key, sessionHandle: ExactText("session"), revision: 1, payload: .null)
    }

    private func turn(_ id: String, author: ConversationAuthor, operation: UUID? = nil,
                      replyTo: String? = nil) -> ConversationTurn {
        ConversationTurn(id: ExactText(id), binding: binding, author: author,
            sessionHandle: ExactText("session"), text: ExactText(id),
            inReplyTo: replyTo.map(ExactText.init), operationID: operation,
            kind: author == .person ? .discussion : .reply)
    }

    private func project(_ thread: ConversationThread) -> [RequestKey: InboxSubmissionProgress] {
        let snapshot = AttentionStoreSnapshot(requests: [key: StoredRequest(key: key, originalPayload: .null)],
            drafts: [:], intents: [:],
            outbox: [], remoteStates: [:], fixtureSessions: [:], revision: 1, cursor: 0,
            replayBarrier: nil, repairIssues: [])
        return InboxSubmissionProgress.project(snapshot: snapshot, threads: [key: thread])
    }
}

private final class ChangeFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var changed = false
    var value: Bool { lock.withLock { changed } }
    func mark() { lock.withLock { changed = true } }
}
