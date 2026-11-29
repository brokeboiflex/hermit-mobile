package com.slopus.happy.config

import com.slopus.happy.BuildConfig

/**
 * Hermit, the product this fork of Happy ships as (AGENTS.md "Hermit"):
 * where it lives on the web and what it leaves out. happy-ios's
 * `Brand.swift` is the same thing for the iPhone app and holds the same
 * values. The app's name and its application ids are the build's
 * (`app/build.gradle.kts`, `brandName` and `brandId`), the words people
 * read are rewritten by `packages/happy-ios/scripts/hermit/rebrand-copy.mjs`
 * and the pictures drawn by `make-brand-art.mjs` beside it, so upstream's
 * commits keep merging.
 *
 * What stays Happy's on purpose: the `happy://` scheme and the pairing
 * link's format, the wire and header names, preference and key names, and
 * the code's package. They are contracts with the agent and the desktop
 * app, or never read by a person.
 */
object Brand {
    /** Hermit's site: where the app sends a person for the desktop app. */
    const val SITE = "hermit.bot"

    /** The source's home on GitHub (`owner/name`), where issues go too. */
    const val REPOSITORY = "brokeboiflex/hermit-mobile"

    /** The JVM property the unit tests answer with, ahead of the build's own answer. */
    const val HOSTED_SERVICES_PROPERTY = "happy.hostedServices"

    /**
     * Whether this build offers the services Happy hosts: Happy Cloud's
     * ways in (the first screen's Use Happy Cloud, the account menu's
     * Connect, and with them Continue with Google), voice calls, the
     * subscription that pays for them, and Happy's own help links. Hermit's
     * build says no (`BuildConfig.HOSTED_SERVICES`, from `hostedServices`
     * in `app/build.gradle.kts`), so those entry points are hidden, not
     * removed: `-Phappy.hostedServices=true` brings them back. The unit
     * tests' JVM says yes ([HOSTED_SERVICES_PROPERTY], set there too), so
     * upstream's tests still cover those screens; no phone sets that
     * property.
     */
    val offersHostedServices: Boolean =
        System.getProperty(HOSTED_SERVICES_PROPERTY)?.toBooleanStrictOrNull() ?: BuildConfig.HOSTED_SERVICES
}
