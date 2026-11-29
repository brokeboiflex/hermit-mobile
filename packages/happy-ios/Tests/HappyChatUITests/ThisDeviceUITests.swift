import XCTest

/// The agent on this device, end to end in the app's own screens
/// (`-screen thisDevice`, `ThisDeviceHarness`: the app's coordinator and
/// the real `PhoneAgent`, with the Keychain kept in memory): its entry, its
/// settings, and a chat whose answer streams and uses a tool.
///
/// No model is involved. The run needs a scripted stand-in for Anthropic's
/// API listening on the Mac's loopback, whose address and a folder for the
/// run's evidence come from the environment; without them the test is
/// skipped:
///
///     TEST_RUNNER_THIS_DEVICE_ADDRESS=http://127.0.0.1:8765 \
///     TEST_RUNNER_THIS_DEVICE_EVIDENCE=/tmp/this-device \
///     xcodebuild test -scheme HappyChatUI -only-testing:HappyChatUITests/ThisDeviceUITests …
///
/// At each step it writes `at-<step>` (the screen's element tree) into the
/// evidence folder and waits up to five seconds for `ok-<step>` to appear
/// there, so whoever runs it can take a picture of the simulator
/// (`xcrun simctl io <udid> screenshot`) before the screen changes. A
/// picture is attached to the test result either way.
@MainActor
final class ThisDeviceUITests: XCTestCase {
    private let app = XCUIApplication()
    private var evidence: URL?

    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id] }

    private func step(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        guard let evidence else { return }
        try? app.debugDescription.write(to: evidence.appendingPathComponent("at-\(name)"), atomically: true, encoding: .utf8)
        let done = evidence.appendingPathComponent("ok-\(name)").path
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline, !FileManager.default.fileExists(atPath: done) { Thread.sleep(forTimeInterval: 0.1) }
    }

    private func tap(_ element: XCUIElement, _ what: String, timeout: TimeInterval = 15, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: timeout), "no \(what)", file: file, line: line)
        element.tap()
    }

    /// The first of `candidates` (identifiers, then labels) that is on screen.
    private func first(_ candidates: [String], timeout: TimeInterval = 10) -> XCUIElement? {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            for candidate in candidates {
                let byIdentifier = element(candidate)
                if byIdentifier.exists { return byIdentifier }
                let byLabel = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", candidate)).firstMatch
                if byLabel.exists { return byLabel }
            }
            Thread.sleep(forTimeInterval: 0.2)
        } while Date() < deadline
        return nil
    }

    private func require(_ candidates: [String], _ what: String, timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line) throws -> XCUIElement {
        if let found = first(candidates, timeout: timeout) { return found }
        step("missing-\(what.replacingOccurrences(of: " ", with: "-"))")
        XCTFail("no \(what)", file: file, line: line)
        throw Missing(what: what)
    }

    private struct Missing: Error {
        var what: String
    }

    /// Types into the alert on screen and confirms it.
    private func answerAlert(_ text: String, secure: Bool, file: StaticString = #filePath, line: UInt = #line) {
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10), "no alert", file: file, line: line)
        let field = secure ? alert.secureTextFields.firstMatch : alert.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "no field in the alert", file: file, line: line)
        field.tap()
        field.typeText(text)
        alert.buttons["Save"].tap()
    }

    func testAChatWithTheAgentOnThisDevice() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let address = environment["THIS_DEVICE_ADDRESS"], let folder = environment["THIS_DEVICE_EVIDENCE"] else {
            throw XCTSkip("Needs a scripted model server: set TEST_RUNNER_THIS_DEVICE_ADDRESS and TEST_RUNNER_THIS_DEVICE_EVIDENCE.")
        }
        evidence = URL(fileURLWithPath: folder, isDirectory: true)
        continueAfterFailure = false
        app.launchEnvironment["HAPPY_PHONE_AGENT_LOG"] = folder + "/requests.log"
        app.launchArguments = ["-screen", "thisDevice", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        // Its entry: the first screen's Start, then ⋯ on the next.
        tap(app.buttons["start-button"], "Start")
        tap(app.buttons["install-desktop-more"], "⋯")
        let use = app.buttons["Use This iPhone"]
        XCTAssertTrue(use.waitForExistence(timeout: 5), "no Use This iPhone among the ways in")
        step("01-entry")
        use.tap()

        // Home is the agent's own, named as the device; it is one of the accounts from here on.
        XCTAssertTrue(element("account-switcher").waitForExistence(timeout: 20), "home didn't open")
        XCTAssertEqual(element("account-switcher").value as? String, "This iPhone")
        // Its face in the bar opens the drawer; its name there opens the accounts' menu.
        Thread.sleep(forTimeInterval: 1)
        app.buttons["account-switcher"].firstMatch.tap()
        let settings = try require(["Settings", "drawer-foot"], "the drawer's Settings")
        Thread.sleep(forTimeInterval: 1)
        let face = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@", "account-switcher", "Account")).firstMatch
        face.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        if first(["Add", "account-add"], timeout: 5) != nil {
            XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "This iPhone")).firstMatch.exists, "This iPhone isn't among the accounts")
            step("02-this-iphone-among-accounts")
            // Out of the menu, back to the drawer.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.92)).tap()
        } else {
            step("02-drawer")
        }
        Thread.sleep(forTimeInterval: 1)

        // Its settings: Settings, then Model Service.
        if !settings.isHittable { app.buttons["account-switcher"].firstMatch.tap() }
        settings.tap()
        let service = try require(["settings:this-device-service"], "Model Service row", timeout: 15)
        step("03-settings")
        service.tap()
        XCTAssertTrue(element("this-device-settings").waitForExistence(timeout: 10), "Model Service didn't open")
        // Where requests go, then the key, typed into a secure field.
        try require(["settings:address-anthropic"], "Address row").tap()
        answerAlert(address, secure: false)
        try require(["settings:key-anthropic"], "API Key row").tap()
        answerAlert("sk-not-a-real-key-e2e", secure: true)
        // The service's own list is read, and its first model is what chats start on.
        let listed = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Fake Claude Large")).firstMatch
        if !listed.waitForExistence(timeout: 15) { step("missing-model-list") }
        XCTAssertTrue(listed.exists, "the model list was not read from the service")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Saved")).firstMatch.exists, "the key isn't shown as saved")
        XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "sk-not-a-real-key", "sk-not-a-real-key")).firstMatch.exists, "the key is on screen")
        step("04-model-service")

        // Back home, and a new chat.
        for _ in 0..<2 { try require(["glass-back", "BackButton", "Back"], "Back").tap() }
        try require(["compose"], "compose", timeout: 15).tap()
        let composer = try require(["composer", "composer-editor"], "the composer", timeout: 15)
        composer.tap()
        composer.typeText("Write a note that says hello")
        // The chat starts on the model the service listed, not on a default from before it was set up.
        let model = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Fake Claude Large")).firstMatch
        if !model.waitForExistence(timeout: 10) { step("missing-chosen-model") }
        XCTAssertTrue(model.exists, "the composer isn't on the model set in Model Service")
        step("05-composed")
        try require(["Send", "composer-send", "send"], "Send").tap()

        // The answer streams; its tool call shows; the turn ends.
        let streaming = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "write that note", "write that note")).firstMatch
        if !streaming.waitForExistence(timeout: 30) { step("missing-first-words") }
        XCTAssertTrue(streaming.exists, "the answer's first words never showed")
        step("06-streaming")
        let done = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "hand a bigger job", "hand a bigger job")).firstMatch
        if !done.waitForExistence(timeout: 45) { step("missing-final-answer") }
        XCTAssertTrue(done.exists, "the answer after the tool never finished")
        step("07-answered")

        // The turn's tool call, as the transcript keeps it: under its traces, then on its own screen.
        let traces = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "View traces")).firstMatch
        if !traces.waitForExistence(timeout: 10) { step("missing-traces") }
        traces.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.5)).tap()
        let call = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "Added hello.md")).firstMatch
        if !call.waitForExistence(timeout: 10) { step("missing-tool-row") }
        XCTAssertTrue(call.exists, "the tool call isn't in the transcript")
        step("08-tool-call")
        call.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).tap()
        Thread.sleep(forTimeInterval: 2)
        step("09-tool-result")
    }
}
