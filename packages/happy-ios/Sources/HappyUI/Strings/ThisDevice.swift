import Foundation

// The agent that runs on this device ("This iPhone"): its entry beside the
// person's computers and its own settings. Native-only copy.
extension Strings {
    public enum ThisDevice {
        /// The installation's name, as the account menu and home's header show it.
        public static func name(pad: Bool) -> String { pad ? "This iPad" : "This iPhone" }
        static func use(_ name: String) -> String { "Use \(name)" }
        static let openFailed = "The agent on this device could not be opened."

        static let settingsTitle = "Model Service"
        static let settingsRow = "Model Service"
        static let notSetUp = "Not set up"
        static let unavailable = "The agent on this device could not be opened, so its settings can't be shown."

        static let serviceHeader = "Used for new chats"
        static let serviceFooter = "A chat already started keeps the model it was sent with; pick another in its composer."
        static let anthropic = "Anthropic API"
        static let compatible = "OpenAI-compatible server"

        static let key = "API Key"
        static let keySaved = "Saved"
        static let keyNone = "None"
        static let keyOptional = "Optional"
        static let addKey = "Add API Key"
        static let replaceKey = "Replace API Key"
        static let removeKey = "Remove API Key"
        static let removeKeyTitle = "Remove this API key?"
        static let removeKeyDetail = "It is deleted from this device's Keychain. Chats stay."
        static let remove = "Remove"
        static let keyPrompt = "Paste the key. It is kept in this device's Keychain and sent only to the service it belongs to."
        static let keyPlaceholder = "API key"
        static let keyNotSaved = "The key could not be saved to the Keychain."
        static let anthropicFooter = "Sign-in is by API key from the Claude Console. A Claude subscription can't be used here."

        static let address = "Address"
        static let addressDefault = "api.anthropic.com"
        static let addressNone = "Not set"
        static let addressTitle = "Server Address"
        static let anthropicAddressPrompt = "The address requests go to. Leave it empty for Anthropic's own."
        static let compatibleAddressPrompt = "The API's root, version included, such as http://192.168.1.20:8000/v1."
        static let addressInvalid = "That is not an http or https address."
        static let compatibleFooter = "Any server that speaks OpenAI's Chat Completions, such as a model server on your own computer reached over your private network."

        static let model = "Model"
        static let modelNone = "None"
        static let refreshModels = "Refresh List"
        static let otherModel = "Other…"
        static let otherModelTitle = "Model ID"
        static let otherModelPrompt = "The model's ID as the server names it."
        static let modelsFailedTitle = "The model list could not be read"
        static let save = "Save"

        static let workspaceHeader = "Workspace"
        static let workspaceRow = "Files"
        static func workspaceCount(_ count: Int) -> String { count == 1 ? "1 item" : "\(count) items" }
        static let workspaceFooter = "The one folder the agent on this device can read and write. It stays inside the app."
    }
}
