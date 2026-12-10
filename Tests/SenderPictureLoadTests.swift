import AttentionDomain
import CryptoKit
import Foundation
import UIKit
import XCTest
@testable import Harklight

/// A sender's picture is drawn once its file loads, every time it is shown.
@MainActor
final class SenderPictureLoadTests: XCTestCase {
    private func picture() throws -> (ConversationFile, URL) {
        let bytes = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).pngData { context in
            UIColor(red: 0, green: 0.5, blue: 0.5, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension("png")
        try bytes.write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let file = ConversationFile(id: ExactText("teal"), name: ExactText("teal.png"), byteCount: UInt64(bytes.count),
            sha256: ExactText(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()),
            content: .inline(bytes))
        return (file, url)
    }

    /// SwiftUI can cancel a picture's task while the picture stays on screen.
    /// The load still finishes with the picture, so it doesn't stay gray.
    func testPictureLoadsWhenItsTaskIsCancelled() async throws {
        let (file, url) = try picture()
        let task = Task { @MainActor in
            await SenderIllustrationCanvas.loadPicture(file) { _ in
                // A loader that honours cancellation, as the file download does.
                try await Task.sleep(for: .milliseconds(50))
                return url
            }
        }
        task.cancel()
        guard case .ready = await task.value else {
            return XCTFail("A cancelled task left the picture without its image.")
        }
    }

    /// A load that fails shows the picture's error state, not a loading one.
    func testFailedLoadIsUnavailable() async throws {
        let (file, _) = try picture()
        let state = await SenderIllustrationCanvas.loadPicture(file) { _ in throw URLError(.timedOut) }
        guard case .unavailable = state else {
            return XCTFail("A failed load should show that the picture could not be shown.")
        }
    }
}
