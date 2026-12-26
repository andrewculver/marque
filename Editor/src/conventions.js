// Markdown has several spellings for the same thing: `-` or `*` for a
// bullet, `*word*` or `_word_` for emphasis. A block that is edited gets
// written again, and it should be written the way the rest of the document
// is written. This reads those habits from a document.

const count = (text, pattern) => (text.match(pattern) ?? []).length

function mostUsed(candidates, fallback) {
  let best = fallback
  let bestCount = 0
  for (const [value, total] of candidates) {
    if (total > bestCount) {
      best = value
      bestCount = total
    }
  }
  return best
}

/// Options for remark-stringify that match how `markdown` is written.
export function detectConventions(markdown) {
  // Code is not prose: a `*` in a code block says nothing about bullets.
  const text = String(markdown ?? '')
    .replace(/^(`{3,}|~{3,})[^\n]*\n[\s\S]*?^\1[ \t]*$/gm, '')
    .replace(/`[^`\n]*`/g, '')

  const bullet = mostUsed(
    [
      ['-', count(text, /^[ \t]*-[ \t]+\S/gm)],
      ['*', count(text, /^[ \t]*\*[ \t]+\S/gm)],
      ['+', count(text, /^[ \t]*\+[ \t]+\S/gm)],
    ],
    '-'
  )

  const emphasis = mostUsed(
    [
      ['*', count(text, /(?<![*\w\\])\*(?=[^\s*])[^*\n]*?(?<=[^\s*])\*(?![*\w])/g)],
      ['_', count(text, /(?<![_\w\\])_(?=[^\s_])[^_\n]*?(?<=[^\s_])_(?![_\w])/g)],
    ],
    '*'
  )

  const strong = mostUsed(
    [
      ['*', count(text, /\*\*(?=\S)[^\n]*?(?<=\S)\*\*/g)],
      ['_', count(text, /(?<!\w)__(?=\S)[^\n]*?(?<=\S)__(?!\w)/g)],
    ],
    '*'
  )

  const rule = mostUsed(
    [
      ['-', count(text, /^[ \t]{0,3}(?:-[ \t]*){3,}$/gm)],
      ['*', count(text, /^[ \t]{0,3}(?:\*[ \t]*){3,}$/gm)],
      ['_', count(text, /^[ \t]{0,3}(?:_[ \t]*){3,}$/gm)],
    ],
    '-'
  )

  const source = String(markdown ?? '')
  const fence = mostUsed(
    [
      ['`', count(source, /^[ \t]{0,3}`{3,}/gm)],
      ['~', count(source, /^[ \t]{0,3}~{3,}/gm)],
    ],
    '`'
  )

  return {
    bullet,
    // A list right after another list needs a different marker to stay a
    // list of its own.
    bulletOther: bullet === '-' ? '*' : '-',
    emphasis,
    strong,
    rule,
    fence,
    fences: true,
    listItemIndent: 'one',
  }
}
