import AttentionDomain
import HarklightNativeRelay
import Observation
import SwiftUI
import UIKit

/// The shared appearance of editable answer fields, matching the request text input.
struct AnswerFieldStyle: ViewModifier {
    let colors: HarklightMessageColors
    /// Space between the field's edge and its text.
    static let inset: CGFloat = 12

    static func prompt(_ title: String, colors: HarklightMessageColors) -> Text {
        Text(title).foregroundColor(colors.secondary)
    }

    func body(content: Content) -> some View {
        content
            .modifier(AnswerFieldText(colors: colors))
            .padding(Self.inset)
            .modifier(AnswerFieldSurface(colors: colors))
    }
}

/// The text of an answer field: its type, color and cursor.
struct AnswerFieldText: ViewModifier {
    let colors: HarklightMessageColors

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .harklightType(.messageBody, scalesWithMessageText: true)
            .foregroundStyle(colors.text)
            .tint(colors.text)
    }
}

/// The white surface and border of an answer field.
struct AnswerFieldSurface: ViewModifier {
    let colors: HarklightMessageColors

    func body(content: Content) -> some View {
        content
            .background(colors.field, in: RoundedRectangle(cornerRadius: HarklightDesignSystem.shape(.small)))
            .overlay(RoundedRectangle(cornerRadius: HarklightDesignSystem.shape(.small))
                .strokeBorder(colors.line, lineWidth: HarklightDesignSystem.shape(.lineWidth)))
    }
}

extension View {
    /// Cancels a `TextEditor`'s built-in text insets (its text view's 5 point
    /// line-fragment padding and 8 point container inset), so its text sits
    /// where `AnswerFieldStyle` places a text field's text.
    func cancelingTextEditorInsets() -> some View {
        padding(.horizontal, -5).padding(.vertical, -8)
    }
}

/// The card around a choice and what belongs to it (its label with Other's
/// written reply or a choice's note): one fill and one border for the unit,
/// the border in the type color once the choice is picked.
struct ChoiceCardSurface: ViewModifier {
    let selected: Bool
    let colors: HarklightMessageColors
    /// Off where a sender style gives the choice the system button surface.
    var drawsSurface = true
    var unselectedDash: [CGFloat] = []

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: HarklightDesignSystem.shape(.card))
        content
            .background {
                if drawsSurface {
                    shape.fill(selected ? colors.pickedFill : colors.raised)
                }
            }
            .clipShape(shape)
            .overlay {
                if drawsSurface {
                    shape.strokeBorder(selected ? colors.beam : colors.line,
                                       style: StrokeStyle(lineWidth: HarklightDesignSystem.shape(.lineWidth),
                                                          dash: selected ? [] : unselectedDash))
                }
            }
    }
}

struct SeenActionPresentation: Equatable {
    let status: InformationalSeenStatus

    var isPending: Bool { status == .pending }
    var isCompleted: Bool { status == .confirmed }

    var title: LocalizedStringResource {
        switch status {
        case .pending: "Pending"
        case .confirmed: "Seen"
        case .available, .resolvedWithoutSeen: "Seen"
        }
    }

    var symbolName: String {
        switch status {
        case .pending: "clock"
        case .confirmed: "checkmark"
        case .available, .resolvedWithoutSeen: "checkmark"
        }
    }

    var accessibilityLabel: LocalizedStringResource {
        switch status {
        case .pending: "Seen pending confirmation"
        case .confirmed: "Seen with green checkmark"
        case .available, .resolvedWithoutSeen: "Mark as seen"
        }
    }

    var accessibilityValue: LocalizedStringResource {
        switch status {
        case .pending: "Pending"
        case .confirmed: "Completed"
        case .available, .resolvedWithoutSeen: "Available"
        }
    }
}

enum SharedAnswerPresentation {
    struct Row: Identifiable {
        let id: ExactText
        let name: String
        let answer: String
        /// The person's note on a chosen answer (`features.choice_notes`).
        var note: String? = nil
        /// Files the person attached to their answer.
        var files: [ConversationFile] = []
    }

    /// A UI/1 answer shows the picks its `selections` name, with their
    /// notes, mapped onto the request's screen; never the raw result.
    static func rows(in shared: APISharedItem, projection: AdmittedRequestProjection? = nil) -> [Row] {
        shared.answers.compactMap { entry in
            guard let answer = entry.terminal.answer else { return nil }
            let speaker = entry.terminal.speaker
            let name = shared.members.first { $0.person.id == entry.personID }?.person.displayName
                ?? speaker?.displayName
            guard let name else { return nil }
            let picks = projection.flatMap { projection in
                RequestDraft.answered(selections: entry.terminal.selections, projection: projection)
                    .map { (answer: $0, projection: projection) }
            }
            let summary: String = switch answer.kind {
            case "no_comment": String(localized: "No comment")
            case "choice": answer.label?.rawValue ?? String(localized: "Answered")
            case "reply": answer.text?.rawValue ?? String(localized: "Answered")
            case "default":
                answer.text?.rawValue ?? answer.value?.jsonString ?? String(localized: "Answered by default")
            case "result": picks.flatMap { AnswerConfirmationText.formatted($0.answer, projection: $0.projection) }
                ?? String(localized: "Answered")
            case "groups": groupsText(answer, projection: projection) ?? String(localized: "Answered")
            default: String(localized: "Answered")
            }
            let note = answer.kind == "choice" ? answer.note?.rawValue
                : answer.kind == "result" ? picks.flatMap { AnswerConfirmationText.notes($0.answer, projection: $0.projection) }
                : nil
            return Row(id: entry.personID, name: name.rawValue, answer: summary, note: note,
                       files: entry.terminal.files?.map(ServerModelV2Projection.file) ?? [])
        }
    }

    /// A grouped answer shows each question with its pick, note or Other
    /// text, as the person's own answered card does.
    private static func groupsText(_ answer: APIAnswer, projection: AdmittedRequestProjection?) -> String? {
        guard case let .groups(outcomes)? = ServerModelV2Projection.answerOutcome(answer) else { return nil }
        let rows = AnsweredGroup.rows(outcomes: outcomes, projection: projection)
        return rows.isEmpty ? nil : AnsweredGroup.text(rows)
    }
}

enum AnswerConfirmationText {
    /// The note under a chosen answer, when the person added one.
    static func note(accountAnswerOutcome: AccountAnswerOutcome?) -> String? {
        guard case let .some(.choice(_, _, note)) = accountAnswerOutcome,
              let note, !note.rawValue.isEmpty else { return nil }
        return note.rawValue
    }

    static func formatted(accountAnswerOutcome: AccountAnswerOutcome?,
                         submittedAnswer: RequestDraft?,
                         projection: AdmittedRequestProjection,
                         defaultAnswerAction: ProjectedActionReference? = nil) -> String? {
        switch accountAnswerOutcome {
        case let .some(.reply(text)):
            if !text.rawValue.isEmpty { return text.rawValue }
        case let .some(.defaultAnswer(_, text)):
            if let text, !text.rawValue.isEmpty { return text.rawValue }
            if let defaultAnswerAction,
               let action = projectedAction(defaultAnswerAction, in: projection) {
                return action.label.rawValue
            }
            return nil
        case let .some(.choice(_, label, _)):
            return label.rawValue
        case let .some(.groups(outcomes)):
            let rows = AnsweredGroup.rows(outcomes: outcomes, projection: projection)
            if !rows.isEmpty { return AnsweredGroup.text(rows) }
        case .some(.result):
            // Shown as today's answered-with-result: the answer given here, if any.
            break
        case .some(.noComment), .some(.seen):
            return nil
        case .none:
            break
        }

        guard let submittedAnswer, !submittedAnswer.noCommentSelected else { return nil }
        return formatted(submittedAnswer, projection: projection)
    }

    /// The notes on a UI/1 answer's picks (`features.ui1_selections`), in
    /// input order, one per line. Nil when no pick has one.
    static func notes(_ answer: RequestDraft?, projection: AdmittedRequestProjection) -> String? {
        guard let answer, !answer.noCommentSelected, case let .sender(sender) = projection else { return nil }
        let notes = sender.inputs.compactMap { input -> String? in
            guard case .response = input.kind,
                  let note = answer.inputs[input.id]?.note?.rawValue
                      .trimmingCharacters(in: .whitespacesAndNewlines),
                  !note.isEmpty else { return nil }
            return note
        }
        return notes.isEmpty ? nil : notes.joined(separator: "\n")
    }

    static func formatted(_ answer: RequestDraft,
                          projection: AdmittedRequestProjection) -> String? {
        switch projection {
        case let .compatibility(actions):
            return actionText(answer.compatibility.selectedActionID,
                              textByActionID: answer.compatibility.textByActionID,
                              actions: actions)
        case let .sender(sender):
            var lines: [String] = []
            for input in sender.inputs {
                guard let draft = answer.inputs[input.id] else { continue }
                let value: String?
                var includeInputLabel = true
                switch input.kind {
                case let .response(actions):
                    value = actionText(draft.selectedActionID,
                                       textByActionID: draft.textByActionID,
                                       actions: actions)
                case .text:
                    value = draft.text?.rawValue.isEmpty == false ? draft.text?.rawValue : nil
                case .point:
                    guard let point = draft.effectivePoint else { continue }
                    let coordinates = "Horizontal \(point.x), vertical \(point.y)"
                    if let label = pointResultLabel(in: sender.scene, matching: point) {
                        value = "\(label)\n\(coordinates)"
                        includeInputLabel = false
                    } else {
                        value = coordinates
                    }
                }
                guard let value else { continue }
                if sender.inputs.count > 1 && input.label.rawValue != "Response" && includeInputLabel {
                    lines.append("\(input.label.rawValue)\n\(value)")
                } else {
                    lines.append(value)
                }
            }
            return lines.isEmpty ? nil : lines.joined(separator: "\n")
        case .groups:
            let rows = AnsweredGroup.rows(answer: answer, projection: projection)
            return rows.isEmpty ? nil : AnsweredGroup.text(rows)
        case .unsupported:
            return nil
        }
    }

    fileprivate static func actionText(_ selectedActionID: ExactText?,
                                   textByActionID: [ExactText: ExactText],
                                   actions: [ProjectedAction]) -> String? {
        if let selectedActionID,
           let action = actions.first(where: { $0.id == selectedActionID }) {
            if action.kind == .text,
               let text = textByActionID[selectedActionID], !text.rawValue.isEmpty {
                return text.rawValue
            }
            return action.label.rawValue
        }
        for action in actions where action.kind == .text {
            if let text = textByActionID[action.id], !text.rawValue.isEmpty {
                return text.rawValue
            }
        }
        return nil
    }

    private static func projectedAction(_ reference: ProjectedActionReference,
                                        in projection: AdmittedRequestProjection) -> ProjectedAction? {
        switch projection {
        case let .compatibility(actions) where reference.inputID == nil:
            return actions.first { $0.id == reference.actionID }
        case let .sender(sender):
            guard let inputID = reference.inputID,
                  let input = sender.inputs.first(where: { $0.id == inputID }),
                  case let .response(actions) = input.kind else { return nil }
            return actions.first { $0.id == reference.actionID }
        case let .groups(groups):
            guard let inputID = reference.inputID,
                  let group = groups.first(where: { $0.id == inputID }) else { return nil }
            return group.actions.first { $0.id == reference.actionID }
        case .compatibility, .unsupported:
            return nil
        }
    }

    private static func pointResultLabel(in node: ProjectedSceneNode,
                                         matching point: PointValue) -> String? {
        switch node.kind {
        case let .resultPoint(_, label, result) where result == point:
            return label.rawValue
        case let .stack(_, children), let .grid(_, children):
            for child in children {
                if let label = pointResultLabel(in: child, matching: point) { return label }
            }
            return nil
        default:
            return nil
        }
    }
}

/// A picked picture choice, shown in the answered card by its picture and label.
struct AnsweredPicture: Equatable, Identifiable {
    let actionID: ExactText
    let label: String
    let illustration: SenderIllustration

    var id: ExactText { actionID }
}

enum AnsweredPictureChoice {
    /// The picture choices this device's accepted answer picked, in input
    /// order. Empty when there is no local answer or none of its picks has a
    /// picture, so the card shows what it showed before.
    static func pictures(acceptedOwnAnswer: RequestDraft?,
                         projection: AdmittedRequestProjection) -> [AnsweredPicture] {
        guard let acceptedOwnAnswer, !acceptedOwnAnswer.noCommentSelected,
              case let .sender(sender) = projection else { return [] }
        return sender.inputs.compactMap { input in
            guard case let .response(actions) = input.kind,
                  let actionID = acceptedOwnAnswer.inputs[input.id]?.selectedActionID,
                  let action = actions.first(where: { $0.id == actionID }),
                  action.kind == .value,
                  let illustrationID = action.illustrationID,
                  let illustration = sender.illustrations.first(where: { $0.id == illustrationID })
            else { return nil }
            return AnsweredPicture(actionID: action.id, label: action.label.rawValue,
                                   illustration: illustration)
        }
    }
}

/// One question of an answered grouped request, as the answered card shows
/// it: the question, its answer (the chosen choice's label or the Other
/// text) and the note on a chosen choice.
struct AnsweredGroup: Equatable, Identifiable {
    let id: ExactText
    let question: String
    let answer: String
    let note: String?

    /// From the Server's `groups` outcome, so every device shows the same
    /// answer. Questions come from the request; an outcome for a question the
    /// request doesn't have still shows its answer.
    static func rows(outcomes: [AccountGroupAnswerOutcome],
                     projection: AdmittedRequestProjection?) -> [AnsweredGroup] {
        let groups: [ProjectedChoiceGroup]
        if case let .groups(projected)? = projection { groups = projected } else { groups = [] }
        return outcomes.compactMap { outcome in
            let question = groups.first(where: { $0.id == outcome.id })?.question.rawValue ?? ""
            switch outcome.answer {
            case let .choice(_, label, note):
                let note = note?.rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
                return AnsweredGroup(id: outcome.id, question: question, answer: label.rawValue,
                                     note: note?.isEmpty == false ? note : nil)
            case let .reply(text):
                return AnsweredGroup(id: outcome.id, question: question, answer: text.rawValue, note: nil)
            default:
                return nil
            }
        }
    }

    /// From an answer given on this device, before the Server's outcome.
    static func rows(answer: RequestDraft, projection: AdmittedRequestProjection) -> [AnsweredGroup] {
        guard !answer.noCommentSelected, case let .groups(groups) = projection else { return [] }
        return groups.compactMap { group in
            guard let draft = answer.inputs[group.id],
                  let text = AnswerConfirmationText.actionText(draft.selectedActionID,
                                                               textByActionID: draft.textByActionID,
                                                               actions: group.actions) else { return nil }
            let selectedIsChoice = draft.selectedActionID.flatMap { id in
                group.actions.first(where: { $0.id == id })
            }?.kind == .value
            let note = selectedIsChoice
                ? draft.note?.rawValue.trimmingCharacters(in: .whitespacesAndNewlines) : nil
            return AnsweredGroup(id: group.id, question: group.question.rawValue, answer: text,
                                 note: note?.isEmpty == false ? note : nil)
        }
    }

    /// The rows as plain text: each question, then its answer and note.
    static func text(_ rows: [AnsweredGroup]) -> String {
        rows.map { row in
            [row.question, row.answer, row.note].compactMap { $0?.isEmpty == false ? $0 : nil }
                .joined(separator: "\n")
        }.joined(separator: "\n\n")
    }
}

struct AnswerConfirmationCard: View {
    /// Nil when the check and the answer say it all, as for a confirmed answer.
    let title: LocalizedStringResource?
    let answer: String?
    let identifier: String
    let accessibilityValue: LocalizedStringResource
    let symbolName: String?
    var answerIdentifier: String? = nil
    /// The person's note under the chosen answer.
    var note: String? = nil
    var showsSentMark = false
    /// The answer is still sending: the mark spins in place of the check,
    /// and becomes the check when the Server confirms it.
    var sending = false
    /// Picked picture choices, each shown by its picture under the answer.
    var pictures: [AnsweredPicture] = []
    var deliveredFiles: [ConversationFile] = []
    var pictureLoader: SenderPictureLoader? = nil
    /// A grouped request's answer, one row per question. When present it is
    /// shown in place of `answer` and `note`.
    var groups: [AnsweredGroup] = []
    /// Files attached to the whole answer, shown under its note.
    var files: [ConversationFile] = []
    var fileStorage: ConversationFileStorage? = nil
    var fileLoader: SenderPictureLoader? = nil

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.harklightMessageType) private var messageType

    private var messageColors: HarklightMessageColors {
        HarklightDesignSystem.palette(for: colorScheme).message(messageType)
    }

    private func groupRow(_ row: AnsweredGroup) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if !row.question.isEmpty {
                Text(MessageMarkdown.attributed(row.question))
                    .harklightType(.messageBody, scalesWithMessageText: true)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(messageColors.secondary)
                    .accessibilityIdentifier("\(answerIdentifier ?? "\(identifier)-answer")-group-\(row.id.rawValue)-question")
            }
            Text(row.answer)
                .harklightType(.messageBody, scalesWithMessageText: true)
                .fontWeight(.semibold)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .foregroundStyle(messageColors.text)
                .accessibilityIdentifier("\(answerIdentifier ?? "\(identifier)-answer")-group-\(row.id.rawValue)")
            if let note = row.note {
                Text(note)
                    .harklightType(.messageBody)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .foregroundStyle(messageColors.secondary)
                    .accessibilityIdentifier("\(answerIdentifier ?? "\(identifier)-answer")-group-\(row.id.rawValue)-note")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    @ScaledMetric(relativeTo: .caption) private var symbolWidth = HarklightDesignSystem.shape(.answeredCardSymbolWidth)
    private let symbolSpacing: CGFloat = HarklightDesignSystem.shape(.answeredCardSymbolGap)

    private func answerText(_ answer: String) -> some View {
        Text(answer)
            .harklightType(.messageBody, scalesWithMessageText: true)
            .fontWeight(.semibold)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(messageColors.text)
            .accessibilityIdentifier(answerIdentifier ?? "\(identifier)-answer")
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: HarklightDesignSystem.shape(.card))
        VStack(alignment: .leading, spacing: HarklightDesignSystem.shape(.answeredCardStackSpacing)) {
            HStack(alignment: .firstTextBaseline, spacing: symbolSpacing) {
                if let symbolName {
                    Group {
                        if sending || showsSentMark {
                            SubmissionStatusMark(state: sending ? .sending : .sent,
                                                 tint: messageColors.beam, sentSymbol: symbolName)
                        } else {
                            Image(systemName: symbolName)
                                .foregroundStyle(messageColors.beam)
                        }
                    }
                    .harklightScaledSystemFont(size: HarklightDesignSystem.shape(.answeredCardSymbolSize), weight: .semibold, relativeTo: .caption)
                    .frame(width: symbolWidth)
                }
                if let title {
                    Text(title)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(messageColors.text)
                } else if !groups.isEmpty, let first = groups.first {
                    groupRow(first)
                } else if let answer, !answer.isEmpty {
                    answerText(answer)
                }
            }

            if !groups.isEmpty {
                ForEach(title != nil ? groups : Array(groups.dropFirst())) { row in
                    groupRow(row)
                        .padding(.leading, symbolName == nil ? 0 : symbolWidth + symbolSpacing)
                }
            } else if title != nil, let answer, !answer.isEmpty {
                answerText(answer)
                    .padding(.leading, symbolName == nil ? 0 : symbolWidth + symbolSpacing)
            }
            ForEach(pictures) { picture in
                SenderIllustrationCanvas(illustration: picture.illustration, point: nil,
                                         deliveredFiles: deliveredFiles,
                                         pictureLoader: pictureLoader)
                    .frame(maxWidth: HarklightDesignSystem.shape(.answeredCardPictureMaxWidth),
                           alignment: .leading)
                    .clipShape(RoundedRectangle(cornerRadius: HarklightDesignSystem.shape(.small)))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, symbolName == nil ? 0 : symbolWidth + symbolSpacing)
                    // The canvas hides itself; this element speaks for the picture.
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(.isImage)
                    .accessibilityLabel(picture.illustration.label.rawValue)
                    .accessibilityIdentifier("\(answerIdentifier ?? "\(identifier)-answer")-picture-\(picture.actionID.rawValue)")
            }
            if groups.isEmpty, let note, !note.isEmpty {
                Text(note)
                    .harklightType(.messageBody)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .foregroundStyle(messageColors.secondary)
                    .padding(.leading, symbolName == nil ? 0 : symbolWidth + symbolSpacing)
                    .accessibilityIdentifier("\(answerIdentifier ?? "\(identifier)-answer")-note")
            }
            if !files.isEmpty {
                AnswerFilesList(files: files, identifier: answerIdentifier ?? "\(identifier)-answer",
                                storage: fileStorage, loader: fileLoader)
                    .padding(.leading, symbolName == nil ? 0 : symbolWidth + symbolSpacing)
            }
        }
        .padding(HarklightDesignSystem.shape(.answeredCardPadding))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(messageColors.pickedFill, in: shape)
        .overlay(shape.strokeBorder(messageColors.beam, lineWidth: HarklightDesignSystem.shape(.lineWidth)))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier)
        .accessibilityValue(Text(accessibilityValue))
    }
}

/// True while a live text field has keyboard focus. Foreground notices defer
/// while this is set, because presenting over a field resigns first responder.
struct ReplyEditorFocusKey: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

struct ReplyEditorTarget: Hashable {
    let inputID: String?
    let actionID: String
    var isInputText: Bool = false
    /// The note on a UI/1 response pick (`features.ui1_selections`).
    var isNote: Bool = false

    func replyText(in draft: RequestDraft) -> String {
        guard let inputID else {
            return draft.compatibility.textByActionID[ExactText(actionID)]?.rawValue ?? ""
        }
        let input = draft.inputs[ExactText(inputID)]
        if isNote { return input?.note?.rawValue ?? "" }
        return input?.textByActionID[ExactText(actionID)]?.rawValue ?? ""
    }

    var fieldIdentifier: String {
        if let inputID { "request-input-\(inputID)-response" }
        else { "request-compatibility-\(actionID)-response" }
    }

    var summaryIdentifier: String {
        if let inputID { "request-input-\(inputID)-reply-\(actionID)" }
        else { "request-compatibility-reply-\(actionID)" }
    }

    var editorCardIdentifier: String { "\(fieldIdentifier)-card" }
}

/// Choice rendering needs selection and text presence, not each edited character.
struct ReplyEditorChoiceState: Equatable {
    let selectedActionID: ExactText?
    let actionsWithText: Set<ExactText>

    init(selectedActionID: ExactText?, textByActionID: [ExactText: ExactText]) {
        self.selectedActionID = selectedActionID
        actionsWithText = Set(textByActionID.compactMap { $0.value.rawValue.isEmpty ? nil : $0.key })
    }

    init(_ draft: CompatibilityDraft) {
        self.init(selectedActionID: draft.selectedActionID, textByActionID: draft.textByActionID)
    }

    init(_ draft: InputDraft) {
        self.init(selectedActionID: draft.selectedActionID, textByActionID: draft.textByActionID)
    }
}

@MainActor
@Observable
final class ReplyEditorDraftSession {
    let requestKey: RequestKey
    private(set) var requestRevision: UInt64
    private(set) var canSubmitFromSnapshot: Bool
    private(set) var draft: RequestDraft
    private(set) var compatibilityChoices: ReplyEditorChoiceState
    private(set) var inputChoices: [ExactText: ReplyEditorChoiceState]
    private(set) var noCommentSelected: Bool
    private(set) var hasLocalChanges = false
    private(set) var earlierDraftText: String? = nil
    /// Files attached to the whole answer, beside its note or written reply.
    /// Kept with the session's text, so they leave with it.
    private(set) var attachments: [ConversationFile] = []
    @ObservationIgnored private var projection: AdmittedRequestProjection

    init(request: PresentedRequest, canSubmitFromSnapshot: Bool) {
        requestKey = request.key
        projection = request.projection
        requestRevision = request.requestRevision
        self.canSubmitFromSnapshot = canSubmitFromSnapshot
        let initialDraft = Self.initialDraft(for: request)
        draft = initialDraft
        compatibilityChoices = ReplyEditorChoiceState(initialDraft.compatibility)
        inputChoices = initialDraft.inputs.mapValues { ReplyEditorChoiceState($0) }
        noCommentSelected = initialDraft.noCommentSelected
    }

    func updateText(_ text: String, target: ReplyEditorTarget) {
        var updated = draft
        updated.noCommentSelected = false
        if let inputID = target.inputID {
            let input = ExactText(inputID)
            if target.isInputText {
                updated.inputs[input]?.text = ExactText(text)
            } else if target.isNote {
                updated.inputs[input]?.note = ExactText(text)
            } else {
                updated.inputs[input]?.textByActionID[ExactText(target.actionID)] = ExactText(text)
            }
        } else {
            updated.compatibility.textByActionID[ExactText(target.actionID)] = ExactText(text)
        }
        store(updated)
    }

    func selectAction(_ actionID: ExactText, inputID: ExactText?) {
        var updated = draft
        updated.noCommentSelected = false
        if let inputID {
            updated.inputs[inputID]?.selectedActionID = actionID
        } else {
            updated.compatibility.selectedActionID = actionID
        }
        store(updated)
    }

    func setPoint(_ point: PointValue, inputID: ExactText) {
        var updated = draft
        updated.noCommentSelected = false
        updated.inputs[inputID]?.point = point
        updated.inputs[inputID]?.horizontalText = ExactText(String(point.x))
        updated.inputs[inputID]?.verticalText = ExactText(String(point.y))
        store(updated)
    }

    func selectNoComment() {
        var updated = draft
        updated.noCommentSelected = true
        updated.compatibility.selectedActionID = nil
        for inputID in Array(updated.inputs.keys) {
            updated.inputs[inputID]?.selectedActionID = nil
        }
        store(updated)
    }

    /// Edit on a failed send: its sent answer becomes this session's edited draft.
    func restore(_ sent: RequestDraft, attachments sentFiles: [ConversationFile] = []) {
        store(sent)
        attachments = sentFiles
    }

    func appendAttachment(_ file: ConversationFile) {
        attachments.append(file)
        hasLocalChanges = true
    }

    func removeAttachment(_ id: ExactText) {
        attachments.removeAll { $0.id == id }
        hasLocalChanges = true
    }

    /// Images being prepared for this answer, shown until they arrive.
    private(set) var preparingAttachmentCount = 0
    /// Loads of picked photos still reading from the library, before
    /// preparation. Each load counts itself in and out, however it ends.
    var pickedPhotoLoads = 0
    /// Send waits for these, so every picked or pasted file goes with the answer.
    var isPreparingAttachments: Bool { preparingAttachmentCount > 0 || pickedPhotoLoads > 0 }
    /// Why the latest picked or pasted attachments could not all be added.
    private(set) var attachmentNotice: String?

    func beginPreparingAttachments(_ count: Int) {
        preparingAttachmentCount += count
        attachmentNotice = nil
    }

    func finishPreparingAttachments(_ count: Int, failures: [String], unreadable: Int) {
        preparingAttachmentCount = max(0, preparingAttachmentCount - count)
        var lines = failures
        if unreadable > 0 {
            lines.insert(unreadable == 1 ? "One selected image could not be opened."
                                         : "\(unreadable) selected images could not be opened.", at: 0)
        }
        attachmentNotice = lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// A revision changes the form, never ownership of the person's words.
    func adoptRequest(_ request: PresentedRequest, canSubmit: Bool) {
        guard request.key == requestKey else { return }
        if request.requestRevision != requestRevision, hasLocalChanges {
            let previousText = Self.savedText(draft, projection: projection)
            if !previousText.isEmpty {
                earlierDraftText = [earlierDraftText, previousText].compactMap { $0 }.joined(separator: "\n\n")
            }
            var updated = Self.initialDraft(for: request)
            switch (projection, request.projection) {
            case let (.compatibility(old), .compatibility(new)):
                let carried = Self.carryActions(InputDraft(selectedActionID: draft.compatibility.selectedActionID,
                    textByActionID: draft.compatibility.textByActionID), from: old, to: new)
                updated.compatibility = CompatibilityDraft(selectedActionID: carried.selectedActionID,
                    textByActionID: carried.textByActionID)
            case let (.sender(old), .sender(new)):
                for input in new.inputs {
                    guard let previous = old.inputs.first(where: { $0.id == input.id && $0.label == input.label }),
                          let value = draft.inputs[input.id] else { continue }
                    switch (previous.kind, input.kind) {
                    case let (.response(oldActions), .response(newActions)):
                        updated.inputs[input.id] = Self.carryActions(value, from: oldActions, to: newActions)
                    case (.text, .text): updated.inputs[input.id] = value
                    case (.point, .point) where previous.kind == input.kind:
                        updated.inputs[input.id] = value
                    default: break
                    }
                }
            case let (.groups(old), .groups(new)):
                // A question carries over when it is still asked the same way.
                for group in new {
                    guard let previous = old.first(where: { $0.id == group.id && $0.question == group.question }),
                          let value = draft.inputs[group.id] else { continue }
                    var carried = Self.carryActions(value, from: previous.actions, to: group.actions)
                    if carried.selectedActionID != nil { carried.note = value.note }
                    updated.inputs[group.id] = carried
                }
            default: break
            }
            replaceDraft(updated)
        } else if !hasLocalChanges {
            replaceDraft(Self.initialDraft(for: request))
        }
        requestRevision = request.requestRevision
        projection = request.projection
        canSubmitFromSnapshot = canSubmit
    }

    private static func carryActions(_ value: InputDraft, from old: [ProjectedAction],
                                     to new: [ProjectedAction]) -> InputDraft {
        var result = InputDraft()
        for action in new {
            guard old.contains(where: { $0.id == action.id && $0.label == action.label && $0.kind == action.kind }) else { continue }
            if value.selectedActionID == action.id { result.selectedActionID = action.id }
            if let text = value.textByActionID[action.id] { result.textByActionID[action.id] = text }
        }
        return result
    }

    private static func savedText(_ value: RequestDraft, projection: AdmittedRequestProjection) -> String {
        func actionLines(_ input: InputDraft, actions: [ProjectedAction]) -> [String] {
            actions.compactMap { action in
                if let text = input.textByActionID[action.id], !text.rawValue.isEmpty {
                    return "\(action.label.rawValue)\n\(text.rawValue)"
                }
                return input.selectedActionID == action.id ? action.label.rawValue : nil
            }
        }
        var lines: [String] = []
        switch projection {
        case let .compatibility(actions):
            lines = actionLines(InputDraft(selectedActionID: value.compatibility.selectedActionID,
                textByActionID: value.compatibility.textByActionID), actions: actions)
        case let .sender(sender):
            for input in sender.inputs {
                guard let draft = value.inputs[input.id] else { continue }
                let text: String
                switch input.kind {
                case .text: text = draft.text?.rawValue ?? ""
                case let .response(actions): text = actionLines(draft, actions: actions).joined(separator: "\n")
                case .point:
                    text = [draft.horizontalText?.rawValue, draft.verticalText?.rawValue].compactMap { $0 }.joined(separator: ", ")
                }
                if !text.isEmpty { lines.append("\(input.label.rawValue)\n\(text)") }
            }
        case let .groups(groups):
            for group in groups {
                guard let draft = value.inputs[group.id] else { continue }
                var text = actionLines(draft, actions: group.actions)
                if let note = draft.note?.rawValue, !note.isEmpty { text.append(note) }
                if !text.isEmpty { lines.append("\(group.question.rawValue)\n\(text.joined(separator: "\n"))") }
            }
        case .unsupported: break
        }
        if value.noCommentSelected { lines.append(String(localized: "No comment")) }
        return lines.joined(separator: "\n\n")
    }

    private func replaceDraft(_ updated: RequestDraft) {
        draft = updated
        let compatibility = ReplyEditorChoiceState(updated.compatibility)
        if compatibilityChoices != compatibility { compatibilityChoices = compatibility }
        let inputs = updated.inputs.mapValues { ReplyEditorChoiceState($0) }
        if inputChoices != inputs { inputChoices = inputs }
        if noCommentSelected != updated.noCommentSelected {
            noCommentSelected = updated.noCommentSelected
        }
    }

    private func store(_ updated: RequestDraft) {
        replaceDraft(updated)
        if !hasLocalChanges { hasLocalChanges = true }
    }

    private static func initialDraft(for request: PresentedRequest) -> RequestDraft {
        // A definitively failed send keeps showing what it sent until Edit or
        // another answer.
        if let sent = request.failedAnswer { return sent }
        var inputs: [ExactText: InputDraft] = [:]
        if case let .sender(sender) = request.projection {
            for input in sender.inputs {
                switch input.kind {
                case .text:
                    inputs[input.id] = InputDraft(text: ExactText(""))
                case .response(_), .point(_):
                    inputs[input.id] = InputDraft()
                }
            }
        }
        if case let .groups(groups) = request.projection {
            for group in groups { inputs[group.id] = InputDraft() }
        }
        return RequestDraft(inputs: inputs)
    }
}

@MainActor
func liveChoiceButton<Label: View>(style: MessageChoiceStyle?,
                                           selected: Bool = false,
                                           readOnly: Bool = false,
                                           perform action: @escaping () -> Void,
                                           @ViewBuilder label: () -> Label) -> some View {
    LiveChoiceButton(style: style, selected: selected, readOnly: readOnly, action: action, label: label())
}

/// A choice button. When the picked answer failed and can retry, tapping the
/// picked choice resends the same operation; it shows Retry in place. That
/// Retry stays tappable while the other controls are locked, as they are
/// after a lost send.
private struct LiveChoiceButton<Label: View>: View {
    let style: MessageChoiceStyle?
    let selected: Bool
    var readOnly = false
    let action: () -> Void
    let label: Label

    @Environment(\.harklightSubmissionDisplay) private var submission

    private var retry: (() -> Void)? {
        selected ? submission.retryAction(.answer) : nil
    }

    var body: some View {
        button(perform: retry ?? action)
            .disabled(readOnly && retry == nil)
            .accessibilityHint(retry != nil ? "Retries the same answer." : "")
    }

    @ViewBuilder
    private func button(perform: @escaping () -> Void) -> some View {
        switch MessageChoiceAppearance(style: style) {
        case .prominent:
            Button(action: perform) { label }
                .buttonStyle(.borderedProminent)
                .tint(.accentColor)
                .environment(\.harklightChoiceAppearance, .prominent)
        case .destructive:
            Button(role: .destructive, action: perform) { label }
                .buttonStyle(.bordered)
                .tint(.red)
                .environment(\.harklightChoiceAppearance, .destructive)
        case .card:
            Button(action: perform) { label }
                .buttonStyle(.plain)
        }
    }
}

/// One card for a written reply: the Reply label on top and, once Reply is
/// picked, the text pane below it inside the same border.
struct ReplyChoiceCard: View {
    let title: String
    let detail: String
    let selected: Bool
    @Binding var text: String
    @FocusState.Binding var focusedActionID: String?
    let isEditing: Bool
    let multiple: Bool
    let suggested: Bool
    let ownAnswer: Bool
    let style: MessageChoiceStyle?
    let target: ReplyEditorTarget
    let isReadOnly: Bool
    let onOpen: () -> Void

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.harklightMessageType) private var messageType
    @Environment(\.harklightSubmissionDisplay) private var submission
    @Environment(\.answerAttachments) private var attachments
    @Environment(\.answerAttachmentsBarInField) private var barInField

    private var messageColors: HarklightMessageColors {
        HarklightDesignSystem.palette(for: colorScheme).message(messageType)
    }

    private func savedReplyForeground(_ appearance: MessageChoiceAppearance) -> AnyShapeStyle {
        if let token = appearance.savedReplyForegroundToken(for: colorScheme, isEnabled: isEnabled) {
            return AnyShapeStyle(Color(harklightToken: token))
        }
        return appearance == .prominent
            ? AnyShapeStyle(.foreground) : AnyShapeStyle(messageColors.text)
    }

    var body: some View {
        let radius = HarklightDesignSystem.shape(.card)
        let shape = RoundedRectangle(cornerRadius: radius)
        // A failed written reply is locked: Retry resends exactly what is shown,
        // and Edit (where the server definitively did not take it) makes it a
        // draft again.
        let failedHere = selected && submission.isFailed(.answer)
        let showsEditor = !isReadOnly && !failedHere && (isEditing || selected)
        let showsPane = showsEditor || !text.isEmpty
        let appearance = MessageChoiceAppearance.writtenReply(
            style: style, showsEditor: showsEditor, isReadOnly: isReadOnly, failed: failedHere)
        let card = VStack(alignment: .leading, spacing: HarklightDesignSystem.shape(.replyHeaderPaneGap)) {
            // The card's own row below shows a failure once, with Edit and Retry.
            MessageChoiceLabel(title: title, detail: detail, selected: selected,
                               multiple: multiple, suggested: suggested,
                               ownAnswer: ownAnswer, drawsSurface: false, showsFailure: false)
            if showsEditor {
                AttachingAnswerField(context: selected && barInField ? attachments : nil, colors: messageColors) {
                    TextEditor(text: $text)
                        .scrollContentBackground(.hidden)
                        .cancelingTextEditorInsets()
                        .frame(maxWidth: .infinity,
                               minHeight: HarklightDesignSystem.shape(.replyPaneMinHeight),
                               alignment: .topLeading)
                        .focused($focusedActionID, equals: target.actionID)
                        .answerAttachmentPaste(selected ? attachments : nil)
                        .accessibilityLabel(title)
                        .accessibilityIdentifier(target.fieldIdentifier)
                        .disabled(isReadOnly || !selected)
                }
            } else if showsPane {
                Text(text)
                    .harklightType(.messageBody, scalesWithMessageText: true)
                    .foregroundStyle(savedReplyForeground(appearance))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: HarklightDesignSystem.shape(.replyPaneMinHeight),
                           alignment: .topLeading)
                    .padding(.horizontal, HarklightDesignSystem.shape(.replySavedHorizontalPadding))
                    .padding(.vertical, HarklightDesignSystem.shape(.replySavedVerticalPadding))
                    .background(messageColors.replyPane)
            }
            if failedHere {
                HStack(spacing: HarklightDesignSystem.shape(.replyFailureGap)) {
                    SubmissionStatusMark(state: .failed, tint: messageColors.beam)
                        .harklightScaledSystemFont(size: HarklightDesignSystem.shape(.replyFailureSymbolSize), weight: .regular, relativeTo: .caption)
                    Spacer(minLength: 0)
                    if submission.canEdit(.answer), let edit = submission.edit {
                        Button("Edit", action: edit)
                            .accessibilityIdentifier("request-reply-edit")
                    }
                    if let retry = submission.retryAction(.answer) {
                        Button("Retry", action: retry)
                            .fontWeight(.semibold)
                            .accessibilityIdentifier("request-reply-retry")
                    }
                }
                // A Request's violet measures under 4.5:1 on the dark picked fill,
                // so its Edit and Retry take the text color (App owner ruling).
                .tint(messageColors.type == .request ? messageColors.text : messageColors.beam)
                .padding(.horizontal, HarklightDesignSystem.shape(.replyFailureHorizontalPadding))
                .padding(.vertical, HarklightDesignSystem.shape(.replyFailureVerticalPadding))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(ChoiceCardSurface(selected: selected, colors: messageColors,
                                    drawsSurface: !appearance.usesSystemSurface,
                                    unselectedDash: HarklightDesignSystem.replyBorderDash))
        .animation(.smooth(duration: 0.25), value: selected)

        if showsEditor || isReadOnly || failedHere {
            card
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(target.editorCardIdentifier)
        } else {
            let summary = liveChoiceButton(style: style, perform: onOpen) {
                card
            }
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier(target.summaryIdentifier)
            .accessibilityHint(text.isEmpty ? "Opens the reply field." : "Edit your reply.")
            if appearance.usesSystemSurface {
                summary
                    .buttonBorderShape(.roundedRectangle(radius: radius))
                    .clipShape(shape)
            } else {
                summary
            }
        }
    }
}


struct RevisedAnswerDraftNotice: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("This message changed", systemImage: "exclamationmark.triangle")
                .font(.headline)
            Text("Your earlier draft is saved below. Review the revised form before sending.")
                .font(.caption)
            Text(verbatim: text)
                .textSelection(.enabled)
                .accessibilityIdentifier("earlier-answer-draft-text")
            Button("Copy earlier draft", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = text
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("revised-answer-draft-notice")
    }
}
