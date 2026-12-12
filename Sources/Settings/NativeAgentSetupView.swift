import HarklightNativeRelay
import SwiftUI
import UIKit

struct NativeAgentSetupAccount {
    let title: String
    let origin: URL

    var isHosted: Bool { NativeHostedOrigin.matches(origin) }
    var connections: URL { origin.appending(path: "connections") }
    var webSetup: URL { origin.appending(path: isHosted ? "account/agents" : "connections") }

    var guide: URL {
        origin.appending(path: isHosted ? "agent-skills/harklight-agent-saas/SKILL.md" : "agent-skills/SKILL.md")
    }

    var skill: URL { origin.appending(path: "agent-skills/harklight/SKILL.md") }

    func instructions(for harness: NativeAgentHarness) -> String {
        let signIn = "send me the sign-in link it gives you, or open it for me. I’ll sign in, check the connection name and choose Connect."
        switch harness {
        case .claudeCode, .codex:
            let installPath = harness == .claudeCode ? "~/.claude/skills/harklight/SKILL.md" : "~/.agents/skills/harklight/SKILL.md"
            let waitForReply = harness == .codex
                ? "Harklight Agent setup starts the reply service. Run harklight-agent --account codex service status and tell me if it reports a problem. If it is available, read the installed skill, send me a sample message from this conversation, and end your turn. My reply will return here automatically."
                : "Read the installed skill, send me a sample message, and wait for my reply in Claude Code."
            return """
                Connect \(harness.rawValue) to my Harklight account on \(origin.absoluteString).

                Use the setup guide: \(guide.absoluteString)
                Install the Harklight skill at \(installPath): \(skill.absoluteString)

                Install the Harklight Agent if it isn’t installed, run its setup for my Server at \(origin.absoluteString), and \(signIn)

                \(waitForReply)
                """
        case .tightbeam:
            return """
                Connect this Tightbeam installation to my Harklight account on \(origin.absoluteString).

                Use the setup guide: \(guide.absoluteString)
                Use your bundled Agent and the Harklight in Tightbeam guidance. Reuse the existing connection if this installation is already connected to this account. Otherwise, run the Agent’s setup for my Server at \(origin.absoluteString), and \(signIn)
                If the gateway needs activation, ask its operator to complete that step.

                Once the connection is working, send me a sample message and wait for my reply.
                """
        }
    }
}

@MainActor
struct NativeFirstAgentPrompt: View {
    @Environment(\.colorScheme) private var colorScheme
    let connect: () -> Void
    let deferSetup: () -> Void

    var body: some View {
        let palette = HarklightDesignSystem.palette(for: colorScheme)
        List {
            HarklightFormSection {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Get a question from your agent and answer it here.")
                        .foregroundStyle(.hkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(action: connect) {
                        Text("Connect an agent")
                            .foregroundStyle(palette.onInverse)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .tint(palette.inverse)
                    Button("Not now", role: .cancel, action: deferSetup)
                        .buttonStyle(.borderless)
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .harklightListSurface(.sheet)
        .harklightSheetTitle("Connect your first agent")
    }
}

enum NativeAgentHarness: String, Identifiable {
    case claudeCode = "Claude Code"
    case codex = "Codex"
    case tightbeam = "Tightbeam"

    var id: Self { self }
}

@MainActor
struct NativeAgentSetupDashboardView: View {
    let accountTitle: String
    let done: () -> Void

    @State private var address = ""
    @State private var checkingAddress: String?
    @State private var selectedOrigin: URL?
    @State private var unavailable = false

    var body: some View {
        List {
            HarklightFormSection {
                Text(accountTitle).font(.headline)
                Text("Enter the HTTPS address you use to open this account’s Server dashboard.")
                    .foregroundStyle(.hkSecondary)
                TextField("HTTPS dashboard address", text: $address)
                    .accessibilityIdentifier("agent-setup-dashboard-address")
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Continue") {
                    unavailable = false
                    checkingAddress = address.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if unavailable {
                    Text("Couldn’t open the setup guide at that HTTPS address. Check the dashboard address with your Server owner.")
                        .foregroundStyle(.hkSecondary)
                }
            }
        }
        .disabled(checkingAddress != nil)
        .harklightListSurface(.sheet)
        .harklightSheetTitle("Choose a Server")
        .navigationDestination(item: $selectedOrigin) { origin in
            NativeAgentSetupView(account: NativeAgentSetupAccount(title: accountTitle, origin: origin), done: done)
        }
        .task(id: checkingAddress) {
            guard let checkingAddress else { return }
            await check(checkingAddress)
        }
    }

    private func check(_ address: String) async {
        defer { if !Task.isCancelled { checkingAddress = nil } }
        do {
            guard var components = URLComponents(string: address) else { throw URLError(.badURL) }
            components.host = components.host?.lowercased()
            if components.port == 443 { components.port = nil }
            if components.path == "/" { components.path = "" }
            guard let origin = components.url else { throw URLError(.badURL) }
            let transport = try HTTPSClientAPITransport(origin: origin)
            defer { transport.close() }
            let account = NativeAgentSetupAccount(title: accountTitle, origin: origin)
            _ = try await transport.send(.get(account.guide.path))
            try Task.checkCancellation()
            selectedOrigin = origin
        } catch where Task.isCancelled {
            return
        } catch {
            unavailable = true
        }
    }
}

@MainActor
struct NativeAgentSetupView: View {
    let account: NativeAgentSetupAccount
    let done: () -> Void

    var body: some View {
        List {
            HarklightFormSection {
                VStack(alignment: .leading, spacing: 4) {
                    Text(account.title).font(.headline)
                    Text(account.origin.absoluteString)
                        .foregroundStyle(.hkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("Where does your agent run?")
            }
            HarklightFormSection("CLI-based or desktop harnesses") {
                ForEach([NativeAgentHarness.claudeCode, .codex]) { harness in
                    NavigationLink(harness.rawValue) {
                        NativeAgentInstructionsView(account: account, harness: harness)
                    }
                }
            }
            HarklightFormSection {
                if account.isHosted {
                    Link("More setup options on Hosted", destination: account.webSetup)
                } else {
                    NavigationLink {
                        NativeAgentInstructionsView(account: account, harness: .tightbeam)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Tightbeam")
                            Text("One connection for all agents in this installation.")
                                .font(.footnote)
                                .foregroundStyle(.hkSecondary)
                        }
                    }
                    .accessibilityLabel("Tightbeam")
                    .accessibilityHint("One connection for all agents in this installation.")
                }
                Button("I’m done connecting my agents", action: done)
            }
        }
        .harklightListSurface(.sheet)
        .harklightSheetTitle("Connect your agents")
    }
}

@MainActor
private struct NativeAgentInstructionsView: View {
    let account: NativeAgentSetupAccount
    let harness: NativeAgentHarness
    @State private var copied = false

    var body: some View {
        List {
            HarklightFormSection {
                Text(harness == .tightbeam ? "Paste this into a Tightbeam agent."
                                            : "Paste this into your agent.")
                Text(account.instructions(for: harness))
                    .font(.callout)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    UIPasteboard.general.string = account.instructions(for: harness)
                    copied = true
                    UIAccessibility.post(notification: .announcement, argument: String(localized: "Instructions copied"))
                } label: {
                    Label(copied ? "Copied" : "Copy instructions", systemImage: copied ? "checkmark" : "document.on.document")
                }
            }
            HarklightFormSection {
                if account.isHosted {
                    Link("Open Hosted setup", destination: account.webSetup)
                }
                Link("Open Connections", destination: account.connections)
                Link("Setup guide", destination: account.guide)
                if harness != .tightbeam {
                    Link("Harklight skill", destination: account.skill)
                }
            }
        }
        .harklightListSurface(.sheet)
        .harklightSheetTitle(harness == .tightbeam ? "Connect Tightbeam" : "Connect your agent")
    }
}

/// Names an account on this device: offered with a default when an account
/// is added, and from Settings › Accounts to rename it.
@MainActor
struct NativeAccountNameForm: View {
    @Environment(\.colorScheme) private var colorScheme
    let title: LocalizedStringResource
    let save: (String) -> Void
    let cancel: (() -> Void)?
    @State private var name: String

    init(title: LocalizedStringResource, name: String, save: @escaping (String) -> Void,
         cancel: (() -> Void)? = nil) {
        self.title = title
        self.save = save
        self.cancel = cancel
        _name = State(initialValue: name)
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let palette = HarklightDesignSystem.palette(for: colorScheme)
        List {
            HarklightFormSection {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Account name").font(.subheadline.weight(.semibold))
                    TextField("Account name", text: $name)
                        .accessibilityIdentifier("account-name")
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .onSubmit { save(trimmed) }
                    Text("This name is shown in your account list on this device.")
                        .font(.footnote)
                        .foregroundStyle(.hkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button { save(trimmed) } label: {
                        Text("Save")
                            .foregroundStyle(palette.onInverse)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .tint(palette.inverse)
                    .accessibilityIdentifier("account-name-save")
                }
            }
        }
        .harklightListSurface(.sheet)
        .harklightSheetTitle(title)
        .toolbar {
            if let cancel {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: cancel) }
            }
        }
    }
}
