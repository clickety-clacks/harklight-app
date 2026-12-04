import Foundation

/// A Setup credential kept only for the lifetime of the confirmation sheet.
/// Deliberately not Codable: ordinary pending sign-in persistence must never hold it.
public struct NativeHostedSignInLink: Sendable {
    public let origin: URL
    let token: String

    public init(url: URL) throws {
        guard let link = URLComponents(url: url, resolvingAgainstBaseURL: false),
              link.scheme == "harklight", link.host == "hosted-signin",
              link.user == nil, link.password == nil, link.port == nil,
              link.path.isEmpty, link.fragment == nil,
              let items = link.queryItems, items.count == 2,
              items.filter({ $0.name == "server" }).count == 1,
              items.filter({ $0.name == "token" }).count == 1,
              let server = items.first(where: { $0.name == "server" })?.value,
              let token = items.first(where: { $0.name == "token" })?.value, !token.isEmpty,
              var origin = URLComponents(string: server),
              origin.scheme == "https", let host = origin.host, !host.isEmpty,
              origin.user == nil, origin.password == nil, origin.query == nil, origin.fragment == nil,
              origin.path.isEmpty || origin.path == "/",
              origin.port.map({ (1...65535).contains($0) }) ?? true else {
            throw URLError(.badURL)
        }
        origin.host = host.lowercased()
        if origin.port == 443 { origin.port = nil }
        origin.path = ""
        guard let normalized = origin.url else { throw URLError(.badURL) }
        self.origin = normalized
        self.token = token
    }
}

public extension NativeSignInAPI {
    /// No token or request body escapes into the returned session material.
    struct HostedSession: Sendable {
        public let proof: NativeSessionProof
        public let result: Result
    }

    func redeemHostedLink(_ link: NativeHostedSignInLink, label: String) async throws -> HostedSession {
        let proof = try NativeSessionProof()
        let signed = try proof.signIn(reference: link.token)
        let fields = ["method": "link_token", "token": link.token, "label": label,
                      "public_key": signed.publicKey, "session_hash": signed.sessionHash,
                      "signature": signed.signature]
        let response = try await transport.send(APIRequest(method: .post, path: "/v2/auth/sign-in",
                                                           body: JSONEncoder().encode(fields)))
        let result = try JSONDecoder().decode(Result.self, from: response.body)
        guard !result.personID.isEmpty, !result.deviceID.isEmpty else { throw URLError(.badServerResponse) }
        return HostedSession(proof: proof, result: result)
    }
}
