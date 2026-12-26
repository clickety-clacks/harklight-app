import AttentionDomain
import HarklightNativeRelay
import XCTest
@testable import Harklight

@MainActor
final class FeatureCatalogueTests: XCTestCase {
    private func context() -> ProfileContext {
        ProfileContext(identity: ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
            personID: ExactText("catalogue-person"), deviceID: ExactText("catalogue-device")),
            transportMode: .relay)
    }

    private func snapshot(_ text: String?) throws -> RemoteFeatureFlagSnapshot {
        RemoteFeatureFlagSnapshot(field: try text.map { try JSONValue.parse(Data($0.utf8)) })
    }

    func testResetProfileChangeAndRecreatedStoreDoNotExposePriorAccountSettings() throws {
        let flags = RemoteFeatureFlags(), ctx = context(), id = UUID(), other = context()
        flags.connect(context: ctx, connectionID: id)
        flags.replace(try snapshot(#"{"priority_level_editing":true}"#), connectionID: id)
        XCTAssertEqual(flags.evaluation(for: .priorityLevels, expected: other), .appDefault(for: .priorityLevels))
        flags.connect(context: other, connectionID: UUID())
        XCTAssertFalse(flags.isEnabled(.priorityLevelEditing))
        XCTAssertFalse(flags.evaluation(for: .priorityLevels, expected: other).hasPreviousSnapshot)
        flags.reset()
        XCTAssertEqual(flags.evaluation(for: .priorityLevels, expected: other), .appDefault(for: .priorityLevels))
        XCTAssertEqual(RemoteFeatureFlags().evaluation(for: .priorityLevels, expected: ctx), .appDefault(for: .priorityLevels))
    }
}
