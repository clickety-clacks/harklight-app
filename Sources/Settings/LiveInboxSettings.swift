import AttentionDomain
import HarklightNativeRelay
import Observation
import SwiftUI
import UIKit

@MainActor
struct LiveInboxSettings: View {
    let store: LivePresentationStore
    let launch: NativeAppLaunch?
    let archiveDeparture: NativeAccountDeparture?
    let connectionStatus: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openCatalogueMessage) private var openCatalogueMessage
    @State private var alertsState: ClientAPIv2Connection.AlertsState?
    @State private var startingAlertsSave = false
    private struct AlertsSaveRequest: Equatable {
        let choice: APIAlerts
        let context: ProfileContext
    }
    @State private var alertsSaveRequest: AlertsSaveRequest?
    @State private var alertsSaveFailed = false
    @State private var showsFeatures = false
    @State private var confirmingDisconnect = false
    @State private var showingDevices = false
    @State private var switchingAccount = false
    @State private var accountSwitchFailed = false
    @State private var waitingCounts: [ProfileIdentity: Int] = [:]

    private struct AccountDeletion {
        let title: String
        let server: String?
        let connected: NativeEnrollmentRecord?
        let archives: [NativeAccountDeparture]

        var name: String {
            if let server, server != title { return "\(title) on \(server)" }
            return title
        }
    }

    @State private var pendingAccountDeletion: AccountDeletion?
    @State private var renamingAccount: NativeEnrollmentRecord?
    @State private var accountRenameFailed = false
    @State private var isDeletingAccount = false
    @State private var accountDeletionFailed = false

    private var record: NativeEnrollmentRecord? {
        if store.isReadOnly { return archiveDeparture?.record ?? launch?.disconnectedAccount?.record }
        return launch?.activeEnrollmentRecord
    }

    private var pendingAnswerCount: Int {
        store.presentation.requests.filter { $0.lifecycleStatus == .pending }.count
    }

    private var editedDraftCount: Int {
        store.presentation.requests.filter { $0.draft.hasEdits }.count
    }

    private var disconnectDisclosure: String {
        let account = record?.savedAccountName ?? "this account"
        let drafts = editedDraftCount == 0
            ? "Saved messages, drafts, receipts and local attachment copies stay on this phone."
            : "Saved messages, \(editedDraftCount) edited \(editedDraftCount == 1 ? "draft" : "drafts"), receipts and local attachment copies stay on this phone."
        let pending = pendingAnswerCount == 0
            ? nil
            : "Pending answers stop retrying; some may already have reached the server."
        return (["Disconnect this phone from \(account)?",
                 "Your account and other devices remain active, and server history stays.",
                 drafts,
                 "This phone stops sending and receiving through its current registration. You’ll need an invitation and normal approval to connect again.",
                 pending].compactMap { $0 }).joined(separator: " ")
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
            Form {
                Section {
                    Button {
                        showsFeatures = true
                    } label: {
                        Label("Features", systemImage: "list.bullet.rectangle")
                    }
                    .accessibilityIdentifier("settings-features")
                }
                MessageTextSizeSettingsSection()
                if let connectionStatus {
                    HarklightFormSection("Connection status") {
                        Text(connectionStatus).foregroundStyle(.hkSecondary)
                    }
                }
                if let launch {
                    accountsSection(launch)
                }
                if store.isReadOnly {
                    HarklightFormSection("Connection") {
                        if let archiveDeparture {
                            Label("Disconnected · Read-only", systemImage: "lock")
                            Text("These saved messages, discussion history, drafts and local files belong to this account. They are read-only and are not shared with another account.")
                                .foregroundStyle(.hkSecondary)
                            if launch?.activeEnrollmentRecord != nil {
                                Button("Return to current account") {
                                    launch?.showCurrentAccount()
                                    dismiss()
                                }
                            } else if launch?.selectedArchivedAccount != nil {
                                Button("Return to connection status") {
                                    launch?.leaveSelectedArchive()
                                    dismiss()
                                }
                            } else if archiveDeparture.removed {
                                Button("Connect with an invitation") {
                                    launch?.beginReconnect()
                                }
                            } else {
                                Button(launch?.isDisconnectBusy(for: archiveDeparture) == true
                                       ? "Retrying removal…" : "Retry removal") {
                                    Task { await launch?.retryDisconnectRemoval(for: archiveDeparture) }
                                }
                                .disabled(launch?.isDisconnectBusy(for: archiveDeparture) == true)
                            }
                        } else if let departure = launch?.disconnectedAccount, departure.replacement == nil {
                            Label(departure.removed ? "Disconnected" : "Removal not confirmed",
                                  systemImage: departure.removed ? "wifi.slash" : "exclamationmark.triangle")
                            Text(departure.removed
                                 ? "This phone is disconnected. Its saved messages and drafts are read-only. The account, other devices and server history remain."
                                 : (launch?.disconnectMessage ?? "This phone is disconnected locally. The server has not confirmed removal; the original account identity is kept for retry."))
                                .foregroundStyle(.hkSecondary)
                            if departure.removed {
                                Button("Connect with an invitation") { launch?.beginReconnect() }
                            } else {
                                Button(launch?.isDisconnectBusy(for: departure) == true
                                       ? "Retrying removal…" : "Retry removal") {
                                    Task { await launch?.retryDisconnectRemoval(for: departure) }
                                }
                                .disabled(launch?.isDisconnectBusy(for: departure) == true)
                            }
                        } else {
                            Label("Read-only saved messages", systemImage: "lock")
                            Text("These messages belong to their original account. To resume updates, connect to that same account.")
                                .foregroundStyle(.hkSecondary)
                        }
                    }
                    if let launch {
                        let currentArchiveID = archiveDeparture?.archiveID ?? launch.disconnectedAccount?.archiveID
                        let otherPendingRemovals = launch.unconfirmedAccountDepartures.filter {
                            $0.archiveID != currentArchiveID
                        }
                        if !otherPendingRemovals.isEmpty {
                            HarklightFormSection("Other pending removals") {
                                ForEach(otherPendingRemovals, id: \.archiveID) { departure in
                                    UnconfirmedAccountRemovalNotice(launch: launch, departure: departure)
                                        .font(.footnote)
                                }
                            }
                        }
                    }
                } else if launch != nil {
                    HarklightFormSection("Connection") {
                        Text("This device is registered to this account.")
                            .foregroundStyle(.hkSecondary)
                        if let launch {
                            ForEach(launch.unconfirmedAccountDepartures, id: \.archiveID) { departure in
                                UnconfirmedAccountRemovalNotice(launch: launch, departure: departure)
                                    .font(.footnote)
                            }
                        }
                        if let record, record.isApproved {
                            connectAgentRow(for: record)
                        }
                        if let launch, launch.hasDeviceSession {
                            Button("Connections") { showingDevices = true }
                                .sheet(isPresented: $showingDevices) {
                                    NativeSignedInDevicesView(launch: launch)
                                }
                        }
                        Button(launch?.hasDeviceSession == true ? "Sign out…" : "Disconnect this phone…", role: .destructive) {
                            confirmingDisconnect = true
                        }
                        .foregroundStyle(.hkCoral)
                        .confirmationDialog(launch?.hasDeviceSession == true ? "Sign out?" : "Disconnect this phone?", isPresented: $confirmingDisconnect,
                                            titleVisibility: .visible) {
                            Button(launch?.hasDeviceSession == true ? "Sign out" : "Disconnect this phone", role: .destructive) {
                                Task { await launch?.disconnectCurrentAccount() }
                            }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text(disconnectDisclosure)
                        }
                        if let message = launch?.disconnectMessage {
                            Text(message).font(.footnote).foregroundStyle(.hkCoral)
                        }
                    }
                }
                if !store.isReadOnly && !store.isLocalExample, let alertsState {
                    AlertsSettingsSection(state: alertsState, startingSave: startingAlertsSave,
                                          showsFailure: alertsSaveFailed, save: saveAlerts)
                        .task(id: alertsState.refusedWriteID) {
                            guard let id = alertsState.refusedWriteID else { return }
                            alertsSaveFailed = true
                            await NativeRelayLifecycle.shared.acknowledgeAlertsRefusal(
                                id, expected: store.notificationContext)
                        }
                }
                if NativeRelayLifecycle.shared.featureFlags.isEnabled(.priorityLevelEditing),
                   !store.isReadOnly && !store.isLocalExample {
                    PriorityLevelsSettingsSection(store: store)
                        .id("priority-levels-settings")
                }
                if let launch {
                    InboxDiagnosticsSettingsSection(launch: launch, isReadOnly: store.isReadOnly,
                                                    closeSettings: { dismiss() })
                }
                ReleaseNotesSettingsSection(notes: HarklightReleaseNotes.settingsNotes())
            }
            .harklightListSurface(.sheet)
            .harklightSheetTitle("Settings")
            .toolbar { ToolbarItem(placement: .confirmationAction) {
                HarklightDoneButton { dismiss() }
            } }
            .navigationDestination(isPresented: $showsFeatures) {
                FeatureCatalogueView(store: store, alertsAvailable: alertsState != nil) { route in
                    switch route {
                    case let .progressMessage(key):
                        openCatalogueMessage?(key)
                    case .priorityLevels:
                        showsFeatures = false
                        proxy.scrollTo("priority-levels-settings", anchor: .top)
                    }
                }
            }
            }
        }
        .harklightSheetSurface()
        .sheet(isPresented: Binding(get: { renamingAccount != nil }, set: { if !$0 { renamingAccount = nil } })) {
            if let account = renamingAccount {
                NavigationStack {
                    NativeAccountNameForm(title: "Rename account",
                                          name: account.savedAccountName ?? account.serverDisplayName ?? account.host,
                                          save: { name in
                                              do {
                                                  try launch?.nameAccount(account, name)
                                                  accountRenameFailed = false
                                              } catch {
                                                  accountRenameFailed = true
                                              }
                                              renamingAccount = nil
                                          },
                                          cancel: { renamingAccount = nil })
                }
                .harklightSheetSurface()
            }
        }
        .confirmationDialog("Delete account from this iPhone?", isPresented: Binding(
            get: { pendingAccountDeletion != nil },
            set: { if !$0 { pendingAccountDeletion = nil } }),
            titleVisibility: .visible, presenting: pendingAccountDeletion) { target in
                Button("Delete", role: .destructive) { deleteAccount(target) }
                Button("Cancel", role: .cancel) {}
            } message: { target in
                Text("This removes \(target.name) and its unsent text from this iPhone. The account on the Server and your other accounts stay available.")
            }
        .task(id: alertsSaveRequest) {
            guard let request = alertsSaveRequest else { return }
            let context = request.context
            let choice = request.choice
            let relay = NativeRelayLifecycle.shared
            do { try await relay.saveAlerts(choice, expected: context) }
            catch {
                guard !Task.isCancelled else { return }
                alertsSaveFailed = true
            }
            let state = await relay.alertsState(for: context)
            guard !Task.isCancelled else { return }
            alertsState = state
            startingAlertsSave = false
            alertsSaveRequest = nil
        }
        .onDisappear { alertsSaveRequest = nil; startingAlertsSave = false }
        .task(id: store.notificationContext) {
            guard !store.isReadOnly && !store.isLocalExample else { return }
            await observeAlerts(expected: store.notificationContext)
        }
    }

    private func observeAlerts(expected: ProfileContext) async {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--harklight-test-alerts-settings") {
            let settings = try? APISettings(json: JSONValue.parse(Data(#"{"rev":1,"alerts":"important"}"#.utf8)))
            alertsState = settings?.alerts.map {
                .init(confirmed: $0, canSave: true, isSaving: false, hasFailure: false)
            }
            return
        }
        #endif
        let relay = NativeRelayLifecycle.shared
        let updates = relay.priorityLevelsUpdates(for: expected)
        let initial = await relay.alertsState(for: expected)
        guard !Task.isCancelled else { return }
        alertsState = initial
        await relay.refreshAlerts(expected: expected)
        let refreshed = await relay.alertsState(for: expected)
        guard !Task.isCancelled else { return }
        alertsState = refreshed
        for await _ in updates {
            let state = await relay.alertsState(for: expected)
            guard !Task.isCancelled else { return }
            alertsState = state
        }
    }

    private func saveAlerts(_ choice: APIAlerts) {
        guard let alertsState, !startingAlertsSave,
              choice != alertsState.confirmed || alertsState.hasUnconfirmedWrite else { return }
        startingAlertsSave = true
        alertsSaveFailed = false
        alertsSaveRequest = AlertsSaveRequest(choice: choice, context: store.notificationContext)
    }

    @ViewBuilder
    private func accountsSection(_ launch: NativeAppLaunch) -> some View {
        let accounts = launch.signedInAccounts
        let archives = launch.availableDisconnectedAccounts
        let linked = Dictionary(grouping: archives) { archive in
            archive.record.connectedAccount(among: accounts)?.accountIdentity
        }
        HarklightFormSection("Accounts") {
            ForEach(accounts, id: \.accountIdentity) { account in
                accountRow(account, among: accounts, saved: linked[account.accountIdentity] ?? [], launch: launch)
            }
            ForEach(Array((linked[nil] ?? []).enumerated()), id: \.element.archiveID) { index, archive in
                let title = archive.record.savedAccountName ?? "Disconnected account \(index + 1)"
                let target = AccountDeletion(title: title,
                    server: savedServer(archive), connected: nil, archives: [archive])
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        savedAccountButton(archive, launch: launch, title: title, linked: false)
                        Spacer(minLength: 8)
                        accountMenu(target, account: archive.record)
                    }
                }
                .swipeActions(allowsFullSwipe: false) { accountDeleteButton(target) }
            }
            if accountDeletionFailed {
                Text("The account could not be removed from this iPhone. Try again.")
                    .foregroundStyle(.hkSecondary)
            }
            if accountSwitchFailed {
                Text("This account could not be opened.")
                    .foregroundStyle(.hkSecondary)
            }
            if accountRenameFailed {
                Text("The account name could not be saved. Try again.")
                    .foregroundStyle(.hkSecondary)
            }
            NavigationLink("Sign in to another account") {
                NativeSharedSignInView(launch: launch, addingAccount: true)
            }
            .disabled(switchingAccount || isDeletingAccount)
        }
    }

    private func accountRow(_ account: NativeEnrollmentRecord, among accounts: [NativeEnrollmentRecord],
                            saved: [NativeAccountDeparture], launch: NativeAppLaunch) -> some View {
        let title = account.accountTitle(among: accounts)
        let server = account.serverDisplayName ?? account.host
        let isCurrent = account.accountIdentity == launch.activeEnrollmentRecord?.accountIdentity
        let status = isCurrent ? "Current" : "Connected"
        let waiting = isCurrent ? 0 : account.accountIdentity.flatMap { waitingCounts[$0] } ?? 0
        let target = AccountDeletion(title: title, server: server, connected: account, archives: saved)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button {
                    switchingAccount = true
                    accountSwitchFailed = false
                    Task {
                        defer { switchingAccount = false }
                        do {
                            try await launch.switchAccount(to: account)
                            dismiss()
                        } catch {
                            accountSwitchFailed = true
                        }
                    }
                } label: {
                    accountLabel(title: title, server: server, status: status,
                                 symbol: isCurrent ? "checkmark" : "person")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(title)
                .accessibilityValue(title == server ? status : "\(server), \(status)")
                .accessibilityAddTraits(isCurrent ? .isSelected : [])
                .disabled(switchingAccount || isDeletingAccount || isCurrent)
                Spacer(minLength: 8)
                if waiting > 0 {
                    HStack(spacing: 4) {
                        Image(systemName: "circle").imageScale(.small).accessibilityHidden(true)
                        Text("\(waiting) waiting").accessibilityIdentifier("account-waiting-count")
                    }
                    .font(.caption)
                    .foregroundStyle(.hkSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.hkSecondary.opacity(0.3)))
                }
                accountMenu(target, account: account)
            }

            ForEach(saved, id: \.archiveID) { archive in
                savedAccountButton(archive, launch: launch, linked: true)
            }
        }
        .swipeActions(allowsFullSwipe: false) { accountDeleteButton(target) }
        // Each row reads its own count, so a slow Server delays only its row.
        .task(id: isCurrent) {
            guard !isCurrent, let identity = account.accountIdentity else { return }
            waitingCounts[identity] = await NativeRelayLifecycle.shared.waitingCount(for: account)
        }
    }

    private func accountMenu(_ target: AccountDeletion, account: NativeEnrollmentRecord) -> some View {
        Menu {
            if let connected = target.connected {
                Button {
                    renamingAccount = connected
                } label: {
                    Label("Rename", systemImage: "pencil")
                }
                .disabled(isDeletingAccount || switchingAccount)
            }
            if let url = hostedAccountDeletionURL(for: account) {
                Link(destination: url) {
                    Label("Delete Hosted Account", systemImage: "arrow.up.right.square")
                }
            }
            accountDeleteButton(target)
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Actions for \(target.name)")
        .disabled(isDeletingAccount || switchingAccount)
    }

    @ViewBuilder
    private func connectAgentRow(for record: NativeEnrollmentRecord) -> some View {
        let title = record.savedAccountName ?? record.serverDisplayName ?? record.host
        if let origin = record.signedInOrigin,
           NativeHostedOrigin.matches(origin) {
            Link("Connect an agent", destination: NativeAgentSetupAccount(title: title, origin: origin).webSetup)
                .accessibilityIdentifier("settings-connect-agent")
        } else {
            NavigationLink("Connect an agent") {
                if let origin = record.signedInOrigin {
                    NativeAgentSetupView(account: NativeAgentSetupAccount(title: title, origin: origin),
                                         done: { dismiss() })
                } else {
                    NativeAgentSetupDashboardView(accountTitle: title, done: { dismiss() })
                }
            }
            .accessibilityIdentifier("settings-connect-agent")
        }
    }

    private func hostedAccountDeletionURL(for account: NativeEnrollmentRecord) -> URL? {
        if let origin = account.signedInOrigin, NativeHostedOrigin.matches(origin) {
            return origin.appending(path: "account/delete")
        }
        if account.matchesRecoveryOrigin(NativeHostedOrigin.production) {
            return NativeHostedOrigin.production.appending(path: "account/delete")
        }
        return nil
    }

    private func accountDeleteButton(_ target: AccountDeletion) -> some View {
        Button(role: .destructive) {
            pendingAccountDeletion = target
        } label: {
            Label("Delete", systemImage: "trash")
        }
        .disabled(isDeletingAccount || switchingAccount)
    }

    private func deleteAccount(_ target: AccountDeletion) {
        guard let launch, !isDeletingAccount else { return }
        accountDeletionFailed = false
        isDeletingAccount = true
        Task {
            defer { isDeletingAccount = false }
            do {
                try await launch.deleteLocalAccount(target.connected, archives: target.archives)
            } catch {
                accountDeletionFailed = true
            }
        }
    }

    private func savedServer(_ archive: NativeAccountDeparture) -> String? {
        archive.record.serverDisplayName ?? archive.record.signedInOrigin?.host
    }

    private func savedAccountButton(_ archive: NativeAccountDeparture, launch: NativeAppLaunch,
                                    title: String = "Saved messages", linked: Bool) -> some View {
        let server = savedServer(archive)
        return Button {
            launch.showArchivedAccount(archive)
            dismiss()
        } label: {
            if linked {
                Label("Saved messages", systemImage: "lock")
            } else {
                accountLabel(title: title, server: server, status: "Disconnected · Read-only", symbol: "lock")
            }
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(linked ? "Saved messages" : title)
        .accessibilityValue(server.map { "\($0), Disconnected · Read-only" } ?? "Disconnected · Read-only")
        .accessibilityHint("Open this account’s saved messages and discussion read-only")
    }

    private func accountLabel(title: String, server: String?, status: String, symbol: String) -> some View {
        Label {
            VStack(alignment: .leading) {
                Text(title)
                if let server, server != title {
                    Text(server).font(.caption).foregroundStyle(.hkSecondary)
                }
                Text(status).font(.caption).foregroundStyle(.hkSecondary)
            }
        } icon: {
            Image(systemName: symbol)
        }
    }
}

private struct AlertsSettingsSection: View {
    let state: ClientAPIv2Connection.AlertsState
    let startingSave: Bool
    let showsFailure: Bool
    let save: (APIAlerts) -> Void

    var body: some View {
        Section {
            Group {
                if state.hasUnconfirmedWrite {
                    // Even choosing the displayed value must supersede a paused write.
                    Menu {
                        Button("Questions and urgent") { save(.important) }
                        Button("Everything") { save(.all) }
                    } label: {
                        LabeledContent("Alerts") {
                            Text(state.confirmed == .important ? "Questions and urgent" : "Everything")
                        }
                    }
                } else {
                    Picker("Alerts", selection: Binding(get: { state.confirmed }, set: save)) {
                        Text("Questions and urgent").tag(APIAlerts.important)
                        Text("Everything").tag(APIAlerts.all)
                    }
                    .pickerStyle(.menu)
                }
            }
            .disabled(startingSave || state.isSaving || !state.canSave)
            .accessibilityIdentifier("settings-alerts")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text("Other messages arrive quietly. They still appear in your Inbox and on the badge.")
                if startingSave || state.isSaving {
                    Text("Saving alerts…")
                } else if showsFailure || state.hasFailure {
                    Text("Your choice wasn’t saved. The Server’s current setting is shown.")
                }
            }
        }
    }
}

@MainActor
private struct PriorityLevelsSettingsSection: View {
    let store: LivePresentationStore
    @Environment(\.scenePhase) private var scenePhase

    private var statusText: LocalizedStringResource {
        if let reason = store.priorityLevelsState.failureReason {
            switch reason {
            case "unknown_type":
                if store.priorityLevelsState.pendingSave != nil {
                    return "This Server does not support priority levels yet. The submitted save remains unconfirmed on this phone and will retry after reconnecting to a supporting Server; later edits stay separate."
                }
                return "This Server does not support priority levels yet. Your draft stays on this phone and is not applied."
            case "forbidden":
                return "This phone was not allowed to access the priority levels. Your local draft remains here."
            case "invalid_field":
                return "The Server rejected this table. Correct the values and save again; the previous applied table remains in place."
            case "operation_conflict":
                return "The Server rejected this save because its operation conflicted. Your draft remains here; another save will use a new operation."
            case "precondition_failed":
                return "Priority levels changed on the Server. Your draft is still here. Compare it with the confirmed table before saving again."
            default:
                if store.priorityLevelsState.pendingSave != nil {
                    return "The Server did not confirm this save. The same operation will retry after reconnection; later edits stay separate."
                }
                return "The latest Server result was not confirmed. Your local draft remains separate from the last confirmed table."
            }
        }
        if store.priorityLevelsState.pendingSave != nil {
            return "Save is waiting for Server confirmation. The same operation will be retried after reconnection; later edits stay separate."
        }
        guard let confirmed = store.priorityLevelsState.confirmedLevels else {
            return "The applied table has not been confirmed from the Server yet. Edits remain on this phone until saved while connected."
        }
        if confirmed.isEmpty {
            return "The Server has no priority levels configured. Add a complete table to set one."
        }
        return "The editable rows are a local draft. Saving while connected applies them on the Server."
    }

    private var confirmedTableContent: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Last confirmed table:")
            if let levels = store.priorityLevelsState.confirmedLevels {
                if levels.isEmpty {
                    Text("None configured.")
                } else {
                    // A band's lower bound is unique in a valid table and identifies its range.
                    ForEach(levels, id: \.lowerBound) { level in
                        if let days = level.bounceAfterDays {
                            Text("\(level.name.rawValue) from \(level.lowerBound.formatted()), bounce after \(days.formatted()) days")
                        } else {
                            Text("\(level.name.rawValue) from \(level.lowerBound.formatted()), bounce disabled")
                        }
                    }
                }
            } else {
                Text("Not confirmed yet.")
            }
        }
        .font(.footnote)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("priority-levels-confirmed-table")
    }

    var body: some View {
        Section("Priority levels") {
            Text(statusText)
                .font(.footnote)
                .foregroundStyle(.secondary)
            confirmedTableContent
            Text("Local draft")
                .font(.subheadline.weight(.semibold))

            ForEach(store.priorityLevelsDraftRows) { row in
                PriorityLevelDraftEditorRow(
                    row: row,
                    name: binding(for: row.id, keyPath: \.name),
                    lowerBound: binding(for: row.id, keyPath: \.lowerBound),
                    bounceAfterDays: binding(for: row.id, keyPath: \.bounceAfterDays),
                    onRemove: { remove(row.id) })
            }

            Button {
                store.updatePriorityLevelsDraft(
                    store.priorityLevelsDraftRows + [PriorityLevelDraftRow()])
            } label: {
                Label("Add level", systemImage: "plus.circle")
            }
            .accessibilityIdentifier("add-priority-level")

            if let validation = store.priorityLevelsValidationMessage {
                Text(validation)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("priority-levels-validation")
            }
            if let localError = store.priorityLevelsLocalError {
                Text(localError)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }

            Button {
                Task { await store.savePriorityLevels() }
            } label: {
                if store.priorityLevelsState.pendingSave != nil {
                    Label("Waiting for confirmation…", systemImage: "clock")
                } else {
                    Label("Save levels", systemImage: "checkmark")
                }
            }
            .disabled(!store.canSavePriorityLevels)
            .accessibilityIdentifier("save-priority-levels")

            if !store.priorityLevelsRelayConfirmed {
                Text("Connect this phone before saving. Offline edits stay local and are not queued for upload.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .task {
            let updates = NativeRelayLifecycle.shared.priorityLevelsUpdates(for: store.notificationContext)
            await store.openPriorityLevelsEditor()
            for await _ in updates {
                guard !Task.isCancelled else { break }
                store.refreshPriorityLevelsProjection()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task { await store.openPriorityLevelsEditor() }
        }
    }

    private func binding(for id: UUID,
                         keyPath: WritableKeyPath<PriorityLevelDraftRow, String>) -> Binding<String> {
        Binding(
            get: {
                store.priorityLevelsDraftRows.first(where: { $0.id == id })?[keyPath: keyPath] ?? ""
            },
            set: { value in
                var rows = store.priorityLevelsDraftRows
                guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
                rows[index][keyPath: keyPath] = value
                store.updatePriorityLevelsDraft(rows)
            })
    }

    private func remove(_ id: UUID) {
        var rows = store.priorityLevelsDraftRows
        rows.removeAll { $0.id == id }
        store.updatePriorityLevelsDraft(rows)
    }
}

@MainActor
private struct PriorityLevelDraftEditorRow: View {
    let row: PriorityLevelDraftRow
    @Binding var name: String
    @Binding var lowerBound: String
    @Binding var bounceAfterDays: String
    let onRemove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Level name", text: $name)
                .accessibilityIdentifier("priority-level-name-\(row.id.uuidString.lowercased())")
            HStack(spacing: 12) {
                TextField("Lower bound (0–1)", text: $lowerBound)
                    .keyboardType(.decimalPad)
                    .accessibilityIdentifier("priority-level-lower-bound-\(row.id.uuidString.lowercased())")
                TextField("Bounce after days (blank disables)", text: $bounceAfterDays)
                    .keyboardType(.decimalPad)
                    .accessibilityIdentifier("priority-level-bounce-days-\(row.id.uuidString.lowercased())")
            }
            Button(role: .destructive, action: onRemove) {
                Label("Remove level", systemImage: "minus.circle")
            }
            .accessibilityIdentifier("remove-priority-level-\(row.id.uuidString.lowercased())")
        }
        .padding(.vertical, 4)
    }
}

@MainActor
struct ReplacedByMessagesSection: View {
    let replacementKeys: [RequestKey]
    let messageLabel: (RequestKey, String) -> String
    let secondaryTextColor: Color

    static func orderedReplacementKeys(_ keys: [RequestKey]) -> [RequestKey] {
        keys.sorted {
            if $0.senderID.rawValue != $1.senderID.rawValue {
                return $0.senderID.rawValue < $1.senderID.rawValue
            }
            return $0.messageID.rawValue < $1.messageID.rawValue
        }
    }

    var body: some View {
        if !replacementKeys.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Replaced by")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(secondaryTextColor)
                ForEach(Self.orderedReplacementKeys(replacementKeys), id: \.self) { replacementKey in
                    NavigationLink(value: RelatedMessageTarget.replacement(replacementKey)) {
                        Text(messageLabel(replacementKey, String(localized: "Replacement message")))
                            .font(.subheadline)
                            .textSelection(.enabled)
                    }
                    .accessibilityIdentifier("request-replaced-by-" + replacementKey.messageID.rawValue)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
