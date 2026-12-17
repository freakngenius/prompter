#!/usr/bin/env node
// Prompter remote: a control page on this Mac and a LAN link the iPad finds over Bonjour.
// The iPad must be allowed once from the page; after that it proves itself with a token.
// Wire format and API: remote/PROTOCOL.md. No npm dependencies on purpose.

import { spawn } from 'node:child_process';
import crypto from 'node:crypto';
import fs from 'node:fs';
import http from 'node:http';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

export const PROTOCOL_VERSION = 1;
export const MAX_LINE_BYTES = 8 * 1024 * 1024;
const MAX_BODY_BYTES = 8 * 1024 * 1024;
const MAX_SCRIPT_CHARS = 4_000_000;
const PING_EVERY_MS = 2000;
const SILENT_LIMIT_MS = 6000;
const HELLO_LIMIT_MS = 10_000;
const MAX_PENDING = 4;
const MODES = new Set(['speech', 'fixed']);
const ALIGNS = new Set(['left', 'center', 'right']);
const BOX_KEYS = ['left', 'top', 'right', 'bottom', 'line'];
/** The narrowest text box, as a share of the screen's width (the iPad holds the same limit). */
export const MIN_BOX_WIDTH = 0.2;
const PUBLIC_DIR = path.join(path.dirname(fileURLToPath(import.meta.url)), 'public');
const STATIC = {
  '/': ['index.html', 'text/html; charset=utf-8'],
  '/app.js': ['app.js', 'text/javascript; charset=utf-8'],
  '/canvas.js': ['canvas.js', 'text/javascript; charset=utf-8'],
  '/markdown.js': ['markdown.js', 'text/javascript; charset=utf-8'],
  '/style.css': ['style.css', 'text/css; charset=utf-8'],
};
const PAGE_HEADERS = {
  'Content-Security-Policy': "default-src 'self'; img-src 'self' data:; frame-ancestors 'none'; base-uri 'none'; form-action 'none'",
  'X-Content-Type-Options': 'nosniff',
  'Referrer-Policy': 'no-referrer',
  'Cache-Control': 'no-store',
};

export function defaultDataDir() {
  return path.join(os.homedir(), 'Library', 'Application Support', 'Prompter Remote');
}

/** Bytes both sides sign; must match RemoteAuth.message in Core/Sources/PrompterCore. */
export function authMessage(role, nonce, identity) {
  return Buffer.from(`prompter-remote/1|${role}|${nonce}|${identity}`, 'utf8');
}

export function proofFor(tokenBase64, role, nonce, identity) {
  return crypto.createHmac('sha256', Buffer.from(tokenBase64, 'base64'))
    .update(authMessage(role, nonce, identity))
    .digest('base64');
}

function sameSecret(a, b) {
  const x = Buffer.from(String(a));
  const y = Buffer.from(String(b));
  return x.length === y.length && crypto.timingSafeEqual(x, y);
}

/** Splits a byte stream into lines. Throws once a line outgrows the limit. */
export class LineSplitter {
  constructor(maxBytes = MAX_LINE_BYTES) {
    this.maxBytes = maxBytes;
    this.parts = [];
    this.size = 0;
  }

  push(chunk) {
    const lines = [];
    let start = 0;
    let newline = chunk.indexOf(10, start);
    while (newline !== -1) {
      if (this.size + (newline - start) > this.maxBytes) this.fail();
      this.parts.push(chunk.subarray(start, newline));
      let line = Buffer.concat(this.parts).toString('utf8');
      this.parts = [];
      this.size = 0;
      if (line.endsWith('\r')) line = line.slice(0, -1);
      if (line) lines.push(line);
      start = newline + 1;
      newline = chunk.indexOf(10, start);
    }
    if (start < chunk.length) {
      this.size += chunk.length - start;
      if (this.size > this.maxBytes) this.fail();
      this.parts.push(chunk.subarray(start));
    }
    return lines;
  }

  fail() {
    this.parts = [];
    this.size = 0;
    throw new Error('line too long');
  }
}

/** Whether a message, sent as one JSON line, stays inside the line limit both sides enforce. */
export function fitsOnOneLine(msg) {
  return Buffer.byteLength(JSON.stringify(msg), 'utf8') + 1 <= MAX_LINE_BYTES;
}

/**
 * Glass mode's text box, trimmed to its five fractions of the screen (`line` is the reading
 * line, as a share of the box's height), or null unless all five are numbers from 0 to 1 with
 * the left edge before the right and the top above the bottom.
 */
export function readBox(box) {
  if (!box || typeof box !== 'object' || Array.isArray(box)) return null;
  const out = {};
  for (const key of BOX_KEYS) {
    const value = box[key];
    if (typeof value !== 'number' || !(value >= 0 && value <= 1)) return null;
    out[key] = value;
  }
  return out.left < out.right && out.top < out.bottom ? out : null;
}

function positive(value) {
  return typeof value === 'number' && Number.isFinite(value) && value > 0 ? value : null;
}

/** A page command checked and reduced to what the iPad is sent, or an error to show. */
export function validateCommand(body) {
  if (!body || typeof body !== 'object' || Array.isArray(body)) return { error: 'Send a JSON object.' };
  switch (body.t) {
    case 'load':
      if (typeof body.text !== 'string') return { error: 'The script must be text.' };
      // The limit that matters is the line on the wire: 3-byte characters and JSON escapes can
      // turn a script under the character cap into a line the iPad refuses, on every reconnect.
      if (body.text.length > MAX_SCRIPT_CHARS || !fitsOnOneLine({ t: 'load', text: body.text, at: Date.now() })) {
        return { error: 'That script is too long.' };
      }
      return { command: { t: 'load', text: body.text } };
    case 'play':
    case 'pause':
    case 'top':
      return { command: { t: body.t } };
    case 'lines':
      if (!Number.isInteger(body.by) || body.by === 0 || Math.abs(body.by) > 50) {
        return { error: 'Move by a whole number of lines.' };
      }
      return { command: { t: 'lines', by: body.by } };
    case 'seek':
      if (!Number.isInteger(body.at) || body.at < 0) return { error: 'Pick a place in the script.' };
      return { command: { t: 'seek', at: body.at } };
    case 'set': {
      const out = { t: 'set' };
      if ('speed' in body) {
        if (!Number.isInteger(body.speed) || body.speed < 5 || body.speed > 100) return { error: 'Speed runs from 5 to 100.' };
        out.speed = body.speed;
      }
      if ('mode' in body) {
        if (!MODES.has(body.mode)) return { error: 'Scrolling is speech or fixed.' };
        out.mode = body.mode;
      }
      if ('fontSize' in body) {
        if (typeof body.fontSize !== 'number' || !(body.fontSize >= 16 && body.fontSize <= 120)) {
          return { error: 'Text size runs from 16 to 120.' };
        }
        out.fontSize = body.fontSize;
      }
      if ('align' in body) {
        if (!ALIGNS.has(body.align)) return { error: 'Alignment is left, center or right.' };
        out.align = body.align;
      }
      for (const key of ['flipH', 'flipV']) {
        if (key in body) {
          if (typeof body[key] !== 'boolean') return { error: 'A flip is on or off.' };
          out[key] = body[key];
        }
      }
      if ('box' in body) {
        if (body.box === null) {
          out.box = null;
        } else {
          const box = readBox(body.box);
          if (!box) return { error: 'The text box must sit inside the screen.' };
          if (box.right - box.left < MIN_BOX_WIDTH - 1e-9) return { error: 'The text box must be at least a fifth of the screen wide.' };
          out.box = box;
        }
      }
      if (Object.keys(out).length === 1) return { error: 'Nothing to change.' };
      return { command: out };
    }
    default:
      return { error: 'Unknown command.' };
  }
}

function readStatus(msg) {
  return {
    running: msg.running === true,
    listening: msg.listening === true,
    mode: MODES.has(msg.mode) ? msg.mode : 'fixed',
    speed: Number.isInteger(msg.speed) ? msg.speed : 45,
    fontSize: typeof msg.fontSize === 'number' && Number.isFinite(msg.fontSize) ? msg.fontSize : 60,
    align: ALIGNS.has(msg.align) ? msg.align : 'center',
    flipH: msg.flipH === true,
    flipV: msg.flipV === true,
    glass: msg.glass === true,
    words: Number.isInteger(msg.words) && msg.words >= 0 ? msg.words : 0,
    // Null from an iPad app older than the canvas.
    screen: positive(msg.screen?.w) && positive(msg.screen?.h) ? { w: msg.screen.w, h: msg.screen.h } : null,
    lineHeight: positive(msg.lineHeight),
    box: readBox(msg.box),
    boxCustom: msg.boxCustom === true,
  };
}

function shortHostName() {
  return os.hostname().replace(/\.local\.?$/i, '') || 'Mac';
}

function cleanName(name) {
  return typeof name === 'string' && name.trim() ? name.trim().slice(0, 60) : 'iPad';
}

function validId(id) {
  return typeof id === 'string' && /^[A-Za-z0-9-]{1,100}$/.test(id);
}

function loadStore(file, log) {
  try {
    const raw = JSON.parse(fs.readFileSync(file, 'utf8'));
    const devices = {};
    for (const [id, d] of Object.entries(raw.devices ?? {})) {
      if (validId(id) && d && typeof d.token === 'string') {
        devices[id] = { name: cleanName(d.name), token: d.token, allowedAt: String(d.allowedAt ?? '') };
      }
    }
    return {
      serverId: typeof raw.serverId === 'string' && raw.serverId ? raw.serverId : crypto.randomUUID(),
      devices,
      script: raw.script && typeof raw.script.text === 'string'
        ? { text: raw.script.text, at: Number(raw.script.at) || 0 }
        : null,
    };
  } catch (err) {
    if (err.code !== 'ENOENT') log(`Could not read ${file} (${err.message}); starting with no paired iPads.`);
    return { serverId: crypto.randomUUID(), devices: {}, script: null };
  }
}

function listen(server, options) {
  return new Promise((resolve, reject) => {
    server.once('error', reject);
    server.listen(options, () => {
      server.off('error', reject);
      resolve();
    });
  });
}

function close(server) {
  return new Promise((resolve) => {
    if (!server?.listening) return resolve();
    server.close(() => resolve());
    server.closeAllConnections?.();
  });
}

function frame(event, data) {
  return `event: ${event}\ndata: ${JSON.stringify(data)}\n\n`;
}

function sendJson(res, status, body) {
  if (res.headersSent) return;
  res.writeHead(status, { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store' });
  res.end(JSON.stringify(body));
}

export function createRemote(options = {}) {
  const {
    httpPort = 4848,
    lanPort = 4849,
    dataDir = defaultDataDir(),
    bonjour = true,
    serverName = shortHostName(),
    log = (line) => console.log(line),
  } = options;
  const file = path.join(dataDir, 'remote.json');
  const store = loadStore(file, log);
  const pending = new Map(); // device id -> connection waiting for Allow
  const ignored = new Set(); // device ids turned away until restart
  const connections = new Set();
  const watchers = new Set(); // open event streams
  let active = null; // the allowed iPad
  let lastPos = null;
  let httpServer = null;
  let lanServer = null;
  let advertiser = null;
  let pinger = null;
  let stopping = false;
  let boundHttpPort = httpPort;
  let boundLanPort = lanPort;
  let ticks = 0;

  // Strict at start, so a data folder that cannot be written stops the remote with a reason.
  // Later a failed save only costs persistence, so it is logged rather than fatal.
  function saveStore({ strict = false } = {}) {
    try {
      fs.mkdirSync(dataDir, { recursive: true, mode: 0o700 });
      const tmp = `${file}.tmp`;
      fs.writeFileSync(tmp, JSON.stringify(store, null, 2), { mode: 0o600 });
      fs.renameSync(tmp, file);
    } catch (err) {
      if (strict) throw err;
      log(`Could not save ${file} (${err.message}).`);
    }
  }

  // ---- Page events

  function snapshot() {
    return {
      server: { name: serverName, lanPort: boundLanPort },
      device: active ? { id: active.id, name: active.name } : null,
      pending: [...pending.values()].map((c) => ({ id: c.id, name: c.name, address: c.address })),
      status: active?.status ?? null,
    };
  }

  function emit(event, data) {
    const text = frame(event, data);
    for (const res of watchers) res.write(text);
  }

  const publishState = () => emit('state', snapshot());

  // ---- iPad link

  function sendTo(conn, msg) {
    if (!conn.socket.destroyed) conn.socket.write(`${JSON.stringify(msg)}\n`);
  }

  function onLanConnection(socket) {
    const conn = {
      socket,
      id: null,
      name: 'iPad',
      address: (socket.remoteAddress ?? '').replace(/^::ffff:/, ''),
      nonce: crypto.randomBytes(16).toString('base64'),
      peerNonce: null,
      authed: false,
      status: null,
      sawScript: false,
      lastSeen: Date.now(),
      splitter: new LineSplitter(),
    };
    connections.add(conn);
    socket.setNoDelay(true);
    socket.setKeepAlive(true, 2000);
    const helloTimer = setTimeout(() => {
      if (!conn.id) socket.destroy();
    }, HELLO_LIMIT_MS);
    socket.on('data', (chunk) => {
      conn.lastSeen = Date.now();
      let lines;
      try {
        lines = conn.splitter.push(chunk);
      } catch {
        socket.destroy();
        return;
      }
      for (const line of lines) {
        let msg;
        try {
          msg = JSON.parse(line);
        } catch {
          continue;
        }
        if (msg && typeof msg === 'object' && !Array.isArray(msg)) onDeviceMessage(conn, msg);
        if (socket.destroyed) return;
      }
    });
    socket.on('error', () => {});
    socket.on('close', () => {
      clearTimeout(helloTimer);
      connections.delete(conn);
      if (conn.id && pending.get(conn.id) === conn) {
        pending.delete(conn.id);
        publishState();
      }
      if (active === conn) {
        active = null;
        lastPos = null;
        log(`${conn.name} disconnected.`);
        publishState();
        emit('pos', null);
      }
    });
    sendTo(conn, { t: 'challenge', v: PROTOCOL_VERSION, server: store.serverId, name: serverName, nonce: conn.nonce });
  }

  function onDeviceMessage(conn, msg) {
    if (!conn.id) {
      if (msg.t !== 'hello' || !validId(msg.device) || typeof msg.nonce !== 'string' || !msg.nonce || msg.nonce.length > 200) {
        conn.socket.destroy();
        return;
      }
      conn.id = msg.device;
      conn.name = cleanName(msg.name);
      conn.peerNonce = msg.nonce;
      if (ignored.has(conn.id)) {
        conn.socket.destroy();
        return;
      }
      const known = store.devices[conn.id];
      if (known && typeof msg.proof === 'string' && sameSecret(msg.proof, proofFor(known.token, 'client', conn.nonce, conn.id))) {
        sendTo(conn, { t: 'welcome', proof: proofFor(known.token, 'server', conn.peerNonce, store.serverId) });
        makeActive(conn);
      } else {
        askToAllow(conn);
      }
      return;
    }
    // Until the user allows it, an iPad gets nothing and changes nothing.
    if (!conn.authed) return;
    switch (msg.t) {
      case 'status':
        conn.status = readStatus(msg);
        publishState();
        break;
      case 'script':
        onDeviceScript(conn, msg);
        break;
      case 'pos':
        onDevicePosition(msg);
        break;
      default:
        break; // pong, or something newer
    }
  }

  function askToAllow(conn) {
    const older = pending.get(conn.id);
    if (older && older !== conn) older.socket.destroy();
    pending.set(conn.id, conn);
    if (pending.size > MAX_PENDING) {
      const [oldestId, oldest] = pending.entries().next().value;
      pending.delete(oldestId);
      oldest.socket.destroy();
    }
    sendTo(conn, { t: 'pending' });
    log(`${conn.name} at ${conn.address} is asking to connect. Allow it on the page.`);
    publishState();
  }

  function makeActive(conn) {
    conn.authed = true;
    if (active && active !== conn) {
      const old = active;
      active = null;
      old.socket.destroy();
    }
    active = conn;
    lastPos = null;
    log(`${conn.name} connected.`);
    publishState();
  }

  function onDeviceScript(conn, msg) {
    if (typeof msg.text !== 'string' || msg.text.length > MAX_SCRIPT_CHARS || !fitsOnOneLine(msg)) return;
    const at = typeof msg.at === 'number' && Number.isFinite(msg.at) ? msg.at : 0;
    const firstReport = !conn.sawScript;
    conn.sawScript = true;
    const ours = store.script;
    if (ours && ours.text === msg.text) return;
    if (firstReport && ours && ours.at >= at) {
      // Loaded on the Mac while the iPad was away: the iPad catches up.
      sendTo(conn, { t: 'load', text: ours.text, at: ours.at });
      return;
    }
    store.script = { text: msg.text, at: at || Date.now() };
    lastPos = null;
    saveStore();
    emit('script', store.script);
  }

  function onDevicePosition(msg) {
    const line = msg.line;
    if (!Array.isArray(line) || line.length !== 2 || !line.every(Number.isInteger) || line[0] < 0 || line[1] < line[0]) return;
    const spoken = Number.isInteger(msg.spoken) && msg.spoken >= 0 ? msg.spoken : 0;
    lastPos = { line: [line[0], line[1]], spoken };
    emit('pos', lastPos);
  }

  function allow(id) {
    const conn = pending.get(id);
    if (!conn || conn.socket.destroyed) return false;
    pending.delete(id);
    const token = crypto.randomBytes(32).toString('base64');
    store.devices[id] = { name: conn.name, token, allowedAt: new Date().toISOString() };
    saveStore();
    sendTo(conn, { t: 'paired', token });
    makeActive(conn);
    return true;
  }

  function ignore(id) {
    const conn = pending.get(id);
    if (!conn) return false;
    ignored.add(id);
    pending.delete(id);
    conn.socket.destroy();
    publishState();
    return true;
  }

  function runCommand(body) {
    const { command, error } = validateCommand(body);
    if (error) return [400, { ok: false, error }];
    if (command.t === 'load') {
      store.script = { text: command.text, at: Date.now() };
      lastPos = null;
      saveStore();
      emit('script', store.script);
      if (active) sendTo(active, { t: 'load', text: store.script.text, at: store.script.at });
      return [200, { ok: true, delivered: Boolean(active) }];
    }
    if (!active) return [409, { ok: false, error: 'The iPad is not connected.' }];
    sendTo(active, command);
    return [200, { ok: true }];
  }

  function heartbeat() {
    const now = Date.now();
    for (const conn of connections) {
      if (!conn.id) continue;
      if (now - conn.lastSeen > SILENT_LIMIT_MS) {
        conn.socket.destroy();
        continue;
      }
      sendTo(conn, { t: 'ping' });
    }
    ticks += 1;
    if (ticks % 8 === 0) {
      for (const res of watchers) res.write(': keepalive\n\n');
    }
  }

  // ---- Control page

  function guard(req) {
    const hosts = [`127.0.0.1:${boundHttpPort}`, `localhost:${boundHttpPort}`];
    if (!hosts.includes(req.headers.host)) {
      return [403, 'Prompter remote only answers on this Mac.'];
    }
    const origin = req.headers.origin;
    if (origin !== undefined && !hosts.some((h) => origin === `http://${h}`)) {
      return [403, 'Requests from other websites are refused.'];
    }
    const site = req.headers['sec-fetch-site'];
    if (req.url.startsWith('/api/') && site && site !== 'same-origin' && site !== 'none') {
      return [403, 'Requests from other websites are refused.'];
    }
    if (req.method === 'POST' && !/^application\/json\b/i.test(req.headers['content-type'] ?? '')) {
      return [415, 'Send JSON.'];
    }
    return null;
  }

  function readJson(req, res, handle) {
    const chunks = [];
    let size = 0;
    let tooBig = false;
    req.on('data', (chunk) => {
      if (tooBig) return;
      size += chunk.length;
      if (size > MAX_BODY_BYTES) {
        tooBig = true;
        chunks.length = 0;
        return;
      }
      chunks.push(chunk);
    });
    req.on('end', () => {
      if (tooBig) return sendJson(res, 413, { ok: false, error: 'That is too big.' });
      let body;
      try {
        body = JSON.parse(Buffer.concat(chunks).toString('utf8'));
      } catch {
        return sendJson(res, 400, { ok: false, error: 'That was not JSON.' });
      }
      const [status, answer] = handle(body);
      sendJson(res, status, answer);
    });
  }

  function openEvents(req, res) {
    res.writeHead(200, {
      'Content-Type': 'text/event-stream; charset=utf-8',
      'Cache-Control': 'no-store',
      Connection: 'keep-alive',
    });
    res.write('retry: 1000\n\n');
    res.write(frame('state', snapshot()));
    res.write(frame('script', store.script));
    res.write(frame('pos', lastPos));
    watchers.add(res);
    req.on('close', () => watchers.delete(res));
  }

  function serveStatic(res, [name, type]) {
    fs.readFile(path.join(PUBLIC_DIR, name), (err, data) => {
      if (err) return sendJson(res, 500, { ok: false, error: 'The page is missing.' });
      res.writeHead(200, { 'Content-Type': type, ...PAGE_HEADERS });
      res.end(data);
    });
  }

  function onHttp(req, res) {
    const problem = guard(req);
    if (problem) {
      req.resume();
      return sendJson(res, problem[0], { ok: false, error: problem[1] });
    }
    const { pathname } = new URL(req.url, 'http://127.0.0.1');
    if (req.method === 'GET' && STATIC[pathname]) return serveStatic(res, STATIC[pathname]);
    if (req.method === 'GET' && pathname === '/api/events') return openEvents(req, res);
    if (req.method === 'GET' && pathname === '/api/health') {
      return sendJson(res, 200, { app: 'prompter-remote', version: PROTOCOL_VERSION });
    }
    if (req.method === 'POST' && pathname === '/api/command') return readJson(req, res, runCommand);
    if (req.method === 'POST' && (pathname === '/api/allow' || pathname === '/api/ignore')) {
      return readJson(req, res, (body) => {
        const id = body?.device;
        if (!validId(id)) return [400, { ok: false, error: 'Which iPad?' }];
        const done = pathname === '/api/allow' ? allow(id) : ignore(id);
        return done ? [200, { ok: true }] : [404, { ok: false, error: 'That iPad is no longer waiting.' }];
      });
    }
    req.resume();
    sendJson(res, 404, { ok: false, error: 'Not found.' });
  }

  // ---- Bonjour

  function advertise() {
    if (stopping) return;
    const name = `Prompter remote on ${serverName}`.slice(0, 63);
    const args = ['-R', name, '_prompter._tcp', 'local', String(boundLanPort), `id=${store.serverId}`, `v=${PROTOCOL_VERSION}`];
    const child = spawn('dns-sd', args, { stdio: 'ignore' });
    child.on('error', (err) => log(`Bonjour is unavailable (${err.message}), so the iPad cannot find this Mac.`));
    child.on('exit', (code, signal) => {
      if (stopping || advertiser !== child) return;
      log(`Bonjour advertising stopped (${signal ?? code}); restarting it.`);
      setTimeout(() => {
        if (advertiser === child) advertiser = advertise();
      }, 3000).unref();
    });
    return child;
  }

  async function start() {
    httpServer = http.createServer(onHttp);
    await listen(httpServer, { port: httpPort, host: '127.0.0.1' });
    boundHttpPort = httpServer.address().port;
    lanServer = net.createServer(onLanConnection);
    try {
      try {
        await listen(lanServer, { port: lanPort, host: '::', ipv6Only: false });
      } catch (err) {
        if (err.code !== 'EAFNOSUPPORT' && err.code !== 'EADDRNOTAVAIL') throw err;
        await listen(lanServer, { port: lanPort, host: '0.0.0.0' });
      }
    } catch (err) {
      await close(httpServer);
      throw err;
    }
    boundLanPort = lanServer.address().port;
    try {
      saveStore({ strict: true });
    } catch (err) {
      await Promise.all([close(httpServer), close(lanServer)]);
      throw err;
    }
    pinger = setInterval(heartbeat, PING_EVERY_MS);
    if (bonjour) advertiser = advertise();
    return { httpPort: boundHttpPort, lanPort: boundLanPort };
  }

  async function stop() {
    stopping = true;
    clearInterval(pinger);
    const child = advertiser;
    advertiser = null;
    child?.kill('SIGTERM');
    for (const res of watchers) res.end();
    watchers.clear();
    for (const conn of connections) conn.socket.destroy();
    await Promise.all([close(httpServer), close(lanServer)]);
  }

  return {
    start,
    stop,
    get serverId() {
      return store.serverId;
    },
    killAdvertiser() {
      advertiser?.kill('SIGTERM');
    },
  };
}

async function isPrompterRemote(url) {
  try {
    const res = await fetch(`${url}/api/health`, { signal: AbortSignal.timeout(1000) });
    const body = await res.json();
    return body?.app === 'prompter-remote';
  } catch {
    return false;
  }
}

async function main() {
  const args = process.argv.slice(2);
  const httpPort = Number(process.env.PROMPTER_REMOTE_PORT) || 4848;
  const lanPort = Number(process.env.PROMPTER_REMOTE_LAN_PORT) || 4849;
  const url = `http://127.0.0.1:${httpPort}`;
  const open = () => {
    if (args.includes('--open')) spawn('open', [url], { stdio: 'ignore' }).on('error', () => {});
  };
  const remote = createRemote({
    httpPort,
    lanPort,
    dataDir: process.env.PROMPTER_REMOTE_DATA || defaultDataDir(),
    bonjour: process.env.PROMPTER_REMOTE_NO_BONJOUR !== '1',
  });
  try {
    await remote.start();
  } catch (err) {
    if (err.code === 'EADDRINUSE' && (await isPrompterRemote(url))) {
      console.log(`Prompter remote is already running: ${url}`);
      open();
      return;
    }
    console.error(`Prompter remote could not start: ${err.message}`);
    process.exitCode = 1;
    return;
  }
  console.log(`Prompter remote is running: ${url}`);
  console.log(`The iPad finds this Mac on port ${lanPort}. Keep this running while you record; Ctrl-C stops it.`);
  open();
  let quitting = false;
  const quit = async () => {
    if (quitting) return;
    quitting = true;
    await remote.stop();
    process.exit(0);
  };
  process.on('SIGINT', quit);
  process.on('SIGTERM', quit);
  process.on('SIGHUP', quit);
  process.on('exit', () => remote.killAdvertiser());
  // An app that starts the remote keeps the other end of this pipe open. However the app goes
  // away (quit, crash, force quit), the pipe closes, and the remote must not outlive it.
  if (process.env.PROMPTER_REMOTE_EXIT_ON_STDIN_CLOSE === '1') {
    for (const event of ['end', 'close', 'error']) process.stdin.on(event, quit);
    process.stdin.resume();
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(fs.realpathSync(process.argv[1])).href) {
  main();
}
