import HappyCore

/// The share extension's words: the app's own (`native.bible.*` and
/// `native.share.*`, every language in `TranslationCatalog.bibleSources`
/// and `shareSources`), in the iPhone's language. The app's
/// `Strings.Bible` says the same Bible keys; this target has no `HappyUI`.
struct ShareWords {
    let catalog: TranslationCatalog?

    private func word(_ key: String, _ values: [String: TranslationValue] = [:]) -> String {
        (catalog ?? .english)("native.bible.\(key)", values)
    }

    private func share(_ key: String, _ values: [String: TranslationValue] = [:]) -> String {
        (catalog ?? .english)("native.share.\(key)", values)
    }

    var saveToBible: String { word("saveToBible") }
    func destination(_ computer: String) -> String { word("shareTo", ["computer": .text(computer)]) }
    var unpaired: String { word("shareUnpaired") }
    var nothing: String { word("shareNothing") }
    var unavailable: String { word("unavailable") }
    var notSetUp: String { word("notSetUp") }
    var notSetUpNote: String { word("notSetUpNote") }
    var saving: String { word("saving") }
    var saved: String { word("saved") }
    func savedAs(_ name: String) -> String { word("savedAs", ["name": .text(name)]) }
    var notSavedTitle: String { word("notSavedTitle") }
    func tooLarge(_ name: String) -> String { word("tooLarge", ["name": .text(name)]) }
    var notReady: String { word("notReady") }
    func unreachable(_ computer: String) -> String { word("unreachable", ["name": .text(computer)]) }
    func refused(_ computer: String) -> String { word("refused", ["name": .text(computer)]) }
    var note: String { word("note") }

    // Sharing to a conversation.
    var title: String { share("title") }
    var search: String { share("search") }
    var newTask: String { share("newTask") }
    var newTaskNote: String { share("newTaskNote") }
    var bots: String { share("bots") }
    var tasks: String { share("tasks") }
    var chats: String { share("chats") }
    var untitled: String { share("untitled") }
    var noMatches: String { share("noMatches") }
    var tryAgain: String { share("tryAgain") }
    var nothingToShare: String { share("nothing") }
    var teamOnly: String { share("teamOnly") }
    func toChat(_ name: String, computer: String) -> String { share("toChat", ["name": .text(name), "computer": .text(computer)]) }
    func toNewTask(_ computer: String) -> String { share("toNewTask", ["computer": .text(computer)]) }
    var messagePlaceholder: String { share("messagePlaceholder") }
    var send: String { share("send") }
    var sending: String { share("sending") }
    var sent: String { share("sent") }
    var notSentTitle: String { share("notSentTitle") }
    func tooLargeToSend(_ name: String) -> String { share("tooLarge", ["name": .text(name)]) }
    func refusedSend(_ computer: String) -> String { share("refused", ["name": .text(computer)]) }
}
