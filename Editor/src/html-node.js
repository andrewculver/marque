// Raw HTML in a markdown document.
//
// The parser hands every piece of raw HTML over as one node with the HTML
// as its text. A piece that can stand on its own, such as
// `<img src="a.png" width="200">` or `<div align="center">…</div>`, is
// drawn the way a browser draws it, after it is sanitized. A piece that
// cannot, such as the lone `<kbd>` before a word, is shown as its source.

import DOMPurify from 'dompurify'

const VOID_ELEMENTS = new Set([
  'area', 'br', 'col', 'embed', 'hr', 'img', 'input', 'source', 'track', 'wbr',
])

// Elements that make the HTML a block of its own and not part of a line.
const BLOCK_ELEMENTS = new Set([
  'address', 'article', 'aside', 'blockquote', 'center', 'details', 'div',
  'dl', 'figure', 'footer', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'header',
  'hr', 'nav', 'ol', 'p', 'picture', 'pre', 'section', 'table', 'ul', 'video',
])

const SANITIZE_OPTIONS = {
  RETURN_DOM_FRAGMENT: true,
  FORBID_TAGS: ['style', 'form', 'input', 'button', 'textarea', 'select', 'option'],
  FORBID_ATTR: ['contenteditable', 'autofocus'],
}

/// Whether `html` is one element from its opening tag to its closing tag,
/// or one element that has no closing tag.
export function isSelfContained(html) {
  const value = html.trim()
  const opening = /^<([a-zA-Z][\w:-]*)(?:\s[^>]*)?>/.exec(value)
  if (!opening) return false
  const name = opening[1].toLowerCase()
  if (VOID_ELEMENTS.has(name) || opening[0].endsWith('/>'))
    return opening[0].length === value.length
  return new RegExp(`</${name}\\s*>$`, 'i').test(value)
}

export function isComment(html) {
  return /^<!--[\s\S]*-->$/.test(html.trim())
}

/// Fill `dom` with what stands for the raw HTML `value`.
export function renderHtmlNode(dom, value) {
  if (isComment(value)) {
    dom.className = 'marque-html-comment'
    dom.textContent = value.trim()
    return
  }

  if (isSelfContained(value)) {
    try {
      const fragment = DOMPurify.sanitize(value, SANITIZE_OPTIONS)
      if (fragment.childNodes.length > 0) {
        const first = fragment.firstElementChild?.localName
        dom.className = BLOCK_ELEMENTS.has(first)
          ? 'marque-html-rendered marque-html-block'
          : 'marque-html-rendered'
        dom.contentEditable = 'false'
        dom.replaceChildren(fragment)
        return
      }
    } catch {
      // Show the source instead.
    }
  }

  dom.className = 'marque-html-source'
  dom.textContent = value
}
