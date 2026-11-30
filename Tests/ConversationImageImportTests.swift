import ImageIO
import UIKit
import UniformTypeIdentifiers
import XCTest
@testable import Harklight

@MainActor
final class ConversationImageImportTests: XCTestCase {
    /// A noisy picture compresses poorly, so a small size cap forces real shrinking.
    private func noisyImage(side: Int) -> UIImage {
        var generator = SystemRandomNumberGenerator()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { context in
            for y in stride(from: 0, to: side, by: 4) {
                for x in stride(from: 0, to: side, by: 4) {
                    UIColor(red: .random(in: 0...1, using: &generator), green: .random(in: 0...1, using: &generator),
                            blue: .random(in: 0...1, using: &generator), alpha: 1).setFill()
                    context.fill(CGRect(x: x, y: y, width: 4, height: 4))
                }
            }
        }
    }

    private func encoded(_ image: UIImage, as type: UTType) throws -> Data {
        let output = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(image.cgImage), nil)
        guard CGImageDestinationFinalize(destination) else { throw ConversationImageError.unreadable }
        return output as Data
    }

    private func type(of data: Data) -> UTType? {
        CGImageSourceCreateWithData(data as CFData, nil)
            .flatMap { CGImageSourceGetType($0) as String? }.flatMap(UTType.init)
    }

    private func maxEdge(of data: Data) -> Int {
        let source = CGImageSourceCreateWithData(data as CFData, nil)!
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as! [CFString: Any]
        return max(properties[kCGImagePropertyPixelWidth] as! Int, properties[kCGImagePropertyPixelHeight] as! Int)
    }

    func testPNGAndJPEGWithinTheCapAreKeptByteForByte() throws {
        let image = noisyImage(side: 64)
        let png = try encoded(image, as: .png)
        let keptPNG = try ConversationImageImport.prepare(png, baseName: "Photo", cap: UInt64(png.count))
        XCTAssertEqual(keptPNG, PreparedConversationImage(data: png, fileName: "Photo.png"))
        let jpeg = try XCTUnwrap(image.jpegData(compressionQuality: 0.8))
        XCTAssertEqual(try ConversationImageImport.prepare(jpeg, baseName: "Photo", cap: nil),
                       PreparedConversationImage(data: jpeg, fileName: "Photo.jpg"))
    }

    func testImageOverTheCapIsDownscaledToFit() throws {
        let png = try encoded(noisyImage(side: 1200), as: .png)
        let cap: UInt64 = 120_000
        XCTAssertGreaterThan(UInt64(png.count), cap)
        let prepared = try ConversationImageImport.prepare(png, baseName: "Photo", cap: cap)
        XCTAssertEqual(prepared.fileName, "Photo.jpg")
        XCTAssertLessThanOrEqual(UInt64(prepared.data.count), cap)
        XCTAssertTrue(type(of: prepared.data)?.conforms(to: .jpeg) == true)
        XCTAssertLessThan(maxEdge(of: prepared.data), 1200, "Fitting a noisy image needs fewer pixels")
        XCTAssertGreaterThanOrEqual(maxEdge(of: prepared.data), ConversationImageImport.minimumPixelEdge)
    }

    func testImageThatCannotFitIsRefusedWithAClearMessage() throws {
        let png = try encoded(noisyImage(side: 600), as: .png)
        XCTAssertThrowsError(try ConversationImageImport.prepare(png, baseName: "Photo", cap: 100)) { error in
            XCTAssertEqual(error as? ConversationImageError, .tooLarge(cap: 100))
            let message = ConversationImageImport.message(for: error, name: "Photo.png")
            XCTAssertTrue(message.contains("too large"), message)
            XCTAssertTrue(message.contains("remain saved"), message)
        }
    }

    func testHEICIsConvertedToJPEG() throws {
        let image = noisyImage(side: 200)
        let heic: Data
        do { heic = try encoded(image, as: .heic) }
        catch { throw XCTSkip("This device cannot encode HEIC, so the HEIC fixture cannot be built.") }
        XCTAssertTrue(type(of: heic)?.conforms(to: .heic) == true)
        let prepared = try ConversationImageImport.prepare(heic, baseName: "Photo", cap: nil)
        XCTAssertEqual(prepared.fileName, "Photo.jpg")
        XCTAssertTrue(type(of: prepared.data)?.conforms(to: .jpeg) == true)
        XCTAssertEqual(maxEdge(of: prepared.data), 200)
    }

    func testOtherFormatsBecomeJPEGEvenWithinTheCap() throws {
        let tiff = try encoded(noisyImage(side: 100), as: .tiff)
        let prepared = try ConversationImageImport.prepare(tiff, baseName: "Photo", cap: nil)
        XCTAssertEqual(prepared.fileName, "Photo.jpg")
        XCTAssertTrue(type(of: prepared.data)?.conforms(to: .jpeg) == true)
    }

    func testTransparentImageIsFlattenedOnWhiteWhenConvertedToJPEG() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let transparent = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 600), format: format).image { _ in }
        let tiff = try encoded(transparent, as: .tiff)
        let prepared = try ConversationImageImport.prepare(tiff, baseName: "Photo", cap: nil)
        XCTAssertEqual(prepared.fileName, "Photo.jpg")
        let pixel = try XCTUnwrap(UIImage(data: prepared.data)?.cgImage?.dataProvider?.data as Data?)
        XCTAssertGreaterThan(pixel.prefix(3).reduce(0) { $0 + Int($1) }, 3 * 240, "Transparent pixels must not turn black")
    }

    func testUnreadableDataIsRefused() {
        XCTAssertThrowsError(try ConversationImageImport.prepare(Data("not an image".utf8), baseName: "Photo", cap: nil)) {
            XCTAssertEqual($0 as? ConversationImageError, .unreadable)
        }
    }

    func testPasteRoutingSendsImagesToAttachmentsAndTextToTheComposer() {
        typealias Route = ConversationPasteRouting.Route
        XCTAssertEqual(ConversationPasteRouting.route(items: [["public.png"]]), Route.images([0]))
        XCTAssertEqual(ConversationPasteRouting.route(items: [["public.heic", "public.jpeg"]]), Route.images([0]))
        XCTAssertEqual(ConversationPasteRouting.route(items: [["public.png"], ["public.utf8-plain-text"], ["public.jpeg"]]),
                       Route.text, "A paste that includes words pastes as text.")
        XCTAssertEqual(ConversationPasteRouting.route(items: [["public.rtf", "public.utf8-plain-text", "public.png"]]), Route.text)
        XCTAssertEqual(ConversationPasteRouting.route(items: [["public.utf8-plain-text"]]), Route.text)
        XCTAssertEqual(ConversationPasteRouting.route(items: [["public.png", "public.html"], ["public.jpeg"]]), Route.images([0, 1]))
        XCTAssertEqual(ConversationPasteRouting.route(items: [["com.adobe.pdf"]]), Route.text)
        XCTAssertEqual(ConversationPasteRouting.route(items: []), Route.text)
    }

    func testPastingAnImageIsHandedToTheAttachmentHandlerAndTextIsNot() throws {
        let board = UIPasteboard.general
        let saved = board.items
        defer { board.items = saved }
        let view = ConversationReturnTextView.PasteAwareTextView()
        view.isEditable = true
        var received: [[NSItemProvider]] = []
        view.onPasteImages = { received.append($0) }

        board.image = noisyImage(side: 32)
        XCTAssertTrue(view.canPerformAction(#selector(UIResponder.paste(_:)), withSender: nil))
        view.paste(nil)
        XCTAssertEqual(received.count, 1)
        XCTAssertEqual(received.first?.count, 1)

        board.string = "just words"
        view.paste(nil)
        XCTAssertEqual(received.count, 1, "Pasted text does not become an attachment.")
    }
}
