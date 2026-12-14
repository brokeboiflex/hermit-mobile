import Foundation

/// Stable identity for one device on the map. Always derived from the
/// agent's own IDs (`nodeId`, `phoneId`, `deviceId`), never a display name.
public enum DeviceID: Hashable, Codable, Comparable, Sendable {
    case phone(String)
    case unidentifiedPhone(computerNodeId: String, deviceId: String)
    case computer(String)
    /// A paired connection whose `nodeId` has not been read from `/v0/mesh/nodes` yet.
    case pendingComputer(connectionId: String)

    public var nodeId: String? {
        if case .computer(let id) = self { return id }
        return nil
    }

    /// Outbox/wire key for any computer device: its real `nodeId` once minted,
    /// or `"pending:<connectionId>"` for a freshly-paired daemon without a `nodeId` yet.
    public var computerKey: String? {
        switch self {
        case .computer(let id): id
        case .pendingComputer(let id): "pending:\(id)"
        case .phone, .unidentifiedPhone: nil
        }
    }

    /// Reconstructs the `DeviceID` for a computer key (`nodeId` or `"pending:<connectionId>"`).
    public static func forComputerKey(_ key: String) -> DeviceID {
        if key.hasPrefix("pending:") {
            return .pendingComputer(connectionId: String(key.dropFirst("pending:".count)))
        }
        return .computer(key)
    }

    public var phoneId: String? {
        if case .phone(let id) = self { return id }
        return nil
    }

    public var isPhone: Bool {
        switch self {
        case .phone, .unidentifiedPhone: true
        case .computer, .pendingComputer: false
        }
    }

    public var stableKey: String {
        switch self {
        case .phone(let id): "phone:\(id)"
        case .unidentifiedPhone(let computer, let device): "phone-device:\(computer):\(device)"
        case .computer(let id): "computer:\(id)"
        case .pendingComputer(let id): "pending:\(id)"
        }
    }

    public static func < (lhs: DeviceID, rhs: DeviceID) -> Bool {
        lhs.stableKey < rhs.stableKey
    }
}

/// Canonical unordered pair of computer node IDs (`a < b`).
public struct DevicePair: Hashable, Codable, Comparable, Sendable {
    public let a: String
    public let b: String

    public init(_ first: String, _ second: String) {
        if first <= second {
            a = first; b = second
        } else {
            a = second; b = first
        }
    }

    /// Rewrites `want` from `(first, second)` orientation into canonical `(a, b)` orientation.
    public static func canonical(_ first: String, _ second: String, want: LinkWant) -> (pair: DevicePair, want: LinkWant) {
        if first <= second {
            return (DevicePair(first, second), want)
        }
        return (DevicePair(second, first), want.flipped)
    }

    /// Rewrites canonical `want` into `(first, second)` orientation.
    public func orient(_ want: LinkWant, first: String, second: String) -> LinkWant {
        first <= second ? want : want.flipped
    }

    public static func < (lhs: DevicePair, rhs: DevicePair) -> Bool {
        lhs.a == rhs.a ? lhs.b < rhs.b : lhs.a < rhs.a
    }
}

/// One paired direct computer connection held by this phone.
public struct PairedComputerInfo: Equatable, Sendable {
    public var connectionId: String
    public var deviceId: String
    public var nodeId: String?
    public var name: String
    public var platform: String?
    public var status: ConnectionStatus
    public var addedAt: Date
    public var canLink: Bool

    public init(connectionId: String, deviceId: String, nodeId: String?, name: String, platform: String?,
                status: ConnectionStatus, addedAt: Date = Date(timeIntervalSince1970: 0), canLink: Bool = true) {
        self.connectionId = connectionId
        self.deviceId = deviceId
        self.nodeId = nodeId
        self.name = name
        self.platform = platform
        self.status = status
        self.addedAt = addedAt
        self.canLink = canLink
    }
}

/// Information about this phone itself.
public struct ThisPhoneInfo: Equatable, Sendable {
    public var phoneId: String
    public var name: String
    public var platform: String

    public init(phoneId: String, name: String, platform: String = "ios") {
        self.phoneId = phoneId
        self.name = name
        self.platform = platform
    }
}

/// One pending or failed pair change (from either the phone's outbox or a computer's `record.links.pending`).
public struct PendingDeviceChange: Codable, Equatable, Sendable {
    /// Canonical `a < b`.
    public var a: String
    public var b: String
    public var want: LinkWant
    public var waitingFor: [String]
    public var idempotencyKey: String
    public var createdAt: Int64
    public var failure: MeshLinkFailure?
    /// True when stored in this phone's own outbox; false when reported by a computer daemon.
    public var fromPhoneOutbox: Bool

    public var pair: DevicePair { DevicePair(a, b) }

    public init(a: String, b: String, want: LinkWant, waitingFor: [String] = [],
                idempotencyKey: String = ClientID.make(), createdAt: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
                failure: MeshLinkFailure? = nil, fromPhoneOutbox: Bool = true) {
        let canonical = DevicePair.canonical(a, b, want: want)
        self.a = canonical.pair.a
        self.b = canonical.pair.b
        self.want = canonical.want
        self.waitingFor = waitingFor
        self.idempotencyKey = idempotencyKey
        self.createdAt = createdAt
        self.failure = failure
        self.fromPhoneOutbox = fromPhoneOutbox
    }
}

/// One device tile on the map.
public struct DeviceTile: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case phone(platform: String)
        case computer(DeviceKind)
    }

    public var id: DeviceID
    public var kind: Kind
    public var name: String
    public var isThisDevice: Bool
    public var online: Bool
    /// Epoch milliseconds: when it came online or was last seen offline.
    public var since: Int64?
    public var wakeable: Bool
    /// The paired connection ID that can wake this computer (when `wakeable` and offline).
    public var wakeConnectionId: String?
    /// The phone's direct connection ID to this computer, if paired with this phone.
    public var pairedConnectionId: String?
    /// The device ID this computer assigned to this phone, if paired with this phone.
    public var pairedDeviceId: String?
    /// Richest known `MeshNode` record for hardware details.
    public var meshNode: MeshNode?
    /// Whether this device is in the connected group of "this device" (false = "Not linked" strip).
    public var inFlow: Bool
    /// Whether the phone can reach this device to change its links (directly paired, or via a paired computer that controls it).
    public var inReach: Bool
    /// True when the phone itself holds a device credential for this computer.
    public var directlyPaired: Bool
    /// True when at least one computer-to-computer link can be removed.
    public var hasRemovableLinks: Bool
    /// True when this computer advertises `capabilities.meshPairing`.
    public var canLink: Bool

    public init(id: DeviceID, kind: Kind, name: String, isThisDevice: Bool, online: Bool, since: Int64? = nil,
                wakeable: Bool = false, wakeConnectionId: String? = nil, pairedConnectionId: String? = nil,
                pairedDeviceId: String? = nil, meshNode: MeshNode? = nil, inFlow: Bool = true, inReach: Bool = false,
                directlyPaired: Bool = false, hasRemovableLinks: Bool = false, canLink: Bool = true) {
        self.id = id
        self.kind = kind
        self.name = name
        self.isThisDevice = isThisDevice
        self.online = online
        self.since = since
        self.wakeable = wakeable
        self.wakeConnectionId = wakeConnectionId
        self.pairedConnectionId = pairedConnectionId
        self.pairedDeviceId = pairedDeviceId
        self.meshNode = meshNode
        self.inFlow = inFlow
        self.inReach = inReach
        self.directlyPaired = directlyPaired
        self.hasRemovableLinks = hasRemovableLinks
        self.canLink = canLink
    }
}

/// One pair relationship between two devices on the map.
public struct DeviceArrow: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// Phone → computer (always one way).
        case phoneToComputer(phoneId: DeviceID, computerId: DeviceID)
        /// Computer ↔ computer (canonical `a < b`).
        case computerPair(a: String, b: String, current: LinkWant, linked: Bool, removable: Bool, pending: PendingDeviceChange?)
    }

    public var kind: Kind

    public init(kind: Kind) { self.kind = kind }

    public var from: DeviceID {
        switch kind {
        case .phoneToComputer(let phone, _): phone
        case .computerPair(let a, _, _, _, _, _): .forComputerKey(a)
        }
    }

    public var to: DeviceID {
        switch kind {
        case .phoneToComputer(_, let computer): computer
        case .computerPair(_, let b, _, _, _, _): .forComputerKey(b)
        }
    }

    /// True when this arrow should be drawn as a line on the map (either active control or pending change).
    public var isVisibleOnMap: Bool {
        switch kind {
        case .phoneToComputer: true
        case .computerPair(_, _, let current, _, _, let pending):
            current != .none || pending != nil
        }
    }

    /// The direction drawn on the map: pending's wanted direction if pending, else current direction.
    public var drawnDirection: LinkWant {
        switch kind {
        case .phoneToComputer: .aControlsB
        case .computerPair(_, _, let current, _, _, let pending):
            pending?.want ?? current
        }
    }

    public var isPending: Bool {
        if case .computerPair(_, _, _, _, _, let pending) = kind { return pending != nil && pending?.failure == nil }
        return false
    }

    public var failure: MeshLinkFailure? {
        if case .computerPair(_, _, _, _, _, let pending) = kind { return pending?.failure }
        return nil
    }
}

/// What will happen if the user taps Apply on a pair change.
public enum PairChangePlan: Equatable, Sendable {
    /// Selected option equals current state and nothing is pending.
    case alreadyCurrent
    /// Selected option equals current state and cancels a pending change.
    case cancelsPending
    /// Can be carried out right now.
    case now
    /// In reach, but at least one computer that must act is currently offline.
    case waits(for: [String])
    /// Not in reach from this device; names where the change can be made.
    case outOfReach(where: [String])
    /// A computer link is configured in `happy.toml` and cannot be removed from the app.
    case configuredInFile
    /// Linking a phone to a computer requires scanning the computer's QR code.
    case requiresPairingScan
    /// Removing this phone's arrow revokes this phone on that computer.
    case revokesSelf(online: Bool, computerName: String)
    /// Another phone's pairing can only be changed on that phone or the computer.
    case changeOnOtherDevice(where: [String])
}

/// The complete merged device graph for the Device Map and its pair/tile sheets.
public struct DeviceGraph: Equatable, Sendable {
    public var thisDeviceId: DeviceID
    /// All known devices in stable first-seen order.
    public var devices: [DeviceTile]
    /// Arrows between devices (all phone→computer arrows plus computer pairs that are linked or pending).
    public var arrows: [DeviceArrow]
    /// All active pending/failed computer pair changes.
    public var pending: [PendingDeviceChange]
    /// Whether at least one paired computer supports linking (`capabilities.meshPairing`).
    public var anyCanLink: Bool

    public init(thisDeviceId: DeviceID, devices: [DeviceTile], arrows: [DeviceArrow], pending: [PendingDeviceChange], anyCanLink: Bool = true) {
        self.thisDeviceId = thisDeviceId
        self.devices = devices
        self.arrows = arrows
        self.pending = pending
        self.anyCanLink = anyCanLink
    }

    public var thisDevice: DeviceTile? { devices.first { $0.id == thisDeviceId } }
    public var otherPhonesInFlow: [DeviceTile] { devices.filter { $0.inFlow && $0.id.isPhone && !$0.isThisDevice } }
    public var computersInFlow: [DeviceTile] { devices.filter { $0.inFlow && !$0.id.isPhone } }
    public var outsideFlow: [DeviceTile] { devices.filter { !$0.inFlow } }
    public var failedChanges: [PendingDeviceChange] { pending.filter { $0.failure != nil } }

    public func device(_ id: DeviceID) -> DeviceTile? { devices.first { $0.id == id } }
    public func computer(_ nodeId: String) -> DeviceTile? { device(.forComputerKey(nodeId)) ?? device(.computer(nodeId)) }

    /// Current arrow state between two computers `(first, second)` in that orientation.
    public func computerLinkState(between first: String, and second: String) -> (current: LinkWant, linked: Bool, removable: Bool, pending: PendingDeviceChange?) {
        let pair = DevicePair(first, second)
        for arrow in arrows {
            if case .computerPair(let a, let b, let current, let linked, let removable, let pending) = arrow.kind,
               a == pair.a && b == pair.b {
                let oriented = pair.orient(current, first: first, second: second)
                return (oriented, linked, removable, pending)
            }
        }
        let pendingMatch = pending.first { $0.pair == pair }
        return (.none, false, true, pendingMatch)
    }

    /// True when a phone→computer arrow exists between `phoneId` and `computerId`.
    public func isPhoneLinked(_ phoneId: DeviceID, to computerId: DeviceID) -> Bool {
        arrows.contains { arrow in
            if case .phoneToComputer(let p, let c) = arrow.kind { return p == phoneId && c == computerId }
            return false
        }
    }

    /// Computes what will happen if the user picks `want` for `(first, second)`.
    public func changePlan(first: DeviceID, second: DeviceID, want: LinkWant) -> PairChangePlan {
        // Phone–computer pair
        if first.isPhone != second.isPhone {
            let phoneId = first.isPhone ? first : second
            let computerId = first.isPhone ? second : first
            let computer = device(computerId)
            let isLinked = isPhoneLinked(phoneId, to: computerId)
            let wantLinked = want != .none
            if phoneId != thisDeviceId {
                let places = [computer?.name, device(phoneId)?.name].compactMap { $0 }
                return wantLinked == isLinked ? .alreadyCurrent : .changeOnOtherDevice(where: places)
            }
            if wantLinked == isLinked { return .alreadyCurrent }
            if wantLinked { return .requiresPairingScan }
            return .revokesSelf(online: computer?.online == true, computerName: computer?.name ?? "")
        }

        // Computer–computer pair (supports both keyed `.computer` and fresh `.pendingComputer` daemons)
        guard let aId = first.computerKey, let bId = second.computerKey, aId != bId else {
            return .alreadyCurrent
        }
        let state = computerLinkState(between: aId, and: bId)
        if state.current == want {
            return state.pending != nil ? .cancelsPending : .alreadyCurrent
        }
        if want == .none && !state.removable {
            return .configuredInFile
        }

        let devA = computer(aId)
        let devB = computer(bId)
        let reachA = devA?.inReach == true
        let reachB = devB?.inReach == true

        if want == .none {
            // Removing a link only needs reach over one end (`pairing.forget` is link-level).
            if !reachA && !reachB {
                return .outOfReach(where: placesToChange(for: [aId, bId]))
            }
            var offline: [String] = []
            if reachA && devA?.online != true { offline.append(devA?.name ?? aId) }
            if reachB && devB?.online != true { offline.append(devB?.name ?? bId) }
            // If at least one reachable end is online, it can start now, and if the other is offline it waits for it.
            if !offline.isEmpty {
                return .waits(for: offline)
            }
            return .now
        }

        // Adding a new link requires reach over both ends.
        if !state.linked {
            var unreachable: [String] = []
            if !reachA { unreachable.append(aId) }
            if !reachB { unreachable.append(bId) }
            if !unreachable.isEmpty {
                return .outOfReach(where: placesToChange(for: unreachable))
            }
            var offline: [String] = []
            if devA?.online != true { offline.append(devA?.name ?? aId) }
            if devB?.online != true { offline.append(devB?.name ?? bId) }
            return offline.isEmpty ? .now : .waits(for: offline)
        }

        // Already linked: determine which ends must change their `peerControlsThis`.
        let curAControlsB = (state.current == .both || state.current == .aControlsB)
        let curBControlsA = (state.current == .both || state.current == .bControlsA)
        let wantAControlsB = (want == .both || want == .aControlsB)
        let wantBControlsA = (want == .both || want == .bControlsA)

        // Changing `bControlsA` modifies A's setting (needs reach over A; or if dropping B→A, B controls A so reach over B also has reach over A).
        let aNeedsChange = (curBControlsA != wantBControlsA)
        // Changing `aControlsB` modifies B's setting (needs reach over B; or if dropping A→B, A controls B so reach over A also has reach over B).
        let bNeedsChange = (curAControlsB != wantAControlsB)

        let canChangeA = reachA || (curBControlsA && !wantBControlsA && reachB)
        let canChangeB = reachB || (curAControlsB && !wantAControlsB && reachA)

        var unreachable: [String] = []
        if aNeedsChange && !canChangeA { unreachable.append(aId) }
        if bNeedsChange && !canChangeB { unreachable.append(bId) }
        if !unreachable.isEmpty {
            return .outOfReach(where: placesToChange(for: unreachable))
        }

        var offline: [String] = []
        if aNeedsChange && devA?.online != true { offline.append(devA?.name ?? aId) }
        if bNeedsChange && devB?.online != true { offline.append(devB?.name ?? bId) }
        return offline.isEmpty ? .now : .waits(for: offline)
    }

    /// True if changing `(first, second)` to `want` grants a new computer-to-computer control arrow.
    public func addsComputerControlArrow(first: DeviceID, second: DeviceID, want: LinkWant) -> Bool {
        guard let aId = first.computerKey, let bId = second.computerKey, aId != bId else { return false }
        let current = computerLinkState(between: aId, and: bId).current
        let curAB = current == .both || current == .aControlsB
        let curBA = current == .both || current == .bControlsA
        let wantAB = want == .both || want == .aControlsB
        let wantBA = want == .both || want == .bControlsA
        return (!curAB && wantAB) || (!curBA && wantBA)
    }

    private func placesToChange(for nodeIds: [String]) -> [String] {
        var names: [String] = []
        for nodeId in nodeIds {
            let targetId = DeviceID.forComputerKey(nodeId)
            if let name = computer(nodeId)?.name, !names.contains(name) {
                names.append(name)
            }
            for arrow in arrows {
                if case .phoneToComputer(let phoneId, let cId) = arrow.kind, cId == targetId,
                   let phoneName = device(phoneId)?.name, !names.contains(phoneName) {
                    names.append(phoneName)
                }
            }
        }
        return names
    }

    // MARK: Merging

    /// Merges this phone's paired connections, every computer's latest `/v0/mesh/nodes`
    /// report, and the phone's local outbox into one deduplicated `DeviceGraph`.
    ///
    /// - Parameters:
    ///   - thisPhone: This phone's own `phoneId`, name, and platform.
    ///   - paired: All direct non-revoked connections held by this phone.
    ///   - reports: Latest `MeshNodeListResponse` keyed by connection ID (or `nodeId`).
    ///   - localPending: Entries from this phone's `DeviceChanges` outbox.
    ///   - seenOrder: Previously recorded first-seen order of `DeviceID`s so tiles keep their slots.
    public static func merge(
        thisPhone: ThisPhoneInfo,
        paired: [PairedComputerInfo],
        reports: [String: MeshNodeListResponse],
        localPending: [PendingDeviceChange],
        seenOrder: [DeviceID] = []
    ) -> DeviceGraph {
        let thisId = DeviceID.phone(thisPhone.phoneId)

        // 1. Resolve each paired connection's nodeId (from its own report's self node if available, else cached).
        struct ResolvedPaired {
            var info: PairedComputerInfo
            var nodeId: String?
            var report: MeshNodeListResponse?
        }

        var resolvedPaired: [ResolvedPaired] = paired.map { info in
            let report = reports[info.connectionId] ?? info.nodeId.flatMap { reports[$0] }
            let selfNode = report?.nodes.first(where: \.isSelf)
            let nodeId = selfNode?.nodeId ?? info.nodeId
            return ResolvedPaired(info: info, nodeId: nodeId, report: report)
        }

        // Fold duplicate connections to one installation (same non-nil nodeId) into a single representative.
        var pairedByNodeId: [String: ResolvedPaired] = [:]
        var unkeyedPaired: [ResolvedPaired] = []
        for item in resolvedPaired {
            guard let nodeId = item.nodeId, !nodeId.isEmpty else {
                unkeyedPaired.append(item)
                continue
            }
            if let existing = pairedByNodeId[nodeId] {
                // Prefer connected, then having a report, then newer addedAt.
                let newScore = (item.info.status == .connected ? 4 : 0) + (item.report != nil ? 2 : 0)
                let oldScore = (existing.info.status == .connected ? 4 : 0) + (existing.report != nil ? 2 : 0)
                if newScore > oldScore || (newScore == oldScore && item.info.addedAt > existing.info.addedAt) {
                    pairedByNodeId[nodeId] = item
                }
            } else {
                pairedByNodeId[nodeId] = item
            }
        }
        // Also remember every (nodeId, deviceId) pair belonging to this phone so we fold self-phones cleanly,
        // and map any connectionId -> newly minted nodeId so `"pending:<connId>"` outbox entries migrate cleanly.
        var ownDeviceIdsByNode: [String: Set<String>] = [:]
        var connIdToNodeId: [String: String] = [:]
        for item in resolvedPaired {
            if let nodeId = item.nodeId, !nodeId.isEmpty {
                ownDeviceIdsByNode[nodeId, default: []].insert(item.info.deviceId)
                connIdToNodeId[item.info.connectionId] = nodeId
            }
        }
        let unkeyedConnectionIds = Set(unkeyedPaired.map(\.info.connectionId))
        resolvedPaired = Array(pairedByNodeId.values) + unkeyedPaired

        // Normalize local outbox entries: migrate any `"pending:<connId>"` whose daemon now has a `nodeId`,
        // and drop orphaned `"pending:"` entries whose connection was removed.
        var normalizedLocalPendingByPair: [DevicePair: PendingDeviceChange] = [:]
        for var item in localPending {
            func resolveKey(_ key: String) -> String? {
                guard key.hasPrefix("pending:") else { return key }
                let connId = String(key.dropFirst("pending:".count))
                if let minted = connIdToNodeId[connId] { return minted }
                if unkeyedConnectionIds.contains(connId) { return key }
                return nil
            }
            guard let resolvedA = resolveKey(item.a), let resolvedB = resolveKey(item.b), resolvedA != resolvedB else {
                continue
            }
            let canonical = DevicePair.canonical(resolvedA, resolvedB, want: item.want)
            item.a = canonical.pair.a
            item.b = canonical.pair.b
            item.want = canonical.want
            item.waitingFor = item.waitingFor.compactMap(resolveKey)
            if let existing = normalizedLocalPendingByPair[canonical.pair] {
                if item.createdAt >= existing.createdAt {
                    normalizedLocalPendingByPair[canonical.pair] = item
                }
            } else {
                normalizedLocalPendingByPair[canonical.pair] = item
            }
        }
        let normalizedLocalPending = Array(normalizedLocalPendingByPair.values)

        // Collect all reports keyed by their self nodeId.
        var reportBySelfNodeId: [String: MeshNodeListResponse] = [:]
        for (_, report) in reports {
            if let selfId = report.nodes.first(where: \.isSelf)?.nodeId {
                if let existing = reportBySelfNodeId[selfId], existing.version >= report.version { continue }
                reportBySelfNodeId[selfId] = report
            }
        }
        for (nodeId, item) in pairedByNodeId {
            if let report = item.report {
                if let existing = reportBySelfNodeId[nodeId], existing.version >= report.version { continue }
                reportBySelfNodeId[nodeId] = report
            }
        }

        // 2. Gather computer facts keyed strictly by `nodeId`.
        struct ComputerFacts {
            var nodeId: String
            var name: String?
            var platform: String?
            var selfSawOnline: Bool = false
            var peerSawOnline: Bool = false
            var peerSawOffline: Bool = false
            var since: Int64?
            var wakeable: Bool = false
            var wakeConnectionId: String?
            var meshNode: MeshNode?
            var meshNodeRank: (live: Bool, isSelf: Bool, recordedAt: Int64) = (false, false, -1)
            var pairedConnectionId: String?
            var pairedDeviceId: String?
            var pairedStatus: ConnectionStatus?
            var canLink: Bool = true
        }

        var computers: [String: ComputerFacts] = [:]

        func touchComputer(_ nodeId: String) -> ComputerFacts {
            computers[nodeId] ?? ComputerFacts(nodeId: nodeId)
        }

        // Seed from paired computers (so offline paired computers still appear).
        for (nodeId, item) in pairedByNodeId {
            var facts = touchComputer(nodeId)
            facts.pairedConnectionId = item.info.connectionId
            facts.pairedDeviceId = item.info.deviceId
            facts.pairedStatus = item.info.status
            facts.canLink = item.info.canLink
            if facts.name == nil { facts.name = item.info.name }
            if facts.platform == nil { facts.platform = item.info.platform }
            computers[nodeId] = facts
        }

        // Authoritative directional control map: `control[target][controller] = peerControlsThis`
        // (i.e. whether `target` lets `controller` control `target`).
        // Authority rank:
        //   3 = live (connected) target's own report
        //   2 = live (connected) peer's cached `record.links.peers` for target
        //   1 = offline computer's stale cached report
        //   0 = legacy link default (no `peerControlsThis` / no `links`)
        // Equal ranks tie-break by larger `recordedAt`.
        var control: [String: [String: (allows: Bool, rank: Int, recordedAt: Int64)]] = [:]
        var linkedPairs: Set<DevicePair> = []
        var nonRemovablePairs: Set<DevicePair> = []

        func recordControl(target: String, controller: String, allows: Bool, rank: Int, recordedAt: Int64) {
            guard target != controller else { return }
            if let existing = control[target]?[controller] {
                if existing.rank > rank { return }
                if existing.rank == rank && existing.recordedAt > recordedAt { return }
            }
            control[target, default: [:]][controller] = (allows, rank, recordedAt)
        }

        // Gather phones keyed by `DeviceID`.
        struct PhoneFacts {
            var id: DeviceID
            var name: String
            var platform: String
        }
        var phones: [DeviceID: PhoneFacts] = [
            thisId: PhoneFacts(id: thisId, name: thisPhone.name, platform: thisPhone.platform),
        ]
        var phoneLinks: Set<PhoneComputerEdge> = []

        struct PhoneComputerEdge: Hashable {
            let phone: DeviceID
            let computer: DeviceID
        }

        // Direct phone→computer edges for this phone.
        for (nodeId, _) in pairedByNodeId {
            phoneLinks.insert(PhoneComputerEdge(phone: thisId, computer: .computer(nodeId)))
        }
        for item in unkeyedPaired {
            phoneLinks.insert(PhoneComputerEdge(phone: thisId, computer: .pendingComputer(connectionId: item.info.connectionId)))
        }

        // Daemon-reported pending changes (keyed by canonical pair), ranked live > offline and newer recordedAt.
        var daemonPending: [DevicePair: (change: PendingDeviceChange, rank: Int, recordedAt: Int64)] = [:]

        // Process every report in deterministic order.
        for reporterNodeId in reportBySelfNodeId.keys.sorted() {
            guard let report = reportBySelfNodeId[reporterNodeId] else { continue }
            let reporterConnectionId = pairedByNodeId[reporterNodeId]?.info.connectionId
            let reporterConnected = pairedByNodeId[reporterNodeId].map { $0.info.status == .connected } ?? true
            let selfRank = reporterConnected ? 3 : 1
            let peerCachedRank = reporterConnected ? 2 : 1

            for node in report.nodes {
                guard let nodeId = node.nodeId, !nodeId.isEmpty else { continue }
                let recAt = node.recordedAt ?? node.since ?? 0
                var facts = touchComputer(nodeId)
                if let record = node.record {
                    let candidateRank = (live: reporterConnected, isSelf: node.isSelf, recordedAt: recAt)
                    let beatsExisting: Bool = {
                        if facts.meshNode?.record == nil { return true }
                        if candidateRank.live != facts.meshNodeRank.live { return candidateRank.live }
                        if candidateRank.isSelf != facts.meshNodeRank.isSelf { return candidateRank.isSelf }
                        return candidateRank.recordedAt >= facts.meshNodeRank.recordedAt
                    }()
                    if beatsExisting {
                        facts.name = record.name
                        facts.platform = record.platform
                        facts.meshNode = node
                        facts.meshNodeRank = candidateRank
                    }
                } else if facts.meshNode == nil {
                    facts.meshNode = node
                }
                if node.isSelf {
                    if node.online && reporterConnected { facts.selfSawOnline = true }
                } else if reporterConnected {
                    if node.online { facts.peerSawOnline = true }
                    else { facts.peerSawOffline = true }
                }
                if let since = node.since {
                    if let currentSince = facts.since {
                        facts.since = max(currentSince, since)
                    } else {
                        facts.since = since
                    }
                }
                if !node.isSelf && !node.online && node.wakeable, let connId = reporterConnectionId {
                    facts.wakeable = true
                    if facts.wakeConnectionId == nil { facts.wakeConnectionId = connId }
                }
                computers[nodeId] = facts

                // If this entry is a peer of `reporterNodeId`:
                if !node.isSelf {
                    let pair = DevicePair(reporterNodeId, nodeId)
                    linkedPairs.insert(pair)
                    if node.removable == false || node.source == "config" {
                        nonRemovablePairs.insert(pair)
                    }
                    // `reporterNodeId` says whether `nodeId` controls `reporterNodeId`.
                    if let peerControls = node.peerControlsThis {
                        recordControl(target: reporterNodeId, controller: nodeId, allows: peerControls, rank: selfRank, recordedAt: recAt)
                    } else {
                        // Older daemon without `peerControlsThis`: existing links default to both ways.
                        recordControl(target: reporterNodeId, controller: nodeId, allows: true, rank: 0, recordedAt: 0)
                        recordControl(target: nodeId, controller: reporterNodeId, allows: true, rank: 0, recordedAt: 0)
                    }
                }

                // Read `record.links` (works for both `self` and offline/online peers whose records were exchanged!).
                if let links = node.record?.links {
                    let rank = node.isSelf ? selfRank : peerCachedRank
                    for peer in links.peers {
                        guard !peer.nodeId.isEmpty, peer.nodeId != nodeId else { continue }
                        var peerFacts = touchComputer(peer.nodeId)
                        if peerFacts.name == nil && !peer.name.isEmpty { peerFacts.name = peer.name }
                        if (peerFacts.platform ?? "").isEmpty && !peer.platform.isEmpty { peerFacts.platform = peer.platform }
                        computers[peer.nodeId] = peerFacts

                        linkedPairs.insert(DevicePair(nodeId, peer.nodeId))
                        recordControl(target: nodeId, controller: peer.nodeId, allows: peer.peerControlsThis, rank: rank, recordedAt: recAt)
                    }
                    for phone in links.phones {
                        let resolvedPhoneId: DeviceID
                        if let pid = phone.phoneId, !pid.isEmpty {
                            resolvedPhoneId = .phone(pid)
                        } else if ownDeviceIdsByNode[nodeId]?.contains(phone.deviceId) == true {
                            resolvedPhoneId = thisId
                        } else {
                            resolvedPhoneId = .unidentifiedPhone(computerNodeId: nodeId, deviceId: phone.deviceId)
                        }
                        if resolvedPhoneId != thisId {
                            if phones[resolvedPhoneId] == nil {
                                phones[resolvedPhoneId] = PhoneFacts(id: resolvedPhoneId, name: phone.name, platform: phone.platform)
                            }
                        }
                        phoneLinks.insert(PhoneComputerEdge(phone: resolvedPhoneId, computer: .computer(nodeId)))
                        for reportedComputer in phone.computers where !reportedComputer.nodeId.isEmpty {
                            var compFacts = touchComputer(reportedComputer.nodeId)
                            if compFacts.name == nil && !reportedComputer.name.isEmpty { compFacts.name = reportedComputer.name }
                            if (compFacts.platform ?? "").isEmpty && !reportedComputer.platform.isEmpty { compFacts.platform = reportedComputer.platform }
                            computers[reportedComputer.nodeId] = compFacts
                            phoneLinks.insert(PhoneComputerEdge(phone: resolvedPhoneId, computer: .computer(reportedComputer.nodeId)))
                        }
                    }
                    for pendingItem in links.pending {
                        guard pendingItem.a != pendingItem.b else { continue }
                        let canonical = DevicePair.canonical(pendingItem.a, pendingItem.b, want: pendingItem.want)
                        let shouldReplace: Bool = {
                            guard let existing = daemonPending[canonical.pair] else { return true }
                            if rank != existing.rank { return rank > existing.rank }
                            return recAt >= existing.recordedAt
                        }()
                        if shouldReplace {
                            daemonPending[canonical.pair] = (
                                PendingDeviceChange(
                                    a: canonical.pair.a,
                                    b: canonical.pair.b,
                                    want: canonical.want,
                                    waitingFor: pendingItem.waitingFor,
                                    fromPhoneOutbox: false
                                ),
                                rank,
                                recAt
                            )
                        }
                    }
                }
            }
        }

        // Include any keyed computers named in the phone's local pending outbox
        // (never materialize phantom `.computer("pending:...")` tiles — unkeyed paired computers already own `"pending:..."`).
        for item in normalizedLocalPending {
            if !item.a.hasPrefix("pending:"), computers[item.a] == nil { computers[item.a] = ComputerFacts(nodeId: item.a) }
            if !item.b.hasPrefix("pending:"), computers[item.b] == nil { computers[item.b] = ComputerFacts(nodeId: item.b) }
        }

        // 3. Build merged pending map (phone outbox overrides daemon pending for the same pair).
        var mergedPendingByPair: [DevicePair: PendingDeviceChange] = daemonPending.mapValues(\.change)
        for item in normalizedLocalPending {
            mergedPendingByPair[item.pair] = item
        }

        // 4. Build computer–computer arrows.
        var allComputerPairs = linkedPairs.union(mergedPendingByPair.keys)
        // Also ensure pairs with directional control facts are included.
        for (target, controllers) in control {
            for (controller, _) in controllers {
                allComputerPairs.insert(DevicePair(target, controller))
            }
        }

        var arrows: [DeviceArrow] = []
        var activePending: [PendingDeviceChange] = []
        var removableComputerIds: Set<String> = []

        for pair in allComputerPairs.sorted() {
            let a = pair.a
            let b = pair.b
            let aControlsB = control[b]?[a]?.allows ?? false
            let bControlsA = control[a]?[b]?.allows ?? false
            let current: LinkWant
            switch (aControlsB, bControlsA) {
            case (true, true): current = .both
            case (true, false): current = .aControlsB
            case (false, true): current = .bControlsA
            case (false, false): current = .none
            }
            let linked = linkedPairs.contains(pair)
            let removable = !nonRemovablePairs.contains(pair)
            if linked && removable {
                removableComputerIds.insert(a)
                removableComputerIds.insert(b)
            }
            var pendingEntry = mergedPendingByPair[pair]
            // Drop daemon pending that already matches current state (phone outbox with failure stays visible).
            if let entry = pendingEntry, entry.want == current, entry.failure == nil, !entry.fromPhoneOutbox {
                pendingEntry = nil
            }
            if let entry = pendingEntry {
                activePending.append(entry)
            }
            if linked || current != .none || pendingEntry != nil {
                arrows.append(DeviceArrow(kind: .computerPair(
                    a: a, b: b, current: current, linked: linked, removable: removable, pending: pendingEntry
                )))
            }
        }

        // Add phone→computer arrows.
        for edge in phoneLinks.sorted(by: { ($0.phone, $0.computer) < ($1.phone, $1.computer) }) {
            arrows.append(DeviceArrow(kind: .phoneToComputer(phoneId: edge.phone, computerId: edge.computer)))
        }

        // 5. Compute flow membership (connected group of this device vs "Not linked" strip).
        // Direct computers paired with this phone seed the flow; computer-to-computer arrows expand it.
        var inFlowComputers: Set<DeviceID> = []
        var queue: [String] = []
        for (nodeId, _) in pairedByNodeId {
            let id = DeviceID.computer(nodeId)
            inFlowComputers.insert(id)
            queue.append(nodeId)
        }
        for item in unkeyedPaired {
            let pendingId = DeviceID.pendingComputer(connectionId: item.info.connectionId)
            inFlowComputers.insert(pendingId)
            queue.append("pending:\(item.info.connectionId)")
        }
        while !queue.isEmpty {
            let current = queue.removeFirst()
            for arrow in arrows {
                guard case .computerPair(let a, let b, let state, _, _, let pending) = arrow.kind,
                      state != .none || pending != nil else { continue }
                let idA = DeviceID.forComputerKey(a)
                let idB = DeviceID.forComputerKey(b)
                if a == current, !inFlowComputers.contains(idB) {
                    inFlowComputers.insert(idB)
                    queue.append(b)
                } else if b == current, !inFlowComputers.contains(idA) {
                    inFlowComputers.insert(idA)
                    queue.append(a)
                }
            }
        }

        var inFlowPhones: Set<DeviceID> = [thisId]
        for edge in phoneLinks where inFlowComputers.contains(edge.computer) {
            inFlowPhones.insert(edge.phone)
        }

        // 6. Compute reachability from this phone: direct paired computers + peers they control.
        let directReach: Set<String> = Set(pairedByNodeId.keys)
        var inReach: Set<String> = directReach
        for nodeId in computers.keys where !directReach.contains(nodeId) {
            if directReach.contains(where: { controller in control[nodeId]?[controller]?.allows == true }) {
                inReach.insert(nodeId)
            }
        }

        // 7. Build device tiles.
        var tilesById: [DeviceID: DeviceTile] = [:]

        // Phones
        for (id, phone) in phones {
            tilesById[id] = DeviceTile(
                id: id,
                kind: .phone(platform: phone.platform),
                name: phone.name,
                isThisDevice: id == thisId,
                online: id == thisId,
                inFlow: inFlowPhones.contains(id),
                inReach: id == thisId,
                directlyPaired: id == thisId
            )
        }

        // Keyed computers
        for (nodeId, facts) in computers {
            let id = DeviceID.computer(nodeId)
            let isOnline: Bool
            if facts.selfSawOnline || facts.peerSawOnline || facts.pairedStatus == .connected {
                // A computer the phone itself sees online stays online even if a peer cannot reach it.
                isOnline = true
            } else {
                isOnline = false
            }
            tilesById[id] = DeviceTile(
                id: id,
                kind: .computer(DeviceKind(platform: facts.platform ?? "")),
                name: facts.name ?? nodeId,
                isThisDevice: false,
                online: isOnline,
                since: facts.since,
                wakeable: !isOnline && facts.wakeable,
                wakeConnectionId: !isOnline ? facts.wakeConnectionId : nil,
                pairedConnectionId: facts.pairedConnectionId,
                pairedDeviceId: facts.pairedDeviceId,
                meshNode: facts.meshNode,
                inFlow: inFlowComputers.contains(id),
                inReach: inReach.contains(nodeId),
                directlyPaired: facts.pairedConnectionId != nil,
                hasRemovableLinks: removableComputerIds.contains(nodeId),
                canLink: facts.canLink
            )
        }

        // Unkeyed paired computers (fresh daemons before their first link mints a nodeId)
        for item in unkeyedPaired {
            let id = DeviceID.pendingComputer(connectionId: item.info.connectionId)
            let selfNode = item.report?.nodes.first(where: \.isSelf)
            let name = selfNode?.record?.name ?? item.info.name
            let platform = selfNode?.record?.platform ?? item.info.platform ?? ""
            tilesById[id] = DeviceTile(
                id: id,
                kind: .computer(DeviceKind(platform: platform)),
                name: name,
                isThisDevice: false,
                online: item.info.status == .connected,
                since: selfNode?.since,
                pairedConnectionId: item.info.connectionId,
                pairedDeviceId: item.info.deviceId,
                meshNode: selfNode,
                inFlow: true,
                inReach: true,
                directlyPaired: true,
                hasRemovableLinks: false,
                canLink: item.info.canLink
            )
        }

        // 8. Order stably by `seenOrder`, appending newly-seen IDs deterministically.
        var orderedTiles: [DeviceTile] = []
        var placed: Set<DeviceID> = []
        for id in seenOrder {
            if let tile = tilesById[id], !placed.contains(id) {
                orderedTiles.append(tile)
                placed.insert(id)
            }
        }
        for id in tilesById.keys.sorted() where !placed.contains(id) {
            if let tile = tilesById[id] {
                orderedTiles.append(tile)
                placed.insert(id)
            }
        }

        let anyCanLink = paired.isEmpty || paired.contains(where: \.canLink)
        return DeviceGraph(
            thisDeviceId: thisId,
            devices: orderedTiles,
            arrows: arrows,
            pending: activePending,
            anyCanLink: anyCanLink
        )
    }
}
