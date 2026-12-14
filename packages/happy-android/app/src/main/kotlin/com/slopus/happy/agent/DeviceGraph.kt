package com.slopus.happy.agent

import kotlinx.serialization.Serializable

/** What kind of computer a mesh record describes, by `record.platform`. */
enum class DeviceKind {
    Mac, Windows, Linux, Other;

    companion object {
        fun fromPlatform(platform: String): DeviceKind = when (platform.lowercase()) {
            "darwin" -> Mac
            "win32" -> Windows
            "linux" -> Linux
            else -> Other
        }
    }
}

/**
 * Stable identity for one device on the map. Always derived from the agent's
 * own IDs (`nodeId`, `phoneId`, `deviceId`), never a display name.
 */
@Serializable
sealed interface DeviceId : Comparable<DeviceId> {
    @Serializable
    data class Phone(val id: String) : DeviceId

    @Serializable
    data class UnidentifiedPhone(val computerNodeId: String, val deviceId: String) : DeviceId

    @Serializable
    data class Computer(val id: String) : DeviceId

    /** A paired connection whose `nodeId` has not been read from `/v0/mesh/nodes` yet. */
    @Serializable
    data class PendingComputer(val connectionId: String) : DeviceId

    val nodeId: String? get() = (this as? Computer)?.id
    val phoneId: String? get() = (this as? Phone)?.id
    val isPhone: Boolean get() = this is Phone || this is UnidentifiedPhone

    /** Pair key understood by [DeviceChanges] / [DevicePair] for any computer (minted or pending). */
    val computerPairKey: String?
        get() = when (this) {
            is Computer -> id
            is PendingComputer -> "$PENDING_PREFIX$connectionId"
            is Phone, is UnidentifiedPhone -> null
        }

    val stableKey: String
        get() = when (this) {
            is Phone -> "phone:$id"
            is UnidentifiedPhone -> "phone-device:$computerNodeId:$deviceId"
            is Computer -> "computer:$id"
            is PendingComputer -> "$PENDING_PREFIX$connectionId"
        }

    override fun compareTo(other: DeviceId): Int = stableKey.compareTo(other.stableKey)

    companion object {
        const val PENDING_PREFIX = "pending:"

        fun computerFromPairKey(key: String): DeviceId =
            if (key.startsWith(PENDING_PREFIX)) PendingComputer(key.removePrefix(PENDING_PREFIX))
            else Computer(key)
    }
}

/** Canonical unordered pair of computer node IDs (`a <= b`). */
@Serializable
data class DevicePair private constructor(val a: String, val b: String) : Comparable<DevicePair> {
    /** Rewrites canonical `want` into `(first, second)` orientation. */
    fun orient(want: LinkWant, first: String, second: String): LinkWant =
        if (first <= second) want else want.flipped()

    override fun compareTo(other: DevicePair): Int =
        if (a == other.a) b.compareTo(other.b) else a.compareTo(other.a)

    companion object {
        operator fun invoke(first: String, second: String): DevicePair =
            if (first <= second) DevicePair(first, second) else DevicePair(second, first)

        /** Rewrites `want` from `(first, second)` orientation into canonical `(a, b)` orientation. */
        fun canonical(first: String, second: String, want: LinkWant): Pair<DevicePair, LinkWant> =
            if (first <= second) DevicePair(first, second) to want
            else DevicePair(second, first) to want.flipped()
    }
}

/** One paired direct computer connection held by this phone. */
data class PairedComputerInfo(
    val connectionId: String,
    val deviceId: String,
    val nodeId: String?,
    val name: String,
    val platform: String?,
    val connected: Boolean,
    val addedAt: Long = 0L,
    val canLink: Boolean = true,
)

/** Information about this phone itself. */
data class ThisPhoneInfo(
    val phoneId: String,
    val name: String,
    val platform: String = "android",
)

/** One pending or failed pair change (from either the phone's outbox or a computer's `record.links.pending`). */
@Serializable
data class PendingDeviceChange(
    /** Canonical `a <= b`. */
    val a: String,
    val b: String,
    val want: LinkWant,
    val waitingFor: List<String> = emptyList(),
    val idempotencyKey: String = AgentClient.newId(),
    val createdAt: Long = System.currentTimeMillis(),
    val failure: MeshLinkFailure? = null,
    /** True when stored in this phone's own outbox; false when reported by a computer daemon. */
    val fromPhoneOutbox: Boolean = true,
) {
    val pair: DevicePair get() = DevicePair(a, b)

    companion object {
        fun canonical(
            a: String,
            b: String,
            want: LinkWant,
            waitingFor: List<String> = emptyList(),
            idempotencyKey: String = AgentClient.newId(),
            createdAt: Long = System.currentTimeMillis(),
            failure: MeshLinkFailure? = null,
            fromPhoneOutbox: Boolean = true,
        ): PendingDeviceChange {
            val (pair, canonicalWant) = DevicePair.canonical(a, b, want)
            return PendingDeviceChange(
                a = pair.a,
                b = pair.b,
                want = canonicalWant,
                waitingFor = waitingFor,
                idempotencyKey = idempotencyKey,
                createdAt = createdAt,
                failure = failure,
                fromPhoneOutbox = fromPhoneOutbox,
            )
        }
    }
}

/** One device tile on the map. */
data class DeviceTile(
    val id: DeviceId,
    val kind: Kind,
    val name: String,
    val isThisDevice: Boolean,
    val online: Boolean,
    val since: Long? = null,
    val wakeable: Boolean = false,
    val wakeConnectionId: String? = null,
    val pairedConnectionId: String? = null,
    val pairedDeviceId: String? = null,
    val meshNode: MeshNode? = null,
    /** Whether this device is in the connected group of "this device" (false = "Not linked" strip). */
    val inFlow: Boolean = true,
    /** Whether the phone can reach this device to change its links (directly paired, or via a paired computer that controls it). */
    val inReach: Boolean = false,
    /** True when the phone itself holds a device credential for this computer. */
    val directlyPaired: Boolean = false,
    /** True when at least one computer-to-computer link can be removed. */
    val hasRemovableLinks: Boolean = false,
    /** True when this computer advertises `capabilities.meshPairing`. */
    val canLink: Boolean = true,
) {
    sealed interface Kind {
        data class Phone(val platform: String) : Kind
        data class Computer(val kind: DeviceKind) : Kind
    }
}

/** One pair relationship between two devices on the map. */
data class DeviceArrow(val kind: Kind) {
    sealed interface Kind {
        /** Phone → computer (always one way). */
        data class PhoneToComputer(val phoneId: DeviceId, val computerId: DeviceId) : Kind

        /** Computer ↔ computer (canonical `a <= b`). */
        data class ComputerPair(
            val a: String,
            val b: String,
            val current: LinkWant,
            val linked: Boolean,
            val removable: Boolean,
            val pending: PendingDeviceChange?,
        ) : Kind
    }

    val from: DeviceId
        get() = when (kind) {
            is Kind.PhoneToComputer -> kind.phoneId
            is Kind.ComputerPair -> DeviceId.computerFromPairKey(kind.a)
        }

    val to: DeviceId
        get() = when (kind) {
            is Kind.PhoneToComputer -> kind.computerId
            is Kind.ComputerPair -> DeviceId.computerFromPairKey(kind.b)
        }

    /** True when this arrow should be drawn as a line on the map (either active control or pending change). */
    val isVisibleOnMap: Boolean
        get() = when (kind) {
            is Kind.PhoneToComputer -> true
            is Kind.ComputerPair -> kind.current != LinkWant.None || kind.pending != null
        }

    /** The direction drawn on the map: pending's wanted direction if pending, else current direction. */
    val drawnDirection: LinkWant
        get() = when (kind) {
            is Kind.PhoneToComputer -> LinkWant.AControlsB
            is Kind.ComputerPair -> kind.pending?.want ?: kind.current
        }

    val isPending: Boolean
        get() = kind is Kind.ComputerPair && kind.pending != null && kind.pending.failure == null

    val failure: MeshLinkFailure?
        get() = (kind as? Kind.ComputerPair)?.pending?.failure
}

/** Resolved link state for one ordered computer pair `(first, second)`. */
data class ComputerLinkState(
    val current: LinkWant,
    val linked: Boolean,
    val removable: Boolean,
    val pending: PendingDeviceChange?,
)

/** What will happen if the user taps Apply on a pair change. */
sealed interface PairChangePlan {
    /** Selected option equals current state and nothing is pending. */
    data object AlreadyCurrent : PairChangePlan

    /** Selected option equals current state and cancels a pending change. */
    data object CancelsPending : PairChangePlan

    /** Can be carried out right now. */
    data object Now : PairChangePlan

    /** In reach, but at least one computer that must act is currently offline. */
    data class Waits(val computerNames: List<String>) : PairChangePlan

    /** Not in reach from this device; names where the change can be made. */
    data class OutOfReach(val places: List<String>) : PairChangePlan

    /** A computer link is configured in `happy.toml` and cannot be removed from the app. */
    data object ConfiguredInFile : PairChangePlan

    /** Linking a phone to a computer requires scanning the computer's QR code. */
    data object RequiresPairingScan : PairChangePlan

    /** Removing this phone's arrow revokes this phone on that computer. */
    data class RevokesSelf(val online: Boolean, val computerName: String) : PairChangePlan

    /** Another phone's pairing can only be changed on that phone or the computer. */
    data class ChangeOnOtherDevice(val places: List<String>) : PairChangePlan
}

/** The complete merged device graph for the Device Map and its pair/tile sheets. */
data class DeviceGraph(
    val thisDeviceId: DeviceId,
    /** All known devices in stable first-seen order. */
    val devices: List<DeviceTile>,
    /** Arrows between devices (all phone→computer arrows plus computer pairs that are linked or pending). */
    val arrows: List<DeviceArrow>,
    /** All active pending/failed computer pair changes. */
    val pending: List<PendingDeviceChange>,
    /** Whether at least one paired computer supports linking (`capabilities.meshPairing`). */
    val anyCanLink: Boolean = true,
) {
    val thisDevice: DeviceTile? get() = devices.firstOrNull { it.id == thisDeviceId }
    val otherPhonesInFlow: List<DeviceTile> get() = devices.filter { it.inFlow && it.id.isPhone && !it.isThisDevice }
    val computersInFlow: List<DeviceTile> get() = devices.filter { it.inFlow && !it.id.isPhone }
    val outsideFlow: List<DeviceTile> get() = devices.filter { !it.inFlow }
    val failedChanges: List<PendingDeviceChange> get() = pending.filter { it.failure != null }

    fun device(id: DeviceId): DeviceTile? = devices.firstOrNull { it.id == id }
    fun computer(nodeId: String): DeviceTile? =
        device(DeviceId.computerFromPairKey(nodeId)) ?: device(DeviceId.Computer(nodeId))

    /** Current arrow state between two computers `(first, second)` in that orientation. */
    fun computerLinkState(first: String, second: String): ComputerLinkState {
        val pair = DevicePair(first, second)
        for (arrow in arrows) {
            val cp = arrow.kind as? DeviceArrow.Kind.ComputerPair ?: continue
            if (cp.a == pair.a && cp.b == pair.b) {
                val oriented = pair.orient(cp.current, first, second)
                return ComputerLinkState(oriented, cp.linked, cp.removable, cp.pending)
            }
        }
        val pendingMatch = pending.firstOrNull { it.pair == pair }
        return ComputerLinkState(LinkWant.None, linked = false, removable = true, pending = pendingMatch)
    }

    /** True when a phone→computer arrow exists between `phoneId` and `computerId`. */
    fun isPhoneLinked(phoneId: DeviceId, computerId: DeviceId): Boolean =
        arrows.any { arrow ->
            val edge = arrow.kind as? DeviceArrow.Kind.PhoneToComputer
            edge != null && edge.phoneId == phoneId && edge.computerId == computerId
        }

    /** Computes what will happen if the user picks `want` for `(first, second)`. */
    fun changePlan(first: DeviceId, second: DeviceId, want: LinkWant): PairChangePlan {
        // Phone–computer pair
        if (first.isPhone != second.isPhone) {
            val phoneId = if (first.isPhone) first else second
            val computerId = if (first.isPhone) second else first
            val computer = device(computerId)
            val isLinked = isPhoneLinked(phoneId, computerId)
            val wantLinked = want != LinkWant.None
            if (phoneId != thisDeviceId) {
                val places = listOfNotNull(computer?.name, device(phoneId)?.name)
                return if (wantLinked == isLinked) PairChangePlan.AlreadyCurrent
                else PairChangePlan.ChangeOnOtherDevice(places)
            }
            if (wantLinked == isLinked) return PairChangePlan.AlreadyCurrent
            if (wantLinked) return PairChangePlan.RequiresPairingScan
            return PairChangePlan.RevokesSelf(
                online = computer?.online == true,
                computerName = computer?.name.orEmpty(),
            )
        }

        // Computer–computer pair (accepts both minted nodeIds and PendingComputer keys).
        val aId = first.computerPairKey ?: return PairChangePlan.AlreadyCurrent
        val bId = second.computerPairKey ?: return PairChangePlan.AlreadyCurrent
        if (aId == bId) return PairChangePlan.AlreadyCurrent

        val state = computerLinkState(aId, bId)
        if (state.current == want) {
            return if (state.pending != null) PairChangePlan.CancelsPending else PairChangePlan.AlreadyCurrent
        }
        if (want == LinkWant.None && !state.removable) {
            return PairChangePlan.ConfiguredInFile
        }

        val devA = computer(aId)
        val devB = computer(bId)
        val reachA = devA?.inReach == true
        val reachB = devB?.inReach == true

        if (want == LinkWant.None) {
            // Removing a link only needs reach over one end (`pairing.forget` is link-level).
            if (!reachA && !reachB) {
                return PairChangePlan.OutOfReach(placesToChange(listOf(aId, bId)))
            }
            val offline = mutableListOf<String>()
            if (reachA && devA?.online != true) offline += devA?.name ?: aId
            if (reachB && devB?.online != true) offline += devB?.name ?: bId
            return if (offline.isNotEmpty()) PairChangePlan.Waits(offline) else PairChangePlan.Now
        }

        // Adding a new link requires reach over both ends.
        if (!state.linked) {
            val unreachable = mutableListOf<String>()
            if (!reachA) unreachable += aId
            if (!reachB) unreachable += bId
            if (unreachable.isNotEmpty()) {
                return PairChangePlan.OutOfReach(placesToChange(unreachable))
            }
            val offline = mutableListOf<String>()
            if (devA?.online != true) offline += devA?.name ?: aId
            if (devB?.online != true) offline += devB?.name ?: bId
            return if (offline.isEmpty()) PairChangePlan.Now else PairChangePlan.Waits(offline)
        }

        // Already linked: determine which ends must change their `peerControlsThis`.
        val curAControlsB = state.current == LinkWant.Both || state.current == LinkWant.AControlsB
        val curBControlsA = state.current == LinkWant.Both || state.current == LinkWant.BControlsA
        val wantAControlsB = want == LinkWant.Both || want == LinkWant.AControlsB
        val wantBControlsA = want == LinkWant.Both || want == LinkWant.BControlsA

        val aNeedsChange = curBControlsA != wantBControlsA
        val bNeedsChange = curAControlsB != wantAControlsB

        val canChangeA = reachA || (curBControlsA && !wantBControlsA && reachB)
        val canChangeB = reachB || (curAControlsB && !wantAControlsB && reachA)

        val unreachable = mutableListOf<String>()
        if (aNeedsChange && !canChangeA) unreachable += aId
        if (bNeedsChange && !canChangeB) unreachable += bId
        if (unreachable.isNotEmpty()) {
            return PairChangePlan.OutOfReach(placesToChange(unreachable))
        }

        val offline = mutableListOf<String>()
        if (aNeedsChange && devA?.online != true) offline += devA?.name ?: aId
        if (bNeedsChange && devB?.online != true) offline += devB?.name ?: bId
        return if (offline.isEmpty()) PairChangePlan.Now else PairChangePlan.Waits(offline)
    }

    /** True if changing `(first, second)` to `want` grants a new computer-to-computer control arrow. */
    fun addsComputerControlArrow(first: DeviceId, second: DeviceId, want: LinkWant): Boolean {
        val aId = first.computerPairKey ?: return false
        val bId = second.computerPairKey ?: return false
        if (aId == bId) return false
        val current = computerLinkState(aId, bId).current
        val curAB = current == LinkWant.Both || current == LinkWant.AControlsB
        val curBA = current == LinkWant.Both || current == LinkWant.BControlsA
        val wantAB = want == LinkWant.Both || want == LinkWant.AControlsB
        val wantBA = want == LinkWant.Both || want == LinkWant.BControlsA
        return (!curAB && wantAB) || (!curBA && wantBA)
    }

    private fun placesToChange(nodeIds: List<String>): List<String> {
        val names = mutableListOf<String>()
        for (nodeId in nodeIds) {
            computer(nodeId)?.name?.let { if (it !in names) names += it }
            val compDeviceId = DeviceId.computerFromPairKey(nodeId)
            for (arrow in arrows) {
                val edge = arrow.kind as? DeviceArrow.Kind.PhoneToComputer ?: continue
                if (edge.computerId == compDeviceId) {
                    device(edge.phoneId)?.name?.let { if (it !in names) names += it }
                }
            }
        }
        return names
    }

    companion object {
        private data class ResolvedPaired(
            val info: PairedComputerInfo,
            val nodeId: String?,
            val report: MeshNodeListResponse?,
        )

        private data class ComputerFacts(
            val nodeId: String,
            var name: String? = null,
            var platform: String? = null,
            var selfSawOnline: Boolean = false,
            var peerSawOnline: Boolean = false,
            var peerSawOffline: Boolean = false,
            var pairedConnected: Boolean? = null,
            var since: Long? = null,
            var wakeable: Boolean = false,
            var wakeConnectionId: String? = null,
            var meshNode: MeshNode? = null,
            var pairedConnectionId: String? = null,
            var pairedDeviceId: String? = null,
            var canLink: Boolean = true,
        )

        private data class ControlVote(val allows: Boolean, val rank: Int)

        private data class PhoneFacts(
            val id: DeviceId,
            val name: String,
            val platform: String,
        )

        private data class PhoneComputerEdge(
            val phone: DeviceId,
            val computer: DeviceId,
        ) : Comparable<PhoneComputerEdge> {
            override fun compareTo(other: PhoneComputerEdge): Int {
                val p = phone.compareTo(other.phone)
                return if (p != 0) p else computer.compareTo(other.computer)
            }
        }

        /**
         * Merges this phone's paired connections, every computer's latest `/v0/mesh/nodes`
         * report, and the phone's local outbox into one deduplicated [DeviceGraph].
         *
         * Identity always comes from the agent's IDs (`nodeId`, `phoneId`, `deviceId`).
         * Duplicate connections to one installation fold into one tile.
         */
        fun merge(
            thisPhone: ThisPhoneInfo,
            paired: List<PairedComputerInfo>,
            reports: Map<String, MeshNodeListResponse>,
            localPending: List<PendingDeviceChange>,
            seenOrder: List<DeviceId> = emptyList(),
        ): DeviceGraph {
            val thisId = DeviceId.Phone(thisPhone.phoneId)

            // 1. Resolve each paired connection's nodeId (from its own report's self node if available, else cached).
            val rawResolved = paired.map { info ->
                val report = reports[info.connectionId] ?: info.nodeId?.let { reports[it] }
                val selfNode = report?.nodes?.firstOrNull { it.isSelf }
                val nodeId = selfNode?.nodeId ?: info.nodeId
                ResolvedPaired(info = info, nodeId = nodeId, report = report)
            }

            // Fold duplicate connections to one installation (same non-empty nodeId) into a single representative.
            val pairedByNodeId = LinkedHashMap<String, ResolvedPaired>()
            val unkeyedPaired = mutableListOf<ResolvedPaired>()
            val ownDeviceIdsByNode = HashMap<String, MutableSet<String>>()

            for (item in rawResolved) {
                val nodeId = item.nodeId?.takeIf { it.isNotEmpty() }
                if (nodeId == null) {
                    unkeyedPaired += item
                    continue
                }
                ownDeviceIdsByNode.getOrPut(nodeId) { HashSet() }.add(item.info.deviceId)
                val existing = pairedByNodeId[nodeId]
                if (existing == null) {
                    pairedByNodeId[nodeId] = item
                } else {
                    val newScore = (if (item.info.connected) 4 else 0) + (if (item.report != null) 2 else 0)
                    val oldScore = (if (existing.info.connected) 4 else 0) + (if (existing.report != null) 2 else 0)
                    if (newScore > oldScore || (newScore == oldScore && item.info.addedAt > existing.info.addedAt)) {
                        pairedByNodeId[nodeId] = item
                    }
                }
            }

            // Collect all reports keyed by their self nodeId (keeping highest version).
            val reportBySelfNodeId = LinkedHashMap<String, MeshNodeListResponse>()
            for ((_, report) in reports) {
                val selfId = report.nodes.firstOrNull { it.isSelf }?.nodeId?.takeIf { it.isNotEmpty() } ?: continue
                val existing = reportBySelfNodeId[selfId]
                if (existing == null || report.version >= existing.version) {
                    reportBySelfNodeId[selfId] = report
                }
            }
            for ((nodeId, item) in pairedByNodeId) {
                val report = item.report ?: continue
                val existing = reportBySelfNodeId[nodeId]
                if (existing == null || report.version >= existing.version) {
                    reportBySelfNodeId[nodeId] = report
                }
            }

            // 2. Gather computer facts keyed strictly by `nodeId`.
            val computers = LinkedHashMap<String, ComputerFacts>()
            fun touchComputer(nodeId: String): ComputerFacts =
                computers.getOrPut(nodeId) { ComputerFacts(nodeId) }

            // Seed from paired computers so offline paired computers still appear.
            for ((nodeId, item) in pairedByNodeId) {
                val facts = touchComputer(nodeId)
                facts.pairedConnectionId = item.info.connectionId
                facts.pairedDeviceId = item.info.deviceId
                facts.pairedConnected = item.info.connected
                facts.canLink = item.info.canLink
                if (facts.name == null) facts.name = item.info.name
                if (facts.platform == null) facts.platform = item.info.platform
            }

            // Authoritative directional control map: `control[target][controller] = peerControlsThis`
            // Rank: 2 = target's own report, 1 = target's `record.links.peers` carried by a peer, 0 = legacy default.
            val control = HashMap<String, HashMap<String, ControlVote>>()
            val linkedPairs = HashSet<DevicePair>()
            val nonRemovablePairs = HashSet<DevicePair>()

            fun recordControl(target: String, controller: String, allows: Boolean, rank: Int) {
                if (target == controller) return
                val targetMap = control.getOrPut(target) { HashMap() }
                val existing = targetMap[controller]
                if (existing != null && existing.rank > rank) return
                targetMap[controller] = ControlVote(allows, rank)
            }

            // Phones keyed by DeviceId.
            val phones = LinkedHashMap<DeviceId, PhoneFacts>()
            phones[thisId] = PhoneFacts(thisId, thisPhone.name, thisPhone.platform)
            val phoneLinks = HashSet<PhoneComputerEdge>()

            for (nodeId in pairedByNodeId.keys) {
                phoneLinks += PhoneComputerEdge(thisId, DeviceId.Computer(nodeId))
            }
            for (item in unkeyedPaired) {
                phoneLinks += PhoneComputerEdge(thisId, DeviceId.PendingComputer(item.info.connectionId))
            }

            // Daemon-reported pending changes (keyed by canonical pair).
            val daemonPending = LinkedHashMap<DevicePair, PendingDeviceChange>()

            // Process every report.
            for ((reporterNodeId, report) in reportBySelfNodeId) {
                val reporterConnectionId = pairedByNodeId[reporterNodeId]?.info?.connectionId
                val reporterConnected = pairedByNodeId[reporterNodeId]?.info?.connected ?: true
                for (node in report.nodes) {
                    val nodeId = node.nodeId?.takeIf { it.isNotEmpty() } ?: continue
                    val facts = touchComputer(nodeId)
                    val record = node.record
                    if (record != null) {
                        facts.name = record.name
                        facts.platform = record.platform
                        if (facts.meshNode == null || node.isSelf || facts.meshNode?.record == null || (node.online && facts.meshNode?.online != true)) {
                            facts.meshNode = node
                        }
                    } else if (facts.meshNode == null) {
                        facts.meshNode = node
                    }
                    if (node.isSelf) {
                        if (node.online && reporterConnected) facts.selfSawOnline = true
                    } else if (reporterConnected) {
                        if (node.online) facts.peerSawOnline = true
                        else facts.peerSawOffline = true
                    }
                    node.since?.let { since ->
                        facts.since = facts.since?.let { maxOf(it, since) } ?: since
                    }
                    if (!node.isSelf && !node.online && node.wakeable && reporterConnectionId != null) {
                        facts.wakeable = true
                        if (facts.wakeConnectionId == null) facts.wakeConnectionId = reporterConnectionId
                    }

                    // If this entry is a peer of `reporterNodeId`:
                    if (!node.isSelf) {
                        val pair = DevicePair(reporterNodeId, nodeId)
                        linkedPairs += pair
                        if (node.removable == false || node.source == "config") {
                            nonRemovablePairs += pair
                        }
                        val peerControls = node.peerControlsThis
                        if (peerControls != null) {
                            recordControl(target = reporterNodeId, controller = nodeId, allows = peerControls, rank = 2)
                        } else {
                            // Older daemon without `peerControlsThis`: existing links default to both ways.
                            recordControl(target = reporterNodeId, controller = nodeId, allows = true, rank = 0)
                            recordControl(target = nodeId, controller = reporterNodeId, allows = true, rank = 0)
                        }
                    }

                    // Read `record.links` (works for both `self` and peer records exchanged over mesh).
                    val links = record?.links ?: continue
                    val rank = if (node.isSelf) 2 else 1
                    for (peer in links.peers) {
                        if (peer.nodeId.isEmpty() || peer.nodeId == nodeId) continue
                        val peerFacts = touchComputer(peer.nodeId)
                        if (peerFacts.name == null && peer.name.isNotEmpty()) peerFacts.name = peer.name
                        if (peerFacts.platform.isNullOrEmpty() && peer.platform.isNotEmpty()) peerFacts.platform = peer.platform
                        linkedPairs += DevicePair(nodeId, peer.nodeId)
                        recordControl(target = nodeId, controller = peer.nodeId, allows = peer.peerControlsThis, rank = rank)
                    }
                    for (phone in links.phones) {
                        val resolvedPhoneId: DeviceId = when {
                            !phone.phoneId.isNullOrEmpty() -> DeviceId.Phone(phone.phoneId)
                            ownDeviceIdsByNode[nodeId]?.contains(phone.deviceId) == true -> thisId
                            else -> DeviceId.UnidentifiedPhone(nodeId, phone.deviceId)
                        }
                        if (resolvedPhoneId != thisId && resolvedPhoneId !in phones) {
                            phones[resolvedPhoneId] = PhoneFacts(resolvedPhoneId, phone.name, phone.platform)
                        }
                        phoneLinks += PhoneComputerEdge(resolvedPhoneId, DeviceId.Computer(nodeId))
                        for (reportedComputer in phone.computers) {
                            if (reportedComputer.nodeId.isEmpty()) continue
                            val compFacts = touchComputer(reportedComputer.nodeId)
                            if (compFacts.name == null && reportedComputer.name.isNotEmpty()) compFacts.name = reportedComputer.name
                            if (compFacts.platform.isNullOrEmpty() && reportedComputer.platform.isNotEmpty()) compFacts.platform = reportedComputer.platform
                            phoneLinks += PhoneComputerEdge(resolvedPhoneId, DeviceId.Computer(reportedComputer.nodeId))
                        }
                    }
                    for (pendingItem in links.pending) {
                        if (pendingItem.a == pendingItem.b) continue
                        val (pair, canonicalWant) = DevicePair.canonical(pendingItem.a, pendingItem.b, pendingItem.want)
                        if (pair !in daemonPending || node.isSelf) {
                            daemonPending[pair] = PendingDeviceChange(
                                a = pair.a,
                                b = pair.b,
                                want = canonicalWant,
                                waitingFor = pendingItem.waitingFor,
                                fromPhoneOutbox = false,
                            )
                        }
                    }
                }
            }

            // Resolve any `pending:<connectionId>` keys in local outbox entries once a real `nodeId` is known.
            val resolvedNodeByConnId = rawResolved.mapNotNull { item ->
                val nid = item.nodeId?.takeIf { it.isNotEmpty() } ?: return@mapNotNull null
                item.info.connectionId to nid
            }.toMap()
            fun resolveEndpoint(key: String): String =
                if (key.startsWith(DeviceId.PENDING_PREFIX)) {
                    resolvedNodeByConnId[key.removePrefix(DeviceId.PENDING_PREFIX)] ?: key
                } else {
                    key
                }

            val normalizedLocalPending = localPending.mapNotNull { item ->
                val ra = resolveEndpoint(item.a)
                val rb = resolveEndpoint(item.b)
                if (ra == rb) return@mapNotNull null
                PendingDeviceChange.canonical(
                    a = ra,
                    b = rb,
                    want = item.want,
                    waitingFor = item.waitingFor.map(::resolveEndpoint).distinct(),
                    idempotencyKey = item.idempotencyKey,
                    createdAt = item.createdAt,
                    failure = item.failure,
                    fromPhoneOutbox = item.fromPhoneOutbox,
                )
            }

            // Include any keyed computers named in the phone's local pending outbox.
            for (item in normalizedLocalPending) {
                if (!item.a.startsWith(DeviceId.PENDING_PREFIX)) touchComputer(item.a)
                if (!item.b.startsWith(DeviceId.PENDING_PREFIX)) touchComputer(item.b)
            }

            // 3. Build merged pending map (phone outbox overrides daemon pending for the same pair).
            val mergedPendingByPair = LinkedHashMap(daemonPending)
            for (item in normalizedLocalPending) {
                mergedPendingByPair[item.pair] = item
            }

            // 4. Build computer–computer arrows.
            val allComputerPairs = HashSet<DevicePair>()
            allComputerPairs += linkedPairs
            allComputerPairs += mergedPendingByPair.keys
            for ((target, controllers) in control) {
                for (controller in controllers.keys) {
                    allComputerPairs += DevicePair(target, controller)
                }
            }

            val arrows = mutableListOf<DeviceArrow>()
            val activePending = mutableListOf<PendingDeviceChange>()
            val removableComputerIds = HashSet<String>()

            for (pair in allComputerPairs.sorted()) {
                val a = pair.a
                val b = pair.b
                val aControlsB = control[b]?.get(a)?.allows == true
                val bControlsA = control[a]?.get(b)?.allows == true
                val current = when {
                    aControlsB && bControlsA -> LinkWant.Both
                    aControlsB -> LinkWant.AControlsB
                    bControlsA -> LinkWant.BControlsA
                    else -> LinkWant.None
                }
                val linked = pair in linkedPairs
                val removable = pair !in nonRemovablePairs
                if (linked && removable) {
                    removableComputerIds += a
                    removableComputerIds += b
                }
                var pendingEntry = mergedPendingByPair[pair]
                // Drop daemon pending that already matches current state (phone outbox with failure stays visible).
                if (pendingEntry != null && pendingEntry.want == current && pendingEntry.failure == null && !pendingEntry.fromPhoneOutbox) {
                    pendingEntry = null
                }
                if (pendingEntry != null) {
                    activePending += pendingEntry
                }
                if (linked || current != LinkWant.None || pendingEntry != null) {
                    arrows += DeviceArrow(
                        DeviceArrow.Kind.ComputerPair(
                            a = a,
                            b = b,
                            current = current,
                            linked = linked,
                            removable = removable,
                            pending = pendingEntry,
                        ),
                    )
                }
            }

            // Add phone→computer arrows.
            for (edge in phoneLinks.sorted()) {
                arrows += DeviceArrow(DeviceArrow.Kind.PhoneToComputer(edge.phone, edge.computer))
            }

            // 5. Compute flow membership (connected group of this device vs "Not linked" strip).
            val inFlowComputers = HashSet<DeviceId>()
            val queue = ArrayDeque<String>()
            for (nodeId in pairedByNodeId.keys) {
                inFlowComputers += DeviceId.Computer(nodeId)
                queue.addLast(nodeId)
            }
            for (item in unkeyedPaired) {
                val pendingId = DeviceId.PendingComputer(item.info.connectionId)
                inFlowComputers += pendingId
                queue.addLast("${DeviceId.PENDING_PREFIX}${item.info.connectionId}")
            }
            while (queue.isNotEmpty()) {
                val current = queue.removeFirst()
                for (arrow in arrows) {
                    val cp = arrow.kind as? DeviceArrow.Kind.ComputerPair ?: continue
                    if (cp.current == LinkWant.None && cp.pending == null) continue
                    val idB = DeviceId.computerFromPairKey(cp.b)
                    val idA = DeviceId.computerFromPairKey(cp.a)
                    if (cp.a == current && idB !in inFlowComputers) {
                        inFlowComputers += idB
                        queue.addLast(cp.b)
                    } else if (cp.b == current && idA !in inFlowComputers) {
                        inFlowComputers += idA
                        queue.addLast(cp.a)
                    }
                }
            }

            val inFlowPhones = HashSet<DeviceId>()
            inFlowPhones += thisId
            for (edge in phoneLinks) {
                if (edge.computer in inFlowComputers) inFlowPhones += edge.phone
            }

            // 6. Compute reachability from this phone: direct paired computers + peers they control.
            val directReach = pairedByNodeId.keys
            val inReach = HashSet(directReach)
            for (nodeId in computers.keys) {
                if (nodeId in directReach) continue
                if (directReach.any { controller -> control[nodeId]?.get(controller)?.allows == true }) {
                    inReach += nodeId
                }
            }

            // 7. Build device tiles.
            val tilesById = LinkedHashMap<DeviceId, DeviceTile>()

            for ((id, phone) in phones) {
                tilesById[id] = DeviceTile(
                    id = id,
                    kind = DeviceTile.Kind.Phone(phone.platform),
                    name = phone.name,
                    isThisDevice = id == thisId,
                    online = id == thisId,
                    inFlow = id in inFlowPhones,
                    inReach = id == thisId,
                    directlyPaired = id == thisId,
                )
            }

            for ((nodeId, facts) in computers) {
                val id = DeviceId.Computer(nodeId)
                val isOnline = when {
                    facts.peerSawOnline -> true
                    facts.peerSawOffline -> false
                    facts.pairedConnected != null -> (facts.pairedConnected == true) || facts.selfSawOnline
                    else -> facts.selfSawOnline
                }
                tilesById[id] = DeviceTile(
                    id = id,
                    kind = DeviceTile.Kind.Computer(DeviceKind.fromPlatform(facts.platform.orEmpty())),
                    name = facts.name ?: nodeId,
                    isThisDevice = false,
                    online = isOnline,
                    since = facts.since,
                    wakeable = !isOnline && facts.wakeable,
                    wakeConnectionId = if (!isOnline) facts.wakeConnectionId else null,
                    pairedConnectionId = facts.pairedConnectionId,
                    pairedDeviceId = facts.pairedDeviceId,
                    meshNode = facts.meshNode,
                    inFlow = id in inFlowComputers,
                    inReach = nodeId in inReach,
                    directlyPaired = facts.pairedConnectionId != null,
                    hasRemovableLinks = nodeId in removableComputerIds,
                    canLink = facts.canLink,
                )
            }

            for (item in unkeyedPaired) {
                val id = DeviceId.PendingComputer(item.info.connectionId)
                tilesById[id] = DeviceTile(
                    id = id,
                    kind = DeviceTile.Kind.Computer(DeviceKind.fromPlatform(item.info.platform.orEmpty())),
                    name = item.info.name,
                    isThisDevice = false,
                    online = item.info.connected,
                    pairedConnectionId = item.info.connectionId,
                    pairedDeviceId = item.info.deviceId,
                    inFlow = true,
                    inReach = true,
                    directlyPaired = true,
                    hasRemovableLinks = false,
                    canLink = item.info.canLink,
                )
            }

            // 8. Order stably by `seenOrder`, appending newly-seen IDs deterministically.
            val orderedTiles = mutableListOf<DeviceTile>()
            val placed = HashSet<DeviceId>()
            for (id in seenOrder) {
                val tile = tilesById[id] ?: continue
                if (placed.add(id)) orderedTiles += tile
            }
            for (id in tilesById.keys.sorted()) {
                val tile = tilesById[id] ?: continue
                if (placed.add(id)) orderedTiles += tile
            }

            val anyCanLink = paired.isEmpty() || paired.any { it.canLink }
            return DeviceGraph(
                thisDeviceId = thisId,
                devices = orderedTiles,
                arrows = arrows,
                pending = activePending,
                anyCanLink = anyCanLink,
            )
        }
    }
}
