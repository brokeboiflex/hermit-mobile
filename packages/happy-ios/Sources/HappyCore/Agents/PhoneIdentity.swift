import Foundation

/// This phone's stable `phoneId` for the device map (`PUT /v0/mesh/phone`),
/// generated once and kept in its own Keychain item (never synced to iCloud
/// Keychain, never touching `auth_credentials`).
public final class PhoneIdentity: Sendable {
    public static let service = "happy-ios:phone-id"
    public static let key = "phone_id"
    public static let accessibility = KeychainAccessibility.afterFirstUnlockThisDeviceOnly

    private let backend: any KeychainBackend
    private let makeID: @Sendable () -> String
    private let lock = NSLock()
    private nonisolated(unsafe) var cached: String?

    public init(backend: any KeychainBackend, makeID: @escaping @Sendable () -> String = { "p\(ClientID.make())" }) {
        self.backend = backend
        self.makeID = makeID
    }

    public var query: KeychainItemQuery {
        let data = Data(Self.key.utf8)
        return KeychainItemQuery(service: Self.service, account: data, generic: data)
    }

    /// Reads the stored `phoneId`, generating and persisting one on first use.
    public func read() throws -> String {
        if let cached = lock.withLock({ cached }) { return cached }
        if let data = try backend.copyData(query),
           let value = String(data: data, encoding: .utf8),
           Self.isValid(value) {
            lock.withLock { cached = value }
            return value
        }
        let generated = makeID()
        let data = Data(generated.utf8)
        switch try backend.add(query, data: data, accessibility: Self.accessibility) {
        case .added:
            break
        case .duplicate:
            if let existingData = try backend.copyData(query),
               let existing = String(data: existingData, encoding: .utf8),
               Self.isValid(existing) {
                lock.withLock { cached = existing }
                return existing
            }
            try backend.update(query, data: data, accessibility: Self.accessibility)
        }
        lock.withLock { cached = generated }
        return generated
    }

    /// Validates `phoneId` per `API.md`: 1–128 printable characters.
    public static func isValid(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 128 else { return false }
        return !value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    /// Sanitizes a phone display name to 1–128 printable characters for `PUT /v0/mesh/phone`.
    public static func sanitizedName(_ raw: String, fallback: String = "iPhone") -> String {
        let cleaned = String(raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = cleaned.isEmpty ? fallback : cleaned
        return String(candidate.prefix(128))
    }
}

/// Thread-safe in-memory `KeychainBackend` for tests and ephemeral `AgentConnections`.
public final class InMemoryKeychainBackend: KeychainBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [KeychainItemQuery: Data] = [:]

    public init() {}

    public func copyData(_ query: KeychainItemQuery) throws -> Data? {
        lock.withLock { storage[query] }
    }

    public func add(_ query: KeychainItemQuery, data: Data, accessibility: KeychainAccessibility) throws -> KeychainAddResult {
        lock.withLock {
            if storage[query] != nil { return .duplicate }
            storage[query] = data
            return .added
        }
    }

    public func update(_ query: KeychainItemQuery, data: Data) throws {
        lock.withLock { storage[query] = data }
    }

    public func delete(_ query: KeychainItemQuery) {
        _ = lock.withLock { storage.removeValue(forKey: query) }
    }
}
