package com.slopus.happy.ui.connection

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.slopus.happy.agent.DeviceGraph
import com.slopus.happy.agent.DeviceId
import com.slopus.happy.agent.DeviceMapSnapshot
import com.slopus.happy.agent.DevicesLoadState
import com.slopus.happy.agent.LinkWant
import com.slopus.happy.agent.MeshCpu
import com.slopus.happy.agent.MeshLinkFailure
import com.slopus.happy.agent.MeshLinks
import com.slopus.happy.agent.MeshLinksPeer
import com.slopus.happy.agent.MeshLinksPhone
import com.slopus.happy.agent.MeshLinksPhoneComputer
import com.slopus.happy.agent.MeshNode
import com.slopus.happy.agent.MeshNodeListResponse
import com.slopus.happy.agent.MeshNodeRecord
import com.slopus.happy.agent.PairedComputerInfo
import com.slopus.happy.agent.PendingDeviceChange
import com.slopus.happy.agent.ThisPhoneInfo
import com.slopus.happy.ui.PHONE
import com.slopus.happy.ui.node
import com.slopus.happy.ui.setHappyContent
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(AndroidJUnit4::class)
@Config(qualifiers = PHONE)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class DeviceMapScreenTest {
    @get:Rule val rule = createComposeRule()

    private val phone = ThisPhoneInfo("p-me", "Pixel 9", "android")

    private fun record(
        name: String,
        platform: String = "darwin",
        peers: List<MeshLinksPeer> = emptyList(),
        phones: List<MeshLinksPhone> = emptyList(),
    ) = MeshNodeRecord(
        name = name,
        platform = platform,
        arch = "arm64",
        hostname = "$name.local",
        version = "1.0",
        cpu = MeshCpu("Apple M3", 10),
        memoryBytes = 32L * 1024 * 1024 * 1024,
        links = MeshLinks(peers = peers, phones = phones),
    )

    @Test
    fun drawsAllMapStatesIncludingLoadingUnavailableFailedOnlyThisAndCantLink() {
        var snapshot by mutableStateOf(DeviceMapSnapshot(loadState = DevicesLoadState.Loading))
        var retries = 0
        var adds = 0
        rule.setHappyContent {
            AgentDevicesScreen(
                snapshot = snapshot,
                onRefresh = { retries++ },
                onAddComputer = { adds++ },
            )
        }
        rule.node(DeviceMapTags.LOADING).assertExists()

        snapshot = DeviceMapSnapshot(loadState = DevicesLoadState.Unavailable)
        rule.node(DeviceMapTags.UNAVAILABLE).assertExists()

        snapshot = DeviceMapSnapshot(loadState = DevicesLoadState.Failed)
        rule.node(DeviceMapTags.FAILED).assertExists()
        rule.node(DeviceMapTags.RETRY).performClick()
        assertEquals(1, retries)

        val emptyGraph = DeviceGraph.merge(phone, emptyList(), emptyMap(), emptyList())
        snapshot = DeviceMapSnapshot(
            loadState = DevicesLoadState.Ready(emptyList()),
            graph = emptyGraph,
            canLink = true,
        )
        rule.node(DeviceMapTags.ONLY_THIS).assertExists()
        rule.node(DeviceMapTags.ADD_COMPUTER_CTA).performClick()
        assertEquals(1, adds)

        val macNode = MeshNode(nodeId = "mac", isSelf = true, online = true, record = record("MacBook"))
        val cantLinkGraph = DeviceGraph.merge(
            phone,
            listOf(PairedComputerInfo("c1", "d1", "mac", "MacBook", "darwin", connected = true, canLink = false)),
            mapOf("c1" to MeshNodeListResponse("01a27146-0001-7000-8000-000000000001", listOf(macNode))),
            emptyList(),
        )
        snapshot = DeviceMapSnapshot(
            loadState = DevicesLoadState.Ready(listOf(macNode)),
            graph = cantLinkGraph,
            canLink = false,
        )
        rule.node(DeviceMapTags.CANT_LINK_BANNER).assertExists()
    }

    @Test
    fun rendersReadyMapOutsideStripFailedBannerAndPairSheetWithTrustNote() {
        val paired = listOf(
            PairedComputerInfo("c1", "d1", "mac", "MacBook", "darwin", connected = true),
            PairedComputerInfo("c2", "d2", "mini", "Mac mini", "darwin", connected = true),
        )
        val macNode = MeshNode(
            nodeId = "mac",
            isSelf = true,
            online = true,
            record = record(
                name = "MacBook",
                phones = listOf(
                    MeshLinksPhone(
                        deviceId = "d-other",
                        phoneId = "p-other",
                        name = "Work Phone",
                        platform = "ios",
                        computers = listOf(MeshLinksPhoneComputer("linux-box", "d-l", "Linux Box", "linux")),
                    ),
                ),
            ),
        )
        val miniNode = MeshNode(nodeId = "mini", isSelf = true, online = true, record = record("Mac mini"))
        val failed = PendingDeviceChange.canonical(
            a = "mac",
            b = "mini",
            want = LinkWant.Both,
            failure = MeshLinkFailure("unreachable", "raw agent msg must never appear"),
        )
        val graph = DeviceGraph.merge(
            phone,
            paired,
            mapOf(
                "c1" to MeshNodeListResponse("01a27146-0001-7000-8000-000000000001", listOf(macNode)),
                "c2" to MeshNodeListResponse("01a27146-0001-7000-8000-000000000001", listOf(miniNode)),
            ),
            localPending = listOf(failed),
        )

        var requestedChange: Triple<String, String, LinkWant>? = null
        var retried = 0
        var cancelled = 0

        rule.setHappyContent {
            AgentDevicesScreen(
                snapshot = DeviceMapSnapshot(
                    loadState = DevicesLoadState.Ready(listOf(macNode)),
                    graph = graph,
                    canLink = true,
                ),
                onRequestChange = { a, b, want -> requestedChange = Triple(a, b, want) },
                onRetryChange = { _, _ -> retried++ },
                onCancelChange = { _, _ -> cancelled++ },
            )
        }

        // Verify failure banner translates reason and never shows raw agent sentence
        rule.node(DeviceMapTags.FAILURE_BANNER).assertExists()
        rule.onNodeWithText("raw agent msg", substring = true).assertDoesNotExist()
        rule.node(DeviceMapTags.FAILURE_RETRY).performClick()
        rule.node(DeviceMapTags.FAILURE_CANCEL).performClick()
        assertEquals(1, retried)
        assertEquals(1, cancelled)

        // Verify outside-the-flow "Not linked" strip shows Linux Box
        rule.node(DeviceMapTags.NOT_LINKED_STRIP).assertExists()
        rule.onNodeWithText("Linux Box").assertExists()

        // Tap MacBook tile -> selection hint bar -> tap Mac mini tile -> opens pair sheet
        rule.node(DeviceMapTags.tile(DeviceId.Computer("mac"))).performClick()
        rule.node(DeviceMapTags.SELECTION_BAR).assertExists()
        rule.node(DeviceMapTags.tile(DeviceId.Computer("mini"))).performClick()

        rule.node(DevicesTags.PAIR_SHEET).assertExists()
        rule.node(DevicesTags.PAIR_OPT_BOTH).performClick()
        // Adding computer control shows full-trust sentence and "Done now"
        rule.node(DevicesTags.PAIR_TRUST).assertExists()
        rule.onNodeWithText("Done now").assertExists()
        rule.node(DevicesTags.PAIR_APPLY).assertIsEnabled()
        rule.node(DevicesTags.PAIR_APPLY).performClick()

        assertEquals(Triple("mac", "mini", LinkWant.Both), requestedChange)
    }

    @Test
    fun outOfReachPairDisablesApplyAndNamesWhereToChange() {
        val paired = listOf(
            PairedComputerInfo("c1", "d1", "mac", "MacBook", "darwin", connected = true),
        )
        val macNode = MeshNode(
            nodeId = "mac",
            isSelf = true,
            online = true,
            record = record(
                name = "MacBook",
                phones = listOf(
                    MeshLinksPhone(
                        deviceId = "d-other",
                        phoneId = "p-other",
                        name = "Work Phone",
                        platform = "ios",
                        computers = listOf(MeshLinksPhoneComputer("remote", "d-r", "Office PC", "win32")),
                    ),
                ),
            ),
        )
        val graph = DeviceGraph.merge(
            phone,
            paired,
            mapOf("c1" to MeshNodeListResponse("01a27146-0001-7000-8000-000000000001", listOf(macNode))),
            emptyList(),
        )

        rule.setHappyContent {
            AgentDevicesScreen(
                snapshot = DeviceMapSnapshot(
                    loadState = DevicesLoadState.Ready(listOf(macNode)),
                    graph = graph,
                ),
                initialPairSheet = DeviceId.Computer("mac") to DeviceId.Computer("remote"),
            )
        }

        rule.node(DevicesTags.PAIR_SHEET).assertExists()
        rule.node(DevicesTags.PAIR_OPT_BOTH).performClick()
        rule.onNodeWithText("Change this on", substring = true).assertExists()
        rule.node(DevicesTags.PAIR_APPLY).assertIsNotEnabled()
    }

    @Test
    fun settingsIndexIncludesDevicesRightAfterProfileWhenAvailable() {
        var ids = emptyList<String>()
        rule.setHappyContent {
            ids = agentSettingsIndex(devicesAvailable = true).map { it.id }
        }
        val profileIdx = ids.indexOf(AgentSettingsTags.PROFILE)
        val devicesIdx = ids.indexOf(DevicesTags.ROW)
        assertTrue("Expected Devices row right after Profile, got $ids", profileIdx >= 0 && devicesIdx == profileIdx + 1)
    }

    @Test
    fun pendingChangeBannerShowsWaitsForOfflineComputer() {
        val paired = listOf(
            PairedComputerInfo("c1", "d1", "mac", "MacBook", "darwin", connected = true),
            PairedComputerInfo("c2", "d2", "mini", "Mac mini", "darwin", connected = false),
        )
        val macNode = MeshNode(nodeId = "mac", isSelf = true, online = true, record = record("MacBook"))
        val pending = PendingDeviceChange.canonical("mac", "mini", LinkWant.Both, waitingFor = listOf("mini"))
        val graph = DeviceGraph.merge(
            phone,
            paired,
            mapOf("c1" to MeshNodeListResponse("01a27146-0001-7000-8000-000000000001", listOf(macNode))),
            localPending = listOf(pending),
        )
        rule.setHappyContent {
            AgentDevicesScreen(
                snapshot = DeviceMapSnapshot(
                    loadState = DevicesLoadState.Ready(listOf(macNode)),
                    graph = graph,
                ),
            )
        }
        rule.node(DeviceMapTags.PENDING_BANNER).assertExists()
        rule.onNodeWithText("Waits for Mac mini to come online").assertExists()
    }

    @Test
    fun formatsRelativeAgeAndDeviceListsInNonEnglishLocales() {
        val now = 1_760_000_000_000L
        val ruMin = formatRelativeAge(now - 25 * 60_000L, now, java.util.Locale.forLanguageTag("ru"))
        val jaHour = formatRelativeAge(now - 2 * 3_600_000L, now, java.util.Locale.forLanguageTag("ja"))
        val esNow = formatRelativeAge(now - 10_000L, now, java.util.Locale.forLanguageTag("es"))
        assertTrue("Expected Russian relative age without English 'ago', got '$ruMin'", !ruMin.contains("ago") && ruMin.contains("25"))
        assertTrue("Expected Japanese relative age without English 'ago', got '$jaHour'", !jaHour.contains("ago") && jaHour.contains("2"))
        assertTrue("Expected Spanish 'now' without English 'just now', got '$esNow'", !esNow.contains("just now"))

        val ruList = joinDeviceNames(listOf("MacBook", "Mac mini"), java.util.Locale.forLanguageTag("ru"))
        assertTrue("Expected Russian list conjunction, got '$ruList'", ruList.contains("и") && !ruList.contains("and"))
    }

    @Test
    fun arrowsMeetingSameTileEdgeGetDistinctAnchors() {
        val paired = listOf(
            PairedComputerInfo("c1", "d1", "mac", "MacBook Pro", "darwin", connected = true),
            PairedComputerInfo("c2", "d2", "mini", "Mac mini", "darwin", connected = true),
        )
        val macNode = MeshNode(
            nodeId = "mac",
            isSelf = true,
            online = true,
            record = record(
                name = "MacBook Pro",
                peers = listOf(
                    MeshLinksPeer("mini", "Mac mini", "darwin", peerControlsThis = true),
                    MeshLinksPeer("linux", "Linux Rig", "linux", peerControlsThis = false),
                ),
                phones = listOf(
                    MeshLinksPhone(
                        deviceId = "d-ipad",
                        phoneId = "p-ipad",
                        name = "Studio iPad",
                        platform = "ios",
                        computers = listOf(MeshLinksPhoneComputer("mac", "d-ipad", "MacBook Pro", "darwin")),
                    ),
                ),
            ),
        )
        val miniNode = MeshNode(
            nodeId = "mini",
            isSelf = false,
            online = true,
            record = record("Mac mini", peers = listOf(MeshLinksPeer("mac", "MacBook Pro", "darwin", peerControlsThis = true))),
        )
        val linuxNode = MeshNode(
            nodeId = "linux",
            isSelf = false,
            online = true,
            record = record("Linux Rig", platform = "linux", peers = listOf(MeshLinksPeer("mac", "MacBook Pro", "darwin", peerControlsThis = true))),
        )
        val graph = DeviceGraph.merge(
            phone,
            paired,
            mapOf("c1" to MeshNodeListResponse("01a27146-0001-7000-8000-000000000001", listOf(macNode, miniNode, linuxNode))),
            emptyList(),
        )

        val geometry = DeviceMapLayout.compute(graph, availableWidthDp = 380f)
        val macId = DeviceId.Computer("mac")
        val anchorsOnMac = geometry.arrows.mapNotNull { route ->
            when {
                route.fromId == macId -> route.start
                route.toId == macId -> route.end
                else -> null
            }
        }
        assertEquals("Expected 4 arrows meeting MacBook Pro", 4, anchorsOnMac.size)
        for (i in anchorsOnMac.indices) {
            for (j in i + 1 until anchorsOnMac.size) {
                val dist = kotlin.math.hypot(
                    (anchorsOnMac[i].x - anchorsOnMac[j].x).toDouble(),
                    (anchorsOnMac[i].y - anchorsOnMac[j].y).toDouble(),
                )
                assertTrue(
                    "Anchors $i (${anchorsOnMac[i]}) and $j (${anchorsOnMac[j]}) must be well separated, dist=$dist",
                    dist >= 20.0,
                )
            }
        }
    }

    @Test
    fun blocksPhonePhonePairSheetAndOpensTileSettingsFromNotLinkedStrip() {
        val paired = listOf(
            PairedComputerInfo("c1", "d1", "mac", "MacBook Pro", "darwin", connected = true),
        )
        val macNode = MeshNode(
            nodeId = "mac",
            isSelf = true,
            online = true,
            record = record(
                name = "MacBook Pro",
                phones = listOf(
                    MeshLinksPhone(
                        deviceId = "d-ipad",
                        phoneId = "p-ipad",
                        name = "Studio iPad",
                        platform = "ios",
                        computers = listOf(MeshLinksPhoneComputer("win", "d-win", "Windows PC", "win32")),
                    ),
                ),
            ),
        )
        val graph = DeviceGraph.merge(
            phone,
            paired,
            mapOf("c1" to MeshNodeListResponse("01a27146-0001-7000-8000-000000000001", listOf(macNode))),
            emptyList(),
        )
        rule.setHappyContent {
            AgentDevicesScreen(
                snapshot = DeviceMapSnapshot(
                    loadState = DevicesLoadState.Ready(listOf(macNode)),
                    graph = graph,
                ),
            )
        }

        // Tapping two phones in turn must NOT open the computer pair sheet.
        rule.node(DeviceMapTags.tile(DeviceId.Phone("p-me"))).performClick()
        rule.node(DeviceMapTags.tile(DeviceId.Phone("p-ipad"))).performClick()
        rule.node(DevicesTags.PAIR_SHEET).assertDoesNotExist()

        // Tapping an outside-the-flow device row in NotLinkedStrip opens its tile settings sheet.
        rule.node(DeviceMapTags.outsideTile(DeviceId.Computer("win"))).performClick()
        rule.node(DevicesTags.TILE_SHEET).assertExists()
    }

    @Test
    fun pendingComputerPairSheetAppliesLinkChange() {
        val paired = listOf(
            PairedComputerInfo("c1", "d1", "mac", "MacBook Pro", "darwin", connected = true),
            PairedComputerInfo("cFresh", "dFresh", nodeId = null, "Fresh Mac", "darwin", connected = true),
        )
        val macNode = MeshNode(nodeId = "mac", isSelf = true, online = true, record = record("MacBook Pro"))
        val graph = DeviceGraph.merge(
            phone,
            paired,
            mapOf("c1" to MeshNodeListResponse("01a27146-0001-7000-8000-000000000001", listOf(macNode))),
            emptyList(),
        )
        var requested: Triple<String, String, LinkWant>? = null
        rule.setHappyContent {
            AgentDevicesScreen(
                snapshot = DeviceMapSnapshot(
                    loadState = DevicesLoadState.Ready(listOf(macNode)),
                    graph = graph,
                ),
                initialPairSheet = DeviceId.PendingComputer("cFresh") to DeviceId.Computer("mac"),
                onRequestChange = { a, b, want -> requested = Triple(a, b, want) },
            )
        }

        rule.node(DevicesTags.PAIR_SHEET).assertExists()
        rule.node(DevicesTags.PAIR_OPT_BOTH).performClick()
        rule.node(DevicesTags.PAIR_APPLY).assertIsEnabled().performClick()
        assertEquals(Triple("pending:cFresh", "mac", LinkWant.Both), requested)
    }
}
