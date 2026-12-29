import AttentionDomain
import CoreTransferable
import QuickLook
import SwiftUI
import UIKit

/// What an answer's note and written reply need to take attachments: the
/// answer's draft session and the store that retains the files. Files belong
/// to the whole answer, beside its note or written reply.
@MainActor
struct AnswerAttachmentContext: Equatable {
    let session: ReplyEditorDraftSession
    let store: LivePresentationStore

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.session === rhs.session && lhs.store === rhs.store
    }

    func addImages(_ datas: [Data], unreadable: Int = 0) {
        guard !datas.isEmpty || unreadable > 0 else { return }
        let inputs = AttachmentImageNames.inputs(datas)
        let session = session, store = store
        session.beginPreparingAttachments(inputs.count)
        Task {
            let failures = await store.importAnswerImages(inputs, into: session)
            session.finishPreparingAttachments(inputs.count, failures: failures, unreadable: unreadable)
        }
    }

    func addFiles(_ result: Result<[URL], any Error>) {
        let session = session, store = store
        switch result {
        case let .success(urls):
            session.beginPreparingAttachments(urls.count)
            Task {
                let failures = await store.importAnswerFiles(urls, into: session)
                session.finishPreparingAttachments(urls.count, failures: failures, unreadable: 0)
            }
        case .failure:
            session.finishPreparingAttachments(0, failures: ["The selected files could not be opened."], unreadable: 0)
        }
    }

    func preview(_ file: ConversationFile) async throws -> URL {
        try await store.prepareAttachmentPreview(file, for: session.requestKey)
    }
}

/// An image on the pasteboard, read as its bytes; text never matches it.
struct PastedImage: Transferable {
    let data: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(importedContentType: .image) { PastedImage(data: $0) }
    }
}

extension EnvironmentValues {
    /// Set where an answer can take attachments; nil elsewhere.
    @Entry var answerAttachments: AnswerAttachmentContext? = nil
    /// False where one bar beside the whole answer shows its attachments, as
    /// on a grouped request; each field still takes pasted images.
    @Entry var answerAttachmentsBarInField = true
}

extension View {
    /// Pasted or dropped images become the answer's attachments, the same as
    /// picked ones. Text still pastes into the field.
    func answerAttachmentPaste(_ context: AnswerAttachmentContext?) -> some View {
        pasteDestination(for: PastedImage.self) { images in
            context?.addImages(images.map(\.data))
        } validator: { images in
            context == nil ? [] : images
        }
    }

    /// Opens `file` full size in Quick Look once `loader` has it on this device.
    func attachmentQuickLook(_ file: Binding<ConversationFile?>, loader: SenderPictureLoader?) -> some View {
        modifier(AttachmentQuickLook(file: file, loader: loader))
    }
}

private struct AttachmentQuickLook: ViewModifier {
    @Binding var file: ConversationFile?
    let loader: SenderPictureLoader?
    @State private var url: URL?

    func body(content: Content) -> some View {
        content
            .task(id: file) {
                guard let file, let loader else { return }
                let opened = try? await loader(file)
                guard !Task.isCancelled else { return }
                url = opened
                if opened == nil { self.file = nil }
            }
            .quickLookPreview($url)
            .onChange(of: url) { _, now in
                if now == nil { file = nil }
            }
    }
}

/// An answer's text field (a note or a written reply) as one white field
/// that also holds the answer's attachments. The paperclip floats over the
/// field's bottom-right corner; attached files take a row at the bottom of
/// the same field once there are any, and the paperclip then floats over
/// that row. Text and thumbnails keep clear of it. Without `context` the
/// field is the plain answer field.
struct AttachingAnswerField<Field: View>: View {
    let context: AnswerAttachmentContext?
    let colors: HarklightMessageColors
    let field: Field
    /// The paperclip's square, and so the room text and thumbnails leave for it.
    @ScaledMetric(relativeTo: .body) private var attachSide: CGFloat = 44

    init(context: AnswerAttachmentContext?, colors: HarklightMessageColors, @ViewBuilder field: () -> Field) {
        self.context = context
        self.colors = colors
        self.field = field()
    }

    var body: some View {
        let inset = AnswerFieldStyle.inset
        VStack(alignment: .leading, spacing: 0) {
            field
                .modifier(AnswerFieldText(colors: colors))
                .padding([.leading, .vertical], inset)
                .padding(.trailing, context == nil ? inset : attachSide)
            if let context {
                AnswerAttachmentsRow(context: context, clearance: attachSide)
                    .padding(.leading, inset)
            }
        }
        .modifier(AnswerFieldSurface(colors: colors))
        .overlay(alignment: .bottomTrailing) {
            if let context { AnswerAttachButton(context: context, side: attachSide) }
        }
    }
}

/// A grouped answer's attachments, which belong to the whole answer rather
/// than one question's field: the same paperclip at the trailing edge, and
/// the attached files in a row beside it once there are any.
struct AnswerAttachmentsArea: View {
    let context: AnswerAttachmentContext
    @ScaledMetric(relativeTo: .body) private var attachSide: CGFloat = 44

    var body: some View {
        AnswerAttachmentsRow(context: context, clearance: attachSide)
            .frame(maxWidth: .infinity, minHeight: attachSide, alignment: .leading)
            .overlay(alignment: .bottomTrailing) {
                AnswerAttachButton(context: context, side: attachSide)
            }
    }
}

/// The icon-only paperclip that opens the Photos, Camera and Files menu.
private struct AnswerAttachButton: View {
    let context: AnswerAttachmentContext
    let side: CGFloat
    @State private var pickers = AttachmentPickerState()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.harklightMessageType) private var messageType

    var body: some View {
        let session = context.session
        Menu {
            AttachmentSourceButtons(identifierPrefix: "request-attach", disabled: false,
                                    photos: { pickers.photos = true },
                                    camera: { pickers.camera = true },
                                    files: { pickers.files = true })
        } label: {
            Image(systemName: "paperclip")
                .font(.body)
                .foregroundStyle(HarklightDesignSystem.palette(for: colorScheme).message(messageType).text)
                .frame(width: side, height: side)
                .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        .accessibilityLabel("Add attachment")
        .accessibilityIdentifier("request-attach")
        .attachmentPickers($pickers, images: { context.addImages($0, unreadable: $1) },
                           files: { context.addFiles($0) },
                           loadingPhotos: { session.pickedPhotoLoads += $0 ? 1 : -1 })
    }
}

/// The answer's attachment thumbnails, with preparing and failure notes.
/// Nothing at all until something is attached or being prepared. Ends
/// `clearance` short of the trailing edge, where the paperclip floats.
private struct AnswerAttachmentsRow: View {
    let context: AnswerAttachmentContext
    let clearance: CGFloat
    @State private var opening: ConversationFile?

    private var session: ReplyEditorDraftSession { context.session }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !session.attachments.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 10) {
                        ForEach(session.attachments) { file in
                            AttachmentDraftThumbnail(file: file, local: context.store.isLocalExample,
                                                     storage: context.store.conversationThumbnailStorage,
                                                     removeDisabled: false,
                                                     identifier: "request-attachment-" + file.id.rawValue,
                                                     inspect: { opening = file },
                                                     remove: { session.removeAttachment(file.id) })
                        }
                    }
                    // Room for each thumbnail's Remove button, which overhangs it.
                    .padding(.top, 10)
                    .padding(.trailing, 10)
                }
                .scrollIndicators(.hidden)
                .accessibilityIdentifier("request-attachments")
            }
            if session.isPreparingAttachments {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("Preparing attachment…")
                }
                .font(.caption).foregroundStyle(.hkSecondary)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("request-attachments-preparing")
            }
            if let notice = session.attachmentNotice {
                Text(notice)
                    .font(.caption).foregroundStyle(.hkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("request-attachments-notice")
            }
        }
        .padding(.trailing, clearance)
        .padding(.bottom, hasContent ? AnswerFieldStyle.inset : 0)
        .attachmentQuickLook($opening, loader: { try await context.preview($0) })
    }

    private var hasContent: Bool {
        !session.attachments.isEmpty || session.isPreparingAttachments || session.attachmentNotice != nil
    }
}

/// An answer's attached files on its answered card: image thumbnails and file
/// chips, each opening the file full size.
struct AnswerFilesList: View {
    let files: [ConversationFile]
    let identifier: String
    var storage: ConversationFileStorage? = nil
    let loader: SenderPictureLoader?
    @State private var opening: ConversationFile?
    @State private var availablePreviews: Set<ExactText> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(files) { file in
                ConversationFileChip(file: file, local: false, storage: storage, loader: loader,
                                     previewAvailable: { available in
                    if available { availablePreviews.insert(file.id) } else { availablePreviews.remove(file.id) }
                }) {
                    opening = file
                }
                .accessibilityIdentifier("\(identifier)-file-\(file.id.rawValue)")
                .accessibilityValue(availablePreviews.contains(file.id) ? "Image preview available" : "")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("\(identifier)-files")
        .attachmentQuickLook($opening, loader: loader)
    }
}
