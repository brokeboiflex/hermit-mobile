package com.slopus.happy.agent

import com.slopus.happy.connection.AgentConnectionException
import com.slopus.happy.data.DiskThread
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.builtins.ListSerializer
import java.io.File

/**
 * Host bridge connecting [DeviceChanges] to the app's paired computer registry
 * and per-connection [AgentClient] instances.
 */
interface DeviceChangesHost {
    suspend fun thisPhone(): ThisPhoneInfo
    suspend fun pairedComputers(): List<PairedComputerInfo>
    suspend fun client(connectionId: String): AgentClient?
    suspend fun markRemovedLocally(connectionId: String)
    suspend fun updateKnownIdentity(connectionId: String, nodeId: String, platform: String?) {}
    suspend fun onReportReceived(connectionId: String, report: MeshNodeListResponse) {}
}

/**
 * Carries out pair changes using the phone's own credentials on both ends,
 * keeps a durable outbox for changes waiting on offline computers, and sends
 * the phone's self-report (`PUT /v0/mesh/phone`) to every paired computer.
 *
 * Security & lifecycle invariants:
 * - Mesh pairing codes are held ONLY in local variables in memory, never shown,
 *   logged, or persisted to disk.
 * - Any open invitation is cancelled on failure before returning or retrying.
 * - Nothing here polls: the outbox drains only on user requests, app foreground,
 *   pairing completion, and connection state changes.
 */
class DeviceChanges(
    private val host: DeviceChangesHost,
    private val storageFile: File? = null,
    private val now: () -> Long = System::currentTimeMillis,
) {
    private val mutex = Mutex()
    private val pendingState = MutableStateFlow<List<PendingDeviceChange>>(emptyList())
    private var loaded = false

    /** Current pending and failed pair changes owned by this phone's outbox. */
    val pending: StateFlow<List<PendingDeviceChange>> = pendingState.asStateFlow()

    /** Loads persisted outbox entries off the main thread once. */
    suspend fun loadIfNeeded() {
        mutex.withLock { ensureLoadedLocked() }
    }

    /** Queues or replaces a pair change for `(a, b)` and tries to carry it out now. */
    suspend fun request(a: String, b: String, want: LinkWant): PendingDeviceChange? = mutex.withLock {
        ensureLoadedLocked()
        if (a == b) return@withLock null
        val entry = PendingDeviceChange.canonical(
            a = a,
            b = b,
            want = want,
            createdAt = now(),
            fromPhoneOutbox = true,
        )
        upsertLocked(entry)
        drainLocked()
        pendingState.value.firstOrNull { it.pair == entry.pair }
    }

    /** Retries a failed or waiting pair change in the outbox. */
    suspend fun retry(a: String, b: String) = mutex.withLock {
        ensureLoadedLocked()
        val pair = DevicePair(a, b)
        val existing = pendingState.value.firstOrNull { it.pair == pair } ?: return@withLock
        upsertLocked(existing.copy(failure = null, idempotencyKey = AgentClient.newId()))
        drainLocked()
    }

    /** Cancels and removes a pending or failed pair change from the outbox. */
    suspend fun cancel(a: String, b: String) = mutex.withLock {
        ensureLoadedLocked()
        val pair = DevicePair(a, b)
        removeLocked(pair)
    }

    /**
     * Links [newNodeId] both ways with every other computer paired with this phone
     * (used by the post-pairing question's "Phone and my other computers" choice).
     */
    suspend fun linkWithOtherComputers(newNodeId: String, otherNodeIds: List<String>) = mutex.withLock {
        ensureLoadedLocked()
        for (other in otherNodeIds.distinct()) {
            if (other.isEmpty() || other == newNodeId) continue
            val entry = PendingDeviceChange.canonical(
                a = newNodeId,
                b = other,
                want = LinkWant.Both,
                createdAt = now(),
                fromPhoneOutbox = true,
            )
            upsertLocked(entry)
        }
        drainLocked()
    }

    /**
     * Requests `LinkWant.None` for every removable computer link involving [nodeId]
     * ("Unlink from everything" in tile settings).
     */
    suspend fun unlinkFromEverything(nodeId: String, graph: DeviceGraph) = mutex.withLock {
        ensureLoadedLocked()
        val targets = graph.arrows.mapNotNull { arrow ->
            val cp = arrow.kind as? DeviceArrow.Kind.ComputerPair ?: return@mapNotNull null
            if (!cp.removable) return@mapNotNull null
            if (cp.current == LinkWant.None && cp.pending == null) return@mapNotNull null
            when {
                cp.a == nodeId -> cp.b
                cp.b == nodeId -> cp.a
                else -> null
            }
        }.distinct()
        for (peer in targets) {
            val entry = PendingDeviceChange.canonical(
                a = nodeId,
                b = peer,
                want = LinkWant.None,
                createdAt = now(),
                fromPhoneOutbox = true,
            )
            upsertLocked(entry)
        }
        drainLocked()
    }

    /**
     * Revokes this phone's own device credential on the computer behind [connectionId],
     * removes the connection locally, and refreshes phone reports on remaining computers.
     */
    suspend fun revokeSelf(connectionId: String) {
        val paired = host.pairedComputers().firstOrNull { it.connectionId == connectionId }
            ?: throw AgentConnectionException(AgentConnectionException.Reason.Unavailable)
        val client = host.client(connectionId)
            ?: throw AgentConnectionException(AgentConnectionException.Reason.Unavailable)
        client.revokeSelfDevice(paired.deviceId)
        host.markRemovedLocally(connectionId)
        sendPhoneReports()
    }

    /** Runs when the app comes to the foreground: refreshes phone reports and drains the outbox. */
    suspend fun foreground() {
        sendPhoneReports()
        mutex.withLock {
            ensureLoadedLocked()
            drainLocked()
        }
    }

    /** Runs after a new computer is paired: learns its `nodeId`, reports this phone, drains outbox. */
    suspend fun afterPairing() {
        sendPhoneReports()
        mutex.withLock {
            ensureLoadedLocked()
            drainLocked()
        }
    }

    /** Runs when any paired computer connects or updates: drains waiting outbox entries. */
    suspend fun connectionChanged() {
        mutex.withLock {
            ensureLoadedLocked()
            if (pendingState.value.any { it.failure == null }) {
                drainLocked()
            }
        }
    }

    /** Convenience launcher for fire-and-forget triggers on a lifecycle scope. */
    fun launchForeground(scope: CoroutineScope) {
        scope.launch(Dispatchers.IO) { runCatching { foreground() } }
    }

    fun launchConnectionChanged(scope: CoroutineScope) {
        scope.launch(Dispatchers.IO) { runCatching { connectionChanged() } }
    }

    /**
     * Sends `PUT /v0/mesh/phone` to every paired computer with this phone's stable `phoneId`,
     * sanitized name, `"android"` platform, and list of every paired computer whose `nodeId` is known.
     */
    suspend fun sendPhoneReports() {
        val phone = host.thisPhone()
        val paired = resolveKnownIdentities(host.pairedComputers())
        val computers = buildList {
            val seenNodes = HashSet<String>()
            for (item in paired) {
                val nodeId = item.nodeId?.takeIf { it.isNotEmpty() } ?: continue
                if (!seenNodes.add(nodeId)) continue
                add(
                    MeshLinksPhoneComputer(
                        nodeId = nodeId,
                        deviceId = item.deviceId,
                        name = PhoneIdentity.sanitizedName(item.name, fallback = nodeId),
                        platform = item.platform.orEmpty(),
                    ),
                )
            }
        }
        val report = MeshPhoneReportRequest(
            phoneId = phone.phoneId,
            name = PhoneIdentity.sanitizedName(phone.name),
            platform = phone.platform,
            computers = computers,
        )
        for (item in paired) {
            val client = host.client(item.connectionId) ?: continue
            try {
                client.reportMeshPhone(report)
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                // Best-effort: an offline or older computer skips this cycle and gets reported next foreground.
            }
        }
    }

    // --- Outbox execution ---

    private suspend fun drainLocked() {
        val snapshot = pendingState.value.toList()
        if (snapshot.isEmpty()) return
        val paired = resolveKnownIdentities(host.pairedComputers())
        for (entry in snapshot) {
            // Skip entries already stopped with a user-visible failure until user taps Try again.
            if (entry.failure != null) continue
            executeEntryLocked(entry, paired)
        }
    }

    private suspend fun executeEntryLocked(
        entry: PendingDeviceChange,
        paired: List<PairedComputerInfo>,
    ) {
        val pairedA = bestPairedFor(entry.a, paired)
        val pairedB = bestPairedFor(entry.b, paired)
        val clientA = pairedA?.let { host.client(it.connectionId) }
        val clientB = pairedB?.let { host.client(it.connectionId) }

        val nodesA = clientA?.let { fetchNodesQuietly(pairedA.connectionId, it) }
        val nodesB = clientB?.let { fetchNodesQuietly(pairedB.connectionId, it) }

        if (entry.want == LinkWant.None) {
            executeUnlinkLocked(entry, paired, pairedA, clientA, nodesA, pairedB, clientB, nodesB)
        } else {
            executeLinkOrDirectionLocked(entry, paired, pairedA, clientA, nodesA, pairedB, clientB, nodesB)
        }
    }

    private suspend fun executeLinkOrDirectionLocked(
        entry: PendingDeviceChange,
        paired: List<PairedComputerInfo>,
        pairedA: PairedComputerInfo?,
        clientA: AgentClient?,
        nodesA: MeshNodeListResponse?,
        pairedB: PairedComputerInfo?,
        clientB: AgentClient?,
        nodesB: MeshNodeListResponse?,
    ) {
        val alreadyLinkedOnA = nodesA?.nodes?.any { !it.isSelf && it.nodeId == entry.b } == true
        val alreadyLinkedOnB = nodesB?.nodes?.any { !it.isSelf && it.nodeId == entry.a } == true
        val alreadyLinked = alreadyLinkedOnA || alreadyLinkedOnB

        // Case 1: Both ends are directly paired with this phone and not yet linked -> pair them directly.
        if (!alreadyLinked && pairedA != null && clientA != null && pairedB != null && clientB != null) {
            if (nodesA == null || nodesB == null) {
                val waiting = buildList {
                    if (nodesA == null) add(entry.a)
                    if (nodesB == null) add(entry.b)
                }
                upsertLocked(entry.copy(waitingFor = waiting, failure = null))
                return
            }

            val pairResult = pairComputers(clientA, clientB)
            when (pairResult) {
                is PairAttemptResult.Paired -> {
                    // Refresh both reports now that they are paired.
                    fetchNodesQuietly(pairedA.connectionId, clientA)
                    fetchNodesQuietly(pairedB.connectionId, clientB)
                    // Newly paired peers default to both ways; only call PUT /v0/mesh/links when restricting direction.
                    if (entry.want == LinkWant.Both) {
                        removeLocked(entry.pair)
                    } else {
                        val applied = applyDirectionViaPutLinks(entry, paired, pairedA, clientA, pairedB, clientB)
                        if (applied) {
                            removeLocked(entry.pair)
                        }
                    }
                    return
                }
                is PairAttemptResult.Offline -> {
                    val waiting = pairResult.waitingFor.ifEmpty { listOf(entry.a, entry.b) }
                    upsertLocked(entry.copy(waitingFor = waiting, failure = null))
                    return
                }
                is PairAttemptResult.Failed -> {
                    upsertLocked(entry.copy(failure = pairResult.failure))
                    return
                }
            }
        }

        // Case 2: Already linked, or one/both ends reached via another paired computer -> PUT /v0/mesh/links.
        val done = applyDirectionViaPutLinks(entry, paired, pairedA, clientA, pairedB, clientB)
        if (done) {
            removeLocked(entry.pair)
        }
    }

    private suspend fun executeUnlinkLocked(
        entry: PendingDeviceChange,
        paired: List<PairedComputerInfo>,
        pairedA: PairedComputerInfo?,
        clientA: AgentClient?,
        nodesA: MeshNodeListResponse?,
        pairedB: PairedComputerInfo?,
        clientB: AgentClient?,
        nodesB: MeshNodeListResponse?,
    ) {
        // First try PUT /v0/mesh/links (handles both direct and two-hop unlinking, and remembers pending on the daemon).
        val done = applyDirectionViaPutLinks(entry, paired, pairedA, clientA, pairedB, clientB)
        if (done) {
            removeLocked(entry.pair)
            return
        }
        // If PUT /v0/mesh/links was unsupported (older daemon) and we didn't record a failure, try DELETE /v0/mesh/nodes/:id.
        val current = pendingState.value.firstOrNull { it.pair == entry.pair }
        if (current?.failure != null) return

        var aDone = nodesA != null && nodesA.nodes.none { !it.isSelf && it.nodeId == entry.b }
        var bDone = nodesB != null && nodesB.nodes.none { !it.isSelf && it.nodeId == entry.a }
        if (pairedA != null && clientA != null && nodesA != null && !aDone) {
            try {
                val res = clientA.removeMeshNode(entry.b)
                if (res.removed) aDone = true
                if (res.peerForgot) bDone = true
                fetchNodesQuietly(pairedA.connectionId, clientA)
            } catch (e: CancellationException) {
                throw e
            } catch (e: MeshPairingException) {
                if (e.status == 404) aDone = true
                else {
                    upsertLocked(entry.copy(failure = MeshLinkFailure(e.effectiveReason)))
                    return
                }
            } catch (_: Exception) {
                // Offline; wait for reconnect.
            }
        }
        if (pairedB != null && clientB != null && nodesB != null && !bDone) {
            try {
                val res = clientB.removeMeshNode(entry.a)
                if (res.removed) bDone = true
                if (res.peerForgot) aDone = true
                fetchNodesQuietly(pairedB.connectionId, clientB)
            } catch (e: CancellationException) {
                throw e
            } catch (e: MeshPairingException) {
                if (e.status == 404) bDone = true
                else {
                    upsertLocked(entry.copy(failure = MeshLinkFailure(e.effectiveReason)))
                    return
                }
            } catch (_: Exception) {
                // Offline; wait for reconnect.
            }
        }

        if (aDone && bDone) {
            removeLocked(entry.pair)
        } else {
            val waiting = buildList {
                if (!aDone) add(entry.a)
                if (!bDone) add(entry.b)
            }
            upsertLocked(entry.copy(waitingFor = waiting, failure = null))
        }
    }

    /**
     * Calls `PUT /v0/mesh/links` on whichever paired computers can reach `a` and `b`.
     * Returns true when both ends are `Done`. Otherwise updates the outbox entry with
     * either `waitingFor` (if pending/offline) or `failure` (if refused/failed).
     */
    private suspend fun applyDirectionViaPutLinks(
        entry: PendingDeviceChange,
        paired: List<PairedComputerInfo>,
        pairedA: PairedComputerInfo?,
        clientA: AgentClient?,
        pairedB: PairedComputerInfo?,
        clientB: AgentClient?,
    ): Boolean {
        var statusA: MeshLinkEndStatus? = null
        var statusB: MeshLinkEndStatus? = null
        var lastFailure: MeshLinkFailure? = null
        var anyAttempted = false
        var anyUnsupported = false

        suspend fun ask(connectionId: String, client: AgentClient) {
            anyAttempted = true
            try {
                val res = client.updateMeshLinks(
                    a = entry.a,
                    b = entry.b,
                    want = entry.want,
                    idempotencyKey = entry.idempotencyKey,
                )
                statusA = mergeEndStatus(statusA, res.a)
                statusB = mergeEndStatus(statusB, res.b)
                if (res.failed != null) lastFailure = res.failed
                fetchNodesQuietly(connectionId, client)
            } catch (e: CancellationException) {
                throw e
            } catch (e: MeshPairingException) {
                when (e.status) {
                    404, 501 -> anyUnsupported = true
                    409 -> {
                        if (e.code == "configured" || e.reason == "configured") {
                            lastFailure = MeshLinkFailure("configured")
                        } else {
                            lastFailure = MeshLinkFailure(e.effectiveReason)
                        }
                    }
                    else -> lastFailure = MeshLinkFailure(e.effectiveReason)
                }
            } catch (_: AgentConnectionException) {
                // Offline or unreachable over transport — leave status null so we wait for reconnect.
            } catch (_: Exception) {
                // Transient transport error — wait for reconnect.
            }
        }

        if (clientA != null && pairedA != null) {
            ask(pairedA.connectionId, clientA)
        }
        if ((statusA != MeshLinkEndStatus.Done || statusB != MeshLinkEndStatus.Done) && clientB != null && pairedB != null) {
            ask(pairedB.connectionId, clientB)
        }
        // Two-hop fallback: if neither A nor B was directly paired, try other paired computers.
        if (clientA == null && clientB == null) {
            for (other in paired) {
                val otherClient = host.client(other.connectionId) ?: continue
                ask(other.connectionId, otherClient)
                if (statusA == MeshLinkEndStatus.Done && statusB == MeshLinkEndStatus.Done) break
            }
        }

        if (statusA == MeshLinkEndStatus.Done && statusB == MeshLinkEndStatus.Done) {
            return true
        }
        if (lastFailure != null) {
            upsertLocked(entry.copy(failure = lastFailure))
            return false
        }
        if (anyUnsupported && statusA == null && statusB == null) {
            // Let unlink fallback handle older daemons; for link changes surface generic failure.
            if (entry.want != LinkWant.None) {
                upsertLocked(entry.copy(failure = MeshLinkFailure("out_of_reach")))
            }
            return false
        }
        if (statusA == MeshLinkEndStatus.OutOfReach || statusB == MeshLinkEndStatus.OutOfReach) {
            upsertLocked(entry.copy(failure = MeshLinkFailure("out_of_reach")))
            return false
        }

        val waiting = buildList {
            if (statusA != MeshLinkEndStatus.Done) add(entry.a)
            if (statusB != MeshLinkEndStatus.Done) add(entry.b)
        }
        if (!anyAttempted) {
            upsertLocked(entry.copy(waitingFor = listOf(entry.a, entry.b), failure = null))
        } else {
            upsertLocked(entry.copy(waitingFor = waiting, failure = null))
        }
        return false
    }

    private fun mergeEndStatus(current: MeshLinkEndStatus?, next: MeshLinkEndStatus): MeshLinkEndStatus = when {
        current == MeshLinkEndStatus.Done || next == MeshLinkEndStatus.Done -> MeshLinkEndStatus.Done
        current == MeshLinkEndStatus.Pending || next == MeshLinkEndStatus.Pending -> MeshLinkEndStatus.Pending
        else -> next
    }

    // --- Direct invitation + accept pairing between two paired computers ---

    private sealed interface PairAttemptResult {
        data object Paired : PairAttemptResult
        data class Offline(val waitingFor: List<String>) : PairAttemptResult
        data class Failed(val failure: MeshLinkFailure) : PairAttemptResult
    }

    /**
     * Pairs two computers that this phone holds credentials for:
     * creates an invitation on one, passes the code (in memory only) to the other's
     * `POST /v0/mesh/pairing/accept` (60 s deadline), cancels the invitation on any
     * failure, and tries the reverse direction on address/reachability errors.
     */
    private suspend fun pairComputers(inviter: AgentClient, accepter: AgentClient): PairAttemptResult {
        val first = tryOneDirection(inviter, accepter)
        if (first is PairAttemptResult.Paired || first is PairAttemptResult.Offline) return first
        val reason = (first as PairAttemptResult.Failed).failure.reason
        if (reason in REVERSE_RETRY_REASONS) {
            val second = tryOneDirection(accepter, inviter)
            if (second is PairAttemptResult.Paired || second is PairAttemptResult.Offline) return second
            return second
        }
        return first
    }

    private suspend fun tryOneDirection(inviter: AgentClient, accepter: AgentClient): PairAttemptResult {
        val created = try {
            inviter.createMeshInvitation()
        } catch (e: CancellationException) {
            throw e
        } catch (e: MeshPairingException) {
            return PairAttemptResult.Failed(MeshLinkFailure(e.effectiveReason))
        } catch (e: AgentConnectionException) {
            return if (e.reason == AgentConnectionException.Reason.Unavailable) {
                PairAttemptResult.Offline(emptyList())
            } else {
                PairAttemptResult.Failed(MeshLinkFailure("refused"))
            }
        } catch (_: Exception) {
            return PairAttemptResult.Offline(emptyList())
        }

        val invitationId = created.invitation.invitationId
        var accepted = false
        return try {
            accepter.acceptMeshPairing(created.code)
            accepted = true
            PairAttemptResult.Paired
        } catch (e: CancellationException) {
            throw e
        } catch (e: MeshPairingException) {
            if (e.status == 409 && (e.code == "connected" || e.reason == "connected")) {
                accepted = true
                PairAttemptResult.Paired
            } else {
                PairAttemptResult.Failed(MeshLinkFailure(e.effectiveReason))
            }
        } catch (e: AgentConnectionException) {
            if (e.reason == AgentConnectionException.Reason.Unavailable) {
                PairAttemptResult.Offline(emptyList())
            } else {
                PairAttemptResult.Failed(MeshLinkFailure("refused"))
            }
        } catch (_: Exception) {
            PairAttemptResult.Offline(emptyList())
        } finally {
            if (!accepted) {
                cancelQuietly(inviter, invitationId)
            }
        }
    }

    private suspend fun cancelQuietly(inviter: AgentClient, invitationId: String) {
        try {
            inviter.cancelMeshInvitation(invitationId)
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            // Invitation may already have expired or been consumed.
        }
    }

    // --- Helpers ---

    private suspend fun resolveKnownIdentities(paired: List<PairedComputerInfo>): List<PairedComputerInfo> {
        val result = ArrayList<PairedComputerInfo>(paired.size)
        for (item in paired) {
            if (!item.nodeId.isNullOrEmpty()) {
                result += item
                continue
            }
            val client = host.client(item.connectionId)
            val report = client?.let { fetchNodesQuietly(item.connectionId, it) }
            val selfNode = report?.nodes?.firstOrNull { it.isSelf }
            val resolvedNodeId = selfNode?.nodeId
            val resolvedPlatform = selfNode?.record?.platform ?: item.platform
            if (!resolvedNodeId.isNullOrEmpty()) {
                host.updateKnownIdentity(item.connectionId, resolvedNodeId, resolvedPlatform)
                result += item.copy(nodeId = resolvedNodeId, platform = resolvedPlatform)
            } else {
                result += item
            }
        }
        return result
    }

    private suspend fun fetchNodesQuietly(connectionId: String, client: AgentClient): MeshNodeListResponse? = try {
        val report = client.meshNodeList()
        host.onReportReceived(connectionId, report)
        val selfNode = report.nodes.firstOrNull { it.isSelf }
        if (!selfNode?.nodeId.isNullOrEmpty()) {
            host.updateKnownIdentity(connectionId, selfNode!!.nodeId!!, selfNode.record?.platform)
        }
        report
    } catch (e: CancellationException) {
        throw e
    } catch (_: Exception) {
        null
    }

    private fun bestPairedFor(nodeId: String, paired: List<PairedComputerInfo>): PairedComputerInfo? =
        paired.filter { it.nodeId == nodeId }
            .maxWithOrNull(compareBy<PairedComputerInfo> { it.connected }.thenBy { it.addedAt })

    // --- Atomic outbox persistence (always on Dispatchers.IO) ---

    private suspend fun ensureLoadedLocked() {
        if (loaded) return
        loaded = true
        val file = storageFile ?: return
        val restored = withContext(Dispatchers.IO) {
            DiskThread.check()
            if (!file.exists()) return@withContext emptyList()
            runCatching {
                MeshWire.json.decodeFromString(ListSerializer(PendingDeviceChange.serializer()), file.readText())
            }.getOrDefault(emptyList())
        }
        pendingState.value = restored
    }

    private suspend fun upsertLocked(entry: PendingDeviceChange) {
        val next = pendingState.value.filterNot { it.pair == entry.pair } + entry
        pendingState.value = next
        persistLocked(next)
    }

    private suspend fun removeLocked(pair: DevicePair) {
        val next = pendingState.value.filterNot { it.pair == pair }
        if (next.size == pendingState.value.size) return
        pendingState.value = next
        persistLocked(next)
    }

    private suspend fun persistLocked(items: List<PendingDeviceChange>) {
        val file = storageFile ?: return
        withContext(Dispatchers.IO) {
            DiskThread.check()
            runCatching {
                file.parentFile?.mkdirs()
                val tmp = File(file.path + ".tmp")
                tmp.writeText(MeshWire.json.encodeToString(ListSerializer(PendingDeviceChange.serializer()), items))
                if (!tmp.renameTo(file)) tmp.delete()
            }
        }
    }

    companion object {
        private val REVERSE_RETRY_REASONS = setOf(
            "unreachable",
            "no_address",
            "listener_unavailable",
        )
    }
}
