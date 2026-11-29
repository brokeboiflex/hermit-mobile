import ObjectiveC
import XCTest

/// The phone against two real throwaway Happy Agents on this Mac, reached
/// the way a person's own are: over HTTPS, through a TLS proxy in front of
/// the first one's loopback listener, with a second one linked to it. The
/// driver (`scripts/hermit/phone-proof.mjs`) starts them, plays the
/// computer's side and saves the screens; the test is the person's finger.
/// Nothing here holds a credential, and the model is a script.
///
/// What the test asks of the driver, a line each on standard output:
///   HERMIT_STEP pair          start a pairing, open its link here, and
///                             confirm it once the phone has
///   HERMIT_STEP linked-stop   stop the linked agent
///   HERMIT_STEP linked-start  start it again
///   HERMIT_SHOT <name>        save the screen as <name>.png
@MainActor
final class DevicesUITests: XCTestCase {
    private let app = XCUIApplication()
    /// The agents as the driver configures them: the linked one's ID,
    /// and what the scripted model answers after quoting what it was sent.
    private static let linked = "workshop"
    private static let replyStart = "Hello from the scripted model"
    private static let replyEnd = "a few words at a time."
    /// Where the driver saves a screen it was asked for; unset without one.
    private static let shots = ProcessInfo.processInfo.environment["HERMIT_PROOF_SHOTS"]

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
        print("DevicesUITests skips quiescence: \(Self.skipsQuiescence)")
    }

    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id] }
    private func pause(_ seconds: TimeInterval) { Thread.sleep(forTimeInterval: seconds) }

    private var anyRow: XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "row:")).firstMatch
    }

    private func text(containing words: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
    }

    /// The screen, kept with the test's results and, with a driver, saved by it.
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

    /// Pairs when this simulator has no computer yet, through the emoji
    /// check on both sides, then waits for the computer's home.
    private func home(capturing: Bool = false) {
        if anyRow.waitForExistence(timeout: 8) { return }
        print("HERMIT_STEP pair")
        let match = app.buttons["Emoji match"]
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let deadline = Date().addingTimeInterval(120)
        while Date() < deadline, !match.exists {
            // A fresh simulator asks before it opens the link.
            for alert in [app.alerts.firstMatch, springboard.alerts.firstMatch] where alert.buttons["Open"].exists {
                alert.buttons["Open"].tap()
            }
            _ = match.waitForExistence(timeout: 1)
        }
        XCTAssertTrue(match.exists, "pairing never showed its emoji")
        pause(1)
        if capturing { capture("01-pairing-emoji") }
        match.tap()
        XCTAssertTrue(text(containing: "Confirm the same emoji on your computer").waitForExistence(timeout: 10), "the phone isn't waiting for the computer")
        if capturing { capture("02-pairing-waiting-for-computer") }
        XCTAssertTrue(anyRow.waitForExistence(timeout: 90), "pairing didn't land on the computer's home")
    }

    /// Pairing with the emoji check, the home list read from the
    /// computer, a conversation opened, a message sent and the scripted
    /// answer streaming in.
    func testPairingHomeAndChat() {
        app.launch()
        home(capturing: true)
        XCTAssertTrue(element("account-switcher").waitForExistence(timeout: 10))
        pause(1.5)
        capture("03-home")

        anyRow.tap()
        let composer = element("composer")
        XCTAssertTrue(composer.waitForExistence(timeout: 15), "the conversation didn't open")
        composer.tap()
        // The conversation keeps every earlier run's exchange, and the
        // model's words are the same each time: this run's message carries
        // a tag, the model quotes it, and only the answer quoting it counts.
        let tag = "run \(UUID().uuidString.prefix(6).lowercased())"
        composer.typeText("Hello from the phone, \(tag).")
        app.buttons["Send"].tap()
        let answer = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", tag, Self.replyStart)).firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 60), "no answer to this run's message began")
        let begun = answer.label
        XCTAssertFalse(begun.contains(Self.replyEnd), "the answer came whole, not as it was written: \(begun)")
        capture("04-chat-reply-streaming")
        XCTAssertTrue(waitFor(answer, saying: Self.replyEnd, 60), "the answer never finished: \(answer.label)")
        XCTAssertGreaterThan(answer.label.count, begun.count, "the answer didn't grow as it was written")
        print("HERMIT_NOTE answer began as \(begun.count) characters and finished as \(answer.label.count)")
        XCTAssertFalse(text(containing: "Not sent").exists)
        pause(1.5)
        // The screen as the answer left it. The chat is meant to follow
        // what grows at its end (`SendFollow`); in a conversation that
        // already had messages it has been seen to stop here, the rest of
        // the answer under the composer and Jump to latest showing. That
        // is said, not asserted: this test proves the path to the
        // computer, and the chat's scrolling has its own tests.
        let jump = element("jump-latest")
        let stopped = jump.exists && jump.isHittable
        // Not showing says only that the answer's end is in view: in a
        // conversation that was empty the whole exchange fits, and there
        // was nothing to follow.
        print("HERMIT_NOTE \(stopped ? "the transcript stopped following the answer: Jump to latest is showing" : "the answer's end is in view: Jump to latest is not showing")")
        capture("05-chat-reply-finished")
        if stopped {
            jump.tap()
            pause(1.5)
        }
        capture("06-chat-reply-complete")
    }

    /// Settings › Devices: the connected computer and the linked one;
    /// the linked one offline when its agent stops, with nothing tapped;
    /// Wake's progress and what came of it; and online again only when
    /// its link is back.
    func testDevices() {
        // In a Debug build a write waits this long first: Wake's progress shows.
        app.launchEnvironment["HAPPY_SLOW_WRITES"] = "2"
        app.launch()
        home()
        element("account-switcher").tap()
        let settings = element("row:space:Settings")
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        let devices = element("settings:devices")
        XCTAssertTrue(devices.waitForExistence(timeout: 20), "no Devices row for a computer that keeps the computers linked with it")
        devices.tap()

        let linked = element("settings:device-\(Self.linked)")
        let wake = element("settings:device-\(Self.linked)-wake")
        XCTAssertTrue(linked.waitForExistence(timeout: 20), "the linked computer isn't listed")
        XCTAssertTrue(waitFor(linked, saying: "Online", 40), "the linked computer isn't online: \(linked.label)")
        XCTAssertFalse(wake.exists, "Wake on a computer that is online")
        XCTAssertTrue(element("settings:device-\(Self.linked)-processor").exists, "the linked computer doesn't say what it offers")
        pause(1)
        capture("07-devices-linked-online")

        print("HERMIT_STEP linked-stop")
        XCTAssertTrue(wake.waitForExistence(timeout: 60), "the linked computer didn't go offline on its own")
        XCTAssertTrue(linked.label.contains("Offline"), linked.label)
        pause(1)
        capture("08-devices-linked-offline")

        wake.tap()
        XCTAssertTrue(app.staticTexts["Sending a wake signal…"].waitForExistence(timeout: 5), "Wake showed no progress")
        capture("09-devices-waking")
        let sent = text(containing: "Wake signal sent"), unsent = text(containing: "No wake signal was sent")
        let deadline = Date().addingTimeInterval(40)
        while Date() < deadline, !sent.exists, !unsent.exists { pause(0.2) }
        XCTAssertTrue(sent.exists || unsent.exists, "the wake never said how it ended")
        print("HERMIT_NOTE wake: \((sent.exists ? sent : unsent).label)")
        XCTAssertTrue(linked.label.contains("Offline"), "a wake signal is not a computer online: \(linked.label)")
        pause(0.5)
        capture("10-devices-wake-result")

        print("HERMIT_STEP linked-start")
        XCTAssertTrue(waitFor(linked, saying: "Online", 90), "the linked computer didn't come back online on its own")
        XCTAssertFalse(wake.exists)
        pause(1)
        capture("11-devices-linked-online-again")
    }

    private func waitFor(_ element: XCUIElement, saying words: String, _ seconds: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if element.exists, element.label.contains(words) { return true }
            pause(0.3)
        }
        return false
    }
}
