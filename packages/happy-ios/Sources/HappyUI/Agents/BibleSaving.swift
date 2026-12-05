#if canImport(UIKit)
import HappyCore
import HappyIcons
import UIKit

/// Saving into the Bible's inbox from elsewhere in the app: a chat's
/// message from its lift menu, a picture or a recording from the share
/// sheet (`BibleSaveActivity`). Each is a new file in `inbox/`, never over
/// one there (`BibleInbox`). A refusal is said in the computer's words
/// (`BibleViewController.message`); a save is a tap of the haptics and,
/// for VoiceOver, a sentence.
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
                _ = try await client.saveToBibleInbox(name, content: Data(text.utf8))
                saved()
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
            var problems: [String] = []
            for url in files {
                let name = url.lastPathComponent
                do { _ = try await client.saveToBibleInbox(name, file: url) }
                catch { problems.append(BibleViewController.message(error, name: name, computer: computer)) }
            }
            if problems.isEmpty { saved() } else { refused(problems, on: host) }
            done(problems.isEmpty)
        }
    }

    private static func saved() {
        Haptics.play(.renamed)
        UIAccessibility.post(notification: .announcement, argument: Strings.Bible.saved)
    }

    private static func refused(_ problems: [String], on host: UIViewController?) {
        guard var top = host, top.viewIfLoaded?.window != nil else { return }
        while let presented = top.presentedViewController, !presented.isBeingDismissed { top = presented }
        Alerts.show(Strings.Bible.notSavedTitle, problems.joined(separator: "\n\n"), on: top)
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

    /// UIKit asks on the main thread.
    override func perform() {
        MainActor.assumeIsolated {
            BibleSaving.save(files: files, session: session, from: host) { [weak self] saved in
                self?.activityDidFinish(saved)
            }
        }
    }
}
#endif
