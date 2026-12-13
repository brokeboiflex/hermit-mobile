package com.slopus.happy.ui.connection

import com.slopus.happy.agent.DeviceArrow
import com.slopus.happy.agent.DeviceGraph
import com.slopus.happy.agent.DeviceId
import com.slopus.happy.agent.LinkWant
import kotlin.math.PI
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin

/** 2D point in logical dp coordinates inside the Device Map canvas. */
data class MapPoint(val x: Float, val y: Float)

/** Axis-aligned rectangle in logical dp coordinates. */
data class MapRect(val x: Float, val y: Float, val width: Float, val height: Float) {
    val left: Float get() = x
    val top: Float get() = y
    val right: Float get() = x + width
    val bottom: Float get() = y + height
    val centerX: Float get() = x + width / 2f
    val centerY: Float get() = y + height / 2f
    val center: MapPoint get() = MapPoint(centerX, centerY)

    fun expanded(margin: Float): MapRect =
        MapRect(x - margin, y - margin, width + margin * 2f, height + margin * 2f)
}

/** Placed tile slot in the Device Map canvas. */
data class DeviceMapTileSlot(
    val id: DeviceId,
    val rect: MapRect,
)

/** Routed quadratic Bezier arrow between two placed tiles. */
data class DeviceMapArrowRoute(
    val arrow: DeviceArrow,
    val fromId: DeviceId,
    val toId: DeviceId,
    val start: MapPoint,
    val control: MapPoint,
    val end: MapPoint,
    val aControlsB: Boolean,
    val bControlsA: Boolean,
    val isPending: Boolean,
    val isFailed: Boolean,
    val isPhoneToComputer: Boolean,
    val midpoint: MapPoint,
)

/** Complete deterministic geometry of the Device Map canvas (in dp). */
data class DeviceMapGeometry(
    val width: Float,
    val height: Float,
    val tiles: List<DeviceMapTileSlot>,
    val arrows: List<DeviceMapArrowRoute>,
    val loadingPlaceholders: List<MapRect> = emptyList(),
)

/**
 * Pure deterministic layout engine for [DeviceMap], mirroring iOS's `DeviceMapLayout`.
 *
 * Places computers in the upper band (1 centered, 2 side-by-side, 3 gentle arch,
 * 4+ oval) and phones in the bottom band ("This phone" first), clips every arrow
 * cleanly to tile borders, and curves arrows around intervening tiles using
 * Liang-Barsky segment-box intersection tests.
 */
object DeviceMapLayout {
    const val TILE_WIDTH_DP = 108f
    const val TILE_HEIGHT_DP = 68f
    const val PADDING_DP = 16f
    const val ARROW_GAP_DP = 5f
    const val CORNER_INSET_DP = 10f
    const val ROW_GAP_DP = 54f
    const val MIN_CANVAS_WIDTH_DP = 260f

    /** Reserved placeholder geometry while the map is loading so layout never jumps. */
    fun loading(availableWidthDp: Float): DeviceMapGeometry {
        val width = max(availableWidthDp, MIN_CANVAS_WIDTH_DP)
        val tileW = min(TILE_WIDTH_DP, (width - PADDING_DP * 2f).coerceAtLeast(92f))
        val topRect = MapRect((width - tileW) / 2f, PADDING_DP, tileW, TILE_HEIGHT_DP)
        val bottomRect = MapRect((width - tileW) / 2f, topRect.bottom + ROW_GAP_DP, tileW, TILE_HEIGHT_DP)
        val height = bottomRect.bottom + PADDING_DP
        return DeviceMapGeometry(
            width = width,
            height = height,
            tiles = emptyList(),
            arrows = emptyList(),
            loadingPlaceholders = listOf(topRect, bottomRect),
        )
    }

    /** Computes deterministic tile positions and routed arrows for [graph]. */
    fun compute(graph: DeviceGraph, availableWidthDp: Float): DeviceMapGeometry {
        val width = max(availableWidthDp, MIN_CANVAS_WIDTH_DP)
        val computers = graph.computersInFlow
        val phones = buildList {
            graph.thisDevice?.takeIf { it.inFlow }?.let(::add)
            addAll(graph.otherPhonesInFlow)
        }

        val maxRowItems = max(max(computers.size.coerceAtMost(3), phones.size), 1)
        val tileW = min(
            TILE_WIDTH_DP,
            ((width - PADDING_DP * 2f - (maxRowItems - 1) * 14f) / maxRowItems).coerceIn(88f, TILE_WIDTH_DP),
        )
        val tileH = TILE_HEIGHT_DP

        val slots = mutableListOf<DeviceMapTileSlot>()
        val rectsById = LinkedHashMap<DeviceId, MapRect>()

        fun place(id: DeviceId, cx: Float, cy: Float) {
            val clampedX = (cx - tileW / 2f).coerceIn(PADDING_DP, (width - PADDING_DP - tileW).coerceAtLeast(PADDING_DP))
            val rect = MapRect(clampedX, cy - tileH / 2f, tileW, tileH)
            slots += DeviceMapTileSlot(id, rect)
            rectsById[id] = rect
        }

        // 1. Place computers in upper area.
        var computersBottom = PADDING_DP
        when (computers.size) {
            0 -> {
                computersBottom = PADDING_DP
            }
            1 -> {
                val cy = PADDING_DP + tileH / 2f
                place(computers[0].id, width / 2f, cy)
                computersBottom = PADDING_DP + tileH
            }
            2 -> {
                val cy = PADDING_DP + tileH / 2f
                val gap = min(84f, (width - PADDING_DP * 2f - tileW * 2f).coerceAtLeast(16f))
                val total = tileW * 2f + gap
                val startX = (width - total) / 2f
                place(computers[0].id, startX + tileW / 2f, cy)
                place(computers[1].id, startX + tileW + gap + tileW / 2f, cy)
                computersBottom = PADDING_DP + tileH
            }
            3 -> {
                // Arch: top-center + two lower sides with generous vertical gap so short both-ways
                // arrows between top and side computers read clearly at phone size.
                val topCy = PADDING_DP + tileH / 2f
                val sideCy = topCy + tileH + 54f
                val sideGap = min(76f, (width - PADDING_DP * 2f - tileW * 2f).coerceAtLeast(24f))
                val sideTotal = tileW * 2f + sideGap
                val startX = (width - sideTotal) / 2f
                place(computers[0].id, width / 2f, topCy)
                place(computers[1].id, startX + tileW / 2f, sideCy)
                place(computers[2].id, startX + tileW + sideGap + tileW / 2f, sideCy)
                computersBottom = sideCy + tileH / 2f
            }
            else -> {
                // 4+ computers on a clean oval.
                val rx = ((width - PADDING_DP * 2f - tileW) / 2f).coerceAtLeast(60f)
                val ry = (72f + (computers.size - 4) * 14f).coerceAtMost(130f)
                val centerX = width / 2f
                val centerY = PADDING_DP + tileH / 2f + ry
                val count = computers.size
                for (i in 0 until count) {
                    val angle = -PI / 2.0 + (2.0 * PI * i / count)
                    val cx = centerX + (rx * cos(angle)).toFloat()
                    val cy = centerY + (ry * sin(angle)).toFloat()
                    place(computers[i].id, cx, cy)
                }
                computersBottom = centerY + ry + tileH / 2f
            }
        }

        // 2. Place phones row below computers (or centered if no computers).
        val phonesTop = if (computers.isEmpty()) PADDING_DP else computersBottom + ROW_GAP_DP
        val phoneCy = phonesTop + tileH / 2f
        if (phones.isNotEmpty()) {
            val gap = if (phones.size <= 1) 0f
            else min(32f, ((width - PADDING_DP * 2f - tileW * phones.size) / (phones.size - 1)).coerceAtLeast(10f))
            val total = tileW * phones.size + gap * (phones.size - 1)
            val startX = (width - total) / 2f
            for ((idx, phone) in phones.withIndex()) {
                place(phone.id, startX + idx * (tileW + gap) + tileW / 2f, phoneCy)
            }
        }
        val height = (if (phones.isEmpty()) computersBottom else phonesTop + tileH) + PADDING_DP

        // 3. Assign per-edge anchor points so multiple arrows meeting the same tile edge never
        //    share a point or merge their arrowheads, then route obstacle-avoiding curves.
        val visibleArrows = graph.arrows.filter { arrow ->
            arrow.isVisibleOnMap && rectsById.containsKey(arrow.from) && rectsById.containsKey(arrow.to)
        }
        val (startAnchors, endAnchors) = computeEdgeAnchors(visibleArrows, rectsById)

        val routes = visibleArrows.mapIndexed { idx, arrow ->
            val others = slots.filter { it.id != arrow.from && it.id != arrow.to }.map { it.rect }
            routeArrow(
                arrow = arrow,
                start = startAnchors[idx],
                end = endAnchors[idx],
                obstacles = others,
                canvasCenterX = width / 2f,
            )
        }

        return DeviceMapGeometry(
            width = width,
            height = height,
            tiles = slots,
            arrows = routes,
        )
    }

    private enum class TileEdge { Top, Bottom, Left, Right }

    private data class EndpointSlot(
        val arrowIdx: Int,
        val isStart: Boolean,
        val tileId: DeviceId,
        val edge: TileEdge,
        val otherCenter: MapPoint,
        val naturalPoint: MapPoint,
    )

    private fun edgeForRay(origin: MapPoint, target: MapPoint, rect: MapRect, gap: Float): TileEdge {
        val dx = target.x - origin.x
        val dy = target.y - origin.y
        val halfW = rect.width / 2f + gap
        val halfH = rect.height / 2f + gap
        val tx = if (dx != 0f) halfW / kotlin.math.abs(dx) else Float.MAX_VALUE
        val ty = if (dy != 0f) halfH / kotlin.math.abs(dy) else Float.MAX_VALUE
        return if (tx < ty) {
            if (dx >= 0f) TileEdge.Right else TileEdge.Left
        } else {
            if (dy >= 0f) TileEdge.Bottom else TileEdge.Top
        }
    }

    private fun computeEdgeAnchors(
        arrows: List<DeviceArrow>,
        rectsById: Map<DeviceId, MapRect>,
    ): Pair<Array<MapPoint>, Array<MapPoint>> {
        val starts = Array(arrows.size) { MapPoint(0f, 0f) }
        val ends = Array(arrows.size) { MapPoint(0f, 0f) }
        val slots = ArrayList<EndpointSlot>(arrows.size * 2)

        for ((idx, arrow) in arrows.withIndex()) {
            val fromRect = rectsById.getValue(arrow.from)
            val toRect = rectsById.getValue(arrow.to)
            val fromEdge = edgeForRay(fromRect.center, toRect.center, fromRect, ARROW_GAP_DP)
            val toEdge = edgeForRay(toRect.center, fromRect.center, toRect, ARROW_GAP_DP)
            slots += EndpointSlot(
                arrowIdx = idx,
                isStart = true,
                tileId = arrow.from,
                edge = fromEdge,
                otherCenter = toRect.center,
                naturalPoint = clipRayToRect(fromRect.center, toRect.center, fromRect, ARROW_GAP_DP),
            )
            slots += EndpointSlot(
                arrowIdx = idx,
                isStart = false,
                tileId = arrow.to,
                edge = toEdge,
                otherCenter = fromRect.center,
                naturalPoint = clipRayToRect(toRect.center, fromRect.center, toRect, ARROW_GAP_DP),
            )
        }

        val grouped = slots.groupBy { it.tileId to it.edge }
        for ((key, group) in grouped) {
            val (tileId, edge) = key
            val rect = rectsById.getValue(tileId)
            val isHorizontal = edge == TileEdge.Top || edge == TileEdge.Bottom
            val minCoord = (if (isHorizontal) rect.left else rect.top) + CORNER_INSET_DP
            val maxCoord = (if (isHorizontal) rect.right else rect.bottom) - CORNER_INSET_DP

            fun anchorAt(coord: Float): MapPoint = when (edge) {
                TileEdge.Top -> MapPoint(coord, rect.top - ARROW_GAP_DP)
                TileEdge.Bottom -> MapPoint(coord, rect.bottom + ARROW_GAP_DP)
                TileEdge.Left -> MapPoint(rect.left - ARROW_GAP_DP, coord)
                TileEdge.Right -> MapPoint(rect.right + ARROW_GAP_DP, coord)
            }

            if (group.size == 1) {
                val item = group[0]
                val natural = if (isHorizontal) item.naturalPoint.x else item.naturalPoint.y
                val pt = anchorAt(natural.coerceIn(minCoord, maxCoord))
                if (item.isStart) starts[item.arrowIdx] = pt else ends[item.arrowIdx] = pt
            } else {
                val sorted = if (isHorizontal) {
                    group.sortedWith(
                        compareBy<EndpointSlot> { it.otherCenter.x }
                            .thenBy { it.naturalPoint.x }
                            .thenBy { it.otherCenter.y },
                    )
                } else {
                    group.sortedWith(
                        compareBy<EndpointSlot> { it.otherCenter.y }
                            .thenBy { it.naturalPoint.y }
                            .thenBy { it.otherCenter.x },
                    )
                }
                val n = sorted.size
                for ((i, item) in sorted.withIndex()) {
                    val fraction = when (n) {
                        2 -> if (i == 0) 0.22f else 0.78f
                        3 -> when (i) {
                            0 -> 0.08f
                            1 -> 0.50f
                            else -> 0.92f
                        }
                        else -> i.toFloat() / (n - 1).toFloat()
                    }
                    val coord = minCoord + (maxCoord - minCoord) * fraction
                    val pt = anchorAt(coord)
                    if (item.isStart) starts[item.arrowIdx] = pt else ends[item.arrowIdx] = pt
                }
            }
        }
        return starts to ends
    }

    private fun routeArrow(
        arrow: DeviceArrow,
        start: MapPoint,
        end: MapPoint,
        obstacles: List<MapRect>,
        canvasCenterX: Float,
    ): DeviceMapArrowRoute {
        val mid = MapPoint((start.x + end.x) / 2f, (start.y + end.y) / 2f)
        val dx = end.x - start.x
        val dy = end.y - start.y
        val len = hypot(dx.toDouble(), dy.toDouble()).toFloat().coerceAtLeast(1f)

        val blocked = obstacles.any { segmentIntersectsRect(start, end, it.expanded(7f)) }
        val control = if (!blocked) {
            mid
        } else {
            // Find the smallest perpendicular bend whose curve clears every intervening tile.
            val nx = -dy / len
            val ny = dx / len
            val expandedObstacles = obstacles.map { it.expanded(6f) }
            fun curveHits(ctrl: MapPoint): Int {
                var hits = 0
                for (step in 1..9) {
                    val p = bezierPoint(start, ctrl, end, step / 10f)
                    if (expandedObstacles.any { pointInRect(p, it) }) hits++
                }
                return hits
            }
            var chosen: MapPoint? = null
            var bestFallback = mid
            var bestFallbackHits = Int.MAX_VALUE
            for (off in floatArrayOf(16f, 24f, 34f, 46f, 60f, 76f)) {
                val candA = MapPoint(mid.x + nx * off, mid.y + ny * off)
                val candB = MapPoint(mid.x - nx * off, mid.y - ny * off)
                val hitsA = curveHits(candA)
                val hitsB = curveHits(candB)
                if (hitsA == 0 && hitsB == 0) {
                    val distA = kotlin.math.abs(candA.x - canvasCenterX)
                    val distB = kotlin.math.abs(candB.x - canvasCenterX)
                    chosen = if (distA <= distB) candA else candB
                    break
                } else if (hitsA == 0) {
                    chosen = candA
                    break
                } else if (hitsB == 0) {
                    chosen = candB
                    break
                }
                if (hitsA < bestFallbackHits) {
                    bestFallbackHits = hitsA
                    bestFallback = candA
                }
                if (hitsB < bestFallbackHits) {
                    bestFallbackHits = hitsB
                    bestFallback = candB
                }
            }
            chosen ?: bestFallback
        }

        val curveMid = bezierPoint(start, control, end, 0.5f)

        val dir = arrow.drawnDirection
        val aControlsB = dir == LinkWant.Both || dir == LinkWant.AControlsB
        val bControlsA = dir == LinkWant.Both || dir == LinkWant.BControlsA

        return DeviceMapArrowRoute(
            arrow = arrow,
            fromId = arrow.from,
            toId = arrow.to,
            start = start,
            control = control,
            end = end,
            aControlsB = aControlsB,
            bControlsA = bControlsA,
            isPending = arrow.isPending,
            isFailed = arrow.failure != null,
            isPhoneToComputer = arrow.kind is DeviceArrow.Kind.PhoneToComputer,
            midpoint = curveMid,
        )
    }

    /** Evaluates a quadratic Bezier curve at parameter [t] in `[0, 1]`. */
    fun bezierPoint(p0: MapPoint, p1: MapPoint, p2: MapPoint, t: Float): MapPoint {
        val u = 1f - t
        return MapPoint(
            x = u * u * p0.x + 2f * u * t * p1.x + t * t * p2.x,
            y = u * u * p0.y + 2f * u * t * p1.y + t * t * p2.y,
        )
    }

    /** Tangent angle (radians) at the end of a quadratic Bezier (from control -> end). */
    fun endTangentAngle(route: DeviceMapArrowRoute): Float =
        atan2((route.end.y - route.control.y).toDouble(), (route.end.x - route.control.x).toDouble()).toFloat()

    /** Tangent angle (radians) pointing into the start of a quadratic Bezier (from control -> start). */
    fun startTangentAngle(route: DeviceMapArrowRoute): Float =
        atan2((route.start.y - route.control.y).toDouble(), (route.start.x - route.control.x).toDouble()).toFloat()

    /** Finds the closest arrow route within [maxDistanceDp] of [tap], or null. */
    fun hitTestArrow(routes: List<DeviceMapArrowRoute>, tap: MapPoint, maxDistanceDp: Float = 22f): DeviceMapArrowRoute? {
        var best: DeviceMapArrowRoute? = null
        var bestDist = maxDistanceDp
        for (route in routes) {
            // Sample 12 points along the quadratic Bezier curve.
            var minD = Float.MAX_VALUE
            for (i in 0..12) {
                val p = bezierPoint(route.start, route.control, route.end, i / 12f)
                val d = hypot((tap.x - p.x).toDouble(), (tap.y - p.y).toDouble()).toFloat()
                if (d < minD) minD = d
            }
            if (minD < bestDist) {
                bestDist = minD
                best = route
            }
        }
        return best
    }

    /** Ray from [origin] (inside [rect]) toward [target], clipped to [rect]'s border + [gap]. */
    internal fun clipRayToRect(origin: MapPoint, target: MapPoint, rect: MapRect, gap: Float): MapPoint {
        val dx = target.x - origin.x
        val dy = target.y - origin.y
        if (dx == 0f && dy == 0f) return origin
        val halfW = rect.width / 2f + gap
        val halfH = rect.height / 2f + gap
        val tx = if (dx != 0f) halfW / kotlin.math.abs(dx) else Float.MAX_VALUE
        val ty = if (dy != 0f) halfH / kotlin.math.abs(dy) else Float.MAX_VALUE
        val t = min(tx, ty).coerceAtMost(1f)
        return MapPoint(origin.x + dx * t, origin.y + dy * t)
    }

    /** Liang-Barsky line segment vs axis-aligned rectangle intersection test. */
    internal fun segmentIntersectsRect(p0: MapPoint, p1: MapPoint, rect: MapRect): Boolean {
        val dx = p1.x - p0.x
        val dy = p1.y - p0.y
        var t0 = 0f
        var t1 = 1f
        val checks = arrayOf(
            -dx to (p0.x - rect.left),
            dx to (rect.right - p0.x),
            -dy to (p0.y - rect.top),
            dy to (rect.bottom - p0.y),
        )
        for ((p, q) in checks) {
            if (p == 0f) {
                if (q < 0f) return false
            } else {
                val r = q / p
                if (p < 0f) {
                    if (r > t1) return false
                    if (r > t0) t0 = r
                } else {
                    if (r < t0) return false
                    if (r < t1) t1 = r
                }
            }
        }
        return t0 <= t1
    }

    private fun pointInRect(p: MapPoint, rect: MapRect): Boolean =
        p.x in rect.left..rect.right && p.y in rect.top..rect.bottom
}
