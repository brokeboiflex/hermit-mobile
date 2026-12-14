import Foundation
@testable import HappyCore
import HappyWire
import XCTest

private actor WallpaperSettingsDaemon: AgentTransport {
    struct SentPut: Equatable, Sendable {
        var path: String
        var value: JSONValue?
        var updatedAt: Double?
        var mutationId: String?
    }

    var bootstrapSettings: [UserSetting] = []
    var putHandler: (@Sendable (SentPut) -> UserSetting)?
    private(set) var puts: [SentPut] = []
    private var continuations: [AsyncThrowingStream<Data, Error>.Continuation] = []

    func configure(bootstrap: [UserSetting], onPut: (@Sendable (SentPut) -> UserSetting)? = nil) {
        bootstrapSettings = bootstrap
        putHandler = onPut
    }

    func request(method: String, path: String, credential: String, body: Data?, headers: [String: String]) async throws -> HTTP1Response {
        func ok(_ json: JSONValue) throws -> HTTP1Response {
            HTTP1Response(status: 200, body: try JSONEncoder().encode(json))
        }
        switch (method, path) {
        case ("GET", "/v0/bootstrap/desktop"):
            let settingsData = try JSONEncoder().encode(bootstrapSettings)
            let settingsJSON = try JSONDecoder().decode(JSONValue.self, from: settingsData)
            return try ok(.object([
                "cursor": .string("c1"),
                "profile": .object(["userId": .null]),
                "projects": .array([]),
                "workspaces": .array([]),
                "userSettings": settingsJSON,
            ]))
        case ("PUT", let p) where p.hasPrefix("/v0/user-settings/"):
            let decoded = body.flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }
            let sent = SentPut(
                path: p,
                value: decoded?["value"],
                updatedAt: decoded?["updatedAt"]?.numberValue,
                mutationId: decoded?["mutationId"]?.stringValue
            )
            puts.append(sent)
            let authoritative: UserSetting
            if let handler = putHandler {
                authoritative = handler(sent)
            } else {
                let key = p.replacingOccurrences(of: "/v0/user-settings/", with: "").removingPercentEncoding ?? p
                authoritative = UserSetting(key: key, value: sent.value ?? .null, updatedAt: sent.updatedAt, version: "v\(puts.count + 1)")
            }
            bootstrapSettings = bootstrapSettings.filter { $0.key != authoritative.key } + [authoritative]
            let settingData = try JSONEncoder().encode(authoritative)
            let settingJSON = try JSONDecoder().decode(JSONValue.self, from: settingData)
            return try ok(.object(["setting": settingJSON]))
        default:
            return HTTP1Response(status: 404, body: Data(#"{"error":"not found"}"#.utf8))
        }
    }

    func stream(path: String, credential: String, headers: [String: String]) async throws -> HTTP1Stream {
        let (body, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
        continuations.append(continuation)
        continuation.yield(Data("event: hello\ndata: {\"cursor\":\"c1\",\"resumed\":false,\"gap\":false,\"daemonId\":\"d1\"}\n\n".utf8))
        return HTTP1Stream(status: 200, body: body)
    }
    func reset() async {}
    func close() async {
        continuations.forEach { $0.finish() }
        continuations.removeAll()
    }
}

final class ChatWallpaperTests: XCTestCase {
    // MARK: Rule 5 & 6 — Value format and strict image validation

    func testSettingKeyAndValueFormatMatchDesktop() {
        XCTAssertEqual(DesktopSettingKeys.chatWallpaper, "happy-desktop.appearance.chatWallpaper")
        XCTAssertEqual(ChatWallpaperChoice.maxImageLength, 60_000)

        let pattern = ChatWallpaperChoice(wallpaper: .braces, image: "data:image/jpeg;base64,AAA", chosenAt: 1_700_000_000_000)
        XCTAssertNotNil(pattern)
        XCTAssertNil(pattern?.image, "non-custom wallpaper carries no image")
        XCTAssertEqual(pattern?.value, .object([
            "wallpaper": .string("braces"),
            "chosenAt": .number(1_700_000_000_000),
        ]))
        XCTAssertEqual(ChatWallpaperChoice(value: pattern?.value), pattern)

        for mime in ["jpeg", "png", "webp"] {
            let custom = ChatWallpaperChoice(wallpaper: .custom, image: "data:image/\(mime);base64,/9j/4AAQ=", chosenAt: 1_700_000_000_001)
            XCTAssertNotNil(custom, "should accept \(mime)")
            XCTAssertEqual(ChatWallpaperChoice(value: custom?.value), custom)
        }
    }

    func testRule6RejectsUnsafeOversizedOrMalformedImagesAsUnrecognized() {
        let maxPrefix = "data:image/jpeg;base64,"
        let exactLimit = maxPrefix + String(repeating: "A", count: ChatWallpaperChoice.maxImageLength - maxPrefix.count)
        let overLimit = exactLimit + "A"

        XCTAssertNotNil(ChatWallpaperChoice(wallpaper: .custom, image: exactLimit, chosenAt: 100))
        XCTAssertNil(ChatWallpaperChoice(wallpaper: .custom, image: overLimit, chosenAt: 100))

        let rejected = [
            "data:image/svg+xml;base64,PHN2Zz4=",
            "data:image/gif;base64,R0lGODlh",
            "data:image/jpeg;base64,",
            "data:image/jpeg;base64,AAAA\" ); background:red",
            "data:image/png;base64,AAAA BBBB",
            "data:image/webp;base64,AAAA\nBBBB",
            "https://example.com/a.jpg",
            overLimit,
        ]
        for bad in rejected {
            XCTAssertNil(ChatWallpaperChoice(wallpaper: .custom, image: bad, chosenAt: 1_000), "must reject: \(bad.prefix(40))")
            let remote = ChatWallpaperRemote(value: .object([
                "wallpaper": .string("custom"),
                "image": .string(bad),
                "chosenAt": .number(1_000),
            ]))
            XCTAssertEqual(remote, .unrecognized(chosenAt: 1_000), "must classify as unrecognized: \(bad.prefix(40))")
        }
    }

    // MARK: Rule 7 — Safe-integer timestamps and updatedAt clamping

    func testRule7SafeTimestampsAndBounds() {
        XCTAssertTrue(ChatWallpaperChoice.isValidChosenAt(0))
        XCTAssertTrue(ChatWallpaperChoice.isValidChosenAt(ChatWallpaperChoice.maxChosenAt))
        XCTAssertFalse(ChatWallpaperChoice.isValidChosenAt(ChatWallpaperChoice.maxSafeInteger))
        XCTAssertFalse(ChatWallpaperChoice.isValidChosenAt(1e20))
        XCTAssertFalse(ChatWallpaperChoice.isValidChosenAt(1234.5))
        XCTAssertFalse(ChatWallpaperChoice.isValidChosenAt(-1))
        XCTAssertFalse(ChatWallpaperChoice.isValidChosenAt(.nan))
        XCTAssertFalse(ChatWallpaperChoice.isValidChosenAt(.infinity))

        // Absurd/unsafe timestamps become unrecognized with NO readable chosenAt.
        for badAt: Double in [ChatWallpaperChoice.maxSafeInteger, 1e20, 1234.5, -1] {
            let remote = ChatWallpaperRemote(value: .object([
                "wallpaper": .string("braces"),
                "chosenAt": .number(badAt),
            ]))
            XCTAssertEqual(remote, .unrecognized(chosenAt: nil), "unsafe timestamp \(badAt) must be unrecognized with nil chosenAt")
        }

        // nextChosenAt clamps absurd local clock and stays below maxSafeInteger.
        let clamped = ChatWallpaperSync.nextChosenAt(
            now: 1e20,
            local: nil,
            held: [.unrecognized(chosenAt: ChatWallpaperChoice.maxChosenAt)]
        )
        XCTAssertEqual(clamped, ChatWallpaperChoice.maxChosenAt)
        XCTAssertTrue(ChatWallpaperChoice.isValidChosenAt(clamped))
    }

    // MARK: Rule 1 (Clock skew) & Finding 2 (pending photo claim)

    func testLocalPickStampsPastSkewedRemoteKnownPendingAndUnrecognizedClocks() throws {
        let fastRemote = try XCTUnwrap(ChatWallpaperChoice(wallpaper: .lambda, chosenAt: 5_000_000))
        let fasterUnrecognized = ChatWallpaperRemote(value: .object([
            "wallpaper": .string("constellation"),
            "chosenAt": .number(8_000_000),
        ]))
        XCTAssertEqual(fasterUnrecognized, .unrecognized(chosenAt: 8_000_000))

        let stamped = ChatWallpaperSync.nextChosenAt(
            now: 1_000_000,
            local: ChatWallpaperChoice(wallpaper: .braces, chosenAt: 2_000_000),
            unrecognizedCeiling: 6_000_000,
            held: [.known(fastRemote), fasterUnrecognized, .empty]
        )
        XCTAssertEqual(stamped, 8_000_001)

        // Two quick photo picks: pendingLocalChosenAt guarantees strictly increasing timestamps.
        let secondPick = ChatWallpaperSync.nextChosenAt(
            now: 1_000_000,
            local: ChatWallpaperChoice(wallpaper: .braces, chosenAt: 2_000_000),
            pendingLocalChosenAt: 8_000_001,
            unrecognizedCeiling: 6_000_000,
            held: [.known(fastRemote)]
        )
        XCTAssertEqual(secondPick, 8_000_002)

        // While a photo is preparing at 8_000_001, an older remote (5_000_000) does not adopt or push.
        let midEncode = ChatWallpaperSync.reconcile(
            local: ChatWallpaperChoice(wallpaper: .braces, chosenAt: 2_000_000),
            explicitLocalChosenAt: 8_000_001,
            pendingLocalChosenAt: 8_000_001,
            held: ["a": .known(fastRemote)],
            sent: [:]
        )
        XCTAssertFalse(midEncode.showUnrecognizedAsNone)
        XCTAssertNil(midEncode.adopted)
        XCTAssertEqual(midEncode.recipients, [])

        // A strictly newer remote (9_000_000) DOES beat the pending photo.
        let newer = try XCTUnwrap(ChatWallpaperChoice(wallpaper: .tags, chosenAt: 9_000_000))
        let beaten = ChatWallpaperSync.reconcile(
            local: ChatWallpaperChoice(wallpaper: .braces, chosenAt: 2_000_000),
            explicitLocalChosenAt: 8_000_001,
            pendingLocalChosenAt: 8_000_001,
            held: ["a": .known(newer)],
            sent: [:]
        )
        XCTAssertEqual(beaten.adopted, newer)
    }

    // MARK: Finding 1 & Rule 2 — Unrecognized fallback persists across disconnect and computer switch

    func testUnrecognizedFallbackPersistsAcrossDisconnectAndComputerSwitch() throws {
        let persisted = try XCTUnwrap(ChatWallpaperChoice(wallpaper: .braces, chosenAt: 2_000))

        // Computer A holds an unrecognized value at 5000.
        let initial = ChatWallpaperSync.reconcile(
            local: persisted,
            explicitLocalChosenAt: 0,
            held: ["a": .unrecognized(chosenAt: 5_000)],
            sent: [:]
        )
        XCTAssertTrue(initial.showUnrecognizedAsNone)
        XCTAssertEqual(initial.unrecognizedCeiling, 5_000)
        XCTAssertEqual(initial.recipients, [])

        // Stream drops (no ready computers): fallback MUST NOT revert.
        let disconnected = ChatWallpaperSync.reconcile(
            local: persisted,
            explicitLocalChosenAt: 0,
            unrecognizedCeiling: initial.unrecognizedCeiling,
            unrecognizedFallback: true,
            held: [:],
            sent: [:]
        )
        XCTAssertTrue(disconnected.showUnrecognizedAsNone, "stream drop must not revert fallback to braces")
        XCTAssertEqual(disconnected.unrecognizedCeiling, 5_000)
        XCTAssertEqual(disconnected.recipients, [])

        // Switch to computer B (empty, or older choice at 1000): fallback holds and NEVER pushes stale braces@2000.
        let olderOnB = try XCTUnwrap(ChatWallpaperChoice(wallpaper: .tags, chosenAt: 1_000))
        for remoteOnB: ChatWallpaperRemote in [.empty, .known(olderOnB)] {
            let switched = ChatWallpaperSync.reconcile(
                local: persisted,
                explicitLocalChosenAt: 0,
                unrecognizedCeiling: initial.unrecognizedCeiling,
                unrecognizedFallback: true,
                held: ["b": remoteOnB],
                sent: [:]
            )
            XCTAssertTrue(switched.showUnrecognizedAsNone, "switching to B must stay none")
            XCTAssertEqual(switched.recipients, [], "must not push stale braces@2000 to B")
        }

        // Undated unrecognized value also stays none across disconnect and switch to empty B.
        let undatedDisconnect = ChatWallpaperSync.reconcile(
            local: persisted,
            explicitLocalChosenAt: 0,
            unrecognizedCeiling: 0,
            unrecognizedFallback: true,
            held: [:],
            sent: [:]
        )
        XCTAssertTrue(undatedDisconnect.showUnrecognizedAsNone)
        XCTAssertEqual(undatedDisconnect.recipients, [])

        let undatedSwitch = ChatWallpaperSync.reconcile(
            local: persisted,
            explicitLocalChosenAt: 0,
            unrecognizedCeiling: 0,
            unrecognizedFallback: true,
            held: ["b": .empty],
            sent: [:]
        )
        XCTAssertTrue(undatedSwitch.showUnrecognizedAsNone)
        XCTAssertEqual(undatedSwitch.recipients, [])

        // Computer B holding a strictly newer known choice (6000 > 5000) supersedes fallback and is adopted.
        let newerOnB = try XCTUnwrap(ChatWallpaperChoice(wallpaper: .lambda, chosenAt: 6_000))
        let superseded = ChatWallpaperSync.reconcile(
            local: persisted,
            explicitLocalChosenAt: 0,
            unrecognizedCeiling: 5_000,
            unrecognizedFallback: true,
            held: ["b": .known(newerOnB)],
            sent: [:]
        )
        XCTAssertFalse(superseded.showUnrecognizedAsNone)
        XCTAssertEqual(superseded.adopted, newerOnB)

        // Explicit local pick (5001 > 5000) clears fallback and pushes to B and A.
        let explicit = try XCTUnwrap(ChatWallpaperChoice(wallpaper: .prompt, chosenAt: 5_001))
        let afterExplicit = ChatWallpaperSync.reconcile(
            local: explicit,
            explicitLocalChosenAt: 5_001,
            unrecognizedCeiling: 5_000,
            unrecognizedFallback: true,
            held: ["a": .unrecognized(chosenAt: 5_000), "b": .empty],
            sent: [:]
        )
        XCTAssertFalse(afterExplicit.showUnrecognizedAsNone)
        XCTAssertEqual(afterExplicit.recipients, ["a", "b"])
    }

    // MARK: Rule 3 — No resend loop & clamped updatedAt

    func testSameChosenAtIsNeverResentEvenWhenAgentReturnsOlderEntry() throws {
        let local = try XCTUnwrap(ChatWallpaperChoice(wallpaper: .braces, chosenAt: 2_000))
        let olderStored = try XCTUnwrap(ChatWallpaperChoice(wallpaper: .tags, chosenAt: 900))
        let newerStored = try XCTUnwrap(ChatWallpaperChoice(wallpaper: .lambda, chosenAt: 3_000))

        let first = ChatWallpaperSync.reconcile(
            local: local,
            explicitLocalChosenAt: 2_000,
            held: ["a": .known(olderStored)],
            sent: [:]
        )
        XCTAssertEqual(first.recipients, ["a"])

        let afterStale200 = ChatWallpaperSync.reconcile(
            local: local,
            explicitLocalChosenAt: 2_000,
            held: ["a": .known(olderStored)],
            sent: ["a": 2_000]
        )
        XCTAssertNil(afterStale200.adopted)
        XCTAssertEqual(afterStale200.recipients, [])

        let afterNewer200 = ChatWallpaperSync.reconcile(
            local: local,
            explicitLocalChosenAt: 2_000,
            held: ["a": .known(newerStored), "b": .empty],
            sent: ["a": 2_000]
        )
        XCTAssertEqual(afterNewer200.adopted, newerStored)
        XCTAssertEqual(afterNewer200.recipients, ["b"])
    }

    private static func home(_ engine: SyncEngine) async -> HomeSnapshot {
        var iterator = await engine.snapshots().makeAsyncIterator()
        return await iterator.next()!
    }

    private func eventually(_ what: String, _ condition: @escaping @Sendable () async -> Bool) async throws {
        for _ in 0..<200 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTFail("not in time: \(what)")
    }

    func testSyncEngineClampsOutboundUpdatedAtToMaxSafeInteger() async throws {
        let daemon = WallpaperSettingsDaemon()
        let key = DesktopSettingKeys.chatWallpaper
        // Even if the daemon previously stored an absurd updatedAt (1e20), outbound updatedAt must clamp to 2^53 - 1.
        let existing = UserSetting(
            key: key,
            value: .object(["wallpaper": .string("tags"), "chosenAt": .number(5_000)]),
            updatedAt: 1e20,
            version: "v1"
        )
        await daemon.configure(bootstrap: [existing])

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("wallpaper-clamp-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let engine = SyncEngine(client: AgentClient(transport: daemon, token: "tok"), directory: dir)
        await engine.start()
        try await eventually("ready with userSettings") {
            let snap = await Self.home(engine)
            return snap.live && !snap.syncing && snap.keepsUserSettings
        }

        let choice = try XCTUnwrap(ChatWallpaperChoice(wallpaper: .braces, chosenAt: 5_001))
        try await engine.setSetting(key, value: choice.value, updatedAt: 1e20)

        try await eventually("PUT sent") { await daemon.puts.count >= 1 }
        await engine.stop()
        await daemon.close()
        let puts = await daemon.puts
        XCTAssertEqual(puts.count, 1)
        XCTAssertEqual(puts[0].updatedAt, ChatWallpaperChoice.maxSafeInteger)
    }

    func testSyncStorageAndEngineSendUpdatedAtAtLeastMaxOfChosenAtAndStoredUpdatedAt() async throws {
        let daemon = WallpaperSettingsDaemon()
        let key = DesktopSettingKeys.chatWallpaper
        let existing = UserSetting(
            key: key,
            value: .object(["wallpaper": .string("tags"), "chosenAt": .number(5_000)]),
            updatedAt: 9_000_000_000_000,
            version: "v1"
        )
        await daemon.configure(bootstrap: [existing])

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("wallpaper-core-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let engine = SyncEngine(client: AgentClient(transport: daemon, token: "tok"), directory: dir)
        await engine.start()
        try await eventually("ready with userSettings") {
            let snap = await Self.home(engine)
            return snap.live && !snap.syncing && snap.keepsUserSettings
        }
        let choice = try XCTUnwrap(ChatWallpaperChoice(wallpaper: .braces, chosenAt: 5_001))
        try await engine.setSetting(key, value: choice.value, updatedAt: choice.chosenAt)

        try await eventually("PUT sent") { await daemon.puts.count >= 1 }
        await engine.stop()
        await daemon.close()
        let puts = await daemon.puts
        XCTAssertEqual(puts.count, 1)
        XCTAssertEqual(puts[0].value, choice.value)
        XCTAssertEqual(puts[0].updatedAt, 9_000_000_000_000)
    }

    // MARK: Rule 4 — Undated chosenAt: 0

    func testUndatedZeroIsNeverPushedAndNeverAdoptedAndAnyRealChoiceBeatsIt() throws {
        let undatedLocal = try XCTUnwrap(ChatWallpaperChoice(wallpaper: .braces, chosenAt: 0))
        let undatedRemote = try XCTUnwrap(ChatWallpaperChoice(wallpaper: .tags, chosenAt: 0))
        let realRemote = try XCTUnwrap(ChatWallpaperChoice(wallpaper: .lambda, chosenAt: 1))

        let noPush = ChatWallpaperSync.reconcile(local: undatedLocal, held: ["a": .empty], sent: [:])
        XCTAssertNil(noPush.adopted)
        XCTAssertEqual(noPush.recipients, [])

        let ignoreRemoteZero = ChatWallpaperSync.reconcile(local: nil, held: ["a": .known(undatedRemote)], sent: [:])
        XCTAssertNil(ignoreRemoteZero.adopted)
        XCTAssertEqual(ignoreRemoteZero.recipients, [])

        let realWins = ChatWallpaperSync.reconcile(
            local: undatedLocal,
            held: ["a": .known(realRemote), "b": .known(undatedRemote), "c": .empty],
            sent: [:]
        )
        XCTAssertEqual(realWins.adopted, realRemote)
        XCTAssertEqual(realWins.recipients, ["b", "c"])
    }
}
