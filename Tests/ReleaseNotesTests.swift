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
