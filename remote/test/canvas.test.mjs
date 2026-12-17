import assert from 'node:assert/strict';
import { test } from 'node:test';
import { dragBox } from '../public/canvas.js';

// iPad Pro 12.9-inch in landscape with 60 pt text: a line is 82 of 1024 points.
const lineF = 82 / 1024;
const start = { left: 0.1, top: 0.2, right: 0.9, bottom: 0.8, line: 0.25 };
const readingY = (box) => box.top + box.line * (box.bottom - box.top);

function near(actual, expected, message) {
  assert.ok(Math.abs(actual - expected) < 1e-9, `${message ?? ''} ${actual} is not ${expected}`);
}

function assertBox(actual, expected) {
  for (const key of Object.keys(expected)) near(actual[key], expected[key], key);
}

test('each edge moves on its own and stops at the screen', () => {
  assertBox(dragBox('left', start, { x: 0.3, y: 0.5 }, { lineF }), { ...start, left: 0.3 });
  assertBox(dragBox('right', start, { x: 0.7, y: 0.5 }, { lineF }), { ...start, right: 0.7 });
  near(dragBox('left', start, { x: -0.2, y: 0 }, { lineF }).left, 0);
  near(dragBox('right', start, { x: 1.4, y: 0 }, { lineF }).right, 1);
  near(dragBox('top', start, { x: 0, y: -1 }, { lineF }).top, 0);
  near(dragBox('bottom', start, { x: 0, y: 2 }, { lineF }).bottom, 1);
});

test('the box stops at a fifth of the screen wide and two lines tall', () => {
  const narrow = dragBox('left', start, { x: 0.85, y: 0 }, { lineF });
  near(narrow.right - narrow.left, 0.2, 'width');
  const thin = dragBox('right', start, { x: 0, y: 0 }, { lineF });
  near(thin.right - thin.left, 0.2, 'width');
  const short = dragBox('bottom', start, { x: 0, y: 0.1 }, { lineF });
  near(short.bottom - short.top, 2 * lineF, 'height');
  const low = dragBox('top', start, { x: 0, y: 0.95 }, { lineF });
  near(low.bottom - low.top, 2 * lineF, 'height');
});

test('an edge leaves the reading line where it is on the screen, as far as the box allows', () => {
  const before = readingY(start);
  near(readingY(dragBox('top', start, { x: 0, y: 0.3 }, { lineF })), before, 'top edge');
  near(readingY(dragBox('bottom', start, { x: 0, y: 0.7 }, { lineF })), before, 'bottom edge');
  near(readingY(dragBox('left', start, { x: 0.4, y: 0 }, { lineF })), before, 'side edge');
  // Past it, the top edge carries the line down with it.
  near(dragBox('top', start, { x: 0, y: 0.5 }, { lineF }).line, 0, 'line');
  // The bottom edge pushes it up, so the line being read still fits in the box.
  const up = dragBox('bottom', start, { x: 0, y: 0.38 }, { lineF });
  near(up.bottom - readingY(up), lineF, 'room for the line');
});

test('the reading line drags inside the box, held where it was grabbed', () => {
  near(readingY(dragBox('line', start, { x: 0.5, y: 0.51 }, { lineF, grab: 0.01 })), 0.5);
  near(dragBox('line', start, { x: 0, y: 0 }, { lineF }).line, 0, 'top of the box');
  const lowest = dragBox('line', start, { x: 0, y: 1 }, { lineF });
  near(lowest.bottom - readingY(lowest), lineF, 'room for the line');
  assertBox(dragBox('line', start, { x: 0, y: 1 }, { lineF }), { left: 0.1, top: 0.2, right: 0.9, bottom: 0.8 });
});
