#if DEBUG
import AttentionDomain
import Foundation

/// Seeds real operations in an in-memory relay-context store for UI tests.
/// The relay lifecycle is never started.
enum SubmissionFailureTestSeed {
    enum Kind: Equatable {
        case choice, reply, noComment, seenAvailable, seenPending, seenConfirmed, seenFailed, groups
    }

    static let choiceArgument = "--harklight-test-relay-failed-choice"
    static let replyArgument = "--harklight-test-relay-failed-reply"
    static let noCommentArgument = "--harklight-test-relay-failed-no-comment"
    /// A grouped request (`attention-client.choice-groups/1`) whose answer
    /// did not send: a choice with a note for one question, Other for the other.
    static let groupsArgument = "--harklight-test-relay-failed-groups"
    static let replyText = "Book the Avenida, and ask for a quiet room"

    /// The requested seed, or nil for an ordinary launch. Both arguments
    /// together are ambiguous and select neither.
    static func requestedKind(in arguments: [String]) -> Kind? {
        let requested = [(choiceArgument, Kind.choice), (replyArgument, .reply),
                         (noCommentArgument, .noComment), (groupsArgument, .groups),
                         ("--harklight-test-relay-seen-available", .seenAvailable),
                         ("--harklight-test-relay-seen-pending", .seenPending),
                         ("--harklight-test-relay-seen-confirmed", .seenConfirmed),
                         ("--harklight-test-relay-seen-failed", .seenFailed)].filter { arguments.contains($0.0) }
        return requested.count == 1 ? requested.first?.1 : nil
    }

    @MainActor
    static func makeStore(_ kind: Kind) throws -> LivePresentationStore {
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("seed.invalid"),
                                       personID: ExactText("submission-failure-seed"),
                                       deviceID: ExactText("seed-device"))
        let context = ProfileContext(identity: identity, transportMode: .relay)
        let repository = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        let fixtures = try FixtureSet.loadBundled(from: .main)
        guard let fixture = fixtures.requests.first(where: { $0.key.messageID == ExactText("review-01") }) else {
            throw AttentionStoreError.intentMissing
        }
        let isSeen = [.seenAvailable, .seenPending, .seenConfirmed, .seenFailed].contains(kind)
        let key = RequestKey(accountScope: identity.personID, senderID: fixture.key.senderID,
                             messageID: isSeen ? ExactText("status-seen-01") : fixture.key.messageID)
        let payload = isSeen ? try JSONValue.parse(Data(#"""
        {"title":"Schedule reminder","answer_ui":{"schema":"attention-client.actions/1","actions":[
          {"id":"seen","label":"Seen","kind":"value","value":{"acknowledgment":"seen"}}]}}
        """#.utf8)) : kind == .groups ? try JSONValue.parse(Data(#"""
        {"title":"Plan the offsite","answer_ui":{"schema":"attention-client.choice-groups/1","groups":[
          {"id":"day","question":"Which day?","actions":[
            {"id":"tue","label":"Tuesday","kind":"value","value":"tue"},
            {"id":"thu","label":"Thursday","kind":"value","value":"thu"}]},
          {"id":"place","question":"Where?","actions":[
            {"id":"office","label":"Office","kind":"value","value":"office"},
            {"id":"park","label":"Park","kind":"value","value":"park"}]}]}}
        """#.utf8)) : fixture.originalPayload
        _ = try repository.apply(RelayEvent(sequence: 1,
            body: .delivery(StoredRequest(key: key, originalPayload: payload), .message)),
            context: context)

        let port = AttentionDomainPort(store: repository)
        guard let selector = try port.inspect(context: port.context, request: key).requests.first?.selector else {
            throw AttentionStoreError.intentMissing
        }
        if kind == .seenAvailable {
            // Nothing sent yet: the test taps Seen itself. No relay runs, so
            // the send stays in flight.
        } else if isSeen {
            let receipt = try port.submit(SubmitIntent(context: port.context, selector: selector, intentID: UUID(),
                inputs: [.compatibilityValue(action: ExactText("seen"))]))
            if kind == .seenConfirmed {
                _ = try repository.apply(RelayEvent(sequence: 2, body: .terminal(key, .answered, nil),
                    accountAnswerOutcome: .seen), context: context)
            } else if kind == .seenFailed {
                try repository.recordAnswerNotDelivered(receipt.intentID, operationID: receipt.opID, context: context)
            }
        } else if kind == .noComment {
            let receipt = try port.submitNoComment(context: port.context, selector: selector, intentID: UUID())
            try repository.recordNoCommentUnsupported(receipt.intentID, operationID: receipt.opID, context: context)
        } else if kind == .groups {
            let receipt = try port.submit(SubmitIntent(context: port.context, selector: selector, intentID: UUID(),
                inputs: [.responseNote(input: ExactText("day"), action: ExactText("tue"), note: ExactText("Morning")),
                         .responseText(input: ExactText("place"), action: AnswerForm.clientOtherID,
                                       text: ExactText("The library"))]))
            try repository.recordAnswerNotDelivered(receipt.intentID, operationID: receipt.opID, context: context)
        } else {
            let input = ExactText("review")
            let inputs: [TypedInputRecord] = kind == .choice
                ? [.responseValue(input: input, action: ExactText("cover-a"))]
                : [.responseText(input: input, action: ExactText("note"), text: ExactText(replyText))]
            let receipt = try port.submit(SubmitIntent(context: port.context, selector: selector, intentID: UUID(),
                                                       inputs: inputs, persistAnswerDraft: kind == .choice))
            try repository.recordAnswerNotDelivered(receipt.intentID, operationID: receipt.opID, context: context)
        }

        return try LivePresentationStore(store: repository, context: context,
            clearedRetractionDefaults: UserDefaults(suiteName: "harklight-submission-failure-seed") ?? .standard)
    }
}
#endif
