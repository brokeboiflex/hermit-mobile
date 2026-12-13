import Foundation
import XCTest
@testable import HappyCore

/// Settings › Devices' words (`TranslationCatalog.devicesSources`) in
/// every language the app speaks.
final class DevicesTranslationTests: XCTestCase {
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
        let sources = TranslationCatalog.devicesSources
        let english = sources["en"] ?? [:]
        XCTAssertEqual(Set(sources.keys), Set(AppLanguage.supported.map(\.code)))
        XCTAssertEqual(english.count, 100)
        for language in AppLanguage.supported.map(\.code) {
            let words = sources[language] ?? [:]
            let catalog = TranslationCatalog.catalog(for: language)
            XCTAssertEqual(Set(words.keys), Set(english.keys), language)
            for (key, text) in words {
                XCTAssertTrue(key.hasPrefix("native.devices."), key)
                XCTAssertFalse(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(language) \(key)")
                XCTAssertEqual(Self.parameters(text), Self.parameters(english[key] ?? ""), "\(language) \(key)")
                if Self.parameters(text).isEmpty { XCTAssertEqual(catalog(key), text, "\(language) \(key)") }
            }
            if language != "en" {
                for key in ["title", "linkedComputers", "noLinkedNote", "asleep", "wakeSentFrom", "reasonNoConnection", "processor", "bothWays", "linkPhoneOnly", "linkPhoneAndComputers", "fullTrustNote", "unlinkAll", "removePhone"] {
                    XCTAssertNotEqual(words["native.devices.\(key)"], english["native.devices.\(key)"], "\(language) \(key) is English")
                }
            }
        }
    }

    /// The page says "devices" and "computers": never what the computer's
    /// API calls them.
    func testThePageNeverSaysWhatTheComputerCallsThem() {
        for (key, text) in TranslationCatalog.devicesSources["en"] ?? [:] {
            for word in ["mesh", "node", "peer", "daemon", "magic packet", "subnet"] {
                XCTAssertFalse(text.lowercased().contains(word), "\(key) says \(word): \(text)")
            }
        }
    }

    /// "N cores" takes the form the count asks for in the language.
    func testCoresAgreeWithTheirCount() {
        func cores(_ language: String, _ count: Int) -> String {
            TranslationCatalog.catalog(for: language)("native.devices.cores.\(TranslationCatalog.pluralCategory(language: language, count: count))", ["count": .number(count)])
        }
        XCTAssertEqual(cores("en", 1), "1 core")
        XCTAssertEqual(cores("en", 10), "10 cores")
        XCTAssertEqual(cores("pl", 1), "1 rdzeń")
        XCTAssertEqual(cores("pl", 4), "4 rdzenie")
        XCTAssertEqual(cores("pl", 10), "10 rdzeni")
        XCTAssertEqual(cores("pl", 32), "32 rdzenie")
        XCTAssertEqual(cores("ru", 1), "1 ядро")
        XCTAssertEqual(cores("ru", 4), "4 ядра")
        XCTAssertEqual(cores("ru", 14), "14 ядер")
        XCTAssertEqual(cores("ja", 8), "8 コア")
        XCTAssertEqual(TranslationCatalog.catalog(for: "pl")("native.devices.wakeSentFrom", ["computers": "Studio Mac"]),
                       "Sygnał wybudzenia wysłał: Studio Mac. Zanim komputer będzie online, może minąć minuta.")
    }
}
