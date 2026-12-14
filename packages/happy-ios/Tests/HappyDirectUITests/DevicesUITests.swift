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

    /// Waits for a `.step-answer` file written by `phone-proof.mjs`.
    private func waitStepAnswer(timeout: TimeInterval = 40) -> String? {
        guard let shots = Self.shots else { return "ok" }
        let path = "\(shots)/.step-answer"
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let text = try? String(contentsOfFile: path, encoding: .utf8) {
                try? FileManager.default.removeItem(atPath: path)
                return text
            }
            pause(0.2)
        }
        return nil
    }

    private func setAppearance(_ mode: String) {
        if let shots = Self.shots { try? FileManager.default.removeItem(atPath: "\(shots)/.step-answer") }
        print("HERMIT_STEP appearance \(mode)")
        _ = waitStepAnswer(timeout: 10)
        pause(0.8)
    }

    private func assertRealLink(_ expected: String) {
        if let shots = Self.shots { try? FileManager.default.removeItem(atPath: "\(shots)/.step-answer") }
        print("HERMIT_STEP check-link \(expected)")
        let answer = waitStepAnswer(timeout: 45)
        XCTAssertEqual(answer, "ok:\(expected)", "real daemon link mismatch: \(answer ?? "timeout")")
    }

    /// End-to-end device linking and Device Map proof against real Happy Agents
    /// (`studio`, `workshop`, and `laptop`):
    ///   1. Pairing a second computer (`laptop`) asks the post-pairing question ("Phone only" / "Phone and my other computers").
    ///   2. Settings › Devices draws the map (both ways for studio↔workshop, unlinked for laptop).
    ///   3. Linking studio & laptop both ways from the map.
    ///   4. Changing studio & laptop to one way from the map.
    ///   5. Queueing a pending change while laptop is stopped, then restarting laptop so the change finishes automatically.
    ///   6. Unlinking studio & laptop from the map.
    func testDeviceLinkingAndMap() {
        app.launch()
        home()

        // 1. Pair second computer ("laptop") while already paired with "studio".
        setAppearance("light")
        print("HERMIT_STEP pair-c")
        let match = app.buttons["Emoji match"]
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let deadline = Date().addingTimeInterval(120)
        while Date() < deadline, !match.exists {
            for alert in [app.alerts.firstMatch, springboard.alerts.firstMatch] where alert.buttons["Open"].exists {
                alert.buttons["Open"].tap()
            }
            _ = match.waitForExistence(timeout: 1)
        }
        XCTAssertTrue(match.exists, "second computer pairing never showed emoji")
        match.tap()

        // Post-pairing question must appear after confirming.
        let prompt = element("device-link-prompt")
        XCTAssertTrue(prompt.waitForExistence(timeout: 90), "post-pairing link question never appeared")
        XCTAssertTrue(element("device-link-phone-only").exists)
        XCTAssertTrue(element("device-link-all-computers").exists)
        pause(0.8)
        capture("12-post-pairing-question-light")
        setAppearance("dark")
        capture("12-post-pairing-question-dark")
        setAppearance("light")

        // Pick "Phone only" so laptop starts unlinked from studio.
        element("device-link-phone-only").tap()
        XCTAssertTrue(anyRow.waitForExistence(timeout: 30))

        // Open Settings and select Studio Mac so Studio's live event stream stays
        // up while Laptop Mac stops and restarts.
        element("account-switcher").tap()
        let settings = element("row:space:Settings")
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        pause(0.4)
        settings.tap()
        let nameLabel = element("settings-name")
        XCTAssertTrue(nameLabel.waitForExistence(timeout: 10))
        if !nameLabel.label.contains("Studio Mac") {
            let studioRow = app.descendants(matching: .any).matching(
                NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "settings:account:", "Studio Mac")
            ).firstMatch
            XCTAssertTrue(studioRow.waitForExistence(timeout: 10), "Studio Mac row missing in Settings")
            studioRow.tap()
        }
        XCTAssertTrue(waitFor(nameLabel, saying: "Studio Mac", 10), "failed to select Studio Mac in Settings (got: \(nameLabel.label))")
        let devices = element("settings:devices")
        XCTAssertTrue(devices.waitForExistence(timeout: 20))
        devices.tap()

        let map = element("device-map")
        XCTAssertTrue(map.waitForExistence(timeout: 15))
        let studioTile = element("device-map-tile:computer:studio")
        let laptopTile = element("device-map-tile:computer:laptop")
        XCTAssertTrue(studioTile.waitForExistence(timeout: 20), "studio tile missing on map")
        XCTAssertTrue(laptopTile.waitForExistence(timeout: 20), "laptop tile missing on map")
        XCTAssertFalse(element("device-map-arrow:laptop:studio").exists, "laptop should start unlinked from studio")
        pause(1)
        capture("13-map-unlinked-light")
        setAppearance("dark")
        capture("13-map-unlinked-dark")
        setAppearance("light")

        // 2. Link studio and laptop BOTH WAYS from the map.
        studioTile.tap()
        pause(0.4)
        laptopTile.tap()
        XCTAssertTrue(element("device-pair-sheet").waitForExistence(timeout: 10), "pair sheet did not open")
        element("settings:pair-option-both").tap()
        XCTAssertTrue(element("pair-sheet-trust").waitForExistence(timeout: 5), "full-trust sentence should show when adding control")
        XCTAssertTrue(waitFor(element("pair-sheet-status"), saying: "Done now", 5))
        pause(0.5)
        capture("14-pair-sheet-both-light")
        element("pair-sheet-apply").tap()

        let pairArrow = element("device-map-arrow:laptop:studio")
        XCTAssertTrue(pairArrow.waitForExistence(timeout: 45), "studio-laptop arrow never appeared after linking")
        assertRealLink("both")
        pause(1)
        capture("15-map-both-ways-light")
        setAppearance("dark")
        capture("15-map-both-ways-dark")
        setAppearance("light")

        // 3. Change direction to ONE WAY (Only Studio Mac uses Laptop Mac).
        pairArrow.tap()
        XCTAssertTrue(element("device-pair-sheet").waitForExistence(timeout: 10))
        let onlyStudio = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Only Studio Mac uses Laptop Mac")).firstMatch
        XCTAssertTrue(onlyStudio.waitForExistence(timeout: 5))
        onlyStudio.tap()
        XCTAssertTrue(waitFor(element("pair-sheet-status"), saying: "Done now", 5))
        element("pair-sheet-apply").tap()
        assertRealLink("studio-to-laptop")
        pause(1)
        capture("16-map-one-way-light")
        setAppearance("dark")
        capture("16-map-one-way-dark")
        setAppearance("light")

        // 4. Stop laptop -> change to Only Laptop Mac uses Studio Mac (needs laptop to change)
        //    -> pending dashed arrow -> restart laptop -> finishes automatically.
        print("HERMIT_STEP stop-c")
        XCTAssertTrue(waitFor(laptopTile, saying: "Seen", 45) || waitFor(laptopTile, saying: "Offline", 5), "laptop never went offline on map")
        pairArrow.tap()
        XCTAssertTrue(element("device-pair-sheet").waitForExistence(timeout: 10))
        let onlyLaptop = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Only Laptop Mac uses Studio Mac")).firstMatch
        XCTAssertTrue(onlyLaptop.waitForExistence(timeout: 5))
        onlyLaptop.tap()
        XCTAssertTrue(waitFor(element("pair-sheet-status"), saying: "Waits for", 10), "expected Waits for offline computer")
        pause(0.5)
        capture("17-pair-sheet-waits-light")
        element("pair-sheet-apply").tap()

        let pendingBanner = element("device-map-pending-banner")
        XCTAssertTrue(pendingBanner.waitForExistence(timeout: 15), "pending banner never appeared")
        pause(1)
        capture("18-map-pending-light")
        setAppearance("dark")
        capture("18-map-pending-dark")
        setAppearance("light")

        // Restart laptop -> pending change finishes automatically without tapping anything.
        print("HERMIT_STEP start-c")
        assertRealLink("laptop-to-studio")
        let clearedDeadline = Date().addingTimeInterval(45)
        while Date() < clearedDeadline, pendingBanner.exists { pause(0.4) }
        XCTAssertFalse(pendingBanner.exists, "pending banner should clear once laptop restarted")
        pause(1)
        capture("19-map-pending-finished-light")

        // 5. Unlink studio and laptop from the map.
        pairArrow.tap()
        XCTAssertTrue(element("device-pair-sheet").waitForExistence(timeout: 10))
        element("settings:pair-option-none").tap()
        XCTAssertTrue(waitFor(element("pair-sheet-status"), saying: "Done now", 5))
        element("pair-sheet-apply").tap()
        assertRealLink("none")
        let unlinkDeadline = Date().addingTimeInterval(30)
        while Date() < unlinkDeadline, pairArrow.exists { pause(0.4) }
        XCTAssertFalse(pairArrow.exists, "arrow should disappear after unlinking")
        pause(1)
        capture("20-map-after-unlink-light")
        setAppearance("dark")
        capture("20-map-after-unlink-dark")
        setAppearance("light")
    }

    /// Pairs a brand-new fresh agent (`nodeId: null`, no `[peer_messaging]` config)
    /// and links it with Studio Mac directly from the Device Map, proving
    /// `.pendingComputer` tiles work in the pair sheet, mint a real `nodeId`, and
    /// migrate cleanly without creating phantom tiles.
    func testFreshAgentLinkedFromMap() {
        setAppearance("light")
        app.launch()
        let anyRow = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "row:")).firstMatch
        XCTAssertTrue(anyRow.waitForExistence(timeout: 30), "home never appeared")

        func assertRealFreshLink(_ expected: String) -> String {
            if let shots = Self.shots { try? FileManager.default.removeItem(atPath: "\(shots)/.step-answer") }
            print("HERMIT_STEP check-fresh-link \(expected)")
            let answer = waitStepAnswer(timeout: 45) ?? "timeout"
            XCTAssertTrue(answer.hasPrefix("ok:\(expected):"), "real fresh agent link check failed: \(answer)")
            return String(answer.dropFirst("ok:\(expected):".count))
        }

        // 1. Pair brand-new agent `d` ("Fresh Mac", nodeId == null).
        print("HERMIT_STEP pair-d")
        let match = app.buttons["Emoji match"]
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let deadline = Date().addingTimeInterval(120)
        while Date() < deadline, !match.exists {
            for alert in [app.alerts.firstMatch, springboard.alerts.firstMatch] where alert.buttons["Open"].exists {
                alert.buttons["Open"].tap()
            }
            _ = match.waitForExistence(timeout: 1)
        }
        XCTAssertTrue(match.exists, "fresh computer pairing never showed emoji")
        match.tap()

        // Post-pairing question appears -> pick "Phone only" so Fresh Mac stays unlinked (nodeId == null).
        let prompt = element("device-link-prompt")
        XCTAssertTrue(prompt.waitForExistence(timeout: 90), "post-pairing link question never appeared for fresh agent")
        element("device-link-phone-only").tap()
        let dismissDeadline = Date().addingTimeInterval(15)
        while Date() < dismissDeadline, prompt.exists { pause(0.2) }
        pause(0.5)
        XCTAssertTrue(anyRow.waitForExistence(timeout: 30))

        // Open Settings › Studio Mac › Devices.
        let switcher = element("account-switcher")
        XCTAssertTrue(switcher.waitForExistence(timeout: 10))
        switcher.tap()
        let settings = element("row:space:Settings")
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        pause(0.4)
        settings.tap()
        let nameLabel = element("settings-name")
        XCTAssertTrue(nameLabel.waitForExistence(timeout: 10))
        if !nameLabel.label.contains("Studio Mac") {
            let studioRow = app.descendants(matching: .any).matching(
                NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "settings:account:", "Studio Mac")
            ).firstMatch
            XCTAssertTrue(studioRow.waitForExistence(timeout: 10), "Studio Mac row missing in Settings")
            studioRow.tap()
        }
        XCTAssertTrue(waitFor(nameLabel, saying: "Studio Mac", 10))
        let devices = element("settings:devices")
        XCTAssertTrue(devices.waitForExistence(timeout: 20))
        devices.tap()

        let map = element("device-map")
        XCTAssertTrue(map.waitForExistence(timeout: 15))
        let studioTile = element("device-map-tile:computer:studio")
        let freshPendingTile = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "device-map-tile:pending:", "Fresh Mac")
        ).firstMatch
        XCTAssertTrue(studioTile.waitForExistence(timeout: 20), "studio tile missing")
        XCTAssertTrue(freshPendingTile.waitForExistence(timeout: 20), "fresh unkeyed computer tile (.pendingComputer) missing on map")

        // 2. Tap Fresh Mac (.pendingComputer) then Studio Mac -> link Both ways from the map!
        freshPendingTile.tap()
        pause(0.4)
        studioTile.tap()
        XCTAssertTrue(element("device-pair-sheet").waitForExistence(timeout: 10), "pair sheet did not open for fresh daemon")
        element("settings:pair-option-both").tap()
        XCTAssertTrue(element("pair-sheet-trust").waitForExistence(timeout: 5), "full-trust warning missing for fresh daemon")
        XCTAssertTrue(waitFor(element("pair-sheet-status"), saying: "Done now", 5))
        element("pair-sheet-apply").tap()

        // 3. Verify the real fresh daemon minted its nodeId and linked both ways with Studio Mac.
        let mintedId = assertRealFreshLink("both")
        XCTAssertFalse(mintedId.isEmpty, "fresh daemon should have minted a real nodeId")

        // Tile should migrate from pending: to computer:<mintedId>, with no phantom tile left behind.
        let freshKeyedTile = element("device-map-tile:computer:\(mintedId)")
        XCTAssertTrue(freshKeyedTile.waitForExistence(timeout: 30), "fresh tile never migrated to minted nodeId \(mintedId)")
        let phantomTile = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "device-map-tile:computer:pending:")
        ).firstMatch
        XCTAssertFalse(phantomTile.exists, "phantom .computer(pending:...) tile appeared")
        capture("21-fresh-agent-linked-light")
    }

    /// Captures simulator screenshots of every required map state from the design
    /// doc ("States the map must draw") in both light and dark appearance for visual review.
    func testDeviceMapStatesGallery() {
        let fixtures = [
            "loading",
            "onlyThisDevice",
            "cantLink",
            "unreachable",
            "unavailable",
            "bothWays",
            "oneWay",
            "notLinkedStrip",
            "pending",
            "outOfReach",
            "failed",
            "multiDevice",
        ]
        for name in fixtures {
            app.launchEnvironment["HAPPY_DEVICE_MAP_FIXTURE"] = name
            setAppearance("light")
            app.launch()
            XCTAssertTrue(element("devices-fixture:\(name)").waitForExistence(timeout: 15), "fixture \(name) failed to load")
            pause(0.5)
            capture("state-\(name)-light")
            setAppearance("dark")
            capture("state-\(name)-dark")
            app.terminate()
        }
        setAppearance("light")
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
