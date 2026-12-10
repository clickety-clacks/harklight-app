import Observation
import Foundation
import AttentionDomain
import HarklightNativeRelay

enum DemoTerminalScenario: String, CaseIterable, Identifiable, Sendable {
    case ownOperationAccepted
    case answerOutcomeUnconfirmed
    case cleared
    case expired
    case superseded

    var id: String { rawValue }

    var simulationTitle: LocalizedStringResource {
        switch self {
        case .ownOperationAccepted: return "Simulate accepted answer for this submission"
        case .answerOutcomeUnconfirmed: return "Simulate an unconfirmed answer outcome"
        case .cleared: return "Simulate request cleared"
        case .expired: return "Simulate request expired"
        case .superseded: return "Simulate request superseded"
        }
    }

    var state: TerminalState {
        switch self {
        case .ownOperationAccepted, .answerOutcomeUnconfirmed: return .answered
        case .cleared: return .cleared
        case .expired: return .expired
        case .superseded: return .superseded
        }
    }
}

@MainActor
@Observable
final class PrototypeStore {
    let fixtures: FixtureSet
    let loadError: String?
    private let answerRules: AnswerScreenRules
    private(set) var selectedRequestKey: RequestKey?
    private(set) var persistenceError: String?
    private(set) var snapshot: AttentionStoreSnapshot?
    private(set) var presentationStore: LivePresentationStore?

    @ObservationIgnored private let domainStore: ClientRepository?
    @ObservationIgnored private let profileContext: ProfileContext
    @ObservationIgnored private let port: AttentionDomainPort?
    @ObservationIgnored private var selectors: [RequestKey: BoundDocumentSelector] = [:]

    var sessions: [RequestKey: RequestSession] { snapshot?.fixtureSessions ?? [:] }

    init(fixtures: FixtureSet,
         loadError: String? = nil,
         persistence: (any PendingActionPersistence)? = nil,
         resetFixtureAtLaunch: Bool = false,
         answerRules: AnswerScreenRules = .today) {
        self.answerRules = answerRules
        self.fixtures = fixtures
        self.selectedRequestKey = fixtures.requests.first?.key

        let identity = ProfileIdentity(
            trustedRelayAuthority: ExactText("fixture-only:attention-client-m2"),
            personID: fixtures.accountScope, deviceID: ExactText("fictional-sample-device"))
        let profile = ProfileContext(identity: identity, transportMode: .fixture)
        self.profileContext = profile

        var createdStore: ClientRepository?
        var createdPort: AttentionDomainPort?
        var createdPresentation: LivePresentationStore?
        var initialSnapshot: AttentionStoreSnapshot?
        var initializationError: String?
        do {
            let store = try ClientRepository(context: profile,
                                            persistence: persistence ?? MemoryPendingActionPersistence(),
                                            fixtureAnswerRules: answerRules)
            let requests = fixtures.requests.map { StoredRequest(key: $0.key, originalPayload: $0.originalPayload) }
            if resetFixtureAtLaunch {
                try store.resetFixtureState(requests, context: profile)
            } else {
                try store.registerFixtureRequests(requests, context: profile)
            }
            createdStore = store
            createdPort = AttentionDomainPort(store: store)
            createdPresentation = try LivePresentationStore(localFixtureStore: store, context: profile)
            initialSnapshot = try store.snapshot(context: profile)
        } catch {
            initializationError = error.localizedDescription
        }
        self.domainStore = createdStore
        self.port = createdPort
        self.presentationStore = createdPresentation
        self.snapshot = initialSnapshot
        self.loadError = loadError ?? initializationError.map { "Local durable state could not be opened: \($0)" }
    }

    static func loadFromBundle(_ bundle: Bundle = .main) -> PrototypeStore {
        do {
            let arguments = ProcessInfo.processInfo.arguments
            #if DEBUG
            if arguments.contains("--harklight-test-choice-groups") {
                let rules = AnswerScreenRules(limits: .builtIn, choiceNotes: true)
                return PrototypeStore(fixtures: try choiceGroupsFixtures(from: bundle, rules: rules),
                                      persistence: try FilePendingActionPersistence.applicationSupport(),
                                      resetFixtureAtLaunch: arguments.contains("--reset-attention-fixture"),
                                      answerRules: rules)
            }
            if arguments.contains("--harklight-test-choice-notes") {
                let rules = AnswerScreenRules(limits: .builtIn, choiceNotes: true)
                return PrototypeStore(fixtures: try choiceNotesFixtures(from: bundle, rules: rules),
                                      persistence: try FilePendingActionPersistence.applicationSupport(),
                                      resetFixtureAtLaunch: arguments.contains("--reset-attention-fixture"),
                                      answerRules: rules)
            }
            #endif
            let store = PrototypeStore(fixtures: try FixtureSet.loadBundled(from: bundle),
                                       persistence: try FilePendingActionPersistence.applicationSupport(),
                                       resetFixtureAtLaunch: arguments.contains("--reset-attention-fixture"))
            #if DEBUG
            let prefix = "--harklight-test-replay-accepted="
            if let argument = arguments.first(where: { $0.hasPrefix(prefix) }),
               let key = store.sessions.keys.first(where: {
                   $0.messageID.rawValue == String(argument.dropFirst(prefix.count))
               }) {
                // The presentation was built from the restored pending state; publish
                // the replayed acceptance to it, as the fixture outcome menu does.
                if store.simulateTerminal(for: key, scenario: .ownOperationAccepted) {
                    try? store.presentationStore?.refreshFromDurableStore()
                } else {
                    assertionFailure("The accepted-outcome replay found no pending operation to accept.")
                }
            }
            #endif
            return store
        } catch {
            let empty = FixtureSet(accountScope: ExactText("fictional-sample-account"),
                                  requests: [],
                                  validSubmissions: [],
                                  invalidSubmissions: [],
                                  pointVectors: [],
                                  terminalContexts: [],
                                  additionalCases: [])
            return PrototypeStore(fixtures: empty, loadError: "The bundled fixture or local durable store could not be opened.")
        }
    }

    #if DEBUG
    /// The bundled fixtures plus one request as an older sender wrote it: two
    /// choices and a Reply. Choices-plus-Other and notes on choices are on
    /// (`features.choice_notes`), as against a Server that advertises them.
    private static func choiceNotesFixtures(from bundle: Bundle, rules: AnswerScreenRules) throws -> FixtureSet {
        guard let url = bundle.url(forResource: "attention-client-m2-fixtures", withExtension: "json"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        // Spliced into the text, so the bundled fixtures stay byte-exact.
        let request = """
        {"sender_id":"fixture:Choices","message_id":"choices-01","created_at":1791792000000,
         "title":"Approve the new cover?","body":"Pick one, and add a note if you like.",
         "answer_ui":{"schema":"attention-client.actions/1","actions":[
           {"id":"approve","label":"Approve","kind":"value","value":"approve"},
           {"id":"decline","label":"Decline","kind":"value","value":"decline"},
           {"id":"reply","label":"Reply","kind":"text"}]}},
        """
        let spliced = text
            .replacingOccurrences(of: "\"requestOrder\": [", with: "\"requestOrder\": [\"choices-01\", ")
            .replacingOccurrences(of: "\"requests\": [", with: "\"requests\": [" + request)
        return try FixtureSet.parse(Data(spliced.utf8), rules: rules)
    }

    /// The bundled fixtures plus one grouped request
    /// (`attention-client.choice-groups/1`): two questions, one whose sender
    /// wrote no Other and one whose written answer becomes its Other. Notes on
    /// choices are on, as against a Server that advertises them.
    private static func choiceGroupsFixtures(from bundle: Bundle, rules: AnswerScreenRules) throws -> FixtureSet {
        guard let url = bundle.url(forResource: "attention-client-m2-fixtures", withExtension: "json"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        // Spliced into the text, so the bundled fixtures stay byte-exact.
        let grouped = """
        {"sender_id":"fixture:Choices","message_id":"groups-01","created_at":1791792000000,
         "title":"Plan the offsite","body":"Answer both, then send.",
         "answer_ui":{"schema":"attention-client.choice-groups/1","groups":[
           {"id":"day","question":"Which day?","actions":[
             {"id":"tue","label":"Tuesday","kind":"value","value":"tue"},
             {"id":"thu","label":"Thursday","kind":"value","value":"thu"}]},
           {"id":"place","question":"Where?","actions":[
             {"id":"office","label":"Office","kind":"value","value":{"site":"office"}},
             {"id":"park","label":"Park","kind":"value","value":{"site":"park"}},
             {"id":"elsewhere","label":"Somewhere else","kind":"text"}]}]}},
        """
        let spliced = text
            .replacingOccurrences(of: "\"requestOrder\": [", with: "\"requestOrder\": [\"groups-01\", ")
            .replacingOccurrences(of: "\"requests\": [", with: "\"requests\": [" + grouped)
        return try FixtureSet.parse(Data(spliced.utf8), rules: rules)
    }
    #endif

    var openRequests: [FixtureRequest] {
        fixtures.requests.filter { request in
            guard let session = sessions[request.key] else { return false }
            if case .terminal = session.lifecycle { return false }
            return true
        }
    }

    var resolvedRequests: [FixtureRequest] {
        fixtures.requests.filter { request in
            guard let session = sessions[request.key] else { return false }
            if case .terminal = session.lifecycle { return true }
            return false
        }
    }

    func request(for key: RequestKey) -> FixtureRequest? {
        fixtures.requests.first(where: { $0.key == key })
    }

    func session(for key: RequestKey) -> RequestSession? {
        sessions[key]
    }

    func statusLabel(for key: RequestKey) -> String {
        guard let lifecycle = sessions[key]?.lifecycle else { return "Open" }
        switch lifecycle {
        case .open: return "Open"
        case .pending: return "Pending"
        case let .terminal(terminal, _): return terminal.state.rawValue.capitalized
        }
    }

    func selectRequest(_ key: RequestKey?) {
        guard let key else {
            selectedRequestKey = nil
            return
        }
        guard request(for: key) != nil else { return }
        selectedRequestKey = key
    }

    func inputDraft(for key: RequestKey, inputID: ExactText) -> InputDraft? {
        sessions[key]?.draft.inputs[inputID]
    }

    func compatibilityActionSelected(for key: RequestKey) -> ExactText? {
        sessions[key]?.draft.compatibility.selectedActionID
    }

    func selectAction(_ actionID: ExactText, inputID: ExactText?, for key: RequestKey) {
        guard let request = request(for: key), var session = sessions[key], case .open = session.lifecycle else { return }
        switch request.interface {
        case let .sender(document):
            guard let inputID, let input = document.input(withID: inputID),
                  case let .response(actions) = input.kind,
                  let action = actions.first(where: { $0.id == actionID }) else { return }
            var draft = session.draft.inputs[inputID] ?? InputDraft.initial(for: input)
            draft.selectedActionID = actionID
            if case .text = action.kind, draft.textByActionID[actionID] == nil {
                draft.textByActionID[actionID] = ExactText("")
            }
            session.draft.inputs[inputID] = draft
        case let .compatibility(form):
            guard inputID == nil, form.action(withID: actionID) != nil else { return }
            session.draft.compatibility.selectedActionID = actionID
            if form.action(withID: actionID)?.kind == .text,
               session.draft.compatibility.textByActionID[actionID] == nil {
                session.draft.compatibility.textByActionID[actionID] = ExactText("")
            }
        case let .groups(form):
            guard let inputID, let group = form.group(withID: inputID),
                  let action = group.form.action(withID: actionID) else { return }
            var draft = session.draft.inputs[inputID] ?? InputDraft()
            draft.selectedActionID = actionID
            if action.kind == .text, draft.textByActionID[actionID] == nil {
                draft.textByActionID[actionID] = ExactText("")
            }
            session.draft.inputs[inputID] = draft
        case .unsupported:
            return
        }
        persistDraft(session.draft, for: key)
    }

    func textDraft(for key: RequestKey, inputID: ExactText?, actionID: ExactText?) -> ExactText {
        guard let request = request(for: key), let session = sessions[key] else { return ExactText("") }
        if let inputID, let input = session.draft.inputs[inputID] {
            if let actionID { return input.textByActionID[actionID] ?? ExactText("") }
            return input.text ?? ExactText("")
        }
        if case .compatibility = request.interface, let actionID {
            return session.draft.compatibility.textByActionID[actionID] ?? ExactText("")
        }
        return ExactText("")
    }

    func updateText(_ text: String, for key: RequestKey, inputID: ExactText?, actionID: ExactText?) {
        guard let request = request(for: key), var session = sessions[key], case .open = session.lifecycle else { return }
        if case let .sender(document) = request.interface, let inputID,
           let descriptor = document.input(withID: inputID), var draft = session.draft.inputs[inputID] {
            switch descriptor.kind {
            case .text where actionID == nil:
                draft.text = ExactText(text)
            case let .response(actions) where actionID != nil:
                guard let action = actions.first(where: { $0.id == actionID }), case .text = action.kind,
                      draft.selectedActionID == actionID else { return }
                draft.textByActionID[action.id] = ExactText(text)
            default:
                return
            }
            session.draft.inputs[inputID] = draft
        } else if case let .compatibility(form) = request.interface,
                  inputID == nil, let actionID,
                  let action = form.action(withID: actionID),
                  action.kind == .text || (answerRules.choiceNotes && AnswerForm.isChoice(action)),
                  session.draft.compatibility.selectedActionID == actionID {
            session.draft.compatibility.textByActionID[actionID] = ExactText(text)
        } else {
            return
        }
        persistDraft(session.draft, for: key)
    }

    func coordinateText(for key: RequestKey, inputID: ExactText, horizontal: Bool) -> String {
        guard let input = sessions[key]?.draft.inputs[inputID] else { return "" }
        let raw = horizontal ? input.horizontalText : input.verticalText
        if let raw { return raw.rawValue }
        let coordinate = horizontal ? input.point?.x : input.point?.y
        return coordinate.map(String.init) ?? ""
    }

    func setPoint(_ point: PointValue, for key: RequestKey, inputID: ExactText) {
        guard (0...1000).contains(point.x), (0...1000).contains(point.y),
              let request = request(for: key), case let .sender(document) = request.interface,
              document.input(withID: inputID).map({ if case .point = $0.kind { return true }; return false }) == true,
              var session = sessions[key], case .open = session.lifecycle,
              var draft = session.draft.inputs[inputID] else { return }
        draft.point = point
        draft.horizontalText = ExactText(String(point.x))
        draft.verticalText = ExactText(String(point.y))
        session.draft.inputs[inputID] = draft
        persistDraft(session.draft, for: key)
    }

    func updateCoordinate(_ text: String, horizontal: Bool, for key: RequestKey, inputID: ExactText) {
        guard let request = request(for: key), case let .sender(document) = request.interface,
              document.input(withID: inputID).map({ if case .point = $0.kind { return true }; return false }) == true,
              var session = sessions[key], case .open = session.lifecycle,
              var draft = session.draft.inputs[inputID], draft.point != nil else { return }
        if horizontal {
            draft.horizontalText = ExactText(text)
        } else {
            draft.verticalText = ExactText(text)
        }
        session.draft.inputs[inputID] = draft
        persistDraft(session.draft, for: key)
    }

    func cancelDraft(for key: RequestKey) {
        guard let session = sessions[key], case .open = session.lifecycle,
              let port, let selector = try? boundSelector(for: key) else { return }
        do {
            try port.cancelDraft(context: port.context, selector: selector)
            refreshSnapshot()
            persistenceError = nil
        } catch {
            persistenceError = error.localizedDescription
        }
    }

    func canSend(for key: RequestKey) -> Bool {
        guard let session = sessions[key], case .open = session.lifecycle else { return false }
        if session.draft.noCommentSelected {
            return canSendNoCommentLocally(for: key)
        }
        guard let port, let records = typedRecords(for: key, draft: session.draft),
              let selector = try? boundSelector(for: key) else {
            return false
        }
        do {
            _ = try port.preview(context: port.context, selector: selector, inputs: records)
            return true
        } catch {
            return false
        }
    }

    func canSendNoCommentLocally(for key: RequestKey) -> Bool {
        guard let presentationStore, !presentationStore.isReadOnly,
              let request = presentationStore.request(for: key),
              request.inboxStateIsCurrent, !presentationStore.isRetracted(key),
              request.lifecycleStatus == .open, request.intentReceipt == nil,
              request.informationalSeenStatus == nil,
              !request.noCommentUnavailable else { return false }
        return true
    }

    @discardableResult
    func sendNoCommentLocally(for key: RequestKey, selectionIsLocal: Bool = false) -> Bool {
        guard canSendNoCommentLocally(for: key), let port,
              let selector = try? boundSelector(for: key) else { return false }
        if !selectionIsLocal {
            guard presentationStore?.flushPendingDraft(for: key) ?? true else { return false }
        }
        refreshSnapshot()
        do {
            _ = try port.submitNoComment(context: port.context,
                                         selector: selector,
                                         intentID: UUID(),
                                         discardDraft: selectionIsLocal)
            refreshSnapshot()
            persistenceError = nil
            return true
        } catch {
            persistenceError = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func sendSelectedAnswer(for key: RequestKey,
                            answerDraft: RequestDraft? = nil,
                            explicitCompatibilityAction: ExactText? = nil) -> Bool {
        if answerDraft == nil {
            guard presentationStore?.flushPendingDraft(for: key) ?? true else { return false }
        }
        refreshSnapshot()
        guard let session = sessions[key], case .open = session.lifecycle else { return false }
        let draft = answerDraft ?? session.draft
        if draft.noCommentSelected {
            return sendNoCommentLocally(for: key, selectionIsLocal: answerDraft != nil)
        }
        guard let port, let records = typedRecords(for: key, draft: draft,
                                                   explicitCompatibilityAction: explicitCompatibilityAction),
              let selector = try? boundSelector(for: key) else { return false }
        do {
            let intent = SubmitIntent(context: port.context,
                                      selector: selector,
                                      intentID: UUID(),
                                      inputs: records,
                                      persistAnswerDraft: answerDraft == nil)
            _ = try port.submit(intent)
            refreshSnapshot()
            return true
        } catch {
            persistenceError = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func simulateTerminal(for key: RequestKey, scenario: DemoTerminalScenario) -> Bool {
        refreshSnapshot()
        guard let store = domainStore, let session = sessions[key],
              case let .pending(submission) = session.lifecycle else { return false }
        let terminal: FixtureTerminal
        switch scenario {
        case .ownOperationAccepted:
            // A choice answered with a note is served back as the choice and its
            // note (`features.choice_notes`).
            var outcome: AccountAnswerOutcome?
            if let request = request(for: key), case let .compatibility(form) = request.interface {
                for input in submission.typedInputs {
                    if case let .compatibilityChoiceNote(action, note) = input, let chosen = form.action(withID: action) {
                        outcome = .choice(id: action, label: chosen.label, note: note)
                    }
                }
            }
            // A grouped answer is served back one answer per question, in the
            // request's group order.
            if let request = request(for: key), case let .groups(form) = request.interface {
                let outcomes = form.groups.compactMap { group -> AccountGroupAnswerOutcome? in
                    for input in submission.typedInputs {
                        switch input {
                        case let .responseValue(id, action) where id == group.id:
                            guard let chosen = group.form.action(withID: action) else { return nil }
                            return AccountGroupAnswerOutcome(id: id, answer: .choice(id: action, label: chosen.label))
                        case let .responseNote(id, action, note) where id == group.id:
                            guard let chosen = group.form.action(withID: action) else { return nil }
                            return AccountGroupAnswerOutcome(id: id, answer: .choice(id: action, label: chosen.label, note: note))
                        case let .responseText(id, _, text) where id == group.id:
                            return AccountGroupAnswerOutcome(id: id, answer: .reply(text))
                        default: continue
                        }
                    }
                    return nil
                }
                if !outcomes.isEmpty { outcome = .groups(outcomes) }
            }
            terminal = FixtureTerminal(state: submission.isNoComment ? .noComment : .answered,
                                       evidenceLabel: "simulated success for this original operation",
                                       authorizedAnswer: submission.answer,
                                       ownOutcome: .accepted,
                                       accountAnswerOutcome: outcome)
        case .answerOutcomeUnconfirmed:
            terminal = FixtureTerminal(state: .answered,
                                       evidenceLabel: "simulated closure without this operation's result",
                                       authorizedAnswer: nil,
                                       ownOutcome: .unconfirmed)
        case .cleared, .expired, .superseded:
            terminal = FixtureTerminal(state: scenario.state,
                                       evidenceLabel: "simulated terminal lifecycle without this operation's result",
                                       authorizedAnswer: nil,
                                       ownOutcome: .unconfirmed)
        }
        do {
            try store.recordFixtureTerminal(terminal, for: key, context: profileContext)
            refreshSnapshot()
            persistenceError = nil
            return true
        } catch {
            persistenceError = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func simulateResolution(for key: RequestKey) -> Bool {
        simulateTerminal(for: key, scenario: .answerOutcomeUnconfirmed)
    }

    private func persistDraft(_ draft: RequestDraft, for key: RequestKey) {
        guard let domainStore, let selector = try? boundSelector(for: key) else { return }
        do {
            try domainStore.saveDraft(draft, selector: selector, context: profileContext)
            refreshSnapshot()
            persistenceError = nil
        } catch {
            persistenceError = error.localizedDescription
        }
    }

    private func refreshSnapshot() {
        guard let domainStore else { return }
        do {
            snapshot = try domainStore.snapshot(context: profileContext)
        } catch {
            persistenceError = error.localizedDescription
        }
    }

    func refreshFromDurableStore() {
        refreshSnapshot()
    }

    private func boundSelector(for key: RequestKey) throws -> BoundDocumentSelector {
        if let cached = selectors[key] { return cached }
        guard let domainStore else { throw AttentionStoreError.persistence("The durable store is unavailable.") }
        let selector = try domainStore.selector(for: key, context: profileContext)
        selectors[key] = selector
        return selector
    }

    private func typedRecords(for key: RequestKey,
                              draft: RequestDraft,
                              explicitCompatibilityAction: ExactText? = nil) -> [TypedInputRecord]? {
        guard let request = request(for: key) else { return nil }
        switch request.interface {
        case let .sender(document):
            var records: [TypedInputRecord] = []
            for input in document.inputs {
                guard let inputDraft = draft.inputs[input.id] else { return nil }
                switch input.kind {
                case let .response(actions):
                    guard let actionID = inputDraft.selectedActionID,
                          let action = actions.first(where: { $0.id == actionID }) else { return nil }
                    if case .value = action.kind {
                        records.append(.responseValue(input: input.id, action: actionID))
                    } else {
                        guard let text = inputDraft.textByActionID[actionID] else { return nil }
                        records.append(.responseText(input: input.id, action: actionID, text: text))
                    }
                case .text:
                    guard let text = inputDraft.text else { return nil }
                    records.append(.text(input: input.id, text: text))
                case .point:
                    guard !inputDraft.hasInvalidCoordinateEntry,
                          let point = inputDraft.effectivePoint else { return nil }
                    records.append(.point(input: input.id, point: point))
                }
            }
            return records
        case let .compatibility(form):
            guard let actionID = explicitCompatibilityAction ?? draft.compatibility.selectedActionID,
                  let action = form.action(withID: actionID) else { return nil }
            if action.kind == .value {
                if answerRules.choiceNotes, AnswerForm.isChoice(action),
                   let note = draft.compatibility.textByActionID[actionID],
                   note.rawValue.contains(where: { !$0.isWhitespace }) {
                    return [.compatibilityChoiceNote(action: actionID, note: note)]
                }
                return [.compatibilityValue(action: actionID)]
            }
            guard let text = draft.compatibility.textByActionID[actionID] else { return nil }
            return [.compatibilityText(action: actionID, text: text)]
        case let .groups(form):
            var records: [TypedInputRecord] = []
            for group in form.groups {
                guard let groupDraft = draft.inputs[group.id],
                      let actionID = groupDraft.selectedActionID,
                      let action = group.form.action(withID: actionID) else { return nil }
                if action.kind == .value {
                    if let note = groupDraft.note, note.rawValue.contains(where: { !$0.isWhitespace }) {
                        records.append(.responseNote(input: group.id, action: actionID, note: note))
                    } else {
                        records.append(.responseValue(input: group.id, action: actionID))
                    }
                } else {
                    guard let text = groupDraft.textByActionID[actionID],
                          text.rawValue.contains(where: { !$0.isWhitespace }) else { return nil }
                    records.append(.responseText(input: group.id, action: actionID, text: text))
                }
            }
            return records
        case .unsupported:
            return nil
        }
    }
}
