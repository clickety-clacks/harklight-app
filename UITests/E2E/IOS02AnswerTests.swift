import CryptoKit
import UIKit
import XCTest

/// IOS-02: answer a choice with a note, Other, acknowledge an FYI and send No comment;
/// each shows in Replied, and the agent reads exactly what was given. Answers
/// carry pictures and files: picked from Photos and Files or pasted into the
/// note, shown on the answered card, read and fetched by the agent (areas:
/// answer, files). The App Store review prompt is asked for right after the
/// third Request answer is confirmed, not before and not for Seen, and a
/// relaunch onto that answered history does not ask.
@MainActor
final class IOS02AnswerTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testEachAnswerShowsInRepliedAndReachesTheAgent() throws {
        let driver = try E2EDriver.connect()
        let agent = try driver.enrollAgent("ios02-bot")
        let choice = try agent.send("request", title: "IOS-02 choice", extra: ["--choice", "Proceed", "--choice", "Defer"])
        let other = try agent.send("request", title: "IOS-02 other", extra: ["--choice", "Proceed", "--choice", "Defer"])
        let fyi = try agent.send("fyi", title: "IOS-02 seen")
        let noComment = try agent.send("request", title: "IOS-02 no comment", extra: ["--choice", "Proceed"])

        let phone = E2EApp()
        // Stands in for the review sheet and starts with nothing counted.
        phone.app.launchEnvironment["HARKLIGHT_TEST_REVIEW_PROMPT_PROBE"] = "1"
        phone.launch()
        try phone.join(driver: driver, invitation: try driver.invitation(), deviceName: "IOS-02 \(driver.run)")
        let app = phone.app
        try expectReviewPrompt(app, answers: 0, requests: 0, "nothing is counted before an answer")

        // A choice, with a note when the Server offers notes.
        try phone.open(titled: choice.title)
        phone.tapScrolling(app.buttons["Proceed"].firstMatch)
        let noteField = app.textFields.matching(NSPredicate(format: "identifier BEGINSWITH %@", "request-choice-note-"))
            .firstMatch
        let note = "Only on Friday \(driver.run)"
        let withNote = noteField.waitForExistence(timeout: 5)
        if withNote {
            noteField.tap()
            noteField.typeText(note)
        }
        try finish(phone)
        try expectReviewPrompt(app, answers: 1, requests: 0, "the first answer is counted and does not ask for a review")

        // Other: the sender's reply, written in the app.
        try phone.open(titled: other.title)
        phone.tapScrolling(app.buttons["Other"].firstMatch)
        let editor = app.textViews.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND identifier ENDSWITH %@",
                                                        "request-compatibility-", "-response")).firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 10), "Other opens a text field")
        editor.tap()
        let otherText = "Neither, wait \(driver.run)"
        editor.typeText(otherText)
        try finish(phone)
        try expectReviewPrompt(app, answers: 2, requests: 0, "the second answer is counted and does not ask for a review")

        // The older Server calls the FYI answer Seen; the newer one calls it Acknowledge.
        try phone.open(titled: fyi.title)
        let fyiAction = app.buttons["request-seen-action"].firstMatch
        XCTAssertTrue(fyiAction.waitForExistence(timeout: E2EApp.timeout), "the FYI offers its answer action")
        let fyiOutcome = fyiAction.label.hasPrefix("Acknowledge") ? "acknowledged" : "seen"
        phone.tapScrolling(fyiAction)
        phone.settleAfterSending()

        // No comment.
        try phone.open(titled: noComment.title)
        let noCommentChoice = app.buttons["request-no-comment"].firstMatch
        phone.tapScrolling(noCommentChoice)
        try eventually("No comment is selected") {
            if (noCommentChoice.value as? String) != "Not selected" { return true }
            noCommentChoice.tap()
            return false
        }
        XCTAssertEqual(reviewPrompt(app).label, "answers=2;requests=0",
                       "Seen is not counted, and nothing asks for a review before the third answer")
        try finish(phone)
        try expectReviewPrompt(app, answers: 3, requests: 1, "the third answer asks for a review once")

        // Each shows in Replied, confirmed by the Server.
        for (sent, mark) in [(choice, "request-answered"), (other, "request-answered"),
                             (fyi, nil), (noComment, "request-no-comment-status")] {
            try phone.open(titled: sent.title, tab: "Replied")
            if let mark {
                XCTAssertTrue(app.descendants(matching: .any)[mark].firstMatch.waitForExistence(timeout: E2EApp.timeout),
                              "\(sent.title) shows as answered in Replied")
            } else {
                try eventually("\(sent.title) shows as answered in Replied") {
                    phone.showsCompletedSeen(acknowledges: fyiOutcome == "acknowledged")
                }
            }
            if sent.title == other.title {
                XCTAssertTrue(app.descendants(matching: .any).matching(
                    NSPredicate(format: "label CONTAINS %@", otherText)).firstMatch.exists,
                              "Replied shows the words that were sent")
            }
            // The control the person used became this card: nothing it grew
            // from, and no in-flight card, is left behind.
            switch sent.title {
            case choice.title: assertSettledCard("request-answered", showing: "Proceed", in: app)
            case other.title: assertSettledCard("request-answered", showing: otherText, in: app)
            case fyi.title where fyiOutcome == "acknowledged":
                assertSettledCard("request-seen-confirmation", showing: "Acknowledged", in: app)
            default: break
            }
            phone.attachScreen("replied-\(sent.title)")
        }

        // The agent reads exactly what was given.
        var proceed = ["kind": "choice", "label": "Proceed"]
        if withNote { proceed["note"] = note }
        try agentSees(agent, choice, proceed)
        try agentSees(agent, other, ["kind": "reply", "text": otherText])
        try agentSees(agent, noComment, ["kind": "no_comment"])
        try agentSees(agent, fyi, ["kind": fyiOutcome])
        // With every answer confirmed, Seen still did not count and the review was asked for once.
        XCTAssertEqual(reviewPrompt(app).label, "answers=3;requests=1", "the review is asked for once")

        // A relaunch that starts counting afresh onto this answered history
        // does not count it and does not ask.
        app.terminate()
        phone.launch()
        XCTAssertTrue(phone.inboxReady.waitForExistence(timeout: 60), "the relaunched app opens its inbox")
        try phone.open(titled: noComment.title, tab: "Replied")
        XCTAssertTrue(app.descendants(matching: .any)["request-no-comment-status"].firstMatch
            .waitForExistence(timeout: E2EApp.timeout), "the relaunched app shows the answered history")
        XCTAssertEqual(reviewPrompt(app).label, "answers=0;requests=0",
                       "answered history at launch is not counted and does not ask for a review")
    }

    private func reviewPrompt(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["review-prompt-probe"].firstMatch
    }

    private func expectReviewPrompt(_ app: XCUIApplication, answers: Int, requests: Int, _ what: String) throws {
        let probe = reviewPrompt(app)
        let expected = "answers=\(answers);requests=\(requests)"
        try eventually(what) { probe.exists && probe.label == expected }
        XCTAssertEqual(probe.label, expected, what)
    }

    /// A choice's note takes a picture from Photos and a pasted image; a written
    /// Other takes a file from Files. Each answered card shows its files, and
    /// the agent reads them on the answer and fetches the file intact.
    func testAnswersCarryPicturesAndFilesToTheAgent() throws {
        let driver = try E2EDriver.connect()
        let version = try driver.serverVersion()
        guard version.split(separator: ".").compactMap({ Int($0) })
            .lexicographicallyPrecedes([0, 2, 103]) == false else {
            throw XCTSkip("does not apply: Server \(version) predates files on answers")
        }
        let agent = try driver.enrollAgent("ios02-files")
        let choice = try agent.send("request", title: "IOS-02 choice with pictures",
                                    extra: ["--choice", "Proceed", "--choice", "Defer"])
        let other = try agent.send("request", title: "IOS-02 reply with a file",
                                   extra: ["--choice", "Proceed", "--choice", "Defer"])
        let groupsFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("ios02-groups-\(driver.run.suffix(6)).json")
        try Data(#"[{"id":"day","question":"Which day?","choices":[{"id":"tue","label":"Tuesday"},{"id":"wed","label":"Wednesday"}]},{"id":"place","question":"Where?","choices":[{"id":"park","label":"Park"},{"id":"office","label":"Office"}]}]"#.utf8)
            .write(to: groupsFile)
        let grouped = try agent.send("request", title: "IOS-02 grouped answer with a file",
                                     extra: ["--choice-groups-json", groupsFile.path])
        let fileName = "ios02-\(driver.run.suffix(6)).txt"
        let fileText = "Notes for the reply \(driver.run)\n"
        try driver.addToSimulator(photo: ".github/review-assets/accessibility-after-393.png",
                                  file: fileName, text: fileText)

        let phone = E2EApp()
        phone.launch()
        try phone.join(driver: driver, invitation: try driver.invitation(), deviceName: "IOS-02 files \(driver.run)")
        let app = phone.app
        let drafts = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "request-attachment-"))

        // A choice with a note, a picture from Photos and a pasted image.
        try phone.open(titled: choice.title)
        phone.tapScrolling(app.buttons["Proceed"].firstMatch)
        let noteField = app.textFields.matching(NSPredicate(format: "identifier BEGINSWITH %@", "request-choice-note-"))
            .firstMatch
        XCTAssertTrue(noteField.waitForExistence(timeout: 10), "the choice takes a note")
        let note = "See the pictures \(driver.run)"
        noteField.tap()
        noteField.typeText(note)
        try attach("request-attach-photos", phone)
        try pickPhoto(in: app)
        try eventually("the picked picture becomes a thumbnail") { drafts.count == 1 }
        copyImage()
        paste(into: noteField, in: app)
        try eventually("the pasted image becomes a second thumbnail") { drafts.count == 2 }
        XCTAssertEqual(noteField.value as? String, note, "the image is not pasted as text")
        phone.attachScreen("note-with-picture-and-pasted-image")
        try finish(phone)

        // A written Other with a file from Files.
        try phone.open(titled: other.title)
        phone.tapScrolling(app.buttons["Other"].firstMatch)
        let editor = app.textViews.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND identifier ENDSWITH %@",
                                                        "request-compatibility-", "-response")).firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 10), "Other opens a text field")
        editor.tap()
        let otherText = "The file has it \(driver.run)"
        editor.typeText(otherText)
        try attach("request-attach-files", phone)
        try pickFile(fileName, in: app, phone: phone)
        try eventually("the picked file is attached") { drafts.count == 1 }
        phone.attachScreen("reply-with-file")
        try finish(phone)

        // A grouped answer: a note on one question, a file for the whole answer.
        try phone.open(titled: grouped.title)
        let groupedNote = "Morning works \(driver.run)"
        phone.tapScrolling(groupChoice("day", "Tuesday", in: app))
        let dayNote = app.textFields.matching(NSPredicate(format: "identifier BEGINSWITH %@", "request-choice-note-"))
            .firstMatch
        XCTAssertTrue(dayNote.waitForExistence(timeout: 10), "a grouped choice takes a note")
        dayNote.tap()
        dayNote.typeText(groupedNote)
        XCTAssertEqual(app.buttons.matching(identifier: "request-attach").count, 1,
                       "one Attach for the whole grouped answer")
        try attach("request-attach-files", phone)
        try pickFile(fileName, in: app, phone: phone)
        try eventually("the picked file joins the grouped answer") { drafts.count == 1 }
        phone.tapScrolling(groupChoice("place", "Park", in: app))
        phone.attachScreen("grouped-answer-with-file")
        try finish(phone)

        // Each answered card shows its files.
        for (sent, count, words) in [(choice, 2, note), (other, 1, otherText)] {
            try phone.open(titled: sent.title, tab: "Replied")
            XCTAssertTrue(app.descendants(matching: .any)["request-answered"].firstMatch
                .waitForExistence(timeout: E2EApp.timeout), "\(sent.title) shows as answered")
            XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", words))
                .firstMatch.exists, "the answered card shows the words that were sent")
            let files = app.descendants(matching: .any)["request-account-answer-files"].firstMatch
            XCTAssertTrue(files.waitForExistence(timeout: E2EApp.timeout), "the answered card shows its files")
            let chips = files.descendants(matching: .any).matching(
                NSPredicate(format: "identifier BEGINSWITH %@", "request-account-answer-file-"))
            try eventually("the answered card shows \(count) files") { chips.count == count }
            if sent.title == choice.title {
                try eventually("both pictures show as images") {
                    chips.allElementsBoundByIndex.allSatisfy { $0.value as? String == "Image preview available" }
                }
            } else {
                XCTAssertTrue(files.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", fileName))
                    .firstMatch.exists, "the file shows with its name")
            }
            phone.attachScreen("answered-\(sent.title)")
        }

        try phone.open(titled: grouped.title, tab: "Replied")
        XCTAssertTrue(app.descendants(matching: .any)["request-answered"].firstMatch
            .waitForExistence(timeout: E2EApp.timeout), "the grouped request shows as answered")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", groupedNote))
            .firstMatch.exists, "the grouped answered card shows its note")
        let groupedFiles = app.descendants(matching: .any)["request-account-answer-files"].firstMatch
        XCTAssertTrue(groupedFiles.waitForExistence(timeout: E2EApp.timeout), "the grouped answered card shows its file")
        XCTAssertTrue(groupedFiles.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", fileName))
            .firstMatch.exists, "the grouped answer's file shows with its name")
        phone.attachScreen("answered-grouped")

        // The agent reads the files on each answer and fetches the file intact.
        let pictures = try agentFiles(agent, choice)
        XCTAssertEqual(pictures.terminal["outcome"].flatMap { ($0 as? [String: Any])?["note"] as? String }, note,
                       "the note reaches the agent unchanged")
        XCTAssertEqual(pictures.files.count, 2, "the agent reads both pictures on the answer")
        XCTAssertTrue(pictures.files.allSatisfy { ($0["content_type"] as? String)?.hasPrefix("image/") == true },
                      "both are images: \(pictures.files)")
        let written = try agentFiles(agent, other)
        XCTAssertEqual(written.terminal["outcome"].flatMap { ($0 as? [String: Any])?["text"] as? String }, otherText)
        let file = try XCTUnwrap(written.files.first, "the agent reads the file on the reply")
        XCTAssertEqual(written.files.count, 1)
        XCTAssertEqual(file["name"] as? String, fileName)
        let digest = SHA256.hash(data: Data(fileText.utf8)).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(file["sha256"] as? String, digest, "the agent is told the file's own digest")
        let fetched = try agent.run(["file-get", "--file-id", try XCTUnwrap(file["file_id"] as? String),
                                     "--output", "/tmp/harklight-e2e-\(driver.run)-\(fileName)"])
        XCTAssertEqual(fetched.status, 0, "the agent fetches the file: \(fetched.stderr.suffix(300))")
        if let fetchedDigest = E2EUIAgent.find(fetched.json ?? [:], "sha256") {
            XCTAssertEqual(fetchedDigest, digest, "the fetched bytes are the ones attached")
        }
        let picture = try XCTUnwrap(pictures.files.first?["file_id"] as? String)
        let fetchedPicture = try agent.run(["file-get", "--file-id", picture,
                                            "--output", "/tmp/harklight-e2e-\(driver.run)-picture"])
        XCTAssertEqual(fetchedPicture.status, 0, "the agent fetches a picture: \(fetchedPicture.stderr.suffix(300))")

        let groupedAnswer = try agentFiles(agent, grouped)
        let outcome = try XCTUnwrap(groupedAnswer.terminal["outcome"] as? [String: Any])
        XCTAssertEqual(outcome["kind"] as? String, "groups", "the agent reads one answer per question")
        let outcomeText = String(decoding: try JSONSerialization.data(withJSONObject: outcome), as: UTF8.self)
        XCTAssertTrue(outcomeText.contains(groupedNote), "the grouped note reaches the agent: \(outcomeText)")
        XCTAssertEqual(groupedAnswer.files.count, 1)
        let groupedFile = try XCTUnwrap(groupedAnswer.files.first)
        XCTAssertEqual(groupedFile["name"] as? String, fileName)
        XCTAssertEqual(groupedFile["sha256"] as? String, digest)
        let fetchedGrouped = try agent.run(["file-get", "--file-id", try XCTUnwrap(groupedFile["file_id"] as? String),
                                            "--output", "/tmp/harklight-e2e-\(driver.run)-grouped-\(fileName)"])
        XCTAssertEqual(fetchedGrouped.status, 0, "the agent fetches the grouped answer's file: \(fetchedGrouped.stderr.suffix(300))")
    }

    /// A choice under one question of a grouped request.
    private func groupChoice(_ group: String, _ label: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                         "request-group-\(group)-choice-", label)).firstMatch
    }

    private func attach(_ source: String, _ phone: E2EApp) throws {
        let app = phone.app
        phone.tapScrolling(app.buttons["request-attach"].firstMatch)
        let button = app.buttons[source].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10), "the Attach menu offers \(source)")
        button.tap()
    }

    /// Picks the newest picture in the Photos picker, as a person would. The
    /// picker may be drawn by its own process, so both are searched.
    private func pickPhoto(in app: XCUIApplication) throws {
        let hosts = [app, XCUIApplication(bundleIdentifier: "com.apple.mobileslideshow.photospicker")]
        let photo = NSPredicate(format: "elementType == %d AND (label BEGINSWITH %@ OR identifier BEGINSWITH %@)",
                                XCUIElement.ElementType.image.rawValue, "Photo", "PXGGridLayout")
        var host = app
        do {
            try eventually("the Photos picker shows pictures", timeout: 30) {
                guard let found = hosts.first(where: { $0.descendants(matching: .any).matching(photo).count > 0 })
                else { return false }
                host = found
                return true
            }
        } catch {
            keepTree(app, "photos-picker")
            throw error
        }
        let pictures = host.descendants(matching: .any).matching(photo)
        pictures.element(boundBy: pictures.count - 1).tap()
        let add = host.buttons["Add"].firstMatch
        if add.waitForExistence(timeout: 5) { add.tap() }
    }

    /// Picks the file by name from On My iPhone or On My iPad in the Files picker.
    private func pickFile(_ name: String, in app: XCUIApplication, phone: E2EApp) throws {
        let file = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@",
                                                                       (name as NSString).deletingPathExtension)).firstMatch
        let local = app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@",
                                                                        ["On My iPhone", "On My iPad"])).firstMatch
        let browse = app.buttons["Browse"].firstMatch
        do {
            try eventually("the Files picker shows the file", timeout: 60) {
                if file.exists && file.isHittable { return true }
                if local.exists && local.isHittable { local.tap() } else if browse.exists && browse.isHittable { browse.tap() }
                return false
            }
        } catch {
            keepTree(app, "files-picker")
            throw error
        }
        file.tap()
        let open = app.buttons["Open"].firstMatch
        if open.waitForExistence(timeout: 5), open.isEnabled { open.tap() }
    }

    /// Keeps the screen and the element tree for a picker step that failed.
    private func keepTree(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = name + "-tree"
        tree.lifetime = .keepAlways
        add(tree)
    }

    /// Puts one picture on the pasteboard, as copying it from Photos would.
    private func copyImage() {
        UIPasteboard.general.image = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 48)).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
        }
    }

    /// Pastes from the field's edit menu, the way a person pastes.
    private func paste(into field: XCUIElement, in app: XCUIApplication) {
        field.press(forDuration: 1.2)
        let item = app.menuItems["Paste"].firstMatch
        let button = app.buttons["Paste"].firstMatch
        if item.waitForExistence(timeout: 3) {
            item.tap()
        } else {
            XCTAssertTrue(button.waitForExistence(timeout: 3), "the field offers Paste for an image")
            button.tap()
        }
    }

    private func agentFiles(_ agent: E2EUIAgent, _ sent: E2EUIAgent.Sent) throws
        -> (terminal: [String: Any], files: [[String: Any]]) {
        var found: ([String: Any], [[String: Any]])?
        try eventually("the agent reads the files on the answer to \(sent.title)") {
            let stdout = try agent.run(["message-get", "--item-id", sent.itemID]).stdout
            guard let terminal = Self.terminal(in: stdout), terminal["state"] as? String == "answered",
                  let files = terminal["files"] as? [[String: Any]], !files.isEmpty else { return false }
            found = (terminal, files)
            return true
        }
        let (terminal, files) = try XCTUnwrap(found)
        return (terminal, files)
    }

    /// Coordinated Hosted fixture checkpoints. The fixture owner creates two named
    /// requests with opposite answerers and verifies each actual person projection
    /// and committed write; see e2e/shared-answer-eligibility.md.
    func testSharedRequestEligibilityCheckpoint() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let phase = env["HARKLIGHT_SHARED_ANSWER_PHASE"] else {
            throw XCTSkip("Requires the isolated shared-answer Hosted fixture")
        }
        let role = try XCTUnwrap(env["HARKLIGHT_SHARED_ANSWER_ROLE"])
        let phone = E2EApp(namespace: "SharedAnswerEligibility." + role,
                           extraArguments: ["--harklight-test-no-apns"])
        let app = phone.app
        defer { app.terminate() }
        if phase == "sign-in" {
            try await phone.signInWithHostedEmail()
            phone.attachScreen("Shared answer signed-in Inbox")
            return
        }

        let title = try XCTUnwrap(env["HARKLIGHT_SHARED_ANSWER_TITLE"])
        phone.launch()
        if phone.isPad {
            let inbox = workspaceTab("Inbox", in: app)
            if inbox.waitForExistence(timeout: 15), !inbox.isSelected { inbox.tap() }
        }
        try phone.waitForInbox()
        try phone.open(titled: title, tab: phase == "peer-settled" ? "Replied" : "Inbox")

        func assertNoAnswerChoices() {
            for label in ["Proceed", "Defer", "Other"] {
                XCTAssertFalse(app.buttons[label].firstMatch.exists,
                               "An ineligible participant has no answer choice")
            }
            XCTAssertEqual(app.buttons.matching(NSPredicate(
                format: "identifier BEGINSWITH %@", "request-choice-")).count, 0,
                "An ineligible participant has no answer choice control")
            for id in ["request-no-comment", "request-form-edit", "request-form-retry"] {
                XCTAssertFalse(app.buttons[id].firstMatch.exists,
                               "An ineligible participant has no answer submission or recovery action")
            }
            XCTAssertEqual(app.textViews.matching(NSPredicate(
                format: "identifier BEGINSWITH %@", "request-compatibility-")).count, 0,
                "An ineligible participant has no Other answer editor")
        }
        func openChat() -> XCUIElement {
            phone.tapScrolling(app.buttons["Chat"].firstMatch)
            let history = app.scrollViews["conversation-history-scroll"].firstMatch
            XCTAssertTrue(history.waitForExistence(timeout: 15), "Peer Chat remains available")
            return history
        }
        switch phase {
        case "peer-open":
            // The plain choice content proves this is the loaded request, not
            // an empty loading screen passing negative button assertions.
            XCTAssertTrue(app.staticTexts["Proceed"].firstMatch.waitForExistence(timeout: 15))
            assertNoAnswerChoices()
            XCTAssertFalse(app.buttons["request-finish"].firstMatch.exists)
            XCTAssertFalse(app.descendants(matching: .any)["request-answered"].firstMatch.exists)
            phone.attachScreen("Ineligible open shared request has no answer actions")
            let words = try XCTUnwrap(env["HARKLIGHT_SHARED_ANSWER_CHAT"])
            let history = openChat()
            let composer = app.textViews["sample-chat-composer"].firstMatch
            XCTAssertTrue(composer.waitForExistence(timeout: 15))
            composer.tap()
            composer.typeText(words)
            phone.tapScrolling(app.buttons["sample-chat-send"].firstMatch)
            let reply = history.staticTexts.matching(NSPredicate(format: "label == %@", words))
            XCTAssertTrue(reply.firstMatch.waitForExistence(timeout: 20))
            XCTAssertEqual(reply.count, 1)
            phone.attachScreen("Ineligible participant sends open-request Chat")
        case "eligible-answer":
            let proceed = app.buttons["Proceed"].firstMatch
            XCTAssertTrue(proceed.waitForExistence(timeout: 15))
            XCTAssertTrue(proceed.isEnabled, "The named answerer can choose an answer")
            phone.tapScrolling(proceed)
            let send = app.buttons["request-finish"].firstMatch
            XCTAssertTrue(send.waitForExistence(timeout: 10))
            XCTAssertTrue(send.isEnabled, "The named answerer can send the selected answer")
            try finish(phone)
            try phone.open(titled: title, tab: "Replied")
            XCTAssertTrue(app.descendants(matching: .any)["request-answered"].firstMatch
                .waitForExistence(timeout: E2EApp.timeout))
            let settledSend = app.buttons["request-finish"].firstMatch
            XCTAssertTrue(settledSend.exists, "A settled request keeps its Send check")
            XCTAssertFalse(settledSend.isEnabled, "The settled Send check is disabled")
            phone.attachScreen("Eligible participant sees confirmed answer")
        case "peer-settled":
            let answerer = try XCTUnwrap(env["HARKLIGHT_SHARED_ANSWER_NAME"])
            let peer = try XCTUnwrap(env["HARKLIGHT_SHARED_PEER_NAME"])
            XCTAssertFalse(answerer.isEmpty)
            XCTAssertFalse(peer.isEmpty)
            XCTAssertNotEqual(answerer, peer, "The fixture gives the two people distinct visible names")
            let card = app.scrollViews["message-card-scroll"].firstMatch
            XCTAssertTrue(card.waitForExistence(timeout: 15))
            XCTAssertTrue(card.descendants(matching: .any).matching(NSPredicate(
                format: "label CONTAINS %@", "Answered by " + answerer)).firstMatch
                .waitForExistence(timeout: 15))
            assertNoAnswerChoices()
            let settledSend = app.buttons["request-finish"].firstMatch
            XCTAssertTrue(settledSend.exists, "The peer keeps the established settled Send check")
            XCTAssertFalse(settledSend.isEnabled)
            let words = try XCTUnwrap(env["HARKLIGHT_SHARED_ANSWER_CHAT"])
            let history = openChat()
            let reply = history.staticTexts.matching(NSPredicate(format: "label == %@", words))
            XCTAssertTrue(reply.firstMatch.waitForExistence(timeout: 20))
            XCTAssertEqual(reply.count, 1, "The peer Chat survives eligible settlement without duplication")
            phone.attachScreen("Peer sees settlement and retained Chat")
        default:
            XCTFail("Unknown isolated shared-answer checkpoint")
        }
    }

    /// The answer area after the morph settles: exactly one card showing the
    /// answer once, and none of the controls or in-flight card it replaced.
    private func assertSettledCard(_ identifier: String, showing answer: String, in app: XCUIApplication,
                                   file: StaticString = #filePath, line: UInt = #line) {
        let any = app.descendants(matching: .any)
        let card = any[identifier].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: E2EApp.timeout), "\(identifier) shows", file: file, line: line)
        XCTAssertEqual(any.matching(identifier: identifier).count, 1, "one \(identifier)", file: file, line: line)
        for ghost in ["request-answer-sending", "request-seen-sending"] {
            XCTAssertFalse(any[ghost].firstMatch.exists, "no \(ghost) is left behind", file: file, line: line)
        }
        let message = app.scrollViews["message-card-scroll"].firstMatch
        XCTAssertEqual(message.staticTexts.matching(NSPredicate(format: "label == %@", answer)).count, 1,
                       "the answer shows once", file: file, line: line)
        XCTAssertEqual(message.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "request-choice-")).count,
                       0, "no answer choice is left", file: file, line: line)
        XCTAssertEqual(message.textViews.matching(NSPredicate(format: "identifier BEGINSWITH %@", "request-compatibility-"))
                       .count, 0, "no reply field is left", file: file, line: line)
        XCTAssertFalse(app.buttons["request-seen-action"].exists, "no Seen control is left", file: file, line: line)
    }

    private func finish(_ phone: E2EApp) throws {
        let send = phone.app.buttons["request-finish"]
        XCTAssertTrue(send.waitForExistence(timeout: 10), "the answer can be sent")
        phone.tapScrolling(send)
        phone.settleAfterSending()
    }

    private func agentSees(_ agent: E2EUIAgent, _ sent: E2EUIAgent.Sent, _ outcome: [String: String]) throws {
        var actual: [String: String] = [:]
        try eventually("the agent reads the answer to \(sent.title)") {
            let stdout = try agent.run(["message-get", "--item-id", sent.itemID]).stdout
            guard let terminal = Self.terminal(in: stdout), terminal["state"] as? String == "answered",
                  let given = terminal["outcome"] as? [String: Any] else { return false }
            actual = given.compactMapValues { $0 as? String }.filter { ["kind", "label", "note", "text"].contains($0.key) }
            return true
        }
        XCTAssertEqual(actual, outcome, "the agent reads the outcome the person gave for \(sent.title)")
    }

    private static func terminal(in stdout: String) -> [String: Any]? {
        for line in stdout.split(separator: "\n").reversed() {
            if let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)), let found = terminal(object) {
                return found
            }
        }
        return nil
    }

    private static func terminal(_ object: Any) -> [String: Any]? {
        if let dict = object as? [String: Any] {
            if let terminal = dict["terminal"] as? [String: Any], terminal["outcome"] != nil { return terminal }
            for value in dict.values { if let found = terminal(value) { return found } }
        } else if let array = object as? [Any] {
            for value in array { if let found = terminal(value) { return found } }
        }
        return nil
    }
}
