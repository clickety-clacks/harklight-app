import Foundation
import XCTest

/// The simulator journeys' remote control: `e2e/lib/driver.py`, started by
/// `e2e/run` on the Mac. It runs stack fixture verbs and enrolled identities'
/// real Agents for the journey. Everything a journey checks in the app comes
/// from the real Server those verbs and Agents act on.
struct E2EDriver {
    let base: URL
    /// Unique per journey run, so titles and sender ids never collide.
    let run: String
    /// This journey's own person on the main Server, so no other journey's
    /// messages reach its devices.
    var person: String = ""

    static func connect(enrollPerson: Bool = true) throws -> E2EDriver {
        let env = ProcessInfo.processInfo.environment
        guard let url = env["HARKLIGHT_E2E_DRIVER"].flatMap(URL.init(string:)) else {
            throw XCTSkip("No e2e driver: run the simulator journeys through e2e/run")
        }
        let run = (env["HARKLIGHT_E2E_RUN"] ?? UUID().uuidString)
            .replacingOccurrences(of: " ", with: "-").lowercased()
        var driver = E2EDriver(base: url, run: run + "-" + String(UUID().uuidString.prefix(6)).lowercased())
        if enrollPerson {
            let person = "p-" + driver.run
            try driver.verb(["enroll", "person", person])
            driver.person = person
        }
        return driver
    }

    /// The person a command acts for: this journey's own on the main Server,
    /// the Server's first person on another Server, unless one is named.
    func personArgs(_ person: String?, server: String?) -> [String] {
        if let person { return ["--person", person] }
        return server == nil ? ["--person", self.person] : []
    }

    struct Output {
        let status: Int
        let stdout: String
        let stderr: String
        let body: [String: Any]

        /// The last JSON object printed on stdout.
        var json: [String: Any]? {
            for line in stdout.split(separator: "\n").reversed() {
                if let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] {
                    return object
                }
            }
            return try? JSONSerialization.jsonObject(with: Data(stdout.utf8)) as? [String: Any]
        }
    }

    private final class Box: @unchecked Sendable {
        var data: Data?
        var error: (any Error)?
    }

    private func call(_ method: String, _ path: String, _ body: [String: Any]? = nil,
                      timeout: TimeInterval = 330) throws -> [String: Any] {
        var request = URLRequest(url: base.appendingPathComponent(path))
        request.httpMethod = method
        request.timeoutInterval = timeout
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) { data, _, error in
            box.data = data
            box.error = error
            done.signal()
        }.resume()
        done.wait()
        if let error = box.error { throw error }
        return try XCTUnwrap(JSONSerialization.jsonObject(with: box.data ?? Data()) as? [String: Any])
    }

    private func output(_ body: [String: Any]) -> Output {
        Output(status: body["status"] as? Int ?? -1, stdout: body["stdout"] as? String ?? "",
               stderr: body["stderr"] as? String ?? "", body: body)
    }

    func stack() throws -> [String: Any] { try call("GET", "stack") }

    func seenCapabilities() throws -> (api: String, seen: Bool, unseen: Bool) {
        let body = try call("POST", "app-capabilities", ["person": person])
        if let error = body["error"] as? String { throw E2EUIError(error) }
        return (try XCTUnwrap(body["api"] as? String),
                try XCTUnwrap(body["seen"] as? Bool),
                try XCTUnwrap(body["unseen"] as? Bool))
    }

    /// Whether the enrolled app was offered Not pressing, Buried and the open report.
    func importanceFeedbackOffered() throws -> Bool {
        let body = try call("POST", "app-capabilities", ["person": person])
        if let error = body["error"] as? String { throw E2EUIError(error) }
        return try XCTUnwrap(body["importance_feedback"] as? Bool)
    }

    /// Whether the enrolled app's Server stores several active Progress plan steps.
    func progressPlanCurrentStepsOffered() throws -> Bool {
        let body = try call("POST", "app-capabilities", ["person": person])
        if let error = body["error"] as? String { throw E2EUIError(error) }
        return try XCTUnwrap(body["progress_plan_current_steps"] as? Bool)
    }

    /// Whether the enrolled app's Server shows a message's files as cards in the message.
    func messageFilesOffered() throws -> Bool {
        let body = try call("POST", "app-capabilities", ["person": person])
        if let error = body["error"] as? String { throw E2EUIError(error) }
        return try XCTUnwrap(body["message_files"] as? Bool)
    }

    /// Offers Not pressing, Buried and the open report to this journey's person, as
    /// Hosted does for an administrator.
    func turnOnImportanceFeedback(server: String) throws {
        let out = try verb(["importance-feedback", "--server", server, "--person", person, "on"], check: false)
        if out.status != 0, out.stderr.contains("invalid choice") {
            throw XCTSkip("does not apply: the stack under test predates importance feedback")
        }
        if out.status != 0 { throw E2EUIError("stack importance-feedback exited \(out.status): \(out.stderr.suffix(500))") }
    }

    /// What the Server recorded for this journey's person, oldest first.
    func importanceTrace() throws -> [[String: Any]] {
        let body = try call("POST", "importance-trace", ["person": person])
        return try XCTUnwrap(body["rows"] as? [[String: Any]], "importance-trace failed: \(body["stderr"] ?? body)")
    }

    struct ChatState {
        let cursor: UInt64
        let loaded: Bool
        let hasOriginReply: Bool
        let entryIDs: [String]
    }

    func chatState(itemID: String) throws -> ChatState {
        let body = try call("POST", "app-chat-state", ["person": person, "item_id": itemID])
        if let error = body["error"] as? String { throw E2EUIError(error) }
        let entries = try XCTUnwrap(body["entries"] as? [[String: Any]])
        return ChatState(cursor: try XCTUnwrap(body["cursor"] as? NSNumber).uint64Value,
                         loaded: try XCTUnwrap(body["loaded"] as? Bool),
                         hasOriginReply: try XCTUnwrap(body["has_origin_reply"] as? Bool),
                         entryIDs: try entries.map { try XCTUnwrap($0["id"] as? String) })
    }

    @discardableResult
    func verb(_ args: [String], check: Bool = true) throws -> Output {
        let out = output(try call("POST", "verb", ["args": args]))
        if check, out.status != 0 {
            throw E2EUIError("stack \(args.first ?? "") exited \(out.status): \(out.stderr.suffix(500))")
        }
        return out
    }

    @discardableResult
    func agent(_ identity: String, _ args: [String], check: Bool = true) throws -> Output {
        let out = output(try call("POST", "agent", ["identity": identity, "args": args]))
        if check, out.status != 0 {
            throw E2EUIError("agent \(args.first ?? "") exited \(out.status): \(out.stderr.suffix(500))")
        }
        return out
    }

    /// A one-use invitation from `person` (the stack's first person by default)
    /// on `server` (the stack's main Server by default).
    func invitation(person: String? = nil, server: String? = nil) throws -> String {
        var request: [String: Any] = [:]
        if let person = person ?? (server == nil ? self.person : nil) { request["person"] = person }
        if let server { request["server"] = server }
        let body = try call("POST", "invite", request)
        let invitation = try XCTUnwrap(body["invitation"] as? [String: Any],
                                       "owner invite failed: \(body["stderr"] ?? "")")
        return try XCTUnwrap(invitation["join_url"] as? String)
    }

    /// Approves the waiting device and returns its id (the public-key
    /// fingerprint the owner sees), which `owner revoke-device` takes.
    @discardableResult
    func approve(code: String, person: String? = nil, server: String? = nil) throws -> String? {
        let out = try verb(["owner"] + (server.map { ["--server", $0] } ?? []) + personArgs(person, server: server)
                           + ["approve", "--code", code])
        let marker = "Public-key fingerprint: "
        return (out.stdout + "\n" + out.stderr).split(separator: "\n")
            .first { $0.contains(marker) }
            .map { String($0[$0.range(of: marker)!.upperBound...]).trimmingCharacters(in: .whitespaces) }
    }

    /// A new agent sender for `person`, enrolled through the real owner approval.
    func enrollAgent(_ prefix: String, person: String? = nil, server: String? = nil) throws -> E2EUIAgent {
        let name = "\(prefix)-\(run)"
        var args = ["enroll", "agent", name] + personArgs(person, server: server)
        if let server { args += ["--server", server] }
        try verb(args)
        let identity = try findIdentity(name)
        let grant = identity["sender_grant"] as? String ?? "app:e2e/"
        return E2EUIAgent(driver: self, identity: name, senderID: grant + name)
    }

    /// The fixture connects this Agent through the same Hosted account the app signs into.
    func hostedAgent(_ prefix: String) throws -> E2EUIAgent {
        let env = ProcessInfo.processInfo.environment
        let name = try XCTUnwrap(env["HARKLIGHT_HOSTED_FIXTURE_AGENT"])
        let hosted = try XCTUnwrap(try stack()["hosted"] as? [String: Any])
        let identities = try XCTUnwrap(hosted["identities"] as? [String: [String: Any]])
        let identity = try XCTUnwrap(identities[name], "the Hosted stack records its connected Agent")
        guard let email = env["HARKLIGHT_HOSTED_FIXTURE_EMAIL"], identity["email"] as? String == email else {
            throw E2EUIError("the connected Agent must belong to the Hosted sign-in account")
        }
        return E2EUIAgent(driver: self, identity: name, senderID: "\(prefix)-\(run)")
    }

    /// Another Server in this stack started with `env` start-up settings.
    /// With `trustCA`, this simulator trusts the Server's certificate
    /// authority, as a person does for a self-hosted Server they type in.
    func addServer(_ name: String, env: [String] = [], trustCA: Bool = false) throws -> String {
        let body = try call("POST", "server", ["name": name, "env": env, "trust": trustCA])
        if let error = body["error"] as? String { throw E2EUIError(error) }
        return try XCTUnwrap(body["server"] as? String)
    }

    /// The address a person types to sign in to `server`.
    func address(of server: String) throws -> String {
        let servers = try XCTUnwrap(try stack()["servers"] as? [String: Any])
        let entry = try XCTUnwrap(servers[server] as? [String: Any], "no Server \(server) in stack.json")
        let ports = try XCTUnwrap(entry["ports"] as? [String: Any])
        let port = try XCTUnwrap(ports["dashboard"] as? Int, "no dashboard port for \(server)")
        return "https://\(entry["name"] as? String ?? "localhost"):\(port)"
    }

    /// A one-time sign-in code from the person on `server`.
    func signInCode(server: String, person: String? = nil) throws -> String {
        var request: [String: Any] = ["server": server]
        if let person { request["person"] = person }
        let body = try call("POST", "sign-in-code", request)
        return try XCTUnwrap(body["code"] as? String, "owner sign-in-code failed: \(body["stderr"] ?? "")")
    }

    /// Another Server in this stack whose pushes to Apple are captured by a
    /// local stand-in instead of being sent. Returns the Server's name.
    func pushServer(_ name: String = "push") throws -> String {
        let body = try call("POST", "push-server", ["name": name])
        if let error = body["error"] as? String { throw E2EUIError(error) }
        return try XCTUnwrap(body["server"] as? String)
    }

    /// Another Server in this stack, ranked by a local stand-in that gives each
    /// message the score named for its title (0.3 for the rest). This journey's
    /// person becomes the one on that Server. Returns the Server's name.
    mutating func rankingServer(scores: [String: Double]) throws -> String {
        let name = "ranked-\(run.suffix(6))"
        let body = try call("POST", "ranking-server", ["name": name, "person": "ranked-" + person, "scores": scores])
        if let error = body["error"] as? String { throw E2EUIError(error) }
        person = "ranked-" + person
        return try XCTUnwrap(body["server"] as? String)
    }

    /// Every push that Server has sent, as Apple would have received it.
    func pushCaptures(_ server: String = "push") throws -> [[String: Any]] {
        try call("POST", "push-captures", ["server": server])["captures"] as? [[String: Any]] ?? []
    }

    /// Push event names the Server logged, with counts (no values), for a failure report.
    func pushEvents(_ server: String = "push") throws -> [String: Any] {
        try call("POST", "push-captures", ["server": server])["push_events"] as? [String: Any] ?? [:]
    }

    /// Installs the previous release's app, or the candidate, over the installed app.
    func installApp(_ which: String) throws {
        let out = output(try call("POST", "install-app", ["which": which]))
        if out.status != 0 { throw E2EUIError("installing the \(which) app failed: \(out.stderr.suffix(300))") }
    }

    /// Upgrades `server` (default main) to the Server package at `package`, keeping its state.
    func upgradeServer(to package: String, server: String? = nil) throws {
        try verb(["upgrade"] + (server.map { ["--server", $0] } ?? []) + ["--server-package", package])
    }

    /// Delivers a push payload to the app on this simulator, as Apple would.
    func deliverToSimulator(_ payload: [String: Any]) throws {
        let out = output(try call("POST", "simulator-push", ["payload": payload]))
        if out.status != 0 { throw E2EUIError("simctl push exited \(out.status): \(out.stderr.suffix(300))") }
    }

    /// Puts `photo` (a path from the repository root) in the simulator's Photos
    /// library and a file with `text` in its Files app, On My iPhone or iPad.
    func addToSimulator(photo: String? = nil, file name: String? = nil, text: String = "") throws {
        var request: [String: Any] = [:]
        if let photo { request["photo"] = photo }
        if let name { request["file"] = ["name": name, "text": text] }
        let out = output(try call("POST", "simulator-files", request))
        if out.status != 0 { throw E2EUIError("adding files to the simulator failed: \(out.stderr.suffix(300))") }
    }

    /// The version of the main Server under test, from stack.json.
    func serverVersion() throws -> String {
        let servers = try XCTUnwrap(try stack()["servers"] as? [String: Any])
        let main = try XCTUnwrap((servers["main"] ?? servers.values.first) as? [String: Any])
        return try XCTUnwrap(main["version"] as? String)
    }

    func findIdentity(_ name: String) throws -> [String: Any] {
        let servers = try XCTUnwrap(try stack()["servers"] as? [String: Any])
        for case let server as [String: Any] in servers.values {
            for case let person as [String: Any] in (server["people"] as? [String: Any] ?? [:]).values {
                if let identity = (person["identities"] as? [String: Any])?[name] as? [String: Any] {
                    return identity
                }
            }
        }
        throw E2EUIError("no identity \(name) in stack.json")
    }

    func stopServer() throws { try verb(["stop"]) }
    func startServer() throws { try verb(["start"]) }
}

struct E2EUIError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

/// An agent sender in the stack, driven through its real Agent.
struct E2EUIAgent {
    let driver: E2EDriver
    let identity: String
    let senderID: String

    struct Sent {
        let title: String
        let itemID: String
        let raw: [String: Any]
    }

    /// Sends one message with a title unique to this run.
    func send(_ type: String, title: String, body: String = "e2e body", extra: [String] = []) throws -> Sent {
        let unique = "\(title) \(driver.run)"
        let out = try driver.agent(identity, ["send", "--session", "new", "--sender-id", senderID, "--type", type,
                                              "--title", unique, "--body", body] + extra)
        let json = try XCTUnwrap(out.json, "the Agent printed no JSON: \(out.stdout.suffix(300))")
        return Sent(title: unique, itemID: try XCTUnwrap(Self.find(json, "item_id")), raw: json)
    }

    @discardableResult
    func run(_ args: [String]) throws -> E2EDriver.Output { try driver.agent(identity, args) }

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
