import AppKit

/// The find bar of the styled editor: a search field, previous and next,
/// and Done. The markdown source has the find bar of its text view.
final class FindBar: NSView, NSSearchFieldDelegate {
    static let height: CGFloat = 40

    /// Search for the text of the field. `fromHere` is `true` while the
    /// text is being typed: the match under the caret is still a match.
    var onSearch: ((_ text: String, _ backwards: Bool, _ fromHere: Bool) -> Void)?
    var onClose: (() -> Void)?

    let field = NSSearchField()
    private let steps = NSSegmentedControl()
    private let done = NSButton()
    private let status = NSTextField(labelWithString: "")

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: Self.height))

        field.placeholderString = "Find"
        field.setAccessibilityLabel("Find in document")
        field.delegate = self
        field.sendsWholeSearchString = true
        field.controlSize = .large
        field.focusRingType = .default

        status.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.setContentHuggingPriority(.required, for: .horizontal)
        status.setContentCompressionResistancePriority(.required, for: .horizontal)

        steps.segmentCount = 2
        steps.trackingMode = .momentary
        steps.segmentStyle = .separated
        steps.controlSize = .large
        steps.setImage(NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Previous"), forSegment: 0)
        steps.setImage(NSImage(systemSymbolName: "chevron.right", accessibilityDescription: "Next"), forSegment: 1)
        steps.setToolTip("Find Previous (⇧⌘G)", forSegment: 0)
        steps.setToolTip("Find Next (⌘G)", forSegment: 1)
        steps.setAccessibilityLabel("Find previous or next")
        status.setAccessibilityLabel("Matches")
        steps.target = self
        steps.action = #selector(step(_:))

        done.title = "Done"
        done.setAccessibilityLabel("Close find")
        done.bezelStyle = .rounded
        done.controlSize = .large
        done.target = self
        done.action = #selector(close(_:))

        let stack = NSStackView(views: [field, status, steps, done])
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.alignment = .centerY
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    var text: String {
        get { field.stringValue }
        set { field.stringValue = newValue }
    }

    /// Say that nothing was found, or take that back.
    var notFound = false {
        didSet { status.stringValue = notFound && !text.isEmpty ? "Not found" : "" }
    }

    func focus() {
        window?.makeFirstResponder(field)
        field.selectText(nil)
    }

    private var isEditing: Bool {
        guard let editor = field.currentEditor() else { return false }
        return window?.firstResponder === editor
    }

    // No background of its own: it sits on the window, which has the color
    // of the page, as the title bar above it does.
    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: isFlipped ? bounds.height - 1 : 0, width: bounds.width, height: 1).fill()
    }

    // MARK: - Actions

    @objc private func step(_ sender: NSSegmentedControl) {
        onSearch?(text, sender.selectedSegment == 0, false)
    }

    @objc private func close(_ sender: Any?) {
        onClose?()
    }

    /// ⌘G and ⇧⌘G while the caret is in the search field. From there the
    /// menu would reach the field's own text and not the document.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if isEditing, flags.contains(.command), !flags.contains(.option), !flags.contains(.control),
            event.charactersIgnoringModifiers?.lowercased() == "g"
        {
            onSearch?(text, flags.contains(.shift), false)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    // MARK: - NSSearchFieldDelegate

    func controlTextDidChange(_ notification: Notification) {
        if text.isEmpty { notFound = false }
        onSearch?(text, false, true)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.insertNewline(_:)):
            let backwards = NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false
            onSearch?(text, backwards, false)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            onClose?()
            return true
        default:
            return false
        }
    }
}
