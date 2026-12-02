// Throwaway measurement for the Inbox/Replied componentization question.
// Not for merge: it measures, it does not test product behaviour.
import AttentionDomain
import Foundation
import XCTest
@testable import Harklight

@MainActor
final class InboxUpdateCostProbeTests: XCTestCase {
    func testProbeRowDerivationCostPerUpdate() throws {
        let store = try NativeAppLaunch.makeFYITestStore(includeBulkReplied: true)
        func ms(_ body: () -> Void) -> Double {
            var samples: [Double] = []
            for _ in 0..<7 {
                let start = DispatchTime.now().uptimeNanoseconds
                body()
                samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
            }
            return samples.sorted()[3]
        }
        var rows: [InboxRequestRow] = []
        let inboxRows = ms { rows = store.inboxRows }
        let items = rows.map(InboxItem.request)
        let presented = store.presentation.requests.count
        let replied = items.filter { $0.belongsToReplied }.count
        let badge = ms { _ = InboxBadge.count(requests: rows, samples: SampleLibrary(), showsLocalExamples: false) }
        let inboxEntries = ms { _ = InboxNormalListProjection.entries(rows: items, serverItems: nil, in: .inbox, search: "") }
        let repliedEntries = ms { _ = InboxNormalListProjection.entries(rows: items, serverItems: nil, in: .replied, search: "") }
        let progress = ms { _ = ProgressInboxProjection.rows(items, search: "", in: .inbox) }
        let filtered = ms { _ = InboxListProjection.filteredRows(items, in: .inbox, search: "") }
        let fyiInbox = ms { _ = items.compactMap { if case let .request(r) = $0, r.isDigestFYI { return r }; return nil }
            .filter(\.isActiveFYI) }
        let digest = ms { _ = FYIDigest.highlights(rows) }
        print(String(format: """
            INBOX_UPDATE_PROBE presented=%d rows=%d replied=%d \
            inboxRows=%.2fms badge=%.2fms inboxEntries=%.2fms repliedEntries=%.2fms \
            progress=%.2fms filteredRows=%.2fms fyiFilter=%.2fms digestHighlights=%.2fms
            """, presented, rows.count, replied, inboxRows, badge, inboxEntries, repliedEntries,
            progress, filtered, fyiInbox, digest))
    }
}
