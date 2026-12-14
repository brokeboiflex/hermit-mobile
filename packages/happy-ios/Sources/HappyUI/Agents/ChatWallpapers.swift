#if canImport(UIKit)
import HappyCore
import HappyLayout
import HappyWire
import UIKit

/// The chat wallpaper on this phone: one choice for every computer, which
/// every agent's chat paints (`ChatWallpaperView`). It is chosen here
/// (Settings › Appearance › Chat Wallpaper) or taken from a computer, and
/// kept on the phone: the choice in `Happy/ChatWallpaper/choice.json`, a
/// picture chosen here also at up to 2048 on its longest edge beside it, so
/// the chats show more of it than the copy the computers get.
///
/// While Sync wallpaper is on (`ChatWallpaperSyncing`) the phone follows
/// desktop's cross-device sync contract (`chatWallpaperSync.ts`):
/// - Image validation & safe timestamps: enforced by `ChatWallpaperChoice`.
/// - Clock skew: local picks stamp `chosenAt = min(maxChosenAt, max(saneNow, highest + 1))`
///   across local, pending photo, unrecognized ceiling, and every ready computer.
/// - Unknown values: an empty setting is distinct from an unrecognized value.
///   An unrecognized value is never overwritten except on an explicit new
///   local choice; `.none` is shown meanwhile and persists across disconnects
///   and computer switches until superseded.
/// - No resend loop: once a `chosenAt` is sent to a computer, that same
///   `chosenAt` is never re-sent automatically, even if `200 OK` returns an
///   older entry. Sends are serialized per computer and pass `updatedAt =
///   choice.chosenAt` so `SyncEngine` sends `min(2^53-1, max(chosenAt, storedUpdatedAt))`.
/// - Never chosen: `chosenAt <= 0` is never pushed or persisted; any real
///   remote choice (`chosenAt > 0`) beats it.
@MainActor
final class ChatWallpapers {
    static let shared = ChatWallpapers()

    /// What a chat paints over its surface.
    enum Shown: Equatable {
        case none
        /// A pattern's tile, drawn 480 square (`ChatWallpaperLayout`).
        case pattern(ChatWallpaperChoice.Wallpaper, UIImage)
        /// The person's own picture, under the surface's veil.
        case picture(UIImage)
    }

    /// The phone's choice; nil while it has made none and taken none.
    private(set) var choice: ChatWallpaperChoice?
    /// True when an unrecognized remote value wins over every known choice;
    /// chats, picker and Settings show `.none` without overwriting the agent
    /// and without reverting on disconnect or computer switch.
    private(set) var unrecognizedFallback = false
    /// The wallpaper the UI shows now: `.none` while an unrecognized remote
    /// wins, else the phone's choice (or `.none`).
    var activeWallpaper: ChatWallpaperChoice.Wallpaper {
        unrecognizedFallback ? .none : (choice?.wallpaper ?? .none)
    }
    private(set) var shown = Shown.none
    /// The bundled tiles decoded so far, by pattern: four at most.
    private(set) var tiles: [ChatWallpaperChoice.Wallpaper: UIImage] = [:]

    var syncs: Bool {
        get { syncing.isEnabled }
        set {
            guard newValue != syncs else { return }
            syncing.isEnabled = newValue
            if !newValue {
                for task in sendChains.values { task.cancel() }
                sendChains.removeAll()
                sent.removeAll()
            }
            changed()
            reconcile()
        }
    }

    private let syncing: ChatWallpaperSyncing
    private let folder: URL
    private let clock: () -> Double
    /// The larger copy of a picture chosen on this phone, which the chats
    /// show; nil for a choice taken from a computer, shown from its bytes.
    private var picture: URL?
    /// Set only when the person explicitly chooses a wallpaper on this phone.
    /// Only an explicit new local choice may overwrite an unrecognized remote.
    private var explicitLocalChosenAt: Double = 0
    /// Highest valid `chosenAt` observed on a winning unrecognized remote.
    private var unrecognizedCeiling: Double = 0
    /// The picture preparation in flight, claiming its `chosenAt` immediately
    /// (desktop's placeholder custom choice) so older remotes cannot cancel it
    /// and quick consecutive picks never collide on timestamp or filename.
    private var pendingPicture: (token: UUID, chosenAt: Double)?
    private var computers: [String: Computer] = [:]
    /// The `chosenAt` last sent to each computer. Once sent, that same
    /// `chosenAt` is never re-sent automatically to that computer, even if a
    /// `200 OK` returns an older stored setting.
    private var sent: [String: Double] = [:]
    /// Serialized per-computer send chains so rapid picks never reorder in
    /// `SyncStorage.pendingSetting`.
    private var sendChains: [String: Task<Void, Never>] = [:]
    private var watchers: [UUID: () -> Void] = [:]
    private var showing: Task<Void, Never>?
    private var tilesReading: Task<Void, Never>?
    /// Initial off-main read of `choice.json`. Reconcile waits until loaded so
    /// a remote choice cannot race ahead of persisted disk state.
    private var loaded = false
    private var loadingTask: Task<Void, Never>?
    /// Files are written in the order the choices were made.
    private let disk = DispatchQueue(label: "happy.chat-wallpaper", qos: .utility)

    private struct Computer {
        let engine: SyncEngine
        var value: JSONValue?
        var held: ChatWallpaperRemote
        /// Its settings were read since it connected: only then does it
        /// take part.
        var ready: Bool
    }

    nonisolated private static let documentName = "choice.json"

    convenience init() {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Happy/ChatWallpaper", isDirectory: true)
        self.init(
            folder: folder,
            syncing: ChatWallpaperSyncing(storage: UserDefaultsStore(suiteName: ChatWallpaperSyncing.suiteName)),
            clock: Self.now
        )
    }

    init(folder: URL, syncing: ChatWallpaperSyncing, clock: @escaping () -> Double = ChatWallpapers.now) {
        self.folder = folder
        self.syncing = syncing
        self.clock = clock
        let folderCopy = folder
        loadingTask = Task { [weak self] in
            let kept = await Task.detached(priority: .userInitiated) { Self.read(folderCopy) }.value
            guard let self else { return }
            self.finishLoading(kept)
        }
    }

    /// Waits for the initial off-main disk load of `choice.json` (for tests).
    func waitUntilLoaded() async {
        await loadingTask?.value
    }

    private func finishLoading(_ kept: (choice: ChatWallpaperChoice?, picture: URL?)) {
        loaded = true
        loadingTask = nil
        // Keep an explicit local pick made before disk finished loading.
        if choice == nil, pendingPicture == nil, explicitLocalChosenAt == 0 {
            choice = kept.choice
            picture = kept.picture
            show()
            changed()
        }
        reconcile()
    }

    /// Calls `watch` now and whenever the choice, what it paints, the
    /// tiles or Sync wallpaper change.
    func watch(_ watch: @escaping () -> Void) -> Watch {
        let id = UUID()
        watchers[id] = watch
        watch()
        return Watch { [weak self] in self?.watchers.removeValue(forKey: id) }
    }

    // MARK: Choosing

    /// The person picked `wallpaper` on this phone; a picture of their own
    /// comes through `choosePicture`.
    func choose(_ wallpaper: ChatWallpaperChoice.Wallpaper) {
        let chosenAt = nextChosenAt()
        guard wallpaper != .custom, let next = ChatWallpaperChoice(wallpaper: wallpaper, chosenAt: chosenAt) else { return }
        pendingPicture = nil
        explicitLocalChosenAt = chosenAt
        unrecognizedFallback = false
        take(next, picture: nil)
        reconcile()
    }

    /// The person picked a picture of their own on this phone: claims its
    /// `chosenAt` and explicit-local mark immediately before async encoding,
    /// writes to a unique token-based filename, and deletes any orphan if
    /// superseded before completion.
    func choosePicture(_ image: UIImage) async throws {
        let chosenAt = nextChosenAt()
        let token = UUID()
        pendingPicture = (token, chosenAt)
        explicitLocalChosenAt = chosenAt
        unrecognizedFallback = false
        let folder = folder
        let prepared: (choice: ChatWallpaperChoice, file: URL, shown: UIImage)
        do {
            prepared = try await Task.detached(priority: .userInitiated) {
                try Self.prepare(image, token: token, chosenAt: chosenAt, folder: folder)
            }.value
        } catch {
            if pendingPicture?.token == token {
                pendingPicture = nil
                if explicitLocalChosenAt == chosenAt { explicitLocalChosenAt = 0 }
                reconcile()
            }
            throw error
        }
        guard pendingPicture?.token == token else {
            removeFile(prepared.file)
            return
        }
        pendingPicture = nil
        if let choice, choice.chosenAt > chosenAt {
            removeFile(prepared.file)
            return
        }
        take(prepared.choice, picture: prepared.file, showing: prepared.shown)
        reconcile()
    }

    private func nextChosenAt() -> Double {
        let ready = computers.values.filter(\.ready).map(\.held)
        return ChatWallpaperSync.nextChosenAt(
            now: clock(),
            local: choice,
            pendingLocalChosenAt: pendingPicture?.chosenAt ?? 0,
            unrecognizedCeiling: unrecognizedCeiling,
            held: ready
        )
    }

    struct PictureUnusable: Error {}

    /// The picture as the chats show it and as it is sent, made off the
    /// main thread; throws when even the smallest step doesn't fit.
    nonisolated private static func prepare(_ image: UIImage, token: UUID, chosenAt: Double, folder: URL) throws -> (choice: ChatWallpaperChoice, file: URL, shown: UIImage) {
        guard let kept = jpeg(image, edge: 2048, quality: 0.85), let shown = UIImage(data: kept)?.preparingForDisplay() else { throw PictureUnusable() }
        var sent: String?
        for step in ChatWallpaperChoice.shrinkSteps {
            guard let bytes = jpeg(image, edge: CGFloat(step.edge), quality: CGFloat(step.quality)) else { continue }
            let url = "data:image/jpeg;base64," + bytes.base64EncodedString()
            if ChatWallpaperChoice.isValidSyncedImage(url) {
                sent = url
                break
            }
        }
        guard let sent, let choice = ChatWallpaperChoice(wallpaper: .custom, image: sent, chosenAt: chosenAt) else { throw PictureUnusable() }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("picture-\(token.uuidString).jpg")
        try kept.write(to: file, options: .atomic)
        return (choice, file, shown)
    }

    /// `image` as a JPEG no longer than `edge` on either side, upright.
    nonisolated private static func jpeg(_ image: UIImage, edge: CGFloat, quality: CGFloat) -> Data? {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = min(1, edge / max(size.width, size.height))
        let target = CGSize(width: max(1, (size.width * scale).rounded()), height: max(1, (size.height * scale).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: target, format: format).jpegData(withCompressionQuality: quality) { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }

    // MARK: The computers

    /// A computer's home as it came (`Session.receive(home:)`): its copy of
    /// the choice, and whether it takes part: it keeps the person's
    /// settings, and they have been read since it connected (live, and not
    /// still catching up).
    func receive(_ id: String, engine: SyncEngine, home: HomeSnapshot) {
        let value = home.settings[DesktopSettingKeys.chatWallpaper]
        let ready = home.live && !home.syncing && home.keepsUserSettings
        var computer: Computer
        if let known = computers[id], known.engine === engine {
            guard known.value != value || known.ready != ready else { return }
            computer = known
        } else {
            // Paired again, a new engine: reset its send state and chain.
            computer = Computer(engine: engine, value: nil, held: .empty, ready: false)
            sent[id] = nil
            sendChains[id]?.cancel()
            sendChains[id] = nil
        }
        if computer.value != value || computers[id] == nil {
            computer.value = value
            computer.held = ChatWallpaperRemote(value: value)
        }
        computer.ready = ready
        computers[id] = computer
        reconcile()
    }

    /// The computer's session stopped: it takes no part until it is back.
    func forget(_ id: String, engine: SyncEngine) {
        guard computers[id]?.engine === engine else { return }
        computers[id] = nil
        sent[id] = nil
        sendChains[id]?.cancel()
        sendChains[id] = nil
    }

    /// The newest choice wins, following `ChatWallpaperSync.reconcile`.
    private func reconcile() {
        guard syncs, loaded else { return }
        let ready = computers.filter(\.value.ready)
        let plan = ChatWallpaperSync.reconcile(
            local: choice,
            explicitLocalChosenAt: explicitLocalChosenAt,
            pendingLocalChosenAt: pendingPicture?.chosenAt ?? 0,
            unrecognizedCeiling: unrecognizedCeiling,
            unrecognizedFallback: unrecognizedFallback,
            held: ready.mapValues(\.held),
            sent: sent
        )
        if plan.unrecognizedCeiling > unrecognizedCeiling {
            unrecognizedCeiling = plan.unrecognizedCeiling
        }
        if plan.showUnrecognizedAsNone {
            pendingPicture = nil
            if !unrecognizedFallback {
                unrecognizedFallback = true
                show()
                changed()
            }
            return
        }
        if let newer = plan.adopted {
            pendingPicture = nil
            unrecognizedFallback = false
            take(newer, picture: nil)
        } else if unrecognizedFallback {
            unrecognizedFallback = false
            show()
            changed()
        }
        guard let choice, choice.chosenAt > 0 else { return }
        for id in plan.recipients {
            guard let engine = computers[id]?.engine else { continue }
            sent[id] = choice.chosenAt
            let value = choice.value
            let updatedAt = choice.chosenAt
            // Serialized per computer so rapid picks never reorder in SyncStorage.
            let previous = sendChains[id]
            sendChains[id] = Task {
                await previous?.value
                guard !Task.isCancelled else { return }
                try? await engine.setSetting(DesktopSettingKeys.chatWallpaper, value: value, updatedAt: updatedAt)
            }
        }
    }

    // MARK: Keeping and showing

    private func take(_ next: ChatWallpaperChoice, picture: URL?, showing image: UIImage? = nil) {
        choice = next
        self.picture = picture
        keep()
        show(image)
        changed()
    }

    private func removeFile(_ file: URL) {
        disk.async {
            try? FileManager.default.removeItem(at: file)
        }
    }

    nonisolated private static func read(_ folder: URL) -> (choice: ChatWallpaperChoice?, picture: URL?) {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(documentName)),
              let kept = try? JSONDecoder().decode(JSONValue.self, from: data) else { return (nil, nil) }
        let parsed = ChatWallpaperChoice(value: kept["choice"])
        let choice = parsed.flatMap { $0.chosenAt > 0 ? $0 : nil }
        let picture = choice?.wallpaper == .custom ? kept["picture"]?.stringValue.map { folder.appendingPathComponent($0) } : nil
        return (choice, picture)
    }

    /// The choice written down (never an undated `chosenAt <= 0`), and the
    /// pictures of earlier ones let go (preserving any currently in-flight photo).
    private func keep() {
        guard let choice, choice.chosenAt > 0 else { return }
        let folder = folder
        var document: [String: JSONValue] = ["choice": choice.value]
        let name = picture?.lastPathComponent
        if let name { document["picture"] = .string(name) }
        let inFlightName = pendingPicture.map { "picture-\($0.token.uuidString).jpg" }
        let value = JSONValue.object(document)
        disk.async {
            let files = FileManager.default
            try? files.createDirectory(at: folder, withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(value) {
                try? data.write(to: folder.appendingPathComponent(Self.documentName), options: .atomic)
            }
            for file in (try? files.contentsOfDirectory(atPath: folder.path)) ?? []
                where file.hasPrefix("picture-") && file != name && file != inFlightName {
                try? files.removeItem(at: folder.appendingPathComponent(file))
            }
        }
    }

    /// What the chats paint for the choice, decoded off the main thread;
    /// `ready` is a picture already in hand. Base64 decoding happens only in
    /// the detached fallback after the local picture file lookup fails.
    private func show(_ ready: UIImage? = nil) {
        showing?.cancel()
        showing = nil
        guard !unrecognizedFallback, let choice else { return publish(.none) }
        switch choice.wallpaper {
        case .none:
            publish(.none)
        case .custom:
            if let ready { return publish(.picture(ready)) }
            let picture = picture
            let chosen = choice
            showing = Task { [weak self] in
                let image = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                    // The larger copy chosen here, else the validated synced data URL.
                    if let picture, let kept = UIImage(contentsOfFile: picture.path) { return kept.preparingForDisplay() }
                    return chosen.imageBytes.flatMap(UIImage.init(data:))?.preparingForDisplay()
                }.value
                guard !Task.isCancelled, let self else { return }
                // One it can't decode is none, as desktop has it.
                publish(image.map(Shown.picture) ?? .none)
            }
        case .braces, .tags, .prompt, .lambda:
            let pattern = choice.wallpaper
            if let tile = tiles[pattern] { return publish(.pattern(pattern, tile)) }
            showing = Task { [weak self] in
                let tile = await Task.detached(priority: .userInitiated) { Self.tile(pattern) }.value
                guard !Task.isCancelled, let self else { return }
                if let tile { tiles[pattern] = tile }
                publish(tile.map { .pattern(pattern, $0) } ?? .none)
            }
        }
    }

    /// Every pattern's tile, for the picker's previews.
    func readTiles() {
        let missing = ChatWallpaperChoice.Wallpaper.patterns.filter { tiles[$0] == nil }
        guard !missing.isEmpty, tilesReading == nil else { return }
        tilesReading = Task { [weak self] in
            let read = await Task.detached(priority: .userInitiated) {
                missing.compactMap { pattern in Self.tile(pattern).map { (pattern, $0) } }
            }.value
            guard let self else { return }
            tilesReading = nil
            for (pattern, tile) in read where tiles[pattern] == nil { tiles[pattern] = tile }
            changed()
        }
    }

    private func publish(_ next: Shown) {
        guard next != shown else { return }
        shown = next
        changed()
    }

    private func changed() {
        for watch in watchers.values { watch() }
    }

    /// `pattern`'s tile, decoded: desktop's own file, byte for byte
    /// (`happy-desktop-ui/src/assets/wallpapers`), 960 square of faint grey
    /// ink on transparency.
    nonisolated private static func tile(_ pattern: ChatWallpaperChoice.Wallpaper) -> UIImage? {
        let name = "chat-wallpaper-\(pattern.rawValue)"
        guard let url = Bundle.module.url(forResource: name, withExtension: "png")
                ?? Bundle.module.url(forResource: name, withExtension: "png", subdirectory: "ChatWallpapers") else { return nil }
        return UIImage(contentsOfFile: url.path)?.preparingForDisplay()
    }

    /// Now, in milliseconds since the epoch, as a choice's time is kept.
    nonisolated private static func now() -> Double {
        (Date().timeIntervalSince1970 * 1000).rounded()
    }
}
#endif
