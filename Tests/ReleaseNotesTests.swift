import XCTest
@testable import Harklight
import AttentionDomain

final class ReleaseNotesTests: XCTestCase {
    @MainActor
    func testGeneratedPendingAndStampedNotesUseRuntimeAndTestFlightBuildNumbers() throws {
        let data = Data(#"""
        {
          "entries": [
            {
              "id": "new-release",
              "marketingVersion": "0.1.0",
              "testFlightBuildNumber": null,
              "highlights": [{
                "id": "new-highlight",
                "symbol": "sparkles",
                "title": "New release",
                "detail": "This release has new features."
              }]
            },
            {
              "id": "previous-release",
              "marketingVersion": "0.1.0",
              "testFlightBuildNumber": 141,
              "highlights": [{
                "id": "previous-highlight",
                "symbol": "sparkles",
                "title": "Previous release",
                "detail": "The previous release has features."
              }]
            },
            {
              "id": "future-release",
              "marketingVersion": "0.1.0",
              "testFlightBuildNumber": 150,
              "highlights": [{
                "id": "future-highlight",
                "symbol": "sparkles",
                "title": "Future release",
                "detail": "This release is not installed yet."
              }]
            }
          ]
        }
        """#.utf8)
        let generated = try HarklightReleaseNotes.generatedEntries(
            from: data, currentBuildIdentifier: "142")
        let entries = generated + HarklightReleaseNotes.entries

        XCTAssertEqual(
            HarklightReleaseNotes.releasedEntries(
                currentBuildIdentifier: "142", entries: entries)
                .prefix(2).compactMap(\.buildIdentifier),
            [142, 141])
        XCTAssertFalse(HarklightReleaseNotes.releasedEntries(
            currentBuildIdentifier: "142", entries: entries).contains { $0.id == "future-release" })
        XCTAssertEqual(
            ReleaseNotesLifecycle.notesToPresent(
                currentBuildIdentifier: "142", entries: entries,
                lastSeenBuildIdentifier: nil, hasPriorAppState: false).map(\.id),
            ["new-release"])
        XCTAssertEqual(
            ReleaseNotesLifecycle.notesToPresent(
                currentBuildIdentifier: "142", entries: entries,
                seenUpdateIdentifiers: Set(HarklightReleaseNotes.updateEntries.map(\.id)),
                seenBuildIdentifiers: [141], lastSeenBuildIdentifier: 141,
                hasPriorAppState: true).map(\.id),
            ["new-release"])
        XCTAssertTrue(ReleaseNotesLifecycle.notesToPresent(
            currentBuildIdentifier: "142", entries: entries,
            seenUpdateIdentifiers: Set(HarklightReleaseNotes.updateEntries.map(\.id)),
            seenBuildIdentifiers: [141, 142], lastSeenBuildIdentifier: 142,
            hasPriorAppState: true).isEmpty)
        XCTAssertEqual(
            HarklightReleaseNotes.settingsHistory(
                currentBuildIdentifier: "142", entries: entries,
                historyEntries: [], updateEntries: []).prefix(2).compactMap(\.buildIdentifier),
            [142, 141])

        let suite = "ReleaseNotesTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(141, forKey: ReleaseNotesLifecycle.lastSeenBuildIdentifierDefaultsKey)
        defaults.set(["141"], forKey: ReleaseNotesLifecycle.seenBuildIdentifiersDefaultsKey)
        defaults.set(HarklightReleaseNotes.updateEntries.map(\.id),
                     forKey: ReleaseNotesLifecycle.seenUpdateIdentifiersDefaultsKey)
        let firstLaunch = ReleaseNotesPresentation(
            currentBuildIdentifier: "142", hasPriorAppState: true,
            entries: entries, defaults: defaults)
        XCTAssertEqual(firstLaunch.notesToShow.map(\.id), ["new-release"])
        XCTAssertEqual(defaults.integer(forKey: ReleaseNotesLifecycle.lastSeenBuildIdentifierDefaultsKey),
                       142)
        XCTAssertTrue((defaults.stringArray(
            forKey: ReleaseNotesLifecycle.seenBuildIdentifiersDefaultsKey) ?? []).contains("142"))
        let secondLaunch = ReleaseNotesPresentation(
            currentBuildIdentifier: "142", hasPriorAppState: true,
            entries: entries, defaults: defaults)
        XCTAssertTrue(secondLaunch.notesToShow.isEmpty)
    }

    func testBundledReleaseNotesPreserveBuild144AndRecordBuild148InboxLiveUpdates() throws {
        let bundle = Bundle(for: ReleaseNotesTests.self)
        let url = try XCTUnwrap(bundle.url(
            forResource: "HarklightReleaseNotes", withExtension: "json"))
        let document = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let entries = try XCTUnwrap(document["entries"] as? [[String: Any]])
        XCTAssertNil(entries.first { $0["id"] as? String == "fresh-release-notes" })
        let build139Identifier = "fresh-release-notes-follow-up"
        let pendingEntries = entries.filter { $0["testFlightBuildNumber"] is NSNull }
        XCTAssertLessThanOrEqual(pendingEntries.count, 1,
            "The release display shows at most one pending entry, so the catalog must not hide another.")
        let inboxLiveUpdatesIdentifier = "post-144-inbox-live-updates"
        let rawStampedEntry = try XCTUnwrap(
            entries.first { $0["id"] as? String == inboxLiveUpdatesIdentifier })
        XCTAssertEqual(rawStampedEntry["testFlightBuildNumber"] as? Int, 148)
        let rawBuild139Entry = try XCTUnwrap(
            entries.first { $0["id"] as? String == build139Identifier })
        XCTAssertEqual(rawBuild139Entry["testFlightBuildNumber"] as? Int, 139)

        // This later synthetic build confirms stamped notes keep their source-associated build labels.
        let numberedEntries = HarklightReleaseNotes.numberedEntries(
            currentBuildIdentifier: "9000", in: bundle)
        let build139Note = try XCTUnwrap(numberedEntries.first { $0.id == build139Identifier })
        XCTAssertEqual(build139Note.buildIdentifier, 139)
        XCTAssertEqual(build139Note.highlights.map(\.id), [
            "grouped-replies-and-retractions",
            "formatted-messages",
            "release-build-identification",
            "dynamic-type-message-text",
            "responsive-chat-composer",
            "new-replies-across-conversations"
        ])
        let build144Note = try XCTUnwrap(
            numberedEntries.first { $0.id == "post-139-inbox-and-chat-updates" })
        XCTAssertEqual(build144Note.buildIdentifier, 144)
        XCTAssertEqual(build144Note.highlights.map(\.id), [
            "superseded-chat-history",
            "reply-text-clears-search",
            "inbox-and-replied-refresh",
            "message-open-view-record",
            "new-section-spacing"
        ])
        XCTAssertEqual(String(localized: build144Note.highlights[0].detail),
                       "You can still open a replaced request’s chat history, but you can’t send new messages there.")
        XCTAssertEqual(String(localized: build144Note.highlights[1].detail),
                       "On compact screens, the floating Search field no longer covers the end of a reply.")
        XCTAssertEqual(String(localized: build144Note.highlights[2].detail),
                       "Pull down on Inbox or Replied to refresh either list.")
        XCTAssertEqual(String(localized: build144Note.highlights[3].detail),
                       "Opening a message records that you viewed it on your account.")
        XCTAssertEqual(String(localized: build144Note.highlights[4].detail),
                       "There’s less extra space around the New section.")

        let inboxLiveUpdatesNote = try XCTUnwrap(
            numberedEntries.first { $0.id == inboxLiveUpdatesIdentifier })
        XCTAssertEqual(inboxLiveUpdatesNote.buildIdentifier, 148)
        XCTAssertEqual(inboxLiveUpdatesNote.highlights.map(\.id), [
            "inbox-catch-up-background-preparation",
            "inbox-deliveries-during-refresh"
        ])
        XCTAssertEqual(String(localized: inboxLiveUpdatesNote.highlights[0].title),
                       "Prepare Inbox history in the background")
        XCTAssertEqual(String(localized: inboxLiveUpdatesNote.highlights[0].detail),
                       "Inbox prepares messages and conversation history in the background as it catches up.")
        XCTAssertEqual(String(localized: inboxLiveUpdatesNote.highlights[1].title),
                       "Receive new messages during refresh")
        XCTAssertEqual(String(localized: inboxLiveUpdatesNote.highlights[1].detail),
                       "Inbox continues receiving new messages while its current view refreshes.")

        let messageTextDetail = try XCTUnwrap(build139Note.highlights.first {
            $0.id == "dynamic-type-message-text"
        })
        XCTAssertEqual(String(localized: messageTextDetail.detail),
                       "Message details and inbox rows use a readable standard size and adjust to your device’s text-size setting.")
        let composerDetail = try XCTUnwrap(build139Note.highlights.first {
            $0.id == "responsive-chat-composer"
        })
        XCTAssertEqual(String(localized: composerDetail.detail),
                       "Typing a message stays responsive while you work with attachments and other message controls.")
        let repliesDetail = try XCTUnwrap(build139Note.highlights.first {
            $0.id == "new-replies-across-conversations"
        })
        XCTAssertEqual(String(localized: repliesDetail.detail),
                       "Reading a reply in one conversation does not mark new replies in other conversations as read.")
    }

    func testGeneratedNoChangeEntryKeepsItsSinglePlainHighlight() throws {
        let data = Data(#"""
        {"entries":[{"id":"no-change","marketingVersion":"0.1.0",
          "testFlightBuildNumber":null,"highlights":[{"id":"no-visible-change",
          "symbol":"checkmark","title":"No user-visible changes",
          "detail":"There are no user-visible changes in this release."}]}]}
        """#.utf8)

        let note = try XCTUnwrap(HarklightReleaseNotes.generatedEntries(
            from: data, currentBuildIdentifier: "143").first)
        XCTAssertEqual(note.buildIdentifier, 143)
        XCTAssertEqual(note.highlights.count, 1)
        XCTAssertEqual(String(localized: note.highlights[0].title), "No user-visible changes")
        XCTAssertEqual(String(localized: note.highlights[0].detail),
                       "There are no user-visible changes in this release.")
    }

    func testAttributedUpdateUsesItsFirstShippedBuildAndStableSeenIdentity() {
        // Synthetic build numbers exercise the model without attributing a real release.
        let update = HarklightReleaseNote(
            historyIdentifier: "attributed-update",
            marketingVersion: "0.1.0",
            historyDateDescription: LocalizedStringResource("An update"),
            visibleFromBuildIdentifier: 79,
            firstShippedBuildIdentifier: 10_000,
            highlights: [])

        XCTAssertEqual(update.id, "attributed-update")
        XCTAssertEqual(update.buildIdentifier, 10_000)
        XCTAssertNil(update.confirmedContainingBuildIdentifier)
        XCTAssertEqual(update.visibleFromBuildIdentifier, 10_000)
        XCTAssertTrue(HarklightReleaseNotes.visibleUpdateEntries(
            currentBuildIdentifier: "9999", entries: [update]).isEmpty)
        XCTAssertEqual(HarklightReleaseNotes.visibleUpdateEntries(
            currentBuildIdentifier: "10000", entries: [update]).map(\.id), [update.id])
        XCTAssertEqual(HarklightReleaseNotes.visibleUpdateEntries(
            currentBuildIdentifier: "10001", entries: [update]).map(\.id), [update.id])
        XCTAssertEqual(HarklightReleaseNotes.settingsHistory(
            currentBuildIdentifier: "10001", entries: [], historyEntries: [],
            updateEntries: [update]).map(\.id), [update.id])

        XCTAssertTrue(ReleaseNotesLifecycle.notesToPresent(
            currentBuildIdentifier: "10001", entries: [], updateEntries: [update],
            seenUpdateIdentifiers: [update.id], lastSeenBuildIdentifier: 10_000,
            hasPriorAppState: true).isEmpty)
    }

    @MainActor
    func testPost79UpdatesRetainTheirSeenIdentityWithOnlyAConfirmedContainingBuild() throws {
        let note = try XCTUnwrap(HarklightReleaseNotes.updateEntries.first {
            $0.id == "changes-after-build-79"
        })
        let draftNote = try XCTUnwrap(HarklightReleaseNotes.updateEntries.first {
            $0.id == "reply-drafts-after-navigation"
        })
        let failedResponseNote = try XCTUnwrap(HarklightReleaseNotes.updateEntries.first {
            $0.id == "failed-response-retry"
        })
        XCTAssertNil(note.buildIdentifier)
        XCTAssertNil(draftNote.buildIdentifier)
        XCTAssertNil(failedResponseNote.buildIdentifier)
        XCTAssertNil(failedResponseNote.confirmedContainingBuildIdentifier)
        XCTAssertEqual(failedResponseNote.visibleFromBuildIdentifier, 79)
        XCTAssertEqual(failedResponseNote.highlights.map(\.id), ["failed-response-retry"])
        XCTAssertEqual(HarklightReleaseNotes.updateEntries.map(\.confirmedContainingBuildIdentifier),
                       [nil, 106, 106, 106, 106])
        XCTAssertEqual(HarklightReleaseNotes.updateEntries.map(\.visibleFromBuildIdentifier),
                       [79, 79, 79, 79, 79])
        XCTAssertEqual(String(localized: draftNote.highlights[0].title),
                       "Keep an unfinished Reply")
        XCTAssertEqual(note.highlights.map(\.id),
                       ["inbox-message-context", "simpler-chat-display", "chat-unsent-text",
                        "post-ack-connection-diagnostics", "no-reply-delivery-diagnostics"])
        XCTAssertEqual(String(localized: note.highlights[0].title), "More context in the Inbox")
        XCTAssertEqual(String(localized: note.highlights[1].title), "A simpler Chat view")
        XCTAssertEqual(String(localized: note.highlights[2].title), "Chat keeps unsent text")

        let suite = "ReleaseNotesTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(105, forKey: ReleaseNotesLifecycle.lastSeenBuildIdentifierDefaultsKey)
        defaults.set(["chat-row-activity", "example-messages-removed"],
                     forKey: ReleaseNotesLifecycle.seenUpdateIdentifiersDefaultsKey)

        let firstLaunch = ReleaseNotesPresentation(
            currentBuildIdentifier: "106", hasPriorAppState: true, entries: [], defaults: defaults)
        XCTAssertEqual(firstLaunch.notesToShow.map(\.id),
                       [failedResponseNote.id, draftNote.id, note.id])
        let history = HarklightReleaseNotes.settingsHistory(
            currentBuildIdentifier: "106", entries: [])
        XCTAssertEqual(history.prefix(5).map(\.id),
                       [failedResponseNote.id, draftNote.id, "chat-row-activity",
                        "example-messages-removed", note.id])

        let nextLaunch = ReleaseNotesPresentation(
            currentBuildIdentifier: "106", hasPriorAppState: true, entries: [], defaults: defaults)
        XCTAssertTrue(nextLaunch.notesToShow.isEmpty)
        let laterBuild = ReleaseNotesPresentation(
            currentBuildIdentifier: "107", hasPriorAppState: true, entries: [], defaults: defaults)
        XCTAssertTrue(laterBuild.notesToShow.isEmpty)
    }

    func testExampleRemovalNotePreservesItsContentAndConfirmedContainingBuild() throws {
        let note = try XCTUnwrap(HarklightReleaseNotes.updateEntries.first {
            $0.id == "example-messages-removed"
        })
        XCTAssertNil(note.buildIdentifier)
        XCTAssertEqual(note.confirmedContainingBuildIdentifier, 106)
        XCTAssertEqual(note.highlights.map(\.id), ["example-messages-removed"])
        let highlight = try XCTUnwrap(note.highlights.first)
        XCTAssertEqual(highlight.symbol, "tray")
        XCTAssertEqual(String(localized: highlight.title), "Example messages are gone from the app")
        XCTAssertEqual(String(localized: highlight.detail),
                       "The app no longer adds example messages, and Settings no longer offers that option.")
    }

    @MainActor
    func testPost79UpdateDoesNotAppearAfterAFreshInstall() throws {
        let suite = "ReleaseNotesTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let firstLaunch = ReleaseNotesPresentation(
            currentBuildIdentifier: "106", hasPriorAppState: false, entries: [], defaults: defaults)
        XCTAssertTrue(firstLaunch.notesToShow.isEmpty)
        let nextLaunch = ReleaseNotesPresentation(
            currentBuildIdentifier: "106", hasPriorAppState: true, entries: [], defaults: defaults)
        XCTAssertTrue(nextLaunch.notesToShow.isEmpty)
    }

    func testLaterUnnumberedUpdateHasItsOwnSeenIdentityAndKeepsHistoryOrder() throws {
        let earlier = try XCTUnwrap(HarklightReleaseNotes.updateEntries.first)
        let later = HarklightReleaseNote(
            historyIdentifier: "later-update",
            marketingVersion: "0.1.0",
            historyDateDescription: LocalizedStringResource("A later update"),
            visibleFromBuildIdentifier: 79,
            highlights: [])

        let pending = ReleaseNotesLifecycle.notesToPresent(
            currentBuildIdentifier: "93",
            entries: [],
            updateEntries: [later, earlier],
            seenUpdateIdentifiers: [earlier.id],
            lastSeenBuildIdentifier: 92,
            hasPriorAppState: true)
        XCTAssertEqual(pending.map(\.id), [later.id])
        XCTAssertEqual(HarklightReleaseNotes.settingsHistory(
            currentBuildIdentifier: "93",
            entries: [],
            historyEntries: [],
            updateEntries: [later, earlier]).map(\.id), [later.id, earlier.id])
    }

    func testBuildSeventyNineEdgePullRemovalNoteIsFixedAndHiddenUntilThatBuild() throws {
        let entry = try XCTUnwrap(HarklightReleaseNotes.entries.first { $0.buildIdentifier == 79 })
        let highlight = try XCTUnwrap(entry.highlights.first)

        XCTAssertEqual(HarklightReleaseNotes.entries.first?.buildIdentifier, 119)
        XCTAssertEqual(entry.marketingVersion, "0.1.0")
        XCTAssertEqual(entry.highlights.map(\.id), ["detail-edge-pull-removal"])
        XCTAssertEqual(highlight.symbol, "arrow.up.arrow.down")
        XCTAssertEqual(String(localized: highlight.title), "Message scrolling stays in place")
        XCTAssertEqual(String(localized: highlight.detail),
                       "Pulling past the top or bottom of a message no longer switches to another one.")
        XCTAssertFalse(HarklightReleaseNotes.releasedEntries(currentBuildIdentifier: "78")
            .contains { $0.buildIdentifier == 79 })
        XCTAssertEqual(HarklightReleaseNotes.releasedEntries(currentBuildIdentifier: "79")
            .first?.buildIdentifier, 79)
    }

    func testBuildSeventyEightReplyCheckmarkNoteIsFixedAndHiddenUntilThatBuild() throws {
        let entry = try XCTUnwrap(HarklightReleaseNotes.entries.first { $0.buildIdentifier == 78 })
        let highlight = try XCTUnwrap(entry.highlights.first)

        XCTAssertEqual(HarklightReleaseNotes.entries.first?.buildIdentifier, 119)
        XCTAssertEqual(entry.marketingVersion, "0.1.0")
        XCTAssertEqual(entry.highlights.map(\.id), ["reply-checkmark-commit"])
        XCTAssertEqual(highlight.symbol, "square.and.pencil")
        XCTAssertEqual(String(localized: highlight.title), "Reply waits for the checkmark")
        XCTAssertEqual(String(localized: highlight.detail),
                       "Your text and choices stay in the Reply box until you send your answer.")
        XCTAssertFalse(HarklightReleaseNotes.releasedEntries(currentBuildIdentifier: "77")
            .contains { $0.buildIdentifier == 78 })
        XCTAssertEqual(HarklightReleaseNotes.releasedEntries(currentBuildIdentifier: "78")
            .first?.buildIdentifier, 78)
    }

    func testBuildSeventySevenInboxAnswerRecoveryNoteIsFixedAndHiddenUntilThatBuild() throws {
        let entry = try XCTUnwrap(HarklightReleaseNotes.entries.first { $0.buildIdentifier == 77 })

        XCTAssertEqual(HarklightReleaseNotes.entries.first?.buildIdentifier, 119)
        XCTAssertEqual(entry.marketingVersion, "0.1.0")
        XCTAssertEqual(entry.highlights.map(\.id), ["inbox-answer-recovery"])
        XCTAssertEqual(
            HarklightReleaseNotes.releasedEntries(currentBuildIdentifier: "76")
                .compactMap(\.buildIdentifier).first,
            76)
        XCTAssertFalse(HarklightReleaseNotes.releasedEntries(currentBuildIdentifier: "76")
            .contains { $0.buildIdentifier == 77 })
        XCTAssertTrue(HarklightReleaseNotes.releasedEntries(currentBuildIdentifier: "77")
            .contains { $0.buildIdentifier == 77 })
    }

    func testBuildOneReleaseNoteShowsMarketingVersionAndRetainsBuildIdentity() throws {
        let first = try XCTUnwrap(HarklightReleaseNotes.entries.first { $0.buildIdentifier == 1 })

        XCTAssertEqual(first.marketingVersion, "0.1.0")
        XCTAssertEqual(first.buildIdentifier, 1)
    }

    func testBuildFiftyNineSettingsNoteIsHiddenUntilThatBuildIsRunning() {
        XCTAssertEqual(
            HarklightReleaseNotes.releasedEntries(currentBuildIdentifier: "58")
                .compactMap(\.buildIdentifier),
            [1])

        XCTAssertEqual(
            HarklightReleaseNotes.releasedEntries(currentBuildIdentifier: "59")
                .compactMap(\.buildIdentifier),
            [59, 1])
    }

    func testDatedHistoryIsSettingsOnlyAndStartsAtItsFirstConfirmedBuild() {
        let historyNote = HarklightReleaseNote(
            historyIdentifier: "earlier-on-2026-10-25",
            marketingVersion: "0.1.0",
            historyDateDescription: LocalizedStringResource("Earlier on October 25, 2026"),
            visibleFromBuildIdentifier: 59,
            highlights: [])
        let buildNotes = [releaseNote(1), releaseNote(59)]

        XCTAssertEqual(
            HarklightReleaseNotes.settingsHistory(
                currentBuildIdentifier: "58",
                entries: buildNotes,
                historyEntries: [historyNote]).map(\.id),
            ["1"])
        XCTAssertEqual(
            HarklightReleaseNotes.settingsHistory(
                currentBuildIdentifier: "59",
                entries: buildNotes,
                historyEntries: [historyNote]).map(\.id),
            ["59", "earlier-on-2026-10-25", "1"])
        XCTAssertEqual(
            ReleaseNotesLifecycle.notesToPresent(
                currentBuildIdentifier: "59",
                entries: buildNotes + [historyNote],
                lastSeenBuildIdentifier: 1,
                hasPriorAppState: true).map(\.id),
            ["59"])
    }

    func testHistoricalEntryHasNoBuildNumberAndOnlyListsShippedChanges() throws {
        let note = try XCTUnwrap(HarklightReleaseNotes.historyEntries.first)

        XCTAssertNil(note.buildIdentifier)
        XCTAssertEqual(note.marketingVersion, "0.1.0")
        XCTAssertEqual(note.highlights.map(\.id), [
            "inline-reply-field",
            "listening-status",
            "chat-toolbar",
            "chat-history-keyboard"
        ])
    }

    func testBuildSixtyOneEntryIsFixedAndHiddenUntilThatBuild() throws {
        let entry = try XCTUnwrap(HarklightReleaseNotes.entries.first { $0.buildIdentifier == 61 })

        XCTAssertEqual(entry.marketingVersion, "0.1.0")
        XCTAssertEqual(entry.highlights.map(\.id), [
            "inbox-scrolling",
            "release-note-format"
        ])
        XCTAssertEqual(
            HarklightReleaseNotes.releasedEntries(currentBuildIdentifier: "60")
                .compactMap(\.buildIdentifier),
            [59, 1])
        XCTAssertEqual(
            HarklightReleaseNotes.releasedEntries(currentBuildIdentifier: "61")
                .compactMap(\.buildIdentifier),
            [61, 59, 1])
        XCTAssertEqual(
            HarklightReleaseNotes.settingsHistory(currentBuildIdentifier: "60")
                .compactMap(\.buildIdentifier),
            [59, 1])
        XCTAssertTrue(ReleaseNotesLifecycle.notesToPresent(
            currentBuildIdentifier: "60",
            entries: HarklightReleaseNotes.entries,
            lastSeenBuildIdentifier: 59,
            hasPriorAppState: true).isEmpty)
        XCTAssertEqual(ReleaseNotesLifecycle.notesToPresent(
            currentBuildIdentifier: "61",
            entries: HarklightReleaseNotes.entries,
            lastSeenBuildIdentifier: 60,
            hasPriorAppState: true).compactMap(\.buildIdentifier), [61])
    }

    func testLaterBuildPresentsOnlyItsUnseenNote() {
        XCTAssertEqual(ReleaseNotesLifecycle.notesToPresent(
            currentBuildIdentifier: "62",
            entries: HarklightReleaseNotes.entries,
            lastSeenBuildIdentifier: 61,
            hasPriorAppState: true).compactMap(\.buildIdentifier), [62])
    }

    func testBuildSixtyTwoReplyNoteIsFixedAndHiddenUntilThatBuild() throws {
        let entry = try XCTUnwrap(HarklightReleaseNotes.entries.first { $0.buildIdentifier == 62 })

        XCTAssertEqual(entry.marketingVersion, "0.1.0")
        XCTAssertEqual(entry.highlights.map(\.id), ["reply-box"])
        XCTAssertEqual(
            HarklightReleaseNotes.releasedEntries(currentBuildIdentifier: "61")
                .compactMap(\.buildIdentifier),
            [61, 59, 1])
        XCTAssertEqual(
            HarklightReleaseNotes.releasedEntries(currentBuildIdentifier: "62")
                .compactMap(\.buildIdentifier),
            [62, 61, 59, 1])
        XCTAssertEqual(
            HarklightReleaseNotes.settingsHistory(currentBuildIdentifier: "61")
                .compactMap(\.buildIdentifier),
            [61, 59, 1])
        XCTAssertEqual(
            ReleaseNotesLifecycle.notesToPresent(
                currentBuildIdentifier: "62",
                entries: HarklightReleaseNotes.entries,
                lastSeenBuildIdentifier: 61,
                hasPriorAppState: true).compactMap(\.buildIdentifier),
            [62])
        XCTAssertTrue(ReleaseNotesLifecycle.notesToPresent(
            currentBuildIdentifier: "62",
            entries: HarklightReleaseNotes.entries,
            lastSeenBuildIdentifier: 62,
            hasPriorAppState: true).isEmpty)
    }

    func testBuildSixtyThreeDuoSplitNoteIsFixedAndHiddenUntilThatBuild() throws {
        let entry = try XCTUnwrap(HarklightReleaseNotes.entries.first { $0.buildIdentifier == 63 })

        XCTAssertEqual(entry.marketingVersion, "0.1.0")
        XCTAssertEqual(entry.highlights.map(\.id), ["duo-book-split"])
        XCTAssertEqual(entry.highlights.first?.symbol, "rectangle.split.2x1")
        XCTAssertEqual(
            HarklightReleaseNotes.releasedEntries(currentBuildIdentifier: "62")
                .compactMap(\.buildIdentifier),
            [62, 61, 59, 1])
        XCTAssertEqual(
            HarklightReleaseNotes.releasedEntries(currentBuildIdentifier: "63")
                .compactMap(\.buildIdentifier),
            [63, 62, 61, 59, 1])
        XCTAssertEqual(
            ReleaseNotesLifecycle.notesToPresent(
                currentBuildIdentifier: "63",
                entries: HarklightReleaseNotes.entries,
                lastSeenBuildIdentifier: 62,
                hasPriorAppState: true).compactMap(\.buildIdentifier),
            [63])
    }

    func testBuildSixtyFourToolbarActionsNoteIsFixedAndHiddenUntilThatBuild() throws {
        let entry = try XCTUnwrap(HarklightReleaseNotes.entries.first { $0.buildIdentifier == 64 })

        XCTAssertEqual(entry.marketingVersion, "0.1.0")
        XCTAssertEqual(entry.highlights.map(\.id), ["toolbar-actions"])
        XCTAssertEqual(entry.highlights.first?.symbol, "hand.tap")
        XCTAssertEqual(
            HarklightReleaseNotes.releasedEntries(currentBuildIdentifier: "63")
                .compactMap(\.buildIdentifier),
            [63, 62, 61, 59, 1])
        XCTAssertEqual(
            HarklightReleaseNotes.releasedEntries(currentBuildIdentifier: "64")
                .compactMap(\.buildIdentifier),
            [64, 63, 62, 61, 59, 1])
        XCTAssertEqual(
            ReleaseNotesLifecycle.notesToPresent(
                currentBuildIdentifier: "63",
                entries: HarklightReleaseNotes.entries,
                lastSeenBuildIdentifier: 63,
                hasPriorAppState: true).compactMap(\.buildIdentifier),
            [])
        XCTAssertEqual(
            ReleaseNotesLifecycle.notesToPresent(
                currentBuildIdentifier: "64",
                entries: HarklightReleaseNotes.entries,
                lastSeenBuildIdentifier: 63,
                hasPriorAppState: true).compactMap(\.buildIdentifier),
            [64])
    }

    func testBuildSeventySixConnectionLanguageNoteIsFixedAndHiddenUntilThatBuild() throws {
        let entry = try XCTUnwrap(HarklightReleaseNotes.entries.first { $0.buildIdentifier == 76 })

        XCTAssertEqual(entry.marketingVersion, "0.1.0")
        XCTAssertEqual(entry.highlights.map(\.id), ["plain-connection-language"])
        XCTAssertEqual(entry.highlights.first?.symbol, "arrow.triangle.2.circlepath")
        XCTAssertEqual(
            HarklightReleaseNotes.releasedEntries(currentBuildIdentifier: "75")
                .compactMap(\.buildIdentifier),
            [75, 74, 73, 72, 71, 70, 69, 68, 67, 66, 65, 64, 63, 62, 61, 59, 1])
        XCTAssertEqual(
            HarklightReleaseNotes.releasedEntries(currentBuildIdentifier: "76").first?.buildIdentifier,
            76)
        XCTAssertTrue(ReleaseNotesLifecycle.notesToPresent(
            currentBuildIdentifier: "75",
            entries: HarklightReleaseNotes.entries,
            lastSeenBuildIdentifier: 75,
            hasPriorAppState: true).isEmpty)
        XCTAssertEqual(
            ReleaseNotesLifecycle.notesToPresent(
                currentBuildIdentifier: "76",
                entries: HarklightReleaseNotes.entries,
                lastSeenBuildIdentifier: 75,
                hasPriorAppState: true).compactMap(\.buildIdentifier),
            [76])
    }

    func testBuildSixtySevenReplyInputNoteIsFixedAndHiddenUntilThatBuild() throws {
        let entry = try XCTUnwrap(HarklightReleaseNotes.entries.first { $0.buildIdentifier == 67 })

        XCTAssertEqual(entry.marketingVersion, "0.1.0")
        XCTAssertEqual(entry.highlights.map(\.id), ["reply-input-surface"])
        XCTAssertEqual(entry.highlights.first?.symbol, "square.and.pencil")
        XCTAssertEqual(
            HarklightReleaseNotes.releasedEntries(currentBuildIdentifier: "66")
                .compactMap(\.buildIdentifier),
            [66, 65, 64, 63, 62, 61, 59, 1])
        XCTAssertEqual(
            HarklightReleaseNotes.releasedEntries(currentBuildIdentifier: "67")
                .compactMap(\.buildIdentifier),
            [67, 66, 65, 64, 63, 62, 61, 59, 1])
        XCTAssertEqual(
            ReleaseNotesLifecycle.notesToPresent(
                currentBuildIdentifier: "67",
                entries: HarklightReleaseNotes.entries,
                lastSeenBuildIdentifier: 66,
                hasPriorAppState: true).compactMap(\.buildIdentifier),
            [67])
        XCTAssertTrue(ReleaseNotesLifecycle.notesToPresent(
            currentBuildIdentifier: "67",
            entries: HarklightReleaseNotes.entries,
            lastSeenBuildIdentifier: 67,
            hasPriorAppState: true).isEmpty)
    }

    func testBuildSeventyAccountPhoneOutcomeNoteIsHiddenUntilThatBuild() throws {
        let entry = try XCTUnwrap(HarklightReleaseNotes.entries.first { $0.buildIdentifier == 70 })

        XCTAssertEqual(entry.marketingVersion, "0.1.0")
        XCTAssertEqual(entry.highlights.map(\.id), ["account-phone-outcome-sync"])
        XCTAssertEqual(entry.highlights.first?.symbol, "arrow.triangle.2.circlepath")
        XCTAssertFalse(HarklightReleaseNotes.releasedEntries(currentBuildIdentifier: "69")
            .contains { $0.buildIdentifier == 70 })
        XCTAssertEqual(
            ReleaseNotesLifecycle.notesToPresent(
                currentBuildIdentifier: "70",
                entries: HarklightReleaseNotes.entries,
                lastSeenBuildIdentifier: 69,
                hasPriorAppState: true).compactMap(\.buildIdentifier),
            [70])
    }

    func testFreshInstallDoesNotPresentPreviouslyReleasedNotes() {
        let notes = [releaseNote(1), releaseNote(2)]

        XCTAssertTrue(ReleaseNotesLifecycle.notesToPresent(
            currentBuildIdentifier: "2",
            entries: notes,
            lastSeenBuildIdentifier: nil,
            hasPriorAppState: false).isEmpty)
    }

    @MainActor
    func testFirstInstallShowsOnlyNotesForItsCurrentNewReleaseOnce() throws {
        let suite = "ReleaseNotesTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let notes = [releaseNote(79), releaseNote(117), releaseNote(118)]

        let firstLaunch = ReleaseNotesPresentation(
            currentBuildIdentifier: "118", hasPriorAppState: false,
            entries: notes, defaults: defaults)
        XCTAssertEqual(firstLaunch.notesToShow.compactMap(\.buildIdentifier), [118])
        XCTAssertTrue(firstLaunch.isShowingCurrentRelease)
        XCTAssertEqual(defaults.integer(forKey: ReleaseNotesLifecycle.lastSeenBuildIdentifierDefaultsKey),
                       118)

        let secondLaunch = ReleaseNotesPresentation(
            currentBuildIdentifier: "118", hasPriorAppState: true,
            entries: notes, defaults: defaults)
        XCTAssertFalse(secondLaunch.isShowingCurrentRelease)
        XCTAssertEqual(HarklightReleaseNotes.settingsHistory(
            currentBuildIdentifier: "118", entries: notes).compactMap(\.buildIdentifier),
                       [118, 117, 79])
    }

    @MainActor
    func testNextNumberedReleaseAppearsDespiteOlderSeenUpdateIdentifiers() throws {
        let suite = "ReleaseNotesTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(117, forKey: ReleaseNotesLifecycle.lastSeenBuildIdentifierDefaultsKey)
        defaults.set(HarklightReleaseNotes.updateEntries.map(\.id),
                     forKey: ReleaseNotesLifecycle.seenUpdateIdentifiersDefaultsKey)
        let notes = [releaseNote(79), releaseNote(118)]

        let upgrade = ReleaseNotesPresentation(
            currentBuildIdentifier: "118", hasPriorAppState: true,
            entries: notes, defaults: defaults)
        XCTAssertEqual(upgrade.notesToShow.compactMap(\.buildIdentifier), [118])
        XCTAssertTrue(upgrade.isShowingCurrentRelease)

        let sameBuild = ReleaseNotesPresentation(
            currentBuildIdentifier: "118", hasPriorAppState: true,
            entries: notes, defaults: defaults)
        XCTAssertFalse(sameBuild.isShowingCurrentRelease)
        let buildWithoutNewNotes = ReleaseNotesPresentation(
            currentBuildIdentifier: "119", hasPriorAppState: true,
            entries: notes, defaults: defaults)
        XCTAssertFalse(buildWithoutNewNotes.isShowingCurrentRelease)
    }

    @MainActor
    func testCurrentCatalogReleaseWaitsForItsBuildAndAppearsOnce() throws {
        let currentNote = try XCTUnwrap(HarklightReleaseNotes.entries.first)
        XCTAssertEqual(currentNote.buildIdentifier, 119)
        XCTAssertEqual(currentNote.highlights.map(\.id), ["whats-new-per-build"])
        XCTAssertFalse(HarklightReleaseNotes.releasedEntries(
            currentBuildIdentifier: "118").contains { $0.id == currentNote.id })

        let suite = "ReleaseNotesTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(118, forKey: ReleaseNotesLifecycle.lastSeenBuildIdentifierDefaultsKey)
        defaults.set(HarklightReleaseNotes.updateEntries.map(\.id),
                     forKey: ReleaseNotesLifecycle.seenUpdateIdentifiersDefaultsKey)

        let firstLaunch = ReleaseNotesPresentation(
            currentBuildIdentifier: "119", hasPriorAppState: true,
            entries: [currentNote], defaults: defaults)
        XCTAssertEqual(firstLaunch.notesToShow.map(\.id), [currentNote.id])
        let nextLaunch = ReleaseNotesPresentation(
            currentBuildIdentifier: "119", hasPriorAppState: true,
            entries: [currentNote], defaults: defaults)
        XCTAssertFalse(nextLaunch.isShowingCurrentRelease)
    }

    @MainActor
    func testSeenBuildDoesNotReopenWhenOlderHighWatermarkRemains() throws {
        let suite = "ReleaseNotesTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(118, forKey: ReleaseNotesLifecycle.lastSeenBuildIdentifierDefaultsKey)
        defaults.set(["119"], forKey: ReleaseNotesLifecycle.seenBuildIdentifiersDefaultsKey)
        defaults.set(HarklightReleaseNotes.updateEntries.map(\.id),
                     forKey: ReleaseNotesLifecycle.seenUpdateIdentifiersDefaultsKey)

        let launch = ReleaseNotesPresentation(
            currentBuildIdentifier: "119", hasPriorAppState: true, defaults: defaults)
        XCTAssertFalse(launch.isShowingCurrentRelease)
        XCTAssertEqual(defaults.integer(forKey: ReleaseNotesLifecycle.lastSeenBuildIdentifierDefaultsKey),
                       119)
    }

    func testLegacyUpgradeShowsNewestReleasedNoteOnly() {
        let notes = [releaseNote(1), releaseNote(3), releaseNote(2), releaseNote(4)]

        XCTAssertEqual(
            ReleaseNotesLifecycle.notesToPresent(
                currentBuildIdentifier: "3",
                entries: notes,
                lastSeenBuildIdentifier: nil,
                hasPriorAppState: true).compactMap(\.buildIdentifier),
            [3])
    }

    func testUpdateShowsEveryUnseenReleasedNoteNewestFirst() {
        let notes = [releaseNote(2), releaseNote(4), releaseNote(1), releaseNote(3)]

        XCTAssertEqual(
            ReleaseNotesLifecycle.notesToPresent(
                currentBuildIdentifier: "4",
                entries: notes,
                lastSeenBuildIdentifier: 1,
                hasPriorAppState: true).compactMap(\.buildIdentifier),
            [4, 3, 2])
    }

    @MainActor
    func testFreshInstallStoresCurrentBuildWithoutPresentingSheet() throws {
        let suite = "ReleaseNotesTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let presentation = ReleaseNotesPresentation(
            currentBuildIdentifier: "2",
            hasPriorAppState: false,
            entries: [releaseNote(1), releaseNote(2)],
            defaults: defaults)

        XCTAssertFalse(presentation.isShowingCurrentRelease)
        XCTAssertEqual(defaults.integer(forKey: ReleaseNotesLifecycle.lastSeenBuildIdentifierDefaultsKey), 2)
        XCTAssertEqual(defaults.stringArray(forKey: ReleaseNotesLifecycle.seenBuildIdentifiersDefaultsKey),
                       ["1", "2"])
    }

    @MainActor
    func testUpgradeNotesAreShownOnceAndCurrentBuildIsRecorded() throws {
        let suite = "ReleaseNotesTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let notes = [releaseNote(1), releaseNote(2)]
        let presentation = ReleaseNotesPresentation(
            currentBuildIdentifier: "2",
            hasPriorAppState: true,
            entries: notes,
            defaults: defaults)

        XCTAssertEqual(presentation.notesToShow.compactMap(\.buildIdentifier), [2])
        XCTAssertTrue(presentation.isShowingCurrentRelease)
        XCTAssertEqual(defaults.integer(forKey: ReleaseNotesLifecycle.lastSeenBuildIdentifierDefaultsKey), 2)
        presentation.isShowingCurrentRelease = false
        XCTAssertEqual(defaults.stringArray(forKey: ReleaseNotesLifecycle.seenBuildIdentifiersDefaultsKey),
                       ["1", "2"])

        let relaunched = ReleaseNotesPresentation(
            currentBuildIdentifier: "2",
            hasPriorAppState: true,
            entries: notes,
            defaults: defaults)
        XCTAssertFalse(relaunched.isShowingCurrentRelease)
    }

    @MainActor
    func testNewBuildShowsItsNotesWithoutForgettingEarlierBuilds() throws {
        let suite = "ReleaseNotesTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["1"], forKey: ReleaseNotesLifecycle.seenBuildIdentifiersDefaultsKey)

        let presentation = ReleaseNotesPresentation(
            currentBuildIdentifier: "2",
            hasPriorAppState: true,
            entries: [releaseNote(1), releaseNote(2)],
            defaults: defaults)

        XCTAssertTrue(presentation.isShowingCurrentRelease)
        presentation.isShowingCurrentRelease = false
        XCTAssertEqual(Set(defaults.stringArray(forKey: ReleaseNotesLifecycle.seenBuildIdentifiersDefaultsKey) ?? []),
                       ["1", "2"])
    }

    @MainActor
    func testLegacySeenBuildsMigrateToTheHighestBuild() throws {
        let suite = "ReleaseNotesTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["1", "59"], forKey: ReleaseNotesLifecycle.seenBuildIdentifiersDefaultsKey)

        let presentation = ReleaseNotesPresentation(
            currentBuildIdentifier: "61",
            hasPriorAppState: true,
            entries: [releaseNote(1), releaseNote(59), releaseNote(61)],
            defaults: defaults)

        XCTAssertEqual(presentation.notesToShow.compactMap(\.buildIdentifier), [61])
        XCTAssertEqual(defaults.integer(forKey: ReleaseNotesLifecycle.lastSeenBuildIdentifierDefaultsKey), 61)
        XCTAssertEqual(defaults.stringArray(forKey: ReleaseNotesLifecycle.seenBuildIdentifiersDefaultsKey),
                       ["1", "59", "61"])
    }

    @MainActor
    func testLastSeenBuildNeverMovesBackward() throws {
        let suite = "ReleaseNotesTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(62, forKey: ReleaseNotesLifecycle.lastSeenBuildIdentifierDefaultsKey)

        let presentation = ReleaseNotesPresentation(
            currentBuildIdentifier: "61",
            hasPriorAppState: true,
            defaults: defaults)

        XCTAssertFalse(presentation.isShowingCurrentRelease)
        XCTAssertEqual(defaults.integer(forKey: ReleaseNotesLifecycle.lastSeenBuildIdentifierDefaultsKey), 62)
    }

    func testSettingsHistoryPlacesCurrentBuildBeforeEarlierNotes() {
        let history = HarklightReleaseNotes.settingsHistory(
            currentBuildIdentifier: "2",
            entries: [releaseNote(1), releaseNote(2)])

        XCTAssertEqual(history.compactMap(\.buildIdentifier), [2, 1])
    }

    func testSettingsHistorySortsReleasedNotesWhenCurrentBuildHasNoEntry() {
        let history = HarklightReleaseNotes.settingsHistory(
            currentBuildIdentifier: "3",
            entries: [releaseNote(1), releaseNote(2)])

        XCTAssertEqual(history.compactMap(\.buildIdentifier), [2, 1])
    }

    func testSettingsHistoryHidesFutureBuildsAndSortsNewestFirst() {
        let history = HarklightReleaseNotes.settingsHistory(
            currentBuildIdentifier: "3",
            entries: [releaseNote(4), releaseNote(1), releaseNote(3), releaseNote(2)])

        XCTAssertEqual(history.compactMap(\.buildIdentifier), [3, 2, 1])
    }

    func testReleasedNotesIgnoreMalformedCurrentAndFutureBuildIdentifiers() {
        let released = HarklightReleaseNotes.releasedEntries(
            currentBuildIdentifier: "invalid",
            entries: [releaseNote(4), releaseNote(2), releaseNote(3)])

        XCTAssertTrue(released.isEmpty)

        let releasedBeforeFutureEntry = HarklightReleaseNotes.releasedEntries(
            currentBuildIdentifier: "3",
            entries: [releaseNote(4), releaseNote(2), releaseNote(3)])

        XCTAssertEqual(releasedBeforeFutureEntry.compactMap(\.buildIdentifier), [3, 2])
    }

    @MainActor
    func testBuildWithoutUnseenNotesRecordsCurrentHighWatermark() throws {
        let suite = "ReleaseNotesTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["1", "2"], forKey: ReleaseNotesLifecycle.seenBuildIdentifiersDefaultsKey)

        let presentation = ReleaseNotesPresentation(
            currentBuildIdentifier: "3",
            hasPriorAppState: true,
            entries: [releaseNote(1), releaseNote(2)],
            defaults: defaults)

        XCTAssertFalse(presentation.isShowingCurrentRelease)
        XCTAssertEqual(defaults.integer(forKey: ReleaseNotesLifecycle.lastSeenBuildIdentifierDefaultsKey), 3)
        XCTAssertEqual(defaults.stringArray(forKey: ReleaseNotesLifecycle.seenBuildIdentifiersDefaultsKey),
                       ["1", "2", "3"])
    }

    func testSettingsHistoryListsEveryEntryWhatsNewPresentsForTheSameBuild() {
        let bundle = Bundle(for: ReleaseNotesTests.self)
        for build in ["107", "148", "9000"] {
            let numbered = HarklightReleaseNotes.numberedEntries(currentBuildIdentifier: build, in: bundle)
            let settings = HarklightReleaseNotes.settingsNotes(currentBuildIdentifier: build, in: bundle)
            for hasPriorAppState in [true, false] {
                let whatsNew = ReleaseNotesLifecycle.notesToPresent(
                    currentBuildIdentifier: build, entries: numbered,
                    lastSeenBuildIdentifier: nil, hasPriorAppState: hasPriorAppState)
                for note in whatsNew {
                    let listed = settings.first { $0.id == note.id }
                    XCTAssertNotNil(listed, "Build \(build): Settings omits What's New entry \(note.id).")
                    XCTAssertEqual(listed?.buildIdentifier, note.buildIdentifier, note.id)
                    XCTAssertEqual(listed?.confirmedContainingBuildIdentifier,
                                   note.confirmedContainingBuildIdentifier, note.id)
                    XCTAssertEqual(listed?.highlights.map(\.id), note.highlights.map(\.id), note.id)
                }
            }
        }
        // The pending generated release takes the installed build in both views.
        XCTAssertTrue(HarklightReleaseNotes.settingsNotes(currentBuildIdentifier: "107", in: bundle)
            .contains { $0.marketingVersion == "0.2.0" && $0.buildIdentifier == 107 })
    }

    private func pendingNote(build: Int, highlights ids: [String]) -> HarklightReleaseNote {
        HarklightReleaseNote(generatedIdentifier: "pending-release", buildIdentifier: build,
            marketingVersion: "0.2.0", highlights: ids.map { id in
                .init(id: id, symbol: "sparkles", title: LocalizedStringResource(String.LocalizationValue(id)),
                      detail: LocalizedStringResource(String.LocalizationValue(id)))
            })
    }

    @MainActor
    func testCarriedPendingEntryShowsOnlyHighlightsNotYetSeen() throws {
        let suite = "ReleaseNotesTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(499, forKey: ReleaseNotesLifecycle.lastSeenBuildIdentifierDefaultsKey)
        defaults.set(["499"], forKey: ReleaseNotesLifecycle.seenBuildIdentifiersDefaultsKey)
        defaults.set(HarklightReleaseNotes.updateEntries.map(\.id),
                     forKey: ReleaseNotesLifecycle.seenUpdateIdentifiersDefaultsKey)

        let first = ReleaseNotesPresentation(currentBuildIdentifier: "500", hasPriorAppState: true,
            entries: [pendingNote(build: 500, highlights: ["a", "b"])], defaults: defaults)
        XCTAssertEqual(first.notesToShow.flatMap { $0.highlights.map(\.id) }, ["b", "a"])

        // The same pending entry, relabelled with the next build and one new row.
        let next = ReleaseNotesPresentation(currentBuildIdentifier: "501", hasPriorAppState: true,
            entries: [pendingNote(build: 501, highlights: ["a", "b", "c"])], defaults: defaults)
        XCTAssertEqual(next.notesToShow.flatMap { $0.highlights.map(\.id) }, ["c"],
                       "Rows already seen under an earlier build are not shown again.")
        XCTAssertTrue(next.isShowingCurrentRelease)

        let unchanged = ReleaseNotesPresentation(currentBuildIdentifier: "502", hasPriorAppState: true,
            entries: [pendingNote(build: 502, highlights: ["a", "b", "c"])], defaults: defaults)
        XCTAssertTrue(unchanged.notesToShow.isEmpty, "A relabelled entry with nothing new shows no sheet.")
        XCTAssertFalse(unchanged.isShowingCurrentRelease)
    }

    func testWhatsNewShowsTheFiveNewestRowsAndCountsTheRest() {
        let older = pendingNote(build: 10, highlights: ["o1", "o2", "o3"])
        let newer = HarklightReleaseNote(generatedIdentifier: "newer", buildIdentifier: 12,
            marketingVersion: "0.2.0", highlights: pendingNote(build: 12, highlights: ["n1", "n2", "n3", "n4"]).highlights)
        let result = ReleaseNotesLifecycle.capped([older, newer])
        XCTAssertEqual(result.notes.map(\.id), ["newer", "pending-release"])
        XCTAssertEqual(result.notes.flatMap { $0.highlights.map(\.id) }, ["n4", "n3", "n2", "n1", "o3"])
        XCTAssertEqual(result.hiddenCount, 2)

        let short = ReleaseNotesLifecycle.capped([older])
        XCTAssertEqual(short.notes.flatMap { $0.highlights.map(\.id) }, ["o3", "o2", "o1"])
        XCTAssertEqual(short.hiddenCount, 0)
    }

    @MainActor
    func testRowsPastTheLimitCountAsSeenAndStayInSettings() throws {
        let suite = "ReleaseNotesTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(599, forKey: ReleaseNotesLifecycle.lastSeenBuildIdentifierDefaultsKey)
        defaults.set(HarklightReleaseNotes.updateEntries.map(\.id),
                     forKey: ReleaseNotesLifecycle.seenUpdateIdentifiersDefaultsKey)
        let ids = (1...8).map { "row\($0)" }
        let entries = [pendingNote(build: 600, highlights: ids)]
        let shown = ReleaseNotesPresentation(currentBuildIdentifier: "600", hasPriorAppState: true,
                                             entries: entries, defaults: defaults)
        XCTAssertEqual(shown.notesToShow.flatMap { $0.highlights.map(\.id) }, ["row8", "row7", "row6", "row5", "row4"])
        XCTAssertEqual(shown.hiddenHighlightCount, 3)
        XCTAssertEqual(Set(defaults.stringArray(forKey: ReleaseNotesLifecycle.seenHighlightIdentifiersDefaultsKey) ?? []),
                       Set(ids.map { "pending-release/\($0)" }))
        XCTAssertEqual(HarklightReleaseNotes.settingsHistory(currentBuildIdentifier: "600", entries: entries,
            historyEntries: [], updateEntries: []).first?.highlights.count, 8,
            "Settings history keeps every row.")
    }

    private func releaseNote(_ buildIdentifier: Int) -> HarklightReleaseNote {
        HarklightReleaseNote(
            buildIdentifier: buildIdentifier,
            marketingVersion: "0.1.0",
            highlights: [])
    }
}
