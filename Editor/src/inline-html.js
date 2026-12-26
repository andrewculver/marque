// Inline HTML that comes in two parts: `<kbd>` here, `</kbd>` there.
//
// The parser gives each tag as a node of its own, with the text between
// them as plain text. This plugin finds the pairs and draws them as a
// browser would: the text between the tags is wrapped in the element, and
// the tags are out of sight until the caret is in or next to the pair.
//
// It only draws. The document keeps its tags as they are.

import { Plugin, PluginKey } from '@milkdown/kit/prose/state'
import { Decoration, DecorationSet } from '@milkdown/kit/prose/view'
import DOMPurify from 'dompurify'

/// Elements that format a run of text and nothing else.
const INLINE_ELEMENTS = new Set([
  'abbr', 'b', 'bdi', 'bdo', 'big', 'cite', 'code', 'data', 'del', 'dfn',
  'em', 'i', 'ins', 'kbd', 'mark', 'q', 's', 'samp', 'small', 'span',
  'strike', 'strong', 'sub', 'sup', 'time', 'tt', 'u', 'var',
])

const OPENING = /^<([a-zA-Z][\w-]*)(?:\s[^<>]*)?>$/
const CLOSING = /^<\/([a-zA-Z][\w-]*)\s*>$/

/// The attributes of an opening tag that are safe to draw.
function attributesOf(tag, name) {
  const attributes = {}
  try {
    const fragment = DOMPurify.sanitize(`${tag}</${name}>`, {
      RETURN_DOM_FRAGMENT: true,
      FORBID_ATTR: ['contenteditable', 'autofocus'],
    })
    const element = fragment.firstElementChild
    if (element?.localName === name)
      for (const attribute of element.attributes)
        attributes[attribute.name] = attribute.value
  } catch {
    // No attributes, then.
  }
  return attributes
}

/// The pairs of tags in `doc`: for each the name of the element, the range
/// of the opening tag and the range of the closing tag.
export function findHtmlPairs(doc) {
  const pairs = []
  doc.descendants((block, position) => {
    if (!block.isTextblock) return true
    const open = []
    block.forEach((child, offset) => {
      if (child.type.name !== 'html') return
      const value = String(child.attrs.value ?? '').trim()
      const from = position + 1 + offset
      const range = { from, to: from + child.nodeSize }

      const closing = CLOSING.exec(value)
      if (closing) {
        const name = closing[1].toLowerCase()
        const index = open.findLastIndex((tag) => tag.name === name)
        if (index < 0) return
        const [opening] = open.splice(index)
        pairs.push({ name, value: opening.value, open: opening.range, close: range })
        return
      }

      const opening = OPENING.exec(value)
      if (!opening || value.endsWith('/>')) return
      const name = opening[1].toLowerCase()
      if (INLINE_ELEMENTS.has(name)) open.push({ name, value, range })
    })
    return false
  })
  return pairs
}

const key = new PluginKey('MARQUE_INLINE_HTML')

function build(doc, selection, pairs) {
  const decorations = []
  const active = []
  pairs.forEach((pair, index) => {
    const isActive =
      selection.from >= pair.open.from && selection.to <= pair.close.to
    if (isActive) active.push(index)

    if (pair.open.to < pair.close.from)
      decorations.push(
        Decoration.inline(pair.open.to, pair.close.from, {
          ...attributesOf(pair.value, pair.name),
          nodeName: pair.name,
        })
      )
    const tag = { class: isActive ? 'marque-html-tag marque-html-tag-active' : 'marque-html-tag' }
    decorations.push(Decoration.node(pair.open.from, pair.open.to, tag))
    decorations.push(Decoration.node(pair.close.from, pair.close.to, tag))
  })
  return {
    pairs,
    active: active.join(','),
    decorations: DecorationSet.create(doc, decorations),
  }
}

function activeKey(selection, pairs) {
  const active = []
  pairs.forEach((pair, index) => {
    if (selection.from >= pair.open.from && selection.to <= pair.close.to)
      active.push(index)
  })
  return active.join(',')
}

export function inlineHtmlPlugin() {
  return new Plugin({
    key,
    state: {
      init: (_, state) =>
        build(state.doc, state.selection, findHtmlPairs(state.doc)),
      apply(tr, value, _old, state) {
        if (tr.docChanged)
          return build(state.doc, state.selection, findHtmlPairs(state.doc))
        if (tr.selectionSet && activeKey(state.selection, value.pairs) !== value.active)
          return build(state.doc, state.selection, value.pairs)
        return value
      },
    },
    props: {
      decorations: (state) => key.getState(state)?.decorations,
    },
  })
}
