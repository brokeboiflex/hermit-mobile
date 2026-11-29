import Foundation
import HappyWire
import XCTest
@testable import HappyCore
#if canImport(Network)
import Network
#endif

/// Why a pairing ended, as its screen says it (`PairingFailure`): a code
/// with an HTTPS address names what is wrong with reaching it, and a
/// connection the phone couldn't keep is not "could not reach the agent".
final class PairingFailureTests: XCTestCase {
    private func link(_ bundle: String) throws -> PairingLink {
        try PairingLink(PairingLink.prefix + CanonicalBase64URL.encode(Data(bundle.utf8)), now: Date(timeIntervalSince1970: 1_000))
    }

    private var token: String { CanonicalBase64URL.encode(Data(repeating: 7, count: 32)) }
    /// A code with an HTTPS address, as a computer behind the person's own TLS shows it.
    private func https() throws -> PairingLink {
        try link(#"{"v":2,"u":"https://studio.tailnet.example:8443","t":"\#(token)","n":"Studio Mac","e":2000000}"#)
    }
    private func tailcat() throws -> PairingLink {
        try link(#"{"v":1,"a":"tcEXAMPLE","p":24781,"t":"\#(token)","n":"Studio Mac","e":2000000}"#)
    }

    func testTheExchangesOwnRefusalsKeepTheirWords() throws {
        for error in [PairingError.expired, .rejected, .invalidProof, .turnedOff, .unavailable] {
            XCTAssertEqual(PairingFailure(error, link: try https()), .pairing(error))
            XCTAssertEqual(PairingFailure(error, link: try tailcat()), .pairing(error))
        }
    }

    /// The computer accepted the phone; the Keychain refused to keep it.
    func testAConnectionThePhoneCouldNotSaveSaysTheKeychainsStatus() throws {
        XCTAssertEqual(PairingFailure(KeychainStatusError(-34018), link: try https()), .notSaved(status: -34018))
        XCTAssertEqual(PairingFailure(KeychainStatusError(-25308), link: try tailcat()), .notSaved(status: -25308))
    }

    #if canImport(Network)
    func testAnHTTPSAddressSaysWhatIsWrongWithReachingIt() throws {
        let link = try https()
        XCTAssertEqual(PairingFailure(NWError.tls(-9807), link: link), .insecure(host: "studio.tailnet.example:8443", status: -9807))
        XCTAssertEqual(PairingFailure(NWError.dns(-65554), link: link), .notFound(host: "studio.tailnet.example:8443"))
        XCTAssertEqual(PairingFailure(NWError.posix(.ECONNREFUSED), link: link), .noAnswer(host: "studio.tailnet.example:8443"))
        XCTAssertEqual(PairingFailure(NWError.posix(.ETIMEDOUT), link: link), .noAnswer(host: "studio.tailnet.example:8443"))
    }

    /// A code without an HTTPS address has no host to name.
    func testACodeWithoutAnHTTPSAddressStaysUnavailable() throws {
        XCTAssertEqual(PairingFailure(NWError.posix(.ECONNREFUSED), link: try tailcat()), .unavailable)
        XCTAssertEqual(PairingFailure(NWError.tls(-9807), link: try tailcat()), .unavailable)
    }
    #endif

    /// The failures' words (`TranslationCatalog.pairingFailureSources`) in
    /// every language the app speaks, with English's parameters.
    func testEveryLanguageSaysTheFailures() async {
        // Decoding is off-main work; Debug builds stop if it happens on the main thread.
        for language in AppLanguage.supported.map(\.code) { _ = await TranslationCatalog.load(language) }
        func parameters(_ text: String) -> [String] {
            let regex = try! NSRegularExpression(pattern: #"\$\{(\w+)\}"#)
            return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range(at: 1), in: text).map { String(text[$0]) } }.sorted()
        }
        let sources = TranslationCatalog.pairingFailureSources
        let english = sources["en"] ?? [:]
        XCTAssertEqual(Set(sources.keys), Set(AppLanguage.supported.map(\.code)))
        XCTAssertEqual(Set(english.keys), Set(["notSaved", "insecure", "notFound", "noAnswer"].map { "native.pairingFailure.\($0)" }))
        for language in AppLanguage.supported.map(\.code) {
            let words = sources[language] ?? [:]
            XCTAssertEqual(Set(words.keys), Set(english.keys), language)
            for (key, text) in words {
                XCTAssertFalse(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(language) \(key)")
                XCTAssertEqual(parameters(text), parameters(english[key] ?? ""), "\(language) \(key)")
                if language != "en" { XCTAssertNotEqual(text, english[key], "\(language) \(key) is English") }
            }
        }
        let polish = TranslationCatalog.catalog(for: "pl")("native.pairingFailure.notFound", ["host": "studio.tailnet.example"])
        XCTAssertEqual(polish, "Ten telefon nie może znaleźć studio.tailnet.example. Sprawdź, czy telefon jest w tej samej sieci prywatnej co komputer.")
    }

    func testAnythingElseIsUnavailable() throws {
        XCTAssertEqual(PairingFailure(URLError(.badServerResponse), link: try https()), .unavailable)
        XCTAssertEqual(PairingFailure(CancellationError(), link: try tailcat()), .unavailable)
    }
}
