import AuthenticationServices
import HarklightNativeRelay
import UIKit
import SwiftUI
#if DEBUG && targetEnvironment(simulator)
import Darwin
#endif

@MainActor
struct NativeEnrollmentView: View {
    let launch: NativeAppLaunch
    @State private var pastedInvitation = ""
    @Environment(\.colorScheme) private var colorScheme
    private var flow: NativeGuidedJoinCoordinator { launch.guidedJoin }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if flow.isShowing {
                        if launch.unconfirmedAccountDepartures.isEmpty {
                            if let warning = launch.unconfirmedDisconnectWarning {
                                Label(warning, systemImage: "exclamationmark.triangle")
                                    .font(.caption).padding(12)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(.hkRaised, in: RoundedRectangle(cornerRadius: 12))
                            }
                        } else {
                            ForEach(launch.unconfirmedAccountDepartures, id: \.archiveID) { departure in
                                UnconfirmedAccountRemovalNotice(launch: launch, departure: departure)
                                    .font(.caption).padding(12)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(.hkRaised, in: RoundedRectangle(cornerRadius: 12))
                            }
                        }
                    }
                    if let message = flow.message {
                        Label(message, systemImage: "info.circle")
                            .font(.caption).padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.hkRaised, in: RoundedRectangle(cornerRadius: 12))
                    }
                    if launch.diagnostics.hasEvents {
                        ShareLink(item: launch.diagnostics.shareText) {
                            Label("Share diagnostic history", systemImage: "square.and.arrow.up")
                        }
                        .accessibilityIdentifier("enrollment-client-diagnostics-share")
                    }
                    content
                    if launch.canReturnToDisconnectedAccount {
                        Button("Back to saved messages") { launch.cancelReconnect() }
                            .buttonStyle(.bordered)
                    }
                    if flow.canOpenInvitationEntry {
                        Button("Use another invitation") { flow.openInvitationEntry() }.buttonStyle(.bordered)
                    }
                    if flow.busy { ProgressView("Contacting the invited server") }
                }
                .padding(20).frame(maxWidth: 620, alignment: .leading)
                .frame(maxWidth: .infinity)
                .foregroundStyle(.hkText)
            }
            .background { Rectangle().fill(.hkBackground).ignoresSafeArea() }
            .navigationTitle(title)
            .toolbar {
                if flow.screen == .confirmation || flow.currentAccount?.isApproved == true {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Not now") { Task { await flow.keepCurrentAccount() } }
                    }
                }
            }
        }
        .tint(HarklightDesignSystem.palette(for: colorScheme).link)
    }

    @ViewBuilder private var content: some View {
        switch flow.screen {
        case .welcome:
            heading("Welcome to Harklight", symbol: "envelope.open")
            NavigationLink {
                FeatureCatalogueView()
            } label: {
                Label("Features", systemImage: "list.bullet.rectangle")
            }
            .accessibilityIdentifier("welcome-features")
            Text("To join a server, open the invitation link its owner sent you on this device.")
            card {
                Text("I got a link").font(.headline)
                Text("Tap the link in the message. It opens here on its own.").foregroundStyle(.hkSecondary)
            }
            card {
                Text("Link won't open?").font(.headline)
                Text("Paste the full invitation the owner sent you. Harklight checks it before you choose Join.")
                SecureField("Full invitation", text: $pastedInvitation)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityLabel("Full invitation")
                primary("Check invitation") {
                    let invitation = pastedInvitation
                    pastedInvitation = ""
                    Task { await flow.pasteInvitation(invitation) }
                }
            }
            Text("Don't have an invitation? Ask the person who runs the server. There is nothing to assemble here first.")
                .font(.footnote).foregroundStyle(.hkSecondary)
        case .verifying:
            heading("Checking the invitation", symbol: "shield")
            Text("Confirming that the invited server is the one this link expects.")
        case .confirmation:
            heading("Join \(flow.invitation?.serverName ?? "this server")?", symbol: "person.badge.plus")
            Text("\(flow.invitation?.approvingOwnerLabel ?? "The owner") invited this device.")
            destination(serverLabel: "Server")
            card {
                labeled("You join as", flow.invitation?.claimedAccountLabel ?? "The invited account")
                Text("This is what the invitation says. The server confirms the account when you join.")
                    .font(.caption).foregroundStyle(.hkSecondary)
            }
            card {
                Text("This device").font(.caption).foregroundStyle(.hkSecondary)
                TextField("Device name", text: Binding(get: { flow.deviceName }, set: { flow.deviceName = $0 }))
                    .accessibilityLabel("This device's name")
            }
            primary("Join") { Task { await flow.join() } }
            Text("Join sends a request to this Server. Its owner reviews it in Connections using the approval code shown next.")
                .font(.footnote).foregroundStyle(.hkSecondary)
        case .joining:
            heading("Joining…", symbol: "person.badge.plus")
            Text("This device creates and keeps its own identity, then sends one join request.")
            Text("Nothing private needs to be shared or typed.").foregroundStyle(.hkSecondary)
        case .pending:
            heading(flow.attempt?.cancellationRequested == true ? "Confirming cancellation" : "Waiting for approval", symbol: "clock")
            if flow.attempt?.cancellationRequested == true {
                Text("Your cancellation is saved. Harklight will not renew this join while it confirms the outcome.")
            } else {
                Text("Waiting for \(flow.invitation?.approvingOwnerLabel ?? "the server owner").")
                Text("On the invited Server, the owner opens Connections and chooses Review and approve under Waiting for your approval. They match this approval code with Code on the device, check the connection name, then choose Approve this connection.")
            }
            requestDetails
            if let code = flow.currentApprovalCode {
                card {
                    Text("Last confirmed approval code").font(.caption).foregroundStyle(.hkSecondary)
                    Text(code).font(.title.monospaced().weight(.bold)).textSelection(.enabled)
                        .accessibilityLabel("Approval code \(code)")
                    if let deadline = flow.attempt?.approvalExpiresAt {
                        Text("Approval window closes \(Date(timeIntervalSince1970: Double(deadline) / 1000), format: .dateTime.month().day().hour().minute()).")
                            .font(.caption).foregroundStyle(.hkSecondary)
                    }
                }
            } else if flow.attempt?.cancellationRequested != true, flow.attempt?.approvalCode != nil {
                Text("The saved approval details have not been confirmed as current. Harklight will refresh this request when it reaches the server.")
                    .foregroundStyle(.hkSecondary)
            }
            primary("Check again") { Task { await flow.retry() } }
            if flow.attempt?.cancellationRequested != true {
                Button("Cancel this request") { Task { await flow.cancelRequest() } }
                    .buttonStyle(.bordered).disabled(flow.busy)
            }
            Text("You can leave Harklight. It remembers this request and picks up where you left off.")
                .font(.footnote).foregroundStyle(.hkSecondary)
        case .unreachable:
            heading("Can't reach the server", symbol: "wifi.slash")
            requestDetails
            Text(flow.attempt == nil ? "No join request has been sent. Check Wi-Fi or cellular, then try again." :
                 "The current approval state could not be checked. Your request and this device's identity are saved. Check Wi-Fi or cellular, then try again.")
            primary("Try again") { Task { await flow.retry() } }
            if flow.attempt != nil {
                Button("Cancel this request") { Task { await flow.cancelRequest() } }
                    .buttonStyle(.bordered).disabled(flow.busy)
            }
            Text(flow.attempt == nil ? "Trying again checks the invited server before you join." :
                 "Trying again continues the same saved request. It will not ask the owner twice.")
                .font(.footnote).foregroundStyle(.hkSecondary)
        case .approvedFinishing:
            heading("Approved, finishing up", symbol: "checkmark.shield")
            Text("The owner approved this device. Harklight is confirming its connection to the server.")
            Text(launch.foregroundConnectProgress?.userFacingMessage ?? "Connecting to the server…")
                .foregroundStyle(.hkSecondary)
            if let progress = launch.foregroundConnectProgress {
                VStack(alignment: .leading, spacing: 8) {
                    if progress.outcome == .connecting { ProgressView() }
                    Text(progress.userFacingMessage)
                        .font(.callout)
                        .accessibilityIdentifier("foreground-connect-progress")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(.hkRaised, in: RoundedRectangle(cornerRadius: 12))
            }
            if let diagnostic = launch.foregroundConnectDiagnostic {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Connection details include the app build, observed phase and queued-operation receipt state. Answers and credentials are excluded.")
                        .font(.footnote).foregroundStyle(.hkSecondary)
                    ShareLink(item: diagnostic.shareText) {
                        Label("Share connection details", systemImage: "square.and.arrow.up")
                    }
                    .accessibilityIdentifier("foreground-connect-diagnostics")
                }
            }
            primary("Try again") { Task { await flow.retry() } }
                .disabled(flow.busy)
        case .connected:
            heading("Connected", symbol: "checkmark.circle")
            Text("\(flow.currentAccount?.deviceLabel ?? flow.deviceName) is now part of \(flow.currentAccount?.serverDisplayName ?? flow.invitation?.serverName ?? "Harklight").")
            Text("Requests for this account will show up here.")
            primary("Continue") { flow.continueConnected() }
        case .notifications:
            heading("Hear about requests when Harklight is closed", symbol: "bell")
            Text("Requests can wait on someone's answer. With notifications on, this device can tell you when one arrives.")
            Text("Without them, you will still see requests when you open Harklight.").foregroundStyle(.hkSecondary)
            primary("Turn on notifications") { Task { await flow.chooseNotifications(true) } }
            Button("Not now") { Task { await flow.chooseNotifications(false) } }.buttonStyle(.bordered)
        case .invitationExpired:
            heading("This invitation expired", symbol: "clock.badge.xmark")
            Text("This invitation cannot add a device now. Ask the owner for a fresh invitation.")
        case .approvalExpired:
            if flow.attempt?.cancellationRequested == true {
                heading("Confirming cancellation", symbol: "clock")
                Text("Your cancellation is saved. Harklight will check again when it can reach the server and will not renew this join.")
                primary("Try again") { Task { await flow.retry() } }
            } else {
                heading("Continuing your join", symbol: "clock.arrow.circlepath")
                Text("The previous approval window ended. Harklight keeps this device's identity and renews the same request when it can reach the server.")
                Text("No new invitation or Join is needed. The owner must still approve this device.")
                primary("Try again") { Task { await flow.retry() } }
                Button("Cancel this request") { Task { await flow.cancelRequest() } }
                    .buttonStyle(.bordered).disabled(flow.busy)
            }
        case .invitationUsed:
            heading("This invitation was already used", symbol: "exclamationmark.shield")
            Text("Each invitation adds one device. If another request was not yours, tell the owner before asking for a new invitation.")
        case .declined:
            heading("The owner declined this device", symbol: "xmark.circle")
            Text("This device was not added. If that was a mistake, ask the owner for a new invitation.")
        case .revoked:
            heading("This device was revoked", symbol: "xmark.shield")
            Text("This request will not be renewed. Ask the owner if this device should join again.")
        case .cancelled:
            heading("Request cancelled", symbol: "xmark.circle")
            Text("The server confirmed cancellation. This device was not added. Ask the owner for a fresh invitation if you want to join later.")
            primary("Done") { Task { await flow.keepCurrentAccount() } }
        case .refused:
            heading("Joining could not be confirmed", symbol: "exclamationmark.shield")
            Text("Ask the owner for help or a new invitation. Your current account has been kept.")
        case .existingAccount:
            if invitesDifferentServer {
                heading("Add an account?", symbol: "person.crop.circle.badge.plus")
            } else {
                heading("This device is already joined", symbol: "person.crop.circle.badge.checkmark")
            }
            card {
                Text("Current account").font(.headline)
                labeled(invitesDifferentServer ? "Current server" : "Server",
                        flow.currentAccount?.serverDisplayName ?? flow.currentAccount?.host ?? "Harklight")
                labeled("Joined as", flow.currentAccount?.savedAccountName ?? "Your account")
            }
            destination(serverLabel: "Invited server")
            if invitesDifferentServer {
                Text("Add account keeps your current account and adds the account from this invitation.")
                Text("Next, name this phone and send a request for the invited Server’s owner to approve.")
                    .foregroundStyle(.hkSecondary)
            }
            primary("Add account") { flow.considerAddingAccount() }
            Button("Keep current account") { Task { await flow.keepCurrentAccount() } }.buttonStyle(.bordered)
        case .replacementConfirmation:
            heading("Replace this account?", symbol: "arrow.triangle.2.circlepath")
            Text("The current server must confirm removing this device before Harklight replaces its account. You would need another invitation to return.")
            primary("Remove and replace") { Task { await flow.confirmReplacement() } }
            Button("Keep current account") { Task { await flow.keepCurrentAccount() } }.buttonStyle(.bordered)
        }
    }

    private var invitesDifferentServer: Bool {
        guard let current = flow.currentAccount, current.isApproved,
              let invited = flow.invitation?.deviceURL else { return false }
        return invited.host?.lowercased() != current.host.lowercased() ||
            (invited.port ?? 443) != current.relayPort
    }

    private var title: String {
        switch flow.screen {
        case .welcome: return "Harklight"
        case .connected: return "Connected"
        case .notifications: return "Notifications"
        case .confirmation, .verifying, .invitationExpired, .invitationUsed, .refused,
             .existingAccount, .replacementConfirmation: return "Invitation"
        default: return "Joining"
        }
    }

    private func destination(serverLabel: String) -> some View {
        card {
            labeled(serverLabel, flow.invitation?.serverName ?? "Invited server")
            labeled("Verified address", verifiedInvitationAddress)
            Text("This address is the server the invitation expects. The account name is a claim until the server confirms it.")
                .font(.caption).foregroundStyle(.hkSecondary)
        }
    }

    private var verifiedInvitationAddress: String {
        guard let url = flow.invitation?.enrollmentURL, let host = url.host else { return "" }
        if let port = url.port, port != 443 { return "\(host):\(port)" }
        return host
    }

    private var requestDetails: some View {
        card {
            labeled("Server", flow.invitation?.serverName ?? "Invited server")
            labeled("Device", flow.attempt?.deviceLabel ?? flow.deviceName)
            labeled("Joining as", flow.invitation?.claimedAccountLabel ?? "The invited account")
        }
    }

    private func heading(_ title: String, symbol: String) -> some View {
        Label {
            Text(title).harklightType(.messageTitle)
        } icon: {
            Image(systemName: symbol).font(.title3)
        }
    }

    private func labeled(_ caption: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(caption).font(.caption).foregroundStyle(.hkSecondary)
            Text(value)
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12, content: content)
            .frame(maxWidth: .infinity, alignment: .leading).padding(16)
            .background(.hkRaised, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.hkLine, lineWidth: 1))
    }

    private func primary(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).foregroundStyle(HarklightDesignSystem.palette(for: colorScheme).onInverse)
        }
        .buttonStyle(.borderedProminent)
        .tint(HarklightDesignSystem.palette(for: colorScheme).inverse)
        .buttonBorderShape(.capsule).disabled(flow.busy)
    }
}

struct UnconfirmedAccountRemovalNotice: View {
    let launch: NativeAppLaunch
    let departure: NativeAccountDeparture

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let warning = departure.unconfirmedRemovalNotice {
                Label(warning, systemImage: "exclamationmark.triangle")
            }
            Button(launch.isDisconnectBusy(for: departure) ? "Retrying removal…" : "Retry removal") {
                Task { await launch.retryDisconnectRemoval(for: departure) }
            }
            .buttonStyle(.bordered)
            .disabled(launch.isDisconnectBusy(for: departure) ||
                      !launch.canRetryUnconfirmedDisconnectRemoval(for: departure))
            if let message = launch.disconnectRemovalMessage(for: departure) {
                Text(message).foregroundStyle(.hkSecondary)
            }
        }
    }
}

@MainActor
struct NativeSharedSignInView: View {
    private enum Step {
        case email
        case code
        case account([NativeHostedEmailCode.Account])
        case finishing
        case standalone
        case invitation
    }

    let launch: NativeAppLaunch
    var addingAccount = false
    var onSignIn: (() -> Void)?
    @State private var step = Step.email
    @State private var email = ""
    @State private var code = ""
    @State private var attempt: NativeHostedEmailCode?
    @State private var pending: NativePendingSignIn?
    @State private var showingAccounts = false
    @State private var passkeyAvailable = false
    @State private var companyAvailable = false
    @State private var requestedCompanySignIn = false
    @State private var signupURL: URL?
    @State private var passkeyTask: Task<Void, Never>?
    @State private var canResumeSignIn = false
    @State private var busy = false
    @State private var message: String?
    @FocusState private var focus: Field?

    private enum Field { case email, code }

    private var origin: URL {
#if DEBUG
        let process = ProcessInfo.processInfo
        if process.arguments.contains("--harklight-test-real-sign-in"),
           let value = process.environment[addingAccount ? "HARKLIGHT_SIGN_IN_TEST_ADD_ORIGIN"
                                                           : "HARKLIGHT_SIGN_IN_TEST_ORIGIN"],
           let url = URL(string: value), url.scheme == "https" {
            return url
        }
#endif
        return NativeHostedOrigin.production
    }

    var body: some View {
        ZStack {
            switch step {
            case .email:
                NativeSignInPage(title: "Sign in", outsideCard: { signInOptions }) {
                    emailForm
                        .task { await prepareSignup() }
                }
            case .code:
                NativeSignInPage(title: "Enter your sign-in code") {
                    codeForm
                    NativeSignInFooter { backButton }
                }
            case let .account(accounts):
                NativeSignInPage(title: "Choose an account") {
                    VStack(spacing: 0) {
                        ForEach(accounts) { account in
                            NativeSignInOption(account.label, detail: nil, symbol: "person.crop.circle") {
                                run {
                                    guard let attempt else { throw URLError(.badServerResponse) }
                                    try await advance(attempt.choose(account))
                                }
                            }
                            if account.id != accounts.last?.id { Divider() }
                        }
                    }
                    .background(.hkGroup, in: RoundedRectangle(cornerRadius: 24))
                    NativeSignInFooter { backButton }
                    status
                }
            case .finishing:
                NativeSignInPage(title: "Sign in") {
                    if busy {
                        ProgressView("Opening your account…")
                    } else {
                        primary("Try again") { run(finish) }
                        status
                        NativeSignInFooter { backButton }
                    }
                }
            case .standalone:
                NativeStandaloneSignInView(launch: launch, addingAccount: addingAccount,
                                           close: reset,
                                           onSignIn: {
                                               reset()
                                               onSignIn?()
                                           })
            case .invitation:
                NativeSignInInvitationEntry(launch: launch, addingAccount: addingAccount, close: reset)
            }
        }
        .sheet(isPresented: $showingAccounts) {
            NavigationStack {
                List(launch.signedInAccounts, id: \.accountIdentity) { account in
                    Button(account.savedAccountName ?? account.serverDisplayName ?? account.host) {
                        showingAccounts = false
                        run { try await launch.switchAccount(to: account) }
                    }
                }
                .navigationTitle("Switch account")
                .toolbar { Button("Done") { showingAccounts = false } }
            }
        }
        .disabled(busy)
        .onDisappear { passkeyTask?.cancel() }
        .task(id: origin) {
            let methods = (try? await launch.hostedSignInMethods(origin: origin)) ?? []
            guard !Task.isCancelled else { return }
            passkeyAvailable = methods.contains(.passkey)
            companyAvailable = methods.contains(.company)
        }
        .task {
            updateInterruptedSignIn()
        }
        .task(id: requestedCompanySignIn) {
            guard requestedCompanySignIn, !busy else { return }
            busy = true
            message = nil
            await perform {
                try await signInWithBrowser(method: .company)
            }
            requestedCompanySignIn = false
        }
    }

    private var signInOptions: some View {
        VStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Other ways to sign in")
                    .font(.footnote.weight(.medium)).foregroundStyle(.hkSecondary).padding(.leading, 4)
                VStack(spacing: 0) {
                    if canResumeSignIn {
                        NativeSignInOption("Continue previous sign-in", detail: "Pick up where you left off", symbol: "arrow.clockwise") { run(resumeSignIn) }
                        Divider()
                    }
                    if companyAvailable {
                        NativeSignInOption("Sign in with your company", detail: "Use your company’s sign-in link", symbol: "building.2") {
                            requestedCompanySignIn = true
                        }
                        .accessibilityIdentifier("sign-in-company")
                        Divider()
                    }
                    NativeSignInOption("Sign in to a Server", detail: "A Server you or your team hosts", symbol: "server.rack") {
                        focus = nil
                        step = .standalone
                    }
                    Divider()
                    NativeSignInOption("Sign in with an invite", detail: "Paste an invitation link", symbol: "ticket") {
                        focus = nil
                        step = .invitation
                    }
                    if !addingAccount, !launch.signedInAccounts.isEmpty {
                        Divider()
                        NativeSignInOption("Switch account", detail: UIDevice.current.userInterfaceIdiom == .pad ? "Already signed in on this iPad" : "Already signed in on this iPhone", symbol: "person.crop.circle") { showingAccounts = true }
                    }
                }
                .background(.hkGroup, in: RoundedRectangle(cornerRadius: 24))
                .overlay { RoundedRectangle(cornerRadius: 24).stroke(.hkLine, lineWidth: 1) }
            }
            if signupURL != nil {
                NativeSignInSignup { passkeyTask = run(signUp) }
            }
        }
    }

    private var emailForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Email address").font(.footnote.weight(.semibold)).foregroundStyle(.hkSecondary)
            TextField("you@example.com", text: $email, prompt: Text("you@example.com").foregroundStyle(HarklightColor(token: .placeholder)))
                .accessibilityLabel("Email address")
                .accessibilityIdentifier("sign-in-email")
                .keyboardType(.emailAddress)
                .textContentType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .modifier(NativeSignInField(focused: focus == .email))
                .focused($focus, equals: .email)
            primary("Email me a code") {
                if email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { focus = .email }
                else { run(requestCode) }
            }
            status
            if passkeyAvailable {
                HStack(spacing: 14) {
                    Rectangle().fill(.hkLine).frame(height: 1)
                    Text("or").font(.footnote).foregroundStyle(.hkSecondary)
                    Rectangle().fill(.hkLine).frame(height: 1)
                }.padding(.vertical, 4)
                Button {
                    passkeyTask = run {
                        defer { passkeyTask = nil }
                        try await signInWithPasskey()
                    }
                } label: {
                    Label("Use a passkey", systemImage: "person.badge.key")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(NativeSignInButtonStyle(outlined: true))
            }
        }
    }

    private var codeForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("If you can sign in with that address, we’ll email you a code.")
                .font(.subheadline).multilineTextAlignment(.center)
                .frame(maxWidth: .infinity).foregroundStyle(.hkSecondary)
                .padding(.bottom, 14)
            Text("Sign-in code").font(.footnote.weight(.semibold)).foregroundStyle(.hkSecondary)
            SecureField("Sign-in code", text: $code, prompt: Text("Sign-in code").foregroundStyle(HarklightColor(token: .placeholder)))
                .accessibilityIdentifier("sign-in-code")
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .modifier(NativeSignInField(focused: focus == .code))
                .focused($focus, equals: .code)
            primary("Sign in") {
                if code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { focus = .code; return }
                run {
                    guard let attempt else { throw URLError(.badServerResponse) }
                    try await advance(attempt.verify(code.trimmingCharacters(in: .whitespacesAndNewlines)))
                }
            }
            status
            Button("Send a new code") {
                run {
                    guard let attempt else { throw URLError(.badServerResponse) }
                    try await attempt.resend()
                    code = ""
                }
            }
            .fontWeight(.semibold).foregroundStyle(HarklightColor(token: .link))
            .frame(maxWidth: .infinity, minHeight: 44)
        }
    }

    private var backButton: some View {
        Button(action: reset) { Label("Sign-in options", systemImage: "chevron.left") }
            .buttonStyle(.borderless)
    }

    @ViewBuilder private var status: some View {
        if let message {
            NativeSignInNotice(message: message)
            if launch.diagnostics.hasEvents {
                ShareLink(item: launch.diagnostics.shareText) {
                    Label("Share diagnostic history", systemImage: "square.and.arrow.up")
                }
                .accessibilityIdentifier("enrollment-client-diagnostics-share")
            }
        }
    }

    private func primary(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).frame(maxWidth: .infinity)
        }
        .buttonStyle(NativeSignInButtonStyle())
    }

    private func prepareSignup() async {
        // Preparing signup must not replace an interrupted sign-in saved on disk.
        do {
            let pending = try await launch.beginSharedSignIn(origin: origin, rememberMethod: false,
                allowsLegacyRecovery: false, addingAccount: addingAccount, persist: false)
            let attempt = NativeHostedEmailCode(origin: origin, transaction: pending.transaction.reference)
            let url = try await attempt.start()
            try Task.checkCancellation()
            signupURL = url
        } catch { signupURL = nil }
    }

    private func signUp() async throws {
        focus = nil
        let pending = try await launch.beginSharedSignIn(origin: origin, rememberMethod: false,
            allowsLegacyRecovery: false, addingAccount: addingAccount, persist: false)
        let attempt = NativeHostedEmailCode(origin: origin, transaction: pending.transaction.reference)
        let url = try await attempt.start()
        try Task.checkCancellation()
        signupURL = url
        guard let url else { return }
        try launch.saveSharedSignIn(pending)
        let callback: URL
#if DEBUG && targetEnvironment(simulator)
        if SignupBrowserFixtureTransport.signupEnabled {
            callback = try await SignupBrowserFixtureTransport.shared.authenticate(
                url, origin: origin, matchesCallback: pending.transaction.matchesCallback)
        } else {
            callback = try await NativeSignInSheet().authenticate(url)
        }
#else
        callback = try await NativeSignInSheet().authenticate(url)
#endif
        try Task.checkCancellation()
        guard pending.transaction.matchesCallback(callback) else { throw URLError(.badServerResponse) }
        self.pending = pending
        step = .finishing
        try await finish()
    }

    private func requestCode() async throws {
        focus = nil
        let pending = try await launch.beginSharedSignIn(origin: origin, rememberMethod: false,
                                                          allowsLegacyRecovery: false,
                                                          addingAccount: addingAccount,
                                                          email: email.trimmingCharacters(in: .whitespacesAndNewlines))
        let attempt = NativeHostedEmailCode(origin: origin, transaction: pending.transaction.reference)
        try await attempt.request(email.trimmingCharacters(in: .whitespacesAndNewlines))
        self.pending = pending
        self.attempt = attempt
        step = .code
    }

    private func signInWithPasskey() async throws {
        try await signInWithBrowser(method: .passkey)
    }

    private func signInWithBrowser(method: NativeSignInMethod) async throws {
        focus = nil
        let pending = try await launch.beginSharedSignIn(origin: origin, rememberMethod: false,
                                                         allowsLegacyRecovery: false,
                                                         addingAccount: addingAccount)
        try Task.checkCancellation()
        guard let url = pending.transaction.sheetURL(origin: origin, method: method) else {
            throw URLError(.badURL)
        }
        let callback: URL
#if DEBUG && targetEnvironment(simulator)
        if method == .company, SignupBrowserFixtureTransport.signupEnabled {
            callback = try await SignupBrowserFixtureTransport.shared.authenticate(
                url, origin: origin, matchesCallback: pending.transaction.matchesCallback)
        } else {
            callback = try await NativeSignInSheet().authenticate(url)
        }
#else
        callback = try await NativeSignInSheet().authenticate(url)
#endif
        try Task.checkCancellation()
        guard pending.transaction.matchesCallback(callback) else {
            throw URLError(.badServerResponse)
        }
        self.pending = pending
        step = .finishing
        try await finish()
    }

    private func resumeSignIn() async throws {
        focus = nil
        if try await launch.retrySharedSignIn(origin: origin, addingAccount: addingAccount) {
            reset()
            onSignIn?()
        } else {
            message = "This sign-in expired. Request a new code."
        }
    }

    private func updateInterruptedSignIn() {
        canResumeSignIn = launch.hasInterruptedSignIn(origin: origin, addingAccount: addingAccount)
    }

    private func advance(_ result: NativeHostedEmailCode.Verification) async throws {
        focus = nil
        switch result {
        case .complete:
            attempt = nil
            code = ""
            step = .finishing
            try await finish()
        case let .chooseAccount(accounts):
            code = ""
            step = .account(accounts)
        }
    }

    private func finish() async throws {
        guard let pending else { throw URLError(.badServerResponse) }
        try await launch.finishSharedSignIn(pending)
        reset()
        onSignIn?()
    }

    private func reset() {
        focus = nil
        attempt = nil
        pending = nil
        code = ""
        message = nil
        signupURL = nil
        step = .email
    }

    @discardableResult
    private func run(_ operation: @escaping @MainActor () async throws -> Void) -> Task<Void, Never>? {
        guard !busy else { return nil }
        busy = true
        message = nil
        return Task { @MainActor in await perform(operation) }
    }

    private func perform(_ operation: @MainActor () async throws -> Void) async {
        defer {
            busy = false
            updateInterruptedSignIn()
        }
        do { try await operation() }
        catch is CancellationError {}
        catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {}
        catch NativeHostedEmailCode.Failure.expired {
            reset()
            message = "This sign-in expired. Request a new code."
        } catch NativeHostedEmailCode.Failure.invalidCode {
            message = "That code didn’t work. Check the code or request a new one."
        } catch NativeHostedEmailCode.Failure.invalidAccount {
            reset()
            message = "That account is unavailable. Request a new code to try again."
        } catch {
            launch.diagnostics.record(area: .connection, phase: .approvedConnection,
                                      transition: .failed, error: error)
            message = "Sign-in couldn’t be completed. Try again."
        }
    }
}

@MainActor

private struct NativeSignInServerDestination: View {
    let origin: URL

    var body: some View {
        Label(origin.absoluteString, systemImage: "server.rack")
            .font(.subheadline)
            .padding(.horizontal, 14).padding(.vertical, 7)
            .background(.hkGroup, in: Capsule())
            .frame(maxWidth: .infinity)
            .foregroundStyle(.hkSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("sign-in-server-destination")
    }
}
private struct NativeStandaloneSignInView: View {
    let launch: NativeAppLaunch
    let addingAccount: Bool
    let close: () -> Void
    let onSignIn: () -> Void

    @FocusState private var field: Field?
    private enum Field { case server, code }
    @State private var server = ""
    @State private var origin: URL?
    @State private var code = ""
    private enum Action: Equatable { case discover, ownerCode, company, resume }
    @State private var requestedAction: Action?
    @State private var methods: [NativeSignInMethod] = []
    @State private var canResumeSignIn = false
    @State private var message: String?

    var body: some View {
        NativeSignInPage(title: origin == nil || !methods.contains(.ownerCode)
                         ? "Sign in to a Server" : "Enter your sign-in code") {
            if let origin {
                NativeSignInServerDestination(origin: origin)
                if methods.contains(.ownerCode) {
                    codeForm
                }
                if methods.contains(.company) {
                    NativeSignInOption("Sign in with your company", detail: "Use this Server’s company sign-in", symbol: "building.2") {
                        requestedAction = .company
                    }
                    .accessibilityIdentifier("sign-in-server-company")
                }
                if canResumeSignIn {
                    Button("Continue previous sign-in") { requestedAction = .resume }
                }
            } else {
                serverForm
            }
            if let message {
                NativeSignInNotice(message: message)
            }
            NativeSignInFooter {
                Button(action: goBack) { Label(origin == nil ? "Sign-in options" : "Change server", systemImage: "chevron.left") }
            }
        }
        .disabled(requestedAction != nil)
        .task(id: requestedAction) {
            guard let action = requestedAction else { return }
            await perform(action)
        }
    }

    private var serverForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Enter the HTTPS address you use to open your server’s dashboard.")
                .foregroundStyle(.hkSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("HTTPS dashboard address").font(.footnote.weight(.semibold)).foregroundStyle(.hkSecondary)
            TextField("https://harklight.example.com", text: $server, prompt: Text("https://harklight.example.com").foregroundStyle(HarklightColor(token: .placeholder)))
                .accessibilityLabel("HTTPS dashboard address")
                .accessibilityIdentifier("sign-in-server")
                .focused($field, equals: .server)
                .keyboardType(.URL)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .modifier(NativeSignInField(focused: field == .server))
            primary("Continue") {
                if server.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { field = .server }
                else { requestedAction = .discover }
            }
        }
    }

    private var codeForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Enter the one-time sign-in code issued by the owner of this server.")
                .foregroundStyle(.hkSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("One-time sign-in code").font(.footnote.weight(.semibold)).foregroundStyle(.hkSecondary)
            SecureField("One-time sign-in code", text: $code, prompt: Text("One-time sign-in code").foregroundStyle(HarklightColor(token: .placeholder)))
                .accessibilityIdentifier("sign-in-code")
                .focused($field, equals: .code)
                .textContentType(.oneTimeCode)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .modifier(NativeSignInField(focused: field == .code))
            primary("Sign in") {
                if code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { field = .code }
                else { requestedAction = .ownerCode }
            }
        }
    }

    private func primary(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).frame(maxWidth: .infinity) }
            .buttonStyle(NativeSignInButtonStyle())
    }

    private func goBack() {
        guard origin != nil else { close(); return }
        origin = nil
        methods = []
        canResumeSignIn = false
        code = ""
        message = nil
    }

    private func discover() async throws {
        let address = server.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: address) else { throw URLError(.badURL) }
        components.host = components.host?.lowercased()
        if components.port == 443 { components.port = nil }
        if components.path == "/" { components.path = "" }
        guard let destination = components.url else { throw URLError(.badURL) }
        let transport = try HTTPSClientAPITransport(origin: destination)
        defer { transport.close() }
        let methods = try await NativeSignInAPI(transport: transport).methods()
        try Task.checkCancellation()
        guard methods.contains(.ownerCode) || methods.contains(.company) else {
            message = "This server doesn’t offer sign-in with a code. Return to sign-in options to use a full invitation."
            return
        }
        self.methods = methods
        origin = destination
    }

    private func resumeSignIn(at origin: URL) async throws {
        let resumed = try await launch.retrySharedSignIn(origin: origin, addingAccount: addingAccount)
        try Task.checkCancellation()
        if resumed {
            onSignIn()
        } else {
            message = "This sign-in expired. Ask the server owner for a new code."
        }
    }

    private func signIn(to origin: URL) async throws {
        let attempt = try await launch.beginSharedSignIn(origin: origin, rememberMethod: false,
                                                         allowsLegacyRecovery: !addingAccount,
                                                         addingAccount: addingAccount)
        try Task.checkCancellation()
        try await launch.finishSharedSignIn(attempt, code: code.trimmingCharacters(in: .whitespacesAndNewlines))
        try Task.checkCancellation()
        onSignIn()
    }

    private func signInWithCompany(at origin: URL) async throws {
        field = nil
        let pending = try await launch.beginSharedSignIn(origin: origin, rememberMethod: false,
                                                         allowsLegacyRecovery: false,
                                                         addingAccount: addingAccount)
        try Task.checkCancellation()
        guard let url = pending.transaction.sheetURL(origin: origin, method: .company, context: .server) else {
            throw URLError(.badURL)
        }
        let callback: URL
#if DEBUG && targetEnvironment(simulator)
        if SignupBrowserFixtureTransport.signupEnabled {
            callback = try await SignupBrowserFixtureTransport.shared.authenticate(
                url, origin: origin, matchesCallback: pending.transaction.matchesCallback)
        } else {
            callback = try await NativeSignInSheet().authenticate(url)
        }
#else
        callback = try await NativeSignInSheet().authenticate(url)
#endif
        try Task.checkCancellation()
        guard pending.transaction.matchesCallback(callback) else { throw URLError(.badServerResponse) }
        try await launch.finishSharedSignIn(pending)
        onSignIn()
    }

    private func perform(_ action: Action) async {
        message = nil
        defer {
            requestedAction = nil
            if !Task.isCancelled, let origin {
                canResumeSignIn = launch.hasInterruptedSignIn(origin: origin, addingAccount: addingAccount)
            }
        }
        do {
            switch action {
            case .discover: try await discover()
            case .ownerCode:
                if let origin { try await signIn(to: origin) }
            case .company:
                if let origin { try await signInWithCompany(at: origin) }
            case .resume:
                if let origin { try await resumeSignIn(at: origin) }
            }
        } catch where Task.isCancelled {}
        catch is CancellationError {}
        catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {}
        catch {
            launch.diagnostics.record(area: .connection, phase: .approvedConnection,
                                      transition: .failed, error: error)
            if origin == nil {
                message = "Couldn’t open that HTTPS dashboard. Check its address, or return to sign-in options to use a full invitation."
            } else if action == .company {
                message = "Company sign-in couldn’t be completed. Try again or use another sign-in option."
            } else {
                message = "Sign-in couldn’t be completed. Check your code or ask the server owner for a fresh one."
            }
        }
    }
}

/// The sign-in steps share the approved compact layout and regular-width card.
private struct NativeSignInPage<Content: View, Outside: View>: View {
    let title: LocalizedStringKey
    let content: Content
    let outsideCard: Outside
    let hasOutsideCard: Bool

    init(title: LocalizedStringKey, @ViewBuilder outsideCard: () -> Outside, @ViewBuilder content: () -> Content) {
        self.title = title
        self.outsideCard = outsideCard()
        self.content = content()
        hasOutsideCard = true
    }

    init(title: LocalizedStringKey, @ViewBuilder content: () -> Content) where Outside == EmptyView {
        self.title = title
        outsideCard = EmptyView()
        self.content = content()
        hasOutsideCard = false
    }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var keyboardViewportHeight: CGFloat?

    private var managesKeyboard: Bool { sizeClass == .regular }

    var body: some View {
        GeometryReader { geometry in
            let regular = managesKeyboard && geometry.size.width >= 600
            ScrollView {
                VStack(spacing: 26) {
                    Image("HarklightLockup")
                        .renderingMode(.template)
                        .resizable().scaledToFit()
                        .frame(height: regular ? 40 : 36)
                        .accessibilityLabel("Harklight")
                    VStack(spacing: 26) {
                        NativeSignInHeading(title: title)
                        VStack(alignment: .leading, spacing: 20) { content }
                    }
                    .padding(.horizontal, regular ? 36 : 0)
                    .padding(.top, regular ? 32 : 0)
                    .padding(.bottom, regular ? 36 : 0)
                    .background {
                        if regular {
                            RoundedRectangle(cornerRadius: 24).fill(.hkPanel)
                                .overlay { RoundedRectangle(cornerRadius: 24).stroke(.hkLine, lineWidth: 1) }
                        }
                    }
                    if hasOutsideCard {
                        outsideCard.padding(.top, regular ? 2 : 6)
                    }
                }
                .frame(maxWidth: regular ? 440 : 520)
                .padding(.horizontal, 24)
                .padding(.top, regular ? 28 : 36)
                .padding(.bottom, regular ? 96 : 24)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height,
                       alignment: regular ? .center : .top)
            }
            // Preserve the card's position while giving the scroll view a viewport above the keyboard.
            .frame(height: managesKeyboard ? (keyboardViewportHeight ?? geometry.size.height) : geometry.size.height, alignment: .top)
            .scrollDismissesKeyboard(managesKeyboard ? .never : .interactively)
            .background(alignment: .top) {
                if managesKeyboard {
                    NativeSignInKeyboardViewport(height: $keyboardViewportHeight)
                        .frame(height: geometry.size.height)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
        }
        .ignoresSafeArea(managesKeyboard ? .keyboard : [], edges: .bottom)
        .foregroundStyle(.hkText)
        .background { Rectangle().fill(.hkBackground).ignoresSafeArea() }
        .tint(HarklightDesignSystem.palette(for: colorScheme).link)
    }
}

/// UIKit supplies the visible viewport even when a keyboard was already open as a step appeared.
private struct NativeSignInKeyboardViewport: UIViewRepresentable {
    @Binding var height: CGFloat?

    func makeUIView(context: Context) -> NativeSignInKeyboardViewportView {
        NativeSignInKeyboardViewportView()
    }

    func updateUIView(_ view: NativeSignInKeyboardViewportView, context: Context) {
        view.onHeight = { height = $0 }
    }
}

private final class NativeSignInKeyboardViewportView: UIView {
    var onHeight: ((CGFloat) -> Void)?
    private let viewport = UIView()
    private var previousHeight: CGFloat?

    init() {
        super.init(frame: .zero)
        viewport.translatesAutoresizingMaskIntoConstraints = false
        addSubview(viewport)
        NSLayoutConstraint.activate([
            viewport.topAnchor.constraint(equalTo: topAnchor),
            viewport.leadingAnchor.constraint(equalTo: leadingAnchor),
            viewport.trailingAnchor.constraint(equalTo: trailingAnchor),
            viewport.bottomAnchor.constraint(equalTo: keyboardLayoutGuide.topAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let height = viewport.bounds.height
        guard previousHeight != height else { return }
        previousHeight = height
        DispatchQueue.main.async { [weak self] in self?.onHeight?(height) }
    }
}

private struct NativeSignInSignup: View {
    let action: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 6))
        layout {
            Text("New to Harklight?").foregroundStyle(.hkSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Sign up", action: action)
                .fontWeight(.semibold).foregroundStyle(HarklightColor(token: .link))
                .frame(minHeight: 44)
                .accessibilityIdentifier("hosted-sign-up")
        }
        .font(.subheadline).multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, minHeight: 44)
    }
}

private struct NativeSignInHeading: View {
    let title: LocalizedStringKey
    var body: some View {
        Text(title).harklightType(.screenTitle)
            .multilineTextAlignment(.center).frame(maxWidth: .infinity)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct NativeSignInOption: View {
    let title: String
    let detail: String?
    let symbol: String
    let action: () -> Void

    init(_ title: String, detail: String?, symbol: String, action: @escaping () -> Void) {
        self.title = title; self.detail = detail; self.symbol = symbol; self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: symbol).font(.title3).foregroundStyle(.hkSecondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.callout).foregroundStyle(.hkText)
                    if let detail { Text(detail).font(.footnote).foregroundStyle(.hkSecondary) }
                }.frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.hkSecondary)
            }
            .padding(.horizontal, 18).padding(.vertical, 10)
            .frame(minHeight: 62)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityHint(detail ?? "")
    }
}

private struct NativeSignInFooter<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(spacing: 8) {
            Divider()
            content.font(.body.weight(.semibold))
                .foregroundStyle(HarklightColor(token: .link))
                .frame(maxWidth: .infinity, minHeight: 44)
        }
    }
}

private struct NativeSignInField: ViewModifier {
    var focused = false
    @Environment(\.colorScheme) private var colorScheme
    func body(content: Content) -> some View {
        let palette = HarklightDesignSystem.palette(for: colorScheme)
        content
            .textFieldStyle(.plain)
            .padding(.horizontal, 16).padding(.vertical, 14)
            .frame(minHeight: HarklightDesignSystem.shape(.signInControlHeight))
            .background(.hkField, in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .stroke(focused ? palette.link : palette.fieldLine, lineWidth: focused ? 2 : 1)
            }
    }
}

private struct NativeSignInButtonStyle: ButtonStyle {
    var outlined = false
    @Environment(\.colorScheme) private var colorScheme
    func makeBody(configuration: Configuration) -> some View {
        let palette = HarklightDesignSystem.palette(for: colorScheme)
        configuration.label
            .font(.body.weight(.semibold))
            .padding(.horizontal, 16).padding(.vertical, 14)
            .frame(maxWidth: .infinity, minHeight: HarklightDesignSystem.shape(.signInControlHeight))
            .foregroundStyle(outlined ? palette.link : palette.onAccent)
            .background {
                Capsule().fill(outlined ? Color.clear : palette.accentFill)
            }
            .overlay {
                Capsule().stroke(outlined ? palette.link : Color.clear, lineWidth: outlined ? 1.5 : 1)
            }
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

private struct NativeSignInNotice: View {
    let message: String
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        let palette = HarklightDesignSystem.palette(for: colorScheme)
        Label {
            Text(message).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.circle").foregroundStyle(palette.coral)
        }
            .font(.footnote).padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.typeTint(.error), in: RoundedRectangle(cornerRadius: 12))
    }
}

/// Resolves the link type before handing it to its existing sign-in or enrollment flow.
struct NativeSignInInvitationEntry: View {
    let launch: NativeAppLaunch
    var addingAccount = false
    let close: () -> Void

    @Environment(\.openURL) private var openURL
    @FocusState private var invitationFocused: Bool
    @State private var invitation = ""
    @State private var message: String?
    @State private var hostedSignIn: HostedSignInPresentation?

    var body: some View {
        NativeSignInPage(title: "Sign in with an invite") {
            if addingAccount {
                Text("Paste the full phone invitation from the owner of the account you want to add.")
                    .foregroundStyle(.hkSecondary)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Invitation link").font(.footnote.weight(.semibold)).foregroundStyle(.hkSecondary)
                SecureField("Paste the full link", text: $invitation, prompt: Text("Paste the full link").foregroundStyle(HarklightColor(token: .placeholder)))
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .focused($invitationFocused)
                    .modifier(NativeSignInField(focused: invitationFocused))
                    .accessibilityLabel("Invitation link")
            }
            Button {
                if invitation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { invitationFocused = true }
                else { continueWithInvitation() }
            } label: {
                Label("Check invitation", systemImage: "arrow.right")
                    .labelStyle(.titleAndIcon)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(NativeSignInButtonStyle())
            .accessibilityIdentifier("sign-in-invitation-continue")
            if let message { NativeSignInNotice(message: message) }
            NativeSignInFooter {
                Button(action: close) { Label("Sign-in options", systemImage: "chevron.left") }
            }
        }
        .sheet(item: $hostedSignIn) { pending in
            HostedSignInSheet(pending: pending, launch: launch)
                .harklightSheetSurface()
        }
    }

    private func continueWithInvitation() {
        let value = invitation.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let link = URLComponents(string: value), let url = link.url else {
            showInvalidLink()
            return
        }
        switch (link.scheme, link.host) {
        case ("harklight", "join"):
            guard (try? NativeJoinInvitation.decode(url)) != nil else {
                showInvalidLink()
                return
            }
            invitation = ""
            close()
            Task { await launch.receiveInvitation(url) }
        case ("harklight", "hosted-signin"):
            guard (try? NativeHostedSignInLink(url: url)) != nil else {
                showInvalidLink()
                return
            }
            invitation = ""
            message = nil
            hostedSignIn = HostedSignInPresentation(url: url)
        case ("https", _):
            guard link.user == nil, link.password == nil, link.host?.isEmpty == false,
                  isBrowserInvitation(link) else {
                showInvalidLink()
                return
            }
            // The invitation page resolves phone tokens on their issuing Server,
            // then hands the full native invitation back to Harklight.
            openURL(url) { accepted in
                if accepted { invitation = ""; message = nil }
                else { message = "This invitation link couldn’t be opened." }
            }
        default:
            showInvalidLink()
        }
    }

    private func isBrowserInvitation(_ link: URLComponents) -> Bool {
        switch link.path {
        case "/join":
            return link.fragment?.isEmpty == false
        case "/sign-in":
            return link.fragment?.hasPrefix("hbs1_") == true
        case "/account/signup/":
            return link.queryItems?.contains { $0.name == "invite" && $0.value?.isEmpty == false } == true
        default:
            return link.path.range(of: #"^/account/business-invite/[^/]+(?:/signup)?/?$"#,
                                   options: .regularExpression) != nil
        }
    }

    private func showInvalidLink() {
        message = "Use a complete account or iPhone invitation link."
    }
}

@MainActor
private final class NativeSignInSheet: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    private var anchor: ASPresentationAnchor?
    private var pending: CheckedContinuation<URL, Error>?

    func authenticate(_ url: URL) async throws -> URL {
        guard let anchor = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })?.keyWindow else {
            throw URLError(.cannotConnectToHost)
        }
        self.anchor = anchor
        defer { self.anchor = nil; session = nil }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                pending = continuation
                let session = ASWebAuthenticationSession(url: url, callback: .customScheme("harklight")) { url, error in
                    if let url {
                        self.complete(.success(url))
                    } else {
                        self.complete(.failure(error ?? URLError(.badServerResponse)))
                    }
                }
                session.presentationContextProvider = self
                session.prefersEphemeralWebBrowserSession = true
                self.session = session
                if !session.start() {
                    complete(.failure(URLError(.cannotConnectToHost)))
                }
            }
        } onCancel: {
            Task { @MainActor in self.cancel() }
        }
    }

    private func cancel() {
        complete(.failure(CancellationError()))
        session?.cancel()
    }

    private func complete(_ result: Result<URL, Error>) {
        let continuation = pending
        pending = nil
        continuation?.resume(with: result)
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        anchor ?? ASPresentationAnchor()
    }
}


#if DEBUG && targetEnvironment(simulator)
/// Drives the inert handoff without starting or redeeming a signup transaction.
struct SignupBrowserFixtureCanary: View {
    @State private var outcome: String?
    @State private var rejected = false

    var body: some View {
        VStack {
            if let outcome {
                Text(outcome)
            } else if rejected {
                Text("Signup handoff rejected; still pending")
                Button("Cancel signup handoff") {
                    SignupBrowserFixtureTransport.shared.cancelCanary()
                }
            }
        }
        .task {
            outcome = await SignupBrowserFixtureTransport.shared.runCanary {
                rejected = true
            }
        }
    }
}

/// Opt-in simulator transport for the existing signup await.
@MainActor
final class SignupBrowserFixtureTransport {
    static let shared = SignupBrowserFixtureTransport()
    static var signupEnabled: Bool {
        !canaryEnabled && hasArgument("--harklight-test-signup-handoff")
    }
    static var canaryEnabled: Bool { hasArgument("--harklight-test-signup-handoff-canary") }

    private struct Attempt {
        let token: String
        let continuation: CheckedContinuation<URL, Error>
    }

    private var active: Attempt?

    private init() {}

    private static func hasArgument(_ argument: String) -> Bool {
        ProcessInfo.processInfo.arguments.contains(argument)
    }

    func authenticate(_ url: URL, origin: URL, matchesCallback: @escaping (URL) -> Bool) async throws -> URL {
        guard origin.scheme == "https", origin.host == "localhost" || origin.host == "127.0.0.1",
              url.scheme == origin.scheme, url.host == origin.host, url.port == origin.port,
              url.user == nil, url.password == nil else {
            throw URLError(.badURL)
        }
        return try await waitForRedirect(url, matchesCallback: matchesCallback)
    }

    func runCanary(onMismatch: @escaping @MainActor () -> Void) async -> String {
        let nonce = UUID().uuidString
        guard let launch = URL(string: "https://localhost/harklight-inert/\(nonce)"),
              let expected = URL(string: "harklight://fixture-canary/\(nonce)") else {
            return "Signup handoff unavailable"
        }
        do {
            _ = try await waitForRedirect(launch, matchesCallback: { $0 == expected },
                                          onMismatch: onMismatch)
            return "Signup handoff received"
        } catch is CancellationError {
            return "Signup handoff cancelled"
        } catch {
            return "Signup handoff unavailable"
        }
    }

    func cancelCanary() {
        guard Self.canaryEnabled, let active else { return }
        complete(active.token, with: .failure(CancellationError()))
    }

    private static var attemptToken: String? {
        guard let token = ProcessInfo.processInfo.environment["HARKLIGHT_E2E_SIGNUP_ATTEMPT"],
              token.utf8.count == 32,
              token.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            return nil
        }
        return token
    }

    private func waitForRedirect(
        _ url: URL,
        matchesCallback: @escaping (URL) -> Bool,
        onMismatch: @escaping @MainActor () -> Void = {}
    ) async throws -> URL {
        guard active == nil, let token = Self.attemptToken else { throw URLError(.badURL) }
        try Task.checkCancellation()
        let directory = try makeDirectory(token)
        let files = FileManager.default
        let terminal = directory.appendingPathComponent("await.closed")
        let launch = directory.appendingPathComponent("launch.url")
        let staging = directory.appendingPathComponent("launch.staging")
        let callback = directory.appendingPathComponent("callback.url")
        let claimed = directory.appendingPathComponent("callback.claimed")
        let observer = Task { @MainActor in
            do {
                while !files.fileExists(atPath: callback.path) {
                    try await Task.sleep(for: .milliseconds(100))
                }
                try Task.checkCancellation()
                guard active?.token == token, !files.fileExists(atPath: terminal.path) else { return }
                try linkExclusively(callback, to: claimed)
                try files.removeItem(at: callback)
                let data = try Data(contentsOf: claimed)
                try files.removeItem(at: claimed)
                try Task.checkCancellation()
                guard active?.token == token, !files.fileExists(atPath: terminal.path) else { return }
                guard let value = String(data: data, encoding: .utf8),
                      let redirect = URL(string: value), redirect.absoluteString == value,
                      matchesCallback(redirect) else {
                    // The one claim was spent. Leave this await pending until cancellation.
                    onMismatch()
                    return
                }
                complete(token, with: .success(redirect))
            } catch is CancellationError {
                complete(token, with: .failure(CancellationError()))
            } catch {
                // Filesystem errors can carry private paths. Return a fixed error.
                complete(token, with: .failure(URLError(.cannotOpenFile)))
            }
        }
        defer {
            observer.cancel()
            _ = files.createFile(atPath: terminal.path, contents: Data(),
                                 attributes: [.posixPermissions: 0o600])
            for file in [launch, staging, callback, claimed] {
                try? files.removeItem(at: file)
            }
        }
        let redirect: URL = try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                active = Attempt(token: token, continuation: continuation)
                do {
                    guard files.createFile(atPath: staging.path, contents: Data(url.absoluteString.utf8),
                                           attributes: [.posixPermissions: 0o600]) else {
                        throw URLError(.cannotWriteToFile)
                    }
                    try linkExclusively(staging, to: launch)
                    try files.removeItem(at: staging)
                } catch {
                    complete(token, with: .failure(URLError(.cannotWriteToFile)))
                }
            }
        } onCancel: {
            observer.cancel()
            Task { @MainActor in
                self.complete(token, with: .failure(CancellationError()))
            }
        }
        try Task.checkCancellation()
        return redirect
    }

    /// Readback for the opted-in company journey, containing no session material.
    func recordCompanyRedemption(_ result: NativeSignInAPI.Result) {
        guard Self.signupEnabled, let token = Self.attemptToken,
              result.method == .company,
              let data = try? JSONEncoder().encode([
                "method": "company", "person_id": result.personID, "device_id": result.deviceID
              ]) else { return }
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("harklight-e2e-signup", isDirectory: true)
            .appendingPathComponent(token, isDirectory: true)
            .appendingPathComponent("company-result.json")
        _ = FileManager.default.createFile(atPath: file.path, contents: data,
                                           attributes: [.posixPermissions: 0o600])
    }

    private func makeDirectory(_ token: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("harklight-e2e-signup", isDirectory: true)
        let directory = root.appendingPathComponent(token, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            throw URLError(.cannotWriteToFile)
        }
        let created = directory.withUnsafeFileSystemRepresentation { path in
            path.map { Darwin.mkdir($0, 0o700) == 0 } ?? false
        }
        guard created else { throw URLError(.cannotWriteToFile) }
        return directory
    }

    private func linkExclusively(_ source: URL, to destination: URL) throws {
        let linked = source.withUnsafeFileSystemRepresentation { source in
            destination.withUnsafeFileSystemRepresentation { destination in
                guard let source, let destination else { return false }
                return Darwin.link(source, destination) == 0
            }
        }
        guard linked else { throw URLError(.cannotWriteToFile) }
    }

    private func complete(_ token: String, with result: Result<URL, Error>) {
        guard let active, active.token == token else { return }
        self.active = nil
        active.continuation.resume(with: result)
    }
}
#endif
