import AttentionDomain
import HarklightNativeRelay
import Observation
import SwiftUI
import UIKit

@MainActor
struct HistoricalAnswerDraftView: View {
    let request: PresentedRequest
    let store: LivePresentationStore
    var retracted = false
    @FocusState private var focusedReplyActionID: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(MessageMarkdown.title(request.title?.rawValue ?? "Earlier question"))
                .harklightMessageFont(.headline, relativeTo: .headline, weight: .semibold)
            if let html = request.html?.rawValue {
                if store.messageFilesEnabled {
                    RevisionMessageBody(text: request.body?.rawValue ?? "", html: html, key: request.key, revision: request.requestRevision, enabled: true,
                        loadFiles: { try await store.messageBodyFiles(for: request.key, revision: request.requestRevision) },
                        previewFile: { file in try await store.prepareConversationPreview(file, for: request.key, revision: request.requestRevision) }, legacyFiles: request.deliveredFiles)
                } else {
                    MessageHTMLView(html: html)
                }
            } else if let body = request.body {
                Group {
                    if store.messageFilesEnabled {
                        RevisionMessageBody(text: body.rawValue, key: request.key, revision: request.requestRevision, enabled: store.messageFilesEnabled,
                            loadFiles: { try await store.messageBodyFiles(for: request.key, revision: request.requestRevision) },
                            previewFile: { file in try await store.prepareConversationPreview(file, for: request.key, revision: request.requestRevision) }, legacyFiles: request.deliveredFiles)
                    } else {
                        Text(MessageMarkdown.attributed(body.rawValue))
                    }
                }
                    .harklightType(.messageBody, scalesWithMessageText: true, standardFont: .body)
            }
            Text(retracted ? "Saved answer · request retracted. Its original wording and choices are retained." : "Not delivered · this selection belongs to the earlier question")
                .font(.caption).foregroundStyle(.hkSecondary)
            switch request.projection {
            case let .sender(sender):
                LiveProjectedSceneView(request: request, sender: sender, node: sender.scene,
                                       store: store, readOnly: true,
                                       focusedReplyActionID: $focusedReplyActionID,
                                       replyTextBinding: { .constant($0.replyText(in: request.draft)) })
            case let .compatibility(actions):
                LiveCompatibilityActions(request: request, actions: actions, store: store,
                                         readOnly: true,
                                         sendDisabled: true,
                                         focusedReplyActionID: $focusedReplyActionID,
                                         replyTextBinding: { .constant($0.replyText(in: request.draft)) })
            case let .groups(groups):
                LiveChoiceGroupsView(request: request, groups: groups, store: store,
                                     readOnly: true,
                                     focusedReplyActionID: $focusedReplyActionID,
                                     replyTextBinding: { .constant($0.replyText(in: request.draft)) })
            case .unsupported:
                Text("This saved answer format cannot be displayed.").font(.caption)
            }
        }
    }
}

private struct HistoricalVersionSelection: Identifiable, Sendable {
    let revision: UInt64
    var id: UInt64 { revision }
}

@MainActor
struct HistoricalVersionAccess: View {
    let key: RequestKey
    let store: LivePresentationStore
    let currentRevision: UInt64?
    let hasAcceptedUpdate: Bool
    let secondaryTextColor: Color
    let messageTextColor: Color
    let messageBackgroundColor: Color
    @State private var selection: HistoricalVersionSelection?

    private var revisionNumbers: [UInt64] {
        store.conversation(for: key)?.revisionNumbers ?? []
    }

    @ViewBuilder
    private func versionMenuItem(_ version: UInt64) -> some View {
        if version == 1 {
            Button("Original version") { selection = HistoricalVersionSelection(revision: version) }
                .accessibilityIdentifier("request-historical-version-\(version)")
        } else {
            Button("Version \(version)") { selection = HistoricalVersionSelection(revision: version) }
                .accessibilityIdentifier("request-historical-version-\(version)")
        }
    }

    var body: some View {
        Group {
            if let currentRevision, currentRevision > 1 {
                Menu {
                    ForEach(revisionNumbers.filter { $0 != currentRevision }, id: \.self) { version in
                        versionMenuItem(version)
                    }
                } label: {
                    Label(hasAcceptedUpdate
                          ? "Updated · version \(currentRevision)" : "Question version \(currentRevision)",
                          systemImage: "clock.arrow.circlepath")
                        .font(.caption)
                        .foregroundStyle(secondaryTextColor)
                }
                .accessibilityIdentifier("request-update-fact")
                .accessibilityHint("View earlier versions of this message")
            }
        }
        .sheet(item: $selection) { selected in
            HistoricalMessageVersionSheet(key: key, revision: selected.revision,
                store: store, messageTextColor: messageTextColor,
                messageBackgroundColor: messageBackgroundColor) {
                    selection = nil
                }
        }
    }
}

@MainActor
private struct HistoricalMessageVersionSheet: View {
    let key: RequestKey
    let revision: UInt64
    let store: LivePresentationStore
    let messageTextColor: Color
    let messageBackgroundColor: Color
    let onDone: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HistoricalVersionSheetHeader(revision: revision,
                messageTextColor: messageTextColor,
                messageBackgroundColor: messageBackgroundColor,
                onDone: onDone)
            if let version = store.historicalRequest(for: key, revision: revision) {
                HistoricalMessageVersionView(request: version, store: store)
            } else {
                ContentUnavailableView("This version is unavailable now",
                    systemImage: "questionmark.folder",
                    description: Text("No saved copy of this message version is available on this device."))
                    .accessibilityIdentifier("historical-version-unavailable")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(messageBackgroundColor.ignoresSafeArea())
        .foregroundStyle(messageTextColor)
        .tint(messageTextColor)
        .presentationDetents([.large])
    }
}

private struct HistoricalVersionSheetHeader: View {
    let revision: UInt64
    let messageTextColor: Color
    let messageBackgroundColor: Color
    let onDone: () -> Void

    var body: some View {
        HStack {
            Text(revision == 1 ? "Original version" : "Version \(revision)")
                .font(.headline)
                .foregroundStyle(messageTextColor)
            Spacer()
            Button("Done", action: onDone)
                .font(.body.weight(.semibold))
                .foregroundStyle(messageTextColor)
                .buttonStyle(.plain)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
        }
        .padding(.horizontal)
        .frame(maxWidth: .infinity)
        .background(messageBackgroundColor)
    }
}

@MainActor
private struct HistoricalMessageVersionView: View {
    let request: PresentedRequest
    let store: LivePresentationStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HistoricalMessageOverview(version: request.requestRevision,
                    title: request.title?.rawValue ?? "Message",
                    messageBody: request.body?.rawValue, messageHTML: request.html?.rawValue, stake: request.stakeText?.rawValue,
                    key: request.key, store: store, legacyFiles: request.deliveredFiles)
                HistoricalMessageReadOnlyResponse(request: request, store: store)
            }
            .frame(maxWidth: 680, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .accessibilityIdentifier("historical-message-version")
    }
}

private struct HistoricalMessageOverview: View {
    let version: UInt64
    let title: String
    let messageBody: String?
    let messageHTML: String?
    let stake: String?
    let key: RequestKey
    let store: LivePresentationStore
    var legacyFiles: [ConversationFile] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Version \(version)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.hkSecondary)
                .accessibilityIdentifier("historical-version-number")
            Text(title)
                .harklightMessageFont(.title2.weight(.semibold), relativeTo: .title2, weight: .semibold)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("historical-version-title")
            if let messageHTML {
                if store.messageFilesEnabled {
                    RevisionMessageBody(text: messageBody ?? "", html: messageHTML, key: key, revision: version, enabled: true,
                        loadFiles: { try await store.messageBodyFiles(for: key, revision: version) },
                        previewFile: { file in try await store.prepareConversationPreview(file, for: key, revision: version) }, legacyFiles: legacyFiles)
                } else {
                    MessageHTMLView(html: messageHTML)
                }
            } else if let messageBody {
                Group {
                    if store.messageFilesEnabled {
                        RevisionMessageBody(text: messageBody, key: key, revision: version, enabled: store.messageFilesEnabled,
                            loadFiles: { try await store.messageBodyFiles(for: key, revision: version) },
                            previewFile: { file in try await store.prepareConversationPreview(file, for: key, revision: version) }, legacyFiles: legacyFiles)
                    } else {
                        Text(MessageMarkdown.attributed(messageBody))
                    }
                }
                    .harklightType(.messageBody, scalesWithMessageText: true, standardFont: .body)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("historical-version-body")
            }
            if let stake {
                VStack(alignment: .leading, spacing: 4) {
                    Text("What’s at stake").font(.caption.weight(.semibold))
                    Text(MessageMarkdown.attributed(stake))
                        .harklightType(.messageBody, scalesWithMessageText: true, standardFont: .body)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

@MainActor
private struct HistoricalMessageReadOnlyResponse: View {
    let request: PresentedRequest
    let store: LivePresentationStore
    @FocusState private var focusedReplyActionID: String?

    @ViewBuilder
    var body: some View {
        switch request.projection {
        case let .sender(sender):
            LiveProjectedSceneView(request: request, sender: sender,
                node: sender.scene, store: store, readOnly: true,
                focusedReplyActionID: $focusedReplyActionID,
                replyTextBinding: { .constant($0.replyText(in: request.draft)) })
        case let .compatibility(actions):
            LiveCompatibilityActions(request: request, actions: actions,
                store: store, readOnly: true, sendDisabled: true,
                focusedReplyActionID: $focusedReplyActionID,
                replyTextBinding: { .constant($0.replyText(in: request.draft)) })
        case let .groups(groups):
            LiveChoiceGroupsView(request: request, groups: groups,
                store: store, readOnly: true,
                focusedReplyActionID: $focusedReplyActionID,
                replyTextBinding: { .constant($0.replyText(in: request.draft)) })
        case .unsupported:
            UpdateHarklightPlaceholder(secondaryTextColor: .hkSecondary)
        }
    }
}
