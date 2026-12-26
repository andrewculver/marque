import AppKit

/// The name of the document in the title bar, drawn in the colors of the
/// document.
///
/// The title bar of a Marque window takes on the page: its background is
/// the background of the document, and what is written on it is written in
/// the color of the document's text. The system draws a title in its own
/// colors only, so the window hides that one and shows this in its place.
final class TitleBarLabel: NSView, NSMenuDelegate {
    private let titleField = NSTextField(labelWithString: "")

    /// The file of the document, for the menu of the folders it is in.
    var representedURL: URL?

    var title: String {
        get { titleField.stringValue }
        set { titleField.stringValue = newValue }
    }

    /// The color of the title.
    var textColor: NSColor = .labelColor {
        didSet { applyColors() }
    }

    /// Fainter while the window is not the one in front, as a title is.
    var isDimmed = false {
        didSet { applyColors() }
    }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 200, height: 38))

        titleField.font = .titleBarFont(ofSize: 13)
        titleField.lineBreakMode = .byTruncatingMiddle
        titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleField.setAccessibilityElement(false)
        titleField.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleField)
        NSLayoutConstraint.activate([
            titleField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.leading),
            titleField.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            titleField.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        // Control-click for the folders the document is in, as on a title.
        let menu = NSMenu()
        menu.delegate = self
        self.menu = menu
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    private static let leading: CGFloat = 6

    /// How wide it wants to be to show all of the title.
    var fittingWidth: CGFloat {
        ceil(titleField.intrinsicContentSize.width) + Self.leading + 4
    }

    private func applyColors() {
        let strength: CGFloat = isDimmed ? 0.5 : 1
        // A color of the system, such as the color of a label, is light
        // or dark with the appearance, and making it fainter settles which.
        // Settle it for the appearance this is shown in, and again when
        // that changes: otherwise the title is written white on white
        // after the Mac goes from dark to light.
        effectiveAppearance.performAsCurrentDrawingAppearance {
            titleField.textColor = textColor.withAlphaComponent(strength)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    // A click on it is a click on the title bar: it moves the window.
    override var mouseDownCanMoveWindow: Bool { true }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard var url = representedURL?.standardizedFileURL else { return }
        while true {
            let item = NSMenuItem(title: FileManager.default.displayName(atPath: url.path), action: #selector(reveal(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = url
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            icon.size = NSSize(width: 16, height: 16)
            item.image = icon
            menu.addItem(item)
            if url.pathComponents.count <= 1 { break }
            url = url.deletingLastPathComponent()
        }
    }

    @objc private func reveal(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}

extension NSColor {
    /// How light the color is to the eye, from 0 for black to 1 for white.
    var perceivedLightness: CGFloat {
        guard let color = usingColorSpace(.sRGB) else { return 1 }
        return 0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent
    }
}
