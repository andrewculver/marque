// Where the caret of the styled document is in its markdown, and back.
//
// The two are tied by their text. Take the syntax out of markdown and what
// is left, piece after piece, is the text of the document: the n-th
// character of one is the n-th character of the other. So a caret is said as
// "after character n" or "before character n", which both sides understand,
// and each side knows where its characters are: the document by position,
// the markdown by offset.
//
// Nothing here knows about the editor. `tree` is markdown as remark parses
// it, with positions. `doc` is a prosemirror document.

/// A soft line break in the text of markdown, with the spaces before it.
/// The editor has a node of its own for it, and so it is not text there.
const softBreak = /[\t ]*(?:\r?\n|\r)/y

/// How far to look ahead for a character that is not where it should be.
const REACH = 240

/// The characters of `source` that are text in the document, in order:
/// `text`, and for the n-th of them where it starts and ends in `source`.
export function sourceCharacters(tree, source) {
  const pieces = []
  const starts = []
  const ends = []
  let last = 0

  const leaf = (node, from, softBreaks) => {
    const value = typeof node.value === 'string' ? node.value : ''
    if (!value) return
    const to = node.position?.end?.offset
    // A node without a place: its text stands where the last one ended.
    if (from == null || to == null) {
      for (let k = 0; k < value.length; k++) {
        starts.push(last)
        ends.push(last)
      }
      pieces.push(value)
      return
    }

    let j = from
    let k = 0
    let text = ''
    const put = (start, end) => {
      starts.push(start)
      ends.push(end)
      text += value[k]
      k++
      j = end
    }
    while (k < value.length) {
      const v = value[k]
      if (softBreaks && (v === ' ' || v === '\t' || v === '\n' || v === '\r')) {
        softBreak.lastIndex = k
        const match = softBreak.exec(value)
        if (match) {
          k += match[0].length
          // The line ends in the markdown as well. What starts the next
          // line (`> `, the indentation of a list) is passed over when
          // its text is looked for.
          j = afterLineEnd(source, j, to)
          continue
        }
      }
      const s = j < to ? source[j] : undefined
      // `&amp;` and its kind are one character, or the two halves of one.
      // An `&` that stands for itself is followed by the same in both.
      const entity =
        s === '&' && !(v === '&' && value[k + 1] === source[j + 1]) ? entityEnd(source, j, to) : -1
      if (entity > 0) {
        const pair = isHighSurrogate(v) && k + 1 < value.length
        put(j, entity)
        if (pair) put(j, entity)
      } else if (s === v) {
        put(j, j + 1)
      } else if (s === '\\' && source[j + 1] === v) {
        // An escaped character. The caret stays out of the escape.
        put(j, j + 2)
      } else if (v === ' ' && (s === '\n' || s === '\r')) {
        // The end of a line inside a code span reads as a space.
        put(j, s === '\r' && source[j + 1] === '\n' ? j + 2 : j + 1)
      } else {
        // The start of a continuation line, the padding of a code span,
        // or markdown this does not know: the character is further on.
        let look = j + 1
        const limit = Math.min(to, j + REACH)
        while (look < limit && source[look] !== v) look++
        if (look < limit) put(look, look + 1)
        else put(j, j)
      }
    }
    pieces.push(text)
    last = Math.max(last, j)
  }

  const walk = (node) => {
    const from = node.position?.start?.offset
    switch (node.type) {
      case 'text':
        return leaf(node, from, true)
      case 'inlineCode': {
        // Past the backticks that open it.
        let start = from
        while (start != null && source[start] === '`') start++
        return leaf(node, start, false)
      }
      case 'code': {
        // Fenced code starts on the line after the fence.
        const fenced = from != null && (source[from] === '`' || source[from] === '~')
        return leaf(node, fenced ? afterLineEnd(source, from, node.position.end.offset) : from, false)
      }
      case 'yaml':
      case 'toml':
        return leaf(node, from == null ? from : afterLineEnd(source, from, node.position.end.offset), false)
      case 'html':
        // Shown as what it is, and not text to put a caret in.
        return
      default:
        for (const child of node.children ?? []) walk(child)
    }
  }
  walk(tree)

  return { text: pieces.join(''), starts, ends, length: starts.length }
}

/// The characters of `doc` that are text, in order: `text`, and the runs
/// they come in, each with the position of its first character.
export function documentCharacters(doc) {
  const pieces = []
  const runs = []
  let length = 0
  doc.descendants((node, pos) => {
    if (!node.isText) return true
    runs.push({ pos, index: length, length: node.text.length })
    pieces.push(node.text)
    length += node.text.length
    return false
  })
  return { text: pieces.join(''), runs, length }
}

/// A map between the carets of `doc` and those of `source`, the markdown
/// of that document.
export function caretMap(doc, tree, source) {
  const inSource = sourceCharacters(tree, source)
  const inDocument = documentCharacters(doc)

  // How many characters of the document are before `pos`.
  const countBefore = (pos) => {
    let count = 0
    for (const run of inDocument.runs) {
      if (run.pos >= pos) break
      count = run.index + Math.min(run.length, pos - run.pos)
    }
    return count
  }

  // The position of the n-th character of the document.
  const positionOf = (index) => {
    const runs = inDocument.runs
    let low = 0
    let high = runs.length - 1
    while (low < high) {
      const middle = (low + high + 1) >> 1
      if (runs[middle].index <= index) low = middle
      else high = middle - 1
    }
    const run = runs[low]
    return run.pos + (index - run.index)
  }

  const hasText = (node, from, to) => {
    let found = false
    node.nodesBetween(from, to, (child) => {
      if (child.isText) found = true
      return !found
    })
    return found
  }

  // The caret of the document, as a character and a side of it.
  const describeDocument = (pos) => {
    const $pos = doc.resolve(Math.max(0, Math.min(pos, doc.content.size)))
    const index = countBefore($pos.pos)
    const block = $pos.parent
    if (!block.isTextblock) {
      return { index, side: index < inDocument.length ? 'before' : 'after' }
    }
    const offset = $pos.parentOffset
    if ($pos.nodeBefore?.isText) return { index, side: 'after' }
    if ($pos.nodeAfter?.isText) return { index, side: 'before' }
    if (hasText(block, 0, offset)) return { index, side: 'after' }
    if (hasText(block, offset, block.content.size)) return { index, side: 'before' }
    return { index, side: 'empty' }
  }

  // The start of the line of `offset` in the markdown.
  const lineStart = (offset) => {
    let start = offset
    while (start > 0 && source[start - 1] !== '\n' && source[start - 1] !== '\r') start--
    return start
  }

  // An empty block has no text to stand at. When it has a line of its own
  // in the markdown, as the `- ` of an empty item has, that is the line
  // before the text that follows: the end of it, or nothing.
  const emptyLineBefore = (index) => {
    if (index >= inSource.length) return -1
    const next = lineStart(inSource.starts[index])
    if (next === 0) return -1
    let end = next - 1
    if (source[end] === '\n' && source[end - 1] === '\r') end--
    const start = lineStart(end)
    const floor = index > 0 ? inSource.ends[index - 1] : 0
    if (start < floor || source.slice(start, end).trim() === '') return -1
    return end
  }

  const offsetOf = ({ index, side }) => {
    const { starts, ends, length } = inSource
    if (length === 0) return 0
    if (side === 'empty') {
      const end = emptyLineBefore(index)
      if (end >= 0) return end
      side = index > 0 ? 'after' : 'before'
    }
    if (side === 'after' && index > 0) return ends[Math.min(index, length) - 1]
    if (index < length) return starts[index]
    return ends[length - 1]
  }

  // The caret of the markdown, as a character and a side of it.
  const describeSource = (offset) => {
    const { starts, ends, length } = inSource
    if (length === 0) return { index: 0, side: 'before' }
    // The first character that ends after the caret.
    let low = 0
    let high = length
    while (low < high) {
      const middle = (low + high) >> 1
      if (ends[middle] > offset) high = middle
      else low = middle + 1
    }
    const index = low
    if (index < length && starts[index] <= offset) {
      const joined = index > 0 && ends[index - 1] === offset
      return { index, side: joined ? 'after' : 'before' }
    }
    if (index === 0) return { index, side: 'before' }

    // In the syntax between two characters, or on a line without text.
    const before = source.slice(ends[index - 1], offset)
    const after = index < length ? source.slice(offset, starts[index]) : ''
    const linesBefore = countLineEnds(before)
    const linesAfter = countLineEnds(after)
    if (linesBefore === 0) return { index, side: 'after' }
    if (index === length) return { index, side: 'after' }
    if (linesAfter === 0) return { index, side: 'before' }
    const own = source.slice(lineStart(offset), offset) + after.split(/\r?\n|\r/)[0]
    if (linesAfter === 1 && own.trim() !== '') return { index, side: 'empty' }
    return { index, side: linesAfter < linesBefore ? 'before' : 'after' }
  }

  // The empty block that is last before the n-th character, if there is
  // one after the character before it.
  const emptyBlockBefore = (index) => {
    const to = index < inDocument.length ? positionOf(index) : doc.content.size
    const from = index > 0 ? positionOf(index - 1) + 1 : 0
    let found = -1
    doc.nodesBetween(from, to, (node, pos) => {
      if (node.isTextblock && node.content.size === 0 && pos >= from && pos < to) found = pos + 1
      return true
    })
    return found
  }

  const positionFor = ({ index, side }) => {
    const { length } = inDocument
    if (length === 0) return Math.min(1, doc.content.size)
    if (side === 'empty') {
      const found = emptyBlockBefore(index)
      if (found >= 0) return found
      side = index < length ? 'before' : 'after'
    }
    if (side === 'after' && index > 0) return positionOf(Math.min(index, length) - 1) + 1
    if (index < length) return positionOf(index)
    return positionOf(length - 1) + 1
  }

  return {
    /// The offset in the markdown of the caret at `pos` of the document.
    toSource(pos) {
      const at = describeDocument(pos)
      const index = carry(at.index, inDocument.text, inSource.text)
      const offset = offsetOf({ index, side: at.side })
      return Math.max(0, Math.min(offset, source.length))
    },

    /// The position in the document of the caret at `offset` of the
    /// markdown.
    toDocument(offset) {
      const at = describeSource(Math.max(0, Math.min(offset, source.length)))
      const index = carry(at.index, inSource.text, inDocument.text)
      const pos = positionFor({ index, side: at.side })
      return Math.max(0, Math.min(pos, doc.content.size))
    },

    /// Whether the two have the same text, as they should.
    exact: inDocument.text === inSource.text,
  }
}

/// The place in `to` of what is at `index` in `from`. They are the same
/// text, and then the place is the same. Where markdown is read in a way
/// this does not know, they differ a little, and the place is where the
/// text around the index is found again, nearest to where it was.
export function carry(index, from, to) {
  if (from === to) return index
  const guess = Math.round((index * to.length) / Math.max(1, from.length))
  for (const span of [48, 24, 12, 6, 3]) {
    const before = from.slice(Math.max(0, index - span), index)
    const after = from.slice(index, index + span)
    const tries = [
      [before + after, before.length],
      [after, 0],
      [before, before.length],
    ]
    for (const [needle, shift] of tries) {
      if (needle.length < Math.min(span, 3)) continue
      const found = nearest(to, needle, guess - shift)
      if (found >= 0) return found + shift
    }
  }
  return Math.min(to.length, guess)
}

function nearest(text, needle, around) {
  const from = Math.max(0, Math.min(around, text.length))
  const after = text.indexOf(needle, from)
  const before = text.lastIndexOf(needle, from)
  if (after < 0) return before
  if (before < 0) return after
  return from - before <= after - from ? before : after
}

/// The offset after the end of the line that `from` is on, or `to`.
function afterLineEnd(source, from, to) {
  for (let i = from; i < to; i++) {
    if (source[i] === '\n') return i + 1
    if (source[i] === '\r') return source[i + 1] === '\n' ? i + 2 : i + 1
  }
  return to
}

/// The offset after the `;` of the entity that starts at `from`, or -1.
function entityEnd(source, from, to) {
  const limit = Math.min(to, from + 34)
  for (let i = from + 1; i < limit; i++) {
    const c = source[i]
    if (c === ';') return i > from + 1 ? i + 1 : -1
    if (!/[A-Za-z0-9#]/.test(c)) return -1
  }
  return -1
}

function isHighSurrogate(character) {
  const code = character.charCodeAt(0)
  return code >= 0xd800 && code <= 0xdbff
}

function countLineEnds(text) {
  return (text.match(/\r\n|\n|\r/g) ?? []).length
}
