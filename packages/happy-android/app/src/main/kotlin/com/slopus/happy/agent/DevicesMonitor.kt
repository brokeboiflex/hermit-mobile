package com.slopus.happy.agent

import com.slopus.happy.connection.AgentConnectionException
import com.slopus.happy.data.DiskThread
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.isActive
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.builtins.ListSerializer
import java.io.File

/** Why a computer refused to send a Wake-on-LAN signal (`MeshWakeResponse.outcome`). */
enum class WakeRefusal {
    Itself,
    NoDetails,
    NoConnection,
    NoComputerOnNetwork,
    SendFailed,
    Other;

    companion object {
        fun fromOutcome(outcome: String): WakeRefusal = when (outcome) {
            "self" -> Itself
            "no_record" -> NoDetails
            "no_interfaces" -> NoConnection
            "no_node_on_subnet" -> NoComputerOnNetwork
            "send_failed" -> SendFailed
            else -> Other
        }
    }
}

/** One Wake-on-LAN request's state for an offline linked computer. */
sealed interface DeviceWake {
    data object Pending : DeviceWake
    data class Sent(val senders: List<Sender>) : DeviceWake {
        data class Sender(val nodeId: String, val isSelf: Boolean)
    }
    data class Unsent(val refusal: WakeRefusal) : DeviceWake
    data class Failed(val failure: Failure) : DeviceWake {
        enum class Failure { Refused, Unreachable }
    }
}

/** State of the active computer's `/v0/mesh/nodes` read. */
sealed interface DevicesLoadState {
    data object Loading : DevicesLoadState
    data object Unavailable : DevicesLoadState
    data object Failed : DevicesLoadState
    data class Ready(val nodes: List<MeshNode>) : DevicesLoadState
}

/** Snapshot emitted by [DeviceMapMonitor] to the Devices screen. */
data class DeviceMapSnapshot(
    val loadState: DevicesLoadState = DevicesLoadState.Loading,
    val wakes: Map<String, DeviceWake> = emptyMap(),
    val graph: DeviceGraph? = null,
    val canLink: Boolean = true,
)

/**
 * Shared in-memory store of each paired computer's latest `/v0/mesh/nodes` report
 * plus the durable first-seen tile order (`seenOrder`), so tiles never jump across
 * updates or restarts.
 */
class MeshReportsStore(private val orderFile: File? = null) {
    private val lock = Mutex()
    private val reportsState = MutableStateFlow<Map<String, MeshNodeListResponse>>(emptyMap())
    private val reachabilityState = MutableStateFlow<Map<String, Boolean>>(emptyMap())
    private val orderState = MutableStateFlow<List<DeviceId>>(emptyList())
    private var orderLoaded = false

    val reports: StateFlow<Map<String, MeshNodeListResponse>> = reportsState.asStateFlow()
    val reachability: StateFlow<Map<String, Boolean>> = reachabilityState.asStateFlow()
    val seenOrder: StateFlow<List<DeviceId>> = orderState.asStateFlow()

    /** Latest mesh-read reachability for [connectionId], or null if not yet probed. */
    fun isReachable(connectionId: String): Boolean? = reachabilityState.value[connectionId]

    suspend fun loadOrderIfNeeded() {
        lock.withLock { ensureLoadedLocked() }
    }

    /** Records a live report for [connectionId] (keeping the greater `version`) and marks it reachable. */
    suspend fun record(connectionId: String, report: MeshNodeListResponse) {
        lock.withLock {
            ensureLoadedLocked()
            reachabilityState.update { it + (connectionId to true) }
            val existing = reportsState.value[connectionId]
            if (existing != null && report.version < existing.version) return@withLock
            reportsState.value = reportsState.value + (connectionId to report)
        }
    }

    /** Marks [connectionId] unreachable after a failed live mesh read while preserving its last report. */
    fun markUnreachable(connectionId: String) {
        reachabilityState.update { it + (connectionId to false) }
    }

    /** Removes stored reports and reachability when a paired connection is removed. */
    fun remove(connectionId: String) {
        reportsState.update { it - connectionId }
        reachabilityState.update { it - connectionId }
    }

    /** Appends any newly-seen [DeviceId]s to [seenOrder] and persists atomically on IO. */
    suspend fun noteSeen(ids: List<DeviceId>) {
        if (ids.isEmpty()) return
        lock.withLock {
            ensureLoadedLocked()
            val current = orderState.value
            val existing = current.toHashSet()
            val added = ids.filter { existing.add(it) }
            if (added.isEmpty()) return@withLock
            val next = current + added
            orderState.value = next
            persistOrderLocked(next)
        }
    }

    private suspend fun ensureLoadedLocked() {
        if (orderLoaded) return
        orderLoaded = true
        val file = orderFile ?: return
        val restored = withContext(Dispatchers.IO) {
            DiskThread.check()
            if (!file.exists()) return@withContext emptyList()
            runCatching {
                MeshWire.json.decodeFromString(ListSerializer(DeviceId.serializer()), file.readText())
            }.getOrDefault(emptyList())
        }
        orderState.value = restored
    }

    private suspend fun persistOrderLocked(order: List<DeviceId>) {
        val file = orderFile ?: return
        withContext(Dispatchers.IO) {
            DiskThread.check()
            runCatching {
                file.parentFile?.mkdirs()
                val tmp = File(file.path + ".tmp")
                tmp.writeText(MeshWire.json.encodeToString(ListSerializer(DeviceId.serializer()), order))
                if (!tmp.renameTo(file)) tmp.delete()
            }
        }
    }
}

/**
 * Live monitor powering Settings › Devices and its interactive Device Map.
 *
 * Strictly event-driven — ZERO polling:
 * - Reads `GET /v0/mesh/nodes` initially, on every `mesh.updated` journal event,
 *   and on every `hello` (reconnection / daemon restart).
 * - Merges all paired computers' reports from [reportsStore] and the phone's
 *   [changes] outbox into a stable [DeviceGraph].
 */
class DeviceMapMonitor(
    private val activeConnectionId: String,
    private val client: AgentClient,
    private val events: Flow<AgentEvent>,
    private val host: DeviceChangesHost?,
    private val changes: DeviceChanges?,
    private val reportsStore: MeshReportsStore,
    private val fallbackPhone: ThisPhoneInfo,
    parentScope: CoroutineScope,
    private val mutationScope: CoroutineScope = parentScope,
) {
    private val scope = CoroutineScope(parentScope.coroutineContext + SupervisorJob(parentScope.coroutineContext[Job]) + Dispatchers.IO)
    private val stateLock = Mutex()
    private val rebuildLock = Mutex()
    private val snapshotState = MutableStateFlow(DeviceMapSnapshot())

    val snapshot: StateFlow<DeviceMapSnapshot> = snapshotState.asStateFlow()
    val isActive: Boolean get() = scope.isActive

    private var loadState: DevicesLoadState = DevicesLoadState.Loading
    private var wakes: Map<String, DeviceWake> = emptyMap()
    private var canLink: Boolean = true
    private var activeVersion: String = ""
    private var lastActiveOfflineIds: Set<String> = emptySet()

    init {
        scope.launch {
            reportsStore.loadOrderIfNeeded()
            changes?.loadIfNeeded()
            refresh()
        }
        // Follow journal events: re-read on `mesh.updated` or `hello` (reconnect/restart). Never poll.
        scope.launch {
            events.collect { event ->
                if (event.type == MeshWire.EVENT_MESH_UPDATED || event.type == AgentEvent.HELLO) {
                    refresh()
                    if (event.type == AgentEvent.HELLO) {
                        changes?.launchConnectionChanged(mutationScope)
                    }
                }
            }
        }
        // Re-merge graph whenever any paired computer's report, reachability, or the phone outbox changes.
        scope.launch {
            reportsStore.reports.collect { rebuildGraph() }
        }
        scope.launch {
            reportsStore.reachability.collect { rebuildGraph() }
        }
        if (changes != null) {
            scope.launch {
                changes.pending.collect { rebuildGraph() }
            }
        }
    }

    /** Re-reads the active computer and refreshes any other reachable paired computers. */
    suspend fun refresh() {
        val supported = try {
            client.servesMesh()
        } catch (e: CancellationException) {
            throw e
        } catch (e: AgentApiException) {
            if (e.status == 404 || e.status == 501) false
            else {
                setLoadState(DevicesLoadState.Failed)
                return
            }
        } catch (_: Exception) {
            reportsStore.markUnreachable(activeConnectionId)
            setLoadState(DevicesLoadState.Failed)
            return
        }

        if (!supported) {
            setLoadState(DevicesLoadState.Unavailable)
            return
        }

        val pairingSupported = runCatching { client.servesMeshPairing() }.getOrDefault(false)

        val response = try {
            client.meshNodeList()
        } catch (e: CancellationException) {
            throw e
        } catch (e: AgentApiException) {
            if (e.status == 404 || e.status == 501) {
                setLoadState(DevicesLoadState.Unavailable)
            } else {
                setLoadState(DevicesLoadState.Failed)
            }
            return
        } catch (_: Exception) {
            reportsStore.markUnreachable(activeConnectionId)
            setLoadState(DevicesLoadState.Failed)
            return
        }

        reportsStore.record(activeConnectionId, response)
        val selfNode = response.nodes.firstOrNull { it.isSelf }
        if (!selfNode?.nodeId.isNullOrEmpty()) {
            host?.updateKnownIdentity(activeConnectionId, selfNode!!.nodeId!!, selfNode.record?.platform)
        }

        val nowOffline = response.nodes.filter { !it.isSelf && !it.online }.mapNotNull { it.nodeId }.toSet()
        val nowOnline = response.nodes.filter { !it.isSelf && it.online }.mapNotNull { it.nodeId }.toSet()
        val cameBack: Boolean
        stateLock.withLock {
            cameBack = lastActiveOfflineIds.any { it in nowOnline }
            lastActiveOfflineIds = nowOffline
            if (response.version >= activeVersion) {
                activeVersion = response.version
                canLink = pairingSupported
                loadState = DevicesLoadState.Ready(response.nodes)
                // Clear wake status for any computer that is now online.
                val onlineIds = response.nodes.filter { it.online }.mapNotNull { it.nodeId }.toSet()
                if (onlineIds.isNotEmpty()) {
                    wakes = wakes.filterKeys { it !in onlineIds }
                }
            }
        }
        val waitingReady = changes?.pending?.value.orEmpty().any { entry ->
            entry.failure == null && entry.waitingFor.any { it in nowOnline }
        }
        if ((cameBack || waitingReady) && changes != null) {
            changes.launchConnectionChanged(mutationScope)
        }
        rebuildGraph()

        // Also refresh other paired computers in the background so two-computer graphs merge immediately.
        if (scope.isActive) {
            scope.launch { refreshOtherPairedComputers() }
        }
    }

    private suspend fun refreshOtherPairedComputers() {
        val h = host ?: return
        val others = h.pairedComputers().filter { it.connectionId != activeConnectionId }
        for (other in others) {
            val otherClient = h.client(other.connectionId) ?: continue
            try {
                val report = otherClient.meshNodeList()
                reportsStore.record(other.connectionId, report)
                val selfNode = report.nodes.firstOrNull { it.isSelf }
                if (!selfNode?.nodeId.isNullOrEmpty()) {
                    h.updateKnownIdentity(other.connectionId, selfNode!!.nodeId!!, selfNode.record?.platform)
                }
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                // Offline peer keeps its last stored report but is marked unreachable so stale data never overrides live reads.
                reportsStore.markUnreachable(other.connectionId)
            }
        }
    }

    /** Sends a Wake-on-LAN request for [nodeId] through the active computer (or the computer that can wake it). */
    suspend fun wake(nodeId: String) {
        stateLock.withLock {
            wakes = wakes + (nodeId to DeviceWake.Pending)
        }
        publish()

        val wakeClient = resolveWakeClient(nodeId)
        val outcome: DeviceWake = try {
            val response = wakeClient.wakeMeshNode(nodeId)
            if (response.sent) {
                val senders = response.attempts
                    .filter { it.outcome == "sent" }
                    .map { DeviceWake.Sent.Sender(it.nodeId, it.isSelf) }
                DeviceWake.Sent(senders)
            } else {
                DeviceWake.Unsent(WakeRefusal.fromOutcome(response.outcome))
            }
        } catch (e: CancellationException) {
            throw e
        } catch (_: AgentApiException) {
            DeviceWake.Failed(DeviceWake.Failed.Failure.Refused)
        } catch (e: AgentConnectionException) {
            val failure = when (e.reason) {
                AgentConnectionException.Reason.Revoked -> DeviceWake.Failed.Failure.Refused
                else -> DeviceWake.Failed.Failure.Unreachable
            }
            DeviceWake.Failed(failure)
        } catch (_: Exception) {
            DeviceWake.Failed(DeviceWake.Failed.Failure.Unreachable)
        }

        stateLock.withLock {
            wakes = wakes + (nodeId to outcome)
        }
        publish()
    }

    private suspend fun resolveWakeClient(nodeId: String): AgentClient {
        val tile = snapshotState.value.graph?.computer(nodeId)
        val wakeConnId = tile?.wakeConnectionId
        if (wakeConnId != null && wakeConnId != activeConnectionId) {
            host?.client(wakeConnId)?.let { return it }
        }
        return client
    }

    suspend fun requestChange(a: String, b: String, want: LinkWant) {
        changes?.request(a, b, want)
        refresh()
    }

    suspend fun retryChange(a: String, b: String) {
        changes?.retry(a, b)
        refresh()
    }

    suspend fun cancelChange(a: String, b: String) {
        val current = snapshotState.value.graph?.computerLinkState(a, b)?.current
        changes?.cancel(a, b, current = current)
        refresh()
    }

    suspend fun unlinkFromEverything(nodeId: String) {
        val graph = snapshotState.value.graph ?: return
        changes?.unlinkFromEverything(nodeId, graph)
        refresh()
    }

    suspend fun revokeSelf(connectionId: String) {
        val c = changes ?: throw AgentConnectionException(AgentConnectionException.Reason.Unavailable)
        c.revokeSelf(connectionId)
        reportsStore.remove(connectionId)
        rebuildGraph()
    }

    fun close() {
        scope.cancel()
    }

    private suspend fun setLoadState(next: DevicesLoadState) {
        stateLock.withLock { loadState = next }
        publish()
    }

    private suspend fun rebuildGraph() = rebuildLock.withLock {
        val thisPhone = runCatching { host?.thisPhone() }.getOrNull() ?: fallbackPhone
        val paired = runCatching { host?.pairedComputers() }.getOrNull().orEmpty()
        val reports = reportsStore.reports.value
        val localPending = changes?.pending?.value.orEmpty()
        val seen = reportsStore.seenOrder.value

        val graph = DeviceGraph.merge(
            thisPhone = thisPhone,
            paired = paired,
            reports = reports,
            localPending = localPending,
            seenOrder = seen,
        )
        reportsStore.noteSeen(graph.devices.map { it.id })

        val (currentLoad, currentWakes, currentCanLink) = stateLock.withLock {
            Triple(loadState, wakes, canLink)
        }
        snapshotState.value = DeviceMapSnapshot(
            loadState = currentLoad,
            wakes = currentWakes,
            graph = graph,
            canLink = currentCanLink,
        )
    }

    private suspend fun publish() {
        val (currentLoad, currentWakes, currentCanLink) = stateLock.withLock {
            Triple(loadState, wakes, canLink)
        }
        snapshotState.update {
            it.copy(
                loadState = currentLoad,
                wakes = currentWakes,
                canLink = currentCanLink,
            )
        }
    }
}
