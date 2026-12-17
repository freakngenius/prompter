import assert from 'node:assert/strict';
import { test } from 'node:test';
import { stripMarkdown } from '../public/markdown.js';

// The first cases mirror Core/Tests/PrompterCoreTests/MarkdownStripTests.swift one for one.

test('headings', () => {
  assert.equal(stripMarkdown('# Title\n## Sub heading\nBody'), 'Title\nSub heading\nBody');
});

test('bold, italic and strike', () => {
  assert.equal(
    stripMarkdown('This is **bold** and *italic* and __under__ and _em_ and ~~gone~~.'),
    'This is bold and italic and under and em and gone.',
  );
});

test('underscores inside words are kept', () => {
  assert.equal(stripMarkdown('snake_case_name stays'), 'snake_case_name stays');
});

test('links and images keep their text', () => {
  assert.equal(stripMarkdown('See [the docs](https://example.com) and ![alt text](img.png).'), 'See the docs and alt text.');
});

test('lists', () => {
  assert.equal(stripMarkdown('- one\n* two\n+ three\n1. four\n2) five'), 'one\ntwo\nthree\nfour\nfive');
});

test('inline and fenced code', () => {
  assert.equal(stripMarkdown('Run `swift test` now.\n```swift\nlet x = 1\n```\nDone'), 'Run swift test now.\nlet x = 1\nDone');
});

test('block quote and rule', () => {
  assert.equal(stripMarkdown('> quoted line\n\n---\n\nafter'), 'quoted line\n\nafter');
});

test('blank lines collapse to one paragraph break', () => {
  assert.equal(stripMarkdown('\n\na\n\n\n\nb\n\n'), 'a\n\nb');
});

test('plain text is untouched', () => {
  const text = 'this is Notch a teleprompter that lives in the notch of your Mac\nit helps you speak clearly';
  assert.equal(stripMarkdown(text), text);
});

// Where JavaScript regular expressions differ from the Swift (ICU) ones.

test('underscores inside non-English words are kept, as in Swift', () => {
  assert.equal(stripMarkdown('naïve_café_word stays'), 'naïve_café_word stays');
});

test('non-breaking spaces at the ends of a line are trimmed, as in Swift', () => {
  assert.equal(stripMarkdown(' Hello \nWorld'), 'Hello\nWorld');
});

test('a Windows line ending is one line break', () => {
  assert.equal(stripMarkdown('# One\r\nTwo\r\n'), 'One\nTwo');
});
