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
}
