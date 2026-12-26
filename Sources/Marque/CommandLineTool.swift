import AppKit
import Security

/// The `marque` command for a terminal. It is a script inside the app, and
/// it is on the PATH once `/usr/local/bin/marque` is a link to it.
enum CommandLineTool {
    /// Where the link goes: on the PATH of every Mac, and the
    /// administrator's to write in.
    static let binDirectory = URL(fileURLWithPath: "/usr/local/bin", isDirectory: true)

    enum Failure: LocalizedError {
        case missing
        case translocated
        case taken(URL)
        case refused(String)

        var errorDescription: String? {
            switch self {
            case .missing: return "This copy of Marque has no marque command in it."
            case .translocated: return "Move Marque to the Applications folder first, and open it from there."
            case .taken(let link): return "There is another “marque” in \(link.deletingLastPathComponent().path)."
            case .refused(let why): return why
            }
        }
    }

    /// The script in this app.
    static func script() throws -> URL {
        // An app that was not moved out of its download is run by macOS
        // from a place that changes. A link to it would not last.
        if Bundle.main.bundlePath.contains("/AppTranslocation/") { throw Failure.translocated }
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("bin/marque"),
            FileManager.default.fileExists(atPath: url.path)
        else { throw Failure.missing }
        return url
    }

    /// Whether `directory` has the link to this app's script.
    static func isInstalled(in directory: URL = binDirectory) -> Bool {
        guard let script = try? script() else { return false }
        let link = directory.appendingPathComponent("marque").path
        return (try? FileManager.default.destinationOfSymbolicLink(atPath: link)) == script.path
    }

    /// What to paste into a terminal to make the link by hand.
    static func command(for script: URL, in directory: URL = binDirectory) -> String {
        let link = directory.appendingPathComponent("marque").path
        return "sudo mkdir -p \(quoted(directory.path)) && sudo ln -sf \(quoted(script.path)) \(quoted(link))"
    }

    /// Something else by the name of `marque` in `directory`, which is not
    /// Marque's to replace.
    static func isTaken(in directory: URL) -> Bool {
        let link = directory.appendingPathComponent("marque").path
        var isDirectory: ObjCBool = false
        let isLink = (try? FileManager.default.destinationOfSymbolicLink(atPath: link)) != nil
        return !isLink && FileManager.default.fileExists(atPath: link, isDirectory: &isDirectory)
    }

    /// Make the link, as the user. This fails where the folder is the
    /// administrator's.
    static func link(_ script: URL, in directory: URL) throws {
        let files = FileManager.default
        let link = directory.appendingPathComponent("marque")
        if isTaken(in: directory) { throw Failure.taken(link) }
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        if (try? files.destinationOfSymbolicLink(atPath: link.path)) != nil {
            try files.removeItem(at: link)
        }
        try files.createSymbolicLink(at: link, withDestinationURL: script)
    }

    /// Make the link as the administrator: macOS asks for the password.
    /// `false` when the user said no.
    static func linkAsAdministrator(_ script: URL, in directory: URL) throws -> Bool {
        let link = directory.appendingPathComponent("marque")
        if isTaken(in: directory) { throw Failure.taken(link) }
        let shell =
            "/bin/mkdir -p \(quoted(directory.path)) && /bin/ln -sfn \(quoted(script.path)) \(quoted(link.path))"
        let source = """
            do shell script "\(escapedForAppleScript(shell))" \
            with prompt "Marque wants to install the marque command." with administrator privileges
            """
        var error: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&error)
        guard let error else { return true }
        // -128: the user cancelled.
        if (error[NSAppleScript.errorNumber] as? Int) == -128 { return false }
        throw Failure.refused(
            error[NSAppleScript.errorMessage] as? String ?? "The marque command could not be installed.")
    }

    /// `path` as one word of a shell command. Left as it is when it needs
    /// nothing, which is what a path usually is.
    static func quoted(_ path: String) -> String {
        let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/._-+")
        if !path.isEmpty, path.unicodeScalars.allSatisfy(plain.contains) { return path }
        return "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func escapedForAppleScript(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }
}

// MARK: - Marque > Install Command Line Tool…

extension CommandLineTool {
    /// Whether the app may write outside what it was given, and so make
    /// the link itself. As Marque is built it may not. This is the one
    /// place that asks what the app was signed for: everywhere else Marque
    /// does the same either way.
    static let canMakeTheLink: Bool = {
        guard let task = SecTaskCreateFromSelf(nil) else { return true }
        return (SecTaskCopyValueForEntitlement(task, "com.apple.security.app-sandbox" as CFString, nil) as? Bool) != true
    }()

    /// Put `marque` on the PATH, or say how. As Marque is built it cannot
    /// write in `/usr/local/bin`, nor ask for the administrator's password:
    /// it hands over the command to paste into a terminal. Only a copy that
    /// may write anywhere makes the link itself.
    static func install() {
        do {
            let script = try script()
            if isInstalled() { return sayInstalled() }
            if !canMakeTheLink { return show(command(for: script)) }
            if isTaken(in: binDirectory) { throw Failure.taken(binDirectory.appendingPathComponent("marque")) }
            do {
                try link(script, in: binDirectory)
            } catch {
                guard try linkAsAdministrator(script, in: binDirectory) else { return }
            }
            sayInstalled()
        } catch {
            NSApp.presentError(error)
        }
    }

    private static func sayInstalled() {
        let alert = NSAlert()
        alert.messageText = "The marque command is installed."
        alert.informativeText = "In Terminal: marque notes.md"
        alert.runModal()
    }

    private static func show(_ command: String) {
        let alert = NSAlert()
        alert.messageText = "Install the marque command"
        alert.informativeText = "Paste this into Terminal:"
        let field = NSTextField(wrappingLabelWithString: command)
        field.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        field.isSelectable = true
        field.setAccessibilityLabel("Command")
        let width: CGFloat = 420
        field.preferredMaxLayoutWidth = width
        field.frame = NSRect(origin: .zero, size: field.sizeThatFits(NSSize(width: width, height: 400)))
        field.frame.size.width = width
        alert.accessoryView = field
        alert.addButton(withTitle: "Copy Command")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
    }
}
