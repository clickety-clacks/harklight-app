import SwiftUI
import XCTest
@testable import Harklight

final class WorkspaceLayoutTests: XCTestCase {
    private let phone = WorkspaceLayoutCompatibility(supportsInlineChat: false, usesPortraitOverlayChrome: true)
    private let tablet = WorkspaceLayoutCompatibility(supportsInlineChat: true, usesPortraitOverlayChrome: false)

    func testPhaseOnePreservesExistingDeviceLayouts() {
        let cases: [(String, CGSize, UserInterfaceSizeClass, Bool, Bool, Bool, WorkspaceLayout.ChatPresentation)] = [
            ("small phone portrait", CGSize(width: 375, height: 667), .compact, false, false, false, .fullScreen),
            ("small phone landscape", CGSize(width: 667, height: 375), .compact, false, false, false, .fullScreen),
            ("large phone portrait", CGSize(width: 440, height: 956), .compact, false, false, false, .popover),
            ("large phone landscape", CGSize(width: 956, height: 440), .regular, false, false, false, .popover),
            ("folded Duo portrait", CGSize(width: 466, height: 678), .compact, false, false, false, .fullScreen),
            ("folded Duo landscape", CGSize(width: 678, height: 466), .compact, false, false, false, .fullScreen),
            ("unfolded Duo portrait", CGSize(width: 669, height: 951), .regular, false, false, true, .popover),
            ("unfolded Duo landscape", CGSize(width: 951, height: 669), .regular, false, false, false, .popover),
            ("regular phone portrait", CGSize(width: 720, height: 960), .regular, false, false, true, .popover),
            ("regular phone landscape", CGSize(width: 960, height: 720), .regular, false, false, false, .popover),
            ("tablet portrait", CGSize(width: 834, height: 1210), .regular, true, false, false, .popover),
            ("tablet landscape", CGSize(width: 1210, height: 834), .regular, true, true, false, .popover),
            ("tablet narrow split", CGSize(width: 507, height: 834), .compact, true, false, false, .popover),
            ("tablet wide split", CGSize(width: 839, height: 834), .regular, true, true, false, .popover)
        ]
        for (name, size, sizeClass, isTablet, inline, overlay, chat) in cases {
            let layout = WorkspaceLayout(windowSize: size, horizontalSizeClass: sizeClass,
                                         compatibility: isTablet ? tablet : phone)
            XCTAssertEqual(layout.inlineChat, inline, name)
            XCTAssertEqual(layout.usesPortraitOverlayChrome, overlay, name)
            XCTAssertEqual(layout.chatPresentation(), chat, name)
        }
    }

    func testCompatibilityKeepsResizedTabletDistinctUntilPhaseTwoApproval() {
        let size = CGSize(width: 932, height: 430)
        let phoneLayout = WorkspaceLayout(windowSize: size, horizontalSizeClass: .regular, compatibility: phone)
        let tabletLayout = WorkspaceLayout(windowSize: size, horizontalSizeClass: .regular, compatibility: tablet)
        XCTAssertFalse(phoneLayout.inlineChat)
        XCTAssertTrue(tabletLayout.inlineChat)
        XCTAssertEqual(phoneLayout.chatPresentation(), .popover)
        XCTAssertEqual(tabletLayout.chatPresentation(inlineChatEnabled: true), .inline)
        XCTAssertEqual(tabletLayout.chatPresentation(), .popover, "A message without inline Chat keeps the popover.")
    }

    func testInlineChatKeepsExistingWidthThresholdAndCap() {
        let narrow = WorkspaceLayout(windowSize: CGSize(width: 819, height: 600), horizontalSizeClass: .regular, compatibility: tablet)
        let wide = WorkspaceLayout(windowSize: CGSize(width: 820, height: 600), horizontalSizeClass: .regular, compatibility: tablet)
        let full = WorkspaceLayout(windowSize: CGSize(width: 1376, height: 1032), horizontalSizeClass: .regular, compatibility: tablet)
        XCTAssertFalse(narrow.inlineChat)
        XCTAssertTrue(wide.inlineChat)
        XCTAssertEqual(wide.inlineChatWidth, 820 * 0.34, accuracy: 0.001)
        XCTAssertEqual(full.inlineChatWidth, 360)
    }

    func testShortChatThresholdRemainsCompactOnlyInPhaseOne() {
        for height in [CGFloat(739), 740] {
            let compact = WorkspaceLayout(windowSize: CGSize(width: 375, height: height), horizontalSizeClass: .compact, compatibility: phone)
            let regular = WorkspaceLayout(windowSize: CGSize(width: 956, height: height), horizontalSizeClass: .regular, compatibility: phone)
            XCTAssertEqual(compact.chatPresentation(), height < 740 ? .fullScreen : .popover)
            XCTAssertEqual(regular.chatPresentation(), .popover)
        }
    }

    func testUnmeasuredWindowDoesNotSelectFullScreenOrInlineChat() {
        let layout = WorkspaceLayout(windowSize: .zero, horizontalSizeClass: .compact, compatibility: tablet)
        XCTAssertFalse(layout.inlineChat)
        XCTAssertFalse(layout.usesPortraitOverlayChrome)
        XCTAssertEqual(layout.chatPresentation(), .popover)
    }
}
