import AttentionDomain
import Foundation
import UIKit
import XCTest
@testable import Harklight

/// Sender pictures are decoded for the size they are shown at, once per file
/// content and size, instead of at full resolution every time a card appears.
final class SenderPictureCacheTests: XCTestCase {
    func testDecodeSizeFollowsTheShownSizeInSteps() {
        // A 160 point answered-card picture on a 3x screen needs 480 pixels.
        XCTAssertEqual(SenderPictureCache.pixelSize(forPoints: 160, scale: 3), 512)
        XCTAssertEqual(SenderPictureCache.pixelSize(forPoints: 170, scale: 3), 512)
        XCTAssertEqual(SenderPictureCache.pixelSize(forPoints: 171, scale: 3), 768)
        // Never above the size decoded before; nothing for a canvas without a size.
        XCTAssertEqual(SenderPictureCache.pixelSize(forPoints: 2000, scale: 3), 4096)
        XCTAssertEqual(SenderPictureCache.pixelSize(forPoints: 0, scale: 3), 0)
    }

    func testPictureIsDecodedAtTheShownSizeAndReused() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("sender-picture-\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 3000, height: 4000), format: format).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 3000, height: 4000))
        }
        try XCTUnwrap(photo.jpegData(compressionQuality: 0.8)).write(to: url)
        let file = ConversationFile(id: ExactText(UUID().uuidString), name: ExactText("photo.jpg"), byteCount: 1,
                                    sha256: ExactText(UUID().uuidString), content: .inline(Data()))
        let cache = SenderPictureCache()

        XCTAssertNil(cache.cached(file, maxPixelSize: 512))
        let decoded = try XCTUnwrap(cache.picture(for: file, at: url, maxPixelSize: 512))
        XCTAssertEqual(max(decoded.image.width, decoded.image.height), 512)
        XCTAssertTrue(cache.cached(file, maxPixelSize: 512)?.image === decoded.image)
        try FileManager.default.removeItem(at: url)
        XCTAssertTrue(cache.picture(for: file, at: url, maxPixelSize: 512)?.image === decoded.image,
                      "A picture already decoded at this size is not read or decoded again.")
        XCTAssertNil(cache.cached(file, maxPixelSize: 1024), "Another size is a separate decode.")
    }
}
