import AppKit
import UniformTypeIdentifiers

/// Marque as the app that markdown files open in: from the Finder, and
/// wherever else a file is opened without naming an app. Marque asks for it
/// when it starts, until it has it or is told never to ask again, and
/// Marque > Make Default for Markdown Files does it at any time.
enum DefaultApp {
    static let menuTitle = "Make Default for Markdown Files"

    /// What `.md` and `.markdown` files are to macOS.
    static let markdown = UTType("net.daringfireball.markdown") ?? UTType(filenameExtension: "md")

    private static let neverAsksKey = "MarqueNeverAsksToBeDefault"
    private static let wasMadeKey = "MarqueWasMadeDefault"

    /// This copy of Marque, and the others macOS knows of.
    static var copies: [URL] {
        var copies = [Bundle.main.bundleURL]
        if let identifier = Bundle.main.bundleIdentifier {
            copies += NSWorkspace.shared.urlsForApplications(withBundleIdentifier: identifier)
        }
        return copies
    }

    /// Whether macOS says that markdown files open in Marque now. Any copy
    /// of Marque counts: macOS keeps the choice by the identifier of the
    /// app, and not by where a copy of it is.
    ///
    /// This alone does not say that Marque was chosen. Where nobody chose,
    /// and several apps ask for markdown alike, macOS names one of them in
    /// a way that changes: an app it has just come to know can be the one,
    /// until the next.
    static var opensMarkdownNow: Bool {
        guard let markdown, let now = NSWorkspace.shared.urlForApplication(toOpen: markdown) else { return false }
        return copies.contains { $0.standardizedFileURL.path == now.standardizedFileURL.path }
    }

    /// Whether Marque was made the app for markdown files here, and still
    /// is: the choice is not asked for again, nor offered.
    static var isChosen: Bool {
        UserDefaults.standard.bool(forKey: wasMadeKey) && opensMarkdownNow
    }

    /// Whether to ask when the app starts.
    static func shouldAsk(isChosen: Bool, neverAsks: Bool) -> Bool {
        !isChosen && !neverAsks
    }

    /// Have macOS open markdown files in this app. `done` is called on the
    /// main thread, with whether they do now: macOS can say yes and change
    /// nothing, as it does for an app in a folder it does not count.
    static func make(_ done: @escaping (_ made: Bool, _ error: Error?) -> Void) {
        guard let markdown else { return done(false, nil) }
        NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpen: markdown) { error in
            DispatchQueue.main.async {
                let made = error == nil && opensMarkdownNow
                if made { UserDefaults.standard.set(true, forKey: wasMadeKey) }
                done(made, error)
            }
        }
    }
}

// MARK: - The question at the start

extension DefaultApp {
    /// Ask once the app has started, unless Marque was chosen already or
    /// the answer was Never.
    static func askAtLaunch() {
        #if MARQUE_SMOKE
        // A test copy asks nothing: nobody is there to answer, and it is
        // not the copy to open files in.
        #else
        guard shouldAsk(isChosen: isChosen, neverAsks: UserDefaults.standard.bool(forKey: neverAsksKey)) else {
            return
        }
        switch makeQuestion().runModal() {
        case .alertFirstButtonReturn:
            make { made, error in
                if !made { sayHow(error) }
            }
        case .alertThirdButtonReturn:
            UserDefaults.standard.set(true, forKey: neverAsksKey)
        default:
            // Not Now: the question comes back the next time.
            break
        }
        #endif
    }

    static func makeQuestion() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "Make Marque the default app for markdown files?"
        alert.informativeText = "You can do this later with Marque > \(menuTitle)."
        alert.addButton(withTitle: "Yes")
        alert.addButton(withTitle: "Not Now").keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: "Never")
        return alert
    }
}

// MARK: - Marque > Make Default for Markdown Files

extension DefaultApp {
    static func makeFromMenu() {
        make { made, error in
            guard made else { return sayHow(error) }
            let alert = NSAlert()
            alert.messageText = "Markdown files open in Marque."
            alert.runModal()
        }
    }

    /// The way by hand, for when macOS did not take the change.
    private static func sayHow(_ error: Error?) {
        // The user said no to a question of the system's own.
        if let error = error as NSError?, error.domain == NSCocoaErrorDomain, error.code == NSUserCancelledError {
            return
        }
        let alert = NSAlert()
        alert.messageText = "Marque could not be made the default."
        alert.informativeText = howByHand + (error.map { "\n\n\($0.localizedDescription)" } ?? "")
        alert.runModal()
    }

    static let howByHand =
        "In the Finder, select a markdown file and choose File > Get Info. "
        + "Under “Open with”, choose Marque and click Change All…"
}
