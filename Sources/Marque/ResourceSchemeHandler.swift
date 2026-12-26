import Foundation
import UniformTypeIdentifiers
import WebKit

/// Serves everything the editor's web view loads, under the `marque:` scheme.
///
/// - `marque://app/…` is the editor page, from the app bundle, and the
///   built-in stylesheets, from the binary.
/// - `marque://fs/…` is a file on disk: the stylesheet of the user or of a
///   project, what that stylesheet refers to, and the images of a document.
///
/// The page gets `<base href="marque://fs/<folder of the document>/">`, so
/// a relative image in the markdown becomes a request for the file next to
/// the document.
final class ResourceSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "marque"
    static let editorPageURL = URL(string: "marque://app/editor/index.html")!

    /// The address of a stylesheet that ships with the app. It is the same
    /// on every Mac, so a stylesheet of the user can `@import` it.
    static func builtInStylesheetURL(named name: String = "default", version: String? = nil) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "app"
        components.path = "/stylesheets/\(name).css"
        if let version {
            components.queryItems = [URLQueryItem(name: "v", value: version)]
        }
        return components.url!
    }

    /// The folder that `/` means in a document: `/images/logo.png` is looked
    /// for there when it is not a path on disk.
    var projectRoot: URL?

    /// Only what a page is made of is served from disk, not any file.
    private static let assetExtensions: Set<String> = [
        "css",
        "png", "jpg", "jpeg", "gif", "webp", "avif", "svg", "ico", "bmp", "tif", "tiff", "heic", "apng",
        "woff", "woff2", "ttf", "otf", "eot",
        "mp4", "m4v", "mov", "webm", "mp3", "m4a", "wav", "ogg", "aac", "flac",
    ]

    private static let mimeTypes: [String: String] = [
        "html": "text/html; charset=utf-8",
        "css": "text/css; charset=utf-8",
        "js": "text/javascript; charset=utf-8",
        "svg": "image/svg+xml",
        "woff": "font/woff",
        "woff2": "font/woff2",
        "ttf": "font/ttf",
        "otf": "font/otf",
    ]

    /// The address of a file on disk for the web view. `version` changes
    /// when the file changes, so the web view loads it again.
    static func url(forFile file: URL, version: String? = nil) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "fs"
        components.path = file.standardizedFileURL.path
        if let version {
            components.queryItems = [URLQueryItem(name: "v", value: version)]
        }
        return components.url!
    }

    /// The address of a folder, to resolve relative addresses against.
    static func url(forDirectory directory: URL) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "fs"
        let path = directory.standardizedFileURL.path
        components.path = path.hasSuffix("/") ? path : path + "/"
        return components.url!
    }

    // MARK: - WKURLSchemeHandler

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            return fail(urlSchemeTask, URLError(.badURL))
        }
        // The app's own stylesheets are in the binary, not on disk.
        if url.host == "app", url.path.hasPrefix("/stylesheets/"), url.pathExtension == "css" {
            let name = url.deletingPathExtension().lastPathComponent
            guard let css = BuiltInStylesheets.data(named: name) else {
                return respond(to: urlSchemeTask, url: url, status: 404, type: "text/plain", data: Data())
            }
            return respond(to: urlSchemeTask, url: url, status: 200, type: Self.mimeTypes["css"]!, data: css)
        }
        guard let file = file(for: url) else {
            return respond(to: urlSchemeTask, url: url, status: 404, type: "text/plain", data: Data())
        }
        do {
            let data = try Data(contentsOf: file, options: .mappedIfSafe)
            respond(to: urlSchemeTask, url: url, status: 200, type: Self.mimeType(for: file), data: data)
        } catch {
            respond(to: urlSchemeTask, url: url, status: 404, type: "text/plain", data: Data())
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        // Every request is answered before `start` returns.
    }

    // MARK: - Files

    private func file(for url: URL) -> URL? {
        let path = url.path
        guard !path.isEmpty else { return nil }

        switch url.host {
        case "app":
            guard let resources = Bundle.main.resourceURL?.standardizedFileURL else { return nil }
            let file = resources.appendingPathComponent(String(path.dropFirst())).standardizedFileURL
            guard file.path.hasPrefix(resources.path + "/"), Self.isFile(file) else { return nil }
            return file

        case "fs":
            var candidates = [URL(fileURLWithPath: path)]
            if let projectRoot {
                let relative = String(path.drop(while: { $0 == "/" }))
                for folder in ["", "public", "static"] {
                    candidates.append(projectRoot.appendingPathComponent(folder).appendingPathComponent(relative))
                }
            }
            return candidates.lazy
                .map(\.standardizedFileURL)
                .first { Self.assetExtensions.contains($0.pathExtension.lowercased()) && Self.isFile($0) }

        default:
            return nil
        }
    }

    private static func isFile(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }

    private static func mimeType(for file: URL) -> String {
        let ext = file.pathExtension.lowercased()
        return mimeTypes[ext]
            ?? UTType(filenameExtension: ext)?.preferredMIMEType
            ?? "application/octet-stream"
    }

    private func respond(to task: WKURLSchemeTask, url: URL, status: Int, type: String, data: Data) {
        let headers = [
            "Content-Type": type,
            "Content-Length": String(data.count),
            // A stylesheet from disk loads its fonts from disk too, which
            // the page counts as another origin.
            "Access-Control-Allow-Origin": "*",
            "Cache-Control": "no-store",
        ]
        guard
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)
        else {
            return fail(task, URLError(.badServerResponse))
        }
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }

    private func fail(_ task: WKURLSchemeTask, _ error: Error) {
        task.didFailWithError(error)
    }
}
