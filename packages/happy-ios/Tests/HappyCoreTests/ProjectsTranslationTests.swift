import Foundation
import XCTest
@testable import HappyCore

/// Home's projects and the New Project sheet's words
/// (`TranslationCatalog.projectsSources`) in every language the app speaks.
final class ProjectsTranslationTests: XCTestCase {
    override func setUp() async throws {
        // Decoding is off-main work; Debug builds stop if it happens on the
        // main thread.
        for language in AppLanguage.supported.map(\.code) { _ = await TranslationCatalog.load(language) }
    }

    private static func parameters(_ text: String) -> [String] {
        let regex = try! NSRegularExpression(pattern: #"\$\{(\w+)\}"#)
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range(at: 1), in: text).map { String(text[$0]) } }.sorted()
    }

    /// Every language has every word with English's parameters, the
    /// catalog each language's screens read says them, and only English
    /// is English.
    func testEveryLanguageHasTheWords() {
        let sources = TranslationCatalog.projectsSources
        let english = sources["en"] ?? [:]
        XCTAssertEqual(Set(sources.keys), Set(AppLanguage.supported.map(\.code)))
        XCTAssertEqual(english.count, 45)
        for language in AppLanguage.supported.map(\.code) {
            let words = sources[language] ?? [:]
            let catalog = TranslationCatalog.catalog(for: language)
            XCTAssertEqual(Set(words.keys), Set(english.keys), language)
            for (key, text) in words {
                XCTAssertTrue(key.hasPrefix("native.projects."), key)
                XCTAssertFalse(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(language) \(key)")
                XCTAssertEqual(Self.parameters(text), Self.parameters(english[key] ?? ""), "\(language) \(key)")
                if Self.parameters(text).isEmpty { XCTAssertEqual(catalog(key), text, "\(language) \(key)") }
            }
            // The product keeps its name.
            XCTAssertTrue(words["native.projects.foldersUnavailable"]?.contains("Hermit Agent") == true, language)
            if language != "en" {
                for key in ["heading", "newProject", "chooseFolder", "useFolder", "startChat", "chatNote", "failedTitle"] {
                    XCTAssertNotEqual(words["native.projects.\(key)"], english["native.projects.\(key)"], "\(language) \(key) is English")
                }
            }
        }
        XCTAssertEqual(TranslationCatalog.catalog(for: "pl")("native.projects.newChatIn", ["name": "App"]), "Nowy czat w App")
    }

    /// The person reads folders, projects and computers: never what the
    /// computer's API calls them.
    func testTheWordsNeverSayWhatTheComputerCallsThem() {
        for (key, text) in TranslationCatalog.projectsSources["en"] ?? [:] {
            for word in ["workspace", "daemon", "register", "endpoint", "mesh", "node"] {
                XCTAssertFalse(text.lowercased().contains(word), "\(key) says \(word): \(text)")
            }
        }
    }
}
