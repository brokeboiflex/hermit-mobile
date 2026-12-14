package com.slopus.happy.ui.connection

import android.content.res.Configuration
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import java.util.Locale
import com.slopus.happy.agent.AgentClient
import com.slopus.happy.agent.AgentEvent
import com.slopus.happy.agent.DeviceChanges
import com.slopus.happy.agent.DeviceChangesHost
import com.slopus.happy.agent.DeviceGraph
import com.slopus.happy.agent.DeviceId
import com.slopus.happy.agent.DeviceMapMonitor
import com.slopus.happy.agent.DeviceMapSnapshot
import com.slopus.happy.agent.DeviceWake
import com.slopus.happy.agent.DevicesLoadState
import com.slopus.happy.agent.LinkWant
import com.slopus.happy.agent.MeshCpu
import com.slopus.happy.agent.MeshGpu
import com.slopus.happy.agent.MeshLinkFailure
import com.slopus.happy.agent.MeshLinks
import com.slopus.happy.agent.MeshLinksPeer
import com.slopus.happy.agent.MeshLinksPhone
import com.slopus.happy.agent.MeshLinksPhoneComputer
import com.slopus.happy.agent.MeshNode
import com.slopus.happy.agent.MeshNodeListResponse
import com.slopus.happy.agent.MeshNodeRecord
import com.slopus.happy.agent.MeshReportsStore
import com.slopus.happy.agent.PairedComputerInfo
import com.slopus.happy.agent.PendingDeviceChange
import com.slopus.happy.agent.ServerSentEventParser
import com.slopus.happy.agent.ThisPhoneInfo
import com.slopus.happy.agent.toAgentEvent
import com.slopus.happy.connection.AgentConnection
import com.slopus.happy.connection.ByteSource
import com.slopus.happy.connection.HttpResponseParser
import com.slopus.happy.connection.PairingState
import com.slopus.happy.connection.RequestCategory
import com.slopus.happy.connection.TailcatHttp
import com.slopus.happy.connection.Transport
import com.slopus.happy.connection.TransportResponse
import com.slopus.happy.connection.TransportStream
import com.slopus.happy.ui.theme.HappyTheme
import com.slopus.happy.ui.theme.ThemePreference
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import java.io.File
import java.net.InetSocketAddress
import java.net.Socket
import java.net.URI

/**
 * Debug builds only: renders Settings › Devices and the post-pairing question
 * across every required map state (or against live throwaway Hermit agents) in
 * light or dark theme for emulator verification and screenshot review.
 *
 * Launch with:
 * `adb shell am start -n bot.hermit.app.dev/com.slopus.happy.ui.connection.DevicesFixturesActivity
 *  --es devices.scene loading|unavailable|failed|only_this|cant_link|ready_linked|pending|out_of_reach|failed_change|pair_sheet|tile_settings|ask_link|live
 *  --es devices.theme light|dark`
 */
class DevicesFixturesActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge()
        super.onCreate(savedInstanceState)
        val scene = intent.getStringExtra("devices.scene") ?: "ready_linked"
        val theme = when (intent.getStringExtra("devices.theme")) {
            "dark" -> ThemePreference.Dark
            "light" -> ThemePreference.Light
            else -> ThemePreference.Adaptive
        }
        val localeTag = intent.getStringExtra("devices.locale")?.takeIf { it.isNotBlank() }
        val clearOutbox = intent.getBooleanExtra("devices.clearOutbox", false)
        val outboxFile = File(cacheDir, "live-devices-outbox.json")
        if (clearOutbox) outboxFile.delete()
        setContent {
            val baseContext = LocalContext.current
            val baseConfig = LocalConfiguration.current
            val (ctx, cfg) = remember(localeTag, baseContext, baseConfig) {
                if (localeTag == null) {
                    baseContext to baseConfig
                } else {
                    val locale = Locale.forLanguageTag(localeTag)
                    val nextConfig = Configuration(baseConfig).apply { setLocale(locale) }
                    baseContext.createConfigurationContext(nextConfig) to nextConfig
                }
            }
            CompositionLocalProvider(LocalContext provides ctx, LocalConfiguration provides cfg) {
            HappyTheme(preference = theme) {
                when (scene) {
                    "ask_link" -> {
                        val added = AgentConnection(id = "c3", name = "Studio Mac", addedAt = 3000)
                        val others = listOf(
                            AgentConnection(id = "c1", name = "MacBook Pro", addedAt = 1000),
                            AgentConnection(id = "c2", name = "Mac mini", addedAt = 2000),
                        )
                        PairingScreen(
                            state = PairingState.AskLink(added, others),
                            onConfirm = {},
                            onReject = {},
                            onBack = ::finish,
                            onDone = ::finish,
                            onLinkPhoneOnly = ::finish,
                            onLinkAllComputers = ::finish,
                        )
                    }
                    "live", "live_ask_link" -> LiveDevicesHarness(
                        agentA = intent.getStringExtra("devices.agentA").orEmpty(),
                        tokenA = intent.getStringExtra("devices.tokenA").orEmpty(),
                        deviceIdA = intent.getStringExtra("devices.deviceIdA") ?: "dev-a",
                        agentB = intent.getStringExtra("devices.agentB"),
                        tokenB = intent.getStringExtra("devices.tokenB"),
                        deviceIdB = intent.getStringExtra("devices.deviceIdB") ?: "dev-b",
                        nameA = intent.getStringExtra("devices.nameA") ?: "Agent A",
                        nameB = intent.getStringExtra("devices.nameB") ?: "Agent B",
                        startWithAskLink = scene == "live_ask_link",
                        outboxFile = outboxFile,
                        onBack = ::finish,
                    )
                    else -> {
                        val fixture = remember(scene) { buildFixture(scene) }
                        AgentDevicesScreen(
                            snapshot = fixture.snapshot,
                            connectedFallbackName = "MacBook Pro",
                            highlightedDeviceId = fixture.highlighted,
                            nowMillis = { FIXTURE_NOW },
                            initialPairSheet = fixture.pairSheet,
                            initialTileSheet = fixture.tileSheet,
                            onBack = ::finish,
                        )
                    }
                }
            }
            }
        }
    }

    private data class Fixture(
        val snapshot: DeviceMapSnapshot,
        val highlighted: DeviceId? = null,
        val pairSheet: Pair<DeviceId, DeviceId>? = null,
        val tileSheet: DeviceId? = null,
    )

    private fun buildFixture(scene: String): Fixture {
        val phone = ThisPhoneInfo("p-pixel", "Pixel 9", "android")
        val macRecord = MeshNodeRecord(
            name = "MacBook Pro",
            platform = "darwin",
            arch = "arm64",
            hostname = "macbook-pro.local",
            version = "0.24.0",
            cpu = MeshCpu("Apple M3 Max", 14),
            memoryBytes = 64L * 1024 * 1024 * 1024,
            gpus = listOf(MeshGpu("Apple M3 Max", "apple", null)),
            services = JsonObject(mapOf("comfyui" to JsonPrimitive(true))),
            links = MeshLinks(
                peers = listOf(MeshLinksPeer("mini", "Mac mini", "darwin", peerControlsThis = true)),
                phones = listOf(
                    MeshLinksPhone(
                        deviceId = "d-mac",
                        phoneId = "p-pixel",
                        name = "Pixel 9",
                        platform = "android",
                        computers = listOf(MeshLinksPhoneComputer("mini", "d-mini", "Mac mini", "darwin")),
                    ),
                ),
            ),
        )
        val miniRecord = MeshNodeRecord(
            name = "Mac mini",
            platform = "darwin",
            arch = "arm64",
            hostname = "mac-mini.local",
            version = "0.24.0",
            cpu = MeshCpu("Apple M2 Pro", 10),
            memoryBytes = 32L * 1024 * 1024 * 1024,
            gpus = listOf(MeshGpu("Apple M2 Pro", "apple", null)),
            links = MeshLinks(
                peers = listOf(MeshLinksPeer("mac", "MacBook Pro", "darwin", peerControlsThis = true)),
            ),
        )
        val gpuRecord = MeshNodeRecord(
            name = "Linux Rig",
            platform = "linux",
            arch = "x64",
            hostname = "rig.lan",
            version = "0.24.0",
            cpu = MeshCpu("AMD Ryzen 9 7950X", 32),
            memoryBytes = 128L * 1024 * 1024 * 1024,
            gpus = listOf(MeshGpu("NVIDIA RTX 4090", "nvidia", 24L * 1024 * 1024 * 1024)),
            services = JsonObject(mapOf("comfyui" to JsonPrimitive(true))),
        )

        return when (scene) {
            "loading" -> Fixture(DeviceMapSnapshot(loadState = DevicesLoadState.Loading))
            "unavailable" -> Fixture(DeviceMapSnapshot(loadState = DevicesLoadState.Unavailable))
            "failed" -> Fixture(DeviceMapSnapshot(loadState = DevicesLoadState.Failed))
            "only_this" -> {
                val g = DeviceGraph.merge(phone, emptyList(), emptyMap(), emptyList())
                Fixture(DeviceMapSnapshot(loadState = DevicesLoadState.Ready(emptyList()), graph = g, canLink = true))
            }
            "cant_link" -> {
                val selfMac = MeshNode("mac", isSelf = true, online = true, since = FIXTURE_NOW - 3_600_000L, record = macRecord.copy(links = null))
                val g = DeviceGraph.merge(
                    phone,
                    listOf(PairedComputerInfo("c1", "d-mac", "mac", "MacBook Pro", "darwin", connected = true, canLink = false)),
                    mapOf("c1" to MeshNodeListResponse("01a27146-0001-7000-8000-000000000001", listOf(selfMac))),
                    emptyList(),
                )
                Fixture(DeviceMapSnapshot(loadState = DevicesLoadState.Ready(listOf(selfMac)), graph = g, canLink = false))
            }
            "pending" -> {
                val selfMac = MeshNode("mac", isSelf = true, online = true, since = FIXTURE_NOW - 3_600_000L, record = macRecord.copy(links = null))
                val peerMini = MeshNode("mini", isSelf = false, online = false, since = FIXTURE_NOW - 1_800_000L, record = miniRecord.copy(links = null), wakeable = true, source = "pairing", removable = true, peerControlsThis = false)
                val pending = PendingDeviceChange.canonical("mac", "mini", LinkWant.Both, waitingFor = listOf("mini"))
                val g = DeviceGraph.merge(
                    phone,
                    listOf(
                        PairedComputerInfo("c1", "d-mac", "mac", "MacBook Pro", "darwin", connected = true),
                        PairedComputerInfo("c2", "d-mini", "mini", "Mac mini", "darwin", connected = false),
                    ),
                    mapOf("c1" to MeshNodeListResponse("01a27146-0002-7000-8000-000000000002", listOf(selfMac, peerMini))),
                    localPending = listOf(pending),
                )
                Fixture(DeviceMapSnapshot(loadState = DevicesLoadState.Ready(listOf(selfMac, peerMini)), graph = g))
            }
            "out_of_reach" -> {
                val recordWithRemote = macRecord.copy(
                    links = MeshLinks(
                        peers = listOf(MeshLinksPeer("mini", "Mac mini", "darwin", peerControlsThis = false)),
                        phones = listOf(
                            MeshLinksPhone(
                                deviceId = "d-work",
                                phoneId = "p-work",
                                name = "Work iPhone",
                                platform = "ios",
                                computers = listOf(MeshLinksPhoneComputer("office", "d-off", "Office PC", "win32")),
                            ),
                        ),
                    ),
                )
                val selfMac = MeshNode("mac", isSelf = true, online = true, since = FIXTURE_NOW - 3_600_000L, record = recordWithRemote)
                val peerMini = MeshNode("mini", isSelf = false, online = true, since = FIXTURE_NOW - 1_200_000L, record = miniRecord, source = "pairing", removable = true, peerControlsThis = false)
                val g = DeviceGraph.merge(
                    phone,
                    listOf(PairedComputerInfo("c1", "d-mac", "mac", "MacBook Pro", "darwin", connected = true)),
                    mapOf("c1" to MeshNodeListResponse("01a27146-0003-7000-8000-000000000003", listOf(selfMac, peerMini))),
                    emptyList(),
                )
                Fixture(
                    DeviceMapSnapshot(loadState = DevicesLoadState.Ready(listOf(selfMac, peerMini)), graph = g),
                    pairSheet = DeviceId.Computer("mac") to DeviceId.Computer("office"),
                )
            }
            "failed_change" -> {
                val selfMac = MeshNode("mac", isSelf = true, online = true, since = FIXTURE_NOW - 3_600_000L, record = macRecord.copy(links = null))
                val selfRig = MeshNode("rig", isSelf = true, online = true, since = FIXTURE_NOW - 600_000L, record = gpuRecord)
                val failed = PendingDeviceChange.canonical(
                    "mac",
                    "rig",
                    LinkWant.Both,
                    failure = MeshLinkFailure("unreachable", "agent sentence"),
                )
                val g = DeviceGraph.merge(
                    phone,
                    listOf(
                        PairedComputerInfo("c1", "d-mac", "mac", "MacBook Pro", "darwin", connected = true),
                        PairedComputerInfo("c3", "d-rig", "rig", "Linux Rig", "linux", connected = true),
                    ),
                    mapOf(
                        "c1" to MeshNodeListResponse("01a27146-0002-7000-8000-000000000002", listOf(selfMac)),
                        "c3" to MeshNodeListResponse("01a27146-0002-7000-8000-000000000002", listOf(selfRig)),
                    ),
                    localPending = listOf(failed),
                )
                Fixture(DeviceMapSnapshot(loadState = DevicesLoadState.Ready(listOf(selfMac)), graph = g))
            }
            "pair_sheet" -> {
                val ready = buildReadyThreeComputers(phone, macRecord, miniRecord, gpuRecord)
                ready.copy(pairSheet = DeviceId.Computer("mac") to DeviceId.Computer("rig"))
            }
            "tile_settings" -> {
                val ready = buildReadyThreeComputers(phone, macRecord, miniRecord, gpuRecord)
                ready.copy(tileSheet = DeviceId.Computer("mini"))
            }
            else -> buildReadyThreeComputers(phone, macRecord, miniRecord, gpuRecord)
        }
    }

    private fun buildReadyThreeComputers(
        phone: ThisPhoneInfo,
        macRecord: MeshNodeRecord,
        miniRecord: MeshNodeRecord,
        gpuRecord: MeshNodeRecord,
    ): Fixture {
        val selfMac = MeshNode("mac", isSelf = true, online = true, since = FIXTURE_NOW - 7_200_000L, record = macRecord)
        val peerMini = MeshNode("mini", isSelf = false, online = false, since = FIXTURE_NOW - 1_500_000L, record = miniRecord, wakeable = true, source = "pairing", removable = true, peerControlsThis = true)
        val peerRig = MeshNode("rig", isSelf = false, online = true, since = FIXTURE_NOW - 900_000L, record = gpuRecord, wakeable = true, source = "pairing", removable = true, peerControlsThis = false)
        val extraMac = macRecord.copy(
            links = macRecord.links?.copy(
                peers = listOf(
                    MeshLinksPeer("mini", "Mac mini", "darwin", peerControlsThis = true),
                    MeshLinksPeer("rig", "Linux Rig", "linux", peerControlsThis = false),
                ),
                phones = listOf(
                    MeshLinksPhone(
                        deviceId = "d-mac",
                        phoneId = "p-pixel",
                        name = "Pixel 9",
                        platform = "android",
                        computers = listOf(MeshLinksPhoneComputer("mini", "d-mini", "Mac mini", "darwin")),
                    ),
                    MeshLinksPhone(
                        deviceId = "d-other",
                        phoneId = "p-ipad",
                        name = "Studio iPad",
                        platform = "ios",
                        computers = listOf(MeshLinksPhoneComputer("win-box", "d-w", "Windows PC", "win32")),
                    ),
                ),
            ),
        )
        val selfMacFull = selfMac.copy(record = extraMac)
        val selfRig = MeshNode(
            "rig",
            isSelf = true,
            online = true,
            since = FIXTURE_NOW - 900_000L,
            record = gpuRecord.copy(
                links = MeshLinks(peers = listOf(MeshLinksPeer("mac", "MacBook Pro", "darwin", peerControlsThis = true))),
            ),
        )
        val g = DeviceGraph.merge(
            phone,
            listOf(
                PairedComputerInfo("c1", "d-mac", "mac", "MacBook Pro", "darwin", connected = true),
                PairedComputerInfo("c2", "d-mini", "mini", "Mac mini", "darwin", connected = false),
            ),
            mapOf(
                "c1" to MeshNodeListResponse("01a27146-0005-7000-8000-000000000005", listOf(selfMacFull, peerMini, peerRig)),
                "c3" to MeshNodeListResponse("01a27146-0005-7000-8000-000000000005", listOf(selfRig)),
            ),
            emptyList(),
        )
        return Fixture(
            snapshot = DeviceMapSnapshot(
                loadState = DevicesLoadState.Ready(listOf(selfMacFull, peerMini, peerRig)),
                wakes = mapOf("mini" to DeviceWake.Sent(listOf(DeviceWake.Sent.Sender("mac", true)))),
                graph = g,
                canLink = true,
            ),
            highlighted = DeviceId.Computer("rig"),
        )
    }

    companion object {
        private const val FIXTURE_NOW = 1_760_000_000_000L
    }
}

@androidx.compose.runtime.Composable
private fun LiveDevicesHarness(
    agentA: String,
    tokenA: String,
    deviceIdA: String,
    agentB: String?,
    tokenB: String?,
    deviceIdB: String,
    nameA: String,
    nameB: String,
    startWithAskLink: Boolean,
    outboxFile: File,
    onBack: () -> Unit,
) {
    val scope = rememberCoroutineScope()
    val phone = remember { ThisPhoneInfo("p-android-proof", "Pixel Emulator", "android") }
    val reportsStore = remember { MeshReportsStore() }
    val events = remember { MutableSharedFlow<AgentEvent>(extraBufferCapacity = 64) }

    val onlineFlags = remember { mutableMapOf("connA" to true, "connB" to true) }
    val clients = remember(agentA, tokenA, agentB, tokenB) {
        buildMap {
            val uriA = URI(agentA)
            put("connA", AgentClient(FixtureHttpTransport(uriA.host, uriA.port) { onlineFlags["connA"] = it }, tokenA))
            if (!agentB.isNullOrBlank() && !tokenB.isNullOrBlank()) {
                val uriB = URI(agentB)
                put("connB", AgentClient(FixtureHttpTransport(uriB.host, uriB.port) { onlineFlags["connB"] = it }, tokenB))
            }
        }
    }
    val nodeIds = remember { mutableMapOf<String, String>() }
    val platforms = remember { mutableMapOf<String, String>() }
    val removed = remember { mutableSetOf<String>() }

    val host = remember(clients) {
        object : DeviceChangesHost {
            override suspend fun thisPhone() = phone
            override suspend fun pairedComputers(): List<PairedComputerInfo> = buildList {
                if ("connA" !in removed) {
                    val reachable = reportsStore.isReachable("connA") ?: (onlineFlags["connA"] != false)
                    add(PairedComputerInfo("connA", deviceIdA, nodeIds["connA"], nodeIds["connA"] ?: nameA, platforms["connA"] ?: "darwin", connected = reachable))
                }
                if ("connB" in clients && "connB" !in removed) {
                    val reachable = reportsStore.isReachable("connB") ?: (onlineFlags["connB"] != false)
                    add(PairedComputerInfo("connB", deviceIdB, nodeIds["connB"], nodeIds["connB"] ?: nameB, platforms["connB"] ?: "darwin", connected = reachable))
                }
            }
            override suspend fun client(connectionId: String) = if (connectionId in removed) null else clients[connectionId]
            override suspend fun markRemovedLocally(connectionId: String) { removed += connectionId }
            override suspend fun updateKnownIdentity(connectionId: String, nodeId: String, platform: String?) {
                nodeIds[connectionId] = nodeId
                if (platform != null) platforms[connectionId] = platform
            }
            override suspend fun onReportReceived(connectionId: String, report: MeshNodeListResponse) {
                reportsStore.record(connectionId, report)
            }
            override suspend fun onReportFailed(connectionId: String) {
                reportsStore.markUnreachable(connectionId)
            }
        }
    }

    val changes = remember(host) { DeviceChanges(host, storageFile = outboxFile) }
    val monitor = remember(clients) {
        DeviceMapMonitor(
            activeConnectionId = "connA",
            client = clients.getValue("connA"),
            events = events,
            host = host,
            changes = changes,
            reportsStore = reportsStore,
            fallbackPhone = phone,
            parentScope = scope,
        )
    }
    DisposableEffect(monitor) { onDispose { monitor.close() } }

    var showAskLink by remember(startWithAskLink) { mutableStateOf(startWithAskLink) }
    var linkingAsk by remember { mutableStateOf(false) }

    // Mirror AppGraph.setForeground(true): drain outbox and refresh on every resume/foreground.
    val lifecycleOwner = LocalLifecycleOwner.current
    DisposableEffect(lifecycleOwner, changes, monitor) {
        var wasStopped = false
        val observer = LifecycleEventObserver { _, event ->
            when (event) {
                Lifecycle.Event.ON_STOP -> wasStopped = true
                Lifecycle.Event.ON_START -> if (wasStopped) {
                    wasStopped = false
                    scope.launch(Dispatchers.IO) {
                        runCatching { changes.foreground() }
                        runCatching { monitor.refresh() }
                    }
                }
                else -> Unit
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose { lifecycleOwner.lifecycle.removeObserver(observer) }
    }

    // Subscribe to Agent A's SSE event stream so mesh.updated drives updates with zero polling.
    LaunchedEffect(clients) {
        launch(Dispatchers.IO) {
            runCatching { changes.foreground() }
        }
        launch(Dispatchers.IO) {
            val uriA = URI(agentA)
            val transport = FixtureHttpTransport(uriA.host, uriA.port)
            runCatching {
                val stream = transport.stream("/v0/events/stream", tokenA)
                val parser = ServerSentEventParser()
                while (true) {
                    val chunk = stream.read() ?: break
                    for (frame in parser.append(chunk)) {
                        frame.toAgentEvent()?.let { events.tryEmit(it) }
                    }
                }
            }
        }
    }

    if (showAskLink) {
        val added = AgentConnection(id = "connA", name = nameA, addedAt = 2000)
        val others = listOf(AgentConnection(id = "connB", name = nameB, addedAt = 1000))
        PairingScreen(
            state = PairingState.AskLink(added, others, linking = linkingAsk),
            onConfirm = {},
            onReject = {},
            onBack = onBack,
            onDone = { showAskLink = false },
            onLinkPhoneOnly = { showAskLink = false },
            onLinkAllComputers = {
                if (!linkingAsk) {
                    linkingAsk = true
                    scope.launch(Dispatchers.IO) {
                        runCatching {
                            // Mirrors AppGraph.onLinkWithOthers: uses pending:<connectionId> when nodeId is null.
                            changes.sendPhoneReports()
                            val paired = host.pairedComputers()
                            val newId = paired.firstOrNull { it.connectionId == "connA" }?.nodeId?.takeIf { it.isNotEmpty() }
                                ?: "${DeviceId.PENDING_PREFIX}connA"
                            val otherId = paired.firstOrNull { it.connectionId == "connB" }?.nodeId?.takeIf { it.isNotEmpty() }
                                ?: "${DeviceId.PENDING_PREFIX}connB"
                            changes.linkWithOtherComputers(newId, listOf(otherId))
                            monitor.refresh()
                        }
                        withContext(Dispatchers.Main) {
                            linkingAsk = false
                            showAskLink = false
                        }
                    }
                }
            },
        )
        return
    }

    val snapshot by monitor.snapshot.collectAsStateWithLifecycle()
    AgentDevicesScreen(
        snapshot = snapshot,
        connectedFallbackName = nameA,
        onBack = onBack,
        onRefresh = { scope.launch { monitor.refresh() } },
        onWake = { id -> scope.launch { monitor.wake(id) } },
        onRequestChange = { a, b, want -> scope.launch { monitor.requestChange(a, b, want) } },
        onRetryChange = { a, b -> scope.launch { monitor.retryChange(a, b) } },
        onCancelChange = { a, b -> scope.launch { monitor.cancelChange(a, b) } },
        onUnlinkAll = { id -> scope.launch { monitor.unlinkFromEverything(id) } },
        onRevokeSelf = { id -> scope.launch { runCatching { monitor.revokeSelf(id) } } },
    )
}

/** Plain-HTTP socket transport for debug live-agent verification only. */
private class FixtureHttpTransport(
    private val host: String,
    private val port: Int,
    private val onReachable: (Boolean) -> Unit = {},
) : Transport {
    override suspend fun request(
        method: String,
        path: String,
        credential: String,
        body: ByteArray?,
        headers: Map<String, String>,
        category: RequestCategory,
    ): TransportResponse = request(method, path, credential, body, headers, category, timeoutMillis = null)

    override suspend fun request(
        method: String,
        path: String,
        credential: String,
        body: ByteArray?,
        headers: Map<String, String>,
        category: RequestCategory,
        timeoutMillis: Long?,
    ): TransportResponse = withContext(Dispatchers.IO) {
        val timeout = (timeoutMillis ?: 35_000L).coerceAtMost(Int.MAX_VALUE.toLong()).toInt()
        try {
            Socket().use { socket ->
                socket.connect(InetSocketAddress(host, port), 5_000)
                socket.soTimeout = timeout
                val head = TailcatHttp.requestHead(method, path, port, credential, body, headers, "$host:$port", gzip = false)
                socket.getOutputStream().write(head)
                if (body != null) socket.getOutputStream().write(body)
                socket.getOutputStream().flush()
                val parser = HttpResponseParser()
                val buf = ByteArray(16_384)
                var response: TransportResponse? = null
                while (response == null) {
                    val n = socket.getInputStream().read(buf)
                    response = parser.append(if (n < 0) ByteArray(0) else buf.copyOf(n), eof = n < 0)
                }
                onReachable(true)
                response
            }
        } catch (e: Exception) {
            onReachable(false)
            throw com.slopus.happy.connection.AgentConnectionException(
                com.slopus.happy.connection.AgentConnectionException.Reason.Unavailable,
            ).initCause(e)
        }
    }

    override suspend fun stream(
        path: String,
        credential: String,
        headers: Map<String, String>,
        silenceMillis: Long,
    ): TransportStream = withContext(Dispatchers.IO) {
        val socket = Socket()
        socket.connect(InetSocketAddress(host, port), 10_000)
        val head = TailcatHttp.requestHead("GET", path, port, credential, null, headers + ("Accept" to "text/event-stream"), "$host:$port")
        socket.getOutputStream().write(head)
        socket.getOutputStream().flush()
        TransportStream.open(object : ByteSource {
            override suspend fun read(): ByteArray = withContext(Dispatchers.IO) {
                val buf = ByteArray(8192)
                val n = socket.getInputStream().read(buf)
                if (n < 0) ByteArray(0) else buf.copyOf(n)
            }
            override fun close() { runCatching { socket.close() } }
        })
    }

    override suspend fun close() {}
}
