import SwiftUI
import UIKit

/// A multiline message editor whose keyboard Send key invokes an explicit action.
/// Pasted newlines remain text, including when the paste contains only a newline.
struct ConversationReturnTextView: UIViewRepresentable {
    @Binding var text: String
    let isEnabled: Bool
    let onReturn: () -> Void
    let onFocusChange: (Bool) -> Void
    /// Receives pasted images; pasted text still goes into the composer.
    var onPasteImages: ([NSItemProvider]) -> Void = { _ in }
    /// Tallest the composer may grow before it scrolls internally, so a long
    /// draft never squeezes the conversation above it.
    var maxHeight: CGFloat? = nil

    private let placeholder = "Write a message…"

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextView {
        let view = PasteAwareTextView()
        view.onPasteImages = { [weak coordinator = context.coordinator] providers in
            coordinator?.parent.onPasteImages(providers)
        }
        view.delegate = context.coordinator
        view.pasteDelegate = context.coordinator
        view.backgroundColor = .clear
        Self.applyTextLayout(to: view)
        view.textColor = UIColor { traits in
            UIColor(HarklightDesignSystem.palette(
                for: traits.userInterfaceStyle == .dark ? .dark : .light).text)
        }
        view.returnKeyType = .send
        view.isScrollEnabled = true
        view.accessibilityIdentifier = "sample-chat-composer"
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        if view.text != text {
            context.coordinator.invalidateSizeMeasurement()
            view.text = text
        }
        if view.isEditable != isEnabled {
            view.isEditable = isEnabled
        }
        if view.accessibilityTraits.contains(.notEnabled) == isEnabled {
            if isEnabled {
                view.accessibilityTraits.remove(.notEnabled)
            } else {
                view.accessibilityTraits.insert(.notEnabled)
            }
        }
        let accessibilityValue = text.isEmpty ? placeholder : text
        if view.accessibilityValue as? String != accessibilityValue {
            view.accessibilityValue = accessibilityValue
        }
    }

    /// The settings that decide how the composer's text wraps and how tall it is.
    static func applyTextLayout(to view: UITextView) {
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
    }

    /// Applies the available-space cap, but never below one line.
    static func capped(_ size: CGSize, lineHeight: CGFloat, maxHeight: CGFloat?) -> CGSize {
        guard let maxHeight else { return size }
        return CGSize(width: size.width, height: min(size.height, max(lineHeight, maxHeight)))
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView,
                      context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        return Self.capped(context.coordinator.composerSize(for: uiView, width: width),
                           lineHeight: uiView.font?.lineHeight ?? 20, maxHeight: maxHeight)
    }

    /// Offers Paste for an image on the pasteboard and sends it to the attachment
    /// strip instead of the text.
    final class PasteAwareTextView: UITextView {
        var onPasteImages: (([NSItemProvider]) -> Void)?

        override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
            if action == #selector(UIResponder.paste(_:)), isEditable, onPasteImages != nil,
               UIPasteboard.general.hasImages, !UIPasteboard.general.hasStrings {
                return true
            }
            return super.canPerformAction(action, withSender: sender)
        }

        override func paste(_ sender: Any?) {
            if UIPasteboard.general.hasImages, !UIPasteboard.general.hasStrings {
                let providers = UIPasteboard.general.itemProviders
                if case let .images(indices) = ConversationPasteRouting.route(providers: providers) {
                    onPasteImages?(indices.map { providers[$0] })
                    return
                }
            }
            super.paste(sender)
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate, UITextPasteDelegate {
        var parent: ConversationReturnTextView
        private var applyingPaste = false
        private var cachedMeasurementKey: MeasurementKey?
        private var cachedMeasurementSize: CGSize?
        /// Per layout, the last measured text that reached the five-line
        /// ceiling. Adding text to that draft can only add wrapped lines, so
        /// a longer draft with the same start and layout stays at the ceiling
        /// without laying out the whole draft again on every keystroke.
        private var tallestMeasurements: [LayoutKey: (text: String, size: CGSize)] = [:]

        private struct InsetsKey: Hashable {
            let top: CGFloat
            let left: CGFloat
            let bottom: CGFloat
            let right: CGFloat

            init(_ insets: UIEdgeInsets) {
                top = insets.top
                left = insets.left
                bottom = insets.bottom
                right = insets.right
            }
        }

        /// Everything except the text that decides how the text wraps.
        private struct LayoutKey: Hashable {
            let width: CGFloat
            let fontName: String?
            let fontPointSize: CGFloat
            let fontLineHeight: CGFloat
            let fontTraits: UInt32
            let textContainerInset: InsetsKey
            let contentInset: InsetsKey
            let adjustedContentInset: InsetsKey
            let lineFragmentPadding: CGFloat
            let isComposing: Bool

            init(_ textView: UITextView, width: CGFloat) {
                self.width = width
                fontName = textView.font?.fontName
                fontPointSize = textView.font?.pointSize ?? 0
                fontLineHeight = textView.font?.lineHeight ?? 20
                fontTraits = textView.font?.fontDescriptor.symbolicTraits.rawValue ?? 0
                textContainerInset = InsetsKey(textView.textContainerInset)
                contentInset = InsetsKey(textView.contentInset)
                adjustedContentInset = InsetsKey(textView.adjustedContentInset)
                lineFragmentPadding = textView.textContainer.lineFragmentPadding
                isComposing = textView.markedTextRange != nil
            }
        }

        private struct MeasurementKey: Equatable {
            let text: String
            let layout: LayoutKey

            init(_ textView: UITextView, width: CGFloat) {
                text = textView.text
                layout = LayoutKey(textView, width: width)
            }
        }

        init(_ parent: ConversationReturnTextView) { self.parent = parent }

        func invalidateSizeMeasurement() {
            cachedMeasurementKey = nil
            cachedMeasurementSize = nil
            tallestMeasurements.removeAll()
        }

        /// The composer's height for this text and width: one to five lines.
        func composerSize(for textView: UITextView, width: CGFloat) -> CGSize {
            if let cached = cachedSizeThatFits(for: textView, width: width) { return cached }
            let lineHeight = textView.font?.lineHeight ?? 20
            let measured = textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
            let size = CGSize(width: width, height: min(max(measured.height, lineHeight), lineHeight * 5))
            cacheSizeThatFits(size, for: textView, width: width, reachedTallest: measured.height >= lineHeight * 5)
            return size
        }

        private func cachedSizeThatFits(for textView: UITextView, width: CGFloat) -> CGSize? {
            let key = MeasurementKey(textView, width: width)
            if cachedMeasurementKey == key { return cachedMeasurementSize }
            if let tallest = tallestMeasurements[key.layout], key.text.hasPrefix(tallest.text) {
                return tallest.size
            }
            return nil
        }

        private func cacheSizeThatFits(_ size: CGSize, for textView: UITextView, width: CGFloat,
                                       reachedTallest: Bool) {
            let key = MeasurementKey(textView, width: width)
            cachedMeasurementKey = key
            cachedMeasurementSize = size
            tallestMeasurements[key.layout] = reachedTallest ? (key.text, size) : nil
        }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange,
                      replacementText replacement: String) -> Bool {
            if replacement == "\n", !applyingPaste, textView.markedTextRange == nil {
                parent.onReturn()
                return false
            }
            return true
        }

        func textViewDidChange(_ textView: UITextView) {
            parent.text = textView.text
            textView.accessibilityValue = textView.text.isEmpty ? parent.placeholder : textView.text
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            parent.onFocusChange(true)
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            parent.onFocusChange(false)
        }

        /// Images that arrive through the paste delegate (for example a drop)
        /// become attachments. Text items keep the default paste.
        func textPasteConfigurationSupporting(
            _ support: any UITextPasteConfigurationSupporting,
            transform item: UITextPasteItem
        ) {
            if case .images = ConversationPasteRouting.route(items: [item.itemProvider.registeredTypeIdentifiers]) {
                parent.onPasteImages([item.itemProvider])
                item.setNoResult()
            } else {
                item.setDefaultResult()
            }
        }

        func textPasteConfigurationSupporting(
            _ support: any UITextPasteConfigurationSupporting,
            performPasteOf attributedString: NSAttributedString,
            to range: UITextRange
        ) -> UITextRange {
            guard let view = support as? UITextView else { return range }
            applyingPaste = true
            defer { applyingPaste = false }
            view.replace(range, withText: attributedString.string)
            parent.text = view.text
            let end = view.position(from: range.start, offset: attributedString.string.utf16.count) ?? range.end
            return view.textRange(from: range.start, to: end) ?? range
        }
    }
}

extension EnvironmentValues {
    /// Tallest the Chat composer may grow in the space Chat currently has.
    @Entry var chatComposerMaxHeight: CGFloat? = nil
}

enum ChatComposerSizing {
    /// The composer may use at most a quarter of Chat's height, so history
    /// keeps most of a short screen while the keyboard is up.
    static func maxHeight(forPanelHeight height: CGFloat) -> CGFloat? {
        guard height > 0 else { return nil }
        return (height * 0.25).rounded(.down)
    }
}
