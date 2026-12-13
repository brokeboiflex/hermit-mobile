package com.slopus.happy.agent

import com.slopus.happy.auth.ExpoSecureStore
import com.slopus.happy.data.DiskThread
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

/**
 * One stable, non-secret `phoneId` generated once per installation and kept in
 * Android Keystore (`ExpoSecureStore`), separate from credentials so it survives
 * re-pairings and lets every paired computer fold this phone's records into one
 * tile on the device map (design §"Phone identity").
 */
class PhoneIdentity(
    private val store: ExpoSecureStore,
    private val generateId: () -> String = { "p" + AgentClient.newId() },
) {
    private val lock = Mutex()
    @Volatile private var cached: String? = null

    /** Returns the persisted `phoneId`, creating and storing one on first call (always off main thread). */
    suspend fun phoneId(): String {
        cached?.let { return it }
        return lock.withLock {
            cached?.let { return@withLock it }
            withContext(Dispatchers.IO) {
                DiskThread.check()
                val existing = runCatching { store.getItem(KEY) }.getOrNull()?.takeIf(::isValid)
                if (existing != null) {
                    cached = existing
                    return@withContext existing
                }
                val created = generateId().takeIf(::isValid) ?: ("p" + AgentClient.newId())
                runCatching { store.setItem(KEY, created) }
                cached = created
                created
            }
        }
    }

    companion object {
        const val PREFS_NAME = "phone-identity"
        const val KEYCHAIN_SERVICE = "happy-android:phone-id"
        private const val KEY = "phone_id"
        private const val MAX_CODE_POINTS = 128

        /** `phoneId` contract: 1..128 characters, no control characters (API.md §PUT /v0/mesh/phone). */
        fun isValid(id: String): Boolean =
            id.isNotEmpty() && id.codePointCount(0, id.length) <= MAX_CODE_POINTS && id.none(Char::isISOControl)

        /** Cleans a device display name to satisfy the agent's 1..128 non-control rule. */
        fun sanitizedName(raw: String, fallback: String = "Android"): String {
            val cleaned = buildString(raw.length) {
                for (ch in raw) {
                    if (!ch.isISOControl()) append(ch)
                }
            }.trim()
            if (cleaned.isEmpty()) return fallback
            if (cleaned.codePointCount(0, cleaned.length) <= MAX_CODE_POINTS) return cleaned
            val endOffset = cleaned.offsetByCodePoints(0, MAX_CODE_POINTS)
            return cleaned.substring(0, endOffset)
        }
    }
}
