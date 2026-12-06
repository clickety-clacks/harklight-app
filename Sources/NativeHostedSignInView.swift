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
private final class HostedSignInPresentation: Identifiable {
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

private struct HostedSignInSheet: View {
    let pending: HostedSignInPresentation
    let launch: NativeAppLaunch
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if pending.stage == .fallback {
                    NativeSharedSignInView(launch: launch, addingAccount: pending.previousAccount != nil,
                        server: pending.origin?.absoluteString ?? "https://app.harklight.net",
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
