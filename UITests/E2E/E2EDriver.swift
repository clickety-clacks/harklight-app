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

    static func connect() throws -> E2EDriver {
        let env = ProcessInfo.processInfo.environment
        guard let url = env["HARKLIGHT_E2E_DRIVER"].flatMap(URL.init(string:)) else {
            throw XCTSkip("No e2e driver: run the simulator journeys through e2e/run")
        }
        let run = (env["HARKLIGHT_E2E_RUN"] ?? UUID().uuidString)
            .replacingOccurrences(of: " ", with: "-").lowercased()
        var driver = E2EDriver(base: url, run: run + "-" + String(UUID().uuidString.prefix(6)).lowercased())
        let person = "p-" + driver.run
        try driver.verb(["enroll", "person", person])
        driver.person = person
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
