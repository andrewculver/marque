// The smoke test is compiled into the copy of the app that is tested, and
// left out of the one that ships: see MARQUE_SMOKE in the Makefile.
#if MARQUE_SMOKE
import AppKit
import MarqueCore
import WebKit

/// A run of the real app that checks itself, for `make smoke`.
///
/// With `MARQUE_SMOKE_FILE` and `MARQUE_SMOKE_OUT` in the environment, the
/// app opens the file and goes through the things that only work when the
/// web view, the document, the windows and the disk work together. It
/// writes what it saw to `report.json`, with pictures of both editors next
/// to it, and quits. The file is edited and saved on the way, so give it a
/// copy: `scripts/smoke.sh` does.
///
/// The run stays in the background, with one exception: to check typing
/// it has to press real keys, and for that it has to come to the front
/// and take the keyboard for a few seconds. It asks first, with an alert,
/// and waits for the answer. With `MARQUE_SMOKE_QUIET` it does not ask and
/// leaves the typing out, for a run that nobody is there to answer.
///
/// The app never does any of this on its own.
enum SmokeTest {
    static var isRequested: Bool {
        ProcessInfo.processInfo.environment["MARQUE_SMOKE_FILE"] != nil
    }

    /// Whether this run must not ask for the keyboard.
    static var isQuiet: Bool {
        ProcessInfo.processInfo.environment["MARQUE_SMOKE_QUIET"] != nil
    }

    /// Before the app has finished launching: a test run is not an app
    /// that comes to the front.
    static func prepareIfRequested() {
        guard isRequested else { return }
        NSApp.setActivationPolicy(.accessory)
        // A first launch is one where nothing was given yet: forget what
        // an earlier run of the test was given.
        if ProcessInfo.processInfo.environment["MARQUE_SMOKE_FRESH"] != nil {
            for key in [
                "MarqueFolderAccess", "MarqueAddedStylesheets", "MarqueFolderAccessNotAsked", "MarqueStylesheetChoices",
                "MarqueFolderStylesheets", "MarqueDefaultStylesheet",
            ] {
                UserDefaults.standard.removeObject(forKey: key)
            }
            // And the stylesheets an earlier run left in the library of the
            // copy that is tested. Never those of the app itself.
            if Bundle.main.bundleIdentifier?.hasSuffix(".smoke") == true,
                ProcessInfo.processInfo.environment["MARQUE_SMOKE_LIBRARY"] == nil
            {
                try? FileManager.default.removeItem(at: StylesheetLibrary.localDirectory)
            }
        }
    }

    static func runIfRequested() {
        let environment = ProcessInfo.processInfo.environment
        guard let file = environment["MARQUE_SMOKE_FILE"], let out = environment["MARQUE_SMOKE_OUT"] else { return }
        // To look at the app in the appearance the Mac is not in.
        switch environment["MARQUE_SMOKE_APPEARANCE"] {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: break
        }
        let run = Run(file: URL(fileURLWithPath: file), out: URL(fileURLWithPath: out, isDirectory: true))
        current = run
        run.start()
    }

    private static var current: Run?

    private final class Run {
        typealias Step = (_ done: @escaping () -> Void) -> Void

        let file: URL
        let out: URL
        var report: [String: Any] = [:]
        var failures: [String] = []
        var skipped: [String] = []

        var document: MarkdownDocument!
        var controller: DocumentWindowController!
        var original = ""

        init(file: URL, out: URL) {
            self.file = file
            self.out = out
        }

        var webView: WKWebView { controller.styledEditor.webView }

        /// What every run goes through, once the folder of the document
        /// can be read.
        private var everything: [Step] {
            [
                linksTheStylesheetOfTheSite,
                looksRight, leavesAnUntouchedFileAlone, hasWorkingMenus,
                followsTheStylesheet, picksStylesheets, remembersForTheFolder, linksAndImportsStylesheets, followsALink,
                followsTheFile,
                takesTextWithoutTheKeyboard, keepsTheCaretBetweenEditors,
                asksForTheKeyboard, takesTyping, saves, switchesWithTheKeyboard, clicksAllowInThePanel,
                givesTheKeyboardBack,
                finds, formatsTheMarkdown, showsTheAcknowledgements, createsAStylesheet, installsTheCommand,
                offersToOpenMarkdown,
                opensOnlyMarkdown, followsTheFileAfterASave, followsTheFileInMarkdown,
                keepsUnsavedChanges, followsTheFileWhileHidden, answersScripts, takesAPicture,
                takesAPictureWithoutTheFolder,
            ]
        }

        func start() {
            // Whatever goes wrong, do not leave the app running.
            watch()
            report["makesItsOwnLink"] = CommandLineTool.canMakeTheLink
            // Which half of the app this is, and whether Rosetta runs it.
            var translated: Int32 = 0
            var size = MemoryLayout<Int32>.size
            sysctlbyname("sysctl.proc_translated", &translated, &size, nil, 0)
            #if arch(x86_64)
            report["architecture"] = translated == 1 ? "x86_64, under Rosetta" : "x86_64"
            #else
            report["architecture"] = "arm64"
            #endif

            // The file has to be handed to Marque, as the Finder hands one
            // over: the script opened it with the app. It comes without its
            // folder.
            let wanted = file.standardizedFileURL.path
            let arrived = {
                NSDocumentController.shared.documents.compactMap { $0 as? MarkdownDocument }
                    .first { $0.fileURL?.standardizedFileURL.path == wanted }
            }
            waitUntil({ arrived()?.editorWindowController != nil }, timeout: 20) { [self] opened in
                guard opened, let opened = arrived(), let window = opened.editorWindowController else {
                    failures.append("the document that was opened with the app did not arrive")
                    return finish()
                }
                document = opened
                controller = window
                original = opened.text
                // To have its picture taken, and not to be tested.
                if ProcessInfo.processInfo.environment["MARQUE_SMOKE_POSE"] != nil {
                    return run([showsTheDocument, poses])
                }
                if ProcessInfo.processInfo.environment["MARQUE_SMOKE_EXPECT_ACCESS"] != nil {
                    // A second launch: what was given the first time is
                    // still Marque's.
                    run([showsTheDocument, remembersTheFolder, remembersTheStylesheet])
                } else {
                    run(
                        [showsTheDocument, startsWithoutTheFolder, isGivenAFolderBelow, isGivenTheFolder] + everything
                            + [keepsAStylesheetFromElsewhere])
                }
            }
        }

        /// When the run gives up. It is put off while the run waits for an
        /// answer to its question.
        private var deadline = Date().addingTimeInterval(150)

        /// A timer, and not a block on the main queue: when a step brings
        /// up an alert of the app, the step does not return, and the main
        /// queue runs nothing more. A timer still fires, so that the run
        /// ends and says so, and is not left waiting behind the alert.
        private func watch() {
            let timer = Timer(timeInterval: 1, repeats: true) { [self] timer in
                if finished { return timer.invalidate() }
                if Date() > deadline {
                    timer.invalidate()
                    finish(timedOut: true)
                }
            }
            RunLoop.main.add(timer, forMode: .common)
        }

        /// The user said the run may press keys.
        private var mayType = false

        private var stepsStarted = 0

        private func run(_ steps: [Step]) {
            var remaining = steps[...]
            func next() {
                guard let step = remaining.popFirst() else { return finish() }
                stepsStarted += 1
                step(next)
            }
            next()
        }

        // MARK: - Steps

        private func showsTheDocument(_ done: @escaping () -> Void) {
            waitUntil({ self.controller.styledEditorShowsDocument }) { [self] ready in
                check(ready, "the styled editor showed the document")
                check(controller.window?.title == file.lastPathComponent, "one document is called by its file: \(controller.window?.title ?? "")")
                report["windowNumber"] = controller.window?.windowNumber ?? 0
                report["stylesheetInUse"] = stylesheetInUse()
                // The caret is there from the start, with nothing clicked:
                // at the top of the document, past its front matter.
                let caret = """
                    (() => {
                      const doc = document.querySelector('.marque-document');
                      const block = doc.querySelector(':scope > :not(pre[data-type="frontmatter"])') ?? doc.firstElementChild;
                      const selection = window.getSelection();
                      if (document.activeElement !== doc) return 'the document is not where the keys go';
                      if (selection.rangeCount !== 1 || !selection.isCollapsed) return 'there is no caret';
                      if (!block.contains(selection.anchorNode)) return 'the caret is not in the first block';
                      const before = document.createRange();
                      before.setStart(block, 0);
                      before.setEnd(selection.anchorNode, selection.anchorOffset);
                      return before.toString() === '' ? 'at the top' : 'the caret is after “' + before.toString().slice(0, 20) + '”';
                    })()
                    """
                pollPage(caret, equals: "at the top", timeout: 4) { [self] placed in
                    if !placed {
                        webView.evaluateJavaScript(caret) { [self] result, _ in
                            failures.append("a document that opens has its caret at the top, with nothing to click: \(result as? String ?? "no answer")")
                            done()
                        }
                        return
                    }
                    check(controller.window?.firstResponder === webView, "and the keys go to the document")
                    done()
                }
            }
        }

        /// Stand still for a picture: a window of the size that was asked
        /// for, in the editor and the stylesheet that were asked for. The
        /// script that asked takes the picture while the run holds.
        private func poses(_ done: @escaping () -> Void) {
            let environment = ProcessInfo.processInfo.environment
            if let size = environment["MARQUE_SMOKE_WINDOW"]?.split(separator: "x").compactMap({ Double($0) }), size.count == 2,
                let window = controller.window, let screen = window.screen ?? NSScreen.main
            {
                let visible = screen.visibleFrame
                let frame = NSRect(
                    x: visible.midX - size[0] / 2, y: visible.midY - size[1] / 2, width: size[0], height: size[1])
                window.setFrame(frame, display: true)
            }
            // The stylesheets of the sample are CSS files next to it, as
            // those of a site are: linked.
            if let name = environment["MARQUE_SMOKE_STYLESHEET"] {
                controller.useLinkedStylesheet(folder.appendingPathComponent("styles/\(name)"))
            }
            if let scroll = environment["MARQUE_SMOKE_SCROLL"].flatMap(Double.init) {
                webView.evaluateJavaScript("window.scrollTo(0, \(scroll))")
            }
            if environment["MARQUE_SMOKE_POSE"] == "markdown" { controller.setMode(.source) }
            after(2.5) { [self] in
                report["windowNumber"] = controller.window?.windowNumber ?? 0
                report["stylesheetInUse"] = stylesheetInUse()
                done()
            }
        }

        // MARK: - Steps about what Marque was given

        private var folder: URL { file.deletingLastPathComponent() }

        /// Whether the image of the document has loaded: the one thing in
        /// the page that says whether the folder can be read.
        private let imageLoaded = "(() => { const image = document.querySelector('.marque-document img:not(.ProseMirror-separator)'); return image ? image.complete && image.naturalWidth > 0 : null })()"

        /// Opened like a file from the Finder: Marque has the document and
        /// not the folder it is in.
        private func startsWithoutTheFolder(_ done: @escaping () -> Void) {
            guard !FileAccess.shared.canReach(folder) else {
                skipped.append("a document without its folder: the folder was given before the test looked")
                return done()
            }
            check(!FileAccess.shared.canReachFolder(ofDocumentAt: file), "the folder of the document is out of reach")
            check(FileAccess.shared.folderNeeded(forDocumentAt: file) == folder.standardizedFileURL, "what the document needs is its project")
            check(
                FileAccess.shared.folderNeeded(forDocumentAt: folder.appendingPathComponent("notes/layout.md")) == folder.standardizedFileURL,
                "and so does a document further down in it")
            check(document.text.isEmpty == false, "the document itself can be read")
            check(controller.asksForFolder, "the note that asks for the folder is showing")
            check(controller.stylesheet?.origin == .builtIn, "without the folder the document is in the built-in stylesheet: \(String(describing: controller.stylesheet?.origin))")
            check(controller.stylesheetLevels.map(\.origin) == [.builtIn], "and no other stylesheet is in sight")

            // What asks for a folder asks here, in place of a panel nobody
            // can click in a test. The panel itself is looked at below.
            var asked: [URL] = []
            let panel = FileAccess.shared.chooseFolder
            FileAccess.shared.chooseFolder = { suggested, _, _, completion in
                asked.append(suggested.standardizedFileURL)
                completion(nil)
            }

            after(1.0) { [self] in
                webView.evaluateJavaScript(imageLoaded) { [self] loaded, _ in
                    check(loaded as? Bool == false, "the image next to the document cannot be loaded: \(String(describing: loaded))")

                    // What the system says about the things around the document.
                    func probe(_ path: String) -> String {
                        let url = folder.appendingPathComponent(path)
                        let readable = access(url.path, R_OK) == 0
                        let code = readable ? 0 : errno
                        return "\(path.isEmpty ? "." : path): exists \(FileManager.default.fileExists(atPath: url.path)), read \(readable) (errno \(code))"
                    }
                    report["aroundTheDocument"] = ["", "notes", "notes/layout.md", "images/field.svg", "styles/site.css", "nothing-here.md"].map(probe)
                    report["linkResolvesTo"] = String(describing: FileAccess.shared.linkResolver(forDocumentAt: file).resolve("notes/layout.md"))

                    // A link to a file in a folder Marque cannot see: it asks.
                    let documents = NSDocumentController.shared.documents.count
                    controller.openLink("notes/layout.md")
                    check(asked == [folder.appendingPathComponent("notes").standardizedFileURL], "a link asks for the folder of the file it leads to: \(asked.map(\.lastPathComponent))")
                    check(NSDocumentController.shared.documents.count == documents, "and opens nothing when the answer is no")

                    // So does keeping a stylesheet in the project.
                    FileAccess.shared.whenWritable(folder, message: "", for: nil) { [self] allowed in
                        check(!allowed && asked.count == 2, "a new stylesheet in the folder asks for it too")
                    }
                    controller.allowFolderAccess(nil)
                    check(asked.last == folder.standardizedFileURL, "Allow… asks for the folder of the document")
                    check(!FileAccess.shared.canReach(folder), "and a no leaves things as they were")

                    FileAccess.shared.chooseFolder = panel
                    showsTheRealPanel { [self] in savesWithoutTheFolder(done) }
                }
            }
        }

        /// Allow… for real: the panel of the system comes up on the window,
        /// set to pick a folder, and a Cancel gives Marque nothing. What a
        /// test cannot do is click Allow in it: the system draws that
        /// panel in a process of its own, so that no app can.
        private func showsTheRealPanel(_ done: @escaping () -> Void) {
            guard let window = controller.window else { return done() }
            var answered = false
            var answer: URL?
            FileAccess.shared.chooseFolder(folder, "Marque needs access to this folder.", window) { chosen in
                answered = true
                answer = chosen
            }
            waitUntil({ window.attachedSheet != nil }, timeout: 8) { [self] up in
                check(up, "Allow… brings up a panel on the window of the document")
                guard let sheet = window.attachedSheet else { return done() }
                let open = sheet as? NSOpenPanel
                check(open != nil, "the panel is the open panel of the system: \(type(of: sheet))")
                check(open?.canChooseDirectories == true && open?.canChooseFiles == false, "it picks a folder and not a file")
                check(open?.prompt == "Allow", "its button says Allow: \(open?.prompt ?? "")")
                report["thePanel"] = "\(type(of: sheet)), in \(open?.directoryURL?.lastPathComponent ?? "?")"
                after(1.0) { [self] in
                    open?.cancel(nil)
                    waitUntil({ answered }, timeout: 5) { [self] closed in
                        check(closed && answer == nil, "Cancel gives no folder")
                        check(!FileAccess.shared.canReach(folder), "and Marque can read no more than before")
                        waitUntil({ window.attachedSheet == nil }, timeout: 3) { _ in done() }
                    }
                }
            }
        }

        /// With the document alone, it can still be saved: the one thing
        /// someone who never gives a folder has to be able to do.
        private func savesWithoutTheFolder(_ done: @escaping () -> Void) {
            let before = (try? Data(contentsOf: file)) ?? Data()
            document.save(to: file, ofType: MarkdownDocument.typeName, for: .saveOperation) { [self] error in
                check(error == nil, "a document can be saved without its folder: \(String(describing: error))")
                check((try? Data(contentsOf: file)) == before && !before.isEmpty, "and the file is what it was")
                check(!FileAccess.shared.canReach(folder), "saving gives Marque nothing more")
                report["withoutTheFolder"] = "checked"
                done()
            }
        }

        /// The script gives a folder inside the project first, as someone
        /// does who picks the folder of the document in the panel and not
        /// the project. A document in it can be read with its images, and
        /// still not in its stylesheet, which is further up: Marque goes
        /// on asking, for the project.
        private func isGivenAFolderBelow(_ done: @escaping () -> Void) {
            let drafts = folder.appendingPathComponent("drafts")
            let deep = drafts.appendingPathComponent("deep.md")
            deadline = Date().addingTimeInterval(200)
            waitUntil({ FileAccess.shared.canReach(drafts) }, timeout: 60) { [self] given in
                guard given else {
                    skipped.append("a folder inside the project: the script did not give one")
                    return done()
                }
                check(!FileAccess.shared.canReach(folder), "a folder inside the project was given, and not the project")
                check(FileAccess.shared.folderNeeded(forDocumentAt: deep) == nil, "a document in it needs nothing more: stylesheets are not in folders")
                check(controller.asksForFolder, "and the note of the document above it goes on asking, for its own folder")

                // A picture of it can be made, by a script as well.
                let picture = drafts.appendingPathComponent("deep.png")
                Screenshotter.capture(Screenshotter.Request(document: deep, output: picture)) { [self] result in
                    if case .failure(let error) = result {
                        failures.append("a document in a folder that was given can be pictured: \(error.localizedDescription)")
                    }
                    check(FileManager.default.fileExists(atPath: picture.path), "the picture of it is made")
                    try? FileManager.default.removeItem(at: picture)
                    report["givenAFolderBelow"] = "checked"
                    // The script waits for this before it gives the project.
                    try? "seen\n".write(to: drafts.appendingPathComponent(".seen"), atomically: true, encoding: .utf8)
                    done()
                }
            }
        }

        /// The script opens the project folder with the app, which is one
        /// of the ways a folder is given. Everything follows from that.
        private func isGivenTheFolder(_ done: @escaping () -> Void) {
            deadline = Date().addingTimeInterval(200)
            waitUntil({ FileAccess.shared.canReach(self.folder) }, timeout: 60) { [self] given in
                check(given, "the folder that was opened with the app is Marque's to read")
                guard given else { return finish() }
                try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
                check(FileAccess.shared.folders.contains { $0.path == folder.standardizedFileURL.path }, "it is kept for the next time: \(FileAccess.shared.folders.map(\.lastPathComponent))")
                waitUntil({ !self.controller.asksForFolder && self.controller.styledEditorShowsDocument }, timeout: 10) {
                    [self] found in
                    check(found, "the note that asked for the folder is gone")
                    pollPage(imageLoaded, equals: "true", timeout: 8) { [self] loaded in
                        check(loaded, "and the image next to the document loads")
                        report["givenTheFolder"] = "checked"
                        done()
                    }
                }
            }
        }

        /// Launched again, with the document and nothing else: the folder
        /// that was given the first time is still Marque's.
        private func remembersTheFolder(_ done: @escaping () -> Void) {
            try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            check(FileAccess.shared.canReach(folder), "the folder that was given before can still be read")
            check(!controller.asksForFolder, "nothing is asked")
            // And the one a person allowed in the panel, when one did.
            if FileManager.default.fileExists(atPath: out.appendingPathComponent("panel-allowed").path) {
                let allowed = folder.deletingLastPathComponent().appendingPathComponent("panel")
                check(FileAccess.shared.canReach(allowed), "the folder that was allowed in the panel can still be read")
                report["rememberedThePanel"] = "checked"
            }
            // The stylesheet is the one that was picked the first time. The
            // pick of the document itself was taken back when that run
            // ended: it is the folder that remembers.
            waitUntil({ self.controller.stylesheet?.name == "site" }, timeout: 8) { [self] found in
                check(found, "the linked stylesheet that was picked is in use again: \(String(describing: controller.stylesheet))")
                check(StylesheetChoices.choice(for: file) == nil, "by the pick that is remembered for the folder")
                pollPage(imageLoaded, equals: "true", timeout: 8) { [self] loaded in
                    check(loaded, "and the image loads")
                    report["rememberedTheFolder"] = "checked"
                    done()
                }
            }
        }

        /// Words to put a caret at: each once in the markdown and once in
        /// the page, in the middle of plain text in both.
        private func wordsToStandAt(in text: String, and page: String) -> [(word: String, offset: Int)] {
            let string = text as NSString
            guard let regex = try? NSRegularExpression(pattern: "(?<=[a-z,] )[A-Za-z]{6,}(?=[ .,])") else { return [] }
            return regex.matches(in: text, range: NSRange(location: 0, length: string.length)).compactMap { match in
                let word = string.substring(with: match.range)
                guard text.components(separatedBy: word).count == 2, page.components(separatedBy: word).count == 2,
                    page.contains(" \(word)")
                else { return nil }
                return (word, match.range.location)
            }
        }

        /// The first line in which two texts differ, for a failure to say.
        private func difference(_ now: String, _ was: String) -> String {
            if now == was { return "the same" }
            let a = now.components(separatedBy: "\n"), b = was.components(separatedBy: "\n")
            for index in 0..<max(a.count, b.count) {
                let left = index < a.count ? a[index] : "(no line)", right = index < b.count ? b[index] : "(no line)"
                if left != right { return "line \(index + 1) is “\(left.prefix(60))” and was “\(right.prefix(60))”" }
            }
            return "\(a.count) lines and \(b.count)"
        }

        private func quoted(_ text: String) -> String {
            (try? JSONEncoder().encode(text)).flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
        }

        /// The caret stays where it is when the editor is switched: at the
        /// same word, and as far down the window. No key is pressed.
        private func keepsTheCaretBetweenEditors(_ done: @escaping () -> Void) {
            let text = document.text
            let source = controller.sourceEditor
            // The caret is left where it was found: the steps after this
            // one edit where the caret is.
            var found: EditorCaret?
            let finish = { [self] in
                guard let found, controller.mode == .styled else { return finish() }
                controller.styledEditor.setCaret(EditorCaret(anchor: found.anchor, head: found.head, top: nil), in: text)
                after(0.3) { done() }
            }
            controller.styledEditor.fetchCaret(in: text) { found = $0 }
            webView.evaluateJavaScript("document.querySelector('.marque-document').textContent") { [self] result, _ in
                let words = wordsToStandAt(in: text, and: result as? String ?? "")
                // One near the top, and one in the middle, where both
                // editors have room to scroll to it.
                let middle = (text as NSString).length * 55 / 100
                guard let early = words.first,
                    let late = words.min(by: { abs($0.offset - middle) < abs($1.offset - middle) }),
                    early.word != late.word
                else {
                    skipped.append("the caret between the editors: the document has no two words to stand at")
                    return finish()
                }
                // From the styled document: the caret is put before a word
                // far down, in the middle of the window.
                let place = """
                    (() => {
                      const walker = document.createTreeWalker(document.querySelector('.marque-document'), NodeFilter.SHOW_TEXT);
                      let node;
                      while ((node = walker.nextNode())) {
                        const at = node.textContent.indexOf(\(quoted(late.word)));
                        if (at < 0) continue;
                        node.parentElement.scrollIntoView({ block: 'center' });
                        window.marque.focus();
                        const range = document.createRange();
                        range.setStart(node, at);
                        range.collapse(true);
                        const selection = window.getSelection();
                        selection.removeAllRanges();
                        selection.addRange(range);
                        if (!window.marque.adoptSelection()) return null;
                        return window.marque.caret(\(quoted(text))).top;
                      }
                      return null;
                    })()
                    """
                webView.evaluateJavaScript(place) { [self] result, _ in
                    guard let styledTop = (result as? NSNumber)?.doubleValue else {
                        skipped.append("the caret between the editors: the page took no caret (\(String(describing: result)))")
                        return finish()
                    }
                    controller.setMode(.source)
                    waitUntil({ self.controller.mode == .source && !source.isHidden }, timeout: 5) { [self] shown in
                        check(shown, "the markdown editor came up")
                        let range = source.textView.selectedRange()
                        let length = (source.text as NSString).length
                        let rest = (source.text as NSString).substring(from: min(range.location, length))
                        check(
                            range.length == 0 && rest.hasPrefix(late.word),
                            "the caret of the styled document is before the same word in the markdown: \(late.word), and \(rest.prefix(24))")
                        let markdownTop = source.caret.top
                        // Unless the markdown is at its end: it has less
                        // room under its last line than the page has.
                        let clip = source.scrollView.contentView
                        let atAnEnd = clip.bounds.maxY >= source.textView.frame.maxY - 1 || clip.bounds.minY <= 0
                        check(
                            markdownTop.map { abs($0 - styledTop) < 0.2 || atAnEnd } == true,
                            "and as far down the window: \(styledTop), and \(String(describing: markdownTop))")
                        report["caretInMarkdown"] = "\(late.word): \(styledTop) down the page, \(markdownTop.map { String($0) } ?? "out of sight") down the markdown"

                        // From the markdown: the caret is put before a word
                        // near the top, and what is typed in the styled
                        // document after the switch says where it went.
                        let here = NSRange(location: early.offset, length: 0)
                        source.textView.setSelectedRange(here)
                        source.textView.scrollRangeToVisible(here)
                        let from = source.caret.top
                        controller.setMode(.styled)
                        let isBack = { self.controller.mode == .styled && self.controller.styledEditorShowsDocument && !self.controller.styledEditor.isHidden }
                        waitUntil(isBack, timeout: 8) { [self] back in
                            check(back, "the styled editor came back")
                            after(0.5) { [self] in
                                let type = """
                                    (() => {
                                      window.marque.focus();
                                      const top = window.marque.caret(\(quoted(text))).top;
                                      return document.execCommand('insertText', false, 'Qz') ? (top ?? -1) : null;
                                    })()
                                    """
                                webView.evaluateJavaScript(type) { [self] result, _ in
                                    guard let top = (result as? NSNumber)?.doubleValue else {
                                        skipped.append("the caret from the markdown: the page took no text (\(String(describing: result)))")
                                        return finish()
                                    }
                                    waitUntil({ self.document.text.contains("Qz") }, timeout: 5) { [self] typed in
                                        check(
                                            typed && document.text.contains("Qz\(early.word)"),
                                            "what is typed after the switch goes where the caret was in the markdown: before \(early.word)")
                                        check(
                                            from.map { abs($0 - top) < 0.2 } == true,
                                            "and the caret is as far down the window: \(String(describing: from)), and \(top)")
                                        report["caretInStyled"] = "\(early.word): \(from.map { String($0) } ?? "out of sight") down the markdown, \(top) down the page"
                                        // Take the two letters back out.
                                        var steps = 0
                                        func undo() {
                                            guard document.text != text, steps < 5 else {
                                                check(document.text == text, "and undo takes the two letters back out (\(steps) steps)")
                                                return finish()
                                            }
                                            steps += 1
                                            let was = document.text
                                            controller.styledEditor.run("undo")
                                            waitUntil({ self.document.text != was }, timeout: 3) { _ in undo() }
                                        }
                                        undo()
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        /// Marque as the app that markdown files open in: offered in the
        /// menu above the command, and asked for when the app starts. The
        /// change itself is not made here: it would have the files of this
        /// Mac open in the test copy.
        private func offersToOpenMarkdown(_ done: @escaping () -> Void) {
            defer { done() }
            let titles = NSApp.mainMenu?.items.first?.submenu?.items.map(\.title) ?? []
            let place = titles.firstIndex(of: DefaultApp.menuTitle)
            check(place != nil, "the menu of the app offers to open markdown files: \(titles)")
            check(
                place.map { titles.indices.contains($0 + 1) && titles[$0 + 1] == "Install Command Line Tool…" } == true,
                "right above the command: \(titles)")
            let item = NSApp.mainMenu?.items.first?.submenu?.items.first { $0.title == DefaultApp.menuTitle }
            check(
                item?.action.map { (NSApp.delegate as AnyObject?)?.responds(to: $0) == true } == true,
                "and does it when chosen")

            let question = DefaultApp.makeQuestion()
            check(
                question.buttons.map(\.title) == ["Yes", "Not Now", "Never"],
                "the question has its three answers: \(question.buttons.map(\.title))")
            check(
                question.informativeText.contains("Marque > \(DefaultApp.menuTitle)"),
                "and says where to do it later: \(question.informativeText)")
            check(DefaultApp.shouldAsk(isChosen: false, neverAsks: false), "it is asked while Marque was not chosen")
            check(!DefaultApp.shouldAsk(isChosen: true, neverAsks: false), "not once it was")
            check(!DefaultApp.shouldAsk(isChosen: false, neverAsks: true), "and not after Never")
            // This copy was never chosen, whatever the system says of it
            // while it is the app it came to know last.
            check(!DefaultApp.isChosen, "a copy that was not chosen does not take itself for chosen")
            check(
                item.flatMap { item in (NSApp.delegate as? AppDelegate).map { $0.validateMenuItem(item) } } == true,
                "so the menu still offers it")

            // What the system says of this Mac, which the app may ask from
            // inside what it was given.
            check(
                DefaultApp.markdown?.identifier == "net.daringfireball.markdown",
                "markdown is a type of the system's: \(DefaultApp.markdown?.identifier ?? "none")")
            let opensThem = DefaultApp.markdown.flatMap { NSWorkspace.shared.urlForApplication(toOpen: $0) }
            check(opensThem != nil, "the system says which app opens markdown files")
            let here = Bundle.main.bundleURL.standardizedFileURL.path
            let known = Bundle.main.bundleIdentifier.map {
                NSWorkspace.shared.urlsForApplications(withBundleIdentifier: $0).map(\.standardizedFileURL.path)
            } ?? []
            check(known.contains(here), "and where the copies of this app are: \(known.count) of them")
            report["opensMarkdown"] = [
                "app": opensThem?.lastPathComponent ?? "none",
                "saysThisApp": DefaultApp.opensMarkdownNow,
                "chosen": DefaultApp.isChosen,
                "copiesKnown": known.count,
            ]
        }

        /// The `marque` command that is in the app: found, offered in the
        /// menu, and working through a link, which is how it gets onto the
        /// PATH. The link is made in a folder of the test's own, and not in
        /// `/usr/local/bin`.
        private func installsTheCommand(_ done: @escaping () -> Void) {
            defer { done() }
            let script: URL
            do {
                script = try CommandLineTool.script()
            } catch {
                failures.append("the marque command is not in the app: \(error.localizedDescription)")
                return
            }
            check(script.path.hasSuffix(".app/Contents/Resources/bin/marque"), "the marque command is in the app: \(script.path)")
            check(FileManager.default.isReadableFile(atPath: script.path), "and can be read")
            let app = NSApp.mainMenu?.items.first?.submenu
            let item = app?.items.first { $0.title == "Install Command Line Tool…" }
            check(
                item?.action.map { (NSApp.delegate as AnyObject?)?.responds(to: $0) == true } == true,
                "the menu of the app offers to install it")
            let command = CommandLineTool.command(for: script, in: URL(fileURLWithPath: "/usr/local/bin"))
            check(
                command.hasPrefix("sudo mkdir -p /usr/local/bin && sudo ln -sf ") && command.hasSuffix(" /usr/local/bin/marque")
                    && command.contains("Contents/Resources/bin/marque"),
                "the command to paste makes the link: \(command)")
            check(CommandLineTool.quoted("/a b/it's") == "'/a b/it'\\''s'", "a path with a space is one word of it")
            report["commandLineTool"] = CommandLineTool.canMakeTheLink ? "linked and run" : "the command to paste"
            // As Marque is built the app makes no link: it hands over the
            // command. The rest is for a copy that may write anywhere.
            guard CommandLineTool.canMakeTheLink else { return }

            let bin = out.appendingPathComponent("bin dir")
            defer { try? FileManager.default.removeItem(at: bin) }
            do {
                try CommandLineTool.link(script, in: bin)
                check(CommandLineTool.isInstalled(in: bin), "the link is made")
                try CommandLineTool.link(script, in: bin)
                check(CommandLineTool.isInstalled(in: bin), "and made again over itself")

                // Run through the link, it says what it would hand over.
                let process = Process()
                let pipe = Pipe()
                process.executableURL = bin.appendingPathComponent("marque")
                process.arguments = ["--dry-run", file.path]
                process.standardOutput = pipe
                process.standardError = pipe
                try process.run()
                process.waitUntilExit()
                let said = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                let project = FileAccess.shared.projectRoot(forDocumentAt: file) ?? folder
                check(process.terminationStatus == 0, "run through the link, the command works: \(said)")
                // The command says paths as the disk has them: a folder
                // under `/var` is under `/private/var`.
                func real(_ url: URL) -> String {
                    guard let resolved = realpath(url.path, nil) else { return url.path }
                    defer { free(resolved) }
                    return String(cString: resolved)
                }
                check(said.contains("give  \(real(project))\n"), "it gives the project of the document: \(said)")
                check(said.contains("open  \(real(file))\n"), "and opens the document")

                let other = out.appendingPathComponent("taken")
                try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: other) }
                try "#!/bin/sh\n".write(to: other.appendingPathComponent("marque"), atomically: true, encoding: .utf8)
                check(CommandLineTool.isTaken(in: other), "another marque is seen")
                check((try? CommandLineTool.link(script, in: other)) == nil, "and not replaced")
            } catch {
                failures.append("the marque command could not be linked: \(error.localizedDescription)")
            }
        }

        /// The stylesheet the script hands over by itself, from a folder
        /// Marque is never given.
        private var stylesheetFromElsewhere: URL {
            folder.deletingLastPathComponent().appendingPathComponent("elsewhere/extra.css").standardizedFileURL
        }

        private let dashed = "getComputedStyle(document.querySelector('.marque-document')).outlineStyle"

        private func isReadable(_ url: URL) -> Bool {
            FileManager.default.isReadableFile(atPath: url.path) && (try? Data(contentsOf: url)) != nil
        }

        /// A stylesheet from a folder Marque was never given is added, the
        /// file alone, and left in the list for the second launch to find.
        private func keepsAStylesheetFromElsewhere(_ done: @escaping () -> Void) {
            guard let before = controller.stylesheet else { return done() }
            let css = stylesheetFromElsewhere
            let beside = css.deletingLastPathComponent().appendingPathComponent("page.md")
            deadline = Date().addingTimeInterval(120)
            waitUntil({ self.isReadable(css) }, timeout: 30) { [self] handed in
                guard handed else {
                    skipped.append("a stylesheet from a folder that was not given: the script did not hand one over")
                    return done()
                }
                check(!isReadable(beside), "the file next to the stylesheet is not Marque's to read")
                check(!FileAccess.shared.canReach(css.deletingLastPathComponent()), "nor is the folder they are in")
                // Nor to write in: a copy of the stylesheet next to it is
                // asked for and not just tried. The file system says yes
                // here, at times, where the system says no.
                let elsewhere = css.deletingLastPathComponent()
                let copy = elsewhere.appendingPathComponent("extra-copy.css")
                let written = (try? "body {}\n".write(to: copy, atomically: false, encoding: .utf8)) != nil
                try? FileManager.default.removeItem(at: copy)
                report["writingWhereNothingWasGiven"] =
                    "the file system says \(access(elsewhere.path, W_OK) == 0 ? "yes" : "no"), writing there \(written ? "worked" : "did not")"
                check(!written, "nothing can be written in a folder that was not given")
                check(!FileAccess.shared.canWrite(in: elsewhere), "and Marque knows it, so it asks for the folder first")
                let added = controller.useLinkedStylesheet(css)
                check(added?.fileURL == css, "a stylesheet from a folder that was not given can be linked")
                let stored = UserDefaults.standard.dictionary(forKey: "MarqueAddedStylesheets") as? [String: Data] ?? [:]
                check(stored[css.path]?.isEmpty == false, "and the right to read it is kept for the next time")
                pollPage(dashed, equals: "dashed") { [self] shown in
                    check(shown, "the page takes it on")
                    // The document goes back to its own; the stylesheet
                    // stays in the list.
                    controller.chooseStylesheet(before)
                    pollPage(dashed, equals: "none") { [self] back in
                        check(back, "and the document goes back to its own stylesheet")
                        try? "added\n".write(to: out.appendingPathComponent("stylesheet-added"), atomically: true, encoding: .utf8)
                        report["addedFromElsewhere"] = "checked"
                        done()
                    }
                }
            }
        }

        /// Launched again: the stylesheet that was added from a folder
        /// Marque was never given is still Marque's to read, and nothing
        /// around it is.
        private func remembersTheStylesheet(_ done: @escaping () -> Void) {
            guard FileManager.default.fileExists(atPath: out.appendingPathComponent("stylesheet-added").path) else { return done() }
            let css = stylesheetFromElsewhere
            let beside = css.deletingLastPathComponent().appendingPathComponent("page.md")
            check(FileAccess.shared.stylesheets.contains { $0.path == css.path }, "the stylesheet that was added is still in the list: \(FileAccess.shared.stylesheets.map(\.lastPathComponent))")
            check(isReadable(css), "its file can still be read")
            check(!isReadable(beside), "the file next to it still cannot")
            check(!FileAccess.shared.canReach(css.deletingLastPathComponent()), "nor the folder: it is the stylesheet alone that is remembered")
            guard let before = controller.stylesheet,
                let kept = FileAccess.shared.locator.stylesheet(for: .file(css))
            else {
                failures.append("the stylesheet that was added is not offered after a second launch")
                return done()
            }
            let menu = NSMenu()
            controller.populateStylesheetMenu(menu)
            // On a line of its own with its folder, or under its folder
            // when a place has more than one.
            check(menu.items.contains { $0.title.hasSuffix("extra.css") }, "the menu lists it: \(menu.items.map(\.title))")
            controller.chooseStylesheet(kept)
            pollPage(dashed, equals: "dashed") { [self] shown in
                check(shown, "and the page takes it on")
                controller.chooseStylesheet(before)
                report["rememberedTheStylesheet"] = "checked"
                done()
            }
        }

        // MARK: - Steps

        /// The stylesheet of the site is a CSS file in the project. It is
        /// linked, and from then on the document is shown in it. A second
        /// stylesheet is imported into the library, for the steps that
        /// pick between two.
        private func linksTheStylesheetOfTheSite(_ done: @escaping () -> Void) {
            let css = folder.appendingPathComponent("styles/site.css").standardizedFileURL
            check(controller.stylesheet?.origin == .builtIn, "a document that nothing was picked for is in the app's own stylesheet")
            check(StylesheetLibrary.shared.isInCloud == false, "the copy that is tested keeps its library on this Mac")
            let draft = try? StylesheetLibrary.shared.importFile(folder.appendingPathComponent("styles/draft.css"))
            check(draft?.lastPathComponent == "draft.css", "a stylesheet can be put in the library: \(draft?.path ?? "none")")

            let linked = controller.useLinkedStylesheet(css)
            var isLinked = false
            if case .linked = linked?.origin { isLinked = true }
            check(isLinked && linked?.fileURL?.path == css.path, "the CSS of the site can be linked")
            check(controller.stylesheet == linked, "and the document is shown in it")
            check(StylesheetChoices.choice(for: file) == .file(css), "the pick is remembered for the document")
            check(StylesheetChoices.choice(forFolder: folder) == .file(css), "and for the folder it is in")
            let theme = "document.getElementById('marque-theme').href.split('?')[0]"
            pollPage(theme, equals: ResourceSchemeHandler.url(forFile: css).absoluteString, timeout: 8) { [self] shown in
                check(shown, "the page takes on the stylesheet of the site")
                done()
            }
        }

        /// A pick is for the document and for its folder: a document next
        /// to it or deeper, that nothing was picked for, is shown in it.
        /// One somewhere else is not, until the stylesheet is the one for
        /// all documents.
        private func remembersForTheFolder(_ done: @escaping () -> Void) {
            defer { done() }
            guard let site = controller.stylesheet, case .linked = site.origin,
                let draft = controller.stylesheetLevels.first(where: { $0.origin == .library })?.stylesheets.first
            else {
                skipped.append("the stylesheet of a folder: the document is not in a linked stylesheet")
                return
            }
            func shown(_ url: URL?) -> Stylesheet? {
                FileAccess.shared.locator.stylesheet(forDocumentAt: url, remembering: StylesheetChoices.memory)
            }
            let outside = folder.deletingLastPathComponent().appendingPathComponent("somewhere-else/page.md")
            check(shown(folder.appendingPathComponent("new.md")) == site, "a document next to it is shown in the stylesheet that was picked")
            check(shown(folder.appendingPathComponent("notes/deeper/still/new.md")) == site, "and so is one in a folder inside")
            check(shown(outside)?.origin == .builtIn, "one somewhere else is not")

            // A folder inside that has a pick of its own goes by that.
            let notes = folder.appendingPathComponent("notes")
            StylesheetChoices.setFolder(StylesheetChoice(draft), for: notes)
            check(shown(notes.appendingPathComponent("new.md")) == draft, "a folder inside with a pick of its own goes by its own")
            check(shown(notes.appendingPathComponent("drafts/new.md")) == draft, "and so does what is inside it")
            check(shown(folder.appendingPathComponent("about.md")) == site, "the folder above stays as it was")
            StylesheetChoices.setFolder(nil, for: notes)

            // For all documents, from the menu, and back.
            func item() -> NSMenuItem? {
                let menu = NSMenu()
                controller.populateStylesheetMenu(menu)
                return menu.items.first { $0.title == "Use “site.css” for All Documents" }
            }
            check(item()?.state == .off, "the menu offers the stylesheet in use for all documents")
            controller.toggleStylesheetForAllDocuments(nil)
            check(StylesheetChoices.everywhere == StylesheetChoice(site) && item()?.state == .on, "and checks it once it is")
            check(shown(outside) == site, "a document that nothing was picked for or around is then shown in it")
            check(shown(nil) == site, "and so is one that has no file yet")
            controller.toggleStylesheetForAllDocuments(nil)
            check(StylesheetChoices.everywhere == nil && shown(outside)?.origin == .builtIn, "picking it again takes it back")
            report["stylesheetOfAFolder"] = "checked"
        }

        /// Link Stylesheet… keeps a CSS file where it is. Import Stylesheet…
        /// makes a copy of it in the library.
        private func linksAndImportsStylesheets(_ done: @escaping () -> Void) {
            guard let before = controller.stylesheet else { return done() }
            let css = folder.appendingPathComponent("assets/theme.css").standardizedFileURL
            let library = StylesheetLibrary.shared
            try? FileManager.default.createDirectory(at: css.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? "/* marque-content-class: post */\nbody { font-family: Courier; }\n.post { outline: 3px dotted rgb(4, 5, 6); }\n"
                .write(to: css, atomically: true, encoding: .utf8)
            func titles() -> [String] {
                let menu = NSMenu()
                controller.populateStylesheetMenu(menu)
                return menu.items.map { $0.isSeparatorItem ? "—" : ($0.isSectionHeader ? "[\($0.title)]" : ($0.state == .on ? "✓ " : "") + $0.title) }
            }
            let place = FileAccess.shared.displayPath(css.deletingLastPathComponent())

            let linked = controller.useLinkedStylesheet(css)
            check(linked?.fileURL == css, "a CSS file from anywhere can be linked")
            check(controller.stylesheet == linked, "and the document is shown in it")
            check(FileAccess.shared.stylesheets.contains { $0.path == css.path }, "it is kept in the list")
            let look = "getComputedStyle(document.querySelector('.marque-document')).outlineStyle"
            pollPage(look, equals: "dotted") { [self] shown in
                check(shown, "the page takes on the stylesheet that was linked")
                let linkedMenu = titles()
                report["stylesheetMenuWithALink"] = linkedMenu
                check(stylesheets(under: place, in: linkedMenu) == ["✓ theme.css"], "the menu lists it under its folder, and checks it: \(linkedMenu)")
                for wanted in ["Link Stylesheet…", "Import Stylesheet…", "Forget Stylesheet", "Delete Stylesheet…"] {
                    check(linkedMenu.contains(wanted), "the stylesheet menu has “\(wanted)”")
                }
                check(stylesheetInUse() == "\(place) · theme.css", "it is the one in use, by its folder: \(stylesheetInUse())")

                // A copy in the library, under its own name. A second one
                // gets a name that is free.
                let imported = controller.importStylesheet(from: css)
                let copy = library.url(named: "theme")
                check(imported?.origin == .library && imported?.name == "theme", "a CSS file can be imported: \(String(describing: imported))")
                check(controller.stylesheet == imported, "and the document is shown in the copy")
                check((try? String(contentsOf: copy, encoding: .utf8)) == (try? String(contentsOf: css, encoding: .utf8)), "which is in the library, with what the file has")
                check(StylesheetChoices.choice(for: file) == .library(name: "theme"), "a stylesheet of the library is remembered by its name")
                check(stylesheetInUse() == "\(library.placeName) · theme.css", "the one in use is the library's: \(stylesheetInUse())")
                let forgetting = NSMenu()
                controller.populateStylesheetMenu(forgetting)
                check(
                    forgetting.items.contains { $0.title == "Forget Stylesheet" && !$0.isEnabled },
                    "a stylesheet of the library is not one to take off a list: Forget is there, and off")
                let second = controller.importStylesheet(from: css)
                check(second?.name == "theme-2", "importing it again makes a second copy and writes over nothing: \(second?.name ?? "none")")

                // Off the list again. The file stays, and what was shown in
                // it goes back to what is next.
                if let linked { controller.chooseStylesheet(linked) }
                controller.forgetStylesheet(nil)
                check(!FileAccess.shared.stylesheets.contains { $0.path == css.path }, "taken off the list, it is gone from it")
                check(FileManager.default.fileExists(atPath: css.path), "and the file is still there")
                pollPage(look, equals: "none") { [self] back in
                    check(back && controller.stylesheet?.origin == .builtIn, "the document is then in the app's stylesheet: nothing else was picked for it or above it")
                    try? FileManager.default.removeItem(at: copy)
                    try? FileManager.default.removeItem(at: library.url(named: "theme-2"))
                    try? FileManager.default.removeItem(at: css.deletingLastPathComponent())
                    controller.chooseStylesheet(before)
                    waitUntil({ self.controller.stylesheet == before }, timeout: 4) { [self] restored in
                        check(restored, "and back in the stylesheet of the site when that is picked again")
                        done()
                    }
                }
            }
        }

        private func looksRight(_ done: @escaping () -> Void) {
            let probe = """
                (() => {
                  const doc = document.querySelector('.marque-document');
                  const image = doc.querySelector('img:not(.ProseMirror-separator)');
                  return {
                    theme: document.getElementById('marque-theme').href,
                    base: document.querySelector('base')?.href ?? null,
                    classes: doc.className,
                    blocks: doc.children.length,
                    bodyFont: getComputedStyle(document.body).fontFamily,
                    background: getComputedStyle(document.documentElement).backgroundColor,
                    imageLoaded: image ? image.complete && image.naturalWidth > 0 : null,
                    links: [...doc.querySelectorAll('a')].map((a) => a.getAttribute('href')),
                  };
                })()
                """
            // A moment for the page to lay out its images and fonts.
            after(0.6) { [self] in
                snapshot("styled.png") { [self] in
                    webView.evaluateJavaScript(probe) { [self] result, error in
                        let page = result as? [String: Any]
                        report["page"] = result ?? String(describing: error)
                        check(page != nil, "the page answered")
                        check(controller.showsLineUnderTitleBar, "the line under the title bar is there, with the page at its top")
                        titleBarFollowsThePage()
                        check(page?["imageLoaded"] as? Bool != false, "the image next to the document loaded")
                        done()
                    }
                }
            }
        }

        /// The title bar has the background of the page, and its words the
        /// color of the page's text.
        private func titleBarFollowsThePage() {
            func parts(_ color: NSColor?) -> [Int] {
                guard let color = color?.usingColorSpace(.sRGB) else { return [] }
                return [color.redComponent, color.greenComponent, color.blueComponent].map { Int(($0 * 255).rounded()) }
            }
            let background = parts(controller.pageColors?.background)
            let text = parts(controller.pageColors?.text)
            report["titleBar"] = "background \(parts(controller.window?.backgroundColor)), text \(parts(controller.titleLabel.textColor)), page \(background) and \(text)"
            check(background.count == 3 && text.count == 3, "the page said what its colors are")
            check(parts(controller.window?.backgroundColor) == background, "the title bar has the background of the page")
            check(parts(controller.titleLabel.textColor) == text, "the title is in the color of the page's text")
            check(background != text, "which are two colors")
            check(controller.window?.titlebarAppearsTransparent == true && controller.window?.titleVisibility == .hidden, "the title bar is the window's own color, with the label for a title")
            check(controller.titleLabel.title == controller.window?.title, "the label says what the window is called: \(controller.titleLabel.title)")
            check(controller.window?.subtitle == "", "and nothing under it: the stylesheet is not named in the title bar")
            staysOutOfTheWayInFullScreen()
        }

        /// In full screen the title bar is out of sight until the pointer is
        /// at the top of the screen. The test does not take over the screen
        /// to see that: it asks the window's delegate what the window is
        /// told, and tells it what the window would.
        private func staysOutOfTheWayInFullScreen() {
            guard let window = controller.window else { return }
            let options = controller.window(window, willUseFullScreenPresentationOptions: [.fullScreen, .autoHideMenuBar, .autoHideDock])
            check(
                options.contains([.fullScreen, .autoHideMenuBar, .autoHideDock, .autoHideToolbar]),
                "in full screen the title bar hides with the menu bar: \(options.rawValue)")

            controller.windowDidEnterFullScreen(Notification(name: NSWindow.didEnterFullScreenNotification, object: window))
            check(controller.hidesTitleBar, "the window knows its title bar is out of sight")
            check(!controller.showsLineUnderTitleBar, "there is no line under a title bar that is not there")
            check(!window.titlebarAppearsTransparent, "and the bar that comes down over the document is not see-through")

            controller.windowWillExitFullScreen(Notification(name: NSWindow.willExitFullScreenNotification, object: window))
            check(
                !controller.hidesTitleBar && controller.showsLineUnderTitleBar && window.titlebarAppearsTransparent
                    && window.titlebarSeparatorStyle == .none,
                "out of full screen the title bar is as it was")
        }

        /// The stylesheets a menu lists under a place: what follows the
        /// heading `[place]`, up to the next heading or line.
        private func stylesheets(under place: String, in titles: [String]) -> [String] {
            guard let heading = titles.firstIndex(of: "[\(place)]") else { return [] }
            return Array(titles[(heading + 1)...].prefix { $0 != "—" && !$0.hasPrefix("[") })
        }

        /// The stylesheet the document is shown in: where it is and its
        /// file. Nothing for the built-in default.
        private func stylesheetInUse() -> String {
            guard let stylesheet = controller.stylesheet else { return "" }
            if stylesheet.origin == .builtIn, stylesheet.isDefault { return "" }
            return "\(StylesheetPlaces.name(of: stylesheet.origin)) · \(stylesheet.fileName)"
        }

        private func leavesAnUntouchedFileAlone(_ done: @escaping () -> Void) {
            controller.commitEditing { [self] in
                check(document.text == original, "an untouched document kept its text")
                check(!document.isDocumentEdited, "an untouched document has nothing to save")
                done()
            }
        }

        private func hasWorkingMenus(_ done: @escaping () -> Void) {
            // In front, the menus say for themselves what is enabled. In
            // the background they have no window to ask, so the test asks
            // the way the menus would: along the chain from the editor up.
            let inFront = controller.window?.isKeyWindow == true && NSApp.isActive
            let chain: [AnyObject?] = [
                controller.window?.firstResponder, controller.window, controller, document, NSApp,
                NSApp.delegate, NSDocumentController.shared,
            ]
            func isEnabled(_ item: NSMenuItem) -> Bool {
                if inFront { return item.isEnabled }
                guard let action = item.action else { return false }
                guard let target = item.target ?? chain.compactMap({ $0 }).first(where: { $0.responds(to: action) })
                else { return false }
                if let validator = target as? NSMenuItemValidation { return validator.validateMenuItem(item) }
                if let validator = target as? NSUserInterfaceValidations { return validator.validateUserInterfaceItem(item) }
                return true
            }

            var titles: [String] = []
            func visit(_ menu: NSMenu) {
                menu.delegate?.menuNeedsUpdate?(menu)
                if inFront { menu.update() }
                for item in menu.items {
                    if let submenu = item.submenu {
                        visit(submenu)
                    } else if !item.isSeparatorItem, isEnabled(item) {
                        titles.append(item.title)
                    }
                }
            }
            if let main = NSApp.mainMenu { visit(main) }
            report["enabledMenuItems"] = titles.count
            for wanted in ["Bold", "Link…", "Styled", "Markdown", "Switch Editor", "Save…", "Find…", "Heading 2"] {
                check(titles.contains(wanted), "the menu item “\(wanted)” is there and enabled")
            }
            editorsHaveTheirKeys()

            // One Open Recent, the system's, after Open….
            let file = NSApp.mainMenu?.item(withTitle: "File")?.submenu
            let fileTitles = file?.items.map { $0.isSeparatorItem ? "—" : $0.title } ?? []
            report["fileMenu"] = fileTitles
            let recents = file?.items.filter { $0.title == "Open Recent" } ?? []
            check(recents.count == 1, "File has one Open Recent: \(fileTitles)")
            check(
                recents.first?.submenu?.items.contains { $0.action == #selector(NSDocumentController.clearRecentDocuments(_:)) } == true,
                "which is the system's, with its Clear Menu")
            if let open = fileTitles.firstIndex(of: "Open…") {
                check(fileTitles.dropFirst(open + 1).first == "Open Recent", "and comes after Open…")
            }
            let allow = NSApp.mainMenu?.item(withTitle: "File")?.submenu?.item(withTitle: "Allow Folder Access…")
            check(allow != nil && allow?.isHidden == false, "Allow Folder Access… is in the File menu")
            check(NSApp.mainMenu?.item(withTitle: "Help")?.submenu?.item(withTitle: "Acknowledgements") != nil, "Help has the acknowledgements")

            // The stylesheet menu is in the menu bar, and only there.
            let stylesheets = NSApp.mainMenu?.item(withTitle: "View")?.submenu?.item(withTitle: "Stylesheet")?.submenu
            check(stylesheets != nil, "View has a Stylesheet menu")
            let toolbar = controller.window?.toolbar?.items.map(\.itemIdentifier.rawValue) ?? []
            report["toolbar"] = toolbar
            check(!toolbar.contains { $0.localizedCaseInsensitiveContains("stylesheet") }, "the toolbar has no stylesheet button")
            done()
        }

        /// ⇧⌘[ is the styled editor and ⇧⌘] the markdown, ⌘/ goes from
        /// the one to the other, and so does ⇧⌘\, the key next to the two.
        ///
        /// The keys are not pressed here: this run may be in the background,
        /// where they would go to another app. The items of the menu are
        /// read, and then copies of them, in a menu of the test's own, are
        /// given key events made as the system makes them, from the key
        /// and the keyboard layout, for AppKit to match as it would. An
        /// event put together by hand does not do: it lacks what AppKit
        /// tells ⇧⌘[ from ⌘[ by.
        private func editorsHaveTheirKeys() {
            final class Catcher: NSObject {
                var caught: [String] = []
                @objc func pressed(_ sender: NSMenuItem) { caught.append(sender.title) }
            }
            func keys(_ item: NSMenuItem) -> String {
                var text = ""
                if item.keyEquivalentModifierMask.contains(.shift) { text += "⇧" }
                if item.keyEquivalentModifierMask.contains(.command) { text += "⌘" }
                return text + item.keyEquivalent
            }
            let view = NSApp.mainMenu?.item(withTitle: "View")?.submenu
            let items = view?.items.filter { !$0.keyEquivalent.isEmpty && ["Styled", "Markdown", "Switch Editor"].contains($0.title) } ?? []
            let found = items.map { "\($0.title) \(keys($0))\($0.isHidden ? " (not shown)" : "")" }
            report["editorKeys"] = found
            check(
                found == ["Styled ⇧⌘[", "Markdown ⇧⌘]", "Switch Editor ⌘/", "Switch Editor ⇧⌘\\ (not shown)"],
                "View has the editors and their keys: \(found)")
            let actions = items.map(\.action)
            check(
                actions == [
                    #selector(DocumentWindowController.showStyledEditor(_:)), #selector(DocumentWindowController.showMarkdownSource(_:)),
                    #selector(DocumentWindowController.toggleEditorMode(_:)), #selector(DocumentWindowController.toggleEditorMode(_:)),
                ],
                "and each does what it says")
            check(items.last?.allowsKeyEquivalentWhenHidden == true, "the key that is not shown works all the same")

            let catcher = Catcher()
            let scratch = NSMenu()
            scratch.autoenablesItems = false
            for item in items {
                let copy = NSMenuItem(title: keys(item), action: #selector(Catcher.pressed(_:)), keyEquivalent: item.keyEquivalent)
                copy.keyEquivalentModifierMask = item.keyEquivalentModifierMask
                copy.target = catcher
                copy.isHidden = item.isHidden
                copy.allowsKeyEquivalentWhenHidden = item.allowsKeyEquivalentWhenHidden
                scratch.addItem(copy)
            }
            // The keys by their place on the keyboard: [ ] \\ and /.
            func press(_ code: CGKeyCode, _ flags: CGEventFlags) -> [String]? {
                guard
                    let made = CGEvent(keyboardEventSource: CGEventSource(stateID: .privateState), virtualKey: code, keyDown: true)
                else { return nil }
                made.flags = flags
                guard let event = NSEvent(cgEvent: made) else { return nil }
                catcher.caught = []
                return scratch.performKeyEquivalent(with: event) ? catcher.caught : []
            }
            guard press(44, [.maskCommand]) != nil else {
                skipped.append("the keys of the editors: no key event could be made to try them with")
                return
            }
            let shifted: CGEventFlags = [.maskCommand, .maskShift]
            for (code, flags, wanted) in [(33, shifted, "⇧⌘["), (30, shifted, "⇧⌘]"), (44, [.maskCommand], "⌘/"), (42, shifted, "⇧⌘\\")] {
                let caught = press(CGKeyCode(code), flags)
                check(caught == [wanted], "pressing \(wanted) is taken by the item with that key: \(caught ?? [])")
            }
            // And the same keys without Shift are left alone: ⌘[ and ⌘]
            // move a list item out and in.
            for (code, name) in [(33, "⌘["), (30, "⌘]"), (42, "⌘\\")] {
                let caught = press(CGKeyCode(code), [.maskCommand])
                check(caught == [], "\(name), without Shift, is none of them: \(caught ?? [])")
            }
        }

        private func followsTheStylesheet(_ done: @escaping () -> Void) {
            guard let css = controller.stylesheet?.fileURL else {
                skipped.append("the stylesheet is a built-in one, so it cannot change on disk")
                return done()
            }
            // A stylesheet that builds on the built-in one and imports a
            // file of its own, which has the rule to look for.
            let extra = css.deletingLastPathComponent().appendingPathComponent("smoke-extra.css")
            let changed = """
                @import url("marque://app/stylesheets/default.css");
                @import "smoke-extra.css";
                """
            let look = "`${getComputedStyle(document.querySelector('.marque-document')).outlineStyle} ${getComputedStyle(document.body).fontFamily.startsWith('-apple-system')}`"
            guard let before = try? String(contentsOf: css, encoding: .utf8),
                (try? ".marque-document { outline: 7px solid rgb(1, 2, 3); }".write(to: extra, atomically: true, encoding: .utf8)) != nil,
                (try? changed.write(to: css, atomically: true, encoding: .utf8)) != nil
            else {
                failures.append("could not change the stylesheet on disk")
                return done()
            }
            pollPage(look, equals: "solid true") { [self] followed in
                check(followed, "a stylesheet saved on disk showed in the open window, with what it imports")
                // A second later, so the date on the file is another one.
                after(1.1) { [self] in
                    // Only the imported file changes now.
                    try? ".marque-document { outline: 7px dashed rgb(1, 2, 3); }".write(to: extra, atomically: true, encoding: .utf8)
                    pollPage(look, equals: "dashed true") { [self] followed in
                        check(followed, "a change in a file the stylesheet imports showed too, with nothing to reload by hand")
                        after(1.1) { [self] in
                            try? before.write(to: css, atomically: true, encoding: .utf8)
                            try? FileManager.default.removeItem(at: extra)
                            pollPage(look, equals: "none false") { [self] restored in
                                check(restored, "and so did the stylesheet as it was before")
                                done()
                            }
                        }
                    }
                }
            }
        }

        private func picksStylesheets(_ done: @escaping () -> Void) {
            guard let fileURL = document.fileURL else { return done() }
            let levels = controller.stylesheetLevels
            report["stylesheets"] = levels.map { level in
                "\(StylesheetPlaces.name(of: level.origin)): \(level.stylesheets.map(\.name))"
            }
            guard
                let builtIn = levels.first(where: { $0.origin == .builtIn })?.defaultStylesheet,
                let site = controller.stylesheet, case .linked = site.origin, let siteFile = site.fileURL,
                let other = levels.first(where: { $0.origin == .library })?.stylesheets.first, let otherFile = other.fileURL
            else {
                skipped.append("picking stylesheets: the document is not in a linked stylesheet, or the library is empty")
                return done()
            }

            let theme = "document.getElementById('marque-theme').href.split('?')[0]"
            let address = { (file: URL) in ResourceSchemeHandler.url(forFile: file).absoluteString }
            func menuTitles() -> (titles: [String], items: [NSMenuItem]) {
                let menu = NSMenu()
                controller.populateStylesheetMenu(menu)
                return (menu.items.map { $0.isSeparatorItem ? "—" : ($0.isSectionHeader ? "[\($0.title)]" : $0.title) }, menu.items)
            }
            let pasteboard = NSPasteboard(name: NSPasteboard.Name("MarqueSmokeTest"))
            let sitePlace = FileAccess.shared.displayPath(siteFile.deletingLastPathComponent())
            let libraryPlace = StylesheetLibrary.shared.placeName
            check(
                stylesheetInUse() == "\(sitePlace) · site.css",
                "the stylesheet in use is the linked one, in its folder: \(stylesheetInUse())")

            // The built-in stylesheet: part of the binary, and not a file.
            controller.chooseStylesheet(builtIn)
            pollPage("`${\(theme)} ${getComputedStyle(document.body).fontFamily.startsWith('-apple-system')}`", equals: "marque://app/stylesheets/default.css true") {
                [self] shown in
                check(shown, "picking the built-in stylesheet showed the document in it")
                check(stylesheetInUse() == "" && controller.stylesheet?.origin == .builtIn, "the built-in default is the one in use")
                check(StylesheetChoices.choice(for: fileURL) == .builtIn(name: "default"), "the pick is kept for the document")
                check(StylesheetChoices.choice(forFolder: folder) == .builtIn(name: "default"), "and for its folder")

                check(builtIn.fileURL == nil, "the built-in stylesheet is not a file")
                let inBundle = FileManager.default.enumerator(at: Bundle.main.bundleURL, includingPropertiesForKeys: nil)?
                    .compactMap { $0 as? URL }
                    .filter { $0.pathExtension == "css" && $0.lastPathComponent != "editor.css" } ?? []
                check(inBundle.isEmpty, "the app holds no stylesheet file that could be edited: \(inBundle.map(\.lastPathComponent))")
                pasteboard.clearContents()
                pasteboard.setString("untouched", forType: .string)
                check(!controller.copyStylesheetPath(to: pasteboard), "there is no path of the built-in stylesheet to copy")
                check(pasteboard.string(forType: .string) == "untouched", "and the pasteboard was left as it was")
                let unavailable = menuTitles().items.filter {
                    ["Open Stylesheet", "Show in Finder", "Copy Full Path", "Forget Stylesheet", "Delete Stylesheet…"].contains($0.title)
                }
                check(unavailable.count == 5 && unavailable.allSatisfy { !$0.isEnabled }, "Open, Show in Finder, Copy Full Path, Forget and Delete are there and off for the built-in stylesheet")

                // One of the library.
                controller.chooseStylesheet(other)
                pollPage(theme, equals: address(otherFile)) { [self] shown in
                    check(shown, "picking a stylesheet of the library showed the document in it")
                    report["anotherStylesheetInUse"] = stylesheetInUse()
                    check(
                        stylesheetInUse() == "\(libraryPlace) · \(otherFile.lastPathComponent)",
                        "the stylesheet in use is the library's, by its file: \(stylesheetInUse())")
                    check(StylesheetChoices.choice(for: fileURL) == .library(name: other.name), "a stylesheet of the library is remembered by its name")

                    let (titles, items) = menuTitles()
                    report["stylesheetMenu"] = titles
                    let checked = items.filter { $0.state == .on }.map(\.title)
                    // Each place is a section, and a stylesheet goes by its file.
                    check(checked == [other.fileName], "the menu checks the stylesheet in use, and only that: \(checked)")
                    check(stylesheets(under: libraryPlace, in: titles).contains(other.fileName), "which is under the library: \(titles)")
                    check(stylesheets(under: sitePlace, in: titles) == ["site.css"], "the linked stylesheet is under its folder: \(titles)")
                    check(
                        stylesheets(under: "Marque", in: titles) == ["default.css", "github.css", "marque.css"],
                        "and the app's own are under Marque, the default first: \(titles)")
                    for wanted in [
                        "Open Stylesheet", "Show in Finder", "Copy Full Path", "New Stylesheet…", "Duplicate Stylesheet…",
                        "Import Stylesheet…", "Link Stylesheet…", "Use “\(other.fileName)” for All Documents",
                    ] {
                        check(items.contains { $0.title == wanted && $0.isEnabled }, "the stylesheet menu has “\(wanted)”, and it is on")
                    }

                    controller.copyStylesheetPath(to: pasteboard)
                    check(pasteboard.string(forType: .string) == otherFile.path, "Copy Full Path copied the path of the stylesheet")
                    pasteboard.releaseGlobally()

                    controller.chooseStylesheet(site)
                    pollPage(theme, equals: address(siteFile)) { [self] shown in
                        check(shown, "picking the stylesheet of the site went back to it")
                        check(StylesheetChoices.choice(for: fileURL) == .file(siteFile.standardizedFileURL), "and that is the pick again")
                        done()
                    }
                }
            }
        }

        private func followsALink(_ done: @escaping () -> Void) {
            // The document is shown in a stylesheet picked by hand, to see
            // the linked document open in it as well.
            let own = controller.stylesheet
            let picked = controller.stylesheetLevels.first { $0.origin == .library }?.stylesheets.first
            if let picked { controller.chooseStylesheet(picked) }
            // A link to a heading of another file, if there is one.
            let click = """
                (() => {
                  const links = [...document.querySelectorAll('.marque-document a')];
                  const href = (a) => a.getAttribute('href') ?? '';
                  const link = links.find((a) => /\\.md#/.test(href(a))) ?? links.find((a) => /\\.md$/.test(href(a)));
                  if (!link) return null;
                  link.click();
                  return href(link);
                })()
                """
            webView.evaluateJavaScript(click) { [self] result, _ in
                guard let href = result as? String else {
                    skipped.append("the document has no link to a markdown file")
                    return done()
                }
                report["link"] = href
                let parts = href.components(separatedBy: "#")
                let wanted = URL(fileURLWithPath: parts[0]).lastPathComponent
                var linked: DocumentWindowController?
                let isOpen = {
                    linked = NSDocumentController.shared.documents.lazy
                        .filter { $0.fileURL?.lastPathComponent == wanted }
                        .compactMap { ($0 as? MarkdownDocument)?.editorWindowController }
                        .first { $0.styledEditorShowsDocument }
                    return linked != nil
                }
                waitUntil(isOpen, timeout: 8) { [self] opened in
                    check(opened, "a click on \(href) opened \(wanted)")
                    report["documents"] = NSDocumentController.shared.documents.map {
                        $0.fileURL?.lastPathComponent ?? $0.displayName ?? "?"
                    }
                    if let picked, let linked {
                        check(
                            linked.stylesheet == picked,
                            "the linked document opened in the stylesheet of the document the link is in: \(linked.stylesheet?.name ?? "none")")
                        if let linkedURL = linked.document.flatMap({ ($0 as? NSDocument)?.fileURL }) {
                            check(StylesheetChoices.choice(for: linkedURL) == nil, "which is not kept as a pick for the linked document")
                            check(StylesheetChoices.choice(forFolder: linkedURL.deletingLastPathComponent()) == nil, "nor for its folder")
                        }
                        report["linkedStylesheet"] = linked.stylesheet?.name ?? "none"
                    } else if picked == nil {
                        skipped.append("the stylesheet of a linked document: the library has no stylesheet to pick")
                    }
                    // And the document goes back to its own.
                    if let own, picked != nil { controller.chooseStylesheet(own) }
                    guard let linked else {
                        controller.window?.makeKeyAndOrderFront(nil)
                        return done()
                    }
                    // Two documents: each is called from the folder they share.
                    let folder = file.deletingLastPathComponent().lastPathComponent
                    let titles = [controller.window?.title ?? "", linked.window?.title ?? ""]
                    report["titlesOfTwoDocuments"] = titles
                    check(titles == ["\(folder)/\(file.lastPathComponent)", "\(folder)/\(parts[0])"], "two documents are called by their paths from the folder they share: \(titles)")
                    let facts = """
                        (() => {
                          const image = document.querySelector('.marque-document img:not(.ProseMirror-separator)');
                          const loaded = image ? image.complete && image.naturalWidth > 0 : null;
                          return `heading ${window.marque.format().headingLevel}, image ${loaded}`;
                        })()
                        """
                    let expected = parts.count > 1 ? "heading 2, image true" : "heading null, image true"
                    pollPage(facts, equals: expected, in: linked.styledEditor.webView, timeout: 5) { [self] arrived in
                        check(arrived, "the linked document went to its heading and loaded its image from the project root")
                        linked.styledEditor.webView.evaluateJavaScript("String(\(facts)) + ' | ' + (document.querySelector('.marque-document img:not(.ProseMirror-separator)')?.src ?? 'no image')") { [self] value, _ in
                            report["linkedDocument"] = "\(value ?? "?") | project root \(linked.styledEditor.resources.projectRoot?.path ?? "none")"
                        }
                        controller.window?.makeKeyAndOrderFront(nil)
                        done()
                    }
                }
            }
        }

        private func followsTheFile(_ done: @escaping () -> Void) {
            let addition = "\n\nA line from another app.\n"
            let changed = original + addition
            // A second later, so the date on the file is another one.
            after(1.1) { [self] in
                guard (try? changed.write(to: file, atomically: true, encoding: .utf8)) != nil else {
                    failures.append("could not change the file on disk")
                    return done()
                }
                waitUntil({ self.document.text == changed }, timeout: 6) { [self] reloaded in
                    check(reloaded, "a file changed by another app was read again")
                    check(!document.isDocumentEdited, "a file that was read again has nothing to save")
                    original = changed
                    let shows = "document.querySelector('.marque-document').textContent.includes('A line from another app.')"
                    pollPage(shows, equals: "true") { [self] shown in
                        check(shown, "the new text of the file showed in the styled editor")
                        done()
                    }
                }
            }
        }

        /// Typing is checked with real keys, which go to whatever is in
        /// front. So the run asks before it comes to the front, and waits.
        /// Text put into the page the way typing puts it there, by the
        /// page's own editing and not by a key: what can be checked of
        /// typing while the Mac is in use, or with nobody at it.
        private func takesTextWithoutTheKeyboard(_ done: @escaping () -> Void) {
            let before = document.text
            let type = """
                (() => {
                  const heading = document.querySelector('.marque-document h2');
                  if (!heading || !heading.firstChild) return null;
                  window.marque.focus();
                  const range = document.createRange();
                  range.setStart(heading.firstChild, 0);
                  range.collapse(true);
                  const selection = window.getSelection();
                  selection.removeAllRanges();
                  selection.addRange(range);
                  const text = heading.textContent;
                  return document.execCommand('insertText', false, 'Mq') ? text : false;
                })()
                """
            webView.evaluateJavaScript(type) { [self] result, _ in
                guard let heading = result as? String else {
                    skipped.append("text without the keyboard: the page did not take it (\(String(describing: result)))")
                    return done()
                }
                waitUntil({ self.document.text.contains("## Mq\(heading)") }, timeout: 5) { [self] typed in
                    check(typed, "text typed into the styled editor changed the markdown")
                    check(document.isDocumentEdited, "and marked the document as changed")
                    let was = before.components(separatedBy: "\n")
                    let now = document.text.components(separatedBy: "\n")
                    let changed = zip(was, now).filter { $0 != $1 }.count + abs(was.count - now.count)
                    report["linesChangedByText"] = changed
                    check(changed == 1, "text in one heading changed one line of the file: \(changed)")

                    // Format > Bold, on the two letters.
                    let select = """
                        (() => {
                          const heading = document.querySelector('.marque-document h2');
                          const range = document.createRange();
                          range.setStart(heading.firstChild, 0);
                          range.setEnd(heading.firstChild, 2);
                          const selection = window.getSelection();
                          selection.removeAllRanges();
                          selection.addRange(range);
                          document.dispatchEvent(new Event('selectionchange'));
                          return true;
                        })()
                        """
                    let bold = NSMenuItem(title: "Bold", action: nil, keyEquivalent: "")
                    bold.identifier = NSUserInterfaceItemIdentifier("bold")
                    webView.evaluateJavaScript(select) { [self] _, _ in
                        after(0.3) { [self] in
                            controller.applyFormat(bold)
                            waitUntil({ self.document.text.contains("## **Mq**\(heading)") }, timeout: 4) { [self] made in
                                check(made, "Format > Bold made the selected text bold")
                                // And take it all back with Edit > Undo, a step
                                // at a time, to where it started.
                                var steps = 0
                                func undo() {
                                    guard document.text != before, steps < 5 else {
                                        check(document.text == before, "undo took the text back out, to the letter (\(steps) steps)")
                                        report["textWithoutTheKeyboard"] = "checked"
                                        return done()
                                    }
                                    steps += 1
                                    let was = document.text
                                    controller.styledEditor.run("undo")
                                    waitUntil({ self.document.text != was }, timeout: 3) { _ in undo() }
                                }
                                undo()
                            }
                        }
                    }
                }
            }
        }

        private func asksForTheKeyboard(_ done: @escaping () -> Void) {
            guard !SmokeTest.isQuiet else {
                report["typing"] = "not asked"
                skipped.append("typing: this run was told not to ask for the keyboard")
                return done()
            }

            let alert = NSAlert()
            alert.messageText = "Test typing in Marque now?"
            alert.informativeText =
                "The test takes the keyboard for a few seconds. Don’t type until a panel opens, then click Allow in it."
            alert.addButton(withTitle: "Start")
            alert.addButton(withTitle: "Skip")
            // The answer is a click. A key that was on its way to another
            // app must not give it.
            alert.buttons.forEach { $0.keyEquivalent = "" }
            // In front of what is on screen, without taking the keyboard.
            DispatchQueue.main.async {
                alert.window.level = .floating
                alert.window.orderFrontRegardless()
            }
            // Nobody there: go on without the typing.
            let giveUp = Timer(timeInterval: 120, repeats: false) { _ in NSApp.abortModal() }
            RunLoop.main.add(giveUp, forMode: .modalPanel)

            let left = deadline.timeIntervalSinceNow
            deadline = .distantFuture
            let answer = alert.runModal()
            giveUp.invalidate()
            deadline = Date().addingTimeInterval(left)

            switch answer {
            case .alertFirstButtonReturn:
                report["typing"] = "started"
                mayType = true
                // An app in front, for as long as the typing takes.
                NSApp.setActivationPolicy(.regular)
                NSApp.activate(ignoringOtherApps: true)
                controller.window?.makeKeyAndOrderFront(nil)
                waitUntil({ self.controller.window?.isKeyWindow == true && NSApp.isActive }, timeout: 4) { _ in done() }
            case .abort:
                report["typing"] = "nobody answered"
                skipped.append("typing: nobody answered the question in two minutes")
                done()
            default:
                report["typing"] = "skipped"
                skipped.append("typing: skipped when asked")
                done()
            }
        }

        /// Allow, clicked by a person: the one step of giving a folder that
        /// no test can take, because the system draws the panel where no
        /// app can reach it. Asked for along with the typing, for a folder
        /// made for this.
        private func clicksAllowInThePanel(_ done: @escaping () -> Void) {
            guard mayType, let window = controller.window else { return done() }
            let wanted = folder.deletingLastPathComponent().appendingPathComponent("panel")
            guard FileManager.default.fileExists(atPath: wanted.path), !FileAccess.shared.canReach(wanted) else { return done() }

            let left = deadline.timeIntervalSinceNow
            deadline = .distantFuture
            var answered = false
            FileAccess.shared.requestFolder(wanted, message: "Marque’s test: click Allow.", for: window) { [self] reached in
                answered = true
                deadline = Date().addingTimeInterval(left)
                if reached {
                    check(FileAccess.shared.folders.contains { $0.path == wanted.standardizedFileURL.path }, "a folder allowed in the panel is kept for the next time")
                    let page = try? String(contentsOf: wanted.appendingPathComponent("page.md"), encoding: .utf8)
                    check(page?.hasPrefix("# Panel") == true, "and what is in it can be read")
                    check(!FileAccess.shared.canReach(wanted.deletingLastPathComponent()), "and nothing beside it")
                    report["allowClicked"] = "checked"
                    // For the second launch, which looks whether it lasted.
                    try? "allowed\n".write(to: out.appendingPathComponent("panel-allowed"), atomically: true, encoding: .utf8)
                } else {
                    report["allowClicked"] = "not clicked"
                    skipped.append("the panel: Allow was not clicked for the folder it opened on")
                }
                done()
            }
            // Nobody there: close it and go on.
            after(90) {
                if !answered { (window.attachedSheet as? NSOpenPanel)?.cancel(nil) }
            }
        }

        /// Back to the background, and the keyboard back to the app that
        /// had it.
        private func givesTheKeyboardBack(_ done: @escaping () -> Void) {
            guard mayType else { return done() }
            mayType = false
            NSApp.hide(nil)
            after(0.4) {
                NSApp.setActivationPolicy(.accessory)
                NSApp.unhideWithoutActivation()
                done()
            }
        }

        private func takesTyping(_ done: @escaping () -> Void) {
            guard mayType else { return done() }
            guard let window = controller.window, window.isKeyWindow, NSApp.isActive else {
                skipped.append("typing: the window did not come to the front, so keys would go elsewhere")
                return done()
            }
            // Put the caret in a heading and type, with real key events.
            let place = """
                (() => {
                  const heading = document.querySelector('.marque-document h2');
                  if (!heading) return null;
                  window.marque.focus();
                  window.marque.scrollToAnchor(heading.id);
                  return heading.textContent;
                })()
                """
            window.makeFirstResponder(webView)
            webView.evaluateJavaScript(place) { [self] result, _ in
                guard let heading = result as? String else {
                    skipped.append("typing: the document has no second-level heading")
                    return done()
                }
                after(0.2) { [self] in
                    key("M", code: 46)
                    key("q", code: 12)
                    waitUntil({ self.document.text.contains("## Mq\(heading)") }, timeout: 5) { [self] typed in
                        check(typed, "typing in the styled editor changed the markdown")
                        check(document.isDocumentEdited, "typing marked the document as changed")
                        let before = original.components(separatedBy: "\n")
                        let now = document.text.components(separatedBy: "\n")
                        let changed = zip(before, now).filter { $0 != $1 }.count + abs(before.count - now.count)
                        report["linesChangedByTyping"] = changed
                        check(changed == 1, "typing in one heading changed one line of the file")

                        // ⌘B is a shortcut of the page and of the Format
                        // menu. It has to make the selection bold once, and
                        // not once for each of the two.
                        let left = String(UnicodeScalar(NSLeftArrowFunctionKey)!)
                        key(left, code: 123, modifiers: [.shift, .numericPad, .function])
                        key(left, code: 123, modifiers: [.shift, .numericPad, .function])
                        key("b", code: 11, modifiers: .command)
                        waitUntil({ self.document.text.contains("## **Mq**\(heading)") }, timeout: 4) { [self] bold in
                            check(bold, "⌘B made the selected text bold")
                            key("b", code: 11, modifiers: .command)
                            waitUntil({ self.document.text.contains("## Mq\(heading)") }, timeout: 4) { [self] plain in
                                check(plain, "⌘B again made it plain")
                                done()
                            }
                        }
                    }
                }
            }
        }

        private func saves(_ done: @escaping () -> Void) {
            // Something to save, also when the typing was skipped.
            webView.evaluateJavaScript("window.marque.command('heading', 3)") { [self] _, _ in
                waitUntil({ self.document.isDocumentEdited }, timeout: 5) { [self] edited in
                    check(edited, "an edit marked the document as changed")
                    document.save(to: file, ofType: MarkdownDocument.typeName, for: .saveOperation) { [self] error in
                        check(error == nil, "the document was saved: \(String(describing: error))")
                        let onDisk = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
                        check(onDisk == document.text, "the file has the text of the document")
                        check(onDisk != original, "the file has the edit")
                        check(!document.isDocumentEdited, "a saved document has nothing to save")
                        report["savedCharacters"] = onDisk.count
                        done()
                    }
                }
            }
        }

        private func switchesWithTheKeyboard(_ done: @escaping () -> Void) {
            let toggle: () -> Void
            if mayType, let window = controller.window, window.isKeyWindow, NSApp.isActive {
                // ⌘/ from the keyboard, with the web view in front of it.
                toggle = { self.key("/", code: 44, modifiers: .command) }
                report["switchedBy"] = "⌘/"
            } else {
                toggle = { self.controller.toggleEditorMode(nil) }
                report["switchedBy"] = "toggleEditorMode"
            }

            toggle()
            waitUntil({ self.controller.mode == .source && !self.controller.sourceEditor.isHidden }, timeout: 5) {
                [self] shown in
                check(shown, "the markdown source came up")
                check(controller.sourceEditor.text == document.text, "the markdown source shows the text of the document")
                check(controller.window?.backgroundColor == NSColor.textBackgroundColor, "over the markdown the title bar is the editor's color")
                check(controller.titleLabel.textColor == NSColor.labelColor, "and its words the system's")
                after(0.4) { [self] in
                    if let view = controller.window?.contentView,
                        let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
                    {
                        view.cacheDisplay(in: view.bounds, to: bitmap)
                        try? bitmap.representation(using: .png, properties: [:])?
                            .write(to: out.appendingPathComponent("source.png"))
                    }
                    toggle()
                    waitUntil({ self.controller.mode == .styled && !self.controller.styledEditor.isHidden }, timeout: 5) {
                        [self] back in
                        check(back, "the styled editor came back")
                        check(!document.isDocumentEdited, "looking at the markdown changed nothing")
                        done()
                    }
                }
            }
        }

        private func finds(_ done: @escaping () -> Void) {
            let editor = controller.styledEditor
            let wanted = "Written in Marque"
            webView.evaluateJavaScript("window.scrollTo(0, 0)") { [self] _, _ in
                editor.performFind(.showFindInterface)
                check(editor.isFindBarVisible, "the find bar came up in the styled editor")
                check(!controller.showsLineUnderTitleBar, "and the line under the title bar made way for the one under the find bar")
                // What is not there first: what a search that fails does to
                // the selection is the web view's affair, and the match
                // that the caret goes on from has to be the last thing found.
                editor.find("no such text anywhere") { [self] found in
                    check(!found, "find did not find text that is not there")
                    editor.findText = wanted
                    editor.find(wanted) { [self] found in
                        check(found, "find found text that is in the document")
                        pollPage("`${getSelection()}|${window.scrollY > 0}`", equals: "\(wanted)|true", timeout: 4) {
                            [self] selected in
                            check(selected, "find selected the text and scrolled to it")
                            if ProcessInfo.processInfo.environment["MARQUE_SMOKE_KEEP_FIND"] != nil { return done() }
                            editor.hideFindBar()
                            // The caret goes on from the match.
                            pollPage("window.marque.format().hasSelection", equals: "true", timeout: 4) {
                                [self] adopted in
                                check(adopted, "the editor took over the match as its selection")
                                check(!editor.isFindBarVisible, "the find bar went away")
                                check(controller.showsLineUnderTitleBar, "and the line under the title bar is back")
                                done()
                            }
                        }
                    }
                }
            }
        }

        private func formatsTheMarkdown(_ done: @escaping () -> Void) {
            let source = controller.sourceEditor
            func apply(_ command: String) {
                let item = NSMenuItem(title: command, action: nil, keyEquivalent: "")
                item.identifier = NSUserInterfaceItemIdentifier(command)
                controller.applyFormat(item)
            }
            func select(_ text: String) -> Bool {
                let range = (source.text as NSString).range(of: text)
                guard range.location != NSNotFound else { return false }
                source.textView.setSelectedRange(range)
                return true
            }

            controller.setMode(.source)
            waitUntil({ self.controller.mode == .source && !source.isHidden }, timeout: 5) { [self] shown in
                check(shown, "the markdown source came up again")
                let saved = document.text
                guard select("small project") else {
                    skipped.append("formatting the markdown: the text to format is not in the document")
                    controller.setMode(.styled)
                    return done()
                }

                // The spell checker asks before it marks a word.
                let text = source.text as NSString
                let path = text.range(of: "notes/layout.md")
                let prose = text.range(of: "small project")
                if path.location != NSNotFound {
                    check(
                        source.textView(source.textView, shouldSetSpellingState: 1, range: path) == 0,
                        "the path of a link is not marked as misspelled")
                }
                check(
                    source.textView(source.textView, shouldSetSpellingState: 1, range: prose) == 1,
                    "a misspelling in a sentence still is")

                apply("bold")
                check(document.text.contains("a **small project** with"), "Bold put its marks around the selection")
                check(document.isDocumentEdited, "formatting the markdown marked the document as changed")
                apply("bold")
                check(document.text == saved, "Bold again took its marks away")
                check(!document.isDocumentEdited, "a change that was taken back leaves nothing to save")

                apply("heading:2")
                check(document.text.contains("\n## This folder is a small project"), "Heading 2 made the line a heading")
                apply("heading:0")
                check(document.text == saved, "Body made it a paragraph again: \(difference(document.text, saved))")

                apply("bulletList")
                check(document.text.contains("\n- This folder is a small project"), "Bulleted List made the line an item")
                apply("taskList")
                check(document.text.contains("\n- [ ] This folder is a small project"), "Task List made the item a task")
                apply("taskList")
                check(document.text == saved, "Task List again made it a paragraph: \(difference(document.text, saved))")

                controller.setMode(.styled)
                waitUntil({ self.controller.mode == .styled && self.controller.styledEditorShowsDocument }, timeout: 8) {
                    [self] back in
                    check(back, "the styled editor showed the document after the markdown was edited")
                    check(!document.isDocumentEdited, "and the document still has nothing to save")
                    done()
                }
            }
        }

        /// Help > Acknowledgements: what Marque is built on, each package
        /// with a link to its terms, as a document to read and not to
        /// change, in the `marque` stylesheet of the app. No link is
        /// followed here: that would open another app on the screen.
        private func showsTheAcknowledgements(_ done: @escaping () -> Void) {
            let help = NSApp.helpMenu?.items.map(\.title) ?? []
            check(help.contains("Acknowledgements"), "Help has the acknowledgements: \(help)")
            check(!help.contains { $0.contains("Guide") }, "and no guide")

            let app = NSApp.delegate as? AppDelegate
            app?.showAcknowledgements(nil)
            var notices: MarkdownDocument?
            let started = Date()
            let isShown = {
                notices = NSDocumentController.shared.documents.lazy
                    .compactMap { $0 as? MarkdownDocument }
                    .first { $0.isReadOnly && $0.text.hasPrefix("# Acknowledgements") }
                return notices?.editorWindowController?.styledEditorShowsDocument == true
            }
            waitUntil(isShown, timeout: 20) { [self] shown in
                check(shown, "Help > Acknowledgements showed the licenses")
                guard let notices, let reader = notices.editorWindowController else {
                    failures.append("the acknowledgements have no window")
                    return done()
                }
                let seconds = (Date().timeIntervalSince(started) * 10).rounded() / 10
                let links = notices.text.components(separatedBy: "\n").compactMap { line -> String? in
                    guard line.hasPrefix("- ["), line.hasSuffix(")"), let open = line.range(of: "](") else { return nil }
                    return String(line[open.upperBound..<line.index(before: line.endIndex)])
                }
                report["acknowledgements"] = "\(links.count) packages, shown in \(seconds) s"
                check(links.count > 150, "every package the editor is built on: \(links.count)")
                // The terms of each are a file of the app, which its link
                // leads to from where the list is.
                let resolver = FileAccess.shared.linkResolver(forDocumentAt: notices.sourceURL)
                let terms = links.compactMap { link -> URL? in
                    if case .file(let url) = resolver.resolve(link) { return url }
                    return nil
                }
                check(terms.count == links.count, "each with a link to its terms: \(terms.count) of \(links.count)")
                check(
                    terms.allSatisfy { $0.path.contains(".app/Contents/Resources/Licenses/") },
                    "which are files of the app")
                let first = terms.first.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
                check(first.contains("Permission is hereby granted"), "with the terms in them")
                check(
                    terms.first.map { NSWorkspace.shared.urlForApplication(toOpen: $0) != nil } == true,
                    "and there is an app to open one in")
                check(
                    notices.fileURL == nil && notices.displayName == "Acknowledgements",
                    "under their own name: \(notices.displayName ?? "none")")
                check(reader.window?.title == "Acknowledgements", "which the window has: \(reader.window?.title ?? "none")")
                check(
                    reader.stylesheet?.origin == .builtIn && reader.stylesheet?.name == "marque",
                    "in the marque stylesheet of the app: \(reader.stylesheet?.name ?? "none")")
                app?.showAcknowledgements(nil)
                let readers = NSDocumentController.shared.documents.filter { ($0 as? MarkdownDocument)?.isReadOnly == true }
                check(readers.count == 1, "asked for again, they are the document that is open: \(readers.count)")

                // To read, and not to change.
                check(reader.isReadOnly, "the window knows the document is to read")
                check(
                    !reader.sourceEditor.textView.isEditable && reader.sourceEditor.textView.isSelectable,
                    "its markdown takes no typing, and can be selected")
                let save = NSMenuItem(title: "Save…", action: #selector(NSDocument.save(_:)), keyEquivalent: "")
                check(!notices.validateUserInterfaceItem(save), "there is nothing to save")
                let format = NSApp.mainMenu?.items.first { $0.title == "Format" }?.submenu?.items
                    .first { $0.action == #selector(DocumentWindowController.applyFormat(_:)) }
                check(format.map { !reader.validateMenuItem($0) } == true, "and nothing in Format for it")
                notices.editorDidChangeText("changed")
                check(notices.text.hasPrefix("# Acknowledgements"), "the document takes no other text")

                // The page, a moment after it was shown: a document that
                // was asked for twice once ended up empty.
                after(1) { [self] in
                    let look = """
                        const element = document.querySelector('.marque-document')
                        const links = element.querySelectorAll('li a').length
                        const command = window.marque.command('horizontalRule')
                        return {
                          links, command,
                          editable: element.getAttribute('contenteditable'),
                          rules: element.querySelectorAll('hr').length,
                        }
                        """
                    reader.styledEditor.evaluate(look) { [self] result in
                        let values = result as? [String: Any]
                        let shown = (values?["links"] as? NSNumber)?.intValue ?? 0
                        check(shown == links.count, "the page shows them, and still does a moment later: \(shown) links")
                        check(values?["editable"] as? String == "false", "the page takes no typing: \(values?["editable"] ?? "nothing")")
                        check((values?["command"] as? NSNumber)?.boolValue == false, "and no command")
                        check((values?["rules"] as? NSNumber)?.intValue == 0, "which left it as it was")
                        check(!notices.isDocumentEdited, "and the document has nothing to save")

                        // Two documents asked for one after the other,
                        // while the stylesheet of the first is on its
                        // way: the second is the one to show.
                        let twice = """
                            const href = document.getElementById('marque-theme').getAttribute('href')
                            const other = href + (href.includes('?') ? '&' : '?') + 'again=1'
                            const first = window.marque.load('', { themeHref: other })
                            const second = window.marque.load('# Second\\n', { themeHref: other })
                            await Promise.all([first, second])
                            return document.querySelector('.marque-document').textContent.trim()
                            """
                        reader.styledEditor.evaluate(twice) { [self] result in
                            check(
                                result as? String == "Second",
                                "of two documents asked for at once, the last is shown: \(result ?? "nothing")")
                            notices.close()
                            controller.window?.makeKeyAndOrderFront(nil)
                            done()
                        }
                    }
                }
            }
        }

        /// Write the file the way another app would, a second after the last
        /// time, so the date on it is another one.
        private func changeOnDisk(adding line: String, then body: @escaping (_ written: String?) -> Void) {
            after(1.1) { [self] in
                let current = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
                let changed = current + "\n" + line + "\n"
                let written = (try? changed.write(to: file, atomically: true, encoding: .utf8)) != nil
                body(written ? changed : nil)
            }
        }

        private func followsTheFileAfterASave(_ done: @escaping () -> Void) {
            // By now the document was edited and saved from here.
            check(!document.isDocumentEdited, "the document has nothing to save before the file changes")
            changeOnDisk(adding: "Again, after a save.") { [self] written in
                guard let written else { failures.append("could not change the file on disk"); return done() }
                let started = Date()
                waitUntil({ self.document.text == written }, timeout: 6) { [self] reloaded in
                    check(reloaded, "after a save from here, a change from another app was still read")
                    report["secondsToReload"] = (Date().timeIntervalSince(started) * 10).rounded() / 10
                    let shows = "document.querySelector('.marque-document').textContent.includes('Again, after a save.')"
                    pollPage(shows, equals: "true") { [self] shown in
                        check(shown, "and showed in the styled editor")
                        check(!document.isDocumentEdited, "and left nothing to save")
                        done()
                    }
                }
            }
        }

        private func followsTheFileInMarkdown(_ done: @escaping () -> Void) {
            controller.setMode(.source)
            waitUntil({ self.controller.mode == .source && !self.controller.sourceEditor.isHidden }, timeout: 5) {
                [self] _ in
                changeOnDisk(adding: "And in the markdown.") { [self] written in
                    guard let written else { failures.append("could not change the file on disk"); return done() }
                    waitUntil({ self.controller.sourceEditor.text == written }, timeout: 6) { [self] reloaded in
                        check(reloaded, "a change from another app showed in the markdown editor")
                        check(document.text == written && !document.isDocumentEdited, "and the document has it, with nothing to save")
                        done()
                    }
                }
            }
        }

        private func keepsUnsavedChanges(_ done: @escaping () -> Void) {
            // Still in the markdown editor. Type something and do not save.
            let source = controller.sourceEditor
            source.textView.setSelectedRange(NSRange(location: (source.text as NSString).length, length: 0))
            source.insert("Mine, not saved.")
            check(document.isDocumentEdited, "typing in the markdown marked the document as changed")
            let mine = document.text
            changeOnDisk(adding: "Theirs.") { [self] written in
                guard written != nil else { failures.append("could not change the file on disk"); return done() }
                // Long enough for a reload to have happened, if one would.
                after(2.5) { [self] in
                    check(document.text == mine, "a change from another app did not replace unsaved changes")
                    check(source.text == mine, "nor what is in the editor")
                    check(document.isDocumentEdited, "and the unsaved changes are still there to save")
                    // Give them up, as File > Revert To Saved does.
                    do {
                        try document.revert(toContentsOf: file, ofType: MarkdownDocument.typeName)
                    } catch {
                        failures.append("could not revert: \(error)")
                    }
                    check(document.text.hasSuffix("Theirs.\n") && !document.isDocumentEdited, "reverting took the file as it is on disk")
                    controller.setMode(.styled)
                    waitUntil({ self.controller.mode == .styled && self.controller.styledEditorShowsDocument }, timeout: 8) {
                        [self] back in
                        check(back, "the styled editor showed the reverted document")
                        done()
                    }
                }
            }
        }

        private func followsTheFileWhileHidden(_ done: @escaping () -> Void) {
            // In the background, out of sight: the way it is while another
            // app writes the file.
            NSApp.hide(nil)
            after(1.5) { [self] in
                report["hidden"] = NSApp.isHidden
                changeOnDisk(adding: "While hidden.") { [self] written in
                    guard let written else { failures.append("could not change the file on disk"); return done() }
                    let started = Date()
                    waitUntil({ self.document.text == written }, timeout: 20) { [self] reloaded in
                        check(reloaded, "a change from another app was read while Marque was hidden")
                        report["secondsToReloadWhileHidden"] = (Date().timeIntervalSince(started) * 10).rounded() / 10
                        NSApp.unhideWithoutActivation()
                        done()
                    }
                }
            }
        }

        private func opensOnlyMarkdown(_ done: @escaping () -> Void) {
            let folder = file.deletingLastPathComponent()
            let swift = folder.appendingPathComponent("build.swift")
            try? "print(1)\n".write(to: swift, atomically: true, encoding: .utf8)
            let before = NSDocumentController.shared.documents.count
            let controller = NSDocumentController.shared
            check((try? controller.typeForContents(of: swift)) == nil, "a file that is not markdown is refused")
            check((try? controller.typeForContents(of: file)) == MarkdownDocument.typeName, "a markdown file is not")
            check(MarkdownDocument.readableTypes == [MarkdownDocument.typeName], "the Open panel offers markdown only")
            let declared = (Bundle.main.infoDictionary?["CFBundleDocumentTypes"] as? [[String: Any]] ?? [])
                .flatMap { $0["LSItemContentTypes"] as? [String] ?? [] }
            check(declared == [MarkdownDocument.typeName], "the app says it opens markdown and nothing else: \(declared)")
            check(NSDocumentController.shared.documents.count == before, "and nothing was opened")
            try? FileManager.default.removeItem(at: swift)
            done()
        }

        private func answersScripts(_ done: @escaping () -> Void) {
            // What `markdown of document 1` and `editor of document 1` reach.
            check(document.value(forKey: "scriptMarkdown") as? String == document.text, "a script can read the markdown of a document")
            check(document.value(forKey: "scriptEditor") as? String == "styled", "and which editor its window shows")
            check((document.value(forKey: "scriptStylesheet") as? String)?.hasSuffix("/styles/site.css") == true, "and its stylesheet: \(document.value(forKey: "scriptStylesheet") ?? "none")")
            check(document.objectSpecifier.key == "orderedDocuments", "a script can name the document")

            document.setValue("markdown", forKey: "scriptEditor")
            waitUntil({ self.controller.mode == .source }, timeout: 5) { [self] switched in
                check(switched, "a script can switch a window to markdown")
                document.setValue("styled", forKey: "scriptEditor")
                waitUntil({ self.controller.mode == .styled && self.controller.styledEditorShowsDocument }, timeout: 8) {
                    [self] back in
                    check(back, "and back to styled")
                    check(!document.isDocumentEdited, "which changes nothing in the document")
                    done()
                }
            }
        }

        private func takesAPicture(_ done: @escaping () -> Void) {
            func code(_ text: String) -> FourCharCode {
                text.utf8.reduce(0) { ($0 << 8) | FourCharCode($1) }
            }
            // The command as the dictionary of the app declares it.
            guard
                let description = NSScriptSuiteRegistry.shared().commandDescription(
                    withAppleEventClass: code("Marq"), andAppleEventCode: code("Shot"))
            else {
                failures.append("the app has a screenshot command for scripts")
                return done()
            }
            check(description.commandClassName == "MarqueScreenshotCommand", "the screenshot command runs the screenshot")

            let picture = out.appendingPathComponent("page.png")
            let visible = controller.styledEditor.webView.bounds.height
            let command = description.createCommandInstance()
            command.directParameter = file
            command.arguments = ["to": picture, "width": 700, "appearance": "light"]
            command.execute()
            waitUntil({ FileManager.default.fileExists(atPath: picture.path) }, timeout: 25) { [self] written in
                check(written, "a picture of the document was written")
                guard let data = try? Data(contentsOf: picture), let bitmap = NSBitmapImageRep(data: data) else {
                    failures.append("the picture is a PNG")
                    return done()
                }
                let scale = Double(bitmap.pixelsWide) / 700
                let height = Double(bitmap.pixelsHigh) / scale
                report["picture"] = "\(bitmap.pixelsWide) × \(bitmap.pixelsHigh) pixels, \(Int(height)) points tall, window shows \(Int(visible))"
                check(scale == 1 || scale == 2, "the picture is as wide as was asked: \(bitmap.pixelsWide) pixels for 700 points")
                check(height > 1200 && height > Double(visible), "the picture is of the whole document and not of a window: \(Int(height)) points")
                check(controller.window?.isVisible == true && !controller.styledEditor.isHidden, "and the window of the document was left alone")

                // A file that is not markdown is refused, with words.
                let refused = description.createCommandInstance()
                refused.directParameter = picture
                refused.arguments = ["to": out.appendingPathComponent("no.png")]
                refused.execute()
                after(1) { [self] in
                    check(!FileManager.default.fileExists(atPath: out.appendingPathComponent("no.png").path), "a picture of a file that is not markdown is not made")
                    done()
                }
            }
        }

        /// A script asks from outside, and names places Marque
        /// was never given: a picture still comes back, and a document that
        /// cannot be read is refused with words that say what to do.
        private func takesAPictureWithoutTheFolder(_ done: @escaping () -> Void) {
            // A folder next to the project, which the script made and
            // nobody gave to Marque.
            let elsewhere = folder.deletingLastPathComponent().appendingPathComponent("elsewhere")
            guard !FileAccess.shared.canReach(elsewhere) else {
                skipped.append("a picture outside the folder: the folder next to the project can be read")
                return done()
            }
            let wanted = elsewhere.appendingPathComponent("picture.png")
            var request = Screenshotter.Request(document: file, output: wanted)
            request.width = 500
            Screenshotter.capture(request) { [self] result in
                switch result {
                case .success(let shot):
                    check(shot.output != wanted, "a picture that cannot be written where it was asked goes somewhere else")
                    check(shot.output.path.hasPrefix(FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path)
                        || shot.output.path.hasPrefix(FileManager.default.temporaryDirectory.path),
                        "into Marque's own temporary folder: \(shot.output.path)")
                    check(FileManager.default.fileExists(atPath: shot.output.path), "and the script is told where it is")
                    report["pictureOutsideTheFolder"] = shot.output.path.replacingOccurrences(of: NSHomeDirectory(), with: "<container>")
                    try? FileManager.default.removeItem(at: shot.output)
                case .failure(let error):
                    failures.append("a picture asked for outside the folder was made: \(error.localizedDescription)")
                }

                let unread = Screenshotter.Request(document: elsewhere.appendingPathComponent("page.md"), output: out.appendingPathComponent("never.png"))
                Screenshotter.capture(unread) { [self] result in
                    if case .failure(let error) = result {
                        report["pictureOfAnUnreadableDocument"] = error.localizedDescription
                        check(error.localizedDescription.contains("not allowed to read"), "a document Marque was not given is refused, and the script is told why")
                        check(error.localizedDescription.contains("open -a Marque"), "and how to give it")
                    } else {
                        failures.append("a document Marque was not given cannot be pictured")
                    }
                    check(!FileManager.default.fileExists(atPath: out.appendingPathComponent("never.png").path), "no picture is made of it")
                    done()
                }
            }
        }

        private func createsAStylesheet(_ done: @escaping () -> Void) {
            // New Stylesheet…: a name, and where it goes. In iCloud Drive
            // that is the library, which is the test's own here. On this
            // Mac it is wherever a panel says.
            let library = StylesheetLibrary.shared
            let sheet = controller.makeNewStylesheetSheet()
            check(sheet.alert.informativeText.isEmpty, "the sheet explains nothing")
            guard let inUse = controller.stylesheet, inUse.origin != .builtIn,
                let builtIn = controller.stylesheetLevels.last?.defaultStylesheet, builtIn.origin == .builtIn,
                let taken = library.isTaken("draft") ? "draft" : nil,
                let window = controller.window
            else {
                skipped.append("creating stylesheets: the document is in the app's stylesheet, or the library has no draft.css")
                return done()
            }

            // The name starts as one that is free.
            check(sheet.nameField.stringValue == "untitled.css", "the name starts as untitled.css: \(sheet.nameField.stringValue)")
            check(!sheet.isNameTaken && sheet.canCreate && sheet.noticeText.isEmpty, "a name that is free needs no words")
            // One that is taken cannot be created, and the sheet says so,
            // and nothing else.
            sheet.name = taken
            check(sheet.isNameTaken && !sheet.canCreate, "a name that is taken cannot be created")
            check(sheet.noticeText == "“\(taken).css” is already taken.", "and the sheet says that it is taken: \(sheet.noticeText)")
            sheet.name = "untitled"

            check(
                sheet.places.itemTitles == ["iCloud Drive", "On This Mac…"] && sheet.places.indexOfSelectedItem == 0,
                "the sheet asks where, and starts with iCloud Drive: \(sheet.places.itemTitles)")

            // On screen, with the caret in the name.
            var picked: NewStylesheetSheet.Destination?
            var answered = false
            sheet.begin(for: window) { destination in
                picked = destination
                answered = true
            }
            after(0.8) { [self] in
                sheet.alert.window.makeFirstResponder(sheet.nameField)
                guard let editor = sheet.nameField.currentEditor() as? NSTextView else {
                    failures.append("the name can be edited")
                    window.endSheet(sheet.alert.window)
                    return done()
                }
                check(editor.selectedRange == NSRange(location: 0, length: 8), "“untitled” is selected, and “.css” is not: \(editor.selectedRange) of “\(editor.string)”")
                if let view = sheet.alert.window.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                    view.cacheDisplay(in: view.bounds, to: bitmap)
                    try? bitmap.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("new-stylesheet.png"))
                }

                // Typing replaces the name and leaves the ending.
                editor.insertText("Zine Draft", replacementRange: editor.selectedRange)
                check(sheet.nameField.stringValue == "Zine Draft.css", "typing replaced the name and kept the ending: \(sheet.nameField.stringValue)")
                check(sheet.name == "Zine-Draft" && sheet.canCreate, "a name becomes a file name: \(sheet.name)")
                check(sheet.noticeText.isEmpty, "a name that is free needs no words")

                // The ending cannot be typed in, selected or deleted.
                let whole = NSRange(location: 0, length: (editor.string as NSString).length)
                editor.insertText("x", replacementRange: NSRange(location: whole.length - 2, length: 2))
                editor.setSelectedRange(whole)
                check(editor.selectedRange == NSRange(location: 0, length: 10), "the selection stops before the ending: \(editor.selectedRange)")
                editor.setSelectedRange(NSRange(location: whole.length, length: 0))
                editor.deleteBackward(nil)
                check(sheet.nameField.stringValue == "Zine Draf.css", "deleting at the end deletes from the name: \(sheet.nameField.stringValue)")
                editor.insertText("t", replacementRange: editor.selectedRange)
                check(sheet.nameField.stringValue == "Zine Draft.css", "and the ending is still there")
                let name = sheet.name
                // "On This Mac…" goes straight on to the panel that asks
                // where: the sheet ends, and says what was typed so far.
                sheet.places.selectItem(at: 1)
                sheet.placeChanged(nil)

                // New Stylesheet…: a copy of the app's own default, whatever
                // stylesheet is in use, and shown right away.
                let appDefault = BuiltInStylesheets.css(named: "default")
                let destination = library.url(named: name)
                check(StylesheetFiles.css(of: inUse) != appDefault, "the stylesheet in use is not the app's")
                let created = controller.createStylesheet(named: name, css: appDefault)
                check(created?.origin == .library && created?.fileURL?.path == destination.standardizedFileURL.path, "the stylesheet was created in the library: \(String(describing: created))")
                check(controller.stylesheet == created, "and the document is shown in it")
                let fresh = try? String(contentsOf: destination, encoding: .utf8)
                check(fresh == appDefault && fresh?.isEmpty == false, "a new stylesheet starts as a copy of the app's default")
                check((try? library.create(named: name, css: "x")) == nil, "a stylesheet is never written over")

                // With more than one stylesheet in a place, each place is
                // a section of the menu.
                let menu = NSMenu()
                controller.populateStylesheetMenu(menu)
                let titles = menu.items.map { $0.isSeparatorItem ? "—" : ($0.isSectionHeader ? "[\($0.title)]" : $0.title) }
                report["stylesheetMenuWithSections"] = titles
                check(titles.contains("[\(library.placeName)]") && titles.contains("[Marque]"), "the places are sections of the menu, called by where they are: \(titles)")
                check(menu.items.filter { $0.state == .on }.map(\.title) == ["\(name).css"], "and the stylesheets are called by their files")

                // Duplicate Stylesheet…: a copy of the one in use, in the
                // library, under its name with -copy.
                controller.chooseStylesheet(inUse)
                let duplicate = controller.makeDuplicateStylesheetSheet()
                check(duplicate.alert.messageText == "Duplicate Stylesheet", "the sheet of Duplicate says so")
                check(duplicate.nameField.stringValue == "\(inUse.name)-copy.css", "a duplicate has the name of the stylesheet in use with -copy: \(duplicate.nameField.stringValue)")
                check(duplicate.canCreate && duplicate.noticeText.isEmpty, "which is free")
                let fork = library.url(named: duplicate.name)
                let forked = controller.createStylesheet(named: duplicate.name, css: StylesheetFiles.css(of: inUse))
                let copy = try? String(contentsOf: fork, encoding: .utf8)
                check(forked?.origin == .library && copy == StylesheetFiles.css(of: inUse) && copy != appDefault, "a duplicate is a copy of the stylesheet in use, in the library")

                // A duplicate of the app's own.
                controller.chooseStylesheet(builtIn)
                let ofBuiltIn = controller.makeDuplicateStylesheetSheet()
                check(ofBuiltIn.nameField.stringValue == "default-copy.css", "a duplicate of the app's stylesheet starts as default-copy.css: \(ofBuiltIn.nameField.stringValue)")
                let again = controller.makeNewStylesheetSheet()
                again.name = name
                check(again.noticeText == "“\(name).css” is already taken." && !again.canCreate, "the name of the new one is taken now")

                // On this Mac: a file where the panel says, kept in the list
                // as a linked one.
                let spot = FileManager.default.temporaryDirectory
                    .appendingPathComponent("marque-smoke-\(UUID().uuidString)", isDirectory: true).standardizedFileURL
                try? FileManager.default.createDirectory(at: spot, withIntermediateDirectories: true)
                let placed = spot.appendingPathComponent("placed.css")
                func isListed() -> Bool { FileAccess.shared.stylesheets.contains { $0.path == placed.path } }
                func menuItems() -> [NSMenuItem] {
                    let menu = NSMenu()
                    controller.populateStylesheetMenu(menu)
                    return menu.items
                }
                let onThisMac = controller.createStylesheet(at: placed, css: appDefault)
                var isLinked = false
                if case .linked = onThisMac?.origin { isLinked = true }
                check(isLinked && onThisMac?.fileURL?.path == placed.path, "a stylesheet made on this Mac is a linked one, where it was put: \(String(describing: onThisMac))")
                check(controller.stylesheet == onThisMac && isListed(), "the document is shown in it, and it is kept in the list")
                check((try? String(contentsOf: placed, encoding: .utf8)) == appDefault, "and it starts as what it was made from")
                let forLinked = menuItems()
                check(
                    forLinked.contains { $0.title == "Forget Stylesheet" && $0.isEnabled }
                        && forLinked.contains { $0.title == "Delete Stylesheet…" && $0.isEnabled },
                    "a linked stylesheet can be forgotten and can be deleted")
                // The panel has asked before a file that is there is written over.
                let rewritten = controller.createStylesheet(at: placed, css: "body { color: red; }\n")
                check(
                    rewritten == onThisMac && (try? String(contentsOf: placed, encoding: .utf8)) == "body { color: red; }\n",
                    "a file the panel asked about is written over")

                // Forget Stylesheet: off the list, and the file stays.
                controller.forgetStylesheet(nil)
                check(!isListed() && FileManager.default.fileExists(atPath: placed.path), "forgetting a stylesheet takes it off the list and leaves its file")
                check(controller.stylesheet != onThisMac, "and the document is no longer shown in it")

                // One of the library cannot be forgotten, only deleted.
                if let created { controller.chooseStylesheet(created) }
                let forLibrary = menuItems()
                check(
                    forLibrary.contains { $0.title == "Forget Stylesheet" && !$0.isEnabled }
                        && forLibrary.contains { $0.title == "Delete Stylesheet…" && $0.isEnabled },
                    "a stylesheet of the library can be deleted, and not forgotten: Forget is there, and off")

                // Delete Stylesheet…: asks first, and then the file goes to
                // the Trash.
                if let again = controller.useLinkedStylesheet(placed) {
                    let alert = controller.makeDeleteStylesheetAlert(for: again)
                    check(
                        alert.messageText == "Delete “placed.css”?" && alert.informativeText == "It will be moved to the Trash.",
                        "Delete asks first, by the name of the file: \(alert.messageText) \(alert.informativeText)")
                    check(
                        alert.buttons.map(\.title) == ["Delete", "Cancel"] && alert.buttons.first?.keyEquivalent == ""
                            && alert.buttons.first?.hasDestructiveAction == true,
                        "and Return does not delete")

                    do {
                        let trashed = controller.delete(again)
                        check(trashed != nil && !FileManager.default.fileExists(atPath: placed.path), "deleting a linked stylesheet takes its file out of its folder")
                        check(trashed?.path.contains("/.Trash/") == true, "and puts it in the Trash: \(trashed?.path ?? "nowhere")")
                        check(!isListed() && controller.stylesheet != again, "it is off the list, and the document is no longer shown in it")

                        let doomed = controller.createStylesheet(named: "marque-smoke-doomed", css: "body {}\n")
                        let gone = doomed.flatMap { controller.delete($0) }
                        check(gone != nil && !library.isTaken("marque-smoke-doomed"), "deleting a stylesheet of the library takes it out of the library")
                        check(controller.stylesheet != doomed, "and the document is no longer shown in it")

                        // Nothing of the test stays in the Trash.
                        let left = [trashed, gone].compactMap { $0 }.filter { (try? FileManager.default.removeItem(at: $0)) == nil }
                        report["leftInTheTrash"] = left.map(\.lastPathComponent)
                    }

                    // A linked stylesheet in a folder of the user's, outside
                    // what is the app's own: the script hands one over, as
                    // the panel of Link Stylesheet… would.
                    let outside = folder.deletingLastPathComponent().appendingPathComponent("elsewhere/doomed.css").standardizedFileURL
                    if FileManager.default.fileExists(atPath: outside.path),
                        let handed = controller.useLinkedStylesheet(outside)
                    {
                        do {
                            let trashed = try controller.trash(handed)
                            let emptied = (try? FileManager.default.removeItem(at: trashed)) != nil
                            report["deletedOutsideTheContainer"] = "moved to \(FileAccess.shared.displayPath(trashed)); taken out of the Trash again: \(emptied)"
                            check(!FileManager.default.fileExists(atPath: outside.path), "a linked stylesheet in a folder of the user's can be deleted")
                        } catch {
                            failures.append("a linked stylesheet in a folder of the user's can be deleted: \(error.localizedDescription)")
                            controller.forgetStylesheet(nil)
                        }
                    } else {
                        skipped.append("deleting a stylesheet in a folder of the user's: the script did not hand one over")
                    }
                } else {
                    failures.append("a stylesheet that was forgotten can be linked again")
                }
                try? FileManager.default.removeItem(at: spot)

                try? FileManager.default.removeItem(at: destination)
                try? FileManager.default.removeItem(at: fork)
                controller.chooseStylesheet(inUse)
                waitUntil({ self.controller.stylesheet == inUse && answered }, timeout: 4) { [self] back in
                    check(back, "with the new ones gone the document is back in the stylesheet it was in")
                    check(picked == .onThisMac(name: name), "picking On This Mac… ended the sheet with the name typed so far: \(String(describing: picked))")
                    done()
                }
            }
        }

        // MARK: - Helpers

        private func check(_ condition: Bool, _ what: String) {
            if !condition { failures.append(what) }
        }

        private func after(_ seconds: TimeInterval, _ body: @escaping () -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: body)
        }

        private func waitUntil(
            _ condition: @escaping () -> Bool, timeout: TimeInterval = 15, _ body: @escaping (Bool) -> Void
        ) {
            let deadline = Date().addingTimeInterval(timeout)
            func poll() {
                if condition() { return body(true) }
                if Date() > deadline { return body(false) }
                after(0.05, poll)
            }
            poll()
        }

        /// Ask the page for `expression` until it is `expected`.
        private func pollPage(
            _ expression: String, equals expected: String, in page: WKWebView? = nil, timeout: TimeInterval = 6,
            _ body: @escaping (Bool) -> Void
        ) {
            let deadline = Date().addingTimeInterval(timeout)
            let page = page ?? webView
            func poll() {
                page.evaluateJavaScript("String(\(expression))") { [self] result, _ in
                    if result as? String == expected { return body(true) }
                    if Date() > deadline { return body(false) }
                    after(0.1, poll)
                }
            }
            poll()
        }

        /// Press a key, the way the keyboard does.
        private func key(_ characters: String, code: UInt16, modifiers: NSEvent.ModifierFlags = []) {
            guard let window = controller.window else { return }
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                guard
                    let event = NSEvent.keyEvent(
                        with: type, location: .zero, modifierFlags: modifiers,
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, characters: characters, charactersIgnoringModifiers: characters.lowercased(),
                        isARepeat: false, keyCode: code)
                else { continue }
                NSApp.sendEvent(event)
            }
        }

        private func snapshot(_ name: String, then body: @escaping () -> Void) {
            webView.takeSnapshot(with: nil) { [self] image, _ in
                if let tiff = image?.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) {
                    try? bitmap.representation(using: .png, properties: [:])?
                        .write(to: out.appendingPathComponent(name))
                }
                body()
            }
        }

        private var finished = false

        private func finish(timedOut: Bool = false) {
            guard !finished else { return }
            finished = true
            if timedOut {
                let alert = NSApp.modalWindow.map { " An alert of the app is up: “\(($0.contentView?.subviews.compactMap { ($0 as? NSTextField)?.stringValue }.first) ?? $0.title)”." } ?? ""
                failures.append("the run did not finish in time: step \(stepsStarted) of this launch did not end.\(alert)")
            }
            // While it holds still for a picture, the stylesheet that was
            // picked stays picked.
            let posing = ProcessInfo.processInfo.environment["MARQUE_SMOKE_POSE"] != nil
            if !posing, let fileURL = document?.fileURL { StylesheetChoices.set(nil, for: fileURL) }
            report["failures"] = failures
            report["skipped"] = skipped
            report["ok"] = failures.isEmpty
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: out.appendingPathComponent("report.json"))
            }

            // Behind an alert the main queue runs nothing, and so nothing
            // would end the app: it ends here.
            if timedOut, NSApp.modalWindow != nil { exit(1) }

            let hold = TimeInterval(ProcessInfo.processInfo.environment["MARQUE_SMOKE_HOLD"] ?? "") ?? 0
            after(hold) {
                if let fileURL = self.document?.fileURL { StylesheetChoices.set(nil, for: fileURL) }
                // Nothing here is worth a "save changes?" sheet.
                for document in NSDocumentController.shared.documents {
                    document.updateChangeCount(.changeCleared)
                }
                exit(self.failures.isEmpty ? 0 : 1)
            }
        }
    }
}

#else
import AppKit

/// In the app that ships there is no smoke test.
enum SmokeTest {
    static var isRequested: Bool { false }
    static func prepareIfRequested() {}
    static func runIfRequested() {}
}
#endif
