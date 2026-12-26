import Foundation

/// The folder that stands for the root of a site, for a link or an image
/// that starts with `/`.
public enum ProjectRoot {
    /// The nearest folder above `documentURL` that is a git repository.
    /// The home folder is never a project.
    public static func find(
        forDocumentAt documentURL: URL?,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default
    ) -> URL? {
        guard let documentURL else { return nil }
        let home = homeDirectory.standardizedFileURL.path
        return StylesheetLocator.ancestors(of: documentURL).first { directory in
            directory.path != home && directory.path != "/"
                && fileManager.fileExists(atPath: directory.appendingPathComponent(".git").path)
        }
    }
}
