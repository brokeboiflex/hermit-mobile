import Foundation

// Instance links (`happy://<instanceId>/…`) have no screen in happy-app;
// these are this app's own, the unknown-instance one in the edge SSO
// contract's words.
extension Strings {
    enum InstanceLinks {
        static let unknownTitle = "Can’t Open Link"
        static let unknown = "This link belongs to a Hermit server you’re not connected to."
        static let notOpenedTitle = "Can’t Open Link"
        static let notOpened = "This link doesn’t say which Hermit server it belongs to, so it can’t be opened from outside Hermit."
        static let copyLink = "Copy Link"
        /// Desktop's words: "Copy link to task", "… to artifact".
        static func copyLink(to noun: String) -> String { "Copy link to \(noun)" }
        static let copied = "Link copied"
    }
}
