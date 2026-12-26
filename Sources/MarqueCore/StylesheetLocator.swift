import Foundation

/// A stylesheet a document can be shown in.
public struct Stylesheet: Equatable, Hashable {
    /// Where a stylesheet lives.
    public enum Origin: Equatable, Hashable {
        /// In the app.
        case builtIn
        /// In the library: Marque's own folder of stylesheets, which is in
        /// iCloud Drive, or on this Mac when iCloud is not there.
        case library
        /// A CSS file somewhere else, that the user linked: the real
        /// stylesheet of a site, say. `folder` is the folder it is in.
        case linked(folder: URL)
    }

    public let origin: Origin
    /// The name of the file without `.css`: `default`, `blog-post`.
    public let name: String
    /// The file, for a stylesheet of the library or a linked one. A
    /// built-in stylesheet has none: it is part of the app and not a file
    /// to open, to point at or to change.
    public let fileURL: URL?

    public init(origin: Origin, name: String, fileURL: URL?) {
        self.origin = origin
        self.name = name
        self.fileURL = fileURL
    }

    public static func builtIn(named name: String) -> Stylesheet {
        Stylesheet(origin: .builtIn, name: name, fileURL: nil)
    }

    /// Whether it is called `default`: the one of the app's own that a
    /// document is shown in when nothing was picked anywhere.
    public var isDefault: Bool { name == StylesheetLocator.defaultName }

    /// What it is called wherever it is named: its file, `default.css`.
    public var fileName: String {
        fileURL?.lastPathComponent ?? name + ".css"
    }
}

/// The stylesheets of one place: the library, a folder with linked files,
/// or the app.
public struct StylesheetLevel: Equatable {
    public let origin: Stylesheet.Origin
    /// By name, with `default` first. Never empty.
    public let stylesheets: [Stylesheet]

    public var defaultStylesheet: Stylesheet? {
        stylesheets.first(where: \.isDefault)
    }
}

/// A stylesheet that was picked, in a form that can be stored and looked up
/// again later.
public enum StylesheetChoice: Equatable {
    case builtIn(name: String)
    /// One of the library, by its name. The library can move, from this
    /// Mac into iCloud Drive, and the name stays.
    case library(name: String)
    /// A linked file, by where it is.
    case file(URL)

    public init(_ stylesheet: Stylesheet) {
        switch stylesheet.origin {
        case .builtIn: self = .builtIn(name: stylesheet.name)
        case .library: self = .library(name: stylesheet.name)
        case .linked: self = stylesheet.fileURL.map { .file($0.standardizedFileURL) } ?? .builtIn(name: stylesheet.name)
        }
    }

    public init?(storedValue: String) {
        if storedValue.hasPrefix("builtin:") {
            self = .builtIn(name: String(storedValue.dropFirst("builtin:".count)))
        } else if storedValue.hasPrefix("library:") {
            self = .library(name: String(storedValue.dropFirst("library:".count)))
        } else if storedValue.hasPrefix("file:") {
            self = .file(URL(fileURLWithPath: String(storedValue.dropFirst("file:".count))))
        } else {
            return nil
        }
    }

    public var storedValue: String {
        switch self {
        case .builtIn(let name): return "builtin:\(name)"
        case .library(let name): return "library:\(name)"
        case .file(let url): return "file:\(url.standardizedFileURL.path)"
        }
    }
}

/// Which stylesheet goes with which document, as the user left it.
///
/// Nothing is set up for this. Picking a stylesheet for a document is
/// remembered for that document, and for the folder the document is in: a
/// document in that folder, or in a folder inside it, that has no pick of
/// its own is shown in it too. So one pick styles a project, whatever a
/// project is: a folder of notes, a site, a repository.
///
/// From near to far a document is shown in:
///
/// 1. what was picked for the document itself,
/// 2. what was last picked in its folder, or else in the nearest folder
///    above it where something was picked,
/// 3. what was set for all documents,
/// 4. the stylesheet of the app.
///
/// These are plain values, to keep in the preferences of the app.
public struct StylesheetMemory: Equatable {
    /// By the path of the document.
    public var documents: [String: String]
    /// By the path of the folder.
    public var folders: [String: String]
    /// For every document that nothing nearer was picked for.
    public var everywhere: String?

    public init(documents: [String: String] = [:], folders: [String: String] = [:], everywhere: String? = nil) {
        self.documents = documents
        self.folders = folders
        self.everywhere = everywhere
    }

    public static func key(for url: URL) -> String {
        url.standardizedFileURL.path
    }

    /// What was picked for the document itself.
    public func choice(forDocumentAt url: URL) -> StylesheetChoice? {
        documents[Self.key(for: url)].flatMap(StylesheetChoice.init(storedValue:))
    }

    /// What was last picked in `folder` itself.
    public func choice(forFolder folder: URL) -> StylesheetChoice? {
        folders[Self.key(for: folder)].flatMap(StylesheetChoice.init(storedValue:))
    }

    public var choiceForEverything: StylesheetChoice? {
        everywhere.flatMap(StylesheetChoice.init(storedValue:))
    }

    /// The choices to try for a document, the nearest first. A document
    /// that has no file yet has only the one for all documents.
    public func choices(forDocumentAt url: URL?) -> [StylesheetChoice] {
        var choices: [StylesheetChoice] = []
        if let url {
            if let own = choice(forDocumentAt: url) { choices.append(own) }
            for folder in StylesheetLocator.ancestors(of: url) {
                if let picked = choice(forFolder: folder) { choices.append(picked) }
            }
        }
        if let all = choiceForEverything { choices.append(all) }
        return choices
    }

    /// The user picked `choice` for the document at `url`: it is the
    /// stylesheet of that document, and of its folder from now on.
    public mutating func remember(_ choice: StylesheetChoice, forDocumentAt url: URL) {
        documents[Self.key(for: url)] = choice.storedValue
        folders[Self.key(for: url.deletingLastPathComponent())] = choice.storedValue
    }

    /// A document moved or was saved under another name. Its pick goes
    /// with it, unless the place it went to has one.
    public mutating func move(from old: URL, to new: URL) {
        let key = Self.key(for: old)
        guard let picked = documents[key] else { return }
        documents[key] = nil
        if documents[Self.key(for: new)] == nil { documents[Self.key(for: new)] = picked }
    }

    public mutating func forget(documentAt url: URL) {
        documents[Self.key(for: url)] = nil
    }
}

/// Finds the stylesheets a document can be shown in.
///
/// They are in three kinds of places:
///
/// 1. The library: one folder of `.css` files that is Marque's own. It is
///    in iCloud Drive, so that it is the same on every Mac, or on this Mac
///    when iCloud is not there. New Stylesheet…, Duplicate Stylesheet… and
///    Import Stylesheet… put files in it.
/// 2. Linked files: CSS files that stay where they are, such as the real
///    stylesheet of a site. Link Stylesheet… remembers one.
/// 3. The stylesheets that are part of the app. These are not files.
///
/// None of this depends on the document or on the folder it is in: every
/// stylesheet is there for every document. Which one a document is shown
/// in is what `StylesheetMemory` knows.
///
/// A stylesheet replaces the others, it is not layered on top of them. A
/// linked stylesheet is usually the stylesheet of a site, and the document
/// should look the way it does there, with nothing else mixed in.
public struct StylesheetLocator {
    public static let defaultName = "default"

    /// The folder of the library. `nil` when there is none, as in a test
    /// of something else.
    public var libraryDirectory: URL?
    /// The names of the stylesheets that are part of the app, the default
    /// first. Empty when there is no app around, as in a test.
    public var builtInNames: [String]
    /// The CSS files the user linked.
    public var linked: [URL]
    public var fileManager: FileManager

    public init(
        libraryDirectory: URL? = nil,
        builtInNames: [String] = [],
        linked: [URL] = [],
        fileManager: FileManager = .default
    ) {
        self.libraryDirectory = libraryDirectory?.standardizedFileURL
        self.builtInNames = builtInNames
        self.linked = linked.map(\.standardizedFileURL)
        self.fileManager = fileManager
    }

    // MARK: - Places

    /// The folders that hold `url`, from its own folder up to the root.
    public static func ancestors(of url: URL) -> [URL] {
        var result: [URL] = []
        var directory = url.standardizedFileURL.deletingLastPathComponent()
        while true {
            result.append(directory)
            // Above the root there is only `/..`, forever.
            if directory.pathComponents.count <= 1 { break }
            directory = directory.deletingLastPathComponent()
        }
        return result
    }

    /// A file that is there and that can be read. An app can see that a
    /// file exists in a folder it was not given, and cannot read it: a
    /// stylesheet like that is no stylesheet.
    private func isFile(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue
            && fileManager.isReadableFile(atPath: url.path)
    }

    private static func byName(_ first: Stylesheet, _ second: Stylesheet) -> Bool {
        if first.isDefault != second.isDefault { return first.isDefault }
        return first.name.localizedStandardCompare(second.name) == .orderedAscending
    }

    // MARK: - Every stylesheet

    /// Every stylesheet there is, by place: the library, the folders of
    /// the linked files, the app. A place with no stylesheet is left out.
    public func levels() -> [StylesheetLevel] {
        var levels: [StylesheetLevel] = []
        let library = libraryStylesheets()
        if !library.isEmpty { levels.append(StylesheetLevel(origin: .library, stylesheets: library)) }
        levels.append(contentsOf: linkedLevels)
        if !builtInNames.isEmpty {
            levels.append(StylesheetLevel(origin: .builtIn, stylesheets: builtInNames.map(Stylesheet.builtIn(named:))))
        }
        return levels
    }

    /// Where a stylesheet of the library by this name is, or would be.
    public func libraryURL(named name: String) -> URL? {
        libraryDirectory?.appendingPathComponent(name + ".css", isDirectory: false)
    }

    /// The stylesheets of the library, by name.
    public func libraryStylesheets() -> [Stylesheet] {
        guard let libraryDirectory,
            let files = try? fileManager.contentsOfDirectory(
                at: libraryDirectory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        else { return [] }
        return files
            .filter { $0.pathExtension.lowercased() == "css" && isFile($0) }
            .map {
                Stylesheet(origin: .library, name: $0.deletingPathExtension().lastPathComponent, fileURL: $0.standardizedFileURL)
            }
            .sorted(by: Self.byName)
    }

    /// The names that are taken in the library, as far as can be seen.
    public func libraryNames() -> [String] {
        libraryStylesheets().map(\.name)
    }

    /// The linked stylesheets, by the folder they are in. One that is
    /// gone, or that can no longer be read, is left out.
    private var linkedLevels: [StylesheetLevel] {
        var folders: [URL] = []
        var byFolder: [String: [Stylesheet]] = [:]
        for file in linked where isFile(file) {
            let folder = file.deletingLastPathComponent()
            if byFolder[folder.path] == nil { folders.append(folder) }
            byFolder[folder.path, default: []].append(Self.linkedStylesheet(file))
        }
        return folders.map { folder in
            StylesheetLevel(origin: .linked(folder: folder), stylesheets: (byFolder[folder.path] ?? []).sorted(by: Self.byName))
        }
    }

    private static func linkedStylesheet(_ file: URL) -> Stylesheet {
        Stylesheet(
            origin: .linked(folder: file.deletingLastPathComponent()),
            name: file.deletingPathExtension().lastPathComponent, fileURL: file)
    }

    // MARK: - The stylesheet of a document

    /// The stylesheet of the app that a document is shown in when nothing
    /// was picked for it or around it.
    public var builtInDefault: Stylesheet? {
        if builtInNames.contains(Self.defaultName) { return .builtIn(named: Self.defaultName) }
        return builtInNames.first.map(Stylesheet.builtIn(named:))
    }

    /// The stylesheet that `choice` means, if it is still there: a file of
    /// the library can be deleted, and a linked one moved or unlinked.
    public func stylesheet(for choice: StylesheetChoice) -> Stylesheet? {
        switch choice {
        case .builtIn(let name):
            return builtInNames.contains(name) ? .builtIn(named: name) : nil
        case .library(let name):
            guard let file = libraryURL(named: name)?.standardizedFileURL, isFile(file) else { return nil }
            return Stylesheet(origin: .library, name: name, fileURL: file)
        case .file(let url):
            let file = url.standardizedFileURL
            guard file.pathExtension.lowercased() == "css", isFile(file) else { return nil }
            // A file of the library, said by where it is.
            if let libraryDirectory, file.deletingLastPathComponent().path == libraryDirectory.path {
                return Stylesheet(origin: .library, name: file.deletingPathExtension().lastPathComponent, fileURL: file)
            }
            guard linked.contains(where: { $0.path == file.path }) else { return nil }
            return Self.linkedStylesheet(file)
        }
    }

    /// The stylesheet to show a document in, by what is remembered: the
    /// nearest pick that is still there, or else the app's own.
    public func stylesheet(forDocumentAt documentURL: URL?, remembering memory: StylesheetMemory) -> Stylesheet? {
        for choice in memory.choices(forDocumentAt: documentURL) {
            if let found = stylesheet(for: choice) { return found }
        }
        return builtInDefault
    }

    // MARK: - Inside a stylesheet

    /// Reads `marque-content-class: a b c` from the first lines of a
    /// stylesheet: the classes its rules expect on the element that holds
    /// the document.
    public static func contentClasses(inStylesheet css: String) -> [String] {
        let head = String(css.prefix(8192))
        guard
            let match = head.range(
                of: #"marque-content-class:[ \t]*([^\n\r*;{}]*)"#,
                options: .regularExpression
            )
        else { return [] }

        let line = head[match]
        guard let colon = line.firstIndex(of: ":") else { return [] }
        return line[line.index(after: colon)...]
            .split(whereSeparator: { $0 == " " || $0 == "\t" })
            .map(String.init)
            .filter { !$0.isEmpty && !$0.contains("\"") && !$0.contains("'") && !$0.contains("<") }
    }
}
