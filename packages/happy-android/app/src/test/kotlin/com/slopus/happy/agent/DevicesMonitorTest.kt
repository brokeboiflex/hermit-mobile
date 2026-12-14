package com.slopus.happy.agent

import com.slopus.happy.connection.AgentConnectionException
import com.slopus.happy.connection.RequestCategory
import com.slopus.happy.connection.Transport
import com.slopus.happy.connection.TransportResponse
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

class DevicesMonitorTest {
    private class ScriptedTransport(
        private val nodeId: String,
        private val name: String,
    ) : Transport {
        override suspend fun request(
            method: String,
            path: String,
            credential: String,
            body: ByteArray?,
            headers: Map<String, String>,
            category: RequestCategory,
        ): TransportResponse = request(method, path, credential, body, headers, category, null)

        override suspend fun request(
            method: String,
            path: String,
            credential: String,
            body: ByteArray?,
            headers: Map<String, String>,
            category: RequestCategory,
            timeoutMillis: Long?,
        ): TransportResponse = when {
            method == "GET" && path == "/v0/health" -> TransportResponse(
                200,
                body = """{"ok":true,"capabilities":{"mesh":true,"meshPairing":true}}""".toByteArray(),
            )
            method == "GET" && path == "/v0/mesh/nodes" -> {
                val bodyJson = """{"version":"01a27146-0001-7000-8000-000000000001","nodes":[{"nodeId":"$nodeId","self":true,"online":true,"wakeable":false,"record":{"name":"$name","platform":"darwin","arch":"arm64","hostname":"$nodeId.local","version":"1.0","cpu":{"model":"M3","cores":8},"memoryBytes":16000000000,"gpus":[],"services":{},"interfaces":[],"tailscale":[]}}]}"""
                TransportResponse(200, body = bodyJson.toByteArray())
            }
            else -> TransportResponse(200, body = "{}".toByteArray())
        }

        override suspend fun close() {}
    }

    @Test
    fun meshUpdatedOnlinePeerTriggersConnectionChangedAndDrainsOutbox() = runBlocking {
        val alphaReturnOutOfReach = AtomicBoolean(true)
        val betaOnline = AtomicBoolean(false)
        val peerOnlineOnAlpha = AtomicBoolean(false)
        val versionCounter = AtomicInteger(1)

        val tA = object : Transport {
            override suspend fun request(
                method: String,
                path: String,
                credential: String,
                body: ByteArray?,
                headers: Map<String, String>,
                category: RequestCategory,
            ) = request(method, path, credential, body, headers, category, null)

            override suspend fun request(
                method: String,
                path: String,
                credential: String,
                body: ByteArray?,
                headers: Map<String, String>,
                category: RequestCategory,
                timeoutMillis: Long?,
            ): TransportResponse = when {
                method == "GET" && path == "/v0/health" -> TransportResponse(
                    200,
                    body = """{"ok":true,"capabilities":{"mesh":true,"meshPairing":true}}""".toByteArray(),
                )
                method == "GET" && path == "/v0/mesh/nodes" -> {
                    val v = "01a27146-000${versionCounter.get()}-7000-8000-00000000000${versionCounter.get()}"
                    val json = """{"version":"$v","nodes":[{"nodeId":"alpha","self":true,"online":true,"wakeable":false,"record":{"name":"Alpha","platform":"darwin","arch":"arm64","hostname":"alpha.local","version":"1.0","cpu":{"model":"M3","cores":8},"memoryBytes":16000000000,"gpus":[],"services":{},"interfaces":[],"tailscale":[]}},{"nodeId":"beta","self":false,"online":${peerOnlineOnAlpha.get()},"wakeable":false,"source":"pairing","removable":true,"peerControlsThis":true}]}"""
                    TransportResponse(200, body = json.toByteArray())
                }
                method == "PUT" && path == "/v0/mesh/links" -> {
                    val bStatus = if (alphaReturnOutOfReach.get()) "outOfReach" else "done"
                    TransportResponse(200, body = """{"a":"done","b":"$bStatus","failed":null}""".toByteArray())
                }
                else -> TransportResponse(200, body = "{}".toByteArray())
            }

            override suspend fun close() {}
        }
        val tB = object : Transport {
            override suspend fun request(
                method: String,
                path: String,
                credential: String,
                body: ByteArray?,
                headers: Map<String, String>,
                category: RequestCategory,
            ) = request(method, path, credential, body, headers, category, null)

            override suspend fun request(
                method: String,
                path: String,
                credential: String,
                body: ByteArray?,
                headers: Map<String, String>,
                category: RequestCategory,
                timeoutMillis: Long?,
            ): TransportResponse {
                if (!betaOnline.get()) throw AgentConnectionException(AgentConnectionException.Reason.Unavailable)
                return when {
                    method == "GET" && path == "/v0/mesh/nodes" -> TransportResponse(
                        200,
                        body = """{"version":"01a27146-0001-7000-8000-000000000001","nodes":[{"nodeId":"beta","self":true,"online":true,"wakeable":false,"record":{"name":"Beta","platform":"darwin","arch":"arm64","hostname":"beta.local","version":"1.0","cpu":{"model":"M3","cores":8},"memoryBytes":16000000000,"gpus":[],"services":{},"interfaces":[],"tailscale":[]}}]}""".toByteArray(),
                    )
                    method == "PUT" && path == "/v0/mesh/links" -> TransportResponse(
                        200,
                        body = """{"a":"done","b":"done","failed":null}""".toByteArray(),
                    )
                    else -> TransportResponse(200, body = "{}".toByteArray())
                }
            }

            override suspend fun close() {}
        }

        val reports = MeshReportsStore()
        val host = object : DeviceChangesHost {
            override suspend fun thisPhone() = ThisPhoneInfo("p-test", "Pixel 9", "android")
            override suspend fun pairedComputers() = listOf(
                PairedComputerInfo("cA", "dA", "alpha", "Alpha", "darwin", connected = true),
                PairedComputerInfo("cB", "dB", "beta", "Beta", "darwin", connected = reports.isReachable("cB") ?: false),
            )
            override suspend fun client(connectionId: String) =
                if (connectionId == "cA") AgentClient(tA, "tok-a") else AgentClient(tB, "tok-b")
            override suspend fun markRemovedLocally(connectionId: String) {}
            override suspend fun onReportReceived(connectionId: String, report: MeshNodeListResponse) {
                reports.record(connectionId, report)
            }
            override suspend fun onReportFailed(connectionId: String) {
                reports.markUnreachable(connectionId)
            }
        }
        val changes = DeviceChanges(host)
        val events = MutableSharedFlow<AgentEvent>(extraBufferCapacity = 8)
        val parentScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
        val monitor = DeviceMapMonitor(
            activeConnectionId = "cA",
            client = AgentClient(tA, "tok-a"),
            events = events,
            host = host,
            changes = changes,
            reportsStore = reports,
            fallbackPhone = ThisPhoneInfo("p-test", "Pixel 9", "android"),
            parentScope = parentScope,
        )
        try {
            repeat(50) {
                if (monitor.snapshot.value.loadState is DevicesLoadState.Ready) return@repeat
                delay(20)
            }
            val queued = changes.request("alpha", "beta", LinkWant.BControlsA)
            assertEquals(listOf("beta"), queued?.waitingFor)
            assertEquals(false, reports.isReachable("cB"))

            // Beta comes back online and Alpha emits `mesh.updated` while the app stays in the foreground.
            betaOnline.set(true)
            peerOnlineOnAlpha.set(true)
            alphaReturnOutOfReach.set(false)
            versionCounter.incrementAndGet()
            events.emit(AgentEvent(cursor = "1", type = MeshWire.EVENT_MESH_UPDATED, data = kotlinx.serialization.json.JsonObject(emptyMap())))

            repeat(80) {
                if (changes.pending.value.isEmpty()) return@repeat
                delay(25)
            }
            assertTrue("Expected mesh.updated peer-online event to drain waiting outbox", changes.pending.value.isEmpty())
            assertEquals(true, reports.isReachable("cB"))
        } finally {
            monitor.close()
            parentScope.cancel()
        }
    }

    @Test
    fun monitorScopeCancelsWithParentAndSerializesRebuildGraph() = runBlocking {
        val concurrentRebuilds = AtomicInteger(0)
        val maxConcurrency = AtomicInteger(0)
        val reports = MeshReportsStore()
        val host = object : DeviceChangesHost {
            override suspend fun thisPhone(): ThisPhoneInfo {
                val active = concurrentRebuilds.incrementAndGet()
                maxConcurrency.accumulateAndGet(active, ::maxOf)
                delay(15)
                concurrentRebuilds.decrementAndGet()
                return ThisPhoneInfo("p-test", "Pixel 9", "android")
            }
            override suspend fun pairedComputers(): List<PairedComputerInfo> =
                listOf(PairedComputerInfo("cA", "dA", "alpha", "Alpha", "darwin", connected = true))
            override suspend fun client(connectionId: String): AgentClient? = null
            override suspend fun markRemovedLocally(connectionId: String) {}
        }
        val tA = ScriptedTransport("alpha", "Alpha")
        val parentScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
        val monitor = DeviceMapMonitor(
            activeConnectionId = "cA",
            client = AgentClient(tA, "tok-a"),
            events = MutableSharedFlow(),
            host = host,
            changes = null,
            reportsStore = reports,
            fallbackPhone = ThisPhoneInfo("p-test", "Pixel 9", "android"),
            parentScope = parentScope,
        )

        val jobs = (1..6).map { i ->
            launch(Dispatchers.IO) {
                reports.record(
                    "cA",
                    MeshNodeListResponse(
                        version = "01a27146-000$i-7000-8000-00000000000$i",
                        nodes = listOf(MeshNode("alpha", isSelf = true, online = true)),
                    ),
                )
            }
        }
        jobs.forEach { it.join() }
        delay(150)
        assertEquals("rebuildGraph() must never execute concurrently", 1, maxConcurrency.get())

        // Cancelling parentScope must cancel the monitor's internal scope (no detached SupervisorJob).
        assertTrue(monitor.isActive)
        parentScope.cancel()
        delay(30)
        assertFalse("Monitor scope must cancel when parentScope cancels", monitor.isActive)
    }
}
