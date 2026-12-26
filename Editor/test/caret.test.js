import './dom.js'

import assert from 'node:assert/strict'
import { after, before, describe, it } from 'node:test'

import { TextSelection } from '@milkdown/kit/prose/state'

const { createMarqueEditor } = await import('../src/editor.js')
const { carry } = await import('../src/caret-map.js')

// Markdown with most of what markdown has. Every word that a test names
// is in it once.
const SAMPLE = `---
title: Carets
---

# The heading of it

A paragraph with **boldly** set and _slanted_ words, some \`coded\` ones, a
[linked](other.md "Other") one, and a second line that is the same
paragraph. An escaped \\*star, an amper&amp;sand and a <kbd>keycap</kbd>.

- first item
- second with **strength**
  - nested deeper
-
- [ ] a task undone
- [x] a task finished

> A quoted line that runs on
> to another quoted line.

1. numbered
2. counted

\`\`\`js
const answer = 42
  indented(answer)
\`\`\`

| Left | Right |
| ---- | ----- |
| cellone | celltwo |

![a picture](images/field.svg) captioned after.

Setext title
------------

The closing paragraph.
`

describe('the caret, from one editor to the other', () => {
  let editor

  before(async () => {
    editor = await createMarqueEditor({
      root: document.getElementById('root'),
      host: { change() {}, format() {}, openLink() {} },
    })
    editor.load(SAMPLE)
  })

  after(() => editor.destroy())

  // The position in the document of `word`, plus `inside` characters.
  const positionOf = (word, inside = 0) => {
    let found = -1
    editor.view.state.doc.descendants((node, pos) => {
      if (found < 0 && node.isText && node.text.includes(word)) {
        found = pos + node.text.indexOf(word) + inside
      }
      return found < 0
    })
    assert.ok(found >= 0, `"${word}" is in the document`)
    return found
  }

  const placeCaret = (pos) => {
    const state = editor.view.state
    editor.view.dispatch(state.tr.setSelection(TextSelection.create(state.doc, pos)))
  }

  // What follows the caret of the document, as text.
  const afterCaret = (length) => {
    const { doc, selection } = editor.view.state
    return doc.textBetween(selection.head, Math.min(doc.content.size, selection.head + length), '\n')
  }

  const WORDS = [
    'heading', 'paragraph with', 'boldly', 'slanted', 'coded', 'linked', 'second line',
    'star', 'sand', 'keycap', 'first', 'strength', 'nested', 'undone', 'finished',
    'quoted line that', 'another', 'numbered', 'counted', 'answer = 42', 'indented',
    'Left', 'cellone', 'celltwo', 'captioned', 'Setext', 'closing',
  ]

  it('has every word of the test once in the markdown', () => {
    for (const word of WORDS) {
      assert.equal(SAMPLE.split(word).length - 1, 1, word)
    }
  })

  // A caret between plain text and a word that is marked is on the plain
  // side of it: what is typed there is plain, in the document, and so the
  // caret is before the syntax that opens the word, in the markdown.
  // (The linked word starts a line of its paragraph, with no plain text
  // right before it, and there the caret is at the word itself.)
  const OPENED_BY = { boldly: '**', slanted: '_', coded: '`', strength: '**' }

  it('finds the caret of the document in the markdown', () => {
    for (const word of WORDS) {
      for (const inside of [0, 2, word.length]) {
        placeCaret(positionOf(word, inside))
        const { anchor, head } = editor.selectionInMarkdown(SAMPLE)
        const opening = inside === 0 ? (OPENED_BY[word] ?? '').length : 0
        assert.equal(head, SAMPLE.indexOf(word) + inside - opening, `${word} + ${inside}`)
        assert.equal(anchor, head)
      }
    }
  })

  it('finds the caret of the markdown in the document', () => {
    for (const word of WORDS) {
      for (const inside of [0, 2]) {
        editor.selectInMarkdown(SAMPLE, SAMPLE.indexOf(word) + inside)
        assert.ok(editor.view.state.selection.empty)
        assert.equal(afterCaret(word.length - inside), word.slice(inside), `${word} + ${inside}`)
      }
      // After the last letter of it.
      editor.selectInMarkdown(SAMPLE, SAMPLE.indexOf(word) + word.length)
      const { doc, selection } = editor.view.state
      assert.equal(
        doc.textBetween(selection.head - word.length, selection.head, '\n'),
        word,
        `after ${word}`
      )
    }
  })

  it('comes back to where it was', () => {
    const map = []
    for (let offset = 0; offset <= SAMPLE.length; offset++) {
      editor.selectInMarkdown(SAMPLE, offset)
      map.push(editor.selectionInMarkdown(SAMPLE).head)
    }
    // Going over and back again changes nothing more.
    for (let offset = 0; offset <= SAMPLE.length; offset++) {
      editor.selectInMarkdown(SAMPLE, map[offset])
      assert.equal(editor.selectionInMarkdown(SAMPLE).head, map[offset], `offset ${offset}`)
    }
    // And a caret never goes further than the syntax around it.
    for (let offset = 0; offset <= SAMPLE.length; offset++) {
      const moved = Math.abs(map[offset] - offset)
      assert.ok(moved < 60, `offset ${offset} went to ${map[offset]}`)
    }
  })

  it('keeps a caret in the syntax of a line on that line', () => {
    const cases = [
      // Before the marker of a heading, and between marker and text.
      [SAMPLE.indexOf('# The heading'), 'The heading'],
      [SAMPLE.indexOf('# The heading') + 1, 'The heading'],
      // Before the stars of bold text.
      [SAMPLE.indexOf('**boldly'), 'boldly'],
      // Before the dash of a list item, and before its checkbox.
      [SAMPLE.indexOf('- first'), 'first'],
      [SAMPLE.indexOf('[ ] a task'), 'a task undone'],
      // Before the mark of a quote.
      [SAMPLE.indexOf('> A quoted'), 'A quoted'],
      // In the opening fence of code.
      [SAMPLE.indexOf('```js') + 2, 'const answer'],
    ]
    for (const [offset, text] of cases) {
      editor.selectInMarkdown(SAMPLE, offset)
      assert.equal(afterCaret(text.length), text, `offset ${offset}`)
    }
  })

  it('puts a caret after the syntax that closes a line at the end of its text', () => {
    const offset = SAMPLE.indexOf('**strength**') + '**strength**'.length
    editor.selectInMarkdown(SAMPLE, offset)
    const { doc, selection } = editor.view.state
    assert.equal(doc.textBetween(selection.head - 8, selection.head), 'strength')
    assert.equal(selection.$head.parentOffset, selection.$head.parent.content.size)
  })

  it('takes a selection over, both ends of it', () => {
    const from = SAMPLE.indexOf('boldly')
    const to = SAMPLE.indexOf('slanted') + 'slanted'.length
    editor.selectInMarkdown(SAMPLE, from, to)
    const { doc, selection } = editor.view.state
    assert.equal(doc.textBetween(selection.from, selection.to), 'boldly set and slanted')
    // Back in the markdown it starts before the stars that open the word.
    const opened = SAMPLE.indexOf('**boldly')
    assert.deepEqual(editor.selectionInMarkdown(SAMPLE), { anchor: opened, head: to })
    // Backwards as well.
    editor.selectInMarkdown(SAMPLE, to, from)
    assert.deepEqual(editor.selectionInMarkdown(SAMPLE), { anchor: to, head: opened })
  })

  it('stands in an empty list item', () => {
    // The item that is only a dash.
    const offset = SAMPLE.indexOf('-\n- [ ]') + 1
    editor.selectInMarkdown(SAMPLE, offset)
    const { $head } = editor.view.state.selection
    assert.equal($head.parent.content.size, 0, 'the caret is in an empty block')
    assert.equal(editor.selectionInMarkdown(SAMPLE).head, offset)
  })

  it('follows the document after an edit', () => {
    placeCaret(positionOf('closing'))
    editor.view.dispatch(editor.view.state.tr.insertText('very '))
    const markdown = editor.markdown()
    assert.ok(markdown.includes('The very closing paragraph.'))
    assert.equal(editor.selectionInMarkdown(markdown).head, markdown.indexOf('closing'))
    editor.selectInMarkdown(markdown, markdown.indexOf('boldly'))
    assert.equal(afterCaret(6), 'boldly')
    editor.load(SAMPLE)
  })

  it('reads markdown with other line endings', () => {
    const windows = SAMPLE.replace(/\n/g, '\r\n')
    editor.load(windows)
    for (const word of ['heading', 'second line', 'another', 'indented', 'celltwo', 'closing']) {
      placeCaret(positionOf(word))
      assert.equal(editor.selectionInMarkdown(windows).head, windows.indexOf(word), word)
      editor.selectInMarkdown(windows, windows.indexOf(word))
      assert.equal(afterCaret(word.length), word, word)
    }
    editor.load(SAMPLE)
  })

  it('starts with the caret at the top of the document', () => {
    // Past the front matter, in the heading.
    editor.load(SAMPLE)
    let { $head, empty } = editor.view.state.selection
    assert.ok(empty)
    assert.equal($head.parent.type.name, 'heading')
    assert.equal($head.parentOffset, 0)
    assert.equal(editor.markdown(), SAMPLE, 'and that is no edit')

    // Without front matter, in the first block.
    editor.load('A paragraph.\n\n# And a heading\n')
    ;({ $head } = editor.view.state.selection)
    assert.equal($head.parent.type.name, 'paragraph')
    assert.equal($head.pos, 1)

    // Front matter and nothing else: in the empty paragraph under it,
    // where the writing starts.
    editor.load('---\ntitle: Alone\n---\n')
    ;({ $head } = editor.view.state.selection)
    assert.equal($head.parent.type.name, 'paragraph')
    assert.equal($head.parent.content.size, 0)
    editor.load(SAMPLE)
  })

  it('finds a place again in text that is not quite the same', () => {
    assert.equal(carry(7, 'one two three four', 'one two three four'), 7)
    // A character more before the place.
    assert.equal(carry(8, 'one two three four', 'one  two three four'), 9)
    // And one less.
    assert.equal(carry(8, 'one two three four', 'onetwo three four'), 7)
    // The same words twice: the nearer ones.
    assert.equal(carry(22, 'aaa bbb ccc ddd / aaa bbb ccc ddd', 'x aaa bbb ccc ddd / aaa bbb ccc ddd'), 24)
  })
})
