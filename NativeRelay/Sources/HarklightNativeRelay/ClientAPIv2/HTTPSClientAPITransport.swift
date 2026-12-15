import AttentionDomain
import Foundation
import Security

/// One HTTPS session carries the v2 requests and change feed for a device.
public final class HTTPSClientAPITransport: ClientAPITransport, @unchecked Sendable {
    private let baseURL: URL
    private let session: URLSession
    private let sessionDelegate: FeedSessionDelegate
    private let bearer: String?
    public var usesDeviceSession: Bool { bearer != nil }
    private let feedIdleInterval: Duration
    private let sessionLock = NSLock()
    private var closed = false
    private var activeOperations = 0

    /// `baseURL` is the device listener, for example `https://host:port`.
    public convenience init(baseURL: URL, clientIdentity: TrustedKeychainIdentity, trustedRootDER: Data) throws {
        try self.init(baseURL: baseURL, clientIdentity: clientIdentity, trustedRootDER: trustedRootDER,
                      feedIdleInterval: .seconds(60))
    }

    convenience init(baseURL: URL, clientIdentity: TrustedKeychainIdentity, trustedRootDER: Data,
                     feedIdleInterval: Duration) throws {
        guard baseURL.scheme == "https", let host = baseURL.host?.lowercased(), !host.isEmpty else {
            throw ClientConnectionError.invalidEndpoint
        }
        guard let root = SecCertificateCreateWithData(nil, trustedRootDER as CFData) else {
            throw ClientConnectionError.invalidTrustAnchor
        }
        self.init(baseURL: baseURL, configuration: Self.deviceConfiguration(),
                  delegate: DeviceCertificateDelegate(host: host, identity: clientIdentity.value, root: root),
                  feedIdleInterval: feedIdleInterval)
    }

    /// The web HTTPS origin uses system trust and no browser credentials.
    public convenience init(origin: URL, bearer: String? = nil) throws {
        guard let components = URLComponents(url: origin, resolvingAgainstBaseURL: false),
              components.scheme == "https", let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              components.path.isEmpty || components.path == "/" else {
            throw ClientConnectionError.invalidEndpoint
        }
        self.init(baseURL: origin, configuration: Self.deviceConfiguration(),
                  delegate: NoRedirectDelegate(), bearer: bearer)
    }

    private static func deviceConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = .infinity
        return configuration
    }

    /// Tests supply a configuration with a stub protocol and no delegate.
    init(baseURL: URL, configuration: URLSessionConfiguration, delegate: (any URLSessionDelegate)?,
         feedIdleInterval: Duration = .seconds(60), bearer: String? = nil) {
        self.baseURL = baseURL
        self.bearer = bearer
        self.feedIdleInterval = feedIdleInterval
        let sessionDelegate = FeedSessionDelegate(authDelegate: delegate)
        self.sessionDelegate = sessionDelegate
        session = URLSession(configuration: configuration, delegate: sessionDelegate, delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    public func close() {
        let isIdle: Bool? = sessionLock.withLock {
            guard !closed else { return nil }
            closed = true
            return activeOperations == 0
        }
        guard let isIdle else { return }
        if isIdle {
            session.invalidateAndCancel()
        } else {
            // An admitted async call may not have created its URLSession task yet.
            // Cancel current tasks, but keep the session valid until those calls end.
            session.getAllTasks { tasks in tasks.forEach { $0.cancel() } }
        }
    }

    private func beginOperation() throws {
        try sessionLock.withLock {
            guard !closed else { throw CancellationError() }
            activeOperations += 1
        }
    }

    private func endOperation() {
        let shouldInvalidate = sessionLock.withLock {
            activeOperations -= 1
            return closed && activeOperations == 0
        }
        if shouldInvalidate { session.invalidateAndCancel() }
    }

    // MARK: Requests

    public func send(_ request: APIRequest) async throws -> APIResponse {
        try beginOperation()
        defer { endOperation() }
        let urlRequest = urlRequest(for: request)
        let (data, response): (Data, URLResponse)
        if let file = request.fileBody {
            (data, response) = try await session.upload(for: urlRequest, fromFile: file.url)
        } else {
            (data, response) = try await session.data(for: urlRequest)
        }
        return try Self.response(response, body: data)
    }

    public func download(_ request: APIRequest, to destination: URL) async throws -> APIResponse {
        try beginOperation()
        defer { endOperation() }
        let (source, response) = try await session.download(for: urlRequest(for: request))
        defer { try? FileManager.default.removeItem(at: source) }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let handle = try FileHandle(forReadingFrom: source)
            defer { try? handle.close() }
            let errorBody = try handle.read(upToCount: 4096) ?? Data()
            return try Self.response(response, body: errorBody)
        }
        let result = try Self.response(response, body: Data())
        try Task.checkCancellation()
        try FileManager.default.moveItem(at: source, to: destination)
        return result
    }

    static let iOSAppBuild: Int? = {
        #if os(iOS)
        return (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String).flatMap(Int.init)
        #else
        return nil
        #endif
    }()

    func urlRequest(for request: APIRequest, accept: String = "application/json") -> URLRequest {
        // The path is already percent-encoded (ids are encoded once, where the
        // request is built); appending it as a component would encode it again.
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        let basePath = components.percentEncodedPath
        components.percentEncodedPath = (basePath.hasSuffix("/") ? String(basePath.dropLast()) : basePath)
            + request.path
        if !request.query.isEmpty {
            components.queryItems = request.query.sorted { $0.key < $1.key }
                .map { URLQueryItem(name: $0.key, value: $0.value) }
            // Form-style query decoders otherwise read a literal plus as a space.
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        var urlRequest = URLRequest(url: components.url!)
        urlRequest.httpMethod = request.method.rawValue
        urlRequest.httpBody = request.body
        urlRequest.httpShouldHandleCookies = false
        if let bearer { urlRequest.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
        urlRequest.setValue(request.accept ?? accept, forHTTPHeaderField: "Accept")
        urlRequest.setValue(HarklightAPIVersion.pin, forHTTPHeaderField: HarklightAPIVersion.headerName)
        if let build = Self.iOSAppBuild {
            urlRequest.setValue(String(build), forHTTPHeaderField: "Harklight-iOS-App-Build")
        }
        if let contentType = request.contentType { urlRequest.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        if let disposition = request.contentDisposition {
            urlRequest.setValue(disposition, forHTTPHeaderField: "Content-Disposition")
            if let fileBody = request.fileBody {
                urlRequest.setValue(String(fileBody.byteCount), forHTTPHeaderField: "Content-Length")
            } else if let body = request.body {
                urlRequest.setValue(String(body.count), forHTTPHeaderField: "Content-Length")
            }
        }
        if let key = request.idempotencyKey {
            urlRequest.setValue(key.uuidString.lowercased(), forHTTPHeaderField: "Idempotency-Key")
        }
        if request.queuedRetry, bearer != nil {
            urlRequest.setValue("true", forHTTPHeaderField: "Harklight-Queued-Retry")
        }
        if let ifMatch = request.ifMatch { urlRequest.setValue(ifMatch, forHTTPHeaderField: "If-Match") }
        var features: [String] = []
        if request.sharedMessages { features.append("shared_messages") }
        if request.progressKind { features.append("progress_kind") }
        if !features.isEmpty {
            urlRequest.setValue(features.joined(separator: ","), forHTTPHeaderField: "Harklight-Features")
        }
        if let continuation = request.continuation {
            urlRequest.setValue(continuation, forHTTPHeaderField: "Harklight-Continuation")
        }
        return urlRequest
    }

    static func response(_ response: URLResponse, body: Data) throws -> APIResponse {
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        let requestID = http.value(forHTTPHeaderField: "Request-Id")
        let isAccountSearch = http.value(forHTTPHeaderField: "harklight-account-search") == "1"
        guard (200..<300).contains(http.statusCode) else {
            throw APIError(status: http.statusCode, body: body, requestID: requestID,
                           retryAfter: http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init),
                           isAccountSearch: isAccountSearch)
        }
        return APIResponse(status: http.statusCode, requestID: requestID, body: body,
                           etag: http.value(forHTTPHeaderField: "ETag"),
                           replayed: http.value(forHTTPHeaderField: "Idempotent-Replayed")?.lowercased() == "true",
                           contentType: http.value(forHTTPHeaderField: "Content-Type"), isAccountSearch: isAccountSearch)
    }

    // MARK: Change feed

    public func changeFeed(after: Rev) -> AsyncThrowingStream<FeedEvent, any Error> {
        changeFeed(after: after, continuation: nil, progressKind: false)
    }

    public func changeFeed(after: Rev, continuation: String) -> AsyncThrowingStream<FeedEvent, any Error> {
        changeFeed(after: after, continuation: continuation, progressKind: false)
    }

    private func changesRequest(after: Rev, continuation: String?, progressKind: Bool) -> APIRequest {
        var request = APIRequest.get("/v2/changes", query: ["after": String(after)])
        request.sharedMessages = continuation != nil
        request.progressKind = progressKind
        request.continuation = continuation
        return request
    }

    public func changeFeed(after: Rev, continuation: String?,
                           progressKind: Bool) -> AsyncThrowingStream<FeedEvent, any Error> {
        var feedRequest = urlRequest(for: changesRequest(after: after, continuation: continuation,
                                                        progressKind: progressKind),
                                     accept: "text/event-stream")
        // Standard SSE resume; it takes precedence over `after` on the server.
        feedRequest.setValue(String(after), forHTTPHeaderField: "Last-Event-ID")
        // The client's 60-second idle deadline takes precedence over URLSession's timeout.
        feedRequest.timeoutInterval = 120
        let request = feedRequest
        return AsyncThrowingStream { continuation in
            let idle = FeedIdleDeadline(interval: feedIdleInterval)
            let reading = Task {
                await withTaskGroup(of: Void.self) { group in
                    group.addTask {
                        await self.readFeed(request, idle: idle, continuation: continuation)
                    }
                    group.addTask {
                        do {
                            try await idle.wait()
                            continuation.finish(throwing: ChangeFeedIdleTimeout.expired)
                        } catch {
                            // The reader finished or the caller stopped the feed.
                        }
                    }
                    _ = await group.next()
                    group.cancelAll()
                }
            }
            continuation.onTermination = { _ in reading.cancel() }
        }
    }

    private func readFeed(_ request: URLRequest, idle: FeedIdleDeadline,
                          continuation: AsyncThrowingStream<FeedEvent, any Error>.Continuation) async {
        do {
            try beginOperation()
            defer { endOperation() }
            let (parts, received) = AsyncThrowingStream<FeedResponsePart, any Error>.makeStream()
            let task = session.dataTask(with: request)
            defer { task.cancel() }
            // Admit and start the task under the same lock as close(), so
            // close can always see a task that has started receiving data.
            try sessionLock.withLock {
                guard !closed else { throw CancellationError() }
                sessionDelegate.register(task, idle: idle, continuation: received)
                task.resume()
            }

            var response: HTTPURLResponse?
            var body = Data()
            var parser = ServerSentEventParser()
            var lines = SSELineSplitter()
            feed: for try await part in parts {
                try Task.checkCancellation()
                switch part {
                case let .response(headers):
                    response = headers
                    if headers.statusCode == 200 {
                        continuation.yield(.opened(requestID: headers.value(forHTTPHeaderField: "Request-Id")))
                    }
                case let .data(chunk):
                    guard let response else { throw URLError(.badServerResponse) }
                    if response.statusCode != 200 {
                        // Keep the existing bounded error-body read.
                        body.append(contentsOf: chunk.prefix(4096 - body.count))
                        if body.count == 4096 { break feed }
                        continue
                    }
                    for byte in chunk {
                        guard let line = lines.append(byte),
                              let event = parser.feed(line: line) else { continue }
                        let feedEvent = try FeedEvent(event)
                        continuation.yield(feedEvent)
                        if case .closing = feedEvent { break feed }
                    }
                }
            }
            try Task.checkCancellation()
            guard let response else { throw URLError(.badServerResponse) }
            if response.statusCode != 200 {
                _ = try Self.response(response, body: body)
                throw URLError(.badServerResponse)
            }
            continuation.finish()
        } catch {
            continuation.finish(throwing: error)
        }
    }

    /// Pending the accepted schema: each change in a batch is taken to be
    /// `{rev, kind, data}`, the same three parts a feed event carries.
    public func changeBatch(after: Rev) async throws -> FeedBatch {
        try await changeBatch(after: after, continuation: nil, progressKind: false)
    }

    public func changeBatch(after: Rev, continuation: String) async throws -> FeedBatch {
        try await changeBatch(after: after, continuation: continuation, progressKind: false)
    }

    public func changeBatch(after: Rev, continuation: String?, progressKind: Bool) async throws -> FeedBatch {
        let response = try await send(changesRequest(after: after, continuation: continuation,
                                                     progressKind: progressKind))
        guard let object = try JSONSerialization.jsonObject(with: response.body) as? [String: Any],
              let rev = object["rev"].flatMap(APIResponse.rev),
              let changes = object["changes"] as? [[String: Any]] else {
            throw FeedDecodingError.invalidBatch
        }
        let decoded = try changes.map { change -> FeedChange in
            guard let rev = change["rev"].flatMap(APIResponse.rev), let kind = change["kind"] as? String,
                  let data = change["data"], JSONSerialization.isValidJSONObject(data) || data is NSNull else {
                throw FeedDecodingError.invalidBatch
            }
            let bytes = (try? JSONSerialization.data(withJSONObject: data, options: [.fragmentsAllowed])) ?? Data()
            return FeedChange(rev: rev, kind: FeedChange.Kind(kind), data: bytes)
        }
        guard zip(decoded, decoded.dropFirst()).allSatisfy({ $0.rev < $1.rev }) else {
            throw FeedDecodingError.outOfOrder
        }
        return FeedBatch(changes: decoded, rev: rev, more: (object["more"] as? Bool) ?? false)
    }
}

private enum FeedResponsePart: Sendable {
    case response(HTTPURLResponse)
    case data(Data)
}

/// Routes streamed data tasks on the same session as ordinary requests.
/// Session and task authentication and redirect decisions stay with the
/// original delegate.
private final class FeedSessionDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private struct Reader {
        let idle: FeedIdleDeadline
        let continuation: AsyncThrowingStream<FeedResponsePart, any Error>.Continuation
    }

    private let authDelegate: (any URLSessionDelegate)?
    private let lock = NSLock()
    private var readers: [Int: Reader] = [:]

    init(authDelegate: (any URLSessionDelegate)?) {
        self.authDelegate = authDelegate
    }

    func register(_ task: URLSessionDataTask, idle: FeedIdleDeadline,
                  continuation: AsyncThrowingStream<FeedResponsePart, any Error>.Continuation) {
        lock.withLock { readers[task.taskIdentifier] = Reader(idle: idle, continuation: continuation) }
    }

    func urlSession(_ session: URLSession, dataTask task: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        if let reader = lock.withLock({ readers[task.taskIdentifier] }) {
            guard let http = response as? HTTPURLResponse else {
                reader.continuation.finish(throwing: URLError(.badServerResponse))
                completionHandler(.cancel)
                return
            }
            reader.idle.receivedBytes()
            reader.continuation.yield(.response(http))
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask task: URLSessionDataTask, didReceive data: Data) {
        guard !data.isEmpty, let reader = lock.withLock({ readers[task.taskIdentifier] }) else { return }
        // URLSession delivers these data chunks in order on its serial
        // delegate queue, even when a chunk contains no complete SSE line.
        reader.idle.receivedBytes()
        reader.continuation.yield(.data(data))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let reader = lock.withLock { readers.removeValue(forKey: task.taskIdentifier) }
        reader?.continuation.finish(throwing: error)
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if authDelegate?.urlSession?(session, didReceive: challenge, completionHandler: completionHandler) == nil {
            completionHandler(.performDefaultHandling, nil)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if (authDelegate as? any URLSessionTaskDelegate)?.urlSession?(
            session, task: task, didReceive: challenge, completionHandler: completionHandler) == nil {
            completionHandler(.performDefaultHandling, nil)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        if (authDelegate as? any URLSessionTaskDelegate)?.urlSession?(
            session, task: task, willPerformHTTPRedirection: response, newRequest: request,
            completionHandler: completionHandler) == nil {
            completionHandler(request)
        }
    }
}

private final class FeedIdleDeadline: @unchecked Sendable {
    private let interval: Duration
    private let clock = ContinuousClock()
    private let lock = NSLock()
    private var deadline: ContinuousClock.Instant

    init(interval: Duration) {
        self.interval = interval
        deadline = ContinuousClock().now.advanced(by: interval)
    }

    func receivedBytes() {
        lock.withLock { deadline = clock.now.advanced(by: interval) }
    }

    func wait() async throws {
        while true {
            let next = lock.withLock { deadline }
            try await clock.sleep(until: next)
            try Task.checkCancellation()
            if lock.withLock({ clock.now >= deadline }) { return }
        }
    }
}

/// Splits an event stream into lines on LF, CRLF or CR, keeping empty lines
/// (they dispatch events), which `AsyncBytes.lines` would drop.
struct SSELineSplitter {
    private var buffer: [UInt8] = []
    private var lastWasCR = false

    mutating func append(_ byte: UInt8) -> String? {
        if byte == 0x0A, lastWasCR {
            lastWasCR = false
            return nil
        }
        lastWasCR = byte == 0x0D
        if byte == 0x0A || byte == 0x0D {
            defer { buffer.removeAll(keepingCapacity: true) }
            return String(decoding: buffer, as: UTF8.self)
        }
        buffer.append(byte)
        return nil
    }
}

private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Presents the enrolled device identity only to the configured host and
/// trusts only the enrollment-approved root.
private final class DeviceCertificateDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let host: String
    private let identity: SecIdentity
    private let root: SecCertificate

    init(host: String, identity: SecIdentity, root: SecCertificate) {
        self.host = host
        self.identity = identity
        self.root = root
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.host.lowercased() == host else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        switch challenge.protectionSpace.authenticationMethod {
        case NSURLAuthenticationMethodClientCertificate:
            completionHandler(.useCredential, URLCredential(identity: identity, certificates: nil, persistence: .forSession))
        case NSURLAuthenticationMethodServerTrust:
            guard let trust = challenge.protectionSpace.serverTrust,
                  SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, host as CFString)) == errSecSuccess,
                  SecTrustSetAnchorCertificates(trust, [root] as CFArray) == errSecSuccess,
                  SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
                  SecTrustEvaluateWithError(trust, nil) else {
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
            completionHandler(.useCredential, URLCredential(trust: trust))
        default:
            completionHandler(.performDefaultHandling, nil)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        urlSession(session, didReceive: challenge, completionHandler: completionHandler)
    }
}
