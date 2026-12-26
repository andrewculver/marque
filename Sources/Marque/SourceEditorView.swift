import AppKit

/// The raw markdown editor: a plain text view with light syntax coloring.
final class SourceEditorView: NSView, NSTextViewDelegate, NSTextStorageDelegate {
    /// Called when the user changes the text, not when `setText` does.
    var onChange: ((String) -> Void)?

    let scrollView = NSScrollView()
    let textView: NSTextView

    private var highlighter = MarkdownHighlighter()

    /// The widest the column of text gets, in characters.
    private static let columns: CGFloat = 96
    private static let baseFontSize: CGFloat = 13

    var zoom: CGFloat = 1 {
        didSet {
            guard zoom != oldValue else { return }
            applyFont()
        }
    }

    init() {
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        textView = NSTextView(frame: .zero, textContainer: container)

        super.init(frame: .zero)

        storage.delegate = self

        textView.delegate = self
        textView.isRichText = false
        textView.setAccessibilityLabel("Markdown")
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.usesFontPanel = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.isContinuousSpellCheckingEnabled = true
        textView.isGrammarCheckingEnabled = false
        textView.drawsBackground = true
        textView.backgroundColor = .textBackgroundColor
        textView.insertionPointColor = .controlAccentColor
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]

        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor
        scrollView.borderType = .noBorder
        scrollView.frame = bounds
        scrollView.autoresizingMask = [.width, .height]
        addSubview(scrollView)

        applyFont()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    // MARK: - Text

    var text: String { textView.string }

    /// Replace the text from outside. The undo history starts over.
    func setText(_ newText: String) {
        guard newText != textView.string else { return }
        let selection = textView.selectedRange()
        textView.string = newText
        textView.undoManager?.removeAllActions(withTarget: textView)
        if let storage = textView.textStorage {
            textView.undoManager?.removeAllActions(withTarget: storage)
        }
        let length = (newText as NSString).length
        textView.setSelectedRange(NSRange(location: min(selection.location, length), length: 0))
    }

    func focus() {
        window?.makeFirstResponder(textView)
    }

    var scrollFraction: Double {
        get {
            let visible = scrollView.contentView.bounds
            let range = textView.frame.height - visible.height
            return range > 0 ? Double(visible.minY / range) : 0
        }
        set {
            layoutSubtreeIfNeeded()
            if let container = textView.textContainer {
                textView.layoutManager?.ensureLayout(for: container)
            }
            let visible = scrollView.contentView.bounds
            let range = max(0, textView.frame.height - visible.height)
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: range * CGFloat(newValue)))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
    }

    // MARK: - The caret, to and from the styled editor

    /// The caret, for the styled editor to take over.
    var caret: EditorCaret {
        let range = textView.selectedRange()
        // A text view does not say which end of a selection is the moving
        // one. The far end is taken for it.
        return EditorCaret(anchor: range.location, head: NSMaxRange(range), top: caretTop(at: NSMaxRange(range)))
    }

    /// Take the caret over from the styled editor: select what it had
    /// selected, and scroll so that the caret is as far down the view.
    func setCaret(_ caret: EditorCaret) {
        let length = (textView.string as NSString).length
        let anchor = max(0, min(caret.anchor, length))
        let head = max(0, min(caret.head, length))
        textView.setSelectedRange(NSRange(location: min(anchor, head), length: abs(head - anchor)))
        guard let top = caret.top, let line = lineRect(at: head) else { return }
        var visible = scrollView.contentView.bounds
        visible.origin.y = line.minY - CGFloat(top) * visible.height
        scrollView.contentView.scroll(to: scrollView.contentView.constrainBoundsRect(visible).origin)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    /// The line that the character at `location` is on, in the text view.
    private func lineRect(at location: Int) -> NSRect? {
        guard let layoutManager = textView.layoutManager, let container = textView.textContainer else { return nil }
        layoutSubtreeIfNeeded()
        layoutManager.ensureLayout(for: container)
        let length = (textView.string as NSString).length
        var rect: NSRect
        if location >= length {
            // After the last character: the empty line under the text when
            // the text ends with a line end, or else the last line.
            rect = layoutManager.extraLineFragmentRect
            if rect.height == 0 {
                guard length > 0 else { return nil }
                rect = layoutManager.lineFragmentRect(
                    forGlyphAt: layoutManager.glyphIndexForCharacter(at: length - 1), effectiveRange: nil)
            }
        } else {
            rect = layoutManager.lineFragmentRect(
                forGlyphAt: layoutManager.glyphIndexForCharacter(at: max(0, location)), effectiveRange: nil)
        }
        let origin = textView.textContainerOrigin
        return rect.offsetBy(dx: origin.x, dy: origin.y)
    }

    private func caretTop(at location: Int) -> Double? {
        guard let line = lineRect(at: location) else { return nil }
        let visible = scrollView.contentView.bounds
        guard visible.height > 0, line.maxY > visible.minY, line.minY < visible.maxY else { return nil }
        return Double((line.minY - visible.minY) / visible.height)
    }

    // MARK: - Editing commands

    /// Put `prefix` and `suffix` around the selection, or take them away
    /// when they are there already.
    func toggleWrap(prefix: String, suffix: String) {
        let string = textView.string as NSString
        let selection = textView.selectedRange()
        let selected = string.substring(with: selection)

        let before = NSRange(location: selection.location - prefix.utf16.count, length: prefix.utf16.count)
        let after = NSRange(location: NSMaxRange(selection), length: suffix.utf16.count)
        if before.location >= 0, NSMaxRange(after) <= string.length,
            string.substring(with: before) == prefix, string.substring(with: after) == suffix
        {
            let whole = NSRange(location: before.location, length: NSMaxRange(after) - before.location)
            replace(whole, with: selected, select: NSRange(location: before.location, length: selection.length))
            return
        }

        replace(
            selection, with: prefix + selected + suffix,
            select: NSRange(location: selection.location + prefix.utf16.count, length: selection.length))
    }

    /// Make the lines of the selection start with `prefix`: `## `, `> `,
    /// `- `. A line that starts with it already loses it.
    func toggleLinePrefix(_ prefix: String, replacing pattern: String? = nil) {
        let string = textView.string as NSString
        let lines = string.lineRange(for: textView.selectedRange())
        var text = string.substring(with: lines)
        let endsWithNewline = text.hasSuffix("\n")
        if endsWithNewline { text.removeLast() }

        let rows = text.components(separatedBy: "\n")
        let allPrefixed = !prefix.isEmpty && rows.allSatisfy { $0.hasPrefix(prefix) || $0.isEmpty }
        let changed = rows.map { row -> String in
            if row.isEmpty && rows.count > 1 { return row }
            if allPrefixed { return String(row.dropFirst(prefix.count)) }
            var bare = row
            if let pattern, let existing = bare.range(of: pattern, options: .regularExpression) {
                bare.removeSubrange(existing)
            }
            return prefix + bare
        }

        let result = changed.joined(separator: "\n") + (endsWithNewline ? "\n" : "")
        let length = (result as NSString).length - (endsWithNewline ? 1 : 0)
        replace(lines, with: result, select: NSRange(location: lines.location + length, length: 0))
    }

    func insert(_ text: String) {
        let selection = textView.selectedRange()
        replace(
            selection, with: text,
            select: NSRange(location: selection.location + (text as NSString).length, length: 0))
    }

    var selectedText: String {
        (textView.string as NSString).substring(with: textView.selectedRange())
    }

    private func replace(_ range: NSRange, with text: String, select selection: NSRange) {
        guard textView.shouldChangeText(in: range, replacementString: text) else { return }
        textView.replaceCharacters(in: range, with: text)
        textView.didChangeText()
        textView.setSelectedRange(selection)
        textView.scrollRangeToVisible(selection)
    }

    // MARK: - Look

    private func applyFont() {
        highlighter.fontSize = (Self.baseFontSize * zoom).rounded()
        textView.font = highlighter.baseFont
        textView.defaultParagraphStyle = highlighter.paragraphStyle
        textView.typingAttributes = highlighter.baseAttributes
        if let storage = textView.textStorage {
            storage.beginEditing()
            highlighter.highlight(storage)
            storage.endEditing()
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        // A column in the middle of the window, as wide as is good to read.
        let character = ("0" as NSString).size(withAttributes: [.font: highlighter.baseFont]).width
        let column = character * Self.columns
        let margin = max(28, ((bounds.width - column) / 2).rounded(.down))
        let inset = NSSize(width: margin, height: 26)
        if textView.textContainerInset != inset {
            textView.textContainerInset = inset
        }
    }

    // MARK: - NSTextStorageDelegate

    func textStorage(
        _ textStorage: NSTextStorage,
        didProcessEditing editedMask: NSTextStorageEditActions,
        range editedRange: NSRange,
        changeInLength delta: Int
    ) {
        guard editedMask.contains(.editedCharacters) else { return }
        highlighter.highlight(textStorage)
    }

    // MARK: - NSTextViewDelegate

    func textDidChange(_ notification: Notification) {
        onChange?(textView.string)
    }

    /// The spell checker is about to mark a word. Not in a path, an
    /// address or code: `layout.md` is not a misspelling.
    func textView(_ textView: NSTextView, shouldSetSpellingState value: Int, range affectedCharRange: NSRange) -> Int {
        guard value != 0, let storage = textView.textStorage, affectedCharRange.length > 0,
            NSMaxRange(affectedCharRange) <= storage.length
        else { return value }
        var isProse = true
        storage.enumerateAttribute(.marqueNotProse, in: affectedCharRange) { marked, _, stop in
            if marked != nil {
                isProse = false
                stop.pointee = true
            }
        }
        return isProse ? value : 0
    }
}
