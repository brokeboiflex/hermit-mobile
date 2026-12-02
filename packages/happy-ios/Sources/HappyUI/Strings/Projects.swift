import Foundation
import HappyCore

extension Strings {
    /// Home's projects (`HomeProjects`) and the New Project sheet
    /// (`ProjectAdding`). Not in happy-app's catalogs: every language's are
    /// in `TranslationCatalog.nativeSources` (`projectsSources`). They say
    /// "folder", "project" and "computer", never what the computer's API
    /// calls them (workspace, daemon, registered).
    enum Projects {
        private static func word(_ key: String, _ english: String) -> String {
            localized("native.projects.\(key)", english)
        }

        private static func word(_ key: String, _ values: [String: TranslationValue], _ english: String) -> String {
            localized("native.projects.\(key)", values, english)
        }

        // MARK: Home

        static var heading: String { word("heading", "Projects") }
        static var newProject: String { word("newProject", "New Project") }
        static func newChat(in name: String) -> String { word("newChatIn", ["name": .text(name)], "New chat in \(name)") }
        static var folded: String { word("folded", "Folded") }
        static var unfolded: String { word("unfolded", "Unfolded") }
        static func foldState(_ folded: Bool) -> String { folded ? Self.folded : unfolded }

        /// What VoiceOver calls the button at a row's end.
        static func actionName(_ action: Row.TrailingAction, row: String) -> String {
            switch action {
            case .compose: newChat(in: row)
            case .add: newProject
            }
        }

        // MARK: A new chat in a project

        static var chatNote: String { word("chatNote", "A new chat in this project. It works in the project’s folder on the computer.") }
        static var worktreeChatNote: String { word("worktreeChatNote", "A new chat in this worktree. It works in the worktree’s folder on the computer.") }

        // MARK: The sheet's ways

        static func on(_ computer: String) -> String { word("on", ["computer": .text(computer)], "On \(computer)") }
        static var chooseFolder: String { word("chooseFolder", "Choose a Folder") }
        static var chooseFolderNote: String { word("chooseFolderNote", "Make a folder that is already on the computer a project.") }
        static var newFolder: String { word("newFolder", "New Folder") }
        static var newFolderNote: String { word("newFolderNote", "Make an empty folder and start the project in it.") }
        static var clone: String { word("clone", "Clone from GitHub") }
        static var cloneNote: String { word("cloneNote", "Copy a repository from GitHub to the computer.") }

        // MARK: Folders

        static var loading: String { word("loading", "Loading…") }
        static var failed: String { word("failed", "Couldn’t list this folder. Tap to retry.") }
        static var useFolder: String { word("useFolder", "Use This Folder") }
        static var newFolderHere: String { word("newFolderHere", "New Folder Here") }
        static var enclosing: String { word("enclosing", "Enclosing Folder") }
        static var folders: String { word("folders", "Folders") }
        static var noFolders: String { word("noFolders", "No folders inside") }
        static var truncated: String { word("truncated", "Only the first folders are listed.") }
        static var isProject: String { word("isProject", "Project") }
        static var git: String { word("git", "Git") }

        // MARK: Naming

        static var name: String { word("name", "Name") }
        static var namePlaceholder: String { word("namePlaceholder", "Folder name") }
        static func madeIn(_ path: String) -> String { word("madeIn", ["path": .text(path)], "Made in \(path), then opened as a project.") }
        static var nameProblem: String { word("nameProblem", "A folder’s name can’t be empty or hold “/”.") }
        static var create: String { word("create", "Create") }

        static var repository: String { word("repository", "Repository") }
        static var repositoryPlaceholder: String { word("repositoryPlaceholder", "owner/name") }
        static func clonesOn(_ computer: String) -> String {
            word("clonesOn", ["computer": .text(computer)], "\(computer) clones it with its own Git sign-in. A public repository needs none.")
        }
        static var repositoryProblem: String { word("repositoryProblem", "Type it as owner/name, or paste its GitHub address.") }
        static var cloneAction: String { word("cloneAction", "Clone") }

        // MARK: Done

        static var added: String { word("added", "Project Added") }
        static var already: String { word("already", "Already a Project") }
        static var cloning: String { word("cloning", "Cloning") }
        static var startChat: String { word("startChat", "Start a Chat") }
        static var foldersInside: String { word("foldersInside", "Folders Inside") }
        static var addedNote: String { word("addedNote", "It’s on home, under Projects.") }
        static var cloningNote: String { word("cloningNote", "It’s on home, under Projects, and ready once the clone has landed.") }
        static var setupFailed: String { word("setupFailed", "Setting it up on the computer failed.") }

        static var failedTitle: String { word("failedTitle", "Couldn’t Add the Project") }
        static var noAnswer: String { word("noAnswer", "The computer didn’t answer. Try again.") }
        static var foldersUnavailable: String { word("foldersUnavailable", "Update Hermit Agent on the computer to pick its folders from here.") }
    }
}
