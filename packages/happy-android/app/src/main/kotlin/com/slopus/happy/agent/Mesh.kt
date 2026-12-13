package com.slopus.happy.agent

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.encodeToJsonElement
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive

/**
 * Wire types and client calls for the agent's mesh routes:
 * `GET /v0/mesh/nodes`, `POST /v0/mesh/nodes/:nodeId/wake`,
 * `POST /v0/mesh/pairing/invitations`, `GET /v0/mesh/pairing/invitations`,
 * `DELETE /v0/mesh/pairing/invitations/:invitationId`,
 * `POST /v0/mesh/pairing/accept`, `DELETE /v0/mesh/nodes/:nodeId`,
 * `PUT /v0/mesh/links`, `PUT /v0/mesh/phone`, and
 * `DELETE /v0/mobile-connector/devices/:deviceId`.
 *
 * Mirrors `packages/happy-agent-client/sources/protocol/mesh.ts` field-for-field.
 */
object MeshWire {
    /** JSON codec for mesh requests/responses: encodes empty arrays and defaults explicitly. */
    val json = Json {
        ignoreUnknownKeys = true
        explicitNulls = false
        encodeDefaults = true
        coerceInputValues = true
    }

    /** Per-request deadline for `POST /v0/mesh/pairing/accept` (API.md §Mesh pairing: up to 60 s). */
    const val PAIRING_ACCEPT_TIMEOUT_MS = 60_000L

    /** Journal event emitted whenever mesh nodes, links, phones, or pending state change. */
    const val EVENT_MESH_UPDATED = "mesh.updated"
}

/** One physical IPv4 interface a Wake-on-LAN magic packet can be aimed at. */
@Serializable
data class MeshInterface(
    val name: String,
    val address: String,
    val netmask: String,
    val broadcast: String,
    val mac: String,
)

@Serializable
data class MeshGpu(
    val name: String,
    val vendor: String,
    val vramBytes: Long? = null,
)

@Serializable
data class MeshCpu(
    val model: String,
    val cores: Int,
)

/**
 * Desired control state for one pair of computers `(a, b)`.
 * Wire values: `"both"`, `"aControlsB"`, `"bControlsA"`, `"none"`.
 */
@Serializable
enum class LinkWant {
    @SerialName("both") Both,
    @SerialName("aControlsB") AControlsB,
    @SerialName("bControlsA") BControlsA,
    @SerialName("none") None;

    /** The same desired relationship with the two ends swapped. */
    fun flipped(): LinkWant = when (this) {
        Both -> Both
        AControlsB -> BControlsA
        BControlsA -> AControlsB
        None -> None
    }
}

/** One configured peer as reported in a node's `record.links.peers`. */
@Serializable
data class MeshLinksPeer(
    val nodeId: String,
    val name: String,
    val platform: String,
    val peerControlsThis: Boolean,
)

/** One computer a paired phone reports being paired with. */
@Serializable
data class MeshLinksPhoneComputer(
    val nodeId: String,
    val deviceId: String,
    val name: String,
    val platform: String,
)

/** One paired phone on a node, with its optional self-report. */
@Serializable
data class MeshLinksPhone(
    val deviceId: String,
    val phoneId: String? = null,
    val name: String,
    val platform: String,
    val computers: List<MeshLinksPhoneComputer> = emptyList(),
)

/** One pending pair change waiting for offline peer(s) to come online. */
@Serializable
data class MeshLinksPending(
    val a: String,
    val b: String,
    val want: LinkWant,
    val waitingFor: List<String>,
)

/** Optional device-map facts carried in a node's mesh record. */
@Serializable
data class MeshLinks(
    val peers: List<MeshLinksPeer> = emptyList(),
    val phones: List<MeshLinksPhone> = emptyList(),
    val pending: List<MeshLinksPending> = emptyList(),
)

/** What one installation says about itself, as it last announced it. */
@Serializable
data class MeshNodeRecord(
    val name: String,
    val platform: String,
    val arch: String,
    val hostname: String,
    val version: String,
    val cpu: MeshCpu,
    val memoryBytes: Long,
    val gpus: List<MeshGpu> = emptyList(),
    val services: JsonObject = JsonObject(emptyMap()),
    val interfaces: List<MeshInterface> = emptyList(),
    val tailscale: List<String> = emptyList(),
    val links: MeshLinks? = null,
)

/** One node: this installation, or a configured peer. */
@Serializable
data class MeshNode(
    val nodeId: String? = null,
    @SerialName("self") val isSelf: Boolean,
    val online: Boolean,
    val since: Long? = null,
    val record: MeshNodeRecord? = null,
    val recordedAt: Long? = null,
    val wakeable: Boolean = false,
    val source: String? = null,
    val removable: Boolean? = null,
    val peerControlsThis: Boolean? = null,
)

/** `GET /v0/mesh/nodes` — this node first, then every configured peer by node ID. */
@Serializable
data class MeshNodeListResponse(
    /** UUIDv7 resource version; lexicographically greater means newer. */
    val version: String,
    val nodes: List<MeshNode>,
)

/** One magic packet transmission from one interface of the sending node. */
@Serializable
data class MeshWakePacket(
    @SerialName("interface") val interfaceName: String,
    val address: String,
    val mac: String,
    val destinations: List<String> = emptyList(),
    val error: String? = null,
)

/** What one node did when asked to send: the daemon itself, or an online peer asked to relay. */
@Serializable
data class MeshWakeAttempt(
    val nodeId: String,
    @SerialName("self") val isSelf: Boolean,
    val outcome: String,
    val packets: List<MeshWakePacket> = emptyList(),
    val error: String? = null,
)

/** `POST /v0/mesh/nodes/:nodeId/wake` */
@Serializable
data class MeshWakeResponse(
    val nodeId: String,
    val sent: Boolean,
    val outcome: String,
    val message: String,
    val attempts: List<MeshWakeAttempt> = emptyList(),
)

/** One open invitation to join this node, described under Mesh pairing. */
@Serializable
data class MeshInvitation(
    val invitationId: String,
    val nodeId: String,
    val name: String,
    val createdAt: Long,
    val expiresAt: Long,
    val addresses: List<String> = emptyList(),
    val loopbackOnly: Boolean = false,
)

/** `POST /v0/mesh/pairing/invitations` */
@Serializable
data class MeshInvitationCreateResponse(
    val invitation: MeshInvitation,
    val code: String,
) {
    /** Never leak the mesh pairing code in logs or stringification. */
    override fun toString(): String =
        "MeshInvitationCreateResponse(invitation=$invitation, code=<redacted>)"
}

/** `GET /v0/mesh/pairing/invitations` */
@Serializable
data class MeshInvitationListResponse(
    val invitations: List<MeshInvitation>,
)

/** `DELETE /v0/mesh/pairing/invitations/:invitationId` */
@Serializable
data class MeshInvitationCancelResponse(
    val invitationId: String,
    val cancelled: Boolean,
)

/** `POST /v0/mesh/pairing/accept` request body. */
@Serializable
data class MeshPairingAcceptRequest(
    val code: String,
) {
    /** Never leak the mesh pairing code in logs or stringification. */
    override fun toString(): String = "MeshPairingAcceptRequest(code=<redacted>)"
}

/** `POST /v0/mesh/pairing/accept` response body. */
@Serializable
data class MeshPairingAcceptResponse(
    val nodeId: String,
    val name: String,
    val address: String,
    val online: Boolean,
)

/** `DELETE /v0/mesh/nodes/:nodeId` */
@Serializable
data class MeshNodeRemoveResponse(
    val nodeId: String,
    val removed: Boolean,
    val peerForgot: Boolean,
    val peerOutcome: String,
    val message: String,
)

/** Per-end outcome of `PUT /v0/mesh/links`. */
@Serializable
enum class MeshLinkEndStatus {
    @SerialName("done") Done,
    @SerialName("pending") Pending,
    @SerialName("outOfReach") OutOfReach,
}

/** Failure details returned by `PUT /v0/mesh/links` when an attempted step failed. */
@Serializable
data class MeshLinkFailure(
    val reason: String,
    val message: String = "",
)

/** `PUT /v0/mesh/links` request body. */
@Serializable
data class MeshLinksUpdateRequest(
    val a: String,
    val b: String,
    val want: LinkWant,
    val idempotencyKey: String,
)

/** `PUT /v0/mesh/links` response body. */
@Serializable
data class MeshLinksUpdateResponse(
    val a: MeshLinkEndStatus,
    val b: MeshLinkEndStatus,
    val failed: MeshLinkFailure? = null,
)

/** `PUT /v0/mesh/phone` request body — phone credentials only. */
@Serializable
data class MeshPhoneReportRequest(
    val phoneId: String,
    val name: String,
    val platform: String,
    val computers: List<MeshLinksPhoneComputer>,
)

typealias MeshPhoneReportResponse = MeshLinksPhone

/**
 * Structured error from mesh pairing / links / removal routes.
 * Keeps `status`, `code`, and optional `reason` from the response JSON so callers
 * can branch strictly on machine codes and never show the agent's own sentence.
 */
class MeshPairingException(
    val status: Int,
    val code: String?,
    val reason: String?,
    message: String? = null,
    cause: Throwable? = null,
) : Exception(message ?: code ?: reason ?: "HTTP $status", cause) {
    /** Best machine code for translating to user copy or retry decisions. */
    val effectiveReason: String get() = reason ?: code ?: "http_$status"

    companion object {
        fun from(error: AgentApiException): MeshPairingException {
            val reason = runCatching {
                error.body?.jsonObject?.get("reason")?.jsonPrimitive?.contentOrNull
            }.getOrNull()
            return MeshPairingException(
                status = error.status,
                code = error.code,
                reason = reason,
                message = error.message,
                cause = error,
            )
        }
    }
}

/** Whether this agent advertises `capabilities.mesh` in `/v0/health`. */
suspend fun AgentClient.servesMesh(): Boolean {
    if (mesh) return true
    val health = healthNow()
    val capabilities = health["capabilities"] as? JsonObject
    return capabilities?.get("mesh") == JsonPrimitive(true)
}

/** Whether this agent advertises `capabilities.meshPairing` in `/v0/health`. */
suspend fun AgentClient.servesMeshPairing(): Boolean {
    if (meshPairing) return true
    val health = healthNow()
    val capabilities = health["capabilities"] as? JsonObject
    return capabilities?.get("meshPairing") == JsonPrimitive(true)
}

/** `GET /v0/mesh/nodes` — versioned list of this computer and every configured peer. */
suspend fun AgentClient.meshNodeList(): MeshNodeListResponse =
    decode("GET", "/v0/mesh/nodes")

/** `GET /v0/mesh/nodes` — nodes list alone. */
suspend fun AgentClient.meshNodes(): List<MeshNode> =
    meshNodeList().nodes

/** `POST /v0/mesh/nodes/:nodeId/wake` — asks this computer to send a Wake-on-LAN signal. */
suspend fun AgentClient.wakeMeshNode(nodeId: String): MeshWakeResponse =
    decode("POST", "/v0/mesh/nodes/${AgentClient.escape(nodeId)}/wake", JsonObject(emptyMap()))

/** `POST /v0/mesh/pairing/invitations` — opens a short-lived invitation; the returned code stays in memory only. */
suspend fun AgentClient.createMeshInvitation(): MeshInvitationCreateResponse = try {
    decode("POST", "/v0/mesh/pairing/invitations", JsonObject(emptyMap()))
} catch (error: AgentApiException) {
    throw MeshPairingException.from(error)
}

/** `GET /v0/mesh/pairing/invitations` — lists still-open invitations, oldest first. */
suspend fun AgentClient.meshInvitations(): List<MeshInvitation> = try {
    decode<MeshInvitationListResponse>("GET", "/v0/mesh/pairing/invitations").invitations
} catch (error: AgentApiException) {
    throw MeshPairingException.from(error)
}

/** `DELETE /v0/mesh/pairing/invitations/:invitationId` — cancels an unused invitation. */
suspend fun AgentClient.cancelMeshInvitation(invitationId: String): MeshInvitationCancelResponse = try {
    decode("DELETE", "/v0/mesh/pairing/invitations/${AgentClient.escape(invitationId)}")
} catch (error: AgentApiException) {
    throw MeshPairingException.from(error)
}

/**
 * `POST /v0/mesh/pairing/accept` — hands an invitation code to the accepting computer.
 * Uses a 60 s per-request deadline so multi-address dial attempts can complete (API.md).
 */
suspend fun AgentClient.acceptMeshPairing(code: String): MeshPairingAcceptResponse = try {
    val body = MeshWire.json.encodeToJsonElement(MeshPairingAcceptRequest(code = code))
    decode(
        deserializer = MeshPairingAcceptResponse.serializer(),
        method = "POST",
        path = "/v0/mesh/pairing/accept",
        body = body,
        timeoutMillis = MeshWire.PAIRING_ACCEPT_TIMEOUT_MS,
    )
} catch (error: AgentApiException) {
    throw MeshPairingException.from(error)
}

/** `DELETE /v0/mesh/nodes/:nodeId` — removes a paired computer from this computer. */
suspend fun AgentClient.removeMeshNode(nodeId: String): MeshNodeRemoveResponse = try {
    decode("DELETE", "/v0/mesh/nodes/${AgentClient.escape(nodeId)}")
} catch (error: AgentApiException) {
    throw MeshPairingException.from(error)
}

/** `PUT /v0/mesh/links` — asks this computer to set the desired link direction between `a` and `b`. */
suspend fun AgentClient.updateMeshLinks(
    a: String,
    b: String,
    want: LinkWant,
    idempotencyKey: String = AgentClient.newId(),
): MeshLinksUpdateResponse = try {
    val body = MeshWire.json.encodeToJsonElement(
        MeshLinksUpdateRequest(a = a, b = b, want = want, idempotencyKey = idempotencyKey),
    )
    decode("PUT", "/v0/mesh/links", body)
} catch (error: AgentApiException) {
    throw MeshPairingException.from(error)
}

/** `PUT /v0/mesh/phone` — reports this phone's stable id, name, platform, and paired computers. */
suspend fun AgentClient.reportMeshPhone(report: MeshPhoneReportRequest): MeshPhoneReportResponse {
    val body = MeshWire.json.encodeToJsonElement(report)
    return decode("PUT", "/v0/mesh/phone", body)
}

/**
 * `DELETE /v0/mobile-connector/devices/:deviceId` — revokes this phone's own device token
 * on the computer. The agent returns 200 before closing the connection.
 */
suspend fun AgentClient.revokeSelfDevice(deviceId: String) {
    send("DELETE", "/v0/mobile-connector/devices/${AgentClient.escape(deviceId)}")
}
