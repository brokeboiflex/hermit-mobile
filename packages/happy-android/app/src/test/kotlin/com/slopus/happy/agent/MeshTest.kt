package com.slopus.happy.agent

import com.slopus.happy.auth.ExpoSecureStore
import com.slopus.happy.connection.RequestCategory
import com.slopus.happy.connection.Transport
import com.slopus.happy.connection.TransportResponse
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class MeshTest {
    @Test
    fun decodesMeshNodeListResponseMatchingContract() {
        val raw = """
        {
          "version": "01a27146-d6b0-7bf0-a02d-1f0b7e5d5160",
          "nodes": [
            {
              "nodeId": "macbook",
              "self": true,
              "online": true,
              "since": 1700000000000,
              "recordedAt": 1700000001000,
              "wakeable": false,
              "record": {
                "name": "MacBook Pro",
                "platform": "darwin",
                "arch": "arm64",
                "hostname": "macbook.local",
                "version": "1.2.3",
                "cpu": { "model": "Apple M3 Max", "cores": 14 },
                "memoryBytes": 68719476736,
                "gpus": [{ "name": "Apple M3 Max", "vendor": "apple", "vramBytes": null }],
                "services": { "comfyui": {} },
                "interfaces": [
                  { "name": "en0", "address": "192.168.1.10", "netmask": "255.255.255.0", "broadcast": "192.168.1.255", "mac": "aa:bb:cc:dd:ee:ff" }
                ],
                "tailscale": ["100.64.0.1"],
                "links": {
                  "peers": [
                    { "nodeId": "mini", "name": "Mac mini", "platform": "darwin", "peerControlsThis": false }
                  ],
                  "phones": [
                    {
                      "deviceId": "dev-1",
                      "phoneId": "p_abc123",
                      "name": "Pixel 9",
                      "platform": "android",
                      "computers": [
                        { "nodeId": "mini", "deviceId": "dev-2", "name": "Mac mini", "platform": "darwin" }
                      ]
                    }
                  ],
                  "pending": [
                    { "a": "macbook", "b": "mini", "want": "aControlsB", "waitingFor": ["mini"] }
                  ]
                }
              }
            }
          ]
        }
        """.trimIndent()

        val decoded = AgentClient.json.decodeFromString(MeshNodeListResponse.serializer(), raw)
        assertEquals("01a27146-d6b0-7bf0-a02d-1f0b7e5d5160", decoded.version)
        assertEquals(1, decoded.nodes.size)
        val self = decoded.nodes.single()
        assertEquals("macbook", self.nodeId)
        assertTrue(self.isSelf)
        assertEquals("MacBook Pro", self.record?.name)
        assertEquals(14, self.record?.cpu?.cores)
        assertEquals("mini", self.record?.links?.peers?.single()?.nodeId)
        assertEquals(false, self.record?.links?.peers?.single()?.peerControlsThis)
        assertEquals("p_abc123", self.record?.links?.phones?.single()?.phoneId)
        assertEquals(LinkWant.AControlsB, self.record?.links?.pending?.single()?.want)
        assertEquals(listOf("mini"), self.record?.links?.pending?.single()?.waitingFor)
    }

    @Test
    fun pairingCodeIsRedactedInToString() {
        val secretCode = "HERMIT-SUPER-SECRET-MESH-CODE-9999"
        val inv = MeshInvitationCreateResponse(
            invitation = MeshInvitation(
                invitationId = "abcdefghijklmnopqrstuv",
                nodeId = "macbook",
                name = "MacBook",
                createdAt = 100L,
                expiresAt = 200L,
                addresses = listOf("192.168.1.10:8080"),
                loopbackOnly = false,
            ),
            code = secretCode,
        )
        val req = MeshPairingAcceptRequest(code = secretCode)
        assertFalse(inv.toString().contains(secretCode))
        assertFalse(req.toString().contains(secretCode))
    }

    @Test
    fun acceptMeshPairingUsesSixtySecondPerRequestDeadline() = runTest {
        var capturedTimeout: Long? = null
        var capturedPath: String? = null
        val transport = object : Transport {
            override suspend fun request(
                method: String,
                path: String,
                credential: String,
                body: ByteArray?,
                headers: Map<String, String>,
                category: RequestCategory,
            ): TransportResponse {
                throw AssertionError("Expected 7-arg request with explicit timeoutMillis")
            }

            override suspend fun request(
                method: String,
                path: String,
                credential: String,
                body: ByteArray?,
                headers: Map<String, String>,
                category: RequestCategory,
                timeoutMillis: Long?,
            ): TransportResponse {
                capturedTimeout = timeoutMillis
                capturedPath = path
                return TransportResponse(
                    200,
                    body = """{"nodeId":"macbook","name":"MacBook","address":"192.168.1.10:8080","online":true}""".toByteArray(),
                )
            }

            override suspend fun close() {}
        }

        val client = AgentClient(transport, "tok")
        val res = client.acceptMeshPairing("CODE-123")
        assertEquals(MeshWire.PAIRING_ACCEPT_TIMEOUT_MS, capturedTimeout)
        assertEquals(60_000L, capturedTimeout)
        assertEquals("/v0/mesh/pairing/accept", capturedPath)
        assertEquals("macbook", res.nodeId)
    }

    @Test
    fun updateMeshLinksSerializesCamelCaseWantAndDecodesOutOfReach() = runTest {
        var sentBody: String? = null
        val transport = object : Transport {
            override suspend fun request(
                method: String,
                path: String,
                credential: String,
                body: ByteArray?,
                headers: Map<String, String>,
                category: RequestCategory,
            ): TransportResponse {
                sentBody = body?.decodeToString()
                return TransportResponse(
                    200,
                    body = """{"a":"done","b":"outOfReach","failed":{"reason":"unreachable","message":"raw agent sentence"}}""".toByteArray(),
                )
            }

            override suspend fun close() {}
        }

        val client = AgentClient(transport, "tok")
        val res = client.updateMeshLinks("macbook", "mini", LinkWant.AControlsB, idempotencyKey = "idem-1")
        assertNotNull(sentBody)
        assertTrue(sentBody!!.contains(""""want":"aControlsB""""))
        assertTrue(sentBody!!.contains(""""idempotencyKey":"idem-1""""))
        assertEquals(MeshLinkEndStatus.Done, res.a)
        assertEquals(MeshLinkEndStatus.OutOfReach, res.b)
        assertEquals("unreachable", res.failed?.reason)
    }

    @Test
    fun reportMeshPhoneAlwaysSerializesEmptyComputersArray() = runTest {
        var sentBody: String? = null
        val transport = object : Transport {
            override suspend fun request(
                method: String,
                path: String,
                credential: String,
                body: ByteArray?,
                headers: Map<String, String>,
                category: RequestCategory,
            ): TransportResponse {
                sentBody = body?.decodeToString()
                return TransportResponse(
                    200,
                    body = """{"deviceId":"d1","phoneId":"p1","name":"Pixel","platform":"android","computers":[]}""".toByteArray(),
                )
            }

            override suspend fun close() {}
        }

        val client = AgentClient(transport, "tok")
        client.reportMeshPhone(MeshPhoneReportRequest("p1", "Pixel", "android", emptyList()))
        assertTrue("Expected empty computers array in JSON: $sentBody", sentBody!!.contains(""""computers":[]"""))
    }

    @Test
    fun phoneIdentityValidatesAndSanitizesNames() {
        assertTrue(PhoneIdentity.isValid("p_abc123"))
        assertFalse(PhoneIdentity.isValid(""))
        assertFalse(PhoneIdentity.isValid("bad\nid"))
        assertEquals("Pixel 9", PhoneIdentity.sanitizedName("  Pixel\u0000 9\n "))
        assertEquals("Android", PhoneIdentity.sanitizedName("   \n\t  "))
    }
}
