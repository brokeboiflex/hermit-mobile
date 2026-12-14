import Foundation
import HappyCore

extension Strings {
    /// Settings › Devices: the device map, pair and tile sheets, the
    /// post-pairing link question, and the list of computers and waking.
    /// Every language's strings live in `TranslationCatalog.nativeSources`
    /// (`devicesSources`). They always say "devices" and "computers", never
    /// mesh, node, peer or daemon.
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

        static func phoneKind(platform: String) -> String {
            switch platform.lowercased() {
            case "ios": word("kindPhone", "iPhone")
            case "android": word("kindAndroid", "Android")
            default: word("kindOtherPhone", "Phone")
            }
        }

        static var noDetails: String { word("noDetails", "Hasn’t shared its details yet") }

        /// `when`: how long ago, as `Strings.UserProfile.ago` says it.
        static func started(_ when: String) -> String { word("started", ["when": .text(when)], "Started · \(when)") }
        static func connectedSince(_ when: String) -> String { word("connectedSince", ["when": .text(when)], "Connected · \(when)") }
        static func lastSeen(_ when: String) -> String { word("lastSeen", ["when": .text(when)], "Last seen · \(when)") }
        static func seenAgo(_ when: String) -> String { word("seenAgo", ["when": .text(when)], "Seen \(when)") }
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

        static func unwakeable(detailsKnown: Bool) -> String {
            detailsKnown
                ? word("reasonNoConnection", "it has no wired or Wi-Fi connection a wake signal can reach")
                : word("reasonNoDetails", "it hasn’t shared its details yet")
        }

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

        static func reason(_ failure: DeviceWake.Failure, computer name: String) -> String {
            switch failure {
            case .refused: word("reasonRefused", ["name": .text(name)], "\(name) refused the request")
            case .unreachable: word("reasonUnreachable", ["name": .text(name)], "this phone couldn’t reach \(name)")
            }
        }

        // MARK: Device map, pair sheet, tile settings, and post-pairing question

        static var thisPhone: String { word("thisPhone", "This iPhone") }
        static var thisTablet: String { word("thisTablet", "This iPad") }
        static var addComputer: String { word("addComputer", "Add a computer") }
        static var onlyThisDeviceNote: String { word("onlyThisDeviceNote", "Scan a QR code on a computer to connect it to this device.") }
        static var cantLink: String { word("cantLink", "This computer doesn’t support linking devices yet. Update it to manage links from here.") }
        static var notLinkedStrip: String { word("notLinkedStrip", "Not linked") }
        static var linkAction: String { word("linkAction", "Link…") }
        static var linksHeader: String { word("linksHeader", "Links") }
        static var tapAnotherHint: String { word("tapAnotherHint", "Tap another device to change its link, or tap again for settings.") }
        static var detailsButton: String { word("detailsButton", "Settings") }

        static var bothWays: String { word("bothWays", "Both ways") }
        static func onlyUses(_ a: String, _ b: String) -> String {
            word("onlyUses", ["a": .text(a), "b": .text(b)], "Only \(a) uses \(b)")
        }
        static var notLinked: String { word("notLinked", "Not linked") }
        static var linked: String { word("linked", "Linked") }
        static func pairStatePending(_ state: String) -> String {
            word("pairStatePending", ["state": .text(state)], "Pending · \(state)")
        }

        static func arrowSummary(_ arrow: DeviceArrow, fromName: String, toName: String) -> String {
            switch arrow.kind {
            case .phoneToComputer:
                return linked
            case .computerPair:
                let dirText: String
                switch arrow.drawnDirection {
                case .both: dirText = bothWays
                case .aControlsB: dirText = onlyUses(fromName, toName)
                case .bControlsA: dirText = onlyUses(toName, fromName)
                case .none: dirText = notLinked
                }
                if let failure = arrow.failure {
                    return "\(dirText) · \(linkFailureReason(failure.reason))"
                }
                if arrow.isPending {
                    return pairStatePending(dirText)
                }
                return dirText
            }
        }

        static var doneNow: String { word("doneNow", "Done now") }
        static var currentSetting: String { word("currentSetting", "Current setting") }
        static var cancelsPending: String { word("cancelsPending", "Cancels pending change") }
        static func waitsFor(_ computers: String) -> String {
            word("waitsFor", ["computers": .text(computers)], "Waits for \(computers)")
        }
        static func waitsForOnline(_ computers: String) -> String {
            word("waitsForOnline", ["computers": .text(computers)], "Waits for \(computers) to come online")
        }
        static func changeOn(_ places: String) -> String {
            word("changeOn", ["places": .text(places)], "Change this on \(places)")
        }
        static var configuredInFile: String { word("configuredInFile", "Configured in the settings file on this computer") }
        static var requiresScan: String { word("requiresScan", "Scan this computer’s QR code to link it with this phone") }
        static var apply: String { word("apply", "Apply") }
        static var tryAgain: String { word("tryAgain", "Try again") }
        static var cancelChange: String { word("cancelChange", "Cancel") }
        static var retry: String { word("retry", "Retry") }

        static var fullTrustNote: String {
            word("fullTrustNote", "Linked computers trust each other fully: agents on one can start agents on the other, with full access too, read and write files in your home folder, and use its ComfyUI.")
        }

        static func linkQuestionTitle(_ name: String) -> String {
            word("linkQuestionTitle", ["name": .text(name)], "Link \"\(name)\" with your other computers?")
        }
        static var linkPhoneOnly: String { word("linkPhoneOnly", "Phone only") }
        static var linkPhoneOnlyBody: String {
            word("linkPhoneOnlyBody", "It connects to this phone. It is not linked with your other computers.")
        }
        static var linkPhoneAndComputers: String { word("linkPhoneAndComputers", "Phone and my other computers") }
        static func linkPhoneAndComputersBody(_ computers: String) -> String {
            word("linkPhoneAndComputersBody", ["computers": .text(computers)], "Also links it with \(computers), both ways.")
        }

        static var platform: String { word("platform", "Platform") }
        static var removePhone: String { word("removePhone", "Remove phone") }
        static func removePhoneConfirmTitle(_ name: String) -> String {
            word("removePhoneConfirmTitle", ["name": .text(name)], "Remove this phone from \(name)?")
        }
        static func removePhoneConfirmBody(_ name: String) -> String {
            word("removePhoneConfirmBody", ["name": .text(name)], "This phone will disconnect from \(name). You can scan its QR code again later.")
        }
        static func removeOtherPhoneNote(_ name: String) -> String {
            word("removeOtherPhoneNote", ["name": .text(name)], "Remove this phone from \(name).")
        }
        static var unlinkAll: String { word("unlinkAll", "Unlink from everything") }
        static func unlinkAllConfirmTitle(_ name: String) -> String {
            word("unlinkAllConfirmTitle", ["name": .text(name)], "Unlink \(name) from all computers?")
        }
        static func unlinkAllConfirmBody(_ name: String) -> String {
            word("unlinkAllConfirmBody", ["name": .text(name)], "\(name) will no longer be linked with any of your other computers.")
        }

        static func failTitle(_ a: String, _ b: String) -> String {
            word("failTitle", ["a": .text(a), "b": .text(b)], "Couldn’t link \(a) and \(b)")
        }

        static func linkFailureReason(_ reason: String) -> String {
            switch reason {
            case "unreachable": word("failUnreachable", "The two computers couldn’t reach each other on the network.")
            case "configured": word("failConfigured", "This link is set up in the computer’s settings file and can’t be changed here.")
            case "out_of_reach": word("failOutOfReach", "This device can’t make that change.")
            case "expired", "closed": word("failExpired", "The pairing code expired before both computers finished.")
            case "refused": word("failRefused", "The computer refused the pairing.")
            case "no_address": word("failNoAddress", "The computer has no network address another computer can reach.")
            case "listener_unavailable": word("failListenerUnavailable", "The computer isn’t accepting incoming links right now.")
            case "rate_limited": word("failRateLimited", "Too many link attempts. Wait a moment and try again.")
            default: word("failGeneric", "Couldn’t finish this change.")
            }
        }

        /// Joins device names cleanly in the active language ("MacBook and Mac mini").
        static func joinNames(_ names: [String]) -> String {
            guard names.count > 1 else { return names.first ?? "" }
            let formatter = ListFormatter()
            formatter.locale = Locale(identifier: AppLocalization.language)
            return formatter.string(from: names) ?? names.joined(separator: ", ")
        }
    }
}
