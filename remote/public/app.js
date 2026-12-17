import { createCanvas } from './canvas.js';
import { stripMarkdown } from './markdown.js';

const $ = (id) => document.getElementById(id);
const live = $('live');
const draft = $('draft');
const canHighlight = typeof CSS !== 'undefined' && 'highlights' in CSS && typeof Highlight === 'function';

const state = { server: null, device: null, pending: [], status: null, script: null, pos: null };
// One entry per line of the script: its text node and where it starts (UTF-16 offset).
let lines = [];
let lastLineKey = '';
let followPausedUntil = 0;
let draftEdited = false;
const canvas = createCanvas({ root: $('canvas'), send: (command) => send(command) });

// ---- Server events

function connect() {
  const events = new EventSource('/api/events');
  events.addEventListener('state', (event) => {
    Object.assign(state, JSON.parse(event.data));
    renderState();
  });
  events.addEventListener('script', (event) => {
    state.script = JSON.parse(event.data);
    renderScript();
  });
  events.addEventListener('pos', (event) => {
    state.pos = JSON.parse(event.data);
    renderPosition();
    canvas.update(state);
  });
  events.addEventListener('error', () => {
    setLink('offline', 'Lost the remote. Is it still running on this Mac?');
    setControlsEnabled(false);
  });
}

async function post(path, body) {
  try {
    const res = await fetch(path, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(body),
    });
    const answer = await res.json().catch(() => ({}));
    showMessage(res.ok ? '' : answer.error || `The remote answered ${res.status}.`);
    return res.ok ? answer : null;
  } catch {
    showMessage('Could not reach the remote. Is it still running?');
    return null;
  }
}

const send = (command) => post('/api/command', command);

// ---- Rendering

function setLink(kind, text) {
  const el = $('link');
  el.dataset.state = kind;
  el.textContent = text;
}

function showMessage(text) {
  $('message').textContent = text;
}

function setControlsEnabled(on) {
  for (const el of document.querySelectorAll('.controls button, .controls input')) el.disabled = !on;
}

function select(group, value) {
  for (const button of group.querySelectorAll('button[data-value]')) {
    button.setAttribute('aria-pressed', String(button.dataset.value === value));
  }
}

function renderState() {
  const { device, pending, status } = state;
  if (device) setLink('connected', `Connected to ${device.name}`);
  else if (pending.length) setLink('asking', 'An iPad is asking to connect');
  else setLink('waiting', 'Waiting for the iPad. Open Prompter on it, on the same Wi-Fi as this Mac.');
  renderRequests();

  setControlsEnabled(Boolean(device && status));
  $('play').textContent = status?.running ? 'Pause' : 'Play';
  $('play').classList.toggle('running', Boolean(status?.running));
  $('speed').textContent = status ? `${status.speed}%` : '–';
  $('size').textContent = status ? String(Math.round(status.fontSize)) : '–';
  select($('mode'), status?.mode);
  select($('align'), status?.align);
  $('flipH').checked = Boolean(status?.flipH);
  $('flipV').checked = Boolean(status?.flipV);
  $('words').textContent = status?.words ? `${status.words} words` : '';
  canvas.update(state);
}

function renderRequests() {
  const box = $('requests');
  box.replaceChildren();
  for (const request of state.pending) {
    const row = document.createElement('div');
    row.className = 'request';
    const text = document.createElement('p');
    // textContent only: the name comes from whatever device is asking.
    text.textContent = `${request.name}${request.address ? ` at ${request.address}` : ''} wants to connect. Allow it only if it is your iPad.`;
    const allow = document.createElement('button');
    allow.className = 'button primary';
    allow.textContent = 'Allow';
    allow.addEventListener('click', () => post('/api/allow', { device: request.id }));
    const ignore = document.createElement('button');
    ignore.className = 'button';
    ignore.textContent = 'Ignore';
    ignore.addEventListener('click', () => post('/api/ignore', { device: request.id }));
    row.append(text, allow, ignore);
    box.append(row);
  }
  box.hidden = state.pending.length === 0;
}

function renderScript() {
  const text = state.script?.text ?? '';
  live.replaceChildren();
  lines = [];
  if (!text) {
    const note = document.createElement('p');
    note.className = 'empty';
    note.textContent = 'No script yet. Open Edit, paste your script or open a file, then press Load on iPad.';
    live.append(note);
  } else {
    let start = 0;
    for (const line of text.split('\n')) {
      const p = document.createElement('p');
      const node = document.createTextNode(line);
      p.append(node);
      live.append(p);
      lines.push({ node, start, length: line.length });
      start += line.length + 1;
    }
  }
  if (!draftEdited) draft.value = text;
  lastLineKey = '';
  renderPosition();
  canvas.update(state);
}

/** Text node and offset for a UTF-16 offset into the script. */
function locate(offset) {
  if (!lines.length) return null;
  let lo = 0;
  let hi = lines.length - 1;
  while (lo < hi) {
    const mid = (lo + hi + 1) >> 1;
    if (lines[mid].start <= offset) lo = mid;
    else hi = mid - 1;
  }
  const line = lines[lo];
  return { node: line.node, offset: Math.max(0, Math.min(line.length, offset - line.start)) };
}

function rangeBetween(from, to) {
  const start = locate(from);
  const end = locate(to);
  if (!start || !end) return null;
  const range = document.createRange();
  range.setStart(start.node, start.offset);
  range.setEnd(end.node, end.offset);
  return range;
}

function renderPosition() {
  if (!canHighlight) return;
  CSS.highlights.delete('reading');
  CSS.highlights.delete('spoken');
  const pos = state.pos;
  const total = state.script?.text.length ?? 0;
  if (!pos || !lines.length) return;
  const from = Math.min(pos.line[0], total);
  const to = Math.min(pos.line[1], total);
  if (pos.spoken > 0) {
    const spoken = rangeBetween(0, Math.min(pos.spoken, total));
    if (spoken) CSS.highlights.set('spoken', new Highlight(spoken));
  }
  const reading = rangeBetween(from, to);
  if (!reading) return;
  const mark = new Highlight(reading);
  mark.priority = 1;
  CSS.highlights.set('reading', mark);
  const key = `${from}:${to}`;
  if (key !== lastLineKey) {
    lastLineKey = key;
    follow(reading);
  }
}

/** Keeps the iPad's line a third of the way down, like the glass, unless the user is scrolling. */
function follow(range) {
  if (Date.now() < followPausedUntil || live.hidden) return;
  const rect = range.getBoundingClientRect();
  if (!rect.height) return;
  const box = live.getBoundingClientRect();
  const target = Math.max(0, live.scrollTop + (rect.top - box.top) - live.clientHeight / 3);
  if (Math.abs(target - live.scrollTop) > 2) live.scrollTo({ top: target, behavior: 'smooth' });
}

/** UTF-16 offset into the script under a click, or null. */
function offsetAt(x, y) {
  let node = null;
  let offset = 0;
  if (document.caretPositionFromPoint) {
    const caret = document.caretPositionFromPoint(x, y);
    if (caret) ({ offsetNode: node, offset } = caret);
  } else if (document.caretRangeFromPoint) {
    const caret = document.caretRangeFromPoint(x, y);
    if (caret) ({ startContainer: node, startOffset: offset } = caret);
  }
  if (node && node.nodeType !== Node.TEXT_NODE) {
    node = [...node.childNodes].find((child) => child.nodeType === Node.TEXT_NODE) ?? null;
    offset = 0;
  }
  const line = lines.find((l) => l.node === node);
  return line ? line.start + Math.min(offset, line.length) : null;
}

// ---- Tabs

function showTab(name) {
  for (const tab of ['live', 'edit', 'canvas']) {
    $(tab).hidden = tab !== name;
    $(`tab-${tab}`).setAttribute('aria-selected', String(tab === name));
  }
  if (name === 'edit') draft.focus();
  if (name === 'live') {
    lastLineKey = '';
    renderPosition();
  }
}

// ---- Controls

function changeSpeed(delta) {
  const current = state.status?.speed ?? 45;
  const next = Math.min(100, Math.max(5, current + delta));
  if (next !== current) send({ t: 'set', speed: next });
}

function changeSize(delta) {
  const current = Math.round(state.status?.fontSize ?? 60);
  const next = Math.min(120, Math.max(16, current + delta));
  if (next !== current) send({ t: 'set', fontSize: next });
}

function togglePlay() {
  send({ t: state.status?.running ? 'pause' : 'play' });
}

$('tab-live').addEventListener('click', () => showTab('live'));
$('tab-edit').addEventListener('click', () => showTab('edit'));
$('tab-canvas').addEventListener('click', () => showTab('canvas'));
$('play').addEventListener('click', togglePlay);
$('top').addEventListener('click', () => send({ t: 'top' }));
$('up').addEventListener('click', () => send({ t: 'lines', by: -1 }));
$('down').addEventListener('click', () => send({ t: 'lines', by: 1 }));
$('slower').addEventListener('click', () => changeSpeed(-5));
$('faster').addEventListener('click', () => changeSpeed(5));
$('smaller').addEventListener('click', () => changeSize(-4));
$('bigger').addEventListener('click', () => changeSize(4));
$('flipH').addEventListener('change', (event) => send({ t: 'set', flipH: event.target.checked }));
$('flipV').addEventListener('change', (event) => send({ t: 'set', flipV: event.target.checked }));
$('mode').addEventListener('click', (event) => {
  const button = event.target.closest('button[data-value]');
  if (button) send({ t: 'set', mode: button.dataset.value });
});
$('align').addEventListener('click', (event) => {
  const button = event.target.closest('button[data-value]');
  if (button) send({ t: 'set', align: button.dataset.value });
});

draft.addEventListener('input', () => {
  draftEdited = true;
});

$('file').addEventListener('change', async (event) => {
  const input = event.target;
  const file = input.files?.[0];
  input.value = '';
  if (!file) return;
  let text = await file.text();
  if (/\.(md|markdown)$/i.test(file.name)) text = stripMarkdown(text);
  draft.value = text;
  draftEdited = true;
  $('file-note').textContent = file.name;
});

$('load').addEventListener('click', async () => {
  const text = draft.value;
  if (!text.trim()) {
    showMessage('The script is empty.');
    return;
  }
  const answer = await send({ t: 'load', text });
  if (!answer) return;
  draftEdited = false;
  $('file-note').textContent = '';
  showTab('live');
  showMessage(answer.delivered ? '' : 'Saved. It goes to the iPad as soon as it connects.');
});

live.addEventListener('click', (event) => {
  if (!state.device || window.getSelection()?.toString()) return;
  const offset = offsetAt(event.clientX, event.clientY);
  if (offset !== null) send({ t: 'seek', at: offset });
});

// Reading ahead on the Mac should not snap back to the iPad's line straight away.
for (const type of ['wheel', 'touchmove']) {
  live.addEventListener(type, () => {
    followPausedUntil = Date.now() + 4000;
  }, { passive: true });
}

// A mouse click leaves focus on the button, where space would press it a second time.
document.addEventListener('click', (event) => {
  const button = event.target.closest?.('button');
  if (button && event.detail > 0) button.blur();
});

document.addEventListener('keydown', (event) => {
  if (event.metaKey || event.ctrlKey || event.altKey) return;
  const target = event.target;
  if (target instanceof HTMLTextAreaElement) return;
  if (target instanceof HTMLInputElement && target.type !== 'checkbox') return;
  // The canvas's edges and reading line take the arrow keys themselves.
  if (target instanceof Element && target.closest('.canvas-screen')) return;
  if (!state.device || !state.status) return;
  switch (event.key) {
    case ' ':
      togglePlay();
      break;
    case 'ArrowUp':
      send({ t: 'lines', by: -1 });
      break;
    case 'ArrowDown':
      send({ t: 'lines', by: 1 });
      break;
    case '-':
    case '_':
      changeSpeed(-5);
      break;
    case '=':
    case '+':
      changeSpeed(5);
      break;
    default:
      return;
  }
  event.preventDefault();
});

if (!canHighlight) {
  showMessage('This browser cannot mark the iPad’s line. Use a current Safari or Chrome.');
}
setControlsEnabled(false);
connect();
