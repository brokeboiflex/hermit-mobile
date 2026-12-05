import HappyCore

/// The share extension's words: the app's own (`native.bible.*`, every
/// language in `TranslationCatalog.bibleSources`), in the iPhone's
/// language. The app's `Strings.Bible` says the same keys; this target has
/// no `HappyUI`.
struct ShareWords {
    let catalog: TranslationCatalog?

    private func word(_ key: String, _ values: [String: TranslationValue] = [:]) -> String {
        (catalog ?? .english)("native.bible.\(key)", values)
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
}
