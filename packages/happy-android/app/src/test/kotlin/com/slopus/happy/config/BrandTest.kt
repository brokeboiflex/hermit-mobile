package com.slopus.happy.config

import com.slopus.happy.BuildConfig
import com.slopus.happy.connection.HappyCloud
import com.slopus.happy.ui.connection.AgentVoiceTags
import com.slopus.happy.ui.settings.HostedRows
import com.slopus.happy.ui.settings.SettingsEntry
import com.slopus.happy.ui.settings.SettingsSection
import com.slopus.happy.ui.settings.SettingsTags
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Hermit (AGENTS.md "Hermit"): the Android app's brand is the iPhone app's,
 * the build leaves Happy's hosted services out while these tests keep
 * upstream's behaviour, and a build without them offers none of their ways
 * in.
 */
class BrandTest {
    private val gradle = File("build.gradle.kts").readText()
    private val swift = File("../../happy-ios/Sources/HappyCore/Environment/Brand.swift").readText()

    private fun swift(name: String): String =
        requireNotNull(Regex("""static let $name = "([^"]+)"""").find(swift)) { "Brand.swift has no $name" }.groupValues[1]

    private fun gradle(name: String): String =
        requireNotNull(Regex("""(?m)^val $name = "([^"]+)"$""").find(gradle)) { "build.gradle.kts has no $name" }.groupValues[1]

    @Test
    fun theTwoAppsAreOneBrand() {
        assertEquals(swift("name"), gradle("brandName"))
        assertEquals(swift("bundleIdentifier"), gradle("brandId"))
        assertEquals(swift("site"), Brand.SITE)
        assertEquals(swift("repository"), Brand.REPOSITORY)
        assertEquals("Hermit", gradle("brandName"))
        assertEquals("bot.hermit.app", gradle("brandId"))
    }

    @Test
    fun theBuildLeavesHostedServicesOutAndTheTestsKeepUpstreamsBehaviour() {
        assertFalse("the build offers Happy's hosted services", BuildConfig.HOSTED_SERVICES)
        assertEquals("true", System.getProperty(Brand.HOSTED_SERVICES_PROPERTY))
        assertTrue(Brand.offersHostedServices)
    }

    @Test
    fun happyCloudIsNotOfferedWithoutHostedServices() {
        for (buildType in listOf("debug", "preview", "release", "bench")) {
            assertFalse(buildType, HappyCloud.offeredByDefault(buildType, hosted = false))
        }
        assertTrue(HappyCloud.offeredByDefault("debug", hosted = true))
        assertTrue(HappyCloud.offeredByDefault("preview", hosted = true))
        assertFalse(HappyCloud.offeredByDefault("release", hosted = true))
    }

    @Test
    fun settingsShowNoHostedRowsWithoutHostedServices() {
        fun entry(id: String) = SettingsEntry(id, id)
        val general = SettingsSection(listOf(entry(SettingsTags.APPEARANCE), entry(AgentVoiceTags.ROW), entry(SettingsTags.AGENTS)), footer = "footer", title = "title")
        val support = SettingsSection(listOf(entry(SettingsTags.SUPPORT), entry(SettingsTags.MANAGE_SUBSCRIPTIONS)))
        val about = SettingsSection(listOf(entry(SettingsTags.GITHUB), entry(SettingsTags.VERSION)))
        val sections = listOf(general, support, about)

        assertEquals(sections, HostedRows.offered(sections, hosted = true))

        val offered = HostedRows.offered(sections, hosted = false)
        assertEquals(listOf(listOf(SettingsTags.APPEARANCE, SettingsTags.AGENTS), emptyList(), listOf(SettingsTags.GITHUB, SettingsTags.VERSION)), offered.map { section -> section.rows.map { it.id } })
        assertEquals("footer", offered[0].footer)
        assertEquals("title", offered[0].title)
        // A card with nothing hosted is the card it was.
        assertSame(about, offered[2])

        for (id in listOf(AgentVoiceTags.ROW, AgentVoiceTags.SUPPORT, SettingsTags.SUPPORT, SettingsTags.MANAGE_SUBSCRIPTIONS)) {
            assertFalse(id, HostedRows.offers(id, hosted = false))
            assertTrue(id, HostedRows.offers(id, hosted = true))
        }
        assertTrue(HostedRows.offers(SettingsTags.GITHUB, hosted = false))
    }
}
