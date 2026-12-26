import Foundation
import Testing

@testable import MarqueCore

/// A disk on which nothing can be seen, as a folder is to an app that is
/// not allowed to read it.
final class NothingExists: FileManager {
    override func fileExists(atPath path: String) -> Bool { false }
    override func fileExists(atPath path: String, isDirectory: UnsafeMutablePointer<ObjCBool>?) -> Bool { false }
}

/// A folder of files that is gone when the test is over.
final class Scratch {
    let root: URL

    init() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("marque-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        // `/var` is a link to `/private/var`. Compare real paths.
        root = base.resolvingSymlinksInPath()
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    func file(_ path: String, _ contents: String = "") throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    @discardableResult
    func folder(_ path: String) throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func url(_ path: String) -> URL {
        root.appendingPathComponent(path)
    }
}

@Suite struct StylesheetLocatorTests {
    private func locator(_ scratch: Scratch, linked: [URL] = []) -> StylesheetLocator {
        StylesheetLocator(libraryDirectory: scratch.url("library"), builtInNames: ["default", "plain"], linked: linked)
    }

    @Test func listsTheLibraryTheLinkedFilesAndTheApp() throws {
        let scratch = try Scratch()
        try scratch.file("library/zine.css")
        try scratch.file("library/default.css")
        try scratch.file("library/notes.txt")
        try scratch.file("library/.hidden.css")
        let site = try scratch.file("site/public/site.css")
        let print = try scratch.file("site/public/print.css")
        let other = try scratch.file("blog/theme.css")

        let levels = locator(scratch, linked: [site, other, print]).levels()
        #expect(levels.map(\.origin) == [
            .library, .linked(folder: scratch.url("site/public")), .linked(folder: scratch.url("blog")), .builtIn,
        ])
        // Only CSS files, by name, with `default` first.
        #expect(levels[0].stylesheets.map(\.name) == ["default", "zine"])
        #expect(levels[1].stylesheets.map(\.name) == ["print", "site"])
        #expect(levels[3].stylesheets.map(\.name) == ["default", "plain"])
        #expect(levels[3].stylesheets.allSatisfy { $0.fileURL == nil })
    }

    @Test func leavesOutAPlaceWithNothingInIt() throws {
        let scratch = try Scratch()
        #expect(locator(scratch).levels().map(\.origin) == [.builtIn])
        // And a library that is not there at all.
        #expect(StylesheetLocator(builtInNames: ["default"]).levels().map(\.origin) == [.builtIn])
        #expect(StylesheetLocator().levels().isEmpty)
    }

    @Test func leavesOutALinkedFileThatIsGone() throws {
        let scratch = try Scratch()
        let gone = scratch.url("site/gone.css")
        let locator = locator(scratch, linked: [gone])
        #expect(locator.levels().map(\.origin) == [.builtIn])
        #expect(locator.stylesheet(for: .file(gone)) == nil)
    }

    @Test func leavesOutWhatCannotBeRead() throws {
        // As a folder is to an app that was not given it.
        let scratch = try Scratch()
        let file = try scratch.file("site/site.css")
        var locator = locator(scratch, linked: [file])
        locator.fileManager = NothingExists()
        #expect(locator.stylesheet(for: .file(file)) == nil)
    }

    @Test func findsWhatAChoiceMeans() throws {
        let scratch = try Scratch()
        let zine = try scratch.file("library/zine.css")
        let site = try scratch.file("site/site.css")
        let stranger = try scratch.file("elsewhere/other.css")
        let locator = locator(scratch, linked: [site])

        #expect(locator.stylesheet(for: .builtIn(name: "plain")) == .builtIn(named: "plain"))
        #expect(locator.stylesheet(for: .builtIn(name: "gone")) == nil)
        #expect(locator.stylesheet(for: .library(name: "zine")) == Stylesheet(origin: .library, name: "zine", fileURL: zine))
        #expect(locator.stylesheet(for: .library(name: "nope")) == nil)
        // A file of the library, said by where it is, is one of the library.
        #expect(locator.stylesheet(for: .file(zine))?.origin == .library)
        #expect(locator.stylesheet(for: .file(site))?.origin == .linked(folder: scratch.url("site")))
        // A file that was not linked is nobody's stylesheet.
        #expect(locator.stylesheet(for: .file(stranger)) == nil)
    }

    @Test func aChoiceCanBeStoredAndReadBack() throws {
        let file = URL(fileURLWithPath: "/site/public/site.css")
        for choice in [StylesheetChoice.builtIn(name: "default"), .library(name: "my zine"), .file(file)] {
            #expect(StylesheetChoice(storedValue: choice.storedValue) == choice)
        }
        #expect(StylesheetChoice(storedValue: "nonsense") == nil)
        #expect(StylesheetChoice(Stylesheet(origin: .library, name: "zine", fileURL: file)) == .library(name: "zine"))
        #expect(StylesheetChoice(Stylesheet(origin: .linked(folder: file.deletingLastPathComponent()), name: "site", fileURL: file)) == .file(file))
        #expect(StylesheetChoice(.builtIn(named: "default")) == .builtIn(name: "default"))
    }

    @Test func readsContentClasses() {
        #expect(StylesheetLocator.contentClasses(inStylesheet: "/* marque-content-class: prose post-body */") == ["prose", "post-body"])
        #expect(StylesheetLocator.contentClasses(inStylesheet: "body { color: red }").isEmpty)
    }
}

/// Which stylesheet a document is shown in: its own, or the one last picked
/// in its folder or a folder above, or the one for all documents.
@Suite struct StylesheetMemoryTests {
    private let zine = StylesheetChoice.library(name: "zine")
    private let plain = StylesheetChoice.builtIn(name: "plain")
    private let site = StylesheetChoice.file(URL(fileURLWithPath: "/site/public/site.css"))

    private func doc(_ path: String) -> URL { URL(fileURLWithPath: path) }

    @Test func aPickIsForTheDocumentAndForItsFolder() {
        var memory = StylesheetMemory()
        memory.remember(zine, forDocumentAt: doc("/home/notes/a.md"))

        #expect(memory.choices(forDocumentAt: doc("/home/notes/a.md")) == [zine, zine])
        // A document next to it, and one deeper, that nothing was picked for.
        #expect(memory.choices(forDocumentAt: doc("/home/notes/b.md")) == [zine])
        #expect(memory.choices(forDocumentAt: doc("/home/notes/2026/december/c.md")) == [zine])
        // Not one above it, or next to its folder.
        #expect(memory.choices(forDocumentAt: doc("/home/d.md")).isEmpty)
        #expect(memory.choices(forDocumentAt: doc("/home/notes-old/e.md")).isEmpty)
    }

    @Test func theNearestFolderComesFirst() {
        var memory = StylesheetMemory()
        memory.remember(zine, forDocumentAt: doc("/site/index.md"))
        memory.remember(plain, forDocumentAt: doc("/site/notes/layout.md"))
        memory.everywhere = site.storedValue

        #expect(memory.choices(forDocumentAt: doc("/site/notes/new.md")) == [plain, zine, site])
        #expect(memory.choices(forDocumentAt: doc("/site/about.md")) == [zine, site])
        #expect(memory.choices(forDocumentAt: doc("/elsewhere/x.md")) == [site])
        // A document with no file yet has only the one for all documents.
        #expect(memory.choices(forDocumentAt: nil) == [site])
    }

    @Test func aPickOfItsOwnStaysWhenTheFolderGetsAnother() {
        var memory = StylesheetMemory()
        memory.remember(zine, forDocumentAt: doc("/site/index.md"))
        memory.remember(plain, forDocumentAt: doc("/site/about.md"))

        // The folder goes by the last pick. The first document keeps its own.
        #expect(memory.choices(forDocumentAt: doc("/site/index.md")).first == zine)
        #expect(memory.choices(forDocumentAt: doc("/site/new.md")) == [plain])
    }

    @Test func aPickGoesWithADocumentThatMoves() {
        var memory = StylesheetMemory()
        memory.remember(zine, forDocumentAt: doc("/site/draft.md"))
        memory.move(from: doc("/site/draft.md"), to: doc("/blog/post.md"))

        #expect(memory.choice(forDocumentAt: doc("/site/draft.md")) == nil)
        #expect(memory.choice(forDocumentAt: doc("/blog/post.md")) == zine)
        // The folder it left goes on as it was.
        #expect(memory.choices(forDocumentAt: doc("/site/other.md")) == [zine])
    }

    @Test func aStylesheetThatIsGoneGivesWayToTheNextOne() throws {
        let scratch = try Scratch()
        try scratch.file("library/zine.css")
        let locator = StylesheetLocator(libraryDirectory: scratch.url("library"), builtInNames: ["default"])
        var memory = StylesheetMemory()
        memory.remember(.library(name: "zine"), forDocumentAt: doc("/site/index.md"))
        memory.remember(.library(name: "deleted"), forDocumentAt: doc("/site/notes/layout.md"))

        // Its own pick is gone: the one of the folder above is next.
        #expect(locator.stylesheet(forDocumentAt: doc("/site/notes/layout.md"), remembering: memory)?.name == "zine")
        #expect(locator.stylesheet(forDocumentAt: doc("/site/notes/other.md"), remembering: memory)?.name == "zine")
        // Nothing picked anywhere: the app's own.
        #expect(locator.stylesheet(forDocumentAt: doc("/other/x.md"), remembering: memory) == .builtIn(named: "default"))
        #expect(locator.stylesheet(forDocumentAt: nil, remembering: StylesheetMemory()) == .builtIn(named: "default"))
    }
}

@Suite struct ProjectRootTests {
    @Test func aGitRepositoryIsTheProject() throws {
        let scratch = try Scratch()
        try scratch.folder("home/site/.git")
        let document = try scratch.file("home/site/docs/guide/a.md")

        #expect(
            ProjectRoot.find(forDocumentAt: document, homeDirectory: scratch.url("home"))
                == scratch.url("home/site"))
    }

    @Test func theNearestRepositoryWins() throws {
        let scratch = try Scratch()
        try scratch.folder("home/site/.git")
        try scratch.folder("home/site/vendor/theme/.git")
        let document = try scratch.file("home/site/vendor/theme/readme.md")

        #expect(
            ProjectRoot.find(forDocumentAt: document, homeDirectory: scratch.url("home"))
                == scratch.url("home/site/vendor/theme"))
    }

    @Test func theHomeFolderIsNotAProject() throws {
        let scratch = try Scratch()
        try scratch.folder("home/.git")
        let document = try scratch.file("home/notes/a.md")

        #expect(ProjectRoot.find(forDocumentAt: document, homeDirectory: scratch.url("home")) == nil)
        #expect(ProjectRoot.find(forDocumentAt: nil) == nil)
    }
}

@Suite struct DocumentTitleTests {
    let home = URL(fileURLWithPath: "/Users/someone")

    private func titles(_ paths: [String]) -> [String] {
        let files = paths.map { URL(fileURLWithPath: $0) }
        let titles = DocumentTitles.titles(for: files, homeDirectory: home)
        return files.map { titles[$0.standardizedFileURL] ?? "?" }
    }

    @Test func oneDocumentIsCalledByItsFile() {
        #expect(titles(["/Users/someone/Projects/site/index.md"]) == ["index.md"])
        #expect(titles([]) == [])
    }

    @Test func documentsAreCalledFromTheFolderTheyShare() {
        // The project.
        #expect(
            titles(["/Users/someone/Projects/site/index.md", "/Users/someone/Projects/site/notes/layout.md"])
                == ["site/index.md", "site/notes/layout.md"])
        // Two files of the same name, in two projects.
        #expect(
            titles(["/Users/someone/Projects/a/index.md", "/Users/someone/Projects/b/index.md"])
                == ["Projects/a/index.md", "Projects/b/index.md"])
        // The same folder.
        #expect(titles(["/Users/someone/Notes/a.md", "/Users/someone/Notes/b.md"]) == ["Notes/a.md", "Notes/b.md"])
    }

    @Test func theHomeFolderIsATilde() {
        #expect(
            titles(["/Users/someone/Projects/a/index.md", "/Users/someone/Notes/b.md", "/Users/someone/c.md"])
                == ["~/Projects/a/index.md", "~/Notes/b.md", "~/c.md"])
    }

    @Test func theFolderTheyShareIsTheOneAllOfThemShare() {
        #expect(
            titles([
                "/Users/someone/Projects/site/index.md", "/Users/someone/Projects/site/notes/layout.md",
                "/Users/someone/Projects/other/readme.md",
            ]) == ["Projects/site/index.md", "Projects/site/notes/layout.md", "Projects/other/readme.md"])
    }

    @Test func aboveHomeEachIsCalledByItsWholePath() {
        #expect(
            titles(["/Users/someone/Notes/a.md", "/Volumes/Work/site/index.md"])
                == ["~/Notes/a.md", "/Volumes/Work/site/index.md"])
        #expect(titles(["/Volumes/Work/site/index.md", "/Volumes/Work/site/b.md"]) == ["site/index.md", "site/b.md"])
    }

    @Test func theSameFileTwiceIsOneDocument() {
        #expect(titles(["/Users/someone/a.md", "/Users/someone/a.md"]) == ["a.md", "a.md"])
    }
}

@Suite struct LinkResolverTests {
    let scratch: Scratch
    let document: URL
    let resolver: LinkResolver

    init() throws {
        scratch = try Scratch()
        document = try scratch.file("site/docs/index.md")
        try scratch.file("site/docs/guide.md")
        try scratch.file("site/docs/My Notes.md")
        try scratch.file("site/docs/setup/index.md")
        try scratch.file("site/docs/api/README.md")
        try scratch.file("site/docs/images/logo.png")
        try scratch.file("site/docs/build.swift")
        try scratch.file("site/docs/todo.txt")
        try scratch.file("site/about.markdown")
        try scratch.folder("site/docs/empty")
        resolver = LinkResolver(
            documentURL: document,
            projectRoot: scratch.url("site"),
            homeDirectory: scratch.url("home"))
    }

    @Test func anchorsStayInTheDocument() {
        #expect(resolver.resolve("#getting-started") == .anchor("getting-started"))
        #expect(resolver.resolve("#caf%C3%A9") == .anchor("café"))
    }

    @Test func otherSchemesAreForOtherApps() {
        #expect(resolver.resolve("https://example.com/a?b=c#d") == .external(URL(string: "https://example.com/a?b=c#d")!))
        #expect(resolver.resolve("mailto:someone@example.com") == .external(URL(string: "mailto:someone@example.com")!))
        #expect(resolver.resolve("  https://example.com  ") == .external(URL(string: "https://example.com")!))
    }

    @Test func aRelativeLinkOpensTheFileNextToTheDocument() {
        #expect(resolver.resolve("guide.md") == .document(scratch.url("site/docs/guide.md"), fragment: nil))
        #expect(resolver.resolve("./guide.md#install") == .document(scratch.url("site/docs/guide.md"), fragment: "install"))
        #expect(resolver.resolve("../about.markdown") == .document(scratch.url("site/about.markdown"), fragment: nil))
        #expect(resolver.resolve("My%20Notes.md") == .document(scratch.url("site/docs/My Notes.md"), fragment: nil))
        #expect(resolver.resolve("My Notes.md") == .document(scratch.url("site/docs/My Notes.md"), fragment: nil))
        #expect(resolver.resolve("guide.md?utm=1#x") == .document(scratch.url("site/docs/guide.md"), fragment: "x"))
    }

    @Test func aLinkWrittenForTheSiteFindsTheFile() {
        let guide = LinkTarget.document(scratch.url("site/docs/guide.md"), fragment: nil)
        #expect(resolver.resolve("guide") == guide)
        #expect(resolver.resolve("guide/") == guide)
        #expect(resolver.resolve("guide.html") == guide)
        #expect(resolver.resolve("setup") == .document(scratch.url("site/docs/setup/index.md"), fragment: nil))
        #expect(resolver.resolve("setup/#step-2") == .document(scratch.url("site/docs/setup/index.md"), fragment: "step-2"))
        #expect(resolver.resolve("api") == .document(scratch.url("site/docs/api/README.md"), fragment: nil))
    }

    @Test func aLinkFromTheRootStartsAtTheProject() {
        #expect(resolver.resolve("/docs/guide") == .document(scratch.url("site/docs/guide.md"), fragment: nil))
        #expect(resolver.resolve("/about") == .document(scratch.url("site/about.markdown"), fragment: nil))
        // And a real path on disk still works.
        #expect(resolver.resolve(document.path) == .document(document, fragment: nil))
        #expect(resolver.resolve(document.absoluteString) == .document(document, fragment: nil))
    }

    @Test func otherFilesAreForOtherApps() {
        #expect(resolver.resolve("images/logo.png") == .file(scratch.url("site/docs/images/logo.png")))
        // Marque opens markdown and nothing else, text or not.
        #expect(resolver.resolve("build.swift") == .file(scratch.url("site/docs/build.swift")))
        #expect(resolver.resolve("todo.txt") == .file(scratch.url("site/docs/todo.txt")))
        #expect(resolver.resolve("todo") == .missing(scratch.url("site/docs/todo.md"), fragment: nil))
        #expect(resolver.resolve("new.txt") == .invalid)
        #expect(LinkResolver.opensInMarque(scratch.url("site/docs/guide.md")))
        #expect(!LinkResolver.opensInMarque(scratch.url("site/docs/build.swift")))
        #expect(resolver.resolve("empty") == .file(scratch.url("site/docs/empty")))
        #expect(resolver.resolve("images") == .file(scratch.url("site/docs/images")))
    }

    @Test func aLinkToNowhereOffersAMarkdownFile() {
        #expect(resolver.resolve("new-page.md#top") == .missing(scratch.url("site/docs/new-page.md"), fragment: "top"))
        #expect(resolver.resolve("new-page") == .missing(scratch.url("site/docs/new-page.md"), fragment: nil))
        #expect(resolver.resolve("deep/new-page.html") == .missing(scratch.url("site/docs/deep/new-page.md"), fragment: nil))
        #expect(resolver.resolve("/blog/first") == .missing(scratch.url("site/blog/first.md"), fragment: nil))
        #expect(resolver.resolve("images/missing.png") == .invalid)
    }

    @Test func aFolderThatCannotBeReadIsAskedFor() {
        // As when the app was not given `docs`: nothing can be seen in it, so every
        // file there looks missing.
        var blind = resolver
        blind.fileManager = NothingExists()
        blind.canReach = { _ in false }
        #expect(blind.resolve("guide.md") == .needsAccess(folder: scratch.url("site/docs")))
        #expect(blind.resolve("../about.markdown#team") == .needsAccess(folder: scratch.url("site")))
        #expect(blind.resolve("images/logo.png") == .needsAccess(folder: scratch.url("site/docs/images")))
        // What is not a file on this Mac needs no folder.
        #expect(blind.resolve("#top") == .anchor("top"))
        #expect(blind.resolve("https://example.com") == .external(URL(string: "https://example.com")!))

        // An app can be let to see that a file is there, and not to read it.
        var seen = resolver
        seen.canReach = { _ in false }
        #expect(seen.resolve("guide.md") == .needsAccess(folder: scratch.url("site/docs")))
        #expect(seen.resolve("guide#install") == .needsAccess(folder: scratch.url("site/docs")))
        #expect(seen.resolve("setup") == .needsAccess(folder: scratch.url("site/docs/setup")))
        #expect(seen.resolve("images/logo.png") == .needsAccess(folder: scratch.url("site/docs/images")))
        #expect(seen.resolve("empty") == .needsAccess(folder: scratch.url("site/docs/empty")))

        // A folder that can be read is taken at its word.
        var partial = resolver
        partial.canReach = { $0.path.hasSuffix("/docs") || $0.path.contains("/docs/") }
        #expect(partial.resolve("guide.md") == .document(scratch.url("site/docs/guide.md"), fragment: nil))
        #expect(partial.resolve("new-page") == .missing(scratch.url("site/docs/new-page.md"), fragment: nil))
    }

    @Test func aDocumentThatWasNeverSavedHasNoFolder() {
        let unsaved = LinkResolver(documentURL: nil)
        #expect(unsaved.resolve("guide.md") == .needsSavedDocument)
        #expect(unsaved.resolve("#top") == .anchor("top"))
        #expect(unsaved.resolve("https://example.com") == .external(URL(string: "https://example.com")!))
        #expect(unsaved.resolve("") == .invalid)
    }

    @Test func writesRelativePaths() {
        let from = URL(fileURLWithPath: "/site/docs/guide/a.md")
        #expect(LinkResolver.relativePath(to: URL(fileURLWithPath: "/site/docs/guide/b.png"), fromDocumentAt: from) == "b.png")
        #expect(LinkResolver.relativePath(to: URL(fileURLWithPath: "/site/docs/images/b.png"), fromDocumentAt: from) == "../images/b.png")
        #expect(LinkResolver.relativePath(to: URL(fileURLWithPath: "/site/docs/guide/sub/b.png"), fromDocumentAt: from) == "sub/b.png")
        #expect(LinkResolver.relativePath(to: URL(fileURLWithPath: "/other/b.png"), fromDocumentAt: from) == "../../../other/b.png")
    }
}

/// The stylesheets that are part of the app, which New Stylesheet… copies
/// into a file of the user's.
@Suite struct BuiltInStylesheetTests {
    /// A viewer that is not told the encoding of a local file guesses, and
    /// Safari guesses wrong: a dash in a comment comes out as three
    /// letters. Plain ASCII reads the same under every guess.
    @Test func arePlainASCII() throws {
        let folder = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Marque/Stylesheets")
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "css" }
        #expect(!files.isEmpty)
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            let strays = text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
                .filter { !$0.element.unicodeScalars.allSatisfy(\.isASCII) }
                .map { "\(file.lastPathComponent):\($0.offset + 1)" }
            #expect(strays.isEmpty, "not ASCII: \(strays)")
        }
    }
}

/// The `marque` command for a terminal finds the project of a file by
/// itself: a shell script cannot ask `ProjectRoot`. The two are held to the
/// same answers here.
@Suite struct CommandLineToolTests {
    private let script = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Support/marque")

    /// The path as the disk has it, which is how the command says it: the
    /// folder of the tests is under `/var`, a link to `/private/var`.
    private func real(_ url: URL) -> String {
        guard let resolved = realpath(url.path, nil) else { return url.path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// What `marque --dry-run` says it would do, with `home` for a home
    /// folder.
    private func dryRun(_ arguments: [String], home: URL, from directory: URL? = nil) throws -> (status: Int32, lines: [String]) {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [script.path, "--dry-run"] + arguments
        process.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
        if let directory { process.currentDirectoryURL = directory }
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        process.waitUntilExit()
        let said = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return (process.terminationStatus, said.split(separator: "\n").map(String.init))
    }

    @Test func givesTheProjectThatMarqueFinds() throws {
        let scratch = try Scratch()
        let home = try scratch.folder("home")
        try scratch.folder("home/site/.git")
        try scratch.folder("home/site/vendor/theme/.git")
        let inNested = try scratch.file("home/site/vendor/theme/a.md")
        let inGit = try scratch.file("home/site/notes/b.md")

        for document in [inNested, inGit] {
            let project = try #require(ProjectRoot.find(forDocumentAt: document, homeDirectory: home))
            let run = try dryRun([document.path], home: home)
            #expect(run.status == 0)
            #expect(run.lines == ["give  \(real(project))", "open  \(real(document))"])
        }
    }

    @Test func givesTheFolderOfAFileThatHasNoProject() throws {
        let scratch = try Scratch()
        let home = try scratch.folder("home")
        let document = try scratch.file("home/loose notes/a b.md")

        #expect(ProjectRoot.find(forDocumentAt: document, homeDirectory: home) == nil)
        let run = try dryRun([document.path], home: home)
        #expect(run.lines == ["give  \(real(scratch.url("home/loose notes")))", "open  \(real(document))"])
    }

    @Test func givesTheHomeFolderOnlyByName() throws {
        let scratch = try Scratch()
        let home = try scratch.folder("home")
        // A repository in the home folder does not make it a project.
        try scratch.folder("home/.git")
        let document = try scratch.file("home/top.md")
        let above = try scratch.file("above.md")

        #expect(try dryRun([document.path], home: home).lines == ["open  \(real(document))"])
        #expect(try dryRun([above.path], home: home).lines == ["open  \(real(above))"])
        #expect(try dryRun([home.path], home: home).lines == ["give  \(real(home))"])
    }

    @Test func givesEachFolderOnceAndBeforeTheFiles() throws {
        let scratch = try Scratch()
        let home = try scratch.folder("home")
        try scratch.folder("home/site/.git")
        let other = try scratch.folder("home/other")
        let index = try scratch.file("home/site/index.md")
        let layout = try scratch.file("home/site/notes/layout.MD")

        let run = try dryRun([index.path, other.path, layout.path, scratch.url("home/site").path], home: home)
        #expect(
            run.lines == [
                "give  \(real(scratch.url("home/site")))", "give  \(real(other))",
                "open  \(real(index))", "open  \(real(layout))",
            ])
    }

    @Test func takesAPathFromWhereItIsRun() throws {
        let scratch = try Scratch()
        let home = try scratch.folder("home")
        try scratch.folder("home/site/.git")
        let document = try scratch.file("home/site/notes/layout.md")

        let run = try dryRun(["./layout.md"], home: home, from: scratch.url("home/site/notes"))
        #expect(run.lines == ["give  \(real(scratch.url("home/site")))", "open  \(real(document))"])
        let folder = try dryRun(["."], home: home, from: scratch.url("home/site"))
        #expect(folder.lines == ["give  \(real(scratch.url("home/site")))"])
    }

    @Test func refusesWhatMarqueDoesNotOpen() throws {
        let scratch = try Scratch()
        let home = try scratch.folder("home")
        let text = try scratch.file("home/site/notes.txt")

        let notMarkdown = try dryRun([text.path], home: home)
        #expect(notMarkdown.status == 1)
        #expect(notMarkdown.lines.first?.contains("is not a markdown file") == true)
        let missing = try dryRun([scratch.url("home/site/gone.md").path], home: home)
        #expect(missing.status == 1)
        #expect(missing.lines.first?.contains("does not exist") == true)
        #expect(try dryRun(["--nope"], home: home).status == 2)
    }
}
