// The page that runs inside Marque's web view. It creates the editor and
// exposes `window.marque` for the app to call. What the editor has to tell
// the app goes through the `marque` script message handler.
//
// Opened in a browser, with no app around it, the page still works: the
// messages go to the console, and `?file=` loads a markdown file to try.

import { createMarqueEditor } from './editor.js'

const native = window.webkit?.messageHandlers?.marque

function post(type, payload = {}) {
  if (native) native.postMessage({ type, ...payload })
  else console.debug('[marque]', type, payload)
}

window.addEventListener('error', (event) => {
  post('error', { message: String(event.message ?? event.error) })
})
window.addEventListener('unhandledrejection', (event) => {
  post('error', { message: String(event.reason?.message ?? event.reason) })
})

const themeLink = document.getElementById('marque-theme')

// The stylesheet that is on its way, and what waits for it.
let themeOnItsWay = null

/// Point the theme at a stylesheet. Resolves when it has loaded, or could
/// not be loaded, so the app can wait before it shows the document.
function setTheme(href) {
  if (themeLink.getAttribute('href') === href) {
    // Asked for twice: the second waits for it as the first does.
    return themeOnItsWay?.href === href ? themeOnItsWay.loaded : Promise.resolve(true)
  }
  const theme = { href }
  theme.loaded = new Promise((resolve) => {
    const done = (loaded) => () => {
      clearTimeout(timer)
      // The link listens for the newest stylesheet only.
      if (themeOnItsWay === theme) {
        themeLink.onload = themeLink.onerror = null
        themeOnItsWay = null
      }
      resolve(loaded)
    }
    const timer = setTimeout(done(false), 1500)
    themeLink.onload = done(true)
    themeLink.onerror = done(false)
    themeLink.setAttribute('href', href)
  })
  themeOnItsWay = theme
  return theme.loaded
}

/// Relative links and images in the document are relative to its folder.
function setBase(href) {
  let base = document.querySelector('base')
  if (!href) return base?.remove()
  if (!base) {
    base = document.createElement('base')
    document.head.prepend(base)
  }
  base.setAttribute('href', href)
}

// The colors of the page, for the title bar of the window to take on: what
// is behind the document, and what its text is written in.

/// Any CSS color as `[red, green, blue, alpha]`, the first three 0 to 255.
function rgba(color) {
  try {
    const context = (rgba.canvas ??= document.createElement('canvas')).getContext('2d', { willReadFrequently: true })
    rgba.canvas.width = rgba.canvas.height = 1
    context.clearRect(0, 0, 1, 1)
    context.fillStyle = color
    context.fillRect(0, 0, 1, 1)
    const [red, green, blue, alpha] = context.getImageData(0, 0, 1, 1).data
    // A pixel has its color times its alpha. Take the alpha out again.
    if (alpha === 0) return [0, 0, 0, 0]
    return [red, green, blue, alpha / 255]
  } catch {
    return [0, 0, 0, 0]
  }
}

/// One color on top of another that is opaque.
function over([red, green, blue, alpha], [backRed, backGreen, backBlue]) {
  const mix = (front, back) => Math.round(front * alpha + back * (1 - alpha))
  return [mix(red, backRed), mix(green, backGreen), mix(blue, backBlue), 1]
}

function pageColors() {
  // What a page with no background of its own is drawn on, light or dark.
  const probe = document.createElement('div')
  probe.style.cssText = 'position:absolute;visibility:hidden;background-color:Canvas;color:CanvasText'
  document.body.appendChild(probe)
  let background = over(rgba(getComputedStyle(probe).backgroundColor), [255, 255, 255])
  probe.remove()

  for (const element of [document.documentElement, document.body]) {
    const color = rgba(getComputedStyle(element).backgroundColor)
    if (color[3] > 0) background = over(color, background)
  }
  const content = document.querySelector('.marque-document') ?? document.body
  const text = over(rgba(getComputedStyle(content).color), background)
  return { background: background.slice(0, 3), text: text.slice(0, 3) }
}

let reportedColors = ''
function reportColors() {
  const colors = pageColors()
  const encoded = JSON.stringify(colors)
  if (encoded === reportedColors) return
  reportedColors = encoded
  post('colors', colors)
}

function scrollFraction() {
  const range = document.documentElement.scrollHeight - window.innerHeight
  return range > 0 ? window.scrollY / range : 0
}

async function start() {
  const editor = await createMarqueEditor({
    root: document.getElementById('marque-root'),
    host: {
      change: (markdown) => post('change', { markdown }),
      format: (format) => post('format', { format }),
      openLink: (link) => post('openLink', link),
    },
  })

  // How many documents were asked for. A document waits for its
  // stylesheet, and the app can ask for another meanwhile: the last one
  // asked for is the one to show, whichever is ready first.
  let loads = 0

  window.marque = {
    /// Show a document. `options` can have `baseHref`, `themeHref` and
    /// `contentClass`. Returns `{ ok }`, with an `error` when the markdown
    /// could not be shown.
    async load(markdown, options = {}) {
      const mine = ++loads
      await this.configure(options)
      if (mine !== loads) return { ok: true, superseded: true }
      try {
        editor.load(markdown)
        window.scrollTo(0, 0)
        return { ok: true }
      } catch (error) {
        return { ok: false, error: String(error?.message ?? error) }
      }
    },

    sync(markdown) {
      try {
        return { ok: editor.sync(markdown) }
      } catch (error) {
        return { ok: false, error: String(error?.message ?? error) }
      }
    },

    async configure({ baseHref, themeHref, contentClass } = {}) {
      if (baseHref !== undefined) setBase(baseHref)
      if (contentClass !== undefined) editor.setContentClass(contentClass)
      if (themeHref !== undefined) await setTheme(themeHref)
      reportColors()
      return true
    },

    colors: pageColors,

    /// Ask again for the images that could not be loaded: the app was
    /// given their folder since.
    retryImages() {
      for (const image of document.querySelectorAll('.marque-document img[src]')) {
        if (image.complete && image.naturalWidth > 0) continue
        // Setting an address to what it is already asks for nothing.
        const src = image.getAttribute('src')
        image.removeAttribute('src')
        image.setAttribute('src', src)
      }
    },

    markdown: () => editor.markdown(),
    setReadOnly: (value) => editor.setReadOnly(value),
    command: (name, payload) => editor.command(name, payload),
    format: () => editor.format(),
    focus: () => editor.focus(),
    adoptSelection: () => editor.adoptSelection(),
    scrollToAnchor: (fragment) => editor.scrollToAnchor(fragment),
    scrollFraction,
    setScrollFraction(fraction) {
      const range = document.documentElement.scrollHeight - window.innerHeight
      window.scrollTo(0, Math.max(0, range) * fraction)
    },

    /// The caret, for the markdown editor to take over: where it is in
    /// `markdown`, the markdown of the document, and how far down the
    /// window (`top`, or `null` when it is out of sight).
    caret(markdown) {
      return { ...editor.selectionInMarkdown(markdown), top: editor.caretTop() }
    },

    /// Take the caret over from the markdown editor: put it where it was
    /// in `markdown`, and as far down the window when that is said.
    setCaret(markdown, anchor, head, top) {
      editor.selectInMarkdown(markdown, anchor, head)
      if (typeof top === 'number') editor.scrollCaretTo(top)
      return true
    },
  }

  // A stylesheet can have other colors for light and for dark.
  window.matchMedia('(prefers-color-scheme: dark)').addEventListener('change', () => {
    requestAnimationFrame(reportColors)
  })
  post('ready')

  if (!native) await loadForBrowser()
}

// For working on the editor in a browser.
async function loadForBrowser() {
  const query = new URLSearchParams(location.search)
  const file = query.get('file')
  const markdown = file
    ? await fetch(file).then((response) => response.text())
    : '# Marque\n\nThe editor is running without the app.\n'
  await window.marque.load(markdown, {
    themeHref: query.get('theme') ?? '../../Sources/Marque/Stylesheets/default.css',
    baseHref: file ? new URL(file, location.href).href : undefined,
    contentClass: query.get('class') ?? '',
  })
}

start().catch((error) => {
  post('error', { message: String(error?.stack ?? error) })
})
