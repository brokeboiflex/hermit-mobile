#if canImport(UIKit)
import Foundation
@testable import HappyCore
import HappyWire
@testable import HappyUI
import UIKit
import XCTest

private actor HostedWallpaperDaemon: AgentTransport {
    struct PutRecord: Sendable {
        var value: JSONValue?
        var updatedAt: Double?
    }

    private var bootstrapSettings: [UserSetting] = []
    private var handler: (@Sendable (PutRecord) -> UserSetting)?
    private var putDelayMs: Int = 0
    private(set) var puts: [PutRecord] = []
    private var continuations: [AsyncThrowingStream<Data, Error>.Continuation] = []

    func configure(bootstrap: [UserSetting], putDelayMs: Int = 0, onPut: (@Sendable (PutRecord) -> UserSetting)? = nil) {
        bootstrapSettings = bootstrap
        self.putDelayMs = putDelayMs
        handler = onPut
    }

    func onPut(_ handler: @escaping @Sendable (PutRecord) -> UserSetting) {
        self.handler = handler
    }

    func request(method: String, path: String, credential: String, body: Data?, headers: [String: String]) async throws -> HTTP1Response {
        if method == "GET", path == "/v0/bootstrap/desktop" {
            let settingsJSON = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(bootstrapSettings))
            let payload: JSONValue = .object([
                "cursor": .string("c1"),
                "profile": .object(["userId": .null]),
                "projects": .array([]),
                "workspaces": .array([]),
                "userSettings": settingsJSON,
            ])
            return HTTP1Response(status: 200, body: try JSONEncoder().encode(payload))
        }
        guard method == "PUT", path.hasPrefix("/v0/user-settings/") else {
            return HTTP1Response(status: 404, body: Data(#"{"error":"not found"}"#.utf8))
        }
        if putDelayMs > 0 { try? await Task.sleep(for: .milliseconds(putDelayMs)) }
        let decoded = body.flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }
        let record = PutRecord(value: decoded?["value"], updatedAt: decoded?["updatedAt"]?.numberValue)
        puts.append(record)
        let setting: UserSetting
        if let handler {
            setting = handler(record)
        } else {
            setting = UserSetting(key: DesktopSettingKeys.chatWallpaper, value: record.value ?? .null, updatedAt: record.updatedAt, version: "v\(puts.count + 1)")
        }
        bootstrapSettings = bootstrapSettings.filter { $0.key != setting.key } + [setting]
        let settingJSON = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(setting))
        return HTTP1Response(status: 200, body: try JSONEncoder().encode(JSONValue.object(["setting": settingJSON])))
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

@MainActor
final class HostedChatWallpaperTests: XCTestCase {
    private func makeEngine(
        in folder: URL,
        name: String,
        bootstrapSettings: [UserSetting] = [],
        putDelayMs: Int = 0,
        onPut: (@Sendable (HostedWallpaperDaemon.PutRecord) -> UserSetting)? = nil
    ) async throws -> (engine: SyncEngine, daemon: HostedWallpaperDaemon) {
        let daemon = HostedWallpaperDaemon()
        await daemon.configure(bootstrap: bootstrapSettings, putDelayMs: putDelayMs, onPut: onPut)
        let engineDir = folder.appendingPathComponent("engine-\(name)", isDirectory: true)
        let engine = SyncEngine(client: AgentClient(transport: daemon, token: "tok"), directory: engineDir)
        addTeardownBlock {
            await engine.stop()
            await daemon.close()
        }
        return (engine, daemon)
    }

    private func makeRig(
        clock: @escaping () -> Double,
        initialDocument: JSONValue? = nil,
        bootstrapSettings: [UserSetting] = [],
        putDelayMs: Int = 0,
        onPut: (@Sendable (HostedWallpaperDaemon.PutRecord) -> UserSetting)? = nil
    ) async throws -> (wallpapers: ChatWallpapers, engine: SyncEngine, daemon: HostedWallpaperDaemon, folder: URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("wallpaper-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        if let initialDocument {
            let data = try JSONEncoder().encode(initialDocument)
            try data.write(to: folder.appendingPathComponent("choice.json"))
        }

        let (engine, daemon) = try await makeEngine(in: folder, name: "a", bootstrapSettings: bootstrapSettings, putDelayMs: putDelayMs, onPut: onPut)
        let wallpapers = ChatWallpapers(folder: folder, syncing: ChatWallpaperSyncing(storage: InMemoryKeyValueStore()), clock: clock)
        await wallpapers.waitUntilLoaded()
        var isReady = false
        let snapshotsTask = Task {
            for await snap in await engine.snapshots() {
                if snap.live && !snap.syncing && snap.keepsUserSettings { isReady = true }
                wallpapers.receive("a", engine: engine, home: snap)
            }
        }
        addTeardownBlock { snapshotsTask.cancel() }
        await engine.start()
        try await until { isReady }
        return (wallpapers, engine, daemon, folder)
    }

    private func until(seconds: Double = 5, _ check: () async -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if await check() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    private func solidImage(_ color: UIColor = .systemTeal, size: CGSize = CGSize(width: 64, height: 64)) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            color.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
        }
    }

    /// Finding 1: unrecognized fallback holds across disconnect and computer switch, never pushing stale choice.
    func testUnrecognizedFallbackDoesNotRevertOnDisconnectOrSwitchToOtherComputer() async throws {
        let unknown = UserSetting(
            key: DesktopSettingKeys.chatWallpaper,
            value: .object(["wallpaper": .string("aurora"), "chosenAt": .number(50_000)]),
            updatedAt: 50_000,
            version: "v1"
        )
        let persisted = JSONValue.object(["choice": .object(["wallpaper": .string("braces"), "chosenAt": .number(20_000)])])
        let (wallpapers, engineA, daemonA, folder) = try await makeRig(clock: { 30_000 }, initialDocument: persisted, bootstrapSettings: [unknown])

        try await until { wallpapers.unrecognizedFallback }
        XCTAssertEqual(wallpapers.activeWallpaper, .none)
        XCTAssertEqual(wallpapers.shown, .none)

        // Simulate stream drop on computer A (live = false).
        var dropped = HomeSnapshot()
        dropped.live = false
        dropped.syncing = false
        dropped.keepsUserSettings = true
        wallpapers.receive("a", engine: engineA, home: dropped)
        XCTAssertTrue(wallpapers.unrecognizedFallback, "disconnect must not clear unrecognized fallback")
        XCTAssertEqual(wallpapers.activeWallpaper, .none)
        XCTAssertEqual(wallpapers.shown, .none)

        // Connect computer B with empty setting: must NOT push stale braces@20_000 to B and must stay .none.
        let (engineB, daemonB) = try await makeEngine(in: folder, name: "b", bootstrapSettings: [])
        var bReady = false
        let bTask = Task {
            for await snap in await engineB.snapshots() {
                if snap.live && !snap.syncing && snap.keepsUserSettings { bReady = true }
                wallpapers.receive("b", engine: engineB, home: snap)
            }
        }
        addTeardownBlock { bTask.cancel() }
        await engineB.start()
        try await until { bReady }
        try await Task.sleep(for: .milliseconds(250))

        XCTAssertTrue(wallpapers.unrecognizedFallback)
        XCTAssertEqual(wallpapers.activeWallpaper, .none)
        let putsA = await daemonA.puts.count
        let putsB = await daemonB.puts.count
        XCTAssertEqual(putsA, 0)
        XCTAssertEqual(putsB, 0, "must not push stale braces@20_000 to computer B")
    }

    /// Finding 2: choosePicture claims chosenAt immediately; older remote mid-encode does not cancel it;
    /// quick consecutive photo picks get distinct chosenAt + unique filenames and clean up orphans.
    func testChoosePictureClaimsChosenAtPreventsOlderRemoteCancellationAndCleansOrphans() async throws {
        let (wallpapers, engine, daemon, folder) = try await makeRig(clock: { 10_000 })

        // Kick off two quick consecutive photo picks.
        let firstTask = Task { try await wallpapers.choosePicture(solidImage(.systemRed)) }
        let secondTask = Task { try await wallpapers.choosePicture(solidImage(.systemBlue)) }

        // Deliver an older remote (5_000) right in the middle of encoding.
        var olderHome = HomeSnapshot()
        olderHome.live = true
        olderHome.syncing = false
        olderHome.keepsUserSettings = true
        olderHome.settings[DesktopSettingKeys.chatWallpaper] = .object(["wallpaper": .string("tags"), "chosenAt": .number(5_000)])
        wallpapers.receive("a", engine: engine, home: olderHome)

        try await firstTask.value
        try await secondTask.value

        XCTAssertEqual(wallpapers.activeWallpaper, .custom)
        // First claimed 10_000, second claimed 10_001.
        XCTAssertEqual(wallpapers.choice?.chosenAt, 10_001)
        XCTAssertNotNil(wallpapers.choice?.image)
        XCTAssertTrue(ChatWallpaperChoice.isValidSyncedImage(wallpapers.choice?.image ?? ""))

        try await until { await daemon.puts.last?.value?["wallpaper"] == .string("custom") }
        // Wait for async disk cleanup to remove any orphaned picture file.
        try await until {
            let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            return files.filter { $0.hasPrefix("picture-") }.count == 1
        }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        XCTAssertEqual(files.filter { $0.hasPrefix("picture-") }.count, 1, "orphaned photo files must be removed: \(files)")
    }

    /// Finding 3: rapid picks serialize per computer so the final choice always wins on the agent.
    func testRapidPicksSerializeInOrderAndNeverReorderOnAgent() async throws {
        let (wallpapers, _, daemon, _) = try await makeRig(clock: { 10_000 }, putDelayMs: 40)

        // Rapid burst of picks in one main-actor turn.
        wallpapers.choose(.braces)
        wallpapers.choose(.tags)
        wallpapers.choose(.prompt)
        wallpapers.choose(.lambda)

        XCTAssertEqual(wallpapers.choice?.wallpaper, .lambda)
        XCTAssertEqual(wallpapers.choice?.chosenAt, 10_003)

        try await until(seconds: 5) {
            await daemon.puts.last?.value?["wallpaper"] == .string("lambda")
        }
        try await Task.sleep(for: .milliseconds(200))
        let puts = await daemon.puts
        // Delivered values must be monotonically increasing by chosenAt and end on lambda@10003.
        let timestamps = puts.compactMap { $0.value?["chosenAt"]?.numberValue }
        XCTAssertEqual(timestamps, timestamps.sorted(), "serialized sends must never reorder: \(timestamps)")
        XCTAssertEqual(puts.last?.value?["wallpaper"], .string("lambda"))
        XCTAssertEqual(puts.last?.value?["chosenAt"], .number(10_003))
    }

    /// Rules 6 & 7: SVG image and unsafe timestamp are treated as unrecognized (.none), never decoded or overwritten.
    func testInvalidImageAndUnsafeTimestampStayUnrecognizedNone() async throws {
        let badSvg = UserSetting(
            key: DesktopSettingKeys.chatWallpaper,
            value: .object([
                "wallpaper": .string("custom"),
                "image": .string("data:image/svg+xml;base64,PHN2Zz4="),
                "chosenAt": .number(50_000),
            ]),
            updatedAt: 50_000,
            version: "v1"
        )
        let (wallpapers, engine, daemon, _) = try await makeRig(clock: { 20_000 }, bootstrapSettings: [badSvg])
        try await until { wallpapers.unrecognizedFallback }
        XCTAssertEqual(wallpapers.activeWallpaper, .none)
        XCTAssertEqual(wallpapers.shown, .none)
        let puts1 = await daemon.puts.count
        XCTAssertEqual(puts1, 0)

        // Unsafe timestamp (1e20) is also unrecognized with no ceiling pollution.
        var badTs = HomeSnapshot()
        badTs.live = true
        badTs.syncing = false
        badTs.keepsUserSettings = true
        badTs.settings[DesktopSettingKeys.chatWallpaper] = .object(["wallpaper": .string("braces"), "chosenAt": .number(1e20)])
        wallpapers.receive("a", engine: engine, home: badTs)
        XCTAssertEqual(wallpapers.activeWallpaper, .none)

        // Explicit local pick stamps 50_001 (past valid 50_000, ignoring 1e20) and overwrites.
        wallpapers.choose(.tags)
        XCTAssertEqual(wallpapers.choice?.chosenAt, 50_001)
        try await until { await daemon.puts.count >= 1 }
        let last = await daemon.puts.last
        XCTAssertEqual(last?.value?["wallpaper"], .string("tags"))
        XCTAssertEqual(last?.value?["chosenAt"], .number(50_001))
    }

    /// Rule 3: stale 200 OK never causes a resend loop; newer 200 OK is adopted.
    func testStale200NeverLoopsAndNewer200IsAdopted() async throws {
        let staleEntry = UserSetting(
            key: DesktopSettingKeys.chatWallpaper,
            value: .object(["wallpaper": .string("tags"), "chosenAt": .number(500)]),
            updatedAt: 500,
            version: "v1"
        )
        let (wallpapers, _, daemon, _) = try await makeRig(
            clock: { 2_000 },
            bootstrapSettings: [staleEntry],
            onPut: { _ in staleEntry }
        )
        try await until { wallpapers.activeWallpaper == .tags }
        wallpapers.choose(.braces)

        try await until { await daemon.puts.count >= 1 }
        try await Task.sleep(for: .milliseconds(300))
        let puts = await daemon.puts
        XCTAssertEqual(puts.count, 1, "stale 200 OK must not trigger an automatic resend")
        XCTAssertEqual(wallpapers.activeWallpaper, .braces)

        let newerEntry = UserSetting(
            key: DesktopSettingKeys.chatWallpaper,
            value: .object(["wallpaper": .string("lambda"), "chosenAt": .number(9_000)]),
            updatedAt: 9_000,
            version: "v2"
        )
        await daemon.onPut { _ in newerEntry }
        wallpapers.choose(.prompt)
        try await until { wallpapers.activeWallpaper == .lambda }
        XCTAssertEqual(wallpapers.choice?.chosenAt, 9_000)
    }

    /// Rule 4: chosenAt: 0 is ignored on disk and remote, never pushed, and beaten by any chosenAt > 0.
    func testUndatedZeroIsNeverPersistedOrPushedAndRealChoiceBeatsIt() async throws {
        let undatedDoc = JSONValue.object(["choice": .object(["wallpaper": .string("braces"), "chosenAt": .number(0)])])
        let remoteZero = UserSetting(
            key: DesktopSettingKeys.chatWallpaper,
            value: .object(["wallpaper": .string("tags"), "chosenAt": .number(0)]),
            updatedAt: 0,
            version: "v1"
        )
        let (wallpapers, engine, daemon, _) = try await makeRig(clock: { 5_000 }, initialDocument: undatedDoc, bootstrapSettings: [remoteZero])
        XCTAssertNil(wallpapers.choice)
        try await Task.sleep(for: .milliseconds(250))
        let putsAfterZero = await daemon.puts.count
        XCTAssertEqual(putsAfterZero, 0)

        var home = HomeSnapshot()
        home.live = true
        home.syncing = false
        home.keepsUserSettings = true
        home.settings[DesktopSettingKeys.chatWallpaper] = .object(["wallpaper": .string("lambda"), "chosenAt": .number(100)])
        wallpapers.receive("a", engine: engine, home: home)
        XCTAssertEqual(wallpapers.activeWallpaper, .lambda)
        XCTAssertEqual(wallpapers.choice?.chosenAt, 100)
    }
}
#endif
