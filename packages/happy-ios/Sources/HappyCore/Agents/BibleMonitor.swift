import Foundation
import HappyWire

/// What a Bible page shows: where the Bible stands on the computer, and
/// the one folder the page lists.
public struct Bible: Equatable, Sendable {
    public enum Status: Equatable, Sendable {
        case loading
        /// The computer keeps no Bible: its health has no
        /// `capabilities.bible`, or it lacks the route.
        case unavailable
        /// The first read failed; nothing is known yet. The computer's own
        /// words, when it said any (`Store.describe`).
        case failed(String)
        case ready(BibleStatus)
    }

    public enum Folder: Equatable, Sendable {
        case loading
        /// The computer has no Bible connected, or no copy of it yet (`409`).
        case notReady
        /// The folder is no longer there (`404`).
        case gone
        /// The first read failed; nothing is known yet. The computer's own
        /// words, when it said any.
        case failed(String)
        /// Its entries in the computer's order; `more` when it holds more
        /// than a page shows (`BibleMonitor.most`).
        case ready([BibleTreeEntry], more: Bool)
    }

    public var status: Status
    public var folder: Folder

    public init(status: Status = .loading, folder: Folder = .loading) {
        self.status = status
        self.folder = folder
    }
}

/// The Bible's status and one of its folders while a page shows them: both
/// read when the page opens, then the status replaced by each
/// `bible.updated` (the greater `updatedAt` winning) and the folder read
/// again when a `files.updated` for the Bible names something in it.
/// Nothing here polls. All of it runs off the main thread; the page only
/// draws what `follow` hands it.
public actor BibleMonitor {
    /// The status's and the files' events; only the Bible's files are wanted.
    public static let events = ["bible.updated", "files.updated"]
    /// The workspace `files.updated` names the Bible by.
    public static let workspaceId = "bible"
    /// A folder is read this many entries a request…
    static let pageSize = 500
    /// …up to this many: the page draws every row at once, so a folder
    /// past one page says it holds more rather than drawing thousands.
    public static let most = 500

    private let client: AgentClient
    private let store: Store
    /// The folder shown, relative to the Bible folder; `""` is its own.
    public let path: String
    private var bible = Bible()
    private var continuation: AsyncStream<Bible>.Continuation?
    private var following: Task<Void, Never>?
    /// Which `follow` the work under way belongs to: an answer for an
    /// earlier one is dropped.
    private var generation = 0
    /// The latest folder read: an earlier one that answers late is dropped.
    private var folderRead = 0

    public init(client: AgentClient, store: Store, path: String) {
        self.client = client
        self.store = store
        self.path = path
    }

    /// What is known now, then every change, until whoever follows lets
    /// the stream go or `follow` is asked again. The events are followed
    /// before the first reads, so a change that lands while they are on
    /// their way is not missed.
    public func follow() -> AsyncStream<Bible> {
        end()
        let generation = generation
        let (stream, continuation) = AsyncStream.makeStream(of: Bible.self, bufferingPolicy: .bufferingNewest(1))
        continuation.onTermination = { [weak self] _ in Task { await self?.end(generation) } }
        self.continuation = continuation
        continuation.yield(bible)
        following = Task { [weak self] in await self?.run(generation) }
        return stream
    }

    private func end(_ generation: Int) {
        guard generation == self.generation else { return }
        end()
    }

    private func end() {
        generation += 1
        following?.cancel()
        following = nil
        continuation?.finish()
        continuation = nil
    }

    /// Reads both again: a read that failed, asked for again.
    public func refresh() async {
        guard continuation != nil else { return }
        let generation = generation
        await readStatus(generation)
        await readFolder(generation)
    }

    private func run(_ generation: Int) async {
        let events = await store.events(matching: Self.events, wanted: { envelope in
            envelope["type"]?.stringValue == "bible.updated" || envelope["payload"]?["workspaceId"]?.stringValue == Self.workspaceId
        })
        await readStatus(generation)
        await readFolder(generation)
        for await event in events {
            guard generation == self.generation, !Task.isCancelled else { return }
            switch event {
            case .event(let envelope):
                if envelope["type"]?.stringValue == "bible.updated" {
                    guard let status = Self.status(envelope["payload"]) else { continue }
                    if adopt(status) { await readFolder(generation) }
                } else if Self.touches(envelope["payload"]?["paths"], folder: path) {
                    await readFolder(generation)
                }
            case .resync:
                // Some events may have been missed, or the computer started
                // over: read both whole again, whatever their times.
                await readStatus(generation, fresh: true)
                await readFolder(generation)
            }
        }
    }

    private func readStatus(_ generation: Int, fresh: Bool = false) async {
        var status: BibleStatus?
        do {
            if try await client.servesBible() { status = try await client.bible() }
        } catch AgentClientError.status(404, _, _) {
            // It says it keeps one and lacks the route: an older computer.
            status = nil
        } catch {
            guard generation == self.generation else { return }
            if case .ready = bible.status { return }
            publish(Bible(status: .failed(Store.describe(error)), folder: bible.folder))
            return
        }
        guard generation == self.generation else { return }
        guard let status else {
            held = nil
            publish(Bible(status: .unavailable, folder: .notReady))
            return
        }
        // After a gap the computer may have started over, its times with it.
        if fresh { held = nil }
        adopt(status)
    }

    /// The `updatedAt` of the status shown; nil before one, and after the
    /// stream said some may have been missed.
    private var held: Int64?

    /// The status from a read or an event; an older one is a late arrival
    /// and is dropped. True when the folder may read differently now: the
    /// repository changed, or the folder couldn't be read before.
    @discardableResult
    private func adopt(_ status: BibleStatus) -> Bool {
        #if DEBUG
        dispatchPrecondition(condition: .notOnQueue(.main))
        #endif
        if let held, status.updatedAt < held { return false }
        held = status.updatedAt
        var previous: BibleStatus?
        if case .ready(let shown) = bible.status { previous = shown }
        var next = bible
        next.status = .ready(status)
        publish(next)
        guard let previous else { return false }
        if previous.remote != status.remote { return true }
        switch bible.folder {
        case .notReady, .gone, .failed: return previous.state != status.state
        case .loading, .ready: return false
        }
    }

    private func readFolder(_ generation: Int) async {
        // A computer without a Bible has no folders to read.
        if bible.status == .unavailable { return }
        folderRead += 1
        let ticket = folderRead
        let folder: Bible.Folder
        do {
            var entries: [BibleTreeEntry] = []
            var cursor: String?
            var more = false
            repeat {
                let page = try await client.bibleTree(path, cursor: cursor, limit: Self.pageSize)
                entries += page.entries
                cursor = page.nextCursor
                if cursor != nil, entries.count >= Self.most { more = true; break }
            } while cursor != nil
            folder = .ready(entries, more: more)
        } catch AgentClientError.status(409, _, _) {
            folder = .notReady
        } catch AgentClientError.status(404, _, _) {
            folder = .gone
        } catch {
            guard generation == self.generation, ticket == folderRead else { return }
            // What is known stays; only a first read has nothing to show.
            if case .ready = bible.folder { return }
            folder = .failed(Store.describe(error))
        }
        guard generation == self.generation, ticket == folderRead else { return }
        var next = bible
        next.folder = folder
        publish(next)
    }

    /// Hands the page what changed, and nothing when nothing did.
    private func publish(_ next: Bible) {
        guard next != bible else { return }
        bible = next
        continuation?.yield(next)
    }

    /// Whether a `files.updated` naming `paths` may change what `folder`
    /// lists: something inside it, at any depth (a write deep down may
    /// have made the folders on its way), it itself, or a folder it is in.
    /// No paths (`null`) means the computer couldn't say: any may.
    static func touches(_ paths: JSONValue?, folder: String) -> Bool {
        guard let paths = paths?.arrayValue else { return true }
        if folder.isEmpty { return !paths.isEmpty }
        return paths.contains { value in
            guard let changed = value.stringValue else { return false }
            return changed == folder || changed.hasPrefix(folder + "/") || folder.hasPrefix(changed + "/")
        }
    }

    private static func status(_ payload: JSONValue?) -> BibleStatus? {
        guard let payload, let data = try? JSONEncoder().encode(payload) else { return nil }
        return try? JSONDecoder().decode(BibleStatusResponse.self, from: data).bible
    }
}

/// Saving into the Bible's inbox from the phone: a note typed here, or a
/// file or photo picked. Everything lands in `inbox/` and is never
/// overwritten: a name already there gets `-2`, `-3`, and so on.
public enum BibleInbox {
    public static let folder = "inbox"
    /// The largest file the Bible syncs (50 MB, as the computer counts
    /// them). A larger one stays where it is.
    public static let largest: Int64 = 50 * 1024 * 1024

    /// Why a file wasn't saved, beyond what the computer answered.
    public enum Refusal: Error, Equatable, Sendable {
        /// Over `largest`: the Bible won't sync it.
        case tooLarge
    }

    /// What a save that didn't go tells the person, decided once for every
    /// screen that saves (the app's and the share extension's): the
    /// computer's own words when it said any; the phone's only for what the
    /// phone refused, or when the computer said nothing or couldn't be
    /// reached.
    public enum Problem: Equatable, Sendable {
        /// Over 50 MB: refused on the phone, or `413` without words.
        case tooLarge
        /// The computer's own sentence.
        case words(String)
        /// The pairing was revoked (`401`).
        case revoked
        /// The role may not (`403`) without words.
        case forbidden
        /// `409` without words: the Bible isn't there to write to yet.
        case notReady
        /// Any other refusal without words.
        case refused
        /// No answer.
        case unreachable

        public init(_ error: Error) {
            if case Refusal.tooLarge = error { self = .tooLarge; return }
            if case AgentClientError.status(_, _, let message?) = error, !message.isEmpty { self = .words(message); return }
            switch error {
            case AgentClientError.revoked: self = .revoked
            case AgentClientError.status(413, _, _): self = .tooLarge
            case AgentClientError.status(403, _, _): self = .forbidden
            case AgentClientError.status(409, _, _): self = .notReady
            case is AgentClientError: self = .refused
            default: self = .unreachable
            }
        }
    }

    /// A note's file name: its title in kebab case, `.md`.
    public static func noteName(_ title: String) -> String {
        "\(kebab(title)).md"
    }

    /// A note's text: its title as the first line's heading, then what was
    /// written, ending in one newline.
    public static func noteText(title: String, body: String) -> String {
        let heading = "# \(title.trimmingCharacters(in: .whitespacesAndNewlines))\n"
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? heading : "\(heading)\n\(text)\n"
    }

    /// `title` lowercased, with each run of anything but letters and
    /// digits one `-`, accents dropped; "note" when nothing is left.
    public static func kebab(_ title: String) -> String {
        let folded = title.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil).lowercased()
        var words: [String] = []
        var word = String.UnicodeScalarView()
        for scalar in folded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                word.append(scalar)
            } else if !word.isEmpty {
                words.append(String(word))
                word = String.UnicodeScalarView()
            }
        }
        if !word.isEmpty { words.append(String(word)) }
        var name = ""
        for word in words {
            let next = name.isEmpty ? word : "\(name)-\(word)"
            // A long title makes a name of its first words.
            if next.count > 80 { if name.isEmpty { name = String(word.prefix(80)) }; break }
            name = next
        }
        return name.isEmpty ? "note" : name
    }

    /// A picked file's name as it can be saved: no folder separators, never empty.
    public static func fileName(_ name: String) -> String {
        let cleaned = name.map { "/\\:".contains($0) ? "-" : $0 }
        let trimmed = String(cleaned).trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed == "." || trimmed == ".." ? "file" : trimmed
    }

    /// `name` for the `attempt`th try: itself, then `-2` and on before its extension.
    public static func name(_ name: String, attempt: Int) -> String {
        guard attempt > 1 else { return name }
        let ext = (name as NSString).pathExtension
        let stem = ext.isEmpty ? name : String(name.dropLast(ext.count + 1))
        return ext.isEmpty || stem.isEmpty ? "\(name)-\(attempt)" : "\(stem)-\(attempt).\(ext)"
    }
}

extension AgentClient {
    /// Saves `content` as `inbox/<name>`, or the first of `name-2`,
    /// `name-3`, … not taken, never over a file already there. The path
    /// it was saved at.
    public func saveToBibleInbox(_ name: String, content: Data) async throws -> String {
        guard Int64(content.count) <= BibleInbox.largest else { throw BibleInbox.Refusal.tooLarge }
        return try await saveToBibleInbox(name) { path in
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.withoutEscapingSlashes]
            return try encoder.encode(BibleFileWrite(path: path, content: content.base64EncodedString(), expectedHash: nil))
        }
    }

    /// Saves the file at `url` into the inbox as `name`: refused before it
    /// is read when it is over 50 MB. The body is written to disk a piece
    /// at a time and sent from there (`BibleUploadBody`), so the file is
    /// never in memory whole, as bytes or as base64. `sent` hears how much
    /// of the last body tried has gone out, of `total`.
    public func saveToBibleInbox(_ name: String, file url: URL, sent: (@Sendable (_ sent: Int, _ total: Int) -> Void)? = nil) async throws -> String {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        guard size <= BibleInbox.largest else { throw BibleInbox.Refusal.tooLarge }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("BibleUpload", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // Read and written off the cooperative threads' way: a 50 MB file takes a moment.
        let upload = try await Task.detached(priority: .userInitiated) { try BibleUploadBody(source: url, folder: folder) }.value
        return try await saveToBibleInbox(BibleInbox.fileName(name), sent: sent) { path in try upload.body(path: path) }
    }

    /// The inbox's save: `body` for each name tried, until one isn't taken.
    private func saveToBibleInbox(_ name: String, sent: (@Sendable (Int, Int) -> Void)? = nil, body: (String) throws -> Data) async throws -> String {
        for attempt in 1...100 {
            let path = "\(BibleInbox.folder)/\(BibleInbox.name(name, attempt: attempt))"
            do {
                let data = try body(path)
                let total = data.count
                let progress: (@Sendable (Int) -> Void)? = sent.map { sent in { @Sendable written in sent(written, total) } }
                let response = try await send("PUT", "/v0/bible/file", raw: data, category: .file, sent: progress)
                guard (try? JSONDecoder().decode(BibleFileWritten.self, from: response.body)) != nil else { throw AgentClientError.invalidResponse }
                return path
            } catch AgentClientError.status(409, "hash_mismatch", _) {
                continue
            }
        }
        throw AgentClientError.status(409, code: "hash_mismatch", message: nil)
    }
}

/// `PUT /v0/bible/file`'s answer.
private struct BibleFileWritten: Decodable { var hash: String }

/// A file's `PUT /v0/bible/file` body, `{"content":"<base64>",
/// "expectedHash":null,"path":"<path>"}`, written to a file of its own a
/// piece at a time and read back mapped: memory holds a piece, never the
/// file. Mapped pages read from a file are clean memory, which the system
/// can page out and which doesn't count toward a process's footprint
/// (WWDC 2018, "iOS Memory Deep Dive"); a share extension has little.
/// The path comes last, so another name rewrites only the end.
struct BibleUploadBody {
    /// The body as written so far.
    let file: URL
    /// Its length up to and including `"path":`.
    let head: UInt64

    /// Base64's pieces: whole groups of three bytes, so only the last has padding.
    static let piece = 3 * 256 * 1024

    /// Writes `source` as the body's content into `folder`: refused as
    /// over 50 MB by what it holds, whatever its size said.
    init(source: URL, folder: URL) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        file = folder.appendingPathComponent("body.json")
        guard manager.createFile(atPath: file.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let reader = try FileHandle(forReadingFrom: source)
        defer { try? reader.close() }
        let writer = try FileHandle(forWritingTo: file)
        defer { try? writer.close() }
        try writer.write(contentsOf: Data(#"{"content":""#.utf8))
        var read: Int64 = 0
        while true {
            let chunk = try Self.drained { try reader.read(upToCount: Self.piece) } ?? Data()
            if chunk.isEmpty { break }
            read += Int64(chunk.count)
            guard read <= BibleInbox.largest else { throw BibleInbox.Refusal.tooLarge }
            try writer.write(contentsOf: chunk.base64EncodedData())
        }
        try writer.write(contentsOf: Data(#"","expectedHash":null,"path":"#.utf8))
        head = try writer.offset()
    }

    /// `body` with what it leaves to the autorelease pool let go of at
    /// once, where there is one: a piece read is no longer held after.
    private static func drained<T>(_ body: () throws -> T) rethrows -> T {
        #if canImport(ObjectiveC)
        try autoreleasepool(invoking: body)
        #else
        try body()
        #endif
    }

    /// The whole body for `path`, mapped from its file.
    func body(path: String) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let writer = try FileHandle(forWritingTo: file)
        try writer.truncate(atOffset: head)
        try writer.seekToEnd()
        try writer.write(contentsOf: encoder.encode(path) + Data("}".utf8))
        try writer.close()
        return try Data(contentsOf: file, options: .alwaysMapped)
    }
}
