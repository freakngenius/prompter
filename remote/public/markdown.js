// Port of Core/Sources/PrompterCore/MarkdownStrip.swift, so a .md script opened on the Mac
// reads the same as one opened on the iPad. One difference on purpose: a Windows line ending
// is one line break here, where the Swift version splits it into two.

const heading = /^\s{0,3}#{1,6}\s+/;
const blockquote = /^\s{0,3}>\s?/;
const listMarker = /^\s*(?:[-*+]|\d+[.)])\s+/;
const rule = /^\s*(?:(?:-\s*){3,}|(?:\*\s*){3,}|(?:_\s*){3,})$/;
const image = /!\[([^\]]*)\]\([^)]*\)/g;
const link = /\[([^\]]*)\]\([^)]*\)/g;
const inlineCode = /`([^`]*)`/g;
const strong = /(\*\*|__)(.+?)\1/g;
// \w in the Swift original (ICU) is Unicode-aware; JavaScript's is ASCII, so spell it out.
const emphasis = /(?<![\p{L}\p{M}\p{Nd}\p{Pc}*])(\*|_)(?!\s)(.+?)(?<!\s)\1(?![\p{L}\p{M}\p{Nd}\p{Pc}*])/gu;
const strike = /~~(.+?)~~/g;
const escapes = /\\([\\`*_{}[\]()#+\-.!>~])/g;

// Swift's .whitespaces: tab plus every Unicode space separator, but not line breaks.
const trimSpaces = (s) => s.replace(/^[\t\p{Zs}]+|[\t\p{Zs}]+$/gu, '');

export function stripMarkdown(markdown) {
  const out = [];
  let inFence = false;
  for (const raw of markdown.split(/\r\n|\r|\n/)) {
    const trimmed = trimSpaces(raw);
    if (trimmed.startsWith('```') || trimmed.startsWith('~~~')) {
      inFence = !inFence;
      continue;
    }
    if (inFence) {
      out.push(raw);
      continue;
    }
    if (rule.test(trimmed)) {
      out.push('');
      continue;
    }
    const line = raw
      .replace(heading, '')
      .replace(blockquote, '')
      .replace(listMarker, '')
      .replace(image, '$1')
      .replace(link, '$1')
      .replace(inlineCode, '$1')
      .replace(strong, '$2')
      .replace(emphasis, '$2')
      .replace(strike, '$1')
      .replaceAll('**', '')
      .replace(escapes, '$1');
    out.push(line);
  }
  // Collapse runs of blank lines to one paragraph break; drop blanks at either end.
  const result = [];
  for (const line of out) {
    if (trimSpaces(line) === '') {
      if (result.length > 0 && result[result.length - 1] !== '') result.push('');
    } else {
      result.push(trimSpaces(line));
    }
  }
  while (result.length > 0 && result[result.length - 1] === '') result.pop();
  return result.join('\n');
}
