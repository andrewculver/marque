import AppKit
import MarqueCore

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var watchTimer: Timer?
    private weak var acknowledgements: MarkdownDocument?
    private let stylesheetMenu = NSMenu(title: "Stylesheet")

    // MARK: - Launch

    func applicationWillFinishLaunching(_ notification: Notification) {
        SmokeTest.prepareIfRequested()
        // The stylesheets of the library are in iCloud Drive when that is
        // there. It is looked for before the first document opens, and
        // the documents that are open follow when it changes later.
        StylesheetLibrary.shared.start(waitingUpTo: 0.5)
        // What the user gave Marque to read in earlier sessions, before
        // any document looks for its stylesheet.
        FileAccess.shared.start()
        // The first document controller that is created is the shared one.
        _ = DocumentController()
        NSApp.mainMenu = makeMainMenu()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Look once a second whether a document or its stylesheet changed on
        // disk. That is a few `stat` calls for each open document, and it
        // also sees a file that an editor replaced when it saved, which a
        // file descriptor watching the old file does not.
        let timer = Timer(timeInterval: 1, repeats: true) { _ in
            for case let document as MarkdownDocument in NSDocumentController.shared.documents {
                document.reloadIfChangedOnDisk()
                document.editorWindowController?.refreshStylesheet()
            }
        }
        timer.tolerance = 0.25
        RunLoop.main.add(timer, forMode: .common)
        watchTimer = timer

        SmokeTest.runIfRequested()
        // After what the app was started with is on its way to a window.
        DispatchQueue.main.async { DefaultApp.askAtLaunch() }
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    /// What was opened with Marque: from the Finder, the Dock, or
    /// `open -a Marque`. A document is opened. A folder is not a document:
    /// opening one with Marque gives Marque the folder to read, which is
    /// how it comes to see a project's images and the files it links to.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            #if MARQUE_SMOKE
            // A test run is handed a stylesheet this way, in place of a
            // choice in the panel of Link Stylesheet…: the file arrives
            // with the right to read it, and nothing around it.
            if SmokeTest.isRequested, url.pathExtension == "css" { continue }
            // A try of iCloud, for a copy that was signed for it: what the
            // system gives for the app's container is written into the
            // folder that was handed over, and the copy ends.
            if ProcessInfo.processInfo.environment["MARQUE_ICLOUD_PROBE"] != nil {
                DispatchQueue.global().async {
                    let files = FileManager.default
                    let container = files.url(forUbiquityContainerIdentifier: nil)
                    var lines = [
                        "signed in to iCloud: \(files.ubiquityIdentityToken != nil)",
                        "container: \(container?.path ?? "none")",
                    ]
                    if let documents = container?.appendingPathComponent("Documents") {
                        do {
                            try files.createDirectory(at: documents, withIntermediateDirectories: true)
                            let probe = documents.appendingPathComponent(".probe-\(UUID().uuidString).css")
                            try "body {}\n".write(to: probe, atomically: true, encoding: .utf8)
                            let back = try String(contentsOf: probe, encoding: .utf8)
                            try files.removeItem(at: probe)
                            lines.append("its Documents folder: written, read (\(back.count) characters) and cleaned up")
                        } catch {
                            lines.append("its Documents folder: \(error.localizedDescription)")
                        }
                    }
                    try? lines.joined(separator: "\n").write(
                        to: url.appendingPathComponent("icloud-probe.txt"), atomically: true, encoding: .utf8)
                    exit(0)
                }
                continue
            }
            #endif
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
                FileAccess.shared.grant(folder: url)
            } else {
                NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
                    if let error { NSApp.presentError(error) }
                }
            }
        }
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        // Launched on its own, Marque starts with an empty document.
        !SmokeTest.isRequested
    }

    // MARK: - Menus

    /// Marque > Make Default for Markdown Files
    @objc func makeDefaultApp(_ sender: Any?) {
        DefaultApp.makeFromMenu()
    }

    /// Marque > Install Command Line Tool…
    @objc func installCommandLineTool(_ sender: Any?) {
        CommandLineTool.install()
    }

    private var currentWindowController: DocumentWindowController? {
        (NSApp.mainWindow ?? NSApp.keyWindow)?.windowController as? DocumentWindowController
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === stylesheetMenu {
            if let controller = currentWindowController {
                controller.populateStylesheetMenu(menu)
            } else {
                menu.removeAllItems()
                let none = NSMenuItem(title: "No Document", action: nil, keyEquivalent: "")
                none.isEnabled = false
                menu.addItem(none)
            }
        }
    }

    @objc func revealDocument(_ sender: Any?) {
        guard let url = NSDocumentController.shared.currentDocument?.fileURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// Help > Acknowledgements: the open source software Marque is built
    /// on, each package with a link to the terms it comes under, which are
    /// files of the app. It is a document to read, in the `marque`
    /// stylesheet of the app, and there is one of it: asked for again, the
    /// one that is open comes to the front.
    @objc func showAcknowledgements(_ sender: Any?) {
        if let open = acknowledgements {
            return open.showWindows()
        }
        guard
            let url = Bundle.main.resourceURL?.appendingPathComponent("Acknowledgements.md"),
            let document = try? MarkdownDocument(reading: url, named: "Acknowledgements", in: .builtIn(name: "marque"))
        else { return NSSound.beep() }
        NSDocumentController.shared.addDocument(document)
        document.makeWindowControllers()
        document.showWindows()
        acknowledgements = document
    }

    @objc func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(revealDocument(_:)) {
            return NSDocumentController.shared.currentDocument?.fileURL != nil
        }
        if item.action == #selector(makeDefaultApp(_:)) {
            let isChosen = DefaultApp.isChosen
            item.toolTip = isChosen ? "Markdown files open in Marque." : nil
            return !isChosen
        }
        return true
    }

    private func makeMainMenu() -> NSMenu {
        let main = NSMenu()

        func submenu(_ title: String, _ build: (NSMenu) -> Void) -> NSMenu {
            let menu = NSMenu(title: title)
            build(menu)
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.submenu = menu
            main.addItem(item)
            return menu
        }

        // Marque
        _ = submenu("Marque") { menu in
            menu.add("About Marque", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
            menu.add(DefaultApp.menuTitle, #selector(AppDelegate.makeDefaultApp(_:)))
            menu.add("Install Command Line Tool…", #selector(AppDelegate.installCommandLineTool(_:)))
            menu.addItem(.separator())
            let services = NSMenu(title: "Services")
            menu.addSubmenu("Services", services)
            NSApp.servicesMenu = services
            menu.addItem(.separator())
            menu.add("Hide Marque", #selector(NSApplication.hide(_:)), "h")
            menu.add("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
            menu.add("Show All", #selector(NSApplication.unhideAllApplications(_:)))
            menu.addItem(.separator())
            menu.add("Quit Marque", #selector(NSApplication.terminate(_:)), "q")
        }

        // File
        _ = submenu("File") { menu in
            menu.add("New", #selector(NSDocumentController.newDocument(_:)), "n")
            menu.add("Open…", #selector(NSDocumentController.openDocument(_:)), "o")
            // Open Recent is not made here: AppKit puts its own after
            // Open…, and keeps it.
            menu.addItem(.separator())
            menu.add("Close", #selector(NSWindow.performClose(_:)), "w")
            menu.add("Save…", #selector(NSDocument.save(_:)), "s")
            menu.add("Save As…", #selector(NSDocument.saveAs(_:)), "S")
            menu.add("Revert to Saved", #selector(NSDocument.revertToSaved(_:)))
            menu.addItem(.separator())
            menu.add("Show in Finder", #selector(revealDocument(_:)), "r", [.command, .shift]).target = self
            menu.add("Allow Folder Access…", #selector(DocumentWindowController.allowFolderAccess(_:)))
        }

        // Edit
        _ = submenu("Edit") { menu in
            menu.add("Undo", Selector(("undo:")), "z")
            menu.add("Redo", Selector(("redo:")), "Z")
            menu.addItem(.separator())
            menu.add("Cut", #selector(NSText.cut(_:)), "x")
            menu.add("Copy", #selector(NSText.copy(_:)), "c")
            menu.add("Paste", #selector(NSText.paste(_:)), "v")
            menu.add("Paste and Match Style", #selector(NSTextView.pasteAsPlainText(_:)), "V", [.command, .option])
            menu.add("Delete", #selector(NSText.delete(_:)))
            menu.add("Select All", #selector(NSText.selectAll(_:)), "a")
            menu.addItem(.separator())

            let find = NSMenu(title: "Find")
            let finder = #selector(NSResponder.performTextFinderAction(_:))
            find.add("Find…", finder, "f").tag = NSTextFinder.Action.showFindInterface.rawValue
            find.add("Find and Replace…", finder, "f", [.command, .option]).tag =
                NSTextFinder.Action.showReplaceInterface.rawValue
            find.add("Find Next", finder, "g").tag = NSTextFinder.Action.nextMatch.rawValue
            find.add("Find Previous", finder, "G").tag = NSTextFinder.Action.previousMatch.rawValue
            find.add("Use Selection for Find", finder).tag = NSTextFinder.Action.setSearchString.rawValue
            menu.addSubmenu("Find", find)

            let spelling = NSMenu(title: "Spelling and Grammar")
            spelling.add("Show Spelling and Grammar", #selector(NSText.showGuessPanel(_:)), ":")
            spelling.add("Check Document Now", #selector(NSText.checkSpelling(_:)), ";")
            spelling.addItem(.separator())
            spelling.add("Check Spelling While Typing", #selector(NSTextView.toggleContinuousSpellChecking(_:)))
            menu.addSubmenu("Spelling and Grammar", spelling)
        }

        // Format
        _ = submenu("Format") { menu in
            let format = #selector(DocumentWindowController.applyFormat(_:))
            func command(_ menu: NSMenu, _ title: String, _ id: String, _ key: String = "",
                         _ modifiers: NSEvent.ModifierFlags = .command) {
                menu.add(title, format, key, modifiers).identifier = NSUserInterfaceItemIdentifier(id)
            }

            command(menu, "Bold", "bold", "b")
            command(menu, "Italic", "italic", "i")
            command(menu, "Strikethrough", "strikethrough", "x", [.command, .option])
            command(menu, "Inline Code", "inlineCode", "e")
            menu.addItem(.separator())
            menu.add("Link…", #selector(DocumentWindowController.editLink(_:)), "k")
            menu.add("Image…", #selector(DocumentWindowController.insertImage(_:)), "i", [.command, .control])
            menu.addItem(.separator())

            let heading = NSMenu(title: "Heading")
            command(heading, "Body", "heading:0", "0", [.command, .option])
            heading.addItem(.separator())
            for level in 1...6 {
                command(heading, "Heading \(level)", "heading:\(level)", "\(level)", [.command, .option])
            }
            menu.addSubmenu("Heading", heading)

            command(menu, "Bulleted List", "bulletList", "8", [.command, .option])
            command(menu, "Numbered List", "orderedList", "7", [.command, .option])
            command(menu, "Task List", "taskList", "9", [.command, .option])
            command(menu, "Quote", "blockquote", "B")
            command(menu, "Code Block", "codeBlock", "c", [.command, .option])
            command(menu, "Divider", "horizontalRule")
            menu.addItem(.separator())

            let table = NSMenu(title: "Table")
            command(table, "Insert Table", "insertTable", "t", [.command, .option])
            table.addItem(.separator())
            command(table, "Add Row Above", "addRowBefore")
            command(table, "Add Row Below", "addRowAfter")
            command(table, "Add Column Before", "addColumnBefore")
            command(table, "Add Column After", "addColumnAfter")
            table.addItem(.separator())
            command(table, "Delete Row", "deleteRow")
            command(table, "Delete Column", "deleteColumn")
            command(table, "Delete Table", "deleteTable")
            menu.addSubmenu("Table", table)
        }

        // View
        _ = submenu("View") { menu in
            // The two editors, each with a key of its own, side by side
            // on the keyboard: ⇧⌘[ for the styled document, ⇧⌘] for its
            // markdown. Written as the key and Shift, and not as what Shift
            // makes of the key, so that the menu shows them that way.
            menu.add("Styled", #selector(DocumentWindowController.showStyledEditor(_:)), "[", [.command, .shift])
            menu.add("Markdown", #selector(DocumentWindowController.showMarkdownSource(_:)), "]", [.command, .shift])
            // And one to go from the one to the other, whichever it is.
            // ⇧⌘\, the key next to those two, does the same.
            menu.add("Switch Editor", #selector(DocumentWindowController.toggleEditorMode(_:)), "/")
            let besideTheBrackets = menu.add(
                "Switch Editor", #selector(DocumentWindowController.toggleEditorMode(_:)), "\\", [.command, .shift])
            besideTheBrackets.isHidden = true
            besideTheBrackets.allowsKeyEquivalentWhenHidden = true
            menu.addItem(.separator())
            stylesheetMenu.delegate = self
            menu.addSubmenu("Stylesheet", stylesheetMenu)
            menu.addItem(.separator())
            menu.add("Zoom In", #selector(DocumentWindowController.zoomIn(_:)), "+")
            menu.add("Zoom Out", #selector(DocumentWindowController.zoomOut(_:)), "-")
            menu.add("Actual Size", #selector(DocumentWindowController.resetZoom(_:)), "0")
            menu.addItem(.separator())
            menu.add("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])
        }

        // Window
        NSApp.windowsMenu = submenu("Window") { menu in
            menu.add("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
            menu.add("Zoom", #selector(NSWindow.performZoom(_:)))
            menu.addItem(.separator())
            menu.add("Bring All to Front", #selector(NSApplication.arrangeInFront(_:)))
        }

        // Help
        NSApp.helpMenu = submenu("Help") { menu in
            menu.add("Acknowledgements", #selector(showAcknowledgements(_:))).target = self
        }

        return main
    }
}

extension NSMenu {
    @discardableResult
    fileprivate func add(
        _ title: String,
        _ action: Selector?,
        _ key: String = "",
        _ modifiers: NSEvent.ModifierFlags = .command
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        // An uppercase key already says "with Shift".
        item.keyEquivalentModifierMask = modifiers
        addItem(item)
        return item
    }

    fileprivate func addSubmenu(_ title: String, _ menu: NSMenu) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = menu
        addItem(item)
    }
}
