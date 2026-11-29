import Foundation

/// Hermit, the product this fork of Happy ships as: its name, its ids, where
/// it lives on the web, and what it leaves out. The fork keeps what makes it
/// Hermit here and in the build's configuration (`project.yml`, the
/// `App/Info-*.plist` files, the entitlements, the asset catalogs), so
/// upstream's commits keep merging. The words people read are rewritten by
/// `scripts/hermit/rebrand-copy.mjs`, run again after each merge.
///
/// What stays Happy's on purpose: the `happy://` scheme and the pairing
/// link's format, the wire, Keychain and settings names, and the module
/// names. They are contracts with the agent and the desktop app, or never
/// read by a person.
public enum Brand {
    /// The product's name, as people read it.
    public static let name = "Hermit"

    /// The release app's bundle id. Preview and development add a suffix
    /// (`AppVariant.bundleIdentifier`); the Mac app, the App Clip and the
    /// test bundles in `project.yml` and `AppClip/` are derived from it.
    public static let bundleIdentifier = "bot.hermit.app"

    /// Hermit's site: where the app sends a person for the desktop app.
    public static let site = "hermit.bot"

    /// The source's home on GitHub (`owner/name`), where issues go too.
    public static let repository = "brokeboiflex/hermit-mobile"

    /// The Info.plist key (a Boolean) a build says it with.
    public static let hostedServicesKey = "HappyHostedServices"

    /// Whether this build offers the services Happy hosts: Happy Cloud's
    /// ways in (Start's Use Happy Cloud, the account menu's Connect, and
    /// with them Continue with Google), voice calls, and the subscription
    /// that pays for them. Hermit's app says no in its Info.plists, so
    /// those entry points are hidden, not removed: turning the key on
    /// brings them back. A bundle without the key (the tests, the
    /// harnesses) keeps upstream's behaviour.
    public static func offersHostedServices(bundle: Bundle = .main) -> Bool {
        bundle.object(forInfoDictionaryKey: hostedServicesKey) as? Bool ?? true
    }
}
