import HarklightNativeRelay
import Observation
import SwiftUI
import UIKit

/// The account label on the Setup-link confirmation. When the display name is
/// missing or is the same address as the email, the address is shown once.
func hostedSignInIdentityLabel(displayName: String?, email: String?) -> String {
    let name = displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let address = email?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    var labels: [String] = []
    if !name.isEmpty { labels.append(name) }
    if !address.isEmpty, address.caseInsensitiveCompare(name) != .orderedSame { labels.append(address) }
    return labels.isEmpty ? "the account from Hosted Setup" : labels.joined(separator: " · ")
}

@MainActor
@Observable
final class HostedSignInPresentation: Identifiable {
    enum Stage { case loading, confirm, exchanging, account, accepting, complete, failed, fallback }
    let id = UUID()
    let origin: URL?
    private var link: NativeHostedSignInLink?
    private(set) var stage: Stage = .loading
    private(set) var previousAccount: String?
    private(set) var identity = "the account from Hosted Setup"
    private(set) var message = ""
    private var session: NativeSignInAPI.HostedSession?
    var busy: Bool { stage == .exchanging || stage == .accepting }

    init(url: URL) {
        let parsed = try? NativeHostedSignInLink(url: url)
        link = parsed
        origin = parsed?.origin
    }

    func prepare(launch: NativeAppLaunch) {
        guard stage == .loading, launch.didFinishRestoring else { return }
        let current = launch.activeEnrollmentRecord ?? launch.signedInAccounts.first
        if let current {
            let name = current.savedAccountName ?? current.personID ?? "your current account"
            previousAccount = "\(name) on \(current.signedInOrigin?.host ?? current.host)"
        }
        if link == nil {
            message = "This Setup link is invalid. Get a new link from Setup."
            stage = .failed
        } else {
            stage = .confirm
        }
    }

    func confirm() { stage = .exchanging }
    func accept() { stage = .accepting }
    func fallback() { link = nil; session = nil; stage = .fallback }

    func exchange() async {
        guard let link else { return }
        self.link = nil
        do {
            let transport = try HTTPSClientAPITransport(origin: link.origin)
            defer { transport.close() }
            let session = try await NativeSignInAPI(transport: transport)
                .redeemHostedLink(link, label: UIDevice.current.name)
            try Task.checkCancellation()
            self.session = session
            let result = session.result
            identity = hostedSignInIdentityLabel(displayName: result.displayName, email: result.email)
            stage = previousAccount == nil ? .accepting : .account
        } catch is CancellationError {
            session = nil
        } catch {
            // Never send this error, request body or incoming URL to diagnostics.
            switch (error as? APIError)?.token {
            case .linkExpired: message = "This link has expired. Get a new link from Setup."
            case .linkUsed: message = "This link was already used. Get a new link from Setup."
            case .linkInvalid: message = "This link is invalid for this server. Get a new link from Setup."
            case .notFound: message = "Sign-in from Setup is not available on this server yet."
            default: message = "Sign-in couldn’t be completed. Get a new link from Setup or sign in another way."
            }
            stage = .failed
        }
    }

    func finish(launch: NativeAppLaunch) async {
        guard let origin, let session else { return }
        do {
            try Task.checkCancellation()
            try await launch.acceptHostedSignIn(origin: origin, session: session)
            self.session = nil
            stage = .complete
        } catch {
            self.session = nil
            message = "Your account couldn’t be opened. Sign in another way to continue."
            stage = .failed
        }
    }
}

struct HostedSignInLinkHandler: ViewModifier {
    let launch: NativeAppLaunch
    @State private var presentation: HostedSignInPresentation?

    func body(content: Content) -> some View {
        content
            .onOpenURL { url in
                guard url.scheme == "harklight", url.host == "hosted-signin",
                      presentation?.busy != true else { return }
                presentation = HostedSignInPresentation(url: url)
            }
            .sheet(item: $presentation) { pending in
                HostedSignInSheet(pending: pending, launch: launch)
                    .harklightSheetSurface()
            }
    }
}

struct HostedSignInSheet: View {
    let pending: HostedSignInPresentation
    let launch: NativeAppLaunch
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if pending.stage == .fallback {
                    NativeSharedSignInView(launch: launch, addingAccount: pending.previousAccount != nil,
                        onSignIn: { dismiss() })
                } else {
                    HostedSignInContent(pending: pending, dismiss: { dismiss() })
                }
            }
            .navigationTitle("Sign in to Harklight")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(pending.busy)
                }
            }
        }
        .interactiveDismissDisabled(pending.busy)
        .task(id: launch.didFinishRestoring) { pending.prepare(launch: launch) }
        .task(id: pending.stage) {
            switch pending.stage {
            case .exchanging: await pending.exchange()
            case .accepting: await pending.finish(launch: launch)
            default: break
            }
        }
    }
}

private struct HostedSignInContent: View {
    let pending: HostedSignInPresentation
    let dismiss: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                switch pending.stage {
                case .loading, .exchanging, .accepting:
                    ProgressView("Signing in…")
                case .confirm:
                    Text("Sign in to \(pending.origin?.host ?? "Hosted") as the account from Hosted Setup?")
                        .font(.title2)
                    if let previous = pending.previousAccount {
                        Text("You’re currently using \(previous). Continuing will switch the current account. Your saved accounts will be kept.")
                    }
                    Button("Sign in", action: pending.confirm).buttonStyle(.borderedProminent)
                case .account:
                    Text("Sign in as \(pending.identity)?").font(.title2)
                    if let previous = pending.previousAccount {
                        Text("This will switch from \(previous). Your saved accounts will be kept.")
                    }
                    Text("If you cancel, get a new link from Setup to try again.").font(.footnote)
                    Button("Use this account", action: pending.accept).buttonStyle(.borderedProminent)
                case .complete:
                    Text("Signed in as \(pending.identity)").font(.title2)
                    Button("Done", action: dismiss).buttonStyle(.borderedProminent)
                case .failed:
                    Text(pending.message)
                    Button("Sign in another way", action: pending.fallback).buttonStyle(.borderedProminent)
                case .fallback:
                    EmptyView()
                }
            }
            .padding(24)
            .frame(maxWidth: 480, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }
}

/// One Hosted email challenge, including its first-party cookies and CSRF token.
@MainActor
final class NativeHostedEmailCode {
    struct Account: Decodable, Identifiable {
        let id: String
        let label: String
    }

    enum Verification {
        case complete
        case chooseAccount([Account])
    }

    enum Failure: Error {
        case expired
        case invalidCode
        case invalidAccount
        case unavailable
    }

    private struct Seed: Decodable {
        let csrfToken: String
        let signupURL: URL?

        enum CodingKeys: String, CodingKey {
            case csrfToken = "csrf_token"
            case signupURL = "signup_url"
        }
    }

    private struct Reply: Decodable {
        enum Status: String, Decodable {
            case codeRequested = "code_requested"
            case complete
            case chooseAccount = "choose_account"
        }

        let status: Status
        let transaction: String?
        let accounts: [Account]?
    }

    private struct ErrorReply: Decodable { let error: String }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private let origin: URL
    private let transaction: String
    private let session: URLSession
    private var csrfToken: String?

    init(origin: URL, transaction: String) {
        self.origin = origin
        self.transaction = transaction
        session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    func start() async throws -> URL? {
        let start = endpoint("start").appending(queryItems: [URLQueryItem(name: "transaction", value: transaction)])
        let seed = try await send(URLRequest(url: start), as: Seed.self)
        csrfToken = seed.csrfToken
        return seed.signupURL
    }

    func request(_ email: String) async throws {
        if csrfToken == nil { _ = try await start() }
        let reply = try await post("request", ["email": email])
        guard reply.status == .codeRequested else { throw Failure.unavailable }
    }

    func resend() async throws {
        let reply = try await post("resend", [:])
        guard reply.status == .codeRequested else { throw Failure.unavailable }
    }

    func verify(_ code: String) async throws -> Verification {
        let reply = try await post("verify", ["code": code])
        if reply.status == .chooseAccount, let accounts = reply.accounts, !accounts.isEmpty {
            return .chooseAccount(accounts)
        }
        return try complete(reply)
    }

    func choose(_ account: Account) async throws -> Verification {
        try complete(await post("choose-account", ["account": account.id]))
    }

    private func complete(_ reply: Reply) throws -> Verification {
        guard reply.status == .complete, reply.transaction == transaction else { throw Failure.unavailable }
        return .complete
    }

    private func endpoint(_ action: String) -> URL {
        origin.appending(path: "account/sign-in/native").appending(path: action)
    }

    private func post(_ action: String, _ fields: [String: String]) async throws -> Reply {
        guard let csrfToken else { throw Failure.expired }
        var request = URLRequest(url: endpoint(action))
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(fields)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(csrfToken, forHTTPHeaderField: "X-CSRFToken")
        request.setValue(origin.absoluteString, forHTTPHeaderField: "Origin")
        request.setValue(endpoint("start").absoluteString, forHTTPHeaderField: "Referer")
        return try await send(request, as: Reply.self)
    }

    private func send<Value: Decodable>(_ request: URLRequest, as type: Value.Type) async throws -> Value {
        var request = request
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw Failure.unavailable }
        switch response.statusCode {
        case 200: return try JSONDecoder().decode(type, from: data)
        case 403: throw Failure.expired
        default:
            switch (try? JSONDecoder().decode(ErrorReply.self, from: data))?.error {
            case "flow_expired": throw Failure.expired
            case "invalid_code": throw Failure.invalidCode
            case "invalid_account": throw Failure.invalidAccount
            default: throw Failure.unavailable
            }
        }
    }
}
