import AttentionDomain
import Foundation
import HarklightNativeRelay
import Security
import XCTest

/// The stack a run tests against, read from the fixture's `stack.json`
/// (contract C1). Every address, port, certificate and identity comes from
/// that file; the stack changes only through the fixture's verbs.
///
/// `e2e/run` sets `HARKLIGHT_E2E_STACK_JSON` (the stack file),
/// `HARKLIGHT_E2E_STACK_TOOL` (the fixture) and `HARKLIGHT_E2E_AGENT` (the
/// Agent under test). Without them every journey skips.
struct E2EStack {
    let file: URL
    let tool: URL
    let agent: URL
    let root: String
    let server: [String: Any]
    let serverName = "main"

    static func load() throws -> E2EStack {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["HARKLIGHT_E2E_STACK_JSON"], let tool = env["HARKLIGHT_E2E_STACK_TOOL"],
              let agent = env["HARKLIGHT_E2E_AGENT"] else {
            throw XCTSkip("No e2e stack: run this suite through e2e/run")
        }
        let file = URL(fileURLWithPath: path)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let servers = try XCTUnwrap(json["servers"] as? [String: Any])
        return E2EStack(file: file, tool: URL(fileURLWithPath: tool), agent: URL(fileURLWithPath: agent),
                        root: try XCTUnwrap(json["root"] as? String),
                        server: try XCTUnwrap(servers["main"] as? [String: Any]))
    }

    /// Re-read after a verb, which rewrites `stack.json`.
    func reloaded() throws -> E2EStack {
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let servers = try XCTUnwrap(json["servers"] as? [String: Any])
        return E2EStack(file: file, tool: tool, agent: agent, root: root,
                        server: try XCTUnwrap(servers[serverName] as? [String: Any]))
    }

    var connect: String { server["connect"] as? String ?? "127.0.0.1" }
    var certName: String { server["name"] as? String ?? "localhost" }
    var caFile: URL { URL(fileURLWithPath: server["ca_file"] as? String ?? "") }
    var devicePort: Int { (server["ports"] as? [String: Any])?["device"] as? Int ?? 0 }
    var deviceURL: URL { URL(string: "https://\(certName):\(devicePort)")! }
    var version: String { server["version"] as? String ?? "" }

    var people: [String: Any] { server["people"] as? [String: Any] ?? [:] }
    /// The first person is the one the bootstrap created.
    var ownerName: String {
        // JSONSerialization loses key order; the fixture names it `owner` by default.
        people.keys.contains("owner") ? "owner" : people.keys.sorted().first ?? "owner"
    }

    func personID(_ person: String? = nil) throws -> String {
        let entry = try XCTUnwrap(people[person ?? ownerName] as? [String: Any])
        return try XCTUnwrap(entry["person_id"] as? String)
    }

    func identity(_ name: String) throws -> [String: Any] {
        for case let person as [String: Any] in people.values {
            if let identity = (person["identities"] as? [String: Any])?[name] as? [String: Any] { return identity }
        }
        throw E2EError("no identity \(name) in stack.json")
    }

    func identityEnv(_ name: String) throws -> [String: String] {
        try XCTUnwrap(identity(name)["env"] as? [String: String])
    }

    // MARK: Fixture verbs

    @discardableResult
    func verb(_ arguments: [String]) throws -> E2EProcess.Output {
        var argv = [arguments[0], "--root", root]
        argv += arguments.dropFirst()
        return try E2EProcess.run(tool.path, argv, check: true)
    }

    /// A fresh device of `person` enrolled through the real enrolment and
    /// owner-approval flow, with a name unique to this run.
    func enrollDevice(_ prefix: String, person: String? = nil) throws -> E2EDevice {
        let name = E2E.unique(prefix)
        var args = ["enroll", "device", name, "--agent", agent.path]
        if let person { args += ["--person", person] }
        try verb(args)
        return try E2EDevice(stack: reloaded(), name: name, person: person ?? ownerName)
    }

    /// A fresh agent sender of `person`, with its own sender grant.
    func enrollAgent(_ prefix: String, person: String? = nil) throws -> E2EAgent {
        let name = E2E.unique(prefix)
        var args = ["enroll", "agent", name, "--agent", agent.path]
        if let person { args += ["--person", person] }
        try verb(args)
        let stack = try reloaded()
        let identity = try stack.identity(name)
        let grant = identity["sender_grant"] as? String ?? "app:e2e/"
        return E2EAgent(binary: agent, env: try stack.identityEnv(name), senderID: grant + name)
    }

    /// The device's owner revokes it through the owner tool, as from the device list.
    func revoke(_ device: E2EDevice) throws {
        try verb(["owner", "--person", device.person, "revoke-device", "--device", device.deviceID])
    }

    func stopServer() throws { try verb(["stop"]) }
    func startServer() throws { try verb(["start"]) }
}

struct E2EError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

enum E2E {
    static let run = String(UUID().uuidString.prefix(8)).lowercased()
    private static let counter = Counter()

    /// Unique per run, so a journey never depends on an empty inbox.
    static func unique(_ prefix: String) -> String { "\(prefix)-\(run)-\(counter.next())" }

    /// Wait for a condition with a deadline; never a fixed sleep.
    static func eventually<T>(_ what: String, timeout: Duration = .seconds(30),
                              file: StaticString = #filePath, line: UInt = #line,
                              _ probe: () async throws -> T?) async throws -> T {
        let deadline = ContinuousClock.now + timeout
        var lastError: (any Error)?
        while ContinuousClock.now < deadline {
            do {
                if let value = try await probe() { return value }
            } catch { lastError = error }
            try await Task.sleep(for: .milliseconds(200))
        }
        let detail = lastError.map { " (last error: \($0))" } ?? ""
        XCTFail("Timed out after \(timeout): \(what)\(detail)", file: file, line: line)
        throw E2EError("timed out: \(what)")
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func next() -> Int { lock.withLock { value += 1; return value } }
    }
}

/// An agent identity in the stack, driven through the real Agent binary.
struct E2EAgent {
    let binary: URL
    let env: [String: String]
    let senderID: String

    @discardableResult
    func run(_ arguments: [String], check: Bool = true) throws -> E2EProcess.Output {
        try E2EProcess.run(binary.path, arguments, environment: env, check: check)
    }

    /// The last JSON object the Agent printed.
    func json(_ arguments: [String]) throws -> [String: Any] {
        let output = try run(arguments)
        for line in output.stdout.split(separator: "\n").reversed() {
            if let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] {
                return object
            }
        }
        if let object = try? JSONSerialization.jsonObject(with: Data(output.stdout.utf8)) as? [String: Any] {
            return object
        }
        throw E2EError("no JSON from agent \(arguments.first ?? ""): \(output.stdout.suffix(400))")
    }

    struct Sent {
        let title: String
        let itemID: String?
        let messageID: String?
        let raw: [String: Any]
    }

    /// Sends one message; `title` is made unique for this run.
    func send(_ type: String, title: String, body: String = "e2e body", extra: [String] = []) throws -> Sent {
        let unique = "\(title) \(E2E.unique("t"))"
        let result = try json(["send", "--session", "new", "--sender-id", senderID, "--type", type,
                               "--title", unique, "--body", body] + extra)
        return Sent(title: unique, itemID: E2EAgent.find(result, "item_id"),
                    messageID: E2EAgent.find(result, "message_id"), raw: result)
    }

    static func find(_ object: Any, _ key: String) -> String? {
        if let dict = object as? [String: Any] {
            if let value = dict[key] as? String { return value }
            for value in dict.values { if let found = find(value, key) { return found } }
        } else if let array = object as? [Any] {
            for value in array { if let found = find(value, key) { return found } }
        }
        return nil
    }
}

/// A device identity enrolled by the fixture, made into the client identity
/// the app library uses: the certificate and key as a `SecIdentity`, the
/// Server's CA as the pinned root, and the device id the Server derives from
/// the certificate's public key.
struct E2EDevice {
    let stack: E2EStack
    let name: String
    let person: String
    let identity: SecIdentity
    let certificateDER: Data
    let rootDER: Data
    let personID: String
    let deviceID: String

    init(stack: E2EStack, name: String, person: String) throws {
        self.stack = stack
        self.name = name
        self.person = person
        let env = try stack.identityEnv(name)
        let directory = URL(fileURLWithPath: try XCTUnwrap(env["HARKLIGHT_IDENTITY_DIR"]))
        let pem = directory.appendingPathComponent("identity.pem")
        let key = directory.appendingPathComponent("identity.key")
        certificateDER = try E2EDevice.der(fromPEM: String(contentsOf: pem, encoding: .utf8))
        rootDER = try E2EDevice.der(fromPEM: String(contentsOf: stack.caFile, encoding: .utf8))
        identity = try E2EDevice.importIdentity(certificate: pem, key: key)
        personID = try stack.personID(person)
        deviceID = try XCTUnwrap(DeviceCertificateBinding.fingerprint(certificateDER))
    }

    static func der(fromPEM pem: String) throws -> Data {
        let body = pem.components(separatedBy: "-----BEGIN CERTIFICATE-----").dropFirst().first?
            .components(separatedBy: "-----END CERTIFICATE-----").first ?? ""
        return try XCTUnwrap(Data(base64Encoded: body.filter { !$0.isWhitespace }), "not a PEM certificate")
    }

    /// PKCS#12 through the system's own openssl, imported in memory only, so
    /// no keychain is touched.
    static func importIdentity(certificate: URL, key: URL) throws -> SecIdentity {
        let p12 = FileManager.default.temporaryDirectory.appendingPathComponent("e2e-\(UUID().uuidString).p12")
        defer { try? FileManager.default.removeItem(at: p12) }
        let password = UUID().uuidString
        try E2EProcess.run("/usr/bin/openssl", ["pkcs12", "-export", "-inkey", key.path, "-in", certificate.path,
                                               "-out", p12.path, "-passout", "pass:\(password)"], check: true)
        var items: CFArray?
        guard #available(macOS 15.0, iOS 18.0, *) else { throw XCTSkip("needs macOS 15 to import in memory") }
        let options: [String: Any] = [kSecImportExportPassphrase as String: password,
                                      kSecImportToMemoryOnly as String: true]
        let status = SecPKCS12Import(try Data(contentsOf: p12) as CFData, options as CFDictionary, &items)
        guard status == errSecSuccess, let first = (items as? [[String: Any]])?.first,
              let identity = first[kSecImportItemIdentity as String] else {
            throw E2EError("PKCS#12 import failed: \(status)")
        }
        return identity as! SecIdentity
    }

    var profileIdentity: ProfileIdentity {
        ProfileIdentity(trustedRelayAuthority: ExactText("\(stack.certName):\(stack.devicePort)"),
                        personID: ExactText(personID), deviceID: ExactText(deviceID))
    }

    func transport(apiVersion: String = HarklightAPIVersion.pin) throws -> HTTPSClientAPITransport {
        try HTTPSClientAPITransport(baseURL: stack.deviceURL, clientIdentity: TrustedKeychainIdentity(identity),
                                    trustedRootDER: rootDER, apiVersion: apiVersion)
    }
}

/// One app-library client: the real transport, repository and v2 connection
/// the app builds for an enrolled device, with its saved state in `directory`.
final class E2EClient: @unchecked Sendable {
    let device: E2EDevice
    let directory: URL
    let context: ProfileContext
    let repository: ClientRepository
    let connection: ClientAPIv2Connection
    private let lock = NSLock()
    private var states: [ChangeFeedSync.LiveState] = []
    private var foreground: Task<Void, Never>?

    /// `apiVersion` is what the device declares; the app's own pin unless a
    /// journey needs a later version.
    init(device: E2EDevice, directory: URL? = nil, apiVersion: String = HarklightAPIVersion.pin) throws {
        self.device = device
        self.directory = directory ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("e2e-client-\(UUID().uuidString)")
        context = ProfileContext(identity: device.profileIdentity, transportMode: .relay)
        repository = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        let box = StateBox()
        connection = try ClientAPIv2Connection(transport: device.transport(apiVersion: apiVersion), repository: repository,
            context: context, directory: self.directory, errors: NoopErrorLog(), foregroundOnlyWrites: true,
            onLiveState: { box.client?.record($0) },
            onShow: { data in box.client?.recordShow(data) })
        box.client = self
    }

    private final class StateBox: @unchecked Sendable { weak var client: E2EClient? }

    private var showData: [Data] = []
    private func record(_ state: ChangeFeedSync.LiveState) { lock.withLock { states.append(state) } }
    private func recordShow(_ data: Data) { lock.withLock { showData.append(data) } }
    /// `show` requests delivered on the feed (an agent asking the app to open a message).
    var shows: [Data] { lock.withLock { showData } }
    var liveStates: [ChangeFeedSync.LiveState] { lock.withLock { states } }
    var isLive: Bool { lock.withLock { states.last == .live } }

    func startForeground() {
        foreground = Task { [connection] in await connection.runForeground() }
    }

    func stop() {
        foreground?.cancel()
        foreground = nil
        connection.access.close()
    }

    /// Held items by title.
    func item(titled title: String) -> APIItem? {
        connection.model.snapshot.items.values.first { $0.title == title }
    }
}

extension APIItem {
    var title: String? { message.uniqueValue(named: "title")?.stringValue?.rawValue }
}

enum E2EProcess {
    private final class Collected: @unchecked Sendable {
        private let lock = NSLock()
        private var data: Data?
        var value: Data? {
            get { lock.withLock { data } }
            set { lock.withLock { data = newValue } }
        }
    }

    struct Output {
        let status: Int32
        let stdout: String
        let stderr: String
    }

    @discardableResult
    static func run(_ executable: String, _ arguments: [String], environment: [String: String] = [:],
                    check: Bool) throws -> Output {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        try process.run()
        // Read both pipes before waiting so a full pipe never blocks the child.
        let errData = Collected()
        let errReader = Thread { errData.value = err.fileHandleForReading.readDataToEndOfFile() }
        errReader.start()
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        while errData.value == nil { Thread.sleep(forTimeInterval: 0.01) }
        let result = Output(status: process.terminationStatus, stdout: String(decoding: outData, as: UTF8.self),
                            stderr: String(decoding: errData.value ?? Data(), as: UTF8.self))
        E2ELog.write("$ \(URL(fileURLWithPath: executable).lastPathComponent) \(arguments.prefix(4).joined(separator: " "))"
                     + " -> \(result.status)\n\(result.stdout.suffix(2000))\(result.stderr.suffix(2000))")
        if check, result.status != 0 {
            throw E2EError("\(executable) \(arguments.first ?? "") exited \(result.status): \(result.stderr.suffix(600))")
        }
        return result
    }
}

/// Evidence log for the running journey, kept under the run's `--out`.
enum E2ELog {
    static func write(_ line: String) {
        guard let path = ProcessInfo.processInfo.environment["HARKLIGHT_E2E_EVIDENCE"] else { return }
        let url = URL(fileURLWithPath: path).appendingPathComponent("journey.log")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = Data((line + "\n").utf8)
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }
}
