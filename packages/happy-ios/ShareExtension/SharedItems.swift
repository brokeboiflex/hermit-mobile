import Foundation
import HappyCore
import UniformTypeIdentifiers

/// One thing another app shared, as the Bible's inbox takes it: a file
/// under its own name, or words (a page's address, a note's text) as a
/// Markdown note named by its title (`BibleInbox`). A conversation takes
/// a note's `words` as the message's own instead.
struct SharedThing: Sendable {
    enum Content: Sendable {
        /// A copy in the extension's own folder.
        case file(URL, size: Int64)
        /// A note's Markdown.
        case note(String)
    }

    /// The name it is saved under, before a taken one gets `-2`.
    var name: String
    var content: Content
    /// A note's words as a message says them: the page's title over its
    /// address, or the text as it was shared.
    var words: String?
}

/// What another app shared (`NSExtensionContext.inputItems`), read into
/// `SharedThing`s. A file is copied out of the callback it only lives in,
/// into the extension's folder, by the file system, never read into
/// memory: a share extension has little. An item that is an address
/// (Safari) is a note of its title and address; words alone (Notes) a
/// note of their own, titled by their first line; anything that is a file
/// (Photos, Files) the file.
@MainActor
enum SharedItems {
    static func read(_ items: [NSExtensionItem], into folder: URL) async -> [SharedThing] {
        var things: [SharedThing] = []
        for item in items {
            let title = item.attributedContentText?.string ?? item.attributedTitle?.string
            var address: URL?
            var words: [String] = []
            for provider in item.attachments ?? [] {
                let attachment = Attachment(provider)
                switch kind(provider) {
                case .file(let type):
                    if let thing = await file(attachment, type: type, into: folder) { things.append(thing) }
                case .address:
                    if let url = await object(attachment, URL.self) {
                        if url.isFileURL, let thing = await copied(url, name: url.lastPathComponent, into: folder) { things.append(thing) } else { address = address ?? url }
                    }
                case .words:
                    if let text = await object(attachment, String.self) { words.append(text) }
                case nil:
                    continue
                }
            }
            if let address {
                things.append(note(title: title, address: address, words: words))
            } else if !words.isEmpty {
                things.append(note(words.joined(separator: "\n\n"), title: title))
            }
        }
        return things
    }

    /// An `NSItemProvider`, which loads on any thread.
    private struct Attachment: @unchecked Sendable {
        let provider: NSItemProvider
        init(_ provider: NSItemProvider) { self.provider = provider }
    }

    private enum Kind {
        case file(UTType)
        case address
        case words
    }

    /// What an attachment is. A picture or a recording is a file; so is
    /// anything that opens in place (a file from Files, text files
    /// included); an address is an address; words that are only words are
    /// a note; any other data is a file.
    private static func kind(_ provider: NSItemProvider) -> Kind? {
        let types = provider.registeredContentTypes
        if let media = types.first(where: { $0.conforms(to: .image) || $0.conforms(to: .audiovisualContent) }) { return .file(media) }
        if let inPlace = provider.registeredContentTypesForOpenInPlace.first(where: { $0.conforms(to: .data) }) { return .file(inPlace) }
        if types.contains(where: { $0.conforms(to: .url) }) { return .address }
        if types.contains(where: { $0.conforms(to: .text) }), provider.canLoadObject(ofClass: String.self) { return .words }
        if let data = types.first(where: { $0.conforms(to: .data) }) { return .file(data) }
        return nil
    }

    private static func file(_ attachment: Attachment, type: UTType, into folder: URL) async -> SharedThing? {
        let suggested = attachment.provider.suggestedName
        return await withCheckedContinuation { continuation in
            _ = attachment.provider.loadFileRepresentation(for: type, openInPlace: false) { url, _, _ in
                guard let url else { return continuation.resume(returning: nil) }
                let ext = url.pathExtension
                let name = suggested.map { ext.isEmpty || $0.hasSuffix(".\(ext)") ? $0 : "\($0).\(ext)" } ?? url.lastPathComponent
                continuation.resume(returning: copy(url, name: name, into: folder))
            }
        }
    }

    private static func copied(_ url: URL, name: String, into folder: URL) async -> SharedThing? {
        await Task.detached(priority: .userInitiated) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            return copy(url, name: name, into: folder)
        }.value
    }

    /// `url` copied into a folder of its own in `folder`, as `name`.
    private nonisolated static func copy(_ url: URL, name: String, into folder: URL) -> SharedThing? {
        let manager = FileManager.default
        let target = folder.appendingPathComponent(UUID().uuidString, isDirectory: true).appendingPathComponent(BibleInbox.fileName(name))
        do {
            try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try manager.copyItem(at: url, to: target)
            let size = (try? target.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            return SharedThing(name: target.lastPathComponent, content: .file(target, size: size))
        } catch {
            return nil
        }
    }

    private static func object<T: _ObjectiveCBridgeable & Sendable>(_ attachment: Attachment, _ type: T.Type) async -> T? where T._ObjectiveCType: NSItemProviderReading {
        await withCheckedContinuation { continuation in
            _ = attachment.provider.loadObject(ofClass: type) { value, _ in continuation.resume(returning: value) }
        }
    }

    /// A page's address as a note: titled by the page (as the sharing app
    /// named it) or its host, the address under the title, then what else
    /// was shared with it.
    static func note(title: String?, address: URL, words: [String]) -> SharedThing {
        let named = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let heading = named.flatMap { $0.isEmpty ? nil : $0 } ?? address.host() ?? address.absoluteString
        let extra = words.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty && $0 != address.absoluteString && $0 != heading }
        let body = ([address.absoluteString] + extra).joined(separator: "\n\n")
        let said = ([named.flatMap { $0.isEmpty ? nil : $0 }].compactMap { $0 } + [address.absoluteString]).joined(separator: "\n") + extra.map { "\n\n\($0)" }.joined()
        return SharedThing(name: BibleInbox.noteName(heading), content: .note(BibleInbox.noteText(title: heading, body: body)), words: said)
    }

    /// Words as a note: titled by the sharing app's title, else their
    /// first line, which then isn't repeated under it.
    static func note(_ text: String, title: String?) -> SharedThing {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            let said = trimmed.hasPrefix(title) ? trimmed : "\(title)\n\n\(trimmed)"
            return SharedThing(name: BibleInbox.noteName(title), content: .note(BibleInbox.noteText(title: title, body: trimmed)), words: said)
        }
        let lines = trimmed.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        let first = lines.first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
        let heading = first.count > 80 ? String(first.prefix(80)) : first
        let body = first.count > 80 ? trimmed : (lines.count > 1 ? String(lines[1]) : "")
        return SharedThing(name: BibleInbox.noteName(heading), content: .note(BibleInbox.noteText(title: heading, body: body)), words: trimmed)
    }
}
