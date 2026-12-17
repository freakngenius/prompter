import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import crypto from 'node:crypto';
import { once } from 'node:events';
import fs from 'node:fs';
import http from 'node:http';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { createRemote, LineSplitter, proofFor } from '../server.mjs';

const SERVER = fileURLToPath(new URL('../server.mjs', import.meta.url));

function tempDir(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'prompter-remote-test-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  return dir;
}

async function startRemote(t, options = {}) {
  const dataDir = options.dataDir ?? tempDir(t);
  const logs = [];
  const remote = createRemote({
    httpPort: 0,
    lanPort: 0,
    dataDir,
    bonjour: false,
    serverName: 'Test Mac',
    log: (line) => logs.push(line),
  });
  const ports = await remote.start();
  t.after(() => remote.stop());
  return { remote, dataDir, logs, ...ports };
}

/** A stand-in for Prompter on the iPad, speaking the LAN protocol over TCP. */
class Pad {
  static async connect(port) {
    const socket = net.connect({ host: '127.0.0.1', port });
    await once(socket, 'connect');
    return new Pad(socket);
  }

  constructor(socket) {
    this.socket = socket;
    this.splitter = new LineSplitter();
    this.inbox = [];
    this.waiters = new Set();
    this.closed = new Promise((resolve) => socket.once('close', resolve));
    socket.on('error', () => {});
    socket.on('data', (chunk) => {
      for (const line of this.splitter.push(chunk)) {
        const msg = JSON.parse(line);
        if (msg.t === 'ping') this.send({ t: 'pong' });
        this.inbox.push(msg);
        for (const waiter of this.waiters) waiter();
      }
    });
  }

  send(...messages) {
    this.socket.write(messages.map((m) => `${JSON.stringify(m)}\n`).join(''));
  }

  next(type, timeout = 2000) {
    return new Promise((resolve, reject) => {
      const check = () => {
        const index = this.inbox.findIndex((m) => m.t === type);
        if (index === -1) return false;
        finish();
        resolve(this.inbox.splice(index, 1)[0]);
        return true;
      };
      const finish = () => {
        clearTimeout(timer);
        this.waiters.delete(check);
      };
      const timer = setTimeout(() => {
        finish();
        reject(new Error(`no "${type}" within ${timeout} ms`));
      }, timeout);
      if (!check()) this.waiters.add(check);
    });
  }

  close() {
    this.socket.destroy();
    return this.closed;
  }
}

/** Answers the challenge; `extra` messages ride in the same write as the hello. */
async function hello(pad, device, { token, name = 'Test iPad', extra = [] } = {}) {
  const challenge = await pad.next('challenge');
  const nonce = crypto.randomBytes(16).toString('base64');
  const msg = { t: 'hello', v: 1, device, name, nonce };
  if (token) msg.proof = proofFor(token, 'client', challenge.nonce, device);
  pad.send(msg, ...extra);
  return { challenge, nonce };
}

function request(port, { method = 'GET', target = '/', headers = {}, body } = {}) {
  return new Promise((resolve, reject) => {
    const req = http.request(
      { host: '127.0.0.1', port, method, path: target, headers: { Host: `127.0.0.1:${port}`, ...headers } },
      (res) => {
        const chunks = [];
        res.on('data', (chunk) => chunks.push(chunk));
        res.on('end', () => {
          const text = Buffer.concat(chunks).toString('utf8');
          let json = null;
          try {
            json = JSON.parse(text);
          } catch {}
          resolve({ status: res.statusCode, headers: res.headers, text, json });
        });
      },
    );
    req.on('error', reject);
    req.end(body === undefined ? undefined : typeof body === 'string' ? body : JSON.stringify(body));
  });
}

const post = (port, target, body, headers = {}) =>
  request(port, { method: 'POST', target, body, headers: { 'Content-Type': 'application/json', ...headers } });

/** The page's event stream; each event type is read in order, independently of the others. */
function openEvents(t, port) {
  const seen = [];
  const cursor = {};
  const waiters = new Set();
  const req = http.get({ host: '127.0.0.1', port, path: '/api/events', headers: { Host: `127.0.0.1:${port}` } }, (res) => {
    res.setEncoding('utf8');
    let buffer = '';
    res.on('data', (chunk) => {
      buffer += chunk;
      let end = buffer.indexOf('\n\n');
      while (end !== -1) {
        const block = buffer.slice(0, end);
        buffer = buffer.slice(end + 2);
        let event = null;
        let data = null;
        for (const line of block.split('\n')) {
          if (line.startsWith('event: ')) event = line.slice(7);
          if (line.startsWith('data: ')) data = line.slice(6);
        }
        if (event && data !== null) {
          seen.push({ event, data: JSON.parse(data) });
          for (const waiter of waiters) waiter();
        }
        end = buffer.indexOf('\n\n');
      }
    });
  });
  req.on('error', () => {});
  t.after(() => req.destroy());
  return {
    until(event, predicate = () => true, timeout = 2000) {
      return new Promise((resolve, reject) => {
        const check = () => {
          for (let i = cursor[event] ?? 0; i < seen.length; i++) {
            if (seen[i].event === event && predicate(seen[i].data)) {
              cursor[event] = i + 1;
              finish();
              resolve(seen[i].data);
              return true;
            }
          }
          return false;
        };
        const finish = () => {
          clearTimeout(timer);
          waiters.delete(check);
        };
        const timer = setTimeout(() => {
          finish();
          reject(new Error(`no "${event}" event matched within ${timeout} ms`));
        }, timeout);
        if (!check()) waiters.add(check);
      });
    },
  };
}

async function pairNewPad(t, env, device = 'device-1') {
  const pad = await Pad.connect(env.lanPort);
  t.after(() => pad.close());
  await hello(pad, device);
  await pad.next('pending');
  assert.equal((await post(env.httpPort, '/api/allow', { device })).status, 200);
  const { token } = await pad.next('paired');
  return { pad, token };
}

async function reconnect(t, env, device, token) {
  const pad = await Pad.connect(env.lanPort);
  t.after(() => pad.close());
  const { challenge, nonce } = await hello(pad, device, { token });
  const welcome = await pad.next('welcome');
  return { pad, challenge, nonce, welcome };
}

function runCli(t, env, until, { stdin = 'ignore' } = {}) {
  return new Promise((resolve) => {
    const child = spawn(process.execPath, [SERVER], {
      env: { ...process.env, PROMPTER_REMOTE_NO_BONJOUR: '1', PROMPTER_REMOTE_DATA: tempDir(t), ...env },
      stdio: [stdin, 'pipe', 'pipe'],
    });
    let out = '';
    let err = '';
    let reached = false;
    child.stdout.on('data', (data) => {
      out += data;
      // Once only: the remote prints more lines after the one waited for.
      if (until && !reached && out.includes(until.text)) {
        reached = true;
        until.then(child);
      }
    });
    child.stderr.on('data', (data) => {
      err += data;
    });
    const timer = setTimeout(() => child.kill('SIGKILL'), 8000);
    child.on('close', (code, signal) => {
      clearTimeout(timer);
      resolve({ code, signal, out, err });
    });
  });
}

async function freePort() {
  const server = net.createServer();
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const { port } = server.address();
  await new Promise((resolve) => server.close(resolve));
  return port;
}

test('the page and its API answer only on this Mac', async (t) => {
  const { httpPort: port } = await startRemote(t);
  const health = await request(port, { target: '/api/health' });
  assert.equal(health.status, 200);
  assert.deepEqual(health.json, { app: 'prompter-remote', version: 1 });
  assert.equal((await request(port, { target: '/api/health', headers: { Host: `localhost:${port}` } })).status, 200);
  assert.equal((await request(port, { target: '/api/health', headers: { Host: 'evil.example' } })).status, 403, 'a renamed host is refused');
  assert.equal((await request(port, { target: '/api/health', headers: { Host: `127.0.0.1:${port + 1}` } })).status, 403);
  assert.equal((await request(port, { target: '/api/health', headers: { Origin: 'http://evil.example' } })).status, 403);
  assert.equal((await request(port, { target: '/api/health', headers: { Origin: `http://127.0.0.1:${port}` } })).status, 200);
  assert.equal((await post(port, '/api/command', { t: 'play' }, { Origin: 'https://evil.example' })).status, 403);
  assert.equal((await post(port, '/api/command', { t: 'play' }, { 'Sec-Fetch-Site': 'cross-site' })).status, 403);
  const form = await request(port, { method: 'POST', target: '/api/command', body: '{"t":"play"}', headers: { 'Content-Type': 'text/plain' } });
  assert.equal(form.status, 415, 'a plain form post from another site cannot reach the API');

  const page = await request(port, { target: '/' });
  assert.equal(page.status, 200);
  assert.match(page.headers['content-type'], /^text\/html/);
  assert.match(page.headers['content-security-policy'], /default-src 'self'/);
  assert.equal(page.headers['x-content-type-options'], 'nosniff');
  assert.match(page.text, /Prompter remote/);
  for (const asset of ['/app.js', '/canvas.js', '/markdown.js', '/style.css']) {
    assert.equal((await request(port, { target: asset })).status, 200, asset);
  }
  assert.equal((await request(port, { target: '/server.mjs' })).status, 404, 'only the page files are served');
  assert.equal((await request(port, { target: '/../server.mjs' })).status, 404);
});

test('a new iPad gets nothing until it is allowed on the page', async (t) => {
  const env = await startRemote(t);
  const events = openEvents(t, env.httpPort);
  await events.until('state');

  const pad = await Pad.connect(env.lanPort);
  t.after(() => pad.close());
  const status = { t: 'status', running: true, listening: false, mode: 'fixed', speed: 50, fontSize: 60, align: 'center', flipH: true, flipV: false, glass: true, words: 3 };
  const { challenge } = await hello(pad, 'device-1', {
    name: 'Studio iPad',
    extra: [status, { t: 'script', text: 'sent too early', at: Date.now() }],
  });
  assert.equal(challenge.v, 1);
  assert.equal(challenge.name, 'Test Mac');
  assert.equal(challenge.server, env.remote.serverId);
  assert.equal(Buffer.from(challenge.nonce, 'base64').length, 16);
  await pad.next('pending');

  const asking = await events.until('state', (s) => s.pending.length === 1);
  assert.equal(asking.pending[0].id, 'device-1');
  assert.equal(asking.pending[0].name, 'Studio iPad');
  assert.equal(asking.device, null);
  assert.equal((await post(env.httpPort, '/api/command', { t: 'play' })).status, 409, 'nothing to steer yet');

  assert.equal((await post(env.httpPort, '/api/allow', { device: 'device-1' })).status, 200);
  const { token } = await pad.next('paired');
  assert.equal(Buffer.from(token, 'base64').length, 32);
  const connected = await events.until('state', (s) => s.device !== null);
  assert.deepEqual(connected.device, { id: 'device-1', name: 'Studio iPad' });
  assert.deepEqual(connected.pending, []);
  assert.equal(connected.status, null, 'what the iPad said before Allow was dropped');

  pad.send({ ...status, running: false, mode: 'speech', fontSize: 72 });
  const reported = await events.until('state', (s) => s.status !== null);
  assert.equal(reported.status.fontSize, 72);
  assert.equal(reported.status.mode, 'speech');
  assert.equal(reported.status.box, null, 'an iPad app from before the canvas reports no box');
  assert.equal(reported.status.screen, null);

  const box = { left: 0.1, top: 0.2, right: 0.7, bottom: 0.9, line: 0.25 };
  pad.send({ ...status, screen: { w: 1366, h: 1024 }, lineHeight: 82, box, boxCustom: true });
  const glass = await events.until('state', (s) => s.status?.box !== null);
  assert.deepEqual(glass.status.screen, { w: 1366, h: 1024 });
  assert.equal(glass.status.lineHeight, 82);
  assert.deepEqual(glass.status.box, box);
  assert.equal(glass.status.boxCustom, true);
  pad.send({ ...status, screen: { w: -1, h: 1024 }, box: { ...box, left: 0.9 } });
  const garbled = await events.until('state', (s) => s.status?.box === null);
  assert.equal(garbled.status.screen, null, 'a malformed screen size is dropped');

  pad.send({ t: 'script', text: 'Line one\nLine two', at: 1000 });
  assert.deepEqual(await events.until('script', (s) => s !== null), { text: 'Line one\nLine two', at: 1000 });

  for (const command of [
    { t: 'play' },
    { t: 'pause' },
    { t: 'top' },
    { t: 'lines', by: -1 },
    { t: 'seek', at: 9 },
    { t: 'set', speed: 60, flipH: false },
    { t: 'set', box: { left: 0.1, top: 0.2, right: 0.7, bottom: 0.9, line: 0.25 } },
    { t: 'set', box: null },
  ]) {
    assert.equal((await post(env.httpPort, '/api/command', command)).status, 200, JSON.stringify(command));
    assert.deepEqual(await pad.next(command.t), command);
  }
  const bad = await post(env.httpPort, '/api/command', { t: 'set', speed: 500 });
  assert.equal(bad.status, 400);
  assert.match(bad.json.error, /Speed/);

  pad.send({ t: 'pos', line: [9, 17], spoken: 4 });
  assert.deepEqual(await events.until('pos', (p) => p !== null), { line: [9, 17], spoken: 4 });

  const file = path.join(env.dataDir, 'remote.json');
  assert.equal(fs.statSync(file).mode & 0o777, 0o600, 'the token file is private');
  assert.equal(JSON.parse(fs.readFileSync(file, 'utf8')).devices['device-1'].token, token);
});

test('a paired iPad reconnects with its token and can check the Mac', async (t) => {
  const env = await startRemote(t);
  const events = openEvents(t, env.httpPort);
  const first = await pairNewPad(t, env);
  await events.until('state', (s) => s.device !== null);
  await first.pad.close();
  await events.until('state', (s) => s.device === null);

  const { challenge, nonce, welcome } = await reconnect(t, env, 'device-1', first.token);
  assert.equal(welcome.proof, proofFor(first.token, 'server', nonce, challenge.server));
  const back = await events.until('state', (s) => s.device !== null);
  assert.deepEqual(back.pending, [], 'no second Allow');
});

test('a wrong proof is asked about like a new iPad', async (t) => {
  const env = await startRemote(t);
  const first = await pairNewPad(t, env);
  await first.pad.close();
  const pad = await Pad.connect(env.lanPort);
  t.after(() => pad.close());
  await hello(pad, 'device-1', { token: crypto.randomBytes(32).toString('base64') });
  await pad.next('pending');
});

test('Ignore turns an iPad away until the remote restarts', async (t) => {
  const env = await startRemote(t);
  const pad = await Pad.connect(env.lanPort);
  await hello(pad, 'stranger');
  await pad.next('pending');
  assert.equal((await post(env.httpPort, '/api/ignore', { device: 'stranger' })).status, 200);
  await pad.closed;
  const again = await Pad.connect(env.lanPort);
  await hello(again, 'stranger');
  await again.closed;
  assert.equal((await post(env.httpPort, '/api/allow', { device: 'stranger' })).status, 404);
});

test('a script loaded while the iPad is away reaches it when it reconnects', async (t) => {
  const env = await startRemote(t);
  const events = openEvents(t, env.httpPort);
  const first = await pairNewPad(t, env);
  await events.until('state', (s) => s.device !== null);
  first.pad.send({ t: 'script', text: 'old words', at: 1000 });
  await events.until('script', (s) => s?.text === 'old words');
  await first.pad.close();
  await events.until('state', (s) => s.device === null);

  const loaded = await post(env.httpPort, '/api/command', { t: 'load', text: 'new words' });
  assert.deepEqual(loaded.json, { ok: true, delivered: false });
  const { pad } = await reconnect(t, env, 'device-1', first.token);
  pad.send({ t: 'script', text: 'old words', at: 1000 });
  const load = await pad.next('load');
  assert.equal(load.text, 'new words');
  assert.ok(load.at > 1000);
});

test("an edit made on the iPad later replaces the Mac's copy", async (t) => {
  const env = await startRemote(t);
  const events = openEvents(t, env.httpPort);
  await post(env.httpPort, '/api/command', { t: 'load', text: 'mac copy' });
  await events.until('script', (s) => s?.text === 'mac copy');
  const { pad } = await pairNewPad(t, env);
  pad.send({ t: 'script', text: 'edited on the iPad', at: Date.now() + 60_000 });
  assert.equal((await events.until('script', (s) => s?.text !== 'mac copy')).text, 'edited on the iPad');
});

test('during a session the Mac follows whatever the iPad shows', async (t) => {
  const env = await startRemote(t);
  const events = openEvents(t, env.httpPort);
  const { pad } = await pairNewPad(t, env);
  pad.send({ t: 'script', text: 'first', at: 5000 });
  await events.until('script', (s) => s?.text === 'first');
  await post(env.httpPort, '/api/command', { t: 'load', text: 'second' });
  assert.equal((await pad.next('load')).text, 'second');
  await events.until('script', (s) => s?.text === 'second');
  // The iPad could not take the load, and says what it still shows.
  pad.send({ t: 'script', text: 'first', at: 5000 });
  await events.until('script', (s) => s?.text === 'first');
});

test('a newer connection from the iPad replaces the old one', async (t) => {
  const env = await startRemote(t);
  const first = await pairNewPad(t, env);
  await reconnect(t, env, 'device-1', first.token);
  await first.pad.closed;
});

test('the link drops a connection that does not speak the protocol', async (t) => {
  const env = await startRemote(t);
  const wrongFirst = await Pad.connect(env.lanPort);
  await wrongFirst.next('challenge');
  wrongFirst.send({ t: 'status' });
  await wrongFirst.closed;

  const endless = await Pad.connect(env.lanPort);
  await endless.next('challenge');
  endless.socket.write(Buffer.alloc(8 * 1024 * 1024 + 10, 0x61));
  await endless.closed;

  const pad = await Pad.connect(env.lanPort);
  t.after(() => pad.close());
  await pad.next('challenge');
  pad.socket.write('this is not json\n');
  pad.send({ t: 'hello', v: 1, device: 'device-9', name: 'iPad', nonce: 'abc' });
  await pad.next('pending');
});

test('pairing survives a restart of the remote', async (t) => {
  const dataDir = tempDir(t);
  const one = await startRemote(t, { dataDir });
  const { token, pad } = await pairNewPad(t, one);
  await pad.close();
  await one.remote.stop();

  const two = await startRemote(t, { dataDir });
  assert.equal(two.remote.serverId, one.remote.serverId);
  const { challenge, nonce, welcome } = await reconnect(t, two, 'device-1', token);
  assert.equal(welcome.proof, proofFor(token, 'server', nonce, challenge.server));
});

test('a damaged save file starts fresh and says why', async (t) => {
  const dataDir = tempDir(t);
  fs.writeFileSync(path.join(dataDir, 'remote.json'), '{not json');
  const env = await startRemote(t, { dataDir });
  assert.ok(env.logs.some((line) => line.includes('Could not read')), env.logs.join('\n'));
  await pairNewPad(t, env);
});

test('the command line starts the remote and stops on Ctrl-C', async (t) => {
  const port = await freePort();
  const result = await runCli(
    t,
    { PROMPTER_REMOTE_PORT: String(port), PROMPTER_REMOTE_LAN_PORT: String(await freePort()) },
    {
      text: 'is running',
      then: async (child) => {
        const health = await request(port, { target: '/api/health' });
        assert.equal(health.json?.app, 'prompter-remote');
        child.kill('SIGINT');
      },
    },
  );
  assert.equal(result.code, 0, result.err);
  assert.match(result.out, new RegExp(`http://127\\.0\\.0\\.1:${port}`));
});

/** True when nothing accepts a connection on the port. */
function refuses(port) {
  return new Promise((resolve) => {
    const socket = net.connect({ host: '127.0.0.1', port });
    socket.once('connect', () => {
      socket.destroy();
      resolve(false);
    });
    socket.once('error', () => resolve(true));
  });
}

test('started by an app, the remote stops when the app lets go of it', async (t) => {
  const port = await freePort();
  const lanPort = await freePort();
  const started = Date.now();
  let closedAt = 0;
  const result = await runCli(
    t,
    {
      PROMPTER_REMOTE_PORT: String(port),
      PROMPTER_REMOTE_LAN_PORT: String(lanPort),
      PROMPTER_REMOTE_EXIT_ON_STDIN_CLOSE: '1',
    },
    {
      text: 'is running',
      then: async (child) => {
        const health = await request(port, { target: '/api/health' });
        assert.equal(health.json?.app, 'prompter-remote');
        closedAt = Date.now();
        child.stdin.end();
      },
    },
    { stdin: 'pipe' },
  );
  assert.equal(result.code, 0, result.err);
  assert.equal(result.signal, null, 'it stopped by itself, not by the test timeout');
  assert.ok(closedAt > started && Date.now() - closedAt < 3000, 'it stopped within 3 seconds');
  assert.equal(await refuses(port), true, 'the page port is free again');
  assert.equal(await refuses(lanPort), true, 'the iPad port is free again');
});

test('started from Terminal, a closed input does not stop the remote', async (t) => {
  const port = await freePort();
  const result = await runCli(
    t,
    { PROMPTER_REMOTE_PORT: String(port), PROMPTER_REMOTE_LAN_PORT: String(await freePort()) },
    {
      text: 'is running',
      then: async (child) => {
        child.stdin.end();
        await new Promise((resolve) => setTimeout(resolve, 600));
        const health = await request(port, { target: '/api/health' });
        assert.equal(health.json?.app, 'prompter-remote', 'still answering after its input closed');
        child.kill('SIGINT');
      },
    },
    { stdin: 'pipe' },
  );
  assert.equal(result.code, 0, result.err);
});

test('starting it again while it runs says so and exits cleanly', async (t) => {
  const env = await startRemote(t);
  const result = await runCli(t, { PROMPTER_REMOTE_PORT: String(env.httpPort), PROMPTER_REMOTE_LAN_PORT: String(env.lanPort) });
  assert.equal(result.code, 0, result.err);
  assert.match(result.out, /already running/);
});

test('a port held by another program is an error', async (t) => {
  const other = http.createServer((req, res) => {
    res.writeHead(404);
    res.end('{}');
  });
  await new Promise((resolve) => other.listen(0, '127.0.0.1', resolve));
  t.after(() => other.close());
  const result = await runCli(t, { PROMPTER_REMOTE_PORT: String(other.address().port) });
  assert.equal(result.code, 1);
  assert.match(result.err, /could not start/);
});
