import Foundation
import HappyWire

/// The model services an agent on this phone can use. A new one (a model
/// that runs on the device) is a case here, a provider made for it in
/// `PhoneAgentProviders.make`, and a section in its settings.
public enum PhoneProviderKind: String, Codable, CaseIterable, Sendable {
    /// Anthropic's Messages API, by API key.
    case anthropic
    /// Any endpoint that speaks OpenAI's Chat Completions.
    case compatible = "openai_compatible"

    /// The account's ID in the model catalog (`config.providers`).
    public var providerId: String { rawValue }

    /// The daemon's canonical provider key for the service (`type`).
    public var providerType: String {
        switch self {
        case .anthropic: "claude"
        case .compatible: "openai_compatible"
        }
    }

    /// The account's name in the catalog.
    public var name: String {
        switch self {
        case .anthropic: "Anthropic API"
        case .compatible: "OpenAI-compatible"
        }
    }

    /// Whether the service needs a key to answer at all.
    public var needsKey: Bool { self == .anthropic }

    /// What is offered before the service's own list has been read, and
    /// only then: the list is asked of the service (`models()`), and what
    /// it answers replaces this.
    var fallbackModels: [ModelDescription] {
        switch self {
        case .anthropic: [
            ModelDescription(id: "claude-opus-5-5", name: "Claude Opus 5.5"),
            ModelDescription(id: "claude-sonnet-5-5", name: "Claude Sonnet 5.5"),
            ModelDescription(id: "claude-haiku-5-5", name: "Claude Haiku 5.5"),
        ]
        case .compatible: []
        }
    }
}

/// How the agent on this phone is set up. No key is here: keys are in the
/// Keychain (`PhoneAgentKeys`), and this only ever says whether one is.
public struct PhoneAgentSettings: Codable, Equatable, Sendable {
    public struct Service: Codable, Equatable, Sendable {
        /// Where the service is. Nil is Anthropic's own address; a
        /// compatible endpoint has none until the person gives one.
        public var baseURL: String?
        /// The models the service listed when last asked.
        public var models: [ModelDescription]
        /// A model the person typed in for a server that lists none.
        public var customModel: String?
        /// The model new conversations start on; nil is the first offered.
        public var chosenModel: String?

        public init(baseURL: String? = nil, models: [ModelDescription] = [], customModel: String? = nil, chosenModel: String? = nil) {
            self.baseURL = baseURL
            self.models = models
            self.customModel = customModel
            self.chosenModel = chosenModel
        }
    }

    /// The service new conversations start on.
    public var active: PhoneProviderKind
    public var anthropic: Service
    public var compatible: Service

    public init(active: PhoneProviderKind = .anthropic, anthropic: Service = Service(), compatible: Service = Service()) {
        self.active = active
        self.anthropic = anthropic
        self.compatible = compatible
    }

    public subscript(kind: PhoneProviderKind) -> Service {
        get {
            switch kind {
            case .anthropic: anthropic
            case .compatible: compatible
            }
        }
        set {
            switch kind {
            case .anthropic: anthropic = newValue
            case .compatible: compatible = newValue
            }
        }
    }

    /// What `kind` offers: the service's own list, else the built-in
    /// fallback, with a model the person typed in among them.
    public func offered(_ kind: PhoneProviderKind) -> [ModelDescription] {
        let service = self[kind]
        var models = service.models.isEmpty ? kind.fallbackModels : service.models
        if let custom = service.customModel, !custom.isEmpty, !models.contains(where: { $0.id == custom }) {
            models.insert(ModelDescription(id: custom, name: custom), at: 0)
        }
        return models
    }

    /// The model `kind` starts a conversation on, when it offers any.
    public func startModel(_ kind: PhoneProviderKind) -> ModelDescription? {
        let models = offered(kind)
        return models.first { $0.id == self[kind].chosenModel } ?? models.first
    }

    /// The service as a sentence names it when it fails: "Anthropic", or
    /// the host of the model server the person set.
    public func vendor(_ kind: PhoneProviderKind) -> String {
        switch kind {
        case .anthropic: "Anthropic"
        case .compatible: self[kind].baseURL.flatMap { URL(string: $0)?.host } ?? "The model server"
        }
    }

    /// A model's ID in the catalog: the service's own, under its account,
    /// so two services' models never share one.
    public static func catalogId(_ kind: PhoneProviderKind, _ model: String) -> String { "\(kind.providerId)/\(model)" }

    /// The service's own model ID in a catalog ID of `kind`'s; nil for another's.
    public static func serviceModel(_ kind: PhoneProviderKind, catalogId: String) -> String? {
        let prefix = kind.providerId + "/"
        guard catalogId.hasPrefix(prefix), catalogId.count > prefix.count else { return nil }
        return String(catalogId.dropFirst(prefix.count))
    }
}

/// The model services' API keys: one Keychain item each, under this app's
/// own service, readable after the first unlock, on this device only (never
/// synced, never restored onto another device). A key is read only to make
/// a provider's request and is never written anywhere else: not to the
/// store, a log, the transcript or an error's text.
public struct PhoneAgentKeys: Sendable {
    public static let service = "happy-ios:phone-agent-key"
    private let backend: any AccountKeychainBackend

    public init(backend: any AccountKeychainBackend) {
        self.backend = backend
    }

    private func query(_ kind: PhoneProviderKind) -> KeychainItemQuery {
        let data = Data(kind.rawValue.utf8)
        return KeychainItemQuery(service: Self.service, account: data, generic: data)
    }

    /// The saved key, nil when there is none. Throws when the Keychain
    /// can't be read (locked), which is not the same as no key.
    public func key(_ kind: PhoneProviderKind) throws -> String? {
        guard let data = try backend.copyData(query(kind)) else { return nil }
        let key = String(decoding: data, as: UTF8.self)
        return key.isEmpty ? nil : key
    }

    public func hasKey(_ kind: PhoneProviderKind) -> Bool {
        (try? key(kind)) != nil
    }

    /// Saves `key`, in place of any there.
    public func save(_ key: String, for kind: PhoneProviderKind) throws {
        let data = Data(key.utf8)
        if try backend.add(query(kind), data: data, accessibility: .afterFirstUnlockThisDeviceOnly) == .duplicate {
            try backend.update(query(kind), data: data, accessibility: .afterFirstUnlockThisDeviceOnly)
        }
    }

    public func remove(_ kind: PhoneProviderKind) throws {
        try backend.removeAccount(query(kind))
    }
}

/// The provider for a service as it is set up now.
public enum PhoneAgentProviders {
    /// Throws `ModelProviderError.notConfigured` when the service lacks
    /// what it needs to be asked anything.
    public static func make(_ kind: PhoneProviderKind, settings: PhoneAgentSettings, keys: PhoneAgentKeys, http: any ModelHTTP) throws -> any ModelProvider {
        let service = settings[kind]
        let key: String?
        do { key = try keys.key(kind) }
        catch { throw ModelProviderError.notConfigured("The API key could not be read from the Keychain. Unlock the phone and try again.") }
        switch kind {
        case .anthropic:
            guard let key else { throw ModelProviderError.notConfigured("Add an Anthropic API key in This iPhone's settings to start.") }
            let base = service.baseURL.flatMap { $0.isEmpty ? nil : $0 } ?? AnthropicProvider.defaultBaseURL
            return AnthropicProvider(http: http, baseURL: base, key: key)
        case .compatible:
            guard let base = service.baseURL, !base.isEmpty else { throw ModelProviderError.notConfigured("Set the server's address in This iPhone's settings to start.") }
            return ChatCompletionsProvider(http: http, baseURL: base, key: key)
        }
    }
}
