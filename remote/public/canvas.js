// The text box canvas: the iPad's screen as seen in the glass, the box the script sits in, and
// the reading line inside it. Like the iPad, it keeps the box as fractions of the screen and the
// reading line as a fraction of the box (remote/PROTOCOL.md, "Text box").

const MIN_WIDTH = 0.2; // a fifth of the screen, as the remote and the iPad hold it
const MIN_LINES = 2;
const SEND_EVERY_MS = 60;
// After a drag the box dragged is shown until the iPad reports it, or this long if it fits the
// box differently (a font too large for it, say).
const SETTLE_MS = 1500;
const NUDGE = 0.005;
const BIG_NUDGE = 0.05;

const clamp = (value, low, high) => Math.min(high, Math.max(low, value));

/**
 * The box after dragging one of its parts to `point` (fractions of the screen). Edges stop at
 * the screen and at the smallest box. While an edge moves, the reading line stays where it is on
 * the screen as far as the box allows; the line being read always fits inside the box.
 * `lineF` is one line of script as a share of the screen's height; `grab` is where on the
 * reading line the pointer took hold.
 */
export function dragBox(kind, start, point, { lineF = 0, grab = 0 } = {}) {
  const minHeight = Math.max(0.01, Math.min(1, MIN_LINES * lineF));
  const box = { ...start };
  const readingY = start.top + start.line * (start.bottom - start.top);
  switch (kind) {
    case 'left':
      box.left = clamp(point.x, 0, start.right - MIN_WIDTH);
      break;
    case 'right':
      box.right = clamp(point.x, start.left + MIN_WIDTH, 1);
      break;
    case 'top':
      box.top = clamp(point.y, 0, start.bottom - minHeight);
      break;
    case 'bottom':
      box.bottom = clamp(point.y, start.top + minHeight, 1);
      break;
    case 'line':
      return withReadingLine(box, point.y - grab, lineF);
    default:
      return box;
  }
  return withReadingLine(box, readingY, lineF);
}

/** `box` with its reading line as near screen height `y` as the box allows. */
function withReadingLine(box, y, lineF) {
  const height = box.bottom - box.top;
  const maxLine = height > lineF ? (height - lineF) / height : 0;
  return { ...box, line: clamp((y - box.top) / height, 0, maxLine) };
}

function sameBox(a, b) {
  return ['left', 'top', 'right', 'bottom', 'line'].every((key) => Math.abs(a[key] - b[key]) < 1e-6);
}

export function createCanvas({ root, send }) {
  const stage = root.querySelector('.canvas-stage');
  const screen = root.querySelector('.canvas-screen');
  const boxEl = root.querySelector('.canvas-box');
  const reading = root.querySelector('.canvas-reading');
  const lineText = root.querySelector('.canvas-line');
  const empty = root.querySelector('.canvas-empty');
  const readout = root.querySelector('.canvas-readout');
  const reset = root.querySelector('.canvas-reset');
  const handles = [...root.querySelectorAll('[data-drag]')];

  let state = null;
  let drag = null;
  let held = null;
  let heldUntil = 0;
  let queued = null;
  let sendTimer = 0;

  const status = () => (state?.device ? state.status : null);
  const lineShare = () => {
    const s = status();
    return s?.lineHeight && s?.screen ? s.lineHeight / s.screen.h : 0;
  };

  /** The box to draw: the one the user is dragging (or just dragged), else the iPad's. */
  function shownBox() {
    if (held && (drag || Date.now() < heldUntil)) return held;
    held = null;
    return status()?.box ?? null;
  }

  function queueSend(box) {
    queued = box;
    if (!sendTimer) flushSend();
  }

  /** Sends the latest box now; the next waits at least SEND_EVERY_MS. */
  function flushSend() {
    clearTimeout(sendTimer);
    sendTimer = 0;
    if (!queued) return;
    send({ t: 'set', box: queued });
    queued = null;
    sendTimer = setTimeout(() => {
      sendTimer = 0;
      if (queued) flushSend();
    }, SEND_EVERY_MS);
  }

  function hold(box) {
    held = box;
    heldUntil = Date.now() + SETTLE_MS;
    setTimeout(render, SETTLE_MS + 20);
  }

  function readingLineText() {
    const text = state?.script?.text;
    const line = state?.pos?.line;
    return text && line ? text.slice(line[0], line[1]).trim() : '';
  }

  function render() {
    const s = status();
    const box = shownBox();
    const ready = Boolean(s?.screen && s.lineHeight && box);
    screen.hidden = !ready;
    empty.hidden = ready;
    reset.disabled = !ready || (!s.boxCustom && !held);
    if (!ready) {
      if (!state?.device) empty.textContent = 'Connect the iPad to place the text.';
      else if (!s?.screen) empty.textContent = 'Update Prompter on the iPad to use the canvas.';
      else empty.textContent = 'The text box is for an iPad in glass mode.';
      readout.textContent = '';
      return;
    }
    // The screen's shape, as large as the stage allows.
    const aspect = s.screen.w / s.screen.h;
    const width = Math.max(1, Math.min(stage.clientWidth, stage.clientHeight * aspect));
    const height = width / aspect;
    screen.style.width = `${width}px`;
    screen.style.height = `${height}px`;
    const scale = width / s.screen.w;

    const boxWidth = (box.right - box.left) * width;
    const boxHeight = (box.bottom - box.top) * height;
    boxEl.style.left = `${box.left * width}px`;
    boxEl.style.top = `${box.top * height}px`;
    boxEl.style.width = `${boxWidth}px`;
    boxEl.style.height = `${boxHeight}px`;
    const lineHeight = s.lineHeight * scale;
    const lineTop = box.line * boxHeight;
    reading.style.top = `${lineTop}px`;
    reading.style.height = `${lineHeight}px`;
    // Faint rules where the other lines of script fall.
    boxEl.style.backgroundSize = `100% ${lineHeight}px`;
    boxEl.style.backgroundPosition = `0 ${((lineTop % lineHeight) + lineHeight) % lineHeight}px`;
    lineText.style.fontSize = `${s.fontSize * scale}px`;
    lineText.style.lineHeight = `${lineHeight}px`;
    lineText.style.textAlign = s.align;
    lineText.textContent = readingLineText();

    const points = (share, size) => Math.round(share * size);
    const values = { left: box.left, right: box.right, top: box.top, bottom: box.bottom, line: box.top + box.line * (box.bottom - box.top) };
    for (const handle of handles) {
      handle.setAttribute('aria-valuenow', String(Math.round(values[handle.dataset.drag] * 1000) / 10));
      handle.classList.toggle('active', drag?.handle === handle);
    }
    let text = `Text box ${points(box.right - box.left, s.screen.w)} × ${points(box.bottom - box.top, s.screen.h)} pt, `
      + `reading line ${points(values.line, s.screen.h)} pt from the top`;
    if (!s.boxCustom && !held) text += ' (standard layout)';
    if (!s.glass) text += '. The iPad shows it in glass mode.';
    readout.textContent = text;
  }

  function pointerAt(event) {
    const rect = screen.getBoundingClientRect();
    return { x: (event.clientX - rect.left) / rect.width, y: (event.clientY - rect.top) / rect.height };
  }

  function startDrag(event) {
    const box = shownBox();
    if (!box || event.button !== 0 || drag) return;
    event.preventDefault();
    const handle = event.currentTarget;
    handle.setPointerCapture(event.pointerId);
    const readingY = box.top + box.line * (box.bottom - box.top);
    drag = { handle, kind: handle.dataset.drag, pointerId: event.pointerId, start: { ...box }, grab: pointerAt(event).y - readingY };
    held = { ...box };
    render();
  }

  function moveDrag(event) {
    if (!drag || event.pointerId !== drag.pointerId) return;
    held = dragBox(drag.kind, drag.start, pointerAt(event), { lineF: lineShare(), grab: drag.grab });
    render();
    queueSend(held);
  }

  function endDrag(event) {
    if (!drag || event.pointerId !== drag.pointerId) return;
    drag = null;
    hold(held);
    flushSend();
    render();
  }

  /** Arrow keys move a focused edge or the reading line a little; with shift, more. */
  function nudge(event) {
    const kind = event.currentTarget.dataset.drag;
    const across = kind === 'left' || kind === 'right';
    const direction = (across ? { ArrowLeft: -1, ArrowRight: 1 } : { ArrowUp: -1, ArrowDown: 1 })[event.key];
    const box = shownBox();
    if (!direction || !box || drag) return;
    event.preventDefault();
    event.stopPropagation();
    const step = direction * (event.shiftKey ? BIG_NUDGE : NUDGE);
    const readingY = box.top + box.line * (box.bottom - box.top);
    const at = { left: box.left, right: box.right, top: box.top, bottom: box.bottom, line: readingY }[kind];
    const point = across ? { x: at + step, y: 0 } : { x: 0, y: at + step };
    hold(dragBox(kind, box, point, { lineF: lineShare() }));
    queueSend(held);
    render();
  }

  for (const handle of handles) {
    handle.addEventListener('pointerdown', startDrag);
    handle.addEventListener('pointermove', moveDrag);
    handle.addEventListener('pointerup', endDrag);
    handle.addEventListener('pointercancel', endDrag);
    handle.addEventListener('keydown', nudge);
  }
  reset.addEventListener('click', () => {
    held = null;
    queued = null;
    clearTimeout(sendTimer);
    sendTimer = 0;
    send({ t: 'set', box: null });
  });
  new ResizeObserver(render).observe(stage);

  return {
    /** New state from the remote: status, script or position. */
    update(next) {
      state = next;
      const box = status()?.box;
      if (held && !drag && box && sameBox(box, held)) held = null;
      render();
    },
  };
}
