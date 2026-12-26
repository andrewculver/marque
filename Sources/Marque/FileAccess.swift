import AppKit
import MarqueCore
import Security

/// What Marque is allowed to read, and how it comes to be allowed more.
///
/// Marque can read what it is handed, and no more: opening
/// `notes.md` lets it read `notes.md`, and not the folder it is in. The
/// images next to the document and the files it links to are out of reach
/// until the user says the folder is Marque's to read. This is where that
/// is asked, and remembered, so that it is asked once.
///
/// The rest of the app asks what it can reach.
final class FileAccess {
    static let shared = FileAccess()

    /// Posted when Marque can read more than it could: a folder was given.
    static let didChange = Notification.Name("MarqueFileAccessDidChange")

    /// The home folder of the user, `/Users/name`. The system says the
    /// app's container is home, which no document is in.
    let realHome: URL

    /// The folder that is Marque's own without asking: its container.
    let userDirectory: URL

    /// The folders the user gave Marque.
    private(set) var folders: [URL] = []

    /// The CSS files the user added by hand, from anywhere.
    private(set) var stylesheets: [URL] = []

    private static let foldersKey = "MarqueFolderAccess"
    private static let stylesheetsKey = "MarqueAddedStylesheets"
    private static let dismissedKey = "MarqueFolderAccessNotAsked"

    private init() {
        var home: URL
        if let entry = getpwuid(getuid()), let directory = entry.pointee.pw_dir {
            home = URL(fileURLWithPath: String(cString: directory), isDirectory: true).standardizedFileURL
        } else {
            home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
        }
        var own = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
        #if MARQUE_SMOKE
        // For the pictures of the app: a home folder that is nobody's, so
        // that a window says `~/Sites/field-notes` and not where the
        // pictures were made.
        if let stage = ProcessInfo.processInfo.environment["MARQUE_SMOKE_HOME"] {
            home = URL(fileURLWithPath: stage, isDirectory: true).standardizedFileURL
            own = home
        }
        #endif
        realHome = home
        userDirectory = own
    }

    // MARK: - What was given before

    /// Take up again what the user gave in earlier sessions. Once, at
    /// launch.
    func start() {
        folders = restore(Self.foldersKey)
        stylesheets = restore(Self.stylesheetsKey)
    }

    /// The files and folders stored under `key`, with the right to read
    /// them switched on. One that is gone is forgotten.
    private func restore(_ key: String) -> [URL] {
        var stored = UserDefaults.standard.dictionary(forKey: key) as? [String: Data] ?? [:]
        var urls: [URL] = []
        for (path, bookmark) in stored.sorted(by: { $0.key < $1.key }) {
            var isStale = false
            guard
                let url = try? URL(
                    resolvingBookmarkData: bookmark, options: [.withSecurityScope], relativeTo: nil,
                    bookmarkDataIsStale: &isStale),
                url.startAccessingSecurityScopedResource()
            else {
                stored[path] = nil
                continue
            }
            if isStale, let fresh = try? url.bookmarkData(options: [.withSecurityScope]) {
                stored[path] = fresh
            }
            urls.append(url.standardizedFileURL)
        }
        UserDefaults.standard.set(stored, forKey: key)
        return urls
    }

    /// Remember `url` under `key` for the sessions to come.
    private func remember(_ url: URL, in key: String) {
        var stored = UserDefaults.standard.dictionary(forKey: key) as? [String: Data] ?? [:]
        guard let bookmark = try? url.bookmarkData(options: [.withSecurityScope]) else { return }
        stored[url.standardizedFileURL.path] = bookmark
        UserDefaults.standard.set(stored, forKey: key)
    }

    private func forget(_ url: URL, in key: String) {
        var stored = UserDefaults.standard.dictionary(forKey: key) as? [String: Data] ?? [:]
        stored[url.standardizedFileURL.path] = nil
        UserDefaults.standard.set(stored, forKey: key)
    }

    // MARK: - What can be reached

    /// Whether Marque can look at `url`: read it, or see that it is not
    /// there.
    func canReach(_ url: URL) -> Bool {
        if access(url.path, R_OK) == 0 { return true }
        // "No such file" is an answer. "Not permitted" is not having been
        // given it.
        return errno == ENOENT || errno == ENOTDIR
    }

    /// Whether the folder a document is in is Marque's to read: its
    /// stylesheets, its images, the files it links to.
    func canReachFolder(ofDocumentAt documentURL: URL) -> Bool {
        canReach(documentURL.deletingLastPathComponent())
    }

    /// The folder Marque has to be given for a document to be whole: with
    /// its images and the files it links to. `nil` when nothing is
    /// missing. Stylesheets need no folder: they are in the library, or
    /// linked one by one.
    ///
    /// It is the project the document is in when there is one, so that one
    /// answer covers every document of it, and else the folder of the
    /// document.
    func folderNeeded(forDocumentAt documentURL: URL) -> URL? {
        let own = documentURL.deletingLastPathComponent().standardizedFileURL
        if !canReach(own) {
            return projectRoot(forDocumentAt: documentURL)?.standardizedFileURL ?? own
        }
        return nil
    }

    /// Whether Marque can create a file in `folder`, or in a new folder
    /// inside it.
    ///
    /// That is so in the folders Marque was given and in its own
    /// container, and nowhere else. Marque goes by what it was
    /// given and does not ask the file system alone: `access` answers for
    /// the owner of a folder, and for a folder that can be yes where the
    /// system says no. Marque then went ahead and the system refused the
    /// file, with an alert about permissions and no way on.
    func canWrite(in folder: URL) -> Bool {
        let path = Self.realPath(folder)
        let mine = ([userDirectory] + folders).map(Self.realPath)
        guard mine.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) else { return false }
        var directory = folder.standardizedFileURL
        // The nearest folder that is there decides.
        while access(directory.path, F_OK) != 0, errno == ENOENT, directory.pathComponents.count > 1 {
            directory = directory.deletingLastPathComponent()
        }
        return access(directory.path, W_OK) == 0
    }

    private static func realPath(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    // MARK: - Being given more

    /// Take a folder the user gave: chosen in a panel, or opened with
    /// Marque from the Finder or the command line. From now on, and in
    /// the sessions to come, everything in it can be read and written.
    func grant(folder: URL) {
        let folder = folder.standardizedFileURL
        _ = folder.startAccessingSecurityScopedResource()
        remember(folder, in: Self.foldersKey)
        if !folders.contains(where: { $0.path == folder.path }) { folders.append(folder) }
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    /// How the user is asked for a folder: a panel, with `suggested` in
    /// front of them and `message` to say what it is for. A test puts its
    /// own answer here.
    var chooseFolder: (_ suggested: URL, _ message: String, _ window: NSWindow?, _ completion: @escaping (URL?) -> Void) -> Void = {
        suggested, message, window, completion in
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = suggested
        panel.message = message
        panel.prompt = "Allow"
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            completion(response == .OK ? panel.url : nil)
        }
        if let window {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            panel.begin(completionHandler: finish)
        }
    }

    /// Ask the user for `folder`, or for one above it. `completion` says
    /// whether `folder` can be reached afterwards.
    func requestFolder(_ folder: URL, message: String, for window: NSWindow?, completion: @escaping (Bool) -> Void) {
        chooseFolder(folder, message, window) { [self] chosen in
            if let chosen { grant(folder: chosen) }
            completion(canReach(folder))
        }
    }

    /// Run `body` once `folder` can be written in, asking for it first if
    /// it has to be asked for. `body` gets `false` when the user said no.
    func whenWritable(_ folder: URL, message: String, for window: NSWindow?, _ body: @escaping (Bool) -> Void) {
        if canWrite(in: folder) { return body(true) }
        chooseFolder(folder, message, window) { [self] chosen in
            if let chosen { grant(folder: chosen) }
            body(canWrite(in: folder))
        }
    }

    // MARK: - Not asking again

    /// The user closed the note about a folder: it is not shown for that
    /// folder again.
    func stopAsking(about folder: URL) {
        var dismissed = UserDefaults.standard.stringArray(forKey: Self.dismissedKey) ?? []
        let path = folder.standardizedFileURL.path
        if !dismissed.contains(path) { dismissed.append(path) }
        UserDefaults.standard.set(dismissed, forKey: Self.dismissedKey)
    }

    func shouldAsk(about folder: URL) -> Bool {
        let dismissed = UserDefaults.standard.stringArray(forKey: Self.dismissedKey) ?? []
        return !dismissed.contains(folder.standardizedFileURL.path)
    }

    // MARK: - Stylesheets from anywhere

    /// Keep a CSS file the user picked, to offer it for every document.
    func addStylesheet(_ url: URL) {
        let url = url.standardizedFileURL
        _ = url.startAccessingSecurityScopedResource()
        remember(url, in: Self.stylesheetsKey)
        if !stylesheets.contains(where: { $0.path == url.path }) { stylesheets.append(url) }
    }

    func forgetStylesheet(_ url: URL) {
        let url = url.standardizedFileURL
        forget(url, in: Self.stylesheetsKey)
        stylesheets.removeAll { $0.path == url.path }
    }

    // MARK: - Finding things

    /// The stylesheets of a document, looked for where Marque may look.
    var locator: StylesheetLocator {
        StylesheetLocator(
            libraryDirectory: StylesheetLibrary.shared.directory,
            builtInNames: BuiltInStylesheets.names, linked: stylesheets)
    }

    func projectRoot(forDocumentAt documentURL: URL?) -> URL? {
        ProjectRoot.find(forDocumentAt: documentURL, homeDirectory: realHome)
    }

    func linkResolver(forDocumentAt documentURL: URL?) -> LinkResolver {
        LinkResolver(
            documentURL: documentURL, projectRoot: projectRoot(forDocumentAt: documentURL),
            homeDirectory: realHome, canReach: { [self] in canReach($0) })
    }


    // MARK: - Names

    /// A path the way a person writes it, with `~` for the home folder.
    /// The system's own way takes the app's container for home.
    func displayPath(_ url: URL) -> String {
        let path = url.standardizedFileURL.path
        let home = realHome.path
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }
}
