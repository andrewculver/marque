import AppKit
import MarqueCore

/// The library: the one folder of stylesheets that is Marque's own.
///
/// It is Marque's folder in iCloud Drive, so that the stylesheets are the
/// same on every Mac and can be seen and edited in the Finder. A copy of
/// Marque that is not signed for iCloud, or a Mac that is not signed in to
/// it, has a folder on that Mac in its place. Marque can read and write
/// either without asking, which a folder next to a document never was.
final class StylesheetLibrary {
    static let shared = StylesheetLibrary()

    /// Posted when the library is another folder than it was: iCloud was
    /// found, or signed in to, or signed out of.
    static let didChange = Notification.Name("MarqueStylesheetLibraryDidChange")

    /// The folder the stylesheets are in.
    private(set) var directory: URL
    private(set) var isInCloud = false
    /// A folder that was named from outside, for a test. iCloud is then
    /// not looked for.
    private let isFixed: Bool

    /// What the library is called where its stylesheets are listed.
    var placeName: String { isInCloud ? "iCloud Drive" : "On This Mac" }

    private init() {
        var fixed: URL?
        #if MARQUE_SMOKE
        if let path = ProcessInfo.processInfo.environment["MARQUE_SMOKE_LIBRARY"] {
            fixed = URL(fileURLWithPath: path, isDirectory: true)
        }
        #endif
        isFixed = fixed != nil
        directory = (fixed ?? Self.localDirectory).standardizedFileURL
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// The folder on this Mac: in Application Support, which is inside the
    /// app's container.
    static var localDirectory: URL {
        let support =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return support.appendingPathComponent("Marque/Stylesheets", isDirectory: true)
    }

    // MARK: - iCloud

    /// Look for the folder in iCloud Drive, now and whenever the account
    /// changes. The system can take a moment to answer, and is not asked
    /// on the main thread. When the app starts it is waited for, for a
    /// moment and no longer: the documents that open first are then shown
    /// in their stylesheets right away, and not in the app's own until the
    /// answer is there.
    func start(waitingUpTo limit: TimeInterval = 0) {
        guard !isFixed else { return }
        NotificationCenter.default.addObserver(
            forName: .NSUbiquityIdentityDidChange, object: nil, queue: .main
        ) { [weak self] _ in self?.lookForCloud() }
        let answered = DispatchSemaphore(value: 0)
        lookForCloud { answered.signal() }
        if limit > 0, answered.wait(timeout: .now() + limit) == .success { takeAnswer() }
    }

    /// What the system said last, until the main thread has taken it.
    private var answer: URL??
    private let answerLock = NSLock()

    private func takeAnswer() {
        answerLock.lock()
        let found = answer
        answer = nil
        answerLock.unlock()
        if let found { use(cloud: found) }
    }

    private func lookForCloud(then done: (() -> Void)? = nil) {
        DispatchQueue.global(qos: .userInitiated).async {
            let files = FileManager.default
            // `nil`: the container the app was signed for. No container
            // is the answer for an app that was signed for none.
            var documents = files.url(forUbiquityContainerIdentifier: nil)?
                .appendingPathComponent("Documents", isDirectory: true)
            if let folder = documents {
                do {
                    try files.createDirectory(at: folder, withIntermediateDirectories: true)
                    Self.bringDown(folder)
                } catch {
                    documents = nil
                }
            }
            self.answerLock.lock()
            self.answer = .some(documents)
            self.answerLock.unlock()
            done?()
            DispatchQueue.main.async { self.takeAnswer() }
        }
    }

    /// Ask for the stylesheets that are in iCloud and not on this Mac yet.
    private static func bringDown(_ folder: URL) {
        let files = FileManager.default
        for item in (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            // A file that is not here yet is `.name.css.icloud`.
            var name = item.lastPathComponent
            if name.hasPrefix("."), name.hasSuffix(".icloud") {
                name = String(name.dropFirst().dropLast(".icloud".count))
            }
            guard name.lowercased().hasSuffix(".css") else { continue }
            try? files.startDownloadingUbiquitousItem(at: folder.appendingPathComponent(name))
        }
    }

    private func use(cloud: URL?) {
        let next = (cloud ?? Self.localDirectory).standardizedFileURL
        guard next.path != directory.path else { return }
        try? FileManager.default.createDirectory(at: next, withIntermediateDirectories: true)
        // What was made on this Mac before iCloud was there goes along,
        // under a name that is free.
        if cloud != nil { moveStylesheets(from: Self.localDirectory.standardizedFileURL, to: next) }
        directory = next
        isInCloud = cloud != nil
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    private func moveStylesheets(from local: URL, to folder: URL) {
        let files = FileManager.default
        for file in (try? files.contentsOfDirectory(at: local, includingPropertiesForKeys: nil)) ?? []
        where file.pathExtension.lowercased() == "css" {
            var name = file.deletingPathExtension().lastPathComponent
            var count = 1
            while files.fileExists(atPath: folder.appendingPathComponent(name + ".css").path) {
                count += 1
                name = "\(file.deletingPathExtension().lastPathComponent)-\(count)"
            }
            try? files.moveItem(at: file, to: folder.appendingPathComponent(name + ".css"))
        }
    }

    // MARK: - What is in it

    func url(named name: String) -> URL {
        directory.appendingPathComponent(name + ".css", isDirectory: false)
    }

    func isTaken(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: url(named: name).path)
    }

    /// `name` when no stylesheet is called that, or else `name-2`,
    /// `name-3` and so on.
    func freeName(like name: String) -> String {
        var candidate = name
        var count = 1
        while isTaken(candidate) {
            count += 1
            candidate = "\(name)-\(count)"
        }
        return candidate
    }

    /// A new stylesheet. One that is there is never written over.
    @discardableResult
    func create(named name: String, css: String?) throws -> URL {
        let file = url(named: name)
        try StylesheetFiles.create(at: file, css: css)
        return file
    }

    /// A copy of a CSS file from anywhere, under its own name when that is
    /// free.
    func importFile(_ file: URL) throws -> URL {
        let name = NewStylesheetSheet.fileName(from: file.deletingPathExtension().lastPathComponent)
        let css = try String(contentsOf: file, encoding: .utf8)
        return try create(named: freeName(like: name.isEmpty ? "imported" : name), css: css)
    }
}
