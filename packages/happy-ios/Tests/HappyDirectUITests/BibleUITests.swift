import ObjectiveC
import XCTest

/// Settings › Bible against a real throwaway Happy Agent on this Mac,
/// reached over HTTPS as in `DevicesUITests`, whose Bible is a local bare
/// repository. The driver (`scripts/hermit/phone-proof.mjs bible`)
/// connects the agent to it, seeds a few notes and a chat, plays the
/// computer's side, checks that what the phone saves lands in the
/// repository and saves the screens; the test is the person's finger.
///
/// What the test asks of the driver, a line each on standard output:
///   HERMIT_STEP pair                start a pairing, open its link here, confirm it
///   HERMIT_STEP bible-landed <stem> wait for a new file in the repository's
///                                   inbox whose name begins with <stem>
///   HERMIT_STEP bible-change <tag>  write inbox/written-on-the-computer-<tag>.md
///                                   into the Bible folder on the computer
///   HERMIT_SHOT <name>              save the screen as <name>.png
@MainActor
final class BibleUITests: XCTestCase {
    private let app = XCUIApplication()
    private static let shots = ProcessInfo.processInfo.environment["HERMIT_PROOF_SHOTS"]
    /// The chat the driver seeds, and the start of the scripted model's reply.
    private static let chat = "Plan the Bible proof"
    private static let replyStart = "Hello from the scripted model"
    private static let replyEnd = "a few words at a time."

    /// XCUITest waits up to a minute for the app to idle around every
    /// action, and home never idles for it: the private wait is replaced.
    private static let skipsQuiescence: Bool = {
        guard let process = NSClassFromString("XCUIApplicationProcess") else { return false }
        var replaced = false
        let one: @convention(block) (AnyObject, Bool) -> Void = { _, _ in }
        let two: @convention(block) (AnyObject, Bool, Bool) -> Void = { _, _, _ in }
        for (name, block) in [
            ("waitForQuiescenceIncludingAnimationsIdle:", one as Any),
            ("waitForQuiescenceIncludingAnimationsIdle:isPreEvent:", two as Any),
        ] {
            guard let method = class_getInstanceMethod(process, NSSelectorFromString(name)) else { continue }
            method_setImplementation(method, imp_implementationWithBlock(block))
            replaced = true
        }
        return replaced
    }()

    override func setUp() {
        continueAfterFailure = false
        print("BibleUITests skips quiescence: \(Self.skipsQuiescence)")
    }

    // MARK: Pieces

    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id] }
    private func pause(_ seconds: TimeInterval) { Thread.sleep(forTimeInterval: seconds) }

    private var anyRow: XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "row:")).firstMatch
    }

    private func text(containing words: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
    }

    /// A row of a Bible page, by its path in the Bible.
    private func entry(_ path: String) -> XCUIElement { element("settings:bible-entry-\(path)") }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        guard let shots = Self.shots else { return }
        let path = "\(shots)/\(name).png"
        try? FileManager.default.removeItem(atPath: path)
        print("HERMIT_SHOT \(name)")
        for _ in 0..<50 where !FileManager.default.fileExists(atPath: path) { pause(0.1) }
    }

    /// Asks the driver for `step` and waits for its answer in a file the
    /// driver writes beside the screens: the step's outcome, `ok` or why not.
    private func step(_ step: String, _ seconds: TimeInterval = 90) {
        guard let shots = Self.shots else { return }
        let answer = "\(shots)/.step-answer"
        try? FileManager.default.removeItem(atPath: answer)
        print("HERMIT_STEP \(step)")
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline, !FileManager.default.fileExists(atPath: answer) { pause(0.3) }
        let said = (try? String(contentsOfFile: answer, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(said, "ok", "the computer's side of \(step): \(said ?? "no answer")")
    }

    /// Pairs when this simulator has no computer yet, then waits for home.
    private func home() {
        if anyRow.waitForExistence(timeout: 8) { return }
        print("HERMIT_STEP pair")
        let match = app.buttons["Emoji match"]
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let deadline = Date().addingTimeInterval(120)
        while Date() < deadline, !match.exists {
            for alert in [app.alerts.firstMatch, springboard.alerts.firstMatch] where alert.buttons["Open"].exists {
                alert.buttons["Open"].tap()
            }
            _ = match.waitForExistence(timeout: 1)
        }
        XCTAssertTrue(match.exists, "pairing never showed its emoji")
        pause(1)
        match.tap()
        XCTAssertTrue(anyRow.waitForExistence(timeout: 90), "pairing didn't land on the computer's home")
    }

    /// Settings › Bible, from home.
    private func openBible() {
        element("account-switcher").tap()
        let settings = element("row:space:Settings")
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        let bible = element("settings:bible")
        XCTAssertTrue(bible.waitForExistence(timeout: 20), "no Bible row for a computer that keeps one")
        bible.tap()
        XCTAssertTrue(element("settings:bible-status").waitForExistence(timeout: 20), "the Bible's status isn't shown")
    }

    private func back() {
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        pause(1)
    }

    /// The add menu's `item`.
    private func add(_ item: String) {
        let add = element("bible-add")
        XCTAssertTrue(add.waitForExistence(timeout: 20), "the Bible takes no files")
        add.tap()
        let button = app.buttons[item]
        XCTAssertTrue(button.waitForExistence(timeout: 5), "no \(item) in the add menu")
        button.tap()
    }

    // MARK: The page, reading, a note, a photo

    /// The status and the files; a folder and a Markdown note read; a
    /// note written and landed in the repository; a photo saved; and a
    /// file written on the computer showing in the inbox, nothing tapped.
    func testBible() {
        app.launch()
        home()
        openBible()
        let status = element("settings:bible-status")
        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline, !status.label.contains("Synced") { pause(0.5) }
        print("HERMIT_NOTE status: \(status.label)")
        XCTAssertTrue(entry("notes").waitForExistence(timeout: 20), "the Bible's folders aren't listed")
        pause(1)
        capture("01-bible-status-and-files")

        entry("notes").tap()
        let note = entry("notes/phone-proof.md")
        XCTAssertTrue(note.waitForExistence(timeout: 20), "notes isn't listed")
        pause(0.8)
        capture("02-bible-folder-notes")
        note.tap()
        XCTAssertTrue(text(containing: "Every computer keeps the same Bible").waitForExistence(timeout: 20), "the note wasn't read")
        pause(2)
        capture("03-bible-markdown-note")
        back()
        back()

        let tag = String(UUID().uuidString.prefix(4).lowercased())
        add("New Note")
        let title = element("bible-note-title")
        XCTAssertTrue(title.waitForExistence(timeout: 10), "the note didn't open")
        title.typeText("Groceries for Sunday \(tag)")
        element("bible-note-body").tap()
        element("bible-note-body").typeText("- Sourdough\n- Oranges and lemons\n- Coffee beans")
        pause(0.5)
        capture("04-bible-new-note")
        element("bible-note-save").tap()
        XCTAssertTrue(status.waitForExistence(timeout: 20), "the note's page didn't go back once saved")
        step("bible-landed groceries-for-sunday-\(tag)")
        pause(1)
        capture("05-bible-note-saved")

        add("Add Photos or Videos")
        // The picker's grid items are named for the library's grid; the
        // onboarding card's icon above the grid is no photo. They are drawn
        // in the picker's own process, so they are tapped where they are.
        let photo = app.images.matching(identifier: "PXGGridLayout-Info").firstMatch
        if !photo.waitForExistence(timeout: 20) {
            print("HERMIT_NOTE the photo picker's items weren't found:\n\(app.debugDescription)")
            return XCTFail("the photo picker showed no photo")
        }
        pause(1)
        capture("06-bible-photo-picker")
        print("BIBLE picker \(photo.label)")
        photo.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        pause(0.8)
        // Several may be picked: the picker's Add (or its checkmark) ends it.
        for name in ["Add", "Done"] where app.buttons[name].exists {
            app.buttons[name].tap()
            break
        }
        step("bible-landed-file")
        pause(1)
        capture("07-bible-photo-saved")

        entry("inbox").tap()
        XCTAssertTrue(entry("inbox/groceries-for-sunday-\(tag).md").waitForExistence(timeout: 20), "the note isn't in the inbox")
        pause(1)
        capture("08-bible-inbox")
        step("bible-change \(tag)")
        let written = entry("inbox/written-on-the-computer-\(tag).md")
        XCTAssertTrue(written.waitForExistence(timeout: 30), "the file written on the computer never showed")
        pause(1)
        capture("09-bible-inbox-changed-on-computer")
        written.tap()
        XCTAssertTrue(text(containing: "Written on the computer").waitForExistence(timeout: 20))
        pause(1.5)
        capture("10-bible-computer-note")
    }

    // MARK: From a chat

    /// A message held in a chat, Save to Bible, and the note in the inbox.
    func testSaveAChatMessage() {
        app.launch()
        home()
        let chat = element("row:session:\(Self.chat)")
        XCTAssertTrue(chat.waitForExistence(timeout: 30), "the seeded chat isn't on home")
        chat.tap()
        XCTAssertTrue(text(containing: Self.replyEnd).waitForExistence(timeout: 30), "the chat's answer isn't shown")
        pause(1.5)
        // Every run asked once more: the newest answer, the one on screen.
        let answers = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", Self.replyStart)).allElementsBoundByIndex
        guard let answer = answers.filter({ $0.isHittable }).max(by: { $0.frame.minY < $1.frame.minY }) else {
            return XCTFail("no answer on screen")
        }
        answer.press(forDuration: 1.0)
        let save = app.buttons["Save to Bible"]
        XCTAssertTrue(save.waitForExistence(timeout: 10), "no Save to Bible in the message's menu")
        pause(0.8)
        capture("11-chat-message-menu")
        save.tap()
        step("bible-landed plan-the-bible-proof")
        pause(1)
        capture("12-chat-message-saved")
        back()
        openBible()
        entry("inbox").tap()
        let saved = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "settings:bible-entry-inbox/plan-the-bible-proof")).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 20), "the saved message isn't in the inbox")
        saved.tap()
        XCTAssertTrue(text(containing: Self.replyStart).waitForExistence(timeout: 20), "the saved message wasn't read")
        pause(1.5)
        capture("13-chat-message-in-bible")
    }
}
