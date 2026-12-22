import AttentionDomain
import HarklightNativeRelay
import Observation
import SwiftUI
import UIKit

@MainActor
func senderPictureLoader(for request: PresentedRequest,
                                 store: LivePresentationStore) -> SenderPictureLoader {
    { file in
        try await store.prepareConversationPreview(file, for: request.key,
                                                  revision: 1)
    }
}

/// A concrete boundary keeps the answer projection's generic view tree out of
/// the surrounding card and its sheets. Draft and navigation state stay above it.
@MainActor
struct LiveRequestAnswerControls: View {
    let request: PresentedRequest
    let store: LivePresentationStore
    let controlsReadOnly: Bool
    let hideAnswerControls: Bool
    let sendControlsDisabled: Bool
    let localExample: SampleResponse?
    let canOfferNoComment: Bool
    let noCommentSelected: Bool
    let showsNoCommentUnavailable: Bool
    let canOpenFailureDetails: Bool
    let secondaryTextColor: Color
    @FocusState.Binding var focusedReplyActionID: String?
    let activeReplyEditor: ReplyEditorTarget?
    let localReplySession: ReplyEditorDraftSession?
    let openReplyEditor: (ReplyEditorTarget) -> Void
    let replyTextBinding: (ReplyEditorTarget) -> Binding<String>
    let closeReplyEditor: () -> Void
    let markLocalReplyInteraction: () -> Void
    let selectNoCommentAction: () -> Void
    let onSeen: (ExactText) -> Void
    let enlargePicture: (SampleOption) -> Void

    private var noCommentChoice: some View {
        NoCommentChoiceRow(selected: noCommentSelected,
                           unavailable: showsNoCommentUnavailable,
                           canOpenFailureDetails: canOpenFailureDetails,
                           onSelect: selectNoCommentAction)
    }

    /// A picked choice or written reply already carries a failed answer's
    /// state; a form of typed or point inputs carries it below its fields.
    private func showsFailureInPickedChoice(_ sender: AdmittedSenderProjection) -> Bool {
        let answer = request.failedAnswer ?? request.submittedAnswer ?? request.draft
        return sender.inputs.contains { input in
            guard case .response = input.kind else { return false }
            return answer.inputs[input.id]?.selectedActionID != nil
        }
    }

    var body: some View {
        switch request.projection {
        case let .sender(sender):
            VStack(alignment: .leading, spacing: 10) {
                LiveProjectedSceneView(request: request,
                                       sender: sender,
                                       node: sender.scene,
                                       store: store,
                                       readOnly: controlsReadOnly,
                                       hideAnswerControls: hideAnswerControls,
                                       focusedReplyActionID: $focusedReplyActionID,
                                       activeReplyEditor: activeReplyEditor,
                                       localReplyDraftSession: localReplySession,
                                       openReplyEditor: { openReplyEditor($0) },
                                       replyTextBinding: { replyTextBinding($0) },
                                       closeReplyEditor: closeReplyEditor,
                                       onLocalReplyInteraction: markLocalReplyInteraction,
                                       localExample: localExample,
                                       enlargePicture: enlargePicture)
                if !hideAnswerControls, !showsFailureInPickedChoice(sender) {
                    FormSubmissionFailureRow()
                }
                if canOfferNoComment { noCommentChoice }
            }
        case let .compatibility(actions):
            LiveCompatibilityActions(request: request,
                                     actions: actions,
                                     store: store,
                                     readOnly: controlsReadOnly,
                                     hideAnswerControls: hideAnswerControls,
                                     sendDisabled: sendControlsDisabled,
                                     localExample: localExample,
                                     onSeen: onSeen,
                                     canOfferNoComment: canOfferNoComment,
                                     noCommentSelected: noCommentSelected,
                                     noCommentUnavailable: showsNoCommentUnavailable,
                                     canOpenFailureDetails: canOpenFailureDetails,
                                     onSelectNoComment: selectNoCommentAction,
                                     focusedReplyActionID: $focusedReplyActionID,
                                     replyTextBinding: { replyTextBinding($0) },
                                     localReplyDraftSession: localReplySession,
                                     activeReplyEditor: activeReplyEditor,
                                     openReplyEditor: { openReplyEditor($0) },
                                     closeReplyEditor: closeReplyEditor,
                                     onLocalReplyInteraction: markLocalReplyInteraction)
        case let .groups(groups):
            VStack(alignment: .leading, spacing: 10) {
                LiveChoiceGroupsView(request: request,
                                     groups: groups,
                                     store: store,
                                     readOnly: controlsReadOnly,
                                     hideAnswerControls: hideAnswerControls,
                                     focusedReplyActionID: $focusedReplyActionID,
                                     replyTextBinding: { replyTextBinding($0) },
                                     localReplyDraftSession: localReplySession,
                                     activeReplyEditor: activeReplyEditor,
                                     openReplyEditor: { openReplyEditor($0) },
                                     closeReplyEditor: closeReplyEditor,
                                     onLocalReplyInteraction: markLocalReplyInteraction)
                if canOfferNoComment { noCommentChoice }
            }
        case .unsupported:
            VStack(alignment: .leading, spacing: 10) {
                UpdateHarklightPlaceholder(secondaryTextColor: secondaryTextColor)
                if canOfferNoComment { noCommentChoice }
            }
        }
    }
}

@MainActor
struct LiveProjectedSceneView: View {
    let request: PresentedRequest
    let sender: AdmittedSenderProjection
    let node: ProjectedSceneNode
    let store: LivePresentationStore
    let readOnly: Bool
    var hideAnswerControls = false
    @FocusState.Binding var focusedReplyActionID: String?
    var activeReplyEditor: ReplyEditorTarget? = nil
    var localReplyDraftSession: ReplyEditorDraftSession? = nil
    var openReplyEditor: (ReplyEditorTarget) -> Void = { _ in }
    var replyTextBinding: (ReplyEditorTarget) -> Binding<String>
    var closeReplyEditor: () -> Void = {}
    var onLocalReplyInteraction: () -> Void = {}
    var localExample: SampleResponse? = nil
    var enlargePicture: (SampleOption) -> Void = { _ in }

    var body: some View {
        switch node.kind {
        case let .stack(axis, children):
            if axis == .vertical {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(children) { child in childView(child) }
                }
            } else {
                FlowLayout(spacing: 12) {
                    ForEach(children) { child in childView(child) }
                }
            }
        case let .grid(columns, children):
            AdaptiveGridLayout(maxColumns: columns, minimumItemWidth: 150, spacing: 12) {
                ForEach(children) { child in childView(child) }
            }
        case let .text(value, style):
            SceneTextView(text: value.rawValue, style: style)
        case let .illustration(id):
            if let illustration = sender.illustrations.first(where: { $0.id == id }) {
                SenderIllustrationCanvas(illustration: illustration, point: nil,
                                         deliveredFiles: request.deliveredFiles,
                                         pictureLoader: senderPictureLoader(for: request, store: store))
                    .accessibilityHidden(false)
                    .accessibilityLabel(illustration.label.rawValue)
            }
        case let .input(id, layout):
            if let input = sender.inputs.first(where: { $0.id == id }) {
                LiveProjectedInputView(request: request,
                                       input: input,
                                       layout: layout,
                                       sender: sender,
                                       store: store,
                                       readOnly: readOnly,
                                       hideAnswerControls: hideAnswerControls,
                                       focusedReplyActionID: $focusedReplyActionID,
                                       localExample: localExample,
                                       enlargePicture: enlargePicture,
                                       activeReplyEditor: activeReplyEditor,
                                       localReplyDraftSession: localReplyDraftSession,
                                       openReplyEditor: openReplyEditor,
                                       replyTextBinding: replyTextBinding,
                                       closeReplyEditor: closeReplyEditor,
                                       onLocalReplyInteraction: onLocalReplyInteraction)
            }
        case let .resultPoint(illustrationID, label, point):
            if let illustration = sender.illustrations.first(where: { $0.id == illustrationID }) {
                VStack(alignment: .leading, spacing: 8) {
                    SenderIllustrationCanvas(illustration: illustration, point: point,
                                             deliveredFiles: request.deliveredFiles,
                                             pictureLoader: senderPictureLoader(for: request, store: store))
                    Text(label.rawValue)
                        .font(.caption)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(label.rawValue)
                .accessibilityValue("Horizontal \(point.x), vertical \(point.y)")
            }
        }
    }

    @ViewBuilder
    private func childView(_ child: ProjectedSceneNode) -> some View {
        LiveProjectedSceneView(request: request, sender: sender,
                               node: child, store: store, readOnly: readOnly,
                               hideAnswerControls: hideAnswerControls,
                               focusedReplyActionID: $focusedReplyActionID,
                               activeReplyEditor: activeReplyEditor,
                               localReplyDraftSession: localReplyDraftSession,
                               openReplyEditor: openReplyEditor,
                               replyTextBinding: replyTextBinding,
                               closeReplyEditor: closeReplyEditor,
                               onLocalReplyInteraction: onLocalReplyInteraction,
                               localExample: localExample, enlargePicture: enlargePicture)
    }
}

@MainActor
private struct LiveProjectedInputView: View {
    let request: PresentedRequest
    let input: ProjectedInput
    let layout: InputLayout
    let sender: AdmittedSenderProjection
    let store: LivePresentationStore
    let readOnly: Bool
    var hideAnswerControls = false
    @FocusState.Binding var focusedReplyActionID: String?
    var localExample: SampleResponse? = nil
    var enlargePicture: (SampleOption) -> Void = { _ in }
    var activeReplyEditor: ReplyEditorTarget? = nil
    var localReplyDraftSession: ReplyEditorDraftSession? = nil
    var openReplyEditor: (ReplyEditorTarget) -> Void = { _ in }
    var replyTextBinding: (ReplyEditorTarget) -> Binding<String>
    var closeReplyEditor: () -> Void = {}
    var onLocalReplyInteraction: () -> Void = {}
    @State private var pointGestureCapture = PointGestureCapture()
    @State private var typedInputTextByRevision: [UInt64: String] = [:]
    @GestureState private var pointGestureActive = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.harklightMessageType) private var messageType
    @Environment(\.harklightSubmissionDisplay) private var submission

    /// Typed and point inputs stay locked after a failed send until Edit;
    /// choices open again so another answer can be picked.
    private var inputLocked: Bool { readOnly || submission.isFailed(.answer) }

    /// With one input, its picked choice or written answer is what morphs
    /// into the answered card.
    private var morphs: Bool { sender.inputs.count == 1 }

    private var readOnlyContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            if input.label.rawValue != "Response" {
                Text(input.label.rawValue).font(.headline)
            }
            switch input.kind {
            case let .response(actions):
                ForEach(actions, id: \.id) { action in
                    VStack(alignment: .leading, spacing: 6) {
                        if let artID = action.illustrationID,
                           let illustration = sender.illustrations.first(where: { $0.id == artID }) {
                            SenderIllustrationCanvas(illustration: illustration, point: nil,
                                                     deliveredFiles: request.deliveredFiles,
                                                     pictureLoader: senderPictureLoader(for: request, store: store))
                        }
                        Text(action.label.rawValue)
                    }
                }
            case .text:
                EmptyView()
            case let .point(illustrationID):
                if let illustration = sender.illustrations.first(where: { $0.id == illustrationID }) {
                    SenderIllustrationCanvas(illustration: illustration, point: draft?.effectivePoint,
                                             deliveredFiles: request.deliveredFiles,
                                             pictureLoader: senderPictureLoader(for: request, store: store))
                    if let point = draft?.effectivePoint {
                        Text("Horizontal \(point.x), vertical \(point.y)")
                    }
                }
            }
        }
    }

    private var detailColors: HarklightMessageColors {
        HarklightDesignSystem.palette(for: colorScheme).message(messageType)
    }

    private var draft: InputDraft? {
        if let localReplyDraftSession {
            return localReplyDraftSession.draft.inputs[input.id]
        }
        return readOnly ? (request.submittedAnswer ?? request.draft).inputs[input.id]
            : store.draft(for: request.key, revision: request.requestRevision)?.inputs[input.id]
    }

    private var selectedActionID: ExactText? {
        if let localReplyDraftSession {
            return localReplyDraftSession.inputChoices[input.id]?.selectedActionID
        }
        return draft?.selectedActionID
    }

    private func hasReplyText(for action: ProjectedAction) -> Bool {
        if let localReplyDraftSession {
            return localReplyDraftSession.inputChoices[input.id]?.actionsWithText.contains(action.id) == true
        }
        return !(draft?.textByActionID[action.id]?.rawValue ?? "").isEmpty
    }

    private var textBinding: Binding<String> {
        if let localReplyDraftSession {
            let target = ReplyEditorTarget(inputID: input.id.rawValue,
                                           actionID: "input-text",
                                           isInputText: true)
            return Binding(
                get: { localReplyDraftSession.draft.inputs[input.id]?.text?.rawValue ?? "" },
                set: {
                    guard !readOnly else { return }
                    NativePushedViewCoordinator.shared.noteReplyTextChanged()
                    onLocalReplyInteraction()
                    localReplyDraftSession.updateText($0, target: target)
                })
        }
        return Binding(
            get: { typedInputTextByRevision[request.requestRevision] ?? draft?.text?.rawValue ?? "" },
            set: {
                NativePushedViewCoordinator.shared.noteReplyTextChanged()
                typedInputTextByRevision[request.requestRevision] = $0
                store.stageText($0, input: input.id, action: nil, for: request.key,
                                requestRevision: request.requestRevision)
            }
        )
    }

    private var textEditor: some View {
        let target = ReplyEditorTarget(inputID: input.id.rawValue,
                                       actionID: "input-text",
                                       isInputText: true)
        return TextField(
            input.label.rawValue,
            text: textBinding,
            prompt: AnswerFieldStyle.prompt(input.label.rawValue, colors: detailColors),
            axis: .vertical
        )
            .lineLimit(4...8)
            .modifier(AnswerFieldStyle(colors: detailColors))
            .accessibilityLabel(input.label.rawValue)
            .accessibilityIdentifier("request-input-" + input.id.rawValue)
            .focused($focusedReplyActionID, equals: target.actionIdentifier)
            .onChange(of: focusedReplyActionID) { _, focused in
                if focused == target.actionIdentifier {
                    NativePushedViewCoordinator.shared.replyEditorFocusChanged(true,
                                                                               resetActivity: true)
                    activatePassivePushContent()
                }
                guard focused == target.actionIdentifier else { return }
                onLocalReplyInteraction()
                openReplyEditor(target)
            }
            .disabled(inputLocked)
    }

    private func activatePassivePushContent() {
        guard localExample == nil else { return }
        NativePushedViewCoordinator.shared.contentWasTouched(request.key)
    }


    private func activate(_ action: ProjectedAction) {
        withAnimation(.smooth(duration: 0.25), completionCriteria: .logicallyComplete) {
            if let localReplyDraftSession {
                localReplyDraftSession.selectAction(action.id, inputID: input.id)
                onLocalReplyInteraction()
            } else if let localExample, action.id.rawValue == "own" {
                if localExample.message.kind == .multipleChoice {
                    localExample.choices = []
                }
                localExample.ownAnswer = true
            } else {
                store.selectAction(action.id, input: input.id, for: request.key,
                                   requestRevision: request.requestRevision)
            }
        } completion: {
            if action.kind == .text {
                openReplyEditor(ReplyEditorTarget(inputID: input.id.rawValue,
                                                  actionID: action.id.rawValue))
            } else {
                closeReplyEditor()
            }
        }
    }

    @ViewBuilder
    private func inlineReplyAction(_ action: ProjectedAction,
                                   selected: Bool) -> some View {
        let detail = localExample != nil && action.id.rawValue == "own"
            ? "Write it here, or say why none of these fit."
            : ""
        let target = ReplyEditorTarget(inputID: input.id.rawValue, actionID: action.id.rawValue)
        ReplyChoiceCard(title: action.label.rawValue, detail: detail,
                        selected: selected, text: replyTextBinding(target),
                        focusedActionID: $focusedReplyActionID,
                        isEditing: activeReplyEditor == target,
                        multiple: false, suggested: false,
                        ownAnswer: action.id.rawValue == "own",
                        style: action.style,
                        target: target, isReadOnly: readOnly,
                        onOpen: { activate(action) })
    }

    var body: some View {
        if hideAnswerControls {
            readOnlyContent
        } else {
            switch input.kind {
            case let .response(actions):
                if let localExample,
                   localExample.message.kind == .pictureChoice,
                   input.id.rawValue == "answer" {
                    let options = localExample.message.options.filter { option in
                        actions.contains { $0.id.rawValue == option.id }
                    }
                    SamplePictureChoices(options: options, response: localExample,
                                         isReadOnly: readOnly, enlarge: enlargePicture)
                } else if let localExample,
                          localExample.message.kind == .multipleChoice,
                          input.id.rawValue != "answer",
                          let option = localExample.message.options.first(where: { $0.id == input.id.rawValue }) {
                    SampleChoiceRow(option: option,
                                    selected: localExample.choices.contains(option.id),
                                    multiple: true, swatch: nil, sound: false) {
                        localExample.choose(option.id, multiple: true)
                    }
                    .disabled(readOnly)
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        if input.label.rawValue != "Response" {
                            Text(input.label.rawValue).font(.headline)
                        }
                        VStack(spacing: 10) {
                            ForEach(actions.filter { action in
                                !(localExample?.message.kind == .multipleChoice &&
                                  input.id.rawValue == "answer" && action.id.rawValue == "options")
                            }, id: \.id) { action in actionButton(action) }
                        }
                    }
                }
            case .text:
                if let localExample,
                   localExample.message.kind == .value,
                   input.id.rawValue == "value" {
                    SampleNumberInput(response: localExample, isReadOnly: readOnly)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(input.label.rawValue).font(.headline)
                        textEditor
                            .answerMorph(morphs, idleID: input.id.rawValue)
                    }
                }
            case let .point(illustrationID):
                if let illustration = sender.illustrations.first(where: { $0.id == illustrationID }) {
                    if let localExample, localExample.message.kind == .point {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(input.label.rawValue).font(.headline)
                            SampleAnnotationEditor(response: localExample,
                                                   illustration: illustration,
                                                   point: draft?.effectivePoint,
                                                   isReadOnly: readOnly)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(input.label.rawValue).font(.headline)
                            SenderIllustrationCanvas(illustration: illustration,
                                                     point: draft?.effectivePoint,
                                                     deliveredFiles: request.deliveredFiles,
                                                     pictureLoader: senderPictureLoader(for: request, store: store))
                                .overlay {
                                    GeometryReader { geometry in
                                        let bounds = CGRect(origin: .zero, size: geometry.size)
                                        Color.clear
                                            .contentShape(Rectangle())
                                            .gesture(DragGesture(minimumDistance: 0)
                                                .updating($pointGestureActive) { _, active, _ in
                                                    active = true
                                                }
                                                .onChanged { value in
                                                    guard !inputLocked else { return }
                                                    var capture = pointGestureCapture
                                                    _ = capture.update(at: value.location, in: bounds)
                                                    pointGestureCapture = capture
                                                }
                                                .onEnded { value in
                                                    defer { pointGestureCapture.gestureDidEnd() }
                                                    guard !inputLocked else { return }
                                                    var capture = pointGestureCapture
                                                    if let point = capture.finish(at: value.location, in: bounds) {
                                                        if let localReplyDraftSession {
                                                            localReplyDraftSession.setPoint(point, inputID: input.id)
                                                            onLocalReplyInteraction()
                                                        } else {
                                                            store.setPoint(point, input: input.id, for: request.key,
                                                                            requestRevision: request.requestRevision)
                                                        }
                                                    }
                                                    pointGestureCapture = capture
                                                }, isEnabled: !inputLocked)
                                            .onChange(of: geometry.size) { _, size in
                                                var capture = pointGestureCapture
                                                capture.cancelIfBoundsChanged(to: CGRect(origin: .zero, size: size))
                                                pointGestureCapture = capture
                                            }
                                            .onChange(of: pointGestureActive) { wasActive, isActive in
                                                guard wasActive && !isActive else { return }
                                                var capture = pointGestureCapture
                                                capture.gestureDidEnd()
                                                pointGestureCapture = capture
                                            }
                                    }
                                }
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel(illustration.label.rawValue)
                                .accessibilityHint(inputLocked ? "Read-only illustration." : "Tap or drag to select a point.")
                                .accessibilityAction(named: "Set point at center") {
                                    guard !inputLocked else { return }
                                    if let localReplyDraftSession {
                                        localReplyDraftSession.setPoint(PointValue(x: 500, y: 500), inputID: input.id)
                                        onLocalReplyInteraction()
                                    } else {
                                        store.setPoint(PointValue(x: 500, y: 500), input: input.id, for: request.key,
                                                       requestRevision: request.requestRevision)
                                    }
                                }
                                .accessibilityIdentifier("request-point-" + input.id.rawValue)
                            if let point = draft?.effectivePoint {
                                Text("Horizontal \(point.x), vertical \(point.y)")
                                    .accessibilityIdentifier("request-point-value-" + input.id.rawValue)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func actionButton(_ action: ProjectedAction) -> some View {
        let selected = request.isDefaultAnswered
            ? request.defaultAnswerAction == ProjectedActionReference(inputID: input.id, actionID: action.id)
            : selectedActionID == action.id
        if action.kind == .text && (selected || hasReplyText(for: action)) {
            inlineReplyAction(action, selected: selected)
                .answerMorph(morphs && selected, idleID: input.id.rawValue + ":" + action.id.rawValue)
        } else if let localExample,
           let option = localExample.message.options.first(where: { $0.id == action.id.rawValue }) {
            SampleChoiceRow(option: option, selected: selected,
                            multiple: false,
                            swatch: localExample.message.kind == .colorChoice ? option.id : nil,
                            sound: localExample.message.kind == .soundChoice) {
                if let localReplyDraftSession {
                    localReplyDraftSession.selectAction(action.id, inputID: input.id)
                    onLocalReplyInteraction()
                } else {
                    store.selectAction(action.id, input: input.id, for: request.key,
                                       requestRevision: request.requestRevision)
                }
            }
            .disabled(readOnly)
        } else {
            // A pick may carry a note (`features.ui1_selections`), picture
            // picks included; the pick and its note share one card, as a
            // listed choice and its note do.
            let showsNote = request.ui1Selections && action.kind == .value && selected
                && !request.isDefaultAnswered && !(readOnly && !hasNote)
            if showsNote && !MessageChoiceAppearance(style: action.style).usesSystemSurface {
                VStack(alignment: .leading, spacing: HarklightDesignSystem.shape(.replyHeaderPaneGap)) {
                    projectedChoiceButton(action, selected: selected, drawsSurface: false)
                    pickNote(action, inCard: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(ChoiceCardSurface(selected: selected, colors: detailColors))
                .answerMorph(morphs && selected, idleID: input.id.rawValue + ":" + action.id.rawValue)
            } else {
                projectedChoiceButton(action, selected: selected, drawsSurface: true)
                    .answerMorph(morphs && selected, idleID: input.id.rawValue + ":" + action.id.rawValue)
                if showsNote {
                    pickNote(action, inCard: false)
                }
            }
        }
    }

    private var hasNote: Bool {
        draft?.note.map { !$0.rawValue.isEmpty } ?? false
    }

    private func pickNote(_ action: ProjectedAction, inCard: Bool) -> some View {
        ChoiceNoteField(
            text: replyTextBinding(ReplyEditorTarget(inputID: input.id.rawValue, actionID: action.id.rawValue,
                                                     isNote: true)),
            focusedID: $focusedReplyActionID,
            fieldID: "note:" + input.id.rawValue + ":" + action.id.rawValue,
            actionID: action.id.rawValue,
            isReadOnly: readOnly,
            inCard: inCard)
    }

    private func projectedChoiceButton(_ action: ProjectedAction, selected: Bool,
                                       drawsSurface: Bool) -> some View {
        liveChoiceButton(style: action.style, selected: selected, readOnly: readOnly,
                         perform: { activate(action) }) {
            let detail = localExample != nil && action.id.rawValue == "own"
                ? "Write it here, or say why none of these fit."
                : ""
            if let artID = action.illustrationID,
               let illustration = sender.illustrations.first(where: { $0.id == artID }) {
                PictureChoiceCard(selected: selected, ownAnswer: action.id.rawValue == "own",
                                  drawsSurface: drawsSurface) {
                    SenderIllustrationCanvas(illustration: illustration, point: nil,
                                             deliveredFiles: request.deliveredFiles,
                                             pictureLoader: senderPictureLoader(for: request, store: store))
                } label: {
                    MessageChoiceLabel(title: action.label.rawValue, detail: detail,
                                       selected: selected, multiple: false, suggested: false,
                                       ownAnswer: action.id.rawValue == "own",
                                       drawsSurface: false)
                }
            } else {
                MessageChoiceLabel(title: action.label.rawValue, detail: detail,
                                   selected: selected, multiple: false, suggested: false,
                                   ownAnswer: action.id.rawValue == "own",
                                   drawsSurface: drawsSurface)
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityValue(selected && submission.isSending(.answer) ? "Sending"
                            : selected && submission.isFailed(.answer) ? "Did not send"
                            : selected ? "Selected" : "Not selected")
    }

}

/// A picture choice: its picture and its label inside one selection border,
/// as the written-reply card holds its label and text.
private struct PictureChoiceCard<Picture: View, Label: View>: View {
    let selected: Bool
    /// An own-answer choice keeps its dashed border while unpicked.
    let ownAnswer: Bool
    /// Off when the card sits inside a larger one with its note.
    var drawsSurface = true
    @ViewBuilder let picture: Picture
    @ViewBuilder let label: Label

    @Environment(\.harklightChoiceAppearance) private var appearance
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.harklightMessageType) private var messageType
    @Environment(\.harklightSubmissionDisplay) private var submission

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            picture
                .padding([.top, .horizontal], HarklightDesignSystem.shape(.choicePadding))
                // The label steps back itself while another choice sends.
                .opacity(submission.isSendingAny && !selected ? 0.45 : 1)
            label
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(ChoiceCardSurface(
            selected: selected,
            colors: HarklightDesignSystem.palette(for: colorScheme).message(messageType),
            drawsSurface: drawsSurface && !appearance.usesSystemSurface,
            unselectedDash: ownAnswer ? HarklightDesignSystem.replyBorderDash : []))
        .contentShape(RoundedRectangle(cornerRadius: HarklightDesignSystem.shape(.card)))
    }
}

@MainActor
struct InformationalSeenControl: View {
    let status: InformationalSeenStatus
    let locallyCompleted: Bool
    let hidden: Bool
    var acknowledges = false
    let sendDisabled: Bool
    let textColor: Color
    let secondaryTextColor: Color
    let onSeen: () -> Void

    @Environment(\.harklightSubmissionDisplay) private var submission
    @Environment(\.harklightDisplayedSeenStage) private var displayedStage
    @Environment(\.colorScheme) private var colorScheme

    private var seenActionPresentation: SeenActionPresentation {
        SeenActionPresentation(status: status)
    }

    /// The Seen button while its send is in flight: a spinner in place.
    private var sendingSeenButton: some View {
        Button {} label: {
            HStack(spacing: 8) {
                SubmissionStatusMark(state: .sending, tint: textColor)
                Text(acknowledges ? "Acknowledge" : "Seen")
            }
            .font(.body.weight(.semibold))
            .foregroundStyle(textColor)
            .padding(.horizontal, 6)
            .padding(.vertical, 6)
        }
        .buttonStyle(.glass)
        .controlSize(.large)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(true)
        .accessibilityLabel(acknowledges ? "Acknowledgment, sending" : "Seen, sending")
        .accessibilityIdentifier("request-seen-action")
    }

    /// What the control shows: Acknowledge becomes its card from the tap,
    /// spinning until confirmed; a plain Seen goes away once confirmed.
    static func stage(status: InformationalSeenStatus, locallyCompleted: Bool,
                      acknowledges: Bool, sending: Bool, failed: Bool) -> AnswerMorph.Stage {
        let completed = locallyCompleted || SeenActionPresentation(status: status).isCompleted
        guard acknowledges else { return completed ? .gone : .controls }
        if completed { return .card }
        guard !failed else { return .controls }
        switch status {
        case .available: return sending ? .card : .controls
        case .pending: return .card
        case .confirmed: return .card
        case .resolvedWithoutSeen: return .controls
        }
    }

    private var stage: AnswerMorph.Stage {
        displayedStage ?? Self.stage(status: status, locallyCompleted: locallyCompleted, acknowledges: acknowledges,
                   sending: submission.isSending(.seen),
                   failed: submission.isFailed(.seen))
    }

    var body: some View {
        if hidden {
            EmptyView()
        } else if stage == .card {
            let completed = locallyCompleted || seenActionPresentation.isCompleted
            AnswerConfirmationCard(title: "Acknowledged", answer: nil,
                identifier: completed ? "request-seen-confirmation" : "request-seen-sending",
                accessibilityValue: completed ? "Completed" : "Sending",
                symbolName: "checkmark", showsSentMark: true, sending: !completed)
                .answerMorph()
        } else if stage == .gone {
            // A seen item carries no mark: the Seen control simply goes away.
            EmptyView()
        } else {
            VStack(alignment: .leading, spacing: 8) {
                switch status {
                case .available where submission.isSending(.seen):
                    sendingSeenButton
                case .available where submission.isFailed(.seen), .pending where submission.isFailed(.seen):
                    // It did not go through: the button itself offers Retry.
                    Button(action: submission.retryAction(.seen) ?? onSeen) {
                        Label {
                            Text(acknowledges ? "Acknowledge" : "Seen")
                        } icon: {
                            SubmissionStatusMark(state: .failed, tint: textColor)
                        }
                        .font(.body.weight(.semibold))
                        .foregroundStyle(textColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 6)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    .fixedSize(horizontal: true, vertical: false)
                    .disabled(submission.retryAction(.seen) == nil && sendDisabled)
                    .answerMorph(acknowledges, idleID: "seen")
                    .accessibilityLabel(acknowledges ? "Retry Acknowledgment" : "Retry Seen")
                    .accessibilityValue("Did not send")
                    .accessibilityIdentifier("request-seen-action")
                case .available:
                    Button(action: onSeen) {
                        Label(acknowledges ? "Acknowledge" : "Seen",
                              systemImage: acknowledges ? "checkmark" : "eye")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(textColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    .fixedSize(horizontal: true, vertical: false)
                    .disabled(sendDisabled)
                    .answerMorph(acknowledges, idleID: "seen")
                    .accessibilityLabel(Text(acknowledges ? "Acknowledge" : seenActionPresentation.accessibilityLabel))
                    .accessibilityValue(Text(seenActionPresentation.accessibilityValue))
                    .accessibilityIdentifier("request-seen-action")
                case .pending:
                    sendingSeenButton
                case .confirmed:
                    // Shown by the card or gone (stage).
                    EmptyView()
                case .resolvedWithoutSeen:
                    Image(systemName: "checkmark.circle")
                        .accessibilityLabel("Resolved without Seen confirmation")
                }
            }
            // A confirmed Seen leaves by shrinking into place.
            .transition(.scale(scale: 0.85, anchor: .leading).combined(with: .opacity))
        }
    }
}

/// The optional note on the chosen choice (`features.choice_notes`): an
/// "Add a note" field under it, or the saved note once it is read-only.
private struct ChoiceNoteField: View {
    @Binding var text: String
    @FocusState.Binding var focusedID: String?
    let fieldID: String
    let actionID: String
    let isReadOnly: Bool
    /// Inside the choice's card, the saved note fills the card's width below
    /// the label, as Other's saved reply does.
    var inCard = false

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.harklightMessageType) private var messageType
    @Environment(\.harklightSubmissionDisplay) private var submission

    private var messageColors: HarklightMessageColors {
        HarklightDesignSystem.palette(for: colorScheme).message(messageType)
    }

    var body: some View {
        let locked = isReadOnly || submission.isFailed(.answer)
        Group {
            if locked {
                Text(text)
                    .harklightType(.messageBody)
                    .foregroundStyle(messageColors.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("request-choice-note-saved")
                    .padding(.horizontal, HarklightDesignSystem.shape(.replyEditorHorizontalPadding))
                    .padding(.vertical, HarklightDesignSystem.shape(.replyEditorVerticalPadding))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(messageColors.replyPane,
                                in: RoundedRectangle(cornerRadius: inCard ? 0 : HarklightDesignSystem.shape(.card)))
            } else {
                TextField("Add a note", text: $text,
                          prompt: AnswerFieldStyle.prompt(String(localized: "Add a note"), colors: messageColors),
                          axis: .vertical)
                    .lineLimit(1...6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .modifier(AnswerFieldStyle(colors: messageColors))
                    .focused($focusedID, equals: fieldID)
                    .accessibilityLabel("Add a note")
                    .accessibilityIdentifier("request-choice-note-\(actionID)")
            }
        }
    }
}

struct LiveCompatibilityActions: View {
    let request: PresentedRequest
    let actions: [ProjectedAction]
    let store: LivePresentationStore
    let readOnly: Bool
    var hideAnswerControls = false
    /// Used only by the informational Seen control. Inbox freshness must not
    /// dim or disable a response while a refresh is pending.
    let sendDisabled: Bool
    var localExample: SampleResponse? = nil
    var onSeen: ((ExactText) -> Void)? = nil
    var canOfferNoComment = false
    var noCommentSelected = false
    var noCommentUnavailable = false
    var canOpenFailureDetails = false
    var onSelectNoComment: () -> Void = {}
    @FocusState.Binding var focusedReplyActionID: String?
    var replyTextBinding: (ReplyEditorTarget) -> Binding<String>
    var localReplyDraftSession: ReplyEditorDraftSession? = nil
    var activeReplyEditor: ReplyEditorTarget? = nil
    var openReplyEditor: (ReplyEditorTarget) -> Void = { _ in }
    var closeReplyEditor: () -> Void = {}
    var onLocalReplyInteraction: () -> Void = {}
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.harklightMessageType) private var messageType
    @Environment(\.harklightSubmissionDisplay) private var submission

    private var detailColors: HarklightMessageColors {
        HarklightDesignSystem.palette(for: colorScheme).message(messageType)
    }

    private var submittedCompatibilityDraft: CompatibilityDraft? {
        if submission.isSending(.answer) {
            return request.submittedAnswer?.compatibility
        }
        if submission.isFailed(.answer) {
            return request.failedAnswer?.compatibility
        }
        return nil
    }

    private var selected: ExactText? {
        if request.isDefaultAnswered {
            return request.defaultAnswerAction?.inputID == nil
                ? request.defaultAnswerAction?.actionID : nil
        }
        if let submittedCompatibilityDraft { return submittedCompatibilityDraft.selectedActionID }
        if let localReplyDraftSession {
            return localReplyDraftSession.compatibilityChoices.selectedActionID
        }
        return readOnly ? (request.submittedAnswer ?? request.draft).compatibility.selectedActionID
            : store.draft(for: request.key, revision: request.requestRevision)?.compatibility.selectedActionID
    }

    private func hasReplyText(for action: ProjectedAction) -> Bool {
        if let submittedCompatibilityDraft {
            return !(submittedCompatibilityDraft.textByActionID[action.id]?.rawValue ?? "").isEmpty
        }
        if readOnly {
            return !((request.submittedAnswer ?? request.draft).compatibility
                .textByActionID[action.id]?.rawValue ?? "").isEmpty
        }
        if let localReplyDraftSession {
            return localReplyDraftSession.compatibilityChoices.actionsWithText.contains(action.id)
        }
        return !(store.draft(for: request.key, revision: request.requestRevision)?
            .compatibility.textByActionID[action.id]?.rawValue ?? "").isEmpty
    }

    private var seenActionPresentation: SeenActionPresentation {
        SeenActionPresentation(status: request.informationalSeenStatus ?? .available)
    }

    private var seenActionIsComplete: Bool {
        localExample?.localSeenSelected == true || seenActionPresentation.isCompleted
    }

    private func activate(_ action: ProjectedAction) {
        withAnimation(.smooth(duration: 0.25), completionCriteria: .logicallyComplete) {
            if let localReplyDraftSession {
                localReplyDraftSession.selectAction(action.id, inputID: nil)
                onLocalReplyInteraction()
            } else {
                store.selectAction(action.id, input: nil, for: request.key,
                                   requestRevision: request.requestRevision)
            }
        } completion: {
            if action.kind == .text {
                openReplyEditor(ReplyEditorTarget(inputID: nil, actionID: action.id.rawValue))
            } else {
                closeReplyEditor()
            }
        }
    }

    /// `features.choice_notes`: the request has choices, so its one text
    /// action is Other (the last choice) and a chosen choice takes a note.
    private var choiceNotesMode: Bool {
        request.choiceNotes && actions.contains(where: Self.isChoice)
    }

    private static func isChoice(_ action: ProjectedAction) -> Bool {
        action.kind == .value && action.id != ExactText("seen")
    }

    /// Other is never styled, even when the sender styles the other choices.
    private func style(for action: ProjectedAction) -> MessageChoiceStyle? {
        choiceNotesMode && action.kind == .text ? nil : action.style
    }

    private func title(for action: ProjectedAction) -> String {
        choiceNotesMode && action.kind == .text ? String(localized: "Other") : action.label.rawValue
    }

    private func choiceButton(_ action: ProjectedAction, option: SampleOption?,
                              selected isSelected: Bool, drawsSurface: Bool) -> some View {
        liveChoiceButton(style: style(for: action), selected: isSelected, readOnly: readOnly,
                         perform: { activate(action) }) {
            MessageChoiceLabel(title: title(for: action),
                    detail: option?.detail ?? "",
                    selected: isSelected, multiple: false,
                    suggested: option.map { if case .suggested = $0.role { true } else { false } } ?? false,
                    drawsSurface: drawsSurface)
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityValue(Text(isSelected && submission.isSending(.answer) ? "Sending"
                                : isSelected && submission.isFailed(.answer) ? "Did not send"
                                : isSelected ? "Selected" : "Not selected"))
        .accessibilityIdentifier("request-choice-\(action.id.rawValue)")
    }

    private func choiceNote(_ action: ProjectedAction, inCard: Bool) -> some View {
        ChoiceNoteField(
            text: replyTextBinding(ReplyEditorTarget(inputID: nil, actionID: action.id.rawValue)),
            focusedID: $focusedReplyActionID,
            fieldID: "note:" + action.id.rawValue,
            actionID: action.id.rawValue,
            isReadOnly: readOnly,
            inCard: inCard)
    }

    @ViewBuilder
    private func compatibilityChoice(_ action: ProjectedAction,
                                     selected: Bool,
                                     detail: String) -> some View {
        let target = ReplyEditorTarget(inputID: nil, actionID: action.id.rawValue)
        let suggested = localExample?.message.options.first { $0.id == action.id.rawValue }.map {
            if case .suggested = $0.role { true } else { false }
        } ?? false
        ReplyChoiceCard(title: title(for: action), detail: detail,
                        selected: selected, text: replyTextBinding(target),
                        focusedActionID: $focusedReplyActionID,
                        isEditing: activeReplyEditor == target,
                        multiple: false, suggested: suggested, ownAnswer: false,
                        style: style(for: action),
                        target: target, isReadOnly: readOnly,
                        onOpen: { activate(action) })
    }

    @ViewBuilder
    var body: some View {
        if let seenStatus = request.informationalSeenStatus {
            InformationalSeenControl(status: seenStatus,
                locallyCompleted: localExample?.localSeenSelected == true,
                hidden: hideAnswerControls ||
                    (request.messageType == .progress && store.usesAcknowledgement) ||
                    (seenStatus == .available && request.messageType == .progress &&
                        store.inboxRow(for: request.key)?.isUnseenProgress == false),
                acknowledges: store.usesAcknowledgement,
                sendDisabled: sendDisabled,
                textColor: detailColors.text,
                secondaryTextColor: detailColors.secondary,
                onSeen: {
                    guard seenStatus == .available, let action = actions.first else { return }
                    if let onSeen {
                        onSeen(action.id)
                    } else {
                        store.submitFromUser(request.key, explicitCompatibilityAction: action.id,
                                             requestRevision: request.requestRevision)
                    }
                })
        } else if hideAnswerControls {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(actions, id: \.id) { action in
                    Text(action.label.rawValue)
                }
            }
        } else if seenActionIsComplete {
            // A seen item carries no mark.
            EmptyView()
        } else {
            VStack(alignment: .leading, spacing: HarklightDesignSystem.shape(.choiceListSpacing)) {
                ForEach(actions, id: \.id) { action in
                    let option = localExample?.message.options.first { $0.id == action.id.rawValue }
                    let isSelected = selected == action.id
                    let hasText = hasReplyText(for: action)
                    if action.kind == .text && (isSelected || hasText) {
                        compatibilityChoice(action, selected: isSelected, detail: option?.detail ?? "")
                            .answerMorph(isSelected, idleID: action.id.rawValue)
                    } else {
                        let showsNote = choiceNotesMode && Self.isChoice(action) && isSelected
                            && !(readOnly && !hasText)
                        // The picked choice and its note share one card, as
                        // Other and its written reply do.
                        let notedCard = showsNote
                            && !MessageChoiceAppearance(style: style(for: action)).usesSystemSurface
                        if notedCard {
                            VStack(alignment: .leading, spacing: HarklightDesignSystem.shape(.replyHeaderPaneGap)) {
                                choiceButton(action, option: option, selected: isSelected, drawsSurface: false)
                                choiceNote(action, inCard: true)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .modifier(ChoiceCardSurface(selected: isSelected, colors: detailColors))
                            .answerMorph(isSelected, idleID: action.id.rawValue)
                        } else {
                            choiceButton(action, option: option, selected: isSelected, drawsSurface: true)
                                .answerMorph(isSelected, idleID: action.id.rawValue)
                            if showsNote {
                                choiceNote(action, inCard: false)
                            }
                        }
                    }
                }
                if canOfferNoComment {
                    NoCommentChoiceRow(selected: noCommentSelected,
                                       unavailable: noCommentUnavailable,
                                       canOpenFailureDetails: canOpenFailureDetails,
                                       onSelect: onSelectNoComment)
                }
            }
        }
    }
}

/// A grouped request (`attention-client.choice-groups/1`): each question
/// with its own choices, Other last, in today's choice look. A picked choice
/// takes a note and Other takes a written answer, per question, as a single
/// question's do. The draft keeps each question's answer under its group id.
@MainActor
struct LiveChoiceGroupsView: View {
    let request: PresentedRequest
    let groups: [ProjectedChoiceGroup]
    let store: LivePresentationStore
    let readOnly: Bool
    var hideAnswerControls = false
    @FocusState.Binding var focusedReplyActionID: String?
    var replyTextBinding: (ReplyEditorTarget) -> Binding<String>
    var localReplyDraftSession: ReplyEditorDraftSession? = nil
    var activeReplyEditor: ReplyEditorTarget? = nil
    var openReplyEditor: (ReplyEditorTarget) -> Void = { _ in }
    var closeReplyEditor: () -> Void = {}
    var onLocalReplyInteraction: () -> Void = {}
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.harklightMessageType) private var messageType
    @Environment(\.harklightSubmissionDisplay) private var submission

    private var detailColors: HarklightMessageColors {
        HarklightDesignSystem.palette(for: colorScheme).message(messageType)
    }

    /// The answer the controls show: the one sending or that failed to send,
    /// the one being edited, or the saved draft.
    private var shownDraft: RequestDraft? {
        if submission.isSending(.answer) { return request.submittedAnswer }
        if submission.isFailed(.answer) { return request.failedAnswer }
        if let localReplyDraftSession { return localReplyDraftSession.draft }
        return readOnly ? (request.submittedAnswer ?? request.draft)
            : store.draft(for: request.key, revision: request.requestRevision)
    }

    private func selected(_ group: ProjectedChoiceGroup) -> ExactText? {
        if !submission.isSending(.answer), !submission.isFailed(.answer), let localReplyDraftSession {
            return localReplyDraftSession.inputChoices[group.id]?.selectedActionID
        }
        return shownDraft?.inputs[group.id]?.selectedActionID
    }

    private func hasText(_ action: ProjectedAction, in group: ProjectedChoiceGroup) -> Bool {
        if !submission.isSending(.answer), !submission.isFailed(.answer), let localReplyDraftSession {
            return localReplyDraftSession.inputChoices[group.id]?.actionsWithText.contains(action.id) == true
        }
        return !(shownDraft?.inputs[group.id]?.textByActionID[action.id]?.rawValue ?? "").isEmpty
    }

    private func hasNote(_ group: ProjectedChoiceGroup) -> Bool {
        !(shownDraft?.inputs[group.id]?.note?.rawValue ?? "").isEmpty
    }

    private static func hasChoices(_ group: ProjectedChoiceGroup) -> Bool {
        group.actions.contains { $0.kind == .value }
    }

    private func title(for action: ProjectedAction, in group: ProjectedChoiceGroup) -> String {
        action.kind == .text && Self.hasChoices(group) ? String(localized: "Other") : action.label.rawValue
    }

    private func target(_ group: ProjectedChoiceGroup, _ action: ProjectedAction,
                        isNote: Bool = false) -> ReplyEditorTarget {
        ReplyEditorTarget(inputID: group.id.rawValue, actionID: action.id.rawValue, isNote: isNote)
    }

    private func activate(_ action: ProjectedAction, in group: ProjectedChoiceGroup) {
        withAnimation(.smooth(duration: 0.25), completionCriteria: .logicallyComplete) {
            if let localReplyDraftSession {
                localReplyDraftSession.selectAction(action.id, inputID: group.id)
                onLocalReplyInteraction()
            } else {
                store.selectAction(action.id, input: group.id, for: request.key,
                                   requestRevision: request.requestRevision)
            }
        } completion: {
            if action.kind == .text {
                openReplyEditor(target(group, action))
            } else {
                closeReplyEditor()
            }
        }
    }

    private func choiceButton(_ action: ProjectedAction, in group: ProjectedChoiceGroup,
                              selected isSelected: Bool, drawsSurface: Bool) -> some View {
        liveChoiceButton(style: nil, selected: isSelected, readOnly: readOnly,
                         perform: { activate(action, in: group) }) {
            MessageChoiceLabel(title: title(for: action, in: group), detail: "",
                               selected: isSelected, multiple: false, suggested: false,
                               drawsSurface: drawsSurface)
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityValue(Text(isSelected && submission.isSending(.answer) ? "Sending"
                                : isSelected && submission.isFailed(.answer) ? "Did not send"
                                : isSelected ? "Selected" : "Not selected"))
        .accessibilityIdentifier("request-group-\(group.id.rawValue)-choice-\(action.id.rawValue)")
    }

    private func note(_ action: ProjectedAction, in group: ProjectedChoiceGroup, inCard: Bool) -> some View {
        ChoiceNoteField(
            text: replyTextBinding(target(group, action, isNote: true)),
            focusedID: $focusedReplyActionID,
            fieldID: "note:" + group.id.rawValue + ":" + action.id.rawValue,
            actionID: group.id.rawValue + "-" + action.id.rawValue,
            isReadOnly: readOnly,
            inCard: inCard)
    }

    @ViewBuilder
    private func actionRow(_ action: ProjectedAction, in group: ProjectedChoiceGroup) -> some View {
        let isSelected = selected(group) == action.id
        if action.kind == .text && (isSelected || hasText(action, in: group)) {
            let target = target(group, action)
            ReplyChoiceCard(title: title(for: action, in: group), detail: "",
                            selected: isSelected, text: replyTextBinding(target),
                            focusedActionID: $focusedReplyActionID,
                            isEditing: activeReplyEditor == target,
                            multiple: false, suggested: false, ownAnswer: false,
                            style: nil, target: target, isReadOnly: readOnly,
                            onOpen: { activate(action, in: group) })
        } else {
            let showsNote = action.kind == .value && isSelected && !(readOnly && !hasNote(group))
            if showsNote {
                // The picked choice and its note share one card, as a single
                // question's do.
                VStack(alignment: .leading, spacing: HarklightDesignSystem.shape(.replyHeaderPaneGap)) {
                    choiceButton(action, in: group, selected: isSelected, drawsSurface: false)
                    note(action, in: group, inCard: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(ChoiceCardSurface(selected: isSelected, colors: detailColors))
            } else {
                choiceButton(action, in: group, selected: isSelected, drawsSurface: true)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: HarklightDesignSystem.shape(.choiceListSpacing) * 3) {
            ForEach(groups) { group in
                VStack(alignment: .leading, spacing: HarklightDesignSystem.shape(.choiceListSpacing)) {
                    Text(MessageMarkdown.attributed(group.question.rawValue))
                        .harklightType(.messageBody, scalesWithMessageText: true)
                        .fontWeight(.semibold)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .foregroundStyle(detailColors.text)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("request-group-\(group.id.rawValue)-question")
                        .id(GroupScrollRequest.anchorID(group.id.rawValue))
                    if hideAnswerControls {
                        ForEach(group.actions, id: \.id) { action in
                            Text(title(for: action, in: group))
                        }
                    } else {
                        ForEach(group.actions, id: \.id) { action in
                            actionRow(action, in: group)
                        }
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("request-group-\(group.id.rawValue)")
            }
        }
    }
}

/// A failed form answer: the circled exclamation mark with Retry, which
/// resends the same operation, and Edit where the server definitively did not
/// take it. Shows nothing otherwise.
private struct FormSubmissionFailureRow: View {
    @Environment(\.harklightSubmissionDisplay) private var submission
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.harklightMessageType) private var messageType

    var body: some View {
        if submission.isFailed(.answer) {
            HStack(spacing: 16) {
                Image(systemName: "exclamationmark.circle")
                    .harklightScaledSystemFont(size: 18, weight: .regular, relativeTo: .caption)
                    .foregroundStyle(HarklightDesignSystem.palette(for: colorScheme).coral)
                    .accessibilityLabel("Did not send")
                Spacer(minLength: 0)
                if submission.canEdit(.answer), let edit = submission.edit {
                    Button("Edit", action: edit)
                        .accessibilityIdentifier("request-form-edit")
                }
                if let retry = submission.retryAction(.answer) {
                    Button("Retry", action: retry)
                        .fontWeight(.semibold)
                        .accessibilityIdentifier("request-form-retry")
                }
            }
            .tint(HarklightDesignSystem.palette(for: colorScheme).message(messageType).beam)
            .padding(.vertical, 4)
        }
    }
}

private struct NoCommentChoiceRow: View {
    let selected: Bool
    let unavailable: Bool
    let canOpenFailureDetails: Bool
    let onSelect: () -> Void

    @Environment(\.harklightSubmissionDisplay) private var submission

    var body: some View {
        // A failed No comment that can retry resends the same operation.
        Button(action: selected ? (submission.retryAction(.noComment) ?? onSelect) : onSelect) {
            MessageChoiceLabel(title: "No comment", detail: "",
                               selected: selected, multiple: false,
                               suggested: false, submissionKind: .noComment)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityValue(selected && submission.isSending(.noComment) ? "Sending"
                            : selected && submission.isFailed(.noComment) ? "Did not send"
                            : selected ? "Selected" : "Not selected")
        .accessibilityHint(unavailable
            ? (canOpenFailureDetails
                ? "No comment was not accepted. Open the warning icon to view delivery details."
                : "No comment was not accepted. Choose another answer.")
            : "Select No comment as your answer, then send it with the checkmark.")
        .accessibilityIdentifier("request-no-comment")
    }
}

struct FailedResponseDialogCopyContent: Equatable {
    static let buttonAccessibilityIdentifier = "failed-response-copy"

    let summary: String
    let detail: String

    var text: String { "\(summary)\n\n\(detail)" }

    func copy(using action: (String) -> Void) {
        action(text)
    }
}

struct FailedResponseDialog: View {
    enum Detail {
        case localized(LocalizedStringResource)
        case plain(String)
    }

    let title: LocalizedStringResource
    let summary: LocalizedStringResource
    let detail: Detail
    var accessibilityPrefix = "failed-response"
    let canRetry: Bool
    let onRetry: (() -> Void)?
    let onCopy: (String) -> Void
    @Environment(\.locale) private var locale

    private var copyContent: FailedResponseDialogCopyContent {
        var localizedSummary = summary
        localizedSummary.locale = locale
        let detailText: String
        switch detail {
        case let .localized(resource):
            var localizedResource = resource
            localizedResource.locale = locale
            detailText = String(localized: localizedResource)
        case let .plain(text):
            detailText = text
        }
        return FailedResponseDialogCopyContent(
            summary: String(localized: localizedSummary),
            detail: detailText)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 16) {
                Text(title)
                    .font(.headline)
                    .accessibilityIdentifier("\(accessibilityPrefix)-title")
                Spacer(minLength: 8)
                Button("Copy") { copyContent.copy(using: onCopy) }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("\(accessibilityPrefix)-copy")
                if let onRetry {
                    Button("Retry", action: onRetry)
                        .buttonStyle(.borderedProminent)
                        .disabled(!canRetry)
                        .accessibilityIdentifier("failed-response-retry")
                }
            }
            .padding()
            Divider().accessibilityHidden(true)
            Text(copyContent.summary)
                .font(.body.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal)
                .padding(.top, 16)
                .accessibilityIdentifier("\(accessibilityPrefix)-summary")
            ScrollView {
                Text(copyContent.detail)
                    .font(.body)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                    .accessibilityIdentifier("\(accessibilityPrefix)-detail")
            }
            .accessibilityIdentifier("\(accessibilityPrefix)-detail-scroll")
        }
        .frame(minWidth: 280, minHeight: 260)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
