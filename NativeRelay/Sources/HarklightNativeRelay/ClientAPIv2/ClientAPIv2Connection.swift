import AttentionDomain
import Foundation

/// One account's client API v2 connection: the local model and its saved
/// cursor, the outbox, Sync over the change feed, and the answer-screen
/// rules from `GET /v2/me`. Every change to the model is published into the
/// app's repository through `ServerModelV2Presentation`, so the existing
/// screens show v2 data under the v2 rules.
///
/// A model is published only once it holds a full baseline (a cursor), so
/// the first publish is a complete inbox, never a partial one.
public final class ClientAPIv2Connection: @unchecked Sendable {
    public let model: ServerModelV2Store
    public let presentation: ServerModelV2Presentation
    public let outbox: ActionOutbox
    public let sync: ChangeFeedSync
    public let files: ClientAPIFiles
    public let push: ClientAPIPush
    public let access: ClientAPIAccess
    private let transport: any ClientAPITransport
    private let foregroundOnlyWrites: Bool
    private let modelWriter: ServerModelSyncWriter
    private let repository: ClientRepository
    private let context: ProfileContext
    private let errors: any ErrorLogging
    private let meURL: URL?
    private let onAnswerFailureDiagnostic: @MainActor @Sendable (NativeClientDiagnosticEvent) -> Void
    private let onPublished: @Sendable () -> Void
    private let onMe: @Sendable (APIMe) -> Void
    private let onStorageQuota: @Sendable (ExactText, URL?) -> Void
    private let onPriorityLevelsChanged: @Sendable () -> Void
    private let meWaitBeforeRetry: @Sendable (Int) async throws -> Void
    private let replyWaitBeforeRetry: @Sendable (Int) async throws -> Void
    private let replyUploads: QueuedReplyUploads?
    private var replySignal: AsyncStream<Void>.Continuation?
    private var queuedReplySignal: AsyncStream<Void>.Continuation?
    private var checkingReplyItems: Set<ExactText> = []
    private var pausedReplyChecks: Set<ExactText> = []
    private var pausedReplyUploads: Set<UUID> = []
    private var settingsETag: (value: String, revision: UInt64, generation: UInt64)?
    private var startingAlertsSave = false
    private var priorityLevelsEnabledFromServer = false
    private var settingsSignal: AsyncStream<Void>.Continuation?
    private var settingsReadID: UUID?
    private var pausedPriorityLevelsRead = false
    private var pausedMeRead: APIError?
    private var negotiatedScope = false
    private var negotiatingForegroundScope = false
    private var meReadID: UUID?
    private var repositoryPublicationPending = false
    /// Items read from the server this session and confirmed to take Chat.
    /// Fresh reply work leaves the outbox only for these.
    private var confirmedChatItems = Set<ExactText>()
    /// Items a fresh read showed refuse Chat; never-sent replies to them are
    /// dropped from the outbox so they can't hold the item's other writes.
    private var refusedChatItems = Set<ExactText>()
    /// Items being read right now on the outbox's behalf.
    private var confirmingChatItems = Set<ExactText>()
    private let lock = NSLock()

    /// `directory` holds the model, outbox and last `/v2/me` for this
    /// account; nil keeps everything in memory (tests and previews).
    private let usesDeviceSessions: Bool

    public static func loadModel(in directory: URL?) -> ServerModelV2Store {
        ServerModelV2Store(fileURL: directory?.appendingPathComponent("server-model-v2.json"))
    }

    public init(transport: any ClientAPITransport, repository: ClientRepository, context: ProfileContext,
                directory: URL?, errors: any ErrorLogging, foregroundOnlyWrites: Bool = false,
                legacyReceiptCutoff: Date? = nil, usesDeviceSessions: Bool = false,
                waitBeforeRetry: @escaping @Sendable (Int) async throws -> Void = ChangeFeedSync.backoff,
                outboxWaitBeforeRetry: @escaping @Sendable (Int, TimeInterval?) async throws -> Void = ActionOutbox.backoff,
                meWaitBeforeRetry: @escaping @Sendable (Int) async throws -> Void = ChangeFeedSync.backoff,
                replyWaitBeforeRetry: @escaping @Sendable (Int) async throws -> Void = ChangeFeedSync.backoff,
                retainedUploadURL: (@Sendable (ConversationFile) throws -> URL)? = nil,
                onLiveState: @escaping @Sendable (ChangeFeedSync.LiveState) -> Void = { _ in },
                onShow: @escaping @Sendable (Data) async -> Void = { _ in },
                onRejected: @escaping @Sendable (OutboxEntry, APIError) async -> Void = { _, _ in },
                onAnswerFailureDiagnostic: @escaping @MainActor @Sendable (NativeClientDiagnosticEvent) -> Void = { _ in },
                onMe: @escaping @Sendable (APIMe) -> Void = { _ in },
                onStorageQuota: @escaping @Sendable (ExactText, URL?) -> Void = { _, _ in },
                onPriorityLevelsChanged: @escaping @Sendable () -> Void = {},
                onPublished: @escaping @Sendable () -> Void = {},
                apiPin: String = HarklightAPIVersion.pin,
                initialModel: ServerModelV2Store? = nil) throws {
        try repository.validateContext(context: context)
        if let directory {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let model = initialModel ?? Self.loadModel(in: directory)
        // The pin changes only with a new build, so before any feed opens.
        // If the save fails, the next launch tries again.
        _ = try? model.configureAPIVersion(HarklightAPIVersion.pin)
        meURL = directory?.appendingPathComponent("me-v2.json")
        let savedMe = directory.flatMap(Self.savedMe(in:))
        Self.saveHandoffCaptionFeature(savedMe?.handoffCaptionsEnabled == true, model: model, errors: errors)
        let access = (transport as? ClientAPIAccess) ?? ClientAPIAccess(transport: transport)
        self.access = access
        let transport = access
        self.model = model
        self.presentation = ServerModelV2Presentation(savedMe: savedMe, apiPin: apiPin)
        self.transport = transport
        let files = ClientAPIFiles(transport: transport)
        self.files = files
        self.replyUploads = try retainedUploadURL.map { try QueuedReplyUploads(directory: directory, files: files, source: $0) }
        self.foregroundOnlyWrites = foregroundOnlyWrites
        self.usesDeviceSessions = usesDeviceSessions
        self.repository = repository
        self.context = context
        self.errors = errors
        self.onPublished = onPublished
        self.onAnswerFailureDiagnostic = onAnswerFailureDiagnostic
        self.onMe = onMe
        self.onStorageQuota = onStorageQuota
        self.onPriorityLevelsChanged = onPriorityLevelsChanged
        self.meWaitBeforeRetry = meWaitBeforeRetry
        self.replyWaitBeforeRetry = replyWaitBeforeRetry
        let persistence: any OutboxPersisting = directory.map {
            FileOutboxPersistence(url: $0.appendingPathComponent("outbox-v2.json"))
        } ?? MemoryOutbox()
        let relay = PublishRelay()
        self.push = ClientAPIPush(transport: transport, model: model, errors: errors,
                                  onSettingsChanged: { relay.connection?.publishModel() })
        let modelWriter = ServerModelSyncWriter(store: model, transport: transport, errors: errors)
        self.modelWriter = modelWriter
        let writer = PublishingSyncWriter(inner: modelWriter, publish: { relay.connection?.publishModel() })
        let outcomes = PublishingOutcomes(inner: ServerModelOutboxOutcomes(store: model, onRejected: { entry, error in
            relay.connection?.recordReply(entry, disposition: .rejected(ExactText(error.token.rawValue)))
            if error.token == .storageQuotaExceeded, entry.operation == "reply", let itemID = entry.resourceID {
                onStorageQuota(ExactText(itemID), error.storageBillingURL)
            }
            if entry.operation == "priority_levels" {
                await relay.connection?.rejectPriorityLevels(entry, error: error)
            } else if entry.operation == "alerts", error.status == 412 {
                relay.connection?.invalidateSettingsETag()
                await relay.connection?.refreshSettings()
            }
            if entry.operation == "answer", error.token == .invalidField,
               (ClientAPIWrites.isChoiceWithNote(entry.write) || ClientAPIWrites.hasSelections(entry.write)) {
                // A Server without `choice_notes` or `ui1_selections` (for
                // example after a downgrade) refuses a note on a choice, or
                // `selections`. Read its capabilities again, so the
                // note is no longer offered; the person's draft stays editable.
                _ = try? await relay.connection?.refreshMe()
            }
            if entry.operation == "dismiss_progress", error.token == .staleRequest,
               let itemID = entry.resourceID {
                _ = try? await relay.connection?.fetchCurrentItem(ExactText(itemID))
            }
            await relay.connection?.settleItemAction(entry, rejection: error)
            await onRejected(entry, error)
        }, onAcceptedResult: { entry, result in
            if let responseEntry = result.entry {
                relay.connection?.recordReply(entry, disposition: .acceptedPendingReplay(
                    operation: entry.id, turn: responseEntry.entryID))
                await relay.connection?.finishReplyUploads(entry.id)
            }
            if entry.operation == "priority_levels" {
                await relay.connection?.confirmPriorityLevels(entry, settings: result.settings)
            }
            await relay.connection?.settleItemAction(entry, result: result)
        }), publish: { relay.connection?.publishModel() }, onInternalError: { entry in
            relay.connection?.recordReply(entry, disposition: .outcomeUnknown(entry.id))
        })
        self.outbox = try ActionOutbox(persistence: persistence, transport: transport, outcomes: outcomes,
            errors: errors, startsPaused: foregroundOnlyWrites, canSend: { entry in
                access.state == .available && !access.requiresAppUpdate &&
                    relay.connection?.canSendInCurrentScope == true &&
                    (entry.operation != "priority_levels" || relay.connection?.priorityLevelsEditingEnabled == true) &&
                    (entry.operation != "dismiss_progress" || relay.connection?.presentation.progressDismissalEnabled == true) &&
                    relay.connection?.replyMayLeave(entry) != false
            }, isCurrent: { entry in
                (entry.operation != "mark_seen" ||
                    (try? repository.hasPendingMessageOpen(entry.id, context: context)) == true) &&
                    relay.connection?.replyIsCurrent(entry) != false
            }, excludingSavedKeys: try repository.heldPreviousProtocolOperations(context: context),
            savedSeenKeys: Set(try repository.snapshot(context: context).pendingMessageOpens.map(\.id)),
            legacyReceiptCutoff: legacyReceiptCutoff, onReconcile: { entry in
                await relay.connection?.reconcileHeldWrite(entry) ?? false
            },
            onEntriesChanged: { old, new in
                if old.filter({ $0.operation == "alerts" }) != new.filter({ $0.operation == "alerts" }) {
                    onPriorityLevelsChanged()
                }
            },
            onSendActivity: { entry, sending in
                guard entry.operation == "reply" else { return }
                do {
                    try repository.recordQueuedChatSending(entry.id, sending: sending, context: context)
                    onPublished()
                } catch {
                    // Late activity cannot write into a retired profile.
                }
            },
            waitBeforeRetry: outboxWaitBeforeRetry)
        self.sync = ChangeFeedSync(transport: transport, model: writer, errors: errors,
                                   waitBeforeRetry: waitBeforeRetry, onLiveState: { state in
                                       if state == .accountPaused { access.pause() }
                                       if state == .stopped { access.revoke() }
                                       // Each time the feed is live again, send what the outbox holds.
                                       if state == .live, !foregroundOnlyWrites {
                                           relay.connection?.sendSavedWrites()
                                       }
                                       if state == .live {
                                           relay.connection?.signalAcceptedReplyCheck()
                                           relay.connection?.signalQueuedReplies()
                                       }
                                       onLiveState(state)
                                   }, onShow: onShow, onSharedCapabilityRefusal: {
                                       guard let connection = relay.connection,
                                             connection.model.snapshot.sharedServerID != nil else { return false }
                                       return (try? await connection.renegotiateSharedScope()) == true
                                   })
        relay.connection = self
        access.restoreAppMinimum(from: savedMe)
        access.restorePause(from: model, savedMePaused: savedMe?.accountState == "paused", errors: errors)
    }

    /// A fresh Chat reply never reaches transport for an item known not to
    /// take Chat: a declared process notice, explicit unavailability, or a
    /// shared item that isn't writable. A same-key resend after an unknown
    /// outcome still goes out so the server can reconcile it.
    func replyMayLeave(_ entry: OutboxEntry) -> Bool {
        guard entry.operation == "reply", !Self.isReconciling(entry) else { return true }
        guard let itemID = entry.resourceID else { return false }
        let id = ExactText(itemID)
        let decision: Bool? = lock.withLock {
            if confirmedChatItems.contains(id) {
                // A later change to the item can still close Chat.
                guard let item = model.snapshot.items[id] else { return true }
                return Self.acceptsChat(item) && item.chat.available != false
            }
            return refusedChatItems.contains(id) ? false : nil
        }
        if let decision { return decision }
        // Not read this session (a reply restored from before a relaunch, for
        // example): hold it, read the item, and wake the outbox with the answer.
        confirmForOutbox(id)
        return false
    }

    /// A never-sent reply to an item a fresh read showed refuses Chat is no
    /// longer current; the outbox drops it and the queued message is settled
    /// as refused when the queue next runs.
    func replyIsCurrent(_ entry: OutboxEntry) -> Bool {
        guard entry.operation == "reply", !Self.isReconciling(entry),
              let itemID = entry.resourceID else { return true }
        return !lock.withLock { refusedChatItems.contains(ExactText(itemID)) }
    }

    private func confirmForOutbox(_ itemID: ExactText) {
        guard lock.withLock({ confirmingChatItems.insert(itemID).inserted }) else { return }
        Task { [weak self] in
            guard let self else { return }
            let eligibility = try? await self.confirmChatEligibility(itemID)
            self.lock.withLock { _ = self.confirmingChatItems.remove(itemID) }
            // Accepting sends it; refusing lets the outbox drop it.
            if eligibility == .accepts || eligibility == .refuses {
                await self.outbox.wake(operation: "reply")
            }
        }
    }

    /// A write already sent once (or whose outcome is unknown) resends under
    /// its key so the server can reconcile it; it isn't new Chat.
    static func isReconciling(_ entry: OutboxEntry) -> Bool {
        entry.outcomeUnknown || entry.attempts > 0
    }

    enum ChatEligibility: Equatable { case accepts, refuses, unknown }

    /// New Chat waits for this: a fresh server read that says the item takes
    /// Chat. A read that still omits availability leaves the item unknown.
    struct ChatEligibilityUnconfirmed: Error {}

    /// Reads the item from the server and records whether it takes Chat. A
    /// failed read throws, leaving queued work queued.
    func confirmChatEligibility(_ itemID: ExactText) async throws -> ChatEligibility {
        // Decide from the server's answer itself. Saving it into the model can
        // lose a race with a concurrent baseline, which then brings the same
        // item anyway; that must not hold the reply.
        let path = "/v2/items/" + ServerModelSyncWriter.pathSegment(itemID)
        let response = try await transport.send(.get(path))
        let result = try APIWriteResult(json: JSONValue.parse(response.body))
        guard result.item?.itemID == itemID else { throw FeedDecodingError.invalidBatch }
        let item = result.item
        if (try? model.apply(result, generation: model.syncPosition.generation)) != nil { publishModel() }
        let eligibility: ChatEligibility
        if let item, Self.acceptsChat(item) {
            eligibility = item.chat.available == true ? .accepts : .unknown
        } else {
            eligibility = .refuses
        }
        lock.withLock {
            if eligibility == .accepts { confirmedChatItems.insert(itemID) } else { confirmedChatItems.remove(itemID) }
            if eligibility == .refuses { refusedChatItems.insert(itemID) } else { refusedChatItems.remove(itemID) }
        }
        return eligibility
    }

    static func acceptsChat(_ item: APIItem) -> Bool {
        !item.isProcessNotice && item.chat.available != false && item.shared?.chatWritable != false
    }

    private var canSendInCurrentScope: Bool {
        lock.withLock { !negotiatingForegroundScope && (negotiatedScope || model.snapshot.sharedServerID == nil) }
    }

    public var canPollMe: Bool { lock.withLock { pausedMeRead == nil } }

    /// Reads `GET /v2/me` (answerable even while the account is paused),
    /// saves it with the model and puts its rules in force.
    @discardableResult
    public static func savedMe(in directory: URL) -> APIMe? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("me-v2.json")),
              let json = try? JSONValue.parse(data) else { return nil }
        return try? APIMe(json: json)
    }

    public func refreshMe(userInitiated: Bool = false) async throws -> APIMe {
        let id = UUID()
        try lock.withLock {
            if !userInitiated, let pausedMeRead { throw pausedMeRead }
            meReadID = id
        }
        let check = access.beginMeCheck()
        let response: APIResponse
        do {
            response = try await transport.send(.get("/v2/me"))
        } catch {
            let api = error as? APIError
            let stop = api?.token == .internalError
            lock.withLock {
                guard meReadID == id, !Task.isCancelled else { return }
                pausedMeRead = stop ? api : nil
                if let api, stop {
                    errors.report(ErrorLogReport(concern: .snapshot, connectionRole: .request, operation: "me",
                        phase: "read", reason: .api(api), initiator: .serverClosed, retryable: false,
                        correlation: .request(api.requestID), httpStatus: api.status))
                }
            }
            throw error
        }
        try Task.checkCancellation()
        let me = try APIMe(json: JSONValue.parse(response.body))
        let update: (editingEnabled: Bool, resumed: Bool, scopeChanged: Bool, progressKindChanged: Bool)? = try lock.withLock {
            let wasPaused = access.state == .paused
            let previousProgressKind = access.progressKindEnabled
            guard access.applyMe(me, check: check) else { return nil }
            let progressKindChanged = previousProgressKind != access.progressKindEnabled
            let sharedServerID = me.pushPrincipal?.personID == context.identity.personID
                ? me.sharedMessagesServerID : nil
            let scopeChanged = try model.configureSharedMessages(serverID: sharedServerID)
            negotiatedScope = true
            Self.saveHandoffCaptionFeature(me.handoffCaptionsEnabled, model: model, errors: errors)
            if meReadID == id {
                pausedMeRead = nil
                errors.resolve(concern: .snapshot, operation: "me")
            }
            let principal = me.pushPrincipal.flatMap {
                $0.personID == context.identity.personID && $0.deviceID == context.identity.deviceID ? $0 : nil
            }
            do {
                try model.savePushPrincipal(principal)
                errors.resolve(concern: .snapshot, operation: "push_identity")
            } catch {
                errors.report(ErrorLogReport(concern: .snapshot, connectionRole: .request,
                    operation: "push_identity", phase: "save", reason: .api(error),
                    initiator: .unknown, retryable: true, correlation: .request(response.requestID)))
            }
            if let meURL {
                do {
                    try response.body.write(to: meURL, options: .atomic)
                    errors.resolve(concern: .snapshot, operation: "me_save")
                } catch {
                    errors.report(ErrorLogReport(concern: .snapshot, connectionRole: .request, operation: "me_save",
                        phase: "save", reason: .from(error: error), initiator: .unknown, retryable: true))
                }
            }
            presentation.apply(me)
            let available = access.state == .available
            let editingEnabled = available && me.features["priority_level_editing"] == true
            priorityLevelsEnabledFromServer = editingEnabled
            return (editingEnabled, wasPaused && available, scopeChanged, progressKindChanged)
        }
        guard let update else { return me }
        if update.scopeChanged || update.progressKindChanged {
            await sync.projectionScopeChanged()
        }
        if update.scopeChanged { publishModel(allowUnbaselined: true) }
        if update.resumed, access.state == .available { await outbox.resumeAfterReenrolment() }
        onMe(me)
        if access.state == .available, me.features["priority_level_editing"] != true,
           errors.hasUnresolved(concern: .snapshot, operation: "priority_levels", phase: "read") {
            // Older builds labeled shared Settings/alerts failures as priority
            // reads. A disabled editor does not prove that resource recovered.
            await refreshSettings(userInitiated: userInitiated)
        }
        signalQueuedReplies()
        if update.editingEnabled {
            await recoverPendingPriorityLevels()
            await outbox.wake(operation: "priority_levels")
        }
        publishModel()
        for item in model.snapshot.handoffCaptionRefreshItems {
            guard access.state == .available else { break }
            try Task.checkCancellation()
            guard model.snapshot.items[item] != nil else { continue }
            do {
                try await modelWriter.loadEntries(of: item)
                publishModel()
            } catch {
                if Task.isCancelled { throw CancellationError() }
                if error is CancellationError || (error as? URLError)?.code == .cancelled { break }
                guard access.state == .available else { break }
                // Best-effort metadata refresh: keep the cached caption and retry next ordinary pass.
            }
        }
        return me
    }

    private static func saveHandoffCaptionFeature(_ enabled: Bool, model: ServerModelV2Store,
                                                  errors: any ErrorLogging) {
        guard !Task.isCancelled else { return }
        do {
            try model.setHandoffCaptionsEnabled(enabled)
            errors.resolve(concern: .snapshot, operation: "handoff_caption_save")
        } catch is CancellationError {
            // A sealed connection is being retired, not failing to refresh content.
        } catch {
            guard !Task.isCancelled else { return }
            errors.report(ErrorLogReport(concern: .snapshot, connectionRole: .request,
                operation: "handoff_caption_save", phase: "save", reason: .from(error: error), retryable: true))
        }
    }

    /// Reads `/v2/me` until it succeeds, waiting longer after each failure:
    /// until it is read on a first run nothing can be published.
    @discardableResult
    func readMeUntilRead(userInitiated: Bool = false) async -> Bool {
        var attempt = 0
        while !Task.isCancelled {
            do {
                try await refreshMe(userInitiated: userInitiated && attempt == 0)
                return true
            } catch where Task.isCancelled || (error as? APIError)?.token == .internalError {
                return false
            } catch {
                errors.report(ErrorLogReport(concern: .snapshot, connectionRole: .request, operation: "me",
                    phase: "read", reason: .api(error), initiator: .forFailure(error),
                    retryable: !((error as? APIError)?.isPermanent ?? false),
                    correlation: .request((error as? APIError)?.requestID), httpStatus: (error as? APIError)?.status))
                if access.state == .revoked { return false }
                attempt += 1
                do { try await meWaitBeforeRetry(attempt) } catch { return false }
            }
        }
        return false
    }

    /// Sends every saved write that is still pending, once, under its saved
    /// key; refused ones stay failed until the person retries.
    func sendSavedWrites() {
        Task { await outbox.flush() }
    }

    /// Foreground: shows the saved model at once, reads `/v2/me`, then
    /// follows the change feed until cancelled or stopped by the server.
    public func runForeground() async {
        guard access.state != .revoked else { return }
        await outbox.retryOutcomeSave()
        publishModel()
        await publishQueuedUploadCancellation()
        lock.withLock { negotiatingForegroundScope = true }
        let discovered = await readMeUntilRead(userInitiated: true)
        lock.withLock { negotiatingForegroundScope = false }
        guard discovered, access.state == .available, !access.requiresAppUpdate, !Task.isCancelled else { return }
        let (signals, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let (settings, settingsContinuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let (queued, queuedContinuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        lock.withLock {
            replySignal = continuation
            settingsSignal = settingsContinuation
            queuedReplySignal = queuedContinuation
            pausedReplyChecks.removeAll()
            pausedReplyUploads.removeAll()
            pausedPriorityLevelsRead = false
        }
        defer {
            lock.withLock {
                replySignal = nil
                settingsSignal = nil
                queuedReplySignal = nil
                priorityLevelsEnabledFromServer = false
            }
            continuation.finish()
            settingsContinuation.finish()
            queuedContinuation.finish()
        }
        await replyUploads?.retryInternalErrors()
        publishModel()
        continuation.yield(())
        queuedContinuation.yield(())
        await outbox.resumeSending()
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.outbox.resumeReconciliation() }
            group.addTask { await self.reconcileAcceptedRepliesWhileForeground(signals) }
            group.addTask {
                for await _ in settings { await self.refreshSettings() }
            }
            group.addTask { await self.sendQueuedRepliesWhileForeground(queued) }
            group.addTask {
                await self.outbox.retryInternalErrors()
                await self.outbox.flush()
            }
            await sync.runForeground()
            group.cancelAll()
            if foregroundOnlyWrites || access.state != .available { await outbox.pauseSending() }
        }
    }

    /// Push or background refresh: applies every batch from the cursor.
    public func catchUp(userInitiated: Bool = false) async throws {
        let wasShared = model.snapshot.sharedServerID != nil
        let wasPublicationPending = lock.withLock { repositoryPublicationPending }
        // A separately persisted model can recover local publication even
        // when the next request fails. Keep that request's own error visible.
        defer {
            if wasPublicationPending, access.state == .available {
                publishModel(allowUnbaselined: false, onlyIfPending: true)
            }
        }
        do {
            try await sync.catchUp(userInitiated: userInitiated)
        } catch let error as APIError where wasShared && error.isSharedCapabilityRefusal {
            guard try await renegotiateSharedScope(userInitiated: userInitiated) else { throw error }
            try await sync.catchUp(userInitiated: userInitiated)
        }
        // An authenticated catch-up can recover an earlier connectivity
        // failure. Endpoint-specific refusals still need a successful /me read.
        errors.resolve(concern: .snapshot, operation: "me", resolvedBy: nil) {
            $0.retryable && ErrorLogReason.isConnectivityFailure(domain: $0.domain, code: $0.code)
        }
        if !foregroundOnlyWrites { sendSavedWrites() }
    }

    private func renegotiateSharedScope(userInitiated: Bool = false) async throws -> Bool {
        if model.snapshot.sharedServerID != nil {
            _ = try await refreshMe(userInitiated: userInitiated)
        }
        return model.snapshot.sharedServerID == nil
    }

    /// Catches up from the saved cursor. A locator revision can skip
    /// a fetch when the durable cursor already covers it.
    @discardableResult
    public func catchUp(forPushRevision revision: Rev?) async throws -> Bool {
        let before = model.heldCursor
        if let revision, let persisted = model.persistedCursor(), persisted >= revision { return false }
        try await catchUp()
        return model.heldCursor != before
    }

    public func matchPush(_ payload: JSONValue) -> ClientAPIPushMatch? {
        Self.matchPush(payload, snapshot: model.snapshot, identity: context.identity) {
            reportPushIdentityMismatch()
        }
    }

    public static func matchPush(_ payload: JSONValue, snapshot: ServerModelV2, identity: ProfileIdentity,
                                 identityMismatch: () -> Void = {}) -> ClientAPIPushMatch? {
        guard let attention = payload.uniqueValue(named: "attention"),
              attention.uniqueValue(named: "v")?.integerValue == 2,
              attention.uniqueValue(named: "type")?.stringValue?.rawValue == "sync" else { return nil }
        let locator = attention.uniqueValue(named: "locator")
        if attention.value(named: "locator") != nil, locator?.uniqueValue(named: "v")?.integerValue != 2 {
            return nil
        }

        guard let principal = snapshot.pushPrincipal,
              let device = principal.deviceID,
              principal.personID == identity.personID, device == identity.deviceID,
              attention.uniqueValue(named: "server")?.stringValue == principal.serverID else {
            identityMismatch()
            return nil
        }
        guard let locator else { return .syncOnly(serverID: principal.serverID) }
        guard let binding = snapshot.routablePushBindingID, !binding.rawValue.isEmpty,
              locator.uniqueValue(named: "person_id")?.stringValue == principal.personID,
              locator.uniqueValue(named: "device_id")?.stringValue == device,
              locator.uniqueValue(named: "binding_id")?.stringValue == binding else {
            identityMismatch()
            return nil
        }
        guard let item = locator.uniqueValue(named: "item_id")?.stringValue, !item.rawValue.isEmpty,
              case let .number(rev)? = locator.uniqueValue(named: "rev"),
              let revision = Rev(rev.lexeme), revision > 0 else { return nil }
        let target = locator.uniqueValue(named: "target")?.stringValue?.rawValue
        let entryID = locator.uniqueValue(named: "entry_id")?.stringValue
        return .located(ClientAPIPushHint(serverID: principal.serverID, personID: principal.personID,
            deviceID: device, bindingID: binding, itemID: item, revision: revision,
            target: target, entryID: target == "chat" && entryID?.rawValue.isEmpty == false ? entryID : nil))
    }

    private func reportPushIdentityMismatch() {
        errors.report(ErrorLogReport(concern: .sync, connectionRole: .request,
            operation: "push_wake", phase: "match", reason: .app("push_identity_mismatch"),
            initiator: .unknown, retryable: false,
            correlation: ErrorLogCorrelation(resourceID: context.identity.deviceID.rawValue)))
    }

    public func catchUp(forPush payload: JSONValue) async throws -> Bool {
        guard let hint = matchPush(payload) else { return false }
        return try await catchUp(forPushRevision: hint.revision)
    }

    private func reconcileHeldWrite(_ entry: OutboxEntry) async -> Bool {
        do {
            try await sync.catchUp(userInitiated: false)
            if entry.operation == "reply", let itemID = entry.resourceID {
                try await modelWriter.loadEntries(of: ExactText(itemID))
                publishModel()
            } else if entry.operation == "mark_seen", let itemID = entry.resourceID {
                guard let item = model.snapshot.items[ExactText(itemID)] else { return false }
                publishModel()
                _ = try repository.retireMessageOpen(entry.id, rejected: !item.acknowledged, context: context)
            }
            return true
        } catch {
            errors.report(ErrorLogReport(concern: .snapshot, connectionRole: .request,
                operation: entry.operation, phase: "reconcile", reason: .api(error),
                initiator: .forFailure(error), retryable: true,
                correlation: .request(nil, operationID: entry.id)))
            return false
        }
    }

    private func missingAcceptedReplyItems() -> Set<ExactText> {
        let snapshot = model.snapshot
        guard let queued = try? repository.queuedChatMessages(context: context) else { return [] }
        return Set(queued.compactMap { message in
            guard case let .acceptedPendingReplay(_, turn) = message.disposition else { return nil }
            let item = message.binding.request.messageID
            guard snapshot.items[item] != nil, snapshot.entries[item]?[turn] == nil else { return nil }
            return item
        })
    }

    private func signalAcceptedReplyCheck() {
        lock.withLock { _ = replySignal?.yield(()) }
    }

    private func reconcileAcceptedRepliesWhileForeground(_ signals: AsyncStream<Void>) async {
        for await _ in signals {
            var attempt = 0
            while !Task.isCancelled {
                let items = missingAcceptedReplyItems().subtracting(lock.withLock { pausedReplyChecks })
                guard !items.isEmpty else { break }
                for item in items { await checkAcceptedReply(itemID: item, userInitiated: false) }
                guard !missingAcceptedReplyItems().subtracting(lock.withLock { pausedReplyChecks }).isEmpty else { break }
                attempt += 1
                do { try await replyWaitBeforeRetry(attempt) } catch { return }
            }
        }
    }

    public func checkAcceptedReply(itemID: ExactText, userInitiated: Bool = true) async {
        guard !Task.isCancelled, missingAcceptedReplyItems().contains(itemID),
              lock.withLock({
                  guard userInitiated || !pausedReplyChecks.contains(itemID) else { return false }
                  return checkingReplyItems.insert(itemID).inserted
              }) else { return }
        defer { lock.withLock { _ = checkingReplyItems.remove(itemID) } }
        do {
            try await modelWriter.loadEntries(of: itemID)
            lock.withLock { _ = pausedReplyChecks.remove(itemID) }
            publishModel()
        } catch where Task.isCancelled || error is CancellationError {
            return
        } catch {
            let api = error as? APIError
            let waitsForRetry = api?.token == .internalError
            if waitsForRetry { lock.withLock { _ = pausedReplyChecks.insert(itemID) } }
            errors.report(ErrorLogReport(concern: .snapshot, connectionRole: .request,
                operation: "confirm_reply", phase: "entries", reason: .api(error),
                initiator: .forFailure(error), retryable: !waitsForRetry,
                correlation: ErrorLogCorrelation(requestID: api?.requestID, resourceID: itemID.rawValue),
                httpStatus: api?.status))
        }
    }

    private func recordReply(_ entry: OutboxEntry, disposition: ConversationDraft.Disposition) {
        guard entry.operation == "reply" else { return }
        do {
            guard let message = try repository.queuedChatMessages(context: context)
                .first(where: { $0.operationID == entry.id }) else { return }
            try repository.recordQueuedChatMessage(entry.id, in: message.binding.request,
                                                   disposition: disposition, context: context)
        } catch {
            errors.report(ErrorLogReport(concern: .actions, connectionRole: .request,
                operation: "reply", phase: "overlay", reason: .from(error: error),
                initiator: .unknown, retryable: true))
        }
    }

    public func signalQueuedReplies() {
        lock.withLock { queuedReplySignal?.yield(()) }
    }

    /// A saved intent is enough to wake delivery. A deliberate Retry may
    /// also re-arm an already frozen, refused outbox write.
    public func queuedReplyWasSaved(_ message: ConversationDraft) async throws {
        await publishQueuedUploadCancellation()
        // A deliberate retry re-arms this message's staging only. Confirmed
        // upload handles stay in the journal and are reused by prepare().
        if let operation = message.operationID {
            lock.withLock { _ = pausedReplyUploads.remove(operation) }
        }
        if case let .outcomeUnknown(operation) = message.disposition {
            await outbox.resumeSending()
            await outbox.retryInternalErrors(operation: "reply", id: operation)
        } else if let operation = message.operationID,
           let prior = await outbox.failedWrites.first(where: { $0.id == operation }) {
            try await outbox.submit(target: prior.target, operation: prior.operation, write: prior.write,
                                    idempotencyKey: operation)
        }
        signalQueuedReplies()
    }

    public func queuedReplyWasEdited(_ operation: UUID) async {
        await outbox.discardFailed(operation)
        signalQueuedReplies()
    }

    public func cancelQueuedAttachmentReply(_ operation: UUID, request: RequestKey, messageFilesEnabled: Bool = false) async throws {
        guard let replyUploads, request.accountScope == context.identity.personID else {
            throw ConversationError.missingRequest
        }
        try await replyUploads.cancelBeforeHandOff(operation) { [repository, context] in
            try repository.editQueuedChatMessage(operation, in: request, allowUnsentAttachment: true, messageFilesEnabled: messageFilesEnabled, context: context)
        }
        signalQueuedReplies()
    }

    /// Read every queued image operation independently of the per-item send
    /// worker, which may be waiting for rules or an earlier POST response.
    private func publishQueuedUploadCancellation() async {
        guard let replyUploads else { return }
        do {
            for message in try repository.queuedChatMessages(context: context) where !message.files.isEmpty {
                guard let operation = message.operationID else { continue }
                await replyUploads.publishCancellation(operation) { [repository, context, onPublished] allowed in
                    do {
                        try repository.recordQueuedUploadCancellation(operation, in: message.binding.request,
                            allowed: allowed, context: context)
                        onPublished()
                    } catch {
                        // The account or saved intent may have departed.
                    }
                }
            }
        } catch { reportReplyRecovery(error) }
    }

    private func sendQueuedRepliesWhileForeground(_ signals: AsyncStream<Void>) async {
        let (cleanup, cleanupSignal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        await withTaskGroup(of: Void.self) { group in
            var items: [ExactText: AsyncStream<Void>.Continuation] = [:]
            group.addTask {
                await self.retryOnReplySignals(cleanup) { await self.discardAbandonedReplyUploads() }
            }
            for await _ in signals {
                await self.publishQueuedUploadCancellation()
                await self.recoverSavedItemActions()
                do {
                    let queued = try repository.queuedChatMessages(context: context)
                    for item in Set(queued.map { $0.binding.request.messageID }) {
                        if let signal = items[item] {
                            signal.yield(())
                            continue
                        }
                        let (work, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
                        items[item] = signal
                        signal.yield(())
                        group.addTask {
                            await self.retryOnReplySignals(work) {
                                let retry = await self.recoverQueuedReplies(for: item)
                                cleanupSignal.yield(())
                                return retry
                            }
                        }
                    }
                } catch {
                    reportReplyRecovery(error)
                }
                cleanupSignal.yield(())
            }
            for signal in items.values { signal.finish() }
            cleanupSignal.finish()
            group.cancelAll()
        }
    }

    private func retryOnReplySignals(_ signals: AsyncStream<Void>,
                                     retryWork: () async -> Bool) async {
        for await _ in signals {
            var attempt = 0
            while !Task.isCancelled, await retryWork() {
                attempt += 1
                do { try await replyWaitBeforeRetry(attempt) } catch { return }
            }
        }
    }

    private func recoverQueuedReplies(for item: ExactText) async -> Bool {
        do {
            let messages = try repository.queuedChatMessages(context: context)
                .filter { $0.binding.request.messageID == item }
                .sorted { ($0.submittedAt ?? .distantPast) < ($1.submittedAt ?? .distantPast) }
            for message in messages {
                try Task.checkCancellation()
                guard let operation = message.operationID else { continue }
                switch message.disposition {
                case .submitting, .outcomeUnknown:
                    if lock.withLock({ pausedReplyUploads.contains(operation) }) { return false }
                    if !message.files.isEmpty, !presentation.hasRules {
                        // Reading /me wakes this item when its rules are available.
                        return false
                    }
                    do {
                        try await submitQueuedReply(message, retryRefused: false)
                    } catch ConversationError.missingRequest {
                        // A local cancellation retired this saved intent.
                    } catch where Task.isCancelled {
                        return false
                    } catch let error as APIError where error.token == .internalError {
                        lock.withLock { _ = pausedReplyUploads.insert(operation) }
                        reportUpload(error, operation: "stage_reply_upload", item: item, retryable: false)
                        return false
                    } catch {
                        let quota = (error as? APIError)?.token == .storageQuotaExceeded
                        if quota { onStorageQuota(item, (error as? APIError)?.storageBillingURL) }
                        let permanent = quota || error is ConversationError || error is QueuedReplyError ||
                            (error as? APIError)?.isPermanent == true
                        reportUpload(error, operation: "stage_reply_upload", item: item, retryable: !permanent)
                        if permanent {
                            let reason: String
                            if case .retainedAttachmentUnavailable? = error as? ConversationError {
                                reason = "attachment_unavailable"
                            } else if case .uploadCapExceeded? = error as? ConversationError {
                                reason = APIErrorToken.payloadTooLarge.rawValue
                            } else {
                                reason = (error as? APIError)?.token.rawValue ?? "attachment_failed"
                            }
                            try repository.recordQueuedChatMessage(operation, in: message.binding.request,
                                disposition: .rejected(ExactText(reason)), context: context)
                        } else {
                            return true
                        }
                    }
                    #if DEBUG
                    if ProcessInfo.processInfo.arguments.contains("--harklight-test-real-sign-in"),
                       ProcessInfo.processInfo.environment["HARKLIGHT_TEST_HOLD_FIRST_UPLOAD"] == "1" {
                        // Observe this exact worker only after preparation/handoff
                        // returned. A retired operation must own neither durable
                        // queued intent nor pending/failed outbox work.
                        let queued = try repository.queuedChatMessages(context: context)
                        let writes = await (outbox.pending + outbox.failedWrites)
                        let retired = !queued.contains { $0.operationID == operation } &&
                            !writes.contains { $0.id == operation }
                        NotificationCenter.default.post(
                            name: Notification.Name("HarklightTestQueuedReplyAttemptCompleted"),
                            object: operation.uuidString.lowercased() + (retired ? "|retired" : "|retained"))
                    }
                    #endif
                case .saved, .acceptedPendingReplay, .rejected:
                    continue
                }
            }
            return false
        } catch is CancellationError {
            return false
        } catch {
            reportReplyRecovery(error)
            return true
        }
    }

    private func discardAbandonedReplyUploads() async -> Bool {
        guard let replyUploads else { return false }
        let active = await outbox.pending.map(\.id)
        // A refused answer keeps its uploads while it can still be retried:
        // Retry resends its saved body, which names them.
        let refusedAnswers = await Dictionary(outbox.failedWrites.compactMap { entry in
            entry.answerIntentID.map { (entry.id, $0) }
        }, uniquingKeysWith: { first, _ in first })
        let failures = await replyUploads.discardAbandoned(keeping: Set(active)) { [repository, context] operation in
            try repository.queuedChatMessages(context: context).contains {
                $0.operationID == operation
            } || repository.inboxOperationInventory(context: context).contains {
                // An answer's files wait for its hand-off the same way.
                $0.operationID == operation && Self.canHandOffAnswer($0)
            } || refusedAnswers[operation].map {
                try repository.lookupIntent($0, context: context)?.operationID == operation
            } == true
        }
        for failure in failures {
            reportUpload(failure.error, operation: "discard_reply_upload", item: failure.item,
                         retryable: failure.retryable)
        }
        return failures.contains(where: \.retryable)
    }

    private func reportReplyRecovery(_ error: any Error) {
        errors.report(ErrorLogReport(concern: .actions, connectionRole: .request,
            operation: "reply", phase: "restore", reason: .from(error: error),
            initiator: .unknown, retryable: true))
    }

    private func reportUpload(_ error: any Error, operation: String, item: ExactText, retryable: Bool) {
        let api = error as? APIError
        let reason: ErrorLogReason = (error as? ConversationError) == .retainedAttachmentUnavailable
            ? .app("attachment_unavailable") : .api(error)
        errors.report(ErrorLogReport(concern: .actions, connectionRole: .request,
            operation: operation, phase: "reply_files", reason: reason,
            initiator: .forFailure(error), retryable: retryable,
            correlation: ErrorLogCorrelation(requestID: api?.requestID, resourceID: item.rawValue),
            httpStatus: api?.status))
    }

    private func finishReplyUploads(_ operation: UUID) async {
        do {
            try await replyUploads?.accepted(operation)
        } catch {
            errors.report(ErrorLogReport(concern: .actions, connectionRole: .request,
                operation: "finish_reply_upload", phase: "save", reason: .from(error: error),
                initiator: .unknown, retryable: true))
        }
    }

    public enum QueuedReplyError: Error { case attachmentsUnavailable }

    public func submitQueuedReply(_ message: ConversationDraft, retryRefused: Bool = true) async throws {
        guard let operation = message.operationID,
              message.binding.request.accountScope == context.identity.personID else { return }
        let cancellation: @Sendable (Bool) -> Void = { [repository, context, onPublished] allowed in
            do {
                try repository.recordQueuedUploadCancellation(operation, in: message.binding.request,
                    allowed: allowed, context: context)
                onPublished()
            } catch {
                // A retired profile or cancelled operation no longer owns this UI.
            }
        }
        if !message.files.isEmpty, let replyUploads {
            await replyUploads.publishCancellation(operation, report: cancellation)
        }
        let itemID = message.binding.request.messageID
        // Work that has never been sent confirms, from a fresh read of the
        // item, that it takes Chat, including work restored into the outbox
        // before a relaunch. A write already sent once keeps its same-key
        // resend so the server can reconcile it.
        let saved = await (outbox.pending + outbox.failedWrites).first { $0.id == operation }
        if saved.map(Self.isReconciling) != true {
            switch try await confirmChatEligibility(itemID) {
            case .accepts: break
            case .refuses: throw ConversationError.closed
            // Not a refusal: keep the message queued and try again later.
            case .unknown: throw ChatEligibilityUnconfirmed()
            }
            // The outbox may have confirmed the same item and sent the staged
            // entry while this read was in flight. Submitting again would send
            // a second write under the same key, so leave it to the outbox.
            if saved != nil, await !(outbox.pending + outbox.failedWrites).contains(where: { $0.id == operation }) {
                return
            }
        }
        let progress: @Sendable (ExactText, ConversationFileUploadState) -> Void = { [repository, context, onPublished] file, state in
            do {
                try repository.recordQueuedFileUpload(operation, in: message.binding.request,
                    file: file, state: state, context: context)
                onPublished()
            } catch {
                // A retired profile or locally cancelled message cannot receive
                // this operation's late upload activity.
            }
        }
        let handles: [UploadHandle]
        if message.files.isEmpty {
            handles = []
        } else {
            let pending = await outbox.pending
            let failed = await outbox.failedWrites
            if let saved = (pending + failed).first(where: { $0.id == operation }) {
                cancellation(false)
                if retryRefused, usesDeviceSessions, let replyUploads,
                   saved.failure?.status == 400,
                   saved.failure?.token == APIErrorToken.invalidField.rawValue,
                   saved.failure?.field == "file_ids", let frozen = ActionOutbox.replyBody(saved.write) {
                    let stillQueued: @Sendable () throws -> Bool = { [repository, context] in
                        try repository.queuedChatMessages(context: context).contains { $0.operationID == operation }
                    }
                    try await replyUploads.replaceRejectedHandles(operation, handles: frozen.files)
                    let refreshed = try await replyUploads.prepare(message, operation: operation,
                        cap: presentation.uploadCap, stillQueued: stillQueued, progress: progress, cancellation: cancellation)
                    guard try await replyUploads.handOff(operation, stillQueued: stillQueued, cancellation: cancellation) else { return }
                    let replacement = ClientAPIWrites.reply(itemID: message.binding.request.messageID,
                                                          text: ExactText(frozen.text), fileIDs: refreshed)
                    try await outbox.replaceRejectedReplyFiles(operation, with: replacement.write)
                    return
                }
                try await outbox.submit(target: saved.target, operation: saved.operation, write: saved.write,
                                        idempotencyKey: operation, retryRefused: retryRefused)
                return
            }
            guard let replyUploads else { throw QueuedReplyError.attachmentsUnavailable }
            let stillQueued: @Sendable () throws -> Bool = { [repository, context] in
                try repository.queuedChatMessages(context: context).contains {
                    $0.operationID == operation
                }
            }
            handles = try await replyUploads.prepare(message, operation: operation, cap: presentation.uploadCap,
                                                      stillQueued: stillQueued, progress: progress, cancellation: cancellation)
            try Task.checkCancellation()
            guard try await replyUploads.handOff(operation, stillQueued: stillQueued, cancellation: cancellation) else { return }
        }
        let reply = ClientAPIWrites.reply(itemID: message.binding.request.messageID, text: message.text, fileIDs: handles)
        try await outbox.submit(target: reply.target, operation: reply.operation, write: reply.write,
                                idempotencyKey: operation, retryRefused: retryRefused)
    }

    private var priorityLevelsEditingEnabled: Bool {
        lock.withLock { priorityLevelsEnabledFromServer }
    }

    public var priorityLevelsCanSave: Bool {
        lock.withLock { currentPriorityLevelsETag() != nil }
    }

    /// Caller holds the connection lock.
    private func currentPriorityLevelsETag() -> String? {
        guard priorityLevelsEnabledFromServer, model.snapshot.settings?.priorityLevels != nil else { return nil }
        return currentSettingsETag()
    }

    /// Caller holds the connection lock.
    private func currentSettingsETag() -> String? {
        let position = model.settingsPosition
        guard let tag = settingsETag,
              tag.generation == position.generation, tag.revision == position.revision else { return nil }
        return tag.value
    }

    public var priorityLevelsEditorWasOpened: Bool {
        (try? repository.snapshot(context: context).priorityLevels.editorWasOpened) == true
    }

    public func refreshPriorityLevels(userInitiated: Bool = false) async {
        guard priorityLevelsEditingEnabled else { return }
        await refreshSettings(userInitiated: userInitiated)
    }

    public func refreshSettings(userInitiated: Bool = false) async {
        guard !Task.isCancelled else { return }
        let readID = UUID()
        let generation = model.syncPosition.generation
        guard lock.withLock({
            guard userInitiated || !pausedPriorityLevelsRead else { return false }
            settingsReadID = readID
            return true
        }) else { return }
        var response: APIResponse?
        do {
            let read = try await transport.send(.get("/v2/settings"))
            response = read
            try Task.checkCancellation()
            let result = try APIWriteResult(json: JSONValue.parse(read.body))
            guard let tag = read.etag, !tag.isEmpty, let settings = result.settings else {
                throw ClientAPIModelError.invalid("settings")
            }
            let current = try lock.withLock { () throws -> Bool in
                guard settingsReadID == readID else { return false }
                try model.apply(result, generation: generation)
                let position = model.settingsPosition
                guard position.generation == generation, position.revision == settings.rev else { return false }
                if priorityLevelsEnabledFromServer, let levels = settings.priorityLevels {
                    try repository.recordPriorityLevelsRead(levels, context: context)
                }
                settingsETag = (tag, settings.rev, generation)
                pausedPriorityLevelsRead = false
                return true
            }
            if current {
                resolveSettingsReadFailures()
                onPriorityLevelsChanged()
            }
        } catch is CancellationError {
            return
        } catch is ServerModelV2Store.SupersededGeneration {
            return
        } catch {
            let api = error as? APIError
            if let api, (api.status == 404 && api.token == .notFound) ||
                (api.status == 400 && api.token == .unsupported) {
                let current = lock.withLock {
                    guard settingsReadID == readID else { return false }
                    settingsETag = nil
                    pausedPriorityLevelsRead = false
                    return true
                }
                if current {
                    // Older Servers may omit this optional resource. Keep any
                    // saved choices read-only and retire obsolete read warnings.
                    resolveSettingsReadFailures()
                    onPriorityLevelsChanged()
                }
                return
            }
            if api?.token == .internalError {
                lock.withLock {
                    if settingsReadID == readID { pausedPriorityLevelsRead = true }
                }
            }
            let operation = priorityLevelsEditingEnabled ? "priority_levels" : "settings"
            errors.report(ErrorLogReport(concern: .snapshot, connectionRole: .request,
                operation: operation, phase: "read", reason: .api(error),
                initiator: .forFailure(error), retryable: api?.token != .internalError,
                correlation: .request(api?.requestID ?? response?.requestID),
                httpStatus: api?.status ?? response?.status))
            if operation == "settings" {
                // The revalidated failure is now visible with its correct label
                // and retry route. Keep the old record as superseded history.
                errors.resolve(concern: .snapshot, operation: "priority_levels", resolvedBy: "reclassified_settings") {
                    $0.phase == "read"
                }
            }
        }
    }

    private func resolveSettingsReadFailures() {
        for operation in ["priority_levels", "settings"] {
            errors.resolve(concern: .snapshot, operation: operation, resolvedBy: nil) { $0.phase == "read" }
        }
    }

    public struct AlertsState: Sendable {
        public let confirmed: APIAlerts
        public let canSave: Bool
        public let isSaving: Bool
        public let hasFailure: Bool
        public let refusedWriteID: UUID?
        public let hasUnconfirmedWrite: Bool

        public init(confirmed: APIAlerts, canSave: Bool, isSaving: Bool, hasFailure: Bool,
                    refusedWriteID: UUID? = nil, hasUnconfirmedWrite: Bool = false) {
            self.confirmed = confirmed
            self.canSave = canSave
            self.isSaving = isSaving
            self.hasFailure = hasFailure
            self.refusedWriteID = refusedWriteID
            self.hasUnconfirmedWrite = hasUnconfirmedWrite
        }
    }

    public func alertsState() async -> AlertsState? {
        let pending = await outbox.pending.filter { $0.operation == "alerts" }
        let refused = await outbox.failedWrites.first { $0.operation == "alerts" }?.id
        let unconfirmed = pending.contains { $0.waitsForInternalErrorRetry == true }
        return lock.withLock {
            guard let confirmed = model.snapshot.settings?.alerts else { return nil }
            return AlertsState(confirmed: confirmed, canSave: currentSettingsETag() != nil,
                               isSaving: startingAlertsSave || pending.contains { $0.waitsForInternalErrorRetry != true },
                               hasFailure: refused != nil || unconfirmed,
                               refusedWriteID: refused, hasUnconfirmedWrite: unconfirmed)
        }
    }

    public func acknowledgeAlertsRefusal(_ id: UUID) async {
        guard await outbox.failedWrites.contains(where: { $0.id == id && $0.operation == "alerts" }) else { return }
        await outbox.discardFailed(id)
    }

    public func saveAlerts(_ value: APIAlerts) async throws {
        let tag = try lock.withLock {
            guard !startingAlertsSave, model.snapshot.settings?.alerts != nil,
                  let tag = currentSettingsETag() else {
                throw ClientAPIModelError.invalid("settings.alerts")
            }
            startingAlertsSave = true
            return tag
        }
        defer {
            lock.withLock { startingAlertsSave = false }
            onPriorityLevelsChanged()
        }
        let write = ClientAPIWrites.alerts(value, ifMatch: tag)
        let pending = await outbox.pending.first { $0.operation == "alerts" }
        if let pending {
            guard pending.waitsForInternalErrorRetry == true else { return }
            if pending.write.body == write.write.body {
                await outbox.retryInternalErrors(id: pending.id)
                return
            }
        }
        let failures = await outbox.failedWrites.filter { $0.operation == "alerts" }
        try await outbox.submit(target: write.target, operation: write.operation, write: write.write,
                                replacingPausedWrite: pending?.id)
        for failure in failures { await outbox.discardFailed(failure.id) }
    }

    public func savePriorityLevels(_ levels: [PriorityLevel]) async throws {
        let operation = try lock.withLock {
            guard let tag = currentPriorityLevelsETag() else {
                throw ClientAPIModelError.invalid("settings.etag")
            }
            return try repository.beginPriorityLevelsSave(levels, context: context, ifMatch: tag)
        }
        onPriorityLevelsChanged()
        try await submitPriorityLevels(operation)
    }

    private func submitPriorityLevels(_ operation: PendingPriorityLevelsSave) async throws {
        guard let write = ClientAPIWrites.priorityLevels(operation) else { return }
        try await outbox.submit(target: write.target, operation: write.operation,
            write: write.write, idempotencyKey: operation.operationID, retryRefused: false)
    }

    private func recoverPendingPriorityLevels() async {
        do {
            guard let operation = try repository.snapshot(context: context).priorityLevels.pendingSave else { return }
            guard operation.ifMatch != nil else {
                if try repository.rejectPriorityLevelsSave(operation.operationID, reason: "unconfirmed", context: context) {
                    onPriorityLevelsChanged()
                }
                return
            }
            let refused = await outbox.failedWrites.first(where: { $0.id == operation.operationID })
            if let failure = refused?.failure {
                if try repository.rejectPriorityLevelsSave(operation.operationID, reason: failure.token, context: context) {
                    await outbox.discardFailed(operation.operationID)
                    onPriorityLevelsChanged()
                }
                if failure.status == 412 { await refreshPriorityLevels() }
                return
            }
            try await submitPriorityLevels(operation)
        } catch {
            reportPriorityLevelsPersistence(error, phase: "restore")
        }
    }

    private func invalidateSettingsETag() {
        lock.withLock {
            settingsETag = nil
            settingsReadID = nil
        }
    }

    private func rejectPriorityLevels(_ entry: OutboxEntry, error: APIError) async {
        if error.status == 412 { invalidateSettingsETag() }
        do {
            if try repository.rejectPriorityLevelsSave(entry.id, reason: error.token.rawValue, context: context) {
                await outbox.discardFailed(entry.id)
            }
        } catch {
            reportPriorityLevelsPersistence(error, phase: "reject")
        }
        onPriorityLevelsChanged()
        if error.status == 412 { await refreshPriorityLevels() }
    }

    private func confirmPriorityLevels(_ entry: OutboxEntry, settings: APISettings?) async {
        invalidateSettingsETag()
        do {
            guard let levels = settings?.priorityLevels,
                  try repository.confirmPriorityLevelsSave(entry.id, levels: levels, context: context) else {
                throw ClientAPIModelError.invalid("settings.priority_levels")
            }
        } catch {
            reportPriorityLevelsPersistence(error, phase: "confirm")
        }
        onPriorityLevelsChanged()
        await refreshPriorityLevels()
    }

    private func reportPriorityLevelsPersistence(_ error: any Error, phase: String) {
        errors.report(ErrorLogReport(concern: .actions, connectionRole: .request,
            operation: "priority_levels", phase: phase, reason: .api(error),
            initiator: .unknown, retryable: true))
    }

    public func resolveSupersedesTarget(_ originalID: ExactText, relativeTo replacement: RequestKey) async throws -> RequestKey? {
        let generation = model.syncPosition.generation
        guard replacement.accountScope == context.identity.personID,
              let source = model.snapshot.items[replacement.messageID], source.shared == nil,
              source.sender == replacement.senderID,
              source.message.uniqueValue(named: "supersedes")?.arrayValues?.contains(.string(originalID)) == true
        else { throw ClientConnectionError.inactive }
        let response: APIResponse
        do {
            response = try await transport.send(.get("/v2/search", query: [
                "sender": source.sender.rawValue, "message_id": originalID.rawValue, "limit": "1"
            ]))
        } catch let error as APIError where error.status == 404 && error.token == .notFound && error.isAccountSearch {
            return nil
        }
        let body = try JSONValue.parse(response.body)
        guard response.status == 200, response.isAccountSearch,
              let items = body.uniqueValue(named: "items")?.arrayValues, items.count == 1,
              let revision = body.uniqueValue(named: "rev") else { throw FeedDecodingError.invalidBatch }
        let result = try APIWriteResult(json: .object([JSONMember("rev", revision), JSONMember("item", items[0])]))
        guard let item = result.item, item.shared == nil, item.sender == source.sender,
              item.itemID != source.itemID,
              item.message.uniqueValue(named: "message_id")?.stringValue == originalID
        else { throw FeedDecodingError.invalidBatch }
        try Task.checkCancellation()
        try model.apply(result, generation: generation)
        publishModel()
        return ServerModelV2Projection.key(for: item.itemID, sender: item.sender, identity: context.identity)
    }

    public func messageRevision(itemID: ExactText, revision: UInt64) async throws -> APIRevision {
        let item = ClientAPIWrites.component(itemID)
        let response = try await transport.send(.get("/v2/items/\(item)/revisions/\(revision)"))
        let document = try APIRevision(json: JSONValue.parse(response.body))
        guard document.requestRevision == revision else { throw ClientAPIModelError.invalid("revision.request_revision") }
        return document
    }

    public func resolveShowItem(itemID: ExactText) async throws -> APIItem? {
        // A held Show can outlive its item. Check the active account even
        // when a cached copy exists.
        if model.snapshot.items[itemID]?.shared != nil { return nil }
        let item = try await fetchCurrentItem(itemID)
        return item?.shared == nil ? item : nil
    }

    private func fetchCurrentItem(_ itemID: ExactText) async throws -> APIItem? {
        let generation = model.syncPosition.generation
        let path = "/v2/items/" + ServerModelSyncWriter.pathSegment(itemID)
        let response = try await transport.send(.get(path))
        let result = try APIWriteResult(json: JSONValue.parse(response.body))
        guard result.item?.itemID == itemID else { throw FeedDecodingError.invalidBatch }
        try model.apply(result, generation: generation)
        publishModel()
        return model.snapshot.items[itemID]
    }

    /// Queue before sending; unknown outcomes retain this frozen revision and key.
    public func dismissProgress(itemID: ExactText, requestRevision: UInt64) async throws {
        guard presentation.progressDismissalEnabled, access.state == .available else { return }
        let write = try ClientAPIWrites.dismiss(itemID: itemID, requestRevision: requestRevision)
        _ = try await outbox.submit(target: write.target, operation: write.operation, write: write.write,
                                    coalescingUnresolvedWrite: true)
    }

    /// True when this client and the Server speak a version with Seen
    /// (viewed) split from Acknowledged (the checkmark).
    public var seenAcknowledgedSplit: Bool { presentation.seenAcknowledgedSplit }
    public var supportsViewedSeen: Bool { presentation.viewedSeenEnabled }
    public var supportsMarkUnseen: Bool { supportsViewedSeen && presentation.markUnseenEnabled }

    /// Writes person Seen for an exact revision and applies the returned item.
    /// An unsupported action, unavailable account or shared item sends no write.
    /// A moved revision answers `stale`.
    public func markViewed(itemID: ExactText, requestRevision: UInt64, seen: Bool = true) async throws -> ViewedOutcome? {
        guard supportsViewedSeen, seen || supportsMarkUnseen, access.state == .available,
              model.snapshot.items[itemID]?.shared == nil else { return nil }
        let generation = model.syncPosition.generation
        let response: APIResponse
        do {
            response = try await transport.send(ClientAPIWrites.viewed(itemID: itemID, requestRevision: requestRevision,
                                                                         seen: seen))
        } catch let error as APIError where error.token == .staleRequest {
            // Refresh the row without replaying the gesture against a newer revision.
            _ = try? await fetchCurrentItem(itemID)
            return .stale
        } catch let error as APIError where error.token == .unsupported {
            return .ineligible
        }
        let result = try APIWriteResult(json: JSONValue.parse(response.body))
        if result.item?.itemID == itemID {
            try model.apply(result, generation: generation)
            publishModel()
        }
        return seen ? .seen : .unseen
    }

    public var supportsImportanceFeedback: Bool { presentation.importanceFeedbackEnabled }

    /// Marks or unmarks an exact revision and applies the returned item, which
    /// carries its new place. False when the message moved on to a newer
    /// revision: the row is refreshed and the tap is not replayed against it.
    public func setImportanceMark(_ mark: ImportanceMark?, itemID: ExactText, requestRevision: UInt64,
                                  context: MessageOpenContext) async throws -> Bool {
        guard supportsImportanceFeedback, access.state == .available else { return false }
        let generation = model.syncPosition.generation
        let response: APIResponse
        do {
            response = try await transport.send(ClientAPIWrites.importanceMark(
                itemID: itemID, requestRevision: requestRevision, mark: mark, context: context))
        } catch let error as APIError where error.token == .staleRequest {
            _ = try? await fetchCurrentItem(itemID)
            return false
        }
        let result = try APIWriteResult(json: JSONValue.parse(response.body))
        guard result.item?.itemID == itemID else { throw FeedDecodingError.invalidBatch }
        try model.apply(result, generation: generation)
        publishModel()
        return true
    }

    /// Records that the person opened the message. Changes nothing here.
    public func reportOpened(itemID: ExactText, requestRevision: UInt64, context: MessageOpenContext) async throws {
        guard supportsImportanceFeedback, access.state == .available else { return }
        _ = try await transport.send(ClientAPIWrites.opened(itemID: itemID, requestRevision: requestRevision,
                                                            context: context))
    }

    /// Seen (viewed) for a displayed snapshot in one request, with one
    /// result per row sent, in order. Shared items are left out. The items
    /// themselves arrive through the feed.
    public func markViewed(_ items: [(itemID: ExactText, requestRevision: UInt64)]) async throws -> [ViewedResult] {
        guard supportsViewedSeen, access.state == .available else { return [] }
        let snapshot = model.snapshot
        let rows = items.filter { snapshot.items[$0.itemID]?.shared == nil }
        guard !rows.isEmpty else { return [] }
        let response = try await transport.send(ClientAPIWrites.viewed(rows))
        guard let results = try JSONValue.parse(response.body).uniqueValue(named: "results")?.arrayValues else {
            throw ClientAPIModelError.invalid("results")
        }
        return rows.enumerated().map { index, row in
            let answer = index < results.count ? results[index] : nil
            let outcome = answer?.uniqueValue(named: "item_id")?.stringValue == row.itemID
                ? answer?.uniqueValue(named: "outcome")?.stringValue.flatMap { ViewedOutcome(rawValue: $0.rawValue) }
                : nil
            return ViewedResult(itemID: row.itemID, requestRevision: row.requestRevision,
                                outcome: outcome ?? .retryable)
        }
    }

    public func loadEntriesIfNeeded(itemID: ExactText) async throws {
        guard let item = model.snapshot.items[itemID] else { return }
        if item.chat.available == nil { _ = try? await fetchCurrentItem(itemID) }
        guard !model.snapshot.loadedEntryItems.contains(itemID) else { return }
        do {
            try await modelWriter.loadEntries(of: itemID) { [weak self] in
                self?.publishModel()
            }
            errors.resolve(concern: .snapshot, operation: "load_entries")
            publishModel()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let api = error as? APIError
            let reason: ErrorLogReason = error is ServerModelV2Store.SupersededGeneration
                ? .app("snapshot_superseded") : .api(error)
            errors.report(ErrorLogReport(concern: .snapshot, connectionRole: .request,
                operation: "load_entries", phase: "read", reason: reason,
                initiator: api?.token == .internalError ? .serverClosed : .unknown,
                retryable: api?.token != .internalError,
                correlation: ErrorLogCorrelation(requestID: api?.requestID, resourceID: itemID.rawValue),
                httpStatus: api?.status))
            throw error
        }
    }

    public func retryInternalError(_ record: ErrorLogRecord) async throws {
        switch (record.concern, record.operation) {
        case (.snapshot, "me"):
            try await refreshMe(userInitiated: true)
        case (.snapshot, "confirm_reply"):
            if let resource = record.correlation.resourceID {
                await checkAcceptedReply(itemID: ExactText(resource))
            }
        case (.snapshot, "load_entries"):
            if let resource = record.correlation.resourceID {
                try await loadEntriesIfNeeded(itemID: ExactText(resource))
            }
        case (.snapshot, "priority_levels"):
            // Also handles warnings persisted by an older app while editing
            // was off: they came from the shared Settings/alerts endpoint.
            await refreshSettings(userInitiated: true)
        case (.snapshot, "settings"):
            await refreshSettings(userInitiated: true)
        case (.actions, "stage_reply_upload"):
            lock.withLock { pausedReplyUploads.removeAll() }
            signalQueuedReplies()
        case (.actions, "discard_reply_upload"):
            await replyUploads?.retryInternalErrors()
            _ = await discardAbandonedReplyUploads()
        case (.actions, ActionOutbox.outcomeSaveOperation):
            await outbox.retryOutcomeSave(force: true)
        case (.actions, _):
            await outbox.resumeSending()
            await outbox.retryInternalErrors(operation: record.operation, id: record.correlation.clientOperationID)
        case (.sync, _):
            try await catchUp(userInitiated: true)
        default:
            break
        }
    }

    /// Publishes the model into the repository when it holds a full
    /// baseline and the answer-screen rules are known.
    private func hasAcceptedRepliesAwaitingEntries() -> Bool {
        guard let messages = try? repository.queuedChatMessages(context: context) else { return true }
        return messages.contains {
            if case .acceptedPendingReplay = $0.disposition { return true }
            return false
        }
    }

    public func publishModel() {
        publishModel(allowUnbaselined: false)
    }

    private func publishModel(allowUnbaselined: Bool, onlyIfPending: Bool = false) {
        lock.withLock {
            guard !onlyIfPending || repositoryPublicationPending else { return }
            if settingsETag != nil, currentSettingsETag() == nil {
                settingsETag = nil
                settingsSignal?.yield(())
            }
            guard (allowUnbaselined || model.heldCursor != nil), presentation.hasRules,
                  let cached = try? presentation.cachedState(model.snapshot, identity: context.identity) else { return }
            do {
                let awaitingEntries = hasAcceptedRepliesAwaitingEntries()
                try repository.restoreCachedServerState(cached, context: context, mergePriorityLevels: true)
                repositoryPublicationPending = false
                errors.resolve(concern: .snapshot, operation: "publish")
                if awaitingEntries, !hasAcceptedRepliesAwaitingEntries() {
                    errors.resolve(concern: .snapshot, operation: "confirm_reply")
                }
            } catch {
                repositoryPublicationPending = true
                errors.report(ErrorLogReport(concern: .snapshot, connectionRole: .request, operation: "publish",
                    phase: "restore", reason: Self.restoreFailure(error), initiator: .unknown, retryable: true))
                return
            }
        }
        onPublished()
        signalAcceptedReplyCheck()
    }
}

extension ClientAPIv2Connection {
    /// These records have already committed in the repository. Their saved
    /// IDs become the idempotency keys of the corresponding v2 writes.
    public func sendSavedContentOpens() async {
        do {
            for pending in try repository.snapshot(context: context).pendingMessageOpens {
                let itemID = pending.requestKey.messageID
                let shared = model.snapshot.items[itemID]?.shared != nil
                let write = ClientAPIWrites.acknowledge(itemID: itemID,
                    requestRevision: shared ? pending.requestRevision : nil,
                    seenAcknowledgedSplit: seenAcknowledgedSplit)
                await handOffItemAction(write.operation, operationID: pending.id) {
                    try await outbox.submit(target: write.target, operation: write.operation, write: write.write,
                                            idempotencyKey: pending.id, retryRefused: false) { [repository, context] in
                        try repository.hasPendingMessageOpen(pending.id, context: context)
                    }
                }
            }
        } catch { reportItemAction(error, operation: "mark_seen", phase: "recover") }
    }

    public func sendSavedConversationReads() async {
        do {
            for pending in try repository.savedV2ReadPositions(context: context) {
                guard let entryID = pending.entryID else { continue }
                let write = ClientAPIWrites.readPosition(itemID: pending.request.messageID, entryID: entryID)
                await handOffItemAction(write.operation, operationID: pending.operationID) {
                    try await outbox.submit(target: write.target, operation: write.operation, write: write.write,
                                            idempotencyKey: pending.operationID, retryRefused: false) { [repository, context] in
                        try repository.savedV2ReadPositions(context: context).contains {
                            $0.operationID == pending.operationID
                        }
                    }
                }
            }
        } catch { reportItemAction(error, operation: "read_position", phase: "recover") }
    }

    public func sendSavedAnswer(_ intentID: UUID) async throws {
        let saved = try repository.queueOriginalOperationForUserTap(intentID, context: context)
        try await handOffAnswer(saved, retryRefused: true)
    }

    private func recoverSavedItemActions() async {
        await sendSavedContentOpens()
        await sendSavedConversationReads()
        do {
            for saved in try repository.inboxOperationInventory(context: context) where
                Self.canHandOffAnswer(saved) &&
                model.snapshot.items[saved.requestKey.messageID]?.shared?.canAnswer != false {
                await handOffItemAction("answer", operationID: saved.operationID) {
                    try await handOffAnswer(saved, retryRefused: false)
                }
            }
        } catch { reportItemAction(error, operation: "answer", phase: "recover") }
    }

    private static func canHandOffAnswer(_ saved: Submission) -> Bool {
        switch saved.disposition {
        case .pending, .lost: return true
        default: return false
        }
    }

    /// Stages an answer's files exactly as a Chat reply's: the same journal,
    /// upload keys and receipts. An answer without files stages nothing.
    private func stageAnswerFiles(_ saved: Submission) async throws -> [UploadHandle] {
        guard !saved.attachedFiles.isEmpty else { return [] }
        guard let replyUploads else { throw QueuedReplyError.attachmentsUnavailable }
        let stillQueued: @Sendable () throws -> Bool = { [repository, context] in
            guard let current = try repository.lookupIntent(saved.intentID, context: context),
                  current.operationID == saved.operationID else { return false }
            return Self.canHandOffAnswer(current)
        }
        let handles = try await replyUploads.prepare(item: saved.requestKey.messageID, files: saved.attachedFiles,
                                                     operation: saved.operationID, cap: presentation.uploadCap,
                                                     stillQueued: stillQueued)
        try Task.checkCancellation()
        guard try await replyUploads.handOff(saved.operationID, stillQueued: stillQueued) else {
            throw CancellationError()
        }
        return handles
    }

    private func handOffAnswer(_ saved: Submission, retryRefused: Bool) async throws {
        let write: ClientAPIWrite
        // Read at send time: a Server sends `selections` only when it says so.
        let ui1Selections = presentation.answerScreenRules?.ui1Selections == true
        let fileIDs: [UploadHandle]
        do {
            fileIDs = try await stageAnswerFiles(saved)
        } catch where !Task.isCancelled && Self.isPermanentStagingFailure(error) {
            try await recordAnswerStagingRefusal(error, saved)
            return
        }
        do {
            write = try ClientAPIWrites.answer(saved, ui1Selections: ui1Selections, fileIDs: fileIDs)
        } catch ClientAPIWrites.BuildError.unsupportedAnswer where saved.answerUISchema == nil {
            guard let revision = saved.requestRevision else { throw ClientAPIWrites.BuildError.missingRequestRevision }
            let itemID = saved.requestKey.messageID
            if let held = model.snapshot.items[itemID], held.requestRevision == revision {
                write = try ClientAPIWrites.answer(saved, answerUI: held.message.uniqueValue(named: "answer_ui"),
                                                ui1Selections: ui1Selections, fileIDs: fileIDs)
            } else {
                let item = ClientAPIWrites.component(itemID)
                let response = try await transport.send(.get("/v2/items/\(item)/revisions/\(revision)"))
                let document = try APIRevision(json: JSONValue.parse(response.body))
                guard document.requestRevision == revision else { throw ClientAPIWrites.BuildError.missingRequestRevision }
                write = try ClientAPIWrites.answer(saved, answerUI: document.message.uniqueValue(named: "answer_ui"),
                                                ui1Selections: ui1Selections, fileIDs: fileIDs)
            }
        }
        try Task.checkCancellation()
        try await outbox.submit(target: write.target, operation: write.operation, write: write.write,
                                idempotencyKey: saved.operationID, retryRefused: retryRefused,
                                answerIntentID: saved.intentID) { [repository, context] in
            guard let current = try repository.lookupIntent(saved.intentID, context: context),
                  current.operationID == saved.operationID else { return false }
            return Self.canHandOffAnswer(current)
        }
    }

    /// The refusals Chat also treats as final for a queued reply's files;
    /// anything else may succeed when the connection recovers.
    private static func isPermanentStagingFailure(_ error: any Error) -> Bool {
        if let error = error as? APIError {
            return error.token == .storageQuotaExceeded || (error.token != .internalError && error.isPermanent)
        }
        return error is ConversationError || error is QueuedReplyError
    }

    /// A file the Server will never take fails the answer the same way a
    /// refused answer does, keeping its draft and files for Edit or Retry.
    private func recordAnswerStagingRefusal(_ error: any Error, _ saved: Submission) async throws {
        let item = saved.requestKey.messageID
        let apiError = error as? APIError
        if apiError?.token == .storageQuotaExceeded { onStorageQuota(item, apiError?.storageBillingURL) }
        reportUpload(error, operation: "stage_answer_upload", item: item, retryable: false)
        let cause: String
        if case .retainedAttachmentUnavailable? = error as? ConversationError {
            cause = "attachment_unavailable"
        } else if case .uploadCapExceeded? = error as? ConversationError {
            cause = "too_large"
        } else {
            cause = apiError?.token.rawValue ?? "attachment_failed"
        }
        await onAnswerFailureDiagnostic(NativeClientDiagnosticEvent(
            area: .answer, phase: .originalOperationDelivery, transition: .failed,
            causeCode: NativeDiagnosticCauseCode.serverReason(cause), operationID: saved.operationID))
        try repository.recordAnswerNotDelivered(saved.intentID, operationID: saved.operationID, context: context)
    }

    private func handOffItemAction<T>(_ operation: String, operationID: UUID, _ work: () async throws -> T) async {
        guard !Task.isCancelled else { return }
        do { _ = try await work() }
        catch is CancellationError {}
        catch { reportItemAction(error, operation: operation, phase: "handoff", operationID: operationID) }
    }

    private func settleItemAction(_ entry: OutboxEntry, result: APIWriteResult? = nil, rejection: APIError? = nil) async {
        do {
            switch entry.operation {
            case "mark_seen":
                // Publish the receipt's item before clearing the pending barrier.
                if result != nil { publishModel() }
                _ = try repository.retireMessageOpen(entry.id, rejected: rejection != nil, context: context)
            case "read_position":
                try repository.settleV2ReadPosition(entry.id, accepted: rejection == nil, context: context)
            case "answer":
                guard let intent = entry.answerIntentID else { return }
                if let result {
                    try repository.recordAcceptedOperation(intent, operationID: entry.id,
                                                           terminalSequence: result.position, context: context)
                    await finishReplyUploads(entry.id)
                } else if let rejection {
                    try await recordAnswerRejection(rejection, intent: intent, operationID: entry.id)
                }
            default: return
            }
        } catch {
            reportItemAction(error, operation: entry.operation, phase: "settle", operationID: entry.id)
        }
    }

    private func recordAnswerRejection(_ error: APIError, intent: UUID, operationID: UUID) async throws {
        switch error.token {
        case .notFound:
            try repository.recordAnswerRefusedClosed(intent, operationID: operationID, requestNotFound: true,
                                                     context: context)
            return
        case .alreadyAnswered, .alreadyRetracted:
            let terminal: V2AnswerTerminalRefusal = error.token == .alreadyAnswered ? .alreadyAnswered : .alreadyRetracted
            try repository.recordAnswerRefusedClosed(intent, operationID: operationID, v2Terminal: terminal,
                                                      context: context)
            if error.token == .alreadyAnswered,
               let itemID = try repository.lookupIntent(intent, context: context)?.requestKey.messageID,
               model.snapshot.items[itemID]?.shared != nil {
                _ = try? await fetchCurrentItem(itemID)
            }
            return
        case .alreadyClosed:
            try repository.recordAnswerRefusedClosed(intent, operationID: operationID, context: context)
            return
        case .staleRequest:
            if let saved = try repository.lookupIntent(intent, context: context), let revision = saved.requestRevision {
                let itemID = saved.requestKey.messageID
                var current = model.snapshot.items[itemID]?.requestRevision
                if current ?? 0 <= revision {
                    current = try? await fetchCurrentItem(itemID)?.requestRevision
                }
                if let current, current > revision {
                    try repository.recordAnswerStaleRevision(intent, operationID: operationID, currentRevision: current,
                                                              context: context)
                    return
                }
            }
        default:
            break
        }

        // Record the safe cause before the repository publishes the failed answer.
        // The warning reads this journal, independently of the transport Error Log.
        let cause: String
        switch error.token {
        case .staleRequest: cause = "revision_mismatch"
        case .idempotencyConflict: cause = "conflict"
        case .payloadTooLarge: cause = "too_large"
        case .unsupported: cause = "not_supported"
        default: cause = error.token.rawValue
        }
        await onAnswerFailureDiagnostic(NativeClientDiagnosticEvent(
            area: .answer, phase: .originalOperationDelivery, transition: .failed,
            causeCode: NativeDiagnosticCauseCode.serverReason(cause), operationID: operationID))
        try repository.recordAnswerNotDelivered(intent, operationID: operationID, context: context)
    }

    private func reportItemAction(_ error: any Error, operation: String, phase: String, operationID: UUID? = nil) {
        let api = error as? APIError
        errors.report(ErrorLogReport(concern: .actions, connectionRole: .request, operation: operation,
            phase: phase, reason: .api(error), initiator: .forFailure(error), retryable: api?.isPermanent != true,
            correlation: .request(api?.requestID, operationID: operationID), httpStatus: api?.status))
    }
}

extension ClientAPIv2Connection {
    /// The cause of a failed publish, by the error's case name only (never
    /// its message): for example `restore_wrong_account`.
    static func restoreFailure(_ error: any Error) -> ErrorLogReason {
        guard error is AttentionStoreError else { return .from(error: error) }
        let name = String(describing: error).prefix { $0.isLetter || $0.isNumber }
        let snake = name.reduce(into: "") { result, character in
            if character.isUppercase, !result.isEmpty { result.append("_") }
            result.append(contentsOf: character.lowercased())
        }
        return .app("restore_" + snake)
    }
}

/// Lets the components built before the connection reach it.
private final class PublishRelay: @unchecked Sendable {
    weak var connection: ClientAPIv2Connection?
}

/// Publishes after every batch and rebaseline Sync saves.
private final class PublishingSyncWriter: SyncModelWriting, @unchecked Sendable {
    private let inner: ServerModelSyncWriter
    private let publish: @Sendable () -> Void
    init(inner: ServerModelSyncWriter, publish: @escaping @Sendable () -> Void) {
        self.inner = inner
        self.publish = publish
    }
    func syncPosition() throws -> (revision: Rev?, generation: UInt64) { try inner.syncPosition() }
    func apply(_ changes: [FeedChange], cursor: Rev, generation: UInt64) async throws {
        try await inner.apply(changes, cursor: cursor, generation: generation)
        publish()
    }
    func rebaseline() async throws -> Rev {
        let rev = try await inner.rebaseline()
        publish()
        return rev
    }
}

/// Publishes after a write's result is applied to the model.
private final class PublishingOutcomes: OutboxOutcomeHandling, @unchecked Sendable {
    private let inner: ServerModelOutboxOutcomes
    private let publish: @Sendable () -> Void
    private let onInternalError: @Sendable (OutboxEntry) -> Void

    init(inner: ServerModelOutboxOutcomes, publish: @escaping @Sendable () -> Void,
         onInternalError: @escaping @Sendable (OutboxEntry) -> Void) {
        self.inner = inner
        self.publish = publish
        self.onInternalError = onInternalError
    }

    func pausedForInternalError(_ entry: OutboxEntry) { onInternalError(entry) }
    var modelGeneration: UInt64 { inner.modelGeneration }

    func accepted(_ entry: OutboxEntry, response: APIResponse, generation: UInt64) async {
        await inner.accepted(entry, response: response, generation: generation)
        publish()
    }
    func rejected(_ entry: OutboxEntry, error: APIError) async {
        await inner.rejected(entry, error: error)
    }
}

/// An outbox that lives only in memory, for tests and previews.
final class MemoryOutbox: OutboxPersisting, @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [OutboxEntry] = []
    func load() throws -> [OutboxEntry] { lock.withLock { entries } }
    func save(_ next: [OutboxEntry]) throws { lock.withLock { entries = next } }
}
