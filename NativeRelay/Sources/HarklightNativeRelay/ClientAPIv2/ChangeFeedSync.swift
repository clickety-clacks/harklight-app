import AttentionDomain
import Foundation
import os

/// The local model as Sync writes it. The model holds Sync's one cursor (the
/// last applied `rev`) with its data, so the two are saved together and a
/// model that is discarded takes its cursor with it.
///
/// Feed and batch writes carry the generation they started in. Installing
/// a snapshot advances that generation even when the revision is unchanged.
public protocol SyncModelWriting: Sendable {
    /// The cursor saved with the model; nil before the first snapshot or
    /// after the model was discarded, which makes Sync take a snapshot.
    func syncPosition() throws -> (revision: Rev?, generation: UInt64)
    /// Applies `changes` (in `rev` order) and records `cursor`, in one
    /// durable write. A change the writer cannot read is reported and skipped
    /// by the writer, never retried; a failed save throws and applies nothing.
    func apply(_ changes: [FeedChange], cursor: Rev, generation: UInt64) async throws
    /// Takes one inbox snapshot and records its position as the cursor.
    func rebaseline() async throws -> Rev
}

/// Thrown by a model writer that met a change it cannot read but should not
/// skip: Sync rebaselines from a full snapshot and continues.
public struct SyncNeedsRebaseline: Error, Equatable {
    public init() {}
}

/// The inbox read lost to newer local Sync progress and was never installed.
struct SyncSnapshotSuperseded: Error {
    let position: Rev
}

/// Sync (design section 3) over the r2 change feed. It owns the only feed
/// and the only cursor, and nothing else waits on it.
public actor ChangeFeedSync {
    public enum LiveState: Equatable, Sendable {
        case catchingUp
        case live
        case paused(ErrorLogInitiator)
        /// The device lost access; Sync stops until it is enrolled again.
        case stopped
        /// The account is paused; Sync stops and the held model is retained.
        /// Company-message visibility follows the authenticated account read.
        case accountPaused
    }

    static let feedOperation = "change_feed"
    public static let catchUpOperation = "catch_up"

    public struct FeedStatus: Equatable, Sendable {
        public fileprivate(set) var isOpen = false
        public fileprivate(set) var openingCount = 0
    }

    private let feedStatusLock = OSAllocatedUnfairLock(initialState: FeedStatus())
    public nonisolated var feedStatus: FeedStatus { feedStatusLock.withLock { $0 } }
    public nonisolated var hasOpenFeed: Bool { feedStatus.isOpen }

    private var foregroundAttempt: Task<FeedEnd, Never>?
    private var internalError: APIError?
    private let transport: any ClientAPITransport
    private let model: any SyncModelWriting
    private let errors: any ErrorLogging
    private let waitBeforeRetry: @Sendable (_ attempt: Int) async throws -> Void
    private let onLiveState: @Sendable (LiveState) -> Void
    private let onShow: @Sendable (Data) async -> Void
    private let onSharedCapabilityRefusal: @Sendable () async -> Bool
    public private(set) var liveState: LiveState = .catchingUp {
        didSet { if liveState != oldValue { onLiveState(liveState) } }
    }

    public init(transport: any ClientAPITransport, model: any SyncModelWriting,
                errors: any ErrorLogging,
                waitBeforeRetry: @escaping @Sendable (_ attempt: Int) async throws -> Void = ChangeFeedSync.backoff,
                onLiveState: @escaping @Sendable (LiveState) -> Void = { _ in },
                onShow: @escaping @Sendable (Data) async -> Void = { _ in },
                onSharedCapabilityRefusal: @escaping @Sendable () async -> Bool = { false }) {
        self.transport = transport
        self.model = model
        self.errors = errors
        self.waitBeforeRetry = waitBeforeRetry
        self.onLiveState = onLiveState
        self.onShow = onShow
        self.onSharedCapabilityRefusal = onSharedCapabilityRefusal
    }

    /// 1, 2, 4 … 60 seconds between attempts.
    public static let backoff: @Sendable (Int) async throws -> Void = { attempt in
        let seconds = min(60, 1 << min(attempt, 6))
        try await Task.sleep(for: .seconds(seconds))
    }

    /// Holds the foreground feed open, resuming from the cursor after every
    /// drop, until the task is cancelled or the device loses access.
    public func runForeground() async {
        internalError = nil
        var attempt = 0
        while !Task.isCancelled, internalError == nil {
            openedThisRound = false
            let attemptTask = Task { await followFeedOnce() }
            foregroundAttempt = attemptTask
            let end = await withTaskCancellationHandler {
                await attemptTask.value
            } onCancel: {
                attemptTask.cancel()
            }
            foregroundAttempt = nil
            if attemptTask.isCancelled && !Task.isCancelled { continue }
            // A feed that opened counts as a success: the backoff starts over.
            if openedThisRound { attempt = 0 }
            switch end {
            case .superseded: continue
            case let .sharedScopeRefused(error, phase):
                // The failed attempt has stopped. Discovery can now change
                // the generation without cancelling its own recovery task.
                if await onSharedCapabilityRefusal() {
                    attempt = 0
                    continue
                }
                report(Self.feedOperation, phase: phase, error: error, initiator: .serverClosed)
                liveState = .paused(.serverClosed)
                attempt += 1
                do { try await waitBeforeRetry(attempt) } catch { return }
            case .revoked:
                liveState = .stopped
                return
            case .accountPaused:
                liveState = .accountPaused
                return
            case .internalError:
                return
            case .cancelled:
                return
            case let .dropped(initiator, retryPromptly):
                liveState = .paused(initiator)
                if retryPromptly { attempt = 0 } else { attempt += 1 }
                do { try await waitBeforeRetry(attempt) } catch { return }
            }
        }
    }

    func projectionScopeChanged() {
        foregroundAttempt?.cancel()
    }

    /// Push or background refresh: applies every batch from the cursor without
    /// holding a stream.
    public func catchUp(userInitiated: Bool = false) async throws {
        if userInitiated { internalError = nil }
        if let internalError { throw internalError }
        let openingCount = feedStatus.openingCount
        do {
            let start = try await startingPosition()
            do {
                _ = try await drainBatches(from: start, interruptsForeground: true)
            } catch is ServerModelV2Store.SupersededGeneration {
                _ = try await drainBatches(from: startingPosition(), interruptsForeground: true)
            }
            errors.resolve(concern: .sync, operation: Self.catchUpOperation)
        } catch {
            let cause = (error as? ApplyFailure)?.underlying ?? error
            let isApplyFailure = error is ApplyFailure
            let feed = feedStatus
            let recovered = feed.isOpen || feed.openingCount > openingCount
            if isApplyFailure || !recovered || !ErrorLogReason.from(error: cause).isConnectivityFailure {
                report(Self.catchUpOperation, phase: isApplyFailure ? "apply" : "batch", error: cause,
                       initiator: .forFailure(cause))
            }
            if let api = cause as? APIError, api.token == .internalError {
                _ = pauseForInternalError(api)
                foregroundAttempt?.cancel()
            }
            throw cause
        }
    }

    /// Applies JSON batches from `after` until none is left, one durable
    /// write per batch, and returns the new cursor. Rebaselines at most once.
    private typealias Position = (revision: Rev, generation: UInt64)

    private func drainBatches(from start: Position, interruptsForeground: Bool = false) async throws -> Position {
        var after = start.revision
        var generation = start.generation
        var rebaselined = false
        while true {
            let batch: FeedBatch
            do {
                batch = try await transport.changeBatch(after: after)
                try checkGeneration(generation)
            } catch let error as APIError where error.token == .cursorExpired && !rebaselined {
                // One rebaseline per drain; a second 410 is reported.
                try checkGeneration(generation)
                (after, generation) = try await rebaseline(interruptsForeground: interruptsForeground)
                rebaselined = true
                continue
            }
            let fresh = batch.changes.filter { $0.rev > after }
            // Every batch is gap-free and reflects the log through its `rev`.
            let through = max(batch.rev, fresh.last?.rev ?? after)
            if through > after {
                do {
                    try await apply(fresh, cursor: through, generation: generation)
                } catch let failure as ApplyFailure where failure.underlying is SyncNeedsRebaseline && !rebaselined {
                    (after, generation) = try await rebaseline(interruptsForeground: interruptsForeground)
                    rebaselined = true
                    continue
                }
            }
            guard batch.more else { return (max(after, through), generation) }
            // `more` without progress would loop; stop and report it.
            guard through > after else { throw FeedDecodingError.outOfOrder }
            after = through
        }
    }

    // MARK: One feed connection

    private enum FeedEnd {
        case superseded
        case sharedScopeRefused(APIError, phase: String)
        case internalError
        case dropped(ErrorLogInitiator, retryPromptly: Bool)
        case revoked
        case accountPaused
        case cancelled
    }

    // Both tasks use the sync actor. The signal only says work is available;
    // the buffer retains every event in arrival order.
    private final class LiveFeedBuffer {
        var events: [FeedEvent] = []
        var failure: (any Error)?

        func takeEvents() -> ArraySlice<FeedEvent> {
            let available = events[...]
            events = []
            return available
        }
    }

    private func receiveLiveFeed(_ feed: AsyncThrowingStream<FeedEvent, any Error>,
                                 into buffer: LiveFeedBuffer, signal: AsyncStream<Void>.Continuation) async {
        defer { signal.finish() }
        func enqueue(_ event: FeedEvent) {
            buffer.events.append(event)
            signal.yield(())
        }
        do {
            if #available(iOS 18, macOS 15, *) {
                // Keep buffered reads on this actor. An empty stream suspends
                // here so the consumer can apply even a lone arrival.
                var iterator = feed.makeAsyncIterator()
                while let event = try await iterator.next(isolation: self) { enqueue(event) }
            } else {
                for try await event in feed { enqueue(event) }
            }
        } catch {
            buffer.failure = error
        }
    }

    private func followFeedOnce() async -> FeedEnd {
        feedRequestID = nil
        defer { feedStatusLock.withLock { $0.isOpen = false } }
        let after: Position
        do {
            after = try await startingPosition()
        } catch where Task.isCancelled {
            return .cancelled
        } catch {
            return endAfterRequestFailure(error, phase: "rebaseline")
        }
        liveState = .catchingUp
        var generation = after.generation
        var followingFeed = false
        do {
            // The backlog comes by batch (one write per batch); the stream
            // then carries only live changes.
            let caughtUp = try await drainBatches(from: after)
            generation = caughtUp.generation
            var last = caughtUp.revision
            try checkGeneration(generation)
            followingFeed = true
            let feed = transport.changeFeed(after: last)
            let buffer = LiveFeedBuffer()
            let (signals, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
            let receive = Task { await receiveLiveFeed(feed, into: buffer, signal: signal) }
            defer { receive.cancel() }

            var ready = ArraySlice<FeedEvent>()
            var signalsIterator = signals.makeAsyncIterator()
            while true {
                guard let event = ready.popFirst() else {
                    guard await signalsIterator.next() != nil else { break }
                    ready = buffer.takeEvents()
                    continue
                }
                try checkGeneration(generation)
                switch event {
                case let .opened(requestID):
                    openedThisRound = true
                    feedRequestID = requestID
                    feedStatusLock.withLock {
                        $0.isOpen = true
                        $0.openingCount += 1
                    }
                    liveState = .live
                    errors.resolve(concern: .sync, operation: Self.feedOperation)
                case .heartbeat:
                    // The transport's 60 s no-bytes timeout is reset by it.
                    continue
                case let .show(data):
                    // Memory-only and outside the log: handed to focus.
                    await onShow(data)
                case let .change(change):
                    // Take only consecutive changes already waiting. A show,
                    // heartbeat or closing event still follows a durable write.
                    var fresh: [FeedChange] = []
                    var through = last
                    func append(_ change: FeedChange) {
                        guard change.rev > through else { return }
                        fresh.append(change)
                        through = change.rev
                    }
                    append(change)
                    while true {
                        // The pump may have received more while a previous
                        // save or show callback was suspended.
                        if ready.isEmpty { ready = buffer.takeEvents() }
                        guard case let .change(next)? = ready.first else { break }
                        ready = ready.dropFirst()
                        append(next)
                    }
                    guard !fresh.isEmpty else { continue }
                    try await apply(fresh, cursor: through, generation: generation)
                    last = through
                case let .closing(reason):
                    let initiator = Self.initiator(forClosingReason: reason)
                    errors.report(ErrorLogReport(concern: .sync, connectionRole: .stream,
                        operation: Self.feedOperation, phase: "closing", reason: .serverReason(reason),
                        initiator: initiator, retryable: initiator != .deviceRevoked && reason != APIErrorToken.internalError.rawValue,
                        correlation: .request(feedRequestID)))
                    // Round 17: each ruled reason has one handling.
                    switch reason {
                    case "revoked":
                        return .revoked
                    case "account_paused":
                        return .accountPaused
                    case APIErrorToken.internalError.rawValue:
                        return pauseForInternalError(APIError(status: 200, token: .internalError,
                                                              retryable: false, requestID: feedRequestID))
                    case "cursor_expired":
                        // Rebaseline now (every inbox page, the first page's
                        // position as the cursor), then reopen the feed.
                        do {
                            _ = try await rebaseline()
                        } catch {
                            return endAfterRequestFailure(error, phase: "rebaseline")
                        }
                        return .dropped(initiator, retryPromptly: true)
                    default:
                        // server_shutdown, storage_unavailable or a reason this
                        // client does not know: reconnect from the cursor after
                        // a bounded backoff, never giving up.
                        return .dropped(initiator, retryPromptly: false)
                    }
                }
            }
            if Task.isCancelled { return .cancelled }
            if let failure = buffer.failure { throw failure }
            // The server ended the stream without a closing event.
            report(Self.feedOperation, phase: "stream", reason: .app("ended_without_closing"),
                   initiator: .unknown, retryable: true)
            return .dropped(.unknown, retryPromptly: false)
        } catch is ServerModelV2Store.SupersededGeneration {
            return .superseded
        } catch where Task.isCancelled {
            return .cancelled
        } catch let error as APIError where error.token == .cursorExpired {
            do {
                _ = try await rebaseline()
                return .dropped(.unknown, retryPromptly: true)
            } catch {
                return endAfterRequestFailure(error, phase: "rebaseline")
            }
        } catch let error as APIError where error.token == .internalError || error.isSharedCapabilityRefusal {
            return endAfterRequestFailure(error, phase: followingFeed ? "stream" : "batch")
        } catch let error as APIError where error.token == .accountPaused {
            report(Self.feedOperation, phase: "open", error: error, initiator: .serverClosed)
            return .accountPaused
        } catch let error where (transport as? ClientAPIAccess)?.state == .revoked {
            report(Self.feedOperation, phase: "open", error: error, initiator: .deviceRevoked)
            return .revoked
        } catch let error as APIError where error.requiresAppUpdate {
            return .cancelled
        } catch is CancellationError {
            return .cancelled
        } catch let error as ApplyFailure where error.underlying is SyncNeedsRebaseline {
            do {
                _ = try await rebaseline()
                return .dropped(.unknown, retryPromptly: true)
            } catch {
                return endAfterRequestFailure(error, phase: "rebaseline")
            }
        } catch let error as ApplyFailure {
            report(Self.feedOperation, phase: "apply", error: error.underlying, initiator: .unknown)
            return .dropped(.unknown, retryPromptly: false)
        } catch is ChangeFeedIdleTimeout {
            report(Self.feedOperation, phase: "stream", reason: .app("idle_timeout"),
                   initiator: .timeout, retryable: true)
            return .dropped(.timeout, retryPromptly: false)
        } catch {
            if Task.isCancelled { return .cancelled }
            let classified = ErrorLogInitiator.forFailure(error)
            let initiator: ErrorLogInitiator = followingFeed && classified != .osNetwork ? .unknown : classified
            report(Self.feedOperation, phase: followingFeed ? "stream" : "batch", error: error, initiator: initiator)
            return .dropped(initiator, retryPromptly: false)
        }
    }

    private func pauseForInternalError(_ error: APIError) -> FeedEnd {
        internalError = error
        liveState = .paused(.serverClosed)
        return .internalError
    }

    private func endAfterRequestFailure(_ error: any Error, phase: String) -> FeedEnd {
        if (error as? APIError)?.requiresAppUpdate == true { return .cancelled }
        if (transport as? ClientAPIAccess)?.state == .revoked {
            report(Self.feedOperation, phase: phase, error: error, initiator: .deviceRevoked)
            return .revoked
        }
        if let api = error as? APIError, api.isSharedCapabilityRefusal {
            return .sharedScopeRefused(api, phase: phase)
        }
        if let api = error as? APIError, api.token == .internalError {
            report(Self.feedOperation, phase: phase, error: api, initiator: .serverClosed)
            return pauseForInternalError(api)
        }
        let initiator = ErrorLogInitiator.forFailure(error)
        report(Self.feedOperation, phase: phase, error: error, initiator: initiator)
        return .dropped(initiator, retryPromptly: false)
    }

    // MARK: Cursor

    private struct ApplyFailure: Error { let underlying: any Error }

    /// The cursor, or a fresh snapshot's `rev` on first run.
    private func startingPosition() async throws -> Position {
        if try model.syncPosition().revision == nil {
            do {
                _ = try await model.rebaseline()
            } catch is SyncSnapshotSuperseded {
                // Another Sync path already established the cold baseline.
            }
        }
        return try heldPosition()
    }

    private func heldPosition() throws -> Position {
        let held = try model.syncPosition()
        guard let revision = held.revision else { throw FeedDecodingError.invalidBatch }
        return (revision, held.generation)
    }

    private func checkGeneration(_ expected: UInt64) throws {
        guard try model.syncPosition().generation == expected else {
            throw ServerModelV2Store.SupersededGeneration()
        }
        try Task.checkCancellation()
    }

    /// Once the server has rejected the cursor, concurrent progress on that
    /// cursor does not replace recovery. Read a fresh snapshot after a fence
    /// rejection, with a bound on repeated interference.
    private func rebaseline(interruptsForeground: Bool = false) async throws -> Position {
        let initialGeneration = try model.syncPosition().generation
        for attempt in 1...3 {
            try Task.checkCancellation()
            do {
                _ = try await model.rebaseline()
                if interruptsForeground { foregroundAttempt?.cancel() }
                return try heldPosition()
            } catch let error as SyncSnapshotSuperseded {
                let current = try heldPosition()
                if current.generation != initialGeneration { return current }
                if attempt == 3 { throw error }
            }
        }
        throw FeedDecodingError.invalidBatch
    }

    /// The cursor moves only with the changes, in the same durable write.
    private func apply(_ changes: [FeedChange], cursor: Rev, generation: UInt64) async throws {
        do {
            try await model.apply(changes, cursor: cursor, generation: generation)
        } catch let error as ServerModelV2Store.SupersededGeneration {
            throw error
        } catch {
            throw ApplyFailure(underlying: error)
        }
    }

    /// The open feed's Request-Id, which correlates every report about it.
    private var feedRequestID: String?
    /// The server accepted the feed in the current attempt.
    private var openedThisRound = false

    private func report(_ operation: String, phase: String, error: any Error, initiator: ErrorLogInitiator) {
        let apiError = error as? APIError
        errors.report(ErrorLogReport(concern: .sync, connectionRole: .stream, operation: operation,
            phase: phase, reason: .api(error), initiator: initiator, retryable: apiError?.retryable ?? true,
            correlation: .request(apiError?.requestID ?? feedRequestID), httpStatus: apiError?.status))
    }

    private func report(_ operation: String, phase: String, reason: ErrorLogReason,
                        initiator: ErrorLogInitiator, retryable: Bool) {
        errors.report(ErrorLogReport(concern: .sync, connectionRole: .stream, operation: operation,
            phase: phase, reason: reason, initiator: initiator, retryable: retryable,
            correlation: .request(feedRequestID)))
    }

    /// Round 17: the server ends a feed only with a `closing` event first,
    /// for exactly `revoked`, `account_paused`, `server_shutdown`,
    /// `cursor_expired` or `storage_unavailable`; never for idleness.
    static func initiator(forClosingReason reason: String) -> ErrorLogInitiator {
        reason == "revoked" ? .deviceRevoked : .serverClosed
    }
}
