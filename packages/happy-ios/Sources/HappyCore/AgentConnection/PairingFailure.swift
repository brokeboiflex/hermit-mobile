import Foundation
import HappyWire
#if canImport(Network)
import Network
#endif

/// Why a pairing ended, as far as the phone can tell, so its screen says
/// that and not "could not reach the agent" for everything. A code with an
/// HTTPS address is reached over the person's own TLS, where a certificate
/// the phone doesn't trust, a name it can't find and a port nothing
/// listens on are different things to put right.
public enum PairingFailure: Equatable, Sendable {
    /// The exchange's own refusal: an expired or used code, emoji that
    /// didn't match, an answer that wasn't one.
    case pairing(PairingError)
    /// The computer accepted the phone, and the phone couldn't keep the
    /// connection: its Keychain refused with `status`.
    case notSaved(status: Int32)
    /// The TLS handshake with `host` failed with Secure Transport's
    /// `status`: a certificate the phone doesn't trust, or one for
    /// another address.
    case insecure(host: String, status: Int32)
    /// The phone found no address for `host`.
    case notFound(host: String)
    /// Nothing answered at `host`: nothing listens there, or the way to it is down.
    case noAnswer(host: String)
    /// Anything else, every failure of a code without an HTTPS address included.
    case unavailable

    /// `link` is the code being paired with: only one that carries an
    /// HTTPS address has a host to name.
    public init(_ error: any Error, link: PairingLink) {
        if let error = error as? PairingError {
            self = .pairing(error)
            return
        }
        if let error = error as? KeychainStatusError {
            self = .notSaved(status: error.status)
            return
        }
        #if canImport(Network)
        if let host = link.publicUrl.flatMap({ try? AgentOrigin($0).authority }), let error = error as? NWError {
            switch error {
            case .tls(let status): self = .insecure(host: host, status: status)
            case .dns: self = .notFound(host: host)
            case .posix: self = .noAnswer(host: host)
            default: self = .unavailable
            }
            return
        }
        #endif
        self = .unavailable
    }
}
