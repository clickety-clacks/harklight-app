import AttentionDomain
import Foundation
import XCTest
@testable import Harklight

/// History is shown a page at a time; everything else always shows whole.
@MainActor
final class InboxHistoryPagingTests: XCTestCase {
    private func key(_ id: String) -> RequestKey {
        RequestKey(accountScope: ExactText("account"), senderID: ExactText("sender"), messageID: ExactText(id))
    }

    private func entry(_ id: String) -> InboxNormalListDisplayEntry {
        .reply(InboxViewListItem(kind: .reply, key: key(id)))
    }

    private let heading = InboxNormalListDisplayEntry.heading(InboxFreeHeading(state: .history, kind: .history))

    /// Open messages, then History, then an open message the server ranked
    /// among History.
    private var inbox: [InboxNormalListDisplayEntry] {
        [entry("open-1"), entry("open-2"), heading]
            + (1...5).map { entry("done-\($0)") }
            + [entry("open-3")]
    }

    private func names(_ entries: [InboxNormalListDisplayEntry]) -> [String] {
        entries.map { entry in
            switch entry {
            case let .reply(item): item.key.messageID.rawValue
            case .heading: "History"
            case .message: "message"
            }
        }
    }

    private func page(_ shown: Int, keeping: [InboxSelection] = [])
        -> (entries: [InboxNormalListDisplayEntry], loadsMoreAfter: InboxNormalListDisplayEntry.ID?, shown: Int) {
        InboxNormalListProjection.pagedHistory(inbox, shownHistory: shown, keeping: keeping) { entry in
            if case .heading = entry { return true }
            if case let .reply(item) = entry { return item.key.messageID.rawValue.hasPrefix("done") }
            return false
        }
    }

    func testAPageOfHistoryShowsAndEveryOpenMessageStays() {
        let first = page(2)
        XCTAssertEqual(names(first.entries), ["open-1", "open-2", "History", "done-1", "done-2", "open-3"])
        XCTAssertEqual(first.loadsMoreAfter, .reply(key("done-2")), "The last History row shown asks for more.")

        let next = page(4)
        XCTAssertEqual(names(next.entries), ["open-1", "open-2", "History", "done-1", "done-2", "done-3", "done-4",
                                             "open-3"])
        XCTAssertEqual(next.loadsMoreAfter, .reply(key("done-4")))
    }

    func testAllOfHistoryShownAsksForNoMore() {
        let all = page(5)
        XCTAssertEqual(names(all.entries), names(inbox))
        XCTAssertNil(all.loadsMoreAfter)
    }

    func testThePageReachesTheSelectedMessage() {
        let kept = page(2, keeping: [.request(key("done-4"))])
        XCTAssertEqual(names(kept.entries).filter { $0.hasPrefix("done") }, ["done-1", "done-2", "done-3", "done-4"])
        XCTAssertEqual(kept.loadsMoreAfter, .reply(key("done-4")))
    }

    /// A notification or deep link opens an old message by selecting it, and
    /// launch restores the last viewed one: both are reached however far back.
    func testThePageReachesBothTheOpenedAndTheLastViewedMessage() {
        let kept = page(1, keeping: [.request(key("done-3")), .request(key("done-5"))])
        XCTAssertEqual(names(kept.entries).filter { $0.hasPrefix("done") },
                       ["done-1", "done-2", "done-3", "done-4", "done-5"])
        XCTAssertNil(kept.loadsMoreAfter)
    }

    /// Load more starts after a kept message deep in History: each time the
    /// last row shown appears, the next page adds rows and moves the trigger,
    /// even when the page had already been raised to reach the kept message.
    func testLoadMoreAdvancesPastAKeptMessageDeepInHistory() {
        let keeping: [InboxSelection] = [.request(key("done-3"))]
        var shownHistory = 1
        var shownRows: [[String]] = []
        var triggers: [InboxNormalListDisplayEntry.ID?] = []
        for _ in 1...3 {
            let current = page(shownHistory, keeping: keeping)
            shownRows.append(names(current.entries).filter { $0.hasPrefix("done") })
            triggers.append(current.loadsMoreAfter)
            guard current.loadsMoreAfter != nil else { break }
            // As the list does when the trigger row appears, with a page of one.
            shownHistory = current.shown + 1
        }
        XCTAssertEqual(shownRows, [["done-1", "done-2", "done-3"],
                                   ["done-1", "done-2", "done-3", "done-4"],
                                   ["done-1", "done-2", "done-3", "done-4", "done-5"]])
        XCTAssertEqual(triggers, [.reply(key("done-3")), .reply(key("done-4")), nil])
    }

    func testAHistoryHeadingShowsOnlyAboveAShownHistoryRow() {
        let none = page(0)
        XCTAssertEqual(names(none.entries), ["open-1", "open-2", "open-3"])
    }
}
