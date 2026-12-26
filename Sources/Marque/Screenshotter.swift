import AppKit
import MarqueCore
import WebKit

/// Makes a picture of a whole document, the way the styled editor shows
/// it: every line of it, however long, and not just what fits a window.
///
/// The document is laid out in a window of its own that is never on
/// screen. No window of the user is touched, and Marque does not come to
/// the front. This is what the `screenshot` AppleScript command runs, so
/// that an agent can look at what it is designing.
final class Screenshotter: NSObject {
    struct Request {
        /// The markdown file.
        var document: URL
        /// The PNG file to write.
        var output: URL
        /// The width of the page, in points.
        var width: CGFloat = 900
        /// Light or dark. `nil` is the appearance of the Mac.
        var appearance: NSAppearance?
        /// A stylesheet to show the document in, in place of its own.
        var stylesheet: URL?
    }

    struct Shot {
        let output: URL
        let pixelsWide: Int
        let pixelsHigh: Int
    }

    enum Failure: LocalizedError {
        case notMarkdown(URL)
        case unreadable(URL)
        case needsFolder(URL)
        case noStylesheet(URL)
        case pageFailed
        case noPicture(String)
        case tookTooLong

        var errorDescription: String? {
            switch self {
            case .notMarkdown(let url): return "“\(url.lastPathComponent)” is not a markdown file."
            case .unreadable(let url):
                return FileAccess.shared.canReach(url)
                    ? "“\(url.path)” could not be read."
                    : "Marque is not allowed to read “\(url.path)”. Open the document in Marque once, or give Marque its folder with: open -a Marque \"\(url.deletingLastPathComponent().path)\""
            case .needsFolder(let url):
                return "Marque is not allowed to read the folder “\(url.path)”, so the picture would be without the images and the stylesheet of the project. Give Marque the folder once with: open -a Marque \"\(url.path)\""
            case .noStylesheet(let url): return "There is no stylesheet at “\(url.path)”."
            case .pageFailed: return "The document could not be shown styled."
            case .noPicture(let why): return "The picture could not be made: \(why)"
            case .tookTooLong: return "The picture took too long to make."
            }
        }
    }

    /// The tallest page that is pictured. A longer document is cut there.
    static let tallest: CGFloat = 16_000

    /// The ones at work. Each lets go of itself when it is done.
    private static var atWork: Set<Screenshotter> = []

    private let request: Request
    private let window: NSWindow
    private let editor = StyledEditorView()
    private var completion: ((Result<Shot, Error>) -> Void)?

    static func capture(_ request: Request, completion: @escaping (Result<Shot, Error>) -> Void) {
        let screenshotter = Screenshotter(request)
        screenshotter.completion = completion
        atWork.insert(screenshotter)
        screenshotter.start()
    }

    private init(_ request: Request) {
        self.request = request
        // Far from any screen. A window without a title bar is not moved
        // back onto one.
        window = NSWindow(
            contentRect: NSRect(x: -30_000, y: -30_000, width: request.width, height: 800),
            styleMask: .borderless, backing: .buffered, defer: false)
        super.init()
        window.isReleasedWhenClosed = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.collectionBehavior = [.transient, .ignoresCycle]
        window.appearance = request.appearance
        editor.frame = NSRect(x: 0, y: 0, width: request.width, height: 800)
        editor.autoresizingMask = [.width, .height]
        window.contentView = editor
    }

    private func start() {
        let document = request.document.standardizedFileURL
        guard LinkResolver.markdownExtensions.contains(document.pathExtension.lowercased()) else {
            return finish(.failure(Failure.notMarkdown(document)))
        }
        guard let markdown = Self.text(of: document) else {
            return finish(.failure(Failure.unreadable(document)))
        }
        // A script can hand over a document without its folder. The
        // picture would be without its images and in the
        // wrong stylesheet, and nothing would say so: say so instead.
        if let folder = FileAccess.shared.folderNeeded(forDocumentAt: document) {
            return finish(.failure(Failure.needsFolder(folder)))
        }

        // The stylesheet that was asked for, or the one the document is
        // shown in: the one picked for it, or the nearest default.
        let settings: PageSettings
        if let css = request.stylesheet?.standardizedFileURL {
            guard FileManager.default.fileExists(atPath: css.path) else {
                return finish(.failure(Failure.noStylesheet(css)))
            }
            settings = PageSettings.make(stylesheetFile: css, documentURL: document)
        } else {
            let stylesheet = FileAccess.shared.locator.stylesheet(forDocumentAt: document, remembering: StylesheetChoices.memory)
            settings = PageSettings.make(stylesheet: stylesheet, documentURL: document)
        }
        editor.resources.projectRoot = FileAccess.shared.projectRoot(forDocumentAt: document)

        DispatchQueue.main.asyncAfter(deadline: .now() + 25) { [weak self] in
            self?.finish(.failure(Failure.tookTooLong))
        }
        window.orderFrontRegardless()
        editor.load(markdown: markdown, settings: settings) { [weak self] ok in
            guard let self else { return }
            guard ok else { return self.finish(.failure(Failure.pageFailed)) }
            self.fit(attempt: 0)
        }
    }

    /// What the document says right now: what is in its window if it is
    /// open, with changes that are not saved yet, and else what is on disk.
    private static func text(of document: URL) -> String? {
        let open = NSDocumentController.shared.documents.first {
            $0.fileURL?.standardizedFileURL.path == document.path
        }
        if let open = open as? MarkdownDocument { return open.text }
        guard let data = try? Data(contentsOf: document), let text = String(data: data, encoding: .utf8) else {
            return nil
        }
        return text.replacingOccurrences(of: "\r\n", with: "\n")
    }

    /// Make the page as tall as the document. A page that grows with its
    /// window (`100vh`) is asked a second time, and then taken as it is.
    private func fit(attempt: Int) {
        let measure = """
            document.documentElement.classList.add('marque-screenshot');
            window.getSelection()?.removeAllRanges();
            await Promise.all([...document.images].map((image) => image.decode().catch(() => {})));
            if (document.fonts && document.fonts.ready) { await document.fonts.ready; }
            await new Promise((resolve) => setTimeout(resolve, 80));
            return Math.ceil(Math.max(document.documentElement.getBoundingClientRect().height, document.body.scrollHeight));
            """
        editor.evaluate(measure) { [weak self] result in
            guard let self else { return }
            guard let measured = (result as? NSNumber)?.doubleValue, measured > 0 else {
                return self.finish(.failure(Failure.noPicture("the page has no height")))
            }
            let height = min(CGFloat(measured), Self.tallest)
            let current = self.window.contentLayoutRect.height
            if abs(height - current) > 1, attempt < 2 {
                self.window.setContentSize(NSSize(width: self.request.width, height: height))
                self.fit(attempt: attempt + 1)
            } else {
                self.snap()
            }
        }
    }

    private func snap() {
        let configuration = WKSnapshotConfiguration()
        configuration.rect = editor.webView.bounds
        configuration.afterScreenUpdates = true
        editor.webView.takeSnapshot(with: configuration) { [weak self] image, error in
            guard let self else { return }
            guard let image, let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                return self.finish(.failure(Failure.noPicture(error?.localizedDescription ?? "nothing was drawn")))
            }
            let bitmap = NSBitmapImageRep(cgImage: cgImage)
            guard let png = bitmap.representation(using: .png, properties: [:]) else {
                return self.finish(.failure(Failure.noPicture("it could not be written as PNG")))
            }
            let wanted = self.request.output.standardizedFileURL
            do {
                let output = try Self.write(png, to: wanted)
                self.finish(.success(Shot(output: output, pixelsWide: cgImage.width, pixelsHigh: cgImage.height)))
            } catch {
                self.finish(.failure(error))
            }
        }
    }

    /// Write the picture where it was asked for. That place may not be
    /// Marque's to write in: the picture then goes into
    /// Marque's own temporary folder. Returns where it is, which is what
    /// the script is told.
    private static func write(_ png: Data, to wanted: URL) throws -> URL {
        do {
            try FileManager.default.createDirectory(at: wanted.deletingLastPathComponent(), withIntermediateDirectories: true)
            try png.write(to: wanted, options: .atomic)
            return wanted
        } catch {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Screenshots", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let fallback = folder.appendingPathComponent(wanted.lastPathComponent)
            try png.write(to: fallback, options: .atomic)
            return fallback
        }
    }

    private func finish(_ result: Result<Shot, Error>) {
        guard let completion else { return }
        self.completion = nil
        window.orderOut(nil)
        window.contentView = nil
        Self.atWork.remove(self)
        completion(result)
    }
}

/// `screenshot` in AppleScript:
///
///     tell application "Marque"
///         screenshot POSIX file "/path/to/page.md" to POSIX file "/tmp/page.png"
///     end tell
///
/// See `Support/Marque.sdef` for its parameters.
@objc(MarqueScreenshotCommand)
final class ScreenshotCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        let arguments = evaluatedArguments ?? [:]
        guard let document = Self.fileURL(from: directParameter) else {
            return fail("Say which markdown file to picture, or which document. A document has to be saved first.")
        }
        guard let output = Self.fileURL(from: arguments["to"]) else {
            return fail("Say where to write the picture: screenshot … to POSIX file \"/path/to/picture.png\"")
        }

        var request = Screenshotter.Request(document: document, output: output)
        if let width = (arguments["width"] as? NSNumber)?.doubleValue, width > 0 {
            request.width = CGFloat(min(max(width, 240), 4000))
        }
        switch (arguments["appearance"] as? String)?.lowercased() {
        case "light": request.appearance = NSAppearance(named: .aqua)
        case "dark": request.appearance = NSAppearance(named: .darkAqua)
        default: break
        }
        request.stylesheet = Self.fileURL(from: arguments["stylesheet"])

        // The picture takes a moment. The script waits for it.
        suspendExecution()
        Screenshotter.capture(request) { [self] result in
            switch result {
            case .success(let shot):
                resumeExecution(withResult: shot.output.path)
            case .failure(let error):
                scriptErrorNumber = errOSAGeneralError
                scriptErrorString = error.localizedDescription
                resumeExecution(withResult: nil)
            }
        }
        return nil
    }

    private func fail(_ message: String) -> Any? {
        scriptErrorNumber = errAEParamMissed
        scriptErrorString = message
        return nil
    }

    /// A file, however the script named it: `POSIX file "/a/b"`, `"/a/b"`,
    /// or `document 1` for the file of a document that is open.
    static func fileURL(from value: Any?) -> URL? {
        if let specifier = value as? NSScriptObjectSpecifier {
            return fileURL(from: specifier.objectsByEvaluatingSpecifier)
        }
        if let documents = value as? [Any] { return documents.first.flatMap(fileURL(from:)) }
        if let document = value as? NSDocument { return document.fileURL }
        if let url = value as? URL { return url.isFileURL ? url : nil }
        if let path = value as? String, !path.isEmpty {
            // `~` is the home folder of the person, which is not the one
            // the system would expand it to: that is the app's container.
            if path == "~" { return FileAccess.shared.realHome }
            if path.hasPrefix("~/") { return FileAccess.shared.realHome.appendingPathComponent(String(path.dropFirst(2))) }
            return URL(fileURLWithPath: path)
        }
        return nil
    }
}
