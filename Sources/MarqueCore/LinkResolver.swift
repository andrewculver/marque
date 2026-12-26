import Foundation

/// What a link in a document leads to.
public enum LinkTarget: Equatable {
    /// A place in the same document: `#installation`.
    case anchor(String)
    /// Something for another app: a web page, an email address.
    case external(URL)
    /// A markdown file to open in Marque, and maybe a place in it.
    case document(URL, fragment: String?)
    /// A file or folder that is not markdown: an image, a PDF.
    case file(URL)
    /// A markdown file that does not exist yet. Marque offers to create it.
    case missing(URL, fragment: String?)
    /// A file in a folder the app is not allowed to read, so there is no
    /// telling whether it exists. The app can ask for the folder.
    case needsAccess(folder: URL)
    /// A relative link in a document that was never saved, so there is no
    /// folder to start from.
    case needsSavedDocument
    /// Nothing that can be opened.
    case invalid
}

/// Works out what the `href` of a link means for a document on disk.
///
/// Links in markdown are written for the site the files become, so a link
/// does not always name a file: `guide` and `guide/` and `guide.html` can
/// all mean `guide.md`. The resolver tries what the link says first and
/// then what it probably means.
public struct LinkResolver {
    /// The files Marque opens: markdown, by any of its names, and nothing
    /// else. The same list is in `Support/Info.plist`.
    public static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd", "mkdn", "mdwn"]

    /// Extensions to try when a link has none, in order.
    static let impliedExtensions = ["md", "markdown", "mdown", "mkd", "mkdn", "mdwn"]

    /// Files that stand for a folder, in order.
    static let indexNames = ["index.md", "README.md", "readme.md", "index.markdown", "_index.md"]

    public var documentURL: URL?
    public var projectRoot: URL?
    public var homeDirectory: URL
    public var fileManager: FileManager
    /// Whether the app is allowed to read a file, or to look into a
    /// folder. An app can see that a file exists in a folder it was not
    /// given and cannot open it, and it cannot tell what
    /// is missing from such a folder at all. Either way the answer is to
    /// ask for the folder, and not to say the file is not there.
    public var canReach: (URL) -> Bool

    public init(
        documentURL: URL?,
        projectRoot: URL? = nil,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default,
        canReach: @escaping (URL) -> Bool = { _ in true }
    ) {
        self.documentURL = documentURL
        self.projectRoot = projectRoot
        self.homeDirectory = homeDirectory
        self.fileManager = fileManager
        self.canReach = canReach
    }

    public func resolve(_ rawHref: String) -> LinkTarget {
        let href = rawHref.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !href.isEmpty else { return .invalid }

        if href.hasPrefix("#") {
            return .anchor(Self.decoded(String(href.dropFirst())))
        }

        if let scheme = Self.scheme(of: href) {
            guard scheme == "file" else {
                guard let url = URL(string: href) ?? Self.encodedURL(href) else { return .invalid }
                return .external(url)
            }
            guard let url = URL(string: href), url.isFileURL else { return .invalid }
            return target(forCandidates: [url.standardizedFileURL], fragment: url.fragment)
        }

        // What is left is a path, maybe with a query and a fragment.
        var path = href
        var fragment: String?
        if let hash = path.firstIndex(of: "#") {
            fragment = Self.decoded(String(path[path.index(after: hash)...]))
            path = String(path[..<hash])
        }
        if let query = path.firstIndex(of: "?") {
            path = String(path[..<query])
        }
        path = Self.decoded(path)
        if fragment?.isEmpty == true { fragment = nil }
        guard !path.isEmpty else {
            return fragment.map(LinkTarget.anchor) ?? .invalid
        }

        let candidates: [URL]
        if path.hasPrefix("~/") {
            candidates = [homeDirectory.appendingPathComponent(String(path.dropFirst(2)))]
        } else if path.hasPrefix("/") {
            // `/guide/setup` is a path from the root of the site first, and
            // a path from the root of the disk second.
            var roots: [URL] = []
            if let projectRoot {
                roots.append(projectRoot.appendingPathComponent(String(path.dropFirst())))
            }
            roots.append(URL(fileURLWithPath: path))
            candidates = roots
        } else {
            guard let documentURL else { return .needsSavedDocument }
            candidates = [documentURL.deletingLastPathComponent().appendingPathComponent(path)]
        }

        return target(forCandidates: candidates.map(\.standardizedFileURL), fragment: fragment)
    }

    // MARK: - Files

    private func target(forCandidates candidates: [URL], fragment: String?) -> LinkTarget {
        for candidate in candidates {
            if let existing = existingFile(for: candidate) {
                // There, and out of reach: its folder has to be asked for.
                if !canReach(existing) {
                    var isDirectory: ObjCBool = false
                    let isFolder = fileManager.fileExists(atPath: existing.path, isDirectory: &isDirectory) && isDirectory.boolValue
                    return .needsAccess(folder: isFolder ? existing : existing.deletingLastPathComponent())
                }
                return Self.opensInMarque(existing)
                    ? .document(existing, fragment: fragment)
                    : .file(existing)
            }
        }
        guard let first = candidates.first else { return .invalid }
        // Nothing was found. In a folder that cannot be read, that says
        // nothing about what is there.
        let folder = first.deletingLastPathComponent()
        if !canReach(folder) { return .needsAccess(folder: folder) }
        guard let wanted = Self.fileToCreate(for: first) else { return .invalid }
        return .missing(wanted, fragment: fragment)
    }

    /// The file on disk that `url` means, if there is one.
    private func existingFile(for url: URL) -> URL? {
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else { return url }
            for name in Self.indexNames {
                let index = url.appendingPathComponent(name)
                if isFile(index) { return index }
            }
            // `guide/` next to `guide.md`: the file is the page.
            if let sibling = withImpliedExtension(url) { return sibling }
            return url
        }

        let ext = url.pathExtension.lowercased()
        if ext.isEmpty {
            return withImpliedExtension(url)
        }
        if ext == "html" || ext == "htm" {
            return withImpliedExtension(url.deletingPathExtension())
        }
        return nil
    }

    private func withImpliedExtension(_ url: URL) -> URL? {
        for ext in Self.impliedExtensions {
            let candidate = url.appendingPathExtension(ext)
            if isFile(candidate) { return candidate }
        }
        return nil
    }

    private func isFile(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }

    /// The markdown file to offer for a link that leads nowhere, or `nil`
    /// when the link is not to a page: nobody wants an empty `photo.png`.
    static func fileToCreate(for url: URL) -> URL? {
        let ext = url.pathExtension.lowercased()
        if ext.isEmpty { return url.appendingPathExtension("md") }
        if ext == "html" || ext == "htm" { return url.deletingPathExtension().appendingPathExtension("md") }
        return markdownExtensions.contains(ext) ? url : nil
    }

    public static func opensInMarque(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
            return false
        }
        return markdownExtensions.contains(url.pathExtension.lowercased())
    }

    // MARK: - Text

    /// The scheme of `href`, lowercased: `https`, `mailto`. A path has none.
    static func scheme(of href: String) -> String? {
        guard
            let match = href.range(of: #"^[A-Za-z][A-Za-z0-9+.\-]*:"#, options: .regularExpression)
        else { return nil }
        return href[match].dropLast().lowercased()
    }

    private static func decoded(_ text: String) -> String {
        text.removingPercentEncoding ?? text
    }

    /// A URL for an address with characters that need encoding, such as a
    /// space or an accent.
    private static func encodedURL(_ text: String) -> URL? {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.insert(charactersIn: "#%")
        return text.addingPercentEncoding(withAllowedCharacters: allowed).flatMap(URL.init(string:))
    }

    /// The path from the folder of one file to another file, for a link:
    /// `../images/a.png`.
    public static func relativePath(to target: URL, fromDocumentAt documentURL: URL) -> String {
        let from = documentURL.standardizedFileURL.deletingLastPathComponent().pathComponents
        let to = target.standardizedFileURL.pathComponents
        var shared = 0
        while shared < from.count, shared < to.count, from[shared] == to[shared] {
            shared += 1
        }
        let up = Array(repeating: "..", count: from.count - shared)
        return (up + to[shared...]).joined(separator: "/")
    }
}
