import AppKit
import MarqueCore

/// One markdown file. Marque has no library and no sidebar: a window is a
/// file, and the Finder is the file browser.
@objc(MarkdownDocument)
final class MarkdownDocument: NSDocument {
    static let typeName = "net.daringfireball.markdown"

    /// The markdown, with `\n` line endings.
    private(set) var text = ""

    /// The text as it is on disk, to tell whether there is anything to save.
    private var savedText = ""
    private var usesCRLF = false
    private var encoding: String.Encoding = .utf8

    override init() {
        super.init()
        // Each editor has an undo history of its own. The document only
        // needs to know whether it has changes.
        hasUndoManager = false
    }

    // MARK: - To read only

    /// Whether the document is shown to be read, and not to be changed: it
    /// takes nothing that is typed, and has nothing to save. What the app
    /// has to show of its own, such as the acknowledgements, is such a
    /// document.
    private(set) var isReadOnly = false

    /// What a document with no file is called, in place of “Untitled”.
    private var givenName: String?

    /// The stylesheet a document with no file is shown in, until another
    /// is picked for it.
    private(set) var startingStylesheet: StylesheetChoice?

    /// Where the text of a document to read is from. The document is not
    /// that file, and what it links to is next to it.
    private(set) var sourceURL: URL?

    /// A document to read: the text of `source`, under the name `name`,
    /// shown in `stylesheet`. It has no file of its own.
    convenience init(reading source: URL, named name: String, in stylesheet: StylesheetChoice?) throws {
        let text = try String(contentsOf: source, encoding: .utf8)
        self.init()
        sourceURL = source
        fileType = Self.typeName
        self.text = text.replacingOccurrences(of: "\r\n", with: "\n")
        savedText = self.text
        isReadOnly = true
        givenName = name
        startingStylesheet = stylesheet
    }

    override var displayName: String! {
        get { givenName ?? super.displayName }
        set { super.displayName = newValue }
    }

    /// What File has for a document that can change, and not for this one.
    private static let actionsThatChange: Set<Selector> = [
        #selector(save(_:)), #selector(saveAs(_:)), #selector(saveTo(_:)), #selector(revertToSaved(_:)),
        #selector(duplicate(_:)), #selector(rename(_:)), #selector(move(_:)),
    ]

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if isReadOnly, let action = item.action, Self.actionsThatChange.contains(action) { return false }
        return super.validateUserInterfaceItem(item)
    }

    // MARK: - Old school

    /// Changes are saved when you save them.
    override class var autosavesInPlace: Bool { false }

    override class var readableTypes: [String] { [typeName] }

    override class func isNativeType(_ type: String) -> Bool { true }

    override func writableTypes(for saveOperation: NSDocument.SaveOperationType) -> [String] {
        [Self.typeName]
    }

    override func fileNameExtension(forType typeName: String, saveOperation: NSDocument.SaveOperationType) -> String? {
        "md"
    }

    override func prepareSavePanel(_ savePanel: NSSavePanel) -> Bool {
        // What Marque saves, Marque can open again: markdown.
        savePanel.allowsOtherFileTypes = false
        savePanel.isExtensionHidden = false
        return true
    }

    // MARK: - Windows

    var editorWindowController: DocumentWindowController? {
        windowControllers.lazy.compactMap { $0 as? DocumentWindowController }.first
    }

    override func makeWindowControllers() {
        addWindowController(DocumentWindowController(markdownDocument: self))
    }

    // MARK: - Reading and writing

    override func read(from data: Data, ofType typeName: String) throws {
        var encoding = String.Encoding.utf8
        guard let string = Self.decode(data, encoding: &encoding) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        self.encoding = encoding
        usesCRLF = string.contains("\r\n")
        text = string.replacingOccurrences(of: "\r\n", with: "\n")
        savedText = text
    }

    override func data(ofType typeName: String) throws -> Data {
        let output = usesCRLF ? text.replacingOccurrences(of: "\n", with: "\r\n") : text
        guard let data = output.data(using: encoding) ?? output.data(using: .utf8) else {
            throw CocoaError(.fileWriteInapplicableStringEncoding)
        }
        return data
    }

    private static func decode(_ data: Data, encoding: inout String.Encoding) -> String? {
        if let string = String(data: data, encoding: .utf8) {
            encoding = .utf8
            return string
        }
        // Not UTF-8. Let Foundation guess among the usual suspects.
        var converted: NSString?
        let guess = NSString.stringEncoding(
            for: data,
            encodingOptions: [.suggestedEncodingsKey: [
                String.Encoding.utf16.rawValue, String.Encoding.windowsCP1252.rawValue,
                String.Encoding.isoLatin1.rawValue, String.Encoding.macOSRoman.rawValue,
            ]],
            convertedString: &converted,
            usedLossyConversion: nil)
        guard guess != 0, let converted else { return nil }
        encoding = String.Encoding(rawValue: guess)
        return converted as String
    }

    override func save(
        to url: URL,
        ofType typeName: String,
        for saveOperation: NSDocument.SaveOperationType,
        completionHandler: @escaping (Error?) -> Void
    ) {
        // The styled editor reports its markdown a moment after the last
        // key. Ask for it now, so what is saved is what is on screen.
        let save = {
            super.save(to: url, ofType: typeName, for: saveOperation) { error in
                if error == nil, saveOperation == .saveOperation || saveOperation == .saveAsOperation {
                    self.savedText = self.text
                    self.updateChangeCount(.changeCleared)
                }
                completionHandler(error)
            }
        }
        if let controller = editorWindowController {
            controller.commitEditing(then: save)
        } else {
            save()
        }
    }

    override func canClose(
        withDelegate delegate: Any, shouldClose shouldCloseSelector: Selector?, contextInfo: UnsafeMutableRawPointer?
    ) {
        // What was typed in the last instant counts as a change to save.
        let ask = {
            super.canClose(withDelegate: delegate, shouldClose: shouldCloseSelector, contextInfo: contextInfo)
        }
        if let controller = editorWindowController {
            controller.commitEditing(then: ask)
        } else {
            ask()
        }
    }

    override func revert(toContentsOf url: URL, ofType typeName: String) throws {
        try super.revert(toContentsOf: url, ofType: typeName)
        editorWindowController?.documentDidRevert()
    }

    override var fileURL: URL? {
        didSet {
            guard fileURL != oldValue else { return }
            editorWindowController?.documentDidMove()
        }
    }

    // MARK: - Editing

    /// An editor has new text for the document.
    func editorDidChangeText(_ newText: String) {
        guard !isReadOnly, newText != text else { return }
        text = newText
        // Typing something and taking it out again leaves nothing to save.
        updateChangeCount(text == savedText ? .changeCleared : .changeDone)
    }

    // MARK: - Scripting

    // What a script can ask of a document. See `Support/Marque.sdef`.

    /// `markdown of document 1`
    @objc var scriptMarkdown: String {
        get { text }
        set {
            let markdown = newValue.replacingOccurrences(of: "\r\n", with: "\n")
            guard !isReadOnly, markdown != text else { return }
            editorDidChangeText(markdown)
            editorWindowController?.documentDidChangeOnDisk()
        }
    }

    /// `editor of document 1`: "styled" or "markdown".
    @objc var scriptEditor: String {
        get { editorWindowController?.mode == .source ? "markdown" : "styled" }
        set {
            switch newValue.lowercased() {
            case "markdown", "source": editorWindowController?.setMode(.source)
            case "styled": editorWindowController?.setMode(.styled)
            default: break
            }
        }
    }

    /// `stylesheet of document 1`: a path, or "built-in".
    @objc var scriptStylesheet: String {
        editorWindowController?.stylesheet?.fileURL?.path ?? "built-in"
    }

    // MARK: - Changes from outside

    /// Reload the file when another app changed it and there is nothing
    /// here to lose. With unsaved changes the file is left alone: saving
    /// then asks which version to keep.
    func reloadIfChangedOnDisk() {
        guard
            let url = fileURL, !isDocumentEdited,
            let known = fileModificationDate,
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
            let onDisk = attributes[.modificationDate] as? Date,
            abs(onDisk.timeIntervalSince(known)) > 0.001
        else { return }

        guard let data = try? Data(contentsOf: url) else { return }
        let before = text
        do {
            try read(from: data, ofType: fileType ?? Self.typeName)
        } catch {
            return
        }
        fileModificationDate = onDisk
        updateChangeCount(.changeCleared)
        if text != before {
            editorWindowController?.documentDidChangeOnDisk()
        }
    }
}

/// Marque opens markdown files and nothing else. A file with another name
/// is refused, however much it looks like text: it belongs to another app.
final class DocumentController: NSDocumentController {
    override func typeForContents(of url: URL) throws -> String {
        guard LinkResolver.markdownExtensions.contains(url.pathExtension.lowercased()) else {
            throw CocoaError(
                .fileReadUnsupportedScheme,
                userInfo: [
                    NSURLErrorKey: url,
                    NSLocalizedDescriptionKey: "“\(url.lastPathComponent)” is not a markdown file.",
                    NSLocalizedRecoverySuggestionErrorKey:
                        "Marque opens markdown files, such as those that end in .md or .markdown.",
                ])
        }
        return MarkdownDocument.typeName
    }

    override var defaultType: String? {
        MarkdownDocument.typeName
    }

    // What a window is called depends on what else is open.

    override func addDocument(_ document: NSDocument) {
        super.addDocument(document)
        Self.refreshWindowTitles()
    }

    override func removeDocument(_ document: NSDocument) {
        super.removeDocument(document)
        Self.refreshWindowTitles()
    }

    static func refreshWindowTitles() {
        for document in NSDocumentController.shared.documents {
            document.windowControllers.forEach { $0.synchronizeWindowTitleWithDocumentName() }
        }
    }

    override func documentClass(forType typeName: String) -> AnyClass? {
        MarkdownDocument.self
    }

    override var documentClassNames: [String] {
        ["MarkdownDocument"]
    }
}
