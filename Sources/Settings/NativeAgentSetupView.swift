import SwiftUI
import UIKit

struct NativeAgentSetupAccount {
    let title: String
    let origin: URL

    var isHosted: Bool { origin == URL(string: "https://app.harklight.net") }
    var connections: URL { origin.appending(path: "connections") }
    var webSetup: URL { origin.appending(path: isHosted ? "account/agents" : "connections") }

    var guide: URL {
        origin.appending(path: isHosted ? "agent-skills/harklight-agent-saas/SKILL.md" : "agent-skills/SKILL.md")
    }

    var skill: URL { origin.appending(path: "agent-skills/harklight/SKILL.md") }

    func instructions(for harness: NativeAgentHarness) -> String {
        let approval = "Use the Agent invitation I create at \(webSetup.absoluteString). Set up a separate named connection and tell me the name and code so I can match and approve it in Connections."
        switch harness {
        case .claudeCode, .codex:
            let installPath = harness == .claudeCode ? "~/.claude/skills/harklight/SKILL.md" : "~/.agents/skills/harklight/SKILL.md"
            return """
                Connect \(harness.rawValue) to my Harklight account on \(origin.absoluteString).

                Use the setup guide: \(guide.absoluteString)
                Install the Harklight skill at \(installPath): \(skill.absoluteString)

                \(approval)

                Read the installed skill, send me a sample message, and wait for my reply in \(harness.rawValue).
                """
        case .tightbeam:
            return """
                Connect this Tightbeam installation to my Harklight account on \(origin.absoluteString).

                Use the setup guide: \(guide.absoluteString)
                Use your bundled Agent and the Harklight in Tightbeam guidance. Reuse the existing connection if this installation is already connected to this account. Otherwise, use the Agent invitation I create at \(webSetup.absoluteString), and tell me the connection name and code so I can match and approve it in Connections.
                If the gateway needs activation, ask its operator to complete that step.

                Once the connection is working, send me a sample message and wait for my reply.
                """
        }
    }
}

enum NativeAgentHarness: String, Identifiable {
    case claudeCode = "Claude Code"
    case codex = "Codex"
    case tightbeam = "Tightbeam"

    var id: Self { self }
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
