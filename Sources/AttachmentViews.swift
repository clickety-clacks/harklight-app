import AttentionDomain
import PhotosUI
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The small preview for one attached file: its image when the bytes are at
/// hand, otherwise its extension. Chat and answers share it.
struct ConversationAttachmentThumbnail: View {
    let file: ConversationFile
    let local: Bool
    var storage: ConversationFileStorage? = nil
    /// Fetches an image that is not yet on this device. Nil keeps the
    /// thumbnail to bytes already held, as Chat does.
    var loader: SenderPictureLoader? = nil
    var previewAvailable: (Bool) -> Void = { _ in }

    @State private var thumbnail: UIImage?
    @State private var loadedFile: ConversationFile?
    /// The file the latest load is for; an older load's result is dropped.
    @State private var wantedFile: ConversationFile?

    private var fileLabel: String {
        let ext = (file.name.rawValue as NSString).pathExtension
        return ext.isEmpty ? String(localized: "File") : ext.uppercased()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: HarklightDesignSystem.shape(.small))
        Group {
            if loadedFile == file, let image = thumbnail {
                Image(uiImage: image).resizable().scaledToFill()
                    .accessibilityIdentifier("conversation-thumbnail-" + file.id.rawValue)
            } else if local && (file.name.rawValue.hasPrefix("Photo") || file.name.rawValue.hasPrefix("Camera")) {
                SamplePicture(name: "harbor")
            } else {
                Text(verbatim: fileLabel)
                    .font(.caption)
                    .foregroundStyle(.hkSecondary)
            }
        }
        .task(id: file) {
            let source = file
            let storage = storage
            let loader = loader
            wantedFile = source
            // The load runs in its own task: SwiftUI can cancel this one
            // without starting another for the same file (for example when a
            // list above re-renders), and a cancelled download would leave
            // the file label in place for good. Awaiting the result is not
            // cancelled with it, so the finished image is always applied.
            let image = await Task { @MainActor () -> UIImage? in
                var bytes = await Task.detached(priority: .utility) { () -> Data? in
                    if case let .inline(bytes) = source.content { return bytes }
                    guard let url = try? storage?.cachedPreview(for: source) else { return nil as Data? }
                    return try? Data(contentsOf: url)
                }.value
                if bytes == nil, let loader, source.isImage, let url = try? await loader(source) {
                    bytes = await Task.detached(priority: .utility) { try? Data(contentsOf: url) }.value
                }
                guard let bytes else { return nil }
                return await ConversationThumbnailCache.shared.image(for: bytes)
            }.value
            // A newer file may have taken this view's place meanwhile.
            guard wantedFile == source else { return }
            thumbnail = image
            loadedFile = source
            previewAvailable(image != nil)
        }
        .frame(width: 72, height: 48)
        .background(.hkField, in: shape)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.hkLine, lineWidth: HarklightDesignSystem.shape(.lineWidth)))
    }
}

extension ConversationFile {
    /// True for a picture, judged from its declared type or its name.
    var isImage: Bool {
        if case let .v2Download(_, contentType?) = content, let type = UTType(mimeType: contentType) {
            return type.conforms(to: .image)
        }
        let ext = (name.rawValue as NSString).pathExtension
        return UTType(filenameExtension: ext)?.conforms(to: .image) == true
    }
}

/// One sent file: its thumbnail, name and size, as a button that opens it.
/// Chat replies and answered Requests show files this way.
struct ConversationFileChip: View {
    let file: ConversationFile
    /// The file whose bytes the thumbnail shows; Chat may show a local copy.
    var preview: ConversationFile? = nil
    let local: Bool
    var storage: ConversationFileStorage? = nil
    var loader: SenderPictureLoader? = nil
    var previewAvailable: (Bool) -> Void = { _ in }
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                ConversationAttachmentThumbnail(file: preview ?? file, local: local, storage: storage,
                                                loader: loader, previewAvailable: previewAvailable)
                VStack(alignment: .leading, spacing: 3) {
                    Text(file.name.rawValue)
                    Text(ByteCountFormatter.string(fromByteCount: Int64(clamping: file.byteCount), countStyle: .file))
                        .foregroundStyle(.hkSecondary)
                }
            }
        }
        .font(.caption).buttonStyle(.plain)
    }
}

/// A draft attachment's thumbnail with its Remove button.
struct AttachmentDraftThumbnail: View {
    let file: ConversationFile
    let local: Bool
    var storage: ConversationFileStorage? = nil
    let removeDisabled: Bool
    /// Identifies the thumbnail itself, not its Remove button.
    var identifier: String? = nil
    let inspect: () -> Void
    let remove: () -> Void

    var body: some View {
        Button(action: inspect) {
            ConversationAttachmentThumbnail(file: file, local: local, storage: storage)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(file.name.rawValue)
        .accessibilityIdentifier(identifier ?? "")
        .overlay(alignment: .topTrailing) {
            Button("Remove", systemImage: "xmark.circle.fill", action: remove)
                .labelStyle(.iconOnly)
                .font(.title3)
                .foregroundStyle(.hkSecondary, .hkPanel)
                .offset(x: 8, y: -8)
                .disabled(removeDisabled)
        }
    }
}

/// The places an attachment can come from: Photos, the camera where there is
/// one, and Files. Shown inside an attachment menu.
struct AttachmentSourceButtons: View {
    /// Prefix of each button's identifier: `<prefix>-photos`, `-camera`, `-files`.
    let identifierPrefix: String
    let disabled: Bool
    let photos: () -> Void
    let camera: () -> Void
    let files: () -> Void

    var body: some View {
        Button("Photos", systemImage: "photo.on.rectangle", action: photos)
            .accessibilityIdentifier(identifierPrefix + "-photos")
            .disabled(disabled)
        if ConversationCameraPicker.isAvailable {
            Button("Camera", systemImage: "camera", action: camera)
                .accessibilityIdentifier(identifierPrefix + "-camera")
                .disabled(disabled)
        }
        Button("Files", systemImage: "folder", action: files)
            .accessibilityIdentifier(identifierPrefix + "-files")
            .disabled(disabled)
    }
}

/// Which attachment picker is showing.
struct AttachmentPickerState {
    var photos = false
    var camera = false
    var files = false
}

extension View {
    /// Presents the Photos, camera and Files pickers. Images arrive as their
    /// bytes, with a count of those that could not be read.
    func attachmentPickers(_ state: Binding<AttachmentPickerState>,
                           images: @escaping ([Data], _ unreadable: Int) -> Void,
                           files: @escaping (Result<[URL], any Error>) -> Void,
                           loadingPhotos: @escaping (Bool) -> Void = { _ in }) -> some View {
        modifier(AttachmentPickers(state: state, images: images, files: files, loading: loadingPhotos))
    }
}

private struct AttachmentPickers: ViewModifier {
    @Binding var state: AttachmentPickerState
    let images: ([Data], Int) -> Void
    let files: (Result<[URL], any Error>) -> Void
    /// Called with true when a load of picked photos starts and with false
    /// when that same load ends, however it ends.
    let loading: (Bool) -> Void
    @State private var photoSelection: [PhotosPickerItem] = []
    @State private var loadingPhotos: [PhotosPickerItem] = []

    func body(content: Content) -> some View {
        content
            .photosPicker(isPresented: $state.photos, selection: $photoSelection, matching: .images)
            .onChange(of: photoSelection) { _, items in
                guard !items.isEmpty else { return }
                photoSelection = []
                loadingPhotos = items
            }
            .task(id: loadingPhotos) {
                let items = loadingPhotos
                guard !items.isEmpty else { return }
                // Each load reports its own start and end, so a load that is
                // cancelled (the field went away, or a new pick replaced it)
                // still ends, and no other load's state is touched.
                loading(true)
                defer { loading(false) }
                var loaded: [Data] = []
                for item in items {
                    if let data = try? await item.loadTransferable(type: Data.self) { loaded.append(data) }
                }
                guard !Task.isCancelled else { return }
                loadingPhotos = []
                images(loaded, items.count - loaded.count)
            }
            .fullScreenCover(isPresented: $state.camera) {
                ConversationCameraPicker { image in
                    state.camera = false
                    if let data = image.jpegData(compressionQuality: 0.9) {
                        images([data], 0)
                    } else {
                        images([], 1)
                    }
                } onCancel: { state.camera = false }
                .ignoresSafeArea()
            }
            .fileImporter(isPresented: $state.files, allowedContentTypes: [.item],
                          allowsMultipleSelection: true, onCompletion: files)
    }
}

@MainActor
enum AttachmentImageNames {
    /// Names images the way Chat does: "Photo <date time>", numbered when
    /// several arrive together.
    static func inputs(_ datas: [Data], at date: Date = Date()) -> [ConversationImageInput] {
        let stamp = Self.formatter.string(from: date)
        return datas.enumerated().map { index, data in
            ConversationImageInput(data: data, baseName: "Photo \(stamp)" + (datas.count > 1 ? " \(index + 1)" : ""))
        }
    }

    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return formatter
    }()
}
