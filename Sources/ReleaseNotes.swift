import AttentionDomain
import Foundation
import Synchronization
import Observation
import SwiftUI

private struct GeneratedReleaseNotesFile: Decodable {
    let entries: [GeneratedReleaseNote]
}

private struct GeneratedReleaseNote: Decodable {
    struct Highlight: Decodable {
        let id: String
        let symbol: String
        let title: String
        let detail: String
    }

    let id: String
    let marketingVersion: String
    let testFlightBuildNumber: Int?
    let highlights: [Highlight]
}

struct HarklightReleaseNote: Identifiable, Sendable {
    struct Highlight: Identifiable, Sendable {
        let id: String
        let symbol: String
        let title: LocalizedStringResource
        let detail: LocalizedStringResource
    }

    let id: String
    let buildIdentifier: Int?
    /// Earliest build confirmed to contain this update when its first shipped build is unknown.
    let confirmedContainingBuildIdentifier: Int?
    let marketingVersion: String
    let historyDateDescription: LocalizedStringResource?
    /// Minimum installed build where an update can appear. For a numbered update,
    /// this is its evidenced first shipped build.
    let visibleFromBuildIdentifier: Int?
    /// What's New may present a subset: only unseen highlights, capped.
    var highlights: [Highlight]

    init(buildIdentifier: Int, marketingVersion: String, highlights: [Highlight]) {
        id = String(buildIdentifier)
        self.buildIdentifier = buildIdentifier
        confirmedContainingBuildIdentifier = nil
        self.marketingVersion = marketingVersion
        historyDateDescription = nil
        visibleFromBuildIdentifier = nil
        self.highlights = highlights
    }

    init(generatedIdentifier: String, buildIdentifier: Int,
         marketingVersion: String, highlights: [Highlight]) {
        id = generatedIdentifier
        self.buildIdentifier = buildIdentifier
        confirmedContainingBuildIdentifier = nil
        self.marketingVersion = marketingVersion
        historyDateDescription = nil
        visibleFromBuildIdentifier = nil
        self.highlights = highlights
    }

    init(
        historyIdentifier: String,
        marketingVersion: String,
        historyDateDescription: LocalizedStringResource,
        visibleFromBuildIdentifier: Int,
        confirmedContainingBuildIdentifier: Int? = nil,
        firstShippedBuildIdentifier: Int? = nil,
        highlights: [Highlight]
    ) {
        id = historyIdentifier
        buildIdentifier = firstShippedBuildIdentifier
        self.confirmedContainingBuildIdentifier = confirmedContainingBuildIdentifier
        self.marketingVersion = marketingVersion
        self.historyDateDescription = historyDateDescription
        self.visibleFromBuildIdentifier = firstShippedBuildIdentifier ?? visibleFromBuildIdentifier
        self.highlights = highlights
    }
}

enum HarklightReleaseNotes {
    /// Keep these older updates' identifiers stable for existing installations.
    /// Build 106 is the earliest confirmed containing build for the existing updates below;
    /// it does not establish when they first shipped.
    /// Generated release entries ship in Resources/HarklightReleaseNotes.json.
    static let updateEntries: [HarklightReleaseNote] = [
        HarklightReleaseNote(
            historyIdentifier: "failed-response-retry",
            marketingVersion: "0.1.0",
            historyDateDescription: LocalizedStringResource(
                "Response delivery improvements",
                comment: "Release-note heading for explaining and retrying known response delivery failures."),
            visibleFromBuildIdentifier: 79,
            highlights: [
                .init(
                    id: "failed-response-retry",
                    symbol: "exclamationmark.triangle",
                    title: LocalizedStringResource(
                        "See why a response was not accepted",
                        comment: "Release-note title for safe failure details and retrying a response."),
                    detail: LocalizedStringResource(
                        "Known delivery failures show any safe recorded detail, let you retry the same response, and let you copy the visible summary and full detail.",
                        comment: "Release-note detail for inspecting, retrying, and copying known delivery failures."))
            ]),
        HarklightReleaseNote(
            historyIdentifier: "reply-drafts-after-navigation",
            marketingVersion: "0.1.0",
            historyDateDescription: LocalizedStringResource(
                "Reply drafts stay while you browse",
                comment: "Release-note heading for unfinished replies retained during navigation."),
            visibleFromBuildIdentifier: 79,
            confirmedContainingBuildIdentifier: 106,
            highlights: [
                .init(
                    id: "reply-drafts-after-navigation",
                    symbol: "square.and.pencil",
                    title: LocalizedStringResource(
                        "Keep an unfinished Reply",
                        comment: "Release-note title for same-session Reply draft retention."),
                    detail: LocalizedStringResource(
                        "Leave a message and come back before closing the app; your unsent text and choices are still there.",
                        comment: "Release-note detail for same-session Reply draft retention."))
            ]),
        HarklightReleaseNote(
            historyIdentifier: "chat-row-activity",
            marketingVersion: "0.1.0",
            historyDateDescription: LocalizedStringResource(
                "Chat activity in the Inbox",
                comment: "Release-note heading for message-row Chat activity."),
            visibleFromBuildIdentifier: 79,
            confirmedContainingBuildIdentifier: 106,
            highlights: [
                .init(
                    id: "chat-row-activity",
                    symbol: "bubble.left.and.bubble.right.fill",
                    title: LocalizedStringResource(
                        "See when Chat needs attention",
                        comment: "Release-note title for the Inbox Chat activity marker."),
                    detail: LocalizedStringResource(
                        "A Chat icon appears after a conversation starts. It fills for an unseen agent reply, even on a closed request, and returns to an outline after you view Chat.",
                        comment: "Release-note detail for started, unread, and read Chat markers."))
            ]),
        HarklightReleaseNote(
            historyIdentifier: "example-messages-removed",
            marketingVersion: "0.1.0",
            historyDateDescription: LocalizedStringResource(
                "Example messages removed",
                comment: "Release-note heading for removal of local example messages."),
            visibleFromBuildIdentifier: 79,
            confirmedContainingBuildIdentifier: 106,
            highlights: [
                .init(
                    id: "example-messages-removed",
                    symbol: "tray",
                    title: LocalizedStringResource(
                        "Example messages are gone from the app",
                        comment: "Release-note title for removing example messages."),
                    detail: LocalizedStringResource(
                        "The app no longer adds example messages, and Settings no longer offers that option.",
                        comment: "Release-note detail for example message removal."))
            ]),
        HarklightReleaseNote(
            historyIdentifier: "changes-after-build-79",
            marketingVersion: "0.1.0",
            historyDateDescription: LocalizedStringResource(
                "Changes since Build 79",
                comment: "Release-note heading for changes after the last numbered update."),
            visibleFromBuildIdentifier: 79,
            confirmedContainingBuildIdentifier: 106,
            highlights: [
                .init(
                    id: "inbox-message-context",
                    symbol: "tray.full",
                    title: LocalizedStringResource(
                        "More context in the Inbox",
                        comment: "Release-note title for optional request details and related messages."),
                    detail: LocalizedStringResource(
                        "Related messages can appear together. Priority, deadlines, and what’s at stake appear when provided.",
                        comment: "Release-note detail for conditional request context in the Inbox.")),
                .init(
                    id: "simpler-chat-display",
                    symbol: "bubble.left.and.bubble.right",
                    title: LocalizedStringResource(
                        "A simpler Chat view",
                        comment: "Release-note title for less repeated information in Chat."),
                    detail: LocalizedStringResource(
                        "Original messages no longer show an extra version label, and repeated status rows are gone.",
                        comment: "Release-note detail for simplified Chat labels and status display.")),
                .init(
                    id: "chat-unsent-text",
                    symbol: "square.and.pencil",
                    title: LocalizedStringResource(
                        "Chat keeps unsent text",
                        comment: "Release-note title for confirmed Chat sending and draft retention."),
                    detail: LocalizedStringResource(
                        "Send with the keyboard or button. Only confirmed sent text clears; unsent text and later edits stay.",
                        comment: "Release-note detail for Chat Send and draft retention.")),
                .init(
                    id: "post-ack-connection-diagnostics",
                    symbol: "network",
                    title: LocalizedStringResource(
                        "Clearer connection diagnostics",
                        comment: "Release-note title for identifying failed post-sync steps."),
                    detail: LocalizedStringResource(
                        "Connection reports can identify the conversation check that stopped syncing without including message content.",
                        comment: "Release-note detail for safe post-sync failure diagnostics.")),
                .init(
                    id: "no-reply-delivery-diagnostics",
                    symbol: "tray.and.arrow.down",
                    title: LocalizedStringResource(
                        "More detail for no-reply answers",
                        comment: "Release-note title for additional support details about a no-reply answer."),
                    detail: LocalizedStringResource(
                        "Support diagnostics can show whether a response arrived and whether the message is in Inbox or Replied.",
                        comment: "Release-note detail for safe no-reply response and routing diagnostics.")),
            ])
    ]

    /// Keep entries newest first. A future build stays hidden until that build is installed.
    static let entries: [HarklightReleaseNote] = [
        HarklightReleaseNote(
            buildIdentifier: 119,
            marketingVersion: "0.1.0",
            highlights: [
                .init(
                    id: "whats-new-per-build",
                    symbol: "sparkles",
                    title: LocalizedStringResource(
                        "See what's new in each release",
                        comment: "Release-note title for showing current-build notes automatically."),
                    detail: LocalizedStringResource(
                        "What’s New opens the first time you use a release with new notes. New release notes show their build number here and in Settings.",
                        comment: "Release-note detail for automatic presentation and build labels."))
            ]),
        // Conservative estimate; adjust if the archive reports a different build.
        HarklightReleaseNote(
            buildIdentifier: 79,
            marketingVersion: "0.1.0",
            highlights: [
                .init(
                    id: "detail-edge-pull-removal",
                    symbol: "arrow.up.arrow.down",
                    title: LocalizedStringResource(
                        "Message scrolling stays in place",
                        comment: "Release-note title for keeping the selected message when the person pulls past its edge."),
                    detail: LocalizedStringResource(
                        "Pulling past the top or bottom of a message no longer switches to another one.",
                        comment: "Release-note detail for removing edge-pull message navigation."))
            ]),
        // Conservative estimate; adjust if the archive reports a different build.
        HarklightReleaseNote(
            buildIdentifier: 78,
            marketingVersion: "0.1.0",
            highlights: [
                .init(
                    id: "reply-checkmark-commit",
                    symbol: "square.and.pencil",
                    title: LocalizedStringResource(
                        "Reply waits for the checkmark",
                        comment: "Release-note title for committing a Reply only when the person taps the checkmark."),
                    detail: LocalizedStringResource(
                        "Your text and choices stay in the Reply box until you send your answer.",
                        comment: "Release-note detail for keeping Reply contents local until submission."))
            ]),
        // Conservative estimate; adjust if the archive reports a different build.
        HarklightReleaseNote(
            buildIdentifier: 77,
            marketingVersion: "0.1.0",
            highlights: [
                .init(
                    id: "inbox-answer-recovery",
                    symbol: "tray",
                    title: LocalizedStringResource(
                        "Answers keep the inbox moving",
                        comment: "Release-note title for keeping inbox delivery moving when one answer cannot be reconciled."),
                    detail: LocalizedStringResource(
                        "Saved answers keep the same identity when syncing, and one unavailable answer will not stop other messages.",
                        comment: "Release-note detail for stable answer identity and isolated inbox recovery."))
            ]),
        // Conservative estimate; adjust if the archive reports a different build.
        HarklightReleaseNote(
            buildIdentifier: 76,
            marketingVersion: "0.1.0",
            highlights: [
                .init(
                    id: "plain-connection-language",
                    symbol: "arrow.triangle.2.circlepath",
                    title: LocalizedStringResource(
                        "Clearer connection messages",
                        comment: "Release-note title for plain language in connection controls."),
                    detail: LocalizedStringResource(
                        "Connection controls explain server changes and when a switch cannot be completed.",
                        comment: "Release-note detail for plain connection and server-switch wording."))
            ]),
        // Conservative estimate; adjust if the archive reports a different build.
        HarklightReleaseNote(
            buildIdentifier: 75,
            marketingVersion: "0.1.0",
            highlights: [
                .init(
                    id: "reply-text-light",
                    symbol: "square.and.pencil",
                    title: LocalizedStringResource(
                        "Reply text is light",
                        comment: "Release-note title for light Reply text in every appearance."),
                    detail: LocalizedStringResource(
                        "Reply text stays light in both appearances, with a matching cursor and placeholder in editable fields.",
                        comment: "Release-note detail for light text, cursor, and placeholder across Reply surfaces."))
            ]),
        // Conservative estimate; adjust if the archive reports a different build.
        HarklightReleaseNote(
            buildIdentifier: 74,
            marketingVersion: "0.1.0",
            highlights: [
                .init(
                    id: "message-data-detectors",
                    symbol: "link",
                    title: LocalizedStringResource(
                        "Tap detected details in messages",
                        comment: "Release-note title for system data detection in message details."),
                    detail: LocalizedStringResource(
                        "Links, dates, phone numbers, and addresses open with iOS actions.",
                        comment: "Release-note detail for data detector tap actions in message details."))
            ]),
        // Conservative estimate; adjust if the archive reports a different build.
        HarklightReleaseNote(
            buildIdentifier: 73,
            marketingVersion: "0.1.0",
            highlights: [
                .init(
                    id: "superseded-message-links",
                    symbol: "arrow.uturn.backward",
                    title: LocalizedStringResource(
                        "See what a message replaces",
                        comment: "Release-note title for linked superseded messages."),
                    detail: LocalizedStringResource(
                        "Open an earlier message from its replacement without replying to it.",
                        comment: "Release-note detail for read-only navigation to a superseded message."))
            ]),
        // Conservative estimate; adjust if the archive reports a different build.
        HarklightReleaseNote(
            buildIdentifier: 72,
            marketingVersion: "0.1.0",
            highlights: [
                .init(
                    id: "reply-and-detail-responsiveness",
                    symbol: "square.and.pencil",
                    title: LocalizedStringResource(
                        "Less repeated work while replying and scrolling",
                        comment: "Release-note title for less repeated work while replying and scrolling."),
                    detail: LocalizedStringResource(
                        "Typing a Reply and scrolling within a message avoid repeated refreshes.",
                        comment: "Release-note detail for Reply typing and message scrolling responsiveness."))
            ]),
        // Conservative estimate; adjust if the archive reports a different build.
        HarklightReleaseNote(
            buildIdentifier: 71,
            marketingVersion: "0.1.0",
            highlights: [
                .init(
                    id: "reply-familiar-backgrounds",
                    symbol: "square.and.pencil",
                    title: LocalizedStringResource(
                        "Reply keeps its usual background",
                        comment: "Release-note title for restoring Reply surface colors."),
                    detail: LocalizedStringResource(
                        "Reply text stays easy to read in dark appearance.",
                        comment: "Release-note detail for light Reply text and cursor in dark appearance."))
            ]),
        // Conservative estimate; adjust if the archive reports a different build.
        HarklightReleaseNote(
            buildIdentifier: 70,
            marketingVersion: "0.1.0",
            highlights: [
                .init(
                    id: "account-phone-outcome-sync",
                    symbol: "arrow.triangle.2.circlepath",
                    title: LocalizedStringResource(
                        "Seen and replies sync across your phones",
                        comment: "Release-note title for showing the same request outcome across an account's phones."),
                    detail: LocalizedStringResource(
                        "Each phone shows the same Seen state, reply, No comment choice, and Chat unread status.",
                        comment: "Release-note detail for shared request outcomes and Chat read state across account phones."))
            ]),
        // Conservative estimate; adjust if the archive reports a different build.
        HarklightReleaseNote(
            buildIdentifier: 69,
            marketingVersion: "0.1.0",
            highlights: [
                .init(
                    id: "invitation-after-disconnect",
                    symbol: "link",
                    title: LocalizedStringResource(
                        "Invitation links work after Disconnect",
                        comment: "Release-note title for joining another invitation while an earlier server removal is unconfirmed."),
                    detail: LocalizedStringResource(
                        "An earlier removal may still be pending; join the new invitation, then retry that removal later.",
                        comment: "Release-note detail for joining another invitation while keeping an earlier removal retryable."))
            ]),
        HarklightReleaseNote(
            buildIdentifier: 68,
            marketingVersion: "0.1.0",
            highlights: [
                .init(
                    id: "reply-light-on-black",
                    symbol: "square.and.pencil",
                    title: LocalizedStringResource(
                        "Reply boxes are light on black",
                        comment: "Release-note title for readable Reply fields in every appearance."),
                    detail: LocalizedStringResource(
                        "Reply text and the cursor stay light against a black background.",
                        comment: "Release-note detail for the Reply fields' fixed black surface and light text."))
            ]),
        // Conservative estimate; adjust if the archive reports a different build.
        HarklightReleaseNote(
            buildIdentifier: 67,
            marketingVersion: "0.1.0",
            highlights: [
                .init(
                    id: "reply-input-surface",
                    symbol: "square.and.pencil",
                    title: LocalizedStringResource(
                        "A more comfortable Reply field",
                        comment: "Release-note title for the refined Reply editor surface."),
                    detail: LocalizedStringResource(
                        "The editor text now has breathing room, with a subtle fill and corners that fit the Reply box.",
                        comment: "Release-note detail for the Reply editor padding, fill, and shape."))
            ]),
        // Conservative estimate; adjust if the archive reports a different build.
        HarklightReleaseNote(
            buildIdentifier: 66,
            marketingVersion: "0.1.0",
            highlights: [
                .init(
                    id: "duo-answered-top-bar",
                    symbol: "checkmark",
                    title: LocalizedStringResource(
                        "See completed requests on Duo",
                        comment: "Release-note title for completed reply status in the Duo detail toolbar."),
                    detail: LocalizedStringResource(
                        "The message toolbar keeps completed reply status visible.",
                        comment: "Release-note detail for the Answered status in the Duo detail toolbar.")),
                .init(
                    id: "chat-after-answer",
                    symbol: "bubble.left.and.bubble.right",
                    title: LocalizedStringResource(
                        "Chat keeps working after you answer",
                        comment: "Release-note title for continuing a request's conversation after its answer."),
                    detail: LocalizedStringResource(
                        "Send follow-up messages and attachments after replying or choosing No comment.",
                        comment: "Release-note detail for Chat remaining available after an answer."))
            ]),
        // Conservative estimate; adjust if the archive reports a different build.
        HarklightReleaseNote(
            buildIdentifier: 65,
            marketingVersion: "0.1.0",
            highlights: [
                .init(
                    id: "landscape-default-split",
                    symbol: "rectangle.split.2x1",
                    title: LocalizedStringResource(
                        "Landscape uses the system's default split",
                        comment: "Release-note title for the trial of the default landscape split style."),
                    detail: LocalizedStringResource(
                        "The Inbox uses the system's default split style, with landscape inline Chat unchanged.",
                        comment: "Release-note detail for the default landscape split-style trial while preserving inline Chat."))
            ]),
        HarklightReleaseNote(
            buildIdentifier: 64,
            marketingVersion: "0.1.0",
            highlights: [
                .init(
                    id: "toolbar-actions",
                    symbol: "hand.tap",
                    title: LocalizedStringResource(
                        "Open Settings and Chat on the first tap",
                        comment: "Release-note title for reachable Settings and Chat toolbar actions."),
                    detail: LocalizedStringResource(
                        "Warnings remain available from the Inbox toolbar without covering Settings or Chat.",
                        comment: "Release-note detail for keeping the warning popover user-triggered."))
            ]),
        HarklightReleaseNote(
            buildIdentifier: 63,
            marketingVersion: "0.1.0",
            highlights: [
                .init(
                    id: "duo-book-split",
                    symbol: "rectangle.split.2x1",
                    title: LocalizedStringResource(
                        "A more natural split on iPhone Duo",
                        comment: "Release-note title for the native split adapting to the Duo fold."),
                    detail: LocalizedStringResource(
                        "In landscape, your Inbox and message panes adapt around the center fold.",
                        comment: "Release-note detail for the Duo book-pose split."))
            ]),
        // Conservative estimate; adjust if the archive reports a different build.
        HarklightReleaseNote(
            buildIdentifier: 62,
            marketingVersion: "0.1.0",
            highlights: [
                .init(
                    id: "reply-box",
                    symbol: "square.and.pencil",
                    title: LocalizedStringResource(
                        "A single rounded Reply box",
                        comment: "Release-note title for the combined Reply label and editor."),
                    detail: LocalizedStringResource(
                        "The Reply label and full-width editor now sit together in one rounded box.",
                        comment: "Release-note detail about the rounded Reply box."))
            ]),
        // Conservative estimate; adjust if the archive reports a different build.
        HarklightReleaseNote(
            buildIdentifier: 61,
            marketingVersion: "0.1.0",
            highlights: [
                .init(
                    id: "inbox-scrolling",
                    symbol: "list.bullet",
                    title: LocalizedStringResource(
                        "Scroll through your Inbox more smoothly",
                        comment: "Release-note title for smoother Inbox scrolling."),
                    detail: LocalizedStringResource(
                        "Scrolling the inbox list does less work, so it should feel smoother.",
                        comment: "Release-note detail about reduced work during Inbox list scrolling.")),
                .init(
                    id: "release-note-format",
                    symbol: "sparkles",
                    title: LocalizedStringResource(
                        "See clearer release notes",
                        comment: "Release-note title for the updated note presentation."),
                    detail: LocalizedStringResource(
                        "Each update now has an icon, a short title and a clear description.",
                        comment: "Release-note detail about the updated notes."))
            ]),
        HarklightReleaseNote(
            buildIdentifier: 59,
            marketingVersion: "0.1.0",
            highlights: [
                .init(
                    id: "settings-toolbar",
                    symbol: "gearshape",
                    title: LocalizedStringResource(
                        "Settings in the toolbar",
                        comment: "Short release-note title for opening Settings from the top toolbar."),
                    detail: LocalizedStringResource(
                        "Open Settings from the top toolbar on any screen size.",
                        comment: "One-sentence release-note detail about reaching Settings."))
            ]),
        HarklightReleaseNote(
            buildIdentifier: 1,
            marketingVersion: "0.1.0",
            highlights: [
                .init(
                    id: "whats-new-sheet",
                    symbol: "sparkles",
                    title: LocalizedStringResource(
                        "What’s New after an update",
                        comment: "Short release-note title for the update summary."),
                    detail: LocalizedStringResource(
                        "See a short summary the first time you open a release that includes notes.",
                        comment: "One-sentence release-note detail about the update summary.")),
                .init(
                    id: "release-notes-settings",
                    symbol: "doc.text",
                    title: LocalizedStringResource(
                        "Release notes in Settings",
                        comment: "Short release-note title for the update history."),
                    detail: LocalizedStringResource(
                        "Find this and earlier updates in Settings.",
                        comment: "One-sentence release-note detail about the update history."))
            ])
    ]

    /// The older dated entry remains Settings-only. Its changes shipped before
    /// Build 59, but their archived build numbers are unavailable.
    static let historyEntries: [HarklightReleaseNote] = [
        HarklightReleaseNote(
            historyIdentifier: "earlier-on-2026-10-25",
            marketingVersion: "0.1.0",
            historyDateDescription: LocalizedStringResource(
                "Earlier on October 25, 2026",
                comment: "Date label for shipped changes whose build number is unknown."),
            visibleFromBuildIdentifier: 59,
            highlights: [
                .init(
                    id: "inline-reply-field",
                    symbol: "square.and.pencil",
                    title: LocalizedStringResource(
                        "Reply right from the message",
                        comment: "Release-note title for composing a text reply inline with a request."),
                    detail: LocalizedStringResource(
                        "Write and send a text reply from the request itself.",
                        comment: "Release-note detail about the inline reply field.")),
                .init(
                    id: "listening-status",
                    symbol: "waveform",
                    title: LocalizedStringResource(
                        "See when your agent is listening",
                        comment: "Release-note title for listening availability in Chat."),
                    detail: LocalizedStringResource(
                        "The Chat sheet shows listening status near the composer.",
                        comment: "Release-note detail about listening availability.")),
                .init(
                    id: "chat-toolbar",
                    symbol: "bubble.left.and.bubble.right",
                    title: LocalizedStringResource(
                        "Open Chat from the message toolbar",
                        comment: "Release-note title for opening Chat from a message."),
                    detail: LocalizedStringResource(
                        "Find Chat in the message toolbar and see when a conversation is unavailable.",
                        comment: "Release-note detail about Chat access and availability.")),
                .init(
                    id: "chat-history-keyboard",
                    symbol: "keyboard",
                    title: LocalizedStringResource(
                        "Keep your keyboard while reading",
                        comment: "Release-note title for using the keyboard while browsing Chat history."),
                    detail: LocalizedStringResource(
                        "Scroll through older Chat messages without losing the keyboard, or swipe the history to dismiss it.",
                        comment: "Release-note detail about keyboard behavior in Chat history."))
            ])
    ]

    static func currentBuildIdentifier(in bundle: Bundle = .main) -> String? {
        let value: String
        if ProcessInfo.processInfo.environment["HARKLIGHT_RELEASE_NOTES_UI_TEST"] == "1",
           let testBuild = ProcessInfo.processInfo.environment["HARKLIGHT_RELEASE_NOTES_UI_TEST_BUILD"],
           !testBuild.isEmpty {
            value = testBuild
        } else if let bundleBuild = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
                  !bundleBuild.isEmpty {
            value = bundleBuild
        } else {
            return nil
        }
        // An App Store suffix identifies the same release notes as its TestFlight build.
        let components = value.split(separator: ".", omittingEmptySubsequences: false)
        if components.count > 1, components.allSatisfy({
            !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) }
        }), let build = components.first {
            return String(build)
        }
        return value
    }

    static func generatedEntries(
        from data: Data,
        currentBuildIdentifier: String?
    ) throws -> [HarklightReleaseNote] {
        let file = try JSONDecoder().decode(GeneratedReleaseNotesFile.self, from: data)
        let runtimeBuild = currentBuildIdentifier.flatMap(Int.init)
        return file.entries.compactMap { entry in
            guard let build = entry.testFlightBuildNumber ?? runtimeBuild else { return nil }
            let highlights = entry.highlights.map { highlight in
                HarklightReleaseNote.Highlight(
                    id: highlight.id,
                    symbol: highlight.symbol,
                    title: LocalizedStringResource(String.LocalizationValue(highlight.title)),
                    detail: LocalizedStringResource(String.LocalizationValue(highlight.detail)))
            }
            return HarklightReleaseNote(
                generatedIdentifier: entry.id,
                buildIdentifier: build,
                marketingVersion: entry.marketingVersion,
                highlights: highlights)
        }
    }

    /// Decoded main-bundle notes by build identifier. The bundled file never
    /// changes while the app runs, and Settings asks on every evaluation.
    private static let mainBundleEntries = Mutex<[String?: [HarklightReleaseNote]]>([:])

    static func numberedEntries(
        currentBuildIdentifier: String?,
        in bundle: Bundle = .main
    ) -> [HarklightReleaseNote] {
        guard bundle == .main else {
            return decodedNumberedEntries(currentBuildIdentifier: currentBuildIdentifier, in: bundle)
        }
        if let kept = mainBundleEntries.withLock({ $0[currentBuildIdentifier] }) { return kept }
        let decoded = decodedNumberedEntries(currentBuildIdentifier: currentBuildIdentifier, in: bundle)
        mainBundleEntries.withLock { $0[currentBuildIdentifier] = decoded }
        return decoded
    }

    private static func decodedNumberedEntries(
        currentBuildIdentifier: String?,
        in bundle: Bundle
    ) -> [HarklightReleaseNote] {
        let generated: [HarklightReleaseNote]
        if let url = bundle.url(forResource: "HarklightReleaseNotes", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let decoded = try? generatedEntries(from: data,
                                               currentBuildIdentifier: currentBuildIdentifier) {
            generated = decoded
        } else {
            generated = []
        }
        return generated + entries
    }

    static func releasedEntries(
        currentBuildIdentifier: String?,
        entries: [HarklightReleaseNote] = HarklightReleaseNotes.entries
    ) -> [HarklightReleaseNote] {
        guard let currentBuild = currentBuildIdentifier.flatMap(Int.init) else { return [] }
        let released = entries.compactMap { note -> (note: HarklightReleaseNote, build: Int)? in
            guard let build = note.buildIdentifier, build <= currentBuild else {
                return nil
            }
            return (note: note, build: build)
        }
        return released.sorted { $0.build > $1.build }.map(\.note)
    }

    static func visibleUpdateEntries(
        currentBuildIdentifier: String?,
        entries: [HarklightReleaseNote] = HarklightReleaseNotes.updateEntries
    ) -> [HarklightReleaseNote] {
        guard let currentBuild = currentBuildIdentifier.flatMap(Int.init) else { return [] }
        return entries.filter { ($0.visibleFromBuildIdentifier ?? Int.max) <= currentBuild }
    }

    static func settingsHistory(
        currentBuildIdentifier: String?,
        entries: [HarklightReleaseNote]? = nil,
        historyEntries: [HarklightReleaseNote] = HarklightReleaseNotes.historyEntries,
        updateEntries: [HarklightReleaseNote] = HarklightReleaseNotes.updateEntries
    ) -> [HarklightReleaseNote] {
        guard let currentBuild = currentBuildIdentifier.flatMap(Int.init) else { return [] }
        let entries = entries ?? HarklightReleaseNotes.entries
        let visibleUpdates = visibleUpdateEntries(currentBuildIdentifier: currentBuildIdentifier,
                                                 entries: updateEntries)
        let buildNotes = releasedEntries(currentBuildIdentifier: currentBuildIdentifier,
                                         entries: entries)
            .compactMap { note -> (note: HarklightReleaseNote, build: Int, priority: Int)? in
                guard let build = note.buildIdentifier else { return nil }
                return (note, build, 1)
            }
        let datedNotes = historyEntries.compactMap {
            note -> (note: HarklightReleaseNote, build: Int, priority: Int)? in
            guard note.buildIdentifier == nil,
                  let visibleFrom = note.visibleFromBuildIdentifier,
                  visibleFrom <= currentBuild else { return nil }
            return (note, visibleFrom, 0)
        }
        let earlierNotes = (buildNotes + datedNotes)
            .sorted {
                if $0.build != $1.build { return $0.build > $1.build }
                return $0.priority > $1.priority
            }
            .map(\.note)
        return visibleUpdates + earlierNotes
    }

    /// Settings history from the same entries What's New presents: the
    /// generated release file plus the hand-written catalogue.
    static func settingsNotes(
        currentBuildIdentifier: String? = currentBuildIdentifier(),
        in bundle: Bundle = .main
    ) -> [HarklightReleaseNote] {
        settingsHistory(currentBuildIdentifier: currentBuildIdentifier,
                        entries: numberedEntries(currentBuildIdentifier: currentBuildIdentifier, in: bundle))
    }
}

enum ReleaseNotesLifecycle {
    // Earlier numbered notes predate first-install release announcements.
    // Keep their existing first-install behavior when a person installs an old build.
    private static let lastHistoricalBuildIdentifier = 79
    static let seenBuildIdentifiersDefaultsKey = "release-notes.seen-build-identifiers"
    static let lastSeenBuildIdentifierDefaultsKey = "release-notes.last-seen-build-identifier"
    static let seenUpdateIdentifiersDefaultsKey = "release-notes.seen-update-identifiers"
    static let seenHighlightIdentifiersDefaultsKey = "release-notes.seen-highlight-identifiers"
    /// What's New shows at most this many rows; the rest stay in Settings history.
    static let whatsNewRowLimit = 5

    /// A highlight's seen identity. A carried pending entry keeps its id across builds,
    /// so a row seen under one build number is not shown again under the next.
    static func highlightIdentifier(_ note: HarklightReleaseNote,
                                    _ highlight: HarklightReleaseNote.Highlight) -> String {
        "\(note.id)/\(highlight.id)"
    }

    /// Keeps only highlights the person has not seen, dropping entries left empty.
    static func unseenHighlights(in notes: [HarklightReleaseNote],
                                 seen: Set<String>) -> [HarklightReleaseNote] {
        notes.compactMap { note in
            guard !note.highlights.isEmpty else { return note }
            var unseen = note
            unseen.highlights = note.highlights.filter { !seen.contains(highlightIdentifier(note, $0)) }
            return unseen.highlights.isEmpty ? nil : unseen
        }
    }

    /// The newest `limit` rows: numbered releases newest build first, then earlier
    /// updates, and within an entry the most recently added highlight first.
    static func capped(_ notes: [HarklightReleaseNote],
                       limit: Int = whatsNewRowLimit) -> (notes: [HarklightReleaseNote], hiddenCount: Int) {
        let ordered = notes.enumerated().sorted { lhs, rhs in
            switch (lhs.element.buildIdentifier, rhs.element.buildIdentifier) {
            case let (l?, r?) where l != r: return l > r
            case (.some, nil): return true
            case (nil, .some): return false
            default: return lhs.offset < rhs.offset
            }
        }.map(\.element)
        var remaining = limit
        var shown: [HarklightReleaseNote] = []
        var hidden = 0
        for note in ordered {
            guard !note.highlights.isEmpty else { shown.append(note); continue }
            let newestFirst = Array(note.highlights.reversed())
            let kept = Array(newestFirst.prefix(max(remaining, 0)))
            hidden += newestFirst.count - kept.count
            remaining -= kept.count
            guard !kept.isEmpty else { continue }
            var visible = note
            visible.highlights = kept
            shown.append(visible)
        }
        return (shown, hidden)
    }

    static func lastSeenBuildIdentifier(defaults: UserDefaults) -> Int? {
        if let storedBuild = defaults.object(forKey: lastSeenBuildIdentifierDefaultsKey) as? Int {
            return storedBuild
        }
        guard let seenBuildIdentifiers = defaults.stringArray(
            forKey: seenBuildIdentifiersDefaultsKey) else { return nil }
        return seenBuildIdentifiers.compactMap(Int.init).max() ?? 0
    }

    static func notesToPresent(
        currentBuildIdentifier: String?,
        entries: [HarklightReleaseNote] = HarklightReleaseNotes.entries,
        updateEntries: [HarklightReleaseNote] = HarklightReleaseNotes.updateEntries,
        seenUpdateIdentifiers: Set<String> = [],
        seenBuildIdentifiers: Set<Int> = [],
        seenHighlightIdentifiers: Set<String> = [],
        lastSeenBuildIdentifier: Int?,
        hasPriorAppState: Bool
    ) -> [HarklightReleaseNote] {
        unseenHighlights(in: candidateNotes(
            currentBuildIdentifier: currentBuildIdentifier, entries: entries, updateEntries: updateEntries,
            seenUpdateIdentifiers: seenUpdateIdentifiers, seenBuildIdentifiers: seenBuildIdentifiers,
            lastSeenBuildIdentifier: lastSeenBuildIdentifier, hasPriorAppState: hasPriorAppState),
            seen: seenHighlightIdentifiers)
    }

    private static func candidateNotes(
        currentBuildIdentifier: String?,
        entries: [HarklightReleaseNote],
        updateEntries: [HarklightReleaseNote],
        seenUpdateIdentifiers: Set<String>,
        seenBuildIdentifiers: Set<Int>,
        lastSeenBuildIdentifier: Int?,
        hasPriorAppState: Bool
    ) -> [HarklightReleaseNote] {
        let released = HarklightReleaseNotes.releasedEntries(
            currentBuildIdentifier: currentBuildIdentifier,
            entries: entries)
        let unseenUpdates = HarklightReleaseNotes.visibleUpdateEntries(
            currentBuildIdentifier: currentBuildIdentifier,
            entries: updateEntries).filter { !seenUpdateIdentifiers.contains($0.id) }
        guard let lastSeenBuildIdentifier else {
            if hasPriorAppState {
                return unseenUpdates + Array(released.prefix(1))
            }
            // A new installation should see notes written for its own current
            // release, while older history remains available from Settings.
            guard let currentBuild = currentBuildIdentifier.flatMap(Int.init) else { return [] }
            return released.filter {
                guard let build = $0.buildIdentifier else { return false }
                return build > lastHistoricalBuildIdentifier && build == currentBuild
            }
        }
        return unseenUpdates + released.filter {
            guard let build = $0.buildIdentifier else { return false }
            return build > lastSeenBuildIdentifier && !seenBuildIdentifiers.contains(build)
        }
    }
}

@MainActor
@Observable
final class ReleaseNotesPresentation {
    private(set) var notesToShow: [HarklightReleaseNote] = []
    /// Unseen rows beyond the What's New limit; they remain in Settings history.
    private(set) var hiddenHighlightCount = 0
    @ObservationIgnored private let defaults: UserDefaults

    var isShowingCurrentRelease = false

    init(
        currentBuildIdentifier: String?,
        hasPriorAppState: Bool,
        entries: [HarklightReleaseNote]? = nil,
        defaults: UserDefaults = .standard
    ) {
        self.defaults = defaults
        let entries = entries ?? HarklightReleaseNotes.entries
        let lastSeenBuildIdentifier = ReleaseNotesLifecycle.lastSeenBuildIdentifier(defaults: defaults)
        let seenUpdateIdentifiers = Set(defaults.stringArray(
            forKey: ReleaseNotesLifecycle.seenUpdateIdentifiersDefaultsKey) ?? [])
        let seenBuildIdentifiers = Set((defaults.stringArray(
            forKey: ReleaseNotesLifecycle.seenBuildIdentifiersDefaultsKey) ?? [])
            .compactMap(Int.init))
        let seenHighlightIdentifiers = Set(defaults.stringArray(
            forKey: ReleaseNotesLifecycle.seenHighlightIdentifiersDefaultsKey) ?? [])
        let visibleUpdates = HarklightReleaseNotes.visibleUpdateEntries(
            currentBuildIdentifier: currentBuildIdentifier)
        let released = HarklightReleaseNotes.releasedEntries(
            currentBuildIdentifier: currentBuildIdentifier,
            entries: entries)
        let unseen = ReleaseNotesLifecycle.notesToPresent(
            currentBuildIdentifier: currentBuildIdentifier,
            entries: entries,
            seenUpdateIdentifiers: seenUpdateIdentifiers,
            seenBuildIdentifiers: seenBuildIdentifiers,
            seenHighlightIdentifiers: seenHighlightIdentifiers,
            lastSeenBuildIdentifier: lastSeenBuildIdentifier,
            hasPriorAppState: hasPriorAppState)
        let capped = ReleaseNotesLifecycle.capped(unseen)
        notesToShow = capped.notes
        hiddenHighlightCount = capped.hiddenCount

        if let currentBuild = currentBuildIdentifier.flatMap(Int.init) {
            defaults.set(seenUpdateIdentifiers.union(visibleUpdates.map(\.id)).sorted(),
                         forKey: ReleaseNotesLifecycle.seenUpdateIdentifiersDefaultsKey)
            let maxSeenBuild = max(currentBuild, lastSeenBuildIdentifier ?? 0)
            defaults.set(maxSeenBuild,
                         forKey: ReleaseNotesLifecycle.lastSeenBuildIdentifierDefaultsKey)
            let seenBuildIdentifiers = Set(defaults.stringArray(
                forKey: ReleaseNotesLifecycle.seenBuildIdentifiersDefaultsKey) ?? [])
                .union(released.compactMap(\.buildIdentifier).map(String.init))
                .union([String(maxSeenBuild)])
            defaults.set(seenBuildIdentifiers.sorted(),
                         forKey: ReleaseNotesLifecycle.seenBuildIdentifiersDefaultsKey)
            // Every offered row counts as seen, including those past the limit;
            // the full list stays one tap away in Settings.
            let offered = unseen.flatMap { note in
                note.highlights.map { ReleaseNotesLifecycle.highlightIdentifier(note, $0) }
            }
            defaults.set(seenHighlightIdentifiers.union(offered).sorted(),
                         forKey: ReleaseNotesLifecycle.seenHighlightIdentifiersDefaultsKey)
        }
        isShowingCurrentRelease = !notesToShow.isEmpty
    }
}

@MainActor
enum NativeInstallationHistory {
    static func hasPriorAppState(
        enrollment: NativeEnrollmentStore,
        guidedJoin: NativeGuidedJoinStore,
        attentionDirectoryURL: URL? = nil,
        fileManager: FileManager = .default
    ) -> Bool {
        do {
            if try enrollment.hasSavedInstallationState() { return true }
            if try guidedJoin.loadAttempt() != nil { return true }
            if try guidedJoin.departure() != nil { return true }
            let archivedDepartures = try guidedJoin.archivedDepartures()
            if !archivedDepartures.isEmpty { return true }
        } catch {
            // If saved-state inspection is unavailable, favor showing the
            // upgrade notes over silently treating an existing installation as new.
            return true
        }

        return false
    }

}

struct ReleaseNotesSettingsSection: View {
    let notes: [HarklightReleaseNote]

    var body: some View {
        HarklightFormSection("About") {
            NavigationLink {
                ReleaseNotesHistoryView(notes: notes)
            } label: {
                Label("Release notes", systemImage: "doc.text")
            }
            .accessibilityHint("See the latest release notes and earlier updates")
        }
    }
}

struct ReleaseNotesHistoryView: View {
    let notes: [HarklightReleaseNote]

    var body: some View {
        // The grouped List's UIKit focus guides can abort
        // during a long history scroll on iPad. The history is read-only.
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                ForEach(notes) { note in
                    VStack(alignment: .leading, spacing: 8) {
                        ReleaseNoteHeading(note: note)
                            .padding(.horizontal, 16)
                        VStack(spacing: 0) {
                            ForEach(note.highlights) { highlight in
                                if highlight.id != note.highlights.first?.id {
                                    Divider().padding(.leading, 16)
                                }
                                ReleaseNoteRow(highlight: highlight)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 10)
                            }
                        }
                        .background(.hkGroup, in: RoundedRectangle(cornerRadius: 12))
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 24)
        }
        .harklightListSurface(.sheet)
        .navigationTitle("Release notes")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct ReleaseNotesSheet: View {
    let notes: [HarklightReleaseNote]
    var hiddenCount = 0
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(notes) { note in
                    ReleaseNoteSection(note: note)
                }
                if hiddenCount > 0 {
                    Section {
                        NavigationLink {
                            ReleaseNotesHistoryView(notes: HarklightReleaseNotes.settingsNotes())
                        } label: {
                            Text("See all in Settings",
                                 comment: "Opens the full release-note history from a shortened What's New sheet.")
                        }
                        .accessibilityIdentifier("whats-new-see-all")
                        .accessibilityHint(Text("\(hiddenCount) more updates are in Settings › Release notes"))
                    }
                }
            }
            .harklightListSurface(.sheet)
            .navigationTitle("What’s New")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

private struct ReleaseNoteSection: View {
    let note: HarklightReleaseNote

    var body: some View {
        Section {
            ForEach(note.highlights) { highlight in
                ReleaseNoteRow(highlight: highlight)
            }
            .listRowBackground(Rectangle().fill(.hkGroup))
        } header: {
            ReleaseNoteHeading(note: note)
        }
    }
}

private struct ReleaseNoteHeading: View {
    let note: HarklightReleaseNote

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            // The version line is the heading in both What's New and Settings;
            // the description below it stays a separate line.
            Group {
                if let buildIdentifier = note.buildIdentifier {
                    Text("Version \(note.marketingVersion) · Build \(buildIdentifier)",
                         comment: "Marketing version and first shipped build for this release-note entry.")
                } else if let confirmedBuild = note.confirmedContainingBuildIdentifier {
                    Text("Version \(note.marketingVersion) · First confirmed in Build \(confirmedBuild)",
                         comment: "Earliest evidenced containing build; earlier shipment is unconfirmed.")
                } else if let historyDateDescription = note.historyDateDescription {
                    Text("Version \(note.marketingVersion) · \(historyDateDescription)",
                         comment: "Marketing version and date associated with this history-only entry.")
                }
            }
            .accessibilityAddTraits(.isHeader)
            if note.buildIdentifier != nil || note.confirmedContainingBuildIdentifier != nil,
               let historyDateDescription = note.historyDateDescription {
                Text(historyDateDescription)
            }
        }
        .harklightType(.settingsHeading)
        .foregroundStyle(.hkLabel)
        .textCase(nil)
    }
}

private struct ReleaseNoteRow: View {
    let highlight: HarklightReleaseNote.Highlight

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(highlight.title).font(.headline).foregroundStyle(.hkText)
                Text(highlight.detail)
                    .font(.subheadline)
                    .foregroundStyle(.hkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } icon: {
            Image(systemName: highlight.symbol)
                .font(.title2)
                .foregroundStyle(.hkText)
                .frame(width: 36)
        }
    }
}
