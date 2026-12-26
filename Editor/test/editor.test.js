import './dom.js'

import assert from 'node:assert/strict'
import { after, before, describe, it } from 'node:test'

import { TextSelection } from '@milkdown/kit/prose/state'

const { createMarqueEditor } = await import('../src/editor.js')

const SAMPLE = `---
title: Field notes
tags: [one, two]
---

Field notes
===========

Some *emphasis*, some __strong__, and a [link](other.md "Other").

* first
* second
    * nested

1) one
2) two

| Left | Right |
|:-----|------:|
| a    |     b |

- [ ] todo
- [x] done

\`\`\`js
const answer = 42
\`\`\`

A reference [link][ref] and snake_case_word and 2 * 3 * 4.

[ref]: https://example.com
`

describe('the editor', () => {
  let editor
  const events = { changes: [], links: [], formats: [] }

  before(async () => {
    editor = await createMarqueEditor({
      root: document.getElementById('root'),
      host: {
        change: (markdown) => events.changes.push(markdown),
        openLink: (link) => events.links.push(link),
        format: (format) => events.formats.push(format),
      },
    })
  })

  after(() => editor.destroy())

  // Type `text` at the end of the block that has `needle`.
  function typeAfter(needle, text) {
    const pm = currentView()
    let position = null
    pm.state.doc.descendants((node, pos) => {
      if (position == null && node.isTextblock && node.textContent.includes(needle))
        position = pos + node.nodeSize - 1
    })
    assert.notEqual(position, null, `no block with "${needle}"`)
    pm.dispatch(
      pm.state.tr
        .setSelection(TextSelection.create(pm.state.doc, position))
        .insertText(text, position)
    )
  }

  const currentView = () => editor.view

  it('gives an untouched document back byte for byte', () => {
    editor.load(SAMPLE)
    assert.equal(editor.markdown(), SAMPLE)
    assert.deepEqual(events.changes, [])
  })

  it('rewrites only the block that was edited', () => {
    editor.load(SAMPLE)
    typeAfter('second', '!')
    const markdown = editor.markdown()
    assert.notEqual(markdown, SAMPLE)

    // Everything but the list that was typed in is as it was.
    assert.ok(markdown.startsWith('---\ntitle: Field notes\ntags: [one, two]\n---\n'))
    assert.ok(markdown.includes('Field notes\n===========\n'))
    assert.ok(markdown.includes('Some *emphasis*, some __strong__, and a [link](other.md "Other").'))
    assert.ok(markdown.includes('| Left | Right |\n|:-----|------:|\n| a    |     b |'))
    assert.ok(markdown.includes('1) one\n2) two'))
    assert.ok(markdown.includes('[ref]: https://example.com'))
    assert.ok(markdown.includes('snake_case_word and 2 * 3 * 4.'))

    // The edited list keeps the bullet of the document.
    assert.match(markdown, /^\* second!$/m)
    assert.equal(events.changes.at(-1), markdown)
  })

  it('comes back to the original text when the edit is undone', () => {
    editor.load(SAMPLE)
    typeAfter('second', '!')
    assert.notEqual(editor.markdown(), SAMPLE)
    assert.equal(editor.command('undo'), true)
    assert.equal(editor.markdown(), SAMPLE)
  })

  it('writes new content the way the document is written', () => {
    editor.load('Intro with _soft_ and __hard__ words.\n\nSecond\n\nThird\n\n+ a\n+ b\n')
    const select = (from, to) =>
      currentView().dispatch(
        currentView().state.tr.setSelection(
          TextSelection.create(currentView().state.doc, from, to)
        )
      )
    select(1, 6)
    editor.command('italic')
    select(7, 11)
    editor.command('bold')
    typeAfter('Second', '')
    editor.command('bulletList')

    const markdown = editor.markdown()
    assert.match(markdown, /^_Intro_ __with__ _soft_ and __hard__ words\.$/m)
    assert.match(markdown, /^\+ Second$/m)
    assert.ok(markdown.includes('+ a\n+ b'))
  })

  it('takes an outside change without a report or an undo step', () => {
    editor.load('# One\n\nTwo\n')
    const before = events.changes.length
    assert.equal(editor.sync('# One\n\nTwo and a half\n'), true)
    assert.equal(editor.markdown(), '# One\n\nTwo and a half\n')
    assert.equal(events.changes.length, before)
    assert.equal(editor.format().canUndo, false)
  })

  it('reports the format at the selection', () => {
    editor.load('# Title\n\n- [ ] task with **bold**\n')
    typeAfter('Title', '')
    assert.equal(editor.format().headingLevel, 1)
    typeAfter('task', '')
    const format = editor.format()
    assert.equal(format.list, 'task')
    assert.equal(format.strong, true)
  })

  it('runs commands', () => {
    editor.load('Plain\n')
    typeAfter('Plain', '')
    assert.equal(editor.command('heading', 2), true)
    assert.equal(editor.markdown(), '## Plain\n')
    assert.equal(editor.command('heading', 2), true)
    assert.equal(editor.markdown(), 'Plain\n')
    assert.equal(editor.command('bulletList'), true)
    assert.equal(editor.markdown(), '- Plain\n')
    assert.equal(editor.command('taskList'), true)
    assert.equal(editor.markdown(), '- [ ] Plain\n')
    assert.equal(editor.command('nonsense'), false)
  })

  it('opens a link on a click, and not on an ⌥-click', () => {
    editor.load('See [the guide](docs/guide.md#setup) here.\n')
    const anchor = editor.dom.querySelector('a')
    assert.ok(anchor)
    events.links.length = 0

    anchor.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, button: 0 }))
    assert.deepEqual(events.links, [{ href: 'docs/guide.md#setup', newWindow: false }])

    anchor.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, button: 0, altKey: true }))
    assert.equal(events.links.length, 1)
  })

  it('draws raw HTML that stands on its own and shows the rest as source', () => {
    editor.load('<div align="center"><b>Hi</b><script>alert(1)</script></div>\n\nPress <kbd>K</kbd> now.\n\n<!-- note -->\n')
    const rendered = editor.dom.querySelector('.marque-html-rendered')
    assert.ok(rendered)
    assert.ok(rendered.classList.contains('marque-html-block'))
    assert.equal(rendered.querySelector('b').textContent, 'Hi')
    assert.equal(rendered.querySelector('script'), null)
    assert.equal(editor.dom.querySelectorAll('.marque-html-source').length, 2)
    assert.equal(editor.dom.querySelector('.marque-html-comment').textContent, '<!-- note -->')
    // And none of that changes the markdown.
    assert.ok(editor.markdown().includes('<script>alert(1)</script>'))
  })

  it('draws a pair of inline tags as the element, and shows the tags at the caret', () => {
    const markdown = 'Press <kbd class="key" onclick="x()">Esc</kbd> to <b>stop</b>.\n\nElsewhere\n'
    editor.load(markdown)
    typeAfter('Elsewhere', '')

    const key = editor.dom.querySelector('kbd')
    assert.ok(key)
    assert.equal(key.textContent, 'Esc')
    assert.equal(key.className, 'key')
    assert.equal(key.getAttribute('onclick'), null)
    assert.equal(editor.dom.querySelector('b').textContent, 'stop')
    assert.equal(editor.dom.querySelectorAll('.marque-html-tag').length, 4)
    assert.equal(editor.dom.querySelectorAll('.marque-html-tag-active').length, 0)

    // With the caret in "Esc" its two tags show.
    let position = null
    currentView().state.doc.descendants((node, pos) => {
      if (position == null && node.isText && node.text === 'Esc') position = pos + 1
    })
    currentView().dispatch(
      currentView().state.tr.setSelection(TextSelection.create(currentView().state.doc, position))
    )
    assert.equal(editor.dom.querySelectorAll('.marque-html-tag-active').length, 2)
    assert.equal(editor.markdown(), markdown)
  })

  it('keeps the spell checker out of code, front matter and raw HTML', () => {
    editor.load('---\ntitle: x\n---\n\nUse `npm isntall` here.\n\n```sh\nmkdir foo\n```\n\n<kbd>K</kbd>\n')
    const quiet = (selector) => editor.dom.querySelector(selector)?.getAttribute('spellcheck')
    assert.equal(quiet('pre[data-type="frontmatter"]'), 'false')
    assert.equal(quiet('p > code'), 'false')
    assert.equal(quiet('pre[data-language="sh"]'), 'false')
    assert.equal(quiet('span[data-type="html"]'), 'false')
    assert.equal(editor.dom.getAttribute('spellcheck'), 'true')
  })

  it('finds the heading a fragment names', () => {
    editor.load('# Top\n\n## Getting Started!\n\ntext\n')
    assert.equal(editor.scrollToAnchor('#getting-started'), true)
    assert.equal(editor.scrollToAnchor('nowhere'), false)
  })

  it('puts extra classes on the document element', () => {
    editor.setContentClass('prose post-body')
    assert.ok(editor.dom.classList.contains('prose'))
    assert.ok(editor.dom.classList.contains('marque-document'))
    editor.setContentClass('')
    assert.ok(!editor.dom.classList.contains('prose'))
  })

  it('takes no changes to a document that is only to be read', () => {
    editor.load('Plain\n\n- [ ] todo\n')
    editor.setReadOnly(true)
    assert.equal(editor.dom.getAttribute('contenteditable'), 'false')

    // No command, and nothing that is typed or pasted.
    const changes = events.changes.length
    assert.equal(editor.command('heading', 2), false)
    assert.equal(editor.command('horizontalRule'), false)
    typeAfter('Plain', '!')
    assert.equal(editor.markdown(), 'Plain\n\n- [ ] todo\n')
    assert.equal(events.changes.length, changes)

    // What the app gives it, it takes.
    assert.equal(editor.sync('Plain, changed on disk\n'), true)
    assert.equal(editor.markdown(), 'Plain, changed on disk\n')
    editor.load('Another\n')
    assert.equal(editor.markdown(), 'Another\n')
    assert.equal(editor.dom.getAttribute('contenteditable'), 'false')

    editor.setReadOnly(false)
    assert.equal(editor.dom.getAttribute('contenteditable'), 'true')
    typeAfter('Another', '!')
    assert.equal(editor.markdown(), 'Another!\n')
  })
})
