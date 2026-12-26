import Foundation
import XCTest
@testable import HarklightNativeRelay

final class ErrorLogTests: XCTestCase {
    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Date
        init(_ start: Date) { value = start }
        var now: Date { lock.lock(); defer { lock.unlock() }; return value }
        func advance(_ seconds: TimeInterval) { lock.lock(); value = value.addingTimeInterval(seconds); lock.unlock() }
    }

    private let build = ErrorLogBuild(version: "1.4", build: "293", commit: "eba4697abcdef")
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("error-log-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private var fileURL: URL { directory.appendingPathComponent("error-log.json") }

    /// A long write delay keeps writes out of the test until `flush()`.
    private func makeStore(file: URL? = nil, clock: Clock) -> ErrorLogStore {
        let store = ErrorLogStore(fileURL: file ?? fileURL, build: build, writeDelay: 3600, now: { clock.now })
        addTeardownBlock { store.flush() }
        return store
    }

    private func report(_ concern: ErrorLogConcern = .snapshot, operation: String = "read_inbox",
                        phase: String = "fetch", reason: ErrorLogReason = .urlError(-1001),
                        initiator: ErrorLogInitiator = .timeout,
                        correlation: ErrorLogCorrelation = .none) -> ErrorLogReport {
        ErrorLogReport(concern: concern, connectionRole: concern == .sync ? .stream : .request,
                       operation: operation, phase: phase, reason: reason, initiator: initiator,
                       retryable: true, correlation: correlation)
    }

    // MARK: Resolve without erasure

    func testResolveCanBeAttributedToASafeIdentifier() {
        let clock = Clock(Date(timeIntervalSince1970: 1_000_000))
        let store = makeStore(clock: clock)
        store.report(report())
        let attempt = UUID().uuidString.lowercased()
        store.resolve(concern: .snapshot, operation: "read_inbox", resolvedBy: attempt)
        XCTAssertEqual(store.records[0].resolvedBy, attempt)
        store.report(report())
        store.resolve(concern: .snapshot, operation: "read_inbox", resolvedBy: "Bearer abc def")
        XCTAssertEqual(store.records.first { $0.resolvedBy != attempt }?.resolvedBy, "success")
    }

    // MARK: Redaction

    func testLeakFixtureNeverReachesAnyRecordFileOrCopiedText() throws {
        let clock = Clock(Date(timeIntervalSince1970: 1_000_000))
        let store = makeStore(clock: clock)
        let secretToken = "eyJhbGciOiJIUzI1NiJ9.sk_live_9f8e7d6c5b4a"
        let messageText = "Hi Dana, the launch password is hunter2, call me"
        let url = "https://example.invalid/inbox?access_token=\(secretToken)"
        let file = "Quarterly salary review.pdf"
        let display = "Dana Whitfield"

        let leak = ErrorLogReport(
            concern: .actions, connectionRole: .request,
            operation: "reply \(messageText)", phase: "Bearer \(secretToken)",
            reason: .serverReason("storage failed for \(file) sent by \(display): \(messageText)"),
            initiator: .unknown, retryable: false,
            correlation: ErrorLogCorrelation(serverConnectionID: url))
        store.report(leak)
        store.report(ErrorLogReport(concern: .actions, connectionRole: .request, operation: url,
                                    phase: file, reason: .app(display), retryable: false,
                                    correlation: ErrorLogCorrelation(serverConnectionID: secretToken + "?x=1")))
        store.report(ErrorLogReport(concern: .snapshot, connectionRole: .request, operation: "read_inbox",
                                    phase: "fetch", reason: .app(messageText), retryable: true))
        store.resolve(concern: .actions, operation: "read_inbox", resolvedBy: "token=\(secretToken)")

        store.flush()
        let file_bytes = try String(contentsOf: fileURL, encoding: .utf8)
        let everything = file_bytes + ErrorLogDetails.text(for: store.records) +
            String(describing: store.records)
        for forbidden in ["eyJ", "sk_live", "Bearer", "access_token", "hunter2", "password", "Dana",
                          "Whitfield", "launch", "https", "example.invalid", "Quarterly", "salary",
                          ".pdf", "?", "token=", "Hi "] {
            XCTAssertFalse(everything.contains(forbidden), "leaked \(forbidden)")
        }
        let leaked = store.records.filter { $0.concern == .actions }
        XCTAssertFalse(leaked.isEmpty)
        for record in leaked {
            XCTAssertEqual(record.operation, "other")
            XCTAssertEqual(record.code, "other")
            XCTAssertNil(record.correlation.serverConnectionID)
        }
        XCTAssertEqual(store.records.first { $0.concern == .snapshot }?.code, "other")
    }

    // MARK: Persistence and fallback

    func testTemporarilyUnreadableFileIsNeverOverwrittenAndIsMergedWhenReadable() throws {
        let clock = Clock(Date(timeIntervalSince1970: 1_000_000))
        let first = makeStore(clock: clock)
        first.report(report(operation: "old_failure"))
        first.flush()
        let original = try Data(contentsOf: fileURL)

        // Unreadable for now, like a launch before first unlock.
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: fileURL.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fileURL.path) }
        let second = makeStore(clock: clock)
        XCTAssertEqual(second.records, [])
        XCTAssertEqual(second.persistenceStatus, .memoryFallback(cause: "read_failed"))
        second.report(report(operation: "new_failure"))
        second.flush()
        XCTAssertEqual(second.records.count, 1, "new failures are kept in memory")
        XCTAssertEqual(second.persistenceStatus, .memoryFallback(cause: "read_failed"))

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fileURL.path)
        XCTAssertEqual(try Data(contentsOf: fileURL), original, "the unreadable file was not overwritten")

        second.report(report(operation: "later_failure"))
        second.flush()
        XCTAssertEqual(second.persistenceStatus, .saved)
        let operations = Set(makeStore(clock: clock).records.map(\.operation))
        XCTAssertEqual(operations, ["old_failure", "new_failure", "later_failure"])
    }

    func testFlappingFailureIsBoundedAndKeepsUnresolvedRecords() {
        let clock = Clock(Date(timeIntervalSince1970: 1_000_000))
        let store = makeStore(clock: clock)
        store.report(report(.sync, operation: "keep_failing"))
        for _ in 0..<(ErrorLogStore.maximumRetainedCount + 100) {
            store.report(report())
            clock.advance(1)
            store.resolve(concern: .snapshot, operation: "read_inbox")
            clock.advance(1)
        }
        XCTAssertLessThanOrEqual(store.records.count, ErrorLogStore.maximumRetainedCount)
        XCTAssertTrue(store.records.contains { $0.operation == "keep_failing" && !$0.isResolved })
    }

    func testBuildFieldsAreRedactedWhenDecoded() throws {
        let json = #"{"version":"Bearer abc def","build":"293","commit":"https://x.invalid/?t=1"}"#
        let decoded = try JSONDecoder().decode(ErrorLogBuild.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.version, "unavailable")
        XCTAssertEqual(decoded.build, "293")
        XCTAssertEqual(decoded.commit, "unavailable")
    }

    // MARK: Client API response fields

    func testIdsSetAfterInitAreStillCheckedWhenReported() throws {
        let store = makeStore(clock: Clock(Date(timeIntervalSince1970: 1_000_000)))
        var correlation = ErrorLogCorrelation()
        correlation.serverConnectionID = "connection id with spaces"
        correlation.requestID = "a@b.invalid"
        correlation.resourceID = "has space"
        store.report(ErrorLogReport(concern: .sync, connectionRole: .stream, operation: "apply_change",
                                    phase: "item", reason: .app("decode_failed"), retryable: false,
                                    correlation: correlation))
        let record = try XCTUnwrap(store.records.first)
        XCTAssertNil(record.correlation.serverConnectionID)
        XCTAssertNil(record.correlation.requestID)
        XCTAssertNil(record.correlation.resourceID)
    }

    func testUnsafeRequestIDAndImpossibleStatusAreDropped() {
        XCTAssertNil(ErrorLogCorrelation(requestID: "a@b.invalid").requestID)
        XCTAssertNil(ErrorLogCorrelation(requestID: "id#frag").requestID)
        XCTAssertNil(ErrorLogCorrelation(requestID: "https://x.invalid/?t=1").requestID)
        XCTAssertNil(ErrorLogCorrelation(requestID: "Bearer abc").requestID)
        let report = ErrorLogReport(concern: .snapshot, connectionRole: .request, operation: "read_inbox",
                                    phase: "response", reason: .urlError(-1), retryable: true, httpStatus: 99_999)
        XCTAssertNil(report.httpStatus)
    }
}
