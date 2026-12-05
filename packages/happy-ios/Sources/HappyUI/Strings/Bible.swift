import Foundation
import HappyCore

extension Strings {
    /// Settings › Bible: the person's knowledge base on the computer the
    /// phone is connected to, its files, and saving a note, a file or a
    /// photo into its inbox. Not in happy-app's catalogs: every language's
    /// are in `TranslationCatalog.nativeSources` (`bibleSources`).
    enum Bible {
        private static func word(_ key: String, _ english: String) -> String {
            localized("native.bible.\(key)", english)
        }

        private static func word(_ key: String, _ values: [String: TranslationValue], _ english: String) -> String {
            localized("native.bible.\(key)", values, english)
        }

        static var title: String { word("title", "Bible") }
        static var loading: String { word("loading", "Loading…") }
        static var failed: String { word("failed", "Couldn’t read the Bible. Tap to retry.") }
        static var unavailable: String { word("unavailable", "The Bible isn’t available on this computer.") }
        static var notSetUp: String { word("notSetUp", "No Bible yet") }
        static var notSetUpNote: String { word("notSetUpNote", "The Bible is set up on the computer, in Hermit Desktop under Settings › Bible.") }

        static func state(_ state: BibleSyncState) -> String {
            switch state {
            case .synced: word("synced", "Synced")
            case .syncing: word("syncing", "Syncing…")
            case .cloning: word("cloning", "Copying the Bible…")
            case .merging: word("merging", "Merging changes…")
            case .failed: word("syncFailed", "Couldn’t sync")
            case .disconnected: word("disconnected", "Not connected")
            }
        }
        /// `when`: how long ago, as `Strings.UserProfile.ago` says it.
        static func lastSynced(_ when: String) -> String { word("lastSynced", ["when": .text(when)], "Last synced · \(when)") }
        static var neverSynced: String { word("neverSynced", "Not synced yet") }
        static var mergingNote: String { word("mergingNote", "An agent is combining changes made on two computers.") }
        /// `files`: the names of the files over 50 MB, joined.
        static func skipped(_ files: String) -> String {
            word("skipped", ["files": .text(files)], "Over 50 MB, so not synced: \(files). Keep files that large where they are.")
        }

        static var files: String { word("files", "Files") }
        static var empty: String { word("empty", "Nothing here yet") }
        static var folderFailed: String { word("folderFailed", "Couldn’t read this folder. Tap to retry.") }
        static var folderGone: String { word("folderGone", "This folder is no longer in the Bible.") }
        static var fileGone: String { word("fileGone", "This file is no longer in the Bible.") }
        static var notCopied: String { word("notCopied", "The files appear here once the computer has its copy.") }
        static var more: String { word("more", "This folder holds more than the phone shows.") }

        static var add: String { word("add", "Add to the Bible") }
        static var inboxNote: String { word("inboxNote", "Saved in the Bible’s inbox folder") }
        static var newNote: String { word("newNote", "New Note") }
        static var addFile: String { word("addFile", "Add File") }
        static var addPhotos: String { word("addPhotos", "Add Photos or Videos") }
        static var saving: String { word("saving", "Saving…") }
        static var notSavedTitle: String { word("notSavedTitle", "Couldn’t save to the Bible") }
        /// `name`: the file's.
        static func tooLarge(_ name: String) -> String {
            word("tooLarge", ["name": .text(name)], "\(name) is over 50 MB, so the Bible won’t sync it. Keep it where it is.")
        }
        static var notReady: String { word("notReady", "The Bible isn’t ready on this computer yet.") }
        /// `name`: the connected computer's.
        static func unreachable(_ name: String) -> String {
            word("unreachable", ["name": .text(name)], "This phone couldn’t reach \(name). Try again when it’s back.")
        }
        static func refused(_ name: String) -> String { word("refused", ["name": .text(name)], "\(name) couldn’t save it.") }

        static var noteTitlePlaceholder: String { word("noteTitlePlaceholder", "Title") }
        static var noteBodyPlaceholder: String { word("noteBodyPlaceholder", "Write your note") }
        static var noteFooter: String { word("noteFooter", "Saved as a Markdown file in the Bible’s inbox folder.") }
        /// In a chat's message menu and the share sheet.
        static var saveToBible: String { word("saveToBible", "Save to Bible") }
        /// Said to VoiceOver once something is saved.
        static var saved: String { word("saved", "Saved to the Bible’s inbox") }
        /// One thing saved, `name` its file's name in the inbox.
        static func savedAs(_ name: String) -> String { word("savedAs", ["name": .text(name)], "Saved to the Bible’s inbox as \(name)") }
        /// A saved message's title when its chat has no name.
        static var chatMessage: String { word("chatMessage", "Chat message") }
        static var discardTitle: String { word("discardTitle", "Discard this note?") }
        static var discard: String { word("discard", "Discard") }
        static var keepEditing: String { word("keepEditing", "Keep Editing") }
    }
}
