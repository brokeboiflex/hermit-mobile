import Foundation
import XCTest
@testable import HappyCore

/// Settings › Bible's words (`TranslationCatalog.bibleSources`) in every
/// language the app speaks.
final class BibleTranslationTests: XCTestCase {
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
        let sources = TranslationCatalog.bibleSources
        let english = sources["en"] ?? [:]
        XCTAssertEqual(Set(sources.keys), Set(AppLanguage.supported.map(\.code)))
        XCTAssertEqual(english.count, 48)
        for language in AppLanguage.supported.map(\.code) {
            let words = sources[language] ?? [:]
            let catalog = TranslationCatalog.catalog(for: language)
            XCTAssertEqual(Set(words.keys), Set(english.keys), language)
            for (key, text) in words {
                XCTAssertTrue(key.hasPrefix("native.bible."), key)
                XCTAssertFalse(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(language) \(key)")
                XCTAssertEqual(Self.parameters(text), Self.parameters(english[key] ?? ""), "\(language) \(key)")
                if Self.parameters(text).isEmpty { XCTAssertEqual(catalog(key), text, "\(language) \(key)") }
            }
            if language != "en" {
                for key in ["files", "newNote", "saveToBible", "notSavedTitle", "syncFailed", "discard"] {
                    XCTAssertNotEqual(words["native.bible.\(key)"], english["native.bible.\(key)"], "\(language) \(key) is English")
                }
            }
        }
    }

    /// The page says what a person does with their notes: never how the
    /// computer keeps them in sync.
    func testThePageNeverSaysHowTheComputerSyncs() {
        for (key, text) in TranslationCatalog.bibleSources["en"] ?? [:] {
            for word in ["daemon", "node", "peer", "mesh", "commit", "repository", "git"] {
                XCTAssertFalse(text.lowercased().contains(word), "\(key) says \(word): \(text)")
            }
        }
    }
}
