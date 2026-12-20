import Foundation

// The Harklight client API (r2): resources over parallel HTTPS and one change
// feed. These types carry requests and responses without knowing the field
// schemas, which the Server's `docs/client-api-v2.md` defines; the components
// that read and write the local model own those.

/// A person's change-log position. Every read and write reports the `rev` it
/// reflects, and the change feed is numbered by it.
public typealias Rev = UInt64

/// Emitted only by the client's own change-feed deadline.
enum ChangeFeedIdleTimeout: Error {
    case expired
}

public struct APIRequest: Equatable, Sendable {
    public enum Method: String, Codable, Sendable { case get = "GET", post = "POST", put = "PUT", delete = "DELETE" }

    struct FileBody: Equatable, Sendable {
        let url: URL
        let byteCount: UInt64
    }

    public var method: Method
    /// Path below the API root, for example `/v2/inbox`, already
    /// percent-encoded: an opaque id is encoded once, where it is inserted.
    public var path: String
    public var query: [String: String]
    public var body: Data?
    var fileBody: FileBody? = nil
    public var contentType: String?
    public var contentDisposition: String?
    public var accept: String?
    /// Minted once at user intent and persisted with the frozen request.
    public var idempotencyKey: UUID?
    public var ifMatch: String?
    var sharedMessages = false
    var progressKind = false
    var continuation: String?
    var queuedRetry = false

    /// The same request, also asking for shared messages when `include` is true.
    public func includingSharedMessages(_ include: Bool) -> Self {
        var request = self
        request.sharedMessages = include
        return request
    }

    public init(method: Method, path: String, query: [String: String] = [:], body: Data? = nil,
                contentType: String? = nil, idempotencyKey: UUID? = nil, ifMatch: String? = nil,
                contentDisposition: String? = nil, accept: String? = nil) {
        self.method = method
        self.path = path
        self.query = query
        self.body = body
        self.contentType = contentType ?? (body == nil ? nil : "application/json")
        self.contentDisposition = contentDisposition
        self.accept = accept
        self.idempotencyKey = idempotencyKey
        self.ifMatch = ifMatch
    }

    public static func get(_ path: String, query: [String: String] = [:]) -> Self {
        Self(method: .get, path: path, query: query)
    }
}

public struct APIResponse: Equatable, Sendable {
    public let status: Int
    /// Server-issued and safe to log.
    public let requestID: String?
    public let body: Data
    public let etag: String?
    public let contentType: String?
    public let isAccountSearch: Bool
    public let storageBillingURL: URL?
    /// The server returned the stored response of an earlier identical
    /// request. It counts as the original outcome.
    public let replayed: Bool

    public init(status: Int, requestID: String?, body: Data, etag: String? = nil, replayed: Bool = false,
                contentType: String? = nil, isAccountSearch: Bool = false) {
        self.status = status
        self.requestID = requestID
        self.body = body
        self.etag = etag
        self.replayed = replayed
        self.contentType = contentType
        self.isAccountSearch = isAccountSearch
        self.storageBillingURL = storageBillingURL
    }

    /// The `rev` member of a JSON response body.
    public var rev: Rev? {
        (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["rev"].flatMap(Self.rev)
    }

    static func rev(_ value: Any) -> Rev? {
        if let number = value as? NSNumber, number.int64Value >= 0,
           CFNumberGetType(number) != .float64Type, CFNumberGetType(number) != .float32Type {
            return Rev(number.int64Value)
        }
        return nil
    }
}

/// Error tokens are a closed list in the API contract; anything else is
/// `other`, so no free-form server text is ever kept.
public enum APIErrorToken: String, Equatable, Sendable, CaseIterable {
    case linkExpired = "link_expired"
    case linkUsed = "link_used"
    case linkInvalid = "link_invalid"
    case notFound = "not_found"
    case invalidField = "invalid_field"
    case staleRequest = "stale_request"
    case alreadyAnswered = "already_answered"
    case alreadyRetracted = "already_retracted"
    case alreadyClosed = "already_closed"
    case idempotencyConflict = "idempotency_conflict"
    case preconditionFailed = "precondition_failed"
    case cursorExpired = "cursor_expired"
    case unauthorized
    case forbidden
    /// The account is paused. Not retryable; what the client holds stays readable.
    case accountPaused = "account_paused"
    case appUpdateRequired = "app_update_required"
    case internalError = "internal_error"
    case retryLater = "retry_later"
    case storageQuotaExceeded = "storage_quota_exceeded"
    case storageUnavailable = "storage_unavailable"
    case payloadTooLarge = "payload_too_large"
    case unsupported
    case other
}

/// A non-2xx answer from the server.
public struct APIError: Error, Equatable, Sendable {
    public let status: Int
    public let token: APIErrorToken
    public let retryable: Bool
    public let requestID: String?
    public let retryAfter: TimeInterval?
    public let field: String?
    public let isAccountSearch: Bool
    public let storageBillingURL: URL?

    public init(status: Int, token: APIErrorToken, retryable: Bool, requestID: String?,
                retryAfter: TimeInterval? = nil, field: String? = nil, isAccountSearch: Bool = false, storageBillingURL: URL? = nil) {
        self.status = status
        self.token = token
        self.retryable = token == .internalError ? false : retryable
        self.requestID = requestID
        self.field = field
        self.retryAfter = token == .internalError ? nil : retryAfter
        self.isAccountSearch = isAccountSearch
        self.storageBillingURL = storageBillingURL
    }

    /// Reads `{error, retryable, request_id}`. A body that is missing or
    /// unreadable still yields the status, with `retryable` taken from it.
    public init(status: Int, body: Data, requestID: String?, retryAfter: TimeInterval?,
                isAccountSearch: Bool = false) {
        let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        let token = (object?["error"] as? String).flatMap(APIErrorToken.init(rawValue:)) ?? .other
        // Without a contract body (for example a proxy's 502), the outcome is
        // unknown, so it is retryable.
        let retryable = (object?["retryable"] as? Bool) ?? (status >= 500 || status == 429 || status == 408)
        let bodyRequestID = object?["request_id"] as? String
        self.init(status: status, token: token, retryable: retryable,
                  requestID: requestID ?? bodyRequestID, retryAfter: retryAfter,
                  field: object?["field"] as? String, isAccountSearch: isAccountSearch,
                  storageBillingURL: token == .storageQuotaExceeded && object?["can_upgrade_storage"] as? Bool == true
                    ? (object?["billing_url"] as? String).flatMap(URL.init(string:)) : nil)
    }

    var requiresAppUpdate: Bool { status == 426 && token == .appUpdateRequired }

    var isSharedCapabilityRefusal: Bool { status == 400 && token == .unsupported }

    /// A definitive refusal: the same request will never succeed. A paused
    /// account is not one: the request is kept until the pause ends.
    /// A 4xx without a contract body (for example from something in front
    /// of the server), other than 401, 408 and 429.
    public var isOutsideContractClientError: Bool {
        token == .other && (400..<500).contains(status) && ![401, 408, 429].contains(status)
    }

    /// Only a contract refusal is definitive; an answer outside the contract
    /// never drops the person's write at once.
    public var isPermanent: Bool {
        token != .other && !retryable && status != 401 && status < 500 && token != .accountPaused && !requiresAppUpdate
    }
}

/// One change from the feed, carrying the resulting state, not a delta.
public struct FeedChange: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case item, itemRemoved, entry, counts, settings
        case other(String)

        init(_ name: String) {
            switch name {
            case "item": self = .item
            case "item_removed": self = .itemRemoved
            case "entry": self = .entry
            case "counts": self = .counts
            case "settings": self = .settings
            default: self = .other(name)
            }
        }
    }

    public let rev: Rev
    public let kind: Kind
    public let data: Data

    public init(rev: Rev, kind: Kind, data: Data) {
        self.rev = rev
        self.kind = kind
        self.data = data
    }
}

/// What the live feed delivers, in order.
public enum FeedEvent: Equatable, Sendable {
    /// The server accepted the feed request (HTTP 200).
    case opened(requestID: String?)
    case change(FeedChange)
    /// Sent at least every 25 s. It only shows the feed is alive.
    case heartbeat
    /// Sent before a server-initiated end.
    case closing(reason: String)
    /// A held show for this device (round 11 r4): ephemeral, no `id`, never
    /// a log change and never moves the cursor. Carries the show's JSON.
    case show(Data)
}

/// One batch of the feed, for catch-up without holding a stream.
public struct FeedBatch: Equatable, Sendable {
    public let changes: [FeedChange]
    public let rev: Rev
    public let more: Bool

    public init(changes: [FeedChange], rev: Rev, more: Bool) {
        self.changes = changes
        self.rev = rev
        self.more = more
    }
}

/// The only way any component reaches the server. Every request stands alone;
/// any number may be in flight. Implementations throw `APIError` for a non-2xx
/// answer and the system error for a transport failure.
public protocol ClientAPITransport: Sendable {
    /// Ends this connection's transport and cancels its outstanding requests.
    func close()
    func send(_ request: APIRequest) async throws -> APIResponse
    /// A successful response body is written to destination; the return value carries its headers.
    func download(_ request: APIRequest, to destination: URL) async throws -> APIResponse
    /// `GET /v2/changes?after=` as Server-Sent Events: the backlog after
    /// `after`, then live changes, with no gap. A `410` is thrown as
    /// `APIError` with token `cursor_expired`.
    func changeFeed(after: Rev) -> AsyncThrowingStream<FeedEvent, any Error>
    /// `GET /v2/changes?after=` as one JSON batch.
    func changeBatch(after: Rev) async throws -> FeedBatch
    func changeFeed(after: Rev, continuation: String) -> AsyncThrowingStream<FeedEvent, any Error>
    func changeBatch(after: Rev, continuation: String) async throws -> FeedBatch
    func changeFeed(after: Rev, continuation: String?, progressKind: Bool) -> AsyncThrowingStream<FeedEvent, any Error>
    func changeBatch(after: Rev, continuation: String?, progressKind: Bool) async throws -> FeedBatch
}

public extension ClientAPITransport {
    func close() {}

    func changeFeed(after: Rev, continuation: String) -> AsyncThrowingStream<FeedEvent, any Error> {
        AsyncThrowingStream { $0.finish(throwing: URLError(.unsupportedURL)) }
    }

    func changeBatch(after: Rev, continuation: String) async throws -> FeedBatch {
        throw URLError(.unsupportedURL)
    }

    func changeFeed(after: Rev, continuation: String?, progressKind: Bool) -> AsyncThrowingStream<FeedEvent, any Error> {
        if let continuation { return changeFeed(after: after, continuation: continuation) }
        return changeFeed(after: after)
    }

    func changeBatch(after: Rev, continuation: String?, progressKind: Bool) async throws -> FeedBatch {
        if let continuation { return try await changeBatch(after: after, continuation: continuation) }
        return try await changeBatch(after: after)
    }

    func download(_ request: APIRequest, to destination: URL) async throws -> APIResponse {
        throw URLError(.unsupportedURL)
    }
}

extension ErrorLogCorrelation {
    /// The server's `Request-Id` is the only identifier kept from a response.
    static func request(_ requestID: String?, operationID: UUID? = nil) -> Self {
        ErrorLogCorrelation(clientOperationID: operationID, requestID: requestID)
    }
}

extension ErrorLogReason {
    /// An API refusal is recorded by its status and closed-list token; a
    /// transport failure by its system domain and code.
    static func api(_ error: any Error) -> Self {
        if let error = error as? APIError {
            return error.token == .other ? .app("http_\(error.status)") : .serverReason(error.token.rawValue)
        }
        return .client(error)
    }
}
