import AppKit

/// A line across the top of a document that Marque cannot see the folder
/// of: one sentence, a button to allow it, and a way to be left alone.
///
/// Opening a document does not come with the folder it is in.
final class AccessBar: NSView {
    static let height: CGFloat = 36

    var onAllow: (() -> Void)?
    var onDismiss: (() -> Void)?

    private let label = NSTextField(labelWithString: "To show images and follow links, Marque needs access to this folder.")
    private let allow = NSButton(title: "Allow…", target: nil, action: nil)
    private let dismiss = NSButton()

    /// The color of the sentence: the color of the document's text.
    var textColor: NSColor = .labelColor {
        didSet { applyColors() }
    }

    /// A color of the system is light or dark with the appearance, and
    /// making it fainter settles which: settle it for the appearance the
    /// bar is shown in, and again when that changes.
    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            label.textColor = textColor.withAlphaComponent(0.8)
            dismiss.contentTintColor = textColor.withAlphaComponent(0.6)
        }
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: Self.height))

        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        allow.bezelStyle = .rounded
        allow.controlSize = .small
        allow.target = self
        allow.action = #selector(allowPressed(_:))
        allow.setContentHuggingPriority(.required, for: .horizontal)

        dismiss.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Don’t ask for this folder")
        dismiss.isBordered = false
        dismiss.controlSize = .small
        dismiss.toolTip = "Don’t ask for this folder again"
        dismiss.setAccessibilityLabel("Don’t ask for this folder again")
        allow.setAccessibilityLabel("Allow access to this folder")
        dismiss.target = self
        dismiss.action = #selector(dismissPressed(_:))
        dismiss.setContentHuggingPriority(.required, for: .horizontal)

        let stack = NSStackView(views: [label, allow, dismiss])
        stack.orientation = .horizontal
        stack.spacing = 10
        stack.alignment = .centerY
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        textColor = .labelColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override var isFlipped: Bool { true }

    // No background of its own: it sits on the window, which has the color
    // of the page. A line under it sets it off from the document.
    override func draw(_ dirtyRect: NSRect) {
        textColor.withAlphaComponent(0.14).setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
    }

    @objc private func allowPressed(_ sender: Any?) {
        onAllow?()
    }

    @objc private func dismissPressed(_ sender: Any?) {
        onDismiss?()
    }
}

/// What a document window holds: the editors, one on top of the other, and
/// above them the access bar when there is something to ask.
final class EditorContainerView: NSView {
    let accessBar = AccessBar()

    /// The views that take up everything below the bar.
    var editors: [NSView] = [] {
        didSet {
            oldValue.forEach { $0.removeFromSuperview() }
            editors.forEach { addSubview($0, positioned: .below, relativeTo: accessBar) }
            needsLayout = true
        }
    }

    /// A view that lies along the top edge of the editors.
    var topEdge: NSView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let topEdge { addSubview(topEdge) }
            needsLayout = true
        }
    }

    var showsAccessBar = false {
        didSet {
            guard showsAccessBar != oldValue else { return }
            accessBar.isHidden = !showsAccessBar
            needsLayout = true
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        accessBar.isHidden = true
        addSubview(accessBar)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let bar = showsAccessBar ? AccessBar.height : 0
        accessBar.frame = NSRect(x: 0, y: 0, width: bounds.width, height: AccessBar.height)
        let area = NSRect(x: 0, y: bar, width: bounds.width, height: max(0, bounds.height - bar))
        editors.forEach { $0.frame = area }
        topEdge?.frame = NSRect(x: 0, y: bar, width: bounds.width, height: 1)
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        needsLayout = true
    }
}
