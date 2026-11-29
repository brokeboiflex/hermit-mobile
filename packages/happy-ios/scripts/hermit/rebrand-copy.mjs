#!/usr/bin/env node
// Makes the words people read say Hermit. Run from anywhere:
//
//   node packages/happy-ios/scripts/hermit/rebrand-copy.mjs
//
// It rewrites the product's name in
//   - the VALUES (never the keys) of every language in
//     packages/happy-i18n/translations, and
//   - the string literals (never code or comments) of the iOS app's copy
//     files and of the tests that repeat them, listed in COPY below,
// then runs the repository's own generators for the Swift catalogs, the
// Android resources and their test vectors, which the shared catalog test
// (packages/happy-i18n/catalogs.test.mjs) holds to the JSON.
//
// It changes only what still says Happy, so it is safe to run again, and it
// is meant to be: upstream adds copy every day. After merging upstream,
// take upstream's side of any conflict in a file this script writes and run
// it again; it ends by listing what it changed.
//
// The name and the site come from Sources/HappyCore/Environment/Brand.swift.
//
// What it leaves alone, on purpose:
//   - "Happy Cloud" and "Happy CLI": Happy's own hosted cloud, and Happy's
//     command-line client with its relay. Hermit is neither.
//   - copy that only describes Happy's hosted services, which Hermit hides
//     (HOSTED_KEYS, HOSTED_FILES): voice and its subscription, Happy Cloud,
//     the move off Happy's relay.
//   - anything that isn't prose: `happy://` links, `X-Happy-Client`, key
//     derivation labels, Keychain and settings names, module names.

import { execFileSync } from 'node:child_process';
import { readdirSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, join, relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const ios = resolve(here, '../..');
const repository = resolve(ios, '../..');
const translations = join(repository, 'packages/happy-i18n/translations');

const brand = readFileSync(join(ios, 'Sources/HappyCore/Environment/Brand.swift'), 'utf8');
const constant = (name) => {
    const found = brand.match(new RegExp(`static let ${name} = "([^"]+)"`));
    if (!found) throw new Error(`Brand.swift has no ${name}`);
    return found[1];
};
const NAME = constant('name');
const SITE = constant('site');

/** Catalog keys whose words are about Happy's hosted voice only. */
const HOSTED_KEYS = ['settingsVoice.', 'server.customServerVoice'];

/** The iOS app's copy: files that hold sentences and nothing else. */
const COPY = [
    'Sources/HappyUI/Strings.swift',
    'Sources/HappyUI/Strings',
    // The native-only sentences in every language (not the generated catalogs).
    'Sources/HappyCore/Localization/NativeTranslations',
    // Pairing's errors and an unnamed agent's name, which the first run shows.
    'Sources/HappyWire/PairingLink.swift',
    'Sources/HappyCore/AgentConnection/AgentName.swift',
    // The feed's English, which its catalog in NativeTranslations+Feed repeats.
    'Sources/HappyCore/Feed/FeedPresentation.swift',
    // Tests that repeat that copy word for word. Add one here when a merge
    // brings a test that pins a sentence this script rewrites.
    'Tests/HappyCoreTests/AccountKindNamingTests.swift',
    'Tests/HappyUIKitTests/AccountKindStringsTests.swift',
    'Tests/HappyUIKitTests/ChatLocalizedStringsTests.swift',
    'Tests/HappyUIKitHostedTests/HostedComposeTargetTests.swift',
    'Tests/HappyUIKitHostedTests/HostedProviderAccountsTests.swift',
];

/**
 * Copy files about Happy's hosted services only: voice and its subscription,
 * Happy Cloud and its computers, and the card that moves a Happy relay
 * account to a direct connection (its "Happy server" is Happy's relay).
 */
const HOSTED_FILES = new Set([
    'AgentVoiceStrings.swift', 'Call.swift', 'Offer.swift', 'SupportUs.swift',
    'CloudConnect.swift', 'CloudEmail.swift', 'CloudOnboarding.swift', 'HappyCloud.swift',
    'Compute.swift', 'NativeTranslations+Compute.swift',
    'DesktopMigration.swift', 'NativeTranslations+DesktopMigration.swift',
]);

/** Whole sentences that say something only Happy can: `[file, from, to]`. */
const SENTENCES = [
    // The last welcome slide offered Happy's cloud ("or in ours").
    ['Sources/HappyUI/Strings/Start.swift', 'Run it on your hardware, in your cloud, or in ours.', 'Run it on your hardware or in your own cloud.'],
];

/**
 * The product's name and its site, wherever prose names them: a word of its
 * own, not part of an identifier, a header or an address. The text is
 * source (JSON or Swift), so a letter right after a backslash is an escape
 * (`\nHappy`), not the start of a longer word.
 */
function rebrand(text) {
    const starts = String.raw`(?<![-./]|(?<!\\)\w)`;
    return text
        .replace(new RegExp(starts + String.raw`Happy Coder(?![-\w])`, 'g'), NAME)
        .replace(new RegExp(starts + String.raw`Happy(?![-\w])(?! (?:Cloud|CLI)(?!\w))`, 'g'), NAME)
        .replace(new RegExp(starts + String.raw`happy\.engineering(?![-/\w])`, 'g'), SITE);
}

const changed = new Set();
function save(file, before, after) {
    if (before === after) return;
    writeFileSync(file, after);
    changed.add(relative(repository, file));
}

// MARK: The catalogs

/** Every string in a catalog entry: itself, its template, or its cases. */
function strings(entry) {
    if (typeof entry === 'string') return [entry];
    return [entry.t, ...Object.values(entry.c ?? {}), ...Object.values(entry.x ?? {})].filter((value) => typeof value === 'string');
}

for (const name of readdirSync(translations).filter((file) => file.endsWith('.json') && file !== 'parameters.json').sort()) {
    const file = join(translations, name), before = readFileSync(file, 'utf8');
    // Line by line, so the file keeps its layout: a top-level line names the
    // key, and only what follows a line's own `"…": ` is a value.
    let key = '';
    const after = before.split('\n').map((line) => {
        const top = line.match(/^ {4}"((?:[^"\\]|\\.)*)": /);
        if (top) key = top[1];
        if (HOSTED_KEYS.some((prefix) => key.startsWith(prefix))) return line;
        const value = line.match(/^(\s*"(?:[^"\\]|\\.)*": )(.*)$/);
        return value ? value[1] + rebrand(value[2]) : line;
    }).join('\n');
    // The keys are the same and every value is its own rebranding.
    const was = JSON.parse(before), is = JSON.parse(after);
    if (JSON.stringify(Object.keys(was)) !== JSON.stringify(Object.keys(is))) throw new Error(`${name}: keys changed`);
    for (const [entryKey, entry] of Object.entries(was)) {
        const hosted = HOSTED_KEYS.some((prefix) => entryKey.startsWith(prefix));
        const expected = strings(entry).map((text) => (hosted ? text : rebrand(text)));
        if (JSON.stringify(expected) !== JSON.stringify(strings(is[entryKey]))) throw new Error(`${name}: ${entryKey} was not rewritten as a value`);
    }
    save(file, before, after);
}

// MARK: The app's own copy

/** A file, a directory's Swift files, or the files a path's last part begins. */
function swiftFiles(path) {
    const full = join(ios, path);
    if (path.endsWith('.swift')) return [full];
    const listed = (directory, prefix = '') => readdirSync(directory)
        .filter((file) => file.endsWith('.swift') && file.startsWith(prefix)).sort().map((file) => join(directory, file));
    try { return listed(full); } catch { return listed(dirname(full), full.split('/').at(-1)); }
}

for (const file of COPY.flatMap(swiftFiles)) {
    if (HOSTED_FILES.has(file.split('/').at(-1))) continue;
    const before = readFileSync(file, 'utf8');
    const after = before.split('\n').map((line) => {
        // Comments say what upstream's do; only literals are read by people.
        if (/^\s*\/\//.test(line)) return line;
        return line.replace(/"(?:[^"\\]|\\.)*"/g, (literal) => rebrand(literal));
    }).join('\n');
    save(file, before, after);
}

for (const [path, from, to] of SENTENCES) {
    const file = join(ios, path), before = readFileSync(file, 'utf8');
    if (!before.includes(from) && !before.includes(to)) throw new Error(`${path} no longer says “${from}”`);
    save(file, before, before.split(from).join(to));
}

// MARK: What is generated from the catalogs

const run = (script) => execFileSync(process.execPath, [join(repository, script)], { cwd: repository, stdio: ['ignore', 'ignore', 'inherit'] });
run('packages/happy-ios/scripts/generate-translations.mjs');
run('packages/happy-android/tools/translations/generate.mjs');

console.log(changed.size ? `Rewrote ${changed.size} file(s):\n  ${[...changed].join('\n  ')}` : `The copy already says ${NAME}.`);
console.log('Ran both catalog generators; `git status` shows what they changed.');
