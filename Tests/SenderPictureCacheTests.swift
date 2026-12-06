import AttentionDomain
import Foundation
import UIKit
import XCTest
@testable import Harklight

/// Sender pictures are decoded for the size they are shown at and reused,
/// instead of decoded at full resolution every time a card appears.
@MainActor
final class SenderPictureCacheTests: XCTestCase {
    private func writePicture(width: Int, height: Int) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("sender-picture-\(UUID().uuidString).png")
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        try UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).pngData { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }.write(to: url)
        return url
    }

    private func file(_ name: String = "photo.png", sha: String = UUID().uuidString) -> ConversationFile {
        ConversationFile(id: ExactText(UUID().uuidString), name: ExactText(name), byteCount: 1,
                         sha256: ExactText(sha), content: .inline(Data()))
    }

    func testDecodeSizeFollowsTheShownSizeInSteps() {
        // A 160 point answered-card picture on a 3x screen needs 480 pixels.
        XCTAssertEqual(SenderPictureCache.pixelSize(forPoints: 160, scale: 3), 512)
        XCTAssertEqual(SenderPictureCache.pixelSize(forPoints: 170, scale: 3), 512)
        XCTAssertEqual(SenderPictureCache.pixelSize(forPoints: 171, scale: 3), 768)
        // Never above the size decoded before; nothing for a canvas without a size.
        XCTAssertEqual(SenderPictureCache.pixelSize(forPoints: 2000, scale: 3), 4096)
        XCTAssertEqual(SenderPictureCache.pixelSize(forPoints: 0, scale: 3), 0)
    }

    func testALargerDecodeServesSmallerSizesAndASmallerOneDoesNot() throws {
        let url = try writePicture(width: 3000, height: 4000)
        defer { try? FileManager.default.removeItem(at: url) }
        let photo = file()
        let cache = SenderPictureCache()

        let wide = try XCTUnwrap(cache.picture(for: photo, at: url, maxPixelSize: 1024))
        XCTAssertEqual(max(wide.image.width, wide.image.height), 1024)
        XCTAssertTrue(cache.cached(photo, atLeast: 512)?.image === wide.image,
                      "A narrower canvas reuses the larger decode.")
        XCTAssertNil(cache.cached(photo, atLeast: 2048), "A wider canvas needs a larger decode.")
        try FileManager.default.removeItem(at: url)
        XCTAssertTrue(cache.picture(for: photo, at: url, maxPixelSize: 768)?.image === wide.image,
                      "A covered size is not read or decoded again.")
    }

    func testASmallPictureIsKeptAtItsOwnSizeAndServesAnyCanvas() throws {
        let url = try writePicture(width: 240, height: 160)
        defer { try? FileManager.default.removeItem(at: url) }
        let picture = file("small.png", sha: String(repeating: "a", count: 64))
        let cache = SenderPictureCache()

        let decoded = try XCTUnwrap(cache.picture(for: picture, at: url, maxPixelSize: 512))
        XCTAssertEqual(decoded.image.width, 240)
        XCTAssertEqual(decoded.image.height, 160)
        XCTAssertTrue(cache.cached(picture, atLeast: 2048)?.image === decoded.image)
        // The same content under another file ID is the same picture.
        XCTAssertTrue(cache.cached(file("small.png", sha: String(repeating: "a", count: 64)),
                                   atLeast: 256)?.image === decoded.image)
    }

    func testASizeChangeKeepsTheShownPictureAndAFileChangeDoesNot() throws {
        let url = try writePicture(width: 240, height: 160)
        defer { try? FileManager.default.removeItem(at: url) }
        let picture = try XCTUnwrap(SenderPictureCache.decode(at: url, maxPixelSize: 512))
        let shown: [ExactText: SenderIllustrationCanvas.PictureState] = [
            ExactText("small.png"): .ready(picture), ExactText("other.png"): .loading]

        let resized = SenderIllustrationCanvas.statesForNewLoad(shown, sameFiles: true)
        guard case let .ready(kept)? = resized[ExactText("small.png")] else {
            return XCTFail("A size change keeps the shown picture.")
        }
        XCTAssertTrue(kept.image === picture.image)
        XCTAssertNil(resized[ExactText("other.png")], "A picture still loading starts its load again.")
        XCTAssertTrue(SenderIllustrationCanvas.statesForNewLoad(shown, sameFiles: false).isEmpty)

        guard case .ready = SenderIllustrationCanvas.state(after: .unavailable, replacing: .ready(picture)) else {
            return XCTFail("A failed larger decode keeps the shown picture.")
        }
    }
}
