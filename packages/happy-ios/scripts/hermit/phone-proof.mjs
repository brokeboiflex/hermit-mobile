#!/usr/bin/env node
// Proves on a simulator that the phone pairs with and steers a real Happy
// Agent over HTTPS, and shows Settings › Devices against two linked agents
// (Tests/HappyDirectUITests/DevicesUITests.swift is the finger; this plays
// the computers).
//
//   node scripts/hermit/phone-proof.mjs up --agent <built happy-agent checkout>
//   node scripts/hermit/phone-proof.mjs run --udid <simulator> [--shots <dir>] [--fresh]
//   node scripts/hermit/phone-proof.mjs projects --udid <simulator> [--shots <dir>] [--fresh]
//   node scripts/hermit/phone-proof.mjs bible --udid <simulator> [--shots <dir>] [--fresh]
//   node scripts/hermit/phone-proof.mjs share --udid <simulator> [--shots <dir>] [--baseline <older Hermit.app>]
//   node scripts/hermit/phone-proof.mjs down [--clean]
//
// `up` starts, in the work folder (PROOF_WORK, default /tmp/hermit-phone-proof):
//   - agent "studio", with `[api] public_url` set and a peer listener;
//   - agent "workshop", linked to it as a peer;
//   - a scripted model on the agents' gym seam (HAPPY_GYM_INFERENCE_URL):
//     no real model, no key;
//   - a TLS proxy in front of studio's loopback public listener, standing in
//     for the person's own (`tailscale serve`), with a certificate from a
//     throwaway CA that `run` adds to the simulator's trust store.
// `projects` gives studio a project with chats, an empty one and one with a
// worktree, plain folders beside them in its home's Code, and plays the
// computer's side for `ProjectsUITests` (home's projects, folding, a chat
// started in a project, and the New Project sheet's three ways).
// `bible` connects studio's Bible to a local bare repository
// (bible.git in the work folder), seeds a few notes and a chat with an
// answer, plays the computer's side for `BibleUITests` (the page, reading,
// a note, a photo, a file written on the computer, a chat's message saved)
// and checks that what the phone saves lands in the repository.
// `share` does the same for `BibleShareUITests`, from a fresh install:
// Save to Bible from Photos' share sheet with nothing paired, a pairing,
// and (with `--baseline`, an earlier build installed first and paired) the
// upgrade to this build keeping it; then the share extension from Photos
// and Files, into the Bible, the seeded chat and a new task, Add File, the picture viewer, Quick Look, a message's menu,
// and a long reply followed to its end. It puts files in the simulator's
// Files (On My iPhone) and sends files to the seeded chat as the person.
// `run`, `projects` and `bible` expect the app and its UI tests built into `--dd` (default
// .build-sim) with Xcode's own simulator signing; an unsigned build
// (CODE_SIGNING_ALLOWED=NO) has no Keychain and can't keep a pairing.
//
// Everything binds 127.0.0.1. Nothing touches ~/.happy or ~/Happy: each
// agent has its own HOME under the work folder, and `down` stops only the
// processes `up` recorded there. The pairing code is never printed.

import { execFileSync, spawn } from 'node:child_process';
import { randomBytes } from 'node:crypto';
import { closeSync, existsSync, mkdirSync, openSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import http from 'node:http';
import net from 'node:net';
import { dirname, join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import tls from 'node:tls';
import { fileURLToPath } from 'node:url';

const SELF = fileURLToPath(import.meta.url);
const IOS = resolve(dirname(SELF), '../..');
const WORK = resolve(process.env.PROOF_WORK ?? '/tmp/hermit-phone-proof');
const PORTS = {
    proxy: Number(process.env.PROOF_PROXY_PORT ?? 28443),
    public: Number(process.env.PROOF_PUBLIC_PORT ?? 24882),
    peer: Number(process.env.PROOF_PEER_PORT ?? 24880),
    proxyC: Number(process.env.PROOF_PROXY_C_PORT ?? 28444),
    publicC: Number(process.env.PROOF_PUBLIC_C_PORT ?? 24883),
    peerC: Number(process.env.PROOF_PEER_C_PORT ?? 24881),
    proxyD: Number(process.env.PROOF_PROXY_D_PORT ?? 28445),
    publicD: Number(process.env.PROOF_PUBLIC_D_PORT ?? 24884),
    model: Number(process.env.PROOF_MODEL_PORT ?? 24890),
};
const ORIGIN = `https://localhost:${PORTS.proxy}`;
const ORIGIN_C = `https://localhost:${PORTS.proxyC}`;
const ORIGIN_D = `https://localhost:${PORTS.proxyD}`;
const BUNDLE = 'bot.hermit.app.dev';
/**
 * What the scripted model answers, after quoting what it was sent:
 * DevicesUITests tags each run's message and waits for these first and last
 * words in the reply that quotes its tag, so an earlier run's identical
 * answer, still in the agent's conversation, is never taken for this one's.
 */
const REPLY =
    'Hello from the scripted model on this computer. This reply was written by a script, ' +
    'not by a real model: it proves a message typed on the phone reached the agent over ' +
    'HTTPS and that the answer streamed back, a few words at a time.';

const say = (...parts) => console.log('proof:', ...parts);
const sleep = (ms) => new Promise((done) => setTimeout(done, ms));
const home = (which) => join(WORK, which, 'home');
const agentFolder = (which) => join(home(which), '.happy', 'agent');

function option(name, fallback) {
    const index = process.argv.indexOf(`--${name}`);
    return index === -1 ? fallback : process.argv[index + 1];
}
const flag = (name) => process.argv.includes(`--${name}`);

// MARK: The helper servers (this file, run again as `_proxy` and `_model`)

/** TLS on loopback, the whole byte stream piped to the agent's public listener. */
function serveProxy(listenPort = PORTS.proxy, targetPort = PORTS.public) {
    const server = tls.createServer(
        { cert: readFileSync(join(WORK, 'ca', 'leaf.pem')), key: readFileSync(join(WORK, 'ca', 'leaf.key')), ALPNProtocols: ['http/1.1'] },
        (client) => {
            const upstream = net.connect({ host: '127.0.0.1', port: targetPort });
            const close = () => {
                client.destroy();
                upstream.destroy();
            };
            for (const end of [client, upstream]) end.on('error', close).on('close', close);
            client.pipe(upstream);
            upstream.pipe(client);
        },
    );
    server.on('tlsClientError', (error) => console.log(`tls client error: ${error.message}`));
    server.listen(listenPort, '127.0.0.1', () => console.log(`tls proxy 127.0.0.1:${listenPort} -> 127.0.0.1:${targetPort}`));
}

function serveProxyC() {
    serveProxy(PORTS.proxyC, PORTS.publicC);
}

function serveProxyD() {
    serveProxy(PORTS.proxyD, PORTS.publicD);
}

/** The text of the newest user message in a gym request's context. */
function lastUserText(body) {
    const user = (body?.context?.messages ?? []).filter((message) => message?.role === 'user').at(-1);
    const content = user?.content;
    if (typeof content === 'string') return content;
    return (Array.isArray(content) ? content : []).filter((block) => block?.type === 'text').map((block) => block.text).join(' ');
}

/** The agents' gym seam: a title for a naming request, the reply in slow pieces otherwise. */
function serveModel() {
    const token = readFileSync(join(WORK, 'model-token'), 'utf8').trim();
    const server = http.createServer((request, response) => {
        const chunks = [];
        request.on('data', (chunk) => chunks.push(chunk));
        request.on('end', () => {
            if (request.headers.authorization !== `Bearer ${token}`) return response.writeHead(401).end();
            const body = JSON.parse(Buffer.concat(chunks).toString('utf8'));
            const naming = String(body?.options?.sessionId ?? '').endsWith(':title') || (body?.context?.tools?.length ?? 0) === 0;
            // A message marked [slow] keeps its chat working for most of a minute.
            const slow = lastUserText(body).includes('[slow]');
            console.log(`${new Date().toISOString()} inference provider=${body.providerId} model=${body.modelId} naming=${naming} slow=${slow}`);
            const reply = naming
                ? { content: [{ type: 'text', text: '<title>Phone proof</title>' }], stopReason: 'stop' }
                : { content: [{ type: 'text', text: `You wrote "${lastUserText(body)}". ${REPLY}` }], stopReason: 'stop', textDeltaChunkSize: 12, textDeltaDelayMs: slow ? 2000 : 220 };
            response.writeHead(200, { 'content-type': 'application/json' }).end(JSON.stringify(reply));
        });
    });
    server.listen(PORTS.model, '127.0.0.1', () => console.log(`scripted model 127.0.0.1:${PORTS.model}`));
}

// MARK: Processes

/**
 * Starts a process that outlives this one, its output appended to the work
 * folder's logs. Returns where in its log this start's output begins.
 */
function start(name, command, args, { env = process.env, cwd = WORK } = {}) {
    mkdirSync(join(WORK, 'logs'), { recursive: true });
    mkdirSync(join(WORK, 'pids'), { recursive: true });
    const path = join(WORK, 'logs', `${name}.log`);
    const from = existsSync(path) ? readFileSync(path, 'utf8').length : 0;
    const log = openSync(path, 'a');
    const child = spawn(command, args, { cwd, env, detached: true, stdio: ['ignore', log, log] });
    closeSync(log);
    child.unref();
    writeFileSync(join(WORK, 'pids', `${name}.pid`), String(child.pid));
    return from;
}

/** Stops `name` if it is still the process `start` recorded, and nothing else ever. */
function stop(name) {
    const file = join(WORK, 'pids', `${name}.pid`);
    if (!existsSync(file)) return;
    const pid = Number(readFileSync(file, 'utf8'));
    rmSync(file);
    let command = '';
    try {
        command = execFileSync('ps', ['-o', 'command=', '-p', String(pid)], { encoding: 'utf8' });
    } catch {
        return;
    }
    // Only this file's own helpers and the agents run from `--agent`'s checkout.
    const agent = existsSync(join(WORK, 'agent-path')) ? readFileSync(join(WORK, 'agent-path'), 'utf8').trim() : SELF;
    if (!command.includes(SELF) && !command.includes(agent)) return;
    try {
        process.kill(pid);
    } catch {}
}

/**
 * Waits for the helper `name` to say, in its own log, that it is listening
 * (`line`, which it prints once it has bound its port), reading only what
 * this start wrote (`from`). A helper that found its port taken exits
 * without saying it, and whatever holds the port must not be taken for it.
 */
async function listening(name, line, from) {
    const pid = Number(readFileSync(join(WORK, 'pids', `${name}.pid`), 'utf8'));
    const log = join(WORK, 'logs', `${name}.log`);
    const said = () => readFileSync(log, 'utf8').slice(from).includes(line);
    for (let waited = 0; waited < 60; waited++) {
        if (said()) return;
        try {
            process.kill(pid, 0);
        } catch {
            // Gone: one last look, in case it said so just before something else stopped it.
            if (said()) return;
            break;
        }
        await sleep(250);
    }
    throw new Error(`the ${name} did not start (is its port in use?); see ${log}`);
}

/** Bytes sent to an agent's own socket as one request's body: an upload. */
function apiRaw(which, method, route, bytes, contentType) {
    const token = readFileSync(join(agentFolder(which), 'token'), 'utf8').trim();
    return new Promise((done, fail) => {
        const request = http.request(
            { socketPath: join(agentFolder(which), 'server.sock'), method, path: route, headers: { authorization: `Bearer ${token}`, 'content-type': contentType, 'content-length': bytes.length } },
            (response) => {
                const chunks = [];
                response.on('data', (chunk) => chunks.push(chunk));
                response.on('end', () => {
                    const text = Buffer.concat(chunks).toString('utf8');
                    if (response.statusCode < 200 || response.statusCode > 299) return fail(new Error(`${method} ${route}: ${response.statusCode} ${text.slice(0, 200)}`));
                    done(JSON.parse(text));
                });
            },
        );
        request.on('error', fail);
        request.end(bytes);
    });
}

/** One request to an agent's own socket, as its desktop app would make it. */
function api(which, method, route, body) {
    const token = readFileSync(join(agentFolder(which), 'token'), 'utf8').trim();
    return new Promise((done, fail) => {
        const request = http.request(
            { socketPath: join(agentFolder(which), 'server.sock'), method, path: route, headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' } },
            (response) => {
                const chunks = [];
                response.on('data', (chunk) => chunks.push(chunk));
                response.on('end', () => {
                    const text = Buffer.concat(chunks).toString('utf8');
                    if (response.statusCode < 200 || response.statusCode > 299) return fail(new Error(`${method} ${route}: ${response.statusCode} ${text.slice(0, 200)}`));
                    done(JSON.parse(text));
                });
            },
        );
        request.on('error', fail);
        request.end(body === undefined ? undefined : JSON.stringify(body));
    });
}

async function ready(which, seconds = 60) {
    for (let waited = 0; waited < seconds * 2; waited++) {
        try {
            if ((await api(which, 'GET', '/v0/health')).ready) return;
        } catch {}
        await sleep(500);
    }
    throw new Error(`agent ${which} never came up; see ${join(WORK, 'logs', `agent-${which}.log`)}`);
}

function startAgent(which) {
    const agent = readFileSync(join(WORK, 'agent-path'), 'utf8').trim();
    const root = join(WORK, which);
    // Nothing of the person's reaches it: no keys, no accounts, its own homes.
    const env = {
        PATH: `${dirname(process.execPath)}:/usr/bin:/bin:/usr/sbin:/sbin`,
        LANG: 'en_US.UTF-8',
        HOME: home(which),
        HAPPY_HOME_DIR: join(home(which), '.happy'),
        CLAUDE_CONFIG_DIR: join(WORK, 'empty', 'claude'),
        CODEX_HOME: join(WORK, 'empty', 'codex'),
        GROK_HOME: join(WORK, 'empty', 'grok'),
        HAPPY_AGENT_PROJECTS_DIRECTORY: join(root, 'projects'),
        HAPPY_AGENT_WORKSPACES_DIRECTORY: join(root, 'workspaces'),
        GIT_CEILING_DIRECTORIES: WORK,
        HAPPY_GYM_INFERENCE_URL: `http://127.0.0.1:${PORTS.model}/inference`,
        HAPPY_GYM_TOKEN: readFileSync(join(WORK, 'model-token'), 'utf8').trim(),
    };
    start(`agent-${which}`, process.execPath, [join(agent, 'packages/happy-agent/dist/cli.js'), 'run'], { env, cwd: home(which) });
}

// MARK: up, down

async function up() {
    const agent = resolve(option('agent') ?? '');
    if (!existsSync(join(agent, 'packages/happy-agent/dist/cli.js'))) {
        throw new Error('--agent must be a happy-agent checkout that has been built (pnpm install && pnpm build)');
    }
    if (Buffer.byteLength(join(agentFolder('a'), 'server.sock')) > 100) throw new Error(`${WORK} is too long for a unix socket; set PROOF_WORK to a shorter folder`);
    for (const folder of ['ca', 'logs', 'pids', 'empty/claude', 'empty/codex', 'empty/grok', 'a/home/Happy/Config', 'b/home/Happy/Config', 'c/home/Happy/Config', 'd/home/Happy/Config']) {
        mkdirSync(join(WORK, folder), { recursive: true });
    }
    writeFileSync(join(WORK, 'agent-path'), agent);
    if (!existsSync(join(WORK, 'model-token'))) writeFileSync(join(WORK, 'model-token'), randomBytes(24).toString('hex'), { mode: 0o600 });

    const ca = join(WORK, 'ca');
    if (!existsSync(join(ca, 'leaf.pem'))) {
        const openssl = (...args) => execFileSync('openssl', args, { cwd: ca, stdio: 'ignore' });
        openssl('req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-keyout', 'ca.key', '-out', 'ca.pem', '-days', '30', '-sha256',
            '-subj', '/CN=Hermit Phone Proof Throwaway CA', '-addext', 'basicConstraints=critical,CA:TRUE', '-addext', 'keyUsage=critical,keyCertSign,cRLSign');
        openssl('req', '-newkey', 'rsa:2048', '-nodes', '-keyout', 'leaf.key', '-out', 'leaf.csr', '-subj', '/CN=localhost');
        writeFileSync(join(ca, 'leaf.ext'), 'subjectAltName=DNS:localhost,IP:127.0.0.1\nbasicConstraints=CA:FALSE\nkeyUsage=critical,digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth\n');
        openssl('x509', '-req', '-in', 'leaf.csr', '-CA', 'ca.pem', '-CAkey', 'ca.key', '-CAcreateserial', '-out', 'leaf.pem', '-days', '30', '-sha256', '-extfile', 'leaf.ext');
    }

    // The link between the two: studio listens on loopback, workshop dials it.
    const peerToken = randomBytes(32).toString('base64url');
    writeFileSync(join(home('a'), 'Happy/Config/happy.toml'), `[defaults]
permission_mode = "full_access"

[node]
name = "Studio Mac"

[api]
public_url = "${ORIGIN}"
public_port = ${PORTS.public}

[providers]
default_enable = false

[peer_messaging]
enabled = true
node_id = "studio"
listen = true
host = "127.0.0.1"
port = ${PORTS.peer}

[peer_messaging.peers.workshop]
role = "accept"
token = "${peerToken}"
`);
    writeFileSync(join(home('b'), 'Happy/Config/happy.toml'), `[defaults]
permission_mode = "full_access"

[node]
name = "Workshop Mac"

[providers]
default_enable = false

[peer_messaging]
enabled = true
node_id = "workshop"
listen = false

[peer_messaging.peers.studio]
role = "connect"
url = "ws://127.0.0.1:${PORTS.peer}"
token = "${peerToken}"
`);
    // Agent "laptop" starts unlinked from studio/workshop so the phone can test
    // post-pairing linking, changing directions, pending restart recovery, and unlinking.
    writeFileSync(join(home('c'), 'Happy/Config/happy.toml'), `[defaults]
permission_mode = "full_access"

[node]
name = "Laptop Mac"

[api]
public_url = "${ORIGIN_C}"
public_port = ${PORTS.publicC}

[providers]
default_enable = false

[peer_messaging]
enabled = true
node_id = "laptop"
listen = true
host = "127.0.0.1"
port = ${PORTS.peerC}
`);

    // Agent "fresh" has NO [peer_messaging] block so it starts with nodeId = null
    // until linked from the phone's Device Map.
    writeFileSync(join(home('d'), 'Happy/Config/happy.toml'), `[defaults]
permission_mode = "full_access"

[node]
name = "Fresh Mac"

[api]
public_url = "${ORIGIN_D}"
public_port = ${PORTS.publicD}

[providers]
default_enable = false
`);

    await down();
    // The lines `serveModel` and `serveProxy` print once they have bound their ports.
    const model = start('model', process.execPath, [SELF, '_model']);
    const proxy = start('proxy', process.execPath, [SELF, '_proxy']);
    const proxyC = start('proxy-c', process.execPath, [SELF, '_proxy_c']);
    const proxyD = start('proxy-d', process.execPath, [SELF, '_proxy_d']);
    await listening('model', `scripted model 127.0.0.1:${PORTS.model}`, model);
    await listening('proxy', `tls proxy 127.0.0.1:${PORTS.proxy}`, proxy);
    await listening('proxy-c', `tls proxy 127.0.0.1:${PORTS.proxyC}`, proxyC);
    await listening('proxy-d', `tls proxy 127.0.0.1:${PORTS.proxyD}`, proxyD);
    startAgent('a');
    await ready('a');
    // Only the scripted model's account is on: it is what a message runs on.
    await api('a', 'PATCH', '/v0/config', { providers: { gym: { enabled: true } } });
    startAgent('b');
    await ready('b');
    startAgent('c');
    await ready('c');
    startAgent('d');
    await ready('d');
    for (let waited = 0; ; waited++) {
        const linked = (await api('a', 'GET', '/v0/mesh/nodes')).nodes.find((node) => node.nodeId === 'workshop');
        if (linked?.online && linked.record) break;
        if (waited > 60) throw new Error('the two agents never linked');
        await sleep(500);
    }
    say(`studio is at ${ORIGIN} with workshop linked; laptop is at ${ORIGIN_C}; fresh is at ${ORIGIN_D}; the CA is ${join(ca, 'ca.pem')}`);
}

async function down() {
    for (const name of ['agent-d', 'agent-c', 'agent-b', 'agent-a', 'proxy-d', 'proxy-c', 'proxy', 'model']) stop(name);
    await sleep(500);
    if (flag('clean')) rmSync(WORK, { recursive: true, force: true });
}

// MARK: run

/** The computer's side of a pairing: its code opened on the phone, then its own confirmation. */
async function pair(udid, which = 'a') {
    const pairing = (await api(which, 'POST', '/v0/mobile-connector/pairing')).mobileConnector.pairing;
    if (!pairing?.qr) throw new Error(`no pairing code on ${which}: ${pairing?.error ?? 'the connector is off'}`);
    execFileSync('xcrun', ['simctl', 'openurl', udid, pairing.qr]);
    for (let waited = 0; ; waited++) {
        const now = (await api(which, 'GET', '/v0/mobile-connector')).mobileConnector.pairing;
        if (now?.id !== pairing.id || !['waiting', 'verifying'].includes(now.status)) throw new Error(`the pairing ended as ${now?.status}`);
        if (now.mobileConfirmed) {
            say(`the phone confirmed (${which}); the computer's emoji are ${now.emoji.join(' ')}`);
            break;
        }
        if (waited > 600) throw new Error('the phone never confirmed the emoji');
        await sleep(300);
    }
    // Long enough for the phone's "waiting for the computer" to be seen.
    await sleep(2500);
    const done = (await api(which, 'POST', '/v0/mobile-connector/pairing/confirm', { pairingId: pairing.id })).mobileConnector;
    say(`pairing (${which}) ${done.pairing.status}; paired phones: ${done.devices.map((device) => device.name).join(', ')}`);
}

async function run() {
    const udid = option('udid');
    if (!udid) throw new Error('--udid <simulator> is required');
    const dd = resolve(IOS, option('dd', '.build-sim'));
    const shots = resolve(option('shots', join(WORK, 'shots')));
    mkdirSync(shots, { recursive: true });
    await ready('a', 5);
    await ready('b', 5);
    await ready('c', 5);
    await ready('d', 5);
    const simctl = (...args) => execFileSync('xcrun', ['simctl', ...args], { stdio: ['ignore', 'pipe', 'pipe'], encoding: 'utf8' });
    // Booted without Simulator.app: nothing comes on screen.
    try {
        simctl('boot', udid);
    } catch {}
    simctl('bootstatus', udid);
    if (flag('fresh')) {
        // No pairing left on either side, so the run begins at the first
        // screen: the app and its data, the simulator's Keychain (a
        // pairing's credentials outlive the app there), the agent's phones.
        // The agents themselves are not reset: their conversations keep
        // every earlier run's messages, as a person's own would.
        try {
            simctl('uninstall', udid, BUNDLE);
        } catch {}
        simctl('keychain', udid, 'reset');
        simctl('install', udid, join(dd, 'Build/Products/Debug-iphonesimulator/Hermit.app'));
        for (const which of ['a', 'c', 'd']) {
            for (const device of (await api(which, 'GET', '/v0/mobile-connector')).mobileConnector.devices) {
                await api(which, 'DELETE', `/v0/mobile-connector/devices/${device.id}`);
            }
        }
        // Reset any previous dynamic mesh links.
        try { await api('a', 'DELETE', '/v0/mesh/nodes/laptop'); } catch {}
        try { await api('c', 'DELETE', '/v0/mesh/nodes/studio'); } catch {}
        try {
            const dSelf = (await api('d', 'GET', '/v0/mesh/nodes')).nodes.find((n) => n.self)?.nodeId;
            if (dSelf) await api('a', 'DELETE', `/v0/mesh/nodes/${dSelf}`);
            await api('d', 'DELETE', '/v0/mesh/nodes/studio');
        } catch {}
    }
    simctl('keychain', udid, 'add-root-cert', join(WORK, 'ca', 'ca.pem'));
    const tests = (option('only') ?? 'testPairingHomeAndChat,testDevices,testDeviceLinkingAndMap,testFreshAgentLinkedFromMap').split(',');
    for (const test of tests) await runTest(test, { udid, dd, shots, simctl });
    say(`passed; screens in ${shots}`);
}

// MARK: projects

/** The mode studio runs a message with: its scripted model's. */
const MODE = { providerId: 'gym', modelId: 'openai/gym', effort: 'off', serviceTier: null, permissionMode: 'full_access' };

/**
 * Studio's projects for `ProjectsUITests`, made once and found again on the
 * next run: hermit-site with two chats, notes empty, engine with the
 * worktree faster-builds and its chat; beside them in Code, plain folders
 * to make projects of (sketches) and a file a new folder can't be named
 * after (todo.txt). Everything is in studio's throwaway home.
 */
async function seedProjects() {
    const code = join(home('a'), 'Code');
    const env = { PATH: '/usr/bin:/bin', HOME: home('a'), GIT_CONFIG_NOSYSTEM: '1', GIT_CEILING_DIRECTORIES: WORK };
    const git = (cwd, ...args) => execFileSync('git', ['-c', 'user.name=Hermit Proof', '-c', 'user.email=proof@invalid', ...args], { cwd, env, stdio: 'ignore' });
    const repository = (name) => {
        const dir = join(code, name);
        if (!existsSync(join(dir, '.git'))) {
            mkdirSync(dir, { recursive: true });
            writeFileSync(join(dir, 'README.md'), `# ${name}\n`);
            git(dir, 'init', '-q', '-b', 'main');
            git(dir, 'add', '.');
            git(dir, 'commit', '-q', '-m', 'First commit');
        }
        return dir;
    };
    repository('hermit-site');
    repository('engine');
    for (const folder of ['notes', 'sketches/drafts', 'sketches/ideas']) mkdirSync(join(code, folder), { recursive: true });
    writeFileSync(join(code, 'todo.txt'), 'A file, so a new folder can not take its name.\n');
    const project = async (name) => (await api('a', 'POST', '/v0/projects', { path: join(code, name) })).project;
    const site = await project('hermit-site');
    await project('notes');
    const engine = await project('engine');
    // The same IDs again answer the same chats.
    await api('a', 'POST', '/v0/agents', { id: 'proofsitelogin', workspaceId: site.id, title: 'Fix the login redirect' });
    await api('a', 'POST', '/v0/agents', { id: 'proofsitenotes', workspaceId: site.id, title: 'Write the release notes' });
    // A project just registered is still being read: its worktree waits for it.
    let worktree;
    for (let waited = 0; !worktree; waited++) {
        try {
            worktree = (await api('a', 'POST', '/v0/workspaces', { id: 'proofenginebuilds', parentId: engine.id, name: 'faster-builds' })).workspace;
        } catch (error) {
            worktree = await api('a', 'GET', '/v0/workspaces/proofenginebuilds').then((answer) => answer.workspace, () => undefined);
            if (!worktree && waited > 60) throw error;
            if (!worktree) await sleep(500);
        }
    }
    for (let waited = 0; ; waited++) {
        try {
            await api('a', 'POST', '/v0/agents', { id: 'proofenginebuild', workspaceId: worktree.id, title: 'Profile the build' });
            break;
        } catch (error) {
            if (waited > 60) throw error;
            await sleep(500);
        }
    }
    say(`projects: hermit-site ${site.id}, notes, engine ${engine.id} with worktree ${worktree.id}`);
}

/** hermit-site's first chat set working for most of a minute (the model's [slow] reply). */
async function work() {
    const id = `proof${randomBytes(6).toString('hex').replace(/[0-9]/g, (digit) => 'abcdefghij'[Number(digit)])}`;
    await api('a', 'POST', '/v0/agents/proofsitelogin/send', { id, text: '[slow] Find where the login redirect loops.', mode: MODE });
    say('hermit-site\'s first chat is working');
}

async function projects() {
    const udid = option('udid');
    if (!udid) throw new Error('--udid <simulator> is required');
    const dd = resolve(IOS, option('dd', '.build-sim'));
    const shots = resolve(option('shots', join(WORK, 'shots')));
    mkdirSync(shots, { recursive: true });
    await ready('a', 5);
    await seedProjects();
    const simctl = (...args) => execFileSync('xcrun', ['simctl', ...args], { stdio: ['ignore', 'pipe', 'pipe'], encoding: 'utf8' });
    try {
        simctl('boot', udid);
    } catch {}
    simctl('bootstatus', udid);
    if (flag('fresh')) {
        try {
            simctl('uninstall', udid, BUNDLE);
        } catch {}
        simctl('keychain', udid, 'reset');
        simctl('install', udid, join(dd, 'Build/Products/Debug-iphonesimulator/Hermit.app'));
        for (const device of (await api('a', 'GET', '/v0/mobile-connector')).mobileConnector.devices) {
            await api('a', 'DELETE', `/v0/mobile-connector/devices/${device.id}`);
        }
    }
    simctl('keychain', udid, 'add-root-cert', join(WORK, 'ca', 'ca.pem'));
    const tests = (option('only') ?? 'testProjectsOnHome,testNewProjectFromAFolder,testNewProjectInANewFolder,testCloneFromGitHub').split(',');
    for (const test of tests) await runTest(test, { udid, dd, shots, simctl }, 'ProjectsUITests');
    say(`passed; screens in ${shots}`);
}

// MARK: bible

const BARE = join(WORK, 'bible.git');
const GIT_ENV = { PATH: '/usr/bin:/bin', HOME: join(WORK, 'empty'), GIT_CONFIG_NOSYSTEM: '1', GIT_CEILING_DIRECTORIES: WORK };
const git = (...args) => execFileSync('git', args, { env: GIT_ENV, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] });

/** The files of the repository's newest branch, as the computers pushed them. */
function repositoryFiles() {
    const branch = git('--git-dir', BARE, 'for-each-ref', '--sort=-committerdate', '--format=%(refname)', 'refs/heads').split('\n')[0].trim();
    if (!branch) return { branch: null, files: [] };
    return { branch, files: git('--git-dir', BARE, 'ls-tree', '-r', '--name-only', branch).split('\n').filter(Boolean) };
}

/** Studio's Bible status, once `done` says it is what was waited for. */
async function bibleStatus(done, what, seconds = 90) {
    let status;
    for (let waited = 0; waited < seconds * 2; waited++) {
        status = (await api('a', 'GET', '/v0/bible')).bible;
        if (done(status)) return status;
        await sleep(500);
    }
    throw new Error(`the Bible never ${what}: ${JSON.stringify(status)}`);
}

/** Waits until the repository holds `path`, pushed by the computer. */
async function inRepository(path, seconds = 60) {
    for (let waited = 0; waited < seconds; waited++) {
        if (repositoryFiles().files.includes(path)) return;
        await sleep(1000);
    }
    throw new Error(`${path} never reached the repository`);
}

/**
 * Studio's Bible, a local bare repository made empty once: studio clones
 * it and writes its RULES.md; the notes, a picture and a spreadsheet are
 * then written into the Bible folder on the computer, as an agent writes
 * there, and reach the repository through the computer's own sync. A
 * project with a chat whose answer the phone saves, too.
 */
async function seedBible() {
    if (!existsSync(BARE)) git('init', '-q', '--bare', '-b', 'main', BARE);
    await api('a', 'PUT', '/v0/bible', { remote: `file://${BARE}` });
    const status = await bibleStatus((bible) => bible.state === 'synced' && bible.head, 'synced');
    const folder = status.path;
    if (!folder.startsWith(WORK)) throw new Error(`the Bible folder ${folder} is not in the throwaway home`);
    mkdirSync(join(folder, 'notes'), { recursive: true });
    mkdirSync(join(folder, 'files'), { recursive: true });
    if (!existsSync(join(folder, 'notes', 'phone-proof.md'))) {
        writeFileSync(join(folder, 'notes', 'phone-proof.md'), `# Phone proof

Every computer keeps the same Bible, and the phone reads it over the computer's own connection.

![The whiteboard](whiteboard.png)

## What this proves

1. The phone lists the Bible's folders and files.
2. A note saved on the phone lands in the repository.
3. A file written on the computer shows on the phone by itself.

> Plain Markdown in a git repository: nothing else to keep.
`);
        writeFileSync(join(folder, 'notes', 'whiteboard.png'), readFileSync(join(IOS, 'scripts/hermit/hermit-logo.png')));
        writeFileSync(join(folder, 'files', 'budget-2027.csv'), 'month,rent,food\njanuary,1200,450\nfebruary,1200,430\n');
    }
    await inRepository('notes/phone-proof.md');
    await inRepository('RULES.md');
    say(`the Bible: ${folder}, synced with ${BARE} (${repositoryFiles().files.length} files)`);

    // A chat whose answer the phone saves to the Bible.
    const code = join(home('a'), 'Code', 'bible-proof');
    if (!existsSync(join(code, '.git'))) {
        mkdirSync(code, { recursive: true });
        writeFileSync(join(code, 'README.md'), '# bible-proof\n');
        const run = (...args) => execFileSync('git', ['-c', 'user.name=Hermit Proof', '-c', 'user.email=proof@invalid', ...args], { cwd: code, env: { ...GIT_ENV, HOME: home('a') }, stdio: 'ignore' });
        run('init', '-q', '-b', 'main');
        run('add', '.');
        run('commit', '-q', '-m', 'First commit');
    }
    const project = (await api('a', 'POST', '/v0/projects', { path: code })).project;
    for (let waited = 0; ; waited++) {
        try {
            await api('a', 'POST', '/v0/agents', { id: 'proofbiblechat', workspaceId: project.id, title: 'Plan the Bible proof' });
            break;
        } catch (error) {
            if (waited > 60) throw error;
            await sleep(500);
        }
    }
    const id = `proof${randomBytes(6).toString('hex').replace(/[0-9]/g, (digit) => 'abcdefghij'[Number(digit)])}`;
    await api('a', 'POST', '/v0/agents/proofbiblechat/send', { id, text: 'What should the Bible hold for the trip?', mode: MODE });
    say('the chat "Plan the Bible proof" was asked; its answer streams');
}

/** What the phone saves, as the repository sees it: new files only. */
let bibleKnown = new Set();

/** Waits for a new file in the repository's inbox, its name beginning with `stem` (any non-note file without one). */
async function bibleLanded(stem) {
    for (let waited = 0; waited < 60; waited++) {
        const { branch, files } = repositoryFiles();
        const fresh = files.filter((path) => !bibleKnown.has(path) && path.startsWith('inbox/') && (stem ? path.startsWith(`inbox/${stem}`) : !path.endsWith('.md')));
        if (fresh.length > 0) {
            for (const path of fresh) {
                const size = Number(git('--git-dir', BARE, 'cat-file', '-s', `${branch}:${path}`).trim());
                say(`landed in the repository: ${path} (${size} bytes)`);
                if (path.endsWith('.md')) for (const line of git('--git-dir', BARE, 'show', `${branch}:${path}`).split('\n').slice(0, 6)) say(`  | ${line}`);
            }
            bibleKnown = new Set(files);
            return;
        }
        await sleep(1000);
    }
    throw new Error(`nothing ${stem ? `named inbox/${stem}…` : 'new'} reached the repository's inbox`);
}

/**
 * Waits for a message the share extension sent, holding `words` and a
 * file: in the seeded chat (`chat-landed`), or as the first message of a
 * task made since the proof began (`task-landed`).
 */
async function shareLanded(where, words) {
    for (let waited = 0; waited < 60; waited++) {
        const agents = where === 'chat' ? ['proofbiblechat'] : ((await api('a', 'GET', '/v0/tasks')).tasks ?? []).map((task) => task.agent?.id).filter(Boolean);
        for (const agentId of agents) {
            const { runs } = await api('a', 'GET', `/v0/agents/${agentId}/messages?limit=100`);
            const sent = (runs ?? []).flatMap((run) => run.messages ?? []).find((message) => message.role === 'user'
                && message.content?.some((block) => block.type === 'text' && block.text.includes(words)) && message.content.some((block) => block.type === 'file'));
            if (sent) {
                say(`the ${where === 'chat' ? 'chat "Plan the Bible proof"' : `new task ${agentId}`} has the shared message: ${JSON.stringify(sent).slice(0, 300)}`);
                return;
            }
        }
        await sleep(1000);
    }
    throw new Error(`no message with "${words}" and a file reached ${where === 'chat' ? 'the seeded chat' : 'a new task'}`);
}

/** A note written into the Bible folder on the computer, as an agent there would. */
async function bibleChange(tag) {
    const { path } = (await api('a', 'GET', '/v0/bible')).bible;
    mkdirSync(join(path, 'inbox'), { recursive: true });
    writeFileSync(join(path, 'inbox', `written-on-the-computer-${tag}.md`), `# Written on the computer\n\nAn agent on Studio Mac wrote this while the phone showed the inbox (${tag}).\n`);
    say(`wrote inbox/written-on-the-computer-${tag}.md on the computer`);
}

// MARK: share

/** A one-page PDF that says `words`: something Quick Look and Files show as a document. */
function pdf(words) {
    const text = `BT /F1 24 Tf 72 720 Td (${words.replace(/[()\\]/g, '')}) Tj ET`;
    const objects = [
        '<< /Type /Catalog /Pages 2 0 R >>',
        '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
        '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>',
        `<< /Length ${text.length} >>\nstream\n${text}\nendstream`,
        '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
    ];
    let out = '%PDF-1.4\n';
    const offsets = [];
    objects.forEach((body, index) => {
        offsets.push(out.length);
        out += `${index + 1} 0 obj\n${body}\nendobj\n`;
    });
    const xref = out.length;
    out += `xref\n0 ${objects.length + 1}\n0000000000 65535 f \n${offsets.map((offset) => `${String(offset).padStart(10, '0')} 00000 n \n`).join('')}`;
    out += `trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\nstartxref\n${xref}\n%%EOF\n`;
    return Buffer.from(out, 'latin1');
}

/** A file the share proof uses, by its name: a PDF, a picture or words. */
function proofFile(name) {
    if (name.endsWith('.pdf')) return { bytes: pdf(`Hermit share proof: ${name}`), type: 'application/pdf' };
    if (name.endsWith('.png')) return { bytes: readFileSync(join(IOS, 'scripts/hermit/hermit-logo.png')), type: 'image/png' };
    return { bytes: Buffer.from(`Budget notes for the trip (${name}).\nTrain 120, rooms 300, food 150.\n`), type: 'text/plain' };
}

/** `name` in Files' On My iPhone on the simulator: its local storage's folder. */
function filesPut(udid, name) {
    const groups = execFileSync('xcrun', ['simctl', 'get_app_container', udid, 'com.apple.DocumentsApp', 'groups'], { encoding: 'utf8' });
    const line = groups.split('\n').find((entry) => entry.startsWith('group.com.apple.FileProvider.LocalStorage'));
    if (!line) throw new Error(`Files has no local storage on ${udid}:\n${groups}`);
    const folder = join(line.split(/\s+/).slice(1).join(' ').trim(), 'File Provider Storage');
    mkdirSync(folder, { recursive: true });
    writeFileSync(join(folder, name), proofFile(name).bytes);
    say(`put ${name} in On My iPhone (${folder})`);
}

/** `name` sent to the seeded chat as the person: uploaded, then named in a message. */
async function chatAttach(name) {
    const file = proofFile(name);
    const { attachment } = await apiRaw('a', 'PUT', `/v0/agents/proofbiblechat/attachments?name=${encodeURIComponent(name)}`, file.bytes, file.type);
    const id = `proof${randomBytes(6).toString('hex').replace(/[0-9]/g, (digit) => 'abcdefghij'[Number(digit)])}`;
    const text = `Here is ${name}.`;
    await api('a', 'POST', '/v0/agents/proofbiblechat/send', { id, text, content: [{ type: 'text', text }, { type: 'file', attachment: attachment.id, name }], mode: MODE });
    say(`sent ${name} (${file.bytes.length} bytes) to the chat "Plan the Bible proof"`);
}

async function share() {
    const udid = option('udid');
    if (!udid) throw new Error('--udid <simulator> is required');
    const dd = resolve(IOS, option('dd', '.build-sim'));
    const shots = resolve(option('shots', join(WORK, 'shots')));
    const baseline = option('baseline');
    mkdirSync(shots, { recursive: true });
    await ready('a', 5);
    if ((await api('a', 'GET', '/v0/health')).capabilities?.bible !== true) throw new Error('studio does not serve the Bible (capabilities.bible)');
    await seedBible();
    bibleKnown = new Set(repositoryFiles().files);
    const simctl = (...args) => execFileSync('xcrun', ['simctl', ...args], { stdio: ['ignore', 'pipe', 'pipe'], encoding: 'utf8' });
    try {
        simctl('boot', udid);
    } catch {}
    simctl('bootstatus', udid);
    // Nothing paired on either side, and the build to start from installed;
    // `--keep` goes on with the pairing and the build already there.
    const keep = flag('keep');
    const built = join(dd, 'Build/Products/Debug-iphonesimulator/Hermit.app');
    if (!keep) {
        try {
            simctl('uninstall', udid, BUNDLE);
        } catch {}
        simctl('keychain', udid, 'reset');
        for (const device of (await api('a', 'GET', '/v0/mobile-connector')).mobileConnector.devices) {
            await api('a', 'DELETE', `/v0/mobile-connector/devices/${device.id}`);
        }
        simctl('install', udid, baseline ? resolve(baseline) : built);
        say(`installed ${baseline ? `the baseline build ${resolve(baseline)}` : 'this build'}`);
        if (baseline) {
            const installed = execFileSync('xcrun', ['simctl', 'get_app_container', udid, BUNDLE, 'app'], { encoding: 'utf8' }).trim();
            say(`the baseline has ${existsSync(join(installed, 'PlugIns/HappyShare.appex')) ? 'a' : 'no'} share extension`);
        }
    }
    simctl('keychain', udid, 'add-root-cert', join(WORK, 'ca', 'ca.pem'));
    simctl('addmedia', udid, join(IOS, 'scripts/hermit/hermit-logo.png'));
    const run = (test) => runTest(test, { udid, dd, shots, simctl }, 'BibleShareUITests');
    const only = option('only')?.split(',');
    const wanted = (test) => !only || only.includes(test);
    try {
        // Only this build has the extension: the baseline is paired first.
        if (!keep && !baseline && wanted('testShareWhenNotPaired')) await run('testShareWhenNotPaired');
        // An earlier build is paired by a run that installs that build.
        if (!keep && baseline) {
            await runTest('testPairs', { udid, dd, shots, simctl, xctestrun: testRunFor(resolve(baseline), dd) }, 'BibleShareUITests');
            const paired = execFileSync('xcrun', ['simctl', 'get_app_container', udid, BUNDLE, 'app'], { encoding: 'utf8' }).trim();
            if (existsSync(join(paired, 'PlugIns/HappyShare.appex'))) throw new Error('the pairing ran on this build, not the baseline');
            say('paired on the baseline build, which has no share extension');
        } else if (!keep) await run('testPairs');
        if (baseline && !keep) {
            // An upgrade in place: the same app's data and Keychain stay.
            try {
                simctl('terminate', udid, BUNDLE);
            } catch {}
            simctl('install', udid, built);
            const installed = execFileSync('xcrun', ['simctl', 'get_app_container', udid, BUNDLE, 'app'], { encoding: 'utf8' }).trim();
            say(`upgraded to this build in place (${existsSync(join(installed, 'PlugIns/HappyShare.appex')) ? 'with' : 'without'} its share extension)`);
            await run('testShareBeforeTheUpgradedAppOpens');
            await run('testStillPairedAfterTheUpgrade');
        }
        for (const test of ['testShareAPhotoFromPhotos', 'testShareAPhotoToAChat', 'testShareAFileFromFiles', 'testShareAFileToANewTask', 'testAddFile', 'testSaveAPictureFromTheViewer',
            'testSaveAFileFromQuickLook', 'testSaveAMessageShowsWhereItWent', 'testAFailedSaveSaysWhy', 'testQuotesReadAsQuotes', 'testAReplyIsFollowedToItsEnd']) {
            if (wanted(test)) await run(test);
        }
    } finally {
        rmSync(join(shots, '.step-answer'), { force: true });
    }
    say(`passed; screens in ${shots}`);
}

async function bible() {
    const udid = option('udid');
    if (!udid) throw new Error('--udid <simulator> is required');
    const dd = resolve(IOS, option('dd', '.build-sim'));
    const shots = resolve(option('shots', join(WORK, 'shots')));
    mkdirSync(shots, { recursive: true });
    await ready('a', 5);
    if ((await api('a', 'GET', '/v0/health')).capabilities?.bible !== true) throw new Error('studio does not serve the Bible (capabilities.bible); build the agent from a checkout that has it');
    await seedBible();
    bibleKnown = new Set(repositoryFiles().files);
    const simctl = (...args) => execFileSync('xcrun', ['simctl', ...args], { stdio: ['ignore', 'pipe', 'pipe'], encoding: 'utf8' });
    try {
        simctl('boot', udid);
    } catch {}
    simctl('bootstatus', udid);
    if (flag('fresh')) {
        try {
            simctl('uninstall', udid, BUNDLE);
        } catch {}
        simctl('keychain', udid, 'reset');
        simctl('install', udid, join(dd, 'Build/Products/Debug-iphonesimulator/Hermit.app'));
        for (const device of (await api('a', 'GET', '/v0/mobile-connector')).mobileConnector.devices) {
            await api('a', 'DELETE', `/v0/mobile-connector/devices/${device.id}`);
        }
    }
    simctl('keychain', udid, 'add-root-cert', join(WORK, 'ca', 'ca.pem'));
    // A photo in the simulator's library for the photo picker.
    simctl('addmedia', udid, join(IOS, 'scripts/hermit/hermit-logo.png'));
    const tests = (option('only') ?? 'testBible,testSaveAChatMessage').split(',');
    try {
        for (const test of tests) await runTest(test, { udid, dd, shots, simctl }, 'BibleUITests');
    } finally {
        rmSync(join(shots, '.step-answer'), { force: true });
    }
    say(`passed; screens in ${shots}`);
}

/**
 * A copy of the built tests' run description whose app under test is
 * `app`: xcodebuild installs the app under test before every run, so an
 * earlier build is only what a test drives through one of these.
 */
function testRunFor(app, dd) {
    const products = join(dd, 'Build/Products');
    const built = execFileSync('ls', [products], { encoding: 'utf8' }).split('\n').find((name) => name.startsWith('HappyDirectUI_') && name.endsWith('.xctestrun'));
    if (!built) throw new Error(`no HappyDirectUI .xctestrun in ${products}; build the tests first`);
    const copy = join(products, 'HappyDirectUI-baseline.xctestrun');
    writeFileSync(copy, readFileSync(join(products, built)));
    const plutil = (...args) => execFileSync('plutil', [...args, copy]);
    plutil('-replace', 'HappyDirectUITests.UITargetAppPath', '-string', app);
    const paths = JSON.parse(execFileSync('plutil', ['-extract', 'HappyDirectUITests.DependentProductPaths', 'json', '-o', '-', copy], { encoding: 'utf8' }));
    const kept = paths.filter((path) => !path.endsWith('/Hermit.app') && !path.endsWith('/HappyShare.appex')).concat([app]);
    plutil('-replace', 'HappyDirectUITests.DependentProductPaths', '-json', JSON.stringify(kept));
    return copy;
}

/** One UI test, the computer's side played as its lines ask; `xctestrun` runs it from that run description. */
async function runTest(test, { udid, dd, shots, simctl, xctestrun }, suite = 'DevicesUITests') {
    const result = join(WORK, `${test}.xcresult`);
    rmSync(result, { recursive: true, force: true });
    const from = xctestrun ? ['-xctestrun', xctestrun] : ['-project', 'Happy.xcodeproj', '-scheme', 'HappyDirectUI', '-derivedDataPath', dd];
    const xcodebuild = spawn('xcodebuild', ['test-without-building', ...from,
        '-destination', `platform=iOS Simulator,id=${udid}`, '-resultBundlePath', result,
        // The tests read English, whatever language the simulator speaks.
        '-testLanguage', 'en', '-testRegion', 'US', `-only-testing:HappyDirectUITests/${suite}/${test}`],
        { cwd: IOS, env: { ...process.env, TEST_RUNNER_HERMIT_PROOF_SHOTS: shots }, stdio: ['ignore', 'pipe', 'pipe'] });
    const closed = new Promise((done) => xcodebuild.on('close', done));
    const log = openSync(join(WORK, 'logs', `${test}.log`), 'w');
    let failed = false;
    const fail = (error) => {
        failed = true;
        say(`FAILED ${error.message}`);
    };
    xcodebuild.stderr.on('data', (chunk) => writeFileSync(log, chunk));
    for await (const line of createInterface({ input: xcodebuild.stdout })) {
        writeFileSync(log, `${line}\n`);
        if (line.includes('HERMIT_STEP pair-c')) pair(udid, 'c').catch(fail);
        else if (line.includes('HERMIT_STEP pair-d')) pair(udid, 'd').catch(fail);
        else if (line.includes('HERMIT_STEP pair')) pair(udid, 'a').catch(fail);
        else if (line.includes('HERMIT_STEP check-fresh-link ')) {
            const expected = line.split('HERMIT_STEP check-fresh-link ')[1].trim();
            (async () => {
                for (let waited = 0; waited < 60; waited++) {
                    try {
                        const aNodes = (await api('a', 'GET', '/v0/mesh/nodes')).nodes;
                        const dNodes = (await api('d', 'GET', '/v0/mesh/nodes')).nodes;
                        const dSelfId = dNodes.find((n) => n.self)?.nodeId ?? null;
                        const dOnA = dSelfId ? aNodes.find((n) => !n.self && n.nodeId === dSelfId) : undefined;
                        const aOnD = dNodes.find((n) => !n.self && n.nodeId === 'studio');
                        const aLetsD = dOnA ? (dOnA.peerControlsThis ?? true) : false;
                        const dLetsA = aOnD ? (aOnD.peerControlsThis ?? true) : false;
                        const actual = !dOnA && !aOnD ? 'none'
                            : (aLetsD && dLetsA) ? 'both'
                            : dLetsA ? 'studio-to-fresh'
                            : aLetsD ? 'fresh-to-studio'
                            : 'none';
                        if (actual === expected && (expected === 'none' || dSelfId)) {
                            say(`verified real agents studio/fresh(${dSelfId ?? 'null'}) link = ${actual}`);
                            writeFileSync(join(shots, '.step-answer'), `ok:${actual}:${dSelfId ?? ''}`);
                            return;
                        }
                    } catch {}
                    await sleep(500);
                }
                const msg = `link between studio and fresh agent never became ${expected}`;
                writeFileSync(join(shots, '.step-answer'), `err:${msg}`);
                fail(new Error(msg));
            })();
        }
        else if (line.includes('HERMIT_STEP stop-c')) {
            stop('agent-c');
            say('stopped agent c (laptop)');
        } else if (line.includes('HERMIT_STEP start-c')) {
            startAgent('c');
            say('started agent c (laptop)');
        } else if (line.includes('HERMIT_STEP appearance ')) {
            const mode = line.split('HERMIT_STEP appearance ')[1].trim();
            simctl('ui', udid, 'appearance', mode);
            writeFileSync(join(shots, '.step-answer'), 'ok');
            say(`simulator appearance -> ${mode}`);
        } else if (line.includes('HERMIT_STEP check-link ')) {
            const expected = line.split('HERMIT_STEP check-link ')[1].trim();
            (async () => {
                for (let waited = 0; waited < 60; waited++) {
                    try {
                        const aNodes = (await api('a', 'GET', '/v0/mesh/nodes')).nodes;
                        const cNodes = (await api('c', 'GET', '/v0/mesh/nodes')).nodes;
                        const cOnA = aNodes.find((n) => !n.self && n.nodeId === 'laptop');
                        const aOnC = cNodes.find((n) => !n.self && n.nodeId === 'studio');
                        const aLetsC = cOnA ? (cOnA.peerControlsThis ?? true) : false;
                        const cLetsA = aOnC ? (aOnC.peerControlsThis ?? true) : false;
                        const actual = !cOnA && !aOnC ? 'none'
                            : (aLetsC && cLetsA) ? 'both'
                            : cLetsA ? 'studio-to-laptop'
                            : aLetsC ? 'laptop-to-studio'
                            : 'none';
                        if (actual === expected) {
                            say(`verified real agents studio/laptop link = ${actual}`);
                            writeFileSync(join(shots, '.step-answer'), `ok:${actual}`);
                            return;
                        }
                    } catch {}
                    await sleep(500);
                }
                const msg = `link between studio and laptop never became ${expected}`;
                writeFileSync(join(shots, '.step-answer'), `err:${msg}`);
                fail(new Error(msg));
            })();
        } else if (line.includes('HERMIT_STEP work')) work().catch(fail);
        else if (line.includes('HERMIT_STEP bible-disconnect') || line.includes('HERMIT_STEP bible-reconnect')) {
            const answer = (text) => writeFileSync(join(shots, '.step-answer'), text);
            const connect = line.includes('bible-reconnect');
            api('a', 'PUT', '/v0/bible', { remote: connect ? `file://${BARE}` : null }).then((done) => {
                say(`the Bible on the computer: ${done.bible.state}${connect ? '' : ' (disconnected)'}`);
                answer('ok');
            }, (error) => {
                answer(error.message);
                fail(error);
            });
        }
        else if (line.includes('HERMIT_STEP chat-quote')) {
            // The scripted model quotes what it was sent, its lines and all.
            const answer = (text) => writeFileSync(join(shots, '.step-answer'), text);
            const id = `proof${randomBytes(6).toString('hex').replace(/[0-9]/g, (digit) => 'abcdefghij'[Number(digit)])}`;
            api('a', 'POST', '/v0/agents/proofbiblechat/send', { id, text: 'Notes for the trip:\n\n> Pack light.\n> Take the train.\n\nWhat else?', mode: MODE }).then(() => answer('ok'), (error) => {
                answer(error.message);
                fail(error);
            });
        }
        else if (line.includes('HERMIT_STEP files-put ') || line.includes('HERMIT_STEP chat-attach ')) {
            const [step, name] = line.split('HERMIT_STEP ')[1].trim().split(' ');
            const answer = (text) => writeFileSync(join(shots, '.step-answer'), text);
            const done = step === 'files-put' ? Promise.resolve().then(() => filesPut(udid, name)) : chatAttach(name);
            done.then(() => answer('ok'), (error) => {
                answer(error.message);
                fail(error);
            });
        }
        else if (line.includes('HERMIT_STEP chat-landed ') || line.includes('HERMIT_STEP task-landed ')) {
            const [step, ...words] = line.split('HERMIT_STEP ')[1].trim().split(' ');
            const answer = (text) => writeFileSync(join(shots, '.step-answer'), text);
            shareLanded(step === 'chat-landed' ? 'chat' : 'task', words.join(' ')).then(() => answer('ok'), (error) => {
                answer(error.message);
                fail(error);
            });
        }
        else if (line.includes('HERMIT_STEP bible-')) {
            // The test waits for the step's answer in a file beside the screens.
            const [step, argument] = line.split('HERMIT_STEP ')[1].trim().split(' ');
            const answer = (text) => writeFileSync(join(shots, '.step-answer'), text);
            const done = step === 'bible-change' ? bibleChange(argument) : bibleLanded(step === 'bible-landed-file' ? '' : argument);
            done.then(() => answer('ok'), (error) => {
                answer(error.message);
                fail(error);
            });
        }
        else if (line.includes('HERMIT_STEP linked-stop')) {
            stop('agent-b');
            say('stopped the linked agent');
        } else if (line.includes('HERMIT_STEP linked-start')) {
            startAgent('b');
            say('started the linked agent');
        } else if (line.includes('HERMIT_SHOT ')) {
            const name = line.split('HERMIT_SHOT ')[1].trim();
            simctl('io', udid, 'screenshot', join(shots, `${name}.png`));
            say(`saved ${join(shots, `${name}.png`)}`);
        } else if (line.includes('HERMIT_NOTE ')) say(line.split('HERMIT_NOTE ')[1].trim());
        else if (/^Test Case .* (passed|failed)|error:|\*\* TEST/.test(line)) say(line.trim());
    }
    const status = await closed;
    closeSync(log);
    if (status !== 0 || failed) throw new Error(`${test} failed (xcodebuild ${status}); see ${join(WORK, 'logs', `${test}.log`)}`);
}

const commands = { up, down, run, projects, bible, share, _proxy: serveProxy, _proxy_c: serveProxyC, _proxy_d: serveProxyD, _model: serveModel };
const command = commands[process.argv[2]];
if (!command) {
    console.error('usage: phone-proof.mjs up --agent <dir> | run --udid <simulator> [--shots <dir>] [--fresh] [--dd <dir>] | projects --udid <simulator> [--shots <dir>] [--fresh] [--only <tests>] | bible --udid <simulator> [--shots <dir>] [--fresh] [--only <tests>] | share --udid <simulator> [--shots <dir>] [--baseline <Hermit.app>] [--keep] [--only <tests>] | down [--clean]');
    process.exit(2);
}
Promise.resolve(command()).catch((error) => {
    console.error(`proof: ${error.message}`);
    process.exit(1);
});
