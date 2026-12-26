import Foundation

/// The stylesheets that ship with Marque.
///
/// They are part of the binary and not files in the app: nobody can edit
/// them, by accident or on purpose, and there is no path to them to copy.
/// To change how documents look, make a stylesheet of your own from one
/// (View > Stylesheet > Duplicate Stylesheet… does that).
///
/// - `default`: what a document is shown in until another is picked.
/// - `github`: a page the way GitHub shows markdown.
/// - `marque`: the app's icon, as a page.
///
/// To ship another one: put the file in `Sources/Marque/Stylesheets`, name
/// it in `Package.swift`, and add it to `all` below.
enum BuiltInStylesheets {
    static let all: [(name: String, bytes: [UInt8])] = [
        ("default", PackageResources.default_css),
        ("github", PackageResources.github_css),
        ("marque", PackageResources.marque_css),
    ]

    static var names: [String] {
        all.map(\.name)
    }

    static func data(named name: String) -> Data? {
        all.first { $0.name == name }.map { Data($0.bytes) }
    }

    static func css(named name: String) -> String? {
        data(named: name).flatMap { String(data: $0, encoding: .utf8) }
    }
}
