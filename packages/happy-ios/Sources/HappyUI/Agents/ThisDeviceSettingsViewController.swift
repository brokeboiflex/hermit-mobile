#if canImport(UIKit)
import HappyCore
import HappyLayout
import UIKit

/// The agent on this device's own settings: which model service new chats
/// use, and for each service its API key, its address and its model.
///
/// A key is typed into a secure field and goes straight to the Keychain
/// (`PhoneAgentKeys`); the page only ever says whether one is saved. The
/// models offered are the service's own list, read when the page opens and
/// after a key or an address changes.
final class ThisDeviceSettingsViewController: SettingsPageViewController {
    private let agent: PhoneAgent
    /// Told whenever the models on offer may have changed (a service
    /// chosen, a key, an address, a list read): the connection's composers
    /// read the catalog again, so the next chat starts on what is set here.
    private let catalogChanged: () -> Void
    private var settings: PhoneAgentSettings?
    private var loadFailed = false
    /// The services whose list is being read now.
    private var refreshing: Set<PhoneProviderKind> = []
    private var workspaceItems: Int?

    /// For the tests and the harness: what the page holds.
    var shownSettings: PhoneAgentSettings? { settings }

    init(agent: PhoneAgent, catalogChanged: @escaping () -> Void = {}) {
        self.agent = agent
        self.catalogChanged = catalogChanged
        super.init(title: Strings.ThisDevice.settingsTitle)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityIdentifier = "this-device-settings"
        load(refreshing: true)
    }

    /// Reads how the agent is set up; `refreshing` then asks each service
    /// that can be asked for its models.
    private func load(refreshing refresh: Bool) {
        Task { [weak self, agent] in
            do {
                let server = try await agent.server()
                let settings = await server.settings()
                let items = await Task.detached { (try? FileManager.default.contentsOfDirectory(atPath: agent.workspace.root.path).count) ?? 0 }.value
                guard let self else { return }
                self.settings = settings
                self.workspaceItems = items
                self.loadFailed = false
                self.reload()
                if refresh { for kind in PhoneProviderKind.allCases where self.canAsk(kind, settings) { self.refreshModels(kind, reporting: false) } }
            } catch {
                self?.loadFailed = true
                self?.reload()
            }
        }
    }

    private func canAsk(_ kind: PhoneProviderKind, _ settings: PhoneAgentSettings) -> Bool {
        switch kind {
        case .anthropic: agent.keys.hasKey(kind)
        case .compatible: !(settings[kind].baseURL ?? "").isEmpty
        }
    }

    /// Changes how the agent is set up and shows it.
    private func update(_ change: @escaping @Sendable (inout PhoneAgentSettings) -> Void, then: (@MainActor () -> Void)? = nil) {
        Task { [weak self, agent] in
            guard let server = try? await agent.server() else { return }
            try? await server.update(change)
            let settings = await server.settings()
            self?.settings = settings
            self?.reload()
            self?.catalogChanged()
            then?()
        }
    }

    private func refreshModels(_ kind: PhoneProviderKind, reporting: Bool) {
        guard !refreshing.contains(kind) else { return }
        refreshing.insert(kind)
        reload()
        Task { [weak self, agent] in
            var failure: String?
            do { _ = try await agent.server().refreshModels(kind) }
            catch let error as ModelProviderError { failure = error.text }
            catch { failure = error.localizedDescription }
            let settings = try? await agent.server().settings()
            guard let self else { return }
            self.refreshing.remove(kind)
            if let settings { self.settings = settings }
            self.reload()
            self.catalogChanged()
            if reporting, let failure { Alerts.show(Strings.ThisDevice.modelsFailedTitle, failure, on: self) }
        }
    }

    override func makeRows() -> [[SettingsRow]] {
        typealias Text = Strings.ThisDevice
        guard let settings else {
            return loadFailed ? [[SettingsRow(id: "unavailable", title: Text.unavailable, accessory: .none, dimmed: true)]] : []
        }
        var service = PhoneProviderKind.allCases.map { kind in
            var row = SettingsRow(id: "service-\(kind.rawValue)", title: Self.title(kind), value: settings.active == kind ? "✓" : nil, accessory: .none, action: { [weak self] in
                self?.update { $0.active = kind }
            })
            row.spoken = settings.active == kind ? "\(Self.title(kind)), selected" : Self.title(kind)
            return row
        }
        service[0].header = Text.serviceHeader
        service[service.count - 1].footer = Text.serviceFooter
        var workspace = [SettingsRow(id: "workspace", title: Text.workspaceRow, value: workspaceItems.map(Text.workspaceCount), accessory: .none)]
        workspace[0].header = Text.workspaceHeader
        workspace[0].footer = Text.workspaceFooter
        return [service, rows(.anthropic, settings), rows(.compatible, settings), workspace]
    }

    private static func title(_ kind: PhoneProviderKind) -> String {
        switch kind {
        case .anthropic: Strings.ThisDevice.anthropic
        case .compatible: Strings.ThisDevice.compatible
        }
    }

    private func rows(_ kind: PhoneProviderKind, _ settings: PhoneAgentSettings) -> [SettingsRow] {
        typealias Text = Strings.ThisDevice
        let id = kind.rawValue
        let hasKey = agent.keys.hasKey(kind)
        let address = settings[kind].baseURL.flatMap { $0.isEmpty ? nil : $0 }
        var rows: [SettingsRow] = []
        let addressRow = SettingsRow(id: "address-\(id)", title: Text.address,
                                     value: address.map { URLComponents(string: $0)?.host ?? $0 } ?? (kind == .anthropic ? Text.addressDefault : Text.addressNone),
                                     action: { [weak self] in self?.editAddress(kind, current: address) })
        let keyRow = SettingsRow(id: "key-\(id)", title: Text.key, value: hasKey ? Text.keySaved : kind.needsKey ? Text.keyNone : Text.keyOptional,
                                 action: { [weak self] in self?.editKey(kind, replacing: hasKey) })
        // What each service needs first comes first.
        rows += kind == .anthropic ? [keyRow, addressRow] : [addressRow, keyRow]
        let start = settings.startModel(kind)
        var model = SettingsRow(id: "model-\(id)", title: Text.model, value: start?.name ?? Text.modelNone)
        if refreshing.contains(kind) {
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.startAnimating()
            spinner.sizeToFit()
            model.valueView = spinner
        }
        model.pullDown = { [weak self] in self?.modelMenu(kind) }
        rows.append(model)
        if hasKey {
            rows.append(SettingsRow(id: "remove-key-\(id)", title: Text.removeKey, accessory: .none, destructive: true, action: { [weak self] in self?.removeKey(kind) }))
        }
        rows[0].header = Self.title(kind)
        rows[rows.count - 1].footer = kind == .anthropic ? Text.anthropicFooter : Text.compatibleFooter
        return rows
    }

    /// The service's models, the one new chats start on ticked; then the
    /// list read again, and a model named by hand for a server that lists none.
    private func modelMenu(_ kind: PhoneProviderKind) -> UIMenu? {
        typealias Text = Strings.ThisDevice
        guard let settings else { return nil }
        let start = settings.startModel(kind)?.id
        let choices = settings.offered(kind).map { model in
            UIAction(title: model.name, state: model.id == start ? .on : .off) { [weak self] _ in
                self?.update { $0[kind].chosenModel = model.id }
            }
        }
        let refresh = UIAction(title: Text.refreshModels, image: UIImage(systemName: "arrow.clockwise")) { [weak self] _ in
            self?.refreshModels(kind, reporting: true)
        }
        let other = UIAction(title: Text.otherModel, image: UIImage(systemName: "character.cursor.ibeam")) { [weak self] _ in
            self?.nameModel(kind)
        }
        return UIMenu(children: [UIMenu(options: .displayInline, children: choices), UIMenu(options: .displayInline, children: [refresh, other])])
    }

    private func nameModel(_ kind: PhoneProviderKind) {
        Task { [weak self] in
            guard let self else { return }
            let text = await Alerts.prompt(Strings.ThisDevice.otherModelTitle, Strings.ThisDevice.otherModelPrompt, text: settings?[kind].customModel,
                                           keyboard: .asciiCapable, confirmTitle: Strings.ThisDevice.save, on: self)
            guard let id = text?.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
            update { settings in
                settings[kind].customModel = id.isEmpty ? nil : id
                if !id.isEmpty { settings[kind].chosenModel = id }
            }
        }
    }

    private func editAddress(_ kind: PhoneProviderKind, current: String?) {
        typealias Text = Strings.ThisDevice
        Task { [weak self] in
            guard let self else { return }
            let text = await Alerts.prompt(Text.addressTitle, kind == .anthropic ? Text.anthropicAddressPrompt : Text.compatibleAddressPrompt,
                                           placeholder: kind == .anthropic ? "https://\(Text.addressDefault)" : "http://…/v1", text: current, confirmTitle: Text.save, on: self)
            guard let address = text?.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
            if !address.isEmpty {
                guard let url = URL(string: address), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", url.host?.isEmpty == false else {
                    return Alerts.show(Text.addressInvalid, on: self)
                }
            }
            update({ settings in
                settings[kind].baseURL = address.isEmpty ? nil : address
                // Another server's list is not this one's.
                settings[kind].models = []
            }, then: { [weak self] in
                guard let self, let settings = self.settings, self.canAsk(kind, settings) else { return }
                self.refreshModels(kind, reporting: true)
            })
        }
    }

    /// The key, typed into a secure field: never shown again, here or anywhere.
    private func editKey(_ kind: PhoneProviderKind, replacing: Bool) {
        typealias Text = Strings.ThisDevice
        let alert = UIAlertController(title: replacing ? Text.replaceKey : Text.addKey, message: Text.keyPrompt, preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = Text.keyPlaceholder
            field.isSecureTextEntry = true
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.spellCheckingType = .no
            field.textContentType = .password
            field.accessibilityIdentifier = "this-device-key-field"
        }
        alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel))
        alert.addAction(UIAlertAction(title: Text.save, style: .default) { [weak self, weak alert, agent] _ in
            guard let self, let key = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else { return }
            do { try agent.keys.save(key, for: kind) }
            catch { return Alerts.show(Strings.Common.error, Text.keyNotSaved, on: self) }
            keysChanged(kind)
        })
        present(alert, animated: true)
    }

    private func removeKey(_ kind: PhoneProviderKind) {
        typealias Text = Strings.ThisDevice
        Task { [weak self, agent] in
            guard let self, await Alerts.confirm(Text.removeKeyTitle, Text.removeKeyDetail, confirmTitle: Text.remove, destructive: true, on: self) else { return }
            try? agent.keys.remove(kind)
            keysChanged(kind)
        }
    }

    /// The catalog's accounts changed: the app is told, and the service's list read again.
    private func keysChanged(_ kind: PhoneProviderKind) {
        reload()
        Task { [weak self, agent] in
            try? await agent.server().keysChanged()
            self?.catalogChanged()
            guard let self, let settings = self.settings, self.canAsk(kind, settings) else { return }
            self.refreshModels(kind, reporting: true)
        }
    }
}
#endif
