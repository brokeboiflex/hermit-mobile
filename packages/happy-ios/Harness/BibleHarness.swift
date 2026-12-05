#if canImport(UIKit) && (DEBUG || HAPPY_FIXTURES)
import Foundation
@testable import HappyCore
@testable import HappyUI
import HappyWire
import UIKit

private struct BibleOffline: HTTPTransport {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse { throw URLError(.notConnectedToInternet) }
}

private struct BibleNoSocket: WebSocketConnector {
    func connect(to url: URL) async throws -> WebSocketConnection { throw URLError(.notConnectedToInternet) }
}

/// A paired computer that keeps a Bible as happy-agent `API.md`'s "Bible"
/// has it: its status, a few folders of notes, pictures and files, and
/// writes that land in them. Its event stream says hello, then journals
/// `files.updated` and `bible.updated` after each write, as a daemon does
/// once it has committed and pushed. No repository, git or network.
private actor BibleDaemon: AgentTransport {
    enum Scenario: String {
        /// Synced five minutes ago; one recording too large to sync.
        case synced
        /// No repository on this computer.
        case notSetUp
        /// The last pass failed, with the computer's sentence.
        case failed
        /// The first copy is being made: no folder yet.
        case cloning
    }

    private struct File {
        var bytes: Data
        var modified: Int64
    }

    private let scenario: Scenario
    private var files: [String: File] = [:]
    private var streams: [AsyncThrowingStream<Data, Error>.Continuation] = []
    private var cursor = 1
    private var updatedAt = BibleDaemon.now()
    private var state: String
    private var syncedAt: Int64?

    init(scenario: Scenario, picture: Data) {
        self.scenario = scenario
        state = switch scenario {
        case .synced: "synced"
        case .notSetUp: "disconnected"
        case .failed: "failed"
        case .cloning: "cloning"
        }
        syncedAt = scenario == .synced || scenario == .failed ? Self.now() - 5 * 60_000 : nil
        let earlier = Self.now() - 3 * 86_400_000
        files = [
            "RULES.md": File(bytes: Data(Self.rules.utf8), modified: earlier),
            "inbox/2026-11-30-call-with-ania.md": File(bytes: Data(Self.call.utf8), modified: earlier),
            "notes/hermit-roadmap.md": File(bytes: Data(Self.roadmap.utf8), modified: earlier),
            "notes/roadmap-sketch.jpg": File(bytes: picture, modified: earlier),
            "notes/whiteboard.jpg": File(bytes: picture, modified: earlier),
            "files/keynote-draft.key": File(bytes: Data(count: 12_480_000), modified: earlier),
            "files/budget-2027.xlsx": File(bytes: Data(count: 48_210), modified: earlier),
        ]
    }

    static func now() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    static let health = #"{"ready":true,"capabilities":{"bible":true,"mesh":true}}"#

    private func status() -> String {
        let remote = scenario == .notSetUp ? "null" : #""git@github.com:steve/bible.git""#
        let error = scenario == .failed && state == "failed"
            ? #""Couldn’t push to git@github.com:steve/bible.git: the remote rejected the push (fetch first).""#
            : "null"
        let skipped = scenario == .synced ? #"[{"path":"files/raw/keynote-take-3.mov","size":734003200}]"# : "[]"
        let head = scenario == .notSetUp || scenario == .cloning ? "null" : #""9c2f1e7d3b0a4c5e6f708192a3b4c5d6e7f80912""#
        return #"{"remote":\#(remote),"path":"/Users/steve/Happy/Bible","state":"\#(state)","head":\#(head),"syncedAt":\#(syncedAt.map(String.init) ?? "null"),"error":\#(error),"mergeTaskId":null,"skipped":\#(skipped),"updatedAt":\#(updatedAt)}"#
    }

    /// One directory level, folders and files alike, sorted by name.
    private func tree(_ folder: String) -> String? {
        let prefix = folder.isEmpty ? "" : folder + "/"
        var entries: [String: String] = [:]
        for (path, file) in files where path.hasPrefix(prefix) {
            let rest = path.dropFirst(prefix.count)
            if let slash = rest.firstIndex(of: "/") {
                let name = String(rest[..<slash])
                entries[name] = #"{"name":"\#(name)","path":"\#(prefix + name)","type":"directory","size":0,"modified":\#(file.modified)}"#
            } else {
                entries[String(rest)] = #"{"name":"\#(rest)","path":"\#(path)","type":"file","size":\#(file.bytes.count),"modified":\#(file.modified)}"#
            }
        }
        guard !entries.isEmpty || folder.isEmpty else { return nil }
        return #"{"entries":[\#(entries.keys.sorted().compactMap { entries[$0] }.joined(separator: ","))],"nextCursor":null}"#
    }

    private func query(_ path: String) -> [String: String] {
        guard let components = URLComponents(string: "http://daemon" + path) else { return [:] }
        return Dictionary((components.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
    }

    func request(method: String, path: String, credential: String, body: Data?, headers: [String: String]) async throws -> HTTP1Response {
        func ok(_ text: String) -> HTTP1Response { HTTP1Response(status: 200, body: Data(text.utf8)) }
        func refused(_ status: Int, _ code: String, _ message: String) -> HTTP1Response {
            HTTP1Response(status: status, body: Data(#"{"error":"\#(message)","code":"\#(code)"}"#.utf8))
        }
        let route = path.split(separator: "?", maxSplits: 1).first.map(String.init) ?? path
        switch (method, route) {
        case ("GET", "/v0/health"):
            return ok(Self.health)
        case ("GET", "/v0/bootstrap/desktop"):
            return ok(#"{"cursor":"c1","health":\#(Self.health),"profile":{"userId":null,"name":"Steve"},"userSettings":[],"projects":[],"workspaces":[],"bots":[],"tasks":[],"taskMemberships":[],"surfaces":[]}"#)
        case ("GET", "/v0/bible"):
            return ok(#"{"bible":\#(status())}"#)
        case ("GET", "/v0/bible/file-tree"):
            if scenario == .notSetUp { return refused(409, "conflict", "No Bible is connected on this computer.") }
            if scenario == .cloning { return refused(409, "conflict", "The Bible has not been cloned yet.") }
            guard let listing = tree(query(path)["path"] ?? "") else { return refused(404, "not_found", "The folder was not found.") }
            return ok(listing)
        case ("GET", "/v0/bible/file"):
            guard let file = files[query(path)["path"] ?? ""] else { return refused(404, "not_found", "The file was not found.") }
            return ok(#"{"content":"\#(file.bytes.base64EncodedString())","hash":"h\#(file.bytes.count)"}"#)
        case ("PUT", "/v0/bible/file"):
            guard let body, let value = try? JSONValue.decode(body), let target = value["path"]?.stringValue,
                  let bytes = value["content"]?.stringValue.flatMap({ Data(base64Encoded: $0) }) else {
                return refused(400, "invalid_request", "The write was not understood.")
            }
            if scenario == .notSetUp { return refused(409, "conflict", "No Bible is connected on this computer.") }
            if files[target] != nil, value["expectedHash"] == .null { return refused(409, "hash_mismatch", "The file changed.") }
            files[target] = File(bytes: bytes, modified: Self.now())
            Task { await self.committed(target) }
            return ok(#"{"hash":"h\#(bytes.count)"}"#)
        default:
            return refused(404, "not_found", "Not here.")
        }
    }

    /// What a computer journals after a write: the folder changed, then
    /// the sync runs and settles.
    private func committed(_ path: String) async {
        publish("files.updated", #"{"workspaceId":"bible","paths":["\#(path)"]}"#)
        try? await Task.sleep(for: .milliseconds(300))
        state = "syncing"
        updatedAt = Self.now()
        publish("bible.updated", #"{"bible":\#(status())}"#)
        try? await Task.sleep(for: .seconds(1.5))
        state = "synced"
        syncedAt = Self.now()
        updatedAt = Self.now()
        publish("bible.updated", #"{"bible":\#(status())}"#)
    }

    private func publish(_ type: String, _ payload: String) {
        cursor += 1
        let event = #"{"cursor":"cursor-\#(cursor)","type":"\#(type)","occurredAt":\#(Self.now()),"payload":\#(payload)}"#
        for stream in streams { stream.yield(Data("id: cursor-\(cursor)\nevent: \(type)\ndata: \(event)\n\n".utf8)) }
    }

    func stream(path: String, credential: String, headers: [String: String]) async throws -> HTTP1Stream {
        let (body, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
        streams.append(continuation)
        continuation.yield(Data("event: hello\ndata: {\"cursor\":\"cursor-1\",\"resumed\":true}\n\n".utf8))
        return HTTP1Stream(status: 200, body: body)
    }

    func reset() async {}
    func close() async {}

    static let rules = """
    # Rules

    This Bible is where notes and files live for every agent on every computer. Read this before writing here.

    ## Folders

    - **inbox/** — anything saved from the phone lands here first. Sort it into a folder when you can.
    - **notes/** — plans, meeting notes and anything worth keeping, one Markdown file each.
    - **files/** — documents, slides and spreadsheets.

    ## Names

    File names are lowercase words joined by hyphens: `hermit-roadmap.md`, not `Hermit Roadmap.md`.

    ## Large files

    Files over 50 MB are not synced. Keep them where they are and link to them instead.
    """

    static let call = """
    # Call with Ania

    - The Bible should take notes from the phone without opening a laptop.
    - Agree on a folder for receipts before tax season.
    - Follow up on the **keynote draft** by Friday.
    """

    static let roadmap = """
    # Hermit roadmap

    The phone saves straight into the Bible, and every computer has it a minute later.

    ![The sketch from Monday](roadmap-sketch.jpg)

    ## This month

    1. Notes and photos from the phone land in `inbox/`.
    2. Agents sort the inbox once a day, as `RULES.md` asks.
    3. Large recordings stay where they are and are linked instead.

    > Keep it boring: one repository, plain Markdown, git underneath.
    """
}

/// Settings › Bible over `BibleDaemon` (`-screen bible`):
/// - `-scenario synced|notSetUp|failed|cloning` picks the computer's Bible;
/// - `-open settings|bible|folder|file|picture|note|save` picks the screen:
///   the computer's settings (the Bible row), the Bible's own page, a
///   folder (`-folder <path>`, `notes` by default), a Markdown note, a
///   picture, a new note being written, or that note saved twice and the
///   inbox both landed in;
/// - `-snapshot <name>` writes the screen to Documents/<name>.png once it
///   settles (after `-wait` seconds, 4 by default).
@MainActor
final class BibleHarness {
    private var account: AccountController?

    init(window: HarnessWindow, arguments: [String]) {
        Task { await open(window: window, arguments: arguments) }
    }

    private func open(window: HarnessWindow, arguments: [String]) async {
        func value(_ flag: String) -> String? { arguments.firstIndex(of: flag).flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil } }
        let scenario = value("-scenario").flatMap(BibleDaemon.Scenario.init(rawValue:)) ?? .synced
        let daemon = BibleDaemon(scenario: scenario, picture: Self.picture())
        let account = AccountController(
            serverConfig: ServerConfig(storage: InMemoryKeyValueStore()), clientID: "ios/bible",
            credentialStore: InMemoryCredentialStore(), storeDirectory: nil,
            agentConnectionCredentialStore: InMemoryAgentConnectionCredentialStore(), agentTransport: { _ in daemon },
            rnServerImport: { .confirmed(ServerConfig.defaultServerURL) }, transport: BibleOffline(), connector: BibleNoSocket()
        )
        self.account = account
        if arguments.contains("-dark") { window.overrideUserInterfaceStyle = .dark }
        let open = value("-open") ?? "bible"
        do {
            let connection = try await account.agentConnections.add(
                AgentConnectionCredentials(address: "studio.local", port: 7777, deviceID: "bible", deviceToken: "harness"), name: "Studio Mac")
            let context = AppContext(account: account, variant: .development, version: "bible")
            guard let session = Session.session(for: connection.id, context: context) else { return }
            let bible = BibleViewController(session: session)
            let root: UIViewController = open == "settings" ? SettingsViewController(context: context, computer: connection.id) : bible
            let navigation = UINavigationController(rootViewController: root)
            AppCoordinator.applyAppearance(to: navigation.navigationBar)
            window.rootViewController = navigation
            window.layoutIfNeeded()
            try? await Task.sleep(for: .seconds(1.5))
            switch open {
            case "folder":
                let path = value("-folder") ?? "notes"
                bible.openFolder(BibleTreeEntry(name: (path as NSString).lastPathComponent, path: path, type: "directory", size: 0, modified: 0))
            case "file", "picture":
                let folder = try await session.client.bibleTree("notes", limit: 500).entries
                let name = open == "file" ? "notes/hermit-roadmap.md" : "notes/whiteboard.jpg"
                guard let entry = folder.first(where: { $0.path == name }) else { return }
                bible.openFile(entry, in: folder)
            case "note", "save":
                bible.newNote()
                try? await Task.sleep(for: .seconds(0.8))
                guard let note = navigation.topViewController as? BibleNoteViewController else { return }
                note.titleField.text = "Groceries for Sunday"
                note.bodyView.text = "- Sourdough from the bakery on Długa\n- Oranges, lemons\n- Coffee beans (the Ethiopian one)"
                note.bodyView.delegate?.textViewDidChange?(note.bodyView)
                guard open == "save" else { break }
                note.save()
                try? await Task.sleep(for: .seconds(1.2))
                // The same title again: the computer keeps both.
                bible.newNote()
                try? await Task.sleep(for: .seconds(0.8))
                if let again = navigation.topViewController as? BibleNoteViewController {
                    again.titleField.text = "Groceries for Sunday"
                    again.bodyView.text = "Forgot the milk."
                    again.save()
                }
                try? await Task.sleep(for: .seconds(1.2))
                if let name = value("-snapshot") { snapshot(window, "\(name)-root") }
                bible.openFolder(BibleTreeEntry(name: "inbox", path: "inbox", type: "directory", size: 0, modified: 0))
            default:
                break
            }
            try? await Task.sleep(for: .seconds(Double(value("-wait") ?? "") ?? 4))
            if let name = value("-snapshot") { snapshot(window, name) }
            print("BIBLE ready \(scenario.rawValue) \(open)")
        } catch {
            print("BIBLE error: \(error)")
        }
    }

    /// A picture to show: a made-up whiteboard sketch, as a JPEG.
    private static func picture() -> Data {
        let size = CGSize(width: 1200, height: 800)
        let image = UIGraphicsImageRenderer(size: size).image { context in
            UIColor(white: 0.97, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let colors: [UIColor] = [.systemBlue, .systemOrange, .systemGreen]
            for (index, color) in colors.enumerated() {
                let box = CGRect(x: 120 + CGFloat(index) * 340, y: 260, width: 260, height: 180)
                color.withAlphaComponent(0.18).setFill()
                UIBezierPath(roundedRect: box, cornerRadius: 24).fill()
                color.setStroke()
                let outline = UIBezierPath(roundedRect: box, cornerRadius: 24)
                outline.lineWidth = 6
                outline.stroke()
                if index < colors.count - 1 {
                    let arrow = UIBezierPath()
                    arrow.move(to: CGPoint(x: box.maxX + 10, y: box.midY))
                    arrow.addLine(to: CGPoint(x: box.maxX + 70, y: box.midY))
                    arrow.lineWidth = 6
                    UIColor.darkGray.setStroke()
                    arrow.stroke()
                }
            }
            let words = ["Phone", "Bible", "Agents"]
            for (index, word) in words.enumerated() {
                let text = NSAttributedString(string: word, attributes: [.font: UIFont.boldSystemFont(ofSize: 44), .foregroundColor: UIColor.darkGray])
                let measured = text.size()
                text.draw(at: CGPoint(x: 120 + CGFloat(index) * 340 + (260 - measured.width) / 2, y: 350 - measured.height / 2))
            }
        }
        return image.jpegData(compressionQuality: 0.85) ?? Data()
    }

    private func snapshot(_ window: UIWindow, _ name: String) {
        window.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        guard let data = image.pngData(), let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let url = documents.appendingPathComponent("\(name).png")
        try? data.write(to: url)
        print("BIBLE snapshot \(url.path)")
    }
}
#endif
