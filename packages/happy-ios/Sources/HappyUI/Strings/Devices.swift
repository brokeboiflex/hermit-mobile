import Foundation
import HappyCore

extension Strings {
    /// Settings › Devices: the computer the phone is connected to and the
    /// ones linked with it, what each offers, and waking one that is
    /// asleep. Not in happy-app's catalogs: every language's are in
    /// `TranslationCatalog.nativeSources` (`devicesSources`), worded as
    /// desktop's Devices settings where both say the same thing. They say
    /// "devices" and "computers" only, whatever the computer calls them.
    enum Devices {
        private static func word(_ key: String, _ english: String) -> String {
            localized("native.devices.\(key)", english)
        }

        private static func word(_ key: String, _ values: [String: TranslationValue], _ english: String) -> String {
            localized("native.devices.\(key)", values, english)
        }

        static var title: String { word("title", "Devices") }
        static var loading: String { word("loading", "Loading…") }
        static var failed: String { word("failed", "Couldn’t read your devices. Tap to retry.") }
        static var unavailable: String { word("unavailable", "Devices aren’t available on this computer.") }

        static var connectedComputer: String { word("connectedComputer", "Connected computer") }
        static var linkedComputers: String { word("linkedComputers", "Linked computers") }
        static var noLinked: String { word("noLinked", "No linked computers yet") }
        static var noLinkedNote: String {
            word("noLinkedNote", "Computers linked to this one appear here with what they offer. One that is asleep can be woken from this page.")
        }

        static func status(online: Bool) -> String {
            online ? word("online", "Online") : word("offline", "Offline")
        }

        static func kind(_ kind: DeviceKind) -> String {
            switch kind {
            case .mac: word("kindMac", "Mac")
            case .windows: word("kindWindows", "Windows PC")
            case .linux: word("kindLinux", "Linux computer")
            case .other: word("kindOther", "Computer")
            }
        }
        static var noDetails: String { word("noDetails", "Hasn’t shared its details yet") }

        /// `when`: how long ago, as `Strings.UserProfile.ago` says it.
        static func started(_ when: String) -> String { word("started", ["when": .text(when)], "Started · \(when)") }
        static func connectedSince(_ when: String) -> String { word("connectedSince", ["when": .text(when)], "Connected · \(when)") }
        static func lastSeen(_ when: String) -> String { word("lastSeen", ["when": .text(when)], "Last seen · \(when)") }
        static var neverSeen: String { word("neverSeen", "Never connected") }

        static var processor: String { word("processor", "Processor") }
        /// "10 cores": the noun agrees with the count.
        static func cores(_ count: Int) -> String {
            let form = TranslationCatalog.pluralCategory(language: AppLocalization.language, count: count)
            return word("cores.\(form)", ["count": .number(count)], count == 1 ? "1 core" : "\(count) cores")
        }
        static var memory: String { word("memory", "Memory") }
        static var graphics: String { word("graphics", "Graphics") }
        static var noGraphics: String { word("noGraphics", "None reported") }
        static var services: String { word("services", "Services") }

        static var wake: String { word("wake", "Wake") }
        static var canWake: String { word("canWake", "Can be woken from here when it is asleep.") }
        static func cantWake(_ reason: String) -> String { word("cantWake", ["reason": .text(reason)], "Can’t be woken from here: \(reason).") }
        static var asleep: String { word("asleep", "Asleep or turned off. Wake it to bring it online.") }
        static func wakeUnavailable(_ reason: String) -> String {
            word("wakeUnavailable", ["reason": .text(reason)], "Waking isn’t available: \(reason).")
        }
        static var waking: String { word("waking", "Sending a wake signal…") }
        /// `computers`: the names of those that sent it; none known, nil.
        static func wakeSent(from computers: String?) -> String {
            guard let computers else { return word("wakeSent", "Wake signal sent. It can take a minute to come online.") }
            return word("wakeSentFrom", ["computers": .text(computers)], "Wake signal sent from \(computers). It can take a minute to come online.")
        }
        static func wakeUnsent(_ reason: String?) -> String {
            guard let reason else { return word("wakeUnsent", "No wake signal was sent.") }
            return word("wakeUnsentReason", ["reason": .text(reason)], "No wake signal was sent: \(reason).")
        }

        /// Why no wake signal can be aimed at a computer, the rest of a
        /// sentence: it has said nothing of itself yet, or what it said
        /// lists no connection a signal reaches.
        static func unwakeable(detailsKnown: Bool) -> String {
            detailsKnown
                ? word("reasonNoConnection", "it has no wired or Wi-Fi connection a wake signal can reach")
                : word("reasonNoDetails", "it hasn’t shared its details yet")
        }

        /// Why a wake signal wasn’t sent, the rest of a sentence. Nil for
        /// a reason this app doesn’t know.
        static func reason(_ refusal: WakeRefusal) -> String? {
            switch refusal {
            case .itself: word("reasonItself", "a computer can’t wake itself")
            case .noDetails: word("reasonNoDetails", "it hasn’t shared its details yet")
            case .noConnection: word("reasonNoConnection", "it has no wired or Wi-Fi connection a wake signal can reach")
            case .noComputerOnNetwork: word("reasonNoComputerOnNetwork", "none of your computers that are on shares its network")
            case .sendFailed: word("reasonSendFailed", "the computer on its network couldn’t send it")
            case .other: nil
            }
        }
        /// Why the ask itself failed; `name` is the connected computer's.
        static func reason(_ failure: DeviceWake.Failure, computer name: String) -> String {
            switch failure {
            case .refused: word("reasonRefused", ["name": .text(name)], "\(name) refused the request")
            case .unreachable: word("reasonUnreachable", ["name": .text(name)], "this phone couldn’t reach \(name)")
            }
        }
    }
}
