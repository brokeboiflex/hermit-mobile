import ObjectiveC
import XCTest

/// Save to Bible from everywhere it is offered, against a real throwaway
/// Happy Agent whose Bible is a local bare repository, played by
/// `scripts/hermit/phone-proof.mjs share` as `BibleUITests` is by `bible`:
/// another app's share sheet (Photos, Files) through the share extension,
/// with nothing paired and paired, and from it to a chat and a new task; Settings › Bible's Add File; a chat's
/// picture viewer and a file's Quick Look; a message's menu with its toast;
/// and a reply followed to its end in a conversation with messages in it.
///
/// What the test asks of the driver, a line each on standard output:
///   HERMIT_STEP pair                   start a pairing, open its link here, confirm it
///   HERMIT_STEP bible-landed <stem>    wait for a new file in the repository's inbox
///                                      whose name begins with <stem>
///   HERMIT_STEP files-put <name>       put a file named <name> in Files' On My iPhone
///   HERMIT_STEP chat-attach <name>     send <name> to the seeded chat as the person
///   HERMIT_STEP bible-disconnect       disconnect the computer's Bible (`PUT /v0/bible`)
///   HERMIT_STEP bible-reconnect        connect it to the proof's repository again
///   HERMIT_STEP chat-quote             send the seeded chat a message with a quote in it
///   HERMIT_STEP chat-landed <words>    wait for a message in the seeded chat holding
///                                      <words> and a file
///   HERMIT_STEP task-landed <words>    the same, as the first message of a new task
///   HERMIT_SHOT <name>                 save the screen as <name>.png
@MainActor
final class BibleShareUITests: XCTestCase {
    private let app = XCUIApplication()
    private static let shots = ProcessInfo.processInfo.environment["HERMIT_PROOF_SHOTS"]
    private static let chat = "Plan the Bible proof"
    private static let replyStart = "Hello from the scripted model"
    private static let replyEnd = "a few words at a time."
    /// The share sheet's name for the extension: the dev build's display name.
    private static let extensionName = "Hermit (dev)"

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
        print("BibleShareUITests skips quiescence: \(Self.skipsQuiescence)")
    }

    // MARK: Pieces

    private func element(_ id: String, in application: XCUIApplication? = nil) -> XCUIElement {
        (application ?? app).descendants(matching: .any)[id]
    }
    private func pause(_ seconds: TimeInterval) { Thread.sleep(forTimeInterval: seconds) }

    private var anyRow: XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "row:")).firstMatch
    }

    private func text(containing words: String, in application: XCUIApplication? = nil) -> XCUIElement {
        (application ?? app).descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
    }

    /// The screen now, saved beside the others: written here at once (a
    /// toast or the extension's last words don't wait for the driver,
    /// which reads this test's output late), or by the driver otherwise.
    private func capture(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        guard let shots = Self.shots else { return }
        let path = "\(shots)/\(name).png"
        try? FileManager.default.removeItem(atPath: path)
        if (try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: path))) != nil { return }
        print("HERMIT_SHOT \(name)")
        for _ in 0..<50 where !FileManager.default.fileExists(atPath: path) { pause(0.1) }
    }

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
    /// `paired`: it must be paired already (an upgrade kept its pairing).
    private func home(paired: Bool = false) {
        if anyRow.waitForExistence(timeout: paired ? 30 : 8) { return }
        XCTAssertFalse(paired, "the app asked to pair again: \(app.debugDescription)")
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

    private func openChat() {
        let chat = element("row:session:\(Self.chat)")
        XCTAssertTrue(chat.waitForExistence(timeout: 30), "the seeded chat isn't on home")
        chat.tap()
        XCTAssertTrue(element("composer").waitForExistence(timeout: 20), "the chat didn't open")
    }

    private func back() {
        app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
        pause(1)
    }

    /// Taps whatever first-run sheet `application` shows (Continue, Not Now).
    private func dismissWelcome(in application: XCUIApplication) {
        // The sheets come a moment after the app opens, one after another;
        // the system's own questions (notifications) in the simulator's
        // language, which may not be English.
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        var quiet = Date().addingTimeInterval(6)
        while Date() < quiet {
            for host in [application, springboard] {
                for name in ["Continue", "Not Now", "Allow Full Access", "OK", "Don’t Allow", "Nie pozwalaj", "Kontynuuj"] where host.buttons[name].exists && host.buttons[name].isHittable {
                    host.buttons[name].tap()
                    quiet = Date().addingTimeInterval(3)
                    pause(1)
                }
            }
            pause(0.5)
        }
    }

    /// In `host`'s share sheet, the extension's icon.
    private func shareToHermit(from host: XCUIApplication) {
        var target = host.cells[Self.extensionName]
        if !target.waitForExistence(timeout: 10) {
            target = host.buttons[Self.extensionName]
        }
        if !target.exists {
            target = host.descendants(matching: .any).matching(NSPredicate(format: "label == %@", Self.extensionName)).firstMatch
        }
        if !target.waitForExistence(timeout: 5) {
            print("HERMIT_NOTE the share sheet:\n\(host.debugDescription)")
            return XCTFail("\(Self.extensionName) isn't in the share sheet")
        }
        capture("share-sheet")
        target.tap()
    }

    /// In the extension's picker, the row `id` (`share-target-bible`,
    /// `share-target-new-task`, `share-target:<agent ID>`).
    private func pick(_ id: String, in host: XCUIApplication) {
        let row = element(id, in: host)
        if !row.waitForExistence(timeout: 30) {
            print("HERMIT_NOTE the picker:\n\(host.debugDescription)")
            return XCTFail("the picker has no \(id)")
        }
        capture("share-picker")
        row.tap()
    }

    /// Photos' newest photo, its share sheet, then the extension.
    private func shareFromPhotos() -> XCUIApplication {
        let photos = XCUIApplication(bundleIdentifier: "com.apple.mobileslideshow")
        photos.launch()
        dismissWelcome(in: photos)
        // Photos opens where it was left: a photo already open goes back
        // to the library first.
        let back = photos.buttons["PUOneUpBarButtonItemIdentifierDone"]
        if back.waitForExistence(timeout: 3), back.isHittable {
            back.tap()
            pause(1)
        }
        // The library's grid items; the newest (the proof's picture) is last.
        let items = photos.images.matching(identifier: "PXGGridLayout-Info")
        if !items.firstMatch.waitForExistence(timeout: 20) {
            print("HERMIT_NOTE Photos:\n\(photos.debugDescription)")
            XCTFail("Photos showed no photo")
            return photos
        }
        dismissWelcome(in: photos)
        let shown = items.allElementsBoundByIndex.filter { $0.isHittable }
        (shown.last ?? items.firstMatch).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        pause(1.5)
        let share = photos.buttons["Share"]
        XCTAssertTrue(share.waitForExistence(timeout: 10), "no Share in Photos: \(photos.debugDescription)")
        share.tap()
        pause(2)
        shareToHermit(from: photos)
        return photos
    }

    /// What the extension says once Save (or Send, `screen` "chat-share")
    /// is tapped, until it closes: its screen saved as `shot` the moment it
    /// says it saved or sent.
    private func savedInExtension(of host: XCUIApplication, shot: String, screen: String = "bible-share") -> String {
        var said = ""
        let deadline = Date().addingTimeInterval(90)
        while Date() < deadline {
            let message = element("\(screen)-message", in: host)
            if message.exists { said = message.label }
            if said.contains("Saved") || said.contains("Sent") {
                capture(shot)
                break
            }
            if !said.isEmpty, !element(screen, in: host).exists { break }
            pause(0.1)
        }
        return said
    }

    // MARK: The share extension

    /// Nothing paired yet: the extension says how to pair, and saves nothing.
    func testShareWhenNotPaired() {
        let photos = shareFromPhotos()
        let message = text(containing: "isn’t paired", in: photos)
        XCTAssertTrue(message.waitForExistence(timeout: 20), "the extension didn't say how to pair: \(photos.debugDescription)")
        XCTAssertFalse(element("share-target-bible", in: photos).exists, "Save to Bible is offered with nothing paired")
        XCTAssertFalse(element("share-target-new-task", in: photos).exists, "New Task is offered with nothing paired")
        pause(1)
        capture("01-share-not-paired")
        element("share-cancel", in: photos).tap()
        pause(1)
    }

    /// Pairs, as the person does: the code opened here and its emoji matched.
    func testPairs() {
        app.launch()
        home()
        pause(1)
        capture("02-paired-home")
    }

    /// Upgraded, before the app has opened again: the extension finds the
    /// computer by its credential (named as a computer is until it says its
    /// own name) and saves there.
    func testShareBeforeTheUpgradedAppOpens() {
        let photos = shareFromPhotos()
        pick("share-target-bible", in: photos)
        let destination = element("bible-share-destination", in: photos)
        XCTAssertTrue(destination.waitForExistence(timeout: 20), "the extension didn't name where it saves: \(photos.debugDescription)")
        print("HERMIT_NOTE before the app opened, the extension saves: \(destination.label)")
        let save = element("bible-share-save", in: photos)
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline, !save.isEnabled { pause(0.5) }
        XCTAssertTrue(save.isEnabled, "Save never came on: \(element("bible-share-message", in: photos).label)")
        capture("03a-share-before-the-upgraded-app-opens")
        save.tap()
        let said = savedInExtension(of: photos, shot: "03b-share-before-the-upgraded-app-opens-saved")
        XCTAssertTrue(said.contains("Saved"), "it said: \(said)")
        step("bible-landed-file")
    }

    /// After an upgrade from a build that wrote no copy of its registry for
    /// the extension: still paired, nothing asked.
    func testStillPairedAfterTheUpgrade() {
        app.launch()
        home(paired: true)
        pause(1.5)
        capture("03-upgraded-still-paired")
    }

    /// A photo from Photos into the Bible's inbox, through the extension.
    func testShareAPhotoFromPhotos() {
        let photos = shareFromPhotos()
        pick("share-target-bible", in: photos)
        let destination = element("bible-share-destination", in: photos)
        XCTAssertTrue(destination.waitForExistence(timeout: 20), "the extension didn't name where it saves: \(photos.debugDescription)")
        XCTAssertTrue(destination.label.contains("Studio Mac"), "it saves to \(destination.label)")
        let save = element("bible-share-save", in: photos)
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline, !save.isEnabled { pause(0.5) }
        XCTAssertTrue(save.isEnabled, "Save never came on: \(element("bible-share-message", in: photos).label)")
        pause(0.5)
        capture("04-share-photo-ready")
        save.tap()
        let said = savedInExtension(of: photos, shot: "05-share-photo-saved")
        XCTAssertTrue(said.contains("Saved"), "it said: \(said)")
        step("bible-landed-file")
        pause(2)
        XCTAssertFalse(element("bible-share", in: photos).exists, "the extension didn't close once saved")
        capture("06-share-photo-closed")
    }

    /// `name`, put in Files' On My iPhone, its share sheet, then the extension.
    private func shareFromFiles(_ name: String) -> XCUIApplication {
        step("files-put \(name)")
        let files = XCUIApplication(bundleIdentifier: "com.apple.DocumentsApp")
        files.launch()
        dismissWelcome(in: files)
        let browse = files.buttons.matching(identifier: "Browse").firstMatch
        if browse.waitForExistence(timeout: 5), browse.isHittable {
            browse.tap()
            pause(0.5)
            if browse.isHittable { browse.tap() }
        }
        let onPhone = files.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "On My iPhone")).firstMatch
        XCTAssertTrue(onPhone.waitForExistence(timeout: 10), "Files has no On My iPhone: \(files.debugDescription)")
        onPhone.tap()
        let file = files.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", (name as NSString).deletingPathExtension)).firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 20), "the file isn't in On My iPhone: \(files.debugDescription)")
        file.press(forDuration: 1.2)
        let share = files.buttons["Share"]
        XCTAssertTrue(share.waitForExistence(timeout: 10), "no Share in the file's menu: \(files.debugDescription)")
        share.tap()
        pause(2)
        shareToHermit(from: files)
        return files
    }

    /// A PDF from Files' On My iPhone into the inbox, through the extension.
    func testShareAFileFromFiles() {
        let files = shareFromFiles("trip-plan.pdf")
        pick("share-target-bible", in: files)
        let save = element("bible-share-save", in: files)
        XCTAssertTrue(save.waitForExistence(timeout: 20), "the extension didn't open: \(files.debugDescription)")
        XCTAssertTrue(text(containing: "trip-plan.pdf", in: files).exists, "the file isn't listed")
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline, !save.isEnabled { pause(0.5) }
        pause(0.5)
        capture("07-share-file-ready")
        save.tap()
        let said = savedInExtension(of: files, shot: "08-share-file-saved")
        XCTAssertTrue(said.contains("trip-plan"), "it said: \(said)")
        step("bible-landed trip-plan")
    }

    /// A photo from Photos to the seeded chat, with a few words: one
    /// message with the photo attached.
    func testShareAPhotoToAChat() {
        let photos = shareFromPhotos()
        pick("share-target:proofbiblechat", in: photos)
        let field = element("chat-share-field", in: photos)
        XCTAssertTrue(field.waitForExistence(timeout: 20), "the send screen didn't open: \(photos.debugDescription)")
        XCTAssertTrue(element("chat-share-destination", in: photos).label.contains(Self.chat), "it sends to \(element("chat-share-destination", in: photos).label)")
        XCTAssertEqual(element("chat-share-item", in: photos).exists, true, "the photo isn't listed")
        field.typeText("Look at this logo")
        pause(0.5)
        capture("06a-share-photo-to-chat-ready")
        element("chat-share-save", in: photos).tap()
        let said = savedInExtension(of: photos, shot: "06b-share-photo-to-chat-sent", screen: "chat-share")
        XCTAssertTrue(said.contains("Sent"), "it said: \(said)")
        step("chat-landed Look at this logo")
        pause(2)
        XCTAssertFalse(element("chat-share", in: photos).exists, "the extension didn't close once sent")
    }

    /// A PDF from Files as the first message of a new task.
    func testShareAFileToANewTask() {
        let files = shareFromFiles("visa-form.pdf")
        pick("share-target-new-task", in: files)
        let field = element("chat-share-field", in: files)
        XCTAssertTrue(field.waitForExistence(timeout: 20), "the send screen didn't open: \(files.debugDescription)")
        XCTAssertTrue(text(containing: "visa-form.pdf", in: files).exists, "the file isn't listed")
        field.typeText("Fill this in for me")
        pause(0.5)
        capture("08a-share-file-to-new-task-ready")
        element("chat-share-save", in: files).tap()
        let said = savedInExtension(of: files, shot: "08b-share-file-to-new-task-sent", screen: "chat-share")
        XCTAssertTrue(said.contains("Sent"), "it said: \(said)")
        step("task-landed Fill this in for me")
    }

    // MARK: In the app

    /// Settings › Bible › + › Add File: a file from On My iPhone.
    func testAddFile() {
        step("files-put budget-notes.txt")
        app.launch()
        home()
        element("account-switcher").tap()
        let settings = element("row:space:Settings")
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        let bible = element("settings:bible")
        XCTAssertTrue(bible.waitForExistence(timeout: 20), "no Bible row")
        bible.tap()
        let add = element("bible-add")
        XCTAssertTrue(add.waitForExistence(timeout: 20))
        add.tap()
        let addFile = app.buttons["Add File"]
        XCTAssertTrue(addFile.waitForExistence(timeout: 5), "no Add File in the add menu")
        addFile.tap()
        pause(2)
        // The picker is the system's: On My iPhone, then the file.
        let browse = app.buttons.matching(identifier: "Browse").firstMatch
        if browse.waitForExistence(timeout: 5), browse.isHittable { browse.tap() }
        let onPhone = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "On My iPhone")).firstMatch
        if onPhone.waitForExistence(timeout: 10) { onPhone.tap() }
        let file = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "budget-notes")).firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 20), "the picker doesn't show the file: \(app.debugDescription)")
        capture("09-add-file-picker")
        file.tap()
        pause(0.5)
        for name in ["Open", "Done"] where app.buttons[name].exists && app.buttons[name].isHittable {
            app.buttons[name].tap()
            break
        }
        let toast = element("confirmation-toast-text")
        XCTAssertTrue(toast.waitForExistence(timeout: 30), "the page said nothing once saved")
        XCTAssertTrue(toast.label.contains("budget-notes"), "it said: \(toast.label)")
        capture("10-add-file-saved")
        step("bible-landed budget-notes")
    }

    /// A picture sent in the chat, opened, shared: Save to Bible, and the
    /// viewer says so.
    func testSaveAPictureFromTheViewer() {
        step("chat-attach whiteboard-photo.png")
        app.launch()
        home()
        openChat()
        let picture = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@ OR label CONTAINS %@", "media", "whiteboard-photo")).allElementsBoundByIndex
            .filter { $0.isHittable }.max { $0.frame.minY < $1.frame.minY }
        guard let picture else { return XCTFail("the picture isn't in the chat: \(app.debugDescription)") }
        picture.tap()
        let share = element("picture-share")
        XCTAssertTrue(share.waitForExistence(timeout: 30), "the viewer has no share button")
        let ready = Date().addingTimeInterval(20)
        while Date() < ready, !share.isHittable { pause(0.3) }
        share.tap()
        let save = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Save to Bible")).firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 20), "no Save to Bible in the viewer's share sheet: \(app.debugDescription)")
        capture("11-viewer-share-sheet")
        save.tap()
        let toast = element("confirmation-toast-text")
        XCTAssertTrue(toast.waitForExistence(timeout: 30), "the viewer said nothing: \(app.debugDescription)")
        XCTAssertTrue(toast.label.contains("whiteboard-photo"), "it said: \(toast.label)")
        capture("12-viewer-saved-toast")
        step("bible-landed whiteboard-photo")
    }

    /// A file sent in the chat opens in Quick Look under the app's bar;
    /// its share sheet has Save to Bible.
    func testSaveAFileFromQuickLook() {
        step("chat-attach packing-list.pdf")
        app.launch()
        home()
        openChat()
        let file = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "packing-list.pdf")).allElementsBoundByIndex
            .filter { $0.isHittable }.max { $0.frame.minY < $1.frame.minY }
        guard let file else { return XCTFail("the file isn't in the chat: \(app.debugDescription)") }
        file.tap()
        let share = element("file-preview-share")
        XCTAssertTrue(share.waitForExistence(timeout: 30), "Quick Look has no share button: \(app.debugDescription)")
        pause(1.5)
        capture("13-quick-look")
        share.tap()
        let save = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Save to Bible")).firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 20), "no Save to Bible in Quick Look's share sheet: \(app.debugDescription)")
        capture("14-quick-look-share-sheet")
        save.tap()
        let toast = element("confirmation-toast-text")
        XCTAssertTrue(toast.waitForExistence(timeout: 30), "Quick Look said nothing: \(app.debugDescription)")
        capture("15-quick-look-saved-toast")
        step("bible-landed packing-list")
        element("file-preview-done").tap()
        pause(1)
    }

    /// A message's menu, Save to Bible, and the chat says where it went.
    func testSaveAMessageShowsWhereItWent() {
        app.launch()
        home()
        openChat()
        XCTAssertTrue(text(containing: Self.replyEnd).waitForExistence(timeout: 30), "the chat's answer isn't shown")
        pause(1.5)
        let answers = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", Self.replyStart)).allElementsBoundByIndex
        guard let answer = answers.filter({ $0.isHittable }).max(by: { $0.frame.minY < $1.frame.minY }) else {
            return XCTFail("no answer on screen")
        }
        answer.press(forDuration: 1.0)
        let save = app.buttons["Save to Bible"]
        XCTAssertTrue(save.waitForExistence(timeout: 10), "no Save to Bible in the message's menu")
        save.tap()
        let toast = element("confirmation-toast-text")
        XCTAssertTrue(toast.waitForExistence(timeout: 30), "the chat said nothing once saved")
        XCTAssertTrue(toast.label.contains("plan-the-bible-proof"), "it said: \(toast.label)")
        capture("16-message-saved-toast")
        step("bible-landed plan-the-bible-proof")
    }

    /// With the Bible disconnected on the computer: a message's save says
    /// why in the computer's own words, and the share extension says the
    /// Bible is set up on the computer.
    func testAFailedSaveSaysWhy() {
        step("bible-disconnect")
        app.launch()
        home()
        openChat()
        XCTAssertTrue(text(containing: Self.replyEnd).waitForExistence(timeout: 30), "the chat's answer isn't shown")
        pause(1.5)
        let answers = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", Self.replyStart)).allElementsBoundByIndex
        guard let answer = answers.filter({ $0.isHittable }).max(by: { $0.frame.minY < $1.frame.minY }) else {
            step("bible-reconnect")
            return XCTFail("no answer on screen")
        }
        answer.press(forDuration: 1.0)
        let save = app.buttons["Save to Bible"]
        XCTAssertTrue(save.waitForExistence(timeout: 10), "no Save to Bible in the message's menu")
        save.tap()
        let warning = element("warning-toast-text")
        XCTAssertTrue(warning.waitForExistence(timeout: 30), "a refused save said nothing")
        print("HERMIT_NOTE the refusal said: \(warning.label)")
        XCTAssertTrue(warning.label.contains("No Bible is connected"), "not the computer's words: \(warning.label)")
        capture("19-message-refused-toast")

        let photos = shareFromPhotos()
        pick("share-target-bible", in: photos)
        let message = element("bible-share-message", in: photos)
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline, !(message.exists && message.label.contains("No Bible yet")) { pause(0.3) }
        print("HERMIT_NOTE the extension said: \(message.exists ? message.label : "nothing")")
        XCTAssertTrue(message.exists && message.label.contains("No Bible yet"))
        capture("20-share-no-bible")
        // Back to the picker, in the extension's bar (named by its title).
        photos.navigationBars["Save to Bible"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(element("share-cancel", in: photos).waitForExistence(timeout: 5), "back didn't reach the picker")
        element("share-cancel", in: photos).tap()
        step("bible-reconnect")
    }

    // MARK: Markdown quotes

    /// A quote in a reply and in a Bible note reads as a quote, not as
    /// `>` and its words.
    func testQuotesReadAsQuotes() {
        step("chat-quote")
        app.launch()
        home()
        openChat()
        let reply = text(containing: "Take the train")
        XCTAssertTrue(reply.waitForExistence(timeout: 60), "the quoting reply never came")
        let done = Date().addingTimeInterval(60)
        while Date() < done, !text(containing: Self.replyEnd).exists { pause(0.5) }
        pause(2)
        capture("21-quote-in-a-reply")
        back()
        element("account-switcher").tap()
        let settings = element("row:space:Settings")
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        let bible = element("settings:bible")
        XCTAssertTrue(bible.waitForExistence(timeout: 20))
        bible.tap()
        let notes = element("settings:bible-entry-notes")
        XCTAssertTrue(notes.waitForExistence(timeout: 20))
        notes.tap()
        let note = element("settings:bible-entry-notes/phone-proof.md")
        XCTAssertTrue(note.waitForExistence(timeout: 20))
        note.tap()
        XCTAssertTrue(text(containing: "nothing else to keep").waitForExistence(timeout: 20), "the note wasn't read")
        app.swipeUp()
        pause(1.5)
        capture("22-quote-in-a-bible-note")
    }

    // MARK: Following a reply

    /// In a conversation with messages in it, a long reply is followed to
    /// its end: its last words come into view above the composer with
    /// nothing tapped, and Jump to latest never shows.
    func testAReplyIsFollowedToItsEnd() {
        app.launch()
        home()
        openChat()
        XCTAssertTrue(text(containing: Self.replyEnd).waitForExistence(timeout: 30), "the chat has no messages yet")
        let composer = element("composer")
        composer.tap()
        let tag = "follow \(UUID().uuidString.prefix(6).lowercased())"
        // The model quotes the message: a long one makes a long reply.
        let long = (1...6).map { "Line \($0) of a long message, so the answer runs well past two lines of the screen." }.joined(separator: " ")
        composer.typeText("\(tag). \(long)")
        app.buttons["Send"].tap()
        let answer = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", tag, Self.replyStart)).firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 60), "no answer began")
        let jump = element("jump-latest")
        var jumpShown = false
        var shot = false
        let deadline = Date().addingTimeInterval(120)
        while Date() < deadline, !answer.label.contains(Self.replyEnd) {
            if jump.exists, jump.isHittable { jumpShown = true }
            if !shot, answer.label.count > 400 {
                capture("17-follow-mid-reply")
                shot = true
            }
            pause(0.4)
        }
        XCTAssertTrue(answer.label.contains(Self.replyEnd), "the answer never finished")
        pause(1.5)
        if jump.exists, jump.isHittable { jumpShown = true }
        capture("18-follow-reply-finished")
        let composerTop = composer.frame.minY
        print("HERMIT_NOTE the answer's foot is at \(answer.frame.maxY), the composer's top at \(composerTop); Jump to latest shown: \(jumpShown)")
        XCTAssertFalse(jumpShown, "the chat stopped following the reply: Jump to latest showed")
        XCTAssertLessThanOrEqual(answer.frame.maxY, composerTop + 1, "the reply's end is under the composer")
    }
}
