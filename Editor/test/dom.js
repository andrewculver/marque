// A DOM for the tests. Import this before the editor.
import { JSDOM } from 'jsdom'

const dom = new JSDOM('<!doctype html><html><body><main id="root"></main></body></html>', {
  pretendToBeVisual: true,
  url: 'http://localhost/',
})

const { window } = dom

for (const key of [
  'window', 'document', 'navigator', 'Node', 'Element', 'HTMLElement',
  'HTMLInputElement', 'DocumentFragment', 'MutationObserver', 'getComputedStyle',
  'Event', 'KeyboardEvent', 'MouseEvent', 'DOMParser', 'requestAnimationFrame',
  'cancelAnimationFrame', 'innerHeight', 'Text', 'Range', 'NodeFilter',
  // The editor hands these to the DOM, so they have to be the DOM's own.
  'AbortController', 'AbortSignal',
]) {
  if (!(key in window)) continue
  Object.defineProperty(globalThis, key, {
    configurable: true,
    writable: true,
    value: window[key],
  })
}

// jsdom has no layout. prosemirror-view asks for these when it scrolls the
// selection into view.
const emptyRect = { top: 0, left: 0, right: 0, bottom: 0, width: 0, height: 0 }
window.Range.prototype.getClientRects = () => []
window.Range.prototype.getBoundingClientRect = () => emptyRect
window.Element.prototype.getClientRects = () => []
window.Element.prototype.scrollIntoView = () => {}
window.document.elementFromPoint = () => null
window.scrollTo = () => {}

export { window }
