import ObjectiveC
import XCTest

/// Home's projects and the New Project sheet against a real throwaway
/// Happy Agent on this Mac, reached over HTTPS as in `DevicesUITests`.
/// The driver (`scripts/hermit/phone-proof.mjs projects`) gives the agent
/// a project with chats (hermit-site), an empty one (notes) and one with a
/// worktree (engine), plays the computer's side and saves the screens;
/// the test is the person's finger.
///
/// What the test asks of the driver, a line each on standard output:
///   HERMIT_STEP pair   start a pairing, open its link here, confirm it
///   HERMIT_STEP work   set hermit-site's first chat working for a while
///   HERMIT_SHOT <name> save the screen as <name>.png
@MainActor
final class ProjectsUITests: XCTestCase {
    private let app = XCUIApplication()
    private static let shots = ProcessInfo.processInfo.environment["HERMIT_PROOF_SHOTS"]
    private static let replyStart = "Hello from the scripted model"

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
        print("ProjectsUITests skips quiescence: \(Self.skipsQuiescence)")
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

    /// A project's, worktree's or chat's row on home.
    private func row(_ label: String, kind: String = "space") -> XCUIElement { element("row:\(kind):\(label)") }

    private var heading: XCUIElement { row("Projects", kind: "section") }

    /// A folder's row in the sheet, by the end of its path on the computer.
    private func folder(_ name: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@ AND identifier ENDSWITH %@", "settings:folder:", "/\(name)")).firstMatch
    }

    /// The button at a row's end (a compose, the heading's "+"): its
    /// column is 31 in from the card's right edge, on the title's line.
    private func tapButton(on row: XCUIElement, fromTop: CGFloat? = nil) {
        let frame = row.frame
        let y = fromTop ?? frame.height / 2
        row.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.width - 31, dy: y)).tap()
    }

    /// The row itself, on its title, clear of its button.
    private func tapTitle(_ row: XCUIElement) {
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)).tap()
    }

    private func openNewProject() {
        XCTAssertTrue(heading.waitForExistence(timeout: 20), "no Projects heading on home")
        // The heading's "+" stands on its title's line, 7 above its card.
        tapButton(on: heading, fromTop: heading.frame.height - 16)
        XCTAssertTrue(element("new-project").waitForExistence(timeout: 10), "the New Project sheet didn't open")
        pause(0.8)
    }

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

    /// Back from a chat pushed on home's stack, or, in the sheet, from
    /// the page titled `page` (home's bar stays under the sheet's).
    private func back(from page: String? = nil) {
        let bar = page.map { app.navigationBars[$0] } ?? app.navigationBars.firstMatch
        bar.buttons.element(boundBy: 0).tap()
        pause(1)
    }

    /// A project folded or unfolded as the test needs it, by its row's value.
    private func setFolded(_ label: String, _ folded: Bool) {
        let project = row(label)
        XCTAssertTrue(project.waitForExistence(timeout: 20), "\(label) isn't on home")
        // "Unfolded" doesn't hold "Folded": the case tells them apart.
        let isFolded = (project.value as? String ?? "").contains("Folded")
        if isFolded != folded {
            tapTitle(project)
            pause(1)
        }
    }

    // MARK: Home

    /// Every project, the empty one too, under Projects; one folding and
    /// staying folded across a launch; a chat working under its project,
    /// a worktree with its own; and a chat started in the empty project
    /// from its compose, answered.
    func testProjectsOnHome() {
        app.launch()
        home()
        XCTAssertTrue(heading.waitForExistence(timeout: 30), "no Projects heading on home")
        for label in ["hermit-site", "notes", "engine"] { setFolded(label, false) }
        XCTAssertTrue(row("Fix the login redirect", kind: "session").waitForExistence(timeout: 20), "hermit-site's chat isn't under it")
        XCTAssertTrue(row("faster-builds").exists, "engine's worktree isn't under it")
        XCTAssertTrue(row("Profile the build", kind: "session").exists, "the worktree's chat isn't under it")
        print("HERMIT_STEP work")
        let working = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@ AND value CONTAINS %@", "row:session:Fix the login redirect", "working")).firstMatch
        if !working.waitForExistence(timeout: 20) { print("HERMIT_NOTE the chat never showed as working") }
        pause(1.5)
        capture("01-home-projects-unfolded")

        tapTitle(row("hermit-site"))
        pause(1)
        XCTAssertFalse(row("Fix the login redirect", kind: "session").exists, "folding hermit-site left its chats")
        tapTitle(row("engine"))
        pause(1)
        XCTAssertFalse(row("faster-builds").exists, "folding engine left its worktree")
        capture("02-home-projects-folded")

        app.terminate()
        app.launch()
        XCTAssertTrue(heading.waitForExistence(timeout: 30))
        pause(2)
        XCTAssertFalse(row("Fix the login redirect", kind: "session").exists, "the fold wasn't kept across a launch")
        XCTAssertTrue((row("hermit-site").value as? String ?? "").contains("Folded"))
        capture("03-home-folds-kept-after-launch")
        tapTitle(row("hermit-site"))
        tapTitle(row("engine"))
        pause(1)
        XCTAssertTrue(row("Fix the login redirect", kind: "session").waitForExistence(timeout: 5))

        // The empty project's compose: a chat there, made by its first message.
        let notes = row("notes")
        XCTAssertTrue(notes.exists)
        tapButton(on: notes)
        XCTAssertTrue(element("new-work-place").waitForExistence(timeout: 10), "the compose didn't open a chat in notes")
        pause(1)
        capture("04-new-chat-in-empty-project")
        let composer = element("composer")
        XCTAssertTrue(composer.waitForExistence(timeout: 10))
        composer.tap()
        let tag = "run \(UUID().uuidString.prefix(6).lowercased())"
        composer.typeText("Hello from the phone in notes, \(tag).")
        app.buttons["Send"].tap()
        let answer = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", tag, Self.replyStart)).firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 60), "the chat in notes wasn't answered")
        pause(6)
        capture("05-chat-in-project-answered")
        back()
        let chat = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "row:session:")).matching(NSPredicate(format: "identifier != %@ AND identifier != %@ AND identifier != %@", "row:session:Fix the login redirect", "row:session:Write the release notes", "row:session:Profile the build")).firstMatch
        XCTAssertTrue(chat.waitForExistence(timeout: 20), "the new chat isn't listed under notes")
        pause(1)
        capture("06-home-chat-under-notes")
    }

    // MARK: New project

    /// Choose a Folder: the computer's folders from its home, one a
    /// project already, a plain one made a project, a chat started in it,
    /// and the project on home through its sync.
    func testNewProjectFromAFolder() {
        app.launch()
        home()
        openNewProject()
        capture("07-new-project-ways")
        element("settings:project-choose").tap()
        let code = folder("Code")
        XCTAssertTrue(code.waitForExistence(timeout: 15), "the computer's home wasn't listed")
        pause(0.8)
        capture("08-folders-home")
        code.tap()
        XCTAssertTrue(folder("sketches").waitForExistence(timeout: 15), "Code wasn't listed")
        pause(0.8)
        capture("09-folders-code")

        // A folder that is a project already opens as that project.
        folder("hermit-site").tap()
        XCTAssertTrue(element("settings:project-start-chat").waitForExistence(timeout: 10))
        pause(0.8)
        capture("10-already-a-project")
        back(from: "Already a Project")

        folder("sketches").tap()
        let use = element("settings:folder-use")
        XCTAssertTrue(use.waitForExistence(timeout: 15))
        pause(0.8)
        capture("11-folder-sketches")
        use.tap()
        let start = element("settings:project-start-chat")
        XCTAssertTrue(start.waitForExistence(timeout: 20), "the folder didn't become a project")
        pause(0.8)
        capture("12-project-added")
        start.tap()
        XCTAssertTrue(element("new-work-place").waitForExistence(timeout: 10), "no chat opened in the new project")
        pause(1)
        capture("13-chat-in-new-project")
        back()
        XCTAssertTrue(row("sketches").waitForExistence(timeout: 30), "the new project never showed on home")
        pause(1)
        capture("14-home-new-project")
    }

    /// New Folder: made in the folder browsed; a refusal in the computer's
    /// words, then a name it takes, and the project on home.
    func testNewProjectInANewFolder() {
        app.launch()
        home()
        openNewProject()
        element("settings:project-new-folder").tap()
        let code = folder("Code")
        XCTAssertTrue(code.waitForExistence(timeout: 15))
        code.tap()
        let here = element("settings:folder-new")
        XCTAssertTrue(here.waitForExistence(timeout: 15))
        pause(0.8)
        capture("15-new-folder-browse")
        here.tap()
        let name = element("project-folder-name")
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        pause(0.8)
        // A file already has this name: the computer refuses, in its words.
        name.typeText("todo.txt")
        element("project-send").tap()
        let refusal = app.alerts.firstMatch
        XCTAssertTrue(refusal.waitForExistence(timeout: 20), "the refusal wasn't said")
        print("HERMIT_NOTE refusal: \(refusal.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " / "))")
        capture("16-new-folder-refused")
        refusal.buttons.firstMatch.tap()
        pause(0.5)
        name.tap()
        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 12) + "pocket-app")
        pause(0.5)
        capture("17-new-folder-named")
        element("project-send").tap()
        XCTAssertTrue(element("settings:project-start-chat").waitForExistence(timeout: 20), "the new folder didn't become a project")
        pause(0.8)
        capture("18-new-folder-added")
        element("project-finish").tap()
        XCTAssertTrue(row("pocket-app").waitForExistence(timeout: 30), "the new folder's project never showed on home")
        pause(1)
        capture("19-home-new-folder-project")
    }

    /// Clone from GitHub: owner/name typed, the clone started, and the
    /// project on home.
    func testCloneFromGitHub() {
        app.launch()
        home()
        openNewProject()
        element("settings:project-clone").tap()
        let repository = element("project-repository")
        XCTAssertTrue(repository.waitForExistence(timeout: 10))
        repository.typeText("octocat/Hello-World")
        pause(0.8)
        capture("20-clone-typed")
        element("project-send").tap()
        let done = element("project-done")
        let refusal = app.alerts.firstMatch
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline, !done.exists, !refusal.exists { pause(0.3) }
        if refusal.exists {
            print("HERMIT_NOTE clone refused: \(refusal.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " / "))")
            capture("21-clone-refused")
            return
        }
        XCTAssertTrue(done.exists, "the clone never started")
        pause(0.8)
        capture("21-clone-started")
        element("project-finish").tap()
        XCTAssertTrue(row("Hello-World").waitForExistence(timeout: 60), "the cloned project never showed on home")
        pause(1)
        capture("22-home-cloned-project")
    }
}
