import SwiftUI
import UIKit
import AttentionDomain
import HarklightNativeRelay

/// Explicit presentation fixtures for screenshot verification of every tier,
/// independent of the tiers supplied by incoming messages.
struct InboxTierReferenceScreen: View {
    @Environment(\.colorScheme) private var colorScheme
    private let longBody = "The first version is ready to review. It preserves the original notes, keeps the work available to the team, and leaves room for another pass. Please compare the details carefully before choosing the next step. The remaining information continues beyond this preview so the list can stay easy to scan. The shared folder still contains the alternate sketches, the comments from the last review, and the proposed timeline. None of those items will be discarded by opening this message. The full request explains the choices and their effects before you answer."

    private var palette: HarklightDesignSource.Appearance {
        HarklightDesignSystem.palette(for: colorScheme)
    }

    private var rows: [(String, InboxRequestRow)] {
        let now = Date.now
        func date(_ daysAgo: Int) -> Date {
            Calendar.current.date(byAdding: .day, value: -daysAgo, to: now) ?? now
        }
        func row(_ id: String, _ sender: String, _ initials: String,
                 _ title: String, _ tier: InboxAttentionTier, _ daysAgo: Int) -> InboxRequestRow {
            InboxRequestRow(key: RequestKey(accountScope: ExactText("reference"),
                                            senderID: ExactText(sender), messageID: ExactText(id)),
                            title: title, sender: sender, status: "", bodyText: longBody,
                            symbol: "envelope", createdAt: date(daysAgo),
                            initials: initials, tier: tier)
        }
        let deadline = Int(now.addingTimeInterval(60 * 60).timeIntervalSince1970 * 1_000)
        let dueAndReason = InboxRequestRow(
            key: RequestKey(accountScope: ExactText("reference"),
                            senderID: ExactText("Release assistant"),
                            messageID: ExactText("due-and-reason")),
            title: "Review the collection plan?",
            sender: "Release assistant",
            status: "",
            tier: .middle,
            duePhrase: InboxDuePhrase.presentation(for: deadline),
            orderingReason: "Waiting on the scheduled handoff")
        return [
            ("Deadline and server reason", dueAndReason),
            ("Top · 8 lines", row("top", "Project assistant", "PA", "Approve the collection plan?", .top, 0)),
            ("Middle · 4 lines", row("middle", "Design assistant", "DA", "Which layout should we use?", .middle, 1)),
            ("Low · 2 lines", row("low", "Setup assistant", "SA", "Prepare the display", .low, 4)),
            ("Older date", row("older", "Research assistant", "RA", "Review the earlier notes", .middle, 15)),
        ]
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(rows.indices, id: \.self) { index in
                        Text(rows[index].0).font(.caption.weight(.semibold))
                            .foregroundStyle(palette.secondary)
                            .padding(.horizontal, 16).padding(.top, 8)
                        InboxRowContent(row: rows[index].1)
                            .accessibilityIdentifier("tier-reference-" + rows[index].1.key.messageID.rawValue)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(palette.background)
            .foregroundStyle(palette.text)
            .navigationTitle("Cell tiers")
        }
        .background(palette.background.ignoresSafeArea())
    }
}

struct InboxSettings: View {
    var launch: NativeAppLaunch? = nil
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                MessageTextSizeSettingsSection()
                if let launch {
                    InboxDiagnosticsSettingsSection(launch: launch, closeSettings: { dismiss() })
                }
                ReleaseNotesSettingsSection(notes: HarklightReleaseNotes.settingsHistory(
                    currentBuildIdentifier: HarklightReleaseNotes.currentBuildIdentifier()))
            }
            .harklightListSurface(.sheet)
            .harklightSheetTitle("Settings")
            .toolbar { ToolbarItem(placement: .confirmationAction) {
                HarklightDoneButton { dismiss() }
            } }
        }
        .harklightSheetSurface()
    }
}

struct MessageTextSizeSettingsSection: View {
    @AppStorage(MessageTextSize.preferenceKey) private var messageTextSize = MessageTextSize.standard

    var body: some View {
        Section {
            Picker("Message text size", selection: $messageTextSize) {
                ForEach(MessageTextSize.allCases, id: \.self) { size in
                    Text(size.title).tag(size)
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("message-text-size")
        } footer: {
            Text("Larger sizes build on your device’s text size.")
        }
    }
}

@MainActor
struct InboxDiagnosticsSettingsSection: View {
    let launch: NativeAppLaunch
    var isReadOnly = false
    var closeSettings: () -> Void = {}

    var body: some View {
        HarklightFormSection("Diagnostics") {
            NavigationLink {
                ErrorLogDiagnosticsScreen(model: launch.errorLogModel)
            } label: {
                Label("Error log", systemImage: "list.bullet.rectangle")
            }
            .accessibilityIdentifier("error-log-open")
            Text("Every recorded failure, kept after recovery. Details exclude message text and credentials.")
                .font(.footnote).foregroundStyle(.hkSecondary)
            if launch.diagnostics.hasEvents {
                ShareLink(item: launch.diagnostics.shareText) {
                    Label("Share diagnostics", systemImage: "square.and.arrow.up")
                }
                .accessibilityIdentifier("client-diagnostics-share")
                Text("Shares retained client history without answers or credentials.")
                    .font(.footnote).foregroundStyle(.hkSecondary)
            }
            if let diagnostic = launch.foregroundConnectDiagnostic {
                ShareLink(item: diagnostic.shareText) {
                    Label("Share connection details", systemImage: "waveform.path")
                }
                .accessibilityIdentifier("foreground-connect-diagnostics")
                Text("Includes the app build, observed connection phase and queued-operation receipt state. Answers and credentials are excluded.")
                    .font(.footnote).foregroundStyle(.hkSecondary)
            }
            if !isReadOnly, let failureKey = launch.foregroundConnectFailureKey {
                Button("View connection details") {
                    launch.reopenForegroundConnectFailure(failureKey)
                    closeSettings()
                }
                .accessibilityIdentifier("foreground-connect-reopen-details")
                Button(launch.guidedJoin.busy || launch.guidedJoin.isApprovedConnectBusy
                       ? "Retrying connection…" : "Retry connection") {
                    Task { await launch.retryForegroundConnection() }
                }
                .disabled(launch.guidedJoin.busy || launch.guidedJoin.isApprovedConnectBusy)
                .accessibilityIdentifier("foreground-connect-settings-retry")
            }
        }
    }
}
