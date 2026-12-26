import Foundation

/// What the windows of the documents that are open together are called.
///
/// One document is called by its file: `index.md`. Two or more are called
/// by their paths from the folder they share, so that two `index.md` can
/// be told apart, and nothing above that folder is shown:
///
/// - `~/Projects/a/index.md` and `~/Notes/b.md` share the home folder:
///   `~/Projects/a/index.md` and `~/Notes/b.md`.
/// - `~/Projects/site/index.md` and `~/Projects/site/notes/b.md` share the
///   project: `site/index.md` and `site/notes/b.md`.
public enum DocumentTitles {
    /// The title for each of `files`, by its standardized URL.
    public static func titles(
        for files: [URL],
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [URL: String] {
        let files = files.map(\.standardizedFileURL)
        guard Set(files).count > 1 else {
            return Dictionary(files.map { ($0, $0.lastPathComponent) }, uniquingKeysWith: { first, _ in first })
        }

        // The folder they share: what the paths of their folders start with.
        var shared = files[0].deletingLastPathComponent().pathComponents
        for file in files.dropFirst() {
            let folder = file.deletingLastPathComponent().pathComponents
            var count = 0
            while count < shared.count, count < folder.count, shared[count] == folder[count] { count += 1 }
            shared = Array(shared.prefix(count))
        }

        let home = homeDirectory.standardizedFileURL.pathComponents
        // Above the home folder there is nothing worth naming a file from:
        // then each is called by its whole path, with `~` for home.
        let isAboveHome = shared.count < home.count
        let root = shared == home ? "~" : shared.last ?? "/"

        var titles: [URL: String] = [:]
        for file in files {
            let components = file.pathComponents
            if isAboveHome {
                titles[file] =
                    components.starts(with: home)
                    ? (["~"] + components.dropFirst(home.count)).joined(separator: "/")
                    : file.path
            } else {
                titles[file] = ([root] + components.dropFirst(shared.count)).joined(separator: "/")
            }
        }
        return titles
    }
}
