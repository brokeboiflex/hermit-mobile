package com.slopus.happy.ui.settings

import com.slopus.happy.config.Brand
import com.slopus.happy.ui.connection.AgentVoiceTags

/**
 * Settings' rows for the services Happy hosts: Voice, a Happy account's
 * Support us and the store's subscriptions under it, and an agent
 * connection's Support Happy. A build that leaves those services out
 * ([Brand.offersHostedServices]) shows none of them, on the page or in
 * search (iOS's `SettingsIndex.offered`). Their pages stay: a link that
 * names one still opens it.
 */
object HostedRows {
    val ids: Set<String> = setOf(
        AgentVoiceTags.ROW,
        AgentVoiceTags.SUPPORT,
        SettingsTags.SUPPORT,
        SettingsTags.MANAGE_SUBSCRIPTIONS,
    )

    /** Whether the row tagged [id] is shown in a build that does or doesn't offer the [hosted] services. */
    fun offers(id: String, hosted: Boolean = Brand.offersHostedServices): Boolean = hosted || id !in ids

    /** [sections] without the hosted services' rows; a card left with none keeps no rows, and its page drops it. */
    fun offered(sections: List<SettingsSection>, hosted: Boolean = Brand.offersHostedServices): List<SettingsSection> = sections.map { section ->
        if (section.rows.all { offers(it.id, hosted) }) {
            section
        } else {
            SettingsSection(section.rows.filter { offers(it.id, hosted) }, section.footer, section.title)
        }
    }
}
