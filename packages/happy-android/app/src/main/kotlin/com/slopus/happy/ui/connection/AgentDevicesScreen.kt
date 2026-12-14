package com.slopus.happy.ui.connection

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.navigation.NavHostController
import com.slopus.happy.AppGraph
import com.slopus.happy.R
import com.slopus.happy.agent.DeviceArrow
import com.slopus.happy.agent.DeviceGraph
import com.slopus.happy.agent.DeviceId
import com.slopus.happy.agent.DeviceKind
import com.slopus.happy.agent.DeviceMapMonitor
import com.slopus.happy.agent.DeviceMapSnapshot
import com.slopus.happy.agent.DeviceTile
import com.slopus.happy.agent.DeviceWake
import com.slopus.happy.agent.DevicesLoadState
import com.slopus.happy.agent.LinkWant
import com.slopus.happy.agent.MeshNode
import com.slopus.happy.agent.PairChangePlan
import com.slopus.happy.agent.PendingDeviceChange
import com.slopus.happy.agent.ThisPhoneInfo
import com.slopus.happy.agent.WakeRefusal
import com.slopus.happy.ui.call.SheetStatusIcons
import com.slopus.happy.ui.connect.LocalAddFlow
import com.slopus.happy.ui.components.Alert
import com.slopus.happy.ui.components.AlertButton
import com.slopus.happy.ui.components.HappyAlert
import com.slopus.happy.ui.components.Icon
import com.slopus.happy.ui.components.Ionicon
import com.slopus.happy.ui.components.Item
import com.slopus.happy.ui.components.ItemGroup
import com.slopus.happy.ui.components.ItemList
import com.slopus.happy.ui.components.PageProgressIndicator
import com.slopus.happy.ui.components.RoundButton
import com.slopus.happy.ui.components.RoundButtonDisplay
import com.slopus.happy.ui.components.Screen
import com.slopus.happy.ui.settings.SettingsTile
import com.slopus.happy.ui.settings.SettingsTiles
import com.slopus.happy.ui.tablet.BackOrSidebarToggle
import com.slopus.happy.ui.theme.HappyTheme
import com.slopus.happy.ui.theme.happyTextStyle
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable

/** Settings › Devices route: Device Map, connected computer, linked computers with Wake. */
@Serializable
data class AgentDevicesRoute(
    val connectionId: String,
    val highlightNodeId: String? = null,
)

object DevicesTags {
    const val ROW = "agentSettings.devices"
    const val BAR = "devices.bar"
    const val ADD_BUTTON = "devices.addComputer"
    const val PAIR_SHEET = "devices.pairSheet"
    const val PAIR_TRUST = "devices.pairSheet.trust"
    const val PAIR_STATUS = "devices.pairSheet.status"
    const val PAIR_APPLY = "devices.pairSheet.apply"
    const val PAIR_OPT_BOTH = "devices.pairSheet.both"
    const val PAIR_OPT_A_TO_B = "devices.pairSheet.aToB"
    const val PAIR_OPT_B_TO_A = "devices.pairSheet.bToA"
    const val PAIR_OPT_NONE = "devices.pairSheet.none"
    const val PAIR_OPT_LINKED = "devices.pairSheet.linked"
    const val TILE_SHEET = "devices.tileSheet"
    const val TILE_WAKE = "devices.tileSheet.wake"
    const val TILE_UNLINK_ALL = "devices.tileSheet.unlinkAll"
    const val TILE_REMOVE_PHONE = "devices.tileSheet.removePhone"
    const val CONNECTED_CARD = "devices.connectedCard"
    const val LINKED_SECTION = "devices.linkedSection"
    const val LINKS_CARD = "devices.linksCard"

    fun wakeRow(nodeId: String): String = "devices.wake.$nodeId"
}

/** Live route binding Settings › Devices to [DeviceMapMonitor] and [LocalAddFlow]. */
@Composable
internal fun AgentDevices(
    graph: AppGraph,
    nav: NavHostController,
    connectionId: String,
    highlightNodeId: String? = null,
) {
    val session = remember(connectionId) { graph.agentSessions.session(connectionId) }
    val account = graph.agentConnections.accounts.collectAsStateWithLifecycle().value
        .firstOrNull { it.id == connectionId }
    val scope = rememberCoroutineScope()
    val add = LocalAddFlow.current
    val context = LocalContext.current

    val monitor = remember(connectionId, session) {
        session?.let { s ->
            DeviceMapMonitor(
                activeConnectionId = connectionId,
                client = s.client,
                events = s.events,
                host = graph.deviceChangesHost,
                changes = graph.deviceChanges,
                reportsStore = graph.meshReports,
                fallbackPhone = ThisPhoneInfo("local-phone", android.os.Build.MODEL.orEmpty().ifBlank { "Android" }, "android"),
                parentScope = scope,
                mutationScope = graph.scope,
            )
        }
    }
    DisposableEffect(monitor) {
        onDispose { monitor?.close() }
    }

    val snapshot = monitor?.snapshot?.collectAsStateWithLifecycle()?.value
        ?: DeviceMapSnapshot(loadState = DevicesLoadState.Unavailable)

    var clockTick by remember { mutableLongStateOf(System.currentTimeMillis()) }
    LaunchedEffect(Unit) {
        while (true) {
            delay(30_000L)
            clockTick = System.currentTimeMillis()
        }
    }

    var errorAlert by remember { mutableStateOf<String?>(null) }

    AgentDevicesScreen(
        snapshot = snapshot,
        connectedFallbackName = account?.name.orEmpty(),
        highlightedDeviceId = highlightNodeId?.let { DeviceId.computerFromPairKey(it) },
        canAddComputer = add != null,
        nowMillis = { clockTick },
        onBack = { nav.popBackStack() },
        onAddComputer = { add?.scan() },
        onRefresh = { scope.launch { monitor?.refresh() } },
        onWake = { nodeId -> scope.launch { monitor?.wake(nodeId) } },
        // Mutations outlive navigation so leaving the Devices screen never cancels in-flight pairing or leaks invitations.
        onRequestChange = { a, b, want ->
            graph.scope.launch {
                graph.deviceChanges.request(a, b, want)
                if (monitor?.isActive == true) runCatching { monitor.refresh() }
            }
        },
        onRetryChange = { a, b ->
            graph.scope.launch {
                graph.deviceChanges.retry(a, b)
                if (monitor?.isActive == true) runCatching { monitor.refresh() }
            }
        },
        onCancelChange = { a, b ->
            val current = monitor?.snapshot?.value?.graph?.computerLinkState(a, b)?.current
            graph.scope.launch {
                graph.deviceChanges.cancel(a, b, current = current)
                if (monitor?.isActive == true) runCatching { monitor.refresh() }
            }
        },
        onUnlinkAll = { nodeId ->
            val currentGraph = monitor?.snapshot?.value?.graph
            if (currentGraph != null) {
                graph.scope.launch {
                    graph.deviceChanges.unlinkFromEverything(nodeId, currentGraph)
                    if (monitor.isActive) runCatching { monitor.refresh() }
                }
            }
        },
        onRevokeSelf = { connId ->
            graph.scope.launch {
                runCatching {
                    graph.deviceChanges.revokeSelf(connId)
                    graph.meshReports.remove(connId)
                }.onFailure {
                    withContext(Dispatchers.Main) {
                        errorAlert = context.getString(R.string.devices_fail_generic)
                    }
                }
            }
        },
    )

    errorAlert?.let { message ->
        HappyAlert(
            Alert(
                title = stringResource(R.string.devices_remove_phone),
                message = message,
                buttons = listOf(AlertButton(stringResource(R.string.common_ok))),
            ),
            onDismiss = { errorAlert = null },
        )
    }
}

/**
 * Pure Compose UI for Settings › Devices:
 * - Top bar with Back and "+ Add a computer"
 * - [DeviceMap] canvas & banners & "Not linked" strip
 * - Accessible `Links` list (tap any pair -> Pair sheet)
 * - `Connected computer` card (hardware details)
 * - `Linked computers` cards (hardware details + Wake + wake status footer)
 * - Pair sheet & Tile settings bottom sheets + confirmation alerts
 */
@Composable
fun AgentDevicesScreen(
    snapshot: DeviceMapSnapshot,
    connectedFallbackName: String = "",
    highlightedDeviceId: DeviceId? = null,
    canAddComputer: Boolean = true,
    nowMillis: () -> Long = System::currentTimeMillis,
    initialPairSheet: Pair<DeviceId, DeviceId>? = null,
    initialTileSheet: DeviceId? = null,
    onBack: () -> Unit = {},
    onAddComputer: () -> Unit = {},
    onRefresh: () -> Unit = {},
    onWake: (String) -> Unit = {},
    onRequestChange: (a: String, b: String, want: LinkWant) -> Unit = { _, _, _ -> },
    onRetryChange: (a: String, b: String) -> Unit = { _, _ -> },
    onCancelChange: (a: String, b: String) -> Unit = { _, _ -> },
    onUnlinkAll: (nodeId: String) -> Unit = {},
    onRevokeSelf: (connectionId: String) -> Unit = {},
) {
    val colors = HappyTheme.colors
    var pairSheetIds by remember { mutableStateOf(initialPairSheet) }
    var tileSheetId by remember { mutableStateOf(initialTileSheet) }
    var outsideLinkTile by remember { mutableStateOf<DeviceTile?>(null) }

    val mapState: DeviceMapState = when (snapshot.loadState) {
        DevicesLoadState.Loading -> DeviceMapState.Loading
        DevicesLoadState.Unavailable -> DeviceMapState.Unavailable(stringResource(R.string.devices_unavailable))
        DevicesLoadState.Failed -> DeviceMapState.Failed(stringResource(R.string.devices_failed))
        is DevicesLoadState.Ready -> {
            val g = snapshot.graph
            if (g != null) DeviceMapState.Ready(g, canLink = snapshot.canLink)
            else DeviceMapState.Loading
        }
    }

    Screen(
        header = {
            AgentTopBar(
                tag = DevicesTags.BAR,
                container = colors.grouped.background,
                navigationIcon = {
                    BackOrSidebarToggle {
                        BarIconButton(Ionicon.ArrowBack, stringResource(R.string.common_back), onBack)
                    }
                },
                title = {
                    Text(
                        stringResource(R.string.devices_title),
                        style = MaterialTheme.typography.titleLarge,
                        maxLines = 1,
                    )
                },
                actions = {
                    if (canAddComputer) {
                        BarIconButton(
                            icon = Ionicon.Add,
                            label = stringResource(R.string.devices_add_computer),
                            onClick = onAddComputer,
                            modifier = Modifier.testTag(DevicesTags.ADD_BUTTON),
                        )
                    }
                },
            )
        },
    ) {
        ItemList {
            // 1. Device Map header
            Box(modifier = Modifier.padding(horizontal = 16.dp, vertical = 12.dp)) {
                DeviceMap(
                    state = mapState,
                    highlightedDeviceId = highlightedDeviceId,
                    nowMillis = nowMillis,
                    onSelectPair = { a, b ->
                        if (!(a.isPhone && b.isPhone)) {
                            pairSheetIds = a to b
                        }
                    },
                    onOpenTileSettings = { tile -> tileSheetId = tile.id },
                    onTapAddComputer = onAddComputer,
                    onTapRetry = onRefresh,
                    onTapLinkOutside = { tile ->
                        val g = snapshot.graph
                        if (g != null) {
                            val targets = g.computersInFlow
                            when {
                                targets.size == 1 -> pairSheetIds = tile.id to targets[0].id
                                targets.isEmpty() -> pairSheetIds = g.thisDeviceId to tile.id
                                else -> outsideLinkTile = tile
                            }
                        }
                    },
                    onRetryFailedChange = { pending -> onRetryChange(pending.a, pending.b) },
                    onCancelFailedChange = { pending -> onCancelChange(pending.a, pending.b) },
                )
            }

            // 2. Accessible Links list (pairs shown as rows for tap & screen-reader parity)
            val graph = snapshot.graph
            if (snapshot.loadState is DevicesLoadState.Ready && graph != null && graph.arrows.isNotEmpty()) {
                ItemGroup(
                    title = stringResource(R.string.devices_links_header),
                    modifier = Modifier.testTag(DevicesTags.LINKS_CARD),
                ) {
                    for ((idx, arrow) in graph.arrows.withIndex()) {
                        val fromTile = graph.device(arrow.from)
                        val toTile = graph.device(arrow.to)
                        if (fromTile != null && toTile != null) {
                            val pairTitle = "${fromTile.name} & ${toTile.name}"
                            val failureReason = arrow.failure?.reason
                            val subtitleText = if (failureReason != null) {
                                linkFailureMessage(failureReason)
                            } else {
                                arrowSummaryLabel(arrow, fromTile.name, toTile.name)
                            }
                            Item(
                                title = pairTitle,
                                subtitle = subtitleText,
                                subtitleColor = if (failureReason != null) colors.textDestructive else androidx.compose.ui.graphics.Color.Unspecified,
                                showChevron = true,
                                onClick = { pairSheetIds = arrow.from to arrow.to },
                            )
                        }
                    }
                }
            }

            // 3. Connected & Linked computer detail cards (with Wake)
            when (val load = snapshot.loadState) {
                DevicesLoadState.Loading -> Unit
                DevicesLoadState.Unavailable -> Unit
                DevicesLoadState.Failed -> Unit
                is DevicesLoadState.Ready -> {
                    val nodes = load.nodes
                    val connected = nodes.firstOrNull { it.isSelf }
                    val linked = nodes.filter { !it.isSelf }

                    if (connected != null) {
                        ComputerDetailCard(
                            node = connected,
                            header = stringResource(R.string.devices_connected_computer),
                            footer = null,
                            wakeState = null,
                            nowMillis = nowMillis,
                            onWake = {},
                            modifier = Modifier.testTag(DevicesTags.CONNECTED_CARD),
                        )
                    }

                    if (linked.isEmpty()) {
                        ItemGroup(
                            title = stringResource(R.string.devices_linked_computers),
                            footer = stringResource(R.string.devices_no_linked_note),
                            modifier = Modifier.testTag(DevicesTags.LINKED_SECTION),
                        ) {
                            Item(
                                title = stringResource(R.string.devices_no_linked),
                                showChevron = false,
                                enabled = false,
                            )
                        }
                    } else {
                        for ((index, node) in linked.withIndex()) {
                            val nodeId = node.nodeId
                            val wakeState = nodeId?.let { snapshot.wakes[it] }
                            val footer = wakeFooterLine(
                                node = node,
                                wakeState = wakeState,
                                connected = connected,
                                connectedFallbackName = connectedFallbackName,
                                allNodes = nodes,
                            )
                            ComputerDetailCard(
                                node = node,
                                header = if (index == 0) stringResource(R.string.devices_linked_computers) else null,
                                footer = footer,
                                wakeState = wakeState,
                                nowMillis = nowMillis,
                                onWake = { if (nodeId != null) onWake(nodeId) },
                                modifier = if (index == 0) Modifier.testTag(DevicesTags.LINKED_SECTION) else Modifier,
                            )
                        }
                    }
                }
            }
        }
    }

    // Pair sheet
    val currentGraph = snapshot.graph
    val activePair = pairSheetIds
    if (currentGraph != null && activePair != null) {
        val first = currentGraph.device(activePair.first)
        val second = currentGraph.device(activePair.second)
        if (first != null && second != null) {
            DevicePairSheet(
                graph = currentGraph,
                firstRaw = first,
                secondRaw = second,
                onDismiss = { pairSheetIds = null },
                onChangeComputerPair = { a, b, want ->
                    pairSheetIds = null
                    onRequestChange(a, b, want)
                },
                onCancelPending = { a, b ->
                    pairSheetIds = null
                    onCancelChange(a, b)
                },
                onRevokeSelf = { connId ->
                    pairSheetIds = null
                    onRevokeSelf(connId)
                },
                onOpenScanner = {
                    pairSheetIds = null
                    onAddComputer()
                },
            )
        }
    }

    // Tile settings sheet
    val activeTile = tileSheetId?.let { currentGraph?.device(it) }
    if (currentGraph != null && activeTile != null) {
        DeviceTileSettingsSheet(
            tile = activeTile,
            graph = currentGraph,
            nowMillis = nowMillis,
            onDismiss = { tileSheetId = null },
            onWake = { nodeId ->
                tileSheetId = null
                onWake(nodeId)
            },
            onUnlinkAll = { nodeId ->
                tileSheetId = null
                onUnlinkAll(nodeId)
            },
            onRemovePhone = { connId ->
                tileSheetId = null
                onRevokeSelf(connId)
            },
        )
    }

    // Outside-the-flow target chooser dialog when 2+ computers are in flow
    val linkingTile = outsideLinkTile
    if (currentGraph != null && linkingTile != null) {
        val targets = currentGraph.computersInFlow
        HappyAlert(
            Alert(
                title = linkingTile.name,
                buttons = targets.map { target ->
                    AlertButton(target.name) {
                        outsideLinkTile = null
                        pairSheetIds = linkingTile.id to target.id
                    }
                } + AlertButton(stringResource(R.string.devices_cancel_change)) {
                    outsideLinkTile = null
                },
            ),
            onDismiss = { outsideLinkTile = null },
        )
    }
}

@Composable
private fun arrowSummaryLabel(arrow: DeviceArrow, firstName: String, secondName: String): String {
    return when (val kind = arrow.kind) {
        is DeviceArrow.Kind.PhoneToComputer -> stringResource(R.string.devices_linked)
        is DeviceArrow.Kind.ComputerPair -> {
            val dir = arrow.drawnDirection
            val dirText = when (dir) {
                LinkWant.Both -> stringResource(R.string.devices_both_ways)
                LinkWant.AControlsB -> stringResource(R.string.devices_only_uses, firstName, secondName)
                LinkWant.BControlsA -> stringResource(R.string.devices_only_uses, secondName, firstName)
                LinkWant.None -> stringResource(R.string.devices_not_linked)
            }
            if (kind.pending != null) {
                stringResource(R.string.devices_pair_state_pending, dirText)
            } else {
                dirText
            }
        }
    }
}

@Composable
private fun ComputerDetailCard(
    node: MeshNode,
    header: String?,
    footer: String?,
    wakeState: DeviceWake?,
    nowMillis: () -> Long,
    onWake: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val name = nodeDisplayName(node)
    val record = node.record
    val status = stringResource(if (node.online) R.string.devices_online else R.string.devices_offline)
    val kindLine = if (record != null) {
        "${computerKindLabel(DeviceKind.fromPlatform(record.platform))} · ${record.hostname}"
    } else {
        stringResource(R.string.devices_no_details)
    }
    val sinceLine = nodeSinceLine(node, nowMillis)
    val subtitle = listOfNotNull(kindLine, sinceLine).joinToString("\n")
    val tileColor = when (record?.let { DeviceKind.fromPlatform(it.platform) }) {
        DeviceKind.Windows -> SettingsTiles.blue
        DeviceKind.Linux -> SettingsTiles.orange
        else -> SettingsTiles.gray
    }
    val showWake = !node.isSelf && !node.online && node.wakeable && node.nodeId != null

    ItemGroup(title = header, footer = footer, modifier = modifier) {
        Item(
            title = name,
            subtitle = subtitle,
            subtitleLines = 0,
            detail = status,
            icon = { SettingsTile(Ionicon.DesktopOutline, tileColor) },
            showChevron = false,
        )
        if (record != null) {
            val graphics = record.gpus.map { card ->
                card.vramBytes?.let { "${card.name} · ${formatDeviceBytes(it)}" } ?: card.name
            }
            val serviceNames = record.services.keys.sorted()
            val hasServices = serviceNames.isNotEmpty()
            Item(
                title = stringResource(R.string.devices_processor),
                subtitle = "${record.cpu.model} · ${pluralStringResource(R.plurals.devices_cores, record.cpu.cores, record.cpu.cores)}",
                subtitleLines = 0,
                showChevron = false,
            )
            Item(
                title = stringResource(R.string.devices_memory),
                subtitle = formatDeviceBytes(record.memoryBytes),
                showChevron = false,
            )
            Item(
                title = stringResource(R.string.devices_graphics),
                subtitle = if (graphics.isEmpty()) stringResource(R.string.devices_no_graphics) else graphics.joinToString("\n"),
                subtitleLines = 0,
                showChevron = false,
            )
            if (hasServices) {
                Item(
                    title = stringResource(R.string.devices_services),
                    subtitle = serviceNames.joinToString(", "),
                    subtitleLines = 0,
                    showChevron = false,
                )
            }
        }
        if (showWake) {
            val pending = wakeState is DeviceWake.Pending
            Item(
                title = stringResource(R.string.devices_wake),
                icon = { SettingsTile(Ionicon.FlashOutline, SettingsTiles.orange) },
                rightElement = if (pending) {
                    { PageProgressIndicator(modifier = Modifier.size(18.dp), strokeWidth = 2.dp) }
                } else null,
                showChevron = false,
                enabled = !pending,
                onClick = if (pending) null else onWake,
                modifier = Modifier.testTag(DevicesTags.wakeRow(node.nodeId!!)),
            )
        }
    }
}

@Composable
private fun nodeDisplayName(node: MeshNode): String =
    node.record?.name ?: node.nodeId ?: stringResource(R.string.devices_kind_other)

@Composable
private fun nodeSinceLine(node: MeshNode, nowMillis: () -> Long): String? {
    val locale = currentLocale()
    val whenText = node.since?.let { formatRelativeAge(it, nowMillis(), locale) }
    return when {
        node.isSelf -> whenText?.let { stringResource(R.string.devices_started, it) }
        node.online -> whenText?.let { stringResource(R.string.devices_connected_since, it) }
        else -> whenText?.let { stringResource(R.string.devices_last_seen, it) } ?: stringResource(R.string.devices_never_seen)
    }
}

@Composable
private fun wakeFooterLine(
    node: MeshNode,
    wakeState: DeviceWake?,
    connected: MeshNode?,
    connectedFallbackName: String,
    allNodes: List<MeshNode>,
): String {
    val unwakeableReason = stringResource(
        if (node.record != null) R.string.devices_reason_no_connection else R.string.devices_reason_no_details,
    )
    if (node.online) {
        return if (node.wakeable) stringResource(R.string.devices_can_wake)
        else stringResource(R.string.devices_cant_wake, unwakeableReason)
    }
    return when (wakeState) {
        DeviceWake.Pending -> stringResource(R.string.devices_waking)
        is DeviceWake.Sent -> {
            val names = wakeState.senders.map { sender ->
                val match = allNodes.firstOrNull { if (sender.isSelf) it.isSelf else it.nodeId == sender.nodeId }
                match?.record?.name ?: match?.nodeId ?: sender.nodeId
            }
            if (names.isEmpty()) stringResource(R.string.devices_wake_sent)
            else stringResource(R.string.devices_wake_sent_from, names.joinToString(", "))
        }
        is DeviceWake.Unsent -> {
            val reason = wakeRefusalText(wakeState.refusal)
            if (reason == null) stringResource(R.string.devices_wake_unsent)
            else stringResource(R.string.devices_wake_unsent_reason, reason)
        }
        is DeviceWake.Failed -> {
            val computer = connected?.record?.name ?: connected?.nodeId ?: connectedFallbackName
            val reason = when (wakeState.failure) {
                DeviceWake.Failed.Failure.Refused -> stringResource(R.string.devices_reason_refused, computer)
                DeviceWake.Failed.Failure.Unreachable -> stringResource(R.string.devices_reason_unreachable, computer)
            }
            stringResource(R.string.devices_wake_unsent_reason, reason)
        }
        null -> if (node.wakeable) stringResource(R.string.devices_asleep)
        else stringResource(R.string.devices_wake_unavailable, unwakeableReason)
    }
}

@Composable
private fun wakeRefusalText(refusal: WakeRefusal): String? = when (refusal) {
    WakeRefusal.Itself -> stringResource(R.string.devices_reason_itself)
    WakeRefusal.NoDetails -> stringResource(R.string.devices_reason_no_details)
    WakeRefusal.NoConnection -> stringResource(R.string.devices_reason_no_connection)
    WakeRefusal.NoComputerOnNetwork -> stringResource(R.string.devices_reason_no_computer_on_network)
    WakeRefusal.SendFailed -> stringResource(R.string.devices_reason_send_failed)
    WakeRefusal.Other -> null
}

// --- Pair sheet ---

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun DevicePairSheet(
    graph: DeviceGraph,
    firstRaw: DeviceTile,
    secondRaw: DeviceTile,
    onDismiss: () -> Unit,
    onChangeComputerPair: (a: String, b: String, want: LinkWant) -> Unit,
    onCancelPending: (a: String, b: String) -> Unit,
    onRevokeSelf: (connectionId: String) -> Unit,
    onOpenScanner: () -> Unit,
) {
    // Phone–phone pairs have no control relationship; refuse to open the pair sheet.
    if (firstRaw.id.isPhone && secondRaw.id.isPhone) {
        LaunchedEffect(firstRaw.id, secondRaw.id) { onDismiss() }
        return
    }
    val colors = HappyTheme.colors
    // Keep phone first for phone–computer pairs so options read naturally.
    val (first, second) = remember(firstRaw.id, secondRaw.id) {
        if (!firstRaw.id.isPhone && secondRaw.id.isPhone) secondRaw to firstRaw
        else firstRaw to secondRaw
    }
    val isPhoneComputer = first.id.isPhone != second.id.isPhone

    val initialSelected = remember(first.id, second.id, graph) {
        val firstKey = first.id.computerPairKey
        val secondKey = second.id.computerPairKey
        when {
            isPhoneComputer -> if (graph.isPhoneLinked(first.id, second.id)) LinkWant.AControlsB else LinkWant.None
            firstKey != null && secondKey != null -> {
                val state = graph.computerLinkState(firstKey, secondKey)
                val pending = state.pending
                if (pending != null) pending.pair.orient(pending.want, firstKey, secondKey)
                else state.current
            }
            else -> LinkWant.None
        }
    }

    var selected by remember(first.id, second.id) { mutableStateOf(initialSelected) }
    var confirmRevoke by remember { mutableStateOf<Pair<String, String>?>(null) }

    val plan = graph.changePlan(first.id, second.id, selected)
    val showsTrust = graph.addsComputerControlArrow(first.id, second.id, selected)

    val locale = currentLocale()
    val statusText: String = when (plan) {
        PairChangePlan.AlreadyCurrent -> stringResource(R.string.devices_current_setting)
        PairChangePlan.CancelsPending -> stringResource(R.string.devices_cancels_pending)
        PairChangePlan.Now -> stringResource(R.string.devices_done_now)
        is PairChangePlan.Waits -> stringResource(R.string.devices_waits_for_online, joinDeviceNames(plan.computerNames, locale))
        is PairChangePlan.OutOfReach -> stringResource(R.string.devices_change_on, joinDeviceNames(plan.places, locale))
        PairChangePlan.ConfiguredInFile -> stringResource(R.string.devices_configured_in_file)
        PairChangePlan.RequiresPairingScan -> stringResource(R.string.devices_requires_scan)
        is PairChangePlan.RevokesSelf -> if (plan.online) stringResource(R.string.devices_done_now)
        else stringResource(R.string.devices_waits_for_online, plan.computerName)
        is PairChangePlan.ChangeOnOtherDevice -> stringResource(R.string.devices_change_on, joinDeviceNames(plan.places, locale))
    }

    val buttonTitle: String = when (plan) {
        PairChangePlan.RequiresPairingScan -> stringResource(R.string.devices_add_computer)
        is PairChangePlan.RevokesSelf -> stringResource(R.string.devices_remove_phone)
        else -> stringResource(R.string.devices_apply)
    }

    val buttonEnabled = when (plan) {
        PairChangePlan.AlreadyCurrent,
        is PairChangePlan.OutOfReach,
        PairChangePlan.ConfiguredInFile,
        is PairChangePlan.ChangeOnOtherDevice,
        -> false
        is PairChangePlan.RevokesSelf -> plan.online
        PairChangePlan.CancelsPending,
        PairChangePlan.Now,
        is PairChangePlan.Waits,
        PairChangePlan.RequiresPairingScan,
        -> true
    }

    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = colors.grouped.background,
        modifier = Modifier.testTag(DevicesTags.PAIR_SHEET),
    ) {
        SheetStatusIcons()
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .navigationBarsPadding()
                .padding(horizontal = 16.dp)
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Text(
                    text = "${first.name} & ${second.name}",
                    style = happyTextStyle(fontSize = 18, lineHeight = 24, weight = FontWeight.SemiBold),
                    color = colors.text,
                    modifier = Modifier.weight(1f),
                )
                TextButton(onClick = onDismiss) {
                    Text(stringResource(R.string.devices_cancel_change), color = colors.textSecondary)
                }
            }

            ItemGroup {
                if (isPhoneComputer) {
                    PairOptionItem(
                        title = stringResource(R.string.devices_linked),
                        selected = selected == LinkWant.AControlsB,
                        showDivider = true,
                        tag = DevicesTags.PAIR_OPT_LINKED,
                        onClick = { selected = LinkWant.AControlsB },
                    )
                    PairOptionItem(
                        title = stringResource(R.string.devices_not_linked),
                        selected = selected == LinkWant.None,
                        showDivider = false,
                        tag = DevicesTags.PAIR_OPT_NONE,
                        onClick = { selected = LinkWant.None },
                    )
                } else {
                    PairOptionItem(
                        title = stringResource(R.string.devices_both_ways),
                        selected = selected == LinkWant.Both,
                        showDivider = true,
                        tag = DevicesTags.PAIR_OPT_BOTH,
                        onClick = { selected = LinkWant.Both },
                    )
                    PairOptionItem(
                        title = stringResource(R.string.devices_only_uses, first.name, second.name),
                        selected = selected == LinkWant.AControlsB,
                        showDivider = true,
                        tag = DevicesTags.PAIR_OPT_A_TO_B,
                        onClick = { selected = LinkWant.AControlsB },
                    )
                    PairOptionItem(
                        title = stringResource(R.string.devices_only_uses, second.name, first.name),
                        selected = selected == LinkWant.BControlsA,
                        showDivider = true,
                        tag = DevicesTags.PAIR_OPT_B_TO_A,
                        onClick = { selected = LinkWant.BControlsA },
                    )
                    PairOptionItem(
                        title = stringResource(R.string.devices_not_linked),
                        selected = selected == LinkWant.None,
                        showDivider = false,
                        tag = DevicesTags.PAIR_OPT_NONE,
                        onClick = { selected = LinkWant.None },
                    )
                }
            }

            if (showsTrust) {
                Text(
                    text = stringResource(R.string.devices_full_trust_note),
                    style = happyTextStyle(fontSize = 13, lineHeight = 18),
                    color = colors.textSecondary,
                    modifier = Modifier.fillMaxWidth().padding(horizontal = 4.dp).testTag(DevicesTags.PAIR_TRUST),
                )
            }

            Text(
                text = statusText,
                style = happyTextStyle(fontSize = 14, lineHeight = 20, weight = FontWeight.Medium),
                color = colors.text,
                textAlign = TextAlign.Center,
                modifier = Modifier.fillMaxWidth().testTag(DevicesTags.PAIR_STATUS),
            )

            RoundButton(
                title = buttonTitle,
                onClick = {
                    when (plan) {
                        PairChangePlan.AlreadyCurrent,
                        is PairChangePlan.OutOfReach,
                        PairChangePlan.ConfiguredInFile,
                        is PairChangePlan.ChangeOnOtherDevice,
                        -> Unit
                        PairChangePlan.RequiresPairingScan -> onOpenScanner()
                        is PairChangePlan.RevokesSelf -> {
                            val computer = if (first.id.isPhone) second else first
                            val connId = computer.pairedConnectionId
                            if (connId != null) confirmRevoke = connId to plan.computerName
                        }
                        PairChangePlan.CancelsPending -> {
                            val a = first.id.computerPairKey
                            val b = second.id.computerPairKey
                            if (a != null && b != null) onCancelPending(a, b)
                        }
                        PairChangePlan.Now, is PairChangePlan.Waits -> {
                            val a = first.id.computerPairKey
                            val b = second.id.computerPairKey
                            if (a != null && b != null) onChangeComputerPair(a, b, selected)
                        }
                    }
                },
                enabled = buttonEnabled,
                modifier = Modifier.fillMaxWidth().testTag(DevicesTags.PAIR_APPLY),
            )
        }
    }

    confirmRevoke?.let { (connId, computerName) ->
        HappyAlert(
            Alert(
                title = stringResource(R.string.devices_remove_phone_confirm_title, computerName),
                message = stringResource(R.string.devices_remove_phone_confirm_body, computerName),
                buttons = listOf(
                    AlertButton(stringResource(R.string.devices_cancel_change)) {
                        confirmRevoke = null
                    },
                    AlertButton(stringResource(R.string.devices_remove_phone), destructive = true) {
                        confirmRevoke = null
                        onRevokeSelf(connId)
                    },
                ),
            ),
            onDismiss = { confirmRevoke = null },
        )
    }
}

@Composable
private fun PairOptionItem(
    title: String,
    selected: Boolean,
    showDivider: Boolean,
    tag: String,
    onClick: () -> Unit,
) {
    val colors = HappyTheme.colors
    Item(
        title = title,
        rightElement = if (selected) {
            { Icon(Ionicon.Checkmark, size = 18.dp, color = colors.textLink) }
        } else null,
        showChevron = false,
        onClick = onClick,
        modifier = Modifier.testTag(tag),
    )
}

// --- Tile settings sheet ---

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun DeviceTileSettingsSheet(
    tile: DeviceTile,
    graph: DeviceGraph,
    nowMillis: () -> Long,
    onDismiss: () -> Unit,
    onWake: (String) -> Unit,
    onUnlinkAll: (String) -> Unit,
    onRemovePhone: (String) -> Unit,
) {
    val colors = HappyTheme.colors
    var confirmUnlinkAll by remember { mutableStateOf<String?>(null) }
    var confirmRemovePhone by remember { mutableStateOf<String?>(null) }

    val platformName = when (val kind = tile.kind) {
        is DeviceTile.Kind.Phone -> if (tile.isThisDevice) thisDeviceLabel() else phoneKindLabel(kind.platform)
        is DeviceTile.Kind.Computer -> {
            val base = computerKindLabel(kind.kind)
            val host = tile.meshNode?.record?.hostname
            if (host != null) "$base · $host" else base
        }
    }

    val locale = currentLocale()
    val statusSubtitle: String? = if (tile.id.isPhone) null else {
        val status = stringResource(if (tile.online) R.string.devices_online else R.string.devices_offline)
        val since = tile.since
        if (since != null) {
            val age = formatRelativeAge(since, nowMillis(), locale)
            val line = stringResource(if (tile.online) R.string.devices_connected_since else R.string.devices_last_seen, age)
            "$status · $line"
        } else {
            status
        }
    }

    val otherPhoneFooter: String? = if (tile.id.isPhone && !tile.isThisDevice) {
        val linkedComputers = graph.arrows.mapNotNull { arrow ->
            val edge = arrow.kind as? DeviceArrow.Kind.PhoneToComputer ?: return@mapNotNull null
            if (edge.phoneId == tile.id) graph.device(edge.computerId)?.name else null
        }
        if (linkedComputers.isNotEmpty()) {
            stringResource(R.string.devices_remove_other_phone_note, joinDeviceNames(linkedComputers, locale))
        } else null
    } else null

    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = colors.grouped.background,
        modifier = Modifier.testTag(DevicesTags.TILE_SHEET),
    ) {
        SheetStatusIcons()
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .navigationBarsPadding()
                .padding(horizontal = 16.dp)
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Text(
                    text = tile.name,
                    style = happyTextStyle(fontSize = 18, lineHeight = 24, weight = FontWeight.SemiBold),
                    color = colors.text,
                    modifier = Modifier.weight(1f),
                )
                TextButton(onClick = onDismiss) {
                    Text(stringResource(R.string.pairing_done), color = colors.textLink)
                }
            }

            // Hardware & identity card
            val record = tile.meshNode?.record
            val infoSubtitle = listOfNotNull(platformName, statusSubtitle).joinToString("\n")
            val infoDetail = if (tile.id.isPhone) null else stringResource(if (tile.online) R.string.devices_online else R.string.devices_offline)
            ItemGroup(footer = otherPhoneFooter) {
                Item(
                    title = stringResource(R.string.devices_platform),
                    subtitle = infoSubtitle,
                    subtitleLines = 0,
                    detail = infoDetail,
                    showChevron = false,
                )
                if (record != null) {
                    val graphics = record.gpus.map { card ->
                        card.vramBytes?.let { "${card.name} · ${formatDeviceBytes(it)}" } ?: card.name
                    }
                    val serviceNames = record.services.keys.sorted()
                    Item(
                        title = stringResource(R.string.devices_processor),
                        subtitle = "${record.cpu.model} · ${pluralStringResource(R.plurals.devices_cores, record.cpu.cores, record.cpu.cores)}",
                        subtitleLines = 0,
                        showChevron = false,
                    )
                    Item(
                        title = stringResource(R.string.devices_memory),
                        subtitle = formatDeviceBytes(record.memoryBytes),
                        showChevron = false,
                    )
                    Item(
                        title = stringResource(R.string.devices_graphics),
                        subtitle = if (graphics.isEmpty()) stringResource(R.string.devices_no_graphics) else graphics.joinToString("\n"),
                        subtitleLines = 0,
                        showChevron = false,
                    )
                    if (serviceNames.isNotEmpty()) {
                        Item(
                            title = stringResource(R.string.devices_services),
                            subtitle = serviceNames.joinToString(", "),
                            subtitleLines = 0,
                            showChevron = false,
                        )
                    }
                }
            }

            // Computer actions card (supports both minted Computer and PendingComputer for self-revoke).
            if (!tile.id.isPhone) {
                val nodeId = (tile.id as? DeviceId.Computer)?.id
                val showWake = nodeId != null && !tile.online && tile.wakeable
                val showUnlink = nodeId != null && tile.hasRemovableLinks
                val pairedConnId = tile.pairedConnectionId
                val showRemove = pairedConnId != null
                if (showWake || showUnlink || showRemove) {
                    val removeFooter = if (showRemove && !tile.online) {
                        stringResource(R.string.devices_waits_for_online, tile.name)
                    } else null
                    ItemGroup(footer = removeFooter) {
                        if (showWake && nodeId != null) {
                            Item(
                                title = stringResource(R.string.devices_wake),
                                icon = { SettingsTile(Ionicon.FlashOutline, SettingsTiles.orange) },
                                showChevron = false,
                                onClick = { onWake(nodeId) },
                                modifier = Modifier.testTag(DevicesTags.TILE_WAKE),
                            )
                        }
                        if (showUnlink && nodeId != null) {
                            Item(
                                title = stringResource(R.string.devices_unlink_all),
                                destructive = true,
                                showChevron = false,
                                onClick = { confirmUnlinkAll = nodeId },
                                modifier = Modifier.testTag(DevicesTags.TILE_UNLINK_ALL),
                            )
                        }
                        if (showRemove && pairedConnId != null) {
                            Item(
                                title = stringResource(R.string.devices_remove_phone),
                                destructive = true,
                                enabled = tile.online,
                                showChevron = false,
                                onClick = if (tile.online) ({ confirmRemovePhone = pairedConnId }) else null,
                                modifier = Modifier.testTag(DevicesTags.TILE_REMOVE_PHONE),
                            )
                        }
                    }
                }
            }
        }
    }

    confirmUnlinkAll?.let { nodeId ->
        HappyAlert(
            Alert(
                title = stringResource(R.string.devices_unlink_all_confirm_title, tile.name),
                message = stringResource(R.string.devices_unlink_all_confirm_body, tile.name),
                buttons = listOf(
                    AlertButton(stringResource(R.string.devices_cancel_change)) {
                        confirmUnlinkAll = null
                    },
                    AlertButton(stringResource(R.string.devices_unlink_all), destructive = true) {
                        confirmUnlinkAll = null
                        onUnlinkAll(nodeId)
                    },
                ),
            ),
            onDismiss = { confirmUnlinkAll = null },
        )
    }

    confirmRemovePhone?.let { connId ->
        HappyAlert(
            Alert(
                title = stringResource(R.string.devices_remove_phone_confirm_title, tile.name),
                message = stringResource(R.string.devices_remove_phone_confirm_body, tile.name),
                buttons = listOf(
                    AlertButton(stringResource(R.string.devices_cancel_change)) {
                        confirmRemovePhone = null
                    },
                    AlertButton(stringResource(R.string.devices_remove_phone), destructive = true) {
                        confirmRemovePhone = null
                        onRemovePhone(connId)
                    },
                ),
            ),
            onDismiss = { confirmRemovePhone = null },
        )
    }
}
