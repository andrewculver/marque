import AppKit
import MarqueCore
import WebKit

/// The formatting at the selection of the styled editor, for the menus.
struct EditorFormat: Equatable {
    var strong = false
    var emphasis = false
    var inlineCode = false
    var strikethrough = false
    var blockquote = false
    var link: String?
    var headingLevel: Int?
    /// `bullet`, `ordered` or `task`.
    var list: String?
    /// The kind of block the caret is in: `paragraph`, `heading`, `code_block`.
    var block = "paragraph"
    var inTable = false
    var canUndo = false
    var canRedo = false
    var hasSelection = false

    init() {}

    init(_ values: [String: Any]) {
        strong = values["strong"] as? Bool ?? false
        emphasis = values["emphasis"] as? Bool ?? false
        inlineCode = values["inlineCode"] as? Bool ?? false
        strikethrough = values["strikethrough"] as? Bool ?? false
        blockquote = values["blockquote"] as? Bool ?? false
        link = values["link"] as? String
        headingLevel = (values["headingLevel"] as? NSNumber)?.intValue
        list = values["list"] as? String
        block = values["block"] as? String ?? "paragraph"
        inTable = values["inTable"] as? Bool ?? false
        canUndo = values["canUndo"] as? Bool ?? false
        canRedo = values["canRedo"] as? Bool ?? false
        hasSelection = values["hasSelection"] as? Bool ?? false
    }
}

/// What the page needs to know to show a document the way it will look.
struct PageSettings: Equatable {
    /// The stylesheet, as an address the web view can load.
    var themeHref: String
    /// Extra classes for the element that holds the document.
    var contentClass: String
    /// What relative links and images are relative to, or `nil` for a
    /// document that was never saved.
    var baseHref: String?

    var javaScriptValue: [String: Any] {
        ["themeHref": themeHref, "contentClass": contentClass, "baseHref": baseHref ?? ""]
    }

    /// The settings to show the document at `documentURL` in `stylesheet`.
    /// `version` changes when the stylesheet has: the page then loads it
    /// again.
    static func make(stylesheet: Stylesheet?, documentURL: URL?, version: String? = nil) -> PageSettings {
        var themeHref = ResourceSchemeHandler.builtInStylesheetURL(version: version).absoluteString
        var contentClass = ""
        if let stylesheet {
            themeHref =
                stylesheet.fileURL.map { ResourceSchemeHandler.url(forFile: $0, version: version).absoluteString }
                ?? ResourceSchemeHandler.builtInStylesheetURL(named: stylesheet.name, version: version).absoluteString
            if let css = StylesheetFiles.css(of: stylesheet) {
                contentClass = StylesheetLocator.contentClasses(inStylesheet: css).joined(separator: " ")
            }
        }
        return PageSettings(themeHref: themeHref, contentClass: contentClass, baseHref: baseHref(for: documentURL))
    }

    /// The settings to show a document in a CSS file that is anywhere.
    static func make(stylesheetFile: URL, documentURL: URL?) -> PageSettings {
        let css = (try? String(contentsOf: stylesheetFile, encoding: .utf8)) ?? ""
        return PageSettings(
            themeHref: ResourceSchemeHandler.url(forFile: stylesheetFile).absoluteString,
            contentClass: StylesheetLocator.contentClasses(inStylesheet: css).joined(separator: " "),
            baseHref: baseHref(for: documentURL))
    }

    private static func baseHref(for documentURL: URL?) -> String? {
        documentURL.map { ResourceSchemeHandler.url(forDirectory: $0.deletingLastPathComponent()).absoluteString }
    }
}

/// The colors of the page: what is behind the document, and what its text
/// is written in.
struct PageColors: Equatable {
    var background: NSColor
    var text: NSColor

    init?(_ values: [String: Any]) {
        func color(_ key: String) -> NSColor? {
            guard let parts = values[key] as? [NSNumber], parts.count >= 3 else { return nil }
            return NSColor(
                srgbRed: CGFloat(parts[0].doubleValue) / 255, green: CGFloat(parts[1].doubleValue) / 255,
                blue: CGFloat(parts[2].doubleValue) / 255, alpha: 1)
        }
        guard let background = color("background"), let text = color("text") else { return nil }
        self.background = background
        self.text = text
    }
}

protocol StyledEditorDelegate: AnyObject {
    func styledEditor(_ editor: StyledEditorView, didChangeMarkdown markdown: String)
    func styledEditor(_ editor: StyledEditorView, didChangeFormat format: EditorFormat)
    func styledEditor(_ editor: StyledEditorView, didClickLink href: String)
    /// The stylesheet, or light and dark, gave the page other colors.
    func styledEditor(_ editor: StyledEditorView, didChangeColors colors: PageColors)
    /// The page started over, after its process died. It is empty again.
    func styledEditorDidRestart(_ editor: StyledEditorView)
}

/// The WYSIWYG editor: a web view that runs the editor page in
/// `Resources/editor`, styled by the stylesheet of the document.
final class StyledEditorView: NSView, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
    weak var delegate: StyledEditorDelegate?

    let webView: EditorWebView
    let resources = ResourceSchemeHandler()
    private(set) var format = EditorFormat()

    private var isReady = false
    private var whenReady: [() -> Void] = []
    private var hasShownDocument = false

    init() {
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(resources, forURLScheme: ResourceSchemeHandler.scheme)
        configuration.suppressesIncrementalRendering = true

        webView = EditorWebView(frame: .zero, configuration: configuration)
        super.init(frame: .zero)

        configuration.userContentController.add(WeakMessageHandler(self), name: "marque")
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsMagnification = false
        webView.allowsBackForwardNavigationGestures = false
        webView.allowsLinkPreview = false
        // The way to work on a stylesheet is to look at the page it styles:
        // Safari's Develop menu lists this page under the name of the Mac.
        webView.isInspectable = true
        webView.frame = bounds
        webView.autoresizingMask = [.width, .height]
        // Nothing to see until the first document is in, styled.
        webView.alphaValue = 0
        addSubview(webView)

        webView.onHistoryCommand = { [weak self] command in self?.run(command) }
        webView.canPerformHistoryCommand = { [weak self] command in
            guard let self else { return false }
            return command == "undo" ? self.format.canUndo : self.format.canRedo
        }
        webView.onFind = { [weak self] action in self?.performFind(action) }

        webView.load(URLRequest(url: ResourceSchemeHandler.editorPageURL))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    // MARK: - Talking to the page

    private func call(_ body: String, _ arguments: [String: Any] = [:], completion: ((Any?) -> Void)? = nil) {
        let run = { [webView] in
            webView.callAsyncJavaScript(body, arguments: arguments, in: nil, in: .page) { result in
                switch result {
                case .success(let value):
                    completion?(value is NSNull ? nil : value)
                case .failure(let error):
                    NSLog("Marque: the editor page failed at `%@`: %@", body, String(describing: error))
                    completion?(nil)
                }
            }
        }
        if isReady { run() } else { whenReady.append(run) }
    }

    /// Show `markdown` as a new document. The undo history starts over.
    /// `completion` gets `false` when the page could not show it.
    func load(markdown: String, settings: PageSettings, completion: ((Bool) -> Void)? = nil) {
        call(
            "return await window.marque.load(markdown, settings)",
            ["markdown": markdown, "settings": settings.javaScriptValue]
        ) { [weak self] result in
            let ok = (result as? [String: Any])?["ok"] as? Bool ?? false
            if !ok, let message = (result as? [String: Any])?["error"] as? String {
                NSLog("Marque: could not show the document: %@", message)
            }
            self?.reveal()
            completion?(ok)
        }
    }

    /// Take over markdown that changed on disk. The caret and the scroll
    /// position stay where they are.
    func sync(markdown: String, completion: ((Bool) -> Void)? = nil) {
        call("return window.marque.sync(markdown)", ["markdown": markdown]) { result in
            completion?((result as? [String: Any])?["ok"] as? Bool ?? false)
        }
    }

    /// Whether the document is only to be read: nothing can be typed into
    /// it, and no command changes it.
    func setReadOnly(_ readOnly: Bool) {
        call("window.marque.setReadOnly(readOnly)", ["readOnly": readOnly])
    }

    func apply(_ settings: PageSettings) {
        call("return await window.marque.configure(settings)", ["settings": settings.javaScriptValue])
    }

    /// The markdown as it is in the page right now, including what was
    /// typed in the last instant. `nil` when the page cannot say.
    func fetchMarkdown(completion: @escaping (String?) -> Void) {
        guard isReady else { return completion(nil) }
        call("return window.marque.markdown()") { completion($0 as? String) }
    }

    func run(_ command: String, payload: Any? = nil) {
        call("return window.marque.command(name, payload)", ["name": command, "payload": payload ?? NSNull()])
    }

    func scroll(toAnchor fragment: String) {
        call("return window.marque.scrollToAnchor(fragment)", ["fragment": fragment])
    }

    func fetchScrollFraction(completion: @escaping (Double) -> Void) {
        guard isReady else { return completion(0) }
        call("return window.marque.scrollFraction()") { completion(($0 as? NSNumber)?.doubleValue ?? 0) }
    }

    func setScrollFraction(_ fraction: Double) {
        call("window.marque.setScrollFraction(fraction)", ["fraction": fraction])
    }

    /// Where the caret is in `markdown`, which is the markdown of the
    /// document as the page has it. `nil` when the page cannot say.
    func fetchCaret(in markdown: String, completion: @escaping (EditorCaret?) -> Void) {
        guard isReady else { return completion(nil) }
        call("return window.marque.caret(markdown)", ["markdown": markdown]) { result in
            guard let values = result as? [String: Any],
                let anchor = (values["anchor"] as? NSNumber)?.intValue,
                let head = (values["head"] as? NSNumber)?.intValue
            else { return completion(nil) }
            completion(EditorCaret(anchor: anchor, head: head, top: (values["top"] as? NSNumber)?.doubleValue))
        }
    }

    /// Put the caret where it is in `markdown`, the markdown of the
    /// document, and as far down the window as it was.
    func setCaret(_ caret: EditorCaret, in markdown: String) {
        call(
            "return window.marque.setCaret(markdown, anchor, head, top)",
            [
                "markdown": markdown, "anchor": caret.anchor, "head": caret.head,
                "top": caret.top.map { $0 as Any } ?? NSNull(),
            ])
    }

    func focus() {
        window?.makeFirstResponder(webView)
        call("window.marque.focus()")
    }

    /// Ask again for the images that could not be loaded.
    func retryImages() {
        call("window.marque.retryImages()")
    }

    /// Run JavaScript in the page, as the body of an async function, once
    /// the page is ready. `completion` gets what it returns.
    func evaluate(_ body: String, completion: @escaping (Any?) -> Void) {
        call(body, completion: completion)
    }

    private func reveal() {
        guard !hasShownDocument else { return }
        hasShownDocument = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            webView.animator().alphaValue = 1
        }
    }

    // MARK: - WKScriptMessageHandler

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        switch type {
        case "ready":
            isReady = true
            let pending = whenReady
            whenReady = []
            pending.forEach { $0() }
        case "change":
            if let markdown = body["markdown"] as? String {
                delegate?.styledEditor(self, didChangeMarkdown: markdown)
            }
        case "format":
            format = EditorFormat(body["format"] as? [String: Any] ?? [:])
            delegate?.styledEditor(self, didChangeFormat: format)
        case "openLink":
            if let href = body["href"] as? String {
                delegate?.styledEditor(self, didClickLink: href)
            }
        case "colors":
            if let colors = PageColors(body) {
                delegate?.styledEditor(self, didChangeColors: colors)
            }
        case "error":
            NSLog("Marque: error in the editor page: %@", body["message"] as? String ?? "?")
        default:
            break
        }
    }

    // MARK: - WKNavigationDelegate

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        // The web view shows the editor page and nothing else. A link that
        // gets this far is one the page did not handle.
        if navigationAction.request.url == ResourceSchemeHandler.editorPageURL {
            return decisionHandler(.allow)
        }
        if navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url {
            delegate?.styledEditor(self, didClickLink: url.absoluteString)
        }
        decisionHandler(.cancel)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        isReady = false
        whenReady = []
        format = EditorFormat()
        webView.load(URLRequest(url: ResourceSchemeHandler.editorPageURL))
        delegate?.styledEditorDidRestart(self)
    }

    // MARK: - WKUIDelegate

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        nil
    }

    // MARK: - Find

    private lazy var findBar: FindBar = {
        let bar = FindBar()
        bar.onSearch = { [weak self] text, backwards, fromHere in
            self?.find(text, backwards: backwards, fromHere: fromHere)
        }
        bar.onClose = { [weak self] in self?.hideFindBar() }
        return bar
    }()

    private(set) var isFindBarVisible = false {
        didSet { if isFindBarVisible != oldValue { onFindBarChange?() } }
    }

    /// Called when the find bar comes up or goes away.
    var onFindBarChange: (() -> Void)?

    /// Light or dark for the find bar, to go with the page it is on and
    /// the title bar above it. `nil` is what the Mac is set to.
    var chromeAppearance: NSAppearance? {
        didSet { findBar.appearance = chromeAppearance }
    }

    /// What Edit > Find can do here. Replacing is for the markdown source.
    private static let findActions: Set<NSTextFinder.Action> = [
        .showFindInterface, .nextMatch, .previousMatch, .setSearchString, .hideFindInterface,
    ]

    func canPerformFind(_ action: NSTextFinder.Action) -> Bool {
        Self.findActions.contains(action)
    }

    func performFind(_ action: NSTextFinder.Action) {
        switch action {
        case .showFindInterface:
            showFindBar()
        case .nextMatch, .previousMatch:
            if !isFindBarVisible { findBar.text = Self.sharedFindText }
            if findBar.text.isEmpty {
                showFindBar()
            } else {
                find(findBar.text, backwards: action == .previousMatch, fromHere: false)
            }
        case .setSearchString:
            call("return String(window.getSelection())") { [weak self] selection in
                guard let self, let text = selection as? String, !text.isEmpty else { return }
                Self.sharedFindText = text
                self.findBar.text = text
            }
        case .hideFindInterface:
            hideFindBar()
        default:
            break
        }
    }

    func showFindBar() {
        if !isFindBarVisible {
            isFindBarVisible = true
            let shared = Self.sharedFindText
            if !shared.isEmpty { findBar.text = shared }
            findBar.notFound = false
            findBar.appearance = chromeAppearance
            addSubview(findBar)
            layoutFindBar()
        }
        findBar.focus()
    }

    func hideFindBar() {
        guard isFindBarVisible else { return }
        isFindBarVisible = false
        findBar.removeFromSuperview()
        layoutFindBar()
        // The match that was found is where the caret goes on.
        call("window.marque.adoptSelection()")
        focus()
    }

    /// Find `text` from the caret on, and select it. For testing, too.
    func find(_ text: String, backwards: Bool = false, fromHere: Bool = false, completion: ((Bool) -> Void)? = nil) {
        guard !text.isEmpty else {
            completion?(false)
            return
        }
        Self.sharedFindText = text
        let configuration = WKFindConfiguration()
        configuration.backwards = backwards
        configuration.caseSensitive = false
        configuration.wraps = true
        let search = { [weak self] in
            guard let self else { return }
            self.webView.find(text, configuration: configuration) { [weak self] result in
                self?.findBar.notFound = !result.matchFound
                completion?(result.matchFound)
            }
        }
        if fromHere {
            // Typing one more letter keeps the match that is selected, if
            // it still matches: the search starts where it starts.
            webView.evaluateJavaScript("(() => { const s = getSelection(); if (s.rangeCount) s.collapseToStart() })()") {
                _, _ in search()
            }
        } else {
            search()
        }
    }

    /// The text to find is shared by all apps, on the find pasteboard.
    private static var sharedFindText: String {
        get { NSPasteboard(name: .find).string(forType: .string) ?? "" }
        set {
            let pasteboard = NSPasteboard(name: .find)
            pasteboard.clearContents()
            pasteboard.setString(newValue, forType: .string)
        }
    }

    var findText: String {
        get { findBar.text }
        set { findBar.text = newValue }
    }

    override var isFlipped: Bool { true }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        layoutFindBar()
    }

    private func layoutFindBar() {
        let barHeight = isFindBarVisible ? FindBar.height : 0
        if isFindBarVisible {
            findBar.frame = NSRect(x: 0, y: 0, width: bounds.width, height: barHeight)
        }
        webView.frame = NSRect(x: 0, y: barHeight, width: bounds.width, height: bounds.height - barHeight)
    }
}

/// The web view of the styled editor.
final class EditorWebView: WKWebView {
    /// Undo and redo belong to the editor in the page, not to the web view.
    var onHistoryCommand: ((String) -> Void)?
    var canPerformHistoryCommand: ((String) -> Bool)?
    var onFind: ((NSTextFinder.Action) -> Void)?

    // The web view registers its own undo steps as text is typed. They
    // would end up in the undo manager of the window, mixed with those of
    // the markdown source. Keep them apart: the page has its own history.
    private let unusedUndoManager = UndoManager()
    override var undoManager: UndoManager? { unusedUndoManager }

    @objc func undo(_ sender: Any?) {
        onHistoryCommand?("undo")
    }

    @objc func redo(_ sender: Any?) {
        onHistoryCommand?("redo")
    }

    override func performTextFinderAction(_ sender: Any?) {
        guard
            let tag = (sender as? NSValidatedUserInterfaceItem)?.tag,
            let action = NSTextFinder.Action(rawValue: tag)
        else { return }
        onFind?(action)
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)):
            return canPerformHistoryCommand?("undo") ?? true
        case #selector(redo(_:)):
            return canPerformHistoryCommand?("redo") ?? true
        case #selector(performTextFinderAction(_:)):
            guard let action = NSTextFinder.Action(rawValue: item.tag) else { return false }
            return (superview as? StyledEditorView)?.canPerformFind(action) ?? false
        default:
            return super.validateUserInterfaceItem(item)
        }
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        // This is a document, not a web page to go back from or to reload.
        let unwanted: Set<String> = [
            "WKMenuItemIdentifierReload", "WKMenuItemIdentifierGoBack", "WKMenuItemIdentifierGoForward",
            "WKMenuItemIdentifierOpenLinkInNewWindow", "WKMenuItemIdentifierDownloadLinkedFile",
            "WKMenuItemIdentifierOpenImageInNewWindow", "WKMenuItemIdentifierDownloadImage",
            "WKMenuItemIdentifierOpenLink",
        ]
        for item in menu.items where unwanted.contains(item.identifier?.rawValue ?? "") {
            menu.removeItem(item)
        }
        super.willOpenMenu(menu, with: event)
    }
}

/// The user content controller keeps its message handlers alive, and the
/// editor view keeps the controller alive. This breaks the circle.
private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var target: WKScriptMessageHandler?

    init(_ target: WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}
