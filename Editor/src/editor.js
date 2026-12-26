// The WYSIWYG markdown editor. It knows nothing about the native app: the
// host passes callbacks in, and `main.js` wires those to the web view bridge.

import {
  Editor,
  editorViewCtx,
  editorViewOptionsCtx,
  preserveSourceCtx,
  remarkCtx,
  remarkStringifyOptionsCtx,
  rootCtx,
} from '@milkdown/kit/core'
import { clipboard } from '@milkdown/kit/plugin/clipboard'
import { cursor } from '@milkdown/kit/plugin/cursor'
import {
  frontmatter,
  remarkFrontmatterPlugin,
} from '@milkdown/kit/plugin/frontmatter'
import { history } from '@milkdown/kit/plugin/history'
import { indent } from '@milkdown/kit/plugin/indent'
import {
  listener,
  listenerConfigCtx,
  listenerCtx,
} from '@milkdown/kit/plugin/listener'
import {
  codeBlockAttr,
  commonmark,
  createCodeBlockCommand,
  emphasisSchema,
  htmlSchema,
  inlineCodeAttr,
  insertHrCommand,
  insertImageCommand,
  liftListItemCommand,
  remarkUnsupportedPlugin,
  removeLinkCommand,
  setLinkCommand,
  sinkListItemCommand,
  strongSchema,
  toggleBlockquoteCommand,
  toggleBulletListCommand,
  toggleInlineCodeCommand,
  toggleOrderedListCommand,
  turnIntoTextCommand,
  wrapInHeadingCommand,
} from '@milkdown/kit/preset/commonmark'
import {
  addColAfterCommand,
  addColBeforeCommand,
  addRowAfterCommand,
  addRowBeforeCommand,
  getGfmFormat,
  gfm,
  insertTableCommand,
  taskCheckboxPlugin,
  toggleStrikethroughCommand,
  toggleTaskListCommand,
} from '@milkdown/kit/preset/gfm'
import { toggleMark } from '@milkdown/kit/prose/commands'
import { redo, redoDepth, undo, undoDepth } from '@milkdown/kit/prose/history'
import { keymap } from '@milkdown/kit/prose/keymap'
import { Plugin, Selection, TextSelection } from '@milkdown/kit/prose/state'
import { Decoration, DecorationSet } from '@milkdown/kit/prose/view'
import {
  deleteColumn,
  deleteRow,
  deleteTable,
  isInTable,
} from '@milkdown/kit/prose/tables'
import {
  $prose,
  $view,
  callCommand,
  getMarkdown,
  replaceAll,
  setMarkdown,
} from '@milkdown/kit/utils'

import { caretMap } from './caret-map.js'
import { detectConventions } from './conventions.js'
import { renderHtmlNode } from './html-node.js'
import { inlineHtmlPlugin } from './inline-html.js'
import { slugify } from './slug.js'

const BASE_CLASS = 'marque-document markdown-body'

/// Create the editor inside `root`.
///
/// `host` receives:
/// - `change(markdown)` when an edit changes the markdown,
/// - `format(state)` when the formatting at the selection changes,
/// - `openLink({ href, newWindow })` when a link is clicked.
export async function createMarqueEditor({ root, host }) {
  let contentClass = ''

  // The markdown the document was last given, and whether an edit has
  // changed it since. A document that nobody typed in is never written in
  // other words than its own, whatever the serializer would make of it.
  let givenMarkdown = ''
  let editedSinceGiven = false

  // The serializer keeps a reference to this object and reads it every time
  // it writes, so `load` can change how markdown is written per document.
  const stringifyOptions = {}

  // A document that is to be read and not changed: nothing can be typed
  // into it, and no command, click or paste changes it. What the app gives
  // it, with `load` and `sync`, it still takes.
  let readOnly = false
  let fromHost = false
  const asHost = (body) => {
    fromHost = true
    try {
      return body()
    } finally {
      fromHost = false
    }
  }
  const readOnlyGuard = $prose(
    () =>
      new Plugin({
        filterTransaction: (transaction) =>
          !readOnly || fromHost || !transaction.docChanged,
      })
  )

  const linkClick = $prose(
    () =>
      new Plugin({
        props: {
          handleDOMEvents: {
            click(view, event) {
              const anchor = closestLink(event.target, view.dom)
              if (!anchor) return false
              event.preventDefault()
              // ⌥-click places the caret in a link without following it,
              // and so does finishing a drag that selects part of one.
              if (event.altKey || event.button !== 0) return false
              if (!view.state.selection.empty) return false
              host.openLink({
                href: anchor.getAttribute('href') ?? '',
                newWindow: event.metaKey,
              })
              return true
            },
          },
        },
      })
  )

  // Bold and italic are written with the marker that the document uses:
  // `_so_` in a document that says `_so_`. The presets always write `*`.
  const toggleMarked = (ctx, schema, option) => (state, dispatch) =>
    toggleMark(schema.type(ctx), { marker: stringifyOptions[option] })(
      state,
      dispatch
    )
  const markKeys = $prose((ctx) =>
    keymap({
      'Mod-b': toggleMarked(ctx, strongSchema, 'strong'),
      'Mod-i': toggleMarked(ctx, emphasisSchema, 'emphasis'),
    })
  )

  // Raw HTML in the markdown is shown the way a browser would show it,
  // when it can stand on its own. See `html-node.js`.
  const htmlView = $view(htmlSchema.node, () => (node) => {
    const dom = document.createElement('span')
    dom.dataset.type = 'html'
    dom.dataset.value = node.attrs.value
    dom.setAttribute('spellcheck', 'false')
    renderHtmlNode(dom, node.attrs.value)
    return { dom, ignoreMutation: () => true }
  })

  // Front matter is settings, not prose. Like code, it is not spell checked.
  const quietFrontMatter = $prose(
    () =>
      new Plugin({
        props: {
          decorations(state) {
            const first = state.doc.firstChild
            if (first?.type.name !== 'frontmatter') return null
            return DecorationSet.create(state.doc, [
              Decoration.node(0, first.nodeSize, { spellcheck: 'false' }),
            ])
          },
        },
      })
  )

  const editor = await Editor.make()
    .config((ctx) => {
      ctx.set(rootCtx, root)
      ctx.set(codeBlockAttr.key, () => ({ pre: { spellcheck: 'false' }, code: {} }))
      ctx.set(inlineCodeAttr.key, () => ({ spellcheck: 'false' }))
      ctx.set(preserveSourceCtx, true)
      ctx.set(remarkFrontmatterPlugin.options.key, ['yaml', 'toml'])
      ctx.set(listenerConfigCtx, { debounce: 120 })
      ctx.update(remarkStringifyOptionsCtx, (prev) =>
        Object.assign(stringifyOptions, prev, detectConventions(''))
      )
      ctx.update(editorViewOptionsCtx, (prev) => ({
        ...prev,
        editable: () => !readOnly,
        attributes: () => ({
          class: contentClass ? `${BASE_CLASS} ${contentClass}` : BASE_CLASS,
          spellcheck: 'true',
          // What VoiceOver is told the page is.
          role: 'textbox',
          'aria-multiline': 'true',
          'aria-label': 'Document',
        }),
      }))

      const listeners = ctx.get(listenerCtx)
      listeners.markdownUpdated((_ctx, markdown, previous) => {
        if (markdown === previous) return
        editedSinceGiven = true
        host.change(markdown)
      })
      listeners.stateUpdated(() => scheduleFormatReport())
    })
    .use(commonmark)
    .use(gfm)
    .use(frontmatter)
    .use(taskCheckboxPlugin)
    .use(remarkUnsupportedPlugin)
    .use(history)
    .use(listener)
    .use(clipboard)
    .use(cursor)
    .use(indent)
    .use(linkClick)
    .use(markKeys)
    .use(htmlView)
    .use($prose(() => inlineHtmlPlugin()))
    .use(quietFrontMatter)
    .use(readOnlyGuard)
    .create()

  const view = () => editor.ctx.get(editorViewCtx)
  const call = (command, payload) =>
    editor.action(callCommand(command.key, payload))
  const run = (command) => command(view().state, view().dispatch, view())
  const format = () => {
    const state = view().state
    return {
      ...editor.action((ctx) => getGfmFormat(ctx, state)),
      inTable: isInTable(state),
      canUndo: undoDepth(state) > 0,
      canRedo: redoDepth(state) > 0,
      hasSelection: !state.selection.empty,
    }
  }

  let formatScheduled = false
  let lastFormat = ''
  function reportFormat() {
    formatScheduled = false
    const current = format()
    // The positions of a link change as the caret moves through it. Only
    // the link itself matters to a menu.
    const summary = {
      ...current,
      link: current.link ? current.link.href : null,
    }
    const encoded = JSON.stringify(summary)
    if (encoded === lastFormat) return
    lastFormat = encoded
    host.format(summary)
  }
  function scheduleFormatReport() {
    if (formatScheduled) return
    formatScheduled = true
    queueMicrotask(reportFormat)
  }

  const commands = {
    bold: () => run(toggleMarked(editor.ctx, strongSchema, 'strong')),
    italic: () => run(toggleMarked(editor.ctx, emphasisSchema, 'emphasis')),
    strikethrough: () => call(toggleStrikethroughCommand),
    inlineCode: () => call(toggleInlineCodeCommand),
    heading: (level) =>
      !level || format().headingLevel === level
        ? call(turnIntoTextCommand)
        : call(wrapInHeadingCommand, level),
    paragraph: () => call(turnIntoTextCommand),
    blockquote: () => call(toggleBlockquoteCommand),
    bulletList: () => call(toggleBulletListCommand),
    orderedList: () => call(toggleOrderedListCommand),
    taskList: () => call(toggleTaskListCommand),
    codeBlock: (language) => call(createCodeBlockCommand, language || ''),
    horizontalRule: () => call(insertHrCommand),
    indent: () => call(sinkListItemCommand),
    outdent: () => call(liftListItemCommand),
    setLink: (payload) =>
      payload?.href ? call(setLinkCommand, payload) : call(removeLinkCommand),
    removeLink: () => call(removeLinkCommand),
    insertImage: (payload) => call(insertImageCommand, payload),
    insertTable: (payload) =>
      call(insertTableCommand, { row: 3, col: 3, ...payload }),
    addRowBefore: () => call(addRowBeforeCommand),
    addRowAfter: () => call(addRowAfterCommand),
    addColumnBefore: () => call(addColBeforeCommand),
    addColumnAfter: () => call(addColAfterCommand),
    deleteRow: () => run(deleteRow),
    deleteColumn: () => run(deleteColumn),
    deleteTable: () => run(deleteTable),
    undo: () => run(undo),
    redo: () => run(redo),
  }

  // A click on the empty page around or below the document belongs to the
  // document: put the caret at the nearest end.
  function onPageMouseDown(event) {
    const editable = view().dom
    if (event.button !== 0 || editable.contains(event.target)) return
    if (event.target instanceof Element && event.target.closest('a, button, input'))
      return
    event.preventDefault()
    const { top } = editable.getBoundingClientRect()
    const atStart = event.clientY < top
    const state = view().state
    const selection = atStart
      ? Selection.atStart(state.doc)
      : Selection.atEnd(state.doc)
    view().dispatch(state.tr.setSelection(selection))
    view().focus()
  }
  document.addEventListener('mousedown', onPageMouseDown)

  return {
    /// Replace the document. The undo history starts over.
    load(markdown) {
      Object.assign(stringifyOptions, detectConventions(markdown))
      asHost(() => editor.action(replaceAll(markdown, true)))
      // The caret starts at the top of the document, in its first block.
      // Front matter is settings, and not where the writing starts: the
      // caret is in the block after it.
      const state = view().state
      const first = state.doc.firstChild
      const past = first?.type.name === 'frontmatter' && state.doc.childCount > 1
      const start = Selection.near(state.doc.resolve(past ? first.nodeSize : 0), 1)
      view().dispatch(state.tr.setSelection(start).setMeta('addToHistory', false))
      givenMarkdown = markdown
      editedSinceGiven = false
      lastFormat = ''
      scheduleFormatReport()
    },

    /// Take over markdown that changed outside of the editor. Only the
    /// parts that differ change, so the caret and the scroll position stay.
    sync(markdown) {
      // Report what waits to be reported first, as an edit of the old text.
      editor.action((ctx) => ctx.get(listenerCtx).flush())
      Object.assign(stringifyOptions, detectConventions(markdown))
      const applied = asHost(() =>
        editor.action(
          setMarkdown(markdown, { addToHistory: false, origin: 'host' })
        )
      )
      if (applied) {
        givenMarkdown = markdown
        editedSinceGiven = false
      }
      return applied
    },

    /// The markdown of the document, right now.
    markdown() {
      editor.action((ctx) => ctx.get(listenerCtx).flush())
      return editedSinceGiven ? editor.action(getMarkdown()) : givenMarkdown
    },

    command(name, payload) {
      const command = commands[name]
      if (!command || readOnly) return false
      const done = Boolean(command(payload))
      view().focus()
      return done
    },

    format,

    /// Whether the document is only to be read.
    setReadOnly(value) {
      readOnly = Boolean(value)
      view().setProps({})
    },

    /// Extra classes for the element that holds the document, so a
    /// stylesheet written for `.prose` or `.post-body` applies to it.
    setContentClass(value) {
      contentClass = String(value ?? '').trim()
      view().setProps({})
    },

    /// Scroll to the heading or element that a `#fragment` names.
    scrollToAnchor(fragment) {
      const target = findAnchor(view().dom, fragment)
      if (!target) return false
      target.scrollIntoView({ block: 'start' })
      try {
        const position = view().posAtDOM(target, 0)
        const state = view().state
        view().dispatch(
          state.tr.setSelection(TextSelection.near(state.doc.resolve(position)))
        )
      } catch {
        // The target is inside rendered HTML. Scrolling is enough.
      }
      return true
    },

    /// Make the selection of the page the selection of the editor. Find
    /// selects its match in the page while the editor is not looking.
    adoptSelection() {
      const selection = window.getSelection()
      const dom = view().dom
      if (!selection || selection.rangeCount === 0) return false
      if (!dom.contains(selection.anchorNode) || !dom.contains(selection.focusNode))
        return false
      try {
        const state = view().state
        const anchor = view().posAtDOM(selection.anchorNode, selection.anchorOffset)
        const head = view().posAtDOM(selection.focusNode, selection.focusOffset)
        view().dispatch(
          state.tr.setSelection(TextSelection.create(state.doc, anchor, head))
        )
        return true
      } catch {
        return false
      }
    },

    /// Where the selection is in `markdown`, which is the markdown of the
    /// document: `{ anchor, head }`, counted as a string counts.
    selectionInMarkdown(markdown) {
      const { doc, selection } = view().state
      const map = caretMap(doc, editor.ctx.get(remarkCtx).parse(markdown), markdown)
      return {
        anchor: map.toSource(selection.anchor),
        head: map.toSource(selection.head),
      }
    },

    /// Put the selection where `anchor` and `head` are in `markdown`, the
    /// markdown of the document. The page is not scrolled.
    selectInMarkdown(markdown, anchor, head = anchor) {
      const state = view().state
      const map = caretMap(state.doc, editor.ctx.get(remarkCtx).parse(markdown), markdown)
      const $anchor = state.doc.resolve(map.toDocument(anchor))
      const $head = state.doc.resolve(map.toDocument(head))
      view().dispatch(state.tr.setSelection(TextSelection.between($anchor, $head)))
      return true
    },

    /// How far down the window the caret is: 0 at the top, 1 at the
    /// bottom. `null` when it is out of sight.
    caretTop() {
      const height = window.innerHeight
      if (!(height > 0)) return null
      try {
        const { top, bottom } = view().coordsAtPos(view().state.selection.head)
        return bottom < 0 || top > height ? null : top / height
      } catch {
        return null
      }
    },

    /// Scroll the page so that the caret is `top` of the way down the
    /// window.
    scrollCaretTo(top) {
      try {
        const at = view().coordsAtPos(view().state.selection.head)
        window.scrollBy(0, at.top - top * window.innerHeight)
        return true
      } catch {
        return false
      }
    },

    focus() {
      view().focus()
    },

    get dom() {
      return view().dom
    },

    /// The prosemirror view, for the tests.
    get view() {
      return view()
    },

    destroy() {
      document.removeEventListener('mousedown', onPageMouseDown)
      return editor.destroy()
    },
  }
}

function closestLink(target, within) {
  if (!(target instanceof Element)) return null
  const anchor = target.closest('a[href]')
  return anchor && within.contains(anchor) ? anchor : null
}

function findAnchor(dom, fragment) {
  let wanted = String(fragment ?? '').replace(/^#/, '')
  try {
    wanted = decodeURIComponent(wanted)
  } catch {
    // Not percent-encoded after all.
  }
  if (!wanted) return dom.firstElementChild

  const named = [...dom.querySelectorAll('[id], a[name]')].find(
    (element) =>
      element.id === wanted || element.getAttribute('name') === wanted
  )
  if (named) return named

  const slug = slugify(wanted)
  return (
    [...dom.querySelectorAll('h1, h2, h3, h4, h5, h6')].find(
      (heading) => slugify(heading.textContent ?? '') === slug
    ) ?? null
  )
}
