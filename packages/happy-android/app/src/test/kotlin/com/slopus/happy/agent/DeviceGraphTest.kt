package com.slopus.happy.agent

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class DeviceGraphTest {
    private val phone = ThisPhoneInfo("p-me", "Pixel 9", "android")

    private fun record(
        name: String,
        platform: String = "darwin",
        peers: List<MeshLinksPeer> = emptyList(),
        phones: List<MeshLinksPhone> = emptyList(),
        pending: List<MeshLinksPending> = emptyList(),
    ) = MeshNodeRecord(
        name = name,
        platform = platform,
        arch = "arm64",
        hostname = "$name.local",
        version = "1.0.0",
        cpu = MeshCpu("M3", 8),
        memoryBytes = 16L * 1024 * 1024 * 1024,
        links = MeshLinks(peers = peers, phones = phones, pending = pending),
    )

    @Test
    fun foldsDuplicateConnectionsToSameInstallationAndResolvesThisPhone() {
        val paired = listOf(
            PairedComputerInfo("conn-old", "dev-old", "macbook", "MacBook", "darwin", connected = false, addedAt = 10L),
            PairedComputerInfo("conn-new", "dev-new", "macbook", "MacBook", "darwin", connected = true, addedAt = 20L),
        )
        val report = MeshNodeListResponse(
            version = "01a27146-0003-7000-8000-000000000003",
            nodes = listOf(
                MeshNode(
                    nodeId = "macbook",
                    isSelf = true,
                    online = true,
                    record = record(
                        name = "MacBook Pro",
                        phones = listOf(
                            MeshLinksPhone("dev-old", null, "Pixel 9", "android"),
                            MeshLinksPhone("dev-new", "p-me", "Pixel 9", "android"),
                        ),
                    ),
                ),
            ),
        )

        val graph = DeviceGraph.merge(
            thisPhone = phone,
            paired = paired,
            reports = mapOf("conn-new" to report),
            localPending = emptyList(),
        )

        assertEquals(2, graph.devices.size)
        val mac = graph.computer("macbook")!!
        assertEquals("conn-new", mac.pairedConnectionId)
        assertTrue(mac.online)
        assertEquals(1, graph.arrows.size)
        assertTrue(graph.isPhoneLinked(DeviceId.Phone("p-me"), DeviceId.Computer("macbook")))
    }

    @Test
    fun mergesTwoHopAndOutsideFlowStrip() {
        val paired = listOf(
            PairedComputerInfo("c1", "d1", "macbook", "MacBook", "darwin", connected = true),
        )
        val report = MeshNodeListResponse(
            version = "01a27146-0004-7000-8000-000000000004",
            nodes = listOf(
                MeshNode(
                    nodeId = "macbook",
                    isSelf = true,
                    online = true,
                    record = record(
                        name = "MacBook",
                        peers = listOf(MeshLinksPeer("mini", "Mac mini", "darwin", peerControlsThis = true)),
                        phones = listOf(
                            MeshLinksPhone(
                                deviceId = "d-other",
                                phoneId = "p-other",
                                name = "Work iPhone",
                                platform = "ios",
                                computers = listOf(
                                    MeshLinksPhoneComputer("unlinked-box", "d-u", "Linux Box", "linux"),
                                ),
                            ),
                        ),
                    ),
                ),
                MeshNode(
                    nodeId = "mini",
                    isSelf = false,
                    online = true,
                    source = "pairing",
                    removable = true,
                    peerControlsThis = true,
                    record = record(
                        name = "Mac mini",
                        peers = listOf(MeshLinksPeer("macbook", "MacBook", "darwin", peerControlsThis = true)),
                    ),
                ),
            ),
        )

        val graph = DeviceGraph.merge(phone, paired, mapOf("c1" to report), emptyList())
        assertTrue(graph.computer("macbook")!!.inFlow)
        assertTrue(graph.computer("mini")!!.inFlow)
        // Linux Box is only known via Work iPhone's report and not linked to any in-flow computer.
        val outside = graph.computer("unlinked-box")
        assertNotNull(outside)
        assertFalse(outside!!.inFlow)
        assertTrue(graph.outsideFlow.any { it.id == DeviceId.Computer("unlinked-box") })
        // Mac mini is in reach because MacBook (directly paired) controls Mac mini.
        assertTrue(graph.computer("mini")!!.inReach)
    }

    @Test
    fun changePlansCoverNowWaitsOutOfReachConfiguredAndRevokeSelf() {
        val paired = listOf(
            PairedComputerInfo("c1", "d1", "macbook", "MacBook", "darwin", connected = true),
            PairedComputerInfo("c2", "d2", "mini", "Mac mini", "darwin", connected = false),
        )
        val reportMac = MeshNodeListResponse(
            version = "01a27146-0002-7000-8000-000000000002",
            nodes = listOf(
                MeshNode(nodeId = "macbook", isSelf = true, online = true, record = record("MacBook")),
                MeshNode(nodeId = "mini", isSelf = false, online = false, source = "config", removable = false, peerControlsThis = true, record = record("Mac mini")),
            ),
        )
        val graph = DeviceGraph.merge(phone, paired, mapOf("c1" to reportMac), emptyList())

        // Configured link cannot be removed
        assertEquals(
            PairChangePlan.ConfiguredInFile,
            graph.changePlan(DeviceId.Computer("macbook"), DeviceId.Computer("mini"), LinkWant.None),
        )
        // Changing direction when mini is offline waits for Mac mini
        val plan = graph.changePlan(DeviceId.Computer("macbook"), DeviceId.Computer("mini"), LinkWant.Both)
        assertTrue("Expected Waits for Mac mini, got $plan", plan is PairChangePlan.Waits && plan.computerNames.contains("Mac mini"))

        // Removing phone arrow from online MacBook -> RevokesSelf(online = true)
        assertEquals(
            PairChangePlan.RevokesSelf(online = true, computerName = "MacBook"),
            graph.changePlan(DeviceId.Phone("p-me"), DeviceId.Computer("macbook"), LinkWant.None),
        )
        // Removing phone arrow from offline Mac mini -> RevokesSelf(online = false)
        assertEquals(
            PairChangePlan.RevokesSelf(online = false, computerName = "Mac mini"),
            graph.changePlan(DeviceId.Phone("p-me"), DeviceId.Computer("mini"), LinkWant.None),
        )
    }

    @Test
    fun addsComputerControlArrowTriggersTrustNoteOnlyWhenAddingControl() {
        val paired = listOf(
            PairedComputerInfo("c1", "d1", "a", "Alpha", "darwin", connected = true),
            PairedComputerInfo("c2", "d2", "b", "Beta", "linux", connected = true),
        )
        val graph = DeviceGraph.merge(phone, paired, emptyMap(), emptyList())
        assertTrue(graph.addsComputerControlArrow(DeviceId.Computer("a"), DeviceId.Computer("b"), LinkWant.Both))
        assertTrue(graph.addsComputerControlArrow(DeviceId.Computer("a"), DeviceId.Computer("b"), LinkWant.AControlsB))
        assertFalse(graph.addsComputerControlArrow(DeviceId.Computer("a"), DeviceId.Computer("b"), LinkWant.None))
        assertFalse(graph.addsComputerControlArrow(DeviceId.Phone("p-me"), DeviceId.Computer("a"), LinkWant.AControlsB))
    }

    @Test
    fun preservesFirstSeenOrderingSoExistingTilesNeverJump() {
        val paired = listOf(
            PairedComputerInfo("c1", "d1", "z-box", "Z Box", "linux", connected = true),
            PairedComputerInfo("c2", "d2", "a-box", "A Box", "darwin", connected = true),
        )
        val seen = listOf(DeviceId.Computer("z-box"), DeviceId.Phone("p-me"))
        val graph = DeviceGraph.merge(phone, paired, emptyMap(), emptyList(), seenOrder = seen)
        assertEquals(
            listOf(DeviceId.Computer("z-box"), DeviceId.Phone("p-me"), DeviceId.Computer("a-box")),
            graph.devices.map { it.id },
        )
    }

    @Test
    fun pendingComputerChangePlanAndOutboxNormalization() {
        val paired = listOf(
            PairedComputerInfo("c1", "d1", "mac", "MacBook", "darwin", connected = true),
            PairedComputerInfo("cFresh", "dFresh", nodeId = null, "Fresh Mac", "darwin", connected = true),
        )
        val pendingChange = PendingDeviceChange.canonical("pending:cFresh", "mac", LinkWant.Both, waitingFor = listOf("pending:cFresh"))
        val graph = DeviceGraph.merge(phone, paired, emptyMap(), localPending = listOf(pendingChange))

        // PendingComputer is in flow and does not fabricate a duplicate DeviceId.Computer("pending:cFresh").
        assertEquals(1, graph.devices.count { it.name == "Fresh Mac" || it.id.stableKey.contains("cFresh") })
        val freshId = DeviceId.PendingComputer("cFresh")
        assertTrue(graph.device(freshId)?.inReach == true)
        assertEquals(
            PairChangePlan.Now,
            graph.changePlan(freshId, DeviceId.Computer("mac"), LinkWant.Both),
        )
        assertTrue(graph.addsComputerControlArrow(freshId, DeviceId.Computer("mac"), LinkWant.Both))

        // Once the fresh daemon mints its nodeId, pending:cFresh normalizes onto the real nodeId.
        val mintedPaired = listOf(
            PairedComputerInfo("c1", "d1", "mac", "MacBook", "darwin", connected = true),
            PairedComputerInfo("cFresh", "dFresh", nodeId = "fresh-real", "Fresh Mac", "darwin", connected = true),
        )
        val mintedGraph = DeviceGraph.merge(phone, mintedPaired, emptyMap(), localPending = listOf(pendingChange))
        assertEquals(DevicePair("fresh-real", "mac"), mintedGraph.pending.single().pair)
        assertEquals(listOf("fresh-real"), mintedGraph.pending.single().waitingFor)
    }

    @Test
    fun staleReportFromOfflineComputerDoesNotOverrideLiveReporter() {
        val paired = listOf(
            PairedComputerInfo("cA", "dA", "alpha", "Alpha", "darwin", connected = true),
            PairedComputerInfo("cB", "dB", "beta", "Beta", "darwin", connected = false),
            PairedComputerInfo("cC", "dC", "gamma", "Gamma", "linux", connected = false),
        )
        val reportA = MeshNodeListResponse(
            version = "01a27146-0002-7000-8000-000000000002",
            nodes = listOf(
                MeshNode("alpha", isSelf = true, online = true, record = record("Alpha")),
                MeshNode("beta", isSelf = false, online = false, record = record("Beta"), peerControlsThis = true),
            ),
        )
        // Stale cached reports from offline Beta (claiming self online) and offline Gamma (claiming Beta online).
        val staleReportB = MeshNodeListResponse(
            version = "01a27146-0001-7000-8000-000000000001",
            nodes = listOf(MeshNode("beta", isSelf = true, online = true, record = record("Beta"))),
        )
        val staleReportC = MeshNodeListResponse(
            version = "01a27146-0001-7000-8000-000000000001",
            nodes = listOf(
                MeshNode("gamma", isSelf = true, online = true, record = record("Gamma")),
                MeshNode("beta", isSelf = false, online = true, record = record("Beta"), peerControlsThis = true),
            ),
        )

        val graph = DeviceGraph.merge(
            phone,
            paired,
            mapOf("cA" to reportA, "cB" to staleReportB, "cC" to staleReportC),
            emptyList(),
        )
        assertTrue(graph.computer("alpha")?.online == true)
        assertFalse("Offline Beta's stale self report and offline Gamma's stale peer report must not override live Alpha", graph.computer("beta")?.online == true)
        assertFalse(graph.computer("gamma")?.online == true)
        assertEquals(PairChangePlan.RevokesSelf(online = false, computerName = "Beta"), graph.changePlan(DeviceId.Phone("p-me"), DeviceId.Computer("beta"), LinkWant.None))

        // When Beta is reachable via mesh reads (even if not the open account), it shows online and self-revoke is enabled.
        val pairedOnline = paired.map { if (it.connectionId == "cB") it.copy(connected = true) else it }
        val reportAOnline = reportA.copy(nodes = reportA.nodes.map { if (it.nodeId == "beta") it.copy(online = true) else it })
        val onlineGraph = DeviceGraph.merge(phone, pairedOnline, mapOf("cA" to reportAOnline, "cB" to staleReportB), emptyList())
        assertTrue(onlineGraph.computer("beta")?.online == true)
        assertEquals(PairChangePlan.RevokesSelf(online = true, computerName = "Beta"), onlineGraph.changePlan(DeviceId.Phone("p-me"), DeviceId.Computer("beta"), LinkWant.None))
    }
}
