import AppKit
import MarqueCore
import UniformTypeIdentifiers

/// The window of one document: the styled editor, the markdown source, and
/// the switch between them.
final class DocumentWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate,
    NSMenuItemValidation, StyledEditorDelegate
{
    enum Mode: Int {
        /// The document as it will look, editable in place.
        case styled
        /// The markdown itself.
        case source
    }

    private weak var markdownDocument: MarkdownDocument?

    let styledEditor = StyledEditorView()
    let sourceEditor = SourceEditorView()
    private(set) var mode: Mode = .styled

    /// Whether the page of the styled editor shows the text of the
    /// document. It does not while a load is under way, and not after an
    /// edit in the markdown source.
    private var styledEditorIsCurrent = false
    private var loadGeneration = 0

    /// Whether the styled editor was given the focus, as it is once, when
    /// the document first shows.
    private var hasFocusedEditor = false

    /// For the smoke test, which waits for the page.
    var styledEditorShowsDocument: Bool { styledEditorIsCurrent }

    /// The stylesheet the document is shown in. `nil` only when the app has
    /// lost its own stylesheets.
    private(set) var stylesheet: Stylesheet?
    /// The file of the stylesheet and the files it imports, with the dates
    /// they had when the page last loaded them.
    private var stylesheetFiles: [URL] = []
    private var stylesheetDates: [Date?] = []
    private var stylesheetVersion = 0
    /// The sheet of New Stylesheet…, while it is up.
    private var newStylesheetSheet: NewStylesheetSheet?
    private var pageSettings = PageSettings(
        themeHref: ResourceSchemeHandler.builtInStylesheetURL().absoluteString, contentClass: "", baseHref: nil)

    /// The stylesheet that was picked for a document that is not in a file
    /// yet. For a document in a file the pick is kept in the preferences.
    private var unsavedStylesheetChoice: StylesheetChoice?
    /// Where the document was the last time anyone looked, to tell where it
    /// moved from.
    private var knownFileURL: URL?

    private var modeSwitcher: NSToolbarItemGroup?
    private var pendingAnchor: String?

    /// The title of the window, drawn in the colors of the document.
    let titleLabel = TitleBarLabel()
    private let titleAccessory = NSTitlebarAccessoryViewController()
    /// The colors of the page in the styled editor, once it has said.
    private(set) var pageColors: PageColors?
    /// A hairline under the title bar, at all times and over both
    /// editors. It is all that says where the title bar ends and the
    /// document begins: the two have the same color.
    private let scrollEdge = NSView()

    /// For the smoke test.
    var showsLineUnderTitleBar: Bool { !scrollEdge.isHidden }
    /// In full screen the title bar is out of sight, and comes down with
    /// the menu bar while the pointer is at the top of the screen.
    private(set) var hidesTitleBar = false
    /// The editors, and above them the note about a folder Marque cannot
    /// see, when there is one.
    private let container = EditorContainerView(frame: .zero)

    // MARK: - Setup

    init(markdownDocument: MarkdownDocument) {
        self.markdownDocument = markdownDocument

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 920, height: 980),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: true)
        super.init(window: window)

        window.delegate = self
        window.minSize = NSSize(width: 460, height: 320)
        window.toolbarStyle = .unified
        // The title bar is see-through, onto a window in the color of the
        // page. The title is the label that takes the color of its text.
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.backgroundColor = .textBackgroundColor
        titleAccessory.layoutAttribute = .leading
        titleAccessory.view = titleLabel
        window.addTitlebarAccessoryViewController(titleAccessory)
        window.isRestorable = false
        window.center()
        shouldCascadeWindows = true
        windowFrameAutosaveName = "MarqueDocumentWindow"

        container.frame = window.contentLayoutRect
        container.editors = [styledEditor, sourceEditor]
        sourceEditor.isHidden = true
        scrollEdge.wantsLayer = true
        scrollEdge.isHidden = false
        container.topEdge = scrollEdge
        container.accessBar.onAllow = { [weak self] in self?.allowFolderAccess(nil) }
        container.accessBar.onDismiss = { [weak self] in self?.stopAskingForFolder() }
        window.contentView = container

        let toolbar = NSToolbar(identifier: "MarqueDocumentToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar

        styledEditor.delegate = self
        // The line under the title bar makes way for the find bar's own.
        styledEditor.onFindBarChange = { [weak self] in self?.applyTitleBarColors() }
        sourceEditor.onChange = { [weak self] text in
            guard let self else { return }
            self.styledEditorIsCurrent = false
            self.markdownDocument?.editorDidChangeText(text)
        }

        applyZoom()
        NotificationCenter.default.addObserver(
            self, selector: #selector(zoomDidChange(_:)), name: Zoom.didChange, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(fileAccessDidChange(_:)), name: FileAccess.didChange, object: nil)

        knownFileURL = markdownDocument.fileURL
        if let fileURL = markdownDocument.fileURL {
            followedStylesheetChoice = Self.stylesheetsToFollow.removeValue(forKey: Self.followKey(fileURL))
        } else {
            unsavedStylesheetChoice = markdownDocument.startingStylesheet
        }
        // A document to read can be selected and copied from, in either
        // editor, and no more.
        sourceEditor.textView.isEditable = !markdownDocument.isReadOnly
        refreshStylesheet(force: true, apply: false)
        loadStyledEditor()
        window.initialFirstResponder = styledEditor.webView
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    // MARK: - The document

    private var documentText: String { markdownDocument?.text ?? "" }

    /// Whether the document is shown to be read, and not to be changed.
    var isReadOnly: Bool { markdownDocument?.isReadOnly == true }

    override func synchronizeWindowTitleWithDocumentName() {
        super.synchronizeWindowTitleWithDocumentName()
        updateTitleLabel()
    }

    /// The title of the window: the file, `index.md`. With more than one
    /// document open it is the path from the folder they share,
    /// `site/index.md`, so that two files of the same name can be told
    /// apart.
    override func windowTitle(forDocumentDisplayName displayName: String) -> String {
        guard let file = markdownDocument?.fileURL?.standardizedFileURL else { return displayName }
        let open = NSDocumentController.shared.documents.compactMap(\.fileURL)
        return DocumentTitles.titles(for: open, homeDirectory: FileAccess.shared.realHome)[file] ?? displayName
    }

    /// Show the text of the document in the styled editor, from scratch.
    private func loadStyledEditor(then completion: ((Bool) -> Void)? = nil) {
        loadGeneration += 1
        let generation = loadGeneration
        let text = documentText
        styledEditorIsCurrent = false
        // Said with every load: a page that had to start again knows
        // nothing of what it was told before.
        styledEditor.setReadOnly(isReadOnly)
        styledEditor.load(markdown: text, settings: pageSettings) { [weak self] ok in
            guard let self, generation == self.loadGeneration else { return }
            // The text can have changed while the page was busy.
            self.styledEditorIsCurrent = ok && text == self.documentText
            if ok, let anchor = self.pendingAnchor {
                self.pendingAnchor = nil
                self.styledEditor.scroll(toAnchor: anchor)
            }
            // A document has its caret from the start, at its top, with
            // nothing to click first. A later load leaves the focus where
            // it is by then: in the find bar, say.
            if ok, self.mode == .styled, !self.hasFocusedEditor {
                self.hasFocusedEditor = true
                self.styledEditor.focus()
            }
            completion?(ok)
            if !ok { self.styledEditorDidFailToLoad() }
        }
    }

    /// Make sure the document has what was typed in the styled editor in
    /// the last instant, before it is saved or shown as markdown.
    func commitEditing(then completion: @escaping () -> Void) {
        guard mode == .styled, styledEditorIsCurrent else { return completion() }
        let generation = loadGeneration
        styledEditor.fetchMarkdown { [weak self] markdown in
            if let self, let markdown, generation == self.loadGeneration, self.styledEditorIsCurrent {
                self.markdownDocument?.editorDidChangeText(markdown)
            }
            completion()
        }
    }

    /// File > Revert To Saved.
    func documentDidRevert() {
        sourceEditor.setText(documentText)
        loadStyledEditor()
    }

    /// Another app changed the file, and the document took the new text.
    func documentDidChangeOnDisk() {
        sourceEditor.setText(documentText)
        guard styledEditorIsCurrent || mode == .styled else { return }
        let text = documentText
        styledEditor.sync(markdown: text) { [weak self] ok in
            guard let self else { return }
            if ok {
                self.styledEditorIsCurrent = text == self.documentText
            } else {
                self.loadStyledEditor()
            }
        }
    }

    /// The document was saved under another name, or moved.
    func documentDidMove() {
        // The stylesheet that was picked for it goes along.
        let before = knownFileURL
        knownFileURL = markdownDocument?.fileURL
        if let moved = knownFileURL {
            if let before {
                StylesheetChoices.move(from: before, to: moved)
            } else if let unsaved = unsavedStylesheetChoice, StylesheetChoices.choice(for: moved) == nil {
                // It had no file until now: what was picked for it is its
                // own from here on, and that of its folder when nothing
                // was picked there before.
                StylesheetChoices.set(unsaved, for: moved)
                let folder = moved.deletingLastPathComponent()
                if StylesheetChoices.choice(forFolder: folder) == nil { StylesheetChoices.setFolder(unsaved, for: folder) }
            }
            unsavedStylesheetChoice = nil
        }
        refreshStylesheet(force: true)
        // Where it is now changes what the others are called, too.
        DocumentController.refreshWindowTitles()
    }

    private func styledEditorDidFailToLoad() {
        guard mode == .styled else { return }
        setMode(.source)
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "This document can’t be shown styled."
        alert.informativeText = "It has markdown the styled editor could not read. You can keep working on it as markdown."
        alert.beginSheetModal(for: window)
    }

    // MARK: - Modes

    func setMode(_ newMode: Mode) {
        guard newMode != mode else { return }
        switch newMode {
        case .source:
            styledEditor.hideFindBar()
            styledEditor.fetchScrollFraction { [weak self] fraction in
                self?.commitEditing {
                    guard let self else { return }
                    let text = self.documentText
                    let show = { [weak self] (caret: EditorCaret?) in
                        guard let self, self.mode == .styled else { return }
                        self.mode = .source
                        self.sourceEditor.setText(self.documentText)
                        self.showEditor(for: .source)
                        self.sourceEditor.scrollFraction = fraction
                        // The caret is where it was in the styled document,
                        // and as far down the window when it was in sight.
                        if let caret, text == self.documentText { self.sourceEditor.setCaret(caret) }
                    }
                    if self.styledEditorIsCurrent {
                        self.styledEditor.fetchCaret(in: text, completion: show)
                    } else {
                        show(nil)
                    }
                }
            }

        case .styled:
            let fraction = sourceEditor.scrollFraction
            let caret = sourceEditor.caret
            let text = documentText
            mode = .styled
            let show = { [weak self] in
                guard let self, self.mode == .styled else { return }
                self.showEditor(for: .styled)
                self.styledEditor.setScrollFraction(fraction)
                if text == self.documentText { self.styledEditor.setCaret(caret, in: text) }
            }
            if styledEditorIsCurrent {
                show()
            } else {
                loadStyledEditor { ok in if ok { show() } }
            }
        }
    }

    private func showEditor(for mode: Mode) {
        styledEditor.isHidden = mode != .styled
        sourceEditor.isHidden = mode != .source
        applyTitleBarColors()
        modeSwitcher?.selectedIndex = mode.rawValue
        // The other editor's undo steps are about text that is gone.
        window?.undoManager?.removeAllActions()
        switch mode {
        case .styled: styledEditor.focus()
        case .source: sourceEditor.focus()
        }
    }

    @objc func toggleEditorMode(_ sender: Any?) {
        setMode(mode == .styled ? .source : .styled)
    }

    @objc func showStyledEditor(_ sender: Any?) {
        setMode(.styled)
    }

    @objc func showMarkdownSource(_ sender: Any?) {
        setMode(.source)
    }

    @objc private func modeSwitcherChanged(_ sender: NSToolbarItemGroup) {
        setMode(Mode(rawValue: sender.selectedIndex) ?? .styled)
    }

    // MARK: - Stylesheet

    private var locator: StylesheetLocator {
        FileAccess.shared.locator
    }

    /// The stylesheet of the document that a link led here from. This
    /// document is shown in it, as a page of the same site would be, until
    /// one is picked for it by hand. It is not kept: opened on its own the
    /// next time, the document is shown in its own stylesheet.
    private var followedStylesheetChoice: StylesheetChoice?

    /// The stylesheets that documents which a link is opening are to be
    /// shown in, by the path of the document.
    private static var stylesheetsToFollow: [String: StylesheetChoice] = [:]

    private static func followKey(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// For the smoke test.
    var followsStylesheetOfLink: Bool { followedStylesheetChoice != nil }

    /// Every stylesheet there is, by place: the library, the linked files,
    /// the app's own.
    var stylesheetLevels: [StylesheetLevel] {
        locator.levels()
    }

    /// Show the document in `picked` from now on. It is remembered for the
    /// document, and for the folder the document is in: a document in that
    /// folder or deeper that has no pick of its own is shown in it too.
    func chooseStylesheet(_ picked: Stylesheet) {
        followedStylesheetChoice = nil
        let choice = StylesheetChoice(picked)
        if let fileURL = markdownDocument?.fileURL {
            StylesheetChoices.remember(choice, forDocumentAt: fileURL)
        } else {
            unsavedStylesheetChoice = choice
        }
        refreshStylesheet()
    }

    /// The stylesheet for the documents that nothing nearer was picked
    /// for: the one in use, or back to the app's own when it is that
    /// already.
    @objc func toggleStylesheetForAllDocuments(_ sender: Any?) {
        guard let stylesheet else { return }
        let choice = StylesheetChoice(stylesheet)
        StylesheetChoices.everywhere = StylesheetChoices.everywhere == choice ? nil : choice
        refreshStylesheet()
    }

    /// What the document is shown in: the nearest pick that is still
    /// there, or else the app's own stylesheet.
    private func findStylesheet() -> Stylesheet? {
        let fileURL = markdownDocument?.fileURL
        var choices: [StylesheetChoice] = []
        // The stylesheet of the document a link led here from comes first.
        if let followed = followedStylesheetChoice { choices.append(followed) }
        if fileURL == nil, let unsaved = unsavedStylesheetChoice { choices.append(unsaved) }
        choices.append(contentsOf: StylesheetChoices.memory.choices(forDocumentAt: fileURL))
        let locator = locator
        return choices.lazy.compactMap { locator.stylesheet(for: $0) }.first ?? locator.builtInDefault
    }

    /// Look for the stylesheet of the document again, and show the document
    /// in it if it is another one, or if it or a file it imports has
    /// changed. This runs every second while a document is open, so saving
    /// a stylesheet in any editor shows in the window right away, with
    /// nothing to reload by hand.
    func refreshStylesheet(force: Bool = false, apply: Bool = true) {
        let fileURL = markdownDocument?.fileURL
        let found = findStylesheet()
        let files = found == stylesheet ? stylesheetFiles : StylesheetFiles.files(of: found)
        let dates = files.map(StylesheetFiles.modificationDate(of:))
        guard force || found != stylesheet || dates != stylesheetDates else { return }

        stylesheet = found
        // A change can have added an import, or taken one away.
        stylesheetFiles = StylesheetFiles.files(of: found)
        stylesheetDates = stylesheetFiles.map(StylesheetFiles.modificationDate(of:))
        stylesheetVersion += 1
        let version = String(stylesheetVersion)

        pageSettings = PageSettings.make(stylesheet: found, documentURL: fileURL, version: version)
        styledEditor.resources.projectRoot = FileAccess.shared.projectRoot(forDocumentAt: fileURL)
        updateAccessBar()

        if apply { styledEditor.apply(pageSettings) }
    }

    /// The items of View > Stylesheet: the stylesheets to pick from, then
    /// what to do with the one that is in use.
    func populateStylesheetMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false

        func pick(_ title: String, _ candidate: Stylesheet) {
            let item = NSMenuItem(title: title, action: #selector(selectStylesheet(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = candidate
            item.state = candidate == stylesheet ? .on : .off
            item.toolTip = candidate.fileURL.map(NewStylesheetSheet.path(of:)) ?? "Part of Marque"
            menu.addItem(item)
        }

        // Each place is a section, called by the folder its stylesheets
        // are in, and each stylesheet is called by its file.
        let levels = stylesheetLevels
        for level in levels {
            menu.addItem(.sectionHeader(title: StylesheetPlaces.name(of: level.origin)))
            level.stylesheets.forEach { pick($0.fileName, $0) }
        }
        if !levels.isEmpty { menu.addItem(.separator()) }

        @discardableResult
        func action(_ title: String, _ selector: Selector, enabled: Bool = true, toolTip: String? = nil) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
            item.target = self
            item.isEnabled = enabled
            item.toolTip = toolTip
            menu.addItem(item)
            return item
        }

        // Picking a stylesheet is for this document and its folder. This
        // is for every document that nothing nearer was picked for.
        if let stylesheet {
            let everywhere = action(
                "Use “\(stylesheet.fileName)” for All Documents", #selector(toggleStylesheetForAllDocuments(_:)))
            everywhere.state = StylesheetChoices.everywhere == StylesheetChoice(stylesheet) ? .on : .off
            menu.addItem(.separator())
        }

        // A built-in stylesheet is part of the app and not a file: there
        // is nothing to open, to show or to copy the path of. To change
        // it, make a copy.
        let isFile = stylesheet?.fileURL != nil
        let why = isFile ? nil : "This stylesheet is part of Marque. To change it, make your own with New Stylesheet…"
        action("Open Stylesheet", #selector(openStylesheet(_:)), enabled: isFile, toolTip: why)
        action("Show in Finder", #selector(revealStylesheet(_:)), enabled: isFile, toolTip: why)
        action("Copy Full Path", #selector(copyStylesheetPath(_:)), enabled: isFile, toolTip: why)
        menu.addItem(.separator())
        action("New Stylesheet…", #selector(newStylesheet(_:)))
        action("Duplicate Stylesheet…", #selector(duplicateStylesheet(_:)), enabled: stylesheet != nil)
        // A copy of a CSS file, into the library.
        action("Import Stylesheet…", #selector(importStylesheet(_:)))
        // A CSS file that stays where it is: the real stylesheet of a
        // site, say.
        action("Link Stylesheet…", #selector(linkStylesheet(_:)))
        menu.addItem(.separator())
        // A linked one can be taken off the list, and its file left where
        // it is. One of the library is listed for being in the library:
        // there is no forgetting it short of deleting it. The item is
        // there all the same, and off, so that the menu keeps its shape.
        var isLinked = false
        if case .linked = stylesheet?.origin { isLinked = true }
        action(
            "Forget Stylesheet", #selector(forgetStylesheet(_:)), enabled: isLinked,
            toolTip: isLinked ? nil : (isFile ? "Only a linked stylesheet can be forgotten." : "This stylesheet is part of Marque."))
        // Any that is a file can go to the Trash.
        action(
            "Delete Stylesheet…", #selector(deleteStylesheet(_:)), enabled: isFile,
            toolTip: isFile ? nil : "This stylesheet is part of Marque.")
    }

    @objc func selectStylesheet(_ sender: NSMenuItem) {
        guard let picked = sender.representedObject as? Stylesheet else { return }
        chooseStylesheet(picked)
    }

    @objc func openStylesheet(_ sender: Any?) {
        guard let file = stylesheet?.fileURL else { return }
        StylesheetFiles.openInEditor(file)
    }

    @objc func revealStylesheet(_ sender: Any?) {
        guard let file = stylesheet?.fileURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([file])
    }

    @objc func copyStylesheetPath(_ sender: Any?) {
        copyStylesheetPath(to: .general)
    }

    /// Returns whether there was a path to copy. A built-in stylesheet has
    /// none, and the pasteboard is then left as it is.
    @discardableResult
    func copyStylesheetPath(to pasteboard: NSPasteboard) -> Bool {
        guard let file = stylesheet?.fileURL else { return false }
        pasteboard.clearContents()
        pasteboard.setString(file.path, forType: .string)
        return true
    }

    /// The sheet of New Stylesheet…: a name that is free.
    func makeNewStylesheetSheet() -> NewStylesheetSheet {
        NewStylesheetSheet(name: StylesheetLibrary.shared.freeName(like: "untitled"))
    }

    /// The sheet of Duplicate Stylesheet…: the name of the stylesheet in
    /// use with `-copy`.
    func makeDuplicateStylesheetSheet() -> NewStylesheetSheet {
        let name = stylesheet?.name ?? StylesheetLocator.defaultName
        return NewStylesheetSheet(
            title: "Duplicate Stylesheet", name: StylesheetLibrary.shared.freeName(like: "\(name)-copy"))
    }

    /// A stylesheet that starts as a copy of the app's own default.
    @objc func newStylesheet(_ sender: Any?) {
        present(makeNewStylesheetSheet(), css: BuiltInStylesheets.css(named: StylesheetLocator.defaultName))
    }

    /// A stylesheet that starts as a copy of the one in use.
    @objc func duplicateStylesheet(_ sender: Any?) {
        guard let stylesheet else { return }
        present(makeDuplicateStylesheetSheet(), css: StylesheetFiles.css(of: stylesheet))
    }

    private func present(_ sheet: NewStylesheetSheet, css: String?) {
        guard let window else { return }
        // Without iCloud there is nothing to choose between: the new
        // stylesheet is a file on this Mac, and the panel asks where.
        guard StylesheetLibrary.shared.isInCloud else {
            return saveStylesheetOnThisMac(named: sheet.name, css: css)
        }
        newStylesheetSheet = sheet
        sheet.begin(for: window) { [weak self] destination in
            guard let self else { return }
            self.newStylesheetSheet = nil
            switch destination {
            case .library(let name):
                // The document is shown in it. It is not opened: that is
                // what Open Stylesheet is for.
                self.createStylesheet(named: name, css: css)
            case .onThisMac(let name):
                // Once the sheet is out of the way.
                DispatchQueue.main.async { self.saveStylesheetOnThisMac(named: name, css: css) }
            case nil:
                break
            }
        }
    }

    /// Ask where on this Mac the new stylesheet goes and what it is
    /// called, write it there, and keep it in the list.
    private func saveStylesheetOnThisMac(named name: String, css: String?) {
        guard let window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "css") ?? .plainText]
        panel.nameFieldStringValue = (name.isEmpty ? "untitled" : name) + ".css"
        panel.canCreateDirectories = true
        panel.prompt = "Create"
        panel.directoryURL = markdownDocument?.fileURL?.deletingLastPathComponent()
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let file = panel.url else { return }
            self?.createStylesheet(at: file, css: css)
        }
    }

    /// Write a new stylesheet to a place on this Mac that was picked in a
    /// panel, keep it in the list as a linked one, and show the document
    /// in it. A file that is there is written over: the panel has asked.
    /// Returns the stylesheet, or `nil` after showing why not.
    @discardableResult
    func createStylesheet(at file: URL, css: String?) -> Stylesheet? {
        let file = file.standardizedFileURL
        do {
            try StylesheetFiles.write(css, to: file)
        } catch {
            presentError(error)
            return nil
        }
        // A place in the library after all: it is listed for being there.
        if let found = locator.stylesheet(for: .file(file)), found.origin == .library {
            chooseStylesheet(found)
            return found
        }
        return useLinkedStylesheet(file)
    }

    private func chooseCSSFile(message: String, prompt: String, then body: @escaping (URL) -> Void) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "css") ?? .plainText]
        panel.allowsMultipleSelection = false
        panel.message = message
        panel.prompt = prompt
        panel.directoryURL = markdownDocument?.fileURL?.deletingLastPathComponent()
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let file = panel.url else { return }
            body(file)
        }
    }

    /// Import Stylesheet…: a copy of a CSS file from anywhere, kept in the
    /// library, and this document shown in it.
    @objc func importStylesheet(_ sender: Any?) {
        chooseCSSFile(message: "Choose a CSS file to copy into your stylesheets.", prompt: "Import") { [weak self] file in
            self?.importStylesheet(from: file)
        }
    }

    /// Copy `file` into the library and show the document in the copy.
    /// Returns it, or `nil` after showing why not.
    @discardableResult
    func importStylesheet(from file: URL) -> Stylesheet? {
        do {
            let copy = try StylesheetLibrary.shared.importFile(file)
            guard let imported = locator.stylesheet(for: .file(copy)) else { return nil }
            chooseStylesheet(imported)
            return imported
        } catch {
            presentError(error)
            return nil
        }
    }

    /// Link Stylesheet…: a CSS file that stays where it is, such as the
    /// real stylesheet of a site. Marque keeps it in the list for every
    /// document, and shows this document in it.
    @objc func linkStylesheet(_ sender: Any?) {
        chooseCSSFile(message: "Choose a CSS file to show documents in. It stays where it is.", prompt: "Link") {
            [weak self] file in self?.useLinkedStylesheet(file)
        }
    }

    /// Keep `file` as a linked stylesheet and show the document in it.
    /// Returns it, or `nil` when it cannot be used.
    @discardableResult
    func useLinkedStylesheet(_ file: URL) -> Stylesheet? {
        FileAccess.shared.addStylesheet(file)
        guard let linked = locator.stylesheet(for: .file(file)) else {
            FileAccess.shared.forgetStylesheet(file)
            return nil
        }
        chooseStylesheet(linked)
        return linked
    }

    /// Forget Stylesheet: take the stylesheet in use off the list of
    /// linked ones. The file itself is left alone. What was shown in it
    /// goes back to what is next: the pick of a folder above, or the
    /// app's own.
    @objc func forgetStylesheet(_ sender: Any?) {
        guard let stylesheet, case .linked = stylesheet.origin, let file = stylesheet.fileURL else { return }
        FileAccess.shared.forgetStylesheet(file)
        refreshStylesheet(force: true)
    }

    /// Delete Stylesheet…: the file of the stylesheet in use goes to the
    /// Trash, once that was said and agreed to.
    @objc func deleteStylesheet(_ sender: Any?) {
        guard let window, let stylesheet, stylesheet.fileURL != nil else { return }
        let alert = makeDeleteStylesheetAlert(for: stylesheet)
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.delete(stylesheet)
        }
    }

    func makeDeleteStylesheetAlert(for stylesheet: Stylesheet) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "Delete “\(stylesheet.fileName)”?"
        alert.informativeText = "It will be moved to the Trash."
        let delete = alert.addButton(withTitle: "Delete")
        delete.hasDestructiveAction = true
        // Return is not for deleting.
        delete.keyEquivalent = ""
        alert.addButton(withTitle: "Cancel")
        return alert
    }

    /// Move the file of a stylesheet to the Trash, and take a linked one
    /// off the list. What was shown in it goes back to what is next.
    /// Returns where the file is now, or `nil` after showing why not.
    @discardableResult
    func delete(_ stylesheet: Stylesheet) -> URL? {
        do {
            return try trash(stylesheet)
        } catch {
            presentError(error)
            return nil
        }
    }

    /// The same, saying why not by throwing.
    func trash(_ stylesheet: Stylesheet) throws -> URL {
        guard let file = stylesheet.fileURL else { throw CocoaError(.fileNoSuchFile) }
        var trashed: NSURL?
        try FileManager.default.trashItem(at: file, resultingItemURL: &trashed)
        if case .linked = stylesheet.origin { FileAccess.shared.forgetStylesheet(file) }
        refreshStylesheet(force: true)
        return (trashed as URL?) ?? file
    }

    /// Create a stylesheet in the library with `css` in it and show the
    /// document in it. Returns it, or `nil` after showing why not.
    @discardableResult
    func createStylesheet(named name: String, css: String?) -> Stylesheet? {
        do {
            try StylesheetLibrary.shared.create(named: name, css: css)
        } catch {
            presentError(error)
            return nil
        }
        guard let created = locator.stylesheet(for: .library(name: name)) else { return nil }
        chooseStylesheet(created)
        return created
    }

    // MARK: - Links

    func openLink(_ href: String) {
        openLink(href, mayAsk: true)
    }

    private func openLink(_ href: String, mayAsk: Bool) {
        // A document to read has no file: its links are from where its
        // text is.
        let resolver = FileAccess.shared.linkResolver(
            forDocumentAt: markdownDocument?.fileURL ?? markdownDocument?.sourceURL)

        switch resolver.resolve(href) {
        case .anchor(let fragment):
            scroll(toAnchor: fragment)

        case .external(let url):
            NSWorkspace.shared.open(url)

        case .document(let url, let fragment):
            openDocument(at: url, fragment: fragment)

        case .file(let url):
            NSWorkspace.shared.open(url)

        case .missing(let url, let fragment):
            offerToCreate(url, fragment: fragment)

        case .needsAccess(let folder):
            // The file is in a folder Marque was not given.
            // Ask for it, once, and then follow the link.
            guard mayAsk else { return }
            let message = "To follow this link, Marque needs access to “\(folder.lastPathComponent)”."
            FileAccess.shared.requestFolder(folder, message: message, for: window) { [weak self] allowed in
                if allowed { self?.openLink(href, mayAsk: false) }
            }

        case .needsSavedDocument:
            explain(
                "Save this document to follow its links.",
                "“\(href)” is relative to the folder of the document, and the document isn’t in a folder yet.")

        case .invalid:
            explain("This link doesn’t lead anywhere.", "There is no file at “\(href)”.")
        }
    }

    /// Scroll to a heading, now or as soon as the document is there.
    func scroll(toAnchor fragment: String) {
        guard mode == .styled else { return }
        if styledEditorIsCurrent {
            styledEditor.scroll(toAnchor: fragment)
        } else {
            pendingAnchor = fragment
        }
    }

    private func openDocument(at url: URL, fragment: String?) {
        // A document that a link leads to is shown in the stylesheet of the
        // document the link is in. One that is open already stays as it is.
        let key = Self.followKey(url)
        if let stylesheet, NSDocumentController.shared.document(for: url) == nil {
            Self.stylesheetsToFollow[key] = StylesheetChoice(stylesheet)
        }
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { [weak self] document, _, error in
            Self.stylesheetsToFollow[key] = nil
            if let error {
                self?.presentError(error)
                return
            }
            if let fragment, let opened = document as? MarkdownDocument {
                opened.editorWindowController?.scroll(toAnchor: fragment)
            }
        }
    }

    private func offerToCreate(_ url: URL, fragment: String?) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "“\(url.lastPathComponent)” doesn’t exist yet."
        alert.informativeText =
            "Do you want to create it in “\(FileAccess.shared.displayPath(url.deletingLastPathComponent()))”?"
        alert.addButton(withTitle: "Create")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            let folder = url.deletingLastPathComponent()
            let message = "Allow Marque to create “\(url.lastPathComponent)” in “\(folder.lastPathComponent)”."
            FileAccess.shared.whenWritable(folder, message: message, for: window) { [weak self] allowed in
                guard allowed else { return }
                do {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    if !FileManager.default.fileExists(atPath: url.path) {
                        try Data().write(to: url, options: .withoutOverwriting)
                    }
                    self?.openDocument(at: url, fragment: nil)
                } catch {
                    self?.presentError(error)
                }
            }
        }
    }

    private func explain(_ message: String, _ detail: String) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        alert.beginSheetModal(for: window)
    }

    // MARK: - StyledEditorDelegate

    func styledEditor(_ editor: StyledEditorView, didChangeMarkdown markdown: String) {
        guard mode == .styled, styledEditorIsCurrent else { return }
        markdownDocument?.editorDidChangeText(markdown)
    }

    func styledEditor(_ editor: StyledEditorView, didChangeFormat format: EditorFormat) {
        // The menus read the format when they open.
    }

    func styledEditor(_ editor: StyledEditorView, didClickLink href: String) {
        openLink(href)
    }

    func styledEditorDidRestart(_ editor: StyledEditorView) {
        loadStyledEditor()
    }

    func styledEditor(_ editor: StyledEditorView, didChangeColors colors: PageColors) {
        pageColors = colors
        applyTitleBarColors()
    }

    // MARK: - Folder access

    /// The folder Marque has to be given for this document to be whole:
    /// until the user gives it.
    private var folderOutOfReach: URL? {
        markdownDocument?.fileURL.flatMap(FileAccess.shared.folderNeeded(forDocumentAt:))
    }

    /// Whether the note about the folder is showing. For the smoke test.
    var asksForFolder: Bool { container.showsAccessBar }

    private func updateAccessBar() {
        let folder = folderOutOfReach
        container.showsAccessBar = folder.map(FileAccess.shared.shouldAsk(about:)) ?? false
    }

    /// File > Allow Folder Access…, and the button of the note: ask for
    /// the folder the document needs, which is its project when it has
    /// one. The panel opens on it, so that Allow is all there is to click.
    @objc func allowFolderAccess(_ sender: Any?) {
        guard let file = markdownDocument?.fileURL else { return }
        let folder = folderOutOfReach ?? file.deletingLastPathComponent()
        FileAccess.shared.requestFolder(folder, message: "Allow Marque to read this folder.", for: window) { _ in }
    }

    private func stopAskingForFolder() {
        guard let folder = folderOutOfReach else { return }
        FileAccess.shared.stopAsking(about: folder)
        updateAccessBar()
    }

    /// Marque can read more than it could. The stylesheet of the project
    /// may be in sight now, and the images of the document.
    @objc private func fileAccessDidChange(_ notification: Notification) {
        refreshStylesheet(force: true)
        updateAccessBar()
        // The page asked for its images when they could not be read.
        styledEditor.retryImages()
    }

    // MARK: - Title bar

    /// What the label in the title bar says: what the window is called.
    /// The stylesheet in use is the one checked in View > Stylesheet.
    private func updateTitleLabel() {
        guard let window else { return }
        titleLabel.title = window.title
        titleLabel.representedURL = markdownDocument?.fileURL
        layoutTitleLabel()
    }

    /// As wide as its words, as long as there is room next to the switch.
    private func layoutTitleLabel() {
        guard let window else { return }
        let room = max(80, window.frame.width - 78 - 230)
        let width = min(titleLabel.fittingWidth, room)
        if abs(titleLabel.frame.width - width) > 0.5 {
            titleLabel.setFrameSize(NSSize(width: width, height: titleLabel.frame.height))
        }
    }

    /// Make the title bar part of what is under it. Over the styled
    /// document it has the background of the page, and its words have the
    /// color of the page's text. Over the markdown it is the editor's.
    private func applyTitleBarColors() {
        guard let window else { return }
        let colors = mode == .styled ? pageColors : nil
        window.backgroundColor = colors?.background ?? .textBackgroundColor
        titleLabel.textColor = colors?.text ?? .labelColor
        titleLabel.isDimmed = !window.isMainWindow

        // The buttons are the system's: light ones on a dark page, dark
        // ones on a light page, whatever the Mac itself is set to. Only
        // the title bar is told, the document goes on following the Mac.
        let chrome = window.standardWindowButton(.closeButton)?.superview?.superview
        chrome?.appearance = colors.map { NSAppearance(named: $0.background.perceivedLightness > 0.5 ? .aqua : .darkAqua) } ?? nil

        styledEditor.chromeAppearance = chrome?.appearance
        container.accessBar.appearance = chrome?.appearance
        container.accessBar.textColor = colors?.text ?? .labelColor

        // A line under it, also with the document at its top. When the
        // find bar is under the title bar, that bar has the line.
        window.effectiveAppearance.performAsCurrentDrawingAppearance {
            scrollEdge.layer?.backgroundColor = (colors?.text ?? .labelColor).withAlphaComponent(0.14).cgColor
        }
        scrollEdge.isHidden = hidesTitleBar || (mode == .styled && styledEditor.isFindBarVisible)

        // In a window the title bar is see-through, onto the color of the
        // page, and the line above is its lower edge. In full screen it
        // comes down over the document, so there it is the system's own
        // bar, with a background and an edge that can be told from the
        // words under it, and there is no line where there is no bar.
        window.titlebarAppearsTransparent = !hidesTitleBar
        window.titlebarSeparatorStyle = hidesTitleBar ? .automatic : .none
    }


    // MARK: - Formatting

    /// Format > anything. The command is the identifier of the menu item:
    /// `bold`, `heading:2`, `insertTable`.
    @objc func applyFormat(_ sender: NSMenuItem) {
        guard let command = FormatCommand(sender.identifier?.rawValue ?? "") else { return }
        switch mode {
        case .styled: styledEditor.run(command.name, payload: command.payload)
        case .source: applyToSource(command)
        }
    }

    private func applyToSource(_ command: FormatCommand) {
        let listMarker = #"^[ \t]*(?:[-*+]|\d{1,9}[.)])[ \t]+(?:\[[ xX]\][ \t]+)?"#
        switch command.name {
        case "bold": sourceEditor.toggleWrap(prefix: "**", suffix: "**")
        case "italic": sourceEditor.toggleWrap(prefix: "*", suffix: "*")
        case "strikethrough": sourceEditor.toggleWrap(prefix: "~~", suffix: "~~")
        case "inlineCode": sourceEditor.toggleWrap(prefix: "`", suffix: "`")
        case "heading":
            let level = command.payload as? Int ?? 0
            let prefix = level > 0 ? String(repeating: "#", count: level) + " " : ""
            sourceEditor.toggleLinePrefix(prefix, replacing: #"^[ \t]{0,3}#{1,6}[ \t]+"#)
        case "blockquote": sourceEditor.toggleLinePrefix("> ")
        case "bulletList": sourceEditor.toggleLinePrefix("- ", replacing: listMarker)
        case "orderedList": sourceEditor.toggleLinePrefix("1. ", replacing: listMarker)
        case "taskList": sourceEditor.toggleLinePrefix("- [ ] ", replacing: listMarker)
        case "codeBlock": sourceEditor.toggleWrap(prefix: "```\n", suffix: "\n```")
        case "horizontalRule": sourceEditor.insert("\n---\n\n")
        case "insertTable":
            sourceEditor.insert("\n| Column | Column | Column |\n| ------ | ------ | ------ |\n|        |        |        |\n|        |        |        |\n\n")
        default: break
        }
    }

    /// Format > Link…
    @objc func editLink(_ sender: Any?) {
        guard let window else { return }
        let current = mode == .styled ? styledEditor.format.link : nil

        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.placeholderString = "https://example.com or other-file.md"
        field.stringValue = current ?? ""
        field.lineBreakMode = .byTruncatingMiddle

        let alert = NSAlert()
        alert.messageText = current == nil ? "Add Link" : "Edit Link"
        alert.informativeText = "A web address, or the path of a file next to this document."
        alert.accessoryView = field
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        if current != nil { alert.addButton(withTitle: "Remove Link") }
        alert.window.initialFirstResponder = field

        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            let href = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            switch response {
            case .alertFirstButtonReturn where !href.isEmpty:
                self.setLink(href)
            case .alertFirstButtonReturn, .alertThirdButtonReturn:
                if self.mode == .styled { self.styledEditor.run("removeLink") }
            default:
                break
            }
            self.focusEditor()
        }
    }

    private func setLink(_ href: String) {
        switch mode {
        case .styled:
            styledEditor.run("setLink", payload: ["href": href])
        case .source:
            let text = sourceEditor.selectedText
            sourceEditor.insert("[\(text.isEmpty ? href : text)](\(href))")
        }
    }

    /// Format > Image…
    @objc func insertImage(_ sender: Any?) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.message = "Choose an image to put in the document."
        panel.prompt = "Insert"
        panel.directoryURL = markdownDocument?.fileURL?.deletingLastPathComponent()
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let image = panel.url else { return }
            // Next to a saved document the image is a relative path, so the
            // two can move together.
            let path = self.markdownDocument?.fileURL.map {
                LinkResolver.relativePath(to: image, fromDocumentAt: $0)
            } ?? image.path
            let src = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
            let alt = image.deletingPathExtension().lastPathComponent
            switch self.mode {
            case .styled: self.styledEditor.run("insertImage", payload: ["src": src, "alt": alt])
            case .source: self.sourceEditor.insert("![\(alt)](\(src))")
            }
            self.focusEditor()
        }
    }

    private func focusEditor() {
        switch mode {
        case .styled: styledEditor.focus()
        case .source: sourceEditor.focus()
        }
    }

    // MARK: - Zoom

    @objc func zoomIn(_ sender: Any?) { Zoom.step(by: 1) }
    @objc func zoomOut(_ sender: Any?) { Zoom.step(by: -1) }
    @objc func resetZoom(_ sender: Any?) { Zoom.reset() }

    @objc private func zoomDidChange(_ notification: Notification) {
        applyZoom()
    }

    private func applyZoom() {
        styledEditor.webView.pageZoom = Zoom.factor
        sourceEditor.zoom = Zoom.factor
    }

    // MARK: - Menus

    /// What Format has for a document that can change.
    private static let actionsThatChange: Set<Selector> = [
        #selector(applyFormat(_:)), #selector(editLink(_:)), #selector(insertImage(_:)),
    ]

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if isReadOnly, let action = item.action, Self.actionsThatChange.contains(action) {
            item.state = .off
            return false
        }
        switch item.action {
        case #selector(showStyledEditor(_:)):
            item.state = mode == .styled ? .on : .off
            return true

        case #selector(showMarkdownSource(_:)):
            item.state = mode == .source ? .on : .off
            return true

        case #selector(toggleEditorMode(_:)):
            return true

        case #selector(applyFormat(_:)):
            guard let command = FormatCommand(item.identifier?.rawValue ?? "") else { return false }
            let format = styledEditor.format
            item.state = mode == .styled && command.isOn(in: format) ? .on : .off
            if command.needsTable { return mode == .styled && format.inTable }
            return mode == .styled || command.worksInSource

        case #selector(allowFolderAccess(_:)):
            return markdownDocument?.fileURL != nil

        case #selector(zoomIn(_:)):
            return Zoom.canStep(by: 1)

        case #selector(zoomOut(_:)):
            return Zoom.canStep(by: -1)

        case #selector(resetZoom(_:)):
            return Zoom.factor != 1

        default:
            return true
        }
    }

    // MARK: - NSToolbarDelegate

    private static let modeItem = NSToolbarItem.Identifier("MarqueMode")

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, Self.modeItem]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        switch itemIdentifier {
        case Self.modeItem:
            let group = NSToolbarItemGroup(
                itemIdentifier: itemIdentifier,
                titles: ["Styled", "Markdown"],
                selectionMode: .selectOne,
                labels: ["Styled", "Markdown"],
                target: self,
                action: #selector(modeSwitcherChanged(_:)))
            group.label = "Editor"
            group.view?.setAccessibilityLabel("Editor")
            group.toolTip = "Edit the document as it will look (⇧⌘[), or as markdown (⇧⌘])"
            group.selectedIndex = mode.rawValue
            modeSwitcher = group
            return group

        default:
            return nil
        }
    }

    // MARK: - NSWindowDelegate

    func windowDidBecomeKey(_ notification: Notification) {
        refreshStylesheet()
        markdownDocument?.reloadIfChangedOnDisk()
    }

    func windowDidBecomeMain(_ notification: Notification) {
        titleLabel.isDimmed = false
    }

    func windowDidResignMain(_ notification: Notification) {
        titleLabel.isDimmed = true
    }

    func windowDidResize(_ notification: Notification) {
        layoutTitleLabel()
    }

    // In full screen the document has the screen to itself. The title bar
    // goes the way of the menu bar: out of sight, and down again while the
    // pointer is at the top of the screen.

    func window(
        _ window: NSWindow,
        willUseFullScreenPresentationOptions proposedOptions: NSApplication.PresentationOptions = []
    ) -> NSApplication.PresentationOptions {
        proposedOptions.union([.fullScreen, .autoHideToolbar])
    }

    // Once the window fills the screen, and no sooner: until then the
    // title bar is still in sight, as it is in a window.
    func windowDidEnterFullScreen(_ notification: Notification) {
        setHidesTitleBar(true)
    }

    // Before the window shrinks again, so that it does so looking as it
    // will when it is done.
    func windowWillExitFullScreen(_ notification: Notification) {
        setHidesTitleBar(false)
    }

    func windowDidFailToExitFullScreen(_ window: NSWindow) {
        setHidesTitleBar(true)
    }

    private func setHidesTitleBar(_ hides: Bool) {
        guard hides != hidesTitleBar else { return }
        hidesTitleBar = hides
        applyTitleBarColors()
    }
}

/// What a Format menu item does, read from its identifier.
struct FormatCommand {
    let name: String
    let payload: Any?

    init?(_ identifier: String) {
        guard !identifier.isEmpty else { return nil }
        let parts = identifier.split(separator: ":", maxSplits: 1).map(String.init)
        name = parts[0]
        payload = parts.count > 1 ? Int(parts[1]) : nil
    }

    private static let sourceCommands: Set<String> = [
        "bold", "italic", "strikethrough", "inlineCode", "heading", "blockquote", "bulletList",
        "orderedList", "taskList", "codeBlock", "horizontalRule", "insertTable",
    ]

    private static let tableCommands: Set<String> = [
        "addRowBefore", "addRowAfter", "addColumnBefore", "addColumnAfter",
        "deleteRow", "deleteColumn", "deleteTable",
    ]

    var worksInSource: Bool { Self.sourceCommands.contains(name) }
    var needsTable: Bool { Self.tableCommands.contains(name) }

    /// Whether the menu item gets a checkmark for the selection.
    func isOn(in format: EditorFormat) -> Bool {
        switch name {
        case "bold": return format.strong
        case "italic": return format.emphasis
        case "strikethrough": return format.strikethrough
        case "inlineCode": return format.inlineCode
        case "blockquote": return format.blockquote
        case "bulletList": return format.list == "bullet"
        case "orderedList": return format.list == "ordered"
        case "taskList": return format.list == "task"
        case "codeBlock": return format.block == "code_block"
        case "heading":
            let level = payload as? Int ?? 0
            return level == 0 ? format.block == "paragraph" : format.headingLevel == level
        default: return false
        }
    }
}

/// The size of the text, the same in every window.
enum Zoom {
    static let didChange = Notification.Name("MarqueZoomDidChange")
    private static let key = "MarqueZoom"
    private static let steps: [CGFloat] = [0.7, 0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5]

    static var factor: CGFloat {
        let stored = UserDefaults.standard.double(forKey: key)
        return stored > 0 ? CGFloat(stored) : 1
    }

    private static var index: Int {
        steps.enumerated().min { abs($0.element - factor) < abs($1.element - factor) }?.offset ?? 3
    }

    static func canStep(by delta: Int) -> Bool {
        steps.indices.contains(index + delta)
    }

    static func step(by delta: Int) {
        guard canStep(by: delta) else { return }
        set(steps[index + delta])
    }

    static func reset() {
        set(1)
    }

    private static func set(_ value: CGFloat) {
        UserDefaults.standard.set(Double(value), forKey: key)
        NotificationCenter.default.post(name: didChange, object: nil)
    }
}

/// Reading, creating and opening stylesheet files.
enum StylesheetFiles {
    /// The CSS of a stylesheet: from its file, or from the app for a
    /// built-in one.
    static func css(of stylesheet: Stylesheet) -> String? {
        if let file = stylesheet.fileURL {
            return try? String(contentsOf: file, encoding: .utf8)
        }
        return BuiltInStylesheets.css(named: stylesheet.name)
    }

    static func modificationDate(of file: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
    }

    /// The file of a stylesheet and the files it imports, and those they
    /// import: every file whose change changes how the document looks. A
    /// built-in stylesheet has none, it cannot change.
    static func files(of stylesheet: Stylesheet?) -> [URL] {
        guard let file = stylesheet?.fileURL?.standardizedFileURL else { return [] }
        var found: [URL] = []
        var queue = [(file, 0)]
        while let (next, depth) = queue.first {
            queue.removeFirst()
            guard !found.contains(next), found.count < 32 else { continue }
            found.append(next)
            guard depth < 4, let css = try? String(contentsOf: next, encoding: .utf8) else { continue }
            queue.append(contentsOf: imports(in: css, of: next).map { ($0, depth + 1) })
        }
        return found
    }

    /// The files on disk that `css` imports. An import of an address, such
    /// as a font from the web or a built-in stylesheet, is not a file.
    static func imports(in css: String, of file: URL) -> [URL] {
        let pattern = #"@import\s+(?:url\(\s*)?["']?([^"')\s;]+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return [] }
        let text = css as NSString
        return regex.matches(in: css, range: NSRange(location: 0, length: text.length)).compactMap { match in
            var path = text.substring(with: match.range(at: 1))
            if path.range(of: #"^([A-Za-z][A-Za-z0-9+.\-]*:|//)"#, options: .regularExpression) != nil { return nil }
            if let cut = path.firstIndex(where: { $0 == "?" || $0 == "#" }) { path = String(path[..<cut]) }
            path = path.removingPercentEncoding ?? path
            guard !path.isEmpty else { return nil }
            return path.hasPrefix("/")
                ? URL(fileURLWithPath: path).standardizedFileURL
                : file.deletingLastPathComponent().appendingPathComponent(path).standardizedFileURL
        }
    }

    /// Write a new stylesheet. `css` is what it starts as: the built-in
    /// default when there is nothing else to copy. A stylesheet that is
    /// there already is never written over.
    static func create(at url: URL, css: String?) throws {
        guard !FileManager.default.fileExists(atPath: url.path) else {
            throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: url.path])
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let contents = css ?? BuiltInStylesheets.css(named: StylesheetLocator.defaultName) ?? ""
        try Data(contents.utf8).write(to: url, options: .withoutOverwriting)
    }

    /// Write a stylesheet to a place a save panel gave, over what is there:
    /// the panel has asked. Not by way of a file next to it: Marque was
    /// given the one file, and not the folder it is in.
    static func write(_ css: String?, to url: URL) throws {
        let contents = css ?? BuiltInStylesheets.css(named: StylesheetLocator.defaultName) ?? ""
        try Data(contents.utf8).write(to: url)
    }

    /// Open a stylesheet in the app that edits CSS on this Mac, or in
    /// TextEdit when no app says it does.
    static func openInEditor(_ url: URL) {
        if NSWorkspace.shared.urlForApplication(toOpen: url) != nil, NSWorkspace.shared.open(url) {
            return
        }
        let textEdit = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
        NSWorkspace.shared.open([url], withApplicationAt: textEdit, configuration: NSWorkspace.OpenConfiguration())
    }
}

/// The stylesheets that were picked by hand, by document. They are kept in
/// the preferences of the app and not in the documents: which stylesheet to
/// look at a file in is not part of the file.
enum StylesheetChoices {
    private static let documentsKey = "MarqueStylesheetChoices"
    private static let foldersKey = "MarqueFolderStylesheets"
    private static let everywhereKey = "MarqueDefaultStylesheet"

    /// What is remembered, as the preferences have it.
    static var memory: StylesheetMemory {
        get {
            let defaults = UserDefaults.standard
            return StylesheetMemory(
                documents: defaults.dictionary(forKey: documentsKey) as? [String: String] ?? [:],
                folders: defaults.dictionary(forKey: foldersKey) as? [String: String] ?? [:],
                everywhere: defaults.string(forKey: everywhereKey))
        }
        set {
            let defaults = UserDefaults.standard
            // A document that is not open cannot be seen, so one that is
            // gone cannot be told from one that is closed: all are kept.
            defaults.set(newValue.documents, forKey: documentsKey)
            defaults.set(newValue.folders, forKey: foldersKey)
            defaults.set(newValue.everywhere, forKey: everywhereKey)
        }
    }

    /// What was picked for the document itself.
    static func choice(for documentURL: URL) -> StylesheetChoice? {
        memory.choice(forDocumentAt: documentURL)
    }

    /// For the document alone, and not for its folder.
    static func set(_ choice: StylesheetChoice?, for documentURL: URL) {
        var memory = memory
        memory.documents[StylesheetMemory.key(for: documentURL)] = choice?.storedValue
        self.memory = memory
    }

    /// The user picked `choice` for a document: it is that of the document
    /// and of its folder.
    static func remember(_ choice: StylesheetChoice, forDocumentAt documentURL: URL) {
        var memory = memory
        memory.remember(choice, forDocumentAt: documentURL)
        self.memory = memory
    }

    static func move(from old: URL, to new: URL) {
        var memory = memory
        memory.move(from: old, to: new)
        self.memory = memory
    }

    /// What was last picked in a folder itself.
    static func choice(forFolder folder: URL) -> StylesheetChoice? {
        memory.choice(forFolder: folder)
    }

    static func setFolder(_ choice: StylesheetChoice?, for folder: URL) {
        var memory = memory
        memory.folders[StylesheetMemory.key(for: folder)] = choice?.storedValue
        self.memory = memory
    }

    /// For every document that nothing nearer was picked for.
    static var everywhere: StylesheetChoice? {
        get { memory.choiceForEverything }
        set {
            var memory = memory
            memory.everywhere = newValue?.storedValue
            self.memory = memory
        }
    }
}
