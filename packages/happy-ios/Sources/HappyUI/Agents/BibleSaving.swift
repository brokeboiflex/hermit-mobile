#if canImport(UIKit)
import HappyCore
import HappyIcons
import UIKit

/// Saving into the Bible's inbox from elsewhere in the app: a chat's
/// message from its lift menu, a picture, a recording or a file from the
/// share sheet (`BibleSaveActivity`). Each is a new file in `inbox/`, never
/// over one there (`BibleInbox`). The screen it was saved from says how it
/// went in a toast under its bar (`Toasts`): where it was saved, or why it
/// wasn't in the computer's own words (`BibleViewController.message`).
@MainActor
enum BibleSaving {
    /// The message as a note: the chat's name its title and its file's
    /// name, the message's Markdown under it.
    static func save(message markdown: String, chat: String, session: Session, from host: UIViewController?) {
        let title = chat.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Strings.Bible.chatMessage : chat
        let name = BibleInbox.noteName(title)
        let text = BibleInbox.noteText(title: title, body: markdown)
        let client = session.client
        let computer = session.computerName
        weak let host = host
        Task {
            do {
                let path = try await client.saveToBibleInbox(name, content: Data(text.utf8))
                saved([path], on: host)
            } catch {
                refused([BibleViewController.message(error, name: name, computer: computer)], on: host)
            }
        }
    }

    /// Files on this phone, each into the inbox under its own name.
    static func save(files: [URL], session: Session, from host: UIViewController?, done: @escaping (Bool) -> Void = { _ in }) {
        let client = session.client
        let computer = session.computerName
        weak let host = host
        Task {
            var paths: [String] = []
            var problems: [String] = []
            for url in files {
                let name = url.lastPathComponent
                do { paths.append(try await client.saveToBibleInbox(name, file: url)) }
                catch { problems.append(BibleViewController.message(error, name: name, computer: computer)) }
            }
            if problems.isEmpty { saved(paths, on: host) } else { refused(problems, on: host) }
            done(problems.isEmpty)
        }
    }

    /// Where the computer keeps a Bible, Save to Bible for a share sheet
    /// opened on `host`; none elsewhere.
    static func activities(_ keepsBible: Bool, session: Session) -> (UIViewController) -> [UIActivity] {
        keepsBible ? { [session] host in [BibleSaveActivity(session: session, host: host)] } : { _ in [] }
    }

    /// Said on the screen it was saved from: the file's name in the inbox
    /// for one, the inbox for several.
    private static func saved(_ paths: [String], on host: UIViewController?) {
        Haptics.play(.renamed)
        let text = paths.count == 1 ? Strings.Bible.savedAs((paths[0] as NSString).lastPathComponent) : Strings.Bible.saved
        guard let host, host.viewIfLoaded?.window != nil else {
            UIAccessibility.post(notification: .announcement, argument: text)
            return
        }
        Toasts.show(text, tone: .confirmation, on: host)
    }

    /// What wasn't saved, in the computer's words, under what failed.
    private static func refused(_ problems: [String], on host: UIViewController?) {
        let text = ([Strings.Bible.notSavedTitle] + problems).joined(separator: "\n")
        guard let host, host.viewIfLoaded?.window != nil else {
            UIAccessibility.post(notification: .announcement, argument: text)
            return
        }
        Toasts.show(text, tone: .warning, on: host)
    }
}

/// "Save to Bible" in the share sheet, where the computer keeps one: the
/// shared files, each into the Bible's inbox. UIKit makes, asks and
/// performs it on the main thread only.
final class BibleSaveActivity: UIActivity, @unchecked Sendable {
    private let session: Session
    private weak var host: UIViewController?
    private var files: [URL] = []

    init(session: Session, host: UIViewController?) {
        self.session = session
        self.host = host
        super.init()
    }

    override class var activityCategory: UIActivity.Category { .action }
    override var activityType: UIActivity.ActivityType? { UIActivity.ActivityType("bible.save") }
    override var activityTitle: String? { Strings.Bible.saveToBible }
    override var activityImage: UIImage? { Glyphs.image("bookmark-outline", size: 24).withRenderingMode(.alwaysTemplate) }

    override func canPerform(withActivityItems activityItems: [Any]) -> Bool {
        activityItems.contains { ($0 as? URL)?.isFileURL == true }
    }

    override func prepare(withActivityItems activityItems: [Any]) {
        files = activityItems.compactMap { $0 as? URL }.filter(\.isFileURL)
    }

    /// UIKit asks on the main thread. The sheet goes at once; the screen
    /// it was opened on says how the save went when it has.
    override func perform() {
        MainActor.assumeIsolated {
            BibleSaving.save(files: files, session: session, from: host)
            activityDidFinish(true)
        }
    }
}
#endif
