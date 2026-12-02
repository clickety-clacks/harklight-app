// Throwaway measurement (not for merge).
import AttentionDomain
import Foundation
import XCTest
@testable import Harklight

@MainActor
final class InboxUpdateCostProbeTests: XCTestCase {
    func testProbeRowRebuildAfterOneMessageArrives() throws {
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
            personID: ExactText("probe"), deviceID: ExactText("device"))
        let context = ProfileContext(identity: identity, transportMode: .relay)
        let domain = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        var sequence: UInt64 = 0
        func deliver() throws {
            sequence += 1
            let key = RequestKey(accountScope: identity.personID, senderID: ExactText("sender"),
                                 messageID: ExactText("m-\(sequence)"))
            try domain.apply(RelayEvent(sequence: sequence, body: .delivery(StoredRequest(key: key,
                originalPayload: try JSONValue.parse(Data(#"{"title":"Message \#(sequence)","body":"Body text for message \#(sequence)."}"#.utf8))), .message)),
                context: context)
        }
        for _ in 0..<1_000 { try deliver() }
        let store = try LivePresentationStore(store: domain, context: context)
        var start = DispatchTime.now().uptimeNanoseconds
        _ = store.inboxRows
        let fullBuild = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        var oneChange: [Double] = []
        for _ in 0..<7 {
            try deliver()
            try store.refreshFromDurableStore()
            start = DispatchTime.now().uptimeNanoseconds
            _ = store.inboxRows
            oneChange.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
        }
        // Cost of comparing every presented request after a refresh that
        // changed one message (the reuse check's main work).
        let before = store.presentation.requests
        try deliver()
        try store.refreshFromDurableStore()
        let after = store.presentation.requests
        let byKey = Dictionary(uniqueKeysWithValues: before.map { ($0.key, $0) })
        start = DispatchTime.now().uptimeNanoseconds
        var equal = 0
        for request in after where byKey[request.key] == request { equal += 1 }
        let compare = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        start = DispatchTime.now().uptimeNanoseconds
        _ = store.presentation.requests.filter { _ in true }
        let iterate = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        print(String(format: "ROW_REUSE_PROBE rows=%d fullBuild=%.2fms oneNewMessageRebuild=%.2fms requestCompare=%.2fms (equal %d) iterate=%.2fms",
                     store.inboxRows.count, fullBuild, oneChange.sorted()[3], compare, equal, iterate))
    }
}
