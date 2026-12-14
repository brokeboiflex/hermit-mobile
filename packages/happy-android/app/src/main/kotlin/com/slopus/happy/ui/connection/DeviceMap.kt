package com.slopus.happy.ui.connection

import android.content.res.Configuration
import android.icu.text.DisplayContext
import android.icu.text.ListFormatter
import android.icu.text.RelativeDateTimeFormatter
import android.icu.util.ULocale
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import com.slopus.happy.R
import com.slopus.happy.agent.DeviceGraph
import com.slopus.happy.agent.DeviceId
import com.slopus.happy.agent.DeviceKind
import com.slopus.happy.agent.DeviceTile
import com.slopus.happy.agent.LinkWant
import com.slopus.happy.agent.PendingDeviceChange
import com.slopus.happy.ui.components.Icon
import com.slopus.happy.ui.components.Ionicon
import com.slopus.happy.ui.components.RoundButton
import com.slopus.happy.ui.components.RoundButtonSize
import com.slopus.happy.ui.theme.HappyTheme
import com.slopus.happy.ui.theme.happyTextStyle
import java.util.Locale
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.roundToInt
import kotlin.math.sin

/** Display states the Device Map draws (design §"States the map must draw"). */
sealed interface DeviceMapState {
    data object Loading : DeviceMapState
    data class Unavailable(val message: String) : DeviceMapState
    data class Failed(val message: String) : DeviceMapState
    data class Ready(val graph: DeviceGraph, val canLink: Boolean = true) : DeviceMapState
}

object DeviceMapTags {
    const val ROOT = "deviceMap.root"
    const val CANVAS = "deviceMap.canvas"
    const val LOADING = "deviceMap.loading"
    const val UNAVAILABLE = "deviceMap.unavailable"
    const val FAILED = "deviceMap.failed"
    const val RETRY = "deviceMap.retry"
    const val ONLY_THIS = "deviceMap.onlyThis"
    const val ADD_COMPUTER_CTA = "deviceMap.addComputerCta"
    const val CANT_LINK_BANNER = "deviceMap.cantLinkBanner"
    const val SELECTION_BAR = "deviceMap.selectionBar"
    const val SELECTION_SETTINGS = "deviceMap.selectionSettings"
    const val NOT_LINKED_STRIP = "deviceMap.notLinkedStrip"
    const val PENDING_BANNER = "deviceMap.pendingBanner"
    const val FAILURE_BANNER = "deviceMap.failureBanner"
    const val FAILURE_RETRY = "deviceMap.failureRetry"
    const val FAILURE_CANCEL = "deviceMap.failureCancel"

    fun tile(id: DeviceId): String = "deviceMap.tile.${id.stableKey}"
    fun outsideLink(id: DeviceId): String = "deviceMap.outsideLink.${id.stableKey}"
    fun outsideTile(id: DeviceId): String = "deviceMap.outsideTile.${id.stableKey}"
}

/**
 * Interactive Device Map drawn on a Compose [Canvas] (arrows, arrowheads,
 * dashed pending arrows, status badges) with positioned device tiles on top.
 *
 * - Tap one tile to select it; tap a second tile to open the Pair sheet.
 * - Tap the selected tile again (or tap "Settings" in the hint bar / long-press)
 *   to open Tile settings.
 * - Tap any arrow directly to open the Pair sheet for that pair.
 * - Existing tiles never jump; a tile that appears after the first frame glides in once.
 */
@Composable
fun DeviceMap(
    state: DeviceMapState,
    highlightedDeviceId: DeviceId? = null,
    nowMillis: () -> Long = System::currentTimeMillis,
    onSelectPair: (DeviceId, DeviceId) -> Unit = { _, _ -> },
    onOpenTileSettings: (DeviceTile) -> Unit = {},
    onTapAddComputer: () -> Unit = {},
    onTapRetry: () -> Unit = {},
    onTapLinkOutside: (DeviceTile) -> Unit = {},
    onRetryFailedChange: (PendingDeviceChange) -> Unit = {},
    onCancelFailedChange: (PendingDeviceChange) -> Unit = {},
    modifier: Modifier = Modifier,
) {
    val colors = HappyTheme.colors
    var selectedId by remember { mutableStateOf<DeviceId?>(null) }

    // Clear selection if the selected device disappears from the graph.
    val readyGraph = (state as? DeviceMapState.Ready)?.graph
    LaunchedEffect(readyGraph) {
        if (selectedId != null && readyGraph?.device(selectedId!!) == null) {
            selectedId = null
        }
    }

    // Track first-frame vs newly-arriving tiles so existing tiles stay locked and new ones glide once.
    val seenTiles = remember { HashSet<DeviceId>() }
    var hasRenderedReady by remember { mutableStateOf(false) }

    Column(
        modifier = modifier
            .fillMaxWidth()
            .testTag(DeviceMapTags.ROOT),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Surface(
            shape = RoundedCornerShape(12.dp),
            color = colors.surface,
            border = BorderStroke(0.5.dp, colors.divider),
            modifier = Modifier.fillMaxWidth(),
        ) {
            when (state) {
                DeviceMapState.Loading -> LoadingMapCard()
                is DeviceMapState.Unavailable -> MessageMapCard(
                    message = state.message,
                    tag = DeviceMapTags.UNAVAILABLE,
                    retryLabel = null,
                    onRetry = null,
                )
                is DeviceMapState.Failed -> MessageMapCard(
                    message = state.message,
                    tag = DeviceMapTags.FAILED,
                    retryLabel = stringResource(R.string.devices_retry),
                    onRetry = onTapRetry,
                )
                is DeviceMapState.Ready -> {
                    val graph = state.graph
                    val onlyThisDevice = graph.computersInFlow.isEmpty() && graph.outsideFlow.isEmpty()

                    Column(
                        modifier = Modifier.fillMaxWidth().padding(bottom = 12.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        if (!state.canLink || !graph.anyCanLink) {
                            CantLinkBanner()
                        }

                        BoxWithConstraints(modifier = Modifier.fillMaxWidth()) {
                            val widthDp = maxWidth.value
                            val geometry = remember(graph, widthDp) {
                                DeviceMapLayout.compute(graph, widthDp)
                            }
                            val density = LocalDensity.current
                            val tileMap = remember(graph) { graph.devices.associateBy { it.id } }

                            // Mark initial tiles as seen without animating on the very first Ready render.
                            if (!hasRenderedReady) {
                                geometry.tiles.forEach { seenTiles += it.id }
                                hasRenderedReady = true
                            }

                            Box(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .height(geometry.height.dp),
                            ) {
                                // Arrow layer
                                Canvas(
                                    modifier = Modifier
                                        .fillMaxSize()
                                        .testTag(DeviceMapTags.CANVAS)
                                        .pointerInput(geometry.arrows) {
                                            detectTapGestures { offset ->
                                                val tapDp = MapPoint(offset.x / density.density, offset.y / density.density)
                                                val hit = DeviceMapLayout.hitTestArrow(geometry.arrows, tapDp)
                                                if (hit != null) {
                                                    selectedId = null
                                                    onSelectPair(hit.fromId, hit.toId)
                                                } else {
                                                    selectedId = null
                                                }
                                            }
                                        },
                                ) {
                                    for (route in geometry.arrows) {
                                        val isRelated = selectedId != null && (route.fromId == selectedId || route.toId == selectedId)
                                        drawArrowRoute(
                                            route = route,
                                            strokeColor = when {
                                                route.isFailed -> colors.textDestructive
                                                isRelated -> colors.textLink
                                                route.isPending -> colors.textLink
                                                else -> colors.text
                                            },
                                            badgeBackground = colors.surface,
                                            density = density.density,
                                        )
                                    }
                                }

                                // Tile layer
                                for (slot in geometry.tiles) {
                                    val tile = tileMap[slot.id] ?: continue
                                    val shouldGlide = slot.id !in seenTiles
                                    if (shouldGlide) seenTiles += slot.id
                                    key(slot.id.stableKey) {
                                        PositionedDeviceTile(
                                            tile = tile,
                                            rect = slot.rect,
                                            selected = selectedId == tile.id,
                                            highlighted = highlightedDeviceId == tile.id,
                                            glideIn = shouldGlide,
                                            nowMillis = nowMillis,
                                            onTap = {
                                                val current = selectedId
                                                when {
                                                    current == null -> selectedId = tile.id
                                                    current == tile.id -> {
                                                        selectedId = null
                                                        onOpenTileSettings(tile)
                                                    }
                                                    current.isPhone && tile.id.isPhone -> {
                                                        // Phone–phone pairs have no control relationship; move selection instead.
                                                        selectedId = tile.id
                                                    }
                                                    else -> {
                                                        selectedId = null
                                                        onSelectPair(current, tile.id)
                                                    }
                                                }
                                            },
                                            onLongPress = {
                                                selectedId = null
                                                onOpenTileSettings(tile)
                                            },
                                        )
                                    }
                                }
                            }
                        }

                        // Only-this-device empty guidance + Add a computer CTA
                        if (onlyThisDevice) {
                            Column(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(horizontal = 20.dp, vertical = 4.dp)
                                    .testTag(DeviceMapTags.ONLY_THIS),
                                horizontalAlignment = Alignment.CenterHorizontally,
                                verticalArrangement = Arrangement.spacedBy(12.dp),
                            ) {
                                Text(
                                    text = stringResource(R.string.devices_only_this_device_note),
                                    style = happyTextStyle(fontSize = 14, lineHeight = 20),
                                    color = colors.textSecondary,
                                    textAlign = TextAlign.Center,
                                )
                                RoundButton(
                                    title = stringResource(R.string.devices_add_computer),
                                    onClick = onTapAddComputer,
                                    size = RoundButtonSize.Normal,
                                    modifier = Modifier.testTag(DeviceMapTags.ADD_COMPUTER_CTA),
                                )
                            }
                        }

                        // Selection hint bar when a tile is tapped
                        val selectedTile = selectedId?.let { graph.device(it) }
                        if (selectedTile != null) {
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(horizontal = 14.dp)
                                    .clip(RoundedCornerShape(10.dp))
                                    .background(colors.grouped.background)
                                    .padding(horizontal = 12.dp, vertical = 8.dp)
                                    .testTag(DeviceMapTags.SELECTION_BAR),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                Text(
                                    text = stringResource(R.string.devices_tap_another_hint),
                                    style = happyTextStyle(fontSize = 13, lineHeight = 18),
                                    color = colors.textSecondary,
                                    modifier = Modifier.weight(1f),
                                )
                                TextButton(
                                    onClick = {
                                        selectedId = null
                                        onOpenTileSettings(selectedTile)
                                    },
                                    modifier = Modifier.testTag(DeviceMapTags.SELECTION_SETTINGS),
                                ) {
                                    Text(
                                        text = stringResource(R.string.devices_details_button),
                                        style = happyTextStyle(fontSize = 13, lineHeight = 18, weight = FontWeight.SemiBold),
                                        color = colors.textLink,
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }

        // Pending and failed change banners (outside card, below map)
        if (readyGraph != null) {
            for (waiting in readyGraph.pending.filter { it.failure == null }) {
                PendingChangeBanner(
                    graph = readyGraph,
                    change = waiting,
                    onTap = { onSelectPair(DeviceId.Computer(waiting.a), DeviceId.Computer(waiting.b)) },
                )
            }
            for (failed in readyGraph.failedChanges) {
                FailedChangeBanner(
                    graph = readyGraph,
                    change = failed,
                    onRetry = { onRetryFailedChange(failed) },
                    onCancel = { onCancelFailedChange(failed) },
                )
            }

            // Outside-the-flow "Not linked" strip
            if (readyGraph.outsideFlow.isNotEmpty()) {
                NotLinkedStrip(
                    tiles = readyGraph.outsideFlow,
                    nowMillis = nowMillis,
                    onTapLink = onTapLinkOutside,
                    onTapTile = onOpenTileSettings,
                )
            }
        }
    }
}

@Composable
private fun LoadingMapCard() {
    val colors = HappyTheme.colors
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(bottom = 12.dp)
            .testTag(DeviceMapTags.LOADING),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        BoxWithConstraints(modifier = Modifier.fillMaxWidth()) {
            val geometry = remember(maxWidth) { DeviceMapLayout.loading(maxWidth.value) }
            val density = LocalDensity.current
            Box(modifier = Modifier.fillMaxWidth().height(geometry.height.dp)) {
                for (rect in geometry.loadingPlaceholders) {
                    Box(
                        modifier = Modifier
                            .offset {
                                IntOffset(
                                    (rect.x * density.density).roundToInt(),
                                    (rect.y * density.density).roundToInt(),
                                )
                            }
                            .size(rect.width.dp, rect.height.dp)
                            .clip(RoundedCornerShape(12.dp))
                            .background(colors.grouped.background)
                            .border(1.dp, colors.divider, RoundedCornerShape(12.dp)),
                    )
                }
            }
        }
        Text(
            text = stringResource(R.string.devices_loading),
            style = happyTextStyle(fontSize = 13, lineHeight = 18),
            color = colors.textSecondary,
        )
    }
}

@Composable
private fun MessageMapCard(
    message: String,
    tag: String,
    retryLabel: String?,
    onRetry: (() -> Unit)?,
) {
    val colors = HappyTheme.colors
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 20.dp, vertical = 28.dp)
            .testTag(tag),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Text(
            text = message,
            style = happyTextStyle(fontSize = 14, lineHeight = 20),
            color = colors.textSecondary,
            textAlign = TextAlign.Center,
        )
        if (retryLabel != null && onRetry != null) {
            RoundButton(
                title = retryLabel,
                onClick = onRetry,
                size = RoundButtonSize.Normal,
                modifier = Modifier.testTag(DeviceMapTags.RETRY),
            )
        }
    }
}

@Composable
private fun CantLinkBanner() {
    val colors = HappyTheme.colors
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 12.dp, vertical = 8.dp)
            .clip(RoundedCornerShape(10.dp))
            .background(colors.grouped.background)
            .padding(horizontal = 12.dp, vertical = 10.dp)
            .testTag(DeviceMapTags.CANT_LINK_BANNER),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Icon(Ionicon.InformationCircleOutline, size = 18.dp, color = colors.textSecondary)
        Text(
            text = stringResource(R.string.devices_cant_link),
            style = happyTextStyle(fontSize = 13, lineHeight = 18),
            color = colors.textSecondary,
        )
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun PositionedDeviceTile(
    tile: DeviceTile,
    rect: MapRect,
    selected: Boolean,
    highlighted: Boolean,
    glideIn: Boolean,
    nowMillis: () -> Long,
    onTap: () -> Unit,
    onLongPress: () -> Unit,
) {
    val colors = HappyTheme.colors
    val density = LocalDensity.current
    val progress = remember { Animatable(if (glideIn) 0f else 1f) }
    LaunchedEffect(Unit) {
        if (glideIn) {
            progress.animateTo(1f, animationSpec = tween(durationMillis = 280, easing = FastOutSlowInEasing))
        }
    }
    val offsetY = (1f - progress.value) * 14f * density.density

    val statusLine = tileStatusLine(tile, nowMillis)
    val icon = tileIcon(tile.kind)
    val borderColor = when {
        selected -> colors.textLink
        highlighted -> colors.textLink.copy(alpha = 0.7f)
        else -> colors.divider
    }
    val borderWidth = if (selected || highlighted) 2.dp else 1.dp
    val bgColor = when {
        selected -> colors.textLink.copy(alpha = if (colors.dark) 0.16f else 0.08f)
        tile.online || tile.isThisDevice -> colors.grouped.background
        else -> colors.grouped.background.copy(alpha = 0.65f)
    }

    val tileAccessibility = "${tile.name}, $statusLine"

    Box(
        modifier = Modifier
            .offset {
                IntOffset(
                    (rect.x * density.density).roundToInt(),
                    (rect.y * density.density + offsetY).roundToInt(),
                )
            }
            .size(rect.width.dp, rect.height.dp)
            .alpha(progress.value)
            .clip(RoundedCornerShape(12.dp))
            .background(bgColor)
            .border(borderWidth, borderColor, RoundedCornerShape(12.dp))
            .combinedClickable(
                role = Role.Button,
                onClick = onTap,
                onLongClick = onLongPress,
            )
            .semantics(mergeDescendants = true) { contentDescription = tileAccessibility }
            .testTag(DeviceMapTags.tile(tile.id))
            .padding(horizontal = 8.dp, vertical = 6.dp),
        contentAlignment = Alignment.Center,
    ) {
        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            Icon(
                icon = icon,
                size = 20.dp,
                color = if (tile.online || tile.isThisDevice) colors.text else colors.textSecondary,
            )
            Text(
                text = tile.name,
                style = happyTextStyle(fontSize = 12, lineHeight = 15, weight = FontWeight.SemiBold),
                color = if (tile.online || tile.isThisDevice) colors.text else colors.textSecondary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                textAlign = TextAlign.Center,
            )
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                if (!tile.id.isPhone) {
                    Box(
                        modifier = Modifier
                            .size(6.dp)
                            .clip(CircleShape)
                            .background(if (tile.online) colors.status.connected else colors.status.disconnected),
                    )
                }
                Text(
                    text = statusLine,
                    style = happyTextStyle(fontSize = 10, lineHeight = 13),
                    color = colors.textSecondary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
    }
}

@Composable
private fun PendingChangeBanner(
    graph: DeviceGraph,
    change: PendingDeviceChange,
    onTap: () -> Unit,
) {
    val colors = HappyTheme.colors
    val locale = currentLocale()
    val nameA = graph.computer(change.a)?.name ?: change.a
    val nameB = graph.computer(change.b)?.name ?: change.b
    val waitingNames = change.waitingFor.map { id -> graph.computer(id)?.name ?: id }
    val statusLine = if (waitingNames.isNotEmpty()) {
        stringResource(R.string.devices_waits_for_online, joinDeviceNames(waitingNames, locale))
    } else {
        val dirText = when (change.want) {
            LinkWant.Both -> stringResource(R.string.devices_both_ways)
            LinkWant.AControlsB -> stringResource(R.string.devices_only_uses, nameA, nameB)
            LinkWant.BControlsA -> stringResource(R.string.devices_only_uses, nameB, nameA)
            LinkWant.None -> stringResource(R.string.devices_not_linked)
        }
        stringResource(R.string.devices_pair_state_pending, dirText)
    }

    Surface(
        onClick = onTap,
        shape = RoundedCornerShape(12.dp),
        color = colors.textLink.copy(alpha = if (colors.dark) 0.14f else 0.08f),
        border = BorderStroke(0.5.dp, colors.textLink.copy(alpha = 0.35f)),
        modifier = Modifier.fillMaxWidth().testTag(DeviceMapTags.PENDING_BANNER),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 11.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Icon(Ionicon.TimeOutline, size = 18.dp, color = colors.textLink)
            Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(
                    text = "$nameA & $nameB",
                    style = happyTextStyle(fontSize = 14, lineHeight = 19, weight = FontWeight.SemiBold),
                    color = colors.text,
                )
                Text(
                    text = statusLine,
                    style = happyTextStyle(fontSize = 13, lineHeight = 18),
                    color = colors.textSecondary,
                )
            }
        }
    }
}

@Composable
private fun FailedChangeBanner(
    graph: DeviceGraph,
    change: PendingDeviceChange,
    onRetry: () -> Unit,
    onCancel: () -> Unit,
) {
    val colors = HappyTheme.colors
    val nameA = graph.computer(change.a)?.name ?: change.a
    val nameB = graph.computer(change.b)?.name ?: change.b
    val reasonText = linkFailureMessage(change.failure?.reason.orEmpty())

    Surface(
        shape = RoundedCornerShape(12.dp),
        color = colors.textDestructive.copy(alpha = if (colors.dark) 0.16f else 0.08f),
        border = BorderStroke(0.5.dp, colors.textDestructive.copy(alpha = 0.35f)),
        modifier = Modifier.fillMaxWidth().testTag(DeviceMapTags.FAILURE_BANNER),
    ) {
        Column(
            modifier = Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Icon(Ionicon.AlertCircleOutline, size = 18.dp, color = colors.textDestructive)
                Text(
                    text = stringResource(R.string.devices_fail_title, nameA, nameB),
                    style = happyTextStyle(fontSize = 14, lineHeight = 19, weight = FontWeight.SemiBold),
                    color = colors.text,
                )
            }
            Text(
                text = reasonText,
                style = happyTextStyle(fontSize = 13, lineHeight = 18),
                color = colors.textSecondary,
            )
            Row(
                horizontalArrangement = Arrangement.spacedBy(12.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                TextButton(
                    onClick = onRetry,
                    modifier = Modifier.testTag(DeviceMapTags.FAILURE_RETRY),
                ) {
                    Text(
                        text = stringResource(R.string.devices_try_again),
                        style = happyTextStyle(fontSize = 13, lineHeight = 18, weight = FontWeight.SemiBold),
                        color = colors.textLink,
                    )
                }
                TextButton(
                    onClick = onCancel,
                    modifier = Modifier.testTag(DeviceMapTags.FAILURE_CANCEL),
                ) {
                    Text(
                        text = stringResource(R.string.devices_cancel_change),
                        style = happyTextStyle(fontSize = 13, lineHeight = 18),
                        color = colors.textSecondary,
                    )
                }
            }
        }
    }
}

@Composable
private fun NotLinkedStrip(
    tiles: List<DeviceTile>,
    nowMillis: () -> Long,
    onTapLink: (DeviceTile) -> Unit,
    onTapTile: (DeviceTile) -> Unit,
) {
    val colors = HappyTheme.colors
    Surface(
        shape = RoundedCornerShape(12.dp),
        color = colors.surface,
        border = BorderStroke(0.5.dp, colors.divider),
        modifier = Modifier.fillMaxWidth().testTag(DeviceMapTags.NOT_LINKED_STRIP),
    ) {
        Column(
            modifier = Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(
                text = stringResource(R.string.devices_not_linked_strip).uppercase(Locale.getDefault()),
                style = happyTextStyle(fontSize = 12, lineHeight = 16, weight = FontWeight.SemiBold),
                color = colors.textSecondary,
            )
            for (tile in tiles) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Row(
                        modifier = Modifier
                            .weight(1f)
                            .clip(RoundedCornerShape(8.dp))
                            .clickable(role = Role.Button) { onTapTile(tile) }
                            .padding(vertical = 4.dp)
                            .testTag(DeviceMapTags.outsideTile(tile.id)),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        Icon(tileIcon(tile.kind), size = 20.dp, color = colors.textSecondary)
                        Column(modifier = Modifier.weight(1f)) {
                            Text(
                                text = tile.name,
                                style = happyTextStyle(fontSize = 15, lineHeight = 20, weight = FontWeight.Medium),
                                color = colors.text,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                            Text(
                                text = tileStatusLine(tile, nowMillis),
                                style = happyTextStyle(fontSize = 12, lineHeight = 16),
                                color = colors.textSecondary,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                    }
                    TextButton(
                        onClick = { onTapLink(tile) },
                        modifier = Modifier.testTag(DeviceMapTags.outsideLink(tile.id)),
                    ) {
                        Text(
                            text = stringResource(R.string.devices_link_action),
                            style = happyTextStyle(fontSize = 14, lineHeight = 18, weight = FontWeight.SemiBold),
                            color = colors.textLink,
                        )
                    }
                }
            }
        }
    }
}

private fun DrawScope.drawArrowRoute(
    route: DeviceMapArrowRoute,
    strokeColor: Color,
    badgeBackground: Color,
    density: Float,
) {
    val start = Offset(route.start.x * density, route.start.y * density)
    val ctrl = Offset(route.control.x * density, route.control.y * density)
    val end = Offset(route.end.x * density, route.end.y * density)

    val strokeWidth = (if (route.isPhoneToComputer) 2.5f else 2.8f) * density
    val headLen = 12.5f * density
    val headSpread = (29.0 * PI / 180.0).toFloat()
    val endAngle = DeviceMapLayout.endTangentAngle(route)
    val startAngle = DeviceMapLayout.startTangentAngle(route)

    // Trim shaft ends inside the filled arrowhead bases so rounded caps never blunt the tips.
    val chordLen = kotlin.math.hypot((end.x - start.x).toDouble(), (end.y - start.y).toDouble()).toFloat()
    val trim = if (chordLen > headLen * 1.6f) headLen * 0.65f else 0f
    val shaftStart = if (route.bControlsA && trim > 0f) {
        Offset(start.x - trim * cos(startAngle), start.y - trim * sin(startAngle))
    } else {
        start
    }
    val shaftEnd = if (route.aControlsB && trim > 0f) {
        Offset(end.x - trim * cos(endAngle), end.y - trim * sin(endAngle))
    } else {
        end
    }

    val path = Path().apply {
        moveTo(shaftStart.x, shaftStart.y)
        quadraticTo(ctrl.x, ctrl.y, shaftEnd.x, shaftEnd.y)
    }

    val dash = if (route.isPending) {
        PathEffect.dashPathEffect(floatArrayOf(6f * density, 4.5f * density), 0f)
    } else {
        null
    }

    drawPath(
        path = path,
        color = strokeColor,
        style = Stroke(width = strokeWidth, cap = StrokeCap.Round, pathEffect = dash),
    )

    if (route.aControlsB) {
        drawArrowHead(end, endAngle, headLen, headSpread, strokeColor)
    }
    if (route.bControlsA) {
        drawArrowHead(start, startAngle, headLen, headSpread, strokeColor)
    }

    // Midpoint badge for pending (clock) or failed (!) arrows.
    if (route.isPending || route.isFailed) {
        val mid = Offset(route.midpoint.x * density, route.midpoint.y * density)
        val radius = 8.5f * density
        drawCircle(color = badgeBackground, radius = radius, center = mid)
        drawCircle(
            color = strokeColor,
            radius = radius,
            center = mid,
            style = Stroke(width = 1.8f * density),
        )
        if (route.isFailed) {
            // Exclamation mark inside badge
            drawLine(
                color = strokeColor,
                start = Offset(mid.x, mid.y - 4.4f * density),
                end = Offset(mid.x, mid.y + 0.6f * density),
                strokeWidth = 2.0f * density,
                cap = StrokeCap.Round,
            )
            drawCircle(
                color = strokeColor,
                radius = 1.2f * density,
                center = Offset(mid.x, mid.y + 3.8f * density),
            )
        } else {
            // Clock hands inside pending badge
            drawLine(
                color = strokeColor,
                start = mid,
                end = Offset(mid.x, mid.y - 4.2f * density),
                strokeWidth = 1.7f * density,
                cap = StrokeCap.Round,
            )
            drawLine(
                color = strokeColor,
                start = mid,
                end = Offset(mid.x + 3.5f * density, mid.y + 1.4f * density),
                strokeWidth = 1.7f * density,
                cap = StrokeCap.Round,
            )
        }
    }
}

private fun DrawScope.drawArrowHead(
    tip: Offset,
    angle: Float,
    length: Float,
    spread: Float,
    color: Color,
) {
    val left = Offset(
        tip.x - length * cos(angle - spread),
        tip.y - length * sin(angle - spread),
    )
    val right = Offset(
        tip.x - length * cos(angle + spread),
        tip.y - length * sin(angle + spread),
    )
    val head = Path().apply {
        moveTo(tip.x, tip.y)
        lineTo(left.x, left.y)
        lineTo(right.x, right.y)
        close()
    }
    drawPath(head, color = color)
}

internal fun tileIcon(kind: DeviceTile.Kind): Ionicon = when (kind) {
    is DeviceTile.Kind.Phone -> Ionicon.PhonePortraitOutline
    is DeviceTile.Kind.Computer -> when (kind.kind) {
        DeviceKind.Mac -> Ionicon.LaptopOutline
        DeviceKind.Windows -> Ionicon.DesktopOutline
        DeviceKind.Linux -> Ionicon.TerminalOutline
        DeviceKind.Other -> Ionicon.DesktopOutline
    }
}

@Composable
internal fun isTabletDevice(): Boolean =
    LocalConfiguration.current.smallestScreenWidthDp >= 600

@Composable
internal fun thisDeviceLabel(): String =
    stringResource(if (isTabletDevice()) R.string.devices_this_tablet else R.string.devices_this_phone)

@Composable
internal fun tileStatusLine(tile: DeviceTile, nowMillis: () -> Long): String {
    if (tile.isThisDevice) return thisDeviceLabel()
    if (tile.id.isPhone) {
        val platform = (tile.kind as? DeviceTile.Kind.Phone)?.platform.orEmpty()
        return phoneKindLabel(platform)
    }
    if (tile.online) return stringResource(R.string.devices_online)
    val since = tile.since
    return if (since != null) {
        stringResource(R.string.devices_seen_ago, formatRelativeAge(since, nowMillis(), currentLocale()))
    } else {
        stringResource(R.string.devices_offline)
    }
}

@Composable
internal fun computerKindLabel(kind: DeviceKind): String = stringResource(
    when (kind) {
        DeviceKind.Mac -> R.string.devices_kind_mac
        DeviceKind.Windows -> R.string.devices_kind_windows
        DeviceKind.Linux -> R.string.devices_kind_linux
        DeviceKind.Other -> R.string.devices_kind_other
    },
)

@Composable
internal fun phoneKindLabel(platform: String): String = stringResource(
    when (platform.lowercase(Locale.ROOT)) {
        "ios" -> R.string.devices_kind_phone
        "android" -> R.string.devices_kind_android
        else -> R.string.devices_kind_other_phone
    },
)

@Composable
internal fun linkFailureMessage(reason: String): String = stringResource(
    when (reason) {
        "unreachable" -> R.string.devices_fail_unreachable
        "configured" -> R.string.devices_fail_configured
        "out_of_reach", "outOfReach" -> R.string.devices_fail_out_of_reach
        "expired", "closed" -> R.string.devices_fail_expired
        "refused" -> R.string.devices_fail_refused
        "no_address" -> R.string.devices_fail_no_address
        "listener_unavailable" -> R.string.devices_fail_listener_unavailable
        "rate_limited" -> R.string.devices_fail_rate_limited
        else -> R.string.devices_fail_generic
    },
)

@Composable
internal fun currentLocale(): Locale {
    val locales = LocalConfiguration.current.locales
    return if (!locales.isEmpty) locales[0] else Locale.getDefault()
}

/** Joins device names using Android ICU [ListFormatter] in [locale] ("MacBook and Mac mini"). */
internal fun joinDeviceNames(names: List<String>, locale: Locale = Locale.getDefault()): String = when (names.size) {
    0 -> ""
    1 -> names[0]
    else -> runCatching { ListFormatter.getInstance(locale).format(names) }
        .getOrElse { names.joinToString(", ") }
}

/** Localized relative age using Android ICU [RelativeDateTimeFormatter] in all 10 locales. */
internal fun formatRelativeAge(
    sinceMillis: Long,
    nowMillis: Long,
    locale: Locale = Locale.getDefault(),
): String {
    val diffSec = ((nowMillis - sinceMillis).coerceAtLeast(0L)) / 1000L
    val formatter = RelativeDateTimeFormatter.getInstance(
        ULocale.forLocale(locale),
        null,
        RelativeDateTimeFormatter.Style.SHORT,
        DisplayContext.CAPITALIZATION_NONE,
    )
    return when {
        diffSec < 60L -> formatter.format(
            RelativeDateTimeFormatter.Direction.PLAIN,
            RelativeDateTimeFormatter.AbsoluteUnit.NOW,
        )
        diffSec < 3_600L -> formatter.format(
            (diffSec / 60L).toDouble(),
            RelativeDateTimeFormatter.Direction.LAST,
            RelativeDateTimeFormatter.RelativeUnit.MINUTES,
        )
        diffSec < 86_400L -> formatter.format(
            (diffSec / 3_600L).toDouble(),
            RelativeDateTimeFormatter.Direction.LAST,
            RelativeDateTimeFormatter.RelativeUnit.HOURS,
        )
        diffSec < 86_400L * 30L -> formatter.format(
            (diffSec / 86_400L).toDouble(),
            RelativeDateTimeFormatter.Direction.LAST,
            RelativeDateTimeFormatter.RelativeUnit.DAYS,
        )
        diffSec < 86_400L * 365L -> formatter.format(
            (diffSec / (86_400L * 30L)).toDouble(),
            RelativeDateTimeFormatter.Direction.LAST,
            RelativeDateTimeFormatter.RelativeUnit.MONTHS,
        )
        else -> formatter.format(
            (diffSec / (86_400L * 365L)).toDouble(),
            RelativeDateTimeFormatter.Direction.LAST,
            RelativeDateTimeFormatter.RelativeUnit.YEARS,
        )
    }
}

/** Formats memory / VRAM in binary units ("64 GB", "16 GB"). */
internal fun formatDeviceBytes(bytes: Long): String {
    if (bytes <= 0L) return "0 B"
    val gb = bytes / (1024.0 * 1024.0 * 1024.0)
    if (gb >= 1.0) {
        return if (gb >= 10.0) "${gb.roundToInt()} GB" else String.format(Locale.getDefault(), "%.1f GB", gb)
    }
    val mb = bytes / (1024.0 * 1024.0)
    if (mb >= 1.0) return "${mb.roundToInt()} MB"
    val kb = bytes / 1024.0
    return if (kb >= 1.0) "${kb.roundToInt()} KB" else "$bytes B"
}
