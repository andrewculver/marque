import AppKit
import MarqueCore

/// The sheet of "New Stylesheet…" and of "Duplicate Stylesheet…": the name
/// of the stylesheet, and where it goes. In iCloud Drive it goes into the
/// library, and the name is all there is to say. On this Mac it can be
/// anywhere, and a panel asks where.
final class NewStylesheetSheet: NSObject, NSTextFieldDelegate {
    /// Where a new stylesheet goes.
    enum Destination: Equatable {
        /// Into the library, under this name.
        case library(name: String)
        /// Into a folder on this Mac that is yet to be picked. The name
        /// is what was typed so far, to start from.
        case onThisMac(name: String)
    }

    let alert = NSAlert()
    let nameField = FileNameField(suffix: ".css")
    /// iCloud Drive, or a place on this Mac. Picking the second goes
    /// straight on to the panel that asks where.
    let places = NSPopUpButton(frame: .zero, pullsDown: false)
    static let placeTitles = ["iCloud Drive", "On This Mac…"]
    private let notice = NSTextField(labelWithString: "")
    private var createButton: NSButton?
    private static let pickedThisMac = NSApplication.ModalResponse(rawValue: 1717)

    init(title: String = "New Stylesheet", name: String) {
        super.init()
        alert.messageText = title
        alert.informativeText = ""
        createButton = alert.addButton(withTitle: "Create")
        alert.addButton(withTitle: "Cancel")

        nameField.name = name
        nameField.delegate = self
        places.addItems(withTitles: Self.placeTitles)
        places.target = self
        places.action = #selector(placeChanged(_:))
        notice.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        notice.textColor = .secondaryLabelColor

        let grid = NSGridView(views: [
            [NSTextField(labelWithString: "Name:"), nameField],
            [NSTextField(labelWithString: "Where:"), places],
            [NSGridCell.emptyContentView, notice],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.rowSpacing = 8
        grid.columnSpacing = 8
        grid.translatesAutoresizingMaskIntoConstraints = false
        nameField.translatesAutoresizingMaskIntoConstraints = false

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 82))
        container.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            grid.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            grid.topAnchor.constraint(equalTo: container.topAnchor, constant: 4),
            nameField.widthAnchor.constraint(equalToConstant: 300),
        ])
        alert.accessoryView = container
        // The name is selected when the sheet comes up: typing replaces it.
        alert.window.initialFirstResponder = nameField
        update()
    }

    // MARK: - What was chosen

    /// The name as it will be used for the file: no spaces, and nothing
    /// that would put it in another folder.
    var name: String {
        get { Self.fileName(from: nameField.name) }
        set {
            nameField.name = newValue
            update()
        }
    }

    static func fileName(from text: String) -> String {
        var name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.lowercased().hasSuffix(".css") { name.removeLast(4) }
        name = name.components(separatedBy: .whitespaces).filter { !$0.isEmpty }.joined(separator: "-")
        name = name.components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined()
        while name.hasPrefix(".") { name.removeFirst() }
        return name
    }

    /// There is a stylesheet by this name in the library already.
    var isNameTaken: Bool {
        !name.isEmpty && StylesheetLibrary.shared.isTaken(name)
    }

    /// Whether Create can be pressed.
    var canCreate: Bool {
        !name.isEmpty && !isNameTaken
    }

    /// The one thing the sheet says: that the name cannot be used.
    var noticeText: String {
        notice.stringValue
    }

    // MARK: - Showing it

    /// `completion` gets where the new stylesheet goes, or `nil`.
    func begin(for window: NSWindow, completion: @escaping (Destination?) -> Void) {
        alert.beginSheetModal(for: window) { [self] response in
            switch response {
            case Self.pickedThisMac:
                completion(.onThisMac(name: name))
            case .alertFirstButtonReturn where canCreate:
                completion(.library(name: name))
            default:
                completion(nil)
            }
        }
    }

    /// "On This Mac…" was picked: the sheet makes way for the panel.
    @objc func placeChanged(_ sender: Any?) {
        guard places.indexOfSelectedItem == 1, let parent = alert.window.sheetParent else { return }
        parent.endSheet(alert.window, returnCode: Self.pickedThisMac)
    }

    // MARK: - Keeping it in step

    func controlTextDidChange(_ notification: Notification) {
        update()
    }

    private func update() {
        createButton?.isEnabled = canCreate
        notice.stringValue = isNameTaken ? "“\(name).css” is already taken." : ""
    }

    static func path(of url: URL) -> String {
        FileAccess.shared.displayPath(url)
    }
}

/// A text field for the name of a file whose ending is not up for change:
/// it shows `default.css`, and `default` is the part that can be edited.
final class FileNameField: NSTextField, NSTextViewDelegate {
    let suffix: String

    init(suffix: String) {
        self.suffix = suffix
        super.init(frame: .zero)
        isEditable = true
        isBezeled = true
        usesSingleLineMode = true
        lineBreakMode = .byTruncatingHead
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    /// The part before the ending.
    var name: String {
        get {
            let text = stringValue
            return text.hasSuffix(suffix) ? String(text.dropLast(suffix.count)) : text
        }
        set { stringValue = newValue + suffix }
    }

    private func nameLength(in text: String) -> Int {
        max(0, (text as NSString).length - (suffix as NSString).length)
    }

    /// Select the name and not the ending, so that typing replaces it.
    func selectName() {
        currentEditor()?.selectedRange = NSRange(location: 0, length: nameLength(in: stringValue))
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { selectName() }
        return became
    }

    // The field is the delegate of the text view it is edited in. These
    // two keep every change and the caret itself out of the ending.

    func textView(
        _ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?
    ) -> Bool {
        NSMaxRange(affectedCharRange) <= nameLength(in: textView.string)
    }

    func textView(
        _ textView: NSTextView,
        willChangeSelectionFromCharacterRanges oldSelectedCharRanges: [NSValue],
        toCharacterRanges newSelectedCharRanges: [NSValue]
    ) -> [NSValue] {
        let limit = nameLength(in: textView.string)
        return newSelectedCharRanges.map { value in
            let range = value.rangeValue
            let start = min(range.location, limit)
            let end = min(NSMaxRange(range), limit)
            return NSValue(range: NSRange(location: start, length: end - start))
        }
    }
}

/// What the places stylesheets live in are called.
enum StylesheetPlaces {
    /// `Marque` for the app's own, `iCloud Drive` (or `On This Mac`) for
    /// the library, and for a linked file the folder it is in.
    static func name(of origin: Stylesheet.Origin) -> String {
        switch origin {
        case .builtIn: return "Marque"
        case .library: return StylesheetLibrary.shared.placeName
        case .linked(let folder): return FileAccess.shared.displayPath(folder)
        }
    }
}
