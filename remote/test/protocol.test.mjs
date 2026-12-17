import assert from 'node:assert/strict';
import { test } from 'node:test';
import { authMessage, LineSplitter, MAX_LINE_BYTES, proofFor, readBox, validateCommand } from '../server.mjs';

// The same vector is pinned in Core/Tests/PrompterCoreTests/RemoteProtocolTests.swift, so the
// Mac and the iPad provably sign the same bytes.
const token = Buffer.from(Array.from({ length: 32 }, (_, i) => i)).toString('base64');

test('proofs match the vector the iPad is tested against', () => {
  assert.equal(token, 'AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=');
  assert.equal(
    authMessage('client', 'AAAAAAAAAAAAAAAAAAAAAA==', 'device-1').toString('utf8'),
    'prompter-remote/1|client|AAAAAAAAAAAAAAAAAAAAAA==|device-1',
  );
  assert.equal(proofFor(token, 'client', 'AAAAAAAAAAAAAAAAAAAAAA==', 'device-1'), 'OaoiJ4T9tPCbvTqahhDcAZmQ3V5LM/eOq/XjejsV61A=');
  assert.equal(proofFor(token, 'server', 'AQEBAQEBAQEBAQEBAQEBAQ==', 'server-1'), 'yQcxgdf0kUxRfmI2j4T/yJsPT90PHnlVPcGPgM9Kak8=');
});

test('the splitter joins chunks, drops a carriage return and skips blank lines', () => {
  const splitter = new LineSplitter();
  assert.deepEqual(splitter.push(Buffer.from('{"t":"pl')), []);
  assert.deepEqual(splitter.push(Buffer.from('ay"}\n{"t":"pause"}\r\n\n{"t":')), ['{"t":"play"}', '{"t":"pause"}']);
  assert.deepEqual(splitter.push(Buffer.from('"top"}\n')), ['{"t":"top"}']);
});

test('the splitter keeps a character that is cut between chunks whole', () => {
  const splitter = new LineSplitter();
  const bytes = Buffer.from('{"text":"café 🎬"}\n');
  const cut = bytes.indexOf(0xf0) + 2;
  assert.deepEqual(splitter.push(bytes.subarray(0, cut)), []);
  assert.deepEqual(splitter.push(bytes.subarray(cut)), ['{"text":"café 🎬"}']);
});

test('the splitter refuses a line that outgrows the limit', () => {
  const splitter = new LineSplitter(16);
  assert.deepEqual(splitter.push(Buffer.from('0123456789')), []);
  assert.throws(() => splitter.push(Buffer.from('0123456789')), /too long/);
  assert.throws(() => new LineSplitter(4).push(Buffer.from('0123456789\n')), /too long/);
});

test('page commands are checked and trimmed before they reach the iPad', () => {
  const sent = (body) => validateCommand(body).command;
  const refused = (body) => {
    const { command, error } = validateCommand(body);
    assert.equal(command, undefined, JSON.stringify(body));
    return error;
  };
  assert.deepEqual(sent({ t: 'load', text: 'Hello', at: 5, extra: true }), { t: 'load', text: 'Hello' });
  assert.deepEqual(sent({ t: 'play', by: 3 }), { t: 'play' });
  assert.deepEqual(sent({ t: 'lines', by: -1 }), { t: 'lines', by: -1 });
  assert.deepEqual(sent({ t: 'seek', at: 0 }), { t: 'seek', at: 0 });
  assert.deepEqual(
    sent({ t: 'set', speed: 5, mode: 'speech', fontSize: 120, align: 'right', flipH: true, flipV: false, glass: false }),
    { t: 'set', speed: 5, mode: 'speech', fontSize: 120, align: 'right', flipH: true, flipV: false },
  );
  const box = { left: 0.1, top: 0.2, right: 0.7, bottom: 0.9, line: 0.25 };
  assert.deepEqual(sent({ t: 'set', box: { ...box, colour: 'red' } }), { t: 'set', box }, 'only the five fractions travel');
  assert.deepEqual(sent({ t: 'set', box: null }), { t: 'set', box: null }, 'null puts back the standard layout');
  assert.deepEqual(sent({ t: 'set', box: { ...box, left: 0.5 } }), { t: 'set', box: { ...box, left: 0.5 } }, 'a fifth of the width is enough');
  for (const body of [
    null,
    [],
    'play',
    { t: 'ping' },
    { t: 'paired', token },
    { t: 'load', text: 42 },
    { t: 'lines', by: 0 },
    { t: 'lines', by: 1.5 },
    { t: 'lines', by: 51 },
    { t: 'seek', at: -1 },
    { t: 'seek', at: '3' },
    { t: 'set' },
    { t: 'set', speed: 4 },
    { t: 'set', speed: 50.5 },
    { t: 'set', speed: '50' },
    { t: 'set', fontSize: 15 },
    { t: 'set', fontSize: 121 },
    { t: 'set', fontSize: '60' },
    { t: 'set', mode: 'wpm' },
    { t: 'set', align: 'justify' },
    { t: 'set', flipH: 'yes' },
    { t: 'set', flipV: 1 },
    { t: 'set', box: 'full' },
    { t: 'set', box: [] },
    { t: 'set', box: {} },
    { t: 'set', box: { ...{ left: 0.1, top: 0.2, right: 0.7, bottom: 0.9, line: 0.25 }, right: 0.05 } },
    { t: 'set', box: { ...{ left: 0.1, top: 0.2, right: 0.7, bottom: 0.9, line: 0.25 }, left: 0.55 } },
    { t: 'set', box: { ...{ left: 0.1, top: 0.2, right: 0.7, bottom: 0.9, line: 0.25 }, bottom: 1.01 } },
    { t: 'set', box: { ...{ left: 0.1, top: 0.2, right: 0.7, bottom: 0.9, line: 0.25 }, top: -0.1 } },
    { t: 'set', box: { ...{ left: 0.1, top: 0.2, right: 0.7, bottom: 0.9, line: 0.25 }, top: 0.95 } },
    { t: 'set', box: { ...{ left: 0.1, top: 0.2, right: 0.7, bottom: 0.9, line: 0.25 }, line: 1.5 } },
    { t: 'set', box: { ...{ left: 0.1, top: 0.2, right: 0.7, bottom: 0.9, line: 0.25 }, line: NaN } },
    { t: 'set', box: { ...{ left: 0.1, top: 0.2, right: 0.7, bottom: 0.9, line: 0.25 }, left: '0.1' } },
  ]) {
    assert.ok(refused(body));
  }
});

test('a text box is five fractions of the screen, edges in order', () => {
  const box = { left: 0.1, top: 0.2, right: 0.7, bottom: 0.9, line: 0.25 };
  assert.deepEqual(readBox(box), box);
  assert.equal(readBox(null), null);
  assert.equal(readBox({ ...box, line: undefined }), null);
  assert.equal(readBox({ ...box, right: 0.1 }), null);
  assert.equal(readBox({ ...box, bottom: Infinity }), null);
  assert.equal(readBox({ ...box, top: true }), null);
});

test('a load that would not fit on one line is refused, counting bytes, not characters', () => {
  // 3 bytes each in UTF-8: under the character cap, over the 8 MiB line.
  const wide = '\u65e5'.repeat(Math.ceil(MAX_LINE_BYTES / 3) + 10);
  assert.match(validateCommand({ t: 'load', text: wide }).error, /too long/);
  assert.equal(validateCommand({ t: 'load', text: 'a'.repeat(1_000_000) }).command.t, 'load');
});
