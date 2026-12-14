import Foundation
import HappyWire

/// One chat wallpaper choice as it travels between the person's devices,
/// desktop's `ChatWallpaperChoice` (`chatWallpaper.ts`): what was chosen and
/// when. Each Hermit Agent keeps one under `DesktopSettingKeys.chatWallpaper`
/// as `{ wallpaper, image?, chosenAt }`, and the phone keeps its own; the
/// newest anywhere wins (`ChatWallpaperSync`).
public struct ChatWallpaperChoice: Equatable, Sendable {
    /// desktop's `CHAT_WALLPAPERS`: the plain surface, a coding-monogram
    /// pattern bundled with every client under its name, or a picture of
    /// the person's own.
    public enum Wallpaper: String, CaseIterable, Sendable {
        case none, braces, tags, prompt, lambda, custom

        /// The bundled patterns, in desktop's order.
        public static let patterns: [Wallpaper] = [.braces, .tags, .prompt, .lambda]
    }

    public let wallpaper: Wallpaper
    /// `custom`'s picture, a validated base64 JPEG/PNG/WebP data URL of at most
    /// `maxImageLength` characters; present exactly when the wallpaper is `custom`.
    public let image: String?
    /// When the person chose it, in milliseconds since the epoch. Integer in
    /// `[0, maxSafeInteger)`. `0` means never chosen and is never pushed or persisted.
    public let chosenAt: Double

    /// desktop's `CHAT_WALLPAPER_SYNCED_IMAGE_MAX_LENGTH`: a user setting
    /// holds at most 64 KiB of compact JSON, and this leaves room for the
    /// rest of the value.
    public static let maxImageLength = 60_000

    /// `Number.MAX_SAFE_INTEGER` (`2^53 - 1`): the largest integer timestamp
    /// accepted by the daemon for `updatedAt`.
    public static let maxSafeInteger: Double = 9_007_199_254_740_991

    /// Largest valid `chosenAt` (`2^53 - 2`, strictly `< Number.MAX_SAFE_INTEGER`)
    /// so `chosenAt + 1` never exceeds `maxSafeInteger`.
    public static let maxChosenAt: Double = maxSafeInteger - 1

    /// desktop's `SHRINK_STEPS` (`chatWallpaperImage.ts`): the longest
    /// edges and JPEG qualities a picture is tried at, largest first, until
    /// its data URL fits `maxImageLength`.
    public static let shrinkSteps: [(edge: Double, quality: Double)] = [
        (1280, 0.7), (1280, 0.55), (1024, 0.55), (1024, 0.4), (800, 0.4), (640, 0.4), (480, 0.35),
    ]

    /// Safe-integer `chosenAt` rule: integer in `[0, 2^53 - 1)`.
    public static func isValidChosenAt(_ value: Double) -> Bool {
        value.isFinite && value >= 0 && value < maxSafeInteger && value.rounded(.towardZero) == value
    }

    /// Valid synced raster data-URL rule: matches
    /// `^data:image/(jpeg|png|webp);base64,[A-Za-z0-9+/=]+$` with length at
    /// most `maxLength` (defaults to `maxImageLength`). Rejects SVG, quotes,
    /// CSS syntax, whitespace, or oversized payloads.
    public static func isValidSyncedImage(_ value: String, maxLength: Int = maxImageLength) -> Bool {
        guard value.utf8.count <= maxLength else { return false }
        let prefixes = ["data:image/jpeg;base64,", "data:image/png;base64,", "data:image/webp;base64,"]
        guard let prefix = prefixes.first(where: { value.hasPrefix($0) }) else { return false }
        let payload = value.utf8.dropFirst(prefix.utf8.count)
        guard !payload.isEmpty else { return false }
        for byte in payload {
            let valid = (byte >= 65 && byte <= 90)   // A-Z
                || (byte >= 97 && byte <= 122)       // a-z
                || (byte >= 48 && byte <= 57)        // 0-9
                || byte == 43                        // +
                || byte == 47                        // /
                || byte == 61                        // =
            if !valid { return false }
        }
        return true
    }

    /// Nil for `custom` without a valid bounded raster data URL, or a
    /// `chosenAt` outside `[0, 2^53 - 1)`; any non-custom wallpaper carries no image.
    public init?(wallpaper: Wallpaper, image: String? = nil, chosenAt: Double) {
        guard Self.isValidChosenAt(chosenAt) else { return nil }
        if wallpaper == .custom {
            guard let image, Self.isValidSyncedImage(image) else { return nil }
            self.image = image
        } else {
            self.image = nil
        }
        self.wallpaper = wallpaper
        self.chosenAt = chosenAt
    }

    /// desktop's `chatWallpaperChoiceParse`: an id this build doesn't ship,
    /// `custom` without a valid bounded raster data URL, or an invalid
    /// `chosenAt` is no choice, so no device paints half of one or decodes
    /// unsafe input.
    public init?(value: JSONValue?) {
        guard let id = value?["wallpaper"]?.stringValue, let wallpaper = Wallpaper(rawValue: id),
              let chosenAt = value?["chosenAt"]?.numberValue else { return nil }
        self.init(wallpaper: wallpaper, image: value?["image"]?.stringValue, chosenAt: chosenAt)
    }

    /// desktop's `chatWallpaperChoiceTimestampParse`: reads a valid safe-integer
    /// `chosenAt` in `[0, 2^53 - 1)` from an unrecognized setting object so
    /// older builds can still order a newer build's choice without overwriting
    /// it or overflowing on `+ 1`.
    public static func timestamp(in value: JSONValue?) -> Double? {
        guard let chosenAt = value?["chosenAt"]?.numberValue, Self.isValidChosenAt(chosenAt) else { return nil }
        return chosenAt
    }

    /// desktop's `chatWallpaperChoiceSerialize`: the setting's value.
    public var value: JSONValue {
        var fields: [String: JSONValue] = ["wallpaper": .string(wallpaper.rawValue), "chosenAt": .number(chosenAt)]
        if let image { fields["image"] = .string(image) }
        return .object(fields)
    }

    /// The bytes of `custom`'s validated picture, or nil if base64 decoding
    /// fails or holds nothing. Call off the main thread.
    public var imageBytes: Data? {
        guard let image, Self.isValidSyncedImage(image), let comma = image.firstIndex(of: ","),
              let bytes = Data(base64Encoded: String(image[image.index(after: comma)...])), !bytes.isEmpty else { return nil }
        return bytes
    }
}

/// What one computer holds under `DesktopSettingKeys.chatWallpaper`, matching
/// desktop's `RemoteSetting`: distinguishes an absent/null setting from a
/// present unrecognized value (such as an unknown id, invalid image, or
/// out-of-range timestamp).
public enum ChatWallpaperRemote: Equatable, Sendable {
    case empty
    case known(ChatWallpaperChoice)
    case unrecognized(chosenAt: Double?)

    public init(value: JSONValue?) {
        guard let value, value != .null else {
            self = .empty
            return
        }
        if let choice = ChatWallpaperChoice(value: value) {
            self = .known(choice)
        } else {
            self = .unrecognized(chosenAt: ChatWallpaperChoice.timestamp(in: value))
        }
    }

    public var chosenAt: Double? {
        switch self {
        case .empty: nil
        case .known(let choice): choice.chosenAt
        case .unrecognized(let chosenAt): chosenAt
        }
    }
}

/// Cross-device chat wallpaper sync contract, matching desktop's
/// `chatWallpaperSync.ts` rule for rule:
///
/// 1. Image validation: `custom` wallpaper `image` must match
///    `^data:image/(jpeg|png|webp);base64,[A-Za-z0-9+/=]+$` and be at most
///    60,000 characters; anything else is `.unrecognized`.
/// 2. Safe timestamps: `chosenAt` must be an integer in `[0, 2^53 - 1)`.
///    Outbound `updatedAt` is clamped to `2^53 - 1`.
/// 3. Clock skew: a local pick stamps `chosenAt = min(maxChosenAt, max(saneNow, highest + 1))`
///    against the highest valid `chosenAt` known locally, pending, in
///    `unrecognizedCeiling`, or on any ready computer.
/// 4. Unknown or invalid remote values: distinguish empty from unrecognized,
///    keeping a valid `chosenAt` when readable. Never overwrite an unrecognized
///    value except on an explicit new local choice; show `.none` locally
///    meanwhile and keep showing `.none` across disconnects/computer switches
///    until an explicit local pick or a ready computer strictly supersedes it.
/// 5. No resend loop: once a `chosenAt` has been sent to a computer, never
///    re-send that same `chosenAt` automatically even on a `200 OK` returning
///    an older stored entry; adopt what the agent returned if its `chosenAt`
///    is newer.
/// 6. Undated `chosenAt: 0`: means never chosen. Never push or persist it;
///    any real choice (`chosenAt > 0`) beats it.
public enum ChatWallpaperSync {
    public struct Plan: Equatable, Sendable {
        /// True when an unrecognized remote value (or retained fallback/ceiling)
        /// wins over every known choice: show `.none` locally and push nothing.
        public var showUnrecognizedAsNone: Bool
        /// Updated ceiling of valid `chosenAt` values seen on winning
        /// unrecognized remote entries.
        public var unrecognizedCeiling: Double
        /// A newer known remote choice (`chosenAt > 0`) to adopt locally.
        public var adopted: ChatWallpaperChoice?
        /// Computers that should receive the winning local choice (`chosenAt > 0`).
        public var recipients: [String]
    }

    /// The `chosenAt` timestamp for a new local pick:
    /// `min(maxChosenAt, max(saneNow, highest + 1))` across `local`,
    /// `pendingLocalChosenAt`, `unrecognizedCeiling`, and every ready computer.
    public static func nextChosenAt(
        now: Double,
        local: ChatWallpaperChoice?,
        pendingLocalChosenAt: Double = 0,
        unrecognizedCeiling: Double = 0,
        held: [ChatWallpaperRemote]
    ) -> Double {
        let saneNow = now.isFinite ? min(ChatWallpaperChoice.maxChosenAt, max(0, now.rounded(.towardZero))) : 0
        var highest = max(local?.chosenAt ?? 0, pendingLocalChosenAt, unrecognizedCeiling)
        for remote in held {
            if let at = remote.chosenAt, ChatWallpaperChoice.isValidChosenAt(at), at > highest {
                highest = at
            }
        }
        return min(ChatWallpaperChoice.maxChosenAt, max(saneNow, highest + 1))
    }

    /// Reconciles `local` against every ready computer in `held`.
    public static func reconcile(
        local: ChatWallpaperChoice?,
        explicitLocalChosenAt: Double = 0,
        pendingLocalChosenAt: Double = 0,
        unrecognizedCeiling: Double = 0,
        unrecognizedFallback: Bool = false,
        held: [String: ChatWallpaperRemote],
        sent: [String: Double]
    ) -> Plan {
        let currentLocal = local.flatMap { $0.chosenAt > 0 ? $0 : nil }
        let localAt = currentLocal?.chosenAt ?? 0
        let effectiveLocalAt = max(localAt, pendingLocalChosenAt)

        var newestKnown: ChatWallpaperChoice?
        var newestUnrecognizedAt: Double?
        var hasUndatedUnrecognized = false

        for remote in held.values {
            switch remote {
            case .empty:
                break
            case .known(let choice):
                if choice.chosenAt > 0, newestKnown.map({ choice.chosenAt > $0.chosenAt }) ?? true {
                    newestKnown = choice
                }
            case .unrecognized(let at):
                if let at {
                    if newestUnrecognizedAt.map({ at > $0 }) ?? true {
                        newestUnrecognizedAt = at
                    }
                } else {
                    hasUndatedUnrecognized = true
                }
            }
        }

        let effectiveCeiling = max(unrecognizedCeiling, newestUnrecognizedAt ?? 0)
        let isExplicitLocal = explicitLocalChosenAt > 0 && effectiveLocalAt == explicitLocalChosenAt
        let highestKnownAt = max(effectiveLocalAt, newestKnown?.chosenAt ?? 0)
        let datedUnrecognizedWins = effectiveCeiling > highestKnownAt
        let adoptedSupersedes = (newestKnown?.chosenAt ?? 0) > max(effectiveLocalAt, effectiveCeiling)
        let undatedUnrecognizedWins = hasUndatedUnrecognized && !isExplicitLocal && newestKnown == nil
        let fallbackPersists = unrecognizedFallback && !isExplicitLocal && !adoptedSupersedes

        if datedUnrecognizedWins || undatedUnrecognizedWins || fallbackPersists {
            return Plan(showUnrecognizedAsNone: true, unrecognizedCeiling: effectiveCeiling, adopted: nil, recipients: [])
        }

        let adopted: ChatWallpaperChoice?
        let effective: ChatWallpaperChoice?
        if let newestKnown, newestKnown.chosenAt > effectiveLocalAt {
            adopted = newestKnown
            effective = newestKnown
        } else {
            adopted = nil
            // While an explicit custom picture is still preparing and hasn't been
            // beaten by a newer remote, do not push the older choice.
            if pendingLocalChosenAt > 0 {
                return Plan(showUnrecognizedAsNone: false, unrecognizedCeiling: effectiveCeiling, adopted: nil, recipients: [])
            }
            effective = currentLocal
        }

        guard let effective, effective.chosenAt > 0 else {
            return Plan(showUnrecognizedAsNone: false, unrecognizedCeiling: effectiveCeiling, adopted: adopted, recipients: [])
        }

        let canOverwriteUnrecognized = explicitLocalChosenAt > 0 && effective.chosenAt == explicitLocalChosenAt
        let recipients = held.compactMap { id, remote -> String? in
            if sent[id] == effective.chosenAt { return nil }
            switch remote {
            case .empty:
                return id
            case .known(let choice):
                return choice.chosenAt >= effective.chosenAt ? nil : id
            case .unrecognized(let remoteAt):
                guard canOverwriteUnrecognized else { return nil }
                if let remoteAt, remoteAt >= effective.chosenAt { return nil }
                return id
            }
        }.sorted()

        return Plan(showUnrecognizedAsNone: false, unrecognizedCeiling: effectiveCeiling, adopted: adopted, recipients: recipients)
    }
}

/// Settings › Appearance › Sync wallpaper: whether the phone's chat
/// wallpaper follows the person's computers. Its own defaults suite: the
/// phone has one wallpaper for every computer, so this belongs to the
/// device, not to an account. Off, the phone keeps what it shows and its
/// own choices; on again, the newest choice anywhere wins.
public struct ChatWallpaperSyncing: Sendable {
    public static let key = "sync"
    public static let suiteName = "chat-wallpaper"

    private let storage: KeyValueStore

    public init(storage: KeyValueStore) {
        self.storage = storage
    }

    /// On unless turned off.
    public var isEnabled: Bool {
        get { storage.string(forKey: Self.key) != "false" }
        nonmutating set { storage.set(newValue ? nil : "false", forKey: Self.key) }
    }
}
