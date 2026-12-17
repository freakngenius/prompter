// Lifecycle checks for the built Mac app. Each test runs the real "Prompter Remote" binary with
// no window (PROMPTER_REMOTE_HEADLESS) on test ports with a scratch data folder, then checks what
// the app reports (PROMPTER_REMOTE_STATE_FILE) and what is left running afterwards. The user's own
// remote on 4848/4849 and his data folder are never touched.
//
// Run: Scripts/test-mac.sh app   (it builds build/mac.noindex/Prompter Remote.app first)

import assert from 'node:assert/strict';
import { execFileSync, spawn, spawnSync } from 'node:child_process';
import fs from 'node:fs';
import http from 'node:http';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

const ROOT = fileURLToPath(new URL('../../../', import.meta.url));
const APP = process.env.PROMPTER_REMOTE_APP || path.join(ROOT, 'build', 'mac.noindex', 'Prompter Remote.app');
const BIN = path.join(APP, 'Contents', 'MacOS', 'Prompter Remote');
const SERVER = path.join(ROOT, 'remote', 'server.mjs');
const PAGE_PORT = Number(process.env.PROMPTER_REMOTE_TEST_PORT) || 4878;
const LINK_PORT = PAGE_PORT + 1;
const PAGE = `http://127.0.0.1:${PAGE_PORT}`;
const JARGON = /EADDRINUSE|ECONNREFUSED|ECONNRESET|errno|stdin|\bSIG[A-Z]{3,}\b/;

assert.ok(fs.existsSync(BIN), `No app at ${APP}. Build it first: Scripts/build-mac.sh --no-install`);

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

/** Polls `check` until it returns something truthy; `describe` is only asked when time runs out. */
async function waitFor(describe, check, ms = 5000) {
  const deadline = Date.now() + ms;
  for (;;) {
    const value = await check();
    if (value) return value;
    if (Date.now() > deadline) assert.fail(`Timed out after ${ms} ms waiting for ${describe()}`);
    await sleep(50);
  }
}

function listening(port) {
  return new Promise((resolve) => {
    const socket = net.connect({ host: '127.0.0.1', port });
    socket.once('connect', () => {
      socket.destroy();
      resolve(true);
    });
    socket.once('error', () => resolve(false));
  });
}

async function portsFree() {
  return !(await listening(PAGE_PORT)) && !(await listening(LINK_PORT));
}

/** Each test starts from nothing listening, so a leftover from the test before fails here. */
function freshPorts() {
  return waitFor(
    () => `ports ${PAGE_PORT} and ${LINK_PORT} to be free before the test (an earlier test or another program still holds one)`,
    portsFree,
    4000,
  );
}

function get(target) {
  return new Promise((resolve) => {
    const req = http.get(
      { host: '127.0.0.1', port: PAGE_PORT, path: target, headers: { Host: `127.0.0.1:${PAGE_PORT}` }, timeout: 1500 },
      (res) => {
        let body = '';
        res.setEncoding('utf8');
        res.on('data', (chunk) => (body += chunk));
        res.on('end', () => resolve({ status: res.statusCode, body }));
      },
    );
    req.on('timeout', () => req.destroy());
    req.on('error', () => resolve(null));
  });
}

async function isRemote() {
  const res = await get('/api/health');
  if (res?.status !== 200) return false;
  try {
    return JSON.parse(res.body).app === 'prompter-remote';
  } catch {
    return false;
  }
}

function ps(field, pid) {
  try {
    return execFileSync('ps', ['-o', `${field}=`, '-p', String(pid)], { encoding: 'utf8' }).trim();
  } catch {
    return '';
  }
}

/** A process that has exited but is not yet collected still has a pid, so that counts as gone. */
function alive(pid) {
  const stat = ps('stat', pid);
  return stat !== '' && !stat.startsWith('Z');
}

const commandOf = (pid) => ps('command', pid);
const parentOf = (pid) => Number(ps('ppid', pid));

function childrenOf(pid) {
  try {
    return execFileSync('pgrep', ['-P', String(pid)], { encoding: 'utf8' }).split('\n').filter(Boolean).map(Number);
  } catch {
    return []; // pgrep exits 1 when there are none
  }
}

const remotesStartedBy = (pid) => childrenOf(pid).filter((child) => /server\.mjs/.test(commandOf(child)));

function environment(extra) {
  const env = {};
  for (const [key, value] of Object.entries(process.env)) {
    if (!key.startsWith('PROMPTER_REMOTE_')) env[key] = value;
  }
  for (const [key, value] of Object.entries(extra)) {
    if (value !== undefined) env[key] = value;
  }
  return env;
}

function launchApp(t, extra = {}, bin = BIN) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'prompter-mac-test-'));
  const stateFile = path.join(dir, 'state.jsonl');
  const logFile = path.join(dir, 'server.log');
  const started = Date.now();
  const child = spawn(bin, [], {
    env: environment({
      PROMPTER_REMOTE_HEADLESS: '1',
      PROMPTER_REMOTE_PORT: String(PAGE_PORT),
      PROMPTER_REMOTE_LAN_PORT: String(LINK_PORT),
      PROMPTER_REMOTE_DATA: path.join(dir, 'data'),
      PROMPTER_REMOTE_NO_BONJOUR: '1',
      PROMPTER_REMOTE_STATE_FILE: stateFile,
      PROMPTER_REMOTE_LOG: logFile,
      ...extra,
    }),
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  let printed = '';
  child.stdout.on('data', (data) => (printed += data));
  child.stderr.on('data', (data) => (printed += data));
  let gone = false;
  const exited = new Promise((resolve) =>
    child.once('exit', (code, signal) => {
      gone = true;
      resolve({ code, signal });
    }),
  );

  const events = () => {
    let text = '';
    try {
      text = fs.readFileSync(stateFile, 'utf8');
    } catch {
      return [];
    }
    const out = [];
    for (const line of text.split('\n')) {
      if (!line) continue;
      try {
        out.push(JSON.parse(line));
      } catch {
        // A line still being written; the next read has it whole.
      }
    }
    return out;
  };
  const story = () =>
    `the app reported ${JSON.stringify(events())}${gone ? ', has exited' : ''} and printed: ${printed.trim() || '(nothing)'}`;
  const waitEvent = (what, match, ms = 8000) => waitFor(() => `${what}; ${story()}`, () => events().find(match), ms);
  const isState = (state) => (event) => event.event === 'state' && event.state === state;

  const app = {
    child,
    pid: child.pid,
    started,
    exited,
    logFile,
    events,
    story,
    async running(ms) {
      const event = await waitEvent('the app to report a running remote', (e) => isState('running')(e) || isState('failed')(e), ms);
      assert.equal(event.state, 'running', `Expected a running remote, but ${story()}`);
      return event;
    },
    async failed(ms) {
      // The first failure after any earlier "running": a test may wait for the remote to die.
      return waitEvent('the app to report a failure', isState('failed'), ms);
    },
    pageLoaded: (ms) => waitEvent('the control page to finish loading in the window', (e) => e.event === 'page' && e.loaded === true, ms),
    /** What Quit does: SIGTERM takes the same path as Cmd-Q (applicationShouldTerminate). */
    async quit() {
      child.kill('SIGTERM');
      const end = await Promise.race([exited, sleep(5000).then(() => null)]);
      assert.ok(end, `The app did not exit within 5 s of being asked to quit; ${story()}`);
      return end;
    },
  };

  t.after(async () => {
    const started = events().filter((e) => isState('running')(e) && e.owned).map((e) => e.pid);
    if (!gone) child.kill('SIGKILL');
    await exited;
    // Keep one failing test from breaking the rest: its assertions have already been recorded.
    // SIGTERM first, so a remote that outlived the app still stops its Bonjour advertiser.
    await sleep(300);
    for (const pid of started) {
      if (!alive(pid)) continue;
      const signal = (name) => {
        try {
          process.kill(pid, name);
        } catch {}
      };
      signal('SIGTERM');
      for (let i = 0; i < 40 && alive(pid); i++) await sleep(50);
      if (alive(pid)) signal('SIGKILL');
    }
    fs.rmSync(dir, { recursive: true, force: true });
  });
  return app;
}

/** The remote as a person starts it by hand: `node remote/server.mjs`. */
async function startTerminalRemote(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'prompter-mac-test-remote-'));
  const child = spawn(process.execPath, [SERVER], {
    env: environment({
      PROMPTER_REMOTE_PORT: String(PAGE_PORT),
      PROMPTER_REMOTE_LAN_PORT: String(LINK_PORT),
      PROMPTER_REMOTE_DATA: dir,
      PROMPTER_REMOTE_NO_BONJOUR: '1',
    }),
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  child.stdout.resume();
  child.stderr.resume();
  let gone = false;
  const exited = new Promise((resolve) =>
    child.once('exit', (code, signal) => {
      gone = true;
      resolve({ code, signal });
    }),
  );
  t.after(async () => {
    if (!gone) child.kill('SIGKILL');
    await exited;
    fs.rmSync(dir, { recursive: true, force: true });
  });
  await waitFor(() => 'a remote started from the command line to answer', isRemote, 5000);
  return { child, exited, stillRunning: () => !gone };
}

function assertPlainWords(failure) {
  assert.equal(typeof failure.title, 'string');
  assert.equal(typeof failure.detail, 'string');
  assert.ok(failure.title.trim().length > 0, 'the failure has a title');
  assert.ok(failure.detail.trim().length > 0, 'the failure says what to do');
  assert.doesNotMatch(`${failure.title} ${failure.detail}`, JARGON, 'the message is in plain words');
}

test('opening the app starts the remote and shows the page', { timeout: 30000 }, async (t) => {
  await freshPorts();
  const app = launchApp(t);
  const running = await app.running();
  assert.equal(running.owned, true);
  assert.equal(running.url, `${PAGE}/`);
  const loaded = await app.pageLoaded();
  const took = Date.now() - app.started;
  assert.ok(took <= 5000, `The page was up ${took} ms after opening; the limit is 5000 ms`);
  assert.ok(String(loaded.url).startsWith(PAGE), `the window shows ${loaded.url}`);
  assert.equal(await isRemote(), true, 'the page address answers');
  const page = await get('/');
  assert.equal(page?.status, 200);
  assert.match(page.body, /<title>/i);
  assert.equal(parentOf(running.pid), app.pid, 'the remote is the app’s own child');
  assert.match(commandOf(running.pid), /server\.mjs/);
  assert.match(fs.readFileSync(app.logFile, 'utf8'), /Prompter remote is running/, 'the remote’s output goes to the log');
});

test('quitting the app stops the remote it started', { timeout: 30000 }, async (t) => {
  await freshPorts();
  const app = launchApp(t);
  const { pid } = await app.running();
  await app.pageLoaded();
  const asked = Date.now();
  const end = await app.quit();
  const took = Date.now() - asked;
  assert.equal(end.code, 0, `the app exits cleanly; ${app.story()}`);
  assert.ok(took <= 3000, `Quitting took ${took} ms; the limit is 3000 ms`);
  assert.equal(alive(pid), false, `the remote (pid ${pid}) is gone when the app has quit`);
  assert.equal(await portsFree(), true, 'nothing listens on either port when the app has quit');
  assert.deepEqual(app.events().at(-1), { event: 'quit' });
});

test('a force quit of the app takes the remote with it', { timeout: 30000 }, async (t) => {
  await freshPorts();
  const app = launchApp(t);
  const { pid } = await app.running();
  await app.pageLoaded();
  app.child.kill('SIGKILL');
  await app.exited;
  await waitFor(
    () => `the remote (pid ${pid}) to stop and both ports to be free within 3 s of a force quit`,
    async () => !alive(pid) && (await portsFree()),
    3000,
  );
});

test('no Bonjour advertiser is left behind by a quit or a force quit', { timeout: 60000 }, async (t) => {
  for (const how of ['SIGTERM', 'SIGKILL']) {
    await freshPorts();
    const app = launchApp(t, { PROMPTER_REMOTE_NO_BONJOUR: undefined });
    const { pid } = await app.running();
    const advertiser = await waitFor(
      () => `the remote to start advertising with dns-sd; its children are ${JSON.stringify(childrenOf(pid).map(commandOf))}`,
      () => childrenOf(pid).find((child) => /dns-sd/.test(commandOf(child))),
      4000,
    );
    app.child.kill(how);
    await app.exited;
    await waitFor(
      () => `the advertiser (pid ${advertiser}) and the remote (pid ${pid}) to be gone within 3 s of ${how}`,
      async () => !alive(advertiser) && !alive(pid) && (await portsFree()),
      3000,
    );
  }
});

test('with a remote already running, the app shows that one and leaves it running', { timeout: 30000 }, async (t) => {
  await freshPorts();
  const terminal = await startTerminalRemote(t);
  const app = launchApp(t);
  const running = await app.running();
  assert.equal(running.owned, false, 'the app joined the remote that was there');
  await app.pageLoaded();
  assert.deepEqual(remotesStartedBy(app.pid), [], 'the app started no second remote');
  const end = await app.quit();
  assert.equal(end.code, 0);
  assert.equal(terminal.stillRunning(), true, 'the remote from the command line is still running after the app quit');
  assert.equal(await isRemote(), true, 'and it still answers');
  terminal.child.kill('SIGINT');
  assert.equal((await terminal.exited).code, 0);
});

test('when the remote it joined stops, the app says so', { timeout: 30000 }, async (t) => {
  await freshPorts();
  const terminal = await startTerminalRemote(t);
  const app = launchApp(t);
  assert.equal((await app.running()).owned, false);
  terminal.child.kill('SIGINT');
  await terminal.exited;
  const failure = await app.failed(10000);
  assert.equal(failure.reason, 'joinedRemoteStopped');
  assertPlainWords(failure);
  assert.equal(alive(app.pid), true, 'the app stays open to show the message');
  assert.equal((await app.quit()).code, 0);
});

test('when the remote it started dies, the app says so and nothing is left listening', { timeout: 30000 }, async (t) => {
  await freshPorts();
  const app = launchApp(t);
  const { pid } = await app.running();
  await app.pageLoaded();
  process.kill(pid, 'SIGKILL');
  const failure = await app.failed(5000);
  assert.equal(failure.reason, 'remoteStopped');
  assertPlainWords(failure);
  assert.equal(alive(app.pid), true, 'the app stays open to show the message');
  await waitFor(() => 'both ports to be free after the remote died', portsFree, 3000);
  assert.equal((await app.quit()).code, 0);
});

test('another program on the page port is reported in plain words', { timeout: 30000 }, async (t) => {
  await freshPorts();
  const other = http.createServer((req, res) => {
    res.writeHead(404);
    res.end('{}');
  });
  await new Promise((resolve) => other.listen(PAGE_PORT, '127.0.0.1', resolve));
  t.after(() => {
    other.closeAllConnections();
    return new Promise((resolve) => other.close(resolve));
  });
  const app = launchApp(t);
  const failure = await app.failed();
  assert.equal(failure.reason, 'pagePortTaken');
  assertPlainWords(failure);
  assert.ok(`${failure.title} ${failure.detail}`.includes(String(PAGE_PORT)), 'the message names the port');
  assert.deepEqual(remotesStartedBy(app.pid), [], 'the app started nothing');
  assert.equal(await listening(LINK_PORT), false);
  assert.equal((await app.quit()).code, 0);
  assert.equal(await listening(PAGE_PORT), true, 'the other program is left alone');
});

test('another program on the iPad port is reported in plain words', { timeout: 30000 }, async (t) => {
  await freshPorts();
  const other = net.createServer((socket) => socket.destroy());
  await new Promise((resolve, reject) => {
    other.once('error', reject);
    other.listen({ port: LINK_PORT, host: '::', ipv6Only: false }, resolve);
  });
  t.after(() => new Promise((resolve) => other.close(resolve)));
  const app = launchApp(t);
  const failure = await app.failed();
  assert.equal(failure.reason, 'linkPortTaken');
  assertPlainWords(failure);
  assert.ok(`${failure.title} ${failure.detail}`.includes(String(LINK_PORT)), 'the message names the port');
  assert.deepEqual(remotesStartedBy(app.pid), [], 'no remote is left running');
  assert.equal(await listening(PAGE_PORT), false, 'the page port is not held either');
  assert.equal((await app.quit()).code, 0);
});

test('opened from the Dock, where the PATH has no Node in it, the app still finds Node', { timeout: 30000 }, async (t) => {
  await freshPorts();
  // What launchd gives an app opened from Finder, the Dock or Spotlight.
  const app = launchApp(t, { PATH: '/usr/bin:/bin:/usr/sbin:/sbin' });
  const running = await app.running();
  assert.equal(running.owned, true);
  await app.pageLoaded();
  assert.equal((await app.quit()).code, 0);
});

test('a Mac without Node is told so', { timeout: 30000 }, async (t) => {
  await freshPorts();
  const app = launchApp(t, { PROMPTER_REMOTE_NODE: path.join(os.tmpdir(), 'prompter-no-such-node', 'node') });
  const failure = await app.failed();
  assert.equal(failure.reason, 'nodeMissing');
  assertPlainWords(failure);
  assert.match(`${failure.title} ${failure.detail}`, /Node/, 'the message names Node');
  assert.equal(await portsFree(), true);
  assert.equal((await app.quit()).code, 0);
});

test('the installer refuses to replace the app while it is open', { timeout: 120000 }, async (t) => {
  await freshPorts();
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'prompter-mac-test-install-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const installed = path.join(dir, 'Prompter Remote.app');
  execFileSync('ditto', [APP, installed]);
  const installedBin = path.join(installed, 'Contents', 'MacOS', 'Prompter Remote');
  const app = launchApp(t, {}, installedBin);
  await app.running();
  const before = { installed: fs.statSync(installedBin).ino, built: fs.statSync(BIN).ino };
  const run = spawnSync(path.join(ROOT, 'Scripts', 'build-mac.sh'), [], {
    env: environment({ PROMPTER_APP_DIR: dir }),
    encoding: 'utf8',
    timeout: 100000,
  });
  assert.equal(run.status, 1, `the installer exits 1 while the app is open; it printed: ${run.stdout}${run.stderr}`);
  assert.match(run.stdout, /Prompter Remote is open\. Quit it/);
  assert.equal(fs.statSync(installedBin).ino, before.installed, 'the open app was not replaced');
  assert.equal(fs.statSync(BIN).ino, before.built, 'it said so before building anything');
  assert.equal(alive(app.pid), true, 'the open app keeps running');
  assert.equal((await app.quit()).code, 0);
});

test('the bundle carries the current remote, its page and a valid signature', () => {
  const resources = path.join(APP, 'Contents', 'Resources');
  const same = (rel) =>
    assert.ok(
      fs.readFileSync(path.join(resources, 'remote', rel)).equals(fs.readFileSync(path.join(ROOT, 'remote', rel))),
      `remote/${rel} in the app is not the current one: rebuild with Scripts/build-mac.sh`,
    );
  same('server.mjs');
  for (const name of fs.readdirSync(path.join(ROOT, 'remote', 'public'))) {
    if (!name.startsWith('.')) same(path.join('public', name));
  }
  const plist = JSON.parse(
    execFileSync('plutil', ['-convert', 'json', '-o', '-', path.join(APP, 'Contents', 'Info.plist')], { encoding: 'utf8' }),
  );
  assert.equal(plist.CFBundleIdentifier, 'com.example.prompter-remote');
  assert.equal(plist.CFBundleName, 'Prompter Remote');
  assert.equal(plist.NSAppTransportSecurity?.NSAllowsLocalNetworking, true);
  assert.ok(plist.NSLocalNetworkUsageDescription, 'the Local Network prompt has its explanation');
  assert.ok(fs.existsSync(path.join(resources, `${plist.CFBundleIconFile}.icns`)), 'the icon is in the bundle');
  execFileSync('codesign', ['--verify', '--strict', APP], { stdio: 'pipe' }); // throws when the signature is bad
});
