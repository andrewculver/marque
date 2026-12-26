import AppKit

extension NSAttributedString.Key {
    /// On text that is not prose: an address, a file name, code. The spell
    /// checker leaves it alone.
    static let marqueNotProse = NSAttributedString.Key("MarqueNotProse")
}

/// Colors the markdown source. It is a reading aid and not a parser: a
/// handful of patterns for the syntax that matters at a glance.
struct MarkdownHighlighter {
    var fontSize: CGFloat = 13

    /// Above this many characters only the base style is applied, so
    /// typing in a very long file stays quick.
    static let limit = 400_000

    private static func regex(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression {
        // The patterns are constants. One that does not compile is a bug.
        try! NSRegularExpression(pattern: pattern, options: options.union(.anchorsMatchLines))
    }

    private static let frontMatter = regex(#"\A(---|\+\+\+)[ \t]*\n[\s\S]*?\n(---|\+\+\+|\.\.\.)[ \t]*$"#)
    private static let fencedCode = regex(#"^[ \t]{0,3}(`{3,}|~{3,})[^\n]*\n[\s\S]*?(?:^[ \t]{0,3}\1[`~]*[ \t]*$|\z)"#)
    private static let comment = regex(#"<!--[\s\S]*?-->"#)
    private static let heading = regex(#"^[ \t]{0,3}(#{1,6})[ \t]+.*$"#)
    private static let setextHeading = regex(#"^[^\n]+\n(=+|-+)[ \t]*$"#)
    private static let blockquote = regex(#"^[ \t]{0,3}>.*$"#)
    private static let listMarker = regex(#"^[ \t]*(?:[-*+]|\d{1,9}[.)])[ \t]+(?:\[[ xX]\][ \t]+)?"#)
    private static let rule = regex(#"^[ \t]{0,3}([-*_])(?:[ \t]*\1){2,}[ \t]*$"#)
    private static let inlineCode = regex(#"(`+)(?!`)[^\n]*?(?<!`)\1(?!`)"#)
    private static let strong = regex(#"(\*\*|__)(?=\S)[^\n]*?(?<=\S)\1"#)
    private static let emphasisStar = regex(#"(?<![*\w\\])\*(?=[^\s*])[^*\n]*?(?<=[^\s*])\*(?![*\w])"#)
    private static let emphasisUnderscore = regex(#"(?<![_\w\\])_(?=[^\s_])[^_\n]*?(?<=[^\s_])_(?![_\w])"#)
    private static let link = regex(#"(!?\[)([^\]\n]*)(\]\()([^)\n]*)(\))"#)
    private static let referenceDefinition = regex(#"^[ \t]{0,3}\[[^\]\n]+\]:[ \t]+\S.*$"#)
    private static let htmlTag = regex(#"</?[A-Za-z][A-Za-z0-9-]*(?:\s[^<>\n]*)?/?>"#)
    private static let address = regex(#"(?:(?:https?|ftp|file)://|mailto:|www\.)[^\s<>\])]+"#)

    var baseFont: NSFont { .monospacedSystemFont(ofSize: fontSize, weight: .regular) }

    var paragraphStyle: NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = (fontSize * 0.38).rounded()
        return style
    }

    var baseAttributes: [NSAttributedString.Key: Any] {
        [.font: baseFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraphStyle]
    }

    func highlight(_ storage: NSTextStorage) {
        let string = storage.string
        let whole = NSRange(location: 0, length: storage.length)
        storage.setAttributes(baseAttributes, range: whole)
        guard storage.length > 0, storage.length <= Self.limit else { return }

        let bold = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .bold)
        let semibold = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .semibold)
        let italic = NSFontManager.shared.convert(baseFont, toHaveTrait: .italicFontMask)

        let quiet = NSColor.secondaryLabelColor
        let faint = NSColor.tertiaryLabelColor
        let accent = NSColor.controlAccentColor
        let code = NSColor.systemPurple
        let link = NSColor.linkColor

        func notProse(_ range: NSRange) {
            storage.addAttribute(.marqueNotProse, value: true, range: range)
        }

        // What is in a code block or a comment is not markdown.
        var literal: [NSRange] = []
        func isLiteral(_ range: NSRange) -> Bool {
            literal.contains { NSIntersectionRange($0, range).length > 0 }
        }
        func each(_ regex: NSRegularExpression, _ body: (NSTextCheckingResult) -> Void) {
            regex.enumerateMatches(in: string, range: whole) { match, _, _ in
                guard let match, !isLiteral(match.range) else { return }
                body(match)
            }
        }

        if let match = Self.frontMatter.firstMatch(in: string, range: whole) {
            storage.addAttribute(.foregroundColor, value: quiet, range: match.range)
            notProse(match.range)
            literal.append(match.range)
        }
        each(Self.fencedCode) { match in
            storage.addAttribute(.foregroundColor, value: code, range: match.range)
            notProse(match.range)
            literal.append(match.range)
        }
        each(Self.comment) { match in
            storage.addAttribute(.foregroundColor, value: faint, range: match.range)
            literal.append(match.range)
        }

        each(Self.heading) { match in
            storage.addAttribute(.font, value: bold, range: match.range)
            storage.addAttribute(.foregroundColor, value: accent, range: match.range(at: 1))
        }
        each(Self.setextHeading) { match in
            storage.addAttribute(.font, value: bold, range: match.range)
            storage.addAttribute(.foregroundColor, value: accent, range: match.range(at: 1))
        }
        each(Self.blockquote) { match in
            storage.addAttribute(.foregroundColor, value: quiet, range: match.range)
        }
        each(Self.rule) { match in
            storage.addAttribute(.foregroundColor, value: faint, range: match.range)
        }
        each(Self.listMarker) { match in
            storage.addAttribute(.foregroundColor, value: accent, range: match.range)
        }
        each(Self.referenceDefinition) { match in
            storage.addAttribute(.foregroundColor, value: quiet, range: match.range)
            notProse(match.range)
        }

        each(Self.strong) { match in
            storage.addAttribute(.font, value: semibold, range: match.range)
        }
        for regex in [Self.emphasisStar, Self.emphasisUnderscore] {
            each(regex) { match in
                storage.addAttribute(.font, value: italic, range: match.range)
            }
        }
        each(Self.link) { match in
            storage.addAttribute(.foregroundColor, value: faint, range: match.range)
            storage.addAttribute(.foregroundColor, value: link, range: match.range(at: 2))
            storage.addAttribute(.foregroundColor, value: quiet, range: match.range(at: 4))
            // Where a link leads is a path or an address, not words.
            notProse(match.range(at: 4))
        }
        each(Self.address) { match in
            notProse(match.range)
        }
        each(Self.htmlTag) { match in
            storage.addAttribute(.foregroundColor, value: quiet, range: match.range)
            notProse(match.range)
        }
        each(Self.inlineCode) { match in
            storage.addAttribute(.foregroundColor, value: code, range: match.range)
            storage.addAttribute(.font, value: baseFont, range: match.range)
            notProse(match.range)
        }
    }
}
