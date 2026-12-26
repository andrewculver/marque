import Foundation

/// The caret of one editor, for the other to take over when ⌘/ switches
/// between the styled document and its markdown.
struct EditorCaret: Equatable {
    /// Where the selection starts and where it ends, in the markdown of the
    /// document, counted as an `NSString` counts. The two are the same for
    /// a caret.
    var anchor: Int
    var head: Int
    /// How far down its view the caret is: 0 at the top, 1 at the bottom.
    /// `nil` when it is scrolled out of sight, and then the other editor
    /// shows the same part of the document and not the caret.
    var top: Double?
}
