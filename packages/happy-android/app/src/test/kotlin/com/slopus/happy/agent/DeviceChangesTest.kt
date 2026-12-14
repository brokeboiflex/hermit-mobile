package com.slopus.happy.agent

import com.slopus.happy.connection.AgentConnectionException
import com.slopus.happy.connection.RequestCategory
import com.slopus.happy.connection.Transport
import com.slopus.happy.connection.TransportResponse
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

class DeviceChangesTest {
    private class FakeAgentTransport(
        var nodeId: String?,
        private val name: String,
        var online: Boolean = true,
        var acceptFailure: Pair<Int, String>? = null,
        var peers: MutableSet<String> = mutableSetOf(),
        var mintNodeIdOnPair: String? = null,
        var putLinksResponse: String? = null,
        var daemonPendingJson: String = "",
        var blockAcceptUntilCancelled: CompletableDeferred<Unit>? = null,
    ) : Transport {
        val calls = mutableListOf<Pair<String, String>>()
        val cancelledInvitations = mutableListOf<String>()
        val putLinksBodies = mutableListOf<String>()
        var lastPhoneReport: String? = null
        var lastAcceptTimeout: Long? = null
        var revokedDeviceId: String? = null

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
        ): TransportResponse {
            if (!online) throw AgentConnectionException(AgentConnectionException.Reason.Unavailable)
            calls += method to path
            return when {
                method == "GET" && path == "/v0/mesh/nodes" -> {
                    val peerJson = peers.joinToString(",") { p ->
                        """{"nodeId":"$p","self":false,"online":true,"wakeable":false,"source":"pairing","removable":true,"peerControlsThis":true}"""
                    }
                    val nodeIdJson = nodeId?.let { """"$it"""" } ?: "null"
                    val linksJson = if (daemonPendingJson.isNotEmpty()) {
                        ""","links":{"peers":[],"phones":[],"pending":[$daemonPendingJson]}"""
                    } else ""
                    val all = buildString {
                        append("""{"nodeId":$nodeIdJson,"self":true,"online":true,"wakeable":false,"record":{"name":"$name","platform":"darwin","arch":"arm64","hostname":"${nodeId ?: "fresh"}.local","version":"1.0","cpu":{"model":"M3","cores":8},"memoryBytes":16000000000,"gpus":[],"services":{},"interfaces":[],"tailscale":[]$linksJson}}""")
                        if (peerJson.isNotEmpty()) append(",$peerJson")
                    }
                    TransportResponse(200, body = """{"version":"01a27146-0001-7000-8000-000000000001","nodes":[$all]}""".toByteArray())
                }
                method == "POST" && path == "/v0/mesh/pairing/invitations" -> {
                    if (nodeId == null && mintNodeIdOnPair != null) nodeId = mintNodeIdOnPair
                    val id = nodeId ?: "fresh"
                    TransportResponse(
                        200,
                        body = """{"invitation":{"invitationId":"inv-$id-0000000000000","nodeId":"$id","name":"$name","createdAt":1,"expiresAt":9999999,"addresses":["192.168.1.5:8080"],"loopbackOnly":false},"code":"SECRET-$id"}""".toByteArray(),
                    )
                }
                method == "DELETE" && path.startsWith("/v0/mesh/pairing/invitations/") -> {
                    val id = path.substringAfterLast("/")
                    cancelledInvitations += id
                    TransportResponse(200, body = """{"invitationId":"$id","cancelled":true}""".toByteArray())
                }
                method == "POST" && path == "/v0/mesh/pairing/accept" -> {
                    lastAcceptTimeout = timeoutMillis
                    blockAcceptUntilCancelled?.let { gate ->
                        gate.complete(Unit)
                        CompletableDeferred<Unit>().await()
                    }
                    if (nodeId == null && mintNodeIdOnPair != null) nodeId = mintNodeIdOnPair
                    val fail = acceptFailure
                    if (fail != null) {
                        TransportResponse(fail.first, body = """{"code":"${fail.second}","reason":"${fail.second}","error":"raw"}""".toByteArray())
                    } else {
                        val inviter = body?.decodeToString()?.substringAfter("SECRET-")?.substringBefore("\"") ?: "peer"
                        peers += inviter
                        TransportResponse(200, body = """{"nodeId":"$inviter","name":"$inviter","address":"192.168.1.5:8080","online":true}""".toByteArray())
                    }
                }
                method == "PUT" && path == "/v0/mesh/links" -> {
                    val text = body?.decodeToString().orEmpty()
                    putLinksBodies += text
                    if (text.contains(""""want":"none"""")) {
                        peers.clear()
                    }
                    daemonPendingJson = ""
                    val resp = putLinksResponse ?: """{"a":"done","b":"done","failed":null}"""
                    TransportResponse(200, body = resp.toByteArray())
                }
                method == "PUT" && path == "/v0/mesh/phone" -> {
                    lastPhoneReport = body?.decodeToString()
                    TransportResponse(200, body = """{"deviceId":"dev-$nodeId","phoneId":"p-test","name":"Pixel","platform":"android","computers":[]}""".toByteArray())
                }
                method == "DELETE" && path.startsWith("/v0/mobile-connector/devices/") -> {
                    revokedDeviceId = path.substringAfterLast("/")
                    TransportResponse(200, body = """{"revoked":true}""".toByteArray())
                }
                else -> TransportResponse(404)
            }
        }

        override suspend fun close() {}
    }

    private class FakeHost(
        private val transports: MutableMap<String, FakeAgentTransport>,
        private val pairedList: MutableList<PairedComputerInfo>,
    ) : DeviceChangesHost {
        val removed = mutableListOf<String>()
        val discoveredIdentities = mutableMapOf<String, String>()
        val failedReports = mutableListOf<String>()
        override suspend fun thisPhone() = ThisPhoneInfo("p-test", "Pixel 9", "android")
        override suspend fun pairedComputers() = pairedList.toList()
        override suspend fun client(connectionId: String) = transports[connectionId]?.let { AgentClient(it, "tok-$connectionId") }
        override suspend fun markRemovedLocally(connectionId: String) {
            removed += connectionId
            pairedList.removeAll { it.connectionId == connectionId }
            transports.remove(connectionId)
        }
        override suspend fun updateKnownIdentity(connectionId: String, nodeId: String, platform: String?) {
            discoveredIdentities[connectionId] = nodeId
            val idx = pairedList.indexOfFirst { it.connectionId == connectionId }
            if (idx >= 0) pairedList[idx] = pairedList[idx].copy(nodeId = nodeId, platform = platform ?: pairedList[idx].platform)
        }
        override suspend fun onReportFailed(connectionId: String) {
            failedReports += connectionId
        }
    }

    @Test
    fun pairsTwoComputersUsingOwnCredentialsWithSixtySecondDeadline() = runTest {
        val tA = FakeAgentTransport("alpha", "Alpha")
        val tB = FakeAgentTransport("beta", "Beta")
        val host = FakeHost(
            mutableMapOf("cA" to tA, "cB" to tB),
            mutableListOf(
                PairedComputerInfo("cA", "dA", "alpha", "Alpha", "darwin", connected = true),
                PairedComputerInfo("cB", "dB", "beta", "Beta", "darwin", connected = true),
            ),
        )
        val changes = DeviceChanges(host)
        val remaining = changes.request("alpha", "beta", LinkWant.Both)

        assertNull(remaining)
        assertTrue(changes.pending.value.isEmpty())
        assertEquals(60_000L, tB.lastAcceptTimeout)
        assertTrue(tA.calls.any { it == ("POST" to "/v0/mesh/pairing/invitations") })
        assertTrue(tB.calls.any { it == ("POST" to "/v0/mesh/pairing/accept") })
    }

    @Test
    fun reversesDirectionAndCancelsFirstInvitationWhenUnreachable() = runTest {
        val tA = FakeAgentTransport("alpha", "Alpha")
        val tB = FakeAgentTransport("beta", "Beta", acceptFailure = 502 to "unreachable")
        val host = FakeHost(
            mutableMapOf("cA" to tA, "cB" to tB),
            mutableListOf(
                PairedComputerInfo("cA", "dA", "alpha", "Alpha", "darwin", connected = true),
                PairedComputerInfo("cB", "dB", "beta", "Beta", "darwin", connected = true),
            ),
        )
        val changes = DeviceChanges(host)
        val remaining = changes.request("alpha", "beta", LinkWant.AControlsB)

        assertNull(remaining)
        assertEquals(1, tA.cancelledInvitations.size)
        assertTrue(tB.calls.any { it == ("POST" to "/v0/mesh/pairing/invitations") })
        assertTrue(tA.calls.any { it == ("POST" to "/v0/mesh/pairing/accept") })
    }

    @Test
    fun cancelsInvitationAndRecordsFailureWhenBothDirectionsRefused() = runTest {
        val tA = FakeAgentTransport("alpha", "Alpha", acceptFailure = 403 to "refused")
        val tB = FakeAgentTransport("beta", "Beta", acceptFailure = 403 to "refused")
        val host = FakeHost(
            mutableMapOf("cA" to tA, "cB" to tB),
            mutableListOf(
                PairedComputerInfo("cA", "dA", "alpha", "Alpha", "darwin", connected = true),
                PairedComputerInfo("cB", "dB", "beta", "Beta", "darwin", connected = true),
            ),
        )
        val changes = DeviceChanges(host)
        val remaining = changes.request("alpha", "beta", LinkWant.Both)

        assertEquals("refused", remaining?.failure?.reason)
        assertEquals(1, tA.cancelledInvitations.size)
    }

    @Test
    fun pendingChangeSurvivesStorageReloadAndFinishesAfterAgentRestarts() = runTest {
        val tmp = File.createTempFile("device-changes-test", ".json")
        tmp.delete()
        try {
            val tA = FakeAgentTransport("alpha", "Alpha", online = true)
            val tB = FakeAgentTransport("beta", "Beta", online = false)
            val host = FakeHost(
                mutableMapOf("cA" to tA, "cB" to tB),
                mutableListOf(
                    PairedComputerInfo("cA", "dA", "alpha", "Alpha", "darwin", connected = true),
                    PairedComputerInfo("cB", "dB", "beta", "Beta", "darwin", connected = false),
                ),
            )
            val first = DeviceChanges(host, storageFile = tmp)
            val pending = first.request("alpha", "beta", LinkWant.Both)
            assertEquals(listOf("beta"), pending?.waitingFor)
            assertNull(pending?.failure)

            // Simulate app restart & beta coming back online
            val reloaded = DeviceChanges(host, storageFile = tmp)
            tB.online = true
            reloaded.connectionChanged()
            assertTrue("Expected outbox drained after beta came back online", reloaded.pending.value.isEmpty())
            assertTrue(tB.calls.any { it == ("POST" to "/v0/mesh/pairing/accept") })
        } finally {
            tmp.delete()
        }
    }

    @Test
    fun unlinkingAndSelfRevokeWorkAndRefreshPhoneReports() = runTest {
        val tA = FakeAgentTransport("alpha", "Alpha", peers = mutableSetOf("beta"))
        val tB = FakeAgentTransport("beta", "Beta", peers = mutableSetOf("alpha"))
        val host = FakeHost(
            mutableMapOf("cA" to tA, "cB" to tB),
            mutableListOf(
                PairedComputerInfo("cA", "dA", "alpha", "Alpha", "darwin", connected = true),
                PairedComputerInfo("cB", "dB", "beta", "Beta", "darwin", connected = true),
            ),
        )
        val changes = DeviceChanges(host)
        assertNull(changes.request("alpha", "beta", LinkWant.None))
        assertTrue(tA.peers.isEmpty())

        changes.revokeSelf("cB")
        assertEquals("dB", tB.revokedDeviceId)
        assertEquals(listOf("cB"), host.removed)
        // Alpha receives an updated phone report no longer listing beta
        assertTrue(tA.lastPhoneReport!!.contains("alpha"))
        assertTrue(!tA.lastPhoneReport!!.contains("beta"))
    }

    @Test
    fun linksBrandNewComputerWithNullNodeIdAndMintsIdentity() = runTest {
        val tFresh = FakeAgentTransport(nodeId = null, name = "Fresh Mac", mintNodeIdOnPair = "fresh-minted")
        val tAlpha = FakeAgentTransport(nodeId = "alpha", name = "Alpha")
        val host = FakeHost(
            mutableMapOf("cFresh" to tFresh, "cAlpha" to tAlpha),
            mutableListOf(
                PairedComputerInfo("cFresh", "dFresh", nodeId = null, "Fresh Mac", "darwin", connected = true),
                PairedComputerInfo("cAlpha", "dAlpha", nodeId = "alpha", "Alpha", "darwin", connected = true),
            ),
        )
        val changes = DeviceChanges(host)
        changes.linkWithOtherComputers("pending:cFresh", listOf("alpha"))

        assertTrue("Expected outbox cleared after fresh pairing", changes.pending.value.isEmpty())
        assertEquals("fresh-minted", host.discoveredIdentities["cFresh"])
        assertTrue("Alpha should receive phone report containing newly minted nodeId", tAlpha.lastPhoneReport!!.contains("fresh-minted"))
    }

    @Test
    fun offlineDirectlyPairedEndWaitsInsteadOfOutOfReachOnDirectionAndUnlink() = runTest {
        val tA = FakeAgentTransport(
            nodeId = "alpha",
            name = "Alpha",
            online = true,
            peers = mutableSetOf("beta"),
            putLinksResponse = """{"a":"done","b":"outOfReach","failed":null}""",
        )
        val tB = FakeAgentTransport(
            nodeId = "beta",
            name = "Beta",
            online = false,
            peers = mutableSetOf("alpha"),
        )
        val host = FakeHost(
            mutableMapOf("cA" to tA, "cB" to tB),
            mutableListOf(
                PairedComputerInfo("cA", "dA", "alpha", "Alpha", "darwin", connected = true),
                PairedComputerInfo("cB", "dB", "beta", "Beta", "darwin", connected = false),
            ),
        )
        val changes = DeviceChanges(host)

        // Direction change while paired end Beta is offline must wait, never fail with out_of_reach.
        val pendingDir = changes.request("alpha", "beta", LinkWant.BControlsA)
        assertNull("Offline paired end must not fail permanently with out_of_reach", pendingDir?.failure)
        assertEquals(listOf("beta"), pendingDir?.waitingFor)

        // Once Beta comes back online, connectionChanged() drains and completes the change.
        tB.online = true
        tB.putLinksResponse = """{"a":"done","b":"done","failed":null}"""
        changes.connectionChanged()
        assertTrue("Expected direction change to complete once Beta returned", changes.pending.value.isEmpty())

        // Unlink while paired end Beta is offline must also wait, never fail with out_of_reach.
        tB.online = false
        val pendingUnlink = changes.request("alpha", "beta", LinkWant.None)
        assertNull("Offline paired end unlink must not fail with out_of_reach", pendingUnlink?.failure)
        assertEquals(listOf("beta"), pendingUnlink?.waitingFor)

        tB.online = true
        changes.connectionChanged()
        assertTrue("Expected unlink to complete once Beta returned", changes.pending.value.isEmpty())
    }

    @Test
    fun cancelClearsDaemonHeldPendingChangeViaPutLinks() = runTest {
        val tA = FakeAgentTransport(
            nodeId = "alpha",
            name = "Alpha",
            peers = mutableSetOf("beta"),
            daemonPendingJson = """{"a":"alpha","b":"beta","want":"both","waitingFor":["beta"]}""",
        )
        val host = FakeHost(
            mutableMapOf("cA" to tA),
            mutableListOf(PairedComputerInfo("cA", "dA", "alpha", "Alpha", "darwin", connected = true)),
        )
        val changes = DeviceChanges(host)
        changes.cancel("alpha", "beta", current = LinkWant.AControlsB)

        assertTrue(
            "Expected PUT /v0/mesh/links restoring current state to clear daemon-held pending",
            tA.putLinksBodies.any { it.contains(""""want":"aControlsB"""") },
        )
        assertEquals("", tA.daemonPendingJson)
    }

    @Test
    fun cancellingMidPairingStillCancelsOpenInvitation() = runTest {
        val acceptStarted = CompletableDeferred<Unit>()
        val tA = FakeAgentTransport("alpha", "Alpha")
        val tB = FakeAgentTransport("beta", "Beta", blockAcceptUntilCancelled = acceptStarted)
        val host = FakeHost(
            mutableMapOf("cA" to tA, "cB" to tB),
            mutableListOf(
                PairedComputerInfo("cA", "dA", "alpha", "Alpha", "darwin", connected = true),
                PairedComputerInfo("cB", "dB", "beta", "Beta", "darwin", connected = true),
            ),
        )
        val changes = DeviceChanges(host)
        val job = launch { changes.request("alpha", "beta", LinkWant.Both) }
        acceptStarted.await()
        job.cancel()
        job.join()

        assertEquals(1, tA.cancelledInvitations.size)
        assertFalse(tA.cancelledInvitations.isEmpty())
    }
}
