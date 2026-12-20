import SwiftUI
import UIKit
import AttentionDomain
import ImageIO
import QuickLook
import Foundation

enum MessageTextLinks {
    /// Makes ordinary web URLs tappable with the standard system link
    /// behavior. The visible characters stay exactly as written; nothing
    /// else — including email addresses — is interpreted as a link or
    /// other markup.
    static func attributed(_ string: String) -> AttributedString {
        var result = AttributedString(string)
        link(in: &result)
        return result
    }

    /// Links the web addresses in already formatted text. A link the sender
    /// named, such as `[guide](https://example.com)`, keeps its own target.
    static func link(in attributed: inout AttributedString) {
        // The Markdown parser links bare addresses too, with its own idea of
        // where they end. Only `addresses(in:)` decides that.
        for run in attributed.runs {
            guard let link = run.link else { continue }
            let shown = String(attributed[run.range].characters)
            if hasWebScheme(shown), URL(string: shown) == link { attributed[run.range].link = nil }
        }
        let text = String(attributed.characters)
        for range in addresses(in: text) {
            if let url = URL(string: String(text[range])) { set(url, on: range, in: &attributed) }
        }
        // Addresses written without a scheme, such as www.example.com.
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return }
        for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let url = match.url, hasWebScheme(url.absoluteString),
                  let range = Range(match.range, in: text), !hasWebScheme(String(text[range])) else { continue }
            set(url, on: range, in: &attributed)
        }
    }

    /// The `http` and `https` addresses in the text. The web app ends an
    /// address by the same rules; e2e/links-in-messages.md has the shared cases.
    private static func addresses(in text: String) -> [Range<String.Index>] {
        text.matches(of: /(?i)https?:\/\/[^\s<>]+/).compactMap { match in
            var address = text[match.range]
            while let last = address.last {
                let closesNothing = switch last {
                case ")": address.count(where: { $0 == ")" }) > address.count(where: { $0 == "(" })
                case "]": address.count(where: { $0 == "]" }) > address.count(where: { $0 == "[" })
                default: ".,;:!?'\"”’".contains(last)
                }
                guard closesNothing else { break }
                address.removeLast()
            }
            guard let scheme = address.firstRange(of: "://"),
                  let host = address[scheme.upperBound...].first, !"/?#".contains(host) else { return nil }
            return address.startIndex..<address.endIndex
        }
    }

    private static func set(_ url: URL, on range: Range<String.Index>,
                            in attributed: inout AttributedString) {
        guard let lower = AttributedString.Index(range.lowerBound, within: attributed),
              let upper = AttributedString.Index(range.upperBound, within: attributed),
              attributed[lower..<upper].runs.allSatisfy({ $0.link == nil }) else { return }
        attributed[lower..<upper].link = url
    }

    private static func hasWebScheme(_ string: String) -> Bool {
        let string = string.lowercased()
        return string.hasPrefix("http://") || string.hasPrefix("https://")
    }
}

/// Parses sender-authored message text as Markdown while keeping block content
/// readable in SwiftUI `Text` previews. Foundation retains the inline
/// formatting and link attributes; visible prefixes stand in for block layout
/// that `Text` does not provide on its own.
enum MessageMarkdown {
    private struct BlockComponent: Hashable {
        let identity: Int
        let kind: PresentationIntent.Kind
    }

    private struct QuoteParagraph: Hashable {
        let quoteIdentity: Int
        let paragraphIdentity: Int
    }

    private final class CachedValue: NSObject, @unchecked Sendable {
        let attributed: AttributedString

        init(attributed: AttributedString) {
            self.attributed = attributed
        }
    }

    private final class Cache: @unchecked Sendable {
        private let values: NSCache<NSString, CachedValue> = {
            let values = NSCache<NSString, CachedValue>()
            values.countLimit = 4096
            values.totalCostLimit = 16 * 1024 * 1024
            return values
        }()

        func value(for source: String, prefix: String = "") -> CachedValue {
            let key = "\(prefix.utf8.count):\(prefix)\(source)" as NSString
            if let cached = values.object(forKey: key) { return cached }
            let parsed = prefix.isEmpty ? MessageMarkdown.makeValue(source).attributed
                : AttributedString(prefix) + value(for: source).attributed
            let cached = CachedValue(attributed: parsed)
            values.setObject(cached, forKey: key, cost: (source.utf8.count + prefix.utf8.count) * 4)
            return cached
        }
    }

    private static let cache = Cache()

    static func attributed(_ source: String) -> AttributedString {
        cache.value(for: source).attributed
    }

    static func visibleText(_ source: String) -> String {
        String(attributed(source).characters)
    }

    /// Titles stay on one line: a line break written in a title reads as a space.
    static func title(_ source: String, prefixedBy prefix: String = "") -> AttributedString {
        var result = cache.value(for: source, prefix: prefix).attributed
        let breaks = result.runs.filter { $0.inlinePresentationIntent?.contains(.softBreak) == true }
            .map { ($0.range, $0.attributes) }
        for (range, attributes) in breaks.reversed() {
            result.replaceSubrange(range, with: AttributedString(" ", attributes: attributes))
        }
        return result
    }

    static func attributed(_ source: String, prefixedBy prefix: String) -> AttributedString {
        cache.value(for: source, prefix: prefix).attributed
    }

    /// Parses authored text first, then bounds the compact cell preview so
    /// Markdown attributes and link targets survive truncation.
    static func preview(_ source: String, characterLimit: Int) -> AttributedString {
        truncate(attributed(source), characterLimit: characterLimit)
    }

    private static func truncate(_ content: AttributedString,
                                 characterLimit: Int) -> AttributedString {
        let limit = max(0, characterLimit)
        let visible = String(content.characters)
        guard visible.count > limit else { return content }
        let visibleEnd = visible.index(visible.startIndex, offsetBy: limit)
        guard let end = AttributedString.Index(visibleEnd, within: content) else { return content }
        var result = AttributedString(content[..<end])
        result += AttributedString("…")
        return result
    }

    private static func makeValue(_ source: String) -> CachedValue {
        let parsed = parse(source)

        var rendered = AttributedString()
        var previousBlock: [BlockComponent] = []
        var markedListItems = Set<Int>()
        var markedQuoteParagraphs = Set<QuoteParagraph>()

        for run in parsed.runs {
            let components = run.presentationIntent?.components ?? []
            let block = components.compactMap { component -> BlockComponent? in
                guard isBlockComponent(component.kind) else { return nil }
                return BlockComponent(identity: component.identity, kind: component.kind)
            }

            if !block.isEmpty {
                if !rendered.characters.isEmpty,
                   block != previousBlock,
                   !endsInLineBreak(rendered) {
                    rendered += AttributedString("\n")
                }
                previousBlock = block
            }

            var prefix = ""
            for (index, component) in components.enumerated() {
                switch component.kind {
                case .blockQuote:
                    let paragraphIdentity = components.prefix(index).first { parent in
                        if case .paragraph = parent.kind { return true }
                        return false
                    }?.identity ?? component.identity
                    if markedQuoteParagraphs.insert(QuoteParagraph(
                        quoteIdentity: component.identity,
                        paragraphIdentity: paragraphIdentity)).inserted {
                        prefix += "▏ "
                    }
                case let .listItem(ordinal):
                    if markedListItems.insert(component.identity).inserted {
                        let parentComponents = components.prefix(index)
                        let nearestListKind = components.enumerated()
                            .compactMap { offset, candidate -> (distance: Int, isOrdered: Bool)? in
                                switch candidate.kind {
                                case .orderedList:
                                    return (abs(offset - index), true)
                                case .unorderedList:
                                    return (abs(offset - index), false)
                                default:
                                    return nil
                                }
                            }
                            .min { $0.distance < $1.distance }
                        // Foundation encodes ordered-list position directly on
                        // the list item; its parent may appear on either side
                        // of that item in the presentation-intent chain.
                        let isOrdered = nearestListKind?.isOrdered ?? (ordinal > 0)
                        let depth = parentComponents.reduce(into: 0) { count, parent in
                            if case .listItem(_) = parent.kind { count += 1 }
                        }
                        prefix += String(repeating: "\u{00a0}\u{00a0}",
                                         count: max(0, depth))
                        prefix += isOrdered ? "\(ordinal). " : "• "
                    }
                default:
                    break
                }
            }

            if !prefix.isEmpty {
                rendered += AttributedString(prefix)
            }

            var content = AttributedString(parsed[run.range])
            // Foundation reports a single written line break as a space. Show
            // it as written, keeping any quote bar on the new line. The intent
            // stays on the run so titles and paragraph spacing can find it.
            if run.inlinePresentationIntent?.contains(.softBreak) == true {
                let quoteBars = components.filter { $0.kind == .blockQuote }.map { _ in "▏ " }
                content = AttributedString("\n" + quoteBars.joined(), attributes: run.attributes)
            }
            if components.contains(where: { component in
                if case .codeBlock(_) = component.kind { return true }
                return false
            }) {
                content.inlinePresentationIntent = [.code]
            } else if components.contains(where: { component in
                if case .header(_) = component.kind { return true }
                return false
            }) {
                var inlineIntent = content.inlinePresentationIntent ?? []
                inlineIntent.insert(.stronglyEmphasized)
                content.inlinePresentationIntent = inlineIntent
            }
            rendered += content
        }

        // A closing code block ends in a line break that would draw as an
        // empty line under the message.
        while endsInLineBreak(rendered) {
            rendered.characters.removeLast()
        }

        MessageTextLinks.link(in: &rendered)
        return CachedValue(attributed: rendered)
    }

    private static func parse(_ source: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .full,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        return (try? AttributedString(markdown: source, options: options))
            ?? AttributedString(source)
    }

    private static func isBlockComponent(_ kind: PresentationIntent.Kind) -> Bool {
        switch kind {
        case .paragraph:
            return true
        case .header(_), .orderedList, .unorderedList, .listItem(_), .blockQuote,
             .codeBlock(_), .thematicBreak, .table(_), .tableCell(_), .tableHeaderRow,
             .tableRow(_):
            return true
        @unknown default:
            return false
        }
    }

    private static func endsInLineBreak(_ string: AttributedString) -> Bool {
        guard let last = string.characters.last else { return false }
        return last == "\n" || last == "\r"
    }
}

/// Renders a request body as selectable attributed text with UIKit's built-in
/// link interactions and an accessibility-stable text view.
struct SystemDetectedMessageBody: UIViewRepresentable {
    let text: String
    let foregroundColor: Color
    var onPlainTap: (() -> Void)? = nil
    var lineLimit: Int? = nil

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.messageTextSize) private var messageTextSize

    static func attributedMessage(_ text: String,
                                  foregroundColor: UIColor,
                                  bodyFont: UIFont) -> NSAttributedString {
        let markdown = MessageMarkdown.attributed(text)
        let rendered = NSMutableAttributedString(string: "")
        var softBreaks: [Int] = []
        for run in markdown.runs {
            if run.inlinePresentationIntent?.contains(.softBreak) == true {
                softBreaks.append(rendered.length)
            }
            let content = AttributedString(markdown[run.range])
            // Markdown supplies Foundation attributes; UIKit font and color are
            // applied below. Avoid loading every SDK attribute scope on first open.
            let attributed = (try? NSAttributedString(
                content, including: AttributeScopes.FoundationAttributes.self))
                ?? NSAttributedString(content)
            let piece = NSMutableAttributedString(attributedString: attributed)
            if piece.length > 0 {
                let fullRange = NSRange(location: 0, length: piece.length)
                piece.addAttribute(.font,
                                   value: Self.bodyFont(
                                    matching: run.inlinePresentationIntent,
                                    base: bodyFont),
                                   range: fullRange)
                piece.addAttribute(.foregroundColor,
                                   value: foregroundColor,
                                   range: fullRange)
                piece.addAttribute(.paragraphStyle,
                                   value: Self.bodyParagraphStyle(for: bodyFont),
                                   range: fullRange)
            }
            rendered.append(piece)
        }
        // A written line break is not a new paragraph, so it gets no gap below.
        let lineStyle = Self.bodyParagraphStyle(for: bodyFont, spacing: 0)
        for location in softBreaks {
            let line = (rendered.string as NSString).paragraphRange(for: NSRange(location: location, length: 1))
            rendered.addAttribute(.paragraphStyle, value: lineStyle, range: line)
        }
        return rendered
    }

    /// The design's message body line height, 1.5 times the size.
    private static func bodyParagraphStyle(for bodyFont: UIFont,
                                           spacing: CGFloat? = nil) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        let lineHeight = bodyFont.pointSize * 1.5
        style.minimumLineHeight = lineHeight
        style.maximumLineHeight = lineHeight
        style.paragraphSpacing = spacing ?? bodyFont.pointSize * 0.5
        return style
    }

    private static func bodyFont(matching intent: InlinePresentationIntent?,
                                 base bodyFont: UIFont) -> UIFont {
        let presentation = intent ?? []
        if presentation.contains(.code) {
            let weight: UIFont.Weight = presentation.contains(.stronglyEmphasized) ? .bold : .regular
            let monospaced = UIFont.monospacedSystemFont(ofSize: bodyFont.pointSize, weight: weight)
            guard presentation.contains(.emphasized) else { return monospaced }
            let monospacedTraits = monospaced.fontDescriptor.symbolicTraits.union(.traitItalic)
            guard let descriptor = monospaced.fontDescriptor.withSymbolicTraits(monospacedTraits) else {
                return monospaced
            }
            return UIFont(descriptor: descriptor, size: bodyFont.pointSize)
        }

        var emphasis: UIFontDescriptor.SymbolicTraits = []
        if presentation.contains(.stronglyEmphasized) {
            emphasis.insert(.traitBold)
        }
        if presentation.contains(.emphasized) {
            emphasis.insert(.traitItalic)
        }
        guard !emphasis.isEmpty,
              let descriptor = bodyFont.fontDescriptor.withSymbolicTraits(emphasis) else {
            return bodyFont
        }
        return UIFont(descriptor: descriptor, size: bodyFont.pointSize)
    }

    private var preferredBodyFont: UIFont {
        HarklightTypography.resolve(.messageBody, dynamicTypeSize: dynamicTypeSize,
                                    messageTextSize: messageTextSize).font
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private var text: String?
        private static let detector = try? NSDataDetector(types:
            NSTextCheckingResult.CheckingType.link.rawValue |
            NSTextCheckingResult.CheckingType.phoneNumber.rawValue |
            NSTextCheckingResult.CheckingType.address.rawValue |
            NSTextCheckingResult.CheckingType.date.rawValue |
            NSTextCheckingResult.CheckingType.transitInformation.rawValue)
        private var detectedItems: [NSTextCheckingResult] = []

        @objc func plainTap(_ recognizer: UITapGestureRecognizer) {
            guard let view = recognizer.view as? MessageTextView else { return }
            view.onPlainTap?()
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let view = recognizer.view as? MessageTextView,
                  view.onPlainTap != nil, view.selectedRange.length == 0 else { return false }
            let point = recognizer.location(in: view)
            guard let position = view.closestPosition(to: point), view.attributedText.length > 0 else { return true }
            let offset = view.offset(from: view.beginningOfDocument, to: position)
            let index = min(offset, view.attributedText.length - 1)
            guard let start = view.position(from: view.beginningOfDocument, offset: index),
                  let end = view.position(from: start, offset: 1),
                  let hit = view.textRange(from: start, to: end),
                  view.firstRect(for: hit).insetBy(dx: -3, dy: -3).contains(point) else { return true }
            if view.attributedText.attribute(.link, at: index, effectiveRange: nil) != nil { return false }
            return !detectedItems.contains { NSLocationInRange(index, $0.range) }
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                               shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
            // Let UIKit's word and paragraph selection take precedence over navigation.
            guard let view = recognizer.view,
                  let multiTap = other as? UITapGestureRecognizer,
                  multiTap.numberOfTapsRequired > 1 else { return false }
            return multiTap.view?.isDescendant(of: view) == true
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }

        private var bodyFont: UIFont?
        private var foregroundColor: UIColor?

        func updateText(_ text: String, bodyFont: UIFont, foregroundColor: UIColor,
                        in textView: UITextView) {
            guard self.text != text || self.bodyFont?.isEqual(bodyFont) != true ||
                    self.foregroundColor?.isEqual(foregroundColor) != true else { return }
            self.text = text
            self.bodyFont = bodyFont
            self.foregroundColor = foregroundColor
            // An unchanged SwiftUI update must not rebuild Markdown or reset the
            // text view's formatting and selection by assigning its base font.
            textView.font = bodyFont
            textView.attributedText = SystemDetectedMessageBody.attributedMessage(
                text, foregroundColor: foregroundColor, bodyFont: bodyFont)
            if let view = textView as? MessageTextView, view.onPlainTap != nil {
                let body = textView.attributedText.string
                detectedItems = Self.detector?.matches(in: body,
                    range: NSRange(body.startIndex..<body.endIndex, in: body)) ?? []
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// UIKit omits Select All for an already selected word in read-only text.
    /// Keep the standard selection and Copy implementations, but make whole
    /// message selection available alongside copying a selected passage.
    final class MessageTextView: UITextView {
        var onPlainTap: (() -> Void)?

        override func accessibilityActivate() -> Bool {
            guard let onPlainTap else { return super.accessibilityActivate() }
            onPlainTap()
            return true
        }

        override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
            if action == #selector(selectAll(_:)) {
                return hasText && selectedRange.length < (text as NSString).length
            }
            return super.canPerformAction(action, withSender: sender)
        }
    }

    func makeUIView(context: Context) -> UITextView {
        let textView = MessageTextView()
        textView.onPlainTap = onPlainTap
        if onPlainTap != nil {
            let tap = UITapGestureRecognizer(target: context.coordinator,
                action: #selector(Coordinator.plainTap(_:)))
            tap.delegate = context.coordinator
            tap.cancelsTouchesInView = false
            textView.addGestureRecognizer(tap)
        }
        textView.isEditable = false
        textView.isSelectable = true
        textView.dataDetectorTypes = .all
        textView.isScrollEnabled = false
        textView.backgroundColor = .clear
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        updateLineLimit(on: textView)
        let bodyFont = preferredBodyFont
        textView.adjustsFontForContentSizeCategory = true
        context.coordinator.updateText(text, bodyFont: bodyFont,
            foregroundColor: UIColor(foregroundColor), in: textView)
        updateColors(on: textView)
        textView.accessibilityIdentifier = "request-message-body"
        return textView
    }

    func updateUIView(_ textView: UITextView, context: Context) {
        (textView as? MessageTextView)?.onPlainTap = onPlainTap
        updateLineLimit(on: textView)
        let bodyFont = preferredBodyFont
        context.coordinator.updateText(text, bodyFont: bodyFont,
            foregroundColor: UIColor(foregroundColor), in: textView)
        updateColors(on: textView)
    }

    func sizeThatFits(_ proposal: ProposedViewSize,
                      uiView: UITextView,
                      context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        let fittingSize = uiView.sizeThatFits(
            CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: fittingSize.height)
    }

    private func updateLineLimit(on textView: UITextView) {
        let maximum = lineLimit ?? 0
        guard textView.textContainer.maximumNumberOfLines != maximum else { return }
        textView.textContainer.maximumNumberOfLines = maximum
        textView.textContainer.lineBreakMode = maximum == 0 ? .byWordWrapping : .byTruncatingTail
        textView.invalidateIntrinsicContentSize()
    }

    private func updateColors(on textView: UITextView) {
        let color = UIColor(foregroundColor)
        if textView.textColor?.isEqual(color) != true {
            textView.textColor = color
        }
        if textView.tintColor?.isEqual(color) != true {
            textView.tintColor = color
        }

        let currentLinkAttributes = textView.linkTextAttributes ?? [:]
        let currentLinkColor = currentLinkAttributes[.foregroundColor] as? UIColor
        let currentUnderline = (currentLinkAttributes[.underlineStyle] as? NSNumber)?.intValue
        let underlineStyle = NSUnderlineStyle.single.rawValue
        if currentLinkColor?.isEqual(color) != true || currentUnderline != underlineStyle {
            textView.linkTextAttributes = [
                .foregroundColor: color,
                .underlineStyle: underlineStyle
            ]
        }
    }
}

struct SceneTextView: View {
    let text: String
    let style: SceneTextStyle

    var body: some View {
        switch style {
        case .title:
            Text(text).font(.title2.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
        case .body:
            Text(text).font(.body).fixedSize(horizontal: false, vertical: true)
        case .caption:
            Text(text).font(.caption).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct PointGestureCapture {
    private var capturedBounds: CGRect?
    private var isCancelled = false

    mutating func update(at location: CGPoint, in bounds: CGRect) -> PointValue? {
        guard !isCancelled else { return nil }
        let isDragging = capturedBounds != nil
        if let capturedBounds, capturedBounds != bounds {
            isCancelled = true
            return nil
        }
        guard let point = PointTransform.select(pointerX: location.x,
                                                pointerY: location.y,
                                                bounds: bounds,
                                                dragging: isDragging) else {
            isCancelled = true
            return nil
        }
        if capturedBounds == nil {
            capturedBounds = bounds
        }
        return point
    }

    mutating func finish(at location: CGPoint, in bounds: CGRect) -> PointValue? {
        defer { gestureDidEnd() }
        guard !isCancelled,
              let capturedBounds,
              capturedBounds == bounds else { return nil }
        return PointTransform.select(pointerX: location.x,
                                     pointerY: location.y,
                                     bounds: bounds,
                                     dragging: true)
    }

    mutating func cancelIfBoundsChanged(to bounds: CGRect) {
        guard let capturedBounds, capturedBounds != bounds else { return }
        isCancelled = true
    }

    mutating func gestureDidEnd() {
        self = Self()
    }
}

struct DecodedSenderPicture: @unchecked Sendable {
    let image: CGImage
}

/// Decoded sender pictures, shared by every picture canvas. A picture is
/// decoded for the size it is shown at, not at full camera resolution for a
/// small card, and not again each time a card appears.
final class SenderPictureCache: @unchecked Sendable {
    static let shared = SenderPictureCache()

    private final class Entry: NSObject, @unchecked Sendable {
        let picture: DecodedSenderPicture
        /// The largest pixel dimension requested when it was decoded.
        let decodedAt: Int
        init(_ picture: DecodedSenderPicture, decodedAt: Int) {
            self.picture = picture
            self.decodedAt = decodedAt
        }

        /// Covers a shown size up to the size it was decoded for, or any size
        /// when the whole picture is smaller than that.
        func covers(_ maxPixelSize: Int) -> Bool {
            decodedAt >= maxPixelSize || max(picture.image.width, picture.image.height) < decodedAt
        }
    }

    private let pictures: NSCache<NSString, Entry> = {
        let pictures = NSCache<NSString, Entry>()
        pictures.totalCostLimit = 64 * 1024 * 1024
        return pictures
    }()

    /// The largest pixel dimension to decode for a canvas whose longer side is
    /// `points` long. Rounded up to a 256 pixel step, so small layout changes
    /// reuse a decode, and never above the 4096 pixels decoded before.
    static func pixelSize(forPoints points: CGFloat, scale: CGFloat) -> Int {
        let pixels = Int((points * scale).rounded(.up))
        guard pixels > 0 else { return 0 }
        return min(4096, (pixels + 255) / 256 * 256)
    }

    /// A decode of this file that is at least as large as `maxPixelSize`.
    func cached(_ file: ConversationFile, atLeast maxPixelSize: Int) -> DecodedSenderPicture? {
        guard let entry = pictures.object(forKey: Self.key(file)), entry.covers(maxPixelSize) else { return nil }
        return entry.picture
    }

    /// A cached decode at least as large as `maxPixelSize`, or decodes the file
    /// at `url` for that size and keeps it. Call off the main thread.
    func picture(for file: ConversationFile, at url: URL, maxPixelSize: Int) -> DecodedSenderPicture? {
        if let cached = cached(file, atLeast: maxPixelSize) { return cached }
        guard let decoded = Self.decode(at: url, maxPixelSize: maxPixelSize) else { return nil }
        let key = Self.key(file)
        // Keep the largest decode, so a smaller canvas reuses it.
        if (pictures.object(forKey: key)?.decodedAt ?? 0) < maxPixelSize {
            pictures.setObject(Entry(decoded, decodedAt: maxPixelSize), forKey: key,
                               cost: decoded.image.bytesPerRow * decoded.image.height)
        }
        return decoded
    }

    /// The file's content hash identifies the picture, so a replaced file is
    /// never shown from an older decode.
    private static func key(_ file: ConversationFile) -> NSString {
        "\(file.sha256.rawValue)/\(file.name.rawValue)" as NSString
    }

    static func decode(at url: URL, maxPixelSize: Int) -> DecodedSenderPicture? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else { return nil }
        let thumbnailOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions) else { return nil }
        return DecodedSenderPicture(image: image)
    }
}

typealias SenderPictureLoader = @MainActor (ConversationFile) async throws -> URL

@MainActor
struct SenderIllustrationCanvas: View {
    let illustration: SenderIllustration
    let point: PointValue?
    let deliveredFiles: [ConversationFile]
    let pictureLoader: SenderPictureLoader?

    @State private var pictureStates: [ExactText: PictureState] = [:]
    @State private var currentLoad: UUID?
    /// The files the shown pictures came from, so a size-only change keeps them.
    @State private var loadedFiles: String?
    /// The pixel size pictures are decoded at, from the canvas's shown size.
    @State private var pictureSize = 0
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.harklightMessageType) private var messageType

    enum PictureState {
        case loading
        case unavailable
        case ready(DecodedSenderPicture)
    }

    init(illustration: SenderIllustration,
         point: PointValue?,
         deliveredFiles: [ConversationFile] = [],
         pictureLoader: SenderPictureLoader? = nil) {
        self.illustration = illustration
        self.point = point
        self.deliveredFiles = deliveredFiles
        self.pictureLoader = pictureLoader
    }

    var body: some View {
        GeometryReader { geometry in
            let rect = Self.fittedRect(size: geometry.size,
                                       sourceWidth: illustration.width,
                                       sourceHeight: illustration.height)
            let markerColor = HarklightDesignSystem.palette(for: colorScheme).typeColor(messageType)
            Canvas { context, _ in
                context.clip(to: Path(rect))
                for primitive in illustration.primitives {
                    Self.draw(primitive, context: &context, rect: rect,
                              sourceWidth: illustration.width, sourceHeight: illustration.height,
                              pictureStates: pictureStates)
                }
                if let point {
                    Self.draw(point, color: markerColor, context: &context, rect: rect)
                }
            }
        }
        .aspectRatio(CGFloat(illustration.width) / CGFloat(illustration.height), contentMode: .fit)
        .frame(maxWidth: .infinity)
        .accessibilityHidden(true)
        .onGeometryChange(for: CGFloat.self) { max($0.size.width, $0.size.height) } action: { points in
            pictureSize = SenderPictureCache.pixelSize(forPoints: points, scale: displayScale)
        }
        .task(id: pictureTaskID) {
            await loadPictures()
        }
    }

    private var pictureTaskID: String { pictureFiles + "\n\(pictureSize)" }

    private var pictureFiles: String {
        let filesByName = Dictionary(deliveredFiles.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        return imageFileNames.map { name in
            let file = filesByName[name]
            return [name.rawValue, file?.sha256.rawValue ?? "", String(file?.byteCount ?? 0)].joined(separator: "\u{0}")
        }.sorted().joined(separator: "\n")
    }

    private var imageFileNames: Set<ExactText> {
        Set(illustration.primitives.compactMap { primitive in
            if case let .image(_, _, _, _, file) = primitive { return file }
            return nil
        })
    }

    private func loadPictures() async {
        let load = UUID()
        currentLoad = load
        // A size-only change keeps the shown pictures until larger decodes replace them.
        pictureStates = Self.statesForNewLoad(pictureStates, sameFiles: loadedFiles == pictureFiles)
        loadedFiles = pictureFiles
        // The canvas has no size yet; the task runs again once it has one.
        guard !imageFileNames.isEmpty, pictureSize > 0 else { return }
        let pictureSize = pictureSize
        let filesByName = Dictionary(deliveredFiles.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        for name in imageFileNames {
            guard let file = filesByName[name], let pictureLoader else {
                pictureStates[name] = .unavailable
                continue
            }
            if let cached = SenderPictureCache.shared.cached(file, atLeast: pictureSize) {
                pictureStates[name] = .ready(cached)
                continue
            }
            if pictureStates[name] == nil { pictureStates[name] = .loading }
            let state = await Self.loadPicture(file, maxPixelSize: pictureSize, with: pictureLoader)
            // A newer load, for changed files or size, owns the pictures now.
            guard currentLoad == load else { return }
            pictureStates[name] = Self.state(after: state, replacing: pictureStates[name])
        }
    }

    /// What a new load starts from: the ready pictures when only the size
    /// changed, and nothing when the files changed.
    static func statesForNewLoad(_ previous: [ExactText: PictureState],
                                 sameFiles: Bool) -> [ExactText: PictureState] {
        guard sameFiles else { return [:] }
        return previous.filter { if case .ready = $0.value { true } else { false } }
    }

    /// A failed larger decode keeps the picture already shown.
    static func state(after loaded: PictureState, replacing current: PictureState?) -> PictureState {
        if case .ready = loaded { return loaded }
        if case .ready = current { return current! }
        return loaded
    }

    /// Loads one picture to its end, even when the calling task is cancelled.
    /// SwiftUI can cancel this view's task while the picture stays on screen
    /// (opening a message can report it as disappearing) and not start it
    /// again, so a load tied to that task would leave the picture loading.
    static func loadPicture(_ file: ConversationFile, maxPixelSize: Int = 4096,
                            with pictureLoader: @escaping SenderPictureLoader) async -> PictureState {
        await Task { @MainActor () -> PictureState in
            do {
                let url = try await pictureLoader(file)
                let decoded = await Task.detached(priority: .userInitiated) {
                    SenderPictureCache.shared.picture(for: file, at: url, maxPixelSize: maxPixelSize)
                }.value
                return decoded.map(PictureState.ready) ?? .unavailable
            } catch {
                return .unavailable
            }
        }.value
    }

    static func fittedRect(size: CGSize, sourceWidth: Int, sourceHeight: Int) -> CGRect {
        guard size.width > 0, size.height > 0 else { return .zero }
        let scale = min(size.width / CGFloat(sourceWidth), size.height / CGFloat(sourceHeight))
        let width = CGFloat(sourceWidth) * scale
        let height = CGFloat(sourceHeight) * scale
        return CGRect(x: (size.width - width) / 2,
                      y: (size.height - height) / 2,
                      width: width,
                      height: height)
    }

    static func imageDestinationRect(imageSize: CGSize, in elementRect: CGRect) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0,
              elementRect.width > 0, elementRect.height > 0 else { return .zero }
        let scale = min(elementRect.width / imageSize.width,
                        elementRect.height / imageSize.height)
        let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        return CGRect(x: elementRect.midX - size.width / 2,
                      y: elementRect.midY - size.height / 2,
                      width: size.width,
                      height: size.height)
    }

    private static func draw(_ primitive: GraphicPrimitive,
                             context: inout GraphicsContext,
                             rect: CGRect,
                             sourceWidth: Int,
                             sourceHeight: Int,
                             pictureStates: [ExactText: PictureState]) {
        let scaleX = rect.width / CGFloat(sourceWidth)
        let scaleY = rect.height / CGFloat(sourceHeight)
        func x(_ value: Int) -> CGFloat { rect.minX + CGFloat(value) * scaleX }
        func y(_ value: Int) -> CGFloat { rect.minY + CGFloat(value) * scaleY }

        switch primitive {
        case let .rect(px, py, width, height, fill):
            let shape = Path(CGRect(x: x(px), y: y(py), width: CGFloat(width) * scaleX, height: CGFloat(height) * scaleY))
            context.fill(shape, with: .color(Self.color(fill)))
        case let .circle(cx, cy, radius, fill):
            let width = CGFloat(radius) * scaleX
            let height = CGFloat(radius) * scaleY
            let shape = Path(ellipseIn: CGRect(x: x(cx) - width, y: y(cy) - height, width: width * 2, height: height * 2))
            context.fill(shape, with: .color(Self.color(fill)))
        case let .line(x1, y1, x2, y2, stroke, strokeWidth):
            var path = Path()
            path.move(to: CGPoint(x: x(x1), y: y(y1)))
            path.addLine(to: CGPoint(x: x(x2), y: y(y2)))
            context.stroke(path, with: .color(Self.color(stroke)), lineWidth: CGFloat(strokeWidth) * min(scaleX, scaleY))
        case let .text(px, py, value, fill, fontSize, align):
            let anchor: UnitPoint
            switch align {
            case .start: anchor = .bottomLeading
            case .middle: anchor = .bottom
            case .end: anchor = .bottomTrailing
            }
            let text = Text(value.rawValue)
                .font(.system(size: CGFloat(fontSize) * min(scaleX, scaleY)))
                .foregroundColor(Self.color(fill))
            context.draw(text, at: CGPoint(x: x(px), y: y(py)), anchor: anchor)
        case let .image(px, py, width, height, file):
            let elementRect = CGRect(x: x(px), y: y(py),
                                     width: CGFloat(width) * scaleX,
                                     height: CGFloat(height) * scaleY)
            switch pictureStates[file] {
            case let .ready(picture):
                let imageRect = Self.imageDestinationRect(
                    imageSize: CGSize(width: picture.image.width, height: picture.image.height),
                    in: elementRect)
                context.draw(Image(decorative: picture.image, scale: 1), in: imageRect)
            case .unavailable:
                Self.drawPictureFallback(in: elementRect, context: &context)
            case .loading:
                context.fill(Path(elementRect), with: .color(Color.gray.opacity(0.16)))
            case nil:
                if elementRect.isEmpty {
                    break
                }
                context.fill(Path(elementRect), with: .color(Color.gray.opacity(0.16)))
            }
        }
    }

    private static func drawPictureFallback(in rect: CGRect, context: inout GraphicsContext) {
        var fallbackContext = context
        fallbackContext.clip(to: Path(rect))
        fallbackContext.fill(Path(roundedRect: rect, cornerSize: CGSize(width: 6, height: 6)),
                             with: .color(Color.gray.opacity(0.32)))
        let fontSize = min(12, max(7, rect.width / 14))
        let label = Text("Picture could not\nbe shown")
            .font(.system(size: fontSize, weight: .medium))
            .foregroundColor(.primary)
        fallbackContext.draw(label, at: CGPoint(x: rect.midX, y: rect.midY), anchor: .center)
    }

    /// The app's marker for a chosen point, in the message's type color.
    private static func draw(_ point: PointValue, color: Color, context: inout GraphicsContext, rect: CGRect) {
        let center = CGPoint(x: rect.minX + rect.width * CGFloat(point.x) / 1000,
                             y: rect.minY + rect.height * CGFloat(point.y) / 1000)
        let radius: CGFloat = 8
        let circle = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        context.fill(circle, with: .color(.white))
        context.stroke(circle, with: .color(color), lineWidth: 2)
        var cross = Path()
        cross.move(to: CGPoint(x: center.x - 13, y: center.y))
        cross.addLine(to: CGPoint(x: center.x + 13, y: center.y))
        cross.move(to: CGPoint(x: center.x, y: center.y - 13))
        cross.addLine(to: CGPoint(x: center.x, y: center.y + 13))
        context.stroke(cross, with: .color(color), lineWidth: 2)
    }

    private static func color(_ value: ExactText) -> Color {
        let digits = Array(value.rawValue.utf8.dropFirst())
        guard digits.count == 6 else { return .clear }
        let parts = stride(from: 0, to: 6, by: 2).map { index in
            UInt8(String(decoding: digits[index..<(index + 2)], as: UTF8.self), radix: 16) ?? 0
        }
        return Color(red: Double(parts[0]) / 255, green: Double(parts[1]) / 255, blue: Double(parts[2]) / 255)
    }
}

struct AdaptiveGridLayout: Layout {
    let maxColumns: Int
    let minimumItemWidth: CGFloat
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let availableWidth = max(1, proposal.width ?? minimumItemWidth * CGFloat(maxColumns))
        let columns = columnCount(width: availableWidth)
        let cellWidth = max(1, (availableWidth - spacing * CGFloat(columns - 1)) / CGFloat(columns))
        let sizes = subviews.map { $0.sizeThatFits(ProposedViewSize(width: cellWidth, height: nil)) }
        var height: CGFloat = 0
        for start in stride(from: 0, to: sizes.count, by: columns) {
            let row = sizes[start..<min(start + columns, sizes.count)]
            height += row.map(\.height).max() ?? 0
            if start + columns < sizes.count { height += spacing }
        }
        return CGSize(width: availableWidth, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let columns = columnCount(width: bounds.width)
        let cellWidth = max(1, (bounds.width - spacing * CGFloat(columns - 1)) / CGFloat(columns))
        let sizes = subviews.map { $0.sizeThatFits(ProposedViewSize(width: cellWidth, height: nil)) }
        var rowY = bounds.minY
        for start in stride(from: 0, to: sizes.count, by: columns) {
            let end = min(start + columns, sizes.count)
            let rowHeight = sizes[start..<end].map(\.height).max() ?? 0
            for index in start..<end {
                let column = index - start
                let origin = CGPoint(x: bounds.minX + CGFloat(column) * (cellWidth + spacing), y: rowY)
                subviews[index].place(at: origin,
                                      anchor: .topLeading,
                                      proposal: ProposedViewSize(width: cellWidth, height: rowHeight))
            }
            rowY += rowHeight + spacing
        }
    }

    private func columnCount(width: CGFloat) -> Int {
        max(1, min(maxColumns, Int((width + spacing) / (minimumItemWidth + spacing))))
    }
}

struct FlowLayout: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = max(1, proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.reduce(0, +))
        let result = layout(subviews, width: width)
        return CGSize(width: width, height: result.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = layout(subviews, width: max(1, bounds.width))
        for (index, placement) in result.placements.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + placement.origin.x,
                                              y: bounds.minY + placement.origin.y),
                                  anchor: .topLeading,
                                  proposal: ProposedViewSize(width: placement.size.width, height: placement.size.height))
        }
    }

    private func layout(_ subviews: Subviews, width: CGFloat) -> (placements: [FlowPlacement], height: CGFloat) {
        var placements: [FlowPlacement] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let ideal = subview.sizeThatFits(.unspecified)
            let itemWidth = min(width, max(44, ideal.width))
            let size = subview.sizeThatFits(ProposedViewSize(width: itemWidth, height: nil))
            if x > 0 && x + itemWidth > width {
                y += rowHeight + spacing
                x = 0
                rowHeight = 0
            }
            placements.append(FlowPlacement(origin: CGPoint(x: x, y: y), size: CGSize(width: itemWidth, height: size.height)))
            x += itemWidth + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return (placements, placements.isEmpty ? 0 : y + rowHeight)
    }
}

private struct FlowPlacement {
    let origin: CGPoint
    let size: CGSize
}

// A reference is local to the supplied entry, never a message-wide filename lookup.
enum MessageFilePlacement {
    struct Block: Identifiable {
        let id: Int
        let text: String
        let index: Int?
    }

    private final class Cached: NSObject {
        let blocks: [Block]
        init(_ blocks: [Block]) { self.blocks = blocks }
    }
    private final class Cache: @unchecked Sendable {
        let values = NSCache<NSString, Cached>()
    }
    private static let cache = Cache()

    static func unavailableText(_ marker: String) -> String {
        guard let start = marker.firstIndex(of: "["), let end = marker.lastIndex(of: "]"), start < end else { return marker }
        return String(marker[marker.index(after: start)..<end]) + " (attachment not available)"
    }

    static func removingFile(at index: Int, from source: String) -> String {
        blocks(source).map { block in
            guard let position = block.index else { return block.text }
            let destination = "(attachment:\(position))"
            if position == index { return block.text.replacingOccurrences(of: destination, with: "") }
            if position > index {
                return block.text.replacingOccurrences(of: destination, with: "(attachment:\(position - 1))")
            }
            return block.text
        }.joined(separator: "\n")
    }

    static func blocks(_ source: String) -> [Block] {
        if let cached = cache.values.object(forKey: source as NSString) { return cached.blocks }
        let lines = source.components(separatedBy: "\n")
        var result: [Block] = []
        var text: [String] = []
        var start = 0
        var fence: Character?
        var fenceLength = 0
        for (position, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let first = trimmed.first
            let run = trimmed.prefix(while: { $0 == first }).count
            let wasFenced = fence != nil
            if let first, (first == "`" || first == "~"), run >= 3 {
                if fence == nil { fence = first; fenceLength = run }
                else if first == fence, run >= fenceLength { fence = nil }
            }
            let isolated = (position == 0 || lines[position - 1].trimmingCharacters(in: .whitespaces).isEmpty)
                && (position + 1 == lines.count || lines[position + 1].trimmingCharacters(in: .whitespaces).isEmpty)
            // Four-space indentation is a code block. Escaped/embedded references stay text.
            let match = line.wholeMatch(of: /[ ]{0,3}!?\[[^\]\n]*\]\(attachment:([1-9][0-9]*)\)[ \t\r]*/)
            if !wasFenced, fence == nil, isolated, let match, let index = Int(match.1) {
                if !text.isEmpty { result.append(Block(id: start, text: text.joined(separator: "\n"), index: nil)) }
                result.append(Block(id: position, text: line, index: index))
                text = []
                start = position + 1
            } else {
                if text.isEmpty { start = position }
                text.append(line)
            }
        }
        if !text.isEmpty { result.append(Block(id: start, text: text.joined(separator: "\n"), index: nil)) }
        cache.values.setObject(Cached(result), forKey: source as NSString, cost: source.utf8.count)
        return result
    }
}

struct InlineMessageBody: View {
    let text: String
    let files: [ConversationFile]
    let enabled: Bool
    var foregroundColor: Color = .primary
    var loader: SenderPictureLoader? = nil
    var showUnplacedFiles = false
    @State private var blocks: [MessageFilePlacement.Block] = []
    @State private var unplacedFiles: [ConversationFile] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !enabled {
                SystemDetectedMessageBody(text: text, foregroundColor: foregroundColor)
            } else {
                ForEach(blocks) { block in
                    if let index = block.index, index <= files.count {
                        InlineMessageFileCard(file: files[index - 1], loader: loader)
                    } else {
                        SystemDetectedMessageBody(text: block.index == nil ? block.text : MessageFilePlacement.unavailableText(block.text),
                            foregroundColor: foregroundColor)
                    }
                }
                if showUnplacedFiles {
                    ForEach(unplacedFiles) { file in
                        InlineMessageFileCard(file: file, loader: loader)
                    }
                }
            }
        }
        .task(id: text) {
            blocks = MessageFilePlacement.blocks(text)
            let placed = Set(blocks.compactMap(\.index))
            unplacedFiles = files.enumerated().filter { !placed.contains($0.offset + 1) }.map(\.element)
        }
        .task(id: files) {
            let placed = Set(MessageFilePlacement.blocks(text).compactMap(\.index))
            unplacedFiles = files.enumerated().filter { !placed.contains($0.offset + 1) }.map(\.element)
        }
    }
}

struct InlineMessageFileCard: View {
    let file: ConversationFile
    var loader: SenderPictureLoader?
    @State private var image: UIImage?
    @State private var previewURL: URL?
    @State private var openRequest = false
    @State private var error: String?

    private var isImage: Bool {
        if case let .v2Download(_, type) = file.content {
            return type?.hasPrefix("image/") == true && type != "image/svg+xml"
        }
        return ["png", "jpg", "jpeg", "gif", "webp", "heic", "avif"].contains((file.name.rawValue as NSString).pathExtension.lowercased())
    }

    var body: some View {
        Button {
            openRequest = true
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit()
                        .frame(maxHeight: 400)
                        .accessibilityLabel(file.name.rawValue)
                        .accessibilityIdentifier("inline-image-" + file.id.rawValue)
                }
                Label(file.name.rawValue, systemImage: isImage ? "photo" : "doc")
                Text(error ?? (openRequest ? "Opening…" : "Open file"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(.hkField, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("inline-file-" + file.id.rawValue)
        .task(id: file) {
            image = nil
            guard isImage, let loader else { return }
            do {
                let url = try await loader(file)
                let source = file
                let picture = await Task.detached(priority: .utility) {
                    SenderPictureCache.shared.picture(for: source, at: url, maxPixelSize: 1600)
                }.value
                guard !Task.isCancelled else { return }
                image = picture.map { UIImage(cgImage: $0.image) }
            } catch { /* The open card remains available to retry. */ }
        }
        .task(id: openRequest) {
            guard openRequest, let loader else { return }
            do {
                let url = try await loader(file)
                guard !Task.isCancelled else { return }
                previewURL = url
                error = nil
            } catch {
                self.error = "Could not open file. Tap to retry."
            }
            openRequest = false
        }
        .quickLookPreview($previewURL)
    }
}


// Body placements use revision.files; Item.files may also include old form resources.
struct RevisionMessageBody: View {
    let text: String
    let key: RequestKey
    let revision: UInt64
    let store: LivePresentationStore
    var foregroundColor: Color = .primary
    @State private var files: [ConversationFile] = []

    var body: some View {
        InlineMessageBody(text: text, files: files, enabled: store.messageFilesEnabled,
            foregroundColor: foregroundColor,
            loader: { file in try await store.prepareConversationPreview(file, for: key, revision: revision) },
            showUnplacedFiles: true)
        .task(id: RevisionLoad(text: text, key: key, revision: revision, enabled: store.messageFilesEnabled)) {
            files = []
            guard store.messageFilesEnabled else { return }
            let loaded = await store.messageBodyFiles(for: key, revision: revision)
            guard !Task.isCancelled else { return }
            files = loaded
        }
    }

    private struct RevisionLoad: Equatable {
        let text: String
        let key: RequestKey
        let revision: UInt64
        let enabled: Bool
    }
}
