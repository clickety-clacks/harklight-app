import AttentionDomain
import Foundation

public enum ClientAPIAccessState: Equatable, Sendable {
    case available
    case paused
    case revoked
}

/// Keeps the cache usable after a pause or revocation while gating network work
/// from Sync, the outbox and the independent request channels.
public final class ClientAPIAccess: ClientAPITransport, @unchecked Sendable {
    private let transport: any ClientAPITransport
    private let onChanged: @Sendable (ClientAPIAccessState) -> Void
    private let onAppUpdateChanged: @Sendable () -> Void
    private let lock = NSLock()
    private var updateRequired = false
    private var current: ClientAPIAccessState = .available
    private var companyVisibilityDecision: Bool?
    private var companyAccessPrincipal: APIPushPrincipal?
    private var companyContact: APICompanySignInContact?
    private var closed = false
    private var generation = 0
    private var nextMeCheck = 0
    private var latestMeCheck = 0
    private var progressKind = false
    private var model: ServerModelV2Store?
    private var errors: any ErrorLogging = NoopErrorLog()

    public convenience init(transport: any ClientAPITransport,
                            onChanged: @escaping @Sendable (ClientAPIAccessState) -> Void = { _ in }) {
        self.init(transport: transport, onAppUpdateChanged: {}, onChanged: onChanged)
    }

    public init(transport: any ClientAPITransport,
                onAppUpdateChanged: @escaping @Sendable () -> Void,
                onChanged: @escaping @Sendable (ClientAPIAccessState) -> Void = { _ in }) {
        self.transport = transport
        self.onAppUpdateChanged = onAppUpdateChanged
        self.onChanged = onChanged
    }

    public var state: ClientAPIAccessState { lock.withLock { current } }
    public var companyMessagesHidden: Bool { lock.withLock { companyVisibilityDecision == true } }
    public var companySignInContact: APICompanySignInContact { lock.withLock { companyContact ?? APICompanySignInContact() } }
    public var requiresAppUpdate: Bool { lock.withLock { updateRequired } }

    private static func requiresAppUpdate(minimum: Int?) -> Bool {
        guard let minimum, let build = HTTPSClientAPITransport.iOSAppBuild else { return false }
        return build < minimum
    }

    func restoreAppMinimum(from me: APIMe?) {
        setAppUpdateRequired(Self.requiresAppUpdate(minimum: me?.minimumIOSAppBuild))
    }

    private func setAppUpdateRequired(_ required: Bool) {
        let changed = lock.withLock {
            guard !closed, current != .revoked, updateRequired != required else { return false }
            updateRequired = required
            return true
        }
        if changed { onAppUpdateChanged() }
    }

    /// Local teardown is distinct from an authenticated revocation. It
    /// invalidates the transport without starting a re-enrolment flow.
    public func close() {
        let shouldClose = lock.withLock {
            guard !closed else { return false }
            closed = true
            return true
        }
        if shouldClose { transport.close() }
    }
    struct MeCheck {
        let number: Int
        let generation: Int
    }

    func beginMeCheck() -> MeCheck {
        lock.withLock {
            nextMeCheck += 1
            return MeCheck(number: nextMeCheck, generation: generation)
        }
    }

    func restorePause(from model: ServerModelV2Store, savedMePaused: Bool,
                      savedCompanyLocked: Bool? = nil, savedCompanyPrincipal: APIPushPrincipal? = nil,
                      savedCompanyContact: APICompanySignInContact? = nil,
                      errors: any ErrorLogging) {
        lock.withLock {
            self.model = model
            self.errors = errors
            companyVisibilityDecision = model.snapshot.companyMessagesHidden
                ?? (savedCompanyLocked == true ? true : nil)
            companyAccessPrincipal = model.snapshot.companyAccessPrincipal
            companyContact = model.snapshot.companySignInContact ?? savedCompanyContact
        }
        let paused = model.snapshot.accountPaused == true || savedMePaused
        update(paused ? .paused : nil,
               acceptedCompanyPrincipal: savedCompanyPrincipal)
    }

    func pause() { update(.paused) }
    func revoke() { update(.revoked) }
    var progressKindEnabled: Bool { lock.withLock { progressKind } }

    func applyMe(_ me: APIMe, check: MeCheck, identity: ProfileIdentity? = nil,
                 expectedServerID: ExactText? = nil, onSaveFailure: () -> Void = {}) -> Bool {
        let next: ClientAPIAccessState? = switch me.accountState {
        case "active": .available
        case "paused": .paused
        default: nil
        }
        let expectedServerID = expectedServerID ?? lock.withLock { companyAccessPrincipal?.serverID }
        let hidden = identity.flatMap {
            me.companyMessageVisibilityHidden(for: $0, expectedServerID: expectedServerID)
        }
        let acceptedPrincipal = identity.flatMap {
            me.matchesEnrollment($0, expectedServerID: expectedServerID) ? me.pushPrincipal : nil
        }
        return update(next, meCheck: check, companyMessagesHidden: hidden,
                      acceptedCompanyPrincipal: acceptedPrincipal,
                      companySignInContact: identity.flatMap { me.companySignInContact(for: $0, expectedServerID: expectedServerID) },
                      progressKindEnabled: me.features["progress_kind"] == true,
                      requiresAppUpdate: Self.requiresAppUpdate(minimum: me.minimumIOSAppBuild),
                      onSaveFailure: onSaveFailure)
    }

    @discardableResult
    private func update(_ next: ClientAPIAccessState?, meCheck: MeCheck? = nil,
                        companyMessagesHidden: Bool? = nil, acceptedCompanyPrincipal: APIPushPrincipal? = nil,
                        companySignInContact: APICompanySignInContact? = nil,
                        progressKindEnabled: Bool? = nil, requiresAppUpdate: Bool = false,
                        onSaveFailure: () -> Void = {}) -> Bool {
        var appUpdateChanged = false
        let result: (accepted: Bool, changed: Bool, saveError: (any Error)?, errors: any ErrorLogging) = lock.withLock {
            guard !closed, current != .revoked else { return (false, false, nil, errors) }
            if let meCheck {
                guard meCheck.generation == generation, meCheck.number > latestMeCheck else {
                    return (false, false, nil, errors)
                }
                latestMeCheck = meCheck.number
            }
            let next = next ?? current
            let decision = companyMessagesHidden ?? companyVisibilityDecision
            let principal = acceptedCompanyPrincipal ?? companyAccessPrincipal
            let contact = companySignInContact ?? companyContact
            let accessChanged = current != next || decision != companyVisibilityDecision || principal != companyAccessPrincipal
            let changed = accessChanged || contact != companyContact
            if changed, next != .revoked {
                do {
                    try model?.saveAccountAccess(paused: next == .paused, companyMessagesHidden: decision,
                                                 companyAccessPrincipal: principal, companySignInContact: contact)
                } catch {
                    // Ordinary runtime access still changes and notifies even if saving
                    // fails. Company proof/binding and discovery remain unaccepted.
                    let ordinaryChanged = current != next
                    current = next
                    if ordinaryChanged { generation += 1 }
                    return (false, ordinaryChanged, error, errors)
                }
            }
            if meCheck != nil {
                if let progressKindEnabled { progressKind = progressKindEnabled }
                appUpdateChanged = updateRequired != requiresAppUpdate
                updateRequired = requiresAppUpdate
            }
            guard changed else { return (true, false, nil, errors) }
            current = next
            companyVisibilityDecision = decision
            companyAccessPrincipal = principal
            companyContact = contact
            if accessChanged { generation += 1 }
            return (true, accessChanged, nil, errors)
        }
        if let error = result.saveError {
            result.errors.report(ErrorLogReport(concern: .snapshot, connectionRole: .request,
                operation: "account_pause_save", phase: "save", reason: .from(error: error), retryable: true))
            onSaveFailure()
        }
        if appUpdateChanged { onAppUpdateChanged() }
        if result.changed { onChanged(state) }
        return result.accepted
    }

    private func check(allowPaused: Bool = false) throws {
        let access = try lock.withLock {
            if closed { throw CancellationError() }
            return current
        }
        switch access {
        case .available: return
        case .paused where allowPaused: return
        case .paused:
            throw APIError(status: 403, token: .accountPaused, retryable: false, requestID: nil)
        case .revoked:
            throw APIError(status: 401, token: .unauthorized, retryable: false, requestID: nil)
        }
    }

    /// A transport failure is not proof that the Server revoked this device.
    /// Recheck enrollment on a separate authenticated request. TLS failures
    /// (including an unreadable local identity) leave access unchanged.
    private func observe(_ error: any Error) async {
        if let api = error as? APIError, api.status == 401 {
            do {
                _ = try await transport.send(scoped(.get("/v2/me")))
            } catch let confirmation as APIError where confirmation.status == 401 &&
                confirmation.token == .unauthorized && !confirmation.retryable {
                revoke()
            } catch {
                // An unavailable check cannot confirm revocation. The caller
                // retains its normal retry/backoff and the enrollment stays.
            }
        } else if (error as? APIError)?.token == .accountPaused {
            pause()
        } else if (error as? APIError)?.requiresAppUpdate == true {
            setAppUpdateRequired(true)
        }
    }

    private var sharedScope: (enabled: Bool, continuation: String?) {
        let held = lock.withLock { model }?.snapshot
        return (held?.sharedServerID != nil, held?.sharedContinuation?.rawValue)
    }

    private func scoped(_ request: APIRequest) -> APIRequest {
        var request = request
        request.sharedMessages = sharedScope.enabled
        // The discovery request must remain readable after a Server downgrade.
        request.progressKind = request.path != "/v2/me" && progressKindEnabled
        return request
    }

    private static var missingContinuation: APIError {
        APIError(status: 410, token: .cursorExpired, retryable: false, requestID: nil)
    }

    public func send(_ request: APIRequest) async throws -> APIResponse {
        let allowPaused = request.method == .get && request.path == "/v2/me"
        try check(allowPaused: allowPaused)
        do {
            let scopedRequest = scoped(request)
            let response: APIResponse
            do {
                response = try await transport.send(scopedRequest)
            } catch let error as APIError where allowPaused && scopedRequest.sharedMessages &&
                error.token == .unsupported {
                // Discovery still works after the Server withdraws opt-in.
                response = try await transport.send(request)
            }
            // An accepted write still has a receipt even if access changed
            // while sending it. The caller must be able to settle its key.
            if request.method == .get { try check(allowPaused: allowPaused) }
            return response
        } catch {
            await observe(error)
            throw error
        }
    }

    public func download(_ request: APIRequest, to destination: URL) async throws -> APIResponse {
        try check()
        do {
            let response = try await transport.download(scoped(request), to: destination)
            try check()
            return response
        } catch {
            await observe(error)
            throw error
        }
    }

    public func changeFeed(after: Rev) -> AsyncThrowingStream<FeedEvent, any Error> {
        do { try check() }
        catch { return AsyncThrowingStream { $0.finish(throwing: error) } }
        let scope = sharedScope
        guard !scope.enabled || scope.continuation != nil else {
            return AsyncThrowingStream { $0.finish(throwing: Self.missingContinuation) }
        }
        let feed = transport.changeFeed(after: after, continuation: scope.enabled ? scope.continuation : nil,
                                        progressKind: progressKindEnabled)
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await event in feed { continuation.yield(event) }
                    continuation.finish()
                } catch {
                    await observe(error)
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func changeBatch(after: Rev) async throws -> FeedBatch {
        try check()
        do {
            let scope = sharedScope
            guard !scope.enabled || scope.continuation != nil else { throw Self.missingContinuation }
            let batch = try await transport.changeBatch(after: after,
                continuation: scope.enabled ? scope.continuation : nil, progressKind: progressKindEnabled)
            try check()
            return batch
        } catch {
            await observe(error)
            throw error
        }
    }
}
