import Foundation
import HappyCore
import HappyWire

extension Strings {
    /// What the pairing screen says when a pairing ends (`PairingFailure`).
    /// The exchange's own refusals keep `PairingError`'s words; the ones
    /// here are for a code with an HTTPS address and for a connection the
    /// phone couldn't keep. Every language's are in
    /// `TranslationCatalog.nativeSources` (`pairingFailureSources`).
    enum PairingFailures {
        private static func word(_ key: String, _ values: [String: TranslationValue], _ english: String) -> String {
            localized("native.pairingFailure.\(key)", values, english)
        }

        static func words(_ failure: PairingFailure) -> String {
            switch failure {
            case .pairing(let error):
                error.localizedDescription
            case .notSaved(let status):
                word("notSaved", ["code": .number(Int(status))],
                     "The computer accepted this phone, but the phone couldn’t save the connection (Keychain error \(status)). Remove this phone on the computer, then pair again.")
            case .insecure(let host, let status):
                word("insecure", ["host": .text(host), "code": .number(Int(status))],
                     "This phone couldn’t make a secure connection to \(host) (TLS error \(status)). Its certificate must be one the phone trusts and must name that address.")
            case .notFound(let host):
                word("notFound", ["host": .text(host)],
                     "This phone can’t find \(host). Check that the phone is on the same private network as the computer.")
            case .noAnswer(let host):
                word("noAnswer", ["host": .text(host)],
                     "Nothing answered at \(host). Check that the computer is on and that this address is being served.")
            case .unavailable:
                PairingError.unavailable.localizedDescription
            }
        }
    }
}
