import SwiftUI
import XCTest
import UIKit
@testable import Harklight

final class MessageMarkdownTests: XCTestCase {
    func testCommonInlineAndBlockMarkdownBecomesReadableAttributedText() throws {
        let source = """
        A **bold** word and [the guide](https://example.com/guide).

        - first item
        - second item

        > quoted text

        ```swift
        let count = 2
        ```
        """

        let rendered = MessageMarkdown.attributed(source)
        let visible = String(rendered.characters)

        XCTAssertTrue(visible.contains("bold"), visible)
        XCTAssertTrue(visible.contains("the guide"), visible)
        XCTAssertFalse(visible.contains("**"), visible)
        XCTAssertFalse(visible.contains("[the guide]"), visible)
        XCTAssertTrue(visible.contains("• first item"), visible)
        XCTAssertTrue(visible.contains("• second item"), visible)
        XCTAssertTrue(visible.contains("▏ quoted text"), visible)
        XCTAssertTrue(visible.contains("let count = 2"), visible)
        XCTAssertFalse(visible.contains("```"), visible)

        let guide = try XCTUnwrap(rendered.runs.first { $0.link != nil })
        XCTAssertEqual(guide.link, URL(string: "https://example.com/guide"))
        XCTAssertTrue(rendered.runs.contains {
            $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true
        })
        XCTAssertTrue(rendered.runs.contains {
            $0.inlinePresentationIntent?.contains(.code) == true
        })
    }

    func testPlainTextRemainsReadable() {
        let source = "A plain message with no Markdown formatting."

        XCTAssertEqual(String(MessageMarkdown.attributed(source).characters), source)
    }

    @MainActor
    func testUIKitMessageBodyAppliesThemeColorToPlainAndMarkdownRuns() throws {
        let color = UIColor.white
        let rendered = SystemDetectedMessageBody.attributedMessage(
            "A plain **bold** [link](https://example.com)",
            foregroundColor: color,
            bodyFont: UIFont.preferredFont(forTextStyle: .body))
        let linkIndex = (rendered.string as NSString).range(of: "link").location

        XCTAssertGreaterThan(linkIndex, 0)
        XCTAssertEqual(rendered.attribute(.link, at: linkIndex, effectiveRange: nil) as? URL,
                       URL(string: "https://example.com"))
        for index in 0..<rendered.length {
            let runColor = try XCTUnwrap(
                rendered.attribute(.foregroundColor, at: index, effectiveRange: nil) as? UIColor)
            XCTAssertTrue(runColor.isEqual(color), "Unexpected message body color at UTF-16 index \(index)")
        }
    }

    @MainActor
    func testUIKitMessageBodyScalesExistingDesignSizeAndPreservesMarkdownFontTraits() throws {
        let source = "Plain **bold**, *italic*, `code`, [link](https://example.com)"
        let categories: [(DynamicTypeSize, UIContentSizeCategory)] = [
            (.large, .large),
            (.accessibility5, .accessibilityExtraExtraExtraLarge)
        ]
        let sizes: [(MessageTextSize, CGFloat)] = [(.standard, 1), (.large, 1.2), (.larger, 1.4)]

        func font(for substring: String, in text: NSAttributedString,
                  file: StaticString = #filePath, line: UInt = #line) throws -> UIFont {
            let index = (text.string as NSString).range(of: substring).location
            XCTAssertNotEqual(index, NSNotFound, file: file, line: line)
            return try XCTUnwrap(text.attribute(.font, at: index, effectiveRange: nil) as? UIFont,
                                 file: file, line: line)
        }

        for (dynamicTypeSize, category) in categories {
            let traits = UITraitCollection(preferredContentSizeCategory: category)
            let baseline = UIFontMetrics(forTextStyle: .body).scaledValue(for: 16, compatibleWith: traits)
            XCTAssertEqual(HarklightTypography.resolve(.messageBody, dynamicTypeSize: dynamicTypeSize).font.pointSize,
                           baseline, accuracy: 0.1)
            for (size, multiplier) in sizes {
                let bodyFont = HarklightTypography.resolve(.messageBody,
                    dynamicTypeSize: dynamicTypeSize, messageTextSize: size).font
                let text = SystemDetectedMessageBody.attributedMessage(
                    source, foregroundColor: .label, bodyFont: bodyFont)
                for word in ["Plain", "bold", "italic", "code"] {
                    XCTAssertEqual(try font(for: word, in: text).pointSize,
                                   baseline * multiplier, accuracy: 0.1)
                }
                XCTAssertTrue(try font(for: "bold", in: text).fontDescriptor.symbolicTraits
                    .contains(.traitBold))
                XCTAssertTrue(try font(for: "italic", in: text).fontDescriptor.symbolicTraits
                    .contains(.traitItalic))
                XCTAssertTrue(try font(for: "code", in: text).fontDescriptor.symbolicTraits
                    .contains(.traitMonoSpace))
                let linkIndex = (text.string as NSString).range(of: "link").location
                XCTAssertEqual(text.attribute(.link, at: linkIndex, effectiveRange: nil) as? URL,
                               URL(string: "https://example.com"))
            }
        }
    }

    func testVisibleTextForAccessibilityOmitsMarkdownSyntax() {
        XCTAssertEqual(MessageMarkdown.visibleText("A **Markdown** note"), "A Markdown note")
    }

    func testEveryParagraphInMultiParagraphQuotesKeepsItsQuoteMarker() {
        let source = "> First quoted paragraph\n>\n> Second quoted paragraph"
        let visible = String(MessageMarkdown.attributed(source).characters)

        XCTAssertTrue(visible.contains("▏ First quoted paragraph"), visible)
        XCTAssertTrue(visible.contains("▏ Second quoted paragraph"), visible)
    }

    func testOrderedListsKeepTheirOrdinalMarkers() {
        let source = "1. First step\n2. Second step"
        let visible = String(MessageMarkdown.attributed(source).characters)

        XCTAssertTrue(visible.contains("1. First step"), visible)
        XCTAssertTrue(visible.contains("2. Second step"), visible)
    }

    func testHeaderFormattingKeepsInlineEmphasisAndReplyPrefixStaysPlain() {
        let heading = MessageMarkdown.attributed("# A *lean* heading")
        let headingText = String(heading.characters)
        XCTAssertTrue(headingText.contains("A lean heading"), headingText)
        XCTAssertFalse(headingText.contains("#"), headingText)
        XCTAssertTrue(heading.runs.contains {
            $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true
        })
        XCTAssertTrue(heading.runs.contains {
            $0.inlinePresentationIntent?.contains(.emphasized) == true
        })

        let reply = MessageMarkdown.attributed("> The *earlier* point", prefixedBy: "Replying to: ")
        let replyText = String(reply.characters)
        XCTAssertTrue(replyText.contains("Replying to: ▏ The earlier point"), replyText)
    }

    func testStandaloneBareWebURLTargetsExactAuthoredURL() throws {
        try assertBareWebURL("https://example.com/guide/",
                             in: """
                             Follow the reference:

                             https://example.com/guide/

                             Then continue.
                             """,
                             visibleText: """
                             Follow the reference:
                             https://example.com/guide/
                             Then continue.
                             """)
    }

    func testInlineBareWebURLTargetsExactAuthoredURL() throws {
        try assertBareWebURL("https://example.com/guide/",
                             in: "Open https://example.com/guide/ before continuing.",
                             visibleText: "Open https://example.com/guide/ before continuing.")
    }

    func testBareWebURLBeforePunctuationTargetsExactAuthoredURL() throws {
        try assertBareWebURL("https://example.com/guide/",
                             in: "Open https://example.com/guide/, then continue.",
                             visibleText: "Open https://example.com/guide/, then continue.")
    }

    func testSchemeLessBareWebURLRemainsLinked() throws {
        try assertBareWebURL("www.example.com",
                             targetURL: "http://www.example.com",
                             in: "Read www.example.com for details.",
                             visibleText: "Read www.example.com for details.")
    }

    private func assertBareWebURL(_ authoredURL: String,
                                  targetURL: String? = nil,
                                  in source: String,
                                  visibleText expectedVisibleText: String,
                                  file: StaticString = #filePath,
                                  line: UInt = #line) throws {
        let rendered = MessageMarkdown.attributed(source)
        XCTAssertEqual(String(rendered.characters), expectedVisibleText, file: file, line: line)

        let linkRuns = rendered.runs.filter { $0.link != nil }
        XCTAssertEqual(linkRuns.count, 1, file: file, line: line)
        let linkRun = try XCTUnwrap(linkRuns.first,
                                    "The written URL should remain tappable.",
                                    file: file,
                                    line: line)
        XCTAssertEqual(String(rendered[linkRun.range].characters), authoredURL,
                       file: file,
                       line: line)
        XCTAssertEqual(linkRun.link?.absoluteString, targetURL ?? authoredURL, file: file, line: line)
    }

    func testPreviewTruncatesParsedTextAndRetainsLinkAndEmphasis() throws {
        let rendered = MessageMarkdown.preview(
            "A **bold** [link](https://example.com) followed by more authored words.",
            characterLimit: 11)
        let visible = String(rendered.characters)

        XCTAssertEqual(visible, "A bold link…")
        XCTAssertTrue(rendered.runs.contains {
            $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true
        })
        XCTAssertEqual(try XCTUnwrap(rendered.runs.first { $0.link != nil }).link,
                       URL(string: "https://example.com"))
    }

}
